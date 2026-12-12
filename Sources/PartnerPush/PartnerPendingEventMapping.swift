import Foundation

extension PartnerPendingEvent {
    /// Maps a cached push event into the domain model for the projection before
    /// the CloudKit import writes its row. Unknown kinds, deleted events and a
    /// non-positive start return nil; the import stays the source of truth.
    func careEvent(now _: Date = Date()) -> CareEvent? {
        guard deleted != true, start > 0, let kind = EventKind(rawValue: kind) else { return nil }

        let startDate = date(start)
        // Point events always end at their start; timers keep the pushed end.
        let endDate = switch kind {
        case .bottle, .diaper: startDate
        case .sleep, .breast: end.map(date)
        }
        let modifiedAt = occurredAt > 0 ? date(occurredAt) : startDate

        return CareEvent(
            id: eventID,
            babyID: diaryID,
            kind: kind,
            start: startDate,
            end: endDate,
            createdAt: startDate,
            modifiedAt: modifiedAt,
            side: side.flatMap(BreastSide.init(rawValue:)) ?? .left,
            sideStartedAt: sideStartedAt.map(date),
            leftSeconds: leftSeconds ?? 0,
            rightSeconds: rightSeconds ?? 0,
            volumeML: min(max(volumeML ?? 60, 1), 2000),
            bottleType: bottleType.flatMap(BottleType.init(rawValue:)) ?? .formula,
            diaperType: diaperType.flatMap(DiaperType.init(rawValue:)) ?? .wet,
            note: ""
        )
    }

    /// Builds a pending event from a domain event, for the Live Activity card
    /// writer that mirrors partner cards into the shared cache when the alert
    /// push never reached the extension. `occurredAt` follows `modifiedAt`; the
    /// actor is unknown at this boundary.
    static func from(_ event: CareEvent) -> PartnerPendingEvent {
        let timer = event.kind == .sleep || event.kind == .breast
        let breast = event.kind == .breast
        return PartnerPendingEvent(
            eventID: event.id,
            diaryID: event.babyID,
            kind: event.kind.rawValue,
            start: milliseconds(event.start),
            end: timer ? event.end.map(milliseconds) : nil,
            side: breast ? event.side.rawValue : nil,
            bottleType: event.kind == .bottle ? event.bottleType.rawValue : nil,
            volumeML: event.kind == .bottle ? event.volumeML : nil,
            diaperType: event.kind == .diaper ? event.diaperType.rawValue : nil,
            actorRole: nil,
            leftSeconds: breast ? event.leftSeconds : nil,
            rightSeconds: breast ? event.rightSeconds : nil,
            sideStartedAt: breast ? event.sideStartedAt.map(milliseconds) : nil,
            occurredAt: milliseconds(event.modifiedAt),
            receivedAt: Date()
        )
    }
}

private func date(_ milliseconds: Int64) -> Date {
    Date(timeIntervalSince1970: Double(milliseconds) / 1000)
}

private func milliseconds(_ date: Date) -> Int64 {
    Int64(date.timeIntervalSince1970 * 1000)
}
