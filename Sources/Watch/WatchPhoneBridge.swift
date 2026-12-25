@preconcurrency import ActivityKit
import Foundation
import WatchConnectivity

@MainActor
final class WatchPhoneBridge: NSObject, WCSessionDelegate {
    private let runtime: CareActivityRuntime
    private let sync: WatchPhoneSync
    private let fallback: any WatchTimerFallbackNotifying
    private let liveActivitiesEnabled: () -> Bool
    private let hasActiveActivity: (UUID) -> Bool
    private let session: WCSession?
    private var publishedRevision: UInt64?
    private var publishing: Task<Void, Never>?
    private var fallbackScheduled = Set<UUID>()
    private var latestActiveTimers = Set<UUID>()

    init(runtime: CareActivityRuntime,
         sync: WatchPhoneSync? = nil,
         fallback: any WatchTimerFallbackNotifying = SystemWatchTimerFallbackNotifier(),
         liveActivitiesEnabled: @escaping () -> Bool = { ActivityAuthorizationInfo().areActivitiesEnabled },
         hasActiveActivity: @escaping (UUID) -> Bool = { eventID in
             Activity<CareActivityAttributes>.activities.contains {
                 $0.attributes.eventID == eventID && $0.activityState != .ended && $0.activityState != .dismissed
             }
         },
         session: WCSession? = WCSession.isSupported() ? .default : nil)
    {
        self.runtime = runtime
        self.sync = sync ?? WatchPhoneSync(
            store: runtime.store,
            activePartnerTimer: { babyID, kind in runtime.hasActivePartnerTimer(babyID: babyID, kind: kind) }
        )
        self.fallback = fallback
        self.liveActivitiesEnabled = liveActivitiesEnabled
        self.hasActiveActivity = hasActiveActivity
        self.session = session
        super.init()
        runtime.activeTimersDidChange = { [weak self] active in
            self?.reconcileFallbacks(active: active)
        }
    }

    func activate() {
        guard let session else { return }
        runtime.store.watchSnapshotDidChange = { [weak self] in self?.schedulePublish() }
        session.delegate = self
        session.activate()
    }

    func clearFallbackHints() {
        fallbackScheduled.removeAll()
    }

    private var activeSession: WCSession? {
        guard let session, session.activationState == .activated, session.isPaired,
              session.isWatchAppInstalled else { return nil }
        return session
    }

    private func schedulePublish() {
        guard activeSession != nil else { return }
        // A pending refresh may be suspended on I/O when access is revoked.
        // Do not let its coalescing guard delay removal of the previous snapshot.
        if !runtime.store.ready, let snapshot = try? sync.redactedSnapshot() {
            publish(snapshot)
        }
        guard publishing == nil else { return }
        publishing = Task { @MainActor [weak self] in
            guard let self else { return }
            await runtime.ensureReady(checkCloudAccount: false)
            // A Live Activity card or alert can write the pending cache after the
            // runtime's coalesced overlay read; the published snapshot must carry it.
            await runtime.store.refreshPendingPartnerEvents()
            publishing = nil
            if let snapshot = try? sync.snapshot() {
                publish(snapshot)
            } else if let snapshot = try? sync.redactedSnapshot() {
                publish(snapshot)
            }
        }
    }

    private func publish(_ snapshot: WatchSnapshot) {
        guard let session = activeSession, publishedRevision != snapshot.revision else { return }
        do {
            try session.updateApplicationContext([WatchWire.snapshot: JSONEncoder().encode(snapshot)])
            publishedRevision = snapshot.revision
        } catch {
            // The next activation, snapshot request or store reload retries.
        }
    }

    func handle(operation data: Data?, refresh: Bool) async -> [String: Any] {
        if !runtime.store.ready, let snapshot = try? sync.redactedSnapshot() {
            publish(snapshot)
        }
        await runtime.ensureReady(checkCloudAccount: false)
        // The runtime coalesces overlay reads per store generation; a push that
        // arrived after the last read must still reach this Watch command.
        await runtime.store.refreshPendingPartnerEvents()
        do {
            try await runtime.store.refresh()
            if let data {
                let operation = try JSONDecoder().decode(WatchOperation.self, from: data)
                let receipt = try sync.receive(operation)
                publish(receipt.snapshot)
                let reply = try await updateFallback(for: operation, receipt: receipt)
                return try [WatchWire.receipt: JSONEncoder().encode(reply)]
            }
            if refresh {
                let snapshot = try sync.snapshot(refresh: true)
                publish(snapshot)
                return try [WatchWire.snapshot: JSONEncoder().encode(snapshot)]
            }
        } catch {
            // An empty reply asks the watch to retain and retry its durable head.
        }
        return [:]
    }

    /// A Watch delivery cannot request a new Live Activity: ActivityKit permits that only
    /// in the foreground or from a `LiveActivityIntent`. Keep the saved timer and explain
    /// through an authorized local notification how to reveal its card.
    private func updateFallback(for operation: WatchOperation, receipt: WatchReceipt) async throws -> WatchReceipt {
        if case .finish = operation.action {
            // A rejected finish can mean the timer was already ended elsewhere (remove
            // the stale hint) or that only its side changed (keep the hint).
            let stillActive = isTimerActive(
                eventID: operation.eventID,
                babyID: operation.babyID,
                in: receipt
            )
            if receipt.rejection == nil || stillActive == false {
                clearFallback(for: operation.eventID)
            }
            return receipt
        }
        guard receipt.rejection == nil,
              let kind = operation.action.startedTimerKind
        else { return receipt }
        // A replayed start still succeeds after a later finish. The receipt's fresh
        // snapshot is authoritative; do not resurrect a hint for an ended timer.
        guard isActive(operation, in: receipt), liveActivitiesEnabled(),
              !hasActiveActivity(operation.eventID)
        else {
            clearFallback(for: operation.eventID)
            return receipt
        }
        // Reuse the same gate as the coordinator: foreground or a LiveActivityIntent
        // action can start the card now, so the hint is unnecessary.
        guard !runtime.isApplicationActive, !runtime.store.allowsActivityStart() else {
            fallbackScheduled.remove(operation.eventID)
            return receipt
        }
        guard fallbackScheduled.insert(operation.eventID).inserted else { return receipt }
        let generation = runtime.store.persistence.generation
        await fallback.timerStarted(eventID: operation.eventID, kind: kind)
        // A concurrent finish or scene activation can clear the marker while the
        // notification is being scheduled; do not let the stale hint survive it.
        if !fallbackScheduled.contains(operation.eventID) {
            clearFallback(for: operation.eventID)
        }
        // The outcome is durable, but the snapshot can lose access during
        // notification scheduling. Retry on a new generation, never resend it.
        try runtime.store.persistence.requireStoreGeneration(generation)
        let snapshot = try sync.snapshot()
        publish(snapshot)
        return WatchReceipt(operationID: receipt.operationID, rejection: receipt.rejection, snapshot: snapshot)
    }

    private func clearFallback(for eventID: UUID) {
        fallbackScheduled.remove(eventID)
        fallback.timerStopped(eventID: eventID)
    }

    private func reconcileFallbacks(active: Set<UUID>) {
        latestActiveTimers = active
        fallbackScheduled.formIntersection(active)
        fallback.retain(activeEventIDs: { [weak self] in self?.latestActiveTimers ?? [] })
    }

    private func isActive(_ operation: WatchOperation, in receipt: WatchReceipt) -> Bool {
        guard let kind = operation.action.startedTimerKind,
              let diary = receipt.snapshot.diaries.first(where: { $0.id == operation.babyID })
        else { return false }
        return diary.active(kind)?.id == operation.eventID
    }

    /// `nil` means the receipt does not describe the diary, so its state is unknown.
    private func isTimerActive(eventID: UUID, babyID: UUID, in receipt: WatchReceipt) -> Bool? {
        guard let diary = receipt.snapshot.diaries.first(where: { $0.id == babyID })
        else { return nil }
        return diary.active(.breast)?.id == eventID || diary.active(.sleep)?.id == eventID
    }

    private func queueReply(_ reply: [String: Any], operationData: Data?) {
        guard let session = activeSession, !reply.isEmpty else { return }
        if let operationData,
           let operation = try? JSONDecoder().decode(WatchOperation.self, from: operationData),
           session.outstandingUserInfoTransfers.contains(where: { transfer in
               guard let data = transfer.userInfo[WatchWire.receipt] as? Data,
                     let receipt = try? JSONDecoder().decode(WatchReceipt.self, from: data) else { return false }
               return receipt.operationID == operation.id
           })
        {
            return
        }
        session.transferUserInfo(reply)
    }

    nonisolated func session(
        _: WCSession,
        activationDidCompleteWith _: WCSessionActivationState,
        error _: (any Error)?
    ) {
        Task { @MainActor in
            publishedRevision = nil
            schedulePublish()
        }
    }

    nonisolated func sessionDidBecomeInactive(_: WCSession) {}

    nonisolated func sessionDidDeactivate(_: WCSession) {
        Task { @MainActor in
            publishedRevision = nil
            session?.activate()
        }
    }

    nonisolated func sessionWatchStateDidChange(_: WCSession) {
        Task { @MainActor in
            publishedRevision = nil
            schedulePublish()
        }
    }

    nonisolated func session(_: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void)
    {
        let data = message[WatchWire.operation] as? Data
        let refresh = message[WatchWire.refresh] as? Bool == true
        let reply = Reply(handler: replyHandler)
        Task { @MainActor in
            await reply.handler(handle(operation: data, refresh: refresh))
        }
    }

    nonisolated func session(_: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        let data = userInfo[WatchWire.operation] as? Data
        let refresh = userInfo[WatchWire.refresh] as? Bool == true
        Task { @MainActor in
            let response = await handle(operation: data, refresh: refresh)
            if data != nil {
                queueReply(response, operationData: data)
            }
        }
    }

    /// Apple's reply closure is callable from any queue and invoked once.
    private struct Reply: @unchecked Sendable {
        let handler: ([String: Any]) -> Void
    }
}
