@testable import Malysh
import XCTest

final class MalyshProTests: XCTestCase {
    private struct PolicyCase {
        let entitled: Bool
        let region: String?
        let revoked: Bool
        let expected: MalyshPro.Access
        let allows: Bool

        init(_ entitled: Bool, _ region: String?, _ revoked: Bool, _ expected: MalyshPro.Access, _ allows: Bool) {
            self.entitled = entitled
            self.region = region
            self.revoked = revoked
            self.expected = expected
            self.allows = allows
        }
    }

    @MainActor
    func testStorefrontExceptionIsNotAnEntitlementAndPurchaseTakesPrecedence() {
        // PL: revocation, an unknown storefront or the phone's language must not confer paid access.
        let cases: [PolicyCase] = [
            .init(true, "USA", false, .purchased, true),
            .init(true, "RUS", true, .purchased, true),
            .init(true, nil, false, .purchased, true),
            .init(false, "RUS", false, .regional, true),
            .init(false, "RUS", true, .regional, true),
            .init(false, "USA", true, .revoked, false),
            .init(false, "USA", false, .locked, false),
            .init(false, "RU", false, .locked, false),
            .init(false, nil, false, .locked, false),
        ]
        for entry in cases {
            let access = MalyshPro.Access.resolve(
                hasEntitlement: entry.entitled, storefront: entry.region, hasRevocation: entry.revoked
            )
            XCTAssertEqual(access, entry.expected)
            XCTAssertEqual(access.allowsAutomation, entry.allows)
        }
        XCTAssertFalse(MalyshPro.Access.checking.allowsAutomation)
    }
}
