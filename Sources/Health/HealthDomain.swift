import Foundation

public struct HealthRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var babyID: UUID
    public var revision: UUID
    public var createdAt: Date
    public var modifiedAt: Date
    public var author: String?
    /// Identity of a visit's lifetime. Missing in records written by older clients.
    public var visitInstanceID: UUID?
    public var body: HealthBody

    public init(
        id: UUID = UUID(), babyID: UUID, revision: UUID = UUID(),
        createdAt: Date = Date(), modifiedAt: Date? = nil, author: String? = nil,
        visitInstanceID: UUID? = nil, body: HealthBody
    ) {
        self.id = id
        self.babyID = babyID
        self.revision = revision
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt ?? createdAt
        self.author = author
        self.visitInstanceID = visitInstanceID
        self.body = body
    }
}

public enum HealthBody: Codable, Equatable, Sendable {
    case plan(HealthPlanItem)
    case visit(MedicalVisit)
    case fact(HealthFact)
    case facility(MedicalFacility)
    case calendar(String)
    case vaccinationCourse(HealthVaccinationCourse)
}

enum HealthCalendarMode: String, Sendable {
    case russian = "RU"
    case russianAllAges = "RU-all"
    case off
}

public enum HealthKind: String, Codable, CaseIterable, Sendable {
    case vaccine, doctor, exam
}

public enum HealthDisposition: String, Codable, CaseIterable, Sendable {
    case normal, deferred, exempt, notApplicable
}

public struct HealthPlanPersonalization: Codable, Equatable, Sendable {
    public var disposition: HealthDisposition
    public var date: CivilDay?
    public var reason: String?
    public var note: String?
    public var facility: HealthFacilitySnapshot?
    /// Optional end date of a medical exemption; nil keeps the legacy indefinite exemption.
    public var exemptionUntil: CivilDay?

    public init(
        disposition: HealthDisposition = .normal, date: CivilDay? = nil, reason: String? = nil,
        note: String? = nil, facility: HealthFacilitySnapshot? = nil, exemptionUntil: CivilDay? = nil
    ) {
        self.disposition = disposition
        self.date = date
        self.reason = reason
        self.note = note
        self.facility = facility
        self.exemptionUntil = exemptionUntil
    }

    public var isEmpty: Bool {
        disposition == .normal && date == nil && reason == nil && note == nil
            && facility == nil && exemptionUntil == nil
    }
}

public struct HealthPlanItem: Identifiable, Codable, Equatable, Sendable {
    public var id: String {
        key
    }

    public var key: String
    public var title: String
    public var kind: HealthKind
    public var recommended: CivilDay?
    public var recommendedUntil: CivilDay?
    public var disposition: HealthDisposition
    public var reason: String?
    public var note: String?
    public var infections: [String]
    public var dose: String?
    public var facility: HealthFacilitySnapshot?
    public var source: String?
    public var age: String?
    public var condition: String?
    public var approximate: Bool?
    public var yearWindow: Bool?
    public var annual: Bool?
    public var guidance: String?
    public var vaccineDose: HealthVaccineDose?
    public var personalization: HealthPlanPersonalization?
    public var exemptionUntil: CivilDay?
    /// Presentation provenance for values chosen from the closed catalog picker in manual plans.
    public var doseIsCatalogSelection: Bool?
    public var infectionsAreCatalogSelections: Bool?

    public var isReferenceOnly: Bool {
        annual == true
    }

    public var referenceKey: String {
        // Match older flu snapshots without rewriting their original keys.
        guard isReferenceOnly, let separator = key.lastIndex(of: "-") else { return key }
        let suffix = key[key.index(after: separator)...]
        guard suffix.count == 4, Int(suffix) != nil else { return key }
        return String(key[..<separator])
    }

    public init(
        key: String = UUID().uuidString, title: String, kind: HealthKind,
        recommended: CivilDay? = nil, recommendedUntil: CivilDay? = nil,
        disposition: HealthDisposition = .normal, reason: String? = nil, note: String? = nil,
        infections: [String] = [], dose: String? = nil, facility: HealthFacilitySnapshot? = nil,
        source: String? = nil, age: String? = nil, condition: String? = nil, approximate: Bool? = nil,
        yearWindow: Bool? = nil, annual: Bool? = nil, guidance: String? = nil,
        personalization: HealthPlanPersonalization? = nil,
        vaccineDose: HealthVaccineDose? = nil,
        exemptionUntil: CivilDay? = nil,
        doseIsCatalogSelection: Bool? = nil,
        infectionsAreCatalogSelections: Bool? = nil
    ) {
        self.key = key
        self.title = title
        self.kind = kind
        self.recommended = recommended
        self.recommendedUntil = recommendedUntil
        self.disposition = disposition
        self.reason = reason
        self.note = note
        self.infections = infections
        self.dose = dose
        self.facility = facility
        self.source = source
        self.age = age
        self.condition = condition
        self.approximate = approximate
        self.yearWindow = yearWindow
        self.annual = annual
        self.guidance = guidance
        self.personalization = personalization
        self.vaccineDose = vaccineDose
        self.exemptionUntil = exemptionUntil
        self.doseIsCatalogSelection = doseIsCatalogSelection
        self.infectionsAreCatalogSelections = infectionsAreCatalogSelections
    }
}

public extension HealthPlanItem {
    /// The manual editor creates UUID keys; the bundled schedule always names its source.
    var healthIsManualPlan: Bool {
        UUID(uuidString: key) != nil || (source == nil && !isReferenceOnly)
    }
}

public enum HealthVisitStatus: String, Codable, CaseIterable, Sendable {
    case planned, awaiting, completed, partial, cancelled, rescheduled, needsPlanning

    public var hasScheduledTime: Bool {
        self == .planned || self == .rescheduled
    }
}

public struct MedicalVisit: Codable, Equatable, Sendable {
    public var title: String
    /// `true` when `title` is the app-generated default "Визит" rather than user content.
    public var titleIsAutomatic: Bool?
    public var start: Date
    public var durationMinutes: Int
    public var timeZoneID: String
    public var doctor: String?
    public var room: String?
    public var note: String?
    public var facility: HealthFacilitySnapshot?
    public var items: [HealthPlanItem]
    public var status: HealthVisitStatus
    public var actualDay: CivilDay?
    public var snoozeUntil: Date?
    public var reminderMinutes: Int?

    public var end: Date {
        start.addingTimeInterval(Double(durationMinutes) * 60)
    }

    public func confirmedStatus(completedItemKeys: Set<String>) -> HealthVisitStatus {
        items.allSatisfy { $0.isReferenceOnly || completedItemKeys.contains($0.key) } ? .completed : .partial
    }

    public init(
        title: String, start: Date, durationMinutes: Int = 30, timeZoneID: String = TimeZone.current.identifier,
        doctor: String? = nil, room: String? = nil, note: String? = nil, facility: HealthFacilitySnapshot? = nil,
        items: [HealthPlanItem] = [], status: HealthVisitStatus = .planned, actualDay: CivilDay? = nil,
        snoozeUntil: Date? = nil, reminderMinutes: Int? = nil, titleIsAutomatic: Bool? = nil
    ) {
        self.title = title
        self.titleIsAutomatic = titleIsAutomatic
        self.start = start
        self.durationMinutes = durationMinutes
        self.timeZoneID = timeZoneID
        self.doctor = doctor
        self.room = room
        self.note = note
        self.facility = facility
        self.items = items
        self.status = status
        self.actualDay = actualDay
        self.snoozeUntil = snoozeUntil
        self.reminderMinutes = reminderMinutes
    }
}

public struct HealthFact: Codable, Equatable, Sendable {
    public var title: String
    public var kind: HealthKind
    public var day: CivilDay
    public var items: [HealthPlanItem]
    public var visitID: UUID?
    public var facility: HealthFacilitySnapshot?
    public var doctor: String?
    public var note: String?
    public var infections: [String]
    public var vaccine: String?
    public var dose: String?
    public var vaccinationStage: String?
    public var administeredDose: String?
    public var doseUnit: String?
    public var lot: String?
    public var manufacturer: String?
    public var reaction: String?
    public var quickMark: Bool?
    public var vaccineDose: HealthVaccineDose?
    /// Whether the title was generated from the current selection. `nil` marks legacy records
    /// resolved by the `HealthFactTitlePolicy` heuristic; explicit values survive reopening.
    public var titleIsAutomatic: Bool?

    public init(
        title: String, kind: HealthKind, day: CivilDay, items: [HealthPlanItem] = [], visitID: UUID? = nil,
        facility: HealthFacilitySnapshot? = nil, doctor: String? = nil, note: String? = nil,
        infections: [String] = [], vaccine: String? = nil, dose: String? = nil,
        vaccinationStage: String? = nil, administeredDose: String? = nil, doseUnit: String? = nil,
        lot: String? = nil, manufacturer: String? = nil, reaction: String? = nil, quickMark: Bool? = nil,
        vaccineDose: HealthVaccineDose? = nil, titleIsAutomatic: Bool? = nil
    ) {
        self.title = title
        self.kind = kind
        self.day = day
        self.items = items
        self.visitID = visitID
        self.facility = facility
        self.doctor = doctor
        self.note = note
        self.infections = infections
        self.vaccine = vaccine
        self.dose = dose
        self.vaccinationStage = vaccinationStage
        self.administeredDose = administeredDose
        self.doseUnit = doseUnit
        self.lot = lot
        self.manufacturer = manufacturer
        self.reaction = reaction
        self.quickMark = quickMark
        self.vaccineDose = vaccineDose
        self.titleIsAutomatic = titleIsAutomatic
    }
}

public struct MedicalFacility: Codable, Equatable, Sendable {
    public var name: String
    public var address: String?
    public var latitude: Double?
    public var longitude: Double?
    public var phone: String?
    public var website: String?
    public var note: String?
    public var archived: Bool

    public init(
        name: String, address: String? = nil, latitude: Double? = nil, longitude: Double? = nil,
        phone: String? = nil, website: String? = nil, note: String? = nil, archived: Bool = false
    ) {
        self.name = name
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.phone = phone
        self.website = website
        self.note = note
        self.archived = archived
    }
}

public struct HealthFacilitySnapshot: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var facility: MedicalFacility

    public init(id: UUID, facility: MedicalFacility) {
        self.id = id
        self.facility = facility
    }
}
