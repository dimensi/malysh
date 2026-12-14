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
    @ObservationIgnored var didWrite: (() -> Void)?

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
        try await mutate(.commit(creating: creating, updating: updating), epoch: epoch)
    }

    func delete(_ record: HealthRecord, epoch: UUID? = nil) async throws {
        try await mutate(.delete(record), epoch: epoch ?? self.epoch)
    }

    func restore(_ records: [HealthRecord], epoch: UUID? = nil) async throws {
        try await mutate(.restore(records), epoch: epoch ?? self.epoch)
    }

    func occupiedDiaries(_ ids: Set<UUID>) async throws -> Set<UUID> {
        try await storage.occupiedDiaries(ids)
    }

    @discardableResult
    func purge(
        _ ids: Set<UUID>? = nil, scopes: Set<String>, unboundLocalDiaries: Set<UUID> = []
    ) async throws -> [UUID: Set<UUID>] {
        if let babyID, ids?.contains(babyID) ?? true {
            bind(babyID: nil, scope: nil)
        }
        return try await storage.purge(ids, scopes: scopes, unboundLocalDiaries: unboundLocalDiaries)
    }

    #if DEBUG
        func seedNavigationFixture(_ records: [HealthRecord], babyID: UUID) async throws {
            _ = try await storage.write(.restore(records), access: HealthAccess(babyID: babyID, scope: "local"))
        }
    #endif

    private func mutate(_ write: HealthStorage.Write, epoch: UUID) async throws {
        guard epoch == self.epoch else { throw HealthStorageError.contextChanged }
        guard let access, isReady else { throw HealthStorageError.unavailable }
        try Task.checkCancellation()
        let storage = storage
        let previous = writeTail
        let operation = Task { [weak self] in
            await previous?.value
            try Task.checkCancellation()
            let changed = try await storage.write(write, access: access)
            guard let self, self.access === access else { return }
            let affected: Set<UUID> = if case let .delete(record) = write {
                [record.id]
            } else {
                Set(changed.map(\.id))
            }
            guard !affected.isEmpty else { return }
            records = (records.filter { !affected.contains($0.id) } + changed).sorted(by: Self.newestFirst)
            didWrite?()
        }
        let tail = Task { _ = await operation.result }
        writeTail = tail
        try await withTaskCancellationHandler {
            try await operation.value
        } onCancel: {
            operation.cancel()
        }
    }

    private nonisolated static func newestFirst(_ lhs: HealthRecord, _ rhs: HealthRecord) -> Bool {
        lhs.createdAt == rhs.createdAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.createdAt > rhs.createdAt
    }
}
