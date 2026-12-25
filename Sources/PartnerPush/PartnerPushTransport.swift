import CloudKit
import Foundation
import OSLog
import Security

struct PartnerPushDiary: Codable, Equatable, Sendable {
    let id: String
    let shareRecordName: String
    let zoneName: String
    let ownerRecordName: String
    let isOwner: Bool
}

struct PartnerPushRosterParticipant: Codable, Equatable, Sendable {
    let recordName: String
    let permission: String // owner/readWrite/readOnly
}

/// The owner-built participant list. The relay authenticates the owner through
/// CloudKit's public identity before storing it, so the roster itself carries
/// no secret and replaces the private-database share lookup that accounts
/// with Advanced Data Protection cannot serve. A revoked roster is the
/// owner-only tombstone published when sharing stops or the diary is deleted.
struct PartnerPushRoster: Codable, Equatable, Sendable {
    let version: Int
    let diaryID: String
    let ownerRecordName: String
    let issuedAt: Int64
    let participants: [PartnerPushRosterParticipant]
    let revoked: Bool?
}

struct PartnerPushMembership: Equatable, Sendable {
    let diary: PartnerPushDiary
    let account: String
    let roster: PartnerPushRoster?
}

/// Builds the owner's registration roster and keeps it stable between
/// publication calls, so unchanged shares do not re-register. The share's
/// modification date fences publications: a stale local snapshot cannot
/// resurrect guests a tombstone just removed.
enum PartnerPushRosterBuilder {
    private struct Cache: Codable {
        let content: String
        let roster: PartnerPushRoster
        let sourceModifiedAt: Int64?
        let revoked: Bool
    }

    static func build(diary: PartnerPushDiary, ownerRecordName: String,
                      participants: [(recordName: String, permission: String)],
                      sourceModifiedAt: Int64?) -> PartnerPushRoster?
    {
        guard isUsableName(ownerRecordName) else { return nil }
        var entries: [String: String] = [:]
        for participant in participants {
            guard isUsableName(participant.recordName), validPermission(participant.permission) else { continue }
            entries[participant.recordName] = participant.permission
        }
        entries[ownerRecordName] = "owner"
        let members = entries.sorted { $0.key < $1.key }
            .map { PartnerPushRosterParticipant(recordName: $0.key, permission: $0.value) }
        return resolve(diary: diary, ownerRecordName: ownerRecordName, members: members,
                       sourceModifiedAt: sourceModifiedAt, tombstone: false)
    }

    /// The revoked owner-only roster published when sharing stops or the
    /// diary is deleted: the relay keeps the family but rejects every guest.
    static func ownerOnly(diary: PartnerPushDiary, sourceModifiedAt: Int64? = nil) -> PartnerPushRoster? {
        guard isUsableName(diary.ownerRecordName) else { return nil }
        let members = [PartnerPushRosterParticipant(recordName: diary.ownerRecordName, permission: "owner")]
        return resolve(diary: diary, ownerRecordName: diary.ownerRecordName, members: members,
                       sourceModifiedAt: sourceModifiedAt, tombstone: true)
    }

    /// Prepare an exact tombstone for a durable journal without changing the
    /// cache before the CloudKit deletion is confirmed.
    static func proposedOwnerOnly(diary: PartnerPushDiary, sourceModifiedAt: Int64? = nil) -> PartnerPushRoster? {
        guard isUsableName(diary.ownerRecordName) else { return nil }
        let members = [PartnerPushRosterParticipant(recordName: diary.ownerRecordName, permission: "owner")]
        return resolve(diary: diary, ownerRecordName: diary.ownerRecordName, members: members,
                       sourceModifiedAt: sourceModifiedAt, tombstone: true, persist: false)
    }

    private static func resolve(diary: PartnerPushDiary, ownerRecordName: String,
                                members: [PartnerPushRosterParticipant], sourceModifiedAt: Int64?,
                                tombstone: Bool, persist: Bool = true) -> PartnerPushRoster?
    {
        let source = sourceModifiedAt ?? nowMilliseconds()
        let key = cacheKey(for: diary)
        let cached: Cache? = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(Cache.self, from: $0) }
        let content = rosterContent(diary: diary, participants: members)

        if tombstone {
            let cachedFence = cached.map(sourceFence) ?? 0
            // The tombstone fences at least at the cached source, so a share
            // snapshot newer than the cached full roster cannot be undercut.
            let fence = max(source, cachedFence)
            // Repeat revocations reuse the cached tombstone.
            if persist, let cached, cached.revoked, cached.content == content, source <= fence {
                return cached.roster
            }
            let roster = PartnerPushRoster(version: 1, diaryID: diary.id, ownerRecordName: ownerRecordName,
                                           issuedAt: max(fence, (cached?.roster.issuedAt ?? 0) + 1),
                                           participants: members, revoked: true)
            if persist {
                saveCache(key: key, content: content, roster: roster, sourceModifiedAt: fence, revoked: true)
            }
            return roster
        }

        if let cached {
            let fence = sourceFence(cached)
            if source < fence {
                // A stale local share snapshot must not publish participants
                // that newer state has already replaced or removed.
                return nil
            }
            if cached.revoked, source <= fence {
                // A full roster cannot clear a tombstone without a share
                // snapshot that is strictly newer than the revoked one.
                return nil
            }
            if !cached.revoked, cached.content == content {
                return cached.roster
            }
        }
        // A changed roster stays strictly above the cached sequence: the
        // server fences out a different participant set at an equal
        // timestamp, so a conflicting upload cannot replace the stored one.
        let bump = cached != nil ? 1 : 0
        let roster = PartnerPushRoster(version: 1, diaryID: diary.id, ownerRecordName: ownerRecordName,
                                       issuedAt: max(source, (cached?.roster.issuedAt ?? 0) + Int64(bump)),
                                       participants: members, revoked: nil)
        saveCache(key: key, content: content, roster: roster, sourceModifiedAt: source, revoked: false)
        return roster
    }

    private static func sourceFence(_ cached: Cache) -> Int64 {
        cached.sourceModifiedAt ?? cached.roster.issuedAt
    }

    /// A diary UUID alone does not identify a CloudKit family. Encode the
    /// entire tuple without delimiter ambiguity and keep environments apart.
    static func cacheKey(for diary: PartnerPushDiary) -> String {
        let fields = [AppConfiguration.cloudKitEnvironment, diary.id, diary.ownerRecordName,
                      diary.zoneName, diary.shareRecordName, String(diary.isOwner)]
        let bytes = Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8)
        return "partnerPush.roster.v2." + bytes.base64EncodedString()
    }

    private static func saveCache(key: String, content: String, roster: PartnerPushRoster,
                                  sourceModifiedAt: Int64, revoked: Bool)
    {
        if let data = try? JSONEncoder().encode(
            Cache(content: content, roster: roster, sourceModifiedAt: sourceModifiedAt, revoked: revoked)
        ) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func nowMilliseconds() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private static func isUsableName(_ name: String) -> Bool {
        !name.isEmpty && name != CKCurrentUserDefaultName
    }

    private static func validPermission(_ permission: String) -> Bool {
        permission == "owner" || permission == "readWrite" || permission == "readOnly"
    }

    private static func rosterContent(diary: PartnerPushDiary,
                                      participants: [PartnerPushRosterParticipant]) -> String
    {
        let fields = [diary.id, diary.shareRecordName, diary.zoneName, diary.ownerRecordName, String(diary.isOwner)]
        return (fields + participants.map { "\($0.recordName):\($0.permission)" }).joined(separator: "\n")
    }
}

struct PartnerPushMutation: Codable, Sendable {
    enum Transition: String, Codable, Sendable { case created, updated, ended }

    let eventID: String
    let mutationID: String
    let transition: Transition
    let kind: EventKind
    let occurredAt: Int64
    let start: Int64
    let end: Int64?
    let side: BreastSide?
    let bottleType: BottleType?
    let volumeML: Int?
    let diaperType: DiaperType?
    let actorRole: ParentRole?
    let deleted: Bool?
    /// `true` only for a feed excluded from reminders; nil for other feeds and events.
    let excludedFromReminders: Bool?
    /// Accumulated breast-feeding seconds per side; nil outside `breast`.
    let leftSeconds: Double?
    let rightSeconds: Double?
    /// Milliseconds since 1970; nil for a finished breast event.
    let sideStartedAt: Int64?

    init?(event: CareEvent, previous: CareEvent?, date: Date = Date(), deleting: Bool = false,
          actorRole: ParentRole? = nil)
    {
        let timer = event.kind == .sleep || event.kind == .breast
        let transition: Transition
        if deleting {
            guard timer, event.end == nil else { return nil }
            transition = .ended
        } else if let previous {
            guard timer, previous.kind == event.kind,
                  previous.babyID == event.babyID, previous.end == nil else { return nil }
            if event.end != nil {
                transition = .ended
            } else {
                guard previous.start != event.start || (event.kind == .breast && previous.side != event.side)
                else { return nil }
                transition = .updated
            }
        } else {
            transition = timer && event.end != nil ? .ended : .created
        }
        eventID = event.id.uuidString.lowercased()
        mutationID = UUID().uuidString.lowercased()
        self.transition = transition
        kind = event.kind
        occurredAt = Self.milliseconds(date)
        start = Self.milliseconds(event.start)
        end = deleting ? Self.milliseconds(max(date, event.start)) : (timer ? event.end.map(Self.milliseconds) : nil)
        side = event.kind == .breast ? event.side : nil
        bottleType = event.kind == .bottle ? event.bottleType : nil
        volumeML = event.kind == .bottle ? event.volumeML : nil
        diaperType = event.kind == .diaper ? event.diaperType : nil
        self.actorRole = actorRole
        deleted = deleting ? true : nil
        excludedFromReminders = event.excludedFromReminders ? true : nil
        leftSeconds = event.kind == .breast ? event.leftSeconds : nil
        rightSeconds = event.kind == .breast ? event.rightSeconds : nil
        sideStartedAt = event.kind == .breast ? event.sideStartedAt.map(Self.milliseconds) : nil
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1000)
    }
}

struct PartnerPushConfiguration: Sendable {
    let endpoint: URL
    let environment: String

    static let current: Self? = {
        #if targetEnvironment(simulator)
            return nil
        #else
            let bundle = Bundle.main
            let arguments = ProcessInfo.processInfo.arguments
            guard !arguments.contains("--ui-testing"), !arguments.contains("--initialize-cloudkit-schema"),
                  let raw = bundle.object(forInfoDictionaryKey: "MalyshPartnerRelayURL") as? String,
                  let endpoint = URL(string: raw), endpoint.scheme == "https", endpoint.host != nil,
                  let environment = bundle.object(forInfoDictionaryKey: "MalyshPartnerRelayEnvironment") as? String
            else { return nil }
            switch (environment, bundle.bundleIdentifier) {
            case ("production", "dev.dimensi.malysh"), ("sandbox", "dev.dimensi.malysh.dev"):
                return Self(endpoint: endpoint, environment: environment)
            default:
                return nil
            }
        #endif
    }()

    func url(for route: String) -> URL {
        // Direct Yandex Cloud Function calls carry the path as a query item.
        endpoint.appending(queryItems: [URLQueryItem(name: "route", value: route)])
    }
}

struct PartnerPushOutbox: Sendable {
    struct Entry: Codable, Sendable {
        let diaryID: UUID
        let diary: PartnerPushDiary?
        let account: String
        let mutation: PartnerPushMutation
        let transactionAuthor: String?
    }

    private static let log = Logger(subsystem: "dev.dimensi.malysh", category: "PartnerPush")
    static let shared = Self(directory: FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: AppConfiguration.appGroup)?
        .appendingPathComponent("PartnerPushOutbox", isDirectory: true))
    let directory: URL?

    static func transactionAuthor(_ author: String?, mutationID: String) -> String {
        "\(author ?? "Malysh").partnerPush.\(mutationID)"
    }

    func prepare(_ entry: Entry) -> URL? {
        guard let directory else { return nil }
        let url = directory.appendingPathComponent(entry.mutation.mutationID).appendingPathExtension("prepared")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: url,
                                                  options: [
                                                      .atomic,
                                                      .completeFileProtectionUntilFirstUserAuthentication,
                                                  ])
            return url
        } catch {
            Self.log.error("Partner push outbox write failed")
            return nil
        }
    }

    func promote(_ prepared: URL) {
        try? FileManager.default.moveItem(at: prepared, to: prepared.deletingPathExtension())
    }

    func pendingCommits() -> [(URL, Entry)] {
        files(prepared: true)
    }

    func entries() -> [(URL, Entry)] {
        files(prepared: false)
    }

    private func files(prepared: Bool) -> [(URL, Entry)] {
        guard let directory, let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return [] }
        let now = Date().timeIntervalSince1970 * 1000
        return urls.filter { ($0.pathExtension == "prepared") == prepared }.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            guard let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  now - Double(entry.mutation.occurredAt) < 86_400_000
            else {
                remove(url)
                return nil
            }
            return (url, entry)
        }.sorted { $0.1.mutation.occurredAt < $1.1.mutation.occurredAt }
    }

    func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

struct PartnerPushIdentity: Codable, Sendable {
    let account: String
    let id: String
    let secret: String
    /// Stored so a later local-only build can revoke the server registration
    /// even though its configuration no longer contains a relay URL.
    var endpoint: URL?
    var environment: String?
    /// A migration may reach a healthy replacement while the old relay denies
    /// or has already dropped the unregister request. Retry it in the background.
    var pendingRevokeEndpoint: URL?
    var pendingRevokeEnvironment: String?
    /// Immutable proposal for one server-confirmed, time-bounded epoch.
    var epochID: String?
    var epochIssuedAt: Int64?
    /// False only for a newly generated identity before any epoch was
    /// acknowledged; nil from an older encoding is deliberately unknown.
    var epochConfirmed: Bool?

    private static let key: [String: String] = [
        kSecClass as String: kSecClassGenericPassword as String,
        kSecAttrService as String: "dev.dimensi.malysh.partner-push",
        kSecAttrAccount as String: "installation",
    ]

    static func load() throws -> Self? {
        var query: [String: Any] = key
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = item as? Data else { throw PartnerPushError.unavailable }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func create(account: String, configuration: PartnerPushConfiguration) throws -> Self {
        let identity = try fresh(account: account, configuration: configuration)
        var query: [String: Any] = key
        query[kSecValueData as String] = try JSONEncoder().encode(identity)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw PartnerPushError.unavailable }
        return identity
    }

    /// A one-request credential for owner-authenticated final roster deletion.
    /// It is never saved to Keychain or registered as a device.
    static func ephemeral(account: String, configuration: PartnerPushConfiguration) throws -> Self {
        try fresh(account: account, configuration: configuration)
    }

    /// Replace the Keychain item only after the old epoch is durably closed.
    static func rotateClosedEpoch(_ old: Self, configuration: PartnerPushConfiguration) throws -> Self {
        guard let current = try load(), current.id == old.id, current.account == old.account,
              current.secret == old.secret, current.epochID == old.epochID,
              current.epochIssuedAt == old.epochIssuedAt, current.epochConfirmed == old.epochConfirmed,
              current.endpoint == old.endpoint,
              current.environment == old.environment else { throw PartnerPushError.unavailable }
        let replacement = try fresh(account: old.account, configuration: configuration)
        let status = try SecItemUpdate(key as CFDictionary, [
            kSecValueData as String: JSONEncoder().encode(replacement),
        ] as CFDictionary)
        guard status == errSecSuccess else { throw PartnerPushError.unavailable }
        return replacement
    }

    static func confirmEpoch(_ expected: Self) throws {
        guard var current = try load(), current.id == expected.id, current.account == expected.account,
              current.secret == expected.secret, current.epochID == expected.epochID,
              current.epochIssuedAt == expected.epochIssuedAt, current.epochConfirmed != nil
        else { throw PartnerPushError.unavailable }
        guard current.epochConfirmed == false else { return }
        current.epochConfirmed = true
        let status = try SecItemUpdate(key as CFDictionary, [
            kSecValueData as String: JSONEncoder().encode(current),
        ] as CFDictionary)
        guard status == errSecSuccess else { throw PartnerPushError.unavailable }
    }

    static func rotateUnconfirmedEpoch(_ old: Self, configuration: PartnerPushConfiguration) throws -> Self {
        guard let current = try load(), current.id == old.id, current.secret == old.secret,
              current.epochID == old.epochID, current.epochIssuedAt == old.epochIssuedAt,
              current.epochConfirmed == false else { throw PartnerPushError.unavailable }
        return try rotateClosedEpoch(current, configuration: configuration)
    }

    static func removeUnconfirmedEpoch(_ old: Self) throws {
        guard let current = try load(), current.id == old.id, current.secret == old.secret,
              current.epochID == old.epochID, current.epochIssuedAt == old.epochIssuedAt,
              current.epochConfirmed == false else { throw PartnerPushError.unavailable }
        try remove()
    }

    static func removeClosedEpoch(_ old: Self) throws {
        guard let current = try load(), current.id == old.id, current.account == old.account,
              current.secret == old.secret, current.epochID == old.epochID,
              current.epochIssuedAt == old.epochIssuedAt else { throw PartnerPushError.unavailable }
        try remove()
    }

    private static func fresh(account: String, configuration: PartnerPushConfiguration) throws -> Self {
        var random = Data(count: 32)
        let result = random.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
        }
        guard result == errSecSuccess else { throw PartnerPushError.unavailable }
        return Self(account: account, id: UUID().uuidString.lowercased(),
                    secret: random.base64EncodedString()
                        .replacingOccurrences(of: "+", with: "-")
                        .replacingOccurrences(of: "/", with: "_")
                        .replacingOccurrences(of: "=", with: ""),
                    endpoint: configuration.endpoint, environment: configuration.environment,
                    epochID: UUID().uuidString.lowercased(),
                    epochIssuedAt: Int64(Date().timeIntervalSince1970 * 1000), epochConfirmed: false)
    }

    static func remove() throws {
        let status = SecItemDelete(key as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PartnerPushError.unavailable }
    }

    /// A build without a relay URL has no worker to unsubscribe. Use the
    /// endpoint remembered at registration so the server stops sending pushes
    /// to this installation instead of keeping it for the 30-day device TTL.
    static func revokeIfRelayDisabled() async {
        #if targetEnvironment(simulator)
            return
        #else
            let bundle = Bundle.main
            guard PartnerPushConfiguration.current == nil,
                  bundle.bundleIdentifier == "dev.dimensi.malysh",
                  bundle.object(forInfoDictionaryKey: "MalyshPartnerRelayEnvironment") as? String == "production",
                  let identity = try? load(), identity.endpoint != nil, identity.environment != nil
            else { return }
            do {
                try await PartnerPushWorker.retireDisabled(identity: identity)
            } catch {
                // Keep identity and registration journal for a safe retry.
            }
        #endif
    }
}

enum PartnerPushError: Error {
    case unavailable
    case rejected(Int)
}

private final class PartnerPushRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct PartnerPushTransport {
    let configuration: PartnerPushConfiguration
    let container: CKContainer
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration, delegate: PartnerPushRedirectPolicy(), delegateQueue: nil)
    }()

    static let appVersion = safeVersion(Bundle.main
        .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)

    static func safeVersion(_ value: String?) -> String? {
        guard let value else { return nil }
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1 ... 3).contains(components.count),
              components
                  .allSatisfy({ (1 ... 10).contains($0.utf8.count) && $0.utf8.allSatisfy { (48 ... 57).contains($0) } })
        else { return nil }
        return value
    }

    func apiToken() async throws -> String {
        let (data, response) = try await Self.session.data(from: configuration.url(for: "/v1/config"))
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let token = try JSONDecoder().decode([String: String].self, from: data)[configuration.environment],
              !token.isEmpty else { throw PartnerPushError.unavailable }
        return token
    }

    func verifyDeletionProtocol() async throws {
        let (data, response) = try await Self.session.data(from: configuration.url(for: "/v2/config"))
        guard Self.supportsDeletionProtocol(
            data: data, status: (response as? HTTPURLResponse)?.statusCode, environment: configuration.environment
        )
        else { throw PartnerPushError.unavailable }
    }

    static func supportsDeletionProtocol(data: Data, status: Int?, environment: String) -> Bool {
        guard status == 200, let config = try? JSONDecoder().decode([String: String].self, from: data)
        else { return false }
        return config["deletionProtocol"] == "2" && config["finalOwnerRevoke"] == "1" &&
            config["expiredExactRegistration"] == "1" &&
            config[environment] == "available"
    }

    func authenticate(apiToken: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let operation = CKFetchWebAuthTokenOperation(apiToken: apiToken)
            operation.configuration.timeoutIntervalForRequest = 8
            operation.configuration.timeoutIntervalForResource = 15
            operation.fetchWebAuthTokenResultBlock = { continuation.resume(with: $0) }
            container.privateCloudDatabase.add(operation)
        }
    }

    func send(_ route: String, identity: PartnerPushIdentity, body requestBody: [String: Any]) async throws {
        let request = try postRequest(route, identity: identity, body: requestBody)
        let (_, response) = try await Self.session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw PartnerPushError.unavailable }
        guard status == 204 else { throw PartnerPushError.rejected(status) }
    }

    func send(_ route: String, identity: PartnerPushIdentity, payload: some Encodable & Sendable) async throws {
        let encoded = try JSONEncoder().encode(payload)
        guard let body = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        else { throw PartnerPushError.unavailable }
        try await send(route, identity: identity, body: body)
    }

    func postRequest(_ route: String, identity: PartnerPushIdentity,
                     body requestBody: [String: Any]) throws -> URLRequest
    {
        var body = requestBody
        body["environment"] = configuration.environment
        body["installationID"] = identity.id
        var request = URLRequest(url: configuration.url(for: route))
        request.httpMethod = "POST"
        request.setValue("Bearer \(identity.secret)", forHTTPHeaderField: "X-Malysh-Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.appVersion, forHTTPHeaderField: "X-Malysh-App-Version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func send(
        _ route: String, identity: PartnerPushIdentity, diary: PartnerPushDiary, apiToken: String,
        payload: some Encodable, validate: @escaping @Sendable () async throws -> Void = {}
    ) async throws {
        let encoder = JSONEncoder()
        let payload = try JSONSerialization.jsonObject(with: encoder.encode(payload))
        guard var body = payload as? [String: Any] else { throw PartnerPushError.unavailable }
        body["diary"] = try JSONSerialization.jsonObject(with: encoder.encode(diary))
        try await Self.sendAfterAuthentication {
            let token = try await authenticate(apiToken: apiToken)
            guard try await container.userRecordID().recordName == identity.account
            else { throw PartnerPushError.unavailable }
            return token
        } validate: {
            try await validate()
        } send: { token in
            body["webAuthToken"] = token
            try await send(route, identity: identity, body: body)
        }
    }

    nonisolated(nonsending) static func sendAfterAuthentication(
        authenticate: () async throws -> String, validate: @Sendable () async throws -> Void,
        send: (String) async throws -> Void
    ) async throws {
        let token = try await authenticate()
        try await validate()
        try await send(token)
    }
}
