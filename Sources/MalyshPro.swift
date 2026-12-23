import Observation
import StoreKit
import Synchronization
#if DEBUG
    import SwiftUI
#endif

@MainActor
@Observable
final class MalyshPro {
    enum Access: Equatable, Sendable {
        case free, checking, purchased, locked, revoked

        var allowsAutomation: Bool {
            self == .free || self == .purchased
        }

        var allowsHealth: Bool {
            self == .free || self == .purchased
        }

        static func resolve(hasEntitlement: Bool, hasRevocation: Bool) -> Self {
            if hasEntitlement {
                return .purchased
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

    // Re-enable only after the Paid Apps Agreement and sandbox purchase are verified.
    static let shared = MalyshPro(monetizationEnabled: false, useDebugMode: true)
    let monetizationEnabled: Bool
    nonisolated static let productID = "dev.dimensi.malysh.pro"

    var showsShortcutPaywall = false

    var access: Access {
        #if DEBUG
            debugMode.access ?? (monetizationEnabled ? storeKitAccess : .free)
        #else
            monetizationEnabled ? storeKitAccess : .free
        #endif
    }

    var isSimulatingLocked: Bool {
        #if DEBUG
            debugMode == .locked
        #else
            false
        #endif
    }

    private var storeKitAccess: Access = .checking {
        didSet {
            #if DEBUG
                guard debugMode == .storeKit else { return }
            #endif
            notifyAccessLoss(from: oldValue)
        }
    }

    private func notifyAccessLoss(from previous: Access) {
        if previous.allowsAutomation, !access.allowsAutomation {
            automationAccessDidEnd?()
        }
    }

    #if DEBUG
        enum DebugMode: String, CaseIterable {
            case storeKit, locked, unlocked

            var access: Access? {
                switch self {
                case .storeKit: nil
                case .locked: .locked
                case .unlocked: .purchased
                }
            }

            var title: String {
                switch self {
                case .storeKit: String(localized: "StoreKit")
                case .locked: String(localized: "Без покупки")
                case .unlocked: String(localized: "С доступом")
                }
            }
        }

        static let showsDebugPicker = Bundle.main.bundleIdentifier?.hasSuffix(".dev") == true
        private static let debugModeKey = "diary.pro.mode"
        private(set) var debugMode: DebugMode = .storeKit

        func setDebugMode(_ mode: DebugMode) {
            guard monetizationEnabled, Self.showsDebugPicker, debugMode != mode else { return }
            let previous = access
            debugMode = mode
            UserDefaults.standard.set(mode.rawValue, forKey: Self.debugModeKey)
            notifyAccessLoss(from: previous)
            if mode == .storeKit {
                _ = entitlementCheck()
            }
        }
    #endif

    private(set) var product: Product?
    private(set) var productStorefrontID: String?
    private(set) var productState: ProductState = .idle
    private(set) var purchaseState: PurchaseState = .idle
    private(set) var restoreError: String?

    @ObservationIgnored var automationAccessDidEnd: (() -> Void)?
    @ObservationIgnored private var transactionListener: Task<Void, Never>?
    @ObservationIgnored private var storefrontListener: Task<Void, Never>?
    @ObservationIgnored private var entitlementIDs: Set<UInt64> = []
    @ObservationIgnored private var productLoad: Task<Void, Never>?
    @ObservationIgnored private var sessionCheck: Task<Void, Never>?
    @ObservationIgnored private var accessRevision = 0
    @ObservationIgnored private var readNumber = 0
    @ObservationIgnored private var appliedRead = 0
    @ObservationIgnored private var storefrontRevision = 0

    init(monetizationEnabled: Bool, useDebugMode: Bool = false) {
        self.monetizationEnabled = monetizationEnabled
        #if DEBUG
            if useDebugMode, ProcessInfo.processInfo.environment["MALYSH_STOREKIT_TESTS"] != "1" {
                let arguments = ProcessInfo.processInfo.arguments
                if arguments.contains("--ui-testing") {
                    if arguments.contains("--pro-locked") {
                        debugMode = .locked
                    } else if arguments.contains("--pro-unlocked") {
                        debugMode = .unlocked
                    }
                } else if monetizationEnabled, Self.showsDebugPicker,
                          let saved = UserDefaults.standard.string(forKey: Self.debugModeKey)
                {
                    debugMode = DebugMode(rawValue: saved) ?? .storeKit
                }
            }
        #endif
        guard monetizationEnabled else { return }
        // Register updates early: StoreKit also delivers unfinished transactions on launch.
        let transactions = StoreKit.Transaction.updates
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
        sessionCheck?.cancel()
    }

    func sessionAccess() async -> Access {
        guard !Task.isCancelled else { return .checking }
        #if DEBUG
            if let simulated = debugMode.access {
                return simulated
            }
        #endif
        guard monetizationEnabled else { return access }
        if let sessionCheck {
            await sessionCheck.value
        } else if access == .checking {
            await entitlementCheck().value
        }
        return Task.isCancelled ? .checking : access
    }

    @discardableResult
    func refreshAccess() async -> Access {
        guard !Task.isCancelled else { return .checking }
        #if DEBUG
            if let simulated = debugMode.access {
                return simulated
            }
        #endif
        guard monetizationEnabled else { return access }
        await entitlementCheck().value
        return Task.isCancelled ? .checking : access
    }

    private func entitlementCheck() -> Task<Void, Never> {
        if let sessionCheck {
            return sessionCheck
        }
        // Waiters can cancel without cancelling the check for the rest of the session.
        let task = Task { [weak self] in
            await self?.refreshStoreKitAccess()
            self?.sessionCheck = nil
        }
        sessionCheck = task
        return task
    }

    @discardableResult
    private func refreshStoreKitAccess() async -> Access {
        while !Task.isCancelled {
            let revision = accessRevision
            readNumber += 1
            let read = readNumber

            var ids: Set<UInt64> = []
            for await result in StoreKit.Transaction.currentEntitlements(for: Self.productID) {
                if case let .verified(transaction) = result,
                   transaction.productType == .nonConsumable,
                   transaction.revocationDate == nil
                {
                    ids.insert(transaction.id)
                }
            }

            var revoked = false
            if ids.isEmpty, case let .verified(latest)? = await StoreKit.Transaction.latest(for: Self.productID),
               latest.productType == .nonConsumable
            {
                revoked = latest.revocationDate != nil
            }
            if Task.isCancelled {
                break
            }
            // An update may have arrived during the read, or a newer read already published.
            guard revision == accessRevision else { continue }
            guard read > appliedRead else { return storeKitAccess }

            appliedRead = read
            entitlementIDs = ids
            storeKitAccess = Access.resolve(
                hasEntitlement: !ids.isEmpty,
                hasRevocation: revoked
            )
            if storeKitAccess == .purchased, purchaseState == .pending {
                purchaseState = .idle
            }

            return storeKitAccess
        }

        return .checking
    }

    func loadProduct() async {
        guard monetizationEnabled else { return }
        #if DEBUG
            guard debugMode == .storeKit else { return }
        #endif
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
        guard monetizationEnabled else { return }
        #if DEBUG
            guard debugMode == .storeKit else { return }
        #endif
        guard purchaseState != .purchasing, purchaseState != .restoring, let product,
              let productStorefrontID,
              expectedStorefrontID == nil || expectedStorefrontID == productStorefrontID else { return }
        purchaseState = .purchasing
        let revision = storefrontRevision

        let currentAccess = await refreshAccess()
        let currentStorefront = await Storefront.current
        if currentStorefront?.id != productStorefrontID || revision != storefrontRevision {
            await refreshAfterPurchaseStorefrontChange(revision)
            purchaseState = .cancelled
            return
        }
        #if DEBUG
            guard debugMode == .storeKit else {
                purchaseState = .idle
                return
            }
        #endif
        guard !currentAccess.allowsAutomation, !storeKitAccess.allowsAutomation, !Task.isCancelled else {
            purchaseState = .idle
            return
        }

        await confirmPurchase(product, storefrontID: productStorefrontID, revision: revision)
    }

    private func confirmPurchase(_ product: Product, storefrontID: String, revision: Int) async {
        // StoreKit can switch storefronts while the confirmation is open; never accept a different price.
        let rejectedStorefront = Atomic(false)
        let sameStorefront: @Sendable (Storefront) -> Bool = { storefront in
            let matches = storefront.id == storefrontID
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
                    purchaseState = .failed(String(localized: "Не удалось подтвердить покупку."))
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
                purchaseState = .failed(String(localized: "Не удалось завершить покупку."))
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
                purchaseState = .failed(String(localized: "Не удалось завершить покупку. Попробуйте ещё раз."))
            }
        }
    }

    func restore() async {
        guard monetizationEnabled else { return }
        #if DEBUG
            guard debugMode == .storeKit else { return }
        #endif
        guard purchaseState != .purchasing, purchaseState != .restoring else { return }
        let wasPending = purchaseState == .pending
        restoreError = nil
        purchaseState = .restoring

        do {
            try await StoreKit.AppStore.sync()
            let restored = await refreshStoreKitAccess()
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
            restoreError = String(localized: "Не удалось восстановить покупки. Попробуйте ещё раз.")
            purchaseState = restoreStatus(after: .idle, wasPending: wasPending)
        }
    }

    private func restoreStatus(after failure: PurchaseState, wasPending: Bool) -> PurchaseState {
        guard wasPending else { return failure }

        return storeKitAccess == .purchased ? .idle : .pending
    }

    @discardableResult
    private func process(_ result: VerificationResult<StoreKit.Transaction>) async -> Bool {
        guard case let .verified(transaction) = result,
              transaction.productID == Self.productID,
              transaction.productType == .nonConsumable
        else { return false }

        accessRevision += 1

        if transaction.revocationDate == nil {
            // The verified result grants access before finish, even if an entitlement read is still catching up.
            entitlementIDs.insert(transaction.id)
            storeKitAccess = .purchased
            if purchaseState == .pending {
                purchaseState = .idle
            }
        } else {
            if entitlementIDs.remove(transaction.id) != nil, entitlementIDs.isEmpty {
                storeKitAccess = .revoked
            }
            guard await refreshStoreKitAccess() != .checking else { return false }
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
            await loadProduct()
        }
    }

    private func storefrontChanged() async {
        storefrontRevision += 1
        let reload = productState == .available || productState == .unavailable
        if reload {
            product = nil
            productStorefrontID = nil
            productState = .idle
        }

        if reload {
            await loadProduct()
        }
    }
}

#if DEBUG
    @MainActor
    struct MalyshProDebugPicker: View {
        var body: some View {
            if MalyshPro.showsDebugPicker {
                let pro = MalyshPro.shared
                Picker("Малыш Про", selection: Binding(get: { pro.debugMode }, set: pro.setDebugMode)) {
                    ForEach(MalyshPro.DebugMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .accessibilityIdentifier("diary.pro.mode")
            }
        }
    }
#endif
