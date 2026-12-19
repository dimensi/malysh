import Foundation

public struct HealthProjection: Sendable {
    public enum Attention: Equatable, Sendable {
        case postVisit(HealthRecord)
        case imminent(HealthRecord)
        case booking(HealthPlanItem)
        case upcoming(HealthRecord)
    }

    public let plan: [HealthRecord]
    public let planItems: [HealthPlanItem]
    public let visiblePlanItems: [HealthPlanItem]
    public let calendar: String?
    let calendarMode: HealthCalendarMode
    public let scheduleSources: [HealthSchedule.Source]
    public let visits: [HealthRecord]
    public let facts: [HealthRecord]
    public let facilities: [HealthRecord]
    public let completedKeys: Set<String>
    let explicitlyDeferredKeys: Set<String>
    public let attention: [Attention]
    public let conflicts: Set<UUID>
    private let completedKeysByVisit: [UUID: Set<String>]
    public var today: Attention? {
        attention.first
    }

    public var conflict: Bool {
        !conflicts.isEmpty
    }

    public init(
        baby: Baby, records: [HealthRecord], now: Date = Date(),
        timeZone: TimeZone = .current, schedule: HealthSchedule? = .russian
    ) {
        let ordered = records.filter { $0.babyID == baby.id }.sorted(by: Self.newer)
        var seenIDs: Set<UUID> = []
        let current = ordered.filter { seenIDs.insert($0.id).inserted }
        calendar = current.compactMap { record -> String? in
            guard case let .calendar(value) = record.body else { return nil }
            return value
        }.first

        let today = CivilDay(date: now, timeZone: timeZone)
        let mode = calendar.map { HealthCalendarMode(rawValue: $0) ?? .off } ?? .russian
        calendarMode = mode
        let ruSchedule = mode == .off ? nil : schedule
        scheduleSources = ruSchedule?.sources ?? []
        let virtual = ruSchedule?.plan(for: baby, today: today, allAges: mode == .russianAllAges) ?? []
        let individualFacts = current.compactMap { record -> HealthFact? in
            guard case let .fact(fact) = record.body else { return nil }
            return fact
        }
        let optionalVaccineItems = Self.optionalCourseItems(current: current, facts: individualFacts, baby: baby,
                                                            today: today)
        let automaticOptional = Dictionary(
            optionalVaccineItems.map { ($0.key, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var planKeys: Set<String> = []
        plan = current.filter {
            guard case let .plan(item) = $0.body, !item.isReferenceOnly else { return false }
            if item.vaccineDose != nil || item.key.hasPrefix("optional-vaccine:"),
               !Self.keepsOptionalDosePlanItem(item, automatic: automaticOptional)
            {
                return false
            }
            return planKeys.insert(item.key).inserted
        }
        let overrides = plan.compactMap { record -> HealthPlanItem? in
            guard case let .plan(item) = record.body else { return nil }
            return item
        }
        planItems = (overrides + (virtual + optionalVaccineItems).filter { !planKeys.contains($0.key) }).sorted {
            let left = $0.recommended?.healthDate ?? .distantFuture
            let right = $1.recommended?.healthDate ?? .distantFuture
            return left != right ? left < right : $0.key < $1.key
        }

        let factEntries = current.compactMap { record -> (record: HealthRecord, fact: HealthFact)? in
            guard case let .fact(fact) = record.body else { return nil }
            return (record, fact)
        }.sorted {
            let left = $0.fact.day.healthDate ?? .distantPast
            let right = $1.fact.day.healthDate ?? .distantPast
            return left != right ? left > right : Self.newer($0.record, $1.record)
        }
        facts = factEntries.map(\.record)
        let indexes = Self.doseIndexes(factEntries)
        let completed = Set(indexes.facts.keys)
        completedKeys = completed
        completedKeysByVisit = indexes.visits
        let visitEntries = Self.projectedVisits(current, completedKeysByVisit: indexes.visits)
        visits = visitEntries.map(\.record)
        visiblePlanItems = Self.visibleItems(planItems, mode: mode, today: today, records: current,
                                             keys: (overrides: planKeys, completed: completed))
        facilities = current.filter {
            if case .facility = $0.body {
                return true
            }
            return false
        }

        let active = visitEntries.filter { $0.visit.status.hasScheduledTime && $0.visit.end > now }
        let booked = Set(visitEntries.filter {
            $0.visit.status.hasScheduledTime || $0.visit.status == .awaiting
        }.flatMap { $0.visit.items.map(\.key) })
        let postVisit = visitEntries.filter {
            let visit = $0.visit
            return (visit.status == .awaiting || (visit.status.hasScheduledTime && visit.end <= now))
                && (visit.snoozeUntil ?? .distantPast) <= now
        }.map { Attention.postVisit($0.record) }

        let day = today.healthDate ?? now
        let bookingHorizon = CivilDay.healthCalendar.date(byAdding: .day, value: 30, to: day) ?? day
        let deferredOverrides = overrides.filter { $0.disposition == .deferred && $0.recommended != nil }
        // Compare overrides with the unfiltered default so changing age ranges cannot create a new deferral.
        let baseline = (deferredOverrides.isEmpty || mode == .russianAllAges
            ? virtual
            : schedule?.plan(for: baby, today: today, allAges: true) ?? []) + optionalVaccineItems
        let virtualDates = baseline.reduce(into: [String: CivilDay]()) { $0[$1.key] = $1.recommended }
        let deferred = Set(deferredOverrides.filter {
            $0.recommended != virtualDates[$0.key]
        }.map(\.key))
        explicitlyDeferredKeys = deferred
        let booking = planItems.filter {
            let explicitlyDeferred = deferred.contains($0.key)
            guard $0.isAutomaticBookingCandidate || explicitlyDeferred, $0.condition == nil, $0.approximate != true,
                  !completed.contains($0.key), !booked.contains($0.key),
                  let reference = $0.recommended, let referenceDate = reference.healthDate
            else { return false }

            if $0.yearWindow == true, !explicitlyDeferred {
                return reference.year == today.year && referenceDate <= bookingHorizon
            }
            let end = explicitlyDeferred ? referenceDate : ($0.recommendedUntil?.healthDate ?? referenceDate)
            return referenceDate <= bookingHorizon && end >= day
        }.map(Attention.booking)

        let imminentUntil = now.addingTimeInterval(24 * 60 * 60)
        let imminent = active.filter { $0.visit.start <= imminentUntil }.map { Attention.imminent($0.record) }
        let upcoming = active.filter {
            $0.visit.start > imminentUntil
                && (CivilDay(date: $0.visit.start, timeZone: timeZone).healthDate ?? .distantFuture) <= bookingHorizon
        }.map { Attention.upcoming($0.record) }
        attention = postVisit + imminent + booking + upcoming

        var conflicting = Set<UUID>(Dictionary(grouping: ordered, by: \.id).compactMap { id, variants in
            Set(variants.map(\.revision)).count > 1 ? id : nil
        })
        conflicting.formUnion(indexes.facts.values.filter { $0.count > 1 }.joined())
        conflicting.formUnion(Self.overlappingVisitIDs(active))
        conflicts = conflicting
    }

    private static func optionalCourseItems(
        current: [HealthRecord], facts: [HealthFact], baby: Baby, today: CivilDay
    ) -> [HealthPlanItem] {
        var directions: Set<HealthVaccineDirection> = []
        return current.flatMap { record -> [HealthPlanItem] in
            guard case let .vaccinationCourse(course) = record.body,
                  directions.insert(course.direction).inserted, course.enabled else { return [] }
            return HealthVaccinationScheduleEngine.evaluate(
                course: course, baby: baby, facts: facts, today: today
            ).items.filter { $0.approximate != true }
        }
    }

    private static func keepsOptionalDosePlanItem(
        _ item: HealthPlanItem, automatic: [String: HealthPlanItem]
    ) -> Bool {
        guard let latest = automatic[item.key], latest.vaccineDose == item.vaccineDose else { return false }
        if item.disposition == .exempt || item.disposition == .notApplicable {
            return true
        }
        guard let proposed = item.recommended?.healthDate, let earliest = latest.recommended?.healthDate,
              proposed >= earliest,
              (latest.recommendedUntil?.healthDate).map({ proposed <= $0 }) ?? true else { return false }
        if let end = item.recommendedUntil?.healthDate {
            guard end >= proposed,
                  (latest.recommendedUntil?.healthDate).map({ end <= $0 }) ?? true else { return false }
        }
        return true
    }

    /// Which records confirm each plan key, and which visit owns which tracked keys.
    private static func doseIndexes(
        _ entries: [(record: HealthRecord, fact: HealthFact)]
    ) -> (facts: [String: Set<UUID>], visits: [UUID: Set<String>]) {
        var factsByKey: [String: Set<UUID>] = [:]
        var keysByVisit: [UUID: Set<String>] = [:]
        for entry in entries {
            let tracked = entry.fact.items.filter { !$0.isReferenceOnly }
            if let visitID = entry.fact.visitID {
                keysByVisit[visitID, default: []].formUnion(tracked.map(\.key))
            }
            for item in tracked {
                factsByKey[item.key, default: []].insert(entry.record.id)
            }
        }
        return (factsByKey, keysByVisit)
    }

    private static func linkedPlanKeys(in records: [HealthRecord]) -> Set<String> {
        records.reduce(into: []) { keys, record in
            switch record.body {
            case let .fact(fact): keys.formUnion(fact.items.map(\.key))
            case let .visit(visit): keys.formUnion(visit.items.map(\.key))
            default: break
            }
        }
    }

    private static func visibleItems(
        _ items: [HealthPlanItem], mode: HealthCalendarMode, today: CivilDay, records: [HealthRecord],
        keys: (overrides: Set<String>, completed: Set<String>)
    ) -> [HealthPlanItem] {
        let calendar = CivilDay.healthCalendar
        guard mode == .russian, let day = today.healthDate,
              let windowEnd = calendar.date(byAdding: .month, value: 3, to: day),
              let yearEnd = calendar.date(byAdding: .year, value: 1, to: day)
        else { return items }

        let pending = items.filter {
            $0.vaccineDose == nil && $0.isAutomaticBookingCandidate && $0.condition == nil && $0.approximate != true
                && !keys.overrides.contains($0.key) && !keys.completed.contains($0.key)
        }
        let hasNearbyStage = pending.contains {
            guard let start = $0.recommended?.healthDate else { return false }
            return start >= day && start <= windowEnd
        }
        let nextStageDay: Date? = if hasNearbyStage {
            nil
        } else {
            pending.lazy.compactMap { $0.recommended?.healthDate }.first { $0 > windowEnd && $0 <= yearEnd }
        }

        let retainedKeys = keys.overrides.union(linkedPlanKeys(in: records))
        return items.filter { item in
            if item.vaccineDose != nil || retainedKeys.contains(item.key) {
                return true
            }
            guard let start = item.recommended?.healthDate else { return true }
            return start <= windowEnd || start == nextStageDay
        }
    }

    func planItem(for key: String) -> HealthPlanItem? {
        if let item = planItems.first(where: { $0.key == key }) {
            return item
        }

        // Snapshots remain navigable without reintroducing them into the automatic plan.
        for record in visits + facts {
            let items: [HealthPlanItem] = switch record.body {
            case let .visit(visit): visit.items
            case let .fact(fact): fact.items
            default: []
            }
            if let item = items.first(where: { $0.key == key }) {
                return item
            }
        }

        return nil
    }

    private static func projectedVisits(
        _ records: [HealthRecord], completedKeysByVisit: [UUID: Set<String>]
    ) -> [(record: HealthRecord, visit: MedicalVisit)] {
        records.compactMap { record -> (record: HealthRecord, visit: MedicalVisit)? in
            guard case var .visit(visit) = record.body else { return nil }
            guard visit.status == .completed || visit.status == .partial else { return (record, visit) }

            visit.status = visit.confirmedStatus(completedItemKeys: completedKeysByVisit[record.id] ?? [])
            var projected = record
            projected.body = .visit(visit)
            return (projected, visit)
        }.sorted {
            $0.visit.start != $1.visit.start ? $0.visit.start < $1.visit.start : Self.newer($0.record, $1.record)
        }
    }

    private static func overlappingVisitIDs(_ visits: [(record: HealthRecord, visit: MedicalVisit)]) -> Set<UUID> {
        var overlapping: Set<UUID> = []
        var latestEnd: (date: Date, id: UUID)?
        for entry in visits {
            let end = entry.visit.end
            if let latestEnd {
                if entry.visit.start < latestEnd.date {
                    overlapping.insert(latestEnd.id)
                    overlapping.insert(entry.record.id)
                }
                if end <= latestEnd.date {
                    continue
                }
            }
            latestEnd = (end, entry.record.id)
        }

        return overlapping
    }

    /// Only explicitly linked fact items complete visit items, even if their titles match.
    public func completedItemKeys(for visitID: UUID) -> Set<String> {
        completedKeysByVisit[visitID] ?? []
    }

    private static func newer(_ left: HealthRecord, _ right: HealthRecord) -> Bool {
        if left.modifiedAt != right.modifiedAt {
            return left.modifiedAt > right.modifiedAt
        }
        if left.id != right.id {
            return left.id.uuidString < right.id.uuidString
        }
        return left.revision.uuidString < right.revision.uuidString
    }
}

extension HealthPlanItem {
    var isAutomaticBookingCandidate: Bool {
        // The newborn checkup specifies an age window, not an appointment at birth.
        disposition == .normal && key != "doctor-pediatrician-0m"
    }
}
