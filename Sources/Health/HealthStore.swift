import CryptoKit
import Foundation
import Observation

@MainActor @Observable
final class HealthStore {
    private(set) var records: [HealthRecord] = []
    private(set) var babyID: UUID?
    private(set) var isReady = false
    private(set) var error: String?
    private(set) var epoch = UUID()

    @ObservationIgnored private let storage: HealthStorage
    @ObservationIgnored private var access: HealthAccess?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var writeTail: Task<Void, Never>?
    @ObservationIgnored private var draftTail: Task<Void, Never>?
    @ObservationIgnored private let draftDisk: HealthDraftDisk
    @ObservationIgnored private var pendingPurges = 0
    @ObservationIgnored private var syncStates: [String: HealthSyncState] = [:]
    @ObservationIgnored var didWrite: (() -> Void)?
    @ObservationIgnored var syncNow: (() -> Void)?
    @ObservationIgnored var currentAuthor: (() -> String?)?

    init(inMemory: Bool = false, testing: Bool = ProcessInfo.processInfo.arguments.contains("--ui-testing"),
         directory: URL? = nil)
    {
        let root = directory ?? FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first?.appendingPathComponent(testing ? "UITesting" : "", isDirectory: true)
        draftDisk = HealthDraftDisk(directory: inMemory ? nil : root?
            .appendingPathComponent("HealthDrafts", isDirectory: true))
        storage = HealthStorage(inMemory: inMemory, testing: testing, directory: directory)
    }

    func bind(babyID: UUID?, scope: String?, promoteLocal: Bool = false, localMode: Bool = false) {
        if let access, access.babyID == babyID, access.scope == scope, access.promoteLocal == promoteLocal,
           access.localMode == localMode
        {
            return
        }
        if access == nil, babyID == nil {
            return
        }
        access?.invalidate()
        access = nil
        loadTask?.cancel()
        loadTask = nil
        epoch = UUID()
        syncStates.removeAll()
        records = []
        self.babyID = nil
        isReady = false
        error = nil
        guard let babyID, let scope else { return }
        let access = HealthAccess(babyID: babyID, scope: scope, promoteLocal: promoteLocal, localMode: localMode)
        self.access = access
        self.babyID = babyID
        retry()
    }

    func retry() {
        guard pendingPurges == 0, let access, !isReady, loadTask == nil else { return }
        let storage = storage
        loadTask = Task { [weak self] in
            defer {
                if let self, self.access === access {
                    self.loadTask = nil
                }
            }
            do {
                let snapshot = try await storage.read(access)
                guard !Task.isCancelled, let self, self.access === access else { return }
                records = snapshot.records.sorted(by: Self.newestFirst)
                error = snapshot.hasDamage ? HealthStorageError.damagedRecords.localizedDescription : nil
                isReady = true
            } catch {
                guard !Task.isCancelled, let self, self.access === access else { return }
                self.error = HealthStorageError.unavailable.localizedDescription
            }
        }
    }

    func waitForLoad() async {
        await loadTask?.value
    }

    func canAccessEditor(babyID: UUID, epoch: UUID) -> Bool {
        guard let access = try? readyAccess(epoch: epoch), access.babyID == babyID else { return false }
        return (try? access.check()) != nil
    }

    func create(_ records: [HealthRecord], epoch: UUID) async throws {
        try await commit(creating: records, updating: [], epoch: epoch)
    }

    func save(_ records: [HealthRecord], epoch: UUID? = nil) async throws {
        try await commit(creating: [], updating: records, epoch: epoch ?? self.epoch)
    }

    func commit(
        creating: [HealthRecord], updating: [HealthRecord], epoch: UUID,
        validating: (@MainActor () -> Bool)? = nil
    ) async throws {
        let author = creating.isEmpty ? nil : currentAuthor?()
        let created = creating.map { record in
            guard let author, record.author == nil else { return record }
            switch record.body {
            case .plan, .visit, .fact:
                var attributed = record
                attributed.author = author
                return attributed
            case .facility, .calendar, .vaccinationCourse:
                return record
            }
        }
        try await mutate(.commit(creating: created, updating: updating), epoch: epoch, validating: validating)
    }

    func delete(_ record: HealthRecord, epoch: UUID? = nil) async throws {
        try await mutate(.delete(record), epoch: epoch ?? self.epoch)
    }

    func restore(_ records: [HealthRecord], epoch: UUID? = nil) async throws {
        try await mutate(.restore(records), epoch: epoch ?? self.epoch)
    }

    func syncState(channel: String, epoch: UUID) async throws -> HealthSyncState {
        let access = try readyAccess(epoch: epoch)
        let state: HealthSyncState = try await enqueueWrite {
            try access.check()
            if let state = self.syncStates[channel] {
                return state
            }
            let state = try await self.storage.syncState(channel: channel, access: access)
            try Task.checkCancellation()
            try access.check()
            self.syncStates[channel] = state

            return state
        }
        try Task.checkCancellation()
        try access.check()

        return state
    }

    func markSyncPending(
        channel: String, epoch: UUID, expected: [HealthRecord], records: [HealthRecord], version: Int64
    ) async throws {
        let access = try readyAccess(epoch: epoch)
        let storage = storage
        try await enqueueWrite {
            try await storage.markSyncPending(
                channel: channel, access: access, expected: expected, records: records, version: version
            )
            try access.check()
            self.syncStates.removeValue(forKey: channel)
        }
    }

    func applySync(
        channel: String, epoch: UUID, expected: [HealthRecord], records: [HealthRecord], version: Int64,
        remoteBaseline: [HealthRecord]? = nil
    ) async throws {
        let access = try readyAccess(epoch: epoch)
        let storage = storage
        try await enqueueWrite { [weak self] in
            let changed = try await storage.applySync(
                channel: channel, access: access, expected: expected, records: records, version: version,
                remoteBaseline: remoteBaseline
            )
            guard let self, self.access === access else { throw HealthStorageError.contextChanged }
            if changed {
                syncStates.removeAll()
            }
            syncStates[channel] = HealthSyncState(version: version, base: remoteBaseline ?? records, local: records)
            guard changed else { return }
            self.records = records.sorted(by: Self.newestFirst)
            didWrite?()
        }
    }

    func occupiedDiaries(_ ids: Set<UUID>) async throws -> Set<UUID> {
        try await storage.occupiedDiaries(ids)
    }

    @discardableResult
    func purge(
        _ ids: Set<UUID>? = nil, scopes: Set<String>, unboundLocalDiaries: Set<UUID> = []
    ) async throws -> [UUID: Set<UUID>] {
        pendingPurges += 1
        defer {
            pendingPurges -= 1
            if pendingPurges == 0 {
                retry()
            }
        }
        syncStates.removeAll()
        if let babyID, ids?.contains(babyID) ?? true {
            bind(babyID: nil, scope: nil)
        }
        let storage = storage
        let operation = queueOperation {
            defer { self.syncStates.removeAll() }
            await self.draftTail?.value
            let unbound = try await storage.unboundLocalDiaries(unboundLocalDiaries, ids: ids)
            try await self.draftDisk.purge(ids, scopes: scopes, unbound: unbound)
            return try await storage.purge(ids, scopes: scopes, unboundLocalDiaries: unboundLocalDiaries)
        }
        return try await operation.value
    }

    #if DEBUG
        func seedNavigationFixture(_ records: [HealthRecord], babyID: UUID) async throws {
            _ = try await storage.write(.restore(records), access: HealthAccess(babyID: babyID, scope: "local"))
        }
    #endif

    func readEditorDraft<T: Codable & Sendable>(
        _ type: T.Type, context: HealthDraftContext, babyID: UUID, epoch: UUID
    ) async throws -> T? {
        let access = try readyAccess(epoch: epoch)
        guard access.babyID == babyID else { throw HealthStorageError.contextChanged }
        await draftTail?.value
        let result = try await draftDisk.read(type, context: context, access: access)
        try Task.checkCancellation()
        guard self.access === access, self.epoch == epoch else { throw HealthStorageError.contextChanged }
        try access.check()
        return result
    }

    func removeEditorDraft(context: HealthDraftContext, babyID: UUID, epoch: UUID) async throws {
        let access = try readyAccess(epoch: epoch)
        guard access.babyID == babyID else { throw HealthStorageError.contextChanged }
        let previous = draftTail
        let disk = draftDisk
        let operation = Task {
            await previous?.value
            try await disk.remove(context, access: access)
        }
        draftTail = Task { _ = await operation.result }
        try await operation.value
    }

    /// Keep write/remove ordering independent of SwiftUI task cancellation.
    @discardableResult
    func queueEditorDraft(
        _ value: (some Codable & Sendable)?, context: HealthDraftContext, babyID: UUID, epoch: UUID
    ) -> Task<Void, Never>? {
        guard let access = try? readyAccess(epoch: epoch), access.babyID == babyID else { return nil }
        let previous = draftTail
        let disk = draftDisk
        let task = Task {
            await previous?.value
            await disk.write(value, context: context, access: access)
        }
        draftTail = task
        return task
    }

    private func mutate(
        _ write: HealthStorage.Write, epoch: UUID, validating: (@MainActor () -> Bool)? = nil
    ) async throws {
        let access = try readyAccess(epoch: epoch)
        let storage = storage
        try await enqueueWrite { [weak self] in
            guard validating?() ?? true else { throw HealthStorageError.conflict }
            let changed = try await storage.write(write, access: access)
            guard let self, self.access === access else { return }
            let affected: Set<UUID> = if case let .delete(record) = write {
                [record.id]
            } else {
                Set(changed.map(\.id))
            }
            guard !affected.isEmpty else { return }
            syncStates.removeAll()
            records = (records.filter { !affected.contains($0.id) } + changed).sorted(by: Self.newestFirst)
            didWrite?()
            syncNow?()
        }
    }

    private func readyAccess(epoch: UUID) throws -> HealthAccess {
        guard epoch == self.epoch else { throw HealthStorageError.contextChanged }
        guard let access, isReady else { throw HealthStorageError.unavailable }

        return access
    }

    private func enqueueWrite<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let operation = queueOperation {
            try Task.checkCancellation()
            return try await work()
        }
        return try await withTaskCancellationHandler {
            try await operation.value
        } onCancel: {
            operation.cancel()
        }
    }

    private func queueOperation<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) -> Task<T, Error> {
        let previous = writeTail
        let operation = Task {
            await previous?.value
            return try await work()
        }
        writeTail = Task { _ = await operation.result }

        return operation
    }

    private nonisolated static func newestFirst(_ lhs: HealthRecord, _ rhs: HealthRecord) -> Bool {
        lhs.createdAt == rhs.createdAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.createdAt > rhs.createdAt
    }
}

/// Entry point identity, never the mutable selections in the draft itself.
struct HealthDraftContext: Codable, Equatable, Sendable {
    let editor: String
    let recordID: UUID?
    let entryItems: [String]
    let entryVisit: UUID?
    var manualDose: HealthVaccineDose?

    static func fact(
        kind: HealthKind, recordID: UUID?, items: [HealthPlanItem], visitID: UUID?, manualDose: HealthVaccineDose?
    ) -> Self {
        if let recordID {
            return Self(editor: "fact-edit", recordID: recordID, entryItems: [], entryVisit: nil)
        }
        var context = Self(
            editor: "fact-\(kind.rawValue)", recordID: nil, entryItems: items.map(\.key).sorted(), entryVisit: visitID
        )
        context.manualDose = manualDose
        return context
    }

    static func visit(recordID: UUID?, rescheduling: Bool, items: [HealthPlanItem]) -> Self {
        Self(
            editor: rescheduling ? "reschedule" : "visit", recordID: recordID,
            entryItems: recordID == nil ? items.map(\.key).sorted() : [], entryVisit: nil
        )
    }
}

private actor HealthDraftDisk {
    let directory: URL?
    private var lastPrune = Date.distantPast
    init(directory: URL?) {
        self.directory = directory
    }

    private struct Envelope<T: Codable & Sendable>: Codable, Sendable {
        let savedAt: Date
        let value: T
    }

    private struct Key: Codable {
        let context: HealthDraftContext
        let localMode: Bool
        let canPromote: Bool
    }

    func read<T: Codable & Sendable>(
        _: T.Type, context: HealthDraftContext, access: HealthAccess
    ) throws -> T? {
        try access.check()
        guard directory != nil else { return nil }
        guard let url = file(context, access: access) else { throw HealthStorageError.unavailable }
        pruneExpired(excluding: url)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if isMissing(error) {
                return nil
            }
            throw HealthStorageError.unavailable
        }
        guard let envelope = try? JSONDecoder().decode(Envelope<T>.self, from: data) else {
            throw HealthStorageError.damagedRecords
        }
        guard Date().timeIntervalSince(envelope.savedAt) < 14 * 24 * 60 * 60 else {
            try removeIfPresent(url)
            return nil
        }
        return envelope.value
    }

    func remove(_ context: HealthDraftContext, access: HealthAccess) throws {
        try access.check()
        guard directory != nil else { return }
        guard let url = file(context, access: access) else { throw HealthStorageError.unavailable }
        try removeIfPresent(url)
    }

    func write(_ value: (some Codable & Sendable)?, context: HealthDraftContext, access: HealthAccess) {
        guard (try? access.check()) != nil, let url = file(context, access: access) else { return }
        pruneExpired(excluding: url)
        if let value {
            do {
                guard var root = directory else { return }
                var directoryAttributes: [FileAttributeKey: Any] = [:]
                var options: Data.WritingOptions = [.atomic]
                #if os(iOS)
                    directoryAttributes[.protectionKey] = FileProtectionType.complete
                    options.insert(.completeFileProtection)
                #endif
                let manager = FileManager.default
                try manager.createDirectory(
                    at: root,
                    withIntermediateDirectories: true,
                    attributes: directoryAttributes
                )
                var excluded = URLResourceValues()
                excluded.isExcludedFromBackup = true
                try root.setResourceValues(excluded)
                try manager.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                    attributes: directoryAttributes
                )
                try access.check()
                let bytes = try JSONEncoder().encode(Envelope(savedAt: Date(), value: value))
                try bytes.write(to: url, options: options)
            } catch {
                // A draft is best-effort and must not prevent editing/saving a real record.
                // Do not log private values or paths.
            }
        } else {
            try? removeIfPresent(url)
        }
    }

    private func file(_ context: HealthDraftContext, access: HealthAccess) -> URL? {
        let key = Key(
            context: context,
            localMode: access.localMode, canPromote: access.promoteLocal
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let bytes = try? encoder.encode(key) else { return nil }
        return scopeDirectory(access.scope)?
            .appendingPathComponent(access.babyID.uuidString, isDirectory: true)
            .appendingPathComponent(digest(bytes) + ".json")
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func scopeDirectory(_ scope: String) -> URL? {
        directory?.appendingPathComponent(digest(Data(scope.utf8)), isDirectory: true)
    }

    func purge(_ ids: Set<UUID>?, scopes: Set<String>, unbound: Set<UUID>) throws {
        guard ids?.isEmpty != true else { return }
        for scope in scopes {
            guard let folder = scopeDirectory(scope) else { continue }
            if let ids {
                for id in ids {
                    try removeIfPresent(folder.appendingPathComponent(id.uuidString, isDirectory: true))
                }
            } else {
                try removeIfPresent(folder)
            }
        }
        if let local = scopeDirectory("local") {
            for id in unbound {
                try removeIfPresent(local.appendingPathComponent(id.uuidString, isDirectory: true))
            }
        }
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            if isMissing(error) {
                return
            }
            throw error
        }
    }

    private func isMissing(_ error: Error) -> Bool {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        return nsError.domain == NSCocoaErrorDomain
            && (nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError)
            && (underlying == nil || (underlying?.domain == NSPOSIXErrorDomain && underlying?.code == Int(ENOENT)))
    }

    private func pruneExpired(excluding current: URL) {
        let now = Date()
        guard now.timeIntervalSince(lastPrune) >= 24 * 60 * 60 else { return }
        lastPrune = now
        guard let directory,
              let files = FileManager.default.enumerator(
                  at: directory, includingPropertiesForKeys: [.contentModificationDateKey],
                  options: [.skipsHiddenFiles]
              )
        else { return }
        for case let url as URL in files where url.pathExtension == "json" && url != current {
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let modified, now.timeIntervalSince(modified) >= 14 * 24 * 60 * 60 {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
