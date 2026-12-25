@preconcurrency import ActivityKit
import Foundation
import UserNotifications

@MainActor
final class PartnerPushClient {
    static let shared = PartnerPushConfiguration.current.map { _ in PartnerPushClient() }

    private let worker: PartnerPushWorker
    private var deviceToken: String?
    private var pushToStartToken: String?
    private var snapshot: PartnerPushWorker.Snapshot?
    private var cachedMemberships = PartnerPushWorker.lastKnownMemberships()
    private var recovering = false
    private var activityChanged: (() -> Void)?
    private var dismissActivity: ((String) -> Void)?
    private var observations: [String: Task<Void, Never>] = [:]
    private var stateObservations: [String: Task<Void, Never>] = [:]
    private var contentObservations: [String: Task<Void, Never>] = [:]
    private var observedActivities: [String: Activity<CareActivityAttributes>] = [:]
    private var startObservers: [Task<Void, Never>] = []
    private var reportedTokens: [String: ReportedToken] = [:]
    private var allowedDiaries: Set<UUID>?
    weak var pendingFallbackNotifier: PartnerEventNotifier?
    private var relayUpdate: Task<Void, Never>?
    /// Cards asked to dismiss whose actual ActivityKit state has not landed yet.
    private var dismissing: Set<String> = []
    /// Pending account-change decision: armed by the raw signal, resolved only
    /// by a verified account check.
    private var pendingAccountChange: PartnerAccountChangeExpectation?
    /// Armed card → the installation account its observations belong to. The
    /// ack actor records them only while this scope still matches, and the
    /// flush re-checks it, so a replaced installation cannot adopt them.
    private var armedAckAccounts: [String: String] = [:]
    /// Armed cards whose original scope cannot be proven: their observations
    /// are never recorded.
    private var unconfirmableAckActivityIDs: Set<String> = []

    private struct ReportedToken: Equatable {
        let account: String
        let token: String
    }

    private init() {
        guard let worker = PartnerPushWorker.shared else { preconditionFailure("Missing partner push configuration") }
        self.worker = worker
        pushToStartToken = Activity<CareActivityAttributes>.pushToStartToken.map(Self.hex)
    }

    func startObserving(activityChanged: @escaping () -> Void, dismissActivity: @escaping (String) -> Void) {
        self.activityChanged = activityChanged
        self.dismissActivity = dismissActivity
        guard startObservers.isEmpty else { return }
        for activity in Activity<CareActivityAttributes>.activities {
            observe(activity)
        }
        // A card that already exists at launch must load the diary and report its
        // token too; activityUpdates only fires for cards started after observing.
        if Activity<CareActivityAttributes>.activities.contains(where: { $0.attributes.partnerPush == true }) {
            activityChanged()
        }
        startObservers = [
            Task {
                for await token in Activity<CareActivityAttributes>.pushToStartTokenUpdates {
                    pushToStartToken = Self.hex(token)
                    publish()
                }
            },
            Task {
                for await activity in Activity<CareActivityAttributes>.activityUpdates {
                    observe(activity)
                    activityChanged()
                    if activity.attributes.partnerPush == true, activity.content.state.relayDeliveryID == nil {
                        PartnerPushAcknowledgements.submit()
                    }
                }
            },
            Task {
                for await _ in ActivityAuthorizationInfo().activityEnablementUpdates {
                    publish()
                }
            },
        ]
        Task.detached { PartnerPushDelivery.prune() }
    }

    func updateDeviceToken(_ data: Data) {
        deviceToken = Self.hex(data)
        publish()
    }

    func update(cloudEnabled: Bool, visibleDiaries: Set<UUID>, memberships: [UUID: PartnerPushMembership],
                preferences: PartnerPushWorker.Preferences)
    {
        let lastMemberships = snapshot?.memberships ?? [:]
        let known = cloudEnabled ? lastMemberships.filter { visibleDiaries.contains($0.key) } : [:]
        // An owner membership the fresh fetch no longer reports is dropped,
        // not retained: republishing its stale roster would resurrect guests
        // another owner device just removed. Guest retention is harmless.
        let retained = known.filter { id, membership in
            membership.roster == nil || memberships[id] != nil
        }
        let resolved = retained.merging(memberships) { _, current in current }
        if cloudEnabled {
            // The same owner-retention rule applies to the last known
            // registrations: a dropped membership must not resurface from it.
            let cached = cachedMemberships.filter { id, membership in
                visibleDiaries.contains(id) && (membership.roster == nil || memberships[id] != nil)
            }
            cachedMemberships = cached.merging(resolved) { _, current in current }
        } else {
            cachedMemberships.removeAll()
        }
        snapshot = .init(cloudEnabled: cloudEnabled, visibleDiaries: visibleDiaries, memberships: resolved,
                         preferences: preferences)
        publish()
    }

    /// Replaces the relay's stored roster with an owner-only one, serialized
    /// with snapshot updates so a concurrent registration cannot race it.
    /// Failures are queued durably and retried by the worker.
    func revokePartnerRoster(diary: PartnerPushDiary, sourceModifiedAt: Int64? = nil) async {
        await submit { [worker] in
            await worker.revokePartnerRoster(diary: diary, sourceModifiedAt: sourceModifiedAt)
        }.value
    }

    func verifyDeletionProtocol() async throws {
        try await worker.verifyDeletionProtocol()
    }

    func deletionRegistration(
        for diary: PartnerPushDiary, account: String, operationID: UUID
    ) async throws -> DiaryDeletionJournal.RelayRegistration? {
        try await worker.deletionRegistration(for: diary, account: account, operationID: operationID)
    }

    @discardableResult
    func completeDeletionRegistration(
        for diary: PartnerPushDiary, account: String, captured: DiaryDeletionJournal.RelayRegistration
    ) async throws -> PartnerPushWorker.DeletionRegistrationOutcome {
        try await worker.completeDeletionRegistration(for: diary, account: account, captured: captured)
    }

    func acknowledgeDeletionRegistration(
        for diary: PartnerPushDiary, account: String, captured: DiaryDeletionJournal.RelayRegistration,
        outcome: PartnerPushWorker.DeletionRegistrationOutcome
    ) async throws {
        try await worker.acknowledgeDeletionRegistration(for: diary, account: account, captured: captured,
                                                         outcome: outcome)
    }

    func deletionRoster(for diary: PartnerPushDiary, account: String) async throws -> (Int64, URL) {
        try await worker.deletionRoster(for: diary, account: account)
    }

    func completeDeletionRoster(
        for diary: PartnerPushDiary, account: String, issuedAt: Int64, endpoint: URL
    ) async throws {
        try await worker.completeDeletionRoster(for: diary, account: account, issuedAt: issuedAt, endpoint: endpoint)
    }

    /// The raw signal drops account-bound state immediately but does not close
    /// cards: the decision waits for a verified comparison in
    /// `accountCheckResolved`. Bindings are captured per card before the
    /// memberships drop; a repeated signal keeps the original binding.
    func accountDidChange(previousVerifiedAccount: String?) {
        Task {
            await PartnerPushAcknowledgements.shared?.accountDidChange()
            PartnerPushAcknowledgements.submit()
        }
        let fresh = PartnerAccountChangeExpectation(
            activityIDs: Set(Activity<CareActivityAttributes>.activities
                .filter { $0.attributes.partnerPush == true }.map(\.id)),
            activityAccounts: armedAccountBindings(previousVerifiedAccount: previousVerifiedAccount)
        )
        let merged = pendingAccountChange?.merging(fresh) ?? fresh
        pendingAccountChange = merged
        // The ack scope of an armed card is fixed once: a repeated signal
        // keeps the original binding, and an unprovable scope stays
        // unprovable.
        for id in merged.activityIDs where armedAckAccounts[id] == nil {
            if let account = merged.activityAccounts[id] {
                armedAckAccounts[id] = account
            } else {
                unconfirmableAckActivityIDs.insert(id)
            }
        }
        cachedMemberships.removeAll()
        snapshot?.memberships.removeAll()
        removePendingFallbacks(excluding: [])
        publish()
        accessDidChange()
    }

    /// A completed verified check resolves the decision. A card provably bound
    /// to another account closes through `dismiss` (cause `account_changed`,
    /// observation kept for the lifecycle ack); its acks still carry the
    /// original scope, so they flush only under the installation they belong
    /// to. An unknown binding and a matching account close nothing; a
    /// temporary failure notifies nothing and keeps the decision for the next
    /// check.
    func accountCheckResolved(outcome: PartnerAccountCheckOutcome) {
        guard let pending = pendingAccountChange else { return }
        pendingAccountChange = nil
        let closing = pending.cardsToClose(after: outcome)
        guard !closing.isEmpty else { return }
        let armedCards = Activity<CareActivityAttributes>.activities.filter {
            $0.attributes.partnerPush == true && closing.contains($0.id)
        }
        for activity in armedCards {
            dismiss(activity, reason: .accountChanged)
        }
    }

    /// Per-card bindings captured before the memberships drop: the card's
    /// reported token, its diary membership, then the last verified identity
    /// or installation registration.
    private func armedAccountBindings(previousVerifiedAccount: String?) -> [String: String] {
        let installationAccount = (try? PartnerPushIdentity.load())?.account
        var bindings: [String: String] = [:]
        for activity in Activity<CareActivityAttributes>.activities where activity.attributes.partnerPush == true {
            let diaryID = activity.attributes.babyID
            if let account = reportedTokens[activity.id]?.account
                ?? snapshot?.memberships[diaryID]?.account ?? cachedMemberships[diaryID]?.account
                ?? previousVerifiedAccount ?? installationAccount
            {
                bindings[activity.id] = account
            }
        }
        return bindings
    }

    func accessDidChange() {
        submit { [worker] in await worker.recheckAccess() }
    }

    func prepare(_ mutation: PartnerPushMutation, diaryID: UUID, membership: PartnerPushMembership?,
                 invitedAuthor: String?, originalAuthor: String?) -> (url: URL, author: String)?
    {
        let known = membership ?? snapshot?.memberships[diaryID] ?? cachedMemberships[diaryID]
        guard let account = known?.account ?? invitedAuthor else { return nil }
        let author = PartnerPushOutbox.transactionAuthor(originalAuthor, mutationID: mutation.mutationID)
        let entry = PartnerPushOutbox.Entry(diaryID: diaryID, diary: known?.diary, account: account,
                                            mutation: mutation, transactionAuthor: author)
        guard let url = PartnerPushOutbox.shared.prepare(entry) else { return nil }
        return (url, author)
    }

    func commit(_ prepared: URL) {
        PartnerPushOutbox.shared.promote(prepared)
        Task { await worker.kick() }
    }

    func recover(using reader: DiaryReader) {
        guard !recovering else { return }
        recovering = true
        Task { [weak self] in
            defer { self?.recovering = false }
            let outbox = PartnerPushOutbox.shared
            let prepared = await Task.detached { outbox.pendingCommits() }.value
            guard !prepared.isEmpty,
                  let committed = try? await reader
                      .committedPartnerTransactions(prepared.compactMap(\.1.transactionAuthor)) else { return }
            for (url, entry) in prepared {
                if let author = entry.transactionAuthor, committed.contains(author) {
                    outbox.promote(url)
                }
            }
            await self?.worker.kick()
        }
    }

    private func publish() {
        guard var snapshot else { return }
        snapshot.preferences.suppressActivities = !ActivityAuthorizationInfo().areActivitiesEnabled
        snapshot.preferences.alertLanguage = AppLocalizationIdentity.partnerAlertLanguage
        if !snapshot.preferences.kinds.isEmpty {
            snapshot.preferences.deviceToken = deviceToken
        }
        if !snapshot.preferences.suppressActivities,
           snapshot.preferences.kinds.contains(where: { $0 == .sleep || $0 == .breast })
        {
            snapshot.preferences.pushToStartToken = pushToStartToken
        }

        submit { [worker, snapshot] in await worker.update(snapshot) }
        let currentDiaries = snapshot.visibleDiaries
        if allowedDiaries != currentDiaries {
            allowedDiaries = currentDiaries
            removePendingFallbacks(excluding: currentDiaries)
        }
        for activity in Activity<CareActivityAttributes>.activities where activity.attributes.partnerPush == true {
            if let reason = disallowReason(for: activity, snapshot: snapshot) {
                dismiss(activity, reason: reason)
            } else {
                observe(activity)
                if let token = activity.pushToken {
                    report(activity, token: Self.hex(token))
                }
            }
        }
    }

    private func allows(_ activity: Activity<CareActivityAttributes>, snapshot: PartnerPushWorker.Snapshot) -> Bool {
        disallowReason(for: activity, snapshot: snapshot) == nil
    }

    /// The first unmet condition for keeping a card, or `nil`. The concrete
    /// reason feeds the lifecycle ack once ActivityKit reports the dismissal.
    private func disallowReason(for activity: Activity<CareActivityAttributes>,
                                snapshot: PartnerPushWorker.Snapshot) -> PartnerPushAckReason?
    {
        let diaryID = activity.attributes.babyID
        if !snapshot.cloudEnabled {
            return .cloudDisabled
        }
        if !snapshot.visibleDiaries.contains(diaryID) {
            return .diaryHidden
        }
        if !ActivityAuthorizationInfo().areActivitiesEnabled {
            return .activitiesDisabled
        }
        if !snapshot.preferences.kinds.contains(activity.content.state.kind) {
            return .kindDisabled
        }
        guard let account = snapshot.memberships[diaryID]?.account else { return nil }
        if let reported = reportedTokens[activity.id], reported.account != account {
            return .accountMismatch
        }
        return nil
    }

    private func removePendingFallbacks(excluding diaries: Set<UUID>) {
        if let pendingFallbackNotifier {
            pendingFallbackNotifier.removePendingFallbacks(excluding: diaries)
            return
        }
        Task {
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            let invalid = pending.filter {
                guard $0.identifier.hasPrefix("partner."),
                      let diaryID = PartnerEventNotification.route(from: $0)?.babyID else { return false }
                return !diaries.contains(diaryID)
            }
            center.removePendingNotificationRequests(withIdentifiers: invalid.map(\.identifier))
        }
    }

    @discardableResult
    private func submit(_ change: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        // Preserve the order of push token and preference changes across actor hops.
        let previous = relayUpdate
        let task = Task {
            await previous?.value
            await change()
        }
        relayUpdate = task
        return task
    }

    private func observe(_ activity: Activity<CareActivityAttributes>) {
        guard activity.attributes.partnerPush == true else { return }
        let state = activity.activityState
        guard stateObservations[activity.id] == nil else { return }
        recordAcknowledgements(for: activity, content: activity.content.state, state: state)
        guard state != .dismissed else {
            // The card is already gone; drop stale dismissal bookkeeping and
            // any relay token it may still hold.
            report(activity, token: "")
            dismissing.remove(activity.id)
            PartnerActivityCloseCauses.remove(activity.id)
            armedAckAccounts.removeValue(forKey: activity.id)
            unconfirmableAckActivityIDs.remove(activity.id)
            return
        }
        observedActivities[activity.id] = activity

        if state != .ended {
            observeToken(for: activity)
        }
        contentObservations[activity.id] = Task {
            for await content in activity.contentUpdates {
                guard !Task.isCancelled else { return }
                recordAcknowledgements(for: activity, content: content.state)
            }
        }
        stateObservations[activity.id] = Task {
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled else { return }
                activityStateChanged(state, for: activity)
                if state == .dismissed {
                    return
                }
            }
            if !Task.isCancelled {
                recordAcknowledgements(for: activity, content: activity.content.state, state: activity.activityState)
                stopObserving(activity)
            }
        }
    }

    private func observeToken(for activity: Activity<CareActivityAttributes>) {
        if let token = activity.pushToken {
            report(activity, token: Self.hex(token))
        }
        observations[activity.id] = Task {
            for await token in activity.pushTokenUpdates {
                report(activity, token: Self.hex(token))
            }
        }
    }

    private func activityStateChanged(_ state: ActivityState, for activity: Activity<CareActivityAttributes>) {
        recordAcknowledgements(for: activity, content: activity.content.state, state: state)
        switch state {
        case .dismissed:
            stopObserving(activity)
            activityChanged?()
        case .ended:
            observations.removeValue(forKey: activity.id)?.cancel()
            report(activity, token: "")
            activityChanged?()
        case .stale:
            activityChanged?()
        default:
            break
        }
    }

    func refreshActivityAcknowledgements() {
        let activities = Activity<CareActivityAttributes>.activities
        let liveIDs = Set(activities.map(\.id))
        for activity in observedActivities.values where !liveIDs.contains(activity.id) {
            recordAcknowledgements(for: activity, content: activity.content.state, state: activity.activityState)
            stopObserving(activity)
        }
        for activity in activities where activity.attributes.partnerPush == true {
            if observedActivities[activity.id] != nil {
                recordAcknowledgements(for: activity, content: activity.content.state, state: activity.activityState)
            } else {
                observe(activity)
            }
        }
    }

    private func recordAcknowledgements(for activity: Activity<CareActivityAttributes>,
                                        content: CareActivityAttributes.ContentState, state: ActivityState? = nil)
    {
        // An armed card without a provable scope records nothing: the relay
        // keeps causes only with the installation of its own account.
        guard !unconfirmableAckActivityIDs.contains(activity.id) else { return }
        let accountScope = armedAckAccounts[activity.id]
        let attributes = activity.attributes
        let date = Date()
        var acks: [PartnerPushAck] = []
        if let delivery = content.relayDeliveryID.flatMap(UUID.init(uuidString:)),
           let transition = content.relayTransition.flatMap(PartnerPushAck.Transition.init(rawValue:)),
           let ack = PartnerPushAck(eventID: attributes.eventID, diaryID: attributes.babyID,
                                    stage: .activityContent, transition: transition, observedAt: date,
                                    deliveryID: delivery, activityID: activity.id)
        {
            acks.append(ack)
        }
        let terminal: (PartnerPushAck.Stage, PartnerPushAck.Transition)? = switch state {
        case .ended: (.activityEnded, .ended)
        case .dismissed: (.activityDismissed, .ended)
        case .stale: (.activityStale, .updated)
        default: nil
        }
        if let (stage, transition) = terminal,
           let ack = PartnerPushAck(eventID: attributes.eventID, diaryID: attributes.babyID,
                                    stage: stage, transition: transition, observedAt: date, activityID: activity.id,
                                    reason: terminalReason(stage, for: activity, content: content))
        {
            acks.append(ack)
        }
        if !acks.isEmpty {
            PartnerPushAcknowledgements.submit(acks, accountScope: accountScope)
        }
    }

    /// ActivityKit reports only the resulting state, not the cause. A reason the
    /// app recorded before closing the card wins; otherwise the card's own end
    /// content or a removal mark names a regular finish, and anything else is an
    /// external dismissal by the user or the system. `stale` carries no reason.
    private func terminalReason(_ stage: PartnerPushAck.Stage,
                                for activity: Activity<CareActivityAttributes>,
                                content: CareActivityAttributes.ContentState) -> PartnerPushAckReason?
    {
        guard stage != .activityStale else { return nil }
        if let reason = PartnerActivityCloseCauses.reason(for: activity.id) {
            return reason
        }
        if content.end != nil {
            return .finished
        }
        if content.removed == true || content.deleted == true {
            return .removed
        }
        return .external
    }

    /// Publish-side refusal: form the ack for the current state first, then
    /// record the concrete cause and ask for the dismissal, keeping the
    /// observation alive so the actual ActivityKit state lands in a lifecycle
    /// ack with that cause.
    private func dismiss(_ activity: Activity<CareActivityAttributes>, reason: PartnerPushAckReason) {
        guard dismissing.insert(activity.id).inserted else { return }
        let state = activity.activityState
        recordAcknowledgements(for: activity, content: activity.content.state, state: state)
        guard state != .dismissed else {
            // The card is already gone: the formed ack is final, nothing to dismiss.
            report(activity, token: "")
            dismissing.remove(activity.id)
            PartnerActivityCloseCauses.remove(activity.id)
            armedAckAccounts.removeValue(forKey: activity.id)
            unconfirmableAckActivityIDs.remove(activity.id)
            return
        }
        PartnerActivityCloseCauses.record(reason, for: activity.id)
        report(activity, token: "")
        dismissActivity?(activity.id)
    }

    private func stopObserving(_ activity: Activity<CareActivityAttributes>) {
        observations.removeValue(forKey: activity.id)?.cancel()
        stateObservations.removeValue(forKey: activity.id)?.cancel()
        contentObservations.removeValue(forKey: activity.id)?.cancel()
        observedActivities.removeValue(forKey: activity.id)
        report(activity, token: "")
        // The final state's ack was already formed; drop the dismissal
        // bookkeeping together with the observation.
        dismissing.remove(activity.id)
        PartnerActivityCloseCauses.remove(activity.id)
        armedAckAccounts.removeValue(forKey: activity.id)
        unconfirmableAckActivityIDs.remove(activity.id)
    }

    private func report(_ activity: Activity<CareActivityAttributes>, token: String) {
        if !token.isEmpty {
            // A dismissing card is already closing under its own binding: a
            // republish must never re-report its token under another account.
            guard !Task.isCancelled, activity.activityState != .ended, activity.activityState != .dismissed,
                  !dismissing.contains(activity.id),
                  let snapshot, allows(activity, snapshot: snapshot) else { return }
        } else if reportedTokens[activity.id] == nil {
            return
        }
        let diaryID = activity.attributes.babyID
        var account = reportedTokens[activity.id]?.account ?? snapshot?.memberships[diaryID]?
            .account ?? cachedMemberships[diaryID]?.account
        if unconfirmableAckActivityIDs.contains(activity.id) {
            // Without a provable original scope the card never adopts a fresh
            // roster account; only its known binding may still be
            // unregistered. A repeated signal does not lift this.
            guard token.isEmpty, let account else { return }
        } else if let scoped = armedAckAccounts[activity.id] {
            // Before the decision resolves, an armed card reports only under
            // its original binding; a fresh roster under another account must
            // not adopt its token.
            guard account == nil || account == scoped else { return }
            account = account ?? scoped
        }
        guard let account else { return }
        let report = ReportedToken(account: account, token: token)
        guard reportedTokens[activity.id] != report else { return }
        if !token.isEmpty, reportedTokens[activity.id] == nil {
            PartnerPushDelivery.record(PartnerPushDelivery.identifier(eventID: activity.attributes.eventID,
                                                                      transition: "created"))
        }
        reportedTokens[activity.id] = token.isEmpty ? nil : report

        let payload = PartnerPushWorker.ActivityToken(eventID: activity.attributes.eventID.uuidString.lowercased(),
                                                      activityID: activity.id,
                                                      startID: activity.attributes.relayStartID,
                                                      pushToken: token)
        submit { [worker] in await worker.updateActivity(diaryID: diaryID, account: account, token: payload) }
    }

    private nonisolated static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
