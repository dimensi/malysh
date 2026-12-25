import CloudKit
import Foundation

actor PartnerPushWorker {
    static let shared = PartnerPushConfiguration.current.map { PartnerPushWorker(configuration: $0) }
    typealias ExactSender = @Sendable (String, PartnerPushIdentity, ExactUnregisterPayload) async throws -> Void

    struct Preferences: Codable, Equatable, Sendable {
        var deviceToken: String?
        var pushToStartToken: String?
        var kinds: [EventKind]
        var suppressActivities = false
        var alertLanguage: String?
    }

    struct ActivityToken: Equatable, Sendable {
        var eventID: String
        var activityID: String
        var startID: String?
        var pushToken: String
    }

    private struct ActivityPayload: Encodable {
        let eventID: String
        let activityID: String
        let startID: String?
        let pushToken: String
        let revision: UInt64
    }

    struct Snapshot: Equatable, Sendable {
        var cloudEnabled: Bool
        var visibleDiaries: Set<UUID>
        var memberships: [UUID: PartnerPushMembership]
        var preferences: Preferences
    }

    private struct Registration {
        let diary: PartnerPushDiary
        let roster: PartnerPushRoster?
        let preferences: Preferences
        let date: Date
        let accessRevision: Int
    }

    struct RegistrationPayload: Encodable {
        let deviceToken: String?
        let retainDeviceToken: Bool
        let pushToStartToken: String?
        let kinds: [EventKind]
        let suppressActivities: Bool
        /// Optional capability flag; omitted for old-server/default compatibility.
        let localizedAlertsV1: Bool?
        let alertLanguage: String?
        let revision: UInt64
        let roster: PartnerPushRoster?
        let registrationID: String?

        init(preferences: Preferences, revision: UInt64, roster: PartnerPushRoster?,
             localizedAlertsV1: Bool = false, registrationID: UUID? = nil)
        {
            deviceToken = preferences.deviceToken
            retainDeviceToken = preferences.deviceToken == nil && !preferences.kinds.isEmpty
            pushToStartToken = preferences.pushToStartToken
            kinds = preferences.kinds
            suppressActivities = preferences.suppressActivities
            self.localizedAlertsV1 = localizedAlertsV1 ? true : nil
            alertLanguage = localizedAlertsV1 ? preferences.alertLanguage : nil
            self.revision = revision
            self.roster = roster
            self.registrationID = registrationID?.uuidString.lowercased()
        }
    }

    struct FencedRegistration: Codable, Equatable, Sendable {
        let diary: PartnerPushDiary
        let registrationID: UUID
        let revision: UInt64
    }

    struct FencedAttempt: Codable, Equatable, Sendable {
        let registration: FencedRegistration
        let roster: PartnerPushRoster?
        let preferences: Preferences
    }

    struct FencedUnregister: Codable, Equatable, Sendable {
        let registration: FencedRegistration
        let operationID: UUID
    }

    enum PendingRegistrationFencePhase: String, Codable, Sendable {
        case fencing, unregistering
    }

    struct PendingRegistrationFence: Codable, Equatable, Sendable {
        let attempt: FencedAttempt
        let operationID: UUID
        var phase: PendingRegistrationFencePhase
    }

    struct ExactUnregisterPayload: Encodable, Sendable {
        let diary: PartnerPushDiary
        let revision: UInt64
        let registrationID: String
        let operationID: String

        init(_ operation: FencedUnregister) {
            diary = operation.registration.diary
            revision = operation.registration.revision
            registrationID = operation.registration.registrationID.uuidString.lowercased()
            operationID = operation.operationID.uuidString.lowercased()
        }
    }

    struct RetirePayload: Encodable, Sendable {
        let operationID: String

        init(_ operationID: UUID) {
            self.operationID = operationID.uuidString.lowercased()
        }
    }

    struct RegistrationBook: Codable {
        var diaries: [String: PartnerPushDiary] = [:]
        var confirmed: [String: PartnerPushDiary]?
        var lastRevision: UInt64 = 0
        /// Roster revocations that did not reach the relay yet; they survive
        /// restarts and are retried on every synchronization.
        var pendingRevocations: [String: PendingRevocation]?
        var fenced: [String: FencedRegistration]?
        var pendingFenced: [String: FencedAttempt]?
        var pendingUnregister: [String: FencedUnregister]?
        var pendingFence: [String: PendingRegistrationFence]?
        var retirementOperationID: UUID?
        var retired: Bool?

        var hasNoRegistrationsOrOperations: Bool {
            diaries.isEmpty && confirmed?.isEmpty != false && fenced?.isEmpty != false &&
                pendingFenced?.isEmpty != false && pendingFence?.isEmpty != false &&
                pendingUnregister?.isEmpty != false && pendingRevocations?.isEmpty != false
        }

        /// Persist the returned book before sending this request. A retry after
        /// a lost response must use the same ID, revision and payload.
        mutating func prepareFenced(
            diary: PartnerPushDiary, roster: PartnerPushRoster?, preferences: Preferences,
            now: UInt64, registrationID: UUID
        ) throws -> FencedAttempt {
            guard pendingFenced?[diary.id] == nil, pendingUnregister?[diary.id] == nil,
                  pendingFence?[diary.id] == nil, retirementOperationID == nil,
                  retired != true, lastRevision < UInt64.max
            else {
                throw PartnerPushError.unavailable
            }
            lastRevision = max(now, lastRevision + 1)
            let registration = FencedRegistration(diary: diary, registrationID: registrationID, revision: lastRevision)
            let attempt = FencedAttempt(registration: registration, roster: roster, preferences: preferences)
            diaries[diary.id] = diary
            pendingFenced = (pendingFenced ?? [:]).merging([diary.id: attempt]) { _, new in new }
            return attempt
        }

        mutating func confirmFenced(_ attempt: FencedAttempt) throws {
            let diary = attempt.registration.diary
            guard pendingFence?[diary.id] == nil else { throw PartnerPushError.unavailable }
            if pendingFenced?[diary.id] == nil, fenced?[diary.id] == attempt.registration,
               confirmed?[diary.id] == diary
            {
                return
            }
            guard pendingFenced?[diary.id] == attempt else { throw PartnerPushError.unavailable }
            fenced = (fenced ?? [:]).merging([diary.id: attempt.registration]) { _, new in new }
            confirmed = (confirmed ?? [:]).merging([diary.id: diary]) { _, new in new }
            pendingFenced?.removeValue(forKey: diary.id)
        }

        func exactRegistration(for diaryID: String) throws -> FencedRegistration? {
            guard pendingFenced?[diaryID] == nil else { throw PartnerPushError.unavailable }
            return fenced?[diaryID]
        }

        mutating func prepareExactUnregister(_ registration: FencedRegistration, operationID: UUID) throws
            -> FencedUnregister
        {
            let id = registration.diary.id
            guard pendingFenced?[id] == nil, fenced?[id] == registration else { throw PartnerPushError.unavailable }
            if let existing = pendingUnregister?[id] {
                guard existing.registration == registration else { throw PartnerPushError.unavailable }
                return existing
            }
            let operation = FencedUnregister(registration: registration, operationID: operationID)
            pendingUnregister = (pendingUnregister ?? [:]).merging([id: operation]) { _, new in new }
            return operation
        }

        mutating func completeExactUnregister(_ operation: FencedUnregister) throws {
            let id = operation.registration.diary.id
            if pendingFenced?[id] == nil, pendingUnregister?[id] == nil,
               fenced?[id] == nil, confirmed?[id] == nil, diaries[id] == nil
            {
                return
            }
            guard pendingFenced?[id] == nil, pendingUnregister?[id] == operation,
                  fenced?[id] == operation.registration
            else {
                throw PartnerPushError.unavailable
            }
            pendingUnregister?.removeValue(forKey: id)
            fenced?.removeValue(forKey: id)
            confirmed?.removeValue(forKey: id)
            diaries.removeValue(forKey: id)
        }

        mutating func preparePendingFence(diaryID: String, operationID: UUID) throws -> PendingRegistrationFence {
            guard let attempt = pendingFenced?[diaryID] else { throw PartnerPushError.unavailable }
            if let existing = pendingFence?[diaryID] {
                guard existing.attempt == attempt else { throw PartnerPushError.unavailable }
                return existing
            }
            let operation = PendingRegistrationFence(attempt: attempt, operationID: operationID, phase: .fencing)
            pendingFence = (pendingFence ?? [:]).merging([diaryID: operation]) { _, new in new }
            return operation
        }

        mutating func beginPendingUnregister(_ operation: PendingRegistrationFence) throws -> PendingRegistrationFence {
            let id = operation.attempt.registration.diary.id
            guard pendingFence?[id] == operation, operation.phase == .fencing else {
                throw PartnerPushError.unavailable
            }
            var next = operation
            next.phase = .unregistering
            pendingFence?[id] = next
            return next
        }

        mutating func completePendingFence(_ operation: PendingRegistrationFence, removedActive: Bool) throws {
            let id = operation.attempt.registration.diary.id
            guard pendingFence?[id] == operation, pendingFenced?[id] == operation.attempt,
                  !removedActive || operation.phase == .unregistering
            else {
                throw PartnerPushError.unavailable
            }
            if removedActive, let prior = fenced?[id] {
                guard prior.diary == operation.attempt.registration.diary else { throw PartnerPushError.unavailable }
                fenced?.removeValue(forKey: id)
                confirmed?.removeValue(forKey: id)
            }
            pendingFence?.removeValue(forKey: id)
            pendingFenced?.removeValue(forKey: id)
            if fenced?[id] == nil {
                diaries.removeValue(forKey: id)
            }
        }

        mutating func prepareRetirement(operationID: UUID) throws -> UUID {
            guard hasNoRegistrationsOrOperations else { throw PartnerPushError.unavailable }
            if let retirementOperationID {
                return retirementOperationID
            }
            retirementOperationID = operationID
            return operationID
        }

        mutating func completeRetirement(operationID: UUID) throws {
            guard retirementOperationID == operationID, hasNoRegistrationsOrOperations else {
                throw PartnerPushError.unavailable
            }
            retired = true
        }
    }

    struct PendingRevocation: Codable {
        let diary: PartnerPushDiary
        let roster: PartnerPushRoster
    }

    private struct PendingActivity: Equatable {
        let diaryID: UUID
        let account: String
        let token: ActivityToken
        var revision: UInt64?
    }

    private struct Pass {
        let snapshot: Snapshot
        let identity: PartnerPushIdentity
        let apiToken: String
        let revision: Int
        let accessRevision: Int
    }

    private let refreshInterval: TimeInterval = 21600
    private let transport: PartnerPushTransport
    private let outbox = PartnerPushOutbox.shared
    private static let registrationFile = PartnerPushOutbox.shared.directory?
        .deletingLastPathComponent().appendingPathComponent("PartnerPushRegistrations")
    private var registered: [String: Registration] = [:]
    private var apiToken: (value: String, fetchedAt: Date)?
    private var snapshot: Snapshot?
    private var activities: [String: PendingActivity] = [:]
    private var worker: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var attempts = 0
    private var revision = 0
    private var accessRevision = 0

    private init(configuration: PartnerPushConfiguration) {
        transport = PartnerPushTransport(
            configuration: configuration, container: CKContainer(identifier: AppConfiguration.cloudKitContainer)
        )
    }

    func update(_ snapshot: Snapshot) {
        if self.snapshot != snapshot || worker == nil && retry == nil {
            self.snapshot = snapshot
            kick()
        }
    }

    func updateActivity(diaryID: UUID, account: String, token: ActivityToken) {
        if let previous = activities[token.activityID], previous.diaryID == diaryID,
           previous.account == account, previous.token == token
        {
            return
        }
        activities[token.activityID] = PendingActivity(diaryID: diaryID, account: account, token: token)
        kick()
    }

    func recheckAccess() {
        accessRevision += 1
        kick()
    }

    func kick() {
        revision += 1
        retry?.cancel()
        retry = nil
        guard worker == nil else { return }
        worker = Task { await drain() }
    }

    private func drain() async {
        defer { worker = nil }
        while !Task.isCancelled {
            let target = revision
            do {
                try await synchronize()
                attempts = 0
                if target == revision {
                    return
                }
            } catch {
                apiToken = nil
                if target != revision {
                    continue
                }
                attempts = min(attempts + 1, 6)
                let delay = min(60, 1 << attempts)
                retry = Task {
                    try? await Task.sleep(for: .seconds(delay))
                    if !Task.isCancelled {
                        kick()
                    }
                }
                return
            }
        }
    }

    private func synchronize() async throws {
        guard let snapshot else { return }
        let account = try await currentAccount(cloudEnabled: snapshot.cloudEnabled)
        guard self.snapshot == snapshot, let identity = try await installation(
            for: account,
            hasMemberships: !snapshot.memberships.isEmpty
        )
        else { return }

        let memberships = Dictionary(uniqueKeysWithValues:
            snapshot.memberships.values.filter { $0.account == identity.account }.map { ($0.diary.id, $0) })
        try await drainPendingRevocations(identity: identity)
        let diaries = memberships.mapValues(\.diary)
        try await revokeObsoleteRegistrations(diaries: diaries, visibleDiaries: snapshot.visibleDiaries,
                                              identity: identity)
        let visible = Set(snapshot.visibleDiaries.map { $0.uuidString.lowercased() })
        let cached = try (Self.registrationBook().confirmed ?? [:]).filter { id, diary in
            visible.contains(id) && (diaries[id].map { $0 == diary } ?? true)
        }
        guard !diaries.isEmpty || !cached.isEmpty else { return }
        let entries = pendingEntries(for: identity.account)
        let pass = try await Pass(snapshot: snapshot, identity: identity, apiToken: configuredToken(),
                                  revision: revision, accessRevision: accessRevision)
        try await deliver(memberships: memberships, cached: cached, entries: entries, pass: pass)
    }

    private func deliver(memberships: [String: PartnerPushMembership], cached: [String: PartnerPushDiary],
                         entries: [(URL, PartnerPushOutbox.Entry)], pass: Pass) async throws
    {
        var deferredError: Error?
        // A cold wake reauthenticates a cached share and updates privacy before
        // reporting activity tokens, even if UIKit has not returned its token.
        for (id, diary) in cached.merging(
            memberships.mapValues(\.diary),
            uniquingKeysWith: { _, resolved in resolved }
        ) {
            guard snapshot == pass.snapshot else { return }
            do {
                guard try await registerIfNeeded(diary, roster: memberships[diary.id]?.roster, pass: pass) else {
                    continue
                }
                try await sendActivityTokens(id, diary: diary, pass: pass)
            } catch {
                deferredError = error
            }
        }
        for membership in memberships.values where registered[membership.diary.id] != nil {
            guard self.snapshot == pass.snapshot else { return }
            do {
                try await sendEvents(entries, diary: membership.diary, pass: pass)
            } catch {
                deferredError = error
            }
        }
        if let deferredError {
            throw deferredError
        }
    }

    private func revokeObsoleteRegistrations(diaries: [String: PartnerPushDiary], visibleDiaries: Set<UUID>,
                                             identity: PartnerPushIdentity) async throws
    {
        let visible = Set(visibleDiaries.map { $0.uuidString.lowercased() })
        for (id, diary) in try Self.registrationBook().diaries {
            if !visible.contains(id) || (diaries[id].map { $0 != diary } ?? false) {
                try await revoke(diaryID: id, identity: identity)
            }
        }
    }

    private func installation(for account: String?, hasMemberships: Bool) async throws -> PartnerPushIdentity? {
        if let existing = try PartnerPushIdentity.load() {
            guard existing.endpoint != nil, existing.environment != nil,
                  existing.pendingRevokeEndpoint == nil, existing.pendingRevokeEnvironment == nil
            else { throw PartnerPushError.unavailable }
            if existing.account == account, existing.endpoint == transport.configuration.endpoint,
               existing.environment == transport.configuration.environment,
               try Self.registrationBook().retirementOperationID == nil
            {
                return existing
            }
            try await retireInstallation(existing)
            registered.removeAll()
            activities = activities.filter { $0.value.account == account }
        } else {
            let book = try Self.registrationBook()
            if book.retired == true {
                guard book.retirementOperationID != nil, book.hasNoRegistrationsOrOperations
                else { throw PartnerPushError.unavailable }
                try saveRegistrationBook(.init())
            } else {
                // A missing Keychain identity cannot authorize cleanup of an
                // outstanding registration book from some previous account.
                guard book.hasNoRegistrationsOrOperations,
                      book.retirementOperationID == nil else { throw PartnerPushError.unavailable }
            }
        }
        guard let account, hasMemberships else { return nil }
        let identity = try PartnerPushIdentity.create(account: account, configuration: transport.configuration)
        refreshAcknowledgementBinding()
        return identity
    }

    private func retireInstallation(_ identity: PartnerPushIdentity) async throws {
        guard let endpoint = identity.endpoint, endpoint.scheme == "https", endpoint.host != nil,
              let environment = identity.environment, ["sandbox", "production"].contains(environment),
              identity.pendingRevokeEndpoint == nil, identity.pendingRevokeEnvironment == nil
        else { throw PartnerPushError.unavailable }
        let destination = PartnerPushTransport(
            configuration: PartnerPushConfiguration(endpoint: endpoint, environment: environment),
            container: transport.container
        )
        var book = try Self.registrationBook()
        guard book.pendingRevocations?.isEmpty != false else { throw PartnerPushError.unavailable }
        if book.retired == true {
            guard book.retirementOperationID != nil, book.hasNoRegistrationsOrOperations
            else { throw PartnerPushError.unavailable }
        } else {
            let ids = Set(book.diaries.keys).union(book.fenced?.keys ?? [String: FencedRegistration]().keys)
                .union(book.pendingFenced?.keys ?? [String: FencedAttempt]().keys)
            for id in ids.sorted() {
                try await revoke(diaryID: id, identity: identity, using: destination)
            }
            book = try Self.registrationBook()
            let operation = try book.prepareRetirement(operationID: UUID())
            try saveRegistrationBook(book)
            try await destination.send("/v2/devices/retire", identity: identity, payload: RetirePayload(operation))
            book = try Self.registrationBook()
            try book.completeRetirement(operationID: operation)
            try saveRegistrationBook(book)
        }
        guard let current = try PartnerPushIdentity.load(), current.id == identity.id,
              current.account == identity.account, current.secret == identity.secret
        else {
            throw PartnerPushError.unavailable
        }
        try PartnerPushIdentity.remove()
        try saveRegistrationBook(.init())
        refreshAcknowledgementBinding()
    }

    nonisolated static func retireDisabled(identity: PartnerPushIdentity) async throws {
        guard let endpoint = identity.endpoint, let environment = identity.environment else {
            throw PartnerPushError.unavailable
        }
        let worker = PartnerPushWorker(configuration: PartnerPushConfiguration(
            endpoint: endpoint,
            environment: environment
        ))
        try await worker.retireInstallation(identity)
    }

    private func refreshAcknowledgementBinding() {
        Task { @MainActor in PartnerPushAcknowledgements.submit() }
    }

    nonisolated static func lastKnownMemberships() -> [UUID: PartnerPushMembership] {
        guard let identity = try? PartnerPushIdentity.load(), let book = try? registrationBook() else { return [:] }
        return book.diaries.values.reduce(into: [:]) { result, diary in
            if let id = UUID(uuidString: diary.id) {
                result[id] = PartnerPushMembership(diary: diary, account: identity.account, roster: nil)
            }
        }
    }

    private static func registrationBook(at registrationFile: URL? = PartnerPushWorker.registrationFile) throws
        -> RegistrationBook
    {
        guard let registrationFile else { throw PartnerPushError.unavailable }
        let data: Data
        do {
            data = try Data(contentsOf: registrationFile)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .init()
        }
        if let book = try? JSONDecoder().decode(RegistrationBook.self, from: data) {
            return book
        }
        return try RegistrationBook(diaries: JSONDecoder().decode([String: PartnerPushDiary].self, from: data))
    }

    private func saveRegistrationBook(_ book: RegistrationBook) throws {
        try Self.saveRegistrationBook(book, at: Self.registrationFile)
    }

    private static func saveRegistrationBook(_ book: RegistrationBook, at registrationFile: URL?) throws {
        guard let registrationFile else { throw PartnerPushError.unavailable }
        try JSONEncoder().encode(book).write(to: registrationFile,
                                             options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func revoke(
        diaryID: String, identity: PartnerPushIdentity, using targetTransport: PartnerPushTransport? = nil
    ) async throws {
        try await settlePendingRegistration(diaryID: diaryID, identity: identity, using: targetTransport)
        var book = try Self.registrationBook()
        guard let registration = try book.exactRegistration(for: diaryID) else {
            guard book.diaries[diaryID] == nil else { throw PartnerPushError.unavailable }
            return
        }
        let operation = try book.prepareExactUnregister(registration, operationID: UUID())
        try saveRegistrationBook(book)
        let payload = ExactUnregisterPayload(operation)
        do {
            try await (targetTransport ?? transport).send(
                "/v2/devices/unregister",
                identity: identity,
                payload: payload
            )
        } catch PartnerPushError.rejected(409) {
            // The exact generation is not current. Fence only that generation;
            // a newer registration is left untouched.
            try await (targetTransport ?? transport).send("/v2/devices/fence", identity: identity, payload: payload)
        }
        book = try Self.registrationBook()
        try book.completeExactUnregister(operation)
        try saveRegistrationBook(book)
        registered.removeValue(forKey: diaryID)
    }

    /// A lost registration ACK cannot be discarded or retried against an
    /// unrelated family. Fence that generation before removing local intent.
    private func settlePendingRegistration(
        diaryID: String, identity: PartnerPushIdentity, file: URL? = PartnerPushWorker.registrationFile,
        sender: ExactSender? = nil, using targetTransport: PartnerPushTransport? = nil
    ) async throws {
        var book = try Self.registrationBook(at: file)
        guard book.pendingFenced?[diaryID] != nil else {
            guard book.pendingFence?[diaryID] == nil else { throw PartnerPushError.unavailable }
            return
        }
        var fence = try book.preparePendingFence(diaryID: diaryID, operationID: UUID())
        try Self.saveRegistrationBook(book, at: file)
        let operation = FencedUnregister(registration: fence.attempt.registration, operationID: fence.operationID)
        let payload = ExactUnregisterPayload(operation)
        var removedActive = false
        if fence.phase == .fencing {
            do {
                try await sendExact("/v2/devices/fence", identity: identity, payload: payload, sender: sender,
                                    using: targetTransport)
            } catch PartnerPushError.rejected(409) {
                book = try Self.registrationBook(at: file)
                fence = try book.beginPendingUnregister(fence)
                try Self.saveRegistrationBook(book, at: file)
            }
        }
        if fence.phase == .unregistering {
            do {
                try await sendExact("/v2/devices/unregister", identity: identity, payload: payload, sender: sender,
                                    using: targetTransport)
                removedActive = true
            } catch PartnerPushError.rejected(409) {
                try await sendExact("/v2/devices/fence", identity: identity, payload: payload, sender: sender,
                                    using: targetTransport)
            }
        }
        book = try Self.registrationBook(at: file)
        try book.completePendingFence(fence, removedActive: removedActive)
        try Self.saveRegistrationBook(book, at: file)
        registered.removeValue(forKey: diaryID)
    }

    private func sendExact(
        _ route: String, identity: PartnerPushIdentity, payload: ExactUnregisterPayload, sender: ExactSender?,
        using targetTransport: PartnerPushTransport?
    ) async throws {
        if let sender {
            try await sender(route, identity, payload)
        } else {
            try await (targetTransport ?? transport).send(route, identity: identity, payload: payload)
        }
    }

    #if DEBUG
        nonisolated static func forTesting(configuration: PartnerPushConfiguration) -> PartnerPushWorker {
            PartnerPushWorker(configuration: configuration)
        }

        func settlePendingRegistrationForTesting(
            diaryID: String, identity: PartnerPushIdentity, file: URL, sender: @escaping ExactSender
        ) async throws {
            try await settlePendingRegistration(diaryID: diaryID, identity: identity, file: file, sender: sender)
        }
    #endif

    /// Best-effort roster revocation when sharing stops or the diary is
    /// deleted: a revoked owner-only roster makes the relay reject the
    /// guests, then this installation unregisters itself. The revocation is
    /// recorded in the book before the network, so a failure is retried on
    /// every synchronization instead of being lost with the purged share.
    func revokePartnerRoster(diary: PartnerPushDiary, sourceModifiedAt: Int64? = nil) async {
        guard let roster = PartnerPushRosterBuilder.ownerOnly(diary: diary, sourceModifiedAt: sourceModifiedAt),
              let identity = try? PartnerPushIdentity.load(),
              var book = try? Self.registrationBook()
        else { return }
        book.pendingRevocations = (book.pendingRevocations ?? [:])
            .merging([diary.id: PendingRevocation(diary: diary, roster: roster)]) { _, current in current }
        try? saveRegistrationBook(book)
        do {
            try await publishRevocation(PendingRevocation(diary: diary, roster: roster), identity: identity)
            clearPendingRevocation(diary.id)
        } catch {
            // The pending entry stays; the next drain retries it.
        }
    }

    /// Revocation entry point when the caller no longer holds a fresh
    /// membership: the registration book still knows the diary's owner-side
    /// reference.
    func revokePartnerRoster(diaryID: String) async {
        guard let diary = try? Self.registrationBook().diaries[diaryID] else { return }
        await revokePartnerRoster(diary: diary)
    }

    /// Revokes every owned diary known to this installation, including book
    /// entries that are no longer visible.
    func revokeAllPartnerRosters() async {
        guard let book = try? Self.registrationBook() else { return }
        for diary in book.diaries.values where diary.isOwner {
            await revokePartnerRoster(diary: diary)
        }
    }

    /// Sends one recorded revocation: a minimal registration installs the
    /// revoked roster, then the installation unregisters itself. The server
    /// keeps the roster.
    private func publishRevocation(_ pending: PendingRevocation, identity: PartnerPushIdentity) async throws {
        // A minimal payload stores the roster; revision 1 stays below any
        // normal registration revision and cannot overwrite its settings.
        let payload = RegistrationPayload(
            preferences: Preferences(deviceToken: nil, pushToStartToken: nil, kinds: []),
            revision: 1, roster: pending.roster
        )
        try await transport.send("/v1/devices", identity: identity, diary: pending.diary,
                                 apiToken: configuredToken(), payload: payload)
        try await revoke(diaryID: pending.diary.id, identity: identity)
    }

    /// Retries recorded revocations. The built roster is reused, so the
    /// issuedAt fence keeps its position across retries.
    private func drainPendingRevocations(identity: PartnerPushIdentity) async throws {
        guard let pending = try Self.registrationBook().pendingRevocations, !pending.isEmpty else { return }
        var deferredError: Error?
        for (id, entry) in pending where entry.diary.ownerRecordName == identity.account {
            do {
                try await publishRevocation(entry, identity: identity)
                clearPendingRevocation(id)
            } catch {
                deferredError = error
            }
        }
        if let deferredError {
            throw deferredError
        }
    }

    private func clearPendingRevocation(_ diaryID: String) {
        guard var book = try? Self.registrationBook() else { return }
        book.pendingRevocations?.removeValue(forKey: diaryID)
        try? saveRegistrationBook(book)
    }

    private func allocateRevision(in book: inout RegistrationBook) throws -> UInt64 {
        guard book.lastRevision < UInt64.max else { throw PartnerPushError.unavailable }
        let next = max(UInt64(Date().timeIntervalSince1970 * 1000), book.lastRevision + 1)
        book.lastRevision = next
        try saveRegistrationBook(book)
        return next
    }

    private func registerIfNeeded(_ diary: PartnerPushDiary, roster: PartnerPushRoster?,
                                  pass: Pass) async throws -> Bool
    {
        let preferences = pass.snapshot.preferences
        if let current = registered[diary.id], current.diary == diary, current.roster == roster,
           current.preferences == preferences,
           current.accessRevision == pass.accessRevision,
           Date().timeIntervalSince(current.date) < refreshInterval
        {
            return true
        }
        do {
            var book = try Self.registrationBook()
            if book.pendingFence?[diary.id] != nil {
                try await settlePendingRegistration(diaryID: diary.id, identity: pass.identity)
                guard isCurrent(pass) else { return false }
                book = try Self.registrationBook()
            }
            if let pending = book.pendingFenced?[diary.id] {
                guard pending.registration.diary == diary else { throw PartnerPushError.unavailable }
                try await sendFencedAttempt(pending, pass: pass)
                guard isCurrent(pass) else { return false }
                if pending.roster == roster, pending.preferences == preferences {
                    registered[diary.id] = Registration(diary: diary, roster: roster, preferences: preferences,
                                                        date: Date(), accessRevision: pass.accessRevision)
                    return true
                }
                book = try Self.registrationBook()
            }
            let attempt = try book.prepareFenced(
                diary: diary, roster: roster, preferences: preferences,
                now: UInt64(Date().timeIntervalSince1970 * 1000), registrationID: UUID()
            )
            try saveRegistrationBook(book)
            try await sendFencedAttempt(attempt, pass: pass)
            guard isCurrent(pass) else { return false }
            registered[diary.id] = Registration(diary: diary, roster: roster, preferences: preferences, date: Date(),
                                                accessRevision: pass.accessRevision)
            return true
        } catch PartnerPushError.rejected(403) {
            // The family may simply be at the ten-device cap. Keep the local
            // registration; a diary that actually lost access disappears from
            // the visible set and is revoked there.
            throw PartnerPushError.unavailable
        } catch PartnerPushError.rejected(401) {
            // A failed authentication is not evidence that an installation or
            // an outstanding registration can safely be discarded.
            registered.removeAll()
            throw PartnerPushError.unavailable
        }
    }

    private func sendFencedAttempt(_ attempt: FencedAttempt, pass: Pass) async throws {
        let registration = attempt.registration
        let payload = RegistrationPayload(
            preferences: attempt.preferences, revision: registration.revision, roster: attempt.roster,
            localizedAlertsV1: true, registrationID: registration.registrationID
        )
        try await transport.send("/v2/devices", identity: pass.identity, diary: registration.diary,
                                 apiToken: pass.apiToken, payload: payload)
        var book = try Self.registrationBook()
        try book.confirmFenced(attempt)
        try saveRegistrationBook(book)
    }

    private func isCurrent(_ pass: Pass) -> Bool {
        snapshot == pass.snapshot && revision == pass.revision && accessRevision == pass.accessRevision
    }

    private func pendingEntries(for account: String) -> [(URL, PartnerPushOutbox.Entry)] {
        outbox.entries().filter { url, entry in
            guard entry.account == account else {
                outbox.remove(url)
                return false
            }
            return true
        }
    }

    private func sendEvents(_ entries: [(URL, PartnerPushOutbox.Entry)], diary: PartnerPushDiary,
                            pass: Pass) async throws
    {
        for (url, entry) in entries
            where entry.diaryID.uuidString.lowercased() == diary.id && (entry.diary == nil || entry.diary == diary)
        {
            // Yield between outbox entries so fresh registrations or activity
            // tokens do not wait behind an arbitrarily long offline backlog.
            guard self.snapshot == pass.snapshot, self.revision == pass.revision else { return }
            do {
                try await transport.send("/v1/events", identity: pass.identity, diary: diary,
                                         apiToken: pass.apiToken, payload: entry.mutation)
            } catch PartnerPushError.rejected(401) {
                registered.removeValue(forKey: diary.id)
                throw PartnerPushError.unavailable
            } catch PartnerPushError.rejected(400) {
                // The mutation itself is invalid; retrying cannot help.
            } catch PartnerPushError.rejected(403) {
                // Ingress shutdown and a full activity index both answer 403.
                // Keep the mutation for the 24-hour outbox window instead of
                // treating every 403 as a permanent loss of access. Clear the
                // cached registration so a re-invited device re-registers
                // through the capacity check.
                registered.removeValue(forKey: diary.id)
                throw PartnerPushError.unavailable
            }
            outbox.remove(url)
        }
    }

    private func sendActivityTokens(_ id: String, diary: PartnerPushDiary, pass: Pass) async throws {
        for (activityID, activity) in activities
            where activity.account == pass.identity.account && activity.diaryID.uuidString.lowercased() == id
        {
            guard self.snapshot == pass.snapshot else { return }
            guard activities[activityID] == activity else { continue }
            let payload = try activityPayload(for: activity)
            do {
                try await transport.send("/v1/activities", identity: pass.identity, diary: diary,
                                         apiToken: pass.apiToken, payload: payload)
            } catch PartnerPushError.rejected(401) {
                registered.removeValue(forKey: diary.id)
                throw PartnerPushError.unavailable
            } catch PartnerPushError.rejected(403) {
                registered.removeValue(forKey: diary.id)
                throw PartnerPushError.unavailable
            } catch PartnerPushError.rejected(400) {
                // The event or activity no longer accepts this token.
            }
            if activities[activityID]?.revision == payload.revision {
                activities.removeValue(forKey: activityID)
            }
        }
    }

    private func activityPayload(for report: PendingActivity) throws -> ActivityPayload {
        let token = report.token
        var pending = report
        if pending.revision == nil {
            var book = try Self.registrationBook()
            pending.revision = try allocateRevision(in: &book)
            activities[token.activityID] = pending
        }
        guard let revision = pending.revision else { throw PartnerPushError.unavailable }
        return ActivityPayload(eventID: token.eventID, activityID: token.activityID,
                               startID: token.startID, pushToken: token.pushToken, revision: revision)
    }

    private func configuredToken() async throws -> String {
        let now = Date()
        if let apiToken, now.timeIntervalSince(apiToken.fetchedAt) < refreshInterval {
            return apiToken.value
        }
        let token = try await transport.apiToken()
        apiToken = (token, now)
        return token
    }

    private func currentAccount(cloudEnabled: Bool) async throws -> String? {
        guard cloudEnabled else { return nil }
        do {
            return try await transport.container.userRecordID().recordName
        } catch let error as CKError where error.code == .notAuthenticated {
            return nil
        }
    }
}
