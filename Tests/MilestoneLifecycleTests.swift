import Foundation
@testable import Malysh
import UserNotifications
import XCTest

@MainActor
final class MilestoneLifecycleTests: XCTestCase {
    // MI-U: changing selection while a repository request is suspended must clear the old route's projection.
    func testPendingOldSelectionCannotPublishTodayOrResolveItsRoute() async throws {
        let now = Date()
        let first = try childWithWeekEndingToday(now: now, key: 1)
        let second = try childWithWeekEndingToday(now: now, key: 2)
        let firstSnapshot = try snapshot(for: first, now: now)
        let secondSnapshot = try snapshot(for: second, now: now)
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        try persistence.saveBaby(first)
        try persistence.saveBaby(second)
        let repository = MilestoneRepositoryStub(snapshots: [firstSnapshot, secondSnapshot])
        let store = AppStore(
            persistence: persistence,
            milestonesEnabled: true,
            milestoneRepository: repository,
            milestonePersonalStore: personalStore()
        )
        await store.load(checkCloudAccount: false)
        try store.selectAndReload(first.id)
        let started = expectation(description: "first child generation is suspended")
        repository.onHold = { started.fulfill() }
        repository.holdBabyID = first.id
        defer { repository.release() }
        await fulfillment(of: [started], timeout: 5)

        let inbox = WidgetRouteInbox(milestonesEnabled: true)
        inbox.receive(MilestoneRoute(id: firstSnapshot.id))
        try store.selectAndReload(second.id)
        XCTAssertNil(store.todayMilestone)
        XCTAssertNil(store.milestoneSnapshot(for: firstSnapshot.id))
        XCTAssertFalse(store.milestonesLoaded)
        repository.release()
        await waitForMilestones(in: store)
        XCTAssertEqual(store.todayMilestone?.id, secondSnapshot.id)
        XCTAssertNil(store.milestoneSnapshot(for: firstSnapshot.id))
        XCTAssertEqual(inbox.takeMilestone()?.id, firstSnapshot.id)
        XCTAssertNil(inbox.pendingMilestone)

        store.markMilestoneViewed(secondSnapshot.id)
        XCTAssertNil(store.todayMilestone)
        XCTAssertEqual(store.milestones, [secondSnapshot])
    }

    // MI-U: losing the confirmed account invalidates an in-flight request even though the private root is still present.
    func testAccountLossWhileGenerationIsPendingHidesOldScope() async throws {
        let now = Date()
        let baby = try childWithWeekEndingToday(now: now, key: 1)
        let snapshot = try snapshot(for: baby, now: now)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "parent-a" }
        try await persistence.load()
        try persistence.saveBaby(baby)
        persistence.rememberCurrentUserRecordName("parent-a")
        let repository = MilestoneRepositoryStub(snapshots: [snapshot])
        let store = AppStore(
            persistence: persistence,
            milestonesEnabled: true,
            milestoneRepository: repository,
            milestonePersonalStore: personalStore()
        )
        let started = expectation(description: "generation under parent A")
        repository.holdBabyID = baby.id
        repository.onHold = { started.fulfill() }
        defer { repository.release() }
        await store.load(checkCloudAccount: false)
        store.applyVerifiedPartnerAccount("parent-a", previous: nil)
        store.scheduleMilestoneRefresh(.access)
        await fulfillment(of: [started], timeout: 5)
        store.handleCloudAccountChange()
        repository.release()
        await repository.waitForPendingOperations()
        XCTAssertNil(store.todayMilestone)
        XCTAssertNil(store.milestoneSnapshot(for: snapshot.id))
        XCTAssertFalse(store.milestonesLoaded)
    }

    // MI-U: the first view and offer survive reopening defaults, without suppressing another parent's card.
    func testPersonalStateIsIndependentForEachParentAndChild() {
        let (defaults, personal) = makeDefaults()
        let father = MilestoneViewerID(rawValue: "icloud:parent-a")
        let mother = MilestoneViewerID(rawValue: "icloud:parent-b")
        let id = MilestoneID(babyID: MilestoneFixture.uuid(1), kind: .week01)
        let otherID = MilestoneID(babyID: MilestoneFixture.uuid(2), kind: .week01)
        let first = MilestoneFixture.date("2024-02-07T10:00:00Z")
        personal.markNotificationOffered(id, viewer: father, at: first)
        personal.markNotificationOffered(id, viewer: father, at: first + 1)
        personal.markViewed(id, viewer: father, at: first + 2)
        personal.markViewed(id, viewer: father, at: first + 3)

        let reopened = MilestonePersonalStore(defaults: defaults)
        XCTAssertEqual(reopened.state(for: id, viewer: father),
                       MilestonePersonalState(viewedAt: first + 2, offeredNotificationAt: first))
        XCTAssertEqual(reopened.state(for: id, viewer: mother),
                       MilestonePersonalState(viewedAt: nil, offeredNotificationAt: nil))
        XCTAssertEqual(reopened.state(for: otherID, viewer: father),
                       MilestonePersonalState(viewedAt: nil, offeredNotificationAt: nil))
    }

    // MI-U: Cold requests carry identity only; date changes replace the same notification ID.
    func testNotificationIdentityPrivacyAndInboxLatestRequest() throws {
        let baby = MilestoneFixture.edgeCases().baby
        let window = try XCTUnwrap(MilestoneCalendar.windows(for: baby).first)
        let zone = try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))
        let request = MilestoneNotification.request(for: window, timeZone: zone)
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(trigger.dateComponents.year, 2024)
        XCTAssertEqual(trigger.dateComponents.month, 2)
        XCTAssertEqual(trigger.dateComponents.day, 7)
        XCTAssertEqual(trigger.dateComponents.hour, 10)
        XCTAssertNil(trigger.dateComponents.timeZone)
        XCTAssertEqual(request.content.title, "Первая неделя! 🎉")
        let monthWindow = try XCTUnwrap(MilestoneCalendar.windows(for: baby).first { $0.id.kind == .month02 })
        XCTAssertEqual(MilestoneNotification.request(for: monthWindow, timeZone: zone).content.title,
                       "Уже 2 месяца! 🎉")
        XCTAssertFalse(trigger.repeats)
        XCTAssertEqual(request.identifier, "milestone.\(baby.id.uuidString).week01")
        XCTAssertEqual(request.content.userInfo["milestoneBabyID"] as? String, baby.id.uuidString)
        XCTAssertEqual(request.content.userInfo["milestoneKind"] as? String, "week01")
        XCTAssertEqual(
            request.content.userInfo[MilestoneNotification.localizationVersionKey] as? Int,
            MilestoneNotification.currentLocalizationVersion
        )
        XCTAssertTrue(MilestoneNotification.hasCurrentLocalizationFormat(request))
        let legacyContent = try XCTUnwrap(request.content.mutableCopy() as? UNMutableNotificationContent)
        legacyContent.userInfo.removeValue(forKey: MilestoneNotification.localizationVersionKey)
        let legacyRequest = UNNotificationRequest(
            identifier: request.identifier, content: legacyContent, trigger: trigger
        )
        XCTAssertFalse(MilestoneNotification.hasCurrentLocalizationFormat(legacyRequest))
        let route = try XCTUnwrap(MilestoneNotification.route(from: request))
        XCTAssertEqual(route.id, window.id)
        let malformed = UNNotificationRequest(identifier: "foreign", content: request.content, trigger: trigger)
        XCTAssertNil(MilestoneNotification.route(from: malformed))

        var edited = baby
        edited.birthDay = CivilDay(date: MilestoneFixture.date("2024-02-01T16:00:00Z"), timeZone: zone)
        let newWindow = try XCTUnwrap(MilestoneCalendar.windows(for: edited).first)
        let replacement = MilestoneNotification.request(for: newWindow, timeZone: zone)
        XCTAssertEqual(replacement.identifier, request.identifier)
        XCTAssertNotEqual(
            (replacement.trigger as? UNCalendarNotificationTrigger)?.dateComponents,
            trigger.dateComponents
        )

        let inbox = WidgetRouteInbox(milestonesEnabled: true)
        let widget = WidgetRoute(.today, babyID: baby.id)
        inbox.receive(route)
        XCTAssertEqual(inbox.pendingMilestone, route)
        inbox.receive(widget)
        XCTAssertNil(inbox.pendingMilestone)
        inbox.receive(route)
        XCTAssertNil(inbox.pending)
        XCTAssertEqual(inbox.takeMilestone(), route)
        XCTAssertNil(inbox.takeMilestone())
    }

    // MI-U: a confirmed child and ordinary diary activity must not start milestone repository work.
    func testDisabledMilestonesDoNotUseRepositoryDuringDiaryLifecycle() async throws {
        let baby = try childWithWeekEndingToday(now: Date(), key: 1)
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        try persistence.saveBaby(baby)
        let repository = MilestoneRepositoryStub(snapshots: [])
        let called = expectation(description: "disabled milestone repository was called")
        called.isInverted = true
        called.assertForOverFulfill = false
        repository.onCall = { called.fulfill() }
        defer { repository.onCall = nil }
        let store = AppStore(persistence: persistence, milestonesEnabled: false, milestoneRepository: repository)

        await store.load(checkCloudAccount: false)
        XCTAssertEqual(store.baby?.id, baby.id)
        let event = CareEvent(babyID: baby.id, kind: .diaper, diaperType: .wet)
        try store.save(event)
        XCTAssertEqual(store.eventsByID[event.id]?.id, event.id)
        store.scheduleMilestoneRefresh(.foreground)

        await fulfillment(of: [called], timeout: 1)
        XCTAssertFalse(store.canOpenMilestones(for: baby.id))
        XCTAssertFalse(store.milestonesLoaded)
        XCTAssertNil(store.todayMilestone)
    }

    // MI-U: ignoring a stale notification must leave ordinary cold-launch navigation intact.
    func testDisabledMilestoneRoutePreservesPendingWidgetAndHealthRoutes() throws {
        let babyID = MilestoneFixture.uuid(1)
        let milestone = MilestoneRoute(id: MilestoneID(babyID: babyID, kind: .week01))
        let widget = WidgetRoute(.today, babyID: babyID)
        let healthURL = HealthLink.visitURL(babyID: babyID, visitID: MilestoneFixture.uuid(2))
        let health = try XCTUnwrap(HealthLink(url: healthURL))
        let inbox = WidgetRouteInbox(milestonesEnabled: false)

        inbox.receive(widget)
        inbox.receive(milestone)
        XCTAssertNil(inbox.takeMilestone())
        XCTAssertEqual(inbox.take(), widget)

        inbox.receive(healthURL)
        inbox.receive(milestone)
        XCTAssertNil(inbox.takeMilestone())
        XCTAssertEqual(inbox.pendingHealth, health)
    }

    private func waitForMilestones(in store: AppStore) async {
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated { store.milestonesLoaded }
        }, object: nil)
        await fulfillment(of: [loaded], timeout: 5)
    }

    private func childWithWeekEndingToday(now: Date, key: Int) throws -> Baby {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let birthday = try XCTUnwrap(calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)))
        var baby = Baby(
            id: MilestoneFixture.uuid(key),
            name: "Малыш \(key)",
            birthDate: birthday,
            birthDateConfirmed: true
        )
        baby.birthDay = CivilDay(date: birthday, timeZone: calendar.timeZone)
        baby.birthTime = CivilTime(date: birthday, calendar: calendar)
        baby.birthTimeZoneIdentifier = calendar.timeZone.identifier
        return baby
    }

    private func snapshot(for baby: Baby, now: Date) throws -> MilestoneSnapshot {
        let window = try XCTUnwrap(MilestoneCalendar.windows(for: baby).first)
        let payload = MilestoneAggregation.makePayload(
            window: window, babyName: baby.name, events: [], measurements: [], asOf: now, status: .preliminary
        )
        return MilestoneSnapshot(payload: payload, generatedAt: now, revision: 1)
    }

    private func makeDefaults() -> (UserDefaults, MilestonePersonalStore) {
        let suite = "MilestoneLifecycleTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return (defaults, MilestonePersonalStore(defaults: defaults))
    }

    private func personalStore() -> MilestonePersonalStore {
        makeDefaults().1
    }
}

@MainActor
private final class MilestoneRepositoryStub: MilestoneRepository {
    let snapshots: [MilestoneSnapshot]
    var holdBabyID: UUID?
    var onHold: (() -> Void)?
    var onCall: (() -> Void)?
    private var held: CheckedContinuation<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(snapshots: [MilestoneSnapshot]) {
        self.snapshots = snapshots
    }

    func fetch(babyID _: UUID, generation _: UUID) async throws -> [MilestoneSnapshot] {
        onCall?()
        return []
    }

    func generate(babyID: UUID, generation _: UUID, asOf _: Date) async throws -> [MilestoneSnapshot] {
        onCall?()
        if babyID == holdBabyID {
            await withCheckedContinuation {
                held = $0
                onHold?()
            }
        }
        return snapshots.filter { $0.id.babyID == babyID }
    }

    func refresh(id: MilestoneID, generation _: UUID, asOf _: Date) async throws -> MilestoneSnapshot {
        onCall?()
        return try XCTUnwrap(snapshots.first { $0.id == id })
    }

    func waitForPendingOperations() async {
        onCall?()
        if held != nil {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    func release() {
        holdBabyID = nil
        held?.resume()
        held = nil
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
