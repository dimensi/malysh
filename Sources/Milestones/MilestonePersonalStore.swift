import Foundation

struct MilestoneViewerID: Codable, Hashable, Sendable {
    let rawValue: String
}

struct MilestonePersonalState: Codable, Equatable, Sendable {
    let viewedAt: Date?
    let offeredNotificationAt: Date?
}

@MainActor
protocol MilestonePersonalStoring {
    func state(for id: MilestoneID, viewer: MilestoneViewerID) -> MilestonePersonalState
    func markViewed(_ id: MilestoneID, viewer: MilestoneViewerID, at: Date)
    func markNotificationOffered(_ id: MilestoneID, viewer: MilestoneViewerID, at: Date)
}

@MainActor
final class MilestonePersonalStore: MilestonePersonalStoring {
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func state(for id: MilestoneID, viewer: MilestoneViewerID) -> MilestonePersonalState {
        let dates = defaults.dictionary(forKey: key(for: id, viewer: viewer))
        return MilestonePersonalState(
            viewedAt: dates?["viewedAt"] as? Date,
            offeredNotificationAt: dates?["offeredNotificationAt"] as? Date
        )
    }

    func markViewed(_ id: MilestoneID, viewer: MilestoneViewerID, at: Date) {
        record(at, field: "viewedAt", key: key(for: id, viewer: viewer))
    }

    func markNotificationOffered(_ id: MilestoneID, viewer: MilestoneViewerID, at: Date) {
        record(at, field: "offeredNotificationAt", key: key(for: id, viewer: viewer))
    }

    private func record(_ date: Date, field: String, key: String) {
        var dates = defaults.dictionary(forKey: key) ?? [:]
        guard dates[field] == nil else { return }
        dates[field] = date
        defaults.set(dates, forKey: key)
    }

    private func key(for id: MilestoneID, viewer: MilestoneViewerID) -> String {
        "milestones.personal.\(id.babyID.uuidString).\(id.kind.rawValue).\(viewer.rawValue)"
    }
}
