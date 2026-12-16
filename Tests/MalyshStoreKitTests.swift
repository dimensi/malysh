@testable import Malysh
import StoreKit
import StoreKitTest
import XCTest

final class MalyshStoreKitTests: XCTestCase {
    @MainActor
    func testPurchaseRestoresWithoutProductLookupAndRefundRevokesAccess() async throws {
        // PL: cold launch and Restore must recover a purchase; a refund must close access without a relaunch.
        let session = try await makeSession()
        defer { cleanUp(session) }
        let pro = MalyshPro(monetizationEnabled: true)
        await pro.restore()
        XCTAssertEqual(pro.purchaseState, .nothingToRestore)

        await pro.loadProduct()
        let product = try XCTUnwrap(pro.product)
        let storefront = try XCTUnwrap(pro.productStorefrontID)
        XCTAssertEqual(product.type, .nonConsumable)
        XCTAssertTrue(product.isFamilyShareable)
        XCTAssertFalse(product.displayPrice.isEmpty)
        await pro.purchase(expectedStorefrontID: "stale-storefront")
        XCTAssertTrue(session.allTransactions().isEmpty)
        await pro.purchase(expectedStorefrontID: storefront)
        XCTAssertEqual(pro.access, .purchased)
        XCTAssertEqual(pro.purchaseState, .idle)
        for await result in Transaction.unfinished where result.unsafePayloadValue.productID == MalyshPro.productID {
            XCTFail("Purchase was granted but not finished")
        }

        let cold = MalyshPro(monetizationEnabled: true)
        let access = await cold.refreshAccess()
        XCTAssertEqual(access, .purchased)
        XCTAssertEqual(cold.productState, .idle)
        XCTAssertNil(cold.product)
        await cold.restore()
        XCTAssertEqual(cold.purchaseState, .idle)
        XCTAssertEqual(cold.access, .purchased)

        var accessLosses = 0
        cold.automationAccessDidEnd = { accessLosses += 1 }
        let purchase = try XCTUnwrap(session.allTransactions().first)
        try session.refundTransaction(identifier: purchase.identifier)
        try await waitForChange { cold.access == .revoked }
        let afterRefund = await cold.refreshAccess()
        XCTAssertFalse(afterRefund.allowsAutomation)
        XCTAssertEqual(accessLosses, 1)
    }

    @MainActor
    func testPurchaseErrorAndCancellationKeepAccessLocked() async throws {
        // PL: cancellation is not a purchase error, and neither state grants an entitlement.
        let session = try await makeSession()
        defer { cleanUp(session) }
        let pro = MalyshPro(monetizationEnabled: true)
        await pro.loadProduct()
        XCTAssertEqual(pro.productState, .available)

        try await session.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)
        await pro.purchase()
        XCTAssertEqual(pro.purchaseState, .cancelled)
        XCTAssertEqual(pro.access, .locked)

        try await session.setSimulatedError(.generic(.notAvailableInStorefront), forAPI: .purchase)
        await pro.purchase()
        guard case .failed = pro.purchaseState else {
            XCTFail("Expected a purchase failure, got \(pro.purchaseState)")
            return
        }
        XCTAssertEqual(pro.access, .locked)
        XCTAssertTrue(session.allTransactions().isEmpty)
    }

    @MainActor
    func testUnavailableProductCanBeRetriedWithoutGrantingAccess() async throws {
        // PL: a product lookup failure must not expose a price or grant access; retry must recover.
        let session = try await makeSession()
        defer { cleanUp(session) }
        let pro = MalyshPro(monetizationEnabled: true)

        try await session.setSimulatedError(
            .generic(.networkError(URLError(.notConnectedToInternet))),
            forAPI: .loadProducts
        )
        await pro.loadProduct()
        XCTAssertEqual(pro.productState, .unavailable)
        XCTAssertNil(pro.product)
        let access = await pro.refreshAccess()
        XCTAssertEqual(access, .locked)

        try await session.setSimulatedError(nil, forAPI: .loadProducts)
        let closingPaywall = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await pro.loadProduct()
        }
        await closingPaywall.value
        XCTAssertEqual(pro.productState, .available)
        await pro.loadProduct()
        XCTAssertEqual(pro.productState, .available)
        XCTAssertNotNil(pro.product)
    }

    @MainActor
    func testRussianStorefrontRequiresPurchaseAndStorefrontChangePreservesIt() async throws {
        // PL: switching to RUS must not grant access, and switching away must not remove a verified purchase.
        let session = try await makeSession()
        defer { cleanUp(session) }
        let pro = MalyshPro(monetizationEnabled: true)
        let access = await pro.refreshAccess()
        XCTAssertEqual(access, .locked)
        await pro.loadProduct()
        let initialStorefront = try XCTUnwrap(pro.productStorefrontID)

        session.storefront = "RUS"
        try await waitForChange { pro.productStorefrontID.map { $0 != initialStorefront } == true }
        let russianStorefront = await Storefront.current
        XCTAssertEqual(russianStorefront?.countryCode, "RUS")
        XCTAssertEqual(pro.access, .locked)
        XCTAssertTrue(session.allTransactions().isEmpty)
        try await pro.purchase(expectedStorefrontID: XCTUnwrap(pro.productStorefrontID))
        XCTAssertEqual(pro.access, .purchased)

        session.storefront = "USA"
        try await waitForChange { pro.productStorefrontID == initialStorefront }
        let afterChange = await pro.refreshAccess()
        XCTAssertEqual(afterChange, .purchased)
    }

    @MainActor
    func testAskToBuyGrantsAccessOnlyAfterApprovalUpdate() async throws {
        // PL: a pending request must not grant access, but later approval must without another purchase.
        let session = try await makeSession()
        defer { cleanUp(session) }
        session.askToBuyEnabled = true
        let pro = MalyshPro(monetizationEnabled: true)
        await pro.loadProduct()
        _ = try XCTUnwrap(pro.product, "The StoreKit SKU could not be associated with a current storefront")
        await pro.purchase()
        XCTAssertEqual(pro.purchaseState, .pending)
        XCTAssertEqual(pro.access, .locked)

        try await session.setSimulatedError(.generic(.userCancelled), forAPI: .appStoreSync)
        await pro.restore()
        XCTAssertEqual(pro.purchaseState, .pending)
        XCTAssertNil(pro.restoreError)
        try await session.setSimulatedError(.generic(.unknown), forAPI: .appStoreSync)
        await pro.restore()
        XCTAssertEqual(pro.purchaseState, .pending)
        XCTAssertNotNil(pro.restoreError)

        let pending = try XCTUnwrap(session.allTransactions().first)
        try session.approveAskToBuyTransaction(identifier: pending.identifier)
        try await waitForChange { pro.access == .purchased && pro.purchaseState == .idle }
    }

    @MainActor
    private func makeSession() async throws -> SKTestSession {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["MALYSH_STOREKIT_TESTS"] == "1",
            "Use the MalyshStoreKit scheme"
        )
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Malysh", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true

        // Fail before purchase or sync if the host connected to Sandbox instead of XcodeTest.
        let storefront = await Storefront.current
        let result = try await AppTransaction.shared
        guard case let .verified(transaction) = result else {
            throw StoreKitError.unknown
        }
        _ = try XCTUnwrap(
            transaction.environment == .xcode ? transaction : nil,
            "Expected verified Xcode StoreKit before purchase or sync, got \(transaction.environment)"
        )
        let products = try await Product.products(for: [MalyshPro.productID])
        _ = try XCTUnwrap(
            products.first,
            "No local StoreKit SKU (environment: \(transaction.environment), storefront: \(storefront?.countryCode ?? "nil"))"
        )
        _ = try XCTUnwrap(storefront, "Local StoreKit has no current storefront")

        return session
    }

    @MainActor
    private func cleanUp(_ session: SKTestSession) {
        session.resetToDefaultState()
        session.clearTransactions()
    }

    @MainActor
    private func waitForChange(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(condition(), "Did not receive the StoreKit update")
    }
}
