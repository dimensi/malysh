import Foundation

/// Durable intent and per-target outcomes. A diary UUID is not a CloudKit zone
/// or a relay registration; both coordinates remain fixed for all retries.
struct DiaryDeletionJournal: Codable, Equatable {
    enum TargetObservation {
        case sameTargetPresent, targetAbsent, definitivelyNotApplied
    }

    enum BarrierObservation {
        case notApplied, installed
    }

    struct Identity: Codable, Equatable {
        let account: String
        let container: String
        let environment: String
    }

    struct RelayRegistration: Codable, Equatable, Sendable {
        let installationID: UUID
        let registrationID: UUID
        let revision: UInt64
        let operationID: UUID
        let endpoint: URL
    }

    enum TargetScope: String, Codable {
        case local, privateCloudRoot, privateCloud, sharedCloud
    }

    enum TargetPhase: String, Codable {
        case prepared, inFlight, rejected, confirmed, cancelling, cancelled
    }

    enum TargetEffect: String, Codable {
        case notRequired, pending, inFlight, completed, notApplied, expired, fenced
    }

    struct Target: Codable, Equatable {
        let id: UUID
        let diaryID: UUID?
        let scope: TargetScope
        let zoneName: String?
        let zoneOwner: String?
        let shareRecordName: String?
        let shareChangeTag: String?
        let rootURI: URL?
        let rootRecordName: String?
        let autoExportScope: String?
        let autoExportRevision: UUID?
        let externalDiary: PartnerPushDiary?
        let relayRegistration: RelayRegistration?
        let rosterIssuedAt: Int64?
        let rosterEndpoint: URL?
        let healthChannel: String?
        let healthEndpoint: URL?
        let healthVersion: Int64?
        let healthKeySuffix: String?
        let healthMode: HealthDiaryDeletionMode?
        let healthRevision: UInt64?
        let healthKeyFingerprint: String?
        let healthKeyMissing: Bool
        /// Consent records the warning; it never proves the barrier exists.
        let healthRiskAccepted: Bool
        let localHealthScopes: [String]
        let cleanUnboundLocalHealth: Bool
        private(set) var phase: TargetPhase
        private(set) var relay: TargetEffect
        private(set) var roster: TargetEffect
        private(set) var health: TargetEffect
        private(set) var healthFinal: TargetEffect
        private(set) var healthKeyCleanup: TargetEffect
        private(set) var localHealthCleanup: TargetEffect

        init(id: UUID = UUID(), diaryID: UUID?, scope: TargetScope, zoneName: String? = nil,
             zoneOwner: String? = nil, shareRecordName: String? = nil, shareChangeTag: String? = nil,
             rootURI: URL? = nil, rootRecordName: String? = nil,
             autoExportScope: String? = nil, autoExportRevision: UUID? = nil,
             externalDiary: PartnerPushDiary? = nil, relayRegistration: RelayRegistration? = nil,
             rosterIssuedAt: Int64? = nil, rosterEndpoint: URL? = nil,
             healthChannel: String? = nil, healthEndpoint: URL? = nil,
             healthVersion: Int64? = nil, healthKeySuffix: String? = nil, healthMode: HealthDiaryDeletionMode? = nil,
             healthRevision: UInt64? = nil, healthKeyFingerprint: String? = nil, healthKeyMissing: Bool = false,
             healthRiskAccepted: Bool = false,
             localHealthScopes: [String] = [], cleanUnboundLocalHealth: Bool = false,
             relay: TargetEffect = .notRequired, roster: TargetEffect = .notRequired,
             health: TargetEffect = .notRequired, healthFinal: TargetEffect = .notRequired,
             healthKeyCleanup: TargetEffect = .notRequired, localHealthCleanup: TargetEffect = .notRequired)
        {
            self.id = id
            self.diaryID = diaryID
            self.scope = scope
            self.zoneName = zoneName
            self.zoneOwner = zoneOwner
            self.shareRecordName = shareRecordName
            self.shareChangeTag = shareChangeTag
            self.rootURI = rootURI
            self.rootRecordName = rootRecordName
            self.autoExportScope = autoExportScope
            self.autoExportRevision = autoExportRevision
            self.externalDiary = externalDiary
            self.relayRegistration = relayRegistration
            self.rosterIssuedAt = rosterIssuedAt
            self.rosterEndpoint = rosterEndpoint
            self.healthChannel = healthChannel
            self.healthEndpoint = healthEndpoint
            self.healthVersion = healthVersion
            self.healthKeySuffix = healthKeySuffix
            self.healthMode = healthMode
            self.healthRevision = healthRevision
            self.healthKeyFingerprint = healthKeyFingerprint
            self.healthKeyMissing = healthKeyMissing
            self.healthRiskAccepted = healthRiskAccepted
            self.localHealthScopes = localHealthScopes
            self.cleanUnboundLocalHealth = cleanUnboundLocalHealth
            phase = .prepared
            self.relay = relay
            self.roster = roster
            self.health = health
            self.healthFinal = healthFinal
            self.healthKeyCleanup = healthKeyCleanup
            self.localHealthCleanup = localHealthCleanup
        }

        var isComplete: Bool {
            if phase == .cancelled {
                return [.notRequired, .completed].contains(healthFinal)
                    && [.notRequired, .completed].contains(healthKeyCleanup)
            }
            return phase == .confirmed && [.notRequired, .completed, .expired, .fenced].contains(relay)
                && [.notRequired, .completed].contains(roster)
                && [.notRequired, .completed].contains(health)
                && [.notRequired, .completed].contains(healthFinal)
                && [.notRequired, .completed].contains(healthKeyCleanup)
                && [.notRequired, .completed, .notApplied].contains(localHealthCleanup)
        }

        fileprivate mutating func begin() throws {
            guard phase == .prepared, [.notRequired, .completed].contains(health)
            else { throw DiaryDeletionJournalError.invalidTransition }
            phase = .inFlight
        }

        /// A still-visible zone does not prove a prior asynchronous purge has
        /// stopped. Only absence or a definitive rejection resolves it.
        fileprivate mutating func resolve(_ observation: TargetObservation) throws {
            guard phase == .inFlight || (phase == .rejected && observation == .targetAbsent)
            else { throw DiaryDeletionJournalError.invalidTransition }
            switch observation {
            case .targetAbsent: phase = .confirmed
            case .definitivelyNotApplied: phase = .prepared
            case .sameTargetPresent: break
            }
        }

        fileprivate mutating func markNotSent() throws {
            guard phase == .inFlight || phase == .prepared else { throw DiaryDeletionJournalError.invalidTransition }
            phase = .rejected
        }

        fileprivate mutating func completeRelay(_ outcome: PartnerPushWorker.DeletionRegistrationOutcome) throws {
            guard phase == .confirmed, relay == .pending else { throw DiaryDeletionJournalError.invalidTransition }
            relay = switch outcome {
            case .completed: .completed
            case .expired: .expired
            case .fenced: .fenced
            }
        }

        var registrationOutcome: PartnerPushWorker.DeletionRegistrationOutcome? {
            switch relay {
            case .completed: .completed
            case .expired: .expired
            case .fenced: .fenced
            default: nil
            }
        }

        fileprivate mutating func completeRoster() throws {
            guard phase == .confirmed, roster == .pending else { throw DiaryDeletionJournalError.invalidTransition }
            roster = .completed
        }

        fileprivate mutating func beginHealth() throws {
            guard phase == .prepared, health == .pending, healthVersion != nil, healthMode != nil,
                  healthRevision != nil,
                  healthMode == .accessOnly || (healthKeySuffix != nil && healthKeyFingerprint != nil)
            else { throw DiaryDeletionJournalError.invalidTransition }
            health = .inFlight
        }

        fileprivate mutating func resolveHealth(_ observation: BarrierObservation) throws {
            guard phase == .prepared, health == .inFlight else { throw DiaryDeletionJournalError.invalidTransition }
            health = observation == .notApplied ? .pending : .completed
        }

        fileprivate mutating func beginHealthFinal() throws {
            guard phase == .confirmed, health == .completed, healthFinal == .pending
            else { throw DiaryDeletionJournalError.invalidTransition }
            healthFinal = .inFlight
        }

        fileprivate mutating func completeHealthFinal() throws {
            guard phase == .confirmed, healthFinal == .inFlight else {
                throw DiaryDeletionJournalError.invalidTransition
            }
            healthFinal = .completed
        }

        /// The caller must freshly prove that the original CloudKit target is
        /// still present before cancelling its reversible Health fence.
        fileprivate mutating func beginCancellation(_ observation: TargetObservation) throws {
            guard observation == .sameTargetPresent, [.prepared, .rejected].contains(phase), health == .completed,
                  healthFinal == .pending, relay == .pending || relay == .notRequired,
                  roster == .pending || roster == .notRequired
            else { throw DiaryDeletionJournalError.invalidTransition }
            phase = .cancelling
            healthFinal = .inFlight
        }

        fileprivate mutating func completeCancellation() throws {
            guard phase == .cancelling, healthFinal == .inFlight else {
                throw DiaryDeletionJournalError.invalidTransition
            }
            phase = .cancelled
            healthFinal = .completed
        }

        /// A target whose Health request has never been sent can be cancelled
        /// without installing or revoking anything.
        fileprivate mutating func cancelUnstarted(_ observation: TargetObservation) throws {
            guard observation == .sameTargetPresent, [.prepared, .rejected].contains(phase),
                  [.notRequired, .pending].contains(health),
                  [.notRequired, .pending].contains(relay), [.notRequired, .pending].contains(roster)
            else { throw DiaryDeletionJournalError.invalidTransition }
            if health == .pending {
                health = .notApplied
                healthFinal = .completed
            }
            phase = .cancelled
        }

        /// Use only after an operation-scoped server check proves preparation
        /// was not applied and the original CloudKit target still exists.
        fileprivate mutating func abandonRejectedHealth(
            barrier: BarrierObservation, target: TargetObservation
        ) throws {
            guard barrier == .notApplied, target == .sameTargetPresent, phase == .prepared, health == .inFlight,
                  healthFinal == .pending else { throw DiaryDeletionJournalError.invalidTransition }
            health = .notApplied
            healthFinal = .completed
            phase = .cancelled
        }

        /// Keychain removal is idempotent. Record it only after the server
        /// outcome is durable so a crash can retry without losing the key.
        fileprivate mutating func completeHealthKeyCleanup() throws {
            guard phase == .confirmed || phase == .cancelled, healthFinal == .completed,
                  healthKeyCleanup == .pending else { throw DiaryDeletionJournalError.invalidTransition }
            healthKeyCleanup = .completed
        }

        fileprivate mutating func completeLocalHealthCleanup() throws {
            guard phase == .confirmed, localHealthCleanup == .pending
            else { throw DiaryDeletionJournalError.invalidTransition }
            localHealthCleanup = .completed
        }

        fileprivate mutating func preserveReplacementLocalData() throws {
            guard phase == .confirmed,
                  [.notRequired, .pending].contains(localHealthCleanup)
            else { throw DiaryDeletionJournalError.invalidTransition }
            localHealthCleanup = .notApplied
        }
    }

    let id: UUID
    let identity: Identity?
    let fullReset: Bool
    private(set) var targets: [Target]

    init(id: UUID = UUID(), identity: Identity?, fullReset: Bool = false, targets: [Target]) throws {
        self.id = id
        self.identity = identity
        self.fullReset = fullReset
        self.targets = targets
        try validate()
    }

    var isComplete: Bool {
        targets.allSatisfy(\.isComplete)
    }

    mutating func begin(_ id: UUID, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.begin() }
    }

    mutating func resolve(_ id: UUID, observation: TargetObservation, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.resolve(observation) }
    }

    mutating func markNotSent(_ id: UUID, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.markNotSent() }
    }

    mutating func completeRelay(
        _ id: UUID, actor: Identity?, outcome: PartnerPushWorker.DeletionRegistrationOutcome
    ) throws {
        try requireActor(actor)
        try update(id) { try $0.completeRelay(outcome) }
    }

    mutating func completeRoster(_ id: UUID, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.completeRoster() }
    }

    mutating func beginHealth(_ id: UUID, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.beginHealth() }
    }

    mutating func resolveHealth(_ id: UUID, observation: BarrierObservation, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.resolveHealth(observation) }
    }

    mutating func beginHealthFinal(_ id: UUID, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.beginHealthFinal() }
    }

    mutating func completeHealthFinal(_ id: UUID, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.completeHealthFinal() }
    }

    mutating func beginCancellation(_ id: UUID, observation: TargetObservation, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.beginCancellation(observation) }
    }

    mutating func completeCancellation(_ id: UUID, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.completeCancellation() }
    }

    mutating func cancelUnstarted(_ id: UUID, observation: TargetObservation, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.cancelUnstarted(observation) }
    }

    mutating func abandonRejectedHealth(
        _ id: UUID, barrier: BarrierObservation, target: TargetObservation, actor: Identity?
    ) throws {
        try requireActor(actor)
        try update(id) { try $0.abandonRejectedHealth(barrier: barrier, target: target) }
    }

    mutating func completeHealthKeyCleanup(_ id: UUID, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.completeHealthKeyCleanup() }
    }

    mutating func completeLocalHealthCleanup(_ id: UUID, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.completeLocalHealthCleanup() }
    }

    mutating func preserveReplacementLocalData(_ id: UUID, actor: Identity?) throws {
        try requireActor(actor)
        try update(id) { try $0.preserveReplacementLocalData() }
    }

    private func requireActor(_ actor: Identity?) throws {
        guard actor == identity else { throw DiaryDeletionJournalError.differentAccount }
    }

    private mutating func update(_ id: UUID, _ operation: (inout Target) throws -> Void) throws {
        guard let index = targets.firstIndex(where: { $0.id == id }) else {
            throw DiaryDeletionJournalError.invalidTarget
        }
        try operation(&targets[index])
    }

    fileprivate func validate() throws {
        guard !targets.isEmpty, Set(targets.map(\.id)).count == targets.count else {
            throw DiaryDeletionJournalError.invalidTarget
        }
        let relayOperations = targets.compactMap(\.relayRegistration?.operationID)
        guard Set(relayOperations).count == relayOperations.count else {
            throw DiaryDeletionJournalError.invalidTarget
        }
        if let identity {
            guard FamilyMember.stableRecordName(identity.account) != nil, !identity.container.isEmpty,
                  !identity.environment.isEmpty else { throw DiaryDeletionJournalError.invalidTarget }
        }
        for target in targets {
            try validate(target)
        }
    }

    private func validate(_ target: Target) throws {
        switch target.scope {
        case .local, .privateCloudRoot:
            guard target.diaryID != nil, target.rootURI != nil, validRootCoordinates(target),
                  target.shareRecordName == nil, target.shareChangeTag == nil,
                  target.externalDiary == nil, target.relayRegistration == nil,
                  target.healthChannel == nil, target.healthEndpoint == nil, target.rosterIssuedAt == nil,
                  target.rosterEndpoint == nil, target.healthVersion == nil, target.healthKeySuffix == nil,
                  target.healthMode == nil, target.healthRevision == nil, target.healthKeyFingerprint == nil,
                  target.healthFinal == .notRequired, target.healthKeyCleanup == .notRequired,
                  !target.healthKeyMissing, !target.healthRiskAccepted,
                  target.relay == .notRequired, target.roster == .notRequired,
                  target.health == .notRequired,
                  validLocalScope(target)
            else { throw DiaryDeletionJournalError.invalidTarget }
        case .privateCloud, .sharedCloud:
            guard let identity, target.zoneName?.isEmpty == false, target.zoneOwner?.isEmpty == false,
                  target.rootRecordName == nil,
                  (target.shareRecordName == nil) == (target.shareChangeTag == nil),
                  target.shareChangeTag?.isEmpty != true,
                  target.localHealthScopes.allSatisfy({
                      $0 == "account:\(identity.account)" || $0 == "offline:account:\(identity.account)"
                  }),
                  !target.cleanUnboundLocalHealth || target.scope == .privateCloud
            else { throw DiaryDeletionJournalError.invalidTarget }
        }
        guard [.notRequired, .pending, .completed, .expired, .fenced].contains(target.relay),
              (target.autoExportScope == nil) == (target.autoExportRevision == nil),
              target.autoExportScope?.isEmpty != true,
              target.autoExportRevision == nil || target.rootURI != nil,
              [.notRequired, .pending, .completed].contains(target.roster),
              (target.relay != .notRequired) == (target.relayRegistration != nil),
              (target.roster != .notRequired) == (target.rosterIssuedAt != nil),
              (target.rosterIssuedAt == nil) == (target.rosterEndpoint == nil),
              target.rosterIssuedAt.map({ $0 > 0 }) != false,
              target.roster == .notRequired || (target.scope == .privateCloud && target.diaryID != nil
                  && target.shareRecordName?.isEmpty == false),
              target.health == .notRequired || target.healthChannel?.isEmpty == false,
              (target.healthChannel == nil) == (target.healthEndpoint == nil),
              (target.healthVersion == nil) == (target.healthMode == nil),
              (target.healthVersion == nil) == (target.healthRevision == nil),
              target.healthKeyFingerprint.map(Self.isFingerprint) != false,
              target.healthVersion.map({ $0 >= 0 }) != false,
              target.healthMode != .present || (target.healthVersion ?? 0) > 0,
              target.healthKeySuffix.map({ ["", ".rotation", ".start"].contains($0) }) != false,
              [.pending, .inFlight, .completed, .notApplied].contains(target.health) == (target.healthVersion != nil),
              (target.healthFinal != .notRequired) == (target.healthVersion != nil),
              [.notRequired, .pending, .completed].contains(target.healthKeyCleanup),
              [.notRequired, .pending, .completed, .notApplied].contains(target.localHealthCleanup),
              target.localHealthCleanup == .notApplied ||
              (target.localHealthCleanup == .notRequired) == target.localHealthScopes.isEmpty,
              !target.cleanUnboundLocalHealth || !target.localHealthScopes.isEmpty,
              Set(target.localHealthScopes).count == target.localHealthScopes.count,
              target.localHealthScopes.allSatisfy({ $0 == "local" || $0.hasPrefix("account:") ||
                      $0.hasPrefix("offline:account:") })
        else { throw DiaryDeletionJournalError.invalidTarget }
        if target.healthMode == .accessOnly {
            guard target.healthKeyMissing, target.healthRiskAccepted, target.healthVersion == 0,
                  target.healthKeySuffix == nil, target.healthKeyFingerprint == nil,
                  target.healthKeyCleanup == .notRequired
            else { throw DiaryDeletionJournalError.invalidTarget }
        } else {
            guard !target.healthKeyMissing, !target.healthRiskAccepted,
                  (target.healthVersion == nil) == (target.healthKeySuffix == nil),
                  (target.healthVersion == nil) == (target.healthKeyFingerprint == nil),
                  (target.healthKeyCleanup != .notRequired) == (target.healthVersion != nil)
            else { throw DiaryDeletionJournalError.invalidTarget }
        }
        try validateExternalTargets(target)
        guard target.phase == .confirmed ||
            ([.notRequired, .pending].contains(target.relay) && target.roster != .completed),
            target.phase == .prepared || [.notRequired, .completed, .notApplied]
                .contains(target.health),
              target.health != .notApplied || target.phase == .cancelled,
              target.phase != .cancelling || target.healthFinal == .inFlight,
              target.phase != .cancelled || [.notRequired, .completed].contains(target.healthFinal),
              target.healthKeyCleanup != .completed ||
              ((target.phase == .confirmed || target.phase == .cancelled) && target.healthFinal == .completed),
              target.localHealthCleanup != .completed || target.phase == .confirmed,
              target.localHealthCleanup != .notApplied || target.phase == .confirmed,
              target.phase == .confirmed || target.phase == .cancelling || target.phase == .cancelled
              || [.notRequired, .pending].contains(target.healthFinal)
        else {
            throw DiaryDeletionJournalError.invalidTransition
        }
    }

    private func validLocalScope(_ target: Target) -> Bool {
        guard target.scope == .privateCloudRoot else { return identity == nil && !target.cleanUnboundLocalHealth }
        guard let identity else { return false }
        return target.localHealthScopes.allSatisfy {
            $0 == "account:\(identity.account)" || $0 == "offline:account:\(identity.account)"
        }
    }

    private func validRootCoordinates(_ target: Target) -> Bool {
        if target.scope == .local {
            return target.zoneName == nil && target.zoneOwner == nil && target.rootRecordName == nil
        }
        return target.zoneName?.isEmpty == false && target.zoneOwner?.isEmpty == false
            && target.rootRecordName?.isEmpty == false
    }

    private func validateExternalTargets(_ target: Target) throws {
        if let registration = target.relayRegistration {
            guard registration.revision > 0, registration.endpoint.scheme == "https",
                  registration.endpoint.host != nil, target.externalDiary != nil
            else { throw DiaryDeletionJournalError.invalidTarget }
        }
        if let diary = target.externalDiary {
            guard let diaryID = target.diaryID, UUID(uuidString: diary.id) == diaryID,
                  diary.zoneName == target.zoneName,
                  diary.shareRecordName == target.shareRecordName,
                  FamilyMember.stableRecordName(diary.ownerRecordName) != nil,
                  diary.isOwner == (target.scope == .privateCloud),
                  !diary.isOwner || diary.ownerRecordName == identity?.account
            else { throw DiaryDeletionJournalError.invalidTarget }
        }
        guard target.rosterEndpoint.map({ $0.scheme == "https" && $0.host != nil }) != false,
              target.healthEndpoint.map({ $0.scheme == "https" && $0.host != nil }) != false,
              target.roster == .notRequired || target.externalDiary != nil,
              target.health == .notRequired || (target.scope == .privateCloud && target.externalDiary != nil)
        else { throw DiaryDeletionJournalError.invalidTarget }
    }

    fileprivate func hasSameTargets(as other: Self) -> Bool {
        guard id == other.id, identity == other.identity, fullReset == other.fullReset,
              targets.count == other.targets.count else { return false }
        return zip(targets, other.targets).allSatisfy { left, right in
            left.id == right.id && left.diaryID == right.diaryID && left.scope == right.scope
                && left.zoneName == right.zoneName && left.zoneOwner == right.zoneOwner
                && left.shareRecordName == right.shareRecordName && left.shareChangeTag == right.shareChangeTag
                && left.rootURI == right.rootURI
                && left.rootRecordName == right.rootRecordName
                && left.autoExportScope == right.autoExportScope && left.autoExportRevision == right.autoExportRevision
                && left.externalDiary == right.externalDiary && left.relayRegistration == right.relayRegistration
                && left.rosterIssuedAt == right.rosterIssuedAt && left.rosterEndpoint == right.rosterEndpoint
                && left.healthChannel == right.healthChannel && left.healthEndpoint == right.healthEndpoint
                && left.healthVersion == right.healthVersion && left.healthKeySuffix == right.healthKeySuffix
                && left.healthMode == right.healthMode && left.healthRevision == right.healthRevision
                && left.healthKeyFingerprint == right.healthKeyFingerprint
                && left.healthKeyMissing == right.healthKeyMissing
                && left.healthRiskAccepted == right.healthRiskAccepted
                && left.localHealthScopes == right.localHealthScopes
                && left.cleanUnboundLocalHealth == right.cleanUnboundLocalHealth
        }
    }

    fileprivate func canAdvance(to other: Self) -> Bool {
        guard hasSameTargets(as: other) else { return false }
        return zip(targets, other.targets).allSatisfy { old, new in
            let phaseAllowed = switch (old.phase, new.phase) {
            case (.prepared, .prepared), (.prepared, .inFlight), (.prepared, .rejected),
                 (.inFlight, .inFlight), (.inFlight, .prepared), (.inFlight, .rejected), (.inFlight, .confirmed),
                 (.rejected, .rejected), (.rejected, .confirmed), (.rejected, .cancelling), (.rejected, .cancelled),
                 (.confirmed, .confirmed), (.prepared, .cancelling),
                 (.cancelling, .cancelling), (.cancelling, .cancelled), (.prepared, .cancelled),
                 (.cancelled, .cancelled): true
            default: false
            }
            let relayAllowed = old.relay == new.relay ||
                (old.relay == .pending && [.completed, .expired, .fenced].contains(new.relay))
            let rosterAllowed = old.roster == new.roster || (old.roster == .pending && new.roster == .completed)
            let healthAllowed = switch (old.health, new.health) {
            case let (old, new) where old == new: true
            case (.pending, .inFlight), (.pending, .notApplied), (.inFlight, .pending),
                 (.inFlight, .completed), (.inFlight, .notApplied): true
            default: false
            }
            let healthFinalAllowed = switch (old.healthFinal, new.healthFinal) {
            case let (old, new) where old == new: true
            case (.pending, .inFlight), (.inFlight, .completed), (.pending, .completed): true
            default: false
            }
            let keyCleanupAllowed = old.healthKeyCleanup == new.healthKeyCleanup ||
                (old.healthKeyCleanup == .pending && new.healthKeyCleanup == .completed)
            let localCleanupAllowed = old.localHealthCleanup == new.localHealthCleanup ||
                (old.localHealthCleanup == .pending && new.localHealthCleanup == .completed) ||
                ([.pending, .notRequired].contains(old.localHealthCleanup) && new.localHealthCleanup == .notApplied)
            return phaseAllowed && relayAllowed && rosterAllowed && healthAllowed && healthFinalAllowed &&
                keyCleanupAllowed && localCleanupAllowed
        }
    }

    private static func isFingerprint(_ value: String) -> Bool {
        value.count == 64 && value.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) }
    }
}

enum DiaryDeletionJournalError: Error {
    case invalidTarget, invalidTransition, existingOperation, differentOperation, staleOperation
    case incompleteOperation, differentAccount
}

@MainActor
final class DiaryDeletionJournalStore {
    private let directory: URL
    private var file: URL {
        directory.appendingPathComponent("pending.json")
    }

    var hasPendingFile: Bool {
        FileManager.default.fileExists(atPath: file.path)
    }

    init(directory: URL) {
        self.directory = directory
    }

    func load() throws -> DiaryDeletionJournal? {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
        let journal = try JSONDecoder().decode(DiaryDeletionJournal.self, from: data)
        try journal.validate()
        return journal
    }

    func create(_ journal: DiaryDeletionJournal) throws {
        guard try load() == nil else { throw DiaryDeletionJournalError.existingOperation }
        try write(journal)
    }

    func save(_ journal: DiaryDeletionJournal, expecting previous: DiaryDeletionJournal) throws {
        guard let saved = try load(), saved.hasSameTargets(as: journal), saved.hasSameTargets(as: previous) else {
            throw DiaryDeletionJournalError.differentOperation
        }
        // A caller must not roll back another task's in-flight fence using
        // a snapshot obtained before that task suspended for network I/O.
        guard saved == previous else { throw DiaryDeletionJournalError.staleOperation }
        guard saved.canAdvance(to: journal) else { throw DiaryDeletionJournalError.invalidTransition }
        try write(journal)
    }

    func removeCompleted(_ journal: DiaryDeletionJournal) throws {
        guard let saved = try load(), saved == journal else { throw DiaryDeletionJournalError.differentOperation }
        guard saved.isComplete else { throw DiaryDeletionJournalError.incompleteOperation }
        try FileManager.default.removeItem(at: file)
    }

    private func write(_ journal: DiaryDeletionJournal) throws {
        try journal.validate()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(journal).write(
            to: file,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }
}
