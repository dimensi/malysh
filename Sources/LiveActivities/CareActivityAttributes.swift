import ActivityKit
import Foundation

struct CareActivityAttributes: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        var kind: EventKind
        var start: Date
        var side: BreastSide?
        var babyName: String
        var end: Date?
        var modifiedAt: Date?
        var removed: Bool?
        var deleted: Bool?
        /// The card exists only through the relay push, before the canonical
        /// CloudKit import writes its row; the switch-side control waits for it.
        var pending: Bool?
        /// Accumulated breast-feeding seconds per side and the current side's
        /// start; nil on legacy cards that predate the duration relay.
        var leftSeconds: Double?
        var rightSeconds: Double?
        var sideStartedAt: Date?
        var relayDeliveryID: String?
        var relayTransition: String?
        // Scalars only: an unbounded interval history does not belong in ActivityKit content.
        var sleepTimerOrigin: Date?
        var sleepPauseStartedAt: Date?
        var sleepFixedSeconds: Double?
        var sleepRevision: UUID?
        var sharedSleepBinding: String?
        var allowsSleepPause: Bool?

        var withoutRelayDelivery: Self {
            var content = self
            content.relayDeliveryID = nil
            content.relayTransition = nil
            return content
        }
    }

    let eventID: UUID
    let babyID: UUID
    let partnerPush: Bool?
    let relayStartID: String?

    init(eventID: UUID, babyID: UUID, partnerPush: Bool? = nil, relayStartID: String? = nil) {
        self.eventID = eventID
        self.babyID = babyID
        self.partnerPush = partnerPush
        self.relayStartID = relayStartID
    }
}
