import CloudKit
import Foundation

actor PartnerPushWorker {
    static let shared = PartnerPushConfiguration.current.map { PartnerPushWorker(configuration: $0) }
    enum DeletionRegistrationOutcome: String, Codable, Equatable, Sendable {
        case completed
        /// Server proved the exact permission expired; card cleanup is unconfirmed.
        case expired
        /// Server fenced this generation; card cleanup is unconfirmed.
        case fenced
    }

    typealias ExactSender = @Sendable (String, PartnerPushIdentity, ExactUnregisterPayload) async throws -> Void
    typealias EpochSender = @Sendable (String, PartnerPushIdentity, PartnerPushDiary, EpochMessage) async throws -> Void
    private struct EpochSendOverrides {
        let file: URL
        let epoch: EpochSender
        let exact: ExactSender
    }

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

    struct RegistrationPayload: Encodable, Sendable {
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
        let epochID: String?
        let expectedRegistrationID: String?
        let expectedRevision: UInt64?

        init(preferences: Preferences, revision: UInt64, roster: PartnerPushRoster?,
             localizedAlertsV1: Bool = false, registrationID: UUID? = nil,
             epochID: String? = nil, expected: FencedRegistration? = nil)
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
            self.epochID = epochID
            expectedRegistrationID = expected?.registrationID.uuidString.lowercased()
            expectedRevision = expected?.revision
        }
    }

    struct EpochBootstrapPayload: Encodable, Sendable {
        let epochID: String
        let issuedAt: Int64
        let roster: PartnerPushRoster?
    }

    enum EpochMessage: Sendable {
        case bootstrap(EpochBootstrapPayload)
        case registration(RegistrationPayload)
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

    struct EpochRotation: Codable, Equatable, Sendable {
        let installationID: String
        let epochID: String
        let account: String
        let endpoint: URL
        let environment: String
        var closed: Bool
    }

    struct ExactUnregisterPayload: Encodable, Sendable {
        let diary: PartnerPushDiary
        let revision: UInt64
        let registrationID: String
        let operationID: String
        let epochID: String?

        init(_ operation: FencedUnregister, epochID: String? = nil) {
            diary = operation.registration.diary
            revision = operation.registration.revision
            registrationID = operation.registration.registrationID.uuidString.lowercased()
            operationID = operation.operationID.uuidString.lowercased()
            self.epochID = epochID
        }
    }

    struct RetirePayload: Encodable, Sendable {
        let operationID: String
        let epochID: String?

        init(_ operationID: UUID, epochID: String? = nil) {
            self.operationID = operationID.uuidString.lowercased()
            self.epochID = epochID
        }
    }

    private struct InstallationStatusPayload: Encodable, Sendable {}

    struct DeletionRosterPayload: Encodable {
        let revision: UInt64 = 1
        let deviceToken = ""
        let retainDeviceToken = false
        let pushToStartToken = ""
        let kinds: [EventKind] = []
        let roster: PartnerPushRoster
        let finalDeletion: Bool
        let epochID: String?

        init(roster: PartnerPushRoster, finalDeletion: Bool = true, epochID: String? = nil) {
            self.roster = roster
            self.finalDeletion = finalDeletion
            self.epochID = epochID
        }
    }

    struct CapturedOperation: Codable, Equatable {
        let diary: PartnerPushDiary
        let account: String
        let environment: String
        let registration: DiaryDeletionJournal.RelayRegistration
        var outcome: DeletionRegistrationOutcome?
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
        var epochRotation: EpochRotation?
        /// A deletion journal may still refer to an older closed installation.
        var closedEpochs: [String: EpochRotation]?
        /// Kept across retirement until the deletion journal records the exact
        /// result; a pending operation must retain its original credential.
        var capturedOperations: [String: CapturedOperation]?

        var hasNoPendingCapturedOperations: Bool {
            (capturedOperations ?? [:]).values.allSatisfy { $0.outcome != nil }
        }

        mutating func prepareCapturedOperation(_ operation: CapturedOperation) throws -> DeletionRegistrationOutcome? {
            let key = operation.registration.operationID.uuidString.lowercased()
            if let existing = capturedOperations?[key] {
                var target = existing
                target.outcome = nil
                guard target == operation else { throw PartnerPushError.unavailable }
                return existing.outcome
            }
            guard retirementOperationID == nil, retired != true,
                  (capturedOperations?.count ?? 0) < 1024 else { throw PartnerPushError.unavailable }
            capturedOperations = (capturedOperations ?? [:]).merging([key: operation]) { _, new in new }
            return nil
        }

        mutating func completeCapturedOperation(
            _ operation: CapturedOperation, outcome: DeletionRegistrationOutcome
        ) throws {
            let key = operation.registration.operationID.uuidString.lowercased()
            guard var existing = capturedOperations?[key] else { throw PartnerPushError.unavailable }
            var target = existing
            target.outcome = nil
            guard target == operation, existing.outcome == nil || existing.outcome == outcome
            else { throw PartnerPushError.unavailable }
            existing.outcome = outcome
            capturedOperations?[key] = existing
        }

        var hasNoDeviceOperations: Bool {
            diaries.isEmpty && confirmed?.isEmpty != false && fenced?.isEmpty != false &&
                pendingFenced?.isEmpty != false && pendingFence?.isEmpty != false &&
                pendingUnregister?.isEmpty != false && epochRotation == nil
        }

        var hasNoRegistrationsOrOperations: Bool {
            hasNoDeviceOperations && pendingRevocations?.isEmpty != false
        }

        func canPreserveRevocations(endpoint: URL?, environment: String?) -> Bool {
            (pendingRevocations ?? [:]).values.allSatisfy {
                $0.confirmedStop == true && $0.endpoint == endpoint && $0.environment == environment
            }
        }

        func canRefreshLegacy(_ diary: PartnerPushDiary) -> Bool {
            diaries[diary.id] == diary && fenced?[diary.id] == nil && pendingFenced?[diary.id] == nil &&
                pendingFence?[diary.id] == nil && pendingUnregister?[diary.id] == nil &&
                retirementOperationID == nil && epochRotation == nil && retired != true
        }

        func canDiscardUnconfirmed(_ identity: PartnerPushIdentity) -> Bool {
            identity.epochConfirmed == false && identity.epochID != nil && identity.epochIssuedAt != nil &&
                hasNoRegistrationsOrOperations && hasNoPendingCapturedOperations &&
                retirementOperationID == nil && retired != true
        }

        mutating func prepareEpochRotation(identity: PartnerPushIdentity) throws -> EpochRotation {
            guard let epochID = identity.epochID, let endpoint = identity.endpoint,
                  let environment = identity.environment,
                  canPreserveRevocations(endpoint: endpoint, environment: environment),
                  retirementOperationID == nil, retired != true,
                  (closedEpochs?.count ?? 0) < 1024 || closedEpochs?[identity.id] != nil
            else { throw PartnerPushError.unavailable }
            let proposed = EpochRotation(installationID: identity.id, epochID: epochID, account: identity.account,
                                         endpoint: endpoint, environment: environment, closed: false)
            if let existing = epochRotation {
                var expected = proposed
                expected.closed = existing.closed
                guard existing == expected else { throw PartnerPushError.unavailable }
                return existing
            }
            epochRotation = proposed
            return proposed
        }

        mutating func confirmEpochRotation(_ rotation: EpochRotation) throws {
            guard epochRotation == rotation else { throw PartnerPushError.unavailable }
            var confirmed = rotation
            confirmed.closed = true
            epochRotation = confirmed
            closedEpochs = (closedEpochs ?? [:]).merging([rotation.installationID: confirmed]) { _, new in new }
        }

        mutating func completeEpochRotation(_ rotation: EpochRotation, replacement: PartnerPushIdentity) throws {
            guard rotation.closed, epochRotation == rotation, replacement.id != rotation.installationID,
                  replacement.account == rotation.account, replacement.endpoint == rotation.endpoint,
                  replacement.environment == rotation.environment else { throw PartnerPushError.unavailable }
            try completeClosedEpoch(rotation)
        }

        mutating func completeClosedEpoch(_ rotation: EpochRotation) throws {
            guard rotation.closed, epochRotation == rotation, closedEpochs?[rotation.installationID] == rotation,
                  canPreserveRevocations(endpoint: rotation.endpoint, environment: rotation.environment)
            else { throw PartnerPushError.unavailable }
            diaries.removeAll()
            confirmed = nil
            fenced = nil
            pendingFenced = nil
            pendingFence = nil
            pendingUnregister = nil
            epochRotation = nil
        }

        func provesClosedEpoch(_ captured: DiaryDeletionJournal.RelayRegistration, account: String,
                               environment: String) -> Bool
        {
            guard let proof = closedEpochs?[captured.installationID.uuidString.lowercased()] else { return false }
            return proof.closed && proof.account == account && proof.endpoint == captured.endpoint &&
                proof.environment == environment
        }

        /// Persist the returned book before sending this request. A retry after
        /// a lost response must use the same ID, revision and payload.
        mutating func prepareFenced(
            diary: PartnerPushDiary, roster: PartnerPushRoster?, preferences: Preferences,
            now: UInt64, registrationID: UUID
        ) throws -> FencedAttempt {
            guard pendingFenced?[diary.id] == nil, pendingUnregister?[diary.id] == nil,
                  pendingFence?[diary.id] == nil, retirementOperationID == nil,
                  epochRotation == nil, retired != true, lastRevision < UInt64.max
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

        /// Read-only capture for a deletion journal. An uncertain or legacy
        /// registration cannot be turned into an exact removal target.
        func deletionRegistration(
            for diary: PartnerPushDiary, installationID: UUID, endpoint: URL, operationID: UUID
        ) throws -> DiaryDeletionJournal.RelayRegistration? {
            let id = diary.id
            guard endpoint.scheme == "https", endpoint.host != nil,
                  (capturedOperations?.count ?? 0) < 1024 ||
                  capturedOperations?[operationID.uuidString.lowercased()] != nil,
                  retirementOperationID == nil, retired != true, pendingFenced?[id] == nil,
                  pendingFence?[id] == nil, pendingUnregister?[id] == nil else { throw PartnerPushError.unavailable }
            guard let saved = diaries[id] else {
                guard confirmed?[id] == nil, fenced?[id] == nil else { throw PartnerPushError.unavailable }
                return nil
            }
            guard saved == diary, confirmed?[id] == diary, let exact = fenced?[id], exact.diary == diary
            else { throw PartnerPushError.unavailable }
            return DiaryDeletionJournal.RelayRegistration(
                installationID: installationID, registrationID: exact.registrationID, revision: exact.revision,
                operationID: operationID, endpoint: endpoint
            )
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

        mutating func prepareCapturedUnregister(_ operation: FencedUnregister) throws {
            let id = operation.registration.diary.id
            guard retirementOperationID == nil, retired != true else { throw PartnerPushError.unavailable }
            // A later unresolved attempt is independent of the captured
            // target; the relay must prove A without modifying that attempt.
            if pendingFenced?[id] != nil || pendingFence?[id] != nil {
                return
            }
            if let existing = pendingUnregister?[id] {
                guard existing == operation else { throw PartnerPushError.unavailable }
                return
            }
            guard fenced?[id] == operation.registration else { return }
            let prepared = try prepareExactUnregister(operation.registration, operationID: operation.operationID)
            guard prepared == operation else { throw PartnerPushError.unavailable }
        }

        mutating func completeCapturedUnregister(_ operation: FencedUnregister) throws {
            let id = operation.registration.diary.id
            if pendingFenced?[id] != nil || pendingFence?[id] != nil {
                return
            }
            if pendingUnregister?[id] == operation {
                try completeExactUnregister(operation)
            } else if fenced?[id] == operation.registration {
                throw PartnerPushError.unavailable
            }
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
            guard hasNoDeviceOperations, hasNoPendingCapturedOperations else { throw PartnerPushError.unavailable }
            if let retirementOperationID {
                return retirementOperationID
            }
            retirementOperationID = operationID
            return operationID
        }

        mutating func prepareExpiryRetirement(operationID: UUID) throws -> UUID {
            guard hasNoPendingCapturedOperations, epochRotation == nil, retired != true
            else { throw PartnerPushError.unavailable }
            if let retirementOperationID {
                return retirementOperationID
            }
            retirementOperationID = operationID
            return operationID
        }

        mutating func completeExpiryRetirement(operationID: UUID) throws {
            guard retirementOperationID == operationID, hasNoPendingCapturedOperations, epochRotation == nil
            else { throw PartnerPushError.unavailable }
            diaries.removeAll()
            confirmed = nil
            fenced = nil
            pendingFenced = nil
            pendingUnregister = nil
            pendingFence = nil
            retired = true
        }

        mutating func completeRetirement(operationID: UUID) throws {
            guard retirementOperationID == operationID, hasNoDeviceOperations, hasNoPendingCapturedOperations else {
                throw PartnerPushError.unavailable
            }
            retired = true
        }
    }

    struct PendingRevocation: Codable, Equatable {
        let diary: PartnerPushDiary
        let roster: PartnerPushRoster
        let confirmedStop: Bool?
        let endpoint: URL?
        let environment: String?
    }

    private struct PendingActivity: Equatable {
        let diaryID: UUID
        let account: String
        let token: ActivityToken
        var revision: UInt64?
    }

    private struct Pass: Sendable {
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

        let synchronizationRevision = revision
        let memberships = Dictionary(uniqueKeysWithValues:
            snapshot.memberships.values.filter { $0.account == identity.account }.map { ($0.diary.id, $0) })
        let diaries = memberships.mapValues(\.diary)
        var cleanupError: Error?
        do {
            try await drainPendingRevocations(identity: identity, snapshot: snapshot)
        } catch {
            cleanupError = error
        }
        guard revision == synchronizationRevision, self.snapshot == snapshot else { throw PartnerPushError.unavailable }
        do {
            try await revokeObsoleteRegistrations(diaries: diaries, visibleDiaries: snapshot.visibleDiaries,
                                                  identity: identity)
        } catch {
            cleanupError = error
        }
        guard revision == synchronizationRevision, self.snapshot == snapshot else { throw PartnerPushError.unavailable }
        let visible = Set(snapshot.visibleDiaries.map { $0.uuidString.lowercased() })
        let cached = try (Self.registrationBook().confirmed ?? [:]).filter { id, diary in
            visible.contains(id) && (diaries[id].map { $0 == diary } ?? true)
        }
        guard !diaries.isEmpty || !cached.isEmpty else {
            if let cleanupError {
                throw cleanupError
            }
            return
        }
        let entries = pendingEntries(for: identity.account)
        let pass = try await Pass(snapshot: snapshot, identity: identity, apiToken: configuredToken(),
                                  revision: revision, accessRevision: accessRevision)
        try await deliver(memberships: memberships, cached: cached, entries: entries, pass: pass)
        if let cleanupError {
            throw cleanupError
        }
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
            guard isCurrent(pass) else { return }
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
            guard isCurrent(pass) else { return }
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
        var deferredError: Error?
        for (id, diary) in try Self.registrationBook().diaries {
            if !visible.contains(id) || (diaries[id].map { $0 != diary } ?? false) {
                do {
                    try await revoke(diaryID: id, identity: identity)
                } catch {
                    deferredError = error
                }
            }
        }
        if let deferredError {
            throw deferredError
        }
    }

    private func installation(for account: String?, hasMemberships: Bool) async throws -> PartnerPushIdentity? {
        if let loaded = try PartnerPushIdentity.load(),
           let existing = try recoverEpochRotationIfNeeded(loaded, account: account)
        {
            guard existing.endpoint != nil, existing.environment != nil,
                  existing.pendingRevokeEndpoint == nil, existing.pendingRevokeEnvironment == nil
            else { throw PartnerPushError.unavailable }
            if existing.account == account, existing.endpoint == transport.configuration.endpoint,
               existing.environment == transport.configuration.environment,
               try Self.registrationBook().retirementOperationID == nil
            {
                return existing
            }
            if try Self.registrationBook().canDiscardUnconfirmed(existing) {
                try PartnerPushIdentity.removeUnconfirmedEpoch(existing)
            } else {
                try await retireInstallation(existing)
            }
            registered.removeAll()
            activities = activities.filter { $0.value.account == account }
        } else if let recovered = try recoverMissingIdentity(account: account) {
            return recovered
        }
        guard let account else { return nil }
        let pendingForAccount = try Self.registrationBook().pendingRevocations?.values.contains {
            $0.diary.ownerRecordName == account && $0.endpoint == transport.configuration.endpoint &&
                $0.environment == transport.configuration.environment
        } == true
        guard hasMemberships || pendingForAccount else { return nil }
        let identity = try PartnerPushIdentity.create(account: account, configuration: transport.configuration)
        refreshAcknowledgementBinding()
        return identity
    }

    private func recoverMissingIdentity(account: String?) throws -> PartnerPushIdentity? {
        var book = try Self.registrationBook()
        if let rotation = book.epochRotation, rotation.closed {
            if account == rotation.account {
                return try finishEpochRotation(rotation, current: nil)
            }
            try book.completeClosedEpoch(rotation)
            try saveRegistrationBook(book)
        }
        if book.retired == true {
            guard book.retirementOperationID != nil, book.hasNoDeviceOperations,
                  book.canPreserveRevocations(endpoint: transport.configuration.endpoint,
                                              environment: transport.configuration.environment)
            else { throw PartnerPushError.unavailable }
            var cleared = RegistrationBook()
            cleared.closedEpochs = book.closedEpochs
            cleared.pendingRevocations = book.pendingRevocations
            cleared.capturedOperations = book.capturedOperations
            try saveRegistrationBook(cleared)
        } else {
            // Missing Keychain data never proves device cleanup completed.
            guard book.hasNoDeviceOperations,
                  book.canPreserveRevocations(endpoint: transport.configuration.endpoint,
                                              environment: transport.configuration.environment),
                  book.retirementOperationID == nil else { throw PartnerPushError.unavailable }
        }
        return nil
    }

    private func recoverEpochRotationIfNeeded(
        _ identity: PartnerPushIdentity, account: String?
    ) throws -> PartnerPushIdentity? {
        guard let rotation = try Self.registrationBook().epochRotation else { return identity }
        if rotation.closed {
            if account != rotation.account {
                guard identity.account == rotation.account, identity.endpoint == rotation.endpoint,
                      identity.environment == rotation.environment else { throw PartnerPushError.unavailable }
                if identity.id == rotation.installationID {
                    guard identity.epochID == rotation.epochID else { throw PartnerPushError.unavailable }
                    try PartnerPushIdentity.removeClosedEpoch(identity)
                } else {
                    try PartnerPushIdentity.removeUnconfirmedEpoch(identity)
                }
                var book = try Self.registrationBook()
                try book.completeClosedEpoch(rotation)
                try saveRegistrationBook(book)
                registered.removeAll()
                revision += 1
                refreshAcknowledgementBinding()
                return nil
            }
            return try finishEpochRotation(rotation, current: identity)
        }
        guard account == rotation.account, identity.id == rotation.installationID, identity.epochID == rotation.epochID
        else { throw PartnerPushError.unavailable }
        return identity
    }

    private func finishEpochRotation(
        _ rotation: EpochRotation, current: PartnerPushIdentity?
    ) throws -> PartnerPushIdentity {
        guard rotation.closed, rotation.endpoint == transport.configuration.endpoint,
              rotation.environment == transport.configuration.environment else { throw PartnerPushError.unavailable }
        let replacement: PartnerPushIdentity
        if let current, current.id == rotation.installationID {
            guard current.epochID == rotation.epochID else { throw PartnerPushError.unavailable }
            replacement = try PartnerPushIdentity.rotateClosedEpoch(current, configuration: transport.configuration)
        } else if let current {
            replacement = current
        } else {
            replacement = try PartnerPushIdentity.create(
                account: rotation.account,
                configuration: transport.configuration
            )
        }
        guard replacement.epochID != nil, replacement.epochIssuedAt != nil else { throw PartnerPushError.unavailable }
        var book = try Self.registrationBook()
        try book.completeEpochRotation(rotation, replacement: replacement)
        try saveRegistrationBook(book)
        registered.removeAll()
        revision += 1
        refreshAcknowledgementBinding()
        return replacement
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
        guard book.hasNoPendingCapturedOperations else { throw PartnerPushError.unavailable }
        if book.canDiscardUnconfirmed(identity) {
            try PartnerPushIdentity.removeUnconfirmedEpoch(identity)
            return
        }
        guard book.canPreserveRevocations(endpoint: endpoint, environment: environment)
        else { throw PartnerPushError.unavailable }
        if book.retired == true {
            guard book.retirementOperationID != nil, book.hasNoDeviceOperations
            else { throw PartnerPushError.unavailable }
        } else {
            try await retireDeviceOperations(identity, destination: destination)
            book = try Self.registrationBook()
        }
        guard let current = try PartnerPushIdentity.load(), current.id == identity.id,
              current.account == identity.account, current.secret == identity.secret
        else {
            throw PartnerPushError.unavailable
        }
        try PartnerPushIdentity.remove()
        var cleared = RegistrationBook()
        cleared.closedEpochs = book.closedEpochs
        cleared.pendingRevocations = book.pendingRevocations
        cleared.capturedOperations = book.capturedOperations
        try saveRegistrationBook(cleared)
        refreshAcknowledgementBinding()
    }

    private func retireDeviceOperations(
        _ identity: PartnerPushIdentity,
        destination: PartnerPushTransport
    ) async throws {
        var book = try Self.registrationBook()
        if let operation = book.retirementOperationID, identity.epochID != nil {
            do {
                try await finishExpiryRetirement(operation, identity: identity, destination: destination)
                return
            } catch PartnerPushError.rejected(409) {
                // An active epoch still requires exact per-family cleanup.
            }
        }
        let ids = Set(book.diaries.keys).union(book.fenced?.keys ?? [String: FencedRegistration]().keys)
            .union(book.pendingFenced?.keys ?? [String: FencedAttempt]().keys)
        for id in ids.sorted() {
            do {
                try await revoke(diaryID: id, identity: identity, using: destination)
            } catch PartnerPushError.rejected(409) where identity.epochID != nil {
                book = try Self.registrationBook()
                let operation = try book.prepareExpiryRetirement(operationID: UUID())
                try saveRegistrationBook(book)
                try await finishExpiryRetirement(operation, identity: identity, destination: destination)
                return
            }
        }
        book = try Self.registrationBook()
        let operation = try book.prepareRetirement(operationID: UUID())
        try saveRegistrationBook(book)
        try await destination.send("/v2/devices/retire", identity: identity,
                                   payload: RetirePayload(operation, epochID: identity.epochID))
        book = try Self.registrationBook()
        try book.completeRetirement(operationID: operation)
        try saveRegistrationBook(book)
    }

    private func finishExpiryRetirement(
        _ operation: UUID, identity: PartnerPushIdentity, destination: PartnerPushTransport
    ) async throws {
        try await destination.send("/v2/devices/retire", identity: identity,
                                   payload: RetirePayload(operation, epochID: identity.epochID))
        var book = try Self.registrationBook()
        try book.completeExpiryRetirement(operationID: operation)
        try saveRegistrationBook(book)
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

    func verifyDeletionProtocol() async throws {
        try await transport.verifyDeletionProtocol()
    }

    /// Captures only an already confirmed exact registration; nothing is sent
    /// or revoked while the user can still cancel the diary deletion.
    func deletionRegistration(
        for diary: PartnerPushDiary, account: String, operationID: UUID
    ) throws -> DiaryDeletionJournal.RelayRegistration? {
        let book = try Self.registrationBook()
        guard let identity = try PartnerPushIdentity.load() else {
            guard book.hasNoRegistrationsOrOperations, book.retirementOperationID == nil
            else { throw PartnerPushError.unavailable }
            return nil
        }
        guard identity.account == account, let installationID = UUID(uuidString: identity.id),
              let endpoint = identity.endpoint, endpoint == transport.configuration.endpoint,
              identity.environment == transport.configuration.environment,
              identity.pendingRevokeEndpoint == nil, identity.pendingRevokeEnvironment == nil
        else { throw PartnerPushError.unavailable }
        return try book.deletionRegistration(
            for: diary, installationID: installationID, endpoint: endpoint, operationID: operationID
        )
    }

    /// After the journal confirms the diary target is gone, retire only the
    /// captured registration. A later generation must not be removed.
    @discardableResult
    func completeDeletionRegistration(
        for diary: PartnerPushDiary, account: String, captured: DiaryDeletionJournal.RelayRegistration
    ) async throws -> DeletionRegistrationOutcome {
        var book = try Self.registrationBook()
        let recorded = CapturedOperation(
            diary: diary, account: account, environment: transport.configuration.environment,
            registration: captured, outcome: nil
        )
        if let existing = book.capturedOperations?[captured.operationID.uuidString.lowercased()] {
            var expected = existing
            expected.outcome = nil
            guard expected == recorded else { throw PartnerPushError.unavailable }
            if let outcome = existing.outcome {
                return outcome
            }
        }
        if book.provesClosedEpoch(captured, account: account, environment: transport.configuration.environment) {
            if book.capturedOperations?[captured.operationID.uuidString.lowercased()] != nil {
                try book.completeCapturedOperation(recorded, outcome: .expired)
                try saveRegistrationBook(book)
            }
            return .expired
        }
        guard let identity = try PartnerPushIdentity.load(), identity.account == account,
              UUID(uuidString: identity.id) == captured.installationID,
              identity.endpoint == captured.endpoint, captured.endpoint == transport.configuration.endpoint,
              identity.environment == transport.configuration.environment else { throw PartnerPushError.unavailable }
        _ = try book.prepareCapturedOperation(recorded)
        let registration = FencedRegistration(
            diary: diary, registrationID: captured.registrationID, revision: captured.revision
        )
        let operation = FencedUnregister(registration: registration, operationID: captured.operationID)
        try book.prepareCapturedUnregister(operation)
        try saveRegistrationBook(book)
        let payload = ExactUnregisterPayload(operation, epochID: identity.epochID)
        let outcome = try await sendCapturedUnregister(identity: identity, payload: payload, sender: nil)
        book = try Self.registrationBook()
        let wasCurrent = book.fenced?[diary.id] == registration &&
            book.pendingFenced?[diary.id] == nil && book.pendingFence?[diary.id] == nil
        try book.completeCapturedUnregister(operation)
        try book.completeCapturedOperation(recorded, outcome: outcome)
        try saveRegistrationBook(book)
        if wasCurrent {
            registered.removeValue(forKey: diary.id)
        }
        return outcome
    }

    private func sendCapturedUnregister(
        identity: PartnerPushIdentity, payload: ExactUnregisterPayload, sender: ExactSender?
    ) async throws -> DeletionRegistrationOutcome {
        do {
            try await sendExact("/v2/devices/unregister", identity: identity, payload: payload, sender: sender,
                                using: nil)
        } catch PartnerPushError.rejected(409) {
            do {
                try await sendExact("/v2/devices/fence", identity: identity, payload: payload, sender: sender,
                                    using: nil)
                return .fenced
            } catch PartnerPushError.rejected(409) {
                try await sendExact("/v2/devices/expired", identity: identity, payload: payload, sender: sender,
                                    using: nil)
                return .expired
            }
        }
        return .completed
    }

    /// Called only after the caller durably records the exact result in its
    /// deletion journal; repeated acknowledgement is harmless.
    func acknowledgeDeletionRegistration(
        for diary: PartnerPushDiary, account: String, captured: DiaryDeletionJournal.RelayRegistration,
        outcome: DeletionRegistrationOutcome
    ) throws {
        var book = try Self.registrationBook()
        let key = captured.operationID.uuidString.lowercased()
        guard let existing = book.capturedOperations?[key] else { return }
        guard existing == CapturedOperation(diary: diary, account: account,
                                            environment: transport.configuration.environment,
                                            registration: captured, outcome: outcome)
        else { throw PartnerPushError.unavailable }
        book.capturedOperations?.removeValue(forKey: key)
        try saveRegistrationBook(book)
    }

    /// Call only after user confirmation; the returned immutable timestamp is
    /// stored in the deletion journal before any remote destructive action.
    func deletionRoster(for diary: PartnerPushDiary, account: String) async throws -> (Int64, URL) {
        guard diary.isOwner, diary.ownerRecordName == account,
              let roster = PartnerPushRosterBuilder.proposedOwnerOnly(diary: diary)
        else { throw PartnerPushError.unavailable }
        try await transport.verifyDeletionProtocol()
        _ = try await transport.authenticate(apiToken: configuredToken())
        guard try await transport.container.userRecordID().recordName == account else {
            throw PartnerPushError.unavailable
        }
        return (roster.issuedAt, transport.configuration.endpoint)
    }

    /// Publish only after the journal proves that exact CloudKit zone is gone.
    func completeDeletionRoster(
        for diary: PartnerPushDiary, account: String, issuedAt: Int64, endpoint: URL
    ) async throws {
        guard diary.isOwner, diary.ownerRecordName == account, issuedAt > 0,
              endpoint == transport.configuration.endpoint
        else { throw PartnerPushError.unavailable }
        let identity = try PartnerPushIdentity.ephemeral(account: account, configuration: transport.configuration)
        let roster = PartnerPushRoster(
            version: 1, diaryID: diary.id, ownerRecordName: account, issuedAt: issuedAt,
            participants: [.init(recordName: account, permission: "owner")], revoked: true
        )
        try await transport.send(
            "/v2/rosters/finalize", identity: identity, diary: diary, apiToken: configuredToken(),
            payload: DeletionRosterPayload(roster: roster)
        )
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
        let payload = ExactUnregisterPayload(operation, epochID: identity.epochID)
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
        let payload = ExactUnregisterPayload(operation, epochID: identity.epochID)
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

        func sendCapturedUnregisterForTesting(
            identity: PartnerPushIdentity, payload: ExactUnregisterPayload, sender: @escaping ExactSender
        ) async throws -> DeletionRegistrationOutcome {
            try await sendCapturedUnregister(identity: identity, payload: payload, sender: sender)
        }

        func sendFencedAttemptForTesting(
            _ attempt: FencedAttempt, identity: PartnerPushIdentity, file: URL, sender: @escaping EpochSender
        ) async throws {
            let synthetic = Snapshot(
                cloudEnabled: true, visibleDiaries: [], memberships: [:], preferences: attempt.preferences
            )
            snapshot = synthetic
            let pass = Pass(snapshot: synthetic, identity: identity, apiToken: "fixture",
                            revision: revision, accessRevision: accessRevision)
            try await sendFencedAttempt(attempt, pass: pass, file: file, sender: sender)
        }

        func invalidatePassForTesting() {
            revision += 1
        }

        func resolvePendingFencedForTesting(
            _ attempt: FencedAttempt, current: (roster: PartnerPushRoster?, preferences: Preferences),
            identity: PartnerPushIdentity, file: URL, senders: (epoch: EpochSender, exact: ExactSender)
        ) async throws -> Bool {
            let synthetic = Snapshot(cloudEnabled: true, visibleDiaries: [], memberships: [:],
                                     preferences: current.preferences)
            snapshot = synthetic
            let pass = Pass(snapshot: synthetic, identity: identity, apiToken: "fixture",
                            revision: revision, accessRevision: accessRevision)
            return try await resolvePendingFenced(
                attempt, roster: current.roster, preferences: current.preferences, pass: pass,
                overrides: EpochSendOverrides(file: file, epoch: senders.epoch, exact: senders.exact)
            )
        }
    #endif

    /// A confirmed stop publishes the owner-only roster. Its original account
    /// and endpoint remain fixed across account changes and retries.
    func revokePartnerRoster(diary: PartnerPushDiary, sourceModifiedAt: Int64? = nil) async {
        guard let roster = PartnerPushRosterBuilder.ownerOnly(diary: diary, sourceModifiedAt: sourceModifiedAt),
              let identity = try? PartnerPushIdentity.load(),
              identity.account == diary.ownerRecordName, let endpoint = identity.endpoint,
              let environment = identity.environment,
              var book = try? Self.registrationBook()
        else { return }
        let pending = PendingRevocation(diary: diary, roster: roster, confirmedStop: true,
                                        endpoint: endpoint, environment: environment)
        book.pendingRevocations = (book.pendingRevocations ?? [:])
            .merging([diary.id: pending]) { _, current in current }
        do {
            try saveRegistrationBook(book)
            try await publishRevocation(pending, identity: identity)
            clearPendingRevocation(pending)
        } catch {
            // The pending entry stays; the next drain retries it.
        }
    }

    /// Publishing an old roster must never remove a newer local registration.
    private func publishRevocation(_ pending: PendingRevocation, identity: PartnerPushIdentity) async throws {
        guard pending.confirmedStop == true, pending.diary.ownerRecordName == identity.account,
              pending.endpoint == transport.configuration.endpoint,
              pending.environment == transport.configuration.environment else { throw PartnerPushError.unavailable }
        if let epochID = identity.epochID, let issuedAt = identity.epochIssuedAt {
            let probe = PartnerPushRoster(
                version: 1, diaryID: pending.diary.id, ownerRecordName: identity.account,
                issuedAt: pending.roster.issuedAt,
                participants: [.init(recordName: identity.account, permission: "owner")], revoked: nil
            )
            try await transport.send(
                "/v2/devices/bootstrap", identity: identity, diary: pending.diary, apiToken: configuredToken(),
                payload: EpochBootstrapPayload(epochID: epochID, issuedAt: issuedAt, roster: probe)
            )
            try PartnerPushIdentity.confirmEpoch(identity)
        } else {
            try await transport.send("/v2/devices/status", identity: identity, payload: InstallationStatusPayload())
        }
        let payload = DeletionRosterPayload(roster: pending.roster, finalDeletion: false, epochID: identity.epochID)
        try await transport.send("/v2/rosters/revoke", identity: identity, diary: pending.diary,
                                 apiToken: configuredToken(), payload: payload)
    }

    /// Retries recorded revocations. The built roster is reused, so the
    /// issuedAt fence keeps its position across retries.
    private func drainPendingRevocations(identity: PartnerPushIdentity, snapshot: Snapshot) async throws {
        guard let pending = try Self.registrationBook().pendingRevocations, !pending.isEmpty else { return }
        let initialRevision = revision
        var deferredError: Error?
        for entry in pending.values where entry.diary.ownerRecordName == identity.account {
            do {
                if identity.epochID != nil {
                    let probe = PartnerPushRoster(
                        version: 1, diaryID: entry.diary.id, ownerRecordName: identity.account,
                        issuedAt: entry.roster.issuedAt,
                        participants: [.init(recordName: identity.account, permission: "owner")], revoked: nil
                    )
                    let pass = try await Pass(snapshot: snapshot, identity: identity, apiToken: configuredToken(),
                                              revision: revision, accessRevision: accessRevision)
                    try await ensureEpoch(diary: entry.diary, roster: probe, pass: pass, sender: nil)
                    guard isCurrent(pass) else { throw PartnerPushError.unavailable }
                }
                try await publishRevocation(entry, identity: identity)
                clearPendingRevocation(entry)
            } catch {
                if revision != initialRevision {
                    throw error
                }
                deferredError = error
            }
        }
        if let deferredError {
            throw deferredError
        }
    }

    private func clearPendingRevocation(_ expected: PendingRevocation) {
        guard var book = try? Self.registrationBook(),
              book.pendingRevocations?[expected.diary.id] == expected else { return }
        book.pendingRevocations?.removeValue(forKey: expected.diary.id)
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
        if hasFreshRegistration(diary, roster: roster, pass: pass) {
            return true
        }
        if pass.identity.epochID == nil {
            return try await refreshLegacyRegistration(diary, roster: roster, pass: pass)
        }
        do {
            guard let book = try await registrationBookAfterFence(diary: diary, roster: roster, pass: pass)
            else { return false }
            if let pending = book.pendingFenced?[diary.id] {
                guard pending.registration.diary == diary else { throw PartnerPushError.unavailable }
                let reused = try await resolvePendingFenced(
                    pending, roster: roster, preferences: preferences, pass: pass
                )
                guard isCurrent(pass) else { return false }
                if reused {
                    registered[diary.id] = Registration(diary: diary, roster: roster, preferences: preferences,
                                                        date: Date(), accessRevision: pass.accessRevision)
                    return true
                }
            }
            return try await createEpochRegistration(diary, roster: roster, pass: pass)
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

    private func createEpochRegistration(
        _ diary: PartnerPushDiary, roster: PartnerPushRoster?, pass: Pass
    ) async throws -> Bool {
        // Confirm the server epoch before persisting the first registration
        // intent. An unacknowledged bootstrap cannot have sent a device.
        try await ensureEpoch(diary: diary, roster: roster, pass: pass, sender: nil)
        guard isCurrent(pass) else { return false }
        var book = try Self.registrationBook()
        let preferences = pass.snapshot.preferences
        let attempt = try book.prepareFenced(
            diary: diary, roster: roster, preferences: preferences,
            now: UInt64(Date().timeIntervalSince1970 * 1000), registrationID: UUID()
        )
        try saveRegistrationBook(book)
        try await sendFencedAttempt(attempt, pass: pass)
        guard isCurrent(pass) else { return false }
        registered[diary.id] = Registration(diary: diary, roster: roster, preferences: preferences,
                                            date: Date(), accessRevision: pass.accessRevision)
        return true
    }

    private func registrationBookAfterFence(
        diary: PartnerPushDiary, roster: PartnerPushRoster?, pass: Pass
    ) async throws -> RegistrationBook? {
        let book = try Self.registrationBook()
        guard book.pendingFence?[diary.id] != nil else { return book }
        try await ensureEpoch(diary: diary, roster: roster, pass: pass, sender: nil)
        guard isCurrent(pass) else { return nil }
        try await settlePendingRegistration(diaryID: diary.id, identity: pass.identity)
        guard isCurrent(pass) else { return nil }
        return try Self.registrationBook()
    }

    private func hasFreshRegistration(_ diary: PartnerPushDiary, roster: PartnerPushRoster?, pass: Pass) -> Bool {
        guard let current = registered[diary.id] else { return false }
        return current.diary == diary && current.roster == roster && current.preferences == pass.snapshot.preferences &&
            current.accessRevision == pass.accessRevision && Date().timeIntervalSince(current.date) < refreshInterval
    }

    private func refreshLegacyRegistration(
        _ diary: PartnerPushDiary, roster: PartnerPushRoster?, pass: Pass
    ) async throws -> Bool {
        var book = try Self.registrationBook()
        guard book.canRefreshLegacy(diary) else { throw PartnerPushError.unavailable }
        let revision = try allocateRevision(in: &book)
        let payload = RegistrationPayload(preferences: pass.snapshot.preferences, revision: revision, roster: roster,
                                          localizedAlertsV1: true)
        try await transport.send(
            "/v1/devices", identity: pass.identity, diary: diary, apiToken: pass.apiToken, payload: payload,
            validate: { try await self.requireCurrent(pass) }
        )
        guard isCurrent(pass) else { return false }
        registered[diary.id] = Registration(diary: diary, roster: roster, preferences: pass.snapshot.preferences,
                                            date: Date(), accessRevision: pass.accessRevision)
        return true
    }

    private func resolvePendingFenced(
        _ pending: FencedAttempt, roster: PartnerPushRoster?, preferences: Preferences, pass: Pass,
        overrides: EpochSendOverrides? = nil
    ) async throws -> Bool {
        let file = overrides?.file ?? Self.registrationFile
        if pending.roster == roster, pending.preferences == preferences {
            do {
                try await sendFencedAttempt(pending, pass: pass, file: file, sender: overrides?.epoch)
                return true
            } catch PartnerPushError.rejected(409) {
                guard isCurrent(pass) else { throw PartnerPushError.unavailable }
            } catch PartnerPushError.rejected(403) {
                guard isCurrent(pass) else { throw PartnerPushError.unavailable }
                // Capacity or access rejection is not proof that an earlier
                // apply failed. Fence the exact intent before dropping it.
                try await settlePendingRegistration(
                    diaryID: pending.registration.diary.id, identity: pass.identity,
                    file: file, sender: overrides?.exact
                )
                throw PartnerPushError.unavailable
            }
        } else {
            // Bootstrap is read-only and uses the new snapshot, never the
            // superseded pending roster or preferences.
            try await ensureEpoch(
                diary: pending.registration.diary,
                roster: roster,
                pass: pass,
                sender: overrides?.epoch
            )
            guard isCurrent(pass) else { throw PartnerPushError.unavailable }
        }
        // A stale or expired lease must be fenced before a new intent is made.
        try await settlePendingRegistration(diaryID: pending.registration.diary.id, identity: pass.identity,
                                            file: file, sender: overrides?.exact)
        return false
    }

    private func sendFencedAttempt(
        _ attempt: FencedAttempt, pass: Pass, file: URL? = PartnerPushWorker.registrationFile,
        sender: EpochSender? = nil
    ) async throws {
        let registration = attempt.registration
        guard let epochID = pass.identity.epochID, UUID(uuidString: epochID) != nil
        else { throw PartnerPushError.unavailable }
        let book = try Self.registrationBook(at: file)
        let previous = book.fenced?[registration.diary.id]
        guard previous == nil || previous?.diary == registration.diary else { throw PartnerPushError.unavailable }
        let payload = RegistrationPayload(
            preferences: attempt.preferences, revision: registration.revision, roster: attempt.roster,
            localizedAlertsV1: true, registrationID: registration.registrationID,
            epochID: epochID, expected: previous
        )
        try await ensureEpoch(diary: registration.diary, roster: attempt.roster, pass: pass, sender: sender)
        guard isCurrent(pass) else { throw PartnerPushError.unavailable }
        try await sendEpoch("/v2/devices/prepare", diary: registration.diary, pass: pass,
                            message: .registration(payload), sender: sender)
        guard isCurrent(pass) else { throw PartnerPushError.unavailable }
        try await sendEpoch("/v2/devices", diary: registration.diary, pass: pass,
                            message: .registration(payload), sender: sender)
        var updated = try Self.registrationBook(at: file)
        try updated.confirmFenced(attempt)
        try Self.saveRegistrationBook(updated, at: file)
    }

    private func ensureEpoch(
        diary: PartnerPushDiary, roster: PartnerPushRoster?, pass: Pass, sender: EpochSender?
    ) async throws {
        guard let epochID = pass.identity.epochID, let issuedAt = pass.identity.epochIssuedAt,
              UUID(uuidString: epochID) != nil, issuedAt > 0 else { throw PartnerPushError.unavailable }
        do {
            try await sendEpoch(
                "/v2/devices/bootstrap", diary: diary, pass: pass,
                message: .bootstrap(EpochBootstrapPayload(epochID: epochID, issuedAt: issuedAt, roster: roster)),
                sender: sender
            )
            if sender == nil {
                guard isCurrent(pass) else { throw PartnerPushError.unavailable }
                try PartnerPushIdentity.confirmEpoch(pass.identity)
            }
        } catch let PartnerPushError.rejected(status) where sender == nil && (status == 401 || status == 409) {
            if try Self.registrationBook().canDiscardUnconfirmed(pass.identity) {
                guard isCurrent(pass) else { throw PartnerPushError.unavailable }
                _ = try PartnerPushIdentity.rotateUnconfirmedEpoch(
                    pass.identity,
                    configuration: transport.configuration
                )
                registered.removeAll()
                revision += 1
                refreshAcknowledgementBinding()
                throw PartnerPushError.unavailable
            }
            try await closeAndRotateEpoch(diary: diary, roster: roster, pass: pass)
            throw PartnerPushError.unavailable
        }
    }

    private func closeAndRotateEpoch(diary: PartnerPushDiary, roster: PartnerPushRoster?, pass: Pass) async throws {
        guard isCurrent(pass), let epochID = pass.identity.epochID, let issuedAt = pass.identity.epochIssuedAt
        else { throw PartnerPushError.unavailable }
        var book = try Self.registrationBook()
        let rotation = try book.prepareEpochRotation(identity: pass.identity)
        try saveRegistrationBook(book)
        if !rotation.closed {
            try await sendEpoch(
                "/v2/devices/abandon", diary: diary, pass: pass,
                message: .bootstrap(EpochBootstrapPayload(epochID: epochID, issuedAt: issuedAt, roster: roster)),
                sender: nil
            )
            guard isCurrent(pass) else { throw PartnerPushError.unavailable }
            book = try Self.registrationBook()
            try book.confirmEpochRotation(rotation)
            try saveRegistrationBook(book)
        }
        guard isCurrent(pass), let closed = try Self.registrationBook().epochRotation, closed.closed,
              let current = try PartnerPushIdentity.load() else { throw PartnerPushError.unavailable }
        _ = try finishEpochRotation(closed, current: current)
    }

    private func sendEpoch(
        _ route: String, diary: PartnerPushDiary, pass: Pass, message: EpochMessage, sender: EpochSender?
    ) async throws {
        if let sender {
            try await sender(route, pass.identity, diary, message)
            return
        }
        switch message {
        case let .bootstrap(payload):
            try await transport.send(
                route,
                identity: pass.identity,
                diary: diary,
                apiToken: pass.apiToken,
                payload: payload,
                validate: { try await self.requireCurrent(pass) }
            )
        case let .registration(payload):
            try await transport.send(
                route,
                identity: pass.identity,
                diary: diary,
                apiToken: pass.apiToken,
                payload: payload,
                validate: { try await self.requireCurrent(pass) }
            )
        }
    }

    private func requireCurrent(_ pass: Pass) throws {
        guard isCurrent(pass) else { throw PartnerPushError.unavailable }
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
            guard isCurrent(pass) else { return }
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
            guard isCurrent(pass) else { return }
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
