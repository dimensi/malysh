import AppIntents
import CoreData
import Foundation
@testable import Malysh
import XCTest

@MainActor
final class CareActivityActionTests: XCTestCase {
    // DA/SI/I: a direct remote Stop must use the open pair's live account,
    // recheck access after suspension, and leave local offline timers usable.
    func testRemoteStopRequiresLiveAccountWithoutBreakingOfflineStop() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: true) {
            $0.cloudKitContainerOptions = nil
        }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "A")
        try persistence.saveBaby(baby)
        let store = AppStore(persistence: persistence, activityCoordinator: RecordingCareCoordinator())
        await store.load(checkCloudAccount: false)
        persistence.cloudAccountDidChange = { _ in store.handleCloudAccountChange() }
        let babyID = baby.id
        let active = CareEvent(babyID: babyID, kind: .sleep, start: Date().addingTimeInterval(-60))
        try store.save(active)

        var checks = 0
        persistence.storeAccountProvider = {
            checks += 1
            return "account-B"
        }
        do {
            _ = try await store.finishRemote(eventID: UUID(), babyID: babyID)
            XCTFail("B must not reach the remote operation using A's open pair")
        } catch {
            guard case Persistence.Failure.accountUnavailable = error else { throw error }
        }
        XCTAssertEqual(checks, 1)
        XCTAssertFalse(persistence.isLoaded, "A confirmed account B must suspend A even before CKAccountChanged")
        XCTAssertTrue(store.visibleBabies.isEmpty)
        persistence.storeAccountProvider = { "account-A" }
        await store.load(checkCloudAccount: false)
        XCTAssertNil(try persistence.event(id: active.id, babyID: babyID)?.end)

        persistence.storeAccountProvider = { throw Persistence.Failure.accountUnavailable }
        try store.finish(eventID: active.id, babyID: babyID)
        XCTAssertNotNil(try persistence.event(id: active.id, babyID: babyID)?.end)
        try await persistence.closeStoresForTesting()
    }

    // DA/I: resolving access, a replaced root or an old account reply cannot
    // authorize the next remote step; no share is created for a background Stop.
    func testRemoteAuthorizationRechecksAccessAndTargetAfterWaiting() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: true) {
            $0.cloudKitContainerOptions = nil
        }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "A")
        try persistence.saveBaby(baby)
        let babyID = baby.id
        let shared = Baby(name: "Общий")
        let context = persistence.container.viewContext
        let root = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(root, to: XCTUnwrap(persistence.sharedStore))
        root.setValue(shared.id, forKey: "id")
        root.setValue(shared.name, forKey: "name")
        root.setValue(shared.birthDate, forKey: "birthDate")
        try root.setValue(JSONEncoder().encode(shared), forKey: "payload")
        try context.save()
        let rootURI = root.objectID.uriRepresentation()
        let generation = persistence.generation
        var access: DiaryAccessDecision = .readWrite
        persistence.sharedAccessOverride = { _ in access }
        persistence.storeAccountProvider = {
            access = .resolving
            return "account-A"
        }
        do {
            try await persistence.requireRemoteDiaryAccess(babyID: shared.id, generation: generation, rootURI: rootURI)
            XCTFail("Access becoming unknown while identity resolves must stop the remote operation")
        } catch {
            guard case Persistence.Failure.accountUnavailable = error else { throw error }
        }
        access = .readWrite
        XCTAssertNil(persistence.currentUserRecordName)
        persistence.storeAccountProvider = {
            XCTAssertTrue(persistence.rememberCurrentUserRecordName("account-A"))
            return "account-A"
        }
        try await persistence.requireRemoteDiaryAccess(babyID: shared.id, generation: generation, rootURI: rootURI)
        XCTAssertNotNil(try persistence.baby(id: shared.id))

        XCTAssertNil(try persistence.container.fetchShares(matching: [root.objectID])[root.objectID])
        var checksWithoutShare = 0
        do {
            _ = try await persistence.remoteEventRecord(id: UUID(), babyID: shared.id) {
                checksWithoutShare += 1
            }
            XCTFail("A background Stop must not create a missing share")
        } catch {
            guard case Persistence.Failure.accountUnavailable = error else { throw error }
            XCTAssertEqual(checksWithoutShare, 1)
        }

        var lifecycleAllowed = true
        var lifecycleChecks = 0
        persistence.storeAccountProvider = {
            lifecycleAllowed = false
            return "account-A"
        }
        do {
            _ = try await persistence.remoteEventRecord(id: UUID(), babyID: shared.id) {
                lifecycleChecks += 1
                guard lifecycleAllowed else { throw Persistence.Failure.diaryChanged }
            }
            XCTFail("A deletion started during identity resolution must prevent the CloudKit read")
        } catch {
            guard case Persistence.Failure.diaryChanged = error else { throw error }
        }
        XCTAssertEqual(lifecycleChecks, 1)

        var replacementURI: URL?
        persistence.storeAccountProvider = {
            context.delete(root)
            try context.save()
            let replacement = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
            try context.assign(replacement, to: XCTUnwrap(persistence.sharedStore))
            replacement.setValue(shared.id, forKey: "id")
            replacement.setValue(shared.name, forKey: "name")
            replacement.setValue(shared.birthDate, forKey: "birthDate")
            try replacement.setValue(JSONEncoder().encode(shared), forKey: "payload")
            try context.save()
            replacementURI = replacement.objectID.uriRepresentation()
            return "account-A"
        }
        do {
            try await persistence.requireRemoteDiaryAccess(babyID: shared.id, generation: generation, rootURI: rootURI)
            XCTFail("A replacement with the same diary ID must not inherit an in-flight authorization")
        } catch {
            guard case Persistence.Failure.diaryChanged = error else { throw error }
        }
        let currentRootURI = try XCTUnwrap(replacementURI)
        XCTAssertNotEqual(currentRootURI, rootURI)

        let started = expectation(description: "live account check suspended")
        var reply: CheckedContinuation<String, Error>?
        persistence.storeAccountProvider = {
            try await withCheckedThrowingContinuation {
                reply = $0
                started.fulfill()
            }
        }
        let pending = Task {
            try await persistence.requireRemoteDiaryAccess(
                babyID: shared.id, generation: generation, rootURI: currentRootURI
            )
        }
        await fulfillment(of: [started], timeout: 5)
        persistence.handleAccountChanged()
        try XCTUnwrap(reply).resume(returning: "account-A")
        do {
            try await pending.value
            XCTFail("A reply from the previous generation must not authorize the remote operation")
        } catch {
            XCTAssertFalse(persistence.isLoaded)
        }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        XCTAssertNotNil(try persistence.baby(id: babyID))
        try await persistence.closeStoresForTesting()
    }

    // P: A coalesced SQLite notification must skip work already done by save and keep external writes.
    func testStoreChangesSkipRefreshedEventsAndIncludeExternalWrites() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let baby = Baby(name: "Тестовый дневник")
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        try persistence.saveBaby(baby)

        let activity = RecordingCareCoordinator()
        let store = AppStore(persistence: persistence, activityCoordinator: activity)
        await store.load()
        let disk = try XCTUnwrap(persistence.privateStore)
        func deliverLatestChange() async throws {
            try await store.refresh(changedStores: [disk.identifier])
        }
        try await deliverLatestChange()

        await store.start(.sleep)
        store.diaper(.wet)
        let afterLocalSaves = activity.calls
        try await deliverLatestChange()
        try await deliverLatestChange()
        XCTAssertEqual(activity.calls, afterLocalSaves)
        XCTAssertEqual(store.events.count, 2)

        let external = Persistence(directory: directory)
        try await external.load()
        store.diaper(.dirty)
        let outsideEvent = CareEvent(babyID: baby.id, kind: .bottle, end: Date())
        try external.saveEvent(outsideEvent)
        XCTAssertFalse(store.events.contains { $0.id == outsideEvent.id })
        let beforeExternalChange = activity.calls
        try await deliverLatestChange()
        store.publishOutputsNow()
        XCTAssertEqual(activity.calls, beforeExternalChange + 1)
        XCTAssertTrue(store.events.contains { $0.id == outsideEvent.id })
    }

    // FR: A cold notification response uses the latest feeding and a valid snooze updates the widget before returning.
    func testColdSnoozeUsesLatestPersistedFeedingBeforeReturning() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "feeding-reminder-runtime-tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scheduler = IsolatedFeedingReminderScheduler(authorization: .allowed)
        let firstFeeding = Date().addingTimeInterval(-6 * 60 * 60)
        let setup = Persistence(directory: directory)
        let service = FeedingReminderService(defaults: defaults, scheduler: scheduler, now: { firstFeeding })
        let first = CareActivityRuntime(
            persistence: setup,
            coordinator: RecordingCareCoordinator(),
            feedingReminders: service
        )
        await first.ensureReady(checkCloudAccount: false)
        try first.store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(first.store.selectedID)
        try first.store.save(CareEvent(babyID: babyID, kind: .bottle, start: firstFeeding))
        service.setEnabled(true)
        await service.flush()
        let previous = try XCTUnwrap(scheduler.pending)

        // Simulate a newly imported feeding without going through the first AppStore.
        let latestFeeding = previous.due.addingTimeInterval(-30 * 60)
        try setup.saveEvent(CareEvent(babyID: babyID, kind: .bottle, start: latestFeeding, end: latestFeeding))
        let widgetSnapshots = WidgetSnapshotStore(directory: directory.appendingPathComponent("Widget"))
        var now = previous.due
        let reopened = CareActivityRuntime(
            persistence: Persistence(directory: directory), coordinator: RecordingCareCoordinator(),
            widgetSnapshotStore: widgetSnapshots,
            feedingReminders: FeedingReminderService(defaults: defaults, scheduler: scheduler, now: { now })
        )
        await reopened.snoozeFeedingReminder(token: previous.token, babyID: babyID)

        let replacement = try XCTUnwrap(scheduler.pending)
        XCTAssertNotEqual(replacement.token, previous.token)
        XCTAssertEqual(replacement.due, latestFeeding.addingTimeInterval(180 * 60))

        now = replacement.due
        await reopened.snoozeFeedingReminder(token: replacement.token, babyID: babyID)

        XCTAssertEqual(try widgetSnapshots.read()?.nextFeedingAt, replacement.due.addingTimeInterval(15 * 60))
    }

    // FR: Both side buttons share one durable command, and the old card cannot restart it.
    func testReminderIntentStartsOnePersistedTimerAndIgnoresOppositeSideReplay() async throws {
        let suite = "feeding-reminder-runtime-tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scheduler = IsolatedFeedingReminderScheduler(authorization: .denied, liveActivitiesEnabled: true)
        let coordinator = RecordingCareCoordinator()
        let start = Date().addingTimeInterval(-180 * 60)
        var now = start
        let service = FeedingReminderService(defaults: defaults, scheduler: scheduler, now: { now })
        let runtime = CareActivityRuntime(persistence: Persistence(inMemory: true), coordinator: coordinator,
                                          feedingReminders: service)
        await runtime.ensureReady(checkCloudAccount: false)
        try runtime.store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(runtime.store.selectedID)
        try runtime.store.save(CareEvent(babyID: babyID, kind: .bottle, start: start))
        service.setEnabled(true)
        await service.flush()
        let reminder = try XCTUnwrap(scheduler.activityRequest)
        let eventID = try XCTUnwrap(UUID(uuidString: reminder.token))
        now = reminder.due
        scheduler.showScheduledActivity()

        try await CareActivityRuntime.$actionRuntime.withValue(runtime) {
            _ = try await StartFeedingFromReminderIntent(token: reminder.token, babyID: babyID, side: .left).perform()
            _ = try await StartFeedingFromReminderIntent(token: reminder.token, babyID: babyID, side: .right).perform()
            let stored = try runtime.store.persistence.events(babyID: babyID).filter { $0.kind == .breast }
            XCTAssertEqual(stored.map(\.id), [eventID])
            let active = try XCTUnwrap(stored.first)
            XCTAssertEqual(active.side, .left)
            XCTAssertNil(active.end)
            XCTAssertNil(scheduler.activityRequest)
            XCTAssertTrue(coordinator.allowStart)
            XCTAssertTrue(coordinator.events.contains { $0.id == eventID && $0.end == nil })

            try runtime.store.delete(active)
            _ = try await StartFeedingFromReminderIntent(token: reminder.token, babyID: babyID, side: .right).perform()
            XCTAssertFalse(try runtime.store.persistence.events(babyID: babyID).contains { $0.kind == .breast })
        }
    }

    func testCapturedSleepControlReplayCannotToggleOrFinishNewerTimer() async throws {
        let runtime = CareActivityRuntime(
            persistence: Persistence(inMemory: true),
            coordinator: RecordingCareCoordinator()
        )
        await runtime.ensureReady()
        try runtime.store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(runtime.store.baby?.id)
        try await CareActivityRuntime.$actionRuntime.withValue(runtime) {
            let start = SleepCareControlIntent(babyID: babyID, commandID: UUID(), eventID: nil)
            _ = try await start.perform()
            _ = try await start.perform()
            let sleep = try XCTUnwrap(runtime.store.active.first { $0.kind == .sleep })
            let stop = SleepCareControlIntent(babyID: babyID, commandID: UUID(), eventID: sleep.id)
            _ = try await stop.perform()
            _ = try await stop.perform()
            XCTAssertTrue(runtime.store.active.isEmpty)
            _ = try await SleepCareControlIntent(babyID: babyID, commandID: UUID(), eventID: nil).perform()
            let newer = try XCTUnwrap(runtime.store.active.first)
            XCTAssertNotEqual(newer.id, sleep.id)
            _ = try await stop.perform()
            XCTAssertEqual(runtime.store.active.first?.id, newer.id)
        }
    }

    // W/I/S/L: Small sleep and Medium quick-actions submit WidgetCareIntent.startSleep and finish
    // the captured UUID through FinishCareActivityIntent. Replay must not duplicate a timer or
    // finish a newer one, and the snapshot plus coordinator must reconcile the completed sleep.
    func testWidgetSleepIntentsReplayFinishAndReconcileTheSameEvent() async throws {
        XCTAssertFalse(WidgetCareIntent.openAppWhenRun)
        XCTAssertFalse(FinishCareActivityIntent.openAppWhenRun)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshotCache = WidgetSnapshotStore(directory: directory.appendingPathComponent("Widgets"))
        let coordinator = RecordingCareCoordinator()
        let runtime = CareActivityRuntime(
            persistence: Persistence(directory: directory.appendingPathComponent("Database"), cloudEnabled: false),
            coordinator: coordinator,
            widgetSnapshotStore: snapshotCache
        )
        await runtime.ensureReady(checkCloudAccount: false)
        try runtime.store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(runtime.store.selectedID)
        await runtime.store.flushWidgetSnapshot()
        let initial = try XCTUnwrap(snapshotCache.read())
        let startCommand = initial.commandID(for: .startSleep)
        let start = WidgetCareIntent(babyID: babyID, commandID: startCommand, action: .startSleep)

        try await CareActivityRuntime.$actionRuntime.withValue(runtime) {
            _ = try await start.perform()
            _ = try await start.perform()
            _ = try await WidgetCareIntent(babyID: babyID, commandID: UUID(), action: .startSleep).perform()
        }
        let started = try runtime.store.persistence.events(babyID: babyID)
        XCTAssertEqual(started.map(\.id), [startCommand])
        XCTAssertEqual(started.first?.kind, .sleep)
        XCTAssertNil(started.first?.end)
        let activeSnapshot = try XCTUnwrap(snapshotCache.read())
        XCTAssertEqual(activeSnapshot.activeEvents.map(\.id), [startCommand])
        XCTAssertEqual(activeSnapshot.summary().activeEvents.map(\.id), [startCommand])
        XCTAssertEqual(coordinator.events.filter { $0.id == startCommand && $0.end == nil }.count, 1)

        let sleepID = try XCTUnwrap(activeSnapshot.activeEvents.first { $0.kind == .sleep }?.id)
        XCTAssertEqual(sleepID, startCommand)
        let finish = FinishCareActivityIntent(eventID: sleepID, babyID: babyID)
        try await CareActivityRuntime.$actionRuntime.withValue(runtime) {
            _ = try await finish.perform()
        }
        let finished = try XCTUnwrap(runtime.store.persistence.events(babyID: babyID).first { $0.id == sleepID })
        let finishedEnd = try XCTUnwrap(finished.end)
        let finishedSnapshot = try XCTUnwrap(snapshotCache.read())
        XCTAssertTrue(finishedSnapshot.activeEvents.isEmpty)
        XCTAssertEqual(finishedSnapshot.events.first { $0.id == sleepID }?.end, finishedEnd)
        XCTAssertEqual(finishedSnapshot.summary().lastSleep?.id, sleepID)
        XCTAssertEqual(try runtime.store.persistence.events(babyID: babyID).count, 1)
        XCTAssertEqual(coordinator.events.first { $0.id == sleepID }?.end, finishedEnd)
        XCTAssertTrue(coordinator.events.filter { $0.kind == .sleep && $0.end == nil }.isEmpty)
        XCTAssertTrue(runtime.store.active.isEmpty)

        try await CareActivityRuntime.$actionRuntime.withValue(runtime) {
            _ = try await WidgetCareIntent(babyID: babyID, commandID: UUID(), action: .startSleep).perform()
        }
        let newerRecords = try runtime.store.persistence.events(babyID: babyID).filter {
            $0.kind == .sleep && $0.end == nil
        }
        let newer = try XCTUnwrap(newerRecords.first)
        XCTAssertEqual(newerRecords.count, 1)
        XCTAssertNotEqual(newer.id, sleepID)
        let newerSnapshot = try XCTUnwrap(snapshotCache.read())
        XCTAssertEqual(newerSnapshot.activeEvents.map(\.id), [newer.id])
        XCTAssertFalse(newerSnapshot.activeEvents.contains { $0.id == sleepID })

        try await CareActivityRuntime.$actionRuntime.withValue(runtime) {
            _ = try await finish.perform()
        }
        let afterReplay = try runtime.store.persistence.events(babyID: babyID)
        XCTAssertNil(afterReplay.first { $0.id == newer.id }?.end)
        XCTAssertEqual(afterReplay.first { $0.id == sleepID }?.end, finishedEnd)
        let replaySnapshot = try XCTUnwrap(snapshotCache.read())
        XCTAssertEqual(replaySnapshot.activeEvents.map(\.id), [newer.id])
        XCTAssertNil(coordinator.events.first { $0.id == newer.id }?.end)
        XCTAssertEqual(coordinator.events.first { $0.id == sleepID }?.end, finishedEnd)
    }

    #if DEBUG
        // SI: Paid shortcuts must neither mutate nor disclose diary data without Pro; widget actions stay free.
        func testCareShortcutsRequireProAndUseSelectedDiary() async throws {
            let persistence = Persistence(inMemory: true)
            let runtime = CareActivityRuntime(persistence: persistence, coordinator: RecordingCareCoordinator())
            await runtime.ensureReady(checkCloudAccount: false)
            try runtime.store.createFirstDiary(name: "Первый", birthDate: nil)
            let firstID = try XCTUnwrap(runtime.store.selectedID)
            let selected = Baby(name: "Выбранный")
            try persistence.saveBaby(selected)
            try await runtime.store.refresh()
            try runtime.store.selectAndReload(selected.id)

            let earlier = CareEvent(babyID: selected.id, kind: .bottle, start: Date().addingTimeInterval(-4 * 3600))
            try runtime.store.save(earlier)
            let widgetCommand = UUID()
            let summary = DiarySummaryIntent()
            summary.period = .last3Hours

            func assertProRefusal(
                file: StaticString = #filePath,
                line: UInt = #line,
                _ perform: () async throws -> Void
            ) async {
                do {
                    try await perform()
                    XCTFail("Shortcut returned a result without Pro", file: file, line: line)
                } catch CareShortcutAccess.Failure.locked {
                } catch let error as AppIntentError {
                    XCTAssertEqual(
                        String(localized: error.localizedStringResource),
                        CareShortcutAccess.Failure.locked.localizedDescription,
                        file: file, line: line
                    )
                } catch {
                    XCTFail("Unexpected shortcut error: \(error)", file: file, line: line)
                }
            }

            try await CareActivityRuntime.$actionRuntime.withValue(runtime) {
                try await CareShortcutAccess.$testAccess.withValue(false) {
                    await assertProRefusal { _ = try await WetDiaperIntent().perform() }
                    await assertProRefusal { _ = try await RecordBottleIntent(volumeML: 60).perform() }
                    await assertProRefusal { _ = try await StartSleepIntent().perform() }
                    await assertProRefusal { _ = try await SleepTodayIntent().perform() }
                    await assertProRefusal { _ = try await LastFeedingIntent().perform() }
                    await assertProRefusal { _ = try await summary.perform() }
                    let widget = WidgetCareIntent(babyID: firstID, commandID: widgetCommand, action: .wetDiaper)
                    _ = try await widget.perform()
                }
                XCTAssertEqual(try persistence.events(babyID: selected.id).map(\.id), [earlier.id])
                XCTAssertEqual(try persistence.events(babyID: firstID).map(\.id), [widgetCommand])

                try await CareShortcutAccess.$testAccess.withValue(true) {
                    _ = try await WetDiaperIntent().perform()
                    _ = try await RecordBottleIntent(volumeML: 60).perform()
                    _ = try await StartSleepIntent().perform()
                }
                let started = try XCTUnwrap(persistence.events(babyID: selected.id).first { $0.kind == .sleep })
                XCTAssertNil(started.end)

                await CareShortcutAccess.$testAccess.withValue(false) {
                    await assertProRefusal { _ = try await FinishSleepIntent().perform() }
                }
                XCTAssertNil(try persistence.events(babyID: selected.id).first { $0.id == started.id }?.end)

                try await CareShortcutAccess.$testAccess.withValue(true) {
                    _ = try await FinishSleepIntent().perform()
                    _ = try await SleepTodayIntent().perform()
                    let feeding = try XCTUnwrap(persistence.events(babyID: selected.id).first {
                        $0.kind == .bottle && $0.id != earlier.id
                    })
                    XCTAssertEqual(feeding.volumeML, 60)
                    let latest = try await LastFeedingIntent().perform()
                    XCTAssertEqual(latest.value, feeding.start)
                    let report = try await summary.perform()
                    let text = try XCTUnwrap(report.value)
                    XCTAssertTrue(text.contains("Кормления: 1. Из бутылочки: 60 мл."))
                    XCTAssertTrue(text.hasSuffix("Подгузники: 1."))
                }
                let saved = try persistence.events(babyID: selected.id)
                XCTAssertEqual(saved.count, 4)
                XCTAssertNotNil(saved.first { $0.id == started.id }?.end)
                XCTAssertEqual(saved.first { $0.kind == .diaper }?.diaperType, .wet)
                XCTAssertEqual(try persistence.events(babyID: firstID).map(\.id), [widgetCommand])
            }
        }
    #endif

    func testWidgetCommandsUseExactDiaryAndSurviveReplayAfterDeletion() async throws {
        let persistence = Persistence(inMemory: true)
        let runtime = CareActivityRuntime(persistence: persistence, coordinator: RecordingCareCoordinator())
        await runtime.ensureReady()
        try runtime.store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(runtime.store.baby?.id)
        let other = Baby(name: "Другой")
        try persistence.saveBaby(other)
        try await runtime.store.refresh()
        try runtime.store.selectAndReload(other.id)
        let command = UUID()
        try await CareActivityRuntime.$actionRuntime.withValue(runtime) {
            let intent = WidgetCareIntent(babyID: babyID, commandID: command, action: .wetDiaper)
            _ = try await intent.perform()
            _ = try await intent.perform()
        }
        XCTAssertEqual(try persistence.events(babyID: babyID).map(\.id), [command])
        XCTAssertTrue(try persistence.events(babyID: other.id).isEmpty)
        try persistence.deleteEvent(id: command)
        let restarted = AppStore(persistence: persistence)
        await restarted.load()
        try restarted.recordWidgetAction(.wetDiaper, babyID: babyID, commandID: command)
        XCTAssertTrue(try persistence.events(babyID: babyID).isEmpty)
    }

    // W/I: Medium diaper controls replay WidgetCareIntent.perform() with the snapshot's command;
    // the next action has its own command, and Core Data plus the published summary agree after
    // the disk store is reopened.
    func testWidgetDiaperIntentsPersistReplayAndKeepSnapshotConsistentAfterReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("Database")
        let snapshotCache = WidgetSnapshotStore(directory: directory.appendingPathComponent("Widgets"))
        let runtime = CareActivityRuntime(
            persistence: Persistence(directory: database, cloudEnabled: false),
            coordinator: RecordingCareCoordinator(),
            widgetSnapshotStore: snapshotCache
        )
        await runtime.ensureReady(checkCloudAccount: false)
        try runtime.store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(runtime.store.selectedID)
        let other = Baby(name: "Другой")
        try runtime.store.persistence.saveBaby(other)
        try await runtime.store.refresh()
        await runtime.store.flushWidgetSnapshot()
        let initial = try XCTUnwrap(snapshotCache.read())
        let wetCommand = initial.commandID(for: .wetDiaper)
        let wet = WidgetCareIntent(babyID: babyID, commandID: wetCommand, action: .wetDiaper)

        try await CareActivityRuntime.$actionRuntime.withValue(runtime) {
            _ = try await wet.perform()
            _ = try await wet.perform()
        }
        var snapshot = try XCTUnwrap(snapshotCache.read())
        XCTAssertEqual(snapshot.events.map(\.id), [wetCommand])
        XCTAssertEqual(snapshot.events.first?.kind, .diaper)
        XCTAssertEqual(snapshot.events.first?.diaperType, .wet)
        XCTAssertEqual(snapshot.summary().lastWetDiaper?.id, wetCommand)
        XCTAssertNil(snapshot.summary().lastStool)
        XCTAssertTrue(snapshot.activeEvents.isEmpty)
        XCTAssertTrue(runtime.store.active.isEmpty)
        XCTAssertEqual(try runtime.store.persistence.events(babyID: babyID).map(\.id), [wetCommand])

        let dirtyCommand = snapshot.commandID(for: .dirtyDiaper)
        XCTAssertNotEqual(dirtyCommand, wetCommand)
        try await CareActivityRuntime.$actionRuntime.withValue(runtime) {
            _ = try await WidgetCareIntent(babyID: babyID, commandID: dirtyCommand, action: .dirtyDiaper).perform()
        }
        snapshot = try XCTUnwrap(snapshotCache.read())
        let saved = try runtime.store.persistence.events(babyID: babyID)
        XCTAssertEqual(Set(saved.map(\.id)), Set([wetCommand, dirtyCommand]))
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(saved.first { $0.id == wetCommand }?.diaperType, .wet)
        XCTAssertEqual(saved.first { $0.id == dirtyCommand }?.diaperType, .dirty)
        XCTAssertTrue(saved.allSatisfy { $0.kind == .diaper && $0.end != nil })
        XCTAssertTrue(try runtime.store.persistence.events(babyID: other.id).isEmpty)
        XCTAssertEqual(Set(snapshot.events.map(\.id)), Set([wetCommand, dirtyCommand]))
        XCTAssertEqual(snapshot.summary().lastWetDiaper?.id, wetCommand)
        XCTAssertEqual(snapshot.summary().lastStool?.id, dirtyCommand)
        XCTAssertTrue(snapshot.activeEvents.isEmpty)

        await runtime.store.flushWidgetSnapshot()
        try closeStores(runtime.store.persistence)
        let reopened = CareActivityRuntime(
            persistence: Persistence(directory: database, cloudEnabled: false),
            coordinator: RecordingCareCoordinator(),
            widgetSnapshotStore: snapshotCache
        )
        await reopened.ensureReady(checkCloudAccount: false)
        await reopened.store.flushWidgetSnapshot()
        let reopenedRecords = try reopened.store.persistence.events(babyID: babyID)
        XCTAssertEqual(Set(reopenedRecords.map(\.id)), Set([wetCommand, dirtyCommand]))
        XCTAssertEqual(reopenedRecords.first { $0.id == wetCommand }?.diaperType, .wet)
        XCTAssertEqual(reopenedRecords.first { $0.id == dirtyCommand }?.diaperType, .dirty)
        XCTAssertTrue(try reopened.store.persistence.events(babyID: other.id).isEmpty)
        let reopenedSnapshot = try XCTUnwrap(snapshotCache.read())
        XCTAssertEqual(reopenedSnapshot.babyID, babyID)
        XCTAssertEqual(Set(reopenedSnapshot.events.map(\.id)), Set([wetCommand, dirtyCommand]))
        XCTAssertEqual(reopenedSnapshot.summary().lastWetDiaper?.id, wetCommand)
        XCTAssertEqual(reopenedSnapshot.summary().lastStool?.id, dirtyCommand)
        XCTAssertTrue(reopenedSnapshot.activeEvents.isEmpty)
        XCTAssertTrue(reopened.store.active.isEmpty)
    }

    func testReadOnlyCoreDataSaveFailureThrowsAndDoesNotConsumeCommand() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bootstrap = Persistence(directory: directory)
        try await bootstrap.load()
        let baby = Baby(name: "Малыш")
        try bootstrap.saveBaby(baby)
        func detach(_ persistence: Persistence) throws {
            persistence.container.viewContext.reset()
            for store in persistence.container.persistentStoreCoordinator.persistentStores {
                try persistence.container.persistentStoreCoordinator.remove(store)
            }
        }
        try detach(bootstrap)
        let readOnly = Persistence(directory: directory)
        for description in readOnly.container.persistentStoreDescriptions {
            description.setOption(true as NSNumber, forKey: NSReadOnlyPersistentStoreOption)
        }
        let coordinator = RecordingCareCoordinator()
        let runtime = CareActivityRuntime(persistence: readOnly, coordinator: coordinator)
        await runtime.ensureReady()
        XCTAssertTrue(runtime.store.ready)
        let command = UUID()
        var failure: Error?
        await CareActivityRuntime.$actionRuntime.withValue(runtime) {
            do {
                _ = try await WidgetCareIntent(babyID: baby.id, commandID: command, action: .wetDiaper).perform()
            } catch {
                failure = error
            }
        }
        XCTAssertEqual(failure as? AppStore.ActivityActionFailure, .unavailable)
        XCTAssertFalse(failure is EventValidationError)
        XCTAssertFalse(readOnly.container.viewContext.hasChanges, "Read-only access must stop before insertion")
        XCTAssertTrue(try readOnly.events(babyID: baby.id).isEmpty)
        XCTAssertTrue(runtime.store.events.isEmpty)
        XCTAssertEqual(coordinator.flushes, 1)
        XCTAssertFalse((UserDefaults.standard.stringArray(forKey: "widgetCommands.\(baby.id.uuidString)") ?? [])
            .contains(command.uuidString))
        try detach(readOnly)
        let writable = Persistence(directory: directory)
        let restored = CareActivityRuntime(persistence: writable, coordinator: RecordingCareCoordinator())
        await restored.ensureReady(checkCloudAccount: false)
        // DA/W: a read-only store no longer gets as far as Core Data save.
        // Force a genuine optimistic-lock conflict on a writable store too.
        let context = writable.container.viewContext
        context.automaticallyMergesChangesFromParent = false
        context.mergePolicy = NSMergePolicy(merge: .errorMergePolicyType)
        let root = try XCTUnwrap(writable.babyObject(id: baby.id))
        root.setValue("Pending", forKey: "name")
        let other = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        other.persistentStoreCoordinator = writable.container.persistentStoreCoordinator
        let concurrent = try other.existingObject(with: root.objectID)
        concurrent.setValue("Concurrent", forKey: "name")
        try other.save()
        XCTAssertThrowsError(try restored.store.recordWidgetAction(.wetDiaper, babyID: baby.id, commandID: command)) {
            XCTAssertEqual(($0 as NSError).domain, NSCocoaErrorDomain)
        }
        XCTAssertFalse(context.hasChanges, "Failed save must roll back inserted events")
        XCTAssertTrue(try writable.events(babyID: baby.id).isEmpty)
        XCTAssertFalse((UserDefaults.standard.stringArray(forKey: "widgetCommands.\(baby.id.uuidString)") ?? [])
            .contains(command.uuidString))
        context.refresh(root, mergeChanges: false)
        try await restored.recordWidgetAction(.wetDiaper, babyID: baby.id, commandID: command)
        XCTAssertEqual(try writable.events(babyID: baby.id).map(\.id), [command])
        try detach(writable)
    }

    // H/W: A receipt replay after a cold start must reconcile outputs, not only the widget cache.
    func testWidgetReceiptReconcilesActivityOutputs() async throws {
        let coordinator = RecordingCareCoordinator()
        let store = AppStore(persistence: Persistence(inMemory: true), activityCoordinator: coordinator)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.baby?.id)
        store.allowsActivityStart = { true }
        let command = UUID()
        try store.recordWidgetAction(.startSleep, babyID: babyID, commandID: command)
        let callsAfterCommit = coordinator.calls
        XCTAssertGreaterThan(callsAfterCommit, 0)

        try store.recordWidgetAction(.startSleep, babyID: babyID, commandID: command)
        XCTAssertGreaterThan(coordinator.calls, callsAfterCommit)
        XCTAssertTrue(coordinator.allowStart)
        XCTAssertEqual(try store.persistence.events(babyID: babyID).map(\.id), [command])
    }

    func testWidgetStartsRejectSecondActiveTimerAndWrongDiary() async throws {
        let store = AppStore(persistence: Persistence(inMemory: true))
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.baby?.id)
        try store.recordWidgetAction(.startBreastRight, babyID: babyID, commandID: UUID())
        let staleStart = UUID()
        try store.recordWidgetAction(.startBreastLeft, babyID: babyID, commandID: staleStart)
        try store.recordWidgetAction(.startSleep, babyID: babyID, commandID: UUID())
        XCTAssertEqual(store.active.count, 2)
        XCTAssertEqual(store.active.first { $0.kind == .breast }?.side, .right)
        XCTAssertThrowsError(try store.recordWidgetAction(.dirtyDiaper, babyID: UUID(), commandID: UUID()))
        XCTAssertEqual(store.events.count, 2)
        let breast = try XCTUnwrap(store.active.first { $0.kind == .breast })
        try store.finish(eventID: breast.id, babyID: babyID)
        try store.recordWidgetAction(.startBreastLeft, babyID: babyID, commandID: staleStart)
        XCTAssertFalse(store.active.contains { $0.kind == .breast })
    }

    // PR: a partner timer known only from a card or alert marker rejects the same-kind start.
    func testStartRejectsPartnerTimerActiveBeforeImport() async throws {
        let store = AppStore(persistence: Persistence(inMemory: true))
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        store.activePartnerTimer = { _, kind in kind == .sleep }
        await store.start(.sleep)
        XCTAssertTrue(store.active.isEmpty)
        XCTAssertEqual(store.errorMessage, "Этот таймер уже запущен. Завершите его на карточке выше.")
    }

    func testActionsUseLatestPersistedSideAndDuplicateRequestsAreIdempotent() async throws {
        let store = AppStore(persistence: Persistence(inMemory: true))
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.baby?.id)
        let start = Date().addingTimeInterval(-120)
        let event = CareEvent(babyID: babyID, kind: .breast, start: start)
        try store.save(event)
        try store.switchSide(eventID: event.id, babyID: babyID, to: .right, at: start.addingTimeInterval(30))
        try store.switchSide(eventID: event.id, babyID: babyID, to: .right, at: start.addingTimeInterval(50))
        try store.finish(eventID: event.id, babyID: babyID, at: start.addingTimeInterval(90))
        try store.finish(eventID: event.id, babyID: babyID, at: start.addingTimeInterval(100))
        try store.switchSide(eventID: event.id, babyID: babyID, to: .left)
        let saved = try XCTUnwrap(store.events.first)
        XCTAssertEqual(saved.leftSeconds, 30)
        XCTAssertEqual(saved.rightSeconds, 60)
        XCTAssertEqual(saved.end, start.addingTimeInterval(90))
        XCTAssertEqual(saved.side, .right)
    }

    func testDeletedAndWrongDiaryActionsCannotRecreateEvents() async throws {
        let store = AppStore(persistence: Persistence(inMemory: true))
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        await store.start(.breast)
        let event = try XCTUnwrap(store.active.first)
        XCTAssertThrowsError(try store.finish(eventID: event.id, babyID: UUID()))
        XCTAssertThrowsError(try store.switchSide(eventID: event.id, babyID: UUID(), to: .right))
        try store.delete(event)
        XCTAssertThrowsError(try store.finish(eventID: event.id, babyID: event.babyID))
        XCTAssertThrowsError(try store.switchSide(eventID: event.id, babyID: event.babyID, to: .right))
        XCTAssertTrue(try store.persistence.events(babyID: event.babyID).isEmpty)
    }

    func testRestartRestoresTwoTimersAndActionsIgnoreSelectedDiary() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var firstStore: AppStore? = AppStore(persistence: Persistence(directory: directory))
        await firstStore?.load()
        let initial = try XCTUnwrap(firstStore)
        try initial.createFirstDiary(name: "Малыш", birthDate: nil)
        await initial.start(.breast)
        await initial.start(.sleep)
        let babyID = try XCTUnwrap(initial.baby?.id)
        let breast = try XCTUnwrap(initial.active.first { $0.kind == .breast })
        let sleep = try XCTUnwrap(initial.active.first { $0.kind == .sleep })
        let other = Baby(name: "Другой малыш")
        try initial.persistence.saveBaby(other)
        try await initial.refresh()
        try initial.selectAndReload(other.id)
        XCTAssertTrue(initial.active.isEmpty)
        firstStore = nil
        let restored = AppStore(persistence: Persistence(directory: directory))
        await restored.load()
        XCTAssertEqual(restored.selectedID, other.id)
        try restored.finish(eventID: sleep.id, babyID: babyID)
        try restored.switchSide(eventID: breast.id, babyID: babyID, to: .right)
        let persisted = try restored.persistence.events(babyID: babyID)
        XCTAssertNotNil(persisted.first { $0.id == sleep.id }?.end)
        XCTAssertEqual(persisted.first { $0.id == breast.id }?.side, .right)
        XCTAssertTrue(restored.events.isEmpty)
    }

    private func closeStores(_ persistence: Persistence) throws {
        persistence.container.viewContext.reset()
        for store in persistence.container.persistentStoreCoordinator.persistentStores {
            try persistence.container.persistentStoreCoordinator.remove(store)
        }
    }
}

@MainActor
final class RecordingCareCoordinator: CareActivityCoordinating {
    var events: [CareEvent] = []
    var babies: [Baby] = []
    var allowStart = false
    var calls = 0
    var flushes = 0

    func reconcile(events: [CareEvent], babies: [Baby], allowStart: Bool) {
        self.events = events
        self.babies = babies
        self.allowStart = allowStart
        calls += 1
    }

    func flush() async {
        flushes += 1
    }
}
