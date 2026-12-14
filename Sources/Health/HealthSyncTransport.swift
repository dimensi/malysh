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

    init(
        version: Int64, records: [HealthRecord]?, missing: Bool, replayed: [HealthRecord]? = nil,
        resetVersion: Int64? = nil, resetRecords: [HealthRecord] = []
    ) {
        self.version = version
        self.records = records
        self.missing = missing
        self.replayed = replayed
        self.resetVersion = resetVersion
        self.resetRecords = resetRecords
    }
}

enum HealthSyncError: Error {
    case denied, stale, unavailable, damaged, tooLarge
    case shareDenied, shareUnavailable, membership, permission, code, storage
    case configuration, webAuthentication, network
}

struct HealthSyncTransport: Sendable {
    let context: HealthSyncContext
    private let session: URLSession
    private let webAuthToken: @Sendable () async throws -> String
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
            webAuthToken: @escaping @Sendable () async throws -> String
        ) {
            self.context = context
            self.session = session
            self.webAuthToken = webAuthToken
        }
    #endif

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
        headOnly: Bool = false
    ) async throws -> (Response, Bool) {
        try Task.checkCancellation()
        var request = URLRequest(url: context.configuration.url(for: "/v1/health"))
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
                capability: capability, newCapability: newCapability, blob: blob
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
        return try decodeReply(data, status: status, reason: http?.value(forHTTPHeaderField: "X-Health-Error"),
                               headOnly: headOnly)
    }

    private func decodeReply(_ data: Data, status: Int?, reason: String?, headOnly: Bool) throws -> (Response, Bool) {
        let missing: Bool
        switch status {
        case 200: missing = false
        case 404: missing = true
        case 401, 403, 503: throw Self.rejection(status: status, reason: reason)
        case 409: throw HealthSyncError.stale
        default: throw HealthSyncError.unavailable
        }

        let decoder = JSONDecoder()
        if headOnly {
            guard let head = try? decoder.decode(Head.self, from: data) else { throw HealthSyncError.damaged }
            return (Response(version: head.version, changes: nil, more: nil), missing)
        }
        guard let reply = try? decoder.decode(Response.self, from: data) else { throw HealthSyncError.damaged }

        return (reply, missing)
    }

    private static func rejection(status: Int?, reason: String?) -> HealthSyncError {
        switch (status, reason) {
        case (403, "share_denied"): .shareDenied
        case (503, "share_unavailable"): .shareUnavailable
        case (403, "membership"): .membership
        case (403, "permission"): .permission
        case (403, "code"): .code
        case (503, "storage"): .storage
        case (401, _), (403, _): .denied
        default: .unavailable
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
    }

    private struct Response: Decodable {
        let version: Int64
        let changes: [Change]?
        let more: Bool?
    }

    private struct Head: Decodable {
        let version: Int64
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
