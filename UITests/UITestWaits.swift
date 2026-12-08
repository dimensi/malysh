import XCTest

extension XCUIElement {
    /// Polls the accessibility tree faster than XCTest's one-second expectation cadence.
    @discardableResult
    func waitUntilExists(timeout: TimeInterval = 5) -> Bool {
        waitUntil(timeout: timeout) { $0.exists }
    }

    @discardableResult
    func waitUntilGone(timeout: TimeInterval = 5) -> Bool {
        waitUntil(timeout: timeout) { !$0.exists }
    }

    @discardableResult
    func waitUntilHittable(timeout: TimeInterval = 5) -> Bool {
        waitUntil(timeout: timeout) { $0.exists && $0.isHittable }
    }

    @discardableResult
    func waitUntilEnabled(timeout: TimeInterval = 5) -> Bool {
        waitUntil(timeout: timeout) { $0.exists && $0.isEnabled }
    }

    private func waitUntil(timeout: TimeInterval, condition: (XCUIElement) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if condition(self) {
                return true
            }
            if Date() >= deadline {
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }
}
