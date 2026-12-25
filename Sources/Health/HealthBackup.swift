import CryptoKit
import Foundation

actor HealthBackup {
    struct Export: Sendable {
        let data: Data
        let key: String
    }

    struct Preview: Sendable {
        let additions: [HealthRecord]
        let unchangedCount: Int

        var additionCount: Int {
            additions.count
        }
    }

    struct Archive: Sendable {
        let babyID: UUID
        let records: [HealthRecord]
    }

    struct PairedSources: Sendable {
        let sourceID: UUID
        let diary: DiarySnapshot
        let health: [HealthRecord]
        let healthIdentifiers: [UUID: UUID]
    }

    struct RemappedHealth: Sendable {
        let records: [HealthRecord]
        /// Persist before importing either store; retries must reuse this map.
        let identifiers: [UUID: UUID]
    }

    private struct Payload: Codable {
        let version: Int
        let babyID: UUID
        let records: [HealthRecord]
    }

    private struct Version: Decodable {
        let version: Int
    }

    private enum RecordKey: Hashable {
        case plan(String)
        case calendar
        case vaccinationCourse(HealthVaccineDirection)

        init?(_ record: HealthRecord) {
            switch record.body {
            case let .plan(item): self = .plan(item.key)
            case .calendar: self = .calendar
            case let .vaccinationCourse(course): self = .vaccinationCourse(course.direction)
            default: return nil
            }
        }
    }

    private enum Failure: LocalizedError {
        case size, key, damaged, version, scope, collision, invalidRecord

        var errorDescription: String? {
            switch self {
            case .size: String(localized: "В копии слишком много данных.")
            case .key: String(localized: "Введите полный ключ, полученный при экспорте.")
            case .damaged: String(localized: "Не удалось открыть копию. Проверьте файл и ключ.")
            case .version: String(localized: "Эта версия медицинской копии не поддерживается.")
            case .scope: String(localized: "Копия относится к другому ребёнку.")
            case .collision: String(localized: "В копии есть конфликтующие записи. Ничего не было заменено.")
            case .invalidRecord: String(localized: "В копии есть запись с недопустимыми данными.")
            }
        }
    }

    private static let version = 2
    private static let maxBytes = 16 * 1024 * 1024
    private static let maxRecords = 20000
    private static let sealedOverhead = 12 + 16 // AES.GCM combined: nonce and tag
    private static let authenticationContext = Data("dev.dimensi.malysh.health-backup".utf8)

    func makeExport(babyID: UUID, records: [HealthRecord]) throws -> Export {
        try Task.checkCancellation()
        try validate(records, babyID: babyID)
        let data = try JSONEncoder().encode(Payload(
            version: Self.version,
            babyID: babyID, records: records
        ))
        guard data.count <= Self.maxBytes - Self.sealedOverhead else { throw Failure.size }

        let key = SymmetricKey(size: .bits256)
        let sealed = try AES.GCM.seal(data, using: key, authenticating: Self.authenticationContext)
        guard let combined = sealed.combined else { throw Failure.damaged }

        return Export(data: combined, key: key.withUnsafeBytes { Data($0).base64EncodedString() })
    }

    func preview(url: URL, key: String, babyID: UUID, existing: [HealthRecord]) throws -> Preview {
        let payload = try decodeArchive(data: readEncryptedFile(url), key: key)
        guard payload.babyID == babyID else { throw Failure.scope }
        try validate(payload.records, babyID: babyID)
        return try previewRecords(payload.records, existing: existing)
    }

    /// On restart the destination may already contain the committed batch.
    /// Validate the entire batch before returning any remaining additions.
    func previewRecoveryCopy(_ records: [HealthRecord], babyID: UUID, existing: [HealthRecord]) throws -> Preview {
        try validate(records, babyID: babyID)
        return try previewRecords(records, existing: existing)
    }

    private func previewRecords(_ records: [HealthRecord], existing: [HealthRecord]) throws -> Preview {
        let existingByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let occupiedKeys = Set(existing.compactMap { RecordKey($0) })
        var additions: [HealthRecord] = []
        for record in records {
            if let current = existingByID[record.id] {
                // Restore assigns a fresh local revision, even when the imported content is identical.
                var candidate = record
                candidate.revision = current.revision
                matchVisitInstance(in: &candidate, current: current)
                guard candidate == current else { throw Failure.collision }
            } else {
                if let key = RecordKey(record), occupiedKeys.contains(key) {
                    throw Failure.collision
                }
                additions.append(record)
            }
        }

        return Preview(additions: additions, unchangedCount: records.count - additions.count)
    }

    /// Opens an existing Health backup without binding it to a target diary.
    /// Paired recovery checks this source identity against the diary archive.
    func readArchive(url: URL, key: String) throws -> Archive {
        try readArchive(data: readEncryptedFile(url), key: key)
    }

    func readArchive(data: Data, key: String) throws -> Archive {
        let payload = try decodeArchive(data: data, key: key)
        try validate(payload.records, babyID: payload.babyID)
        return Archive(babyID: payload.babyID, records: payload.records)
    }

    private func decodeArchive(data sealedData: Data, key: String) throws -> Payload {
        try Task.checkCancellation()
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count == 44, let keyData = Data(base64Encoded: trimmed), keyData.count == 32 else {
            throw Failure.key
        }

        guard sealedData.count <= Self.maxBytes else { throw Failure.size }
        try Task.checkCancellation()
        guard let sealed = try? AES.GCM.SealedBox(combined: sealedData),
              let data = try? AES.GCM.open(
                  sealed, using: SymmetricKey(data: keyData), authenticating: Self.authenticationContext
              )
        else { throw Failure.damaged }

        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Version.self, from: data) else { throw Failure.damaged }
        guard header.version == Self.version else { throw Failure.version }
        guard let payload = try? decoder.decode(Payload.self, from: data) else { throw Failure.damaged }
        return payload
    }

    /// Verifies both original identities before exposing a new independent
    /// diary copy to the restore workflow.
    func pairedSources(diaryData: Data, healthURL: URL, key: String) throws -> PairedSources {
        try pairedSources(diaryData: diaryData, healthData: readEncryptedFile(healthURL), key: key)
    }

    func pairedSources(diaryData: Data, healthData: Data, key: String) throws -> PairedSources {
        let diary = try DiarySnapshot.importedCopyWithSource(from: diaryData)
        let health = try readArchive(data: healthData, key: key)
        guard diary.sourceID == health.babyID else { throw Failure.scope }
        let copied = try remapHealth(
            health.records, sourceBabyID: diary.sourceID, targetBabyID: diary.snapshot.baby.id
        )
        return PairedSources(sourceID: diary.sourceID, diary: diary.snapshot,
                             health: copied.records, healthIdentifiers: copied.identifiers)
    }

    func preparePairedJournal(
        diaryData: Data, healthData: Data, key: String, ownership: DiaryStoreOwnership
    ) throws -> PairedRecoveryJournal {
        let pair = try pairedSources(diaryData: diaryData, healthData: healthData, key: key)
        return try PairedRecoveryJournal(pair: pair, ownership: ownership, diaryData: diaryData, healthData: healthData)
    }

    /// Revalidates the exact selected files and recreates the Health batch
    /// from the immutable map saved before the diary transaction.
    func recoveryRecords(
        journal: PairedRecoveryJournal, diaryData: Data, healthData: Data, key: String
    ) throws -> [HealthRecord] {
        guard journal.matches(diaryData: diaryData, healthData: healthData) else {
            throw PairedRecoveryError.differentFiles
        }
        let sourceDiary = try DiarySnapshot.importedCopyWithSource(
            from: diaryData,
            previouslyValidatedBirthDay: journal.diary.baby.birthDateConfirmed ? journal.diary.baby.birthDay : nil
        )
        guard sourceDiary.sourceID == journal.sourceID, Self.matchesCopiedDiary(sourceDiary.snapshot, journal.diary)
        else { throw PairedRecoveryError.invalidJournal }
        let archive = try readArchive(data: healthData, key: key)
        guard archive.babyID == journal.sourceID else { throw Failure.scope }
        return try remapHealth(archive.records, sourceBabyID: journal.sourceID, targetBabyID: journal.diary.baby.id,
                               identifiers: journal.healthIdentifiers).records
    }

    private static func matchesCopiedDiary(_ parsed: DiarySnapshot, _ saved: DiarySnapshot) -> Bool {
        guard parsed.events.count == saved.events.count,
              parsed.measurements.count == saved.measurements.count else { return false }
        var baby = parsed.baby
        baby.id = saved.baby.id
        // A date without an explicit time zone is a civil day. Parsing the
        // same archive after travel can produce a different midnight instant.
        if !baby.birthDateConfirmed || (baby.birthTimeZoneIdentifier == nil && baby.birthDay == saved.baby.birthDay) {
            baby.birthDate = saved.baby.birthDate
        }
        guard baby == saved.baby else { return false }
        for (source, target) in zip(parsed.events, saved.events) {
            var event = source
            event.id = target.id
            event.babyID = target.babyID
            if let id = target.createdBy?.id {
                event.createdBy?.id = id
            }
            if let id = target.lastEditedBy?.id {
                event.lastEditedBy?.id = id
            }
            guard event == target else { return false }
        }
        for (source, target) in zip(parsed.measurements, saved.measurements) {
            var measurement = source
            measurement.id = target.id
            measurement.babyID = target.babyID
            guard measurement == target else { return false }
        }
        return true
    }

    /// Makes a personal copy while retaining links between records and
    /// snapshots. Supplying a saved map reproduces exactly the same IDs.
    func remapHealth(
        _ records: [HealthRecord], sourceBabyID: UUID, targetBabyID: UUID,
        identifiers saved: [UUID: UUID]? = nil
    ) throws -> RemappedHealth {
        guard sourceBabyID != targetBabyID else { throw Failure.scope }
        try validate(records, babyID: sourceBabyID)
        let sourceIDs = copySourceIdentifiers(records)
        guard !sourceIDs.contains(targetBabyID) else { throw Failure.collision }
        var identifiers = saved ?? [:]
        guard Set(identifiers.values).count == identifiers.count,
              !identifiers.values.contains(targetBabyID),
              !identifiers.values.contains(sourceBabyID),
              sourceIDs.isDisjoint(with: identifiers.values),
              saved == nil || Set(identifiers.keys) == sourceIDs
        else { throw Failure.collision }
        func map(_ source: UUID) throws -> UUID {
            if let id = identifiers[source] {
                guard id != source, id != targetBabyID else { throw Failure.collision }
                return id
            }
            guard saved == nil else { throw Failure.collision }
            var id = UUID()
            while sourceIDs.contains(id) || id == sourceBabyID || id == targetBabyID || identifiers.values
                .contains(id)
            {
                id = UUID()
            }
            identifiers[source] = id
            return id
        }
        func facility(_ value: HealthFacilitySnapshot?) throws -> HealthFacilitySnapshot? {
            guard var value else { return nil }
            value.id = try map(value.id)
            return value
        }
        func item(_ value: HealthPlanItem) throws -> HealthPlanItem {
            var value = value
            if let id = UUID(uuidString: value.key) {
                value.key = try map(id).uuidString
            }
            value.facility = try facility(value.facility)
            let personalizedFacility = try facility(value.personalization?.facility)
            value.personalization?.facility = personalizedFacility
            return value
        }
        var result: [HealthRecord] = []
        for source in records {
            try Task.checkCancellation()
            var copy = source
            copy.id = try map(source.id)
            copy.babyID = targetBabyID
            copy.revision = try map(source.revision)
            copy.visitInstanceID = try source.visitInstanceID.map(map)
            switch source.body {
            case let .plan(plan):
                copy.body = try .plan(item(plan))
            case var .visit(visit):
                visit.facility = try facility(visit.facility)
                visit.items = try visit.items.map(item)
                copy.body = .visit(visit)
            case var .fact(fact):
                fact.visitID = try fact.visitID.map(map)
                fact.facility = try facility(fact.facility)
                fact.items = try fact.items.map(item)
                copy.body = .fact(fact)
            case .facility, .calendar, .vaccinationCourse:
                break
            }
            result.append(copy)
        }
        try validate(result, babyID: targetBabyID)
        return RemappedHealth(records: result, identifiers: identifiers)
    }

    private func copySourceIdentifiers(_ records: [HealthRecord]) -> Set<UUID> {
        var ids = Set<UUID>()
        func addFacility(_ snapshot: HealthFacilitySnapshot?) {
            if let snapshot {
                ids.insert(snapshot.id)
            }
        }
        func addItem(_ item: HealthPlanItem) {
            if let id = UUID(uuidString: item.key) {
                ids.insert(id)
            }
            addFacility(item.facility)
            addFacility(item.personalization?.facility)
        }
        for record in records {
            ids.insert(record.id)
            ids.insert(record.revision)
            if let visitInstanceID = record.visitInstanceID {
                ids.insert(visitInstanceID)
            }
            switch record.body {
            case let .plan(item):
                addItem(item)
            case let .visit(visit):
                addFacility(visit.facility)
                visit.items.forEach(addItem)
            case let .fact(fact):
                if let visitID = fact.visitID {
                    ids.insert(visitID)
                }
                addFacility(fact.facility)
                fact.items.forEach(addItem)
            case .facility, .calendar, .vaccinationCourse:
                break
            }
        }
        return ids
    }

    private func matchVisitInstance(in record: inout HealthRecord, current: HealthRecord) {
        if case .visit = record.body {
            record.visitInstanceID = current.visitInstanceID
        }
    }

    private func validate(_ records: [HealthRecord], babyID: UUID) throws {
        guard records.count <= Self.maxRecords else { throw Failure.size }
        var ids = Set<UUID>()
        var keys = Set<RecordKey>()
        for record in records {
            guard record.babyID == babyID else { throw Failure.scope }
            guard ids.insert(record.id).inserted else { throw Failure.collision }
            if let key = RecordKey(record), !keys.insert(key).inserted {
                throw Failure.collision
            }
            guard HealthBackupValidation.isValid(record) else { throw Failure.invalidRecord }
        }
    }

    func readEncryptedFile(_ url: URL) throws -> Data {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(64 * 1024, Self.maxBytes + 1 - data.count)),
              !chunk.isEmpty
        {
            data.append(chunk)
            guard data.count <= Self.maxBytes else { throw Failure.size }
            try Task.checkCancellation()
        }

        return data
    }
}
