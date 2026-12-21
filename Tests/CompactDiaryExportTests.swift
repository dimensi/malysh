import CoreData
@testable import Malysh
import XCTest

@MainActor
final class CompactDiaryExportTests: XCTestCase {
    func testCivilDaysAndElapsedIntervalsAtDST() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var calendar = Calendar(identifier: .buddhist)
        calendar.timeZone = zone
        let now = try date("2024-03-11T18:00:00Z")
        let yesterday = try DiaryExportPeriod.yesterday.resolve(now: now, calendar: calendar)
        XCTAssertEqual(yesterday.start, try date("2024-03-10T08:00:00Z"))
        XCTAssertEqual(yesterday.endExclusive, try date("2024-03-11T07:00:00Z"))
        XCTAssertEqual(yesterday.endExclusive.timeIntervalSince(yesterday.start), 23 * 3600)
        let day = CivilDay(date: yesterday.start, timeZone: zone)
        XCTAssertEqual(
            try DiaryExportPeriod.custom.resolve(now: now, calendar: calendar, customStart: day, customEnd: day),
            yesterday
        )

        let rollingNow = try date("2024-03-10T12:00:00Z").addingTimeInterval(0.1255)
        let hourlyPeriods = DiaryExportPeriod.allCases.compactMap(\.hourCount)
        XCTAssertEqual(hourlyPeriods, [1, 2, 3, 4, 5, 6, 8, 10, 12, 24])
        for period in DiaryExportPeriod.allCases {
            guard let hours = period.hourCount else { continue }
            let range = try period.resolve(now: rollingNow, calendar: calendar)
            XCTAssertEqual(range.endExclusive, rollingNow)
            XCTAssertEqual(range.endExclusive.timeIntervalSince(range.start), TimeInterval(hours * 3600))
            XCTAssertEqual(range.timeZone, zone.identifier)
        }

        let rolling = try DiaryExportPeriod.last24Hours.resolve(now: rollingNow, calendar: calendar)
        XCTAssertEqual(rolling.start, try date("2024-03-09T12:00:00Z").addingTimeInterval(0.1255))
        let babyID = UUID()
        let points = [
            (rolling.start.addingTimeInterval(-0.001), false),
            (rolling.start, true),
            (rolling.endExclusive.addingTimeInterval(-0.001), true),
            (rolling.endExclusive, false),
            (rolling.endExclusive.addingTimeInterval(0.001), false),
        ]
        for (point, included) in points {
            let event = CareEvent(babyID: babyID, kind: .bottle, start: point, volumeML: 90, bottleType: .expressed)
            XCTAssertEqual(CompactDiaryBody.Event(event, range: rolling, asOf: rollingNow) != nil, included)
            XCTAssertEqual(rolling.contains(point, asOf: rollingNow), included)
        }
        let report = try CompactDiaryBody(range: rolling, asOf: rollingNow, events: [], measurements: []).encoded()
        let wire = try object(report)
        XCTAssertEqual(wire["period"] as? [String: String], [
            "start": "2024-03-09T12:00:00.125Z",
            "endExclusive": "2024-03-10T12:00:00.125Z",
        ])
        XCTAssertEqual(wire["asOf"] as? String, "2024-03-10T12:00:00.125Z")

        calendar.timeZone = .gmt
        let moved = try DiaryExportPeriod.custom.resolve(now: now, calendar: calendar, customStart: day, customEnd: day)
        XCTAssertEqual(moved.start, try date("2024-03-10T00:00:00Z"))
        XCTAssertThrowsError(try DiaryExportPeriod.custom.resolve(
            now: now, calendar: calendar, customStart: CivilDay(date: now, timeZone: .gmt), customEnd: day
        ))

        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Sao_Paulo"))
        let midnightShift = try date("2018-11-04T12:00:00Z")
        let shortDay = try DiaryExportPeriod.today.resolve(now: midnightShift, calendar: calendar)
        XCTAssertEqual(shortDay.start, try date("2018-11-04T03:00:00Z"))
        XCTAssertEqual(shortDay.endExclusive, try date("2018-11-05T02:00:00Z"))
        let shiftedDay = CivilDay(date: midnightShift, timeZone: calendar.timeZone)
        XCTAssertEqual(try DiaryExportPeriod.custom.resolve(
            now: midnightShift, calendar: calendar, customStart: shiftedDay, customEnd: shiftedDay
        ), shortDay)

        let sleep = CareEvent(babyID: UUID(), kind: .sleep, start: yesterday.start.addingTimeInterval(-3600),
                              end: yesterday.endExclusive.addingTimeInterval(3600))
        let clipped = try XCTUnwrap(CompactDiaryBody.Event(sleep, range: yesterday, asOf: now))
        XCTAssertEqual(clipped.start, yesterday.start)
        XCTAssertEqual(clipped.end, yesterday.endExclusive)
        XCTAssertEqual(clipped.durationSeconds, 23 * 3600)
        XCTAssertEqual(clipped.startedEarlier, true)
        XCTAssertEqual(clipped.continuesAfterPeriod, true)
        XCTAssertEqual(clipped.activeAtCutoff, true)
        let cutoff = yesterday.start.addingTimeInterval(3600)
        let clippedAtNow = try XCTUnwrap(CompactDiaryBody.Event(sleep, range: yesterday, asOf: cutoff))
        XCTAssertEqual(clippedAtNow.end, cutoff)
        XCTAssertEqual(clippedAtNow.durationSeconds, 3600)

        // SP/E: a paused sleep yields only actual intervals in compact JSON,
        // not one continuous fallback span, and never exports internal IDs.
        var paused = CareEvent(babyID: babyID, kind: .sleep, start: yesterday.start)
        XCTAssertTrue(paused.setSleepPaused(true, at: yesterday.start + 600, expectedRevision: nil, newRevision: UUID()))
        XCTAssertTrue(paused.setSleepPaused(false, at: yesterday.start + 900,
                                           expectedRevision: paused.sleepSession?.revision, newRevision: UUID()))
        XCTAssertTrue(paused.setSleepPaused(true, at: yesterday.start + 1200,
                                           expectedRevision: paused.sleepSession?.revision, newRevision: UUID()))
        let projections = CompactDiaryBody.Event.projection(paused, range: yesterday, asOf: cutoff)
        XCTAssertEqual(projections.compactMap(\.durationSeconds), [600, 300])
        XCTAssertEqual(projections.compactMap(\.activeAtCutoff), [false, false])
        let interrupted = try CompactDiaryBody(
            range: yesterday, asOf: cutoff, events: projections, measurements: []
        ).encoded()
        let interruptedWire = try object(interrupted)
        XCTAssertEqual(interruptedWire["schemaVersion"] as? Int, 1)
        let exported = try XCTUnwrap(interruptedWire["events"] as? [[String: Any]])
        XCTAssertEqual(exported.count, 2)
        XCTAssertTrue(exported.allSatisfy { $0["id"] == nil && $0["sleepSessionID"] == nil })

        let breast = CareEvent(babyID: UUID(), kind: .breast, start: yesterday.start.addingTimeInterval(-900),
                               side: .right, sideStartedAt: cutoff.addingTimeInterval(-600), leftSeconds: 3900)
        let active = try XCTUnwrap(CompactDiaryBody.Event(breast, range: yesterday, asOf: cutoff))
        XCTAssertEqual(active.activeAtCutoff, true)
        XCTAssertEqual(active.continuesAfterPeriod, false)
        XCTAssertEqual(active.lastRecordedSide, .right)
        XCTAssertNil(active.leftSeconds)
        XCTAssertNil(active.rightSeconds)
        let untracked = CareEvent(babyID: UUID(), kind: .breast, start: yesterday.start, end: cutoff)
        let untrackedReport = try XCTUnwrap(CompactDiaryBody.Event(untracked, range: yesterday, asOf: cutoff))
        XCTAssertNil(untrackedReport.leftSeconds)
        XCTAssertNil(untrackedReport.rightSeconds)
        XCTAssertNil(untrackedReport.lastRecordedSide)

        var manual = CareEvent(babyID: UUID(), kind: .breast, start: cutoff.addingTimeInterval(-600),
                               end: cutoff, side: .left, rightSeconds: 600)
        let rightOnly = try XCTUnwrap(CompactDiaryBody.Event(manual, range: yesterday, asOf: cutoff))
        XCTAssertEqual(rightOnly.lastRecordedSide, .right)
        XCTAssertEqual(rightOnly.leftSeconds, 0)
        XCTAssertEqual(rightOnly.rightSeconds, 600)
        let earlyCutoff = cutoff.addingTimeInterval(-60)
        let clippedManual = try XCTUnwrap(CompactDiaryBody.Event(manual, range: yesterday, asOf: earlyCutoff))
        XCTAssertNil(clippedManual.lastRecordedSide)
        XCTAssertNil(clippedManual.rightSeconds)

        manual.leftSeconds = 120
        manual.rightSeconds = 480
        let mixed = try XCTUnwrap(CompactDiaryBody.Event(manual, range: yesterday, asOf: cutoff))
        XCTAssertNil(mixed.lastRecordedSide)
        XCTAssertEqual(mixed.leftSeconds, 120)
        XCTAssertEqual(mixed.rightSeconds, 480)

        let beforeSwitch = try XCTUnwrap(breast.sideStartedAt)
        let priorFragment = try XCTUnwrap(CompactDiaryBody.Event(breast, range: yesterday, asOf: beforeSwitch))
        XCTAssertNil(priorFragment.lastRecordedSide)
        XCTAssertNil(priorFragment.leftSeconds)
    }

    func testOfflineSharedExportUsesPayloadTruthAndOnlyApprovedFields() async throws {
        let persistence = try await makePersistence()
        let privateDiary = Baby(name: "PRIVATE_NAME")
        let sharedDiary = Baby(name: "SHARED_NAME")
        try persistence.saveBaby(privateDiary)
        let context = persistence.container.viewContext
        let shared = try XCTUnwrap(persistence.sharedStore)
        let local = try XCTUnwrap(persistence.privateStore)
        let root = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        context.assign(root, to: shared)
        root.setValue(sharedDiary.id, forKey: "id")
        try root.setValue(JSONEncoder().encode(sharedDiary), forKey: "payload")

        let range = try utcRange()
        let cutoff = range.start.addingTimeInterval(3600)
        let early = range.start.addingTimeInterval(-600)
        let legacy = CareEvent(babyID: sharedDiary.id, kind: .breast, start: early,
                               end: range.start.addingTimeInterval(60), note: "FREE_TEXT")
        try insertEvent(legacy, at: legacy.start, diary: sharedDiary.id, store: shared, context: context)
        let stale = CareEvent(babyID: sharedDiary.id, kind: .sleep, start: early,
                              createdBy: EventAuthor(id: "CLOUD_ACCOUNT", nameSnapshot: "PARENT_NAME"))
        let staleRow = try insertEvent(stale, at: stale.start, diary: sharedDiary.id, store: shared, context: context)
        staleRow.setValue(EventKind.bottle.rawValue, forKey: "kind")
        staleRow.setValue(early, forKey: "endAt")

        let details = StoolDetails(color: .unknown("PRIVATE_CODE"), consistency: .soft, containsBlood: false)
        let diaper = CareEvent(babyID: sharedDiary.id, kind: .diaper, start: cutoff,
                               diaperType: .mixed, stoolDetails: details)
        try insertEvent(diaper, at: cutoff, diary: sharedDiary.id, store: shared, context: context)
        try insertEvent(nil, at: range.endExclusive, diary: sharedDiary.id, store: shared, context: context)
        try insertEvent(nil, at: cutoff, diary: sharedDiary.id, store: local, context: context)
        let privateEvent = CareEvent(babyID: privateDiary.id, kind: .bottle, start: cutoff, volumeML: 85)
        try insertEvent(privateEvent, at: cutoff, diary: privateDiary.id, store: local, context: context)
        try context.save()
        try persistence.saveMeasurement(ChildMeasurement(
            babyID: sharedDiary.id, type: .weight, measuredAt: cutoff, value: 4050, note: "MEASUREMENT_NOTE"
        ))
        try persistence.saveMeasurement(ChildMeasurement(
            babyID: sharedDiary.id, type: .height, measuredAt: cutoff, value: 53, note: ""
        ))

        let preview = try await persistence.previewCompactDiary(id: sharedDiary.id, range: range, asOf: cutoff)
        let report = try await persistence.exportCompactDiary(id: sharedDiary.id, range: range, asOf: cutoff)
        XCTAssertEqual(preview, DiaryExportSummary(eventCount: 3, measurementCount: 2))
        XCTAssertEqual(report.summary, preview)
        let json = try object(report)
        XCTAssertEqual(Set(json.keys), ["format", "schemaVersion", "generatedAt", "timeZone", "period", "asOf",
                                        "events", "measurements"])
        XCTAssertEqual(json["format"] as? String, "malysh.diary-period")
        XCTAssertEqual(json["schemaVersion"] as? Int, 1)
        XCTAssertEqual(try Set(XCTUnwrap(json["period"] as? [String: String]).keys), ["start", "endExclusive"])
        let events = try XCTUnwrap(json["events"] as? [[String: Any]])
        let breast = try XCTUnwrap(events.first { $0["kind"] as? String == "breast" })
        XCTAssertEqual(Set(breast.keys), ["kind", "start", "end", "durationSeconds", "startedEarlier",
                                          "continuesAfterPeriod", "activeAtCutoff", "note"])
        XCTAssertEqual(breast["note"] as? String, "FREE_TEXT")
        XCTAssertEqual(breast["durationSeconds"] as? Double, 60)
        XCTAssertEqual(breast["activeAtCutoff"] as? Bool, false)
        let sleep = try XCTUnwrap(events.first { $0["kind"] as? String == "sleep" })
        XCTAssertEqual(sleep["activeAtCutoff"] as? Bool, true)
        let exportedDiaper = try XCTUnwrap(events.first { $0["kind"] as? String == "diaper" })
        XCTAssertEqual(Set(exportedDiaper.keys), ["kind", "start", "diaperType", "stoolDetails"])
        let stool = try XCTUnwrap(exportedDiaper["stoolDetails"] as? [String: Any])
        XCTAssertEqual(Set(stool.keys), ["consistency", "containsBlood"])
        XCTAssertEqual(stool["containsBlood"] as? Bool, false)
        let measurements = try XCTUnwrap(json["measurements"] as? [[String: Any]])
        let weight = try XCTUnwrap(measurements.first { $0["unit"] as? String == "g" })
        XCTAssertEqual(Set(weight.keys), ["type", "measuredAt", "value", "unit", "note"])
        XCTAssertEqual(weight["note"] as? String, "MEASUREMENT_NOTE")
        let height = try XCTUnwrap(measurements.first { $0["unit"] as? String == "cm" })
        XCTAssertEqual(Set(height.keys), ["type", "measuredAt", "value", "unit"])
        let text = try XCTUnwrap(String(bytes: report.data, encoding: .utf8))
        for excluded in [sharedDiary.id.uuidString, legacy.id.uuidString, "PRIVATE_NAME", "SHARED_NAME",
                         "CLOUD_ACCOUNT", "PARENT_NAME", "PRIVATE_CODE", "\"photos\""]
        {
            XCTAssertFalse(text.contains(excluded))
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let day = CivilDay(date: cutoff, timeZone: .gmt)
        for period in DiaryExportPeriod.allCases {
            let now = cutoff.addingTimeInterval(period == .yesterday ? 86400 : 1)
            let resolved = try period.resolve(now: now, calendar: calendar, customStart: day, customEnd: day)
            let export = try await persistence.exportCompactDiary(id: sharedDiary.id, range: resolved, asOf: now)
            let body = try object(export)
            let periodEvents = try XCTUnwrap(body["events"] as? [[String: Any]])
            let periodMeasurements = try XCTUnwrap(body["measurements"] as? [[String: Any]])
            XCTAssertEqual(periodEvents.compactMap { $0["note"] as? String }, ["FREE_TEXT"], "\(period)")
            XCTAssertEqual(periodMeasurements.compactMap { $0["note"] as? String }, ["MEASUREMENT_NOTE"], "\(period)")
        }

        let privateReport = try await persistence.exportCompactDiary(id: privateDiary.id, range: range, asOf: cutoff)
        let privateEvents = try XCTUnwrap(try object(privateReport)["events"] as? [[String: Any]])
        XCTAssertEqual(privateEvents.count, 1)
        XCTAssertEqual(privateEvents.first?["volumeML"] as? Int, 85)
        let sample = try CompactDiaryExport.sample(range: range, asOf: cutoff)
        XCTAssertEqual(try Set(object(sample).keys), Set(json.keys))
        XCTAssertEqual(sample.summary, DiaryExportSummary(eventCount: 2, measurementCount: 1))
    }

    func testBoundExportRejectsReplacementRootWithSameDiaryID() async throws {
        let persistence = try await makePersistence()
        let baby = Baby(name: "Original")
        try persistence.saveBaby(baby)
        let original = try XCTUnwrap(persistence.babyObject(id: baby.id))
        let expectedURI = original.objectID.uriRepresentation()
        let range = try utcRange()
        _ = try await persistence.exportCompactDiary(
            id: baby.id, range: range, asOf: range.endExclusive, expectedRecordURI: expectedURI
        )

        let context = persistence.container.viewContext
        context.delete(original)
        let replacement = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(replacement, to: XCTUnwrap(persistence.sharedStore))
        replacement.setValue(baby.id, forKey: "id")
        try replacement.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()

        do {
            _ = try await persistence.exportCompactDiary(
                id: baby.id, range: range, asOf: range.endExclusive, expectedRecordURI: expectedURI
            )
            XCTFail("A replacement with the same diary UUID must not satisfy the original binding")
        } catch Persistence.Failure.diaryChanged {
            let current = try await persistence.exportCompactDiary(
                id: baby.id, range: range, asOf: range.endExclusive,
                expectedRecordURI: replacement.objectID.uriRepresentation()
            )
            XCTAssertEqual(current.summary, DiaryExportSummary(eventCount: 0, measurementCount: 0))
        }
    }

    func testLargeDiaryExcludesOutOfBoundsPayloadsAndRetriesAfterReadFailure() async throws {
        let persistence = try await makePersistence()
        let baby = Baby(name: "Large")
        try persistence.saveBaby(baby)
        let context = persistence.container.viewContext
        let local = try XCTUnwrap(persistence.privateStore)
        let range = try utcRange()
        let historicalCount = 2500
        for offset in 1 ... historicalCount {
            let date = range.start.addingTimeInterval(-Double(offset))
            let old = CareEvent(babyID: baby.id, kind: .diaper, start: date)
            try insertEvent(old, at: date, diary: baby.id, store: local, context: context)
        }
        for offset in 0 ..< 2000 {
            let date = range.endExclusive.addingTimeInterval(Double(offset))
            try insertEvent(nil, at: date, diary: baby.id, store: local, context: context)
        }
        let badRow = try insertEvent(nil, at: range.start, diary: baby.id, store: local, context: context)
        try context.save()
        do {
            _ = try await persistence.exportCompactDiary(id: baby.id, range: range, asOf: range.endExclusive)
            XCTFail("An unreadable candidate must fail the entire export")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .coderReadCorrupt)
        }
        context.delete(badRow)
        try context.save()
        let started = ContinuousClock.now
        let empty = try await persistence.exportCompactDiary(id: baby.id, range: range, asOf: range.endExclusive)
        let elapsed = started.duration(to: .now)
        print("Compact one-day export (\(historicalCount) historical candidates): \(elapsed)")
        XCTAssertEqual(empty.summary, DiaryExportSummary(eventCount: 0, measurementCount: 0))

        let instant = range.endExclusive.addingTimeInterval(-1)
        let event = CareEvent(babyID: baby.id, kind: .diaper, start: instant)
        async let concurrent = persistence.exportCompactDiary(id: baby.id, range: range, asOf: instant)
        await Task.yield()
        try insertEvent(event, at: instant, diary: baby.id, store: local, context: context)
        try persistence.saveMeasurement(ChildMeasurement(
            babyID: baby.id,
            type: .height,
            measuredAt: instant,
            value: 51
        ))
        let snapshot = try await concurrent
        // The single transaction is either wholly visible or wholly absent in the pinned snapshot.
        XCTAssertEqual(snapshot.summary.eventCount, snapshot.summary.measurementCount)
        let fresh = try await persistence.previewCompactDiary(id: baby.id, range: range, asOf: instant)
        XCTAssertEqual(fresh, DiaryExportSummary(eventCount: 1, measurementCount: 1))
    }

    private func makePersistence() async throws -> Persistence {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let persistence = Persistence(directory: directory)
        addTeardownBlock {
            try await MainActor.run {
                if persistence.isLoaded {
                    let container = persistence.container
                    container.viewContext.reset()
                    let coordinator = container.persistentStoreCoordinator
                    for store in coordinator.persistentStores {
                        try coordinator.remove(store)
                    }
                }
                try FileManager.default.removeItem(at: directory)
            }
        }
        try await persistence.load()
        return persistence
    }

    @discardableResult
    private func insertEvent(_ event: CareEvent?, at date: Date, diary: UUID,
                             store: NSPersistentStore, context: NSManagedObjectContext) throws -> NSManagedObject
    {
        let row = NSEntityDescription.insertNewObject(forEntityName: "EventRecord", into: context)
        context.assign(row, to: store)
        row.setValue(event?.id ?? UUID(), forKey: "id")
        row.setValue(diary, forKey: "babyID")
        row.setValue(date, forKey: "start")
        if let event {
            try row.setValue(JSONEncoder().encode(event), forKey: "payload")
        }
        return row
    }

    private func utcRange() throws -> DiaryExportRange {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return try DiaryExportPeriod.today.resolve(now: date("2024-01-01T12:00:00Z"), calendar: calendar)
    }

    private func date(_ text: String) throws -> Date {
        try Date(text, strategy: .iso8601)
    }

    private func object(_ report: CompactDiaryExport) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: report.data) as? [String: Any])
    }
}
