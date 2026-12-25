import CryptoKit
import Foundation
import Observation

struct HealthPurgeResult: Sendable {
    let removed: [UUID: Set<UUID>]
    let preserved: Set<UUID>

    subscript(_ id: UUID) -> Set<UUID>? {
        removed[id]
    }
}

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
    @ObservationIgnored private var draftScope: String?
    @ObservationIgnored private var draftBound = false
    @ObservationIgnored private var removingDraftIDs: Set<UUID> = []
    @ObservationIgnored private var pendingPurges = 0
    @ObservationIgnored private var syncStates: [String: HealthSyncState] = [:]
    @ObservationIgnored var didWrite: (() -> Void)?
    @ObservationIgnored var didLoad: (() -> Void)?
    @ObservationIgnored var syncNow: (() -> Void)?
    @ObservationIgnored var currentAuthor: (() -> String?)?
    #if DEBUG
        @ObservationIgnored var beforePurgeValidation: (() async throws -> Void)?
    #endif

    init(inMemory: Bool = false, testing: Bool = ProcessInfo.processInfo.arguments.contains("--ui-testing"),
         directory: URL? = nil)
    {
        storage = HealthStorage(inMemory: inMemory, testing: testing, directory: directory)
    }

    func bind(babyID: UUID?, scope: String?, promoteLocal: Bool = false, localMode: Bool = false,
              writable: Bool = true, rootURI: URL? = nil)
    {
        if let access, access.babyID == babyID, access.scope == scope, access.promoteLocal == promoteLocal,
           access.localMode == localMode, access.writable == writable, access.rootURI == rootURI
        {
            return
        }
        if access == nil, babyID == nil {
            return
        }
        access?.invalidate()
        access = nil
        removingDraftIDs.removeAll()
        draftScope = nil
        draftBound = false
        loadTask?.cancel()
        loadTask = nil
        epoch = UUID()
        syncStates.removeAll()
        records = []
        self.babyID = nil
        isReady = false
        error = nil
        guard let babyID, let scope else { return }
        let access = HealthAccess(babyID: babyID, scope: scope, promoteLocal: promoteLocal, localMode: localMode,
                                  writable: writable, rootURI: rootURI)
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
                await self?.draftTail?.value
                let snapshot = try await storage.readWithDraftBinding(access)
                guard !Task.isCancelled, let self, self.access === access else { return }
                let scope = access.localMode && snapshot.isBound ? access.scope : snapshot.scope
                try? await storage.withDraft {
                    try $0.finishFirstBinding(scope: scope, bound: snapshot.isBound, access: access)
                }
                guard !Task.isCancelled, self.access === access else { return }
                draftScope = scope
                draftBound = snapshot.isBound
                records = snapshot.records.sorted(by: Self.newestFirst)
                error = snapshot.hasDamage ? HealthStorageError.damagedRecords.localizedDescription : nil
                isReady = true
                didLoad?()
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
        return (try? access.checkWritable()) != nil
    }

    func calendarVisitIdentity(_ visit: HealthRecord, epoch: UUID) async throws -> HealthCalendarVisitIdentity {
        let access = try readyAccess(epoch: epoch)
        let identity = try await storage.calendarVisitIdentity(visit, access: access)
        guard self.access === access, self.epoch == epoch else { throw HealthStorageError.contextChanged }
        try access.check()
        return identity
    }

    func calendarRecord(
        _ identity: HealthCalendarVisitIdentity, epoch: UUID
    ) async throws -> HealthCalendarIntegrationStore.Record {
        guard try readyAccess(epoch: epoch) === identity.access else { throw HealthStorageError.contextChanged }
        let record = try await storage.calendarRecord(identity)
        guard access === identity.access, self.epoch == epoch else { throw HealthStorageError.contextChanged }
        return record
    }

    func writeCalendar(
        _ write: HealthStorage.CalendarWrite, identity: HealthCalendarVisitIdentity, expectedRevision: UUID?,
        epoch: UUID
    ) async throws {
        guard try readyAccess(epoch: epoch) === identity.access else { throw HealthStorageError.contextChanged }
        try await storage.writeCalendar(write, identity: identity, expectedRevision: expectedRevision)
    }

    func applyCalendarTime(
        _ record: HealthRecord, request: HealthStorage.CalendarTimeRequest, epoch: UUID
    ) async throws -> Bool {
        let identity = request.identity
        guard try readyAccess(epoch: epoch) === identity.access else { throw HealthStorageError.contextChanged }
        return try await enqueueWrite {
            guard self.access === identity.access else { throw HealthStorageError.contextChanged }
            let committed = try await self.storage.applyCalendarTime(record, request: request)
            guard self.access === identity.access else { return committed.savedLink }
            self.syncStates.removeAll()
            self.records = (self.records.filter { $0.id != committed.record.id } + [committed.record])
                .sorted(by: Self.newestFirst)
            self.didWrite?()
            self.syncNow?()
            return committed.savedLink
        }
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

    func restorePaired(_ records: [HealthRecord], receipt: HealthRecoveryReceipt, epoch: UUID) async throws {
        try await mutate(.pairedRestore(records, receipt), epoch: epoch)
    }

    func clearRecoveryReceipt(_ receipt: HealthRecoveryReceipt) async throws {
        try await storage.clearRecoveryReceipt(receipt)
    }

    func clearOrphanedRecoveryReceipt() async throws {
        try await storage.clearOrphanedRecoveryReceipt()
    }

    var isReadOnly: Bool {
        access?.writable == false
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
        try access.checkWritable()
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
            guard let self, self.access === access else { throw HealthStorageError.contextChanged }
            let ids = Set(expected.map(\.id)).subtracting(records.map(\.id))
            removingDraftIDs.formUnion(ids)
            defer {
                if self.access === access {
                    removingDraftIDs.subtract(ids)
                }
            }
            let changed = try await withDraftQueue {
                try await storage.applySync(
                    channel: channel, access: access, expected: expected, records: records, version: version,
                    remoteBaseline: remoteBaseline, draftLocation: self.draftLocation(access)
                )
            }
            guard self.access === access else { throw HealthStorageError.contextChanged }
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

    /// The deletion journal remains present until this marker is durable.
    func preserveAmbiguousDiary(_ id: UUID) async throws {
        if babyID == id {
            bind(babyID: nil, scope: nil)
        }
        let operation = queueOperation {
            await self.draftTail?.value
            try await self.storage.preserveAmbiguousDiary(id)
        }
        try await operation.value
    }

    @discardableResult
    func purge(
        _ ids: Set<UUID>? = nil, scopes: Set<String>, unboundLocalDiaries: Set<UUID> = [],
        expectedRoot: URL? = nil,
        validate: (@MainActor () throws -> Void)? = nil
    ) async throws -> HealthPurgeResult {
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
            #if DEBUG
                try await self.beforePurgeValidation?()
            #endif
            try validate?()
            let checkedScopes = unboundLocalDiaries.isEmpty ? scopes : scopes.union(["local"])
            let preserved = try await storage.preservedDiaries(ids, scopes: checkedScopes, expectedRoot: expectedRoot)
            let selected = ids.map { $0.subtracting(preserved) }
            let unbound = try await storage.unboundLocalDiaries(unboundLocalDiaries, ids: selected)
            let bound = try await storage.boundDiaries(selected)
            try validate?()
            try await storage.withDraft {
                try $0.purge(selected, scopes: scopes, unbound: unbound, bound: bound, preserving: preserved)
            }
            try validate?()
            let removed = try await storage.purge(
                selected, scopes: scopes, unboundLocalDiaries: unboundLocalDiaries
            )
            return HealthPurgeResult(removed: removed, preserved: preserved)
        }
        return try await operation.value
    }

    #if DEBUG
        func closeForTesting() async throws {
            await loadTask?.value
            await writeTail?.value
            await draftTail?.value
            try await storage.closeForTesting()
        }

        func seedNavigationFixture(_ records: [HealthRecord], babyID: UUID) async throws {
            _ = try await storage.write(.restore(records), access: HealthAccess(babyID: babyID, scope: "local"))
        }
    #endif

    func readEditorDraft<T: Codable & Sendable>(
        _ type: T.Type, context: HealthDraftContext, babyID: UUID, epoch: UUID
    ) async throws -> T? {
        let access = try readyAccess(epoch: epoch)
        guard access.babyID == babyID, let scope = draftScope else { throw HealthStorageError.contextChanged }
        let bound = draftBound
        await draftTail?.value
        let result = try await withDraftQueue {
            try await self.storage.withDraft {
                try $0.read(type, context: context, scope: scope, bound: bound, access: access)
            }
        }
        try Task.checkCancellation()
        guard self.access === access, self.epoch == epoch else { throw HealthStorageError.contextChanged }
        try access.check()
        return result
    }

    func removeEditorDraft(
        context: HealthDraftContext, creationID: UUID? = nil, babyID: UUID, epoch: UUID
    ) async throws {
        let access = try readyAccess(epoch: epoch)
        guard access.babyID == babyID, let scope = draftScope else { throw HealthStorageError.contextChanged }
        let bound = draftBound
        try await withDraftQueue {
            try await self.storage.withDraft {
                try $0.remove(context, creationID: creationID, scope: scope, bound: bound, access: access)
            }
        }
    }

    /// Keep write/remove ordering independent of SwiftUI task cancellation.
    @discardableResult
    func queueEditorDraft(
        _ value: (some Codable & Sendable)?, context: HealthDraftContext, creationID: UUID? = nil,
        babyID: UUID, epoch: UUID
    ) -> Task<Void, Never>? {
        guard let access = try? readyAccess(epoch: epoch), access.babyID == babyID,
              let scope = draftScope, context.recordID != nil || creationID != nil,
              creationID.map({ !removingDraftIDs.contains($0) }) ?? true else { return nil }
        let bound = draftBound
        let previous = draftTail
        let storage = storage
        let task = Task {
            await previous?.value
            await storage.withDraft {
                $0.write(value, context: context, creationID: creationID, location: (scope, bound), access: access)
            }
        }
        draftTail = task
        return task
    }

    private func mutate(
        _ write: HealthStorage.Write, epoch: UUID, validating: (@MainActor () -> Bool)? = nil
    ) async throws {
        let access = try readyAccess(epoch: epoch)
        try access.checkWritable()
        let storage = storage
        try await enqueueWrite { [weak self] in
            guard let self, self.access === access else { throw HealthStorageError.contextChanged }
            try access.checkWritable()
            guard validating?() ?? true else { throw HealthStorageError.conflict }
            let deleting = Self.draftDeletion(write)
            if let deleting {
                removingDraftIDs.insert(deleting.id)
            }
            defer {
                if self.access === access, let deleting {
                    removingDraftIDs.remove(deleting.id)
                }
            }
            let changed = try await withDraftQueue {
                try await storage.write(write, access: access, draftLocation: self.draftLocation(access))
            }
            guard self.access === access else { return }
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

    private func draftLocation(_ access: HealthAccess) throws -> (scope: String, bound: Bool) {
        guard self.access === access, let scope = draftScope else { throw HealthStorageError.contextChanged }
        try access.check()
        return (scope, draftBound)
    }

    private func withDraftQueue<T: Sendable>(
        _ work: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        let previous = draftTail
        let operation = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await work()
        }
        draftTail = Task { _ = await operation.result }
        do {
            return try await withTaskCancellationHandler {
                try await operation.value
            } onCancel: {
                operation.cancel()
            }
        } catch let error as HealthStorageError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw HealthStorageError.unavailable
        }
    }

    private static func draftDeletion(_ write: HealthStorage.Write) -> HealthRecord? {
        guard case let .delete(record) = write else { return nil }
        switch record.body {
        case .fact, .visit: return record
        default: return nil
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
            editor: "fact-\(kind.rawValue)", recordID: nil,
            entryItems: visitID == nil ? items.map(\.key).sorted() : [], entryVisit: visitID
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

/// Confined to HealthStorage: its synchronous Core Data transaction may use the
/// disk while the storage actor is blocked in performAndWait, never concurrently.
final class HealthDraftDisk: @unchecked Sendable {
    private static let digestLength = digest(Data()).count
    private static let contextLength = 1 + digestLength
    private static let creationNameLength = contextLength + 1 + digestLength + ".json".count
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
    }

    private nonisolated static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func scopeDirectory(_ scope: String, in directory: URL) -> URL {
        directory.appendingPathComponent(digest(Data(scope.utf8)), isDirectory: true)
    }

    nonisolated static func prepareFirstBinding(directory: URL?, access: HealthAccess, adopted: Bool) throws {
        guard let directory else { return }
        try access.check()
        let local = scopeDirectory("local", in: directory).appendingPathComponent(
            access.babyID.uuidString, isDirectory: true
        )
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: local, includingPropertiesForKeys: nil
            )
        } catch {
            if isMissing(error) || isNotDirectory(error) {
                return
            }
            throw HealthStorageError.unavailable
        }
        let prefix = ".first-owner-"
        let marker = local.appendingPathComponent(prefix + digest(Data(access.scope.utf8)))
        do {
            if adopted, files.contains(where: { $0.pathExtension == "json" }) {
                var options: Data.WritingOptions = [.atomic]
                #if os(iOS)
                    options.insert(.completeFileProtection)
                #endif
                try access.check()
                try Data().write(to: marker, options: options)
            }
            for previous in files where previous.lastPathComponent.hasPrefix(prefix)
                && (!adopted || previous != marker || !files.contains(where: { $0.pathExtension == "json" }))
            {
                try removeIfPresent(previous)
            }
            try access.check()
        } catch {
            throw HealthStorageError.unavailable
        }
    }

    func finishFirstBinding(scope: String, bound: Bool, access: HealthAccess) throws {
        guard bound, scope != "local", let directory else { return }
        try access.check()
        let local = Self.scopeDirectory("local", in: directory).appendingPathComponent(
            access.babyID.uuidString, isDirectory: true
        )
        let marker = local.appendingPathComponent(".first-owner-" + Self.digest(Data(scope.utf8)))
        do {
            _ = try FileManager.default.attributesOfItem(atPath: marker.path)
        } catch {
            if Self.isMissing(error) {
                return
            }
            throw HealthStorageError.unavailable
        }
        let target = Self.scopeDirectory(scope, in: directory).appendingPathComponent(
            access.babyID.uuidString, isDirectory: true
        )
        let manager = FileManager.default
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        try access.check()
        if !manager.fileExists(atPath: target.path) {
            try manager.moveItem(at: local, to: target)
            try Self.removeIfPresent(target.appendingPathComponent(marker.lastPathComponent))
            return
        }
        let sources = try manager.contentsOfDirectory(at: local, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        let targets = try manager.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        guard !sources.contains(where: { source in
            targets.contains {
                $0.lastPathComponent.prefix(Self.contextLength) == source.lastPathComponent.prefix(Self.contextLength)
            }
        }) else { throw HealthStorageError.conflict }
        for source in sources {
            try access.check()
            try manager.moveItem(at: source, to: target.appendingPathComponent(source.lastPathComponent))
        }
        try access.check()
        try Self.removeIfPresent(marker)
        if try manager.contentsOfDirectory(atPath: local.path).isEmpty {
            try Self.removeIfPresent(local)
        }
    }

    func read<T: Codable & Sendable>(
        _: T.Type, context: HealthDraftContext, scope: String, bound: Bool, access: HealthAccess
    ) throws -> T? {
        try access.check()
        guard directory != nil else { return nil }
        try finishFirstBinding(scope: scope, bound: bound, access: access)
        guard let url = try findFile(context, scope: scope, access: access) else { return nil }
        pruneExpired(excluding: url)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if Self.isMissing(error) {
                return nil
            }
            throw HealthStorageError.unavailable
        }
        guard let envelope = try? JSONDecoder().decode(Envelope<T>.self, from: data) else {
            throw HealthStorageError.damagedRecords
        }
        guard Date().timeIntervalSince(envelope.savedAt) < 14 * 24 * 60 * 60 else {
            try Self.removeIfPresent(url)
            return nil
        }
        return envelope.value
    }

    func remove(
        _ context: HealthDraftContext, creationID: UUID?, scope: String, bound: Bool, access: HealthAccess
    ) throws {
        try access.check()
        guard directory != nil else { return }
        do {
            try finishFirstBinding(scope: scope, bound: bound, access: access)
        } catch {
            guard bound, scope != "local", let directory else { throw error }
            let marker = Self.scopeDirectory("local", in: directory)
                .appendingPathComponent(access.babyID.uuidString, isDirectory: true)
                .appendingPathComponent(".first-owner-" + Self.digest(Data(scope.utf8)))
            guard (try? FileManager.default.attributesOfItem(atPath: marker.path)) != nil else { throw error }
            let target = try findFile(context, creationID: creationID, scope: scope, access: access)
            let local = try findFile(context, creationID: creationID, scope: "local", access: access)
            guard creationID != nil || target == nil || local == nil
                || target?.lastPathComponent == local?.lastPathComponent else { throw HealthStorageError.conflict }
            try access.check()
            if let target {
                try Self.removeIfPresent(target)
            }
            try access.check()
            if let local {
                try Self.removeIfPresent(local)
            }
            return
        }
        guard let url = try findFile(context, creationID: creationID, scope: scope, access: access) else { return }
        try Self.removeIfPresent(url)
    }

    func write(
        _ value: (some Codable & Sendable)?, context: HealthDraftContext, creationID: UUID?,
        location: (scope: String, bound: Bool), access: HealthAccess
    ) {
        let (scope, bound) = location
        guard (try? access.check()) != nil,
              (try? finishFirstBinding(scope: scope, bound: bound, access: access)) != nil,
              let url = file(context, creationID: creationID, scope: scope, access: access) else { return }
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
            try? Self.removeIfPresent(url)
        }
    }

    private func file(
        _ context: HealthDraftContext, creationID: UUID?, scope: String, access: HealthAccess
    ) -> URL? {
        let key = Key(context: context)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let bytes = try? encoder.encode(key) else { return nil }
        let kind = context.editor.hasPrefix("fact-") ? "f" : "v"
        let id = creationID.map { "-" + Self.digest(Data($0.uuidString.utf8)) } ?? ""
        return scopeDirectory(scope)?
            .appendingPathComponent(access.babyID.uuidString, isDirectory: true)
            .appendingPathComponent(kind + Self.digest(bytes) + id + ".json")
    }

    private func findFile(
        _ context: HealthDraftContext, creationID: UUID? = nil, scope: String, access: HealthAccess
    ) throws -> URL? {
        guard let base = file(context, creationID: creationID, scope: scope, access: access) else {
            throw HealthStorageError.unavailable
        }
        guard context.recordID == nil, creationID == nil else { return base }
        let folder = base.deletingLastPathComponent()
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        } catch {
            if Self.isMissing(error) {
                return nil
            }
            throw HealthStorageError.unavailable
        }
        let prefix = base.deletingPathExtension().lastPathComponent + "-"
        let matching = files.filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix(prefix) }
        guard matching.count <= 1 else { throw HealthStorageError.conflict }
        return matching.first
    }

    private func scopeDirectory(_ scope: String) -> URL? {
        directory.map { Self.scopeDirectory(scope, in: $0) }
    }

    func consume(_ records: [HealthRecord], location: (scope: String, bound: Bool)?, access: HealthAccess) throws {
        guard let location else { return }
        try consume(records, scope: location.scope, bound: location.bound, access: access)
    }

    func consume(_ records: [HealthRecord], scope: String, bound: Bool, access: HealthAccess) throws {
        guard let directory else { return }
        let suffixes = Set(records.compactMap { record -> String? in
            let kind: String
            switch record.body {
            case .fact: kind = "f"
            case .visit: kind = "v"
            default: return nil
            }
            return kind + "-" + Self.digest(Data(record.id.uuidString.utf8)) + ".json"
        })
        guard !suffixes.isEmpty else { return }
        let target = Self.scopeDirectory(scope, in: directory)
            .appendingPathComponent(access.babyID.uuidString, isDirectory: true)
        try consume(in: target, files: fileNames(in: target), suffixes: suffixes, access: access)
        guard bound, scope != "local" else { return }
        let local = Self.scopeDirectory("local", in: directory)
            .appendingPathComponent(access.babyID.uuidString, isDirectory: true)
        let files = try fileNames(in: local)
        guard files.contains(".first-owner-" + Self.digest(Data(scope.utf8))) else { return }
        try consume(in: local, files: files, suffixes: suffixes, access: access)
    }

    private func consume(in folder: URL, files: [String], suffixes: Set<String>, access: HealthAccess) throws {
        for name in files where name.utf8.count == Self.creationNameLength && suffixes.contains(where: { suffix in
            name.hasPrefix(String(suffix.prefix(1))) && name.hasSuffix(String(suffix.dropFirst()))
        }) {
            try access.check()
            try Self.removeIfPresent(folder.appendingPathComponent(name))
        }
    }

    private func fileNames(in folder: URL) throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch {
            if Self.isMissing(error) {
                return []
            }
            throw error
        }
    }

    func purge(
        _ ids: Set<UUID>?, scopes: Set<String>, unbound: Set<UUID>, bound: Set<UUID>,
        preserving: Set<UUID> = []
    ) throws {
        guard ids?.isEmpty != true else { return }
        try purgePending(ids, scopes: scopes, bound: bound.subtracting(preserving))
        for scope in scopes where scope != "local" {
            guard let folder = scopeDirectory(scope) else { continue }
            try purgeScope(folder, ids: ids, preserving: preserving)
        }
        if let local = scopeDirectory("local") {
            var candidates = unbound
            if scopes.contains("local") {
                let selected = try ids ?? Set(fileNames(in: local).compactMap(UUID.init(uuidString:)))
                candidates.formUnion(selected.subtracting(bound))
            }
            for id in candidates.subtracting(preserving) {
                try Self.removeIfPresent(local.appendingPathComponent(id.uuidString, isDirectory: true))
            }
        }
    }

    private func purgeScope(_ folder: URL, ids: Set<UUID>?, preserving: Set<UUID>) throws {
        if let ids {
            for id in ids {
                try Self.removeIfPresent(folder.appendingPathComponent(id.uuidString, isDirectory: true))
            }
        } else if preserving.isEmpty {
            try Self.removeIfPresent(folder)
        } else {
            for name in try fileNames(in: folder) {
                if let id = UUID(uuidString: name), preserving.contains(id) {
                    continue
                }
                try Self.removeIfPresent(folder.appendingPathComponent(name))
            }
        }
    }

    private func purgePending(_ ids: Set<UUID>?, scopes: Set<String>, bound: Set<UUID>) throws {
        guard !scopes.isEmpty, !bound.isEmpty else { return }
        if let local = scopeDirectory("local") {
            let folders: [URL]
            if let ids {
                folders = bound.intersection(ids).map {
                    local.appendingPathComponent($0.uuidString, isDirectory: true)
                }
            } else {
                do {
                    folders = try FileManager.default.contentsOfDirectory(at: local, includingPropertiesForKeys: nil)
                } catch {
                    if Self.isMissing(error) {
                        folders = []
                    } else {
                        throw error
                    }
                }
            }
            let owners = Set(scopes.map { scope in
                scope.hasPrefix("offline:") ? String(scope.dropFirst("offline:".count)) : scope
            }.filter { $0.hasPrefix("account:") }.map { ".first-owner-" + Self.digest(Data($0.utf8)) })
            for folder in folders {
                guard bound.contains(where: { $0.uuidString == folder.lastPathComponent }) else { continue }
                let files: [String]
                do {
                    files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                } catch {
                    if Self.isMissing(error) {
                        continue
                    }
                    throw error
                }
                if files.contains(where: { owners.contains($0) }) {
                    try Self.removeIfPresent(folder)
                }
            }
        }
    }

    private nonisolated static func removeIfPresent(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            if isMissing(error) {
                return
            }
            throw error
        }
    }

    private nonisolated static func isMissing(_ error: Error) -> Bool {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        return nsError.domain == NSCocoaErrorDomain
            && (nsError.code == NSFileNoSuchFileError || nsError.code == NSFileReadNoSuchFileError)
            && (underlying == nil || (underlying?.domain == NSPOSIXErrorDomain && underlying?.code == Int(ENOENT)))
    }

    private nonisolated static func isNotDirectory(_ error: Error) -> Bool {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        return (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOTDIR))
            || (underlying?.domain == NSPOSIXErrorDomain && underlying?.code == Int(ENOTDIR))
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
        let local = Self.scopeDirectory("local", in: directory)
        var pendingFolders: [URL: Bool] = [:]
        for case let url as URL in files where url.pathExtension == "json" && url != current {
            let folder = url.deletingLastPathComponent()
            if folder.deletingLastPathComponent() == local {
                let pending = pendingFolders[folder] ?? {
                    let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
                    let pending = names?.contains(where: { $0.hasPrefix(".first-owner-") }) ?? true
                    pendingFolders[folder] = pending
                    return pending
                }()
                if pending {
                    continue
                }
            }
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let modified, now.timeIntervalSince(modified) >= 14 * 24 * 60 * 60 {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
