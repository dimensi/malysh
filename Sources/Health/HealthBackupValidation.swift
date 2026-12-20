import Foundation

enum HealthBackupValidation {
    /// UTC years 1 through 9999; bound dates before passing them to Calendar or system editors.
    private static let dateRange = -62_135_596_800.0 ..< 253_402_300_800.0

    static func isValid(_ record: HealthRecord) -> Bool {
        guard isValid(record.createdAt), isValid(record.modifiedAt) else { return false }

        switch record.body {
        case let .plan(item): return isValid(item)
        case let .visit(visit): return isValid(visit)
        case let .fact(fact):
            return isValid(fact.day) && fact.items.allSatisfy(isValid) && isValid(fact.facility?.facility)
                && (fact.vaccineDose.map(isValid) ?? true)
        case let .facility(facility): return isValid(facility)
        case let .calendar(value): return HealthCalendarMode(rawValue: value) != nil
        case let .vaccinationCourse(course):
            return course.rulesVersion > 0 && (course.plannedStart.map(isValid) ?? true)
        }
    }

    private static func isValid(_ visit: MedicalVisit) -> Bool {
        guard isValid(visit.start), visit.durationMinutes > 0, isValid(visit.end),
              TimeZone(identifier: visit.timeZoneID) != nil,
              visit.actualDay.map(isValid) ?? true,
              visit.snoozeUntil.map(isValid) ?? true,
              visit.items.allSatisfy(isValid), isValid(visit.facility?.facility)
        else { return false }

        guard let minutes = visit.reminderMinutes else { return true }
        let (seconds, overflow) = minutes.multipliedReportingOverflow(by: 60)

        return minutes > 0 && !overflow && isValid(visit.start.addingTimeInterval(-Double(seconds)))
    }

    private static func isValid(_ item: HealthPlanItem) -> Bool {
        (item.recommended.map(isValid) ?? true)
            && (item.recommendedUntil.map(isValid) ?? true)
            && (item.personalization?.date.map(isValid) ?? true)
            && (item.personalization?.exemptionUntil.map(isValid) ?? true)
            && (item.exemptionUntil.map(isValid) ?? true)
            && isValid(item.facility?.facility)
            && (item.vaccineDose.map(isValid) ?? true)
            && isValid(item.personalization?.facility?.facility)
    }

    private static func isValid(_ dose: HealthVaccineDose) -> Bool {
        !dose.productID.isEmpty && !dose.schemeID.isEmpty && dose.ordinal > 0 && dose.rulesVersion > 0
    }

    private static func isValid(_ day: CivilDay) -> Bool {
        (1 ... 9999).contains(day.year) && (1 ... 12).contains(day.month)
            && (1 ... 31).contains(day.day) && day.healthDate != nil
    }

    private static func isValid(_ date: Date) -> Bool {
        dateRange.contains(date.timeIntervalSince1970)
    }

    private static func isValid(_ facility: MedicalFacility?) -> Bool {
        guard let facility else { return true }

        // Preserve legacy website text verbatim. Only HealthFacilityWebsite can turn it into a link.
        return (facility.latitude.map { (-90 ... 90).contains($0) } ?? true)
            && (facility.longitude.map { (-180 ... 180).contains($0) } ?? true)
    }
}
