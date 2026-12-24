@preconcurrency import CoreData
import Foundation

let milestoneTransactionAuthor = "Malysh.milestones"

@MainActor
protocol MilestoneRepository: AnyObject {
    func fetch(babyID: UUID, generation: UUID) async throws -> [MilestoneSnapshot]
    func generate(babyID: UUID, generation: UUID, asOf: Date) async throws -> [MilestoneSnapshot]
    func refresh(id: MilestoneID, generation: UUID, asOf: Date) async throws -> MilestoneSnapshot
    func waitForPendingOperations() async
}

enum MilestoneRepositoryFailure: LocalizedError {
    case unavailable, readOnly, importPending, notReached

    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "Дневник недоступен.")
        case .readOnly: String(localized: "Нет права обновлять достижения этого дневника.")
        case .importPending: String(localized: "Дождитесь загрузки дневника из iCloud.")
        case .notReached: String(localized: "Это достижение пока недоступно.")
        }
    }
}

@MainActor
final class CoreDataMilestoneRepository: MilestoneRepository {
    private let persistence: Persistence

    init(persistence: Persistence) {
        self.persistence = persistence
    }

    func fetch(babyID: UUID, generation: UUID) async throws -> [MilestoneSnapshot] {
        try await run(babyID: babyID, generation: generation, asOf: Date(), operation: .fetch)
    }

    func generate(babyID: UUID, generation: UUID, asOf: Date) async throws -> [MilestoneSnapshot] {
        try await run(babyID: babyID, generation: generation, asOf: asOf, operation: .generate)
    }

    func refresh(id: MilestoneID, generation: UUID, asOf: Date) async throws -> MilestoneSnapshot {
        let snapshots = try await run(
            babyID: id.babyID,
            generation: generation,
            asOf: asOf,
            operation: .refresh(id.kind)
        )
        guard let snapshot = snapshots.first(where: { $0.id == id }) else {
            throw MilestoneRepositoryFailure.notReached
        }
        return snapshot
    }

    func waitForPendingOperations() async {
        await persistence.waitForMilestoneOperations()
    }

    private func run(babyID: UUID, generation: UUID, asOf: Date, operation: MilestoneRepositoryOperation)
        async throws -> [MilestoneSnapshot]
    {
        await waitForPendingOperations()
        try checkGeneration(generation)
        persistence.milestoneOperationRunning = true
        defer { persistence.finishMilestoneOperation() }

        let transaction = MilestoneRepositoryTransaction(container: persistence.container)
        let cloudOpenedAt = persistence.milestoneCloudOpenedAt
        let cloudFallback = persistence.milestoneCloudFallback
        return try await withTaskCancellationHandler {
            let result: [MilestoneSnapshot]
            do {
                let root = try await transaction.prepare(babyID: babyID)
                let writable = try writeAccess(root: root, generation: generation)
                if case .refresh = operation, !writable {
                    throw MilestoneRepositoryFailure.readOnly
                }
                let effectiveOperation = writable ? operation : .fetch
                result = try await transaction.stage(
                    root: root, operation: effectiveOperation, asOf: asOf,
                    cloudOpenedAt: cloudOpenedAt, cloudFallback: cloudFallback
                )
                try await transaction.verify(root: root)
                if effectiveOperation != .fetch {
                    guard try writeAccess(root: root, generation: generation) else {
                        throw MilestoneRepositoryFailure.readOnly
                    }
                    try await transaction.save()
                    try await transaction.verify(root: root)
                }
                _ = try writeAccess(root: root, generation: generation)
            } catch {
                await transaction.reset()
                throw error
            }
            await transaction.reset()
            try checkGeneration(generation)
            return result
        } onCancel: {
            transaction.cancel()
        }
    }

    private func checkGeneration(_ generation: UUID) throws {
        try Task.checkCancellation()
        guard persistence.isLoaded, persistence.generation == generation else {
            throw Persistence.Failure.diaryChanged
        }
    }

    private func writeAccess(root: MilestoneRepositoryRoot, generation: UUID) throws -> Bool {
        try checkGeneration(generation)
        let coordinator = persistence.container.persistentStoreCoordinator
        guard let objectID = coordinator.managedObjectID(forURIRepresentation: root.uri),
              let store = objectID.persistentStore, store.identifier == root.storeID
        else { throw Persistence.Failure.diaryChanged }
        if store == persistence.privateStore {
            return !store.isReadOnly
        }
        guard store == persistence.sharedStore else { throw Persistence.Failure.diaryChanged }
        guard !persistence.milestoneCloudFallback else { throw MilestoneRepositoryFailure.unavailable }
        switch WatchPhoneSync.checkSharedAccess(objectID, persistence: persistence) {
        case .readWrite: return !store.isReadOnly
        case .readOnly: return false
        case .unavailable, .resolving: throw MilestoneRepositoryFailure.unavailable
        }
    }
}

extension Persistence {
    func waitForMilestoneOperations() async {
        while milestoneOperationRunning {
            await withCheckedContinuation { milestoneOperationWaiters.append($0) }
        }
    }

    func finishMilestoneOperation() {
        milestoneOperationRunning = false
        let waiters = milestoneOperationWaiters
        milestoneOperationWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}
