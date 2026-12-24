@testable import Malysh
import UserNotifications
import XCTest

@MainActor
final class PartnerEventNotifierTests: XCTestCase {
    private let family = FamilySnapshot(isOwner: false, members: [
        .init(id: "owner", name: "Папа", role: "Папа", acceptance: .accepted, isCurrentUser: false, isOwner: true),
        .init(id: "user-me", name: "Мама", role: "Мама", acceptance: .accepted, isCurrentUser: true),
    ])
    private let babyID = UUID()
    private let start = Date()
    private let origin = DiaryRecord.EventOrigin(creator: "record-owner", zoneOwner: "record-owner")

    func testDeliveredRelayFallbackSummaryObservesItsOwnEventsOnly() throws {
        let first = UUID()
        let second = UUID()
        let firstID = PartnerPushDelivery.identifier(eventID: first, transition: "created")
        let secondID = PartnerPushDelivery.identifier(eventID: second, transition: "ended")
        let generation = UUID()
        let content = UNMutableNotificationContent()
        content.userInfo = [
            PartnerEventNotification.routeKey: WidgetRoute(.today, babyID: babyID).url.absoluteString,
            PartnerEventNotification.fallbackGenerationKey: generation.uuidString,
            PartnerPushDelivery.kindsKey: [firstID: "sleep", secondID: "breast"],
            PartnerPushDelivery.summaryIdentifiersKey: [firstID, secondID, "partner.\(UUID().uuidString).created"],
        ]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        let identifier = "\(firstID).summary"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        let fallback = try XCTUnwrap(PartnerEventNotification.fallback(from: request, at: start))
        XCTAssertEqual(fallback.generation, generation)
        XCTAssertEqual(fallback.acks.map(\.eventID), [first, second].map { $0.uuidString.lowercased() })
        XCTAssertEqual(fallback.acks.map(\.transition), [.created, .ended])
        XCTAssertTrue(fallback.acks.allSatisfy { ack in
            ack.stage == .fallbackDelivered && ack.deliveryID == nil && ack.activityID == nil
                && ack.diaryID == babyID.uuidString.lowercased() && ack.observedAt == PartnerPushAck.milliseconds(start)
        })
        let immediate = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        XCTAssertNil(PartnerEventNotification.fallback(from: immediate, at: start))
    }

    func testRemotePartnerTransitionsAndRoutes() throws {
        let russianPath = try XCTUnwrap(Bundle.main.path(forResource: "ru", ofType: "lproj"))
        let russian = try XCTUnwrap(Bundle(path: russianPath))
        XCTAssertEqual(PartnerEventNotification.localizedText(
            forKey: "notification.partner.father.sleep.started", arguments: nil, bundle: russian
        ), "Папа начал сон")
        for kind in EventKind.allCases {
            var event = CareEvent(babyID: babyID, kind: kind, start: start)
            let creation = try XCTUnwrap(change(event))
            XCTAssertEqual(creation.transition, .created)
            XCTAssertEqual(creation.role, .father)
            if kind == .bottle {
                XCTAssertEqual(creation.notificationText.key,
                               "notification.partner.local.father.bottle.recordedWithVolume")
                XCTAssertEqual(creation.notificationText.arguments, ["60"])
            } else if kind == .sleep {
                XCTAssertEqual(creation.notificationText.key, "notification.partner.father.sleep.started")
            } else if kind == .breast {
                XCTAssertEqual(creation.notificationText.key, "notification.partner.father.breast.started")
            } else {
                XCTAssertEqual(creation.notificationText.key, "notification.partner.father.diaper.changed")
            }
            if kind == .sleep || kind == .breast {
                XCTAssertEqual(creation.route, .init(.activity, babyID: babyID, eventID: event.id))
                let active = event
                event.end = start.addingTimeInterval(4800)
                let ended = try XCTUnwrap(change(event, previous: active))
                XCTAssertEqual(ended.transition, .ended)
                XCTAssertEqual(
                    ended.notificationText.key,
                    "notification.partner.local.father.\(kind == .sleep ? "sleep" : "breast").endedWithHoursMinutes"
                )
                XCTAssertEqual(ended.notificationText.arguments, ["1", "20"])
                XCTAssertEqual(
                    ended.text,
                    "Папа завершил \(kind == .sleep ? "сон" : "кормление грудью") · 1 ч 20 мин"
                )
                XCTAssertEqual(change(event)?.transition, .ended)
            } else {
                XCTAssertEqual(creation.route, .init(.today, babyID: babyID))
            }
        }
    }

    func testEditsAndUnverifiedOrOwnEventsDoNotNotify() {
        let active = CareEvent(babyID: babyID, kind: .sleep, start: start)
        var event = active
        event.note = "Поправка"
        XCTAssertNil(change(event, previous: active))
        event.createdBy = .init(id: "user-me")
        XCTAssertNil(change(event))
        event.createdBy = .init(id: "user-unknown")
        XCTAssertNil(change(event))
        XCTAssertNil(PartnerEventChange.detect(
            previous: nil,
            event: active,
            origin: nil,
            family: family,
            profiles: [:]
        ))
        XCTAssertNil(PartnerEventChange.detect(
            previous: nil,
            event: active,
            origin: origin,
            family: nil,
            profiles: [:]
        ))
    }

    func testBootstrapAndLocalCommitAreNotNotificationCandidates() {
        let event = CareEvent(babyID: babyID, kind: .bottle)
        let upserts: [DiaryRecord] = [.event(event)]
        let generation = UUID()
        let bootstrap = DiaryRead(generation: generation, revision: 1, replacesProjection: true, upserts: upserts,
                                  removals: [], importedEventIDs: [event.id])
        let local = DiaryRead(generation: generation, revision: 0, replacesProjection: false, upserts: upserts,
                              removals: [])
        let remote = DiaryRead(generation: generation, revision: 2, replacesProjection: false, upserts: upserts,
                               removals: [], importedEventIDs: [event.id])
        XCTAssertTrue(bootstrap.partnerEventCandidates.isEmpty)
        XCTAssertTrue(local.partnerEventCandidates.isEmpty)
        XCTAssertEqual(remote.partnerEventCandidates, upserts)
    }

    func testNewDiaryBaselineSurvivesRestartAndOnlyAllowsNewActivity() throws {
        let suite = "PartnerEventNotifierTests.\(babyID)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let notifier = PartnerEventNotifier(defaults: defaults, scheduler: nil)
        notifier.claimDiary(babyID, at: start)

        let restarted = PartnerEventNotifier(defaults: defaults, scheduler: nil)
        let old = CareEvent(babyID: babyID, kind: .sleep, createdAt: start.addingTimeInterval(-60))
        let new = CareEvent(babyID: babyID, kind: .bottle, createdAt: start.addingTimeInterval(60))
        XCTAssertFalse(try restarted.isAfterBaseline(XCTUnwrap(change(old))))
        restarted.claimDiary(babyID, at: start.addingTimeInterval(120))
        XCTAssertTrue(try restarted.isAfterBaseline(XCTUnwrap(change(new))))
        var ended = old
        ended.end = start.addingTimeInterval(60)
        XCTAssertTrue(try restarted.isAfterBaseline(XCTUnwrap(change(ended, previous: old))))
    }

    func testCompletionUsesFinisherInsteadOfCreatorOrLaterEditor() {
        let current = EventAuthor(id: "user-me")
        let partner = EventAuthor(id: "owner")
        var active = CareEvent(babyID: babyID, kind: .sleep, createdBy: current)
        var ended = active
        ended.end = start.addingTimeInterval(60)
        ended.lastEditedBy = partner
        XCTAssertEqual(change(ended, previous: active)?.transition, .ended)
        ended.endedBy = partner
        ended.lastEditedBy = current
        ended.note = "Исправлено после завершения"
        XCTAssertEqual(change(ended, previous: active)?.role, .father)

        active.createdBy = partner
        ended.createdBy = partner
        ended.endedBy = current
        ended.lastEditedBy = partner
        XCTAssertNil(change(ended, previous: active))
    }

    func testAuthorizedBatchCapsDeliveryAndDeduplicatesAcrossServiceInstances() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PartnerEventNotifierTests.\(babyID)"))
        defer { defaults.removePersistentDomain(forName: "PartnerEventNotifierTests.\(babyID)") }
        let scheduler = RecordingScheduler()
        let diaryIDs = [babyID, UUID()]
        let changes = try diaryIDs.flatMap { id in
            try (0 ..< 6).map { index in
                try XCTUnwrap(change(CareEvent(babyID: id, kind: index < 4 ? .sleep : .bottle,
                                               start: start.addingTimeInterval(Double(index)))))
            }
        }
        let notifier = PartnerEventNotifier(defaults: defaults, scheduler: scheduler)
        notifier.publish(changes + changes)
        await notifier.flush()
        XCTAssertEqual(scheduler.requests.count, 8)
        for id in diaryIDs {
            let group = changes.filter { $0.event.babyID == id }
            let requests = scheduler.requests.filter { PartnerEventNotification.route(from: $0)?.babyID == id }
            XCTAssertEqual(requests.count, 4)
            XCTAssertEqual(requests.prefix(3).map(\.identifier), group.prefix(3).map(\.identifier))
            let summary = try XCTUnwrap(requests.last)
            XCTAssertEqual(PartnerEventNotification.route(from: summary), .init(.today, babyID: id))
            XCTAssertEqual(summary.content.title, "Другие события партнёра: 3")
            XCTAssertEqual(summary.content.body, "Ещё события партнёра: 3. Откройте дневник, чтобы посмотреть.")
        }

        let restarted = PartnerEventNotifier(defaults: defaults, scheduler: scheduler)
        restarted.publish(changes)
        await restarted.flush()
        XCTAssertEqual(scheduler.requests.count, 8)
    }

    func testPendingFallbackRefreshesSingleEventTextWithoutChangingItsTrigger() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PartnerEventNotifierTests.\(babyID)"))
        defer { defaults.removePersistentDomain(forName: "PartnerEventNotifierTests.\(babyID)") }
        let scheduler = RecordingScheduler()
        let eventID = UUID()
        let identifier = PartnerPushDelivery.identifier(eventID: eventID, transition: "created")
        let content = UNMutableNotificationContent()
        content.title = "Old title"
        content.body = "Old body"
        let deadline = Date().addingTimeInterval(20)
        content.userInfo = [
            PartnerPushDelivery.kindsKey: [identifier: "bottle"],
            PartnerEventNotification.fallbackBodyKey:
                "notification.partner.local.mother.bottle.recordedWithVolume",
            PartnerEventNotification.fallbackVolumeKey: 120,
            PartnerEventNotification.fallbackDeadlineKey: deadline.timeIntervalSince1970,
        ]
        // The trigger still says 60 seconds, as nextTriggerDate() can recompute it after elapsed time.
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        try await scheduler.add(request)
        let notifier = PartnerEventNotifier(defaults: defaults, scheduler: scheduler)
        notifier.refreshPendingFallback()
        await notifier.flushPendingFallback()
        let pending = await scheduler.pendingRequests()
        let refreshed = try XCTUnwrap(pending.first)
        XCTAssertEqual(refreshed.identifier, identifier)
        XCTAssertEqual(refreshed.content.title, "Событие партнёра")
        XCTAssertEqual(refreshed.content.body, "Мама записала бутылочку · 120 мл")
        let refreshedDeadline = try XCTUnwrap(
            refreshed.content.userInfo[PartnerEventNotification.fallbackDeadlineKey] as? Double
        )
        XCTAssertEqual(refreshedDeadline, deadline.timeIntervalSince1970, accuracy: 0.001)
        let refreshedTrigger = try XCTUnwrap(refreshed.trigger as? UNTimeIntervalNotificationTrigger)
        XCTAssertEqual(refreshedTrigger.timeInterval, deadline.timeIntervalSinceNow, accuracy: 1.5)
        XCTAssertLessThan(refreshedTrigger.timeInterval, 30)
        XCTAssertEqual(scheduler.requests.count, 2)
        notifier.refreshPendingFallback()
        await notifier.flushPendingFallback()
        XCTAssertEqual(scheduler.requests.count, 2)

        // Legacy single-event pending requests have no fallbackBodyKey; refresh them by identifier/kind.
        let legacyScheduler = RecordingScheduler()
        let legacyContent = UNMutableNotificationContent()
        legacyContent.title = "Old title"
        legacyContent.body = "Old body"
        legacyContent.userInfo = [
            PartnerPushDelivery.kindsKey: [identifier: "bottle"],
            PartnerEventNotification.fallbackDeadlineKey: deadline.timeIntervalSince1970,
        ]
        let legacyRequest = UNNotificationRequest(
            identifier: identifier, content: legacyContent,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        )
        try await legacyScheduler.add(legacyRequest)
        let legacyNotifier = PartnerEventNotifier(defaults: defaults, scheduler: legacyScheduler)
        legacyNotifier.refreshPendingFallback()
        await legacyNotifier.flushPendingFallback()
        let legacyPendingRequests = await legacyScheduler.pendingRequests()
        let legacyPending = try XCTUnwrap(legacyPendingRequests.first)
        XCTAssertEqual(legacyPending.identifier, identifier)
        XCTAssertEqual(legacyPending.content.title, "Событие партнёра")
        XCTAssertEqual(legacyPending.content.body, "Добавлена запись о кормлении из бутылочки")

        // A pre-PR pending request has neither deadline nor body key; leave its trigger untouched.
        let prePRScheduler = RecordingScheduler()
        let prePRContent = UNMutableNotificationContent()
        prePRContent.title = "Old title"
        prePRContent.body = "Old body"
        prePRContent.userInfo = [
            PartnerPushDelivery.kindsKey: [identifier: "bottle"],
        ]
        try await prePRScheduler.add(UNNotificationRequest(
            identifier: identifier, content: prePRContent,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        ))
        let prePRNotifier = PartnerEventNotifier(defaults: defaults, scheduler: prePRScheduler)
        prePRNotifier.refreshPendingFallback()
        await prePRNotifier.flushPendingFallback()
        XCTAssertEqual(prePRScheduler.requests.count, 1)
        let prePRPendingRequests = await prePRScheduler.pendingRequests()
        XCTAssertEqual(try XCTUnwrap(prePRPendingRequests.first).content.body, "Old body")

        // Preference filtering rebuilds a pre-PR summary for its remaining events.
        let diaperIdentifier = PartnerPushDelivery.identifier(eventID: UUID(), transition: "created")
        let summaryContent = UNMutableNotificationContent()
        summaryContent.title = "Old summary"
        summaryContent.body = "Old summary body"
        summaryContent.userInfo = [
            PartnerPushDelivery.kindsKey: [identifier: "bottle", diaperIdentifier: "diaper"],
            PartnerPushDelivery.summaryIdentifiersKey: [identifier, diaperIdentifier],
        ]
        let summaryID = "partner.\(UUID().uuidString).summary"
        try await prePRScheduler.add(UNNotificationRequest(
            identifier: summaryID, content: summaryContent,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        ))
        prePRNotifier.setKind(.diaper, enabled: false)
        await prePRNotifier.flushPendingFallback()
        let filteredRequests = await prePRScheduler.pendingRequests()
        XCTAssertEqual(filteredRequests.map(\.identifier), [identifier, summaryID])
        let filteredSummary = try XCTUnwrap(filteredRequests.first { $0.identifier == summaryID })
        XCTAssertEqual(filteredSummary.content.title, "Общий дневник")
        XCTAssertEqual(filteredSummary.content.body, "Новая запись в общем дневнике")
        XCTAssertEqual(
            filteredSummary.content.userInfo[PartnerPushDelivery.kindsKey] as? [String: String],
            [identifier: "bottle"]
        )
        XCTAssertEqual(
            filteredSummary.content.userInfo[PartnerPushDelivery.summaryIdentifiersKey] as? [String],
            [identifier]
        )
        XCTAssertGreaterThan(
            try XCTUnwrap(
                filteredSummary.content.userInfo[PartnerEventNotification.fallbackDeadlineKey] as? Double
            ),
            Date().timeIntervalSince1970
        )

        // Timer fallback refreshes from language-neutral timestamps at delivery.
        let timerScheduler = RecordingScheduler()
        let sleepIdentifier = PartnerPushDelivery.identifier(eventID: UUID(), transition: "ended")
        let timerContent = UNMutableNotificationContent()
        timerContent.title = "Old title"
        timerContent.body = "Old body"
        let timerStart = Date().addingTimeInterval(-5000)
        timerContent.userInfo = [
            PartnerPushDelivery.kindsKey: [sleepIdentifier: "sleep"],
            PartnerEventNotification.fallbackBodyKey:
                "notification.partner.local.mother.sleep.endedWithDuration",
            PartnerEventNotification.fallbackStartKey: timerStart.timeIntervalSince1970,
            PartnerEventNotification.fallbackEndKey: timerStart.addingTimeInterval(4800).timeIntervalSince1970,
            PartnerEventNotification.fallbackDeadlineKey: deadline.timeIntervalSince1970,
        ]
        try await timerScheduler.add(UNNotificationRequest(
            identifier: sleepIdentifier, content: timerContent,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        ))
        let timerNotifier = PartnerEventNotifier(defaults: defaults, scheduler: timerScheduler)
        timerNotifier.refreshPendingFallback()
        await timerNotifier.flushPendingFallback()
        let refreshedTimerRequests = await timerScheduler.pendingRequests()
        let refreshedTimer = try XCTUnwrap(refreshedTimerRequests.first)
        XCTAssertEqual(refreshedTimer.content.title, "Событие партнёра")
        XCTAssertEqual(refreshedTimer.content.body, "Мама завершила сон · 1 ч 20 мин")

        // An expired fallback must not be re-added with a new trigger.
        let expiredScheduler = RecordingScheduler()
        let expiredContent = UNMutableNotificationContent()
        expiredContent.title = "Old title"
        expiredContent.body = "Old body"
        expiredContent.userInfo = [
            PartnerPushDelivery.kindsKey: [identifier: "bottle"],
            PartnerEventNotification.fallbackBodyKey:
                "notification.partner.local.mother.bottle.recordedWithVolume",
            PartnerEventNotification.fallbackVolumeKey: 120,
            PartnerEventNotification.fallbackDeadlineKey: Date().addingTimeInterval(-10).timeIntervalSince1970,
        ]
        try await expiredScheduler.add(UNNotificationRequest(
            identifier: identifier, content: expiredContent,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        ))
        let expiredNotifier = PartnerEventNotifier(defaults: defaults, scheduler: expiredScheduler)
        expiredNotifier.refreshPendingFallback()
        await expiredNotifier.flushPendingFallback()
        XCTAssertEqual(expiredScheduler.requests.count, 1)
        let expiredPendingRequests = await expiredScheduler.pendingRequests()
        let expiredPending = try XCTUnwrap(expiredPendingRequests.first)
        XCTAssertEqual(expiredPending.content.body, "Old body")

        // A preference change during an in-flight localization add must win after it completes.
        let concurrentScheduler = RecordingScheduler()
        let concurrentContent = UNMutableNotificationContent()
        concurrentContent.title = "Old title"
        concurrentContent.body = "Old body"
        concurrentContent.userInfo = [
            PartnerPushDelivery.kindsKey: [identifier: "bottle"],
            PartnerEventNotification.fallbackBodyKey:
                "notification.partner.local.mother.bottle.recordedWithVolume",
            PartnerEventNotification.fallbackVolumeKey: 120,
            PartnerEventNotification.fallbackDeadlineKey: deadline.timeIntervalSince1970,
        ]
        try await concurrentScheduler.add(UNNotificationRequest(
            identifier: identifier, content: concurrentContent,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        ))
        let concurrentNotifier = PartnerEventNotifier(defaults: defaults, scheduler: concurrentScheduler)
        concurrentScheduler.beforeAdd = {
            concurrentNotifier.setEnabled(false)
            await Task.yield()
        }
        concurrentNotifier.refreshPendingFallback()
        await concurrentNotifier.flushPendingFallback()
        let concurrentPending = await concurrentScheduler.pendingRequests()
        XCTAssertTrue(concurrentPending.isEmpty)

        // Access revocation during an in-flight localization add must still remove the replacement.
        let removalScheduler = RecordingScheduler()
        let removalContent = UNMutableNotificationContent()
        removalContent.title = "Old title"
        removalContent.body = "Old body"
        removalContent.userInfo = [
            PartnerEventNotification.routeKey: WidgetRoute(.today, babyID: babyID).url.absoluteString,
            PartnerPushDelivery.kindsKey: [identifier: "bottle"],
            PartnerEventNotification.fallbackBodyKey:
                "notification.partner.local.mother.bottle.recordedWithVolume",
            PartnerEventNotification.fallbackVolumeKey: 120,
            PartnerEventNotification.fallbackDeadlineKey: deadline.timeIntervalSince1970,
        ]
        try await removalScheduler.add(UNNotificationRequest(
            identifier: identifier, content: removalContent,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false)
        ))
        let removalNotifier = PartnerEventNotifier(defaults: defaults, scheduler: removalScheduler)
        removalScheduler.beforeAdd = {
            removalNotifier.removePendingFallbacks(excluding: [])
            await Task.yield()
        }
        removalNotifier.refreshPendingFallback()
        await removalNotifier.flushPendingFallback()
        let removalPending = await removalScheduler.pendingRequests()
        XCTAssertTrue(removalPending.isEmpty)
    }

    private func change(_ event: CareEvent, previous: CareEvent? = nil) -> PartnerEventChange? {
        PartnerEventChange.detect(previous: previous, event: event, origin: origin, family: family,
                                  profiles: ["owner": ParentProfile(name: "Папа", role: .father)])
    }
}

@MainActor
private final class RecordingScheduler: PartnerNotificationScheduling {
    var requests: [UNNotificationRequest] = []
    var beforeAdd: (() async -> Void)?
    private var pending: [UNNotificationRequest] = []

    func authorizationStatus() async -> UNAuthorizationStatus {
        .authorized
    }

    func requestAuthorization(options _: UNAuthorizationOptions) async throws -> Bool {
        true
    }

    func add(_ request: UNNotificationRequest) async throws {
        if let beforeAdd {
            self.beforeAdd = nil
            await beforeAdd()
        }
        requests.append(request)
        pending.removeAll { $0.identifier == request.identifier }
        pending.append(request)
    }

    func pendingRequests() async -> [UNNotificationRequest] {
        pending
    }

    func removePendingRequests(withIdentifiers identifiers: [String]) {
        pending.removeAll { identifiers.contains($0.identifier) }
    }
}
