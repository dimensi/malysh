import Foundation
import Network
import Observation

enum HealthSyncFailureIssue: Equatable, Sendable {
    case damaged
    case tooLarge
}

enum HealthCopyInspection: Equatable {
    case missingKey
    case keyReadFailed
    case absent(version: Int64, keySuffix: String, keyFingerprint: String, deletionRevision: UInt64)
    case present(version: Int64, keySuffix: String, keyFingerprint: String, deletionRevision: UInt64)
}

enum HealthDeletionBarrierResult: Equatable {
    case missingKey, keyReadFailed, changed
    case applied(revision: UInt64)
}

enum HealthDeletionStatusResult: Equatable {
    case missingKey, keyReadFailed, changed
    case status(HealthDeletionRemoteStatus)
}

enum HealthDeletionCommand: Sendable {
    case prepare(operationID: UUID, mode: HealthDiaryDeletionMode, version: Int64, revision: UInt64)
    case abandon(operationID: UUID, mode: HealthDiaryDeletionMode, version: Int64, revision: UInt64)
    case resolve(operationID: UUID, commit: Bool)
}

struct HealthDeletionStatusIntent: Sendable {
    let operationID: UUID
    let mode: HealthDiaryDeletionMode
    let version: Int64
    let revision: UInt64
    let keyFingerprint: String
}

enum HealthSyncPhase: Equatable, Sendable {
    case unavailable
    case disabled
    case invalidCode
    case synced
    case readOnly
    case conflict
    case deleted
    case failure(String)

    var label: String {
        switch self {
        case .unavailable: String(localized: "Синхронизация недоступна")
        case .disabled: String(localized: "Синхронизация выключена")
        case .invalidCode: String(localized: "Неверный код подключения")
        case .synced: String(localized: "Синхронизировано")
        case .readOnly: String(localized: "Синхронизация: только чтение")
        case .conflict: String(localized: "Есть конфликт изменений")
        case .deleted: String(localized: "Облачная копия удалена")
        case let .failure(message): message
        }
    }

    var hasIssue: Bool {
        switch self {
        case .unavailable, .disabled, .synced, .conflict: false
        default: true
        }
    }
}

@MainActor @Observable
final class HealthSyncController {
    typealias Exchange = @Sendable (
        HealthSyncContext, String, Int64, Data, [HealthRecord]?, Data?, [HealthRecord], Int64?
    ) async throws -> HealthSyncReply
    typealias DeletionExchange = @Sendable (HealthSyncContext, HealthDeletionCommand, Data) async throws -> UInt64
    typealias DeletionStatusExchange = @Sendable (
        HealthSyncContext, UUID, HealthDiaryDeletionMode, Int64, UInt64, Data
    ) async throws -> HealthDeletionRemoteStatus
    typealias AccessOnlyExchange = @Sendable (HealthSyncContext, HealthDeletionCommand) async throws -> UInt64
    typealias AccessOnlyStatusExchange = @Sendable (
        HealthSyncContext, UUID, UInt64
    ) async throws -> HealthDeletionRemoteStatus

    @MainActor struct Keys {
        let load: (String) throws -> Data?
        let save: (Data, String) throws -> Void
        let remove: (String) throws -> Void
        let generate: () -> Data

        static let keychain = Self(
            load: HealthSyncKeys.load, save: HealthSyncKeys.save, remove: HealthSyncKeys.remove,
            generate: HealthSyncKeys.generate
        )
    }

    private(set) var phase: HealthSyncPhase = .unavailable {
        didSet {
            if case .failure = phase {} else {
                failureIssue = nil
            }
        }
    }

    private(set) var failureIssue: HealthSyncFailureIssue?

    var status: String {
        phase.label
    }

    private(set) var busy = false
    private(set) var lastSuccessfulSync: Date?
    var code: String? {
        isOwner && !rotating ? key?.base64EncodedString() : nil
    }

    var connected: Bool {
        key != nil
    }

    var hasConflict: Bool {
        conflict != nil
    }

    var isOwner: Bool {
        context?.membership.diary.isOwner == true
    }

    var available: Bool {
        context != nil
    }

    private var context: HealthSyncContext?
    private var key: Data?
    private var rotating = false
    private var conflict: Conflict?
    @ObservationIgnored private let exchange: Exchange
    @ObservationIgnored private let deletionExchange: DeletionExchange
    @ObservationIgnored private let deletionStatusExchange: DeletionStatusExchange
    @ObservationIgnored private let accessOnlyExchange: AccessOnlyExchange
    @ObservationIgnored private let accessOnlyStatusExchange: AccessOnlyStatusExchange
    @ObservationIgnored private let keys: Keys
    @ObservationIgnored private weak var store: HealthStore?
    @ObservationIgnored private var epoch: UUID?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var active = false
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var needsSync = false
    @ObservationIgnored private var readOnly = false
    @ObservationIgnored private var accessRevoked = false
    @ObservationIgnored private var retryAt: ContinuousClock.Instant?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var lastSync: ContinuousClock.Instant?
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var monitorID: UUID?
    @ObservationIgnored private var wasOffline = false

    private struct Session {
        let context: HealthSyncContext
        let store: HealthStore
        let epoch: UUID
        let generation: UUID
        var channel: String {
            context.channel
        }

        var rotationChannel: String {
            channel + ".rotation"
        }

        var startChannel: String {
            channel + ".start"
        }
    }

    private struct Conflict: Equatable, Sendable {
        let baselineVersion: Int64
        let remoteVersion: Int64
        let local: [HealthRecord]
        let remote: [HealthRecord]
    }

    private struct MergeResult: Sendable {
        let conflict: Conflict
        let records: [HealthRecord]?
        let changed: Bool
    }

    private struct Write {
        let version: Int64
        let key: Data
        let records: [HealthRecord]
        let base: [HealthRecord]
        let action: String
        var canFallBackToPush = true
    }

    private enum Setup {
        case start, join
    }

    private enum JoinError: Error {
        case missingCopy
    }

    convenience init() {
        self.init(exchange: { context, action, version, key, records, newKey, base, replayVersion in
            try await HealthSyncTransport(context: context).exchange(
                action: action, version: version, key: key, records: records, newKey: newKey, base: base,
                replayVersion: replayVersion
            )
        }, keys: .keychain)
    }

    init(
        exchange: @escaping Exchange, keys: Keys,
        deletionExchange: @escaping DeletionExchange = { context, command, key in
            let transport = HealthSyncTransport(context: context)
            switch command {
            case let .prepare(operationID, mode, version, revision):
                return try await transport.prepareDiaryDeletion(
                    key: key, operationID: operationID, mode: mode, version: version, revision: revision
                )
            case let .abandon(operationID, mode, version, revision):
                return try await transport.abandonDiaryDeletion(
                    key: key, operationID: operationID, mode: mode, version: version, revision: revision
                )
            case let .resolve(operationID, commit):
                return try await transport.resolveDiaryDeletion(
                    key: key, operationID: operationID, commit: commit
                )
            }
        },
        deletionStatusExchange: @escaping DeletionStatusExchange = { context, id, mode, version, revision, key in
            try await HealthSyncTransport(context: context).diaryDeletionStatus(
                key: key, operationID: id, mode: mode, version: version, revision: revision
            )
        },
        accessOnlyExchange: @escaping AccessOnlyExchange = { context, command in
            let transport = HealthSyncTransport(context: context)
            switch command {
            case let .prepare(id, mode, version, revision):
                guard mode == .accessOnly, version == 0 else { throw HealthSyncError.permission }
                return try await transport.prepareAccessOnlyDeletion(operationID: id, revision: revision)
            case let .abandon(id, mode, version, revision):
                return try await transport.abandonDiaryDeletion(
                    key: nil, operationID: id, mode: mode, version: version, revision: revision
                )
            case let .resolve(id, commit):
                return try await transport.resolveAccessOnlyDeletion(
                    operationID: id, commit: commit
                )
            }
        },
        accessOnlyStatusExchange: @escaping AccessOnlyStatusExchange = { context, id, revision in
            try await HealthSyncTransport(context: context)
                .accessOnlyDeletionStatus(operationID: id, revision: revision)
        }
    ) {
        self.exchange = exchange
        self.keys = keys
        self.deletionExchange = deletionExchange
        self.deletionStatusExchange = deletionStatusExchange
        self.accessOnlyExchange = accessOnlyExchange
        self.accessOnlyStatusExchange = accessOnlyStatusExchange
    }

    /// Inspects the exact owner's copy without changing the key, share, or relay.
    /// A missing local key cannot establish whether a remote copy exists.
    func inspectCopyForDiaryRemoval(_ context: HealthSyncContext) async throws -> HealthCopyInspection {
        try Task.checkCancellation()
        guard context.membership.diary.isOwner,
              context.membership.diary.ownerRecordName == context.membership.account
        else { throw HealthSyncError.permission }
        let suffixes = [".rotation", "", ".start"]
        var available: [(String, Data)] = []
        do {
            for suffix in suffixes {
                if let key = try keys.load(context.channel + suffix) {
                    guard key.count == 32 else { return .keyReadFailed }
                    available.append((suffix, key))
                }
            }
        } catch {
            return .keyReadFailed
        }
        guard !available.isEmpty else { return .missingKey }
        for (suffix, key) in available {
            try Task.checkCancellation()
            do {
                let reply = try await exchange(context, "inspect", 0, key, nil, nil, [], nil)
                try Task.checkCancellation()
                try validateHealthHead(reply)
                guard let revision = reply.deletionRevision else { throw HealthSyncError.damaged }
                let fingerprint = try HealthSyncCrypto.deletionKeyFingerprint(key)
                if reply.missing {
                    return .absent(version: reply.version, keySuffix: suffix, keyFingerprint: fingerprint,
                                   deletionRevision: revision)
                }
                return .present(version: reply.version, keySuffix: suffix, keyFingerprint: fingerprint,
                                deletionRevision: revision)
            } catch HealthSyncError.code {
                continue
            }
        }
        throw HealthSyncError.code
    }

    /// The durable journal supplies the same exact command after a lost
    /// response. The relay, not a second read, fences concurrent writes.
    func changeDiaryDeletionBarrier(
        _ context: HealthSyncContext, command: HealthDeletionCommand, keySuffix: String, keyFingerprint: String,
        validate: @MainActor () throws -> Void
    ) async throws -> HealthDeletionBarrierResult {
        guard context.membership.diary.isOwner,
              context.membership.diary.ownerRecordName == context.membership.account,
              ["", ".rotation", ".start"].contains(keySuffix)
        else { throw HealthSyncError.permission }
        if case let .prepare(_, mode, _, _) = command, mode == .accessOnly {
            throw HealthSyncError.permission
        }
        try Task.checkCancellation()
        try validate()
        let operationID: UUID = switch command {
        case let .prepare(id, _, _, _), let .abandon(id, _, _, _), let .resolve(id, _): id
        }
        let channel = deletionKeyChannel(context: context, operationID: operationID)
        let key: Data
        switch pinnedDeletionKey(
            context, command: command, keySuffix: keySuffix, fingerprint: keyFingerprint, channel: channel
        ) {
        case let .success(value): key = value
        case .failure(.missing): return .missingKey
        case .failure(.unreadable): return .keyReadFailed
        case .failure(.changed): return .changed
        }
        try Task.checkCancellation()
        try validate()
        let revision: UInt64
        do {
            revision = try await deletionExchange(context, command, key)
        } catch HealthSyncError.stale {
            return .changed
        }
        try Task.checkCancellation()
        try validate()
        let currentKey: Data?
        do {
            currentKey = try keys.load(channel)
        } catch {
            // The relay may already have applied the operation. A caller must
            // retain its in-flight journal entry rather than retry as new.
            throw HealthSyncError.storage
        }
        guard currentKey == key else { throw HealthSyncError.stale }
        return .applied(revision: revision)
    }

    private enum DeletionKeyFailure: Error {
        case missing, unreadable, changed
    }

    /// Status never creates a barrier, so it remains usable after CKShare is
    /// gone. A missing or unrecognized receipt is not evidence of no effect.
    func diaryDeletionStatus(
        _ context: HealthSyncContext, intent: HealthDeletionStatusIntent, validate: @MainActor () throws -> Void
    ) async throws -> HealthDeletionStatusResult {
        guard context.membership.diary.isOwner,
              context.membership.diary.ownerRecordName == context.membership.account, intent.mode != .accessOnly
        else { throw HealthSyncError.permission }
        try Task.checkCancellation()
        try validate()
        let channel = deletionKeyChannel(context: context, operationID: intent.operationID)
        let key: Data
        do {
            guard let loaded = try keys.load(channel) else { return .missingKey }
            guard loaded.count == 32 else { return .keyReadFailed }
            guard try HealthSyncCrypto.deletionKeyFingerprint(loaded) == intent.keyFingerprint else { return .changed }
            key = loaded
        } catch {
            return .keyReadFailed
        }
        let status = try await deletionStatusExchange(
            context, intent.operationID, intent.mode, intent.version, intent.revision, key
        )
        try Task.checkCancellation()
        try validate()
        let current: Data?
        do {
            current = try keys.load(channel)
        } catch {
            throw HealthSyncError.storage
        }
        guard current == key else { throw HealthSyncError.stale }
        return .status(status)
    }

    /// `riskAccepted` must come from the explicitly confirmed durable target.
    /// It does not stand in for a server barrier acknowledgement.
    func changeAccessOnlyDeletionBarrier(
        _ context: HealthSyncContext, command: HealthDeletionCommand, riskAccepted: Bool,
        validate: @MainActor () throws -> Void
    ) async throws -> HealthDeletionBarrierResult {
        guard riskAccepted, context.membership.diary.isOwner,
              context.membership.diary.ownerRecordName == context.membership.account
        else { throw HealthSyncError.permission }
        try Task.checkCancellation()
        try validate()
        if case let .prepare(_, mode, version, _) = command {
            guard mode == .accessOnly, version == 0 else { throw HealthSyncError.permission }
            do {
                for suffix in [".rotation", "", ".start"] where try keys.load(context.channel + suffix) != nil {
                    return .changed
                }
            } catch {
                return .keyReadFailed
            }
        }
        try Task.checkCancellation()
        try validate()
        let revision: UInt64
        do {
            revision = try await accessOnlyExchange(context, command)
        } catch HealthSyncError.stale {
            return .changed
        }
        try Task.checkCancellation()
        try validate()
        return .applied(revision: revision)
    }

    func accessOnlyDeletionStatus(
        _ context: HealthSyncContext, operationID: UUID, revision: UInt64, riskAccepted: Bool,
        validate: @MainActor () throws -> Void
    ) async throws -> HealthDeletionRemoteStatus {
        guard riskAccepted, context.membership.diary.isOwner,
              context.membership.diary.ownerRecordName == context.membership.account
        else { throw HealthSyncError.permission }
        try Task.checkCancellation()
        try validate()
        let result = try await accessOnlyStatusExchange(context, operationID, revision)
        try Task.checkCancellation()
        try validate()
        return result
    }

    /// Persist the exact key before the journal records an in-flight request.
    /// A missing pin later cannot prove that the server never saw the request.
    func pinDiaryDeletionKey(
        _ context: HealthSyncContext, intent: HealthDeletionStatusIntent, suffix: String
    ) throws {
        guard context.membership.diary.isOwner,
              context.membership.diary.ownerRecordName == context.membership.account,
              intent.mode != .accessOnly, ["", ".rotation", ".start"].contains(suffix)
        else { throw HealthSyncError.permission }
        let command = HealthDeletionCommand.prepare(
            operationID: intent.operationID, mode: intent.mode, version: intent.version, revision: intent.revision
        )
        let channel = deletionKeyChannel(context: context, operationID: intent.operationID)
        switch pinnedDeletionKey(
            context, command: command, keySuffix: suffix, fingerprint: intent.keyFingerprint, channel: channel
        ) {
        case .success: return
        case .failure(.unreadable): throw HealthSyncError.storage
        case .failure(.missing), .failure(.changed): throw HealthSyncError.stale
        }
    }

    private func pinnedDeletionKey(
        _ context: HealthSyncContext, command: HealthDeletionCommand, keySuffix: String, fingerprint: String,
        channel: String
    ) -> Result<Data, DeletionKeyFailure> {
        do {
            var loaded = try keys.load(channel)
            if loaded == nil, case .prepare = command {
                guard let original = try keys.load(context.channel + keySuffix) else { return .failure(.missing) }
                guard try HealthSyncCrypto.deletionKeyFingerprint(original) == fingerprint
                else { return .failure(.changed) }
                try keys.save(original, channel)
                loaded = try keys.load(channel)
            }
            guard let loaded else { return .failure(.missing) }
            guard loaded.count == 32 else { return .failure(.unreadable) }
            guard try HealthSyncCrypto.deletionKeyFingerprint(loaded) == fingerprint
            else { return .failure(.changed) }
            return .success(loaded)
        } catch {
            return .failure(.unreadable)
        }
    }

    /// Call only after the server outcome is durable in the deletion journal.
    func removeDiaryDeletionKey(_ context: HealthSyncContext, operationID: UUID) throws {
        try keys.remove(deletionKeyChannel(context: context, operationID: operationID))
    }

    private func deletionKeyChannel(context: HealthSyncContext, operationID: UUID) -> String {
        context.channel + ".deletion." + operationID.uuidString.lowercased()
    }

    private func validateHealthHead(_ reply: HealthSyncReply) throws {
        guard reply.version >= 0, reply.missing || reply.version > 0 else { throw HealthSyncError.damaged }
    }

    deinit {
        operation?.cancel()
        polling?.cancel()
        debounce?.cancel()
        monitor?.cancel()
    }

    func bind(store: HealthStore, context: HealthSyncContext?) {
        guard self.store !== store || epoch != store.epoch || self.context?.channel != context?.channel ||
            self.context?.membership != context?.membership ||
            self.context?.configuration.endpoint != context?.configuration.endpoint
        else { return }

        invalidate()
        self.store?.syncNow = nil
        self.store = store
        epoch = store.epoch
        self.context = context
        key = nil
        rotating = false
        phase = context == nil ? .unavailable : .disabled
        guard let context else { return }

        store.syncNow = { [weak self] in self?.scheduleSync() }
        do {
            key = try keys.load(context.channel)
            rotating = try keys.load(context.channel + ".rotation") != nil
            updateMonitor()
            synchronize(optimistic: false, automatic: true)
        } catch {
            report(error)
        }
    }

    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        polling?.cancel()
        polling = nil
        debounce?.cancel()
        debounce = nil
        updateMonitor()
        guard active else { return }

        synchronize(optimistic: needsSync, automatic: true)
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled, let self else { return }
                automaticSync()
            }
        }
    }

    func refreshIfNeeded() {
        guard active, connected, !busy, operation == nil,
              lastSync.map({ $0.duration(to: .now) >= .seconds(2) }) ?? true,
              retryAt.map({ $0 <= .now }) ?? true
        else { return }
        synchronize(optimistic: false, automatic: true)
    }

    func disconnect() {
        guard let context else { return }
        invalidate()
        do {
            try removeKeys(channel: context.channel)
            phase = .disabled
        } catch {
            report(error)
        }
    }

    func retry() {
        synchronize(optimistic: true)
    }

    func resolve(useLocal: Bool) {
        guard let conflict else { return }
        run { controller, session in
            controller.readOnly = false
            return try await controller.sync(session, decision: (conflict, useLocal))
        }
    }

    func start() {
        guard isOwner, !connected else { return }
        run(setup: .start) { controller, session in
            let key = try controller.keys.load(session.startChannel) ?? controller.keys.generate()
            let reply = try await controller.request(session, "pull", version: 0, key: key)
            if reply.missing {
                let state = try await controller.read(session)
                try controller.keys.save(key, session.startChannel)
                let written = try await controller.write(session, state: state, draft: Write(
                    version: reply.version, key: key, records: state.local, base: [],
                    action: reply.version == 0 ? "push" : "compact", canFallBackToPush: false
                ))
                guard !written.missing else { throw HealthSyncError.stale }
                try controller.adopt(key, session: session)
                try await controller.apply(session, state: state, records: state.local, version: written.version)
                return true
            } else {
                try controller.adopt(key, session: session)
                return try await controller.sync(session)
            }
        }
    }

    func join(_ code: String) {
        guard available, !busy else { return }
        guard let key = Data(base64Encoded: code.trimmingCharacters(in: .whitespacesAndNewlines)),
              key.count == 32
        else {
            phase = .invalidCode
            return
        }
        run(setup: .join) { controller, session in
            let state = try await controller.read(session)
            let reply = try await controller.request(
                session, "pull", version: 0, key: key, replayVersion: state.pending?.version
            )
            guard !reply.missing else { throw JoinError.missingCopy }
            guard reply.version >= state.version else { throw HealthSyncError.stale }
            guard reply.records != nil else { throw HealthSyncError.damaged }
            try controller.adopt(key, session: session)
            do {
                return try await controller.merge(session, state: state, reply: reply, key: key, decision: nil)
            } catch HealthSyncError.stale {
                return try await controller.sync(session)
            }
        }
    }

    func rotate() {
        guard isOwner, connected else { return }
        run { controller, session in
            guard let key = controller.key else { return false }
            if try controller.keys.load(session.rotationChannel) == nil {
                try controller.keys.save(controller.keys.generate(), session.rotationChannel)
            }
            controller.rotating = true
            try await controller.recoverRotation(session, key: key)
            return try await controller.sync(session)
        }
    }

    func erase() {
        guard isOwner, connected else { return }
        run { controller, session in
            guard var key = controller.key else { return false }
            let remote: HealthSyncReply
            if let pending = try controller.keys.load(session.rotationChannel) {
                do {
                    remote = try await controller.request(session, "head", version: 0, key: pending)
                    key = pending
                } catch HealthSyncError.denied, HealthSyncError.code {
                    remote = try await controller.request(session, "head", version: 0, key: key)
                }
            } else {
                remote = try await controller.request(session, "head", version: 0, key: key)
            }
            if !remote.missing {
                _ = try await controller.request(session, "erase", version: remote.version, key: key)
            }
            try controller.remoteErased(session)
            return false
        }
    }

    private func synchronize(optimistic: Bool, automatic: Bool = false) {
        run(automatic: automatic, setup: connected ? nil : .start) { controller, session in
            if !controller.connected {
                guard let candidate = try controller.keys.load(session.startChannel) else { return false }
                let reply = try await controller.request(session, "pull", version: 0, key: candidate)
                guard !reply.missing else { return false }
                try controller.adopt(candidate, session: session)
                return try await controller.sync(session)
            }
            if !automatic {
                controller.readOnly = false
            }
            return try await controller.sync(session, optimistic: optimistic)
        }
    }

    private func automaticSync() {
        guard active, operation == nil, retryAt.map({ $0 <= .now }) ?? true else { return }
        synchronize(optimistic: needsSync, automatic: true)
    }

    private func run(
        automatic: Bool = false, setup: Setup? = nil,
        _ work: @escaping @MainActor (HealthSyncController, Session) async throws -> Bool
    ) {
        guard !busy, !(automatic && accessRevoked),
              let context, let store, let epoch, epoch == store.epoch else { return }
        if operation != nil {
            guard !automatic else { return }
            generation = UUID()
            operation?.cancel()
        }
        let session = Session(context: context, store: store, epoch: epoch, generation: generation)
        busy = !automatic
        needsSync = false
        operation = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == session.generation {
                    lastSync = .now
                    busy = false
                    operation = nil
                    if needsSync {
                        scheduleSync()
                    }
                }
            }
            do {
                try check(session)
                let synchronized = try await work(self, session)
                try check(session)
                finishOperation(synchronized: synchronized)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, generation == session.generation, epoch == store.epoch else { return }
                handleSyncFailure(error, session: session, setup: setup)
            }
        }
    }

    private func finishOperation(synchronized: Bool) {
        if synchronized {
            lastSuccessfulSync = .now
        }
        failures = 0
        retryAt = nil
    }

    private func handleSyncFailure(_ error: Error, session: Session, setup: Setup?) {
        if case HealthSyncError.revoked = error, !session.context.membership.diary.isOwner {
            accessRevoked = true
            needsSync = false
            key = nil
            rotating = false
            conflict = nil
            lastSuccessfulSync = nil
            stopMonitor()
            do {
                try removeKeys(channel: session.channel)
                report(error, setup: setup)
            } catch {
                setFailure(
                    String(localized: "Доступ к синхронизации отозван. Не удалось удалить ключ с этого устройства.")
                )
            }
        } else if case HealthStorageError.conflict = error {
            // A local commit raced the storage CAS; pull before reusing the checkpoint.
            needsSync = true
        } else {
            report(error, setup: setup)
            failures = min(failures + 1, 5)
            retryAt = .now.advanced(by: .seconds(3 << failures))
        }
    }

    private func scheduleSync() {
        guard connected else { return }
        needsSync = true
        guard active else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            debounce = nil
            automaticSync()
        }
    }

    private func invalidate() {
        generation = UUID()
        operation?.cancel()
        operation = nil
        debounce?.cancel()
        debounce = nil
        busy = false
        needsSync = false
        failures = 0
        readOnly = false
        accessRevoked = false
        retryAt = nil
        lastSync = nil
        lastSuccessfulSync = nil
        conflict = nil
        stopMonitor()
    }

    private func updateMonitor() {
        guard active, connected else {
            stopMonitor()
            return
        }
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        let id = UUID()
        monitorID = id
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, monitorID == id else { return }
                let recovered = wasOffline && satisfied
                wasOffline = !satisfied
                guard recovered else { return }
                failures = 0
                retryAt = nil
                guard operation == nil else { return }
                synchronize(optimistic: true, automatic: true)
            }
        }
        self.monitor = monitor
        monitor.start(queue: DispatchQueue(label: "HealthSync.network"))
    }

    private func stopMonitor() {
        monitorID = nil
        monitor?.cancel()
        monitor = nil
        wasOffline = false
    }

    private func check(_ session: Session) throws {
        try Task.checkCancellation()
        guard generation == session.generation, session.epoch == session.store.epoch else {
            throw CancellationError()
        }
    }

    private func request(
        _ session: Session, _ action: String, version: Int64, key: Data, records: [HealthRecord]? = nil,
        newKey: Data? = nil, base: [HealthRecord] = [], replayVersion: Int64? = nil
    ) async throws -> HealthSyncReply {
        try check(session)
        let reply = try await exchange(session.context, action, version, key, records, newKey, base, replayVersion)
        try check(session)

        return reply
    }

    private func read(_ session: Session) async throws -> HealthSyncState {
        try check(session)
        await session.store.waitForLoad()
        try check(session)
        let state = try await session.store.syncState(channel: session.channel, epoch: session.epoch)
        try check(session)

        return state
    }

    private func write(
        _ session: Session, state: HealthSyncState, draft: Write
    ) async throws -> HealthSyncReply {
        let (version, overflow) = draft.version.addingReportingOverflow(1)
        guard !overflow else { throw HealthSyncError.damaged }
        try check(session)
        try await session.store.markSyncPending(
            channel: session.channel, epoch: session.epoch, expected: state.local, records: draft.records,
            version: version
        )
        do {
            return try await request(
                session, draft.action, version: draft.version, key: draft.key, records: draft.records, base: draft.base
            )
        } catch HealthSyncError.tooLarge where draft.action == "compact" && draft.canFallBackToPush {
            return try await request(
                session, "push", version: draft.version, key: draft.key, records: draft.records, base: draft.base
            )
        }
    }

    private func apply(
        _ session: Session, state: HealthSyncState, records: [HealthRecord], version: Int64,
        remoteBaseline: [HealthRecord]? = nil
    ) async throws {
        try check(session)
        try await session.store.applySync(
            channel: session.channel, epoch: session.epoch, expected: state.local, records: records, version: version,
            remoteBaseline: remoteBaseline
        )
        try check(session)
        phase = readOnly ? .readOnly : .synced
    }

    private func sync(
        _ session: Session, optimistic: Bool = false, decision: (Conflict, Bool)? = nil
    ) async throws -> Bool {
        guard let existing = key else { return false }
        readOnly = readOnly || session.store.isReadOnly
        guard !readOnly || decision == nil else { throw HealthSyncError.permission }
        let wasRotating = rotating
        try await recoverRotation(session, key: existing)
        guard let key else { return false }

        var canPushFirst = optimistic && !readOnly && !wasRotating && conflict == nil && decision == nil
        var deniedVersion: Int64?
        for attempt in 0 ..< 2 {
            var state = try await read(session)
            if let deniedVersion, state.pending?.version == deniedVersion {
                state = HealthSyncState(version: state.version, base: state.base, local: state.local)
            }
            do {
                if canPushFirst, state.version > 0, state.pending == nil,
                   await Self.differ(state.local, state.base)
                {
                    canPushFirst = false
                    let written: HealthSyncReply
                    do {
                        written = try await write(session, state: state, draft: Write(
                            version: state.version, key: key, records: state.local, base: state.base,
                            action: pushAction(after: state.version)
                        ))
                    } catch HealthSyncError.permission where !isOwner {
                        readOnly = true
                        deniedVersion = state.version + 1
                        continue
                    }
                    if written.missing {
                        try remoteErased(session)
                        return false
                    }
                    try await apply(session, state: state, records: state.local, version: written.version)
                    return true
                }

                let reply = try await request(
                    session, "pull", version: state.version, key: key, base: state.base,
                    replayVersion: state.pending?.version
                )
                guard !reply.missing else {
                    try remoteErased(session)
                    return false
                }
                return try await merge(session, state: state, reply: reply, key: key, decision: decision)
            } catch HealthSyncError.stale where attempt == 0 {
                canPushFirst = false
            }
        }
        return false
    }

    private func merge(
        _ session: Session, state: HealthSyncState, reply: HealthSyncReply, key: Data, decision: (Conflict, Bool)?
    ) async throws -> Bool {
        if reply.records == nil, state.version == reply.version, state.pending == nil,
           await !Self.differ(state.local, state.base)
        {
            try check(session)
            conflict = nil
            phase = readOnly ? .readOnly : .synced
            return true
        }
        let result = try await Self.prepare(state, reply: reply, decision: decision)
        try check(session)
        guard let merged = result.records else {
            conflict = result.conflict
            phase = .conflict
            return false
        }
        var version = reply.version
        var writeState = state
        if result.changed {
            if !readOnly, state.pending != nil, version > state.version {
                try await apply(session, state: state, records: merged, version: version,
                                remoteBaseline: result.conflict.remote)
                writeState = HealthSyncState(version: version, base: result.conflict.remote, local: merged)
            }
            let written: HealthSyncReply?
            do {
                written = readOnly ? nil : try await write(session, state: writeState, draft: Write(
                    version: version, key: key, records: merged, base: result.conflict.remote,
                    action: pushAction(after: version)
                ))
            } catch HealthSyncError.permission where !isOwner {
                readOnly = true
                // A conflict choice cannot discard unsent changes just because the push was denied.
                guard decision == nil else { throw HealthSyncError.permission }
                written = nil
            }
            guard let written else {
                try await apply(session, state: writeState, records: merged, version: version,
                                remoteBaseline: result.conflict.remote)
                conflict = nil
                return true
            }
            guard !written.missing else {
                try remoteErased(session)
                return false
            }
            version = written.version
        }
        try await apply(session, state: writeState, records: merged, version: version)
        conflict = nil
        return true
    }

    private nonisolated static func differ(_ lhs: [HealthRecord], _ rhs: [HealthRecord]) async -> Bool {
        if lhs == rhs {
            return false
        }
        guard lhs.count == rhs.count else { return true }
        let indexed = Dictionary(uniqueKeysWithValues: rhs.map { ($0.id, $0) })

        return lhs.contains { indexed[$0.id] != $0 }
    }

    private nonisolated static func prepare(
        _ state: HealthSyncState, reply: HealthSyncReply, decision: (Conflict, Bool)?
    ) async throws -> MergeResult {
        let current = Conflict(
            baselineVersion: state.version, remoteVersion: reply.version, local: HealthSyncMerge.ordered(state.local),
            remote: HealthSyncMerge.ordered(reply.records ?? state.base)
        )
        let choice = decision.flatMap { $0.0 == current ? $0.1 : nil }
        let pending = state.pending.flatMap { $0.version <= reply.version ? $0 : nil }.map { pending in
            reply.replayed.map {
                HealthSyncMerge.ordered($0) == HealthSyncMerge.ordered(pending.records)
                    ? HealthSyncMerge.Pending.accepted(pending) : .rejected
            } ?? .unobserved(pending)
        } ?? .rejected
        let merged = try HealthSyncMerge.records(
            base: state.base, local: current.local, remote: current.remote, useLocal: choice,
            pending: pending, resetRecords: reply.resetVersion
                .flatMap { state.version > 0 && $0 - 1 > state.version ? reply.resetRecords : nil }
        )

        return MergeResult(conflict: current, records: merged, changed: merged != current.remote)
    }

    private func pushAction(after version: Int64) -> String {
        isOwner && version % 100 == 99 ? "compact" : "push"
    }

    private func recoverRotation(_ session: Session, key: Data) async throws {
        guard let pending = try keys.load(session.rotationChannel) else { return }
        do {
            let remote = try await request(session, "pull", version: 0, key: pending)
            guard !remote.missing else {
                try remoteErased(session)
                return
            }
        } catch HealthSyncError.denied, HealthSyncError.code {
            let remote = try await request(session, "pull", version: 0, key: key)
            guard !remote.missing else {
                try remoteErased(session)
                return
            }
            guard let records = remote.records else { throw HealthSyncError.damaged }
            let written = try await request(
                session, "push", version: remote.version, key: key, records: records, newKey: pending, base: records
            )
            guard !written.missing else {
                try remoteErased(session)
                return
            }
        }
        try keys.save(pending, session.channel)
        self.key = pending
        try keys.remove(session.rotationChannel)
        rotating = false
    }

    private func adopt(_ key: Data, session: Session) throws {
        try keys.save(key, session.channel)
        self.key = key
        try keys.remove(session.startChannel)
        try keys.remove(session.rotationChannel)
        rotating = false
        accessRevoked = false
        updateMonitor()
    }

    private func remoteErased(_ session: Session) throws {
        lastSuccessfulSync = nil
        try removeKeys(channel: session.channel)
        conflict = nil
        phase = .deleted
    }

    private func removeKeys(channel: String) throws {
        try keys.remove(channel + ".start")
        try keys.remove(channel + ".rotation")
        try keys.remove(channel)
        key = nil
        rotating = false
        updateMonitor()
    }

    private func report(_ error: Error, setup: Setup? = nil) {
        let action = switch setup {
        case .start: String(localized: "Не удалось включить синхронизацию")
        case .join: String(localized: "Не удалось подключиться")
        case nil: String(localized: "Не удалось синхронизировать")
        }
        let message: String = switch error {
        case JoinError.missingCopy:
            String(
                localized: "Облачная копия не найдена. Попросите владельца дневника включить синхронизацию здоровья."
            )
        case HealthSyncError.stale: String(localized: "Данные изменились. Повторите попытку.")
        case HealthSyncError.damaged: String(localized: "Не удалось прочитать данные синхронизации.")
        case HealthSyncError.tooLarge: String(localized: "Облачная копия слишком большая.")
        case HealthSyncError.code:
            if setup == .start {
                String(
                    localized: "Не удалось включить синхронизацию: неверный ключ. Выберите «Восстановить подключение по коду»."
                )
            } else {
                String(localized: "\(action): неверный ключ. Используйте действующий код подключения.")
            }
        default: accessMessage(error, action: action) ?? serviceMessage(error, action: action)
        }
        setFailure(message, issue: failureIssue(for: error))
    }

    private func failureIssue(for error: Error) -> HealthSyncFailureIssue? {
        switch error {
        case HealthSyncError.damaged: .damaged
        case HealthSyncError.tooLarge: .tooLarge
        default: nil
        }
    }

    private func setFailure(_ message: String, issue: HealthSyncFailureIssue? = nil) {
        failureIssue = issue
        phase = .failure(message)
    }

    private func accessMessage(_ error: Error, action: String) -> String? {
        switch error {
        case HealthSyncError.denied:
            String(localized: "\(action): нет доступа. Проверьте общий доступ к дневнику и повторите попытку.")
        case HealthSyncError.shareDenied:
            String(localized: "\(action): не удалось подтвердить общий доступ к дневнику в iCloud.")
        case HealthSyncError.shareMissing:
            String(localized: "\(action): не найдена запись общего доступа к дневнику в iCloud.")
        case HealthSyncError.revoked:
            String(localized: "Доступ к синхронизации здоровья отозван.")
        case let HealthSyncError.shareCheckDenied(check):
            String(localized: "\(action): \(shareCheckMessage(check)) (\(check.rawValue)).")
        case HealthSyncError.membership:
            String(
                localized: "\(action): участие в общем дневнике не подтверждено. Проверьте доступ к дневнику в iCloud."
            )
        case HealthSyncError.permission:
            String(localized: "\(action): недостаточно прав для этого действия.")
        case HealthSyncError.rosterExpired:
            String(localized: "Попросите владельца открыть «Малыш», чтобы обновить доступ к синхронизации.")
        case HealthSyncError.identityDenied:
            String(
                localized: "\(action): не удалось подтвердить аккаунт iCloud. Проверьте, что используете нужный аккаунт."
            )
        default: nil
        }
    }

    private func shareCheckMessage(_ check: HealthShareCheck) -> String {
        switch check {
        case .cloudAccess: String(localized: "iCloud отклонил запрос сервера к общему дневнику")
        case .cloudMissing: String(localized: "iCloud не нашёл запись общего доступа")
        case .cloudRequest: String(localized: "iCloud отклонил параметры запроса проверки")
        case .cloudHTTP: String(localized: "iCloud вернул неожиданный статус ответа")
        case .cloudRecord: String(localized: "не удалось прочитать запись общего доступа из ответа iCloud")
        case .shareShape: String(localized: "не удалось распознать структуру записи общего доступа")
        case .shareOwner: String(localized: "не удалось подтвердить владельца общего дневника")
        case .shareActor: String(localized: "не удалось подтвердить аккаунт участника")
        case .shareZone: String(localized: "зона записи общего доступа не совпала с зоной дневника")
        case .shareRoster: String(localized: "не удалось подтвердить участие по списку участников")
        }
    }

    private func serviceMessage(_ error: Error, action: String) -> String {
        switch error {
        case HealthSyncError.shareUnavailable:
            String(localized: "\(action): проверка общего доступа в iCloud недоступна. Повторите позже.")
        case HealthSyncError.identityUnavailable:
            String(localized: "\(action): проверка аккаунта iCloud недоступна. Повторите позже.")
        case HealthSyncError.storage:
            String(localized: "\(action): облачное хранилище недоступно. Повторите позже.")
        case HealthSyncError.configuration:
            String(localized: "\(action): не удалось получить настройки сервиса. Повторите позже.")
        case HealthSyncError.webAuthentication:
            String(
                localized: "\(action): не удалось пройти авторизацию iCloud. Проверьте вход в iCloud и повторите попытку."
            )
        case HealthSyncError.network:
            String(localized: "\(action): ошибка сети. Проверьте подключение к интернету и повторите попытку.")
        case HealthSyncError.unavailable:
            String(localized: "\(action): сервис недоступен. Повторите позже.")
        default: String(localized: "\(action). Повторите позже.")
        }
    }
}
