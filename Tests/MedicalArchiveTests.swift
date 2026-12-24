import CoreData
import CryptoKit
import Foundation
@testable import Malysh
import UIKit
import XCTest

@MainActor
final class MedicalArchiveTests: XCTestCase {
    func testImportPreservesOriginalReviewAndExport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("archive")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("Fixture.pdf")
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 300)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            ("Synthetic report" as NSString).draw(
                at: CGPoint(x: 20, y: 20),
                withAttributes: [.font: UIFont.systemFont(ofSize: 14)]
            )
        }
        try data.write(to: fixture)
        let access = MedicalArchiveAccess()
        let archive = MedicalArchive(root: folder)
        try await archive.importFile(fixture, access: access)
        do {
            try await archive.importFile(fixture, access: access)
            XCTFail("Identical content must not create another item")
        } catch MedicalArchive.Failure.duplicate {}
        let items = try await archive.items(access)
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertFalse(item.reviewed)
        let original = try await archive.original(item, access: access)
        XCTAssertEqual(original, data)
        let suggestion = try await archive.suggestTitle(item, access: access)
        XCTAssertEqual(suggestion, "Synthetic report")
        let unreviewed = root.appendingPathComponent("unreviewed")
        try FileManager.default.createDirectory(at: unreviewed, withIntermediateDirectories: false)
        _ = try MedicalArchivePortable.stage([item], at: unreviewed) { _ in data }
        let unreviewedManifest = try String(contentsOf: unreviewed.appendingPathComponent("manifest.json"),
                                            encoding: .utf8)
        XCTAssertFalse(unreviewedManifest.contains("Synthetic report"))
        XCTAssertTrue(unreviewedManifest.contains("\"reviewed\" : false"))
        let parent = folder
        let itemFolder = parent.appendingPathComponent(item.id.uuidString)
        let interrupted = parent.appendingPathComponent("." + item.id.uuidString)
        try FileManager.default.moveItem(at: itemFolder, to: interrupted)
        let recovered = try await MedicalArchive(root: folder).items(access)
        XCTAssertEqual(recovered.map(\.id), [item.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: itemFolder.path))
        try Data("invalid metadata".utf8).write(to: itemFolder.appendingPathComponent("metadata.json"))
        try FileManager.default.moveItem(at: itemFolder, to: interrupted)
        let missingMetadata = try await archive.inspection(access)
        XCTAssertEqual(missingMetadata.items.count, 1)
        XCTAssertEqual(missingMetadata.unavailableOriginals, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: itemFolder.path))
        XCTAssertFalse(try XCTUnwrap(missingMetadata.items.first).reviewed)
        let recoveredOriginal = try await archive.original(XCTUnwrap(missingMetadata.items.first), access: access)
        XCTAssertEqual(recoveredOriginal, data)
        try FileManager.default.removeItem(at: itemFolder.appendingPathComponent("metadata.json"))
        try FileManager.default.createDirectory(at: itemFolder.appendingPathComponent("metadata.json"),
                                                withIntermediateDirectories: false)
        let unreadableMetadata = try await archive.inspection(access)
        XCTAssertEqual(unreadableMetadata.items.map(\.id), [item.id])
        XCTAssertEqual(unreadableMetadata.unavailableOriginals, 0)
        try FileManager.default.removeItem(at: itemFolder.appendingPathComponent("metadata.json"))
        let metadataURL = itemFolder.appendingPathComponent("metadata.json")
        let json = try JSONEncoder().encode(item)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        object["kind"] = "image"
        try JSONSerialization.data(withJSONObject: object).write(to: metadataURL)
        let mismatchedKind = try await archive.inspection(access)
        XCTAssertEqual(mismatchedKind.items.map(\.id), [item.id])
        XCTAssertFalse(try XCTUnwrap(mismatchedKind.items.first).reviewed)
        object["kind"] = "unknown"
        object["fingerprint"] = String(repeating: "0", count: 64)
        try JSONSerialization.data(withJSONObject: object).write(to: metadataURL)
        let mismatchedFingerprint = try await archive.inspection(access)
        XCTAssertTrue(mismatchedFingerprint.items.isEmpty)
        XCTAssertEqual(mismatchedFingerprint.unavailableOriginals, 1)
        object["fingerprint"] = "invalid"
        try JSONSerialization.data(withJSONObject: object).write(to: metadataURL)
        let malformedFingerprint = try await archive.inspection(access)
        XCTAssertEqual(malformedFingerprint.items.map(\.id), [item.id])
        XCTAssertFalse(try XCTUnwrap(malformedFingerprint.items.first).reviewed)
        object["fingerprint"] = item.fingerprint
        try JSONSerialization.data(withJSONObject: object).write(to: metadataURL)
        try await archive.review(XCTUnwrap(missingMetadata.items.first), title: "Checked",
                                 category: .exams, access: access)
        let reopened = try await MedicalArchive(root: folder).items(access)
        XCTAssertEqual(reopened.first?.title, "Checked")
        XCTAssertEqual(reopened.first?.category, .exams)
        XCTAssertEqual(reopened.first?.reviewed, true)
        let staged = root.appendingPathComponent("portable")
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
        var unsafeTitle = try XCTUnwrap(reopened.first)
        unsafeTitle.title = "=../../Synthetic report"
        let paths = try MedicalArchivePortable.stage([unsafeTitle], at: staged) { _ in data }
        XCTAssertEqual(paths.count, 3)
        let readme = try String(contentsOf: staged.appendingPathComponent("README.txt"), encoding: .utf8)
        XCTAssertTrue(readme.contains("shasum -a 256"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(MedicalArchivePortable.Manifest.self,
                                          from: Data(contentsOf: staged.appendingPathComponent("manifest.json")))
        let exported = try XCTUnwrap(manifest.documents.first)
        XCTAssertEqual(manifest.schemaVersion, 1)
        XCTAssertEqual(exported.title, unsafeTitle.title)
        XCTAssertTrue(exported.original.path.hasPrefix("documents/exams/undated-Synthetic-report--"))
        XCTAssertFalse(exported.original.path.contains(".."))
        XCTAssertEqual(exported.original.mimeType, "application/pdf")
        XCTAssertEqual(exported.original.byteCount, data.count)
        let expectedHash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(exported.original.sha256, expectedHash)
        XCTAssertEqual(try Data(contentsOf: staged.appendingPathComponent(exported.original.path)), data)
        XCTAssertTrue(try String(contentsOf: staged.appendingPathComponent("index.csv"), encoding: .utf8)
            .contains("'=../../Synthetic report"))
        let destination = root.appendingPathComponent("snapshots")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        try archive.copySnapshot(paths, from: staged, to: destination, access: access)
        let prior = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: destination, includingPropertiesForKeys: nil
        ).first)
        let priorManifest = try Data(contentsOf: prior.appendingPathComponent("manifest.json"))
        do {
            try archive.copySnapshot(paths + ["missing-original"], from: staged, to: destination, access: access)
            XCTFail("A failed copy must not be published")
        } catch {}
        let snapshots = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
        XCTAssertEqual(snapshots, [prior])
        XCTAssertEqual(try Data(contentsOf: prior.appendingPathComponent("manifest.json")), priorManifest)
        // HE-ARCH: an interrupted import must not permanently block export,
        // and deleting its unavailable entry must not touch a healthy original.
        let brokenName = "." + UUID().uuidString
        let brokenDraft = parent.appendingPathComponent(brokenName)
        try FileManager.default.createDirectory(at: brokenDraft, withIntermediateDirectories: false)
        let interruptedInspection = try await archive.inspection(access)
        XCTAssertEqual(interruptedInspection.unavailableEntries, [brokenName])
        do {
            try await archive.removeUnavailable(item.id.uuidString, access: access)
            XCTFail("A healthy original cannot be removed as an unavailable entry")
        } catch MedicalArchive.Failure.invalid {}
        try await archive.removeUnavailable(brokenName, access: access)
        XCTAssertEqual(try Data(contentsOf: itemFolder.appendingPathComponent("original")), data)
        let cleared = try await archive.inspection(access)
        XCTAssertTrue(cleared.unavailableEntries.isEmpty)
        try Data("damaged".utf8).write(to: itemFolder.appendingPathComponent("original"))
        let damaged = try await archive.inspection(access)
        XCTAssertTrue(damaged.items.isEmpty)
        XCTAssertEqual(damaged.unavailableOriginals, 1)
        do {
            try await archive.export(to: root, access: access)
            XCTFail("A partial archive must not be reported as a complete export")
        } catch MedicalArchive.Failure.damagedArchive {}
        try data.write(to: itemFolder.appendingPathComponent("original"))
        let incompletePNG = Data(UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
            .pngData { _ in }.prefix(33))
        do {
            _ = try await archive.importPhoto(incompletePNG, access: access)
            XCTFail("A truncated image cannot be accepted as a readable original")
        } catch MedicalArchive.Failure.invalid {}
        let freshAccess = MedicalArchiveAccess()
        let retained = try await MedicalArchive(root: folder).items(freshAccess)
        XCTAssertEqual(retained.map(\.id), [item.id])
    }

    func testFilingSuggestionIsConservativeAndCanSuggestOnlyExplicitValidDates() throws {
        let sure = try XCTUnwrap(LocalMedicalDocumentRecognition.filingSuggestion(
            from: "Общий анализ крови\nДата документа: 2028-02-29\nСинтетическая запись"
        ))
        XCTAssertEqual(sure.category, .labs)
        XCTAssertEqual(sure.documentDate, "2028-02-29")
        XCTAssertEqual(sure.title, "Общий анализ крови")
        let mixed = try XCTUnwrap(LocalMedicalDocumentRecognition.filingSuggestion(
            from: "Заключение врача\nРезультаты анализов\nДата документа: 2027-02-29"
        ))
        XCTAssertNil(mixed.category)
        XCTAssertNil(mixed.documentDate)
        let kazakh = try XCTUnwrap(LocalMedicalDocumentRecognition.filingSuggestion(
            from: "Қан талдауы\nҚұжат күні: 2028-02-29"
        ))
        XCTAssertEqual(kazakh.category, .labs)
        XCTAssertEqual(kazakh.documentDate, "2028-02-29")
        XCTAssertNil(LocalMedicalDocumentRecognition.filingSuggestion(from: "  "))
    }

    func testStandaloneArchiveSurvivesNewAccessAndEmptyExportFails() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("legacy-scoped-folder")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let untouched = legacy.appendingPathComponent("original")
        let legacyData = Data("synthetic legacy original".utf8)
        try legacyData.write(to: untouched)
        let archive = MedicalArchive(root: root.appendingPathComponent("archive"))
        let first = MedicalArchiveAccess()
        let second = MedicalArchiveAccess()
        let fixture = root.appendingPathComponent("Fixture.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
            .pdfData { context in context.beginPage() }.write(to: fixture)
        do {
            try await archive.export(to: root, access: second)
            XCTFail("Empty copies cannot announce success")
        } catch MedicalArchive.Failure.emptyExport {}
        try await archive.importFile(fixture, access: first)
        let firstItems = try await archive.items(first)
        let secondItems = try await archive.items(second)
        XCTAssertEqual(firstItems.map(\.id), secondItems.map(\.id))
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Первый синтетический")
        let sibling = Baby(name: "Второй синтетический")
        try persistence.saveBaby(baby)
        try persistence.saveBaby(sibling)
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        store.applyVerifiedPartnerAccount("_synthetic_first", previous: nil)
        store.applyVerifiedPartnerAccount("_synthetic_other", previous: "_synthetic_first")
        let shared = Baby(name: "Общий синтетический")
        let sharedObject = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord",
                                                               into: persistence.container.viewContext)
        try persistence.container.viewContext.assign(sharedObject, to: XCTUnwrap(persistence.sharedStore))
        sharedObject.setValue(shared.id, forKey: "id")
        sharedObject.setValue(shared.name, forKey: "name")
        sharedObject.setValue(shared.birthDate, forKey: "birthDate")
        try sharedObject.setValue(JSONEncoder().encode(shared), forKey: "payload")
        try persistence.container.viewContext.save()
        try await store.refresh()
        persistence.container.viewContext.delete(sharedObject)
        try persistence.container.viewContext.save()
        try await store.refresh()
        do {
            try await persistence.removeDiary(id: baby.id, invited: true)
            XCTFail("A private diary cannot be deleted as an invitation")
        } catch Persistence.Failure.diaryChanged {}
        let archiveFolder = root.appendingPathComponent("archive")
        let unavailable = root.appendingPathComponent("archive-unavailable")
        try FileManager.default.moveItem(at: archiveFolder, to: unavailable)
        try Data("not a directory".utf8).write(to: archiveFolder)
        try await store.removeDiaries(.one(baby.id, invited: false))
        try await store.removeDiaries(.all)
        XCTAssertTrue(try persistence.babies().isEmpty)
        try FileManager.default.removeItem(at: archiveFolder)
        try FileManager.default.moveItem(at: unavailable, to: archiveFolder)
        first.invalidate()
        let reopened = try await MedicalArchive(root: root.appendingPathComponent("archive")).items(second)
        XCTAssertEqual(reopened.map(\.id), secondItems.map(\.id))
        let retained = try await archive.original(XCTUnwrap(reopened.first), access: second)
        XCTAssertEqual(retained, try Data(contentsOf: fixture))
        XCTAssertEqual(try Data(contentsOf: untouched), legacyData)
    }
}
