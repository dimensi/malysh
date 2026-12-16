import Foundation

extension PartnerPendingEvent {
    /// Maps a cached push event into the domain model for the projection before
    /// the CloudKit import writes its row. Unknown kinds, deleted events and a
    /// non-positive start return nil; the import stays the source of truth.
    /// A legacy push without the bottle or diaper details also returns nil: the
    /// projection stays withheld instead of fabricating a 60 ml formula feed or
    /// a wet diaper until the import writes the real row.
    func careEvent(now _: Date = Date()) -> CareEvent? {
        guard deleted != true, start > 0, let kind = EventKind(rawValue: kind) else { return nil }

        // Fields a kind never reads keep the domain defaults.
        let volume: Int
        let bottle: BottleType
        let diaper: DiaperType
        switch kind {
        case .bottle:
            guard let pushedVolume = volumeML, (1 ... 2000).contains(pushedVolume),
                  let pushedBottle = bottleType, let type = BottleType(rawValue: pushedBottle)
            else { return nil }
            volume = pushedVolume
            bottle = type
            diaper = .wet
        case .diaper:
            guard let pushedDiaper = diaperType, let type = DiaperType(rawValue: pushedDiaper) else { return nil }
            volume = 60
            bottle = .formula
            diaper = type
        case .sleep, .breast:
            volume = 60
            bottle = .formula
            diaper = .wet
        }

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
            volumeML: volume,
            bottleType: bottle,
            diaperType: diaper,
            note: "",
            excludedFromReminders: excludedFromReminders == true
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
            start: PartnerPendingEvent.milliseconds(event.start),
            end: timer ? event.end.map(PartnerPendingEvent.milliseconds) : nil,
            side: breast ? event.side.rawValue : nil,
            bottleType: event.kind == .bottle ? event.bottleType.rawValue : nil,
            volumeML: event.kind == .bottle ? event.volumeML : nil,
            diaperType: event.kind == .diaper ? event.diaperType.rawValue : nil,
            actorRole: nil,
            leftSeconds: breast ? event.leftSeconds : nil,
            rightSeconds: breast ? event.rightSeconds : nil,
            sideStartedAt: breast ? event.sideStartedAt.map(PartnerPendingEvent.milliseconds) : nil,
            occurredAt: PartnerPendingEvent.milliseconds(event.modifiedAt),
            receivedAt: Date()
        )
    }
}

private func date(_ milliseconds: Int64) -> Date {
    Date(timeIntervalSince1970: Double(milliseconds) / 1000)
}
