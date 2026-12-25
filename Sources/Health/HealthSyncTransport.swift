import CloudKit
import Foundation

enum HealthSyncConfiguration {
    static func resolve(
        bundleID: String?, container: String?, appGroup: String?, environment: String?, endpoint: String?,
        relayEndpoint: String? = nil
    ) -> PartnerPushConfiguration? {
        guard let environment, let endpoint else { return nil }

        let sandboxID = "d4e4pesmaf6ma8kh1oct"
        let relayID = "d4e0u3j5f753tl0i484t"
        switch (bundleID, container, appGroup, environment) {
        case ("dev.dimensi.malysh.dev", "iCloud.dev.dimensi.malysh.dev", "group.dev.dimensi.malysh.dev", "sandbox"):
            guard endpoint == "https://functions.yandexcloud.net/\(sandboxID)" else { return nil }
        case ("dev.dimensi.malysh", "iCloud.dev.dimensi.malysh", "group.dev.dimensi.malysh", "production"):
            let configuredRelayID = relayEndpoint.flatMap { URLComponents(string: $0)?.path }
                .flatMap { $0.split(separator: "/", omittingEmptySubsequences: false).dropFirst().first }
            guard let match = endpoint.wholeMatch(of: #/https://functions\.yandexcloud\.net/([a-z0-9]{20})\?tag=live/#),
                  match.1 != sandboxID, match.1 != relayID, match.1 != configuredRelayID
            else { return nil }
        default:
            return nil
        }
        guard let url = URL(string: endpoint) else { return nil }

        return PartnerPushConfiguration(endpoint: url, environment: environment)
    }
}

struct HealthSyncContext: Sendable {
    let membership: PartnerPushMembership
    let configuration: PartnerPushConfiguration
    let container: CKContainer

    var channel: String {
        HealthSyncCrypto.channel(for: self)
    }
}

struct HealthSyncReply: Sendable {
    let version: Int64
    let records: [HealthRecord]?
    let missing: Bool
    let replayed: [HealthRecord]?
    let resetVersion: Int64?
    let resetRecords: [HealthRecord]
    let deletionRevision: UInt64?

    init(
        version: Int64, records: [HealthRecord]?, missing: Bool, replayed: [HealthRecord]? = nil,
        resetVersion: Int64? = nil, resetRecords: [HealthRecord] = [], deletionRevision: UInt64? = nil
    ) {
        self.version = version
        self.records = records
        self.missing = missing
        self.replayed = replayed
        self.resetVersion = resetVersion
        self.resetRecords = resetRecords
        self.deletionRevision = deletionRevision
    }
}

enum HealthDiaryDeletionMode: String, Codable, Sendable {
    case present, absent, accessOnly
}

enum HealthDiaryDeletionStatus: String, Decodable, Sendable {
    case notApplied, pending, cancelled, committed, abandoned, unknown
}

struct HealthDeletionRemoteStatus: Equatable, Sendable {
    let status: HealthDiaryDeletionStatus
    let revision: UInt64
}

enum HealthSyncError: Error, Equatable {
    case denied, stale, unavailable, damaged, tooLarge
    case shareDenied, shareUnavailable, membership, permission, code, storage
    case shareCheckDenied(HealthShareCheck)
    case rosterExpired, identityDenied, identityUnavailable, revoked, shareMissing
    case configuration, webAuthentication, network
}

enum HealthShareCheck: String, CaseIterable, Sendable {
    case cloudAccess = "cloud_access"
    case cloudMissing = "cloud_missing"
    case cloudRequest = "cloud_request"
    case cloudHTTP = "cloud_http"
    case cloudRecord = "cloud_record"
    case shareShape = "share_shape"
    case shareOwner = "share_owner"
    case shareActor = "share_actor"
    case shareZone = "share_zone"
    case shareRoster = "share_roster"
}

struct HealthSyncTransport: Sendable {
    let context: HealthSyncContext
    private let session: URLSession
    private let webAuthToken: @Sendable () async throws -> String
    private let freshMembership: @Sendable () async throws -> HealthSyncMembership
    private let verifyAccount: @Sendable () async throws -> Void
    private static let apiTokens = HealthSyncAPITokens()

    private static let productionSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        return URLSession(configuration: configuration, delegate: HealthSyncRedirectPolicy(), delegateQueue: nil)
    }()

    init(context: HealthSyncContext) {
        self.context = context
        session = Self.productionSession
        freshMembership = { try await HealthSyncMembership.fetch(context) }
        verifyAccount = { _ = try await HealthSyncMembership.verifyAccount(context) }
        webAuthToken = {
            let transport = PartnerPushTransport(configuration: context.configuration, container: context.container)
            let apiToken: String
            do {
                apiToken = try await Self.apiTokens.token(for: context.configuration) {
                    try await transport.apiToken()
                }
            } catch is PartnerPushError, is DecodingError {
                try Task.checkCancellation()
                throw HealthSyncError.configuration
            }
            try Task.checkCancellation()
            do {
                return try await transport.authenticate(apiToken: apiToken)
            } catch let error as CKError where error.code == .notAuthenticated || error.code == .permissionFailure {
                await Self.apiTokens.remove(for: context.configuration)
                throw error
            }
        }
    }

    #if DEBUG
        init(
            context: HealthSyncContext,
            session: URLSession,
            freshMembership: @escaping @Sendable () async throws -> HealthSyncMembership,
            verifyAccount: @escaping @Sendable () async throws -> Void = { throw HealthSyncError.identityDenied },
            webAuthToken: @escaping @Sendable () async throws -> String
        ) {
            self.context = context
            self.session = session
            self.freshMembership = freshMembership
            self.verifyAccount = verifyAccount
            self.webAuthToken = webAuthToken
        }
    #endif

    func updateAccess(key: Data, revoke: Bool) async throws {
        guard context.membership.diary.isOwner
        else { throw HealthSyncError.permission }
        let capability = try HealthSyncCrypto.capability(for: key)
        _ = try await post(revoke ? "revoke" : "roster", version: 0, capability: capability,
                           newCapability: nil, blob: nil, headOnly: true)
    }

    /// The relay applies this to one exact family and operation. A retry uses
    /// the same parameters; an older server is an error, never a fallback.
    func prepareDiaryDeletion(
        key: Data, operationID: UUID, mode: HealthDiaryDeletionMode, version: Int64, revision: UInt64
    ) async throws -> UInt64 {
        guard context.membership.diary.isOwner, mode != .accessOnly else { throw HealthSyncError.permission }
        let capability = try HealthSyncCrypto.capability(for: key)
        let (reply, missing) = try await post(
            "prepareDeletion", version: version, capability: capability, newCapability: nil, blob: nil,
            headOnly: true, operationID: operationID, deletionMode: mode, deletionRevision: revision
        )
        guard !missing, let result = reply.deletionRevision else { throw HealthSyncError.damaged }
        let (expected, overflow) = revision.addingReportingOverflow(1)
        guard !overflow, result == expected else { throw HealthSyncError.damaged }
        return result
    }

    /// `cancel` is valid only after the caller has freshly proved that the
    /// original CloudKit target still exists. `commit` follows confirmed removal.
    func resolveDiaryDeletion(
        key: Data, operationID: UUID, commit: Bool
    ) async throws -> UInt64 {
        guard context.membership.diary.isOwner else { throw HealthSyncError.permission }
        let capability = try HealthSyncCrypto.capability(for: key)
        let (reply, missing) = try await post(
            commit ? "commitDeletion" : "cancelDeletion", version: 0, capability: capability,
            newCapability: nil, blob: nil, headOnly: true, operationID: operationID
        )
        guard !missing, let revision = reply.deletionRevision else { throw HealthSyncError.damaged }
        return revision
    }

    /// This read is authenticated to the original owner and operation. Unlike
    /// prepare, it works after the share disappears and never creates a fence.
    func diaryDeletionStatus(
        key: Data, operationID: UUID, mode: HealthDiaryDeletionMode, version: Int64, revision: UInt64
    ) async throws -> HealthDeletionRemoteStatus {
        guard context.membership.diary.isOwner, mode != .accessOnly else { throw HealthSyncError.permission }
        let capability = try HealthSyncCrypto.capability(for: key)
        let (reply, missing) = try await post(
            "statusDeletion", version: version, capability: capability, newCapability: nil, blob: nil,
            headOnly: true, operationID: operationID, deletionMode: mode, deletionRevision: revision
        )
        return try Self.deletionStatus(reply, missing: missing)
    }

    /// A status read cannot exclude a prepare still in transit. Only an
    /// operation-scoped receipt proves that it will no longer be accepted.
    func abandonDiaryDeletion(
        key: Data?, operationID: UUID, mode: HealthDiaryDeletionMode, version: Int64, revision: UInt64
    ) async throws -> UInt64 {
        guard context.membership.diary.isOwner, (mode == .accessOnly) == (key == nil),
              mode != .accessOnly || version == 0 else { throw HealthSyncError.permission }
        let capability = try key.map { try HealthSyncCrypto.capability(for: $0) } ?? ""
        let (reply, missing) = try await post(
            "abandonDeletion", version: version, capability: capability, newCapability: nil, blob: nil,
            headOnly: true, operationID: operationID, deletionMode: mode, deletionRevision: revision, accountOnly: true
        )
        let result = try Self.deletionStatus(reply, missing: missing)
        guard result.status == .abandoned else { throw HealthSyncError.damaged }
        return result.revision
    }

    /// Access-only never supplies a capability and never deletes the copy.
    /// The caller must prove a missing key and obtain explicit consent first.
    func prepareAccessOnlyDeletion(operationID: UUID, revision: UInt64) async throws -> UInt64 {
        guard context.membership.diary.isOwner else { throw HealthSyncError.permission }
        let (reply, missing) = try await post(
            "prepareDeletion", version: 0, capability: "", newCapability: nil, blob: nil,
            headOnly: true, operationID: operationID, deletionMode: .accessOnly, deletionRevision: revision
        )
        let (expected, overflow) = revision.addingReportingOverflow(1)
        guard !missing, !overflow, reply.deletionRevision == expected else { throw HealthSyncError.damaged }
        return expected
    }

    func resolveAccessOnlyDeletion(
        operationID: UUID, commit: Bool
    ) async throws -> UInt64 {
        guard context.membership.diary.isOwner else { throw HealthSyncError.permission }
        let (reply, missing) = try await post(
            commit ? "commitDeletion" : "cancelDeletion", version: 0, capability: "",
            newCapability: nil, blob: nil, headOnly: true, operationID: operationID, deletionMode: .accessOnly
        )
        guard !missing, let revision = reply.deletionRevision else { throw HealthSyncError.damaged }
        return revision
    }

    /// A fenced deletion cannot be started against an older relay that would
    /// accept a stale owner roster after cancellation.
    func verifyDeletionProtocol() async throws {
        let (data, response) = try await session.data(from: context.configuration.url(for: "/v1/config"))
        guard Self.supportsDeletionProtocol(data: data, status: (response as? HTTPURLResponse)?.statusCode)
        else { throw HealthSyncError.configuration }
    }

    static func supportsDeletionProtocol(data: Data, status: Int?) -> Bool {
        guard status == 200, let config = try? JSONDecoder().decode([String: String].self, from: data)
        else { return false }
        return config["healthDeletionProtocol"] == "3"
    }

    func accessOnlyDeletionStatus(
        operationID: UUID, revision: UInt64
    ) async throws -> HealthDeletionRemoteStatus {
        guard context.membership.diary.isOwner else { throw HealthSyncError.permission }
        let (reply, missing) = try await post(
            "statusDeletion", version: 0, capability: "", newCapability: nil, blob: nil,
            headOnly: true, operationID: operationID, deletionMode: .accessOnly, deletionRevision: revision
        )
        return try Self.deletionStatus(reply, missing: missing)
    }

    private static func deletionStatus(_ reply: Response, missing: Bool) throws -> HealthDeletionRemoteStatus {
        guard !missing, let revision = reply.deletionRevision, let status = reply.deletionStatus
        else { throw HealthSyncError.damaged }
        return HealthDeletionRemoteStatus(status: status, revision: revision)
    }

    func exchange(
        action: String, version: Int64, key: Data, records: [HealthRecord]? = nil, newKey: Data? = nil,
        base: [HealthRecord] = [], replayVersion: Int64? = nil
    ) async throws -> HealthSyncReply {
        try Task.checkCancellation()
        let capability = try HealthSyncCrypto.capability(for: key)
        if action == "head" {
            let (reply, missing) = try await post("pull", version: 0, capability: capability,
                                                  newCapability: nil, blob: nil, headOnly: true)
            return HealthSyncReply(version: reply.version, records: nil, missing: missing)
        }
        if action == "inspect" {
            let (reply, missing) = try await post("inspect", version: 0, capability: capability,
                                                  newCapability: nil, blob: nil, headOnly: true)
            guard let revision = reply.deletionRevision else { throw HealthSyncError.damaged }
            return HealthSyncReply(version: reply.version, records: nil, missing: missing, deletionRevision: revision)
        }
        if action == "pull" {
            return try await pull(version: version, key: key, capability: capability, base: base,
                                  replayVersion: replayVersion)
        }

        let newCapability = try newKey.map(HealthSyncCrypto.capability)
        let blob: Data?
        if action == "push" || action == "compact" {
            let (nextVersion, overflow) = version.addingReportingOverflow(1)
            guard let records, !overflow else { throw HealthSyncError.damaged }
            let reset = version == 0 || newKey != nil || action == "compact"
            let patch = HealthSyncPatch(records: records, base: base, reset: reset)
            blob = try HealthSyncCrypto.seal(
                patch,
                key: newKey ?? key,
                context: context,
                version: nextVersion,
                reset: reset
            )
        } else {
            blob = nil
        }

        let (reply, missing) = try await post(
            action,
            version: version,
            capability: capability,
            newCapability: newCapability,
            blob: blob
        )
        if !missing {
            let (expected, overflow) = version.addingReportingOverflow(1)
            guard !overflow, reply.version == expected else { throw HealthSyncError.damaged }
        }
        return HealthSyncReply(version: reply.version, records: nil, missing: missing)
    }

    private func pull(version: Int64, key: Data, capability: String,
                      base: [HealthRecord], replayVersion: Int64?) async throws -> HealthSyncReply
    {
        var cursor = version
        var head = version
        var replayed: [HealthRecord]?
        var resetVersion: Int64?
        var resetRecords: [HealthRecord] = []
        var records = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        while true {
            let (page, missing) = try await post(
                "pull",
                version: cursor,
                capability: capability,
                newCapability: nil,
                blob: nil
            )
            guard page.version >= head else { throw HealthSyncError.damaged }
            head = page.version
            if missing {
                return HealthSyncReply(version: head, records: nil, missing: true)
            }
            guard let changes = page.changes, let more = page.more else { throw HealthSyncError.damaged }
            let previousCursor = cursor
            for change in changes {
                try Task.checkCancellation()
                guard change.version > cursor, change.version <= head, change.reset || change.version == cursor + 1
                else { throw HealthSyncError.damaged }
                try apply(change, key: key, to: &records)
                cursor = change.version
                resetVersion = change.reset ? cursor : resetVersion
                resetRecords = change.reset ? Array(records.values) : resetRecords
                if cursor == replayVersion {
                    replayed = HealthSyncMerge.ordered(Array(records.values))
                }
            }
            if !more {
                guard cursor == head else { throw HealthSyncError.damaged }
                let restored = cursor == version ? nil : records.values.sorted { $0.id < $1.id }
                return HealthSyncReply(version: head, records: restored, missing: false, replayed: replayed,
                                       resetVersion: resetVersion, resetRecords: resetRecords)
            }
            guard cursor > previousCursor, cursor < head else { throw HealthSyncError.damaged }
        }
    }

    private func post(
        _ action: String, version: Int64, capability: String, newCapability: String?, blob: Data?,
        headOnly: Bool = false, operationID: UUID? = nil, deletionMode: HealthDiaryDeletionMode? = nil,
        deletionRevision: UInt64? = nil,
        accountOnly: Bool = false
    ) async throws -> (Response, Bool) {
        try Task.checkCancellation()
        let canPublishRoster = context.membership.diary.isOwner && !accountOnly && deletionMode != .accessOnly &&
            !["inspect", "prepareDeletion", "revoke", "cancelDeletion", "commitDeletion", "statusDeletion"]
            .contains(action)
        var rosterRevision: UInt64?
        if canPublishRoster {
            // Obtain the relay fence first. Never attach a newer revision to a
            // roster captured before this request.
            let inspection = try? await post(
                "inspect", version: 0, capability: capability, newCapability: nil, blob: nil,
                headOnly: true, accountOnly: true
            )
            rosterRevision = inspection?.0.deletionRevision
            try Task.checkCancellation()
        }
        let access: HealthSyncMembership?
        if accountOnly || ["revoke", "cancelDeletion", "commitDeletion", "statusDeletion"].contains(action) {
            try await verifyAccount()
            access = nil
        } else {
            do {
                access = try await freshMembership()
            } catch {
                try Task.checkCancellation()
                guard context.membership.diary.isOwner, action == "pull" else { throw error }
                try await verifyAccount()
                access = nil
            }
        }
        try Task.checkCancellation()
        if let access, !access.canWrite, action != "pull" {
            throw HealthSyncError.permission
        }
        // Prepare also authenticates native membership, but does not publish
        // it. The deletion revision is already part of that command.
        let roster = context.membership.diary.isOwner && deletionMode != .accessOnly ? access?.roster : nil
        if action == "roster", roster == nil {
            throw HealthSyncError.shareDenied
        }
        // Keep Dev on its existing roster endpoint and use the roster protocol in Release.
        let route = context.configuration.environment == "production" ? "/v2/health" : "/v1/health"
        var request = URLRequest(url: context.configuration.url(for: route))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let data: Data
        let response: URLResponse
        do {
            let token = try await webAuthToken()
            try Task.checkCancellation()
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            request.httpBody = try encoder.encode(Request(
                environment: context.configuration.environment, account: context.membership.account,
                diary: context.membership.diary, webAuthToken: token, action: action, version: version,
                capability: capability, newCapability: newCapability, blob: blob, roster: roster,
                operationID: operationID?.uuidString.lowercased(), deletionMode: deletionMode?.rawValue,
                deletionRevision: deletionRevision,
                rosterRevision: rosterRevision
            ))
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            try Task.checkCancellation()
            if error.code == .cancelled {
                throw CancellationError()
            }
            throw HealthSyncError.network
        } catch is CKError {
            try Task.checkCancellation()
            throw HealthSyncError.webAuthentication
        }
        try Task.checkCancellation()

        let http = response as? HTTPURLResponse
        let status = http?.statusCode
        if status == 401 || status == 403 {
            await Self.apiTokens.remove(for: context.configuration)
            try Task.checkCancellation()
        }
        return try decodeReply(data, http: http, headOnly: headOnly)
    }

    private func decodeReply(_ data: Data, http: HTTPURLResponse?, headOnly: Bool) throws -> (Response, Bool) {
        let missing: Bool
        switch http?.statusCode {
        case 200: missing = false
        case 404: missing = true
        case 401, 403, 503: throw rejection(http)
        case 409: throw HealthSyncError.stale
        default: throw HealthSyncError.unavailable
        }

        let decoder = JSONDecoder()
        if headOnly {
            guard let head = try? decoder.decode(Head.self, from: data) else { throw HealthSyncError.damaged }
            return (Response(version: head.version, changes: nil, more: nil,
                             deletionRevision: head.deletionRevision, deletionStatus: head.deletionStatus), missing)
        }
        guard let reply = try? decoder.decode(Response.self, from: data) else { throw HealthSyncError.damaged }

        return (reply, missing)
    }

    private func rejection(_ http: HTTPURLResponse?) -> HealthSyncError {
        if let error = rosterRejection(http) {
            return error
        }
        switch (http?.statusCode, http?.value(forHTTPHeaderField: "X-Health-Error")) {
        case (403, "share_denied"): return .shareDenied
        case (503, "share_unavailable"): return .shareUnavailable
        case (403, "membership"): return .membership
        case (403, "permission"): return .permission
        case (403, "code"): return .code
        case (503, "storage"): return .storage
        case (401, _), (403, _): return .denied
        default: return .unavailable
        }
    }

    private func rosterRejection(_ http: HTTPURLResponse?) -> HealthSyncError? {
        switch (http?.statusCode, http?.value(forHTTPHeaderField: "X-Health-Error")) {
        case (403, "roster_expired"): return .rosterExpired
        case (403, "identity_denied"): return .identityDenied
        case (503, "identity_unavailable"): return .identityUnavailable
        case (403, "revoked"): return .revoked
        case (403, "share_denied"):
            let value = http?.value(forHTTPHeaderField: "X-Health-Check")
            let check = value.flatMap(HealthShareCheck.init(rawValue:))
            return check.map(HealthSyncError.shareCheckDenied)
        default: return nil
        }
    }

    private func apply(_ change: Change, key: Data, to records: inout [UUID: HealthRecord]) throws {
        let maxBase64Bytes = ((HealthSyncCrypto.maxBlobBytes + 2) / 3) * 4
        guard change.blob.utf8.count <= maxBase64Bytes else { throw HealthSyncError.tooLarge }
        guard let blob = Data(base64Encoded: change.blob) else { throw HealthSyncError.damaged }

        let patch = try HealthSyncCrypto.open(
            blob,
            key: key,
            context: context,
            version: change.version,
            reset: change.reset
        )
        if change.reset {
            records.removeAll()
        }
        for id in patch.deletes {
            records.removeValue(forKey: id)
        }
        for record in patch.upserts {
            records[record.id] = record
        }
    }

    private struct Request: Encodable {
        let environment: String
        let account: String
        let diary: PartnerPushDiary
        let webAuthToken: String
        let action: String
        let version: Int64
        let capability: String
        let newCapability: String?
        let blob: Data?
        let roster: PartnerPushRoster?
        let operationID: String?
        let deletionMode: String?
        let deletionRevision: UInt64?

        let rosterRevision: UInt64?
    }

    private struct Response: Decodable {
        let version: Int64
        let changes: [Change]?
        let more: Bool?
        let deletionRevision: UInt64?
        let deletionStatus: HealthDiaryDeletionStatus?
    }

    private struct Head: Decodable {
        let version: Int64
        let deletionRevision: UInt64?
        let deletionStatus: HealthDiaryDeletionStatus?
    }

    private struct Change: Decodable {
        let version: Int64
        let blob: String
        let reset: Bool
    }
}

private actor HealthSyncAPITokens {
    private struct Key: Hashable {
        let endpoint: URL
        let environment: String

        init(_ configuration: PartnerPushConfiguration) {
            endpoint = configuration.endpoint
            environment = configuration.environment
        }
    }

    private var entries: [Key: (token: String, expiry: ContinuousClock.Instant)] = [:]

    func token(for configuration: PartnerPushConfiguration,
               fetch: @Sendable () async throws -> String) async throws -> String
    {
        let key = Key(configuration)
        if let entry = entries[key], entry.expiry > .now {
            return entry.token
        }
        let token = try await fetch()
        try Task.checkCancellation()
        entries[key] = (token, .now.advanced(by: .seconds(3600)))

        return token
    }

    func remove(for configuration: PartnerPushConfiguration) {
        entries.removeValue(forKey: Key(configuration))
    }
}

private final class HealthSyncRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
