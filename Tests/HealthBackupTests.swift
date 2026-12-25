import CryptoKit
@testable import Malysh
import XCTest

@MainActor
final class HealthBackupTests: XCTestCase {
    // DP: independent copies need new identifiers while retaining internal
    // visit, facility and manual-plan links, including after a retry.
    func testPairedRecoveryRemapsHealthLinksAndReusesSavedIdentifiers() async throws {
        let source = UUID()
        let target = UUID()
        let facility = HealthRecord(babyID: source, body: .facility(MedicalFacility(name: "Клиника")))
        let snapshot = HealthFacilitySnapshot(id: facility.id, facility: MedicalFacility(name: "Клиника"))
        let manual = HealthPlanItem(key: UUID().uuidString, title: "План", kind: .exam,
                                    facility: snapshot, personalization: HealthPlanPersonalization(facility: snapshot))
        let builtin = HealthPlanItem(key: "routine-exam", title: "Осмотр", kind: .exam)
        let visit = HealthRecord(babyID: source, visitInstanceID: UUID(), body: .visit(MedicalVisit(
            title: "Приём", start: .now, facility: snapshot, items: [manual, builtin]
        )))
        let fact = HealthRecord(babyID: source, body: .fact(HealthFact(
            title: "Осмотр", kind: .exam, day: CivilDay(date: .now), items: [manual, builtin],
            visitID: visit.id, facility: snapshot
        )))
        let plan = HealthRecord(babyID: source, body: .plan(manual))
        let originals = [facility, visit, fact, plan]
        let backup = HealthBackup()
        let copy = try await backup.remapHealth(originals, sourceBabyID: source, targetBabyID: target)
        let copiedFacility = copy.records[0]
        let copiedVisit = copy.records[1]
        let copiedFact = copy.records[2]
        let copiedPlan = copy.records[3]
        XCTAssertTrue(copy.records.allSatisfy { $0.babyID == target })
        XCTAssertTrue(Set(copy.records.map(\.id)).isDisjoint(with: originals.map(\.id)))
        XCTAssertNotEqual(copiedVisit.visitInstanceID, visit.visitInstanceID)
        guard case let .visit(visitBody) = copiedVisit.body, case let .fact(factBody) = copiedFact.body,
              case let .plan(planBody) = copiedPlan.body else { return XCTFail("Unexpected copied record kinds") }
        XCTAssertEqual(factBody.visitID, copiedVisit.id)
        XCTAssertEqual(visitBody.facility?.id, copiedFacility.id)
        XCTAssertEqual(factBody.facility?.id, copiedFacility.id)
        XCTAssertEqual(planBody.facility?.id, copiedFacility.id)
        XCTAssertEqual(planBody.personalization?.facility?.id, copiedFacility.id)
        XCTAssertNotEqual(planBody.key, manual.key)
        XCTAssertEqual(visitBody.items[0].key, planBody.key)
        XCTAssertEqual(factBody.items[0].key, planBody.key)
        XCTAssertEqual(visitBody.items[1].key, builtin.key)
        let persisted = try JSONDecoder().decode([UUID: UUID].self, from: JSONEncoder().encode(copy.identifiers))
        let retry = try await backup.remapHealth(originals, sourceBabyID: source, targetBabyID: target,
                                                 identifiers: persisted)
        XCTAssertEqual(retry.records, copy.records)
        let destination = try await openStore(babyID: target)
        try await destination.restore(copy.records, epoch: destination.epoch)
        let initiallyRestored = destination.records
        let reopened = try await openStore(babyID: target, cleanUp: false)
        let afterCommit = try await backup.previewRecoveryCopy(retry.records, babyID: target,
                                                               existing: reopened.records)
        XCTAssertTrue(afterCommit.additions.isEmpty)
        try await reopened.restore(retry.records, epoch: reopened.epoch)
        XCTAssertEqual(reopened.records, initiallyRestored)
        var stored = copy.records
        for index in stored.indices {
            stored[index].revision = UUID()
            if case .visit = stored[index].body {
                stored[index].visitInstanceID = UUID()
            }
        }
        let reconciled = try await backup.previewRecoveryCopy(retry.records, babyID: target, existing: stored)
        XCTAssertEqual(reconciled.unchangedCount, copy.records.count)
        XCTAssertTrue(reconciled.additions.isEmpty)
        if case var .fact(value) = stored[2].body {
            value.note = "Другая запись"
            stored[2].body = .fact(value)
        }
        do {
            _ = try await backup.previewRecoveryCopy(retry.records, babyID: target, existing: stored)
            XCTFail("A changed destination record must not be silently overwritten")
        } catch {}
        var incomplete = persisted
        incomplete.removeValue(forKey: visit.id)
        do {
            _ = try await backup.remapHealth(originals, sourceBabyID: source, targetBabyID: target,
                                             identifiers: incomplete)
            XCTFail("An incomplete saved map cannot generate different IDs on retry")
        } catch {}
    }

    // HE-S: a same-diary transfer retains the full medical payload — including personalization and
    // vaccine details — and is safe to repeat.
    func testRoundTripPreservesCombinedVaccineAndFacilitySnapshot() async throws {
        let babyID = UUID()
        let day = CivilDay(date: Date(timeIntervalSince1970: 1_704_067_200), timeZone: .gmt)
        let snapshot = HealthFacilitySnapshot(
            id: UUID(), facility: MedicalFacility(
                name: "Детская клиника", address: "Снимок адреса", website: "clinic:8443/appointments"
            )
        )
        let record = HealthRecord(babyID: babyID, body: .fact(HealthFact(
            title: "КПК", kind: .vaccine, day: day,
            items: [
                HealthPlanItem(key: "measles", title: "Корь", kind: .vaccine),
                HealthPlanItem(key: "mumps", title: "Паротит", kind: .vaccine),
                HealthPlanItem(key: "rubella", title: "Краснуха", kind: .vaccine),
            ],
            facility: snapshot, infections: ["Корь", "Паротит", "Краснуха"], vaccine: "КПК", dose: "Первая",
            vaccinationStage: "Первая", administeredDose: "0,5", doseUnit: "мл", lot: "A123"
        )))
        let planRecord = HealthRecord(babyID: babyID, body: .plan(HealthPlanItem(
            key: "vaccine-dtp-d2", title: "АКДС", kind: .vaccine,
            personalization: HealthPlanPersonalization(
                disposition: .deferred, date: day, reason: "Причина", note: "Заметка", facility: snapshot
            )
        )))
        let exemptRecord = HealthRecord(babyID: babyID, body: .plan(HealthPlanItem(
            key: "routine-exempt", title: "Медотвод", kind: .vaccine,
            personalization: HealthPlanPersonalization(
                disposition: .exempt, reason: "Причина", exemptionUntil: day
            )
        )))
        let visit = HealthRecord(
            babyID: babyID, visitInstanceID: UUID(), body: .visit(MedicalVisit(title: "Visit", start: .now))
        )
        let backup = HealthBackup()
        let export = try await backup.makeExport(babyID: babyID, records: [record, planRecord, exemptRecord, visit])
        let url = try writeFile(export.data)
        let destination = try await openStore(babyID: babyID)

        // Paired recovery must compare the source ID before creating either copy.
        let archive = try await backup.readArchive(url: url, key: export.key)
        XCTAssertEqual(archive.babyID, babyID)
        XCTAssertEqual(archive.records, [record, planRecord, exemptRecord, visit])
        let preview = try await backup.preview(url: url, key: export.key, babyID: babyID, existing: destination.records)
        XCTAssertEqual(Set(preview.additions.map(\.id)), Set([record, planRecord, exemptRecord, visit].map(\.id)))
        XCTAssertTrue(destination.records.isEmpty)
        try await destination.restore(preview.additions, epoch: destination.epoch)

        let reopened = try await openStore(babyID: babyID, cleanUp: false)
        XCTAssertEqual(Set(reopened.records.map(\.id)), Set([record, planRecord, exemptRecord, visit].map(\.id)))
        let restoredFact = try XCTUnwrap(reopened.records.first { $0.id == record.id })
        var expectedFact = record
        expectedFact.revision = restoredFact.revision
        XCTAssertEqual(restoredFact, expectedFact)
        let restoredPlan = try XCTUnwrap(reopened.records.first { $0.id == planRecord.id })
        var expectedPlan = planRecord
        expectedPlan.revision = restoredPlan.revision
        XCTAssertEqual(restoredPlan, expectedPlan)

        let restoredExempt = try XCTUnwrap(reopened.records.first { $0.id == exemptRecord.id })
        var expectedExempt = exemptRecord
        expectedExempt.revision = restoredExempt.revision
        XCTAssertEqual(restoredExempt, expectedExempt)
        let restoredVisit = try XCTUnwrap(reopened.records.first { $0.id == visit.id })
        XCTAssertNotEqual(restoredVisit.visitInstanceID, visit.visitInstanceID)
        let repeated = try await backup.preview(url: url, key: export.key, babyID: babyID, existing: reopened.records)
        XCTAssertTrue(repeated.additions.isEmpty)
        XCTAssertEqual(repeated.unchangedCount, 4)
    }

    // HE-S: v2 keeps per-diary course records and dose metadata in encrypted copies.
    func testOptionalCourseAndDoseRoundTripAndRejectDuplicateCourse() async throws {
        let babyID = UUID()
        let course = HealthVaccinationCourse(direction: .rotavirus, enabled: true, productID: "rota-v-aid")
        let record = HealthRecord(babyID: babyID, body: .vaccinationCourse(course))
        let date = CivilDay(date: Date(timeIntervalSince1970: 1_704_067_200), timeZone: .gmt)
        var shot = HealthFact(title: "Ротавирус", kind: .vaccine, day: date)
        shot.vaccineDose = HealthVaccineDose(
            direction: .rotavirus, productID: "rota-v-aid", schemeID: "fixture", ordinal: 1, rulesVersion: 1
        )
        let fact = HealthRecord(babyID: babyID, body: .fact(shot))
        let backup = HealthBackup()
        let export = try await backup.makeExport(babyID: babyID, records: [record, fact])
        let url = try writeFile(export.data)
        let preview = try await backup.preview(url: url, key: export.key, babyID: babyID, existing: [])
        XCTAssertEqual(preview.additions, [record, fact])
        do {
            let occupied = try await backup.preview(
                url: url, key: export.key, babyID: babyID,
                existing: [HealthRecord(babyID: babyID, body: .vaccinationCourse(
                    HealthVaccinationCourse(direction: .rotavirus, enabled: false)
                ))]
            )
            XCTFail("Occupied direction must reject the whole copy: \(occupied.additionCount)")
        } catch let error as LocalizedError {
            XCTAssertEqual(
                error.errorDescription, "В копии есть конфликтующие записи. Ничего не было заменено."
            )
        }
        do {
            _ = try await backup.makeExport(
                babyID: babyID, records: [record, HealthRecord(babyID: babyID, body: record.body)]
            )
            XCTFail("Duplicate directions must not round-trip")
        } catch {}
    }

    // HE-S: untrusted or wrong-diary files cannot reach confirmation, even with a valid encryption key.
    func testPreviewRejectsWrongKeyTamperingForeignDiaryAndDuplicateIDs() async throws {
        let babyID = UUID()
        let record = HealthRecord(babyID: babyID, body: .facility(MedicalFacility(name: "Клиника")))
        let backup = HealthBackup()
        let export = try await backup.makeExport(babyID: babyID, records: [record])
        let otherKey = try await backup.makeExport(babyID: babyID, records: [record]).key
        let original = try writeFile(export.data)
        var tampered = export.data
        tampered[tampered.count - 1] ^= 1
        let changed = try writeFile(tampered)
        let duplicate = try writeFile(replacingRecords(in: export, with: [record, record]))

        for (name, url, key, selectedBaby) in [
            ("wrong key", original, otherKey, babyID),
            ("modified authentication tag", changed, export.key, babyID),
            ("different diary", original, export.key, UUID()),
            ("authenticated duplicate record", duplicate, export.key, babyID),
        ] {
            do {
                _ = try await backup.preview(url: url, key: key, babyID: selectedBaby, existing: [])
                XCTFail("Preview accepted \(name)")
            } catch {
                // No preview means there is no batch to confirm.
            }
        }
    }

    // HE-S: authenticating a file must not make unsafe values or semantic duplicates importable.
    func testPreviewRejectsUnsafeValuesAndSemanticCollisions() async throws {
        let babyID = UUID()
        let backup = HealthBackup()
        let plan = HealthBody.plan(HealthPlanItem(key: "stable-key", title: "План", kind: .vaccine))
        let calendar = HealthBody.calendar("RU")
        let start = Date(timeIntervalSince1970: 1_704_067_200)
        let export = try await backup.makeExport(babyID: babyID, records: [])
        var invalidDay = CivilDay(date: start, timeZone: .gmt)
        invalidDay.year = Int.max
        let invalidBodies: [HealthBody] = [
            .visit(MedicalVisit(title: "Приём", start: start, reminderMinutes: Int.max)),
            .visit(MedicalVisit(title: "Приём", start: start, durationMinutes: Int.max)),
            .visit(MedicalVisit(title: "Приём", start: start, snoozeUntil: Date(timeIntervalSince1970: 1e20))),
            .fact(HealthFact(title: "Прививка", kind: .vaccine, day: invalidDay)),
            .facility(MedicalFacility(name: "Клиника", latitude: 91, longitude: 0)),
            .facility(MedicalFacility(name: "Клиника", latitude: 0, longitude: -181)),
            .calendar("unknown"),
            .plan(HealthPlanItem(
                key: "deferred", title: "План", kind: .vaccine,
                personalization: HealthPlanPersonalization(date: invalidDay)
            )),
            .plan(HealthPlanItem(
                key: "facility", title: "План", kind: .vaccine,
                personalization: HealthPlanPersonalization(
                    facility: HealthFacilitySnapshot(
                        id: UUID(),
                        facility: MedicalFacility(name: "Клиника", latitude: 91)
                    )
                )
            )),
        ]
        for body in invalidBodies {
            let record = HealthRecord(babyID: babyID, body: body)
            try await assertPreviewRejected(backup, export: export, babyID: babyID, records: [record])
        }
        for body in [plan, calendar] {
            let first = HealthRecord(babyID: babyID, body: body)
            let second = HealthRecord(babyID: babyID, body: body)
            try await assertPreviewRejected(backup, export: export, babyID: babyID, records: [first, second])
            try await assertPreviewRejected(
                backup,
                export: export,
                babyID: babyID,
                records: [first],
                existing: [second]
            )
        }
        for value in ["RU", "RU-all", "off"] {
            let record = HealthRecord(babyID: babyID, body: .calendar(value))
            let url = try writeFile(replacingRecords(in: export, with: [record]))
            let preview = try await backup.preview(url: url, key: export.key, babyID: babyID, existing: [])
            XCTAssertEqual(preview.additions, [record])
        }
    }

    // HE-S: restoring legacy website text must neither block the archive nor make that text openable.
    func testClinicWebsiteOpeningAndLegacyBackup() async throws {
        for (address, expected) in [
            ("clinic:8443", "https://clinic:8443"),
            ("example.org:8443/appointments", "https://example.org:8443/appointments"),
            ("http://clinic:8080/path", "http://clinic:8080/path"),
        ] {
            XCTAssertEqual(HealthFacilityWebsite.url(for: address)?.absoluteString, expected)
        }
        let babyID = UUID()
        let invalidAddresses = ["javascript:123", "file:///private/data", "https://user@clinic", "clinic:65536"]
        let records = invalidAddresses.map { website in
            XCTAssertNil(HealthFacilityWebsite.url(for: website))
            return HealthRecord(babyID: babyID, body: .facility(MedicalFacility(name: "Клиника", website: website)))
        }
        let backup = HealthBackup()
        let export = try await backup.makeExport(babyID: babyID, records: records)
        let url = try writeFile(export.data)
        let preview = try await backup.preview(url: url, key: export.key, babyID: babyID, existing: [])
        XCTAssertEqual(preview.additions, records)
    }

    // HE-S: a local edit after preview must not be overwritten or leave the earlier insert on disk.
    func testConflictAfterPreviewDoesNotPartiallyRestoreBatch() async throws {
        let babyID = UUID()
        let addition = HealthRecord(babyID: babyID, body: .facility(MedicalFacility(name: "Новая клиника")))
        let conflicting = HealthRecord(babyID: babyID, body: .facility(MedicalFacility(name: "Старое название")))
        let backup = HealthBackup()
        let export = try await backup.makeExport(babyID: babyID, records: [addition, conflicting])
        let url = try writeFile(export.data)
        let destination = try await openStore(babyID: babyID)
        let epoch = destination.epoch
        let preview = try await backup.preview(url: url, key: export.key, babyID: babyID, existing: destination.records)
        XCTAssertEqual(preview.additions, [addition, conflicting])

        var local = conflicting
        local.body = .facility(MedicalFacility(name: "Локальная правка"))
        try await destination.create([local], epoch: epoch)
        let before = destination.records

        do {
            _ = try await backup.preview(url: url, key: export.key, babyID: babyID, existing: before)
            XCTFail("Preview accepted a conflicting record")
        } catch {
            // An already visible conflict is rejected before confirmation.
        }
        do {
            try await destination.restore(preview.additions, epoch: epoch)
            XCTFail("Restore accepted a conflict created after preview")
        } catch HealthStorageError.conflict {
            // CAS must reject the entire batch even though the new record comes first.
        }

        XCTAssertEqual(destination.records, before)
        let reopened = try await openStore(babyID: babyID, cleanUp: false)
        XCTAssertEqual(reopened.records, before)
    }

    private func openStore(babyID: UUID, cleanUp: Bool = true) async throws -> HealthStore {
        let store = HealthStore(testing: true)
        let scope = "backup-test-\(babyID.uuidString)"
        if cleanUp {
            addTeardownBlock { try await store.purge([babyID], scopes: [scope]) }
        }
        store.bind(babyID: babyID, scope: scope)
        let deadline = ContinuousClock.now + .seconds(5)
        while !store.isReady, store.error == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard store.isReady, store.error == nil else {
            XCTFail(store.error ?? "HealthStore did not finish loading")
            throw HealthStorageError.unavailable
        }

        return store
    }

    private func writeFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }

        return url
    }

    private func assertPreviewRejected(
        _ backup: HealthBackup, export: HealthBackup.Export, babyID: UUID,
        records: [HealthRecord], existing: [HealthRecord] = []
    ) async throws {
        let url = try writeFile(replacingRecords(in: export, with: records))
        do {
            _ = try await backup.preview(url: url, key: export.key, babyID: babyID, existing: existing)
            XCTFail("Preview accepted unsafe or conflicting records: \(records)")
        } catch {
            // Rejected before confirmation.
        }
    }

    private func replacingRecords(in export: HealthBackup.Export, with records: [HealthRecord]) throws -> Data {
        let key = try SymmetricKey(data: XCTUnwrap(Data(base64Encoded: export.key)))
        let context = Data("dev.dimensi.malysh.health-backup".utf8)
        let box = try AES.GCM.SealedBox(combined: export.data)
        let data = try AES.GCM.open(box, using: key, authenticating: context)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        payload["records"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(records))
        let modified = try JSONSerialization.data(withJSONObject: payload)

        return try XCTUnwrap(AES.GCM.seal(modified, using: key, authenticating: context).combined)
    }
}
