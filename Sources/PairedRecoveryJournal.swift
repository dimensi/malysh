import CryptoKit
import Foundation

/// Protected local intent; it contains neither a Health key nor Health records.
/// The same selected files and key are required to resume after a restart.
struct PairedRecoveryJournal: Codable, Equatable {
    enum Phase: Int, Codable {
        case prepared, diaryCommitted, healthCommitted
    }

    let id: UUID
    let sourceID: UUID
    let ownership: DiaryStoreOwnership
    let diary: DiarySnapshot
    let healthIdentifiers: [UUID: UUID]
    let diaryFingerprint: String
    let healthFingerprint: String
    private(set) var phase: Phase

    init(pair: HealthBackup.PairedSources, ownership: DiaryStoreOwnership, diaryData: Data, healthData: Data) throws {
        let healthIDs = pair.health.map(\.id)
        guard pair.health.allSatisfy({ $0.babyID == pair.diary.baby.id }),
              Set(healthIDs).count == healthIDs.count,
              Set(healthIDs).isSubset(of: Set(pair.healthIdentifiers.values))
        else { throw PairedRecoveryError.invalidJournal }
        id = UUID()
        sourceID = pair.sourceID
        self.ownership = ownership
        diary = pair.diary
        healthIdentifiers = pair.healthIdentifiers
        diaryFingerprint = Self.fingerprint(diaryData)
        healthFingerprint = Self.fingerprint(healthData)
        phase = .prepared
        try validate()
    }

    func matches(diaryData: Data, healthData: Data) -> Bool {
        diaryFingerprint == Self.fingerprint(diaryData) && healthFingerprint == Self.fingerprint(healthData)
    }

    func belongs(to current: DiaryStoreOwnership) -> Bool {
        ownership == current
    }

    func healthReceipt() throws -> HealthRecoveryReceipt {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try HealthRecoveryReceipt(
            operationID: id, babyID: diary.baby.id, ownership: encoder.encode(ownership)
        )
    }

    mutating func markDiaryCommitted() throws {
        guard phase == .prepared else { throw PairedRecoveryError.invalidTransition }
        phase = .diaryCommitted
    }

    mutating func markHealthCommitted() throws {
        guard phase == .diaryCommitted else { throw PairedRecoveryError.invalidTransition }
        phase = .healthCommitted
    }

    fileprivate func validate() throws {
        let target = diary.baby.id
        let eventIDs = diary.events.map(\.id)
        let measurementIDs = diary.measurements.map(\.id)
        let copiedIDs = healthIdentifiers.values
        guard !ownership.initializing, sourceID != target,
              diary.events.allSatisfy({ $0.babyID == target }),
              diary.measurements.allSatisfy({ $0.babyID == target }),
              Set([target] + eventIDs + measurementIDs).count == 1 + eventIDs.count + measurementIDs.count,
              Set(copiedIDs).count == healthIdentifiers.count,
              Set(healthIdentifiers.keys).isDisjoint(with: copiedIDs),
              !copiedIDs.contains(sourceID),
              Set(copiedIDs).isDisjoint(with: Set([target] + eventIDs + measurementIDs)),
              Self.isFingerprint(diaryFingerprint), Self.isFingerprint(healthFingerprint)
        else { throw PairedRecoveryError.invalidJournal }
    }

    fileprivate func hasSameIntent(as other: Self) -> Bool {
        id == other.id && sourceID == other.sourceID && ownership == other.ownership && diary == other.diary
            && healthIdentifiers == other.healthIdentifiers && diaryFingerprint == other.diaryFingerprint
            && healthFingerprint == other.healthFingerprint
    }

    private static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isFingerprint(_ value: String) -> Bool {
        value.count == 64 && value.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) }
    }
}

enum PairedRecoveryError: LocalizedError {
    case invalidJournal, invalidTransition, existingOperation, differentOperation, incompleteOperation
    case differentFiles, differentOwner, diaryChanged, healthUnavailable

    var errorDescription: String? {
        switch self {
        case .differentFiles:
            String(localized: "Выберите те же два файла, с которых начиналось восстановление.")
        case .differentOwner:
            String(localized: "Для продолжения откройте тот же аккаунт и хранилище, что и при начале восстановления.")
        case .diaryChanged:
            String(localized: "Восстанавливаемый дневник изменился. Данные не были перезаписаны.")
        case .healthUnavailable:
            String(localized: "Не удалось открыть данные здоровья для восстанавливаемого дневника.")
        case .invalidJournal, .invalidTransition, .existingOperation, .differentOperation, .incompleteOperation:
            String(localized: "Не удалось продолжить восстановление. Сохранённые данные не удалены.")
        }
    }
}

actor PairedRecoveryJournalStore {
    nonisolated static let directoryName = "PairedRecovery"
    private static let lock = NSRecursiveLock()
    private static let leaseLock = NSLock()
    private nonisolated(unsafe) static var activeLease: UUID?
    private let directory: URL
    private var file: URL {
        directory.appendingPathComponent("pending.json")
    }

    init(directory: URL) {
        self.directory = directory
    }

    struct FileStamp: Equatable, Sendable {
        let device: UInt64
        let inode: UInt64
        let size: UInt64
        let modified: Date
    }

    struct DiscardCandidate {
        let journal: PairedRecoveryJournal
        let stamp: FileStamp
    }

    nonisolated static func acquireLease() throws -> UUID {
        try leaseLock.withLock {
            guard activeLease == nil else { throw PairedRecoveryError.existingOperation }
            let lease = UUID()
            activeLease = lease
            return lease
        }
    }

    nonisolated static func releaseLease(_ lease: UUID) {
        leaseLock.withLock {
            if activeLease == lease {
                activeLease = nil
            }
        }
    }

    func load() throws -> PairedRecoveryJournal? {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
        let journal = try JSONDecoder().decode(PairedRecoveryJournal.self, from: data)
        try journal.validate()
        return journal
    }

    func discardCandidate() throws -> DiscardCandidate? {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let before = try? Self.fileStamp(file)
        guard let journal = try load() else { return nil }
        guard let before, try Self.fileStamp(file) == before else { throw PairedRecoveryError.differentOperation }
        return DiscardCandidate(journal: journal, stamp: before)
    }

    /// Called synchronously on the main actor after rechecking store ownership.
    /// Only filesystem metadata is read here; decoding stays in `load()`.
    nonisolated static func discard(_ candidate: DiscardCandidate, directory: URL, lease: UUID) throws {
        guard lock.try() else { throw PairedRecoveryError.existingOperation }
        defer { lock.unlock() }
        guard leaseLock.withLock({ activeLease == lease }) else { throw PairedRecoveryError.existingOperation }
        let file = directory.appendingPathComponent("pending.json")
        guard try fileStamp(file) == candidate.stamp else { throw PairedRecoveryError.differentOperation }
        try FileManager.default.removeItem(at: file)
    }

    private nonisolated static func fileStamp(_ url: URL) throws -> FileStamp {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date
        else { throw PairedRecoveryError.invalidJournal }
        return FileStamp(device: device.uint64Value, inode: inode.uint64Value,
                         size: size.uint64Value, modified: modified)
    }

    func create(_ journal: PairedRecoveryJournal) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard try load() == nil else { throw PairedRecoveryError.existingOperation }
        try write(journal)
    }

    func save(_ journal: PairedRecoveryJournal) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard let previous = try load(), previous.hasSameIntent(as: journal) else {
            throw PairedRecoveryError.differentOperation
        }
        guard journal.phase.rawValue == previous.phase.rawValue + 1 else {
            throw PairedRecoveryError.invalidTransition
        }
        try write(journal)
    }

    func removeCompleted(_ journal: PairedRecoveryJournal) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard let previous = try load(), previous == journal else { throw PairedRecoveryError.differentOperation }
        guard previous.phase == .healthCommitted else { throw PairedRecoveryError.incompleteOperation }
        try FileManager.default.removeItem(at: file)
    }

    private func write(_ journal: PairedRecoveryJournal) throws {
        try journal.validate()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(journal).write(
            to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }
}
