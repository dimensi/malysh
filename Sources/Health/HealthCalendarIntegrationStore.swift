import CoreGraphics
import CryptoKit
import EventKit
import Foundation

struct HealthCalendarSelectionChanged: Error {}

actor HealthCalendarIntegrationStore {
    static let shared = HealthCalendarIntegrationStore()

    struct EventID: Codable, Equatable, Hashable, Sendable {
        let calendar: String
        let source: String
        let item: String
        let external: String
        let occurrence: Date?

        init(calendar: String, source: String, item: String, external: String, occurrence: Date?) {
            self.calendar = calendar
            self.source = source
            self.item = item
            self.external = external
            self.occurrence = occurrence
        }

        init?(_ event: EKEvent) {
            guard let calendar = event.calendar, let source = calendar.source else { return nil }
            self.calendar = calendar.calendarIdentifier
            self.source = source.sourceIdentifier
            item = event.calendarItemIdentifier
            external = event.calendarItemExternalIdentifier
            occurrence = event.hasRecurrenceRules || event.isDetached ? event.occurrenceDate : nil
            if event.hasRecurrenceRules || event.isDetached, occurrence == nil {
                return nil
            }
        }

        func matches(_ other: Self) -> Bool {
            calendar == other.calendar && source == other.source && occurrence == other.occurrence &&
                (item == other.item || (!external.isEmpty && external == other.external))
        }
    }

    struct Event: Equatable, Identifiable, Sendable {
        let id: EventID
        let title: String
        let calendar: String
        let location: String
        let start: Date
        let end: Date
        let calendarColor: CGColor?

        var minutes: Int {
            max(1, Int((end.timeIntervalSince(start) / 60).rounded()))
        }

        init(id: EventID, title: String, calendar: String, location: String, start: Date, end: Date) {
            self.id = id
            self.title = title
            self.calendar = calendar
            self.location = location
            self.start = start
            self.end = end
            calendarColor = nil
        }

        init?(_ event: EKEvent) {
            guard !event.isAllDay, let id = EventID(event),
                  let start = event.startDate, let end = event.endDate, end > start else { return nil }
            self.id = id
            title = event.title ?? ""
            calendar = event.calendar.title
            location = event.location ?? ""
            self.start = start
            self.end = end
            calendarColor = event.calendar.cgColor
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.title == rhs.title && lhs.calendar == rhs.calendar &&
                lhs.location == rhs.location && lhs.start == rhs.start && lhs.end == rhs.end
        }
    }

    struct CalendarChoice: Identifiable, Sendable {
        let id: String
        let title: String
        let source: String
    }

    private struct Suggestion {
        let event: Event
        let score: Int
        let distance: TimeInterval
    }

    struct Visit: Sendable {
        /// Canonical stored title used for fingerprinting the local link.
        let title: String
        /// Presentation title used when creating a new calendar copy.
        let displayTitle: String
        let doctor: String
        let facility: String
        let start: Date
        let minutes: Int
        let timeZoneID: String

        init(
            title: String, displayTitle: String? = nil, doctor: String, facility: String,
            start: Date, minutes: Int, timeZoneID: String
        ) {
            self.title = title
            self.displayTitle = displayTitle ?? title
            self.doctor = doctor
            self.facility = facility
            self.start = start
            self.minutes = minutes
            self.timeZoneID = timeZoneID
        }

        var end: Date {
            start.addingTimeInterval(TimeInterval(minutes) * 60)
        }

        var timeZone: TimeZone {
            TimeZone(identifier: timeZoneID) ?? .current
        }

        func searchInterval(days: Int) -> DateInterval? {
            var calendar = Calendar.current
            calendar.timeZone = timeZone
            let day = calendar.startOfDay(for: start)
            guard let lower = calendar.date(byAdding: .day, value: -days, to: day),
                  let upper = calendar.date(byAdding: .day, value: days + 1, to: day) else { return nil }

            return DateInterval(start: lower, end: upper)
        }
    }

    struct Link: Codable, Sendable {
        let id: EventID
        let salt: UUID
        let titleFingerprint: Data
        let visitTitleFingerprint: Data
        var calendarStart: Date
        var calendarEnd: Date
        var visitStart: Date
        var visitMinutes: Int

        init(event: Event, visit: Visit) {
            id = event.id
            salt = UUID()
            titleFingerprint = Self.fingerprint(event.title, salt: salt)
            visitTitleFingerprint = Self.fingerprint(visit.title, salt: salt)
            calendarStart = event.start
            calendarEnd = event.end
            visitStart = visit.start
            visitMinutes = visit.minutes
        }

        func titleChanged(_ event: Event) -> Bool {
            titleFingerprint != Self.fingerprint(event.title, salt: salt)
        }

        func visitTitleChanged(_ title: String) -> Bool {
            visitTitleFingerprint != Self.fingerprint(title, salt: salt)
        }

        private static func fingerprint(_ title: String, salt: UUID) -> Data {
            Data(SHA256.hash(data: Data((salt.uuidString + title).utf8)))
        }
    }

    struct Record: Codable, Sendable {
        var revision: UUID?
        var copied = false
        var link: Link?
    }

    enum Resolution: Sendable {
        case event(Event)
        case unavailable
        case ambiguous
        case revoked
    }

    struct CalendarLookup: Sendable {
        let authorization: @Sendable () -> EKAuthorizationStatus
        let candidates: @Sendable (EventID, DateInterval?) -> [Event]
    }

    private let lookup: CalendarLookup?
    private lazy var eventStore = EKEventStore()

    init(lookup: CalendarLookup? = nil) {
        self.lookup = lookup
    }

    func requestAccess() async throws -> Bool {
        if EKEventStore.authorizationStatus(for: .event) == .fullAccess {
            return true
        }

        return try await withCheckedThrowingContinuation { continuation in
            eventStore.requestFullAccessToEvents { granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        }
    }

    func calendars() -> [CalendarChoice] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }

        return eventStore.calendars(for: .event).map {
            CalendarChoice(id: $0.calendarIdentifier, title: $0.title, source: $0.source?.title ?? "")
        }
    }

    func suggestions(calendarIDs: Set<String>, days: Int, visit: Visit) throws -> [Event] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let calendars = eventStore.calendars(for: .event).filter { calendarIDs.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty, let interval = visit.searchInterval(days: days) else { return [] }

        let title = Self.words(visit.title).union(Self.words(visit.displayTitle))
        let doctor = Self.words(visit.doctor)
        let facility = Self.words(visit.facility)
        let predicate = eventStore.predicateForEvents(
            withStart: interval.start,
            end: interval.end,
            calendars: calendars
        )
        let visitDay = visit.searchInterval(days: 0)
        let events = try eventStore.events(matching: predicate).compactMap { rawEvent -> Suggestion? in
            try Task.checkCancellation()
            guard let event = Event(rawEvent) else { return nil }
            let eventTitle = Self.words(event.title)
            let eventText = eventTitle.union(Self.words(event.location))
            let distance = abs(event.start.timeIntervalSince(visit.start))
            let score = title.intersection(eventTitle).count * 4 + doctor.intersection(eventText).count * 3 +
                facility.intersection(eventText)
                .count * 2 + (visitDay.map { $0.start <= event.start && event.start < $0.end } == true ? 3 : 0)

            return Suggestion(event: event, score: score, distance: distance)
        }

        return events.sorted { $0.score != $1.score ? $0.score > $1.score : $0.distance < $1.distance }.map(\.event)
    }

    func resolve(_ id: EventID, near start: Date) -> Resolution {
        let authorization = lookup?.authorization() ?? EKEventStore.authorizationStatus(for: .event)
        guard authorization == .fullAccess else { return .revoked }
        let interval = Self.searchInterval(id, near: start)
        let candidates = lookup?.candidates(id, interval) ?? Self.eventKitCandidates(id, interval: interval,
                                                                                     store: eventStore)
        return Self.resolve(id, candidates: candidates)
    }

    private nonisolated static func searchInterval(_ id: EventID, near start: Date) -> DateInterval? {
        // Search near the last known start; match the original occurrence date below.
        let margin: TimeInterval = 30 * 24 * 60 * 60
        return id.occurrence.map { _ in
            DateInterval(
                start: start.addingTimeInterval(-margin),
                end: start.addingTimeInterval(margin)
            )
        }
    }

    private nonisolated static func resolve(_ id: EventID, candidates: [Event]) -> Resolution {
        let matches = candidates.filter { id.matches($0.id) }
        let exact = matches.filter { $0.id.item == id.item }
        let resolved = exact.isEmpty ? matches : exact
        switch resolved.count {
        case 0: return .unavailable
        case 1: return .event(resolved[0])
        default: return .ambiguous
        }
    }

    private nonisolated static func eventKitCandidates(
        _ id: EventID, interval: DateInterval?, store: EKEventStore
    ) -> [Event] {
        guard let calendar = store.calendar(withIdentifier: id.calendar),
              calendar.source?.sourceIdentifier == id.source else { return [] }

        let candidates: [EKEvent]
        if let interval {
            // A series lookup may return the first occurrence, not the one the user selected.
            let predicate = store.predicateForEvents(
                withStart: interval.start,
                end: interval.end,
                calendars: [calendar]
            )
            candidates = store.events(matching: predicate)
        } else if let exact = store.calendarItem(withIdentifier: id.item) as? EKEvent,
                  let event = Event(exact), id.matches(event.id)
        {
            return [event]
        } else if !id.external.isEmpty {
            candidates = store.calendarItems(withExternalIdentifier: id.external).compactMap { $0 as? EKEvent }
        } else {
            return []
        }

        return candidates.compactMap(Event.init)
    }

    func check(_ event: Event) throws {
        guard case let .event(current) = resolve(event.id, near: event.start),
              current == event else { throw HealthCalendarSelectionChanged() }
    }

    nonisolated static func validateCurrent(_ event: Event) throws {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            throw HealthCalendarSelectionChanged()
        }
        let store = EKEventStore()
        let interval = searchInterval(event.id, near: event.start)
        let candidates = eventKitCandidates(event.id, interval: interval, store: store)
        guard case let .event(current) = resolve(event.id, candidates: candidates),
              current == event else { throw HealthCalendarSelectionChanged() }
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    }
}
