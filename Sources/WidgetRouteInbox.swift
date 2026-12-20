import Foundation
import Observation

/// Retains navigation from scene URLs and notifications until SwiftUI can handle it.
@MainActor
@Observable
final class WidgetRouteInbox {
    static let shared = WidgetRouteInbox()
    private(set) var pending: WidgetRoute?
    private(set) var pendingHealth: HealthLink?
    private(set) var pendingMilestone: MilestoneRoute?
    private let milestonesEnabled: Bool

    init(milestonesEnabled: Bool = MilestoneFeature.isEnabled) {
        self.milestonesEnabled = milestonesEnabled
    }

    func receive(_ url: URL) {
        if let link = HealthLink(url: url) {
            receive(link)
            return
        }
        guard let route = WidgetRoute(url: url) else { return }
        receive(route)
    }

    func receive(_ link: HealthLink) {
        pending = nil
        pendingMilestone = nil
        pendingHealth = link
    }

    func receive(_ route: WidgetRoute) {
        // Navigation follows the latest user request while startup is in flight.
        pendingHealth = nil
        pendingMilestone = nil
        pending = route
    }

    func receive(_ route: MilestoneRoute) {
        guard milestonesEnabled else { return }
        pending = nil
        pendingHealth = nil
        pendingMilestone = route
    }

    func takeMilestone() -> MilestoneRoute? {
        let route = pendingMilestone
        pendingMilestone = nil

        return route
    }

    func take() -> WidgetRoute? {
        let route = pending
        pending = nil
        return route
    }

    func clearHealth() {
        pendingHealth = nil
    }
}
