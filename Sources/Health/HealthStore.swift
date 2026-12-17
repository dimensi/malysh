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
    @ObservationIgnored private var syncStates: [String: HealthSyncState] = [:]
    @ObservationIgnored var didWrite: (() -> Void)?
    @ObservationIgnored var syncNow: (() -> Void)?
    @ObservationIgnored var hasActiveHealthSync: (() -> Bool)?

    var optionalVaccinationNotice: String {
        if hasActiveHealthSync?() == true {
            return "Для этого дневника активна семейная синхронизация здоровья. Дополнительные курсы пока несовместимы с ней. Можно записать обычную прививку вручную."
        }
        return "Дополнительные прививки хранятся локально. После сохранения включить семейную синхронизацию здоровья для этого дневника пока нельзя, даже если выключить курс."
    }
    @ObservationIgnored var currentAuthor: (() -> String?)?

    init(inMemory: Bool = false, testing: Bool = ProcessInfo.processInfo.arguments.contains("--ui-testing"),
         directory: URL? = nil)
    {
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
        guard let access, !isReady, loadTask == nil else { return }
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

    func create(_ records: [HealthRecord], epoch: UUID) async throws {
        try await commit(creating: records, updating: [], epoch: epoch)
    }

    func save(_ records: [HealthRecord], epoch: UUID? = nil) async throws {
        try await commit(creating: [], updating: records, epoch: epoch ?? self.epoch)
    }

    func commit(creating: [HealthRecord], updating: [HealthRecord], epoch: UUID) async throws {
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
        try await mutate(.commit(creating: created, updating: updating), epoch: epoch)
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
            guard !self.records.contains(where: \.hasOptionalVaccinationData),
                  !records.contains(where: \.hasOptionalVaccinationData) else {
                throw HealthSyncError.optionalVaccinationUnsupported
            }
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
        syncStates.removeAll()
        if let babyID, ids?.contains(babyID) ?? true {
            bind(babyID: nil, scope: nil)
        }
        let storage = storage
        let operation = queueOperation {
            defer { self.syncStates.removeAll() }
            return try await storage.purge(ids, scopes: scopes, unboundLocalDiaries: unboundLocalDiaries)
        }
        return try await operation.value
    }

    #if DEBUG
        func seedNavigationFixture(_ records: [HealthRecord], babyID: UUID) async throws {
            _ = try await storage.write(.restore(records), access: HealthAccess(babyID: babyID, scope: "local"))
        }
    #endif

    private func mutate(_ write: HealthStorage.Write, epoch: UUID) async throws {
        let access = try readyAccess(epoch: epoch)
        let storage = storage
        try await enqueueWrite { [weak self] in
            // Recheck on the serialized write queue, including imports and drafts opened before joining.
            if self?.hasActiveHealthSync?() == true,
               self?.records.contains(where: \.hasOptionalVaccinationData) == false {
                let incoming: [HealthRecord] = switch write {
                case let .commit(creating, updating): creating + updating
                case let .restore(records): records
                case .delete: []
                }
                if incoming.contains(where: \.hasOptionalVaccinationData) {
                    throw HealthStorageError.incompatibleSharedCalendar
                }
            }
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
