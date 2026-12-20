/// Why the app itself closed a partner Live Activity. ActivityKit reports only
/// the resulting state, so the app records its cause before ending a card and
/// the lifecycle ack can tell an app close from a user or system dismissal.
/// An activityID maps to an allowlist code; entries carry no user data.
@MainActor
enum PartnerActivityCloseCauses {
    private static var causes: [String: PartnerPushAckReason] = [:]
    private static let cap = 64

    /// The first recorded cause wins: `publish` records a specific refusal
    /// before the coordinator can end the same card with a more generic one.
    static func record(_ reason: PartnerPushAckReason, for activityID: String) {
        guard causes[activityID] == nil else { return }
        causes[activityID] = reason
        if causes.count > cap {
            for id in Array(causes.keys.prefix(causes.count - cap)) {
                causes.removeValue(forKey: id)
            }
        }
    }

    static func reason(for activityID: String) -> PartnerPushAckReason? {
        causes[activityID]
    }

    static func remove(_ activityID: String) {
        causes.removeValue(forKey: activityID)
    }
}
