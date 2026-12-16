@testable import Malysh
import XCTest

final class MalyshProTests: XCTestCase {
    private struct PolicyCase {
        let entitled: Bool
        let revoked: Bool
        let expected: MalyshPro.Access
    }

    @MainActor
    func testOnlyAnActiveEntitlementGrantsAccess() async {
        // PL: a free build must work on first launch without contacting the store.
        let free = MalyshPro.shared
        XCTAssertEqual(free.access, .free)
        let session = await free.sessionAccess()
        let refreshed = await free.refreshAccess()
        XCTAssertTrue(session.allowsAutomation)
        XCTAssertTrue(session.allowsHealth)
        XCTAssertEqual(refreshed, .free)
        await free.loadProduct()
        await free.restore()
        XCTAssertEqual(free.productState, .idle)
        XCTAssertEqual(free.purchaseState, .idle)

        // PL: a missing or revoked entitlement must not grant paid access.
        let cases: [PolicyCase] = [
            .init(entitled: true, revoked: false, expected: .purchased),
            .init(entitled: true, revoked: true, expected: .purchased),
            .init(entitled: false, revoked: false, expected: .locked),
            .init(entitled: false, revoked: true, expected: .revoked),
        ]
        for entry in cases {
            let access = MalyshPro.Access.resolve(hasEntitlement: entry.entitled, hasRevocation: entry.revoked)
            XCTAssertEqual(access, entry.expected)
            XCTAssertEqual(access.allowsAutomation, entry.entitled)
            XCTAssertEqual(access.allowsHealth, entry.entitled)
        }
        XCTAssertFalse(MalyshPro.Access.checking.allowsAutomation)
        XCTAssertFalse(MalyshPro.Access.checking.allowsHealth)
    }
}
