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
            case .size: "В копии слишком много данных."
            case .key: "Введите полный ключ, полученный при экспорте."
            case .damaged: "Не удалось открыть копию. Проверьте файл и ключ."
            case .version: "Эта версия медицинской копии не поддерживается."
            case .scope: "Копия относится к другому ребёнку."
            case .collision: "В копии есть конфликтующие записи. Ничего не было заменено."
            case .invalidRecord: "В копии есть запись с недопустимыми данными."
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
            version: records.contains(where: \.hasOptionalVaccinationData) ? Self.version : 1,
            babyID: babyID, records: records
        ))
        guard data.count <= Self.maxBytes - Self.sealedOverhead else { throw Failure.size }

        let key = SymmetricKey(size: .bits256)
        let sealed = try AES.GCM.seal(data, using: key, authenticating: Self.authenticationContext)
        guard let combined = sealed.combined else { throw Failure.damaged }

        return Export(data: combined, key: key.withUnsafeBytes { Data($0).base64EncodedString() })
    }

    func preview(url: URL, key: String, babyID: UUID, existing: [HealthRecord]) throws -> Preview {
        try Task.checkCancellation()
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count == 44, let keyData = Data(base64Encoded: trimmed), keyData.count == 32 else {
            throw Failure.key
        }

        let sealedData = try readFile(url)
        try Task.checkCancellation()
        guard let sealed = try? AES.GCM.SealedBox(combined: sealedData),
              let data = try? AES.GCM.open(
                  sealed, using: SymmetricKey(data: keyData), authenticating: Self.authenticationContext
              )
        else { throw Failure.damaged }

        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Version.self, from: data) else { throw Failure.damaged }
        guard (1 ... Self.version).contains(header.version) else { throw Failure.version }
        guard let payload = try? decoder.decode(Payload.self, from: data) else { throw Failure.damaged }
        guard payload.version > 1 || !payload.records.contains(where: \.hasOptionalVaccinationData) else {
            throw Failure.version
        }
        guard payload.babyID == babyID else { throw Failure.scope }
        try validate(payload.records, babyID: babyID)

        let existingByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let occupiedKeys = Set(existing.compactMap { RecordKey($0) })
        var additions: [HealthRecord] = []
        for record in payload.records {
            if let current = existingByID[record.id] {
                // Restore assigns a fresh local revision, even when the imported content is identical.
                var candidate = record
                candidate.revision = current.revision
                guard candidate == current else { throw Failure.collision }
            } else {
                if let key = RecordKey(record), occupiedKeys.contains(key) {
                    throw Failure.collision
                }
                additions.append(record)
            }
        }

        return Preview(additions: additions, unchangedCount: payload.records.count - additions.count)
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

    private func readFile(_ url: URL) throws -> Data {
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
