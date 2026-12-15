@testable import Malysh
import XCTest

final class MalyshProTests: XCTestCase {
    private struct PolicyCase {
        let entitled: Bool
        let revoked: Bool
        let expected: MalyshPro.Access
    }

    @MainActor
    func testOnlyAnActiveEntitlementGrantsAccess() {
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
        }
        XCTAssertFalse(MalyshPro.Access.checking.allowsAutomation)
    }
}
