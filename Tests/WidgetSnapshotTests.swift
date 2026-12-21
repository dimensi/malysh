import ImageIO
@testable import Malysh
import UIKit
import XCTest

final class WidgetSnapshotTests: XCTestCase {
    // W: the widget's next minute tick must not count an active wake pause as sleep.
    func testSleepPauseProjectionKeepsClosedSpanWithoutCountingPause() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let day = Date(timeIntervalSince1970: 1_767_225_600)
        let start = day.addingTimeInterval(43_200)
        let baby = Baby(name: "Малыш")
        var timer = CareEvent(babyID: baby.id, kind: .sleep, start: start)
        let pause = start.addingTimeInterval(1800)
        let revision = UUID()
        XCTAssertTrue(timer.setSleepPaused(true, at: pause, expectedRevision: nil, newRevision: revision))
        let paused = WidgetSnapshot(baby: baby, events: [timer], generatedAt: pause)
        for after in [120.0, 900.0] {
            let projected = paused.summary(at: pause.addingTimeInterval(after), calendar: calendar)
            XCTAssertEqual(projected.day.sleepSeconds, 1800)
            XCTAssertEqual(projected.day.sleepHours.count, 1)
            XCTAssertEqual(projected.activeEvents.first?.displayClockStart, pause)
        }

        let resume = pause.addingTimeInterval(900)
        XCTAssertTrue(timer.setSleepPaused(false, at: resume, expectedRevision: revision, newRevision: UUID()))
        let running = WidgetSnapshot(baby: baby, events: [timer], generatedAt: resume)
        let roundTrip = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONEncoder().encode(running))
        let projected = roundTrip.summary(at: resume.addingTimeInterval(600), calendar: calendar)
        XCTAssertEqual(projected.day.sleepSeconds, 2400)
        XCTAssertEqual(projected.day.sleepHours.count, 2)
        XCTAssertEqual(projected.activeEvents.first?.displayClockStart, resume.addingTimeInterval(-1800))
        XCTAssertFalse(paused.hasSameContent(as: running))
    }

    func testFullHistoryPreservesDiaperAnchorsAlongsideFeedAndSleep() throws {
        let baby = Baby(name: "Малыш")
        let now = Date()
        let old = now.addingTimeInterval(-20 * 86400)
        let wet = CareEvent(babyID: baby.id, kind: .diaper, start: old.addingTimeInterval(60), diaperType: .wet)
        let dirty = CareEvent(babyID: baby.id, kind: .diaper, start: old.addingTimeInterval(-60), diaperType: .dirty)
        let mixed = CareEvent(babyID: baby.id, kind: .diaper, start: old, diaperType: .mixed)
        let sleep = CareEvent(babyID: baby.id, kind: .sleep, start: old, end: old.addingTimeInterval(3600))
        let bottles = (0 ..< WidgetSnapshot.historyLimit).map { index in
            CareEvent(babyID: baby.id, kind: .bottle, start: now.addingTimeInterval(-Double(index)))
        }
        let latestFeed = try CareEvent(id: XCTUnwrap(UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")),
                                       babyID: baby.id, kind: .breast, start: old, end: now)
        let latestWake = CareEvent(babyID: baby.id, kind: .sleep, start: old.addingTimeInterval(-86400), end: now)
        let snapshot = WidgetSnapshot(baby: baby, events: bottles + [wet, dirty, mixed, sleep, latestFeed, latestWake],
                                      generatedAt: now)
        XCTAssertEqual(snapshot.events.count, WidgetSnapshot.historyLimit)
        XCTAssertEqual(Set(snapshot.events.map(\.id)).count, WidgetSnapshot.historyLimit)
        XCTAssertEqual(snapshot.summary(at: now).lastFeeding?.id, latestFeed.id)
        XCTAssertEqual(snapshot.summary(at: now).lastSleep?.id, latestWake.id)
        XCTAssertEqual(snapshot.summary(at: now).lastWetDiaper?.id, wet.id)
        XCTAssertEqual(snapshot.summary(at: now).lastStool?.id, mixed.id)
        XCTAssertEqual(snapshot.summary(at: now).recentEvents.map(\.id), Array(bottles.prefix(3)).map(\.id))

        let oldBottle = CareEvent(babyID: baby.id, kind: .bottle, start: old.addingTimeInterval(-120))
        let bottleOnly = WidgetSnapshot(baby: baby, events: [wet, mixed, latestFeed, latestWake, oldBottle],
                                        generatedAt: now, includesBreastfeeding: false)
        XCTAssertEqual(bottleOnly.summary(at: now).lastFeeding?.id, oldBottle.id)
        XCTAssertTrue(bottleOnly.events.contains { $0.id == latestFeed.id })

        // W: a feed excluded from reminders stays «Последнее кормление» in a quiet diary: the
        // history cutoff and newer unrelated records must not evict it, and the interval
        // follows the previous counted feed.
        let snack = CareEvent(babyID: baby.id, kind: .bottle, start: old.addingTimeInterval(-1800), volumeML: 30)
        var nursed = CareEvent(babyID: baby.id, kind: .breast, start: old.addingTimeInterval(-2400),
                               end: old.addingTimeInterval(-900))
        nursed.excludedFromReminders = true
        let quiet = WidgetSnapshot(baby: baby, events: [wet, mixed, sleep, snack, nursed], generatedAt: now,
                                   nextFeedingAt: snack.start.addingTimeInterval(2 * 3600))
        let quietSummary = quiet.summary(at: old.addingTimeInterval(1800))
        XCTAssertEqual(quietSummary.lastFeeding?.id, nursed.id)
        XCTAssertEqual(quietSummary.lastFeeding?.excludedFromReminders, true)
        let quietProgress = try XCTUnwrap(quietSummary.feedingProgress)
        XCTAssertEqual(quietProgress, 0.5, accuracy: 0.001)
    }

    func testActiveTimersAndConfirmedBirthdayRoundTripAndLegacyDecode() throws {
        let now = Date()
        let baby = Baby(name: "Малыш", birthDate: now.addingTimeInterval(-86400), birthDateConfirmed: true)
        let event = CareEvent(babyID: baby.id, kind: .breast, start: now.addingTimeInterval(-60), side: .right)
        let finished = CareEvent(babyID: baby.id, kind: .breast, start: now.addingTimeInterval(-1200),
                                 end: now.addingTimeInterval(-600), side: .right)
        let snapshot = WidgetSnapshot(baby: baby, events: [event, finished], generatedAt: now,
                                      nextFeedingAt: now, avatarJPEG: Data([1, 2, 3]))
        XCTAssertEqual(snapshot.activeEvents.first?.id, event.id)
        XCTAssertEqual(snapshot.activeEvents.first?.sideStartedAt, event.start)
        XCTAssertEqual(snapshot.birthDate, baby.birthDate)
        XCTAssertEqual(snapshot.birthDay, baby.birthDay)
        XCTAssertNil(snapshot.nextFeedingAt)
        XCTAssertNil(snapshot.summary(at: now).feedingProgress)
        let invalid = WidgetSnapshot(baby: baby, events: [finished], generatedAt: now, nextFeedingAt: finished.end)
        XCTAssertNil(invalid.summary(at: now).feedingProgress)
        let plan = WidgetSnapshot(
            baby: baby,
            events: [finished],
            generatedAt: now,
            nextFeedingAt: now.addingTimeInterval(600)
        )
        XCTAssertEqual(plan.summary(at: now).feedingProgress, 0.5)
        XCTAssertEqual(plan.summary(at: now.addingTimeInterval(900)).feedingProgress, 1)
        XCTAssertEqual(snapshot.forPublication().avatarJPEG, snapshot.avatarJPEG)
        XCTAssertNotEqual(snapshot.commandID(for: .wetDiaper), snapshot.commandID(for: .dirtyDiaper))
        let withoutAvatar = WidgetSnapshot(baby: baby, events: [event, finished], generatedAt: now)
        XCTAssertEqual(snapshot.forPublication(keepingCommandsFrom: withoutAvatar).commandID(for: .wetDiaper),
                       withoutAvatar.commandID(for: .wetDiaper))
        let encoded = try JSONEncoder().encode(snapshot)
        let restored = try JSONDecoder().decode(WidgetSnapshot.self, from: encoded)
        XCTAssertEqual(restored.summary(at: now).lastFeeding?.side, .right)
        XCTAssertEqual(restored.avatarJPEG, snapshot.avatarJPEG)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var completed = try XCTUnwrap(json["events"] as? [[String: Any]])
        XCTAssertEqual(completed.count, 1)
        completed[0].removeValue(forKey: "side")
        json["events"] = completed
        for key in ["birthDate", "birthDay", "activeEventValues", "actionToken", "avatarJPEG"] {
            json.removeValue(forKey: key)
        }
        let legacy = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(legacy.activeEvents.isEmpty)
        XCTAssertNil(legacy.birthDate)
        XCTAssertNil(legacy.avatarJPEG)
        XCTAssertNil(legacy.nextFeedingAt)
        XCTAssertNil(legacy.summary(at: now).feedingProgress)
        XCTAssertEqual(legacy.summary(at: now).lastFeeding?.id, finished.id)
        XCTAssertNil(legacy.summary(at: now).lastFeeding?.side)
        XCTAssertNil(WidgetSnapshot(baby: Baby(name: "Legacy"), events: []).birthDate)
    }

    @MainActor
    func testFailedStaleWidgetActionPublishesReconciledSnapshotAndReleasesBatch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = WidgetSnapshotStore(directory: directory)
        let store = AppStore(persistence: Persistence(inMemory: true), widgetSnapshotStore: cache)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        await store.start(.breast)
        let event = try XCTUnwrap(store.active.first)
        await store.flushWidgetSnapshot()
        XCTAssertEqual(try cache.read()?.activeEvents.first?.id, event.id)
        try store.persistence.deleteEvent(id: event.id)
        XCTAssertThrowsError(try store.finish(eventID: event.id, babyID: event.babyID))
        await store.flushWidgetSnapshot()
        XCTAssertTrue(try XCTUnwrap(cache.read()).activeEvents.isEmpty)
        let command = UUID()
        try store.recordWidgetAction(.wetDiaper, babyID: event.babyID, commandID: command)
        await store.flushWidgetSnapshot()
        XCTAssertEqual(try cache.read()?.events.map(\.id), [command])
    }

    // L/W: A partner card shows only the name of its own diary from the App Group projection;
    // a replaced projection hides it after rename and revocation.
    func testPartnerDiaryNameProjectionResolvesAndClearsCards() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PartnerDiaryNameStore(directory: directory)
        let writer = PartnerDiaryNameWriter(store: store)
        let baby = UUID()
        let stranger = UUID()
        XCTAssertNil(store.read()?.partnerCardName(babyID: baby))

        // Cold start clears a catalogue left by the previous process before verification.
        XCTAssertTrue(store.write(.init(names: [baby.uuidString: "Старый аккаунт"])))
        let startup = await writer.publish([:])
        XCTAssertEqual(startup, .empty)
        XCTAssertNil(store.read()?.partnerCardName(babyID: baby))

        // With no identity on upgrade, the first verified account cannot inherit
        // an existing row. A later import is allowed, also after process restart.
        var catalogue = PartnerDiaryCatalogue()
        catalogue.verify("first-account", existingIDs: [baby])
        catalogue = try JSONDecoder().decode(PartnerDiaryCatalogue.self, from: JSONEncoder().encode(catalogue))
        catalogue.verify("first-account", existingIDs: [baby, stranger])
        XCTAssertEqual(catalogue.permitted([baby, stranger]), [stranger])

        let first = await writer.publish([baby: "  Андрей  "])
        let published = try XCTUnwrap(store.read())
        XCTAssertEqual(first, published)
        XCTAssertEqual(published.partnerCardName(babyID: baby), "Андрей")
        // Another diary never receives this name.
        XCTAssertNil(published.partnerCardName(babyID: stranger))

        let unchanged = await writer.publish([baby: "Андрей"])
        XCTAssertNil(unchanged)

        let renamed = await writer.publish([baby: "Андрюша"])
        XCTAssertEqual(renamed, store.read())
        XCTAssertEqual(try XCTUnwrap(store.read()).partnerCardName(babyID: baby), "Андрюша")

        // Revocation, leaving iCloud and account changes replace the projection with nothing,
        // so the name carried by an older card state is not used again.
        let cleared = await writer.publish([:])
        XCTAssertEqual(cleared, .empty)
        XCTAssertNil(store.read()?.partnerCardName(babyID: baby))
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    // H/W: A durable receipt must not prevent a retry of the failed cache write.
    @MainActor
    func testWidgetReceiptReplayRetriesSnapshotPublication() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: directory)
        let snapshotStore = WidgetSnapshotStore(directory: directory)
        let persistence = Persistence(inMemory: true)
        let runtime = CareActivityRuntime(persistence: persistence, widgetSnapshotStore: snapshotStore)
        await runtime.ensureReady(checkCloudAccount: false)
        try runtime.store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(runtime.store.selectedID)
        let command = UUID()
        try await runtime.recordWidgetAction(.wetDiaper, babyID: babyID, commandID: command)
        XCTAssertEqual(try persistence.events(babyID: babyID).map(\.id), [command])
        XCTAssertNil(try snapshotStore.read())

        try FileManager.default.removeItem(at: directory)
        try await runtime.recordWidgetAction(.wetDiaper, babyID: babyID, commandID: command)
        let snapshot = try XCTUnwrap(snapshotStore.read())
        XCTAssertEqual(snapshot.events.map(\.id), [command])
        XCTAssertEqual(try persistence.events(babyID: babyID).map(\.id), [command])
    }

    // H/W: A remote timer committed after refresh must not be duplicated or changed by a stale start.
    @MainActor
    func testWidgetRejectsTimerCommittedAfterRefresh() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        try await store.refresh()

        let remote = CareEvent(babyID: babyID, kind: .breast, side: .left)
        try persistence.saveEvent(remote)
        XCTAssertTrue(store.active.isEmpty)
        try store.recordWidgetAction(.startBreastRight, babyID: babyID, commandID: UUID())
        XCTAssertEqual(try persistence.events(babyID: babyID), [remote])
    }

    // W/PR: pending timers reach the cache before import; an identical canonical row clears the switch gate.
    @MainActor
    func testWidgetSnapshotCarriesPendingPartnerTimer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = WidgetSnapshotStore(directory: directory)
        let store = AppStore(persistence: Persistence(inMemory: true), widgetSnapshotStore: cache)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let start = Date().addingTimeInterval(-300)
        let sleep = CareEvent(babyID: babyID, kind: .sleep, start: start)
        let breast = CareEvent(babyID: babyID, kind: .breast, start: start, side: .left)
        store.pendingPartnerEventsLoader = { [sleep, breast] }
        await store.refreshPendingPartnerEvents()
        store.publishOutputsNow()
        await store.flushWidgetSnapshot()
        let pending = try XCTUnwrap(cache.read())
        XCTAssertEqual(pending.activeEvents.map(\.id), [breast.id, sleep.id])
        XCTAssertEqual(pending.activeEvents.map(\.pending), [true, true])
        XCTAssertTrue(try store.persistence.events(babyID: babyID).isEmpty)

        // Simulate CloudKit writing the canonical row without changing its display data.
        try store.persistence.saveEvent(breast)
        try await store.refresh()
        await store.flushScheduledOutputs()
        let imported = try XCTUnwrap(cache.read())
        XCTAssertEqual(imported.activeEvents.map(\.id), [breast.id, sleep.id])
        XCTAssertEqual(imported.activeEvents.map(\.pending), [nil, true])
    }

    // W/H: «Сегодня» already shows a running timer the home widget missed. A foreground
    // publish whose snapshot is semantically unchanged must still re-request the
    // timeline — WidgetKit can drop the one reload a content change requests, and
    // later no-op publications never ask again — and restore a stale on-disk file.
    // The pass is throttled, keeps the published action token, and reports the
    // reload signal for a verified-correct file as well; system delivery itself
    // remains the manual «Виджет или ссылка» check.
    @MainActor
    func testForegroundHousekeepingRestoresStaleSnapshotWhileTimerRuns() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = WidgetSnapshotStore(directory: directory)
        let store = AppStore(persistence: Persistence(inMemory: true), widgetSnapshotStore: cache)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        let sleep = CareEvent(babyID: baby.id, kind: .sleep, start: Date().addingTimeInterval(-3600))
        try store.save(sleep)
        await store.flushWidgetSnapshot()
        let fresh = try XCTUnwrap(cache.read())
        XCTAssertEqual(fresh.activeEvents.first?.id, sleep.id)
        let commandID = fresh.commandID(for: .startSleep)

        // The shared file lost the running timer (a dropped write, a purge, a previous
        // process) while the warm process still holds the correct projection. Inside
        // the throttle window nothing is rewritten: repeated openings do not spam.
        let awake = WidgetSnapshot(baby: baby, events: [CareEvent(babyID: baby.id, kind: .sleep,
                                                                  start: sleep.start.addingTimeInterval(-1800),
                                                                  end: sleep.start)])
        XCTAssertTrue(try cache.write(awake))
        store.publishOutputsNow()
        await store.flushWidgetSnapshot()
        XCTAssertNil(try XCTUnwrap(cache.read()).activeEvents.first)

        // The next foreground after the window verifies the file, restores the
        // running timer in place and re-requests the timeline without churning
        // the action token the widget's buttons were built from.
        store.lastWidgetHousekeepingAt = Date().addingTimeInterval(-3600)
        store.publishOutputsNow()
        await store.flushWidgetSnapshot()
        let restored = try XCTUnwrap(cache.read())
        XCTAssertEqual(restored.activeEvents.first?.id, sleep.id)
        XCTAssertEqual(restored.activeEvents.first?.start, sleep.start)
        XCTAssertEqual(restored.commandID(for: .startSleep), commandID)
        XCTAssertNotNil(store.lastWidgetHousekeepingAt)
        XCTAssertGreaterThan(try XCTUnwrap(store.lastWidgetHousekeepingAt), Date().addingTimeInterval(-60))

        // A correct file reports the same reload signal — the re-request itself is
        // the recovery for a dropped reload — and is left unwritten.
        store.lastWidgetHousekeepingAt = Date().addingTimeInterval(-3600)
        store.publishOutputsNow()
        await store.flushWidgetSnapshot()
        let verified = try XCTUnwrap(cache.read())
        XCTAssertEqual(verified.commandID(for: .startSleep), commandID)
        XCTAssertEqual(verified.activeEvents.first?.start, sleep.start)
        XCTAssertNotNil(store.lastWidgetHousekeepingAt)
        XCTAssertGreaterThan(try XCTUnwrap(store.lastWidgetHousekeepingAt), Date().addingTimeInterval(-60))
    }

    // W/H: a failed snapshot write must neither re-request the timeline nor
    // consume the throttle window, so the next foreground retries it.
    @MainActor
    func testFailedSnapshotWriteKeepsTimelineRequestAndWindowBack() async throws {
        let store = AppStore(persistence: Persistence(inMemory: true),
                             widgetSnapshotStore: WidgetSnapshotStore(directory: nil))
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        try store.save(CareEvent(babyID: baby.id, kind: .sleep, start: Date().addingTimeInterval(-600)))
        await store.flushWidgetSnapshot()
        let window = Date().addingTimeInterval(-3600)
        store.lastWidgetHousekeepingAt = window
        store.publishOutputsNow()
        await store.flushWidgetSnapshot()
        XCTAssertEqual(store.lastWidgetHousekeepingAt, window)
    }

    // W: A DST jump must not move points or fill the skipped hour; completed and active sleep share their overlap.
    func testDayPlotsMergeSleepAcrossMidnightAndDSTWithoutSerializingPrivateFields() throws {
        let baby = Baby(name: "Малыш")
        var local = Calendar(identifier: .gregorian)
        local.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = date("2026-03-08T08:00:00Z")
        let start = date("2026-03-08T07:45:00Z")
        let events = [
            CareEvent(babyID: baby.id, kind: .breast, start: start, note: "SECRET"),
            CareEvent(babyID: baby.id, kind: .sleep, start: start),
            CareEvent(babyID: baby.id, kind: .sleep, start: date("2026-03-08T07:15:00Z")),
            CareEvent(babyID: baby.id, kind: .sleep, start: date("2026-03-08T04:00:00Z"),
                      end: date("2026-03-08T07:30:00Z")),
            CareEvent(babyID: baby.id, kind: .bottle, start: start, end: start, note: "SECRET"),
            CareEvent(babyID: baby.id, kind: .diaper, start: start, end: start, diaperType: .mixed,
                      stoolDetails: StoolDetails(containsBlood: true)),
            CareEvent(babyID: UUID(), kind: .bottle, start: start, end: start),
        ]
        let candidate = WidgetSnapshot(baby: baby, events: events, generatedAt: now.addingTimeInterval(300))
        let encoded = try JSONEncoder().encode(candidate.forPublication())
        let snapshot = try JSONDecoder().decode(WidgetSnapshot.self, from: encoded)
        let summary = snapshot.summary(at: now, calendar: local)
        XCTAssertEqual(snapshot.events.count, 3)
        XCTAssertEqual(summary.feeds, 1)
        XCTAssertEqual(summary.day.feedingHours, [3.75])
        XCTAssertEqual(summary.wetDiapers, 1)
        XCTAssertEqual(summary.day.wetHours, [3.75])
        XCTAssertEqual(summary.lastStool?.id, summary.lastWetDiaper?.id)
        XCTAssertEqual(summary.activeEvents.filter { $0.kind == .sleep }.map(\.start), [start])
        XCTAssertEqual(summary.sleepSeconds, 150 * 60)
        XCTAssertEqual(summary.day.sleepSeconds, 180 * 60)
        XCTAssertEqual(summary.day.sleepHours, [0 ..< 2, 3 ..< 4])
        XCTAssertEqual(summary.lastFeeding?.kind, .bottle)
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(json.contains("SECRET"))
        XCTAssertFalse(json.contains("parentProfiles"))
        XCTAssertFalse(json.contains("note"))
        XCTAssertTrue(json.contains("\"diaperType\":\"mixed\""))
        XCTAssertFalse(json.contains("\"stoolDetails\""))
    }

    @MainActor
    func testOfflineDiskRelaunchRebuildsDeletedCacheFromSQLite() async throws {
        let previousSelection = UserDefaults.standard.object(forKey: "selectedBaby")
        defer { UserDefaults.standard.set(previousSelection, forKey: "selectedBaby") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("Database")
        let widgetDirectory = root.appendingPathComponent("Widgets")
        let cache = WidgetSnapshotStore(directory: widgetDirectory)
        let original = Persistence(directory: database, cloudEnabled: false)
        let store = AppStore(persistence: original, widgetSnapshotStore: cache)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        let start = Date().addingTimeInterval(-600)
        let feed = CareEvent(babyID: baby.id, kind: .bottle, start: start, end: start, volumeML: 110)
        try store.save(feed)
        await store.flushWidgetSnapshot()
        XCTAssertTrue(FileManager.default
            .fileExists(atPath: database.appendingPathComponent("Malysh-private.sqlite").path))
        original.container.viewContext.reset()
        for persistentStore in original.container.persistentStoreCoordinator.persistentStores {
            try original.container.persistentStoreCoordinator.remove(persistentStore)
        }
        try FileManager.default.removeItem(at: widgetDirectory)
        XCTAssertNil(try cache.read())
        let reopened = Persistence(directory: database, cloudEnabled: false)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let reminders = FeedingReminderService(defaults: defaults, scheduler: IsolatedFeedingReminderScheduler(
            authorization: .unavailable, liveActivitiesEnabled: false
        ))
        reminders.setShowsInterval(true)
        let relaunched = AppStore(persistence: reopened, widgetSnapshotStore: cache, feedingReminders: reminders)
        await relaunched.load()
        await relaunched.flushWidgetSnapshot()
        XCTAssertTrue(relaunched.ready)
        XCTAssertFalse(reopened.cloudEnabled)
        XCTAssertEqual(relaunched.baby?.id, baby.id)
        XCTAssertEqual(try cache.read()?.summary().lastFeeding?.id, feed.id)
        XCTAssertEqual(try cache.read()?.summary().lastFeeding?.volumeML, 110)
        XCTAssertEqual(try cache.read()?.nextFeedingAt, start.addingTimeInterval(180 * 60))

        reminders.setIntervalMinutes(120)
        relaunched.publishOutputsNow()
        await relaunched.flushWidgetSnapshot()
        XCTAssertEqual(try cache.read()?.nextFeedingAt, start.addingTimeInterval(120 * 60))
        XCTAssertEqual(try cache.read()?.summary(at: start.addingTimeInterval(60 * 60)).feedingProgress, 0.5)
        reminders.setShowsInterval(false)
        relaunched.publishOutputsNow()
        await relaunched.flushWidgetSnapshot()
        XCTAssertNil(try cache.read()?.nextFeedingAt)

        // W: switching source republishes the deadline and elapsed anchor without changing the day plot.
        reminders.setIncludesBreastfeeding(false)
        reminders.setShowsInterval(true)
        let breast = CareEvent(babyID: baby.id, kind: .breast,
                               start: start.addingTimeInterval(60), end: start.addingTimeInterval(120))
        try relaunched.save(breast)
        await relaunched.flushWidgetSnapshot()
        let bottleOnly = try XCTUnwrap(cache.read())
        XCTAssertFalse(bottleOnly.includesBreastfeeding)
        XCTAssertEqual(bottleOnly.summary().lastFeeding?.id, feed.id)
        XCTAssertEqual(bottleOnly.nextFeedingAt, start.addingTimeInterval(120 * 60))

        reminders.setIncludesBreastfeeding(true)
        relaunched.publishOutputsNow()
        await relaunched.flushWidgetSnapshot()
        let combined = try XCTUnwrap(cache.read())
        XCTAssertEqual(combined.summary().lastFeeding?.id, breast.id)
        XCTAssertEqual(combined.summary().day, bottleOnly.summary().day)
        XCTAssertEqual(combined.nextFeedingAt, breast.feedingReferenceDate.addingTimeInterval(120 * 60))

        // W: a feed excluded from reminders stays «Последнее кормление» while the interval
        // moves to the previous counted feed; the snapshot keeps the row for history and
        // totals, and clearing the flag restores the same deadline.
        var excluded = try XCTUnwrap(relaunched.selectedEvent(id: breast.id))
        excluded.excludedFromReminders = true
        try relaunched.save(excluded)
        await relaunched.flushWidgetSnapshot()
        let withSnack = try XCTUnwrap(cache.read())
        XCTAssertEqual(withSnack.summary().lastFeeding?.id, breast.id)
        XCTAssertEqual(withSnack.nextFeedingAt, start.addingTimeInterval(120 * 60))
        let snackProgress = try XCTUnwrap(withSnack.summary(at: start.addingTimeInterval(60 * 60)).feedingProgress)
        XCTAssertEqual(snackProgress, 0.5, accuracy: 0.001)
        XCTAssertEqual(withSnack.summary().day, combined.summary().day)
        XCTAssertEqual(withSnack.events.first { $0.id == breast.id }?.excludedFromReminders, true)
        XCTAssertNil(withSnack.events.first { $0.id == feed.id }?.excludedFromReminders)

        excluded.excludedFromReminders = false
        try relaunched.save(excluded)
        await relaunched.flushWidgetSnapshot()
        let restored = try XCTUnwrap(cache.read())
        XCTAssertEqual(restored.summary().lastFeeding?.id, breast.id)
        XCTAssertEqual(restored.nextFeedingAt, combined.nextFeedingAt)
    }

    @MainActor
    func testSnapshotFollowsSelectedDiaryAcrossRelaunch() async throws {
        let previousSelection = UserDefaults.standard.object(forKey: "selectedBaby")
        defer { UserDefaults.standard.set(previousSelection, forKey: "selectedBaby") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = WidgetSnapshotStore(directory: directory.appendingPathComponent("Widgets"))
        let persistence = Persistence(directory: directory.appendingPathComponent("Database"), cloudEnabled: false)
        let store = AppStore(persistence: persistence, widgetSnapshotStore: cache)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        let size = CGSize(width: 240, height: 120)
        let thumbnail = try XCTUnwrap(UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemRed.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }.jpegData(compressionQuality: 0.9))
        let photo = BabyPhoto(babyID: baby.id, capturedAt: Date(), addedBy: "PRIVATE AUTHOR",
                              pixelWidth: 240, pixelHeight: 120, caption: "PRIVATE CAPTION")
        try persistence.savePhoto(photo, imageData: Data(), thumbnailData: thumbnail)
        try await store.refresh()
        store.publishOutputsNow()
        await store.flushWidgetAvatar()
        XCTAssertEqual(try cache.read()?.babyID, baby.id)
        let avatar = try XCTUnwrap(cache.read()?.avatarJPEG)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(avatar as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 96)
        XCTAssertEqual(image.height, 48)

        let other = Baby(name: "Другой", pinnedPhotoID: photo.id)
        try persistence.saveBaby(other)
        let corruptPhoto = BabyPhoto(babyID: other.id, capturedAt: Date(), addedBy: "PRIVATE AUTHOR",
                                     pixelWidth: 240, pixelHeight: 120)
        try persistence.savePhoto(corruptPhoto, imageData: thumbnail, thumbnailData: Data())
        let event = CareEvent(babyID: other.id, kind: .diaper, start: Date().addingTimeInterval(-60), end: Date())
        try persistence.saveEvent(event)
        try await store.refresh()
        store.publishOutputsNow()
        store.select(other.id)
        await store.flushWidgetSnapshot()
        XCTAssertEqual(try cache.read()?.babyID, other.id)
        XCTAssertEqual(try cache.read()?.events.map(\.id), [event.id])
        XCTAssertNil(try cache.read()?.avatarJPEG)
        let published = try XCTUnwrap(cache.read())
        store.publishOutputsNow()
        await store.flushWidgetSnapshot()
        XCTAssertEqual(try cache.read(), published)

        let relaunched = AppStore(persistence: persistence, widgetSnapshotStore: cache)
        await relaunched.load()
        await relaunched.flushWidgetSnapshot()
        XCTAssertEqual(relaunched.selectedID, other.id)
        XCTAssertEqual(try cache.read()?.babyID, other.id)
        XCTAssertNil(try cache.read()?.avatarJPEG)

        relaunched.select(baby.id)
        await relaunched.flushWidgetAvatar()
        XCTAssertEqual(try cache.read()?.avatarJPEG, avatar)
        try persistence.deletePhoto(id: photo.id)
        try await relaunched.refresh()
        relaunched.publishOutputsNow()
        await relaunched.flushWidgetSnapshot()
        XCTAssertEqual(try cache.read()?.babyID, baby.id)
        XCTAssertNil(try cache.read()?.avatarJPEG)
    }
}
