import Foundation
@testable import Malysh
import Synchronization
import XCTest

@MainActor
final class DiaryAutoExportTests: XCTestCase {
    func testConsentAndRetryUseFreshCompactPayloadForOriginalRange() async throws {
        let receiver = try DiaryAutoExportStub.Receiver()
        let fixture = makeFixture()
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = Mutex(today)
        let oldest = Date(timeIntervalSince1970: 1_600_000_000)
        let latest = Mutex((
            volume: 120,
            eventNote: "original event note",
            measurementNote: "original measurement note"
        ))
        let exports = Mutex<[Data]>([])
        let exporter = fixture.exporter(now: { clock.withLock { $0 } }, read: { binding, range, cutoff in
            let entry = latest.withLock { $0 }
            let recent = today.addingTimeInterval(-3600)
            let bottle = CareEvent(
                babyID: binding.diaryID,
                kind: .bottle,
                start: max(range.start, recent),
                volumeML: entry.volume,
                note: entry.eventNote
            )
            let oldBottle = CareEvent(
                babyID: binding.diaryID, kind: .bottle, start: oldest, volumeML: 80, note: "private diary note"
            )
            let futureBottle = CareEvent(
                babyID: binding.diaryID, kind: .bottle, start: cutoff.addingTimeInterval(60), volumeML: 200
            )
            let events = [oldBottle, bottle, futureBottle].compactMap {
                CompactDiaryBody.Event($0, range: range, asOf: cutoff)
            }
            let measurements = [
                ChildMeasurement(babyID: binding.diaryID, type: .weight, measuredAt: oldest, value: 4200, note: ""),
                ChildMeasurement(
                    babyID: binding.diaryID, type: .weight, measuredAt: recent, value: 4300, note: entry.measurementNote
                ),
            ].filter { range.contains($0.measuredAt, asOf: cutoff) }.map(CompactDiaryBody.Measurement.init)
            let payload = try CompactDiaryBody(
                range: range, asOf: cutoff, events: events, measurements: measurements
            ).encoded()
            exports.withLock { $0.append(payload.data) }

            return payload
        })
        let profile = try await exporter.save(
            for: fixture.binding,
            url: receiver.url.absoluteString,
            token: .replace("secret"),
            period: .today,
            method: .put,
            headers: ["X-Receiver-Key": "header-secret"]
        )
        XCTAssertEqual(profile.method, .put)
        XCTAssertEqual(profile.headerNames, ["X-Receiver-Key"])
        await expect(.testRequired) { _ = try await exporter.setEnabled(
            true,
            for: fixture.binding,
            revision: profile.revision
        ) }

        let test = try await exporter.testConnection(for: fixture.binding, revision: profile.revision)
        XCTAssertNil(test.failure)
        XCTAssertTrue(exports.withLock { $0.isEmpty })
        let sample = try XCTUnwrap(receiver.requests.first)
        XCTAssertEqual(sample.request.httpMethod, "PUT")
        XCTAssertEqual(sample.request.value(forHTTPHeaderField: "X-Receiver-Key"), "header-secret")
        XCTAssertEqual(sample.request.value(forHTTPHeaderField: "X-Malysh-Delivery"), "test")
        XCTAssertNil(sample.request.value(forHTTPHeaderField: "X-Malysh-Diary"))
        let sampleBody = try XCTUnwrap(JSONSerialization.jsonObject(with: sample.body) as? [String: Any])
        XCTAssertEqual(sampleBody["asOf"] as? String, "2024-01-01T12:00:00.000Z")
        XCTAssertEqual(sampleBody["generatedAt"] as? String, sampleBody["asOf"] as? String)
        XCTAssertEqual(sampleBody["timeZone"] as? String, TimeZone.gmt.identifier)
        let sampleEvents = try XCTUnwrap(sampleBody["events"] as? [[String: Any]])
        let sampleMeasurements = try XCTUnwrap(sampleBody["measurements"] as? [[String: Any]])
        XCTAssertEqual(sampleEvents.compactMap { $0["kind"] as? String }, ["sleep", "bottle"])
        XCTAssertEqual(sampleEvents.compactMap { $0["volumeML"] as? Int }, [90])
        XCTAssertEqual(sampleMeasurements.compactMap { $0["value"] as? Double }, [4200])
        XCTAssertTrue((sampleEvents + sampleMeasurements).allSatisfy { $0["note"] == nil })
        let sampleText = try XCTUnwrap(String(data: sample.body, encoding: .utf8))
        for forbidden in [fixture.binding.diaryID.uuidString, "private diary note",
                          "original event note", "original measurement note"]
        {
            XCTAssertFalse(sampleText.contains(forbidden))
        }
        let afterTest = try await exporter.profile(for: fixture.binding)
        XCTAssertEqual(afterTest?.hasSuccessfulTest, true)
        XCTAssertEqual(afterTest?.isEnabled, false)
        await expect(.notEnabled) { _ = try await exporter.send(
            for: fixture.binding,
            profileID: profile.id,
            source: .manual
        ) }
        await expect(.notEnabled) {
            _ = try await exporter.sendAll(
                for: fixture.binding, profileID: profile.id, expectedRevision: profile.revision
            )
        }
        let enabled = try await exporter.setEnabled(true, for: fixture.binding, revision: profile.revision)

        let selectedRange = DiaryExportRange(
            start: today.addingTimeInterval(-7200), endExclusive: today, timeZone: TimeZone.gmt.identifier
        )
        receiver.reply(.status(503))
        let failure = try await exporter.sendRange(
            for: fixture.binding, profileID: enabled.id, expectedRevision: enabled.revision, range: selectedRange
        )
        XCTAssertEqual(failure.httpStatus, 503)
        XCTAssertEqual(failure.failure, .serverError)
        XCTAssertEqual(failure.range, selectedRange)
        clock.withLock { $0 = $0.addingTimeInterval(86400) }
        latest.withLock { $0 = (140, "updated event note", "updated measurement note") }
        receiver.reply(.status(202))
        let retry = try await exporter.retry(failure.id, for: fixture.binding, revision: enabled.revision)
        XCTAssertNil(retry.failure)
        XCTAssertEqual(retry.range, selectedRange)
        XCTAssertNotEqual(retry.id, failure.id)
        XCTAssertGreaterThan(retry.attemptedAt, failure.attemptedAt)

        let actual = Array(receiver.requests.dropFirst())
        XCTAssertEqual(actual.map(\.body), exports.withLock { $0 })
        XCTAssertNotEqual(actual.first?.body, actual.last?.body)
        XCTAssertEqual(
            actual.map { $0.request.value(forHTTPHeaderField: "Idempotency-Key") },
            [failure.id.uuidString, retry.id.uuidString]
        )
        for (index, attempt) in actual.enumerated() {
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: attempt.body) as? [String: Any])
            let period = try XCTUnwrap(body["period"] as? [String: String])
            let events = try XCTUnwrap(body["events"] as? [[String: Any]])
            let measurements = try XCTUnwrap(body["measurements"] as? [[String: Any]])
            XCTAssertEqual(events.count, 1)
            XCTAssertEqual(measurements.count, 1)
            XCTAssertEqual(events.first?["note"] as? String, index == 0 ? "original event note" : "updated event note")
            XCTAssertEqual(measurements.first?["note"] as? String,
                           index == 0 ? "original measurement note" : "updated measurement note")
            let dateFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .gmt)
            XCTAssertEqual(period["start"], selectedRange.start.ISO8601Format(dateFormat))
            XCTAssertEqual(period["endExclusive"], selectedRange.endExclusive.ISO8601Format(dateFormat))
            XCTAssertEqual(attempt.request.httpMethod, "PUT")
            XCTAssertEqual(attempt.request.value(forHTTPHeaderField: "X-Receiver-Key"), "header-secret")
            XCTAssertEqual(attempt.request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(attempt.request.value(forHTTPHeaderField: "X-Malysh-Delivery"), "diary")
            XCTAssertEqual(attempt.request.value(forHTTPHeaderField: "X-Malysh-Diary"), enabled.id.uuidString)
            XCTAssertEqual(attempt.request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        }
        let journal = try await fixture.exporter().history(for: fixture.binding)
        XCTAssertEqual(journal.map(\.id), [retry.id, failure.id, test.id])
        let journalText = try XCTUnwrap(String(data: JSONEncoder().encode(journal), encoding: .utf8))
        for forbidden in ["secret", "X-Receiver-Key", "volumeML", "\"note\"", "original event note",
                          "original measurement note", "updated event note", "updated measurement note",
                          DiaryAutoExportStub.responseBody]
        {
            XCTAssertFalse(journalText.contains(forbidden))
        }

        await expect(.profileChanged) {
            _ = try await exporter.sendAll(
                for: fixture.binding, profileID: enabled.id, expectedRevision: profile.revision
            )
        }
        let all = try await exporter.sendAll(
            for: fixture.binding, profileID: enabled.id, expectedRevision: enabled.revision
        )
        XCTAssertNil(all.failure)
        XCTAssertEqual(all.source, .manual)
        XCTAssertEqual(all.eventCount, 2)
        XCTAssertEqual(all.measurementCount, 2)
        let allRequest = try XCTUnwrap(receiver.requests.last)
        XCTAssertEqual(allRequest.request.value(forHTTPHeaderField: "X-Malysh-Delivery"), "diary")
        let allBody = try XCTUnwrap(JSONSerialization.jsonObject(with: allRequest.body) as? [String: Any])
        let allEvents = try XCTUnwrap(allBody["events"] as? [[String: Any]])
        let allMeasurements = try XCTUnwrap(allBody["measurements"] as? [[String: Any]])
        XCTAssertEqual(allBody["format"] as? String, "malysh.diary-period")
        XCTAssertEqual(
            allBody["asOf"] as? String,
            clock.withLock { $0 }.ISO8601Format(.init(includingFractionalSeconds: true, timeZone: .gmt))
        )
        XCTAssertEqual(allEvents.compactMap { $0["volumeML"] as? Int }, [80, 140])
        XCTAssertEqual(allEvents.compactMap { $0["note"] as? String }, ["private diary note", "updated event note"])
        for event in allEvents {
            XCTAssertEqual(Set(event.keys), ["kind", "start", "volumeML", "bottleType", "note"])
        }
        XCTAssertEqual(allMeasurements.compactMap { $0["value"] as? Double }, [4200, 4300])
        XCTAssertEqual(allMeasurements.last?["note"] as? String, "updated measurement note")
        let measurement = try XCTUnwrap(allMeasurements.first)
        XCTAssertEqual(measurement["value"] as? Double, 4200)
        XCTAssertEqual(Set(measurement.keys), ["type", "measuredAt", "value", "unit"])

        let edited = try await exporter.save(
            for: fixture.binding,
            url: receiver.url.absoluteString,
            token: .keep,
            period: .last3Days,
            method: .patch
        )
        XCTAssertEqual(edited.id, enabled.id)
        XCTAssertNotEqual(edited.revision, enabled.revision)
        XCTAssertFalse(edited.isEnabled)
        XCTAssertFalse(edited.hasSuccessfulTest)
        XCTAssertEqual(edited.headerNames, ["X-Receiver-Key"])
        _ = try await exporter.testConnection(for: fixture.binding, revision: edited.revision)
        XCTAssertEqual(receiver.requests.last?.request.httpMethod, "PATCH")
        XCTAssertEqual(receiver.requests.last?.request.value(forHTTPHeaderField: "X-Receiver-Key"), "header-secret")

        let replacedHeaders = try await exporter.save(
            for: fixture.binding, url: receiver.url.absoluteString, token: .remove, period: .last3Days, method: .patch,
            headers: ["Authorization": "Basic ReceiverSecret"]
        )
        XCTAssertFalse(replacedHeaders.hasToken)
        XCTAssertNotEqual(replacedHeaders.id, edited.id)
        XCTAssertEqual(replacedHeaders.headerNames, ["Authorization"])
        let editable = try await exporter.editableHeaders(for: fixture.binding, revision: replacedHeaders.revision)
        XCTAssertEqual(editable, ["Authorization": "Basic ReceiverSecret"])
        let newReceiverJournal = try await exporter.history(for: fixture.binding)
        XCTAssertTrue(newReceiverJournal.isEmpty)
        await expect(.retryUnavailable) {
            _ = try await exporter.retry(failure.id, for: fixture.binding, revision: replacedHeaders.revision)
        }
        await expect(.profileChanged) {
            _ = try await exporter.editableHeaders(for: fixture.binding, revision: edited.revision)
        }
        _ = try await exporter.testConnection(for: fixture.binding, revision: replacedHeaders.revision)
        XCTAssertEqual(
            receiver.requests.last?.request.value(forHTTPHeaderField: "Authorization"),
            "Basic ReceiverSecret"
        )
        XCTAssertNil(receiver.requests.last?.request.value(forHTTPHeaderField: "X-Receiver-Key"))

        let withBasic = try await exporter.setEnabled(true, for: fixture.binding, revision: replacedHeaders.revision)
        let cleared = try await exporter.save(
            for: fixture.binding, url: receiver.url.absoluteString, token: .keep, period: .last3Days, method: .patch,
            headers: [:]
        )
        XCTAssertNotEqual(cleared.revision, withBasic.revision)
        XCTAssertNotEqual(cleared.id, withBasic.id)
        XCTAssertFalse(cleared.isEnabled)
        XCTAssertFalse(cleared.hasSuccessfulTest)
        XCTAssertTrue(cleared.headerNames.isEmpty)
        _ = try await exporter.save(
            for: fixture.binding, url: receiver.url.absoluteString, token: .replace("secret"), period: .today,
            method: .patch, headers: ["X-Receiver-Key": "header-secret"]
        )

        let changedURL = receiver.url.appendingPathComponent("new")
        let moved = try await exporter.save(
            for: fixture.binding,
            url: changedURL.absoluteString,
            token: .keep,
            period: .last3Days
        )
        XCTAssertNotEqual(moved.id, edited.id)
        XCTAssertFalse(moved.hasToken)
        XCTAssertTrue(moved.headerNames.isEmpty)
        let oldReceiverJournal = try await exporter.history(for: fixture.binding)
        XCTAssertTrue(oldReceiverJournal.isEmpty)

        let replaced = try await exporter.save(
            for: fixture.binding, url: receiver.url.absoluteString, token: .replace("new-secret"), period: .last3Days
        )
        XCTAssertNotEqual(replaced.id, moved.id)
        XCTAssertTrue(replaced.hasToken)
        XCTAssertFalse(replaced.hasSuccessfulTest)
        XCTAssertFalse(replaced.isEnabled)
        _ = try await exporter.testConnection(for: fixture.binding, revision: replaced.revision)
        XCTAssertEqual(receiver.requests.last?.request.httpMethod, "POST")
        XCTAssertEqual(receiver.requests.last?.request.value(forHTTPHeaderField: "Authorization"), "Bearer new-secret")
    }

    func testRefusesInsecureURLsAndRedirectWithoutForwardingCredentials() async throws {
        let receiver = try DiaryAutoExportStub.Receiver()
        let other = try DiaryAutoExportStub.Receiver()
        let fixture = makeFixture()
        let exporter = fixture.exporter()
        for address in [
            "http://receiver.invalid", "https://user@receiver.invalid", "https://:@receiver.invalid",
            "https://receiver.invalid/#fragment", "https://receiver.invalid:0", "https://receiver.invalid:65536",
        ] {
            await expect(.invalidURL) {
                _ = try await exporter.save(for: fixture.binding, url: address, token: .keep, period: .today)
            }
        }
        await expect(.invalidToken) {
            _ = try await exporter.save(
                for: fixture.binding, url: receiver.url.absoluteString, token: .replace("secret\r\nX-Injection: true"),
                period: .today
            )
        }
        for headers in [
            ["": "valid"], ["X-Пример": "valid"], ["X Field": "valid"], ["X-Field:": "valid"],
            ["X-Field\r\nX-Other": "valid"], ["X-Field": "valid\r\nX-Other: injected"],
            ["X-Field": ""], ["X-Field": "   "], ["X-Field": "текст"], ["X-Field": "one", "x-field": "two"],
            ["authorization": "Basic OtherSecret"],
        ] {
            await expect(.invalidHeaders) {
                _ = try await exporter.save(
                    for: fixture.binding, url: receiver.url.absoluteString, token: .replace("secret"),
                    period: .today, headers: headers
                )
            }
        }
        for name in [
            "Content-Type", "Idempotency-Key", "X-malysh-Custom", "Host", "Cookie", "Content-Length",
            "Connection", "Keep-Alive", "Proxy-Connection", "Proxy-Authenticate", "Proxy-Authorization",
            "TE", "Trailer", "Transfer-Encoding", "Upgrade",
        ] {
            await expect(.invalidHeaders) {
                _ = try await exporter.save(
                    for: fixture.binding, url: receiver.url.absoluteString, token: .keep,
                    period: .today, headers: [name: "value"]
                )
            }
        }

        let profile = try await exporter.save(
            for: fixture.binding,
            url: receiver.url.absoluteString,
            token: .replace("secret"),
            period: .today
        )
        let keychain = DiaryAutoExportKeychain(service: fixture.service)
        let saved = try XCTUnwrap(keychain.configuration(for: fixture.binding.diaryID))
        let encoded = try JSONEncoder().encode(saved)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "method")
        legacy.removeValue(forKey: "headers")
        let decoded = try JSONDecoder().decode(
            DiaryAutoExportConfiguration.self, from: JSONSerialization.data(withJSONObject: legacy)
        )
        XCTAssertEqual(decoded.profile, profile)
        XCTAssertEqual(decoded.token, "secret")
        try keychain.write(decoded)
        let legacyHeaders = try await exporter.editableHeaders(for: fixture.binding, revision: profile.revision)
        XCTAssertEqual(legacyHeaders, ["Authorization": "Bearer secret"])
        receiver.reply(.status(307, ["Location": other.url.absoluteString]))
        let redirect = try await exporter.testConnection(for: fixture.binding, revision: profile.revision)
        XCTAssertEqual(redirect.httpStatus, 307)
        XCTAssertEqual(redirect.failure, .redirect)
        XCTAssertEqual(receiver.requests.count, 1)
        XCTAssertTrue(other.requests.isEmpty)
        // URLProtocol delivers a response, not a CFNetwork redirect. Exercise the delegate decision explicitly.
        let (_, stream) = AsyncStream<DiaryAutoExportTransport.Result>.makeStream()
        let delegate = DiaryAutoExportTransport(response: stream)
        let task = URLSession.shared.dataTask(with: receiver.url)
        defer { task.cancel() }
        let response = try XCTUnwrap(HTTPURLResponse(
            url: receiver.url,
            statusCode: 307,
            httpVersion: nil,
            headerFields: nil
        ))
        let replacement: URLRequest? = await withCheckedContinuation { continuation in
            delegate.urlSession(
                URLSession.shared,
                task: task,
                willPerformHTTPRedirection: response,
                newRequest: URLRequest(url: other.url)
            ) {
                continuation.resume(returning: $0)
            }
        }
        XCTAssertNil(replacement)

        receiver.reply(.error(.timedOut))
        let failure = try await exporter.testConnection(for: fixture.binding, revision: profile.revision)
        XCTAssertEqual(failure.failure, .timedOut)
        XCTAssertNil(failure.httpStatus)
        XCTAssertEqual(receiver.requests.count, 2)
        await expect(.testRequired) { _ = try await exporter.setEnabled(
            true,
            for: fixture.binding,
            revision: profile.revision
        ) }
    }

    func testRechecksAccessAfterReadingAndCancelsAnActiveRequest() async throws {
        let receiver = try DiaryAutoExportStub.Receiver()
        let fixture = makeFixture()
        let entitlement = Mutex(true)
        let access = Mutex(true)
        let pauseValidation = Mutex(false)
        let validationStarted = AsyncStream<Void>.makeStream()
        let validationRelease = AsyncStream<Void>.makeStream()
        let readStarted = AsyncStream<Void>.makeStream()
        let readRelease = AsyncStream<Void>.makeStream()
        let exporter = fixture.exporter(
            authorize: { entitlement.withLock { $0 } },
            revalidate: { _ in
                if !access.withLock({ $0 }) {
                    throw DiaryAutoExportError.diaryUnavailable
                }
                if pauseValidation.withLock({ $0 }) {
                    validationStarted.continuation.yield()
                    for await _ in validationRelease.stream {
                        break
                    }
                }
            },
            read: { _, range, cutoff in
                readStarted.continuation.yield()
                for await _ in readRelease.stream {
                    break
                }
                return try CompactDiaryExport.sample(range: range, asOf: cutoff)
            }
        )
        defer {
            validationStarted.continuation.finish()
            validationRelease.continuation.finish()
            readRelease.continuation.finish()
            readStarted.continuation.finish()
        }
        let profile = try await exporter.save(
            for: fixture.binding,
            url: receiver.url.absoluteString,
            token: .keep,
            period: .today
        )
        _ = try await exporter.testConnection(for: fixture.binding, revision: profile.revision)
        let enabled = try await exporter.setEnabled(true, for: fixture.binding, revision: profile.revision)

        entitlement.withLock { $0 = false }
        await expect(.notEntitled) {
            _ = try await exporter.editableHeaders(for: fixture.binding, revision: enabled.revision)
        }
        entitlement.withLock { $0 = true }
        access.withLock { $0 = false }
        await expect(.diaryUnavailable) {
            _ = try await exporter.editableHeaders(for: fixture.binding, revision: enabled.revision)
        }
        access.withLock { $0 = true }

        pauseValidation.withLock { $0 = true }
        let duringValidation = Task {
            try await exporter.testConnection(for: fixture.binding, revision: enabled.revision)
        }
        var validations = validationStarted.stream.makeAsyncIterator()
        _ = await validations.next()
        entitlement.withLock { $0 = false }
        validationRelease.continuation.yield()
        await expect(.notEntitled) { _ = try await duringValidation.value }
        XCTAssertEqual(receiver.requests.count, 1)
        entitlement.withLock { $0 = true }
        let duringStartInvalidation = Task {
            try await exporter.testConnection(for: fixture.binding, revision: enabled.revision)
        }
        _ = await validations.next()
        let activeDeliveries = await exporter.activeDeliveries()
        let delivery = try XCTUnwrap(activeDeliveries[fixture.binding.diaryID])
        XCTAssertEqual(delivery.expectedRecordURI, fixture.binding.expectedRecordURI)
        exporter.invalidateDeliveryStart(for: fixture.binding.diaryID, ifDeliveryIs: delivery.id)
        pauseValidation.withLock { $0 = false }
        validationRelease.continuation.yield()
        await expect(.cancelled) { _ = try await duringStartInvalidation.value }
        XCTAssertEqual(receiver.requests.count, 1)

        // DR / RE: the durable deletion fence wins over a request that has
        // already passed its first access check and over a queued profile save.
        pauseValidation.withLock { $0 = true }
        let duringDeletion = Task {
            try await exporter.testConnection(for: fixture.binding, revision: enabled.revision)
        }
        _ = await validations.next()
        exporter.blockDeletionTargets([(fixture.binding.diaryID, fixture.binding.expectedRecordURI)])
        await expect(.diaryUnavailable) {
            _ = try await exporter.save(
                for: fixture.binding, url: receiver.url.absoluteString, token: .keep, period: .last7Days
            )
        }
        pauseValidation.withLock { $0 = false }
        validationRelease.continuation.yield()
        await expect(.cancelled) { _ = try await duringDeletion.value }
        await expect(.diaryUnavailable) { try await exporter.removeLocalProfile(diaryID: fixture.binding.diaryID) }
        XCTAssertEqual(receiver.requests.count, 1)
        let stillEnabled = try await exporter.profile(for: fixture.binding)
        XCTAssertEqual(stillEnabled?.revision, enabled.revision)
        exporter.unblockDeletionTargets([fixture.binding.diaryID])

        pauseValidation.withLock { $0 = true }
        let staleSave = Task {
            try await exporter.saveVerified(
                for: fixture.binding, url: receiver.url.absoluteString, token: .keep,
                period: .last7Days, format: (method: .post, headers: nil)
            )
        }
        _ = await validations.next()
        let staleLocalEpoch = try XCTUnwrap(exporter.localMutationEpoch(for: fixture.binding.diaryID))
        exporter.blockDeletionTargets([(fixture.binding.diaryID, fixture.binding.expectedRecordURI)])
        exporter.unblockDeletionTargets([fixture.binding.diaryID])
        pauseValidation.withLock { $0 = false }
        validationRelease.continuation.yield()
        await expect(.diaryUnavailable) { _ = try await staleSave.value }
        await expect(.diaryUnavailable) {
            try await exporter.removeLocalProfile(
                diaryID: fixture.binding.diaryID, expectedWriteEpoch: staleLocalEpoch
            )
        }
        let afterStaleSave = try await exporter.profile(for: fixture.binding)
        XCTAssertEqual(afterStaleSave?.revision, enabled.revision)

        var reads = readStarted.stream.makeAsyncIterator()
        let duringEntitlementChange = Task { try await exporter.send(
            for: fixture.binding,
            profileID: enabled.id,
            source: .manual
        ) }
        _ = await reads.next()
        entitlement.withLock { $0 = false }
        readRelease.continuation.yield()
        await expect(.notEntitled) { _ = try await duringEntitlementChange.value }
        XCTAssertEqual(receiver.requests.count, 1)

        entitlement.withLock { $0 = true }
        let duringAccessChange = Task { try await exporter.sendAll(
            for: fixture.binding,
            profileID: enabled.id,
            expectedRevision: enabled.revision
        ) }
        _ = await reads.next()
        access.withLock { $0 = false }
        readRelease.continuation.yield()
        await expect(.diaryUnavailable) { _ = try await duringAccessChange.value }
        XCTAssertEqual(receiver.requests.count, 1)
        await expect(.diaryUnavailable) {
            _ = try await exporter.send(for: fixture.binding, profileID: enabled.id, source: .shortcut)
        }
        let deniedJournal = try await exporter.history(for: fixture.binding)
        XCTAssertEqual(
            deniedJournal.compactMap(\.failure),
            [.diaryUnavailable, .diaryUnavailable, .notEntitled, .notEntitled]
        )
        XCTAssertEqual(deniedJournal.first?.source, .shortcut)
        XCTAssertNotNil(deniedJournal.first?.range)
        XCTAssertNil(deniedJournal.first?.eventCount)
        XCTAssertNotNil(deniedJournal.dropFirst().first?.eventCount)

        access.withLock { $0 = true }
        let duringEdit = Task { try await exporter.send(for: fixture.binding, profileID: enabled.id, source: .manual) }
        _ = await reads.next()
        let edited = try await exporter.save(
            for: fixture.binding,
            url: receiver.url.absoluteString,
            token: .keep,
            period: .yesterday
        )
        XCTAssertEqual(edited.id, enabled.id)
        readRelease.continuation.yield()
        await expect(.cancelled) { _ = try await duringEdit.value }
        XCTAssertEqual(receiver.requests.count, 1)

        let started = AsyncStream<Void>.makeStream()
        let stopped = AsyncStream<Void>.makeStream()
        receiver.reply(.hold(started.continuation, stopped.continuation))
        defer {
            started.continuation.finish()
            stopped.continuation.finish()
        }
        let duringTest = Task { try await exporter.testConnection(for: fixture.binding, revision: edited.revision) }
        var starts = started.stream.makeAsyncIterator()
        _ = await starts.next()
        await exporter.invalidateInFlight(for: UUID())
        await expect(.alreadySending) {
            _ = try await exporter.testConnection(for: fixture.binding, revision: edited.revision)
        }
        await exporter.invalidateInFlight(for: fixture.binding.diaryID)
        await expect(.cancelled) { _ = try await duringTest.value }
        var stops = stopped.stream.makeAsyncIterator()
        _ = await stops.next()
        let latest = try await exporter.profile(for: fixture.binding)
        XCTAssertEqual(latest?.hasSuccessfulTest, false)
        let afterCancellation = try await exporter.history(for: fixture.binding)
        XCTAssertEqual(afterCancellation.map(\.id), deniedJournal.map(\.id))
        await expect(.testRequired) { _ = try await exporter.setEnabled(
            true,
            for: fixture.binding,
            revision: edited.revision
        ) }
        // The deletion can begin after the last access check but before the
        // response is persisted. No history or consent may be written then.
        receiver.reply(.status(200))
        await exporter.setBeforeRecordForTesting {
            exporter.blockDeletionTargets([(fixture.binding.diaryID, fixture.binding.expectedRecordURI)])
        }
        await expect(.cancelled) {
            _ = try await exporter.testConnection(for: fixture.binding, revision: edited.revision)
        }
        await exporter.setBeforeRecordForTesting(nil)
        let afterBlockedRecord = try await exporter.history(for: fixture.binding)
        XCTAssertEqual(afterBlockedRecord.map(\.id), deniedJournal.map(\.id))
        exporter.unblockDeletionTargets([fixture.binding.diaryID])
    }

    func testOfflineConsentRevocationAndConfirmedCleanupOnlyAffectLocalProfiles() async throws {
        let receiver = try DiaryAutoExportStub.Receiver()
        let fixture = makeFixture()
        let otherService = makeFixture()
        let otherExporter = otherService.exporter()
        let access = Mutex(true)
        let exporter = fixture.exporter(revalidate: { _ in
            if !access.withLock({ $0 }) {
                throw DiaryAutoExportError.diaryUnavailable
            }
        })
        let profile = try await exporter.save(
            for: fixture.binding, url: receiver.url.absoluteString, token: .replace("secret"), period: .today
        )
        _ = try await exporter.testConnection(for: fixture.binding, revision: profile.revision)
        let enabled = try await exporter.setEnabled(true, for: fixture.binding, revision: profile.revision)
        access.withLock { $0 = false }

        try await exporter.revokeLocalConsent(diaryID: fixture.binding.diaryID)
        try await exporter.revokeLocalConsent(diaryID: fixture.binding.diaryID)
        let revoked = try await exporter.profile(for: fixture.binding)
        XCTAssertEqual(revoked?.isEnabled, false)
        XCTAssertNotEqual(revoked?.revision, enabled.revision)
        let hasLocalProfile = try await exporter.hasLocalProfile(for: fixture.binding.diaryID)
        XCTAssertTrue(hasLocalProfile)
        let shortcuts = try await exporter.shortcutProfiles()
        XCTAssertTrue(shortcuts.isEmpty)

        let originalURI = try XCTUnwrap(fixture.binding.expectedRecordURI)
        let replacementURI = try XCTUnwrap(URL(string: "x-coredata://test/BabyRecord/replacement"))
        let capturedValue = try await exporter.deletionProfile(
            diaryID: fixture.binding.diaryID, expectedRecordURI: originalURI, expectedScope: fixture.binding.scope
        )
        let captured = try XCTUnwrap(capturedValue)
        let conflicts = try await exporter.hasConflictingProfile(
            diaryID: fixture.binding.diaryID, expectedRecordURI: replacementURI,
            scope: captured.scope, revision: captured.revision
        )
        XCTAssertTrue(conflicts)
        let replacementCapture = try await exporter.deletionProfile(
            diaryID: fixture.binding.diaryID, expectedRecordURI: replacementURI, expectedScope: fixture.binding.scope
        )
        XCTAssertNil(replacementCapture)
        let wrongScopeCapture = try await exporter.deletionProfile(
            diaryID: fixture.binding.diaryID, expectedRecordURI: originalURI, expectedScope: "different-account"
        )
        XCTAssertNil(wrongScopeCapture)
        let replacementBinding = DiaryAutoExportBinding(
            diaryID: fixture.binding.diaryID, scope: "replacement-scope", expectedRecordURI: replacementURI
        )
        await expect(.diaryUnavailable) {
            _ = try await exporter.save(
                for: replacementBinding, url: receiver.url.absoluteString, token: .keep, period: .today
            )
        }
        await expect(.diaryUnavailable) {
            try await exporter.removeProfile(
                diaryID: fixture.binding.diaryID, expectedRecordURI: replacementURI,
                scope: captured.scope, revision: captured.revision
            )
        }
        let preserved = try await exporter.profile(for: fixture.binding)
        XCTAssertNotNil(preserved)
        _ = try await exporter.save(
            for: fixture.binding, url: receiver.url.absoluteString, token: .keep, period: .last7Days
        )
        let revisionConflict = try await exporter.hasConflictingProfile(
            diaryID: fixture.binding.diaryID, expectedRecordURI: originalURI,
            scope: captured.scope, revision: captured.revision
        )
        XCTAssertTrue(revisionConflict)
        await expect(.diaryUnavailable) {
            try await exporter.removeProfile(
                diaryID: fixture.binding.diaryID, expectedRecordURI: originalURI,
                scope: captured.scope, revision: captured.revision
            )
        }
        let currentValue = try await exporter.deletionProfile(
            diaryID: fixture.binding.diaryID, expectedRecordURI: originalURI, expectedScope: fixture.binding.scope
        )
        let current = try XCTUnwrap(currentValue)
        try await exporter.removeProfile(
            diaryID: fixture.binding.diaryID, expectedRecordURI: originalURI,
            scope: current.scope, revision: current.revision
        )
        try await exporter.removeLocalProfile(diaryID: fixture.binding.diaryID)
        let removed = try await exporter.profile(for: fixture.binding)
        XCTAssertNil(removed)
        let stillHasLocalProfile = try await exporter.hasLocalProfile(for: fixture.binding.diaryID)
        XCTAssertFalse(stillHasLocalProfile)

        _ = try await otherExporter.save(
            for: otherService.binding, url: receiver.url.absoluteString, token: .keep, period: .today
        )
        _ = try await exporter.save(
            for: fixture.binding, url: receiver.url.absoluteString, token: .keep, period: .today
        )
        try await exporter.removeAllProfiles()
        let reset = try await exporter.profile(for: fixture.binding)
        let unrelated = try await otherExporter.profile(for: otherService.binding)
        XCTAssertNil(reset)
        XCTAssertNotNil(unrelated)
    }

    private func expect(_ failure: DiaryAutoExportError, _ action: () async throws -> Void) async {
        do {
            try await action()
            XCTFail("Expected \(failure)")
        } catch {
            XCTAssertEqual(error as? DiaryAutoExportError, failure)
        }
    }

    private func makeFixture() -> Fixture {
        let fixture = Fixture()
        addTeardownBlock { try DiaryAutoExportKeychain(service: fixture.service).remove(for: fixture.binding.diaryID) }

        return fixture
    }

    private struct Fixture: Sendable {
        let service = UUID().uuidString
        let binding = DiaryAutoExportBinding(
            diaryID: UUID(), scope: "Local test authority",
            expectedRecordURI: URL(string: "x-coredata://test/BabyRecord/p1")
        )

        func exporter(
            now: @escaping @Sendable () -> Date = { Date() },
            authorize: @escaping @Sendable () async -> Bool = { true },
            revalidate: @escaping @Sendable (DiaryAutoExportBinding) async throws -> Void = { _ in },
            read: @escaping @Sendable (DiaryAutoExportBinding, DiaryExportRange, Date) async throws
                -> CompactDiaryExport = { _, _, _ in
                    throw DiaryAutoExportError.diaryUnavailable
                }
        ) -> DiaryAutoExport {
            DiaryAutoExport(
                authorize: authorize, revalidate: revalidate, read: read, keychainService: service,
                protocolClasses: [DiaryAutoExportStub.self], now: now
            )
        }
    }
}

final class DiaryAutoExportStub: URLProtocol, @unchecked Sendable {
    static let responseBody = "private server response"
    private static let receivers = Mutex<[String: ReceiverState]>([:])

    enum Reply: Sendable {
        case status(Int, [String: String] = [:])
        case error(URLError.Code)
        case hold(AsyncStream<Void>.Continuation, AsyncStream<Void>.Continuation)
    }

    struct Request: Sendable {
        let request: URLRequest
        let body: Data
    }

    final class ReceiverState: Sendable {
        let reply = Mutex<Reply>(.status(204))
        let requests = Mutex<[Request]>([])
    }

    final class Receiver {
        let url: URL
        private let host = "\(UUID().uuidString.lowercased()).invalid"
        private let state = ReceiverState()

        init() throws {
            url = try XCTUnwrap(URL(string: "https://\(host):8443/export?key=opaque"))
            receivers.withLock { $0[host] = state }
        }

        deinit { receivers.withLock { $0[host] = nil } }

        var requests: [Request] {
            state.requests.withLock { $0 }
        }

        func reply(_ reply: Reply) {
            state.reply.withLock { $0 = reply }
        }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host()?.hasSuffix(".invalid") == true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let state, let client else { return }
        state.requests.withLock { $0.append(Request(request: request, body: request.httpBody ?? streamedBody())) }
        switch state.reply.withLock({ $0 }) {
        case let .status(code, headers):
            guard let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)
            else { return }
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if code != 204 {
                client.urlProtocol(self, didLoad: Data(Self.responseBody.utf8))
            }
            client.urlProtocolDidFinishLoading(self)
        case let .error(code):
            client.urlProtocol(self, didFailWithError: URLError(code))
        case let .hold(started, _):
            started.yield()
        }
    }

    override func stopLoading() {
        if let state, case let .hold(_, stopped) = state.reply.withLock({ $0 }) {
            stopped.yield()
        }
    }

    private var state: ReceiverState? {
        guard let host = request.url?.host() else { return nil }

        return Self.receivers.withLock { $0[host] }
    }

    private func streamedBody() -> Data {
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 {
                break
            }
            data.append(contentsOf: buffer.prefix(count))
        }

        return data
    }
}
