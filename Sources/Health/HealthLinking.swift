import Foundation

/// Picks the visit a plan item can be recorded against and prepares prefills for a new fact.
enum HealthVisitLinking {
    struct FactDefaults {
        let day: CivilDay
        let facility: HealthFacilitySnapshot?
        let doctor: String?
    }

    private struct Entry {
        let record: HealthRecord
        let visit: MedicalVisit
        let day: CivilDay
    }

    /// Visits already linked to the item that have actually occurred: confirmed by an actual day,
    /// a completed/partial/awaiting status, or a planned time that has fully passed.
    static func eligibleVisits(
        for item: HealthPlanItem, in projection: HealthProjection, now: Date = .now
    ) -> [HealthRecord] {
        projection.visits.compactMap { record -> Entry? in
            guard case let .visit(visit) = record.body, occurred(visit, now: now),
                  visit.items.contains(where: { $0.key == item.key || $0.referenceKey == item.referenceKey })
            else { return nil }
            let timeZone = TimeZone(identifier: visit.timeZoneID) ?? .current
            let day = visit.actualDay ?? CivilDay(date: visit.start, timeZone: timeZone)

            return Entry(record: record, visit: visit, day: day)
        }.sorted {
            let left = $0.day.healthDate ?? .distantPast
            let right = $1.day.healthDate ?? .distantPast
            if left != right {
                return left > right
            }
            if $0.visit.start != $1.visit.start {
                return $0.visit.start > $1.visit.start
            }

            return $0.record.id.uuidString < $1.record.id.uuidString
        }.map(\.record)
    }

    /// The only eligible visit, or nil when zero or several visits qualify and the user must choose.
    static func uniqueEligibleVisit(
        for item: HealthPlanItem, in projection: HealthProjection, now: Date = .now
    ) -> HealthRecord? {
        let eligible = eligibleVisits(for: item, in: projection, now: now)

        return eligible.count == 1 ? eligible[0] : nil
    }

    /// Day, clinic and doctor a new fact inherits from the visit; day prefers the recorded actual day.
    static func defaults(for visitRecord: HealthRecord) -> FactDefaults? {
        guard case let .visit(visit) = visitRecord.body else { return nil }
        let timeZone = TimeZone(identifier: visit.timeZoneID) ?? .current
        let day = visit.actualDay ?? CivilDay(date: visit.start, timeZone: timeZone)

        return FactDefaults(day: day, facility: visit.facility, doctor: visit.doctor)
    }

    /// Prefills a new fact from the visit while keeping the fields the user edited manually;
    /// a nil visit value still overwrites a non-manual field.
    static func applyVisit(
        _ visitDefault: FactDefaults?, to fact: inout HealthFact,
        dateIsManual: Bool, facilityIsManual: Bool, doctorIsManual: Bool
    ) {
        guard let visitDefault else { return }
        if !dateIsManual {
            fact.day = visitDefault.day
        }
        if !facilityIsManual {
            fact.facility = visitDefault.facility
        }
        if !doctorIsManual {
            fact.doctor = visitDefault.doctor
        }
    }

    /// Distinct non-reference items of the kind that are still open for completion in this visit.
    static func uncompletedItems(
        of kind: HealthKind, in visit: MedicalVisit, completedKeys: Set<String>
    ) -> [HealthPlanItem] {
        var seen: Set<String> = []

        return visit.items.filter { item in
            item.kind == kind && !item.isReferenceOnly && !completedKeys.contains(item.key)
                && seen.insert(item.key).inserted
        }
    }

    private static func occurred(_ visit: MedicalVisit, now: Date) -> Bool {
        if visit.actualDay != nil {
            return true
        }
        switch visit.status {
        case .completed, .partial, .awaiting:
            return true
        case .cancelled, .needsPlanning:
            return false
        case .planned, .rescheduled:
            return visit.end <= now
        }
    }
}

/// Saves the results of a visit as facts and closes the visit itself.
enum HealthVisitOutcome {
    /// One fact per selected non-vaccine, non-reference item of the visit in visit order; items with
    /// an existing fact stay out so a repeated save never duplicates history.
    static func facts(
        visitRecord: HealthRecord, babyID: UUID, day: CivilDay,
        selectedKeys: Set<String>, alreadyCompleted: Set<String>
    ) -> [HealthRecord] {
        guard case let .visit(visit) = visitRecord.body else { return [] }
        var seen: Set<String> = []

        return visit.items.compactMap { item in
            guard item.kind != .vaccine, !item.isReferenceOnly, selectedKeys.contains(item.key),
                  !alreadyCompleted.contains(item.key), seen.insert(item.key).inserted
            else { return nil }

            return HealthRecord(babyID: babyID, body: .fact(HealthFact(
                title: item.title, kind: item.kind, day: day, items: [item],
                visitID: visitRecord.id, facility: visit.facility, doctor: visit.doctor
            )))
        }
    }

    /// Outcome save: the visit records the actual day, drops its snooze, and closes only when every
    /// non-reference item is completed — previously linked facts plus the newly selected exams.
    static func updatedVisit(
        _ visit: MedicalVisit, day: CivilDay, selectedKeys: Set<String>, alreadyCompleted: Set<String>
    ) -> MedicalVisit {
        var updated = visit
        var completed = alreadyCompleted
        for item in visit.items
            where item.kind != .vaccine && !item.isReferenceOnly && selectedKeys.contains(item.key)
        {
            completed.insert(item.key)
        }
        updated.snoozeUntil = nil
        updated.actualDay = day
        updated.status = updated.confirmedStatus(completedItemKeys: completed)

        return updated
    }
}
