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
    /// Full eligible plan set for linking and choice flows: all ages regardless of the home
    /// display horizon, while calendar mode `.off` still keeps the hidden calendar out.
    public let linkablePlanItems: [HealthPlanItem]
    public let calendar: String?
    let calendarMode: HealthCalendarMode
    public let scheduleSources: [HealthSchedule.Source]
    public let visits: [HealthRecord]
    public let facts: [HealthRecord]
    public let facilities: [HealthRecord]
    public let completedKeys: Set<String>
    let explicitlyDeferredKeys: Set<String>
    /// Keys of legacy full copies whose calendar fields no longer match the schedule (edited or orphaned).
    public let legacyCalendarKeys: Set<String>
    /// Keys of saved non-manual plan records that currently render as a personal or preserved override.
    public let personalizedKeys: Set<String>
    public let attention: [Attention]
    public let conflicts: Set<UUID>
    private let completedKeysByVisit: [UUID: Set<String>]
    private let baselines: [String: HealthPlanItem]
    public var today: Attention? {
        attention.first
    }

    public var conflict: Bool {
        !conflicts.isEmpty
    }

    /// The fresh schedule item a personal overlay applies to; nil when the calendar is unavailable or the key is gone.
    public func calendarBaseline(for key: String) -> HealthPlanItem? {
        baselines[key]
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
        let saved = Self.savedPlan(current, automaticOptional: automaticOptional)
        plan = saved.records
        let planKeys = saved.keys

        let ruSchedule = mode == .off ? nil : schedule
        scheduleSources = ruSchedule?.sources ?? []

        // Recommendations always come from the fresh full-ages calendar; display modes and personal
        // changes overlay it without freezing calendar-managed fields.
        let allVirtual = schedule?.plan(for: baby, today: today, allAges: true) ?? []
        let baselines = Dictionary((allVirtual + optionalVaccineItems).map { ($0.key, $0) },
                                   uniquingKeysWith: { _, second in second })
        self.baselines = baselines
        let calendarAvailable = Self.calendarAvailable(for: baby, today: today)
        let displayVirtual = Self.displayItems(mode: mode, baby: baby, today: today, schedule: schedule,
                                               extras: optionalVaccineItems)

        let resolved = Self.resolvedPlan(plan, baselines: baselines, calendarAvailable: calendarAvailable)
        personalizedKeys = resolved.personalizedKeys
        legacyCalendarKeys = resolved.legacyCalendarKeys
        planItems = Self.sortedPlanItems(resolved.items + displayVirtual.filter { !resolved.keys.contains($0.key) })
        let linkableVirtual = mode == .off ? displayVirtual : allVirtual + optionalVaccineItems
        linkablePlanItems = Self.sortedPlanItems(
            resolved.items + linkableVirtual.filter { !resolved.keys.contains($0.key) }
        )

        let bookkeeping = Self.completedBookkeeping(current)
        facts = bookkeeping.facts
        let completed = bookkeeping.completedKeys
        completedKeys = completed
        completedKeysByVisit = bookkeeping.keysByVisit
        let visitEntries = Self.projectedVisits(current, completedKeysByVisit: bookkeeping.keysByVisit)
        visits = visitEntries.map(\.record)
        let visible = Self.visibleItems(planItems, mode: mode, today: today, records: current,
                                        keys: (overrides: planKeys, completed: completed))
        visiblePlanItems = visible
        facilities = current.filter {
            if case .facility = $0.body {
                return true
            }
            return false
        }

        let active = visitEntries.filter { $0.visit.status.hasScheduledTime && $0.visit.end > now }
        let booked = Set(visitEntries.filter {
            $0.visit.status.hasScheduledTime || $0.visit.status == .awaiting
        }.flatMap { entry -> [String] in
            let visit = entry.visit
            let zone = TimeZone(identifier: visit.timeZoneID) ?? timeZone
            return visit.items.compactMap { item in
                guard item.vaccineDose != nil || item.key.hasPrefix("optional-vaccine:") else {
                    return item.key
                }
                return Self.optionalDoseIsActionable(
                    item, visible: visible, completed: completed, visitDate: visit.start, timeZone: zone
                ) ? item.key : nil
            }
        })
        let postVisit = visitEntries.filter {
            let visit = $0.visit
            return (visit.status == .awaiting || (visit.status.hasScheduledTime && visit.end <= now))
                && (visit.snoozeUntil ?? .distantPast) <= now
        }.map { Attention.postVisit($0.record) }

        let day = today.healthDate ?? now
        let bookingHorizon = CivilDay.healthCalendar.date(byAdding: .day, value: 30, to: day) ?? day
        // A deferral counts as explicit only when it moves the item away from the fresh calendar
        // baseline, so changing age ranges cannot resurrect a dateless deferral into Today.
        let deferredKeys = Set(resolved.items.filter { item in
            guard item.disposition == .deferred, item.recommended != nil else { return false }
            guard let baseline = baselines[item.key] else { return true }

            return item.recommended != baseline.recommended
        }.map(\.key))
        explicitlyDeferredKeys = deferredKeys
        let booking = planItems.filter {
            let explicitlyDeferred = deferredKeys.contains($0.key)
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
        conflicting.formUnion(bookkeeping.factIDsByKey.values.filter { $0.count > 1 }.joined())
        conflicting.formUnion(Self.overlappingVisitIDs(active))
        conflicts = conflicting
    }

    private static func sortedPlanItems(_ items: [HealthPlanItem]) -> [HealthPlanItem] {
        items.sorted {
            let left = $0.recommended?.healthDate ?? .distantFuture
            let right = $1.recommended?.healthDate ?? .distantFuture
            return left != right ? left < right : $0.key < $1.key
        }
    }

    private static func savedPlan(
        _ current: [HealthRecord], automaticOptional: [String: HealthPlanItem]
    ) -> (records: [HealthRecord], keys: Set<String>) {
        var keys: Set<String> = []
        let records = current.filter { record in
            guard case let .plan(item) = record.body, !item.isReferenceOnly else { return false }
            if item.vaccineDose != nil || item.key.hasPrefix("optional-vaccine:"),
               !keepsOptionalDosePlanItem(item, automatic: automaticOptional)
            {
                return false
            }
            return keys.insert(item.key).inserted
        }
        return (records, keys)
    }

    private static func displayItems(
        mode: HealthCalendarMode, baby: Baby, today: CivilDay, schedule: HealthSchedule?,
        extras: [HealthPlanItem]
    ) -> [HealthPlanItem] {
        let base: [HealthPlanItem] = switch mode {
        case .russian: schedule?.plan(for: baby, today: today, allAges: false) ?? []
        case .russianAllAges: schedule?.plan(for: baby, today: today, allAges: true) ?? []
        case .off: []
        }
        return base + extras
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

    private struct ResolvedPlan {
        var items: [HealthPlanItem] = []
        var keys: Set<String> = []
        var personalizedKeys: Set<String> = []
        var legacyCalendarKeys: Set<String> = []

        mutating func insert(_ item: HealthPlanItem, personalized: Bool) {
            items.append(item)
            keys.insert(item.key)
            if personalized {
                personalizedKeys.insert(item.key)
            }
        }
    }

    /// Classifies saved plan records over the fresh baseline: manual items stay as-is, personal changes
    /// overlay the dynamic calendar, and legacy full copies resolve or stay verbatim when ambiguous.
    private static func resolvedPlan(
        _ plan: [HealthRecord], baselines: [String: HealthPlanItem], calendarAvailable: Bool
    ) -> ResolvedPlan {
        var resolved = ResolvedPlan()
        for record in plan {
            guard case let .plan(item) = record.body else { continue }
            resolve(item, baselines: baselines, calendarAvailable: calendarAvailable, into: &resolved)
        }
        return resolved
    }

    private static func resolve(
        _ item: HealthPlanItem, baselines: [String: HealthPlanItem], calendarAvailable: Bool,
        into resolved: inout ResolvedPlan
    ) {
        if item.healthIsManualPlan {
            resolved.insert(item, personalized: false)
            return
        }
        if item.vaccineDose != nil || item.key.hasPrefix("optional-vaccine:") {
            // Optional-course plan snapshots are validated against the live course before projection.
            resolved.insert(item, personalized: false)
            return
        }
        // Calendar-derived records stay hidden until the birth date is confirmed and not in the future.
        guard calendarAvailable else { return }
        guard let baseline = baselines[item.key] else {
            resolveOrphan(item, into: &resolved)
            return
        }
        resolveCalendarItem(item, baseline: baseline, into: &resolved)
    }

    private static func resolveOrphan(_ item: HealthPlanItem, into resolved: inout ResolvedPlan) {
        // Orphaned by a schedule update, or an unknown key: the stored snapshot remains for display.
        // Explicit personalization is not a legacy copy and can be cleared through reset.
        resolved.insert(item, personalized: true)
        if item.personalization == nil {
            resolved.legacyCalendarKeys.insert(item.key)
        }
    }

    private static func resolveCalendarItem(
        _ item: HealthPlanItem, baseline: HealthPlanItem, into resolved: inout ResolvedPlan
    ) {
        if let personalization = item.personalization {
            if let overlaid = overlaid(personalization, onto: baseline) {
                resolved.insert(overlaid, personalized: true)
            }
            // An empty personalization shows the dynamic baseline alone.
        } else if matchesBaseline(item, baseline) {
            if let overlaid = overlaid(legacyPersonalization(item, baseline: baseline), onto: baseline) {
                resolved.insert(overlaid, personalized: true)
            }
            // A legacy copy without personal differences is redundant next to the baseline.
        } else {
            // Edited calendar fields may hold manual changes; keep the copy verbatim until
            // the user explicitly returns it to the calendar.
            resolved.insert(item, personalized: true)
            resolved.legacyCalendarKeys.insert(item.key)
        }
    }

    private struct CompletedBookkeeping {
        var facts: [HealthRecord] = []
        var completedKeys: Set<String> = []
        var keysByVisit: [UUID: Set<String>] = [:]
        var factIDsByKey: [String: Set<UUID>] = [:]
    }

    private static func completedBookkeeping(_ current: [HealthRecord]) -> CompletedBookkeeping {
        var bookkeeping = CompletedBookkeeping()
        let factEntries = current.compactMap { record -> (record: HealthRecord, fact: HealthFact)? in
            guard case let .fact(fact) = record.body else { return nil }
            return (record, fact)
        }.sorted {
            let left = $0.fact.day.healthDate ?? .distantPast
            let right = $1.fact.day.healthDate ?? .distantPast
            return left != right ? left > right : Self.newer($0.record, $1.record)
        }
        for entry in factEntries {
            let tracked = entry.fact.items.filter { !$0.isReferenceOnly }
            if let visitID = entry.fact.visitID {
                bookkeeping.keysByVisit[visitID, default: []].formUnion(tracked.map(\.key))
            }
            for item in tracked {
                bookkeeping.factIDsByKey[item.key, default: []].insert(entry.record.id)
            }
        }
        bookkeeping.facts = factEntries.map(\.record)
        bookkeeping.completedKeys = Set(bookkeeping.factIDsByKey.keys)

        return bookkeeping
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

    private static func calendarAvailable(for baby: Baby, today: CivilDay) -> Bool {
        guard baby.birthDateConfirmed, let birthDay = baby.birthDay,
              let birth = birthDay.healthDate, let todayDate = today.healthDate
        else { return false }

        return birth <= todayDate
    }

    /// Applies only the personal fields over the fresh baseline; calendar-managed fields stay dynamic.
    private static func overlaid(
        _ personalization: HealthPlanPersonalization, onto baseline: HealthPlanItem
    ) -> HealthPlanItem? {
        guard !personalization.isEmpty else { return nil }
        var effective = baseline
        effective.disposition = personalization.disposition
        effective.reason = personalization.reason
        effective.note = personalization.note
        effective.facility = personalization.facility
        effective.exemptionUntil = personalization.disposition == .exempt
            ? personalization.exemptionUntil : nil
        if personalization.disposition == .deferred, let date = personalization.date {
            effective.recommended = date
            effective.recommendedUntil = nil
        }

        return effective
    }

    /// Compares the fields the calendar manages; any difference means the copy may hold manual edits.
    private static func matchesBaseline(_ item: HealthPlanItem, _ baseline: HealthPlanItem) -> Bool {
        item.title == baseline.title && item.kind == baseline.kind
            && item.recommended == baseline.recommended && item.recommendedUntil == baseline.recommendedUntil
            && item.infections == baseline.infections && item.dose == baseline.dose
            && item.source == baseline.source && item.age == baseline.age && item.condition == baseline.condition
            && item.approximate == baseline.approximate && item.yearWindow == baseline.yearWindow
            && item.annual == baseline.annual && item.guidance == baseline.guidance
            && item.vaccineDose == baseline.vaccineDose && item.exemptionUntil == baseline.exemptionUntil
    }

    /// Reads the personal fields of a legacy full copy; a moved date becomes an explicit deferral date.
    private static func legacyPersonalization(
        _ item: HealthPlanItem, baseline: HealthPlanItem
    ) -> HealthPlanPersonalization {
        var personalization = HealthPlanPersonalization(
            disposition: item.disposition, reason: item.reason, note: item.note, facility: item.facility,
            exemptionUntil: item.disposition == .exempt ? item.exemptionUntil : nil
        )
        if item.disposition == .deferred, item.recommended != baseline.recommended {
            personalization.date = item.recommended
        }

        return personalization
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
            $0.vaccineDose == nil && $0.isAutomaticBookingCandidate && $0.condition == nil
                && $0.approximate != true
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

    /// Keys completed by every record except the given one. The editor of that record offers its
    /// own items for re-linking before the unlink is saved; items closed by other records stay
    /// hidden. Passing nil returns the full completed set.
    public func completedKeys(excluding recordID: UUID?) -> Set<String> {
        guard let recordID else { return completedKeys }
        var keys = Set<String>()
        for record in facts where record.id != recordID {
            guard case let .fact(fact) = record.body else { continue }
            for item in fact.items where !item.isReferenceOnly {
                keys.insert(item.key)
            }
        }

        return keys
    }

    func hasStaleNewPlanLinks(
        _ items: [HealthPlanItem], existing: [HealthPlanItem], excluding recordID: UUID? = nil
    ) -> Bool {
        let originalKeys = Set(existing.map(\.key))
        let completed = completedKeys(excluding: recordID)
        return items.contains {
            !$0.isReferenceOnly && $0.vaccineDose == nil
                && !originalKeys.contains($0.key) && completed.contains($0.key)
        }
    }

    func hasUnavailableNewPlanLinks(
        _ items: [HealthPlanItem], existing: [HealthPlanItem], contextual: [HealthPlanItem] = []
    ) -> Bool {
        let allowed = Set((linkablePlanItems + existing + contextual).map(\.key))
        return items.contains {
            !$0.isReferenceOnly && $0.vaccineDose == nil && !$0.key.hasPrefix("optional-vaccine:")
                && !allowed.contains($0.key)
        }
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

extension HealthProjection {
    private static func optionalDoseIsActionable(
        _ item: HealthPlanItem, visible: [HealthPlanItem], completed: Set<String>,
        visitDate: Date? = nil, timeZone: TimeZone = .current
    ) -> Bool {
        guard item.vaccineDose != nil || item.key.hasPrefix("optional-vaccine:") else { return true }
        guard let dose = item.vaccineDose, item.approximate != true,
              let latest = visible.first(where: { $0.key == item.key }),
              latest.vaccineDose == dose, latest.approximate != true,
              latest.disposition == .normal || latest.disposition == .deferred,
              !completed.contains(item.key)
        else { return false }
        guard let visitDate else { return true }
        let day = CivilDay(date: visitDate, timeZone: timeZone).healthPickerDate
        return (latest.recommended.map { day >= $0.healthPickerDate } ?? false)
            && (latest.recommendedUntil.map { day <= $0.healthPickerDate } ?? true)
    }

    func healthOptionalDoseIsActionable(
        _ item: HealthPlanItem, visitDate: Date? = nil, timeZone: TimeZone = .current,
        excludingCompletedBy recordID: UUID? = nil
    ) -> Bool {
        Self.optionalDoseIsActionable(
            item, visible: visiblePlanItems, completed: completedKeys(excluding: recordID),
            visitDate: visitDate, timeZone: timeZone
        )
    }
}
