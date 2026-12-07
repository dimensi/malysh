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
