@preconcurrency import CoreData
import SwiftUI
import UniformTypeIdentifiers

struct DiaryExportDocument: FileDocument, Sendable {
    static let readableContentTypes: [UTType] = [.json]

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct DiaryExport: Encodable {
    struct Profile: Encodable {
        let id: UUID
        let name: String
        let birthDate: String?
        let birthTime: CivilTime?
        let birthTimeZone: String?
        let birthMeasurementsCompleted: Bool

        init(_ baby: Baby) {
            id = baby.id
            name = baby.name
            if baby.birthDateConfirmed {
                let day = baby.birthDay ?? CivilDay(date: baby.birthDate)
                birthDate = String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
            } else {
                birthDate = nil
            }
            birthTime = baby.birthTime
            birthTimeZone = baby.birthTimeZoneIdentifier
            birthMeasurementsCompleted = baby.birthMeasurementsCompleted
        }
    }

    struct Author: Encodable {
        let name: String?
        let role: ParentRole?

        init?(_ author: EventAuthor) {
            guard author.nameSnapshot != nil || author.role != nil else { return nil }
            name = author.nameSnapshot
            role = author.role
        }
    }

    struct Event: Encodable {
        let id: UUID
        let kind: EventKind
        let start: Date
        let end: Date?
        let createdAt: Date
        let modifiedAt: Date
        let createdBy: Author?
        let lastEditedBy: Author?
        let side: BreastSide?
        let sideStartedAt: Date?
        let leftSeconds: TimeInterval?
        let rightSeconds: TimeInterval?
        let breastSwitchTimes: [Date]?
        let volumeML: Int?
        let bottleType: BottleType?
        let diaperType: DiaperType?
        let stoolDetails: StoolDetails?
        /// `true` only for a feed excluded from reminders; absent in older archives.
        let excludedFromReminders: Bool?
        let note: String

        init(_ event: CareEvent) {
            id = event.id
            kind = event.kind
            start = event.start
            end = event.end
            createdAt = event.createdAt
            modifiedAt = event.modifiedAt
            createdBy = event.createdBy.flatMap(Author.init)
            lastEditedBy = event.lastEditedBy.flatMap(Author.init)
            side = event.kind == .breast ? event.side : nil
            sideStartedAt = event.kind == .breast ? event.sideStartedAt : nil
            leftSeconds = event.kind == .breast ? event.leftSeconds : nil
            rightSeconds = event.kind == .breast ? event.rightSeconds : nil
            breastSwitchTimes = event.kind == .breast ? event.breastSwitchTimes : nil
            volumeML = event.kind == .bottle ? event.volumeML : nil
            bottleType = event.kind == .bottle ? event.bottleType : nil
            diaperType = event.kind == .diaper ? event.diaperType : nil
            stoolDetails = event.kind == .diaper ? event.stoolDetails : nil
            excludedFromReminders = event.excludedFromReminders ? true : nil
            note = event.note
        }
    }

    struct Measurement: Encodable {
        let id: UUID
        let type: MeasurementType
        let measuredAt: Date
        let value: Double
        let unit: String
        let createdAt: Date
        let modifiedAt: Date
        let note: String?

        init(_ measurement: ChildMeasurement) {
            id = measurement.id
            type = measurement.type
            measuredAt = measurement.measuredAt
            value = measurement.value
            unit = measurement.type == .weight ? "g" : "cm"
            createdAt = measurement.createdAt
            modifiedAt = measurement.modifiedAt
            note = measurement.note
        }
    }

    private static let currentSchemaVersion = 1
    let schemaVersion: Int
    let exportedAt: Date
    let profile: Profile
    let events: [Event]
    let measurements: [Measurement]

    init(snapshot: DiarySnapshot) {
        schemaVersion = Self.currentSchemaVersion
        exportedAt = Date()
        profile = Profile(snapshot.baby)
        events = snapshot.events.map(Event.init)
        measurements = snapshot.measurements.map(Measurement.init)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .gmt)
            try value.encode(date.ISO8601Format(style))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

struct DiarySnapshot: Codable, Equatable, Sendable {
    let baby: Baby
    let events: [CareEvent]
    let measurements: [ChildMeasurement]

    private enum CodingKeys: String, CodingKey {
        case baby, birthMeasurementsCompleted, events, measurements
    }

    init(baby: Baby, events: [CareEvent], measurements: [ChildMeasurement]) {
        self.baby = baby
        self.events = events
        self.measurements = measurements
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        var baby = try values.decode(Baby.self, forKey: .baby)
        baby.birthMeasurementsCompleted = try values.decode(Bool.self, forKey: .birthMeasurementsCompleted)
        self.baby = baby
        events = try values.decode([CareEvent].self, forKey: .events)
        measurements = try values.decode([ChildMeasurement].self, forKey: .measurements)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(baby, forKey: .baby)
        try values.encode(baby.birthMeasurementsCompleted, forKey: .birthMeasurementsCompleted)
        try values.encode(events, forKey: .events)
        try values.encode(measurements, forKey: .measurements)
    }

    var activeTimerKinds: Set<EventKind> {
        Set(events.lazy.filter { $0.kind.isDiaryTimer && $0.end == nil }.map(\.kind))
    }
}

private extension EventKind {
    var isDiaryTimer: Bool {
        self == .sleep || self == .breast
    }
}

private enum DiaryImportError: LocalizedError {
    case unsupportedVersion, duplicateID, invalidExport

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion:
            String(localized: "Эта версия экспорта дневника не поддерживается.")
        case .duplicateID:
            String(localized: "В экспорте дневника есть повторяющиеся идентификаторы.")
        case .invalidExport:
            String(
                localized: "Выберите полный архив JSON из „Малыша“. Отчёт за период не подходит для импорта."
            )
        }
    }
}

extension DiaryExport: Decodable {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == Self.currentSchemaVersion else { throw DiaryImportError.unsupportedVersion }
        exportedAt = try values.decode(Date.self, forKey: .exportedAt)
        profile = try values.decode(Profile.self, forKey: .profile)
        events = try values.decode([Event].self, forKey: .events)
        measurements = try values.decode([Measurement].self, forKey: .measurements)
    }
}

extension DiaryExport.Profile: Decodable {
    func importedCopy(now: Date, previouslyValidatedBirthDay: CivilDay? = nil, localTimeZone: TimeZone) throws -> Baby {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ChildProfileError.emptyName
        }
        var baby = Baby(name: name, birthDate: now)
        baby.explicitlyCreated = true
        baby.birthMeasurementsCompleted = birthMeasurementsCompleted

        guard let birthDate else {
            guard birthTime == nil, birthTimeZone == nil else { throw DiaryImportError.invalidExport }
            return baby
        }
        let utc = TimeZone.gmt
        let timeZone = birthTimeZone.flatMap(TimeZone.init(identifier:))
        guard birthTimeZone == nil || (timeZone != nil && birthTime != nil) else {
            throw DiaryImportError.invalidExport
        }
        let style = Date.ISO8601FormatStyle(dateSeparator: .dash, timeZone: utc).year().month().day()
        guard let date = try? style.parse(birthDate), date.ISO8601Format(style) == birthDate else {
            throw DiaryImportError.invalidExport
        }
        let day = CivilDay(date: date, timeZone: utc)
        // A pending paired restore already validated this exact archive.
        // Crossing the date line can make its civil birthday appear to be in
        // the future locally; do not reject that same day on retry.
        let previouslyValidated = birthTimeZone == nil && day == previouslyValidatedBirthDay
        var calendar = Calendar(identifier: .gregorian)
        // The civil time may not exist in the new zone because of a DST
        // transition. GMT validates its components without inventing a new
        // location; the journal's already accepted instant is retained later.
        calendar.timeZone = previouslyValidated ? .gmt : (timeZone ?? localTimeZone)
        guard let birthday = day.date(calendar: calendar), birthday <= now || previouslyValidated else {
            throw ChildProfileError.futureBirthday
        }
        if let birthTime {
            guard let instant = birthTime.date(on: day, calendar: calendar),
                  instant <= now || previouslyValidated
            else {
                throw ChildProfileError.invalidBirthTime
            }
        }
        baby.birthDate = birthday
        baby.birthDateConfirmed = true
        baby.birthDay = day
        baby.birthTime = birthTime
        baby.birthTimeZoneIdentifier = birthTimeZone

        return baby
    }
}

extension DiaryExport.Author: Decodable {
    var importedCopy: EventAuthor {
        EventAuthor(id: UUID().uuidString, nameSnapshot: name, role: role)
    }
}

extension DiaryExport.Event: Decodable {
    func importedCopy(babyID: UUID, now: Date) throws -> CareEvent {
        switch kind {
        case .breast:
            guard side != nil, leftSeconds != nil, rightSeconds != nil else {
                throw DiaryImportError.invalidExport
            }
        case .bottle:
            guard volumeML != nil, bottleType != nil else { throw DiaryImportError.invalidExport }
        case .diaper:
            guard let diaperType, stoolDetails == nil || diaperType != .wet else {
                throw DiaryImportError.invalidExport
            }
        case .sleep:
            break
        }
        var event = CareEvent(
            babyID: babyID, kind: kind, start: start, end: kind.isDiaryTimer ? end : start,
            createdAt: createdAt, modifiedAt: modifiedAt,
            side: side ?? .left, sideStartedAt: sideStartedAt, leftSeconds: leftSeconds ?? 0,
            rightSeconds: rightSeconds ?? 0, breastSwitchTimes: breastSwitchTimes,
            volumeML: volumeML ?? 60, bottleType: bottleType ?? .formula,
            diaperType: diaperType ?? .wet, stoolDetails: stoolDetails, note: note,
            createdBy: createdBy?.importedCopy, lastEditedBy: lastEditedBy?.importedCopy,
            excludedFromReminders: excludedFromReminders == true
        )
        // The initializer supplies a start for a new breast timer; restore the exported value instead.
        event.sideStartedAt = sideStartedAt
        try event.validate(now: now)
        if event.kind == .breast, event.end == nil {
            var finished = event
            finished.finish(at: now)
            try finished.validate(now: now)
        }

        return event
    }
}

extension DiaryExport.Measurement: Decodable {
    func importedCopy(babyID: UUID, now: Date) throws -> ChildMeasurement {
        guard unit == (type == .weight ? "g" : "cm") else { throw DiaryImportError.invalidExport }
        let measurement = ChildMeasurement(
            babyID: babyID, type: type, measuredAt: measuredAt, value: value,
            createdAt: createdAt, modifiedAt: modifiedAt, note: note
        )
        try measurement.validate(now: now)

        return measurement
    }
}

extension DiarySnapshot {
    static func importedCopy(from data: Data) throws -> DiarySnapshot {
        try importedCopyWithSource(from: data).snapshot
    }

    /// A paired Health restore needs the archive's original identity before
    /// either copy is persisted. Ordinary JSON import still creates fresh IDs.
    static func importedCopyWithSource(
        from data: Data, previouslyValidatedBirthDay: CivilDay? = nil, localTimeZone: TimeZone = .current
    ) throws -> (sourceID: UUID, snapshot: DiarySnapshot) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .gmt)
            guard let date = try? style.parse(value) else { throw DiaryImportError.invalidExport }
            return date
        }
        let export: DiaryExport
        do {
            export = try decoder.decode(DiaryExport.self, from: data)
        } catch is DecodingError {
            throw DiaryImportError.invalidExport
        }
        var ids: Set<UUID> = [export.profile.id]
        guard export.events.allSatisfy({ ids.insert($0.id).inserted }),
              export.measurements.allSatisfy({ ids.insert($0.id).inserted })
        else { throw DiaryImportError.duplicateID }

        let now = Date()
        let baby = try export.profile.importedCopy(
            now: now, previouslyValidatedBirthDay: previouslyValidatedBirthDay, localTimeZone: localTimeZone
        )
        let events = try export.events.map { try $0.importedCopy(babyID: baby.id, now: now) }
        let measurements = try export.measurements.map { try $0.importedCopy(babyID: baby.id, now: now) }

        return (export.profile.id, DiarySnapshot(baby: baby, events: events, measurements: measurements))
    }
}

private extension DiarySnapshot {
    init(id: UUID, expectedRecordURI: URL, context: NSManagedObjectContext) throws {
        let roots = NSFetchRequest<NSManagedObject>(entityName: "BabyRecord")
        roots.predicate = NSPredicate(format: "id == %@", id as NSUUID)
        roots.fetchLimit = 2
        let matches = try context.fetch(roots)
        guard !matches.isEmpty else { throw Persistence.Failure.missingBaby }
        guard matches.count == 1, let root = matches.first, root.objectID.uriRepresentation() == expectedRecordURI,
              let store = root.objectID.persistentStore
        else {
            throw Persistence.Failure.diaryChanged
        }

        let decoder = JSONDecoder()
        var baby: Baby = try Self.decode(root, using: decoder)
        guard baby.id == id else { throw CocoaError(.coderReadCorrupt) }
        baby.birthMeasurementsCompleted = root.value(forKey: "birthMeasurementsCompleted") as? Bool == true
        self.baby = baby
        let predicate = NSPredicate(format: "babyID == %@", id as NSUUID)

        let eventRequest = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        eventRequest.predicate = predicate
        eventRequest.affectedStores = [store]
        let storedEvents: [CareEvent] = try context.fetch(eventRequest).map { try Self.decode($0, using: decoder) }
        guard storedEvents.allSatisfy({ $0.babyID == id }) else { throw CocoaError(.coderReadCorrupt) }
        events = storedEvents.sorted {
            $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start
        }

        let measurementRequest = NSFetchRequest<NSManagedObject>(entityName: "MeasurementRecord")
        measurementRequest.predicate = predicate
        measurementRequest.affectedStores = [store]
        let storedMeasurements: [ChildMeasurement] = try context.fetch(measurementRequest).map {
            try Self.decode($0, using: decoder)
        }
        guard storedMeasurements.allSatisfy({ $0.babyID == id }) else { throw CocoaError(.coderReadCorrupt) }
        measurements = storedMeasurements.sorted(by: ChildMeasurement.newestFirst)
    }

    private static func decode<T: Decodable>(_ object: NSManagedObject, using decoder: JSONDecoder) throws -> T {
        guard let data = object.value(forKey: "payload") as? Data else { throw CocoaError(.coderReadCorrupt) }
        return try decoder.decode(T.self, from: data)
    }
}

extension Persistence {
    func exportRootURI(_ id: UUID, expected: URL? = nil) throws -> URL {
        let uri = try readableDiaryRoot(id).uriRepresentation()
        if let expected, expected != uri {
            throw Failure.diaryChanged
        }
        return uri
    }

    func readDiarySnapshot(id: UUID) async throws -> DiarySnapshot {
        try await withDiarySnapshot(id: id) { $0 }
    }

    func matchesDiarySnapshot(_ expected: DiarySnapshot) async throws -> Bool {
        try await withDiarySnapshot(id: expected.baby.id) { current in
            current.baby == expected.baby
                && current.events.sorted { $0.id.uuidString < $1.id.uuidString }
                == expected.events.sorted { $0.id.uuidString < $1.id.uuidString }
                && current.measurements.sorted { $0.id.uuidString < $1.id.uuidString }
                == expected.measurements.sorted { $0.id.uuidString < $1.id.uuidString }
        }
    }

    func exportDiary(id: UUID) async throws -> DiaryExportDocument {
        let data = try await withDiarySnapshot(id: id) { try DiaryExport(snapshot: $0).encoded() }
        return DiaryExportDocument(data: data)
    }

    private func withDiarySnapshot<Result: Sendable>(
        id: UUID, transform: @escaping @Sendable (DiarySnapshot) throws -> Result
    ) async throws -> Result {
        guard isLoaded else { throw Failure.notLoaded }
        let uri = try exportRootURI(id)
        let expectedGeneration = generation
        let context = container.newBackgroundContext()
        let result = try await context.perform {
            // Pin all three fetches to the same committed SQLite snapshot.
            try context.setQueryGenerationFrom(.current)
            return try transform(DiarySnapshot(id: id, expectedRecordURI: uri, context: context))
        }
        guard isLoaded, generation == expectedGeneration, try exportRootURI(id) == uri
        else { throw Failure.accountUnavailable }
        return result
    }
}
