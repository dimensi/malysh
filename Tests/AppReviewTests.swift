import Foundation
@testable import Malysh
import XCTest

@MainActor
final class AppReviewTests: XCTestCase {
    private var suites: [String] = []

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    override func tearDown() {
        for suite in suites {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        suites.removeAll()
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "AppReviewTests.\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    private func date(hour: Int = 12, minute: Int = 0, second: Int = 0) -> Date {
        let components = DateComponents(
            calendar: Self.utc, timeZone: TimeZone(identifier: "UTC"),
            year: 2026, month: 6, day: 15, hour: hour, minute: minute, second: second
        )
        return Self.utc.date(from: components)!
    }

    private func seed(
        _ defaults: UserDefaults,
        firstLaunch: Date,
        count: Int = 30,
        lastAttemptDate: Date? = nil,
        lastAttemptVersion: String? = nil
    ) {
        defaults.set(firstLaunch, forKey: AppReview.firstLaunchDateKey)
        defaults.set(count, forKey: AppReview.createdEntryCountKey)
        if let lastAttemptDate {
            defaults.set(lastAttemptDate, forKey: AppReview.lastAttemptDateKey)
        }
        if let lastAttemptVersion {
            defaults.set(lastAttemptVersion, forKey: AppReview.lastAttemptVersionKey)
        }
    }

    private func makeReview(
        defaults: UserDefaults,
        now: @escaping () -> Date,
        version: @escaping () -> String? = { "2.0" },
        environment: AppReviewEnvironment = .appStore,
        delay: Duration = .milliseconds(30)
    ) -> AppReview {
        AppReview(
            defaults: defaults, calendar: Self.utc, now: now, marketingVersion: version,
            environment: environment, requestDelay: delay
        )
    }

    func testAutomaticEligibilityBoundaries() {
        let day: TimeInterval = 24 * 60 * 60
        let noon = date()

        func reasons(
            now: Date,
            firstLaunch: Date? = nil,
            count: Int = 30,
            lastAttemptDate: Date? = nil,
            lastAttemptVersion: String? = "1.0",
            version: String? = "2.0",
            environment: AppReviewEnvironment = .appStore,
            isActive: Bool = true,
            timers: Bool = false,
            presentation: Bool = false
        ) -> [AppReviewBlockReason] {
            let defaults = makeDefaults()
            seed(
                defaults,
                firstLaunch: firstLaunch ?? now.addingTimeInterval(-8 * day),
                count: count,
                lastAttemptDate: lastAttemptDate ?? now.addingTimeInterval(-121 * day),
                lastAttemptVersion: lastAttemptVersion
            )
            let review = makeReview(
                defaults: defaults, now: { now }, version: { version }, environment: environment
            )
            return review.blockReasons(
                now: now, isAppActive: isActive, hasActiveTimers: timers,
                hasSystemPresentation: presentation
            )
        }

        XCTAssertEqual(reasons(now: noon), [], "Базовые условия должны разрешать запрос")
        XCTAssertTrue(reasons(
            now: noon, firstLaunch: noon.addingTimeInterval(-7 * day + 1)
        ).contains(.firstLaunchTooRecent))
        XCTAssertEqual(reasons(now: noon, firstLaunch: noon.addingTimeInterval(-7 * day)), [])
        XCTAssertTrue(reasons(now: noon, count: 29).contains(.notEnoughCreatedEntries))
        XCTAssertEqual(reasons(now: noon, count: 30), [])
        XCTAssertTrue(reasons(
            now: noon, lastAttemptDate: noon.addingTimeInterval(-120 * day + 1)
        ).contains(.lastAttemptCooldown))
        XCTAssertEqual(reasons(now: noon, lastAttemptDate: noon.addingTimeInterval(-120 * day)), [])
        XCTAssertTrue(reasons(now: noon, lastAttemptVersion: "2.0").contains(.currentVersionAttempted))
        XCTAssertTrue(reasons(now: noon, version: nil).contains(.marketingVersionUnknown))
        XCTAssertTrue(reasons(
            now: date(hour: 9, minute: 59, second: 59)
        ).contains(.outsideReviewHours))
        XCTAssertEqual(reasons(now: date(hour: 10)), [])
        XCTAssertEqual(reasons(now: date(hour: 20, minute: 59, second: 59)), [])
        XCTAssertTrue(reasons(now: date(hour: 21)).contains(.outsideReviewHours))
        XCTAssertTrue(reasons(now: noon, isActive: false).contains(.appNotActive))
        XCTAssertTrue(reasons(now: noon, timers: true).contains(.activeTimers))
        XCTAssertTrue(reasons(now: noon, presentation: true).contains(.systemPresentation))
        XCTAssertEqual(reasons(now: noon, environment: .testFlight), [.testFlight])
    }

    func testAutomaticAttemptCooldownVersionAndConcurrentScheduling() async {
        let day: TimeInterval = 24 * 60 * 60
        var now = date()
        var version = "1.0"
        let defaults = makeDefaults()
        seed(
            defaults, firstLaunch: now.addingTimeInterval(-30 * day),
            lastAttemptDate: now.addingTimeInterval(-200 * day), lastAttemptVersion: "0.9"
        )
        let review = makeReview(
            defaults: defaults, now: { now }, version: { version }, delay: .milliseconds(30)
        )
        var requests = 0
        review.setRequestReviewAction { requests += 1 }
        review.setAppActive(true)
        XCTAssertEqual(AppReview.automaticRequestDelay, .seconds(2.5))

        review.noteSuccessfulUserAction()
        XCTAssertNotNil(review.scheduledRequestID)
        // A second successful action replaces the delay instead of racing it.
        review.noteSuccessfulUserAction()
        XCTAssertEqual(requests, 0)
        await review.waitForScheduledRequest()
        XCTAssertEqual(requests, 1)
        XCTAssertNil(review.scheduledRequestID)
        XCTAssertEqual(review.lastAttemptDate, now)
        XCTAssertEqual(review.lastAttemptVersion, "1.0")

        now = now.addingTimeInterval(day)
        review.noteSuccessfulUserAction()
        await review.waitForScheduledRequest()
        XCTAssertEqual(requests, 1, "Та же версия не должна запрашиваться повторно")

        version = "1.1"
        review.noteSuccessfulUserAction()
        await review.waitForScheduledRequest()
        XCTAssertEqual(requests, 1, "Смена версии не отменяет 120-дневный интервал")

        now = now.addingTimeInterval(120 * day)
        review.noteSuccessfulUserAction()
        await review.waitForScheduledRequest()
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(review.lastAttemptDate, now)
        XCTAssertEqual(review.lastAttemptVersion, "1.1")

        now = now.addingTimeInterval(121 * day)
        review.noteSuccessfulUserAction()
        await review.waitForScheduledRequest()
        XCTAssertEqual(requests, 2, "Повтор той же версии запрещён и после паузы")
    }

    func testFirstLaunchUsesExistingStoreEvidenceWithoutInventingCount() {
        let now = date()
        let evidence = now.addingTimeInterval(-40 * 24 * 60 * 60)
        let defaults = makeDefaults()
        let existing = AppReview(
            defaults: defaults, calendar: Self.utc, now: { now }, marketingVersion: { "2.0" },
            environment: .appStore, firstLaunchEvidence: evidence
        )
        XCTAssertEqual(existing.firstLaunchDate, evidence)
        XCTAssertEqual(existing.createdEntryCount, 0)
        XCTAssertEqual(defaults.object(forKey: AppReview.firstLaunchDateKey) as? Date, evidence)
        XCTAssertNil(defaults.object(forKey: AppReview.createdEntryCountKey))

        let freshDefaults = makeDefaults()
        let fresh = AppReview(
            defaults: freshDefaults, calendar: Self.utc, now: { now }, marketingVersion: { "2.0" },
            environment: .appStore
        )
        XCTAssertEqual(fresh.firstLaunchDate, now)
        XCTAssertEqual(fresh.createdEntryCount, 0)
    }

    func testDelayedRequestIsCancelledAndRecheckedBeforeCalling() async {
        let day: TimeInterval = 24 * 60 * 60
        let now = date()
        let defaults = makeDefaults()
        seed(defaults, firstLaunch: now.addingTimeInterval(-30 * day))
        let review = makeReview(
            defaults: defaults, now: { now }, version: { "2.0" }, delay: .milliseconds(40)
        )
        var requests = 0
        review.setRequestReviewAction { requests += 1 }
        review.setAppActive(true)

        review.noteSuccessfulUserAction()
        review.setAppActive(false)
        try? await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(requests, 0)
        XCTAssertNil(review.lastAttemptDate)
        XCTAssertNil(review.scheduledRequestID)

        review.setAppActive(true)
        review.noteSuccessfulUserAction()
        review.cancelScheduledRequest()
        try? await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(requests, 0)
        XCTAssertNil(review.lastAttemptDate)

        review.hasActiveTimers = { true }
        review.noteSuccessfulUserAction()
        await review.waitForScheduledRequest()
        XCTAssertEqual(requests, 0, "Перед вызовом таймер должен быть проверен повторно")
        XCTAssertNil(review.lastAttemptDate)
        XCTAssertNil(review.scheduledRequestID)

        review.hasActiveTimers = { false }
        review.setReviewBlockingPresentation(true)
        review.noteSuccessfulUserAction()
        await review.waitForScheduledRequest()
        XCTAssertEqual(requests, 0)
        XCTAssertNil(review.lastAttemptDate)
        review.setReviewBlockingPresentation(false)

        review.noteSuccessfulUserAction()
        XCTAssertNotNil(review.scheduledRequestID)
        review.setReviewBlockingPresentation(true)
        XCTAssertNil(review.scheduledRequestID)
        try? await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(requests, 0)
        review.setReviewBlockingPresentation(false)

        review.noteSuccessfulUserAction()
        await review.waitForScheduledRequest()
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(review.lastAttemptDate, now)
    }

    func testEntryCounterCountsOnlyNewLocalEntries() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        XCTAssertEqual(store.appReview.createdEntryCount, 0)

        let first = try XCTUnwrap(store.diaper(.wet))
        XCTAssertEqual(store.appReview.createdEntryCount, 1)

        let original = try XCTUnwrap(store.selectedEvent(id: first.id))
        var edited = original
        edited.note = "Правка"
        try store.save(edited, replacing: original)
        let saved = try XCTUnwrap(store.selectedEvent(id: first.id))
        try store.save(saved)
        XCTAssertEqual(store.appReview.createdEntryCount, 1)

        XCTAssertThrowsError(try store.save(CareEvent(
            babyID: baby.id, kind: .bottle, start: Date(), volumeML: 0
        )))
        XCTAssertEqual(store.appReview.createdEntryCount, 1)

        // A CloudKit import writes through Persistence/DiaryReader, not through
        // the local user's save command.
        let synced = CareEvent(
            babyID: baby.id, kind: .bottle, start: Date().addingTimeInterval(-60), volumeML: 30,
            createdBy: EventAuthor(id: "user-partner")
        )
        try persistence.saveEvent(synced)
        try await store.refresh()
        XCTAssertEqual(store.appReview.createdEntryCount, 1)

        let importedBaby = Baby(name: "Импорт")
        let importedEvent = CareEvent(babyID: importedBaby.id, kind: .diaper, diaperType: .dirty)
        try await store.importDiary(DiarySnapshot(
            baby: importedBaby, events: [importedEvent], measurements: []
        ))
        XCTAssertEqual(store.appReview.createdEntryCount, 1)

        _ = try XCTUnwrap(store.diaper(.dirty))
        XCTAssertEqual(store.appReview.createdEntryCount, 2)
    }

    func testTestFlightNeverRequestsOrChangesReviewState() async {
        let day: TimeInterval = 24 * 60 * 60
        let now = date()
        let defaults = makeDefaults()
        seed(
            defaults, firstLaunch: now.addingTimeInterval(-30 * day),
            lastAttemptDate: now.addingTimeInterval(-day), lastAttemptVersion: "1.0"
        )
        let review = AppReview(
            defaults: defaults, calendar: Self.utc, now: { now }, marketingVersion: { "2.0" },
            environment: .testFlight, requestDelay: .milliseconds(20)
        )
        var requests = 0
        review.setRequestReviewAction { requests += 1 }
        review.setAppActive(true)
        review.recordCreatedEntry()
        review.noteSuccessfulUserAction()
        try? await Task.sleep(for: .milliseconds(60))

        XCTAssertEqual(requests, 0)
        XCTAssertNil(review.scheduledRequestID)
        XCTAssertEqual(review.createdEntryCount, 30)
        XCTAssertEqual(review.lastAttemptDate, now.addingTimeInterval(-day))
        XCTAssertEqual(review.lastAttemptVersion, "1.0")
        XCTAssertEqual(review.blockReasons(
            now: now, isAppActive: true, hasActiveTimers: false, hasSystemPresentation: false
        ), [.testFlight])

        let empty = makeDefaults()
        let fresh = AppReview(
            defaults: empty, calendar: Self.utc, now: { now }, marketingVersion: { "2.0" },
            environment: .testFlight, firstLaunchEvidence: now.addingTimeInterval(-30 * day)
        )
        fresh.setAppActive(true)
        fresh.recordCreatedEntry()
        fresh.noteSuccessfulUserAction()
        XCTAssertNil(empty.object(forKey: AppReview.firstLaunchDateKey))
        XCTAssertNil(empty.object(forKey: AppReview.createdEntryCountKey))
        XCTAssertNil(empty.object(forKey: AppReview.lastAttemptDateKey))
        XCTAssertNil(empty.object(forKey: AppReview.lastAttemptVersionKey))
    }

    #if DEBUG
        func testDebugEnvironmentPreviewPersists() {
            let now = date()
            let defaults = makeDefaults()
            let review = makeReview(defaults: defaults, now: { now }, version: { "2.0" })

            review.setDebugEnvironment(.testFlight)
            XCTAssertFalse(review.environment.allowsReview)
            XCTAssertEqual(
                defaults.string(forKey: AppReview.debugEnvironmentKey), AppReviewEnvironment.testFlight.rawValue
            )
            let reloaded = AppReview(
                defaults: defaults, calendar: Self.utc, now: { now }, marketingVersion: { "2.0" }
            )
            XCTAssertEqual(reloaded.environment, .testFlight)

            review.setDebugEnvironment(.appStore)
            XCTAssertTrue(review.environment.allowsReview)
            review.setDebugEnvironment(.debug)
            XCTAssertNil(defaults.string(forKey: AppReview.debugEnvironmentKey))
            XCTAssertEqual(review.environment, .debug)

            let testFlightInstall = AppReview(
                defaults: defaults, calendar: Self.utc, now: { now }, marketingVersion: { "2.0" },
                environment: .testFlight
            )
            testFlightInstall.setDebugEnvironment(.debug)
            XCTAssertEqual(
                defaults.string(forKey: AppReview.debugEnvironmentKey), AppReviewEnvironment.debug.rawValue
            )
        }

        func testDebugResetClearsStateAndRestartsClock() {
            let day: TimeInterval = 24 * 60 * 60
            var now = date()
            let defaults = makeDefaults()
            seed(
                defaults, firstLaunch: now.addingTimeInterval(-30 * day),
                lastAttemptDate: now.addingTimeInterval(-200 * day), lastAttemptVersion: "0.9"
            )
            let review = makeReview(defaults: defaults, now: { now }, version: { "2.0" })

            now = now.addingTimeInterval(5)
            review.resetForDebug()
            XCTAssertEqual(review.createdEntryCount, 0)
            XCTAssertNil(review.lastAttemptDate)
            XCTAssertNil(review.lastAttemptVersion)
            XCTAssertEqual(review.firstLaunchDate, now)
            XCTAssertEqual(defaults.integer(forKey: AppReview.createdEntryCountKey), 0)
            XCTAssertNil(defaults.object(forKey: AppReview.lastAttemptDateKey))
            XCTAssertNil(defaults.object(forKey: AppReview.lastAttemptVersionKey))
        }

        func testDebugForcedAttemptRecordsCurrentVersion() {
            let now = date()
            let defaults = makeDefaults()
            let review = makeReview(defaults: defaults, now: { now }, version: { "2.0" })
            let forcedAt = now.addingTimeInterval(5)

            XCTAssertTrue(review.recordForcedAttempt(at: forcedAt))
            XCTAssertEqual(review.lastAttemptDate, forcedAt)
            XCTAssertEqual(review.lastAttemptVersion, "2.0")
            XCTAssertEqual(defaults.object(forKey: AppReview.lastAttemptDateKey) as? Date, forcedAt)
            XCTAssertEqual(defaults.string(forKey: AppReview.lastAttemptVersionKey), "2.0")
            XCTAssertTrue(review.blockReasons(
                now: forcedAt, isAppActive: true, hasActiveTimers: false, hasSystemPresentation: false
            ).contains(.currentVersionAttempted))
        }
    #endif

    func testManualReviewURL() {
        let url = AppReview.writeReviewURL
        XCTAssertEqual(
            url.absoluteString, "https://apps.apple.com/app/id6830627364?action=write-review"
        )
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        XCTAssertEqual(components?.scheme, "https")
        XCTAssertEqual(components?.host, "apps.apple.com")
        XCTAssertEqual(components?.path, "/app/id6830627364")
        XCTAssertEqual(components?.queryItems, [URLQueryItem(name: "action", value: "write-review")])
    }

    func testDistributionDetection() {
        XCTAssertEqual(
            AppReviewEnvironment.environment(
                forReceiptURL: URL(fileURLWithPath: "/private/var/containers/sandboxReceipt")
            ),
            .testFlight
        )
        XCTAssertEqual(
            AppReviewEnvironment.environment(forReceiptURL: URL(fileURLWithPath: "/private/var/containers/receipt")),
            .appStore
        )
        XCTAssertEqual(
            AppReviewEnvironment.environment(forReceiptURL: nil), .testFlight,
            "Без чека iOS-сборка не должна считаться App Store"
        )
        XCTAssertFalse(AppReviewEnvironment.testFlight.allowsReview)
        XCTAssertTrue(AppReviewEnvironment.appStore.allowsReview)
        XCTAssertTrue(AppReviewEnvironment.debug.allowsReview)
        XCTAssertTrue(AppReview.allowsReviewTestingTools(for: .testFlight))
        XCTAssertFalse(AppReview.allowsReviewTestingTools(for: .appStore))
        XCTAssertFalse(AppReview.allowsReviewTestingTools(for: .debug))
    }
}
