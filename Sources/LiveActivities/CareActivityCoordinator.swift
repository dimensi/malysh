@preconcurrency import ActivityKit
import Foundation

@MainActor
protocol CareActivityCoordinating: AnyObject {
    func reconcile(events: [CareEvent], babies: [Baby], allowStart: Bool)
    func dismissRemoteActivity(id: String)
    func refreshPartnerDiaryNames(_ names: PartnerDiaryNames)
    func flush() async
    func hasActivePartnerTimer(babyID: UUID, kind: EventKind) -> Bool
    /// Partner events delivered by push before their import: the desired state
    /// still drives remote cards, but a local card is never started for them.
    func setPendingPartnerEvents(_ ids: Set<UUID>)
    /// Fired when a reconciliation observed a card transition mirrored into the
    /// pending cache. The owner refreshes the overlay, so the same publication
    /// cycle's snapshot carries the timer instead of waiting for the next
    /// unrelated trigger.
    var pendingMirrorsDidChange: (() -> Void)? { get set }
}

extension CareActivityCoordinating {
    func dismissRemoteActivity(id _: String) {}

    func refreshPartnerDiaryNames(_: PartnerDiaryNames) {}

    func hasActivePartnerTimer(babyID _: UUID, kind _: EventKind) -> Bool {
        false
    }

    func setPendingPartnerEvents(_: Set<UUID>) {}

    var pendingMirrorsDidChange: (() -> Void)? {
        get { nil }
        set { _ = newValue }
    }
}

struct CareActivityInstance {
    enum Status { case active, stale, ended, dismissed }

    var isRunning: Bool {
        status == .active || status == .stale
    }

    let id: String
    let attributes: CareActivityAttributes
    let content: CareActivityAttributes.ContentState
    let status: Status
}

@MainActor
protocol CareActivityBackend: AnyObject {
    var enabled: Bool { get }
    var dismissedEventIDs: Set<UUID> { get }
    /// Monotonic counter of card-to-pending-cache transitions this backend has
    /// written (a new active mirror, an end or a deletion). The coordinator
    /// compares it around `instances()` to notify the overlay exactly once per
    /// transition.
    var pendingMirrorGenerations: Int { get }
    func hasSeenRemoteEvent(_ eventID: UUID) -> Bool
    func rememberRemoteEvent(_ eventID: UUID)
    func hasSeenRemoteEnd(_ eventID: UUID) -> Bool
    func rememberRemoteEnd(_ eventID: UUID)
    func hasConfirmedDeletion(_ eventID: UUID) -> Bool
    func instances() -> [CareActivityInstance]
    func request(attributes: CareActivityAttributes, content: CareActivityAttributes.ContentState) async throws
    func update(id: String, content: CareActivityAttributes.ContentState) async
    func updatePartnerName(id: String, name: String) async
    func end(id: String) async
    func end(id: String, reason: PartnerPushAckReason) async
    func finish(id: String, content: CareActivityAttributes.ContentState, dismissalDate: Date) async
}

extension CareActivityBackend {
    var pendingMirrorGenerations: Int {
        0
    }

    func end(id: String, reason _: PartnerPushAckReason) async {
        await end(id: id)
    }

    func hasSeenRemoteEvent(_: UUID) -> Bool {
        false
    }

    func rememberRemoteEvent(_: UUID) {}

    func hasSeenRemoteEnd(_: UUID) -> Bool {
        false
    }

    func rememberRemoteEnd(_: UUID) {}
}

/// Reconciles diary snapshots, including the pending overlay. A single worker rechecks the latest snapshot
/// after every suspension, so an obsolete request/update is corrected before flush returns.
@MainActor
final class CareActivityCoordinator: CareActivityCoordinating {
    private struct Desired {
        let attributes: CareActivityAttributes
        let content: CareActivityAttributes.ContentState
        let modifiedAt: Date
    }

    private static let finishedCardLifetime: TimeInterval = 30

    private let backend: any CareActivityBackend
    private var desired: [UUID: Desired] = [:]
    private var hasProjection = false
    private var visibleDiaryIDs: Set<UUID> = []
    private var knownRemoteEvents: Set<UUID> = []
    private var remoteFinishedEvents: Set<UUID> = []
    private var remoteDismissals: Set<String> = []
    private var pendingFinalContent: [String: CareActivityAttributes.ContentState] = [:]
    /// Partner events not yet imported: their desired state updates and finishes
    /// remote cards, but never starts a local one. While an event stays in the
    /// set its desired content is pending, so the card keeps its relay state
    /// until the canonical import supersedes the overlay.
    private var pendingPartnerEventIDs: Set<UUID> = []
    private var allowStart = false
    private var partnerDiaryNames = PartnerDiaryNames.empty
    private var revision = 0
    private var reconciledRevision = 0
    private var worker: Task<Void, Never>?
    /// The mirror generation this coordinator has already reported; a backend
    /// bump observed during a drain notifies the owner once per transition.
    private var observedMirrorGenerations = 0
    var pendingMirrorsDidChange: (() -> Void)?
    var sharedSleepBinding: (CareEvent) -> String? = { _ in nil }
    var allowsSleepPause: (CareEvent) -> Bool = { _ in false }

    init(backend: any CareActivityBackend = SystemCareActivityBackend()) {
        self.backend = backend
    }

    func reconcile(events: [CareEvent], babies: [Baby], allowStart: Bool) {
        let names = Dictionary(babies.map { ($0.id, $0.name) }, uniquingKeysWith: { _, latest in latest })
        visibleDiaryIDs = Set(names.keys)
        let previous = desired
        desired = [:]
        var completedSleepGroups: [UUID: (seconds: TimeInterval, end: Date)] = [:]
        for event in events where event.kind == .sleep {
            guard let group = event.sleepSessionID, let end = event.end else { continue }
            let previous = completedSleepGroups[group] ?? (seconds: 0, end: end)
            completedSleepGroups[group] = (previous.seconds + max(0, end.timeIntervalSince(event.start)),
                                          max(previous.end, end))
        }
        for event in events where event.kind == .breast || event.kind == .sleep {
            guard let name = names[event.babyID] else { continue }
            let breast = event.kind == .breast
            let sleep = !breast && event.end == nil ? event.sleepSession : nil
            let completedGroup = event.sleepSessionID.flatMap { completedSleepGroups[$0] }
            let canPause = !breast && event.end == nil && !pendingPartnerEventIDs.contains(event.id)
                && allowsSleepPause(event)
            desired[event.id] = Desired(
                attributes: CareActivityAttributes(eventID: event.id, babyID: event.babyID),
                content: .init(kind: event.kind, start: event.start,
                               side: breast ? event.side : nil,
                               babyName: PartnerDiaryNames.display(name),
                               end: completedGroup?.end ?? event.end, pending: pendingPartnerEventIDs.contains(event.id),
                               leftSeconds: breast ? event.leftSeconds : nil,
                               rightSeconds: breast ? event.rightSeconds : nil,
                               sideStartedAt: breast ? event.sideStartedAt : nil,
                               sleepTimerOrigin: sleep == nil ? nil : event.sleepTimerOrigin,
                               sleepPauseStartedAt: sleep?.pauseStartedAt,
                               sleepFixedSeconds: completedGroup?.seconds
                                   ?? (event.isSleepPaused ? sleep?.closedSleepSeconds : nil),
                               sleepRevision: sleep?.revision,
                               sharedSleepBinding: sharedSleepBinding(event),
                               allowsSleepPause: canPause ? true : nil),
                modifiedAt: event.modifiedAt
            )
        }
        for (id, target) in previous where target.content.pending != true && desired[id] == nil &&
            visibleDiaryIDs.contains(target.attributes.babyID)
        {
            backend.rememberRemoteEvent(id)
        }
        hasProjection = true
        self.allowStart = allowStart
        schedule()
    }

    func dismissRemoteActivity(id: String) {
        if remoteDismissals.insert(id).inserted {
            schedule()
        }
    }

    func refreshPartnerDiaryNames(_ names: PartnerDiaryNames) {
        partnerDiaryNames = names
        // A catalogue change must not retry event requests or reapply a timer snapshot.
        startWorker()
    }

    func setPendingPartnerEvents(_ ids: Set<UUID>) {
        pendingPartnerEventIDs = ids
    }

    /// A partner card from ActivityKit is visible before the CloudKit import writes
    /// its row, so it is the authority for the duplicate-start guard.
    func hasActivePartnerTimer(babyID: UUID, kind: EventKind) -> Bool {
        backend.instances().contains { instance in
            instance.attributes.partnerPush == true && instance.attributes.babyID == babyID
                && instance.content.kind == kind && instance.content.end == nil
                && instance.content.deleted != true && instance.isRunning
        }
    }

    private func schedule() {
        revision += 1
        startWorker()
    }

    private func startWorker() {
        if worker == nil {
            worker = Task { await self.drain() }
        }
    }

    func flush() async {
        while let worker {
            await worker.value
        }
    }

    private func drain() async {
        var attemptedRevision = -1
        var attemptedRequests = Set<UUID>()
        var attemptedUpdates = Set<String>()
        var attemptedFinishes = Set<String>()
        var attemptedNames: [String: String] = [:]
        while true {
            if attemptedRevision != revision {
                attemptedRevision = revision
                attemptedRequests = []
                attemptedUpdates = []
                attemptedFinishes = []
            }
            let instances = backend.instances().sorted { $0.id < $1.id }
            // A card transition mirrored into the pending cache after this run's
            // overlay read would otherwise reach the diary and the widget
            // snapshot only through an unrelated later trigger.
            if backend.pendingMirrorGenerations != observedMirrorGenerations {
                observedMirrorGenerations = backend.pendingMirrorGenerations
                pendingMirrorsDidChange?()
            }
            if reconciledRevision == revision {
                guard let card = instances.first(where: {
                    $0.isRunning && $0.attributes.partnerPush == true &&
                        $0.content.babyName != partnerName(for: $0) &&
                        attemptedNames[$0.id] != partnerName(for: $0)
                }) else {
                    worker = nil
                    return
                }
                let name = partnerName(for: card)
                attemptedNames[card.id] = name
                await backend.updatePartnerName(id: card.id, name: name)
                continue
            }
            rememberRemoteEnds(in: instances)
            let instanceIDs = Set(instances.map(\.id))
            remoteDismissals.formIntersection(instanceIDs)
            pendingFinalContent = pendingFinalContent.filter { instanceIDs.contains($0.key) }
            if let (obsolete, reason) = obsoleteInstance(in: instances) {
                await backend.end(id: obsolete.id, reason: reason)
                continue
            }
            if let finished = instances.first(where: { shouldFinish($0, attempted: attemptedFinishes) }),
               let target = desired[finished.attributes.eventID], let end = target.content.end
            {
                attemptedFinishes.insert(finished.id)
                let dismissalDate = finalCardDeadline(eventID: finished.attributes.eventID, end: end)
                if dismissalDate > Date() {
                    let content = displayContent(target, for: finished)
                    pendingFinalContent[finished.id] = content
                    await backend.finish(id: finished.id, content: content, dismissalDate: dismissalDate)
                } else {
                    await backend.end(id: finished.id, reason: .summaryExpired)
                }
                continue
            }
            if let changed = instances.first(where: { shouldUpdate($0, attempted: attemptedUpdates) }),
               let target = desired[changed.attributes.eventID]
            {
                // ActivityKit can ignore updates or expose their content with a delay. Bound
                // attempts to one per snapshot and retry at the next reconciliation.
                attemptedUpdates.insert(changed.id)
                await backend.update(id: changed.id, content: displayContent(target, for: changed))
                continue
            }
            let active = Set(instances.filter {
                $0.isRunning || ($0.attributes.partnerPush == true && $0.content.end != nil)
            }.map(\.attributes.eventID))
            if allowStart, backend.enabled,
               let eventID = desired.keys.sorted(by: { $0.uuidString < $1.uuidString }).first(where: {
                   shouldStart($0, active: active, attempted: attemptedRequests)
               }), let target = desired[eventID]
            {
                attemptedRequests.insert(eventID)
                // A failed request is retried on the next snapshot (for example foreground entry).
                try? await backend.request(attributes: target.attributes, content: target.content)
                continue
            }
            reconciledRevision = revision
        }
    }

    private func rememberRemoteEnds(in instances: [CareActivityInstance]) {
        for instance in instances where instance.attributes.partnerPush == true &&
            (instance.content.end != nil || instance.content.deleted == true)
        {
            let id = instance.attributes.eventID
            if remoteFinishedEvents.insert(id).inserted {
                backend.rememberRemoteEnd(id)
            }
        }
    }

    private func shouldFinish(_ instance: CareActivityInstance, attempted: Set<String>) -> Bool {
        guard instance.isRunning, !attempted.contains(instance.id),
              pendingFinalContent[instance.id] == nil,
              desired[instance.attributes.eventID]?.content.end != nil
        else { return false }
        return true
    }

    private func shouldUpdate(_ instance: CareActivityInstance, attempted: Set<String>) -> Bool {
        guard instance.isRunning, !attempted.contains(instance.id),
              let target = desired[instance.attributes.eventID], target.content.end == nil,
              instance.content.end == nil, canApply(target, to: instance)
        else { return false }
        return instance.status == .stale || displayContent(target, for: instance) != instance.content
            .withoutRelayDelivery
    }

    private func shouldStart(_ eventID: UUID, active: Set<UUID>, attempted: Set<UUID>) -> Bool {
        desired[eventID]?.content.end == nil && !active.contains(eventID)
            && !hasRemoteEnd(eventID)
            && !backend.dismissedEventIDs.contains(eventID) && !attempted.contains(eventID)
            // A pending partner event is delivered by its relay card or alert:
            // the app must not start a second local Live Activity for it.
            && !pendingPartnerEventIDs.contains(eventID)
            && !backend.hasConfirmedDeletion(eventID)
    }

    private func obsoleteInstance(in instances: [CareActivityInstance])
        -> (instance: CareActivityInstance, reason: PartnerPushAckReason)?
    {
        // An explicit dismissal can arrive before the first diary projection.
        // It is not evidence that every other card lost access to its diary.
        guard hasProjection else {
            guard let dismissed = instances.first(where: {
                $0.attributes.partnerPush == true && remoteDismissals.contains($0.id)
            }) else { return nil }
            return (dismissed, .remoteDismissed)
        }
        var kept = Set<UUID>()
        // Prefer the relay card when both processes started this event. Before
        // the first import, an active remote card can exist without a local row.
        for remote in instances where remote.attributes.partnerPush == true && remote.status != .dismissed {
            if let reason = closeReason(for: remote) {
                return (remote, reason)
            }
            guard kept.insert(remote.attributes.eventID).inserted else { return (remote, .duplicate) }
        }
        return obsoleteLocalInstance(in: instances, kept: &kept)
    }

    /// Local cards follow the diary projection directly. The relay cards above
    /// already claimed their events in `kept`, so one card per event survives.
    private func obsoleteLocalInstance(in instances: [CareActivityInstance], kept: inout Set<UUID>)
        -> (instance: CareActivityInstance, reason: PartnerPushAckReason)?
    {
        // Preserve one deliberately finished card, but never confuse a system timeout
        // (whose state has no end date) with the committed end of a care event.
        for instance in instances where instance.attributes.partnerPush != true && instance.status == .ended {
            let eventID = instance.attributes.eventID
            guard let target = desired[eventID],
                  target.attributes.babyID == instance.attributes.babyID,
                  let end = target.content.end,
                  end.addingTimeInterval(Self.finishedCardLifetime) > Date(),
                  !backend.dismissedEventIDs.contains(eventID),
                  !backend.hasConfirmedDeletion(eventID),
                  kept.insert(eventID).inserted
            else { return (instance, .unspecified) }
            if instance.content == target.content {
                pendingFinalContent.removeValue(forKey: instance.id)
            } else if pendingFinalContent[instance.id] != target.content {
                return (instance, .unspecified)
            }
        }
        for instance in instances where instance.attributes.partnerPush != true && instance.isRunning {
            let eventID = instance.attributes.eventID
            guard let target = desired[eventID],
                  target.attributes.babyID == instance.attributes.babyID,
                  target.content.end != nil || !hasRemoteEnd(eventID),
                  !backend.hasConfirmedDeletion(eventID),
                  pendingFinalContent[instance.id].map({ $0 == target.content }) ?? true,
                  !backend.dismissedEventIDs.contains(eventID),
                  kept.insert(eventID).inserted
            else { return (instance, .unspecified) }
        }
        return nil
    }

    /// The reason a relay card must be closed, or `nil` to keep it. A stale card
    /// is still running: stale-date marks staleness, not removal, so a
    /// preliminary card without a row or pending overlay survives it until an
    /// explicit close reason or ActivityKit's own deadline.
    private func closeReason(for instance: CareActivityInstance) -> PartnerPushAckReason? {
        let eventID = instance.attributes.eventID
        guard visibleDiaryIDs.contains(instance.attributes.babyID) else { return .diaryHidden }
        if remoteDismissals.contains(instance.id) {
            return .remoteDismissed
        }
        if backend.dismissedEventIDs.contains(eventID) {
            return .dismissedBefore
        }
        if instance.content.removed == true {
            return .removed
        }
        if backend.hasConfirmedDeletion(eventID) {
            return .tombstone
        }
        if instance.content.end == nil, hasRemoteEnd(eventID), desired[eventID]?.content.end == nil {
            return .remoteEnded
        }
        if let target = desired[eventID] {
            return knownCloseReason(for: instance, target: target)
        }
        return preliminaryCloseReason(for: instance)
    }

    /// A relay card with no desired row yet. Its disappearance only proves a
    /// deletion once the canonical row was confirmed before.
    private func preliminaryCloseReason(for instance: CareActivityInstance) -> PartnerPushAckReason? {
        let eventID = instance.attributes.eventID
        guard !knownRemoteEvents.contains(eventID), !backend.hasSeenRemoteEvent(eventID) else {
            return .eventMissing
        }
        if let end = instance.content.end {
            return end.addingTimeInterval(Self.finishedCardLifetime) > Date() ? nil : .summaryExpired
        }
        // Stale is freshness, not removal: a fresh preliminary card survives it.
        return instance.isRunning ? nil : .endedWithoutEvent
    }

    private func knownCloseReason(for instance: CareActivityInstance, target: Desired) -> PartnerPushAckReason? {
        let eventID = instance.attributes.eventID
        guard target.attributes.babyID == instance.attributes.babyID else { return .mismatch }
        if target.content.pending != true, knownRemoteEvents.insert(eventID).inserted {
            backend.rememberRemoteEvent(eventID)
        }
        guard instance.status == .ended else { return nil }
        guard let end = target.content.end ?? instance.content.end else { return .systemEnded }
        return finalCardDeadline(eventID: eventID, end: end) > Date() ? nil : .summaryExpired
    }

    private func hasRemoteEnd(_ eventID: UUID) -> Bool {
        remoteFinishedEvents.contains(eventID) || backend.hasSeenRemoteEnd(eventID)
    }

    /// The finished summary stays for 30 seconds from the event's end. A pending
    /// overlay end is a just-confirmed stop: the fetched end can be older than
    /// the stop that confirmed it, so the summary counts from now instead of
    /// being dismissed immediately; the canonical import keeps the end date.
    private func finalCardDeadline(eventID: UUID, end: Date) -> Date {
        guard pendingPartnerEventIDs.contains(eventID) else {
            return end.addingTimeInterval(Self.finishedCardLifetime)
        }
        return max(end, Date()).addingTimeInterval(Self.finishedCardLifetime)
    }

    private func canApply(_ target: Desired, to instance: CareActivityInstance) -> Bool {
        guard instance.attributes.partnerPush == true, instance.status != .stale,
              let known = instance.content.modifiedAt else { return true }
        // The relay serializes the same committed Date at millisecond precision.
        return target.modifiedAt.timeIntervalSince(known) >= -0.001
    }

    private func displayContent(_ target: Desired, for instance: CareActivityInstance)
        -> CareActivityAttributes.ContentState
    {
        guard instance.attributes.partnerPush == true else { return target.content }
        // The pending flag follows the desired state: it stays true while the
        // overlay is pending and clears when the canonical row supersedes it.
        var content = target.content
        content.babyName = partnerName(for: instance)
        content.modifiedAt = target.modifiedAt
        return content
    }

    private func partnerName(for instance: CareActivityInstance) -> String {
        partnerDiaryNames.partnerCardName(babyID: instance.attributes.babyID) ?? ""
    }
}

/// ActivityKit owns the lifetime (at most eight hours). An ended activity can be restored on
/// foreground entry while its persisted care event is still running. Explicit dismissals observed
/// by this process are retained across launches as a presentation preference.
@MainActor
final class SystemCareActivityBackend: CareActivityBackend {
    private let defaults: UserDefaults
    private let dismissalKey = "careActivity.dismissedEventIDs"
    private let remoteEventsKey = "careActivity.confirmedRemoteEvents"
    private let remoteEndsKey = "careActivity.remoteEndedEventIDs"
    private var observations: [String: Task<Void, Never>] = [:]
    private var observedActivities: [String: Activity<CareActivityAttributes>] = [:]
    private var endedIDs = Set<String>()
    /// Bumped whenever a card's mirrored pending state changes: a new active
    /// mirror, an end, or a deletion retiring the previous mirror. The
    /// coordinator compares this counter to refresh the pending overlay.
    private(set) var pendingMirrorGenerations = 0
    /// Partner card states already written to the marker cache; a fresh instance
    /// writes the current cards once, later only real state changes touch the disk.
    private var partnerCardActive: [UUID: Bool] = [:]
    /// The last card state mirrored into the pending event cache per event.
    private var partnerCardMirrors: [UUID: CareEvent] = [:]

    var enabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    var dismissedEventIDs: Set<UUID> {
        Set((defaults.stringArray(forKey: dismissalKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for activity in Activity<CareActivityAttributes>.activities {
            observe(activity)
        }
    }

    func hasSeenRemoteEvent(_ eventID: UUID) -> Bool {
        (defaults.stringArray(forKey: remoteEventsKey) ?? []).contains(eventID.uuidString)
    }

    func rememberRemoteEvent(_ eventID: UUID) {
        remember(eventID, under: remoteEventsKey)
    }

    func hasSeenRemoteEnd(_ eventID: UUID) -> Bool {
        (defaults.stringArray(forKey: remoteEndsKey) ?? []).contains(eventID.uuidString)
    }

    func rememberRemoteEnd(_ eventID: UUID) {
        remember(eventID, under: remoteEndsKey)
    }

    func hasConfirmedDeletion(_ eventID: UUID) -> Bool {
        PartnerPendingEventStore.isTombstoned(eventID)
    }

    private func remember(_ eventID: UUID, under key: String) {
        var ids = defaults.stringArray(forKey: key) ?? []
        guard !ids.contains(eventID.uuidString) else { return }
        ids.append(eventID.uuidString)
        defaults.set(Array(ids.suffix(256)), forKey: key)
    }

    func instances() -> [CareActivityInstance] {
        for activity in Activity<CareActivityAttributes>.activities {
            observe(activity)
        }
        let instances: [CareActivityInstance] = Array(observedActivities.values).compactMap { activity in
            if activity.activityState == .ended {
                endedIDs.insert(activity.id)
            }
            if activity.activityState == .dismissed, !endedIDs.contains(activity.id) {
                rememberDismissal(activity.attributes.eventID)
            }
            if activity.activityState == .dismissed {
                observations.removeValue(forKey: activity.id)?.cancel()
                observedActivities.removeValue(forKey: activity.id)
                return nil
            }
            let status: CareActivityInstance.Status = switch activity.activityState {
            case .active: .active
            case .stale: .stale
            case .ended: .ended
            case .dismissed: .dismissed
            // Newer systems can return .pending; keep it rather than starting a duplicate.
            default: .active
            }
            return CareActivityInstance(id: activity.id, attributes: activity.attributes,
                                        content: activity.content.state, status: status)
        }
        syncPartnerTimerCache(instances)
        return instances
    }

    /// Mirrors partner cards into the shared marker cache, covering starts whose
    /// alert push never reached the notification service extension. The full card
    /// state also feeds the pending event cache, so the diary shows the timer
    /// before its CloudKit import, and a boundary transition records its delivery
    /// marker so the later import does not notify about it again.
    private func syncPartnerTimerCache(_ instances: [CareActivityInstance]) {
        for instance in instances where instance.attributes.partnerPush == true {
            let eventID = instance.attributes.eventID
            let active = instance.content.end == nil && instance.content.deleted != true
            // An expired card alone cannot re-create the pending data that
            // would let reconciliation revive it.
            if active, instance.status == .stale {
                continue
            }
            if partnerCardActive[eventID] != active {
                partnerCardActive[eventID] = active
                if !active {
                    PartnerPushDelivery.forgetPartnerTimer(eventID: eventID)
                }
            }
            // The marker follows the accepted pending state: a stale card snapshot
            // the cache rejected must not re-block local starts.
            let acceptedPending = mirrorPartnerPendingEvent(instance, eventID: eventID)
            if active, acceptedPending {
                PartnerPushDelivery.rememberPartnerTimer(diaryID: instance.attributes.babyID, eventID: eventID,
                                                         kind: instance.content.kind.rawValue)
            }
        }
    }

    /// A deleted card removes the mirrored pending event; a changed card state
    /// rewrites it. Only a real boundary transition records its delivery marker;
    /// edits within the same state stay silent so the import keeps its regular
    /// notification path. Returns true only when an active card state was written
    /// into the pending cache.
    private func mirrorPartnerPendingEvent(_ instance: CareActivityInstance, eventID: UUID) -> Bool {
        if instance.content.deleted == true {
            // The cleanup must not depend on a mirror from this session: after a
            // restart only the card knows the event was deleted.
            if partnerCardMirrors.removeValue(forKey: eventID) != nil {
                pendingMirrorGenerations += 1
            }
            // A deleted card is a terminal deletion: the tombstone keeps a late
            // push or card snapshot from resurrecting the event.
            PartnerPendingEventStore.confirmDeleted(eventID: eventID)
            PartnerPushDelivery.record(PartnerPushDelivery.identifier(eventID: eventID, transition: "ended"))
            return false
        }

        let mirror = mirroredPendingEvent(instance)
        let previous = partnerCardMirrors[eventID]
        guard previous != mirror else { return false }
        partnerCardMirrors[eventID] = mirror
        pendingMirrorGenerations += 1
        let accepted = PartnerPendingEventStore.upsert(PartnerPendingEvent.from(mirror))
        let transition: String? = if let previous {
            switch (previous.end == nil, mirror.end == nil) {
            case (true, false): "ended"
            case (false, true): "created"
            default: nil
            }
        } else {
            mirror.end == nil ? "created" : "ended"
        }
        if let transition {
            PartnerPushDelivery.record(PartnerPushDelivery.identifier(eventID: eventID, transition: transition))
        }
        return accepted && mirror.end == nil
    }

    /// The card's authoritative fields as a domain event for the pending cache.
    /// The construction is deterministic, so an unchanged card does not rewrite
    /// the mirrored file.
    private func mirroredPendingEvent(_ instance: CareActivityInstance) -> CareEvent {
        let start = instance.content.start
        return CareEvent(id: instance.attributes.eventID, babyID: instance.attributes.babyID,
                         kind: instance.content.kind, start: start, end: instance.content.end,
                         createdAt: start, modifiedAt: instance.content.modifiedAt ?? start,
                         side: instance.content.side ?? .left,
                         sideStartedAt: instance.content.sideStartedAt,
                         leftSeconds: instance.content.leftSeconds ?? 0,
                         rightSeconds: instance.content.rightSeconds ?? 0)
    }

    func request(attributes: CareActivityAttributes, content: CareActivityAttributes.ContentState) async throws {
        let activity = try Activity.request(attributes: attributes,
                                            content: ActivityContent(state: content, staleDate: nil), pushType: nil)
        observe(activity)
    }

    func update(id: String, content: CareActivityAttributes.ContentState) async {
        guard let activity = observedActivities[id] else { return }
        let staleDate = content.pending == true ? activity.content.staleDate : nil
        await activity.update(ActivityContent(state: content, staleDate: staleDate))
    }

    func updatePartnerName(id: String, name: String) async {
        guard let activity = observedActivities[id] else { return }
        // Read ActivityKit's current content, not the possibly older imported event.
        let current = activity.content
        var state = current.state.withoutRelayDelivery
        state.babyName = name
        await activity.update(ActivityContent(state: state, staleDate: current.staleDate,
                                              relevanceScore: current.relevanceScore))
    }

    func end(id: String) async {
        await end(id: id, reason: .unspecified)
    }

    func end(id: String, reason: PartnerPushAckReason) async {
        // Stop observing before ending: the app's own immediate dismissal is not a user dismissal.
        observations.removeValue(forKey: id)?.cancel()
        endedIDs.insert(id)
        guard let activity = observedActivities.removeValue(forKey: id) else { return }
        if activity.attributes.partnerPush == true {
            PartnerActivityCloseCauses.record(reason, for: id)
        }
        await activity.end(nil, dismissalPolicy: .immediate)
    }

    func finish(id: String, content: CareActivityAttributes.ContentState, dismissalDate: Date) async {
        guard let activity = observedActivities[id] else { return }
        // Keep tracking the ended activity so a later deletion or access loss can remove it.
        endedIDs.insert(id)
        await activity.end(ActivityContent(state: content, staleDate: nil), dismissalPolicy: .after(dismissalDate))
    }

    private func observe(_ activity: Activity<CareActivityAttributes>) {
        guard activity.activityState != .dismissed,
              observedActivities[activity.id] == nil, !endedIDs.contains(activity.id) else { return }
        observedActivities[activity.id] = activity
        observations[activity.id] = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if state == .ended {
                    self?.endedIDs.insert(activity.id)
                }
                if state == .ended || state == .dismissed, activity.attributes.partnerPush == true,
                   activity.content.state.end != nil || activity.content.state.deleted == true
                {
                    self?.rememberRemoteEnd(activity.attributes.eventID)
                }
                if state == .dismissed {
                    if self?.endedIDs.contains(activity.id) == false {
                        self?.rememberDismissal(activity.attributes.eventID)
                    }
                    self?.observations.removeValue(forKey: activity.id)
                    self?.observedActivities.removeValue(forKey: activity.id)
                    return
                }
            }
        }
    }

    private func rememberDismissal(_ eventID: UUID) {
        var ids = dismissedEventIDs
        guard ids.insert(eventID).inserted else { return }
        defaults.set(ids.map(\.uuidString).sorted(), forKey: dismissalKey)
    }
}
