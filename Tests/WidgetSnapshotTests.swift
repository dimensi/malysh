import ImageIO
@testable import Malysh
import UIKit
import XCTest

final class WidgetSnapshotTests: XCTestCase {
    func testFullHistoryPreservesDiaperAnchorsAlongsideFeedAndSleep() throws {
        let baby = Baby(name: "Малыш")
        let now = Date()
        let old = now.addingTimeInterval(-20 * 86400)
        let wet = CareEvent(babyID: baby.id, kind: .diaper, start: old, diaperType: .mixed)
        let dirty = CareEvent(babyID: baby.id, kind: .diaper, start: old.addingTimeInterval(60), diaperType: .dirty)
        let sleep = CareEvent(babyID: baby.id, kind: .sleep, start: old, end: old.addingTimeInterval(3600))
        let bottles = (0 ..< WidgetSnapshot.historyLimit).map { index in
            CareEvent(babyID: baby.id, kind: .bottle, start: now.addingTimeInterval(-Double(index)))
        }
        let latestFeed = try CareEvent(id: XCTUnwrap(UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")),
                                       babyID: baby.id, kind: .breast, start: old, end: now)
        let latestWake = CareEvent(babyID: baby.id, kind: .sleep, start: old.addingTimeInterval(-86400), end: now)
        let snapshot = WidgetSnapshot(baby: baby, events: bottles + [wet, dirty, sleep, latestFeed, latestWake],
                                      generatedAt: now)
        XCTAssertEqual(snapshot.events.count, WidgetSnapshot.historyLimit)
        XCTAssertEqual(Set(snapshot.events.map(\.id)).count, WidgetSnapshot.historyLimit)
        XCTAssertEqual(snapshot.summary(at: now).lastFeeding?.id, latestFeed.id)
        XCTAssertEqual(snapshot.summary(at: now).lastSleep?.id, latestWake.id)
        XCTAssertEqual(snapshot.summary(at: now).lastWetDiaper?.id, wet.id)
        XCTAssertEqual(snapshot.events.first { $0.kind == .diaper && $0.diaperType == .dirty }?.id, dirty.id)
        XCTAssertEqual(snapshot.summary(at: now).recentEvents.map(\.id), Array(bottles.prefix(3)).map(\.id))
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

    private func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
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

    // PR: a pending partner timer reaches the widget snapshot without a local row.
    @MainActor
    func testWidgetSnapshotCarriesPendingPartnerTimer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = WidgetSnapshotStore(directory: directory)
        let store = AppStore(persistence: Persistence(inMemory: true), widgetSnapshotStore: cache)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let pending = CareEvent(babyID: babyID, kind: .sleep, start: Date().addingTimeInterval(-300))
        store.pendingPartnerEventsLoader = { [pending] }
        await store.refreshPendingPartnerEvents()
        store.publishOutputsNow()
        await store.flushWidgetSnapshot()
        XCTAssertEqual(try cache.read()?.activeEvents.first?.id, pending.id)
        XCTAssertTrue(try store.persistence.events(babyID: babyID).isEmpty)
    }

    func testCompletedEventsOnlyAndPrivateFieldsAreNotSerialized() throws {
        let baby = Baby(name: "Малыш")
        let now = date("2026-11-04T12:00:00Z")
        let start = now.addingTimeInterval(-3600)
        let events = [
            CareEvent(babyID: baby.id, kind: .breast, start: start, note: "SECRET"),
            CareEvent(babyID: baby.id, kind: .sleep, start: start),
            CareEvent(babyID: baby.id, kind: .bottle, start: start, end: start, note: "SECRET"),
            CareEvent(babyID: baby.id, kind: .diaper, start: start, end: start, diaperType: .mixed),
            CareEvent(babyID: UUID(), kind: .bottle, start: start, end: start),
        ]
        let snapshot = WidgetSnapshot(baby: baby, events: events, generatedAt: now)
        let summary = snapshot.summary(at: now, calendar: calendar())
        XCTAssertEqual(snapshot.events.count, 2)
        XCTAssertEqual(summary.feeds, 1)
        XCTAssertEqual(summary.wetDiapers, 1)
        XCTAssertEqual(summary.sleepSeconds, 0)
        XCTAssertEqual(summary.lastFeeding?.kind, .bottle)
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(snapshot), encoding: .utf8))
        XCTAssertFalse(json.contains("SECRET"))
        XCTAssertFalse(json.contains("parentProfiles"))
        XCTAssertFalse(json.contains("note"))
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
        reminders.setShowsInterval(false)
        relaunched.publishOutputsNow()
        await relaunched.flushWidgetSnapshot()
        XCTAssertNil(try cache.read()?.nextFeedingAt)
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
