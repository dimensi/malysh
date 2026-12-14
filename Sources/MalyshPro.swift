import Observation
import StoreKit
import Synchronization

@MainActor
@Observable
final class MalyshPro {
    enum Access: Equatable, Sendable {
        case checking, purchased, regional, locked, revoked

        var allowsAutomation: Bool {
            self == .purchased || self == .regional
        }

        static func resolve(hasEntitlement: Bool, storefront: String?, hasRevocation: Bool) -> Self {
            if hasEntitlement {
                return .purchased
            }
            if storefront == "RUS" {
                return .regional
            }

            return hasRevocation ? .revoked : .locked
        }
    }

    enum ProductState: Equatable {
        case idle, loading, available, unavailable
    }

    enum PurchaseState: Equatable {
        case idle, purchasing, pending, restoring, cancelled, failed(String), nothingToRestore
    }

    static let shared = MalyshPro()
    nonisolated static let productID = "dev.dimensi.malysh.pro"

    private(set) var access: Access = .checking {
        didSet {
            if oldValue.allowsAutomation, !access.allowsAutomation {
                automationAccessDidEnd?()
            }
        }
    }

    private(set) var product: Product?
    private(set) var productStorefrontID: String?
    private(set) var productState: ProductState = .idle
    private(set) var purchaseState: PurchaseState = .idle
    private(set) var restoreError: String?

    @ObservationIgnored var automationAccessDidEnd: (() -> Void)?
    @ObservationIgnored private var transactionListener: Task<Void, Never>?
    @ObservationIgnored private var storefrontListener: Task<Void, Never>?
    @ObservationIgnored private var entitlementIDs: Set<UInt64> = []
    @ObservationIgnored private var storefront: Storefront?
    @ObservationIgnored private var productLoad: Task<Void, Never>?
    @ObservationIgnored private var accessRevision = 0
    @ObservationIgnored private var readNumber = 0
    @ObservationIgnored private var appliedRead = 0
    @ObservationIgnored private var storefrontRevision = 0

    init() {
        // Register updates early: StoreKit also delivers unfinished transactions on launch.
        let transactions = Transaction.updates
        transactionListener = Task { [weak self] in
            for await result in transactions {
                if Task.isCancelled {
                    break
                }
                await self?.process(result)
            }
        }

        let storefronts = Storefront.updates
        storefrontListener = Task { [weak self] in
            for await _ in storefronts {
                if Task.isCancelled {
                    break
                }
                await self?.storefrontChanged()
            }
        }
    }

    deinit {
        transactionListener?.cancel()
        storefrontListener?.cancel()
        productLoad?.cancel()
    }

    @discardableResult
    func refreshAccess() async -> Access {
        while !Task.isCancelled {
            let revision = accessRevision
            readNumber += 1
            let read = readNumber

            var ids: Set<UInt64> = []
            for await result in Transaction.currentEntitlements(for: Self.productID) {
                if case let .verified(transaction) = result,
                   transaction.productType == .nonConsumable,
                   transaction.revocationDate == nil
                {
                    ids.insert(transaction.id)
                }
            }

            var revoked = false
            if ids.isEmpty, case let .verified(latest)? = await Transaction.latest(for: Self.productID),
               latest.productType == .nonConsumable
            {
                revoked = latest.revocationDate != nil
            }
            let storefront = await Storefront.current

            if Task.isCancelled {
                break
            }
            // An update may have arrived during the read, or a newer read already published.
            guard revision == accessRevision else { continue }
            guard read > appliedRead else { return access }

            appliedRead = read
            entitlementIDs = ids
            self.storefront = storefront
            access = Access.resolve(
                hasEntitlement: !ids.isEmpty,
                storefront: storefront?.countryCode,
                hasRevocation: revoked
            )
            if access == .purchased, purchaseState == .pending {
                purchaseState = .idle
            }

            return access
        }

        return .checking
    }

    func loadProduct() async {
        if let productLoad {
            await productLoad.value
            return
        }
        guard productState != .available else { return }
        productState = .loading

        let task = Task { [weak self] in
            defer { self?.productLoad = nil }

            while !Task.isCancelled, let revision = self?.storefrontRevision {
                let pricingStorefront = await Storefront.current
                let loaded: Product? = if pricingStorefront == nil {
                    nil
                } else {
                    try? await Product.products(for: [Self.productID]).first
                }
                let currentStorefront = await Storefront.current

                guard !Task.isCancelled else { return }
                guard revision == self?.storefrontRevision,
                      pricingStorefront?.id == currentStorefront?.id else { continue }

                self?.product = loaded
                self?.productStorefrontID = loaded == nil ? nil : pricingStorefront?.id
                self?.productState = loaded == nil ? .unavailable : .available
                return
            }
        }
        productLoad = task
        await task.value
    }

    func purchase(expectedStorefrontID: String? = nil) async {
        guard purchaseState != .purchasing, purchaseState != .restoring, let product,
              let productStorefrontID,
              expectedStorefrontID == nil || expectedStorefrontID == productStorefrontID else { return }
        purchaseState = .purchasing
        let revision = storefrontRevision

        let currentAccess = await refreshAccess()
        if storefront?.id != productStorefrontID || revision != storefrontRevision {
            await refreshAfterPurchaseStorefrontChange(revision)
            purchaseState = .cancelled
            return
        }
        guard !currentAccess.allowsAutomation, !Task.isCancelled else {
            purchaseState = .idle
            return
        }

        await confirmPurchase(product, storefrontID: productStorefrontID, revision: revision)
    }

    private func confirmPurchase(_ product: Product, storefrontID: String, revision: Int) async {
        // StoreKit can switch storefronts while the confirmation is open; never accept a different price.
        let rejectedStorefront = Atomic(false)
        let sameStorefront: @Sendable (Storefront) -> Bool = { storefront in
            let matches = storefront.id == storefrontID && storefront.countryCode != "RUS"
            if !matches {
                rejectedStorefront.store(true, ordering: .relaxed)
            }
            return matches
        }
        do {
            switch try await product.purchase(options: [.onStorefrontChange(shouldContinuePurchase: sameStorefront)]) {
            case let .success(result):
                if await process(result) {
                    purchaseState = .idle
                } else {
                    purchaseState = .failed("Не удалось подтвердить покупку.")
                }
            case .pending:
                purchaseState = .pending
                await refreshAccess()
            case .userCancelled:
                await refreshIfPurchaseStorefrontChanged(
                    storefrontID, revision: revision, rejected: rejectedStorefront.load(ordering: .relaxed)
                )
                purchaseState = .cancelled
            @unknown default:
                purchaseState = .failed("Не удалось завершить покупку.")
            }
        } catch StoreKitError.userCancelled {
            await refreshIfPurchaseStorefrontChanged(
                storefrontID, revision: revision, rejected: rejectedStorefront.load(ordering: .relaxed)
            )
            purchaseState = .cancelled
        } catch is CancellationError {
            await refreshIfPurchaseStorefrontChanged(
                storefrontID, revision: revision, rejected: rejectedStorefront.load(ordering: .relaxed)
            )
            purchaseState = .cancelled
        } catch {
            if await refreshIfPurchaseStorefrontChanged(
                storefrontID, revision: revision, rejected: rejectedStorefront.load(ordering: .relaxed)
            ) {
                purchaseState = .cancelled
            } else {
                purchaseState = .failed("Не удалось завершить покупку. Попробуйте ещё раз.")
            }
        }
    }

    func restore() async {
        guard purchaseState != .purchasing, purchaseState != .restoring else { return }
        let wasPending = purchaseState == .pending
        restoreError = nil
        purchaseState = .restoring

        do {
            try await StoreKit.AppStore.sync()
            let restored = await refreshAccess()
            if restored == .purchased {
                purchaseState = .idle
            } else if Task.isCancelled {
                purchaseState = restoreStatus(after: .cancelled, wasPending: wasPending)
            } else {
                purchaseState = wasPending ? .pending : .nothingToRestore
            }
        } catch StoreKitError.userCancelled {
            purchaseState = restoreStatus(after: .cancelled, wasPending: wasPending)
        } catch is CancellationError {
            purchaseState = restoreStatus(after: .cancelled, wasPending: wasPending)
        } catch {
            restoreError = "Не удалось восстановить покупки. Попробуйте ещё раз."
            purchaseState = restoreStatus(after: .idle, wasPending: wasPending)
        }
    }

    private func restoreStatus(after failure: PurchaseState, wasPending: Bool) -> PurchaseState {
        guard wasPending else { return failure }

        return access == .purchased ? .idle : .pending
    }

    @discardableResult
    private func process(_ result: VerificationResult<Transaction>) async -> Bool {
        guard case let .verified(transaction) = result,
              transaction.productID == Self.productID,
              transaction.productType == .nonConsumable
        else { return false }

        accessRevision += 1

        if transaction.revocationDate == nil {
            // The verified result grants access before finish, even if an entitlement read is still catching up.
            entitlementIDs.insert(transaction.id)
            access = .purchased
            if purchaseState == .pending {
                purchaseState = .idle
            }
        } else {
            if entitlementIDs.remove(transaction.id) != nil, entitlementIDs.isEmpty {
                access = Access.resolve(hasEntitlement: false, storefront: storefront?.countryCode, hasRevocation: true)
            }
            guard await refreshAccess() != .checking else { return false }
        }
        await transaction.finish()

        return true
    }

    @discardableResult
    private func refreshIfPurchaseStorefrontChanged(_ pricedID: String, revision: Int, rejected: Bool) async -> Bool {
        let current = await Storefront.current
        guard rejected || current?.id != pricedID || revision != storefrontRevision else { return false }
        await refreshAfterPurchaseStorefrontChange(revision)

        return true
    }

    private func refreshAfterPurchaseStorefrontChange(_ revision: Int) async {
        if revision == storefrontRevision {
            await storefrontChanged()
        } else {
            await refreshAccess()
            await loadProduct()
        }
    }

    private func storefrontChanged() async {
        accessRevision += 1
        storefrontRevision += 1
        let reload = productState == .available || productState == .unavailable
        if reload {
            product = nil
            productStorefrontID = nil
            productState = .idle
        }

        await refreshAccess()
        if reload {
            await loadProduct()
        }
    }
}
