import CloudKit
import Foundation
import UIKit
import UserNotifications

actor PartnerPushAcknowledgements {
    static let shared = PartnerPushConfiguration.current.map { PartnerPushAcknowledgements(configuration: $0) }

    private let queue = PartnerPushAckQueue.shared
    private let transport: PartnerPushTransport
    private var flushing = false
    private var needsFlush = false
    private var accountEpoch = 0
    private var requiresAccountCheck = false

    private init(configuration: PartnerPushConfiguration) {
        transport = PartnerPushTransport(
            configuration: configuration, container: CKContainer(identifier: AppConfiguration.cloudKitContainer)
        )
    }

    func accountDidChange() {
        accountEpoch += 1
        requiresAccountCheck = true
        queue.unbind()
    }

    private func installation() -> PartnerPushIdentity? {
        guard let identity = try? PartnerPushIdentity.load(),
              identity.environment == transport.configuration.environment,
              identity.endpoint == transport.configuration.endpoint else { return nil }
        return identity
    }

    private func key(for identity: PartnerPushIdentity) -> String {
        PartnerPushAckQueue.digest([identity.id, transport.configuration.environment,
                                    transport.configuration.endpoint.absoluteString].joined(separator: "\n"))
    }

    private func currentScope() -> PartnerPushAckQueue.Scope? {
        guard !requiresAccountCheck, let identity = installation() else { return nil }
        return queue.bind(key: key(for: identity))
    }

    func fallbackGeneration() -> UUID? {
        currentScope()?.generation
    }

    func record(_ acks: [PartnerPushAck], fallbackGeneration: UUID? = nil, accountScope: String? = nil) {
        guard !acks.isEmpty else { return }
        // One installation snapshot feeds both the scope binding and the
        // account gate; the constraint is never written to disk — a scope's
        // key and generation already pin it to one installation, and the
        // flush of another scope skips the entry by generation.
        guard !requiresAccountCheck, let identity = installation() else { return }
        let scope = queue.bind(key: key(for: identity))
        guard let scope, fallbackGeneration.map({ $0 == scope.generation }) ?? true,
              Self.accepts(accountScope: accountScope, installationAccount: identity.account)
        else { return }
        for ack in acks {
            queue.enqueue(ack, in: scope)
        }
    }

    /// An observation scoped to another installation's account never lands in
    /// the current scope; a missing scope accepts it.
    static func accepts(accountScope: String?, installationAccount: String?) -> Bool {
        accountScope == nil || accountScope == installationAccount
    }

    func scanDeliveredFallbacks() async {
        for notification in await UNUserNotificationCenter.current().deliveredNotifications() {
            if let fallback = PartnerEventNotification.fallback(from: notification.request, at: notification.date) {
                record(fallback.acks, fallbackGeneration: fallback.generation)
            }
        }
    }

    func flush() async {
        needsFlush = true
        guard !flushing else { return }
        flushing = true
        defer { flushing = false }
        while needsFlush, !Task.isCancelled {
            needsFlush = false
            await drain()
        }
    }

    private func drain() async {
        guard let identity = installation(), let appVersion = PartnerPushTransport.appVersion else {
            _ = queue.pending(in: nil)
            return
        }
        let key = key(for: identity)
        let scope = requiresAccountCheck ? nil : queue.bind(key: key)
        let entries = queue.pending(in: scope)
        guard requiresAccountCheck || !entries.isEmpty else { return }

        let epoch = accountEpoch
        let account: String?
        do {
            account = try await transport.container.userRecordID().recordName
        } catch let error as CKError where error.code == .notAuthenticated {
            account = nil
        } catch {
            return
        }
        guard epoch == accountEpoch, installation().map(self.key(for:)) == key, !Task.isCancelled else { return }
        guard account == identity.account else {
            accountDidChange()
            return
        }
        if requiresAccountCheck {
            requiresAccountCheck = false
            queue.bind(key: key)
            return
        }
        guard let scope else { return }
        await Self.sendBatches(entries, queue: queue) { acks in
            guard epoch == self.accountEpoch, self.installation().map(self.key(for:)) == key,
                  self.queue.scope() == scope, !Task.isCancelled else { throw CancellationError() }
            let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(acks))
            try await self.transport.send(
                "/v1/acks",
                identity: identity,
                body: ["appVersion": appVersion, "acks": payload]
            )
        }
    }

    static func sendBatches(
        _ entries: [(URL, PartnerPushAckQueue.Entry)], queue: PartnerPushAckQueue,
        isolation _: isolated (any Actor)? = #isolation,
        send: ([PartnerPushAck]) async throws -> Void
    ) async {
        let diaries = Dictionary(grouping: entries) { $0.1.ack.diaryID }
        for entries in diaries.values {
            offsets: for offset in stride(from: 0, to: entries.count, by: 16) {
                guard !Task.isCancelled else { return }
                let batch = Array(entries.dropFirst(offset).prefix(16)).filter {
                    PartnerPushAckQueue.isCurrent($0.1.ack, at: Date())
                }
                guard !batch.isEmpty else { continue }
                switch await sendBatch(batch, all: diaries.values.flatMap(\.self), queue: queue, send: send) {
                case .sent:
                    continue
                case .skippedDiary:
                    break offsets
                case .stopped:
                    return
                }
            }
        }
    }

    private enum BatchOutcome {
        case sent
        case skippedDiary
        case stopped
    }

    /// Sends one batch, retrying it once without reasons when a legacy relay
    /// rejects the whole batch over the unknown reason field.
    private static func sendBatch(
        _ batch: [(URL, PartnerPushAckQueue.Entry)], all: [(URL, PartnerPushAckQueue.Entry)],
        queue: PartnerPushAckQueue,
        isolation _: isolated (any Actor)? = #isolation,
        send: ([PartnerPushAck]) async throws -> Void
    ) async -> BatchOutcome {
        var acks = batch.map(\.1.ack)
        var retried = false
        while true {
            do {
                try await send(acks)
                queue.markSent(batch)
                return .sent
            } catch PartnerPushError.rejected(400)
                where !retried && acks.contains(where: { $0.reason != nil })
            {
                // One retry without reasons keeps the receipts, only the causes drop.
                retried = true
                for index in acks.indices {
                    acks[index].reason = nil
                }
            } catch PartnerPushError.rejected(404) {
                // A legacy relay has no route. Don't keep replaying this backlog.
                queue.markSent(all)
                return .stopped
            } catch let PartnerPushError.rejected(status) where [400, 401, 403, 410, 413, 422].contains(status) {
                queue.markSent(batch)
                return .sent
            } catch is CancellationError {
                return .stopped
            } catch {
                // Keep the first observation on disk; another diary can still flush.
                return .skippedDiary
            }
        }
    }

    /// UIKit grants a best-effort window without holding notification completions
    /// or waiting for the relay's separate registration/event worker.
    @MainActor
    static func submit(_ acks: [PartnerPushAck] = [], fallbackGeneration: UUID? = nil, scanFallbacks: Bool = false,
                       accountScope: String? = nil)
    {
        guard let shared else { return }
        var task: Task<Void, Never>?
        var lease = UIBackgroundTaskIdentifier.invalid
        lease = UIApplication.shared.beginBackgroundTask(withName: "Partner push acknowledgements") {
            task?.cancel()
            if lease != .invalid {
                UIApplication.shared.endBackgroundTask(lease)
                lease = .invalid
            }
        }
        task = Task {
            defer {
                if lease != .invalid {
                    UIApplication.shared.endBackgroundTask(lease)
                }
            }
            await shared.record(acks, fallbackGeneration: fallbackGeneration, accountScope: accountScope)
            if scanFallbacks, !Task.isCancelled {
                await shared.scanDeliveredFallbacks()
            }
            if !Task.isCancelled {
                await shared.flush()
            }
        }
    }

    nonisolated static func cleanUpIfRelayDisabled() {
        guard shared == nil else { return }
        let queue = PartnerPushAckQueue.shared
        queue.unbind()
        _ = queue.pending(in: nil)
    }
}
