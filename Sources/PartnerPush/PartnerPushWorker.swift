import CloudKit
import Foundation

actor PartnerPushWorker {
    static let shared = PartnerPushConfiguration.current.map { PartnerPushWorker(configuration: $0) }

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

        init(preferences: Preferences, revision: UInt64, roster: PartnerPushRoster?,
             localizedAlertsV1: Bool = false)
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
        }
    }

    private struct RegistrationBook: Codable {
        var diaries: [String: PartnerPushDiary] = [:]
        var confirmed: [String: PartnerPushDiary]?
        var lastRevision: UInt64 = 0
        /// Roster revocations that did not reach the relay yet; they survive
        /// restarts and are retried on every synchronization.
        var pendingRevocations: [String: PendingRevocation]?
    }

    private struct PendingRevocation: Codable {
        let diary: PartnerPushDiary
        let roster: PartnerPushRoster
    }

    private struct RegistrationAttempt {
        let diary: PartnerPushDiary
        let roster: PartnerPushRoster?
        let preferences: Preferences
        let revision: UInt64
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
    private var registrationAttempts: [String: RegistrationAttempt] = [:]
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
        await PartnerPushIdentity.retryPendingRevocation(using: transport.container)
        if let existing = try PartnerPushIdentity.load() {
            if existing.account == account {
                if existing.endpoint == nil || existing.environment == nil {
                    // The identity predates endpoint storage; adopt the current
                    // destination without guessing the old one.
                    let updated = existing.with(configuration: transport.configuration)
                    try updated.save()
                    refreshAcknowledgementBinding()
                    return updated
                }
                if existing.endpoint != transport.configuration.endpoint ||
                    existing.environment != transport.configuration.environment
                {
                    let revoked = try await existing.revoke(
                        using: transport.container, allowingGoneEndpoint: true
                    )
                    registered.removeAll()
                    registrationAttempts.removeAll()
                    var updated = existing.with(configuration: transport.configuration)
                    if !revoked {
                        updated.pendingRevokeEndpoint = existing.endpoint
                        updated.pendingRevokeEnvironment = existing.environment
                    }
                    try updated.save()
                    refreshAcknowledgementBinding()
                    return updated
                }
                return existing
            }
            if existing.endpoint != nil, existing.environment != nil {
                try await existing.revoke(using: transport.container)
            } else {
                try await transport.send("/v1/devices/unregister", identity: existing, body: [:])
            }
            try saveRegistrationBook(.init())
            try PartnerPushIdentity.remove()
            registered.removeAll()
            registrationAttempts.removeAll()
            activities = activities.filter { $0.value.account == account }
        }
        guard let account, hasMemberships else { return nil }
        let identity = try PartnerPushIdentity.create(account: account, configuration: transport.configuration)
        refreshAcknowledgementBinding()
        return identity
    }

    private func refreshAcknowledgementBinding() {
        Task { @MainActor in PartnerPushAcknowledgements.submit() }
    }

    /// Used only by the disabled-relay cleanup path, which has no worker.
    nonisolated static func clearRegistrationBook() {
        guard let registrationFile else { return }
        try? FileManager.default.removeItem(at: registrationFile)
    }

    nonisolated static func lastKnownMemberships() -> [UUID: PartnerPushMembership] {
        guard let identity = try? PartnerPushIdentity.load(), let book = try? registrationBook() else { return [:] }
        return book.diaries.values.reduce(into: [:]) { result, diary in
            if let id = UUID(uuidString: diary.id) {
                result[id] = PartnerPushMembership(diary: diary, account: identity.account, roster: nil)
            }
        }
    }

    private static func registrationBook() throws -> RegistrationBook {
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
        guard let registrationFile = Self.registrationFile else { throw PartnerPushError.unavailable }
        try JSONEncoder().encode(book).write(to: registrationFile,
                                             options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func revoke(diaryID: String, identity: PartnerPushIdentity) async throws {
        try await transport.send("/v1/devices/unregister", identity: identity, body: ["diaryID": diaryID])
        var book = try Self.registrationBook()
        book.diaries.removeValue(forKey: diaryID)
        book.confirmed?.removeValue(forKey: diaryID)
        try saveRegistrationBook(book)
        registered.removeValue(forKey: diaryID)
        registrationAttempts.removeValue(forKey: diaryID)
    }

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

    private func registrationPayload(diary: PartnerPushDiary, roster: PartnerPushRoster?, preferences: Preferences,
                                     book: inout RegistrationBook) throws -> RegistrationPayload
    {
        if let pending = registrationAttempts[diary.id],
           pending.diary == diary, pending.roster == roster, pending.preferences == preferences
        {
            return RegistrationPayload(preferences: preferences, revision: pending.revision, roster: roster,
                                       localizedAlertsV1: true)
        }
        book.diaries[diary.id] = diary
        let revision = try allocateRevision(in: &book)
        registrationAttempts[diary.id] = RegistrationAttempt(diary: diary, roster: roster,
                                                             preferences: preferences, revision: revision)
        return RegistrationPayload(preferences: preferences, revision: revision, roster: roster,
                                   localizedAlertsV1: true)
    }

    private func allocateRevision(in book: inout RegistrationBook) throws -> UInt64 {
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
        // Record the attempt before giving the server a chance to accept it.
        var book = try Self.registrationBook()
        let payload = try registrationPayload(diary: diary, roster: roster, preferences: preferences, book: &book)
        do {
            try await transport.send("/v1/devices", identity: pass.identity, diary: diary,
                                     apiToken: pass.apiToken, payload: payload)
            book.confirmed = (book.confirmed ?? [:]).merging([diary.id: diary]) { _, current in current }
            try saveRegistrationBook(book)
            registrationAttempts.removeValue(forKey: diary.id)
            registered[diary.id] = Registration(diary: diary, roster: roster, preferences: preferences, date: Date(),
                                                accessRevision: pass.accessRevision)
            return true
        } catch PartnerPushError.rejected(403) {
            // The family may simply be at the ten-device cap. Keep the local
            // registration; a diary that actually lost access disappears from
            // the visible set and is revoked there.
            throw PartnerPushError.unavailable
        } catch PartnerPushError.rejected(401) {
            // A previous unregister may have succeeded before this process could
            // delete the local identity. Revoke it idempotently before rotating.
            try await transport.send("/v1/devices/unregister", identity: pass.identity, body: [:])
            try saveRegistrationBook(.init())
            try PartnerPushIdentity.remove()
            registered.removeAll()
            registrationAttempts.removeAll()
            throw PartnerPushError.unavailable
        }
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
