@testable import Malysh
import XCTest

@MainActor
final class DiaryExportIntentTests: XCTestCase {
    func testColdStoresOnlyOpenDoesNotBuildTheHistoryProjection() async throws {
        let persistence = Persistence(inMemory: true)
        let runtime = CareActivityRuntime(persistence: persistence)
        XCTAssertFalse(persistence.isLoaded)

        try await runtime.ensureStoresOpen()
        let diary = Baby(name: "Тестовый дневник")
        try persistence.saveBaby(diary)
        let generation = persistence.generation
        XCTAssertFalse(runtime.store.ready)
        XCTAssertNil(runtime.store.selectedID)

        await runtime.ensureReady(checkCloudAccount: false)
        XCTAssertTrue(runtime.store.ready)
        XCTAssertEqual(persistence.generation, generation)
        XCTAssertEqual(runtime.store.selectedID, diary.id)
    }

    func testShortcutUsesOnlyExplicitOptedInProfileAndCanRetryAfterUnlock() async throws {
        let receiver = try DiaryAutoExportStub.Receiver()
        let chosenURL = receiver.url.appendingPathComponent("chosen")
        let shown = DiaryAutoExportBinding(diaryID: UUID(), scope: "shown")
        let chosen = DiaryAutoExportBinding(diaryID: UUID(), scope: "chosen")
        let disabled = DiaryAutoExportBinding(diaryID: UUID(), scope: "disabled")
        let state = ExportAccess()
        let keychainService = "DiaryExportIntentTests.\(UUID())"
        let cutoff = Date(timeIntervalSince1970: 1_800_000_000)
        defer {
            let keychain = DiaryAutoExportKeychain(service: keychainService)
            for binding in [shown, chosen, disabled] {
                try? keychain.remove(for: binding.diaryID)
            }
        }
        let service = DiaryAutoExport(
            authorize: { await state.entitled },
            revalidate: { binding in try await state.validate(binding) },
            read: { binding, range, cutoff in try await state.read(binding, range, cutoff) },
            keychainService: keychainService,
            protocolClasses: [DiaryAutoExportStub.self],
            now: { cutoff }
        )
        let shownProfile = try await service.save(
            for: shown, url: receiver.url.appendingPathComponent("shown").absoluteString,
            token: .keep, period: .last7Days
        )
        let chosenProfile = try await service.save(
            for: chosen, url: chosenURL.absoluteString, token: .replace("receiver-token"), period: .yesterday
        )
        let disabledProfile = try await service.save(
            for: disabled, url: receiver.url.appendingPathComponent("disabled").absoluteString,
            token: .keep, period: .today
        )
        let shownTest = try await service.testConnection(for: shown, revision: shownProfile.revision)
        let chosenTest = try await service.testConnection(for: chosen, revision: chosenProfile.revision)
        XCTAssertNil(shownTest.failure)
        XCTAssertNil(chosenTest.failure)
        _ = try await service.setEnabled(true, for: shown, revision: shownProfile.revision)
        _ = try await service.setEnabled(true, for: chosen, revision: chosenProfile.revision)
        let shortcut = DiaryExportShortcut(service: service, descriptor: { binding in
            try await state.validate(binding)
            return .init(name: "Дневник", kind: .shared)
        })

        let duplicates = try await shortcut.profiles(matching: [shownProfile.id, chosenProfile.id])
        XCTAssertEqual(duplicates.map(\.id), [shownProfile.id, chosenProfile.id])
        XCTAssertEqual(duplicates.map(\.detail), [
            "Общий iCloud · \(shownProfile.id.uuidString.prefix(8))",
            "Общий iCloud · \(chosenProfile.id.uuidString.prefix(8))",
        ])

        await state.revoke(shown)
        let listed = try await shortcut.profiles(matching: [shownProfile.id, chosenProfile.id, disabledProfile.id])
        XCTAssertEqual(listed.map(\.id), [chosenProfile.id])
        XCTAssertEqual(listed.map(\.name), ["Дневник"])
        XCTAssertEqual(listed.map(\.detail), ["Общий iCloud · \(chosenProfile.id.uuidString.prefix(8))"])
        await assertFailure(.profileChanged) { try await shortcut.send(profileID: UUID(), period: .yesterday) }
        await assertFailure(.profileChanged) {
            try await shortcut.send(profileID: disabledProfile.id, period: .yesterday)
        }
        await assertFailure(.diaryUnavailable) {
            try await shortcut.send(profileID: shownProfile.id, period: .last7Days)
        }

        await state.setEntitled(false)
        await assertFailure(.notEntitled) { try await shortcut.send(profileID: chosenProfile.id, period: .yesterday) }
        await state.setEntitled(true)
        await state.setProtected(true)
        await assertFailure(.protectedDataUnavailable) {
            try await shortcut.send(profileID: chosenProfile.id, period: .yesterday)
        }
        let readsBeforeUnlock = await state.reads
        XCTAssertTrue(readsBeforeUnlock.isEmpty)
        let blockedHistory = try await service.history(for: chosen)
        let blocked = try XCTUnwrap(blockedHistory.first)
        XCTAssertEqual(blocked.source, .shortcut)
        XCTAssertEqual(blocked.failure, .protectedDataUnavailable)
        XCTAssertEqual(blocked.range, try DiaryExportPeriod.yesterday.resolve(now: cutoff, calendar: .current))
        XCTAssertNil(blocked.httpStatus)
        XCTAssertNil(blocked.eventCount)
        XCTAssertNil(blocked.measurementCount)

        await state.setProtected(false)
        try await shortcut.send(profileID: chosenProfile.id, period: .today)
        let readsAfterUnlock = await state.reads
        XCTAssertEqual(readsAfterUnlock, [chosen])
        let recorded = try await service.history(for: chosen)
        XCTAssertEqual(recorded.first?.source, .shortcut)
        XCTAssertEqual(recorded.first?.httpStatus, 204)
        XCTAssertEqual(recorded.first?.range, try DiaryExportPeriod.today.resolve(now: cutoff, calendar: .current))
        XCTAssertNil(recorded.first?.failure)

        try await shortcut.send(profileID: chosenProfile.id, period: .last3Hours)
        let readsAfterRepeat = await state.reads
        XCTAssertEqual(readsAfterRepeat, [chosen, chosen])
        let repeatedHistory = try await service.history(for: chosen)
        let repeated = try XCTUnwrap(repeatedHistory.first)
        XCTAssertEqual(repeated.source, .shortcut)
        XCTAssertEqual(repeated.httpStatus, 204)
        XCTAssertEqual(repeated.range, try DiaryExportPeriod.last3Hours.resolve(now: cutoff, calendar: .current))
        XCTAssertNil(repeated.failure)

        let shownHistory = try await service.history(for: shown)
        XCTAssertEqual(shownHistory.map(\.source), [.shortcut, .test])
        let rejected = try XCTUnwrap(shownHistory.first)
        XCTAssertEqual(rejected.failure, .diaryUnavailable)
        XCTAssertEqual(rejected.range, try DiaryExportPeriod.last7Days.resolve(now: cutoff, calendar: .current))
        XCTAssertNil(rejected.httpStatus)
        XCTAssertNil(rejected.eventCount)
        XCTAssertNil(rejected.measurementCount)

        let replacement = try await service.save(
            for: chosen, url: chosenURL.absoluteString, token: .replace("new-receiver-token"),
            period: .yesterday
        )
        XCTAssertNotEqual(replacement.id, chosenProfile.id)
        let replacementHistory = try await service.history(for: chosen)
        XCTAssertTrue(replacementHistory.isEmpty)
        let replacementTest = try await service.testConnection(for: chosen, revision: replacement.revision)
        XCTAssertNil(replacementTest.failure)
        _ = try await service.setEnabled(true, for: chosen, revision: replacement.revision)
        let updated = try await shortcut.profiles(matching: [chosenProfile.id, replacement.id])
        XCTAssertEqual(updated.map(\.id), [replacement.id])
        await assertFailure(.profileChanged) { try await shortcut.send(profileID: chosenProfile.id, period: .yesterday)
        }
        await assertFailure(.profileChanged) { try await shortcut.send(profileID: chosenProfile.id, period: .all) }
        try await shortcut.send(profileID: replacement.id, period: .all)
        try await shortcut.send(profileID: replacement.id, period: .all)

        let fullHistory = try await service.history(for: chosen)
        XCTAssertEqual(fullHistory.map(\.source), [.shortcut, .shortcut, .test])
        let fullAttempts = fullHistory.filter { $0.source == .shortcut }
        XCTAssertEqual(Set(fullAttempts.map(\.id)).count, 2)
        let fullRange = DiaryExportRange(
            start: .distantPast, endExclusive: cutoff, timeZone: TimeZone.current.identifier
        )
        for attempt in fullAttempts {
            XCTAssertEqual(attempt.attemptedAt, cutoff)
            XCTAssertEqual(attempt.range, fullRange)
            XCTAssertEqual(attempt.httpStatus, 204)
            XCTAssertNil(attempt.failure)
        }

        let deliveries = receiver.requests
            .filter { $0.request.value(forHTTPHeaderField: "X-Malysh-Delivery") != "test" }
        XCTAssertEqual(deliveries.count, 4)
        for delivery in deliveries {
            XCTAssertEqual(delivery.request.url?.path, chosenURL.path)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: delivery.body) as? [String: Any])
            let events = try XCTUnwrap(body["events"] as? [[String: Any]])
            let measurements = try XCTUnwrap(body["measurements"] as? [[String: Any]])
            XCTAssertEqual(events.count, 1)
            XCTAssertEqual(measurements.count, 1)
            XCTAssertEqual(events.first?["note"] as? String, "shortcut event note")
            XCTAssertEqual(measurements.first?["note"] as? String, "shortcut measurement note")
        }
    }

    private func assertFailure(_ expected: DiaryAutoExportError, _ perform: () async throws -> Void) async {
        do {
            try await perform()
            XCTFail("Expected \(expected)")
        } catch {
            XCTAssertEqual(error as? DiaryAutoExportError, expected)
        }
    }
}

private actor ExportAccess {
    private(set) var entitled = true
    private var protected = false
    private var revoked: Set<DiaryAutoExportBinding> = []
    private(set) var reads: [DiaryAutoExportBinding] = []

    func setEntitled(_ entitled: Bool) {
        self.entitled = entitled
    }

    func setProtected(_ protected: Bool) {
        self.protected = protected
    }

    func revoke(_ binding: DiaryAutoExportBinding) {
        revoked.insert(binding)
    }

    func validate(_ binding: DiaryAutoExportBinding) throws {
        if protected {
            throw DiaryAutoExportError.protectedDataUnavailable
        }
        if revoked.contains(binding) {
            throw DiaryAutoExportError.diaryUnavailable
        }
    }

    func read(_ binding: DiaryAutoExportBinding, _ range: DiaryExportRange,
              _ cutoff: Date) throws -> CompactDiaryExport
    {
        reads.append(binding)
        let instant = max(range.start, cutoff.addingTimeInterval(-1))
        let event = CareEvent(
            babyID: binding.diaryID, kind: .bottle, start: instant, volumeML: 90, note: "shortcut event note"
        )
        let measurement = ChildMeasurement(
            babyID: binding.diaryID, type: .weight, measuredAt: instant, value: 4200, note: "shortcut measurement note"
        )

        return try CompactDiaryBody(
            range: range, asOf: cutoff,
            events: [CompactDiaryBody.Event(event, range: range, asOf: cutoff)].compactMap(\.self),
            measurements: [CompactDiaryBody.Measurement(measurement)]
        ).encoded()
    }
}
