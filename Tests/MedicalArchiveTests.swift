import CryptoKit
import Foundation
@testable import Malysh
import UIKit
import XCTest

@MainActor
final class MedicalArchiveTests: XCTestCase {
    func testImportPreservesOriginalAndScopesReviewAndPurge() async throws {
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
        let baby = UUID()
        let access = HealthAccess(babyID: baby, scope: "fixture-owner")
        let other = HealthAccess(babyID: baby, scope: "fixture-other")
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
        let scope = SHA256.hash(data: Data(access.scope.utf8)).map { String(format: "%02x", $0) }.joined()
        let parent = folder.appendingPathComponent(scope).appendingPathComponent(baby.uuidString)
        let itemFolder = parent.appendingPathComponent(item.id.uuidString)
        let interrupted = parent.appendingPathComponent("." + item.id.uuidString)
        try FileManager.default.moveItem(at: itemFolder, to: interrupted)
        let recovered = try await MedicalArchive(root: folder).items(access)
        XCTAssertEqual(recovered.map(\.id), [item.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: itemFolder.path))
        try Data("invalid metadata".utf8).write(to: itemFolder.appendingPathComponent("metadata.json"))
        let missingMetadata = try await archive.inspection(access)
        XCTAssertEqual(missingMetadata.items.count, 1)
        XCTAssertEqual(missingMetadata.unavailableOriginals, 0)
        XCTAssertFalse(try XCTUnwrap(missingMetadata.items.first).reviewed)
        let recoveredOriginal = try await archive.original(XCTUnwrap(missingMetadata.items.first), access: access)
        XCTAssertEqual(recoveredOriginal, data)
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
        try await archive.copySnapshot(paths, from: staged, to: destination, access: access)
        let prior = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: destination, includingPropertiesForKeys: nil
        ).first)
        let priorManifest = try Data(contentsOf: prior.appendingPathComponent("manifest.json"))
        do {
            try await archive.copySnapshot(paths + ["missing-original"], from: staged, to: destination, access: access)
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
        let isolated = try await archive.items(other)
        XCTAssertTrue(isolated.isEmpty)
        try await archive.importFile(fixture, access: other)
        try await archive.purge([baby], scopes: ["fixture-owner"])
        let removed = try await archive.items(access)
        let retained = try await archive.items(other)
        XCTAssertTrue(removed.isEmpty)
        XCTAssertEqual(retained.count, 1)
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

    func testLocalArchiveIsPerDiaryAndEmptyExportDoesNotSucceed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = MedicalArchive(root: root.appendingPathComponent("archive"))
        let first = HealthAccess(babyID: UUID(), scope: "local", localMode: true)
        let second = HealthAccess(babyID: UUID(), scope: "local", localMode: true)
        let fixture = root.appendingPathComponent("Fixture.pdf")
        try UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 100, height: 100))
            .pdfData { context in context.beginPage() }.write(to: fixture)
        try await archive.importFile(fixture, access: first)
        let firstItems = try await archive.items(first)
        let secondItems = try await archive.items(second)
        XCTAssertEqual(firstItems.count, 1)
        XCTAssertTrue(secondItems.isEmpty)
        do {
            try await archive.export(to: root, access: second)
            XCTFail("Empty copies cannot announce success")
        } catch MedicalArchive.Failure.emptyExport {}
        try await archive.importFile(fixture, access: second)
        try await archive.purge([first.babyID], scopes: ["local"])
        let firstAfterPurge = try await archive.items(first)
        let secondAfterPurge = try await archive.items(second)
        XCTAssertTrue(firstAfterPurge.isEmpty)
        XCTAssertEqual(secondAfterPurge.count, 1)

        // HE-ARCH: switching Health modes must not reveal the other mode's archive.
        let online = HealthAccess(babyID: second.babyID, scope: "account:fixture")
        let offline = HealthAccess(babyID: second.babyID, scope: online.scope, localMode: true)
        try await archive.importFile(fixture, access: online)
        let offlineItems = try await archive.items(offline)
        XCTAssertTrue(offlineItems.isEmpty)
        try await archive.importFile(fixture, access: offline)
        try await archive.purge([second.babyID], scopes: ["offline:account:fixture"])
        let onlineAfterPurge = try await archive.items(online)
        XCTAssertEqual(onlineAfterPurge.count, 1)

        // HE-ARCH: confirming an account before the first scan must not lose it
        // if the archive is opened before the account is confirmed on relaunch.
        let freshID = UUID()
        let firstOwner = HealthAccess(babyID: freshID, scope: "account:first", localMode: true)
        try await archive.configureScope(firstOwner, bound: false)
        try await archive.importFile(fixture, access: firstOwner)
        let unknown = HealthAccess(babyID: freshID, scope: "local", localMode: true)
        try await archive.configureScope(unknown, bound: false)
        do {
            _ = try await archive.items(unknown)
            XCTFail("Unverified access must not create an empty competing archive")
        } catch HealthArchiveAccessError.needsAccount {}
        let again = HealthAccess(babyID: freshID, scope: firstOwner.scope, localMode: true)
        try await archive.configureScope(again, bound: false)
        let retainedAfterRelaunch = try await archive.items(again)
        XCTAssertEqual(retainedAfterRelaunch.count, 1)
        let localHash = SHA256.hash(data: Data("local".utf8)).map { String(format: "%02x", $0) }.joined()
        let foreignHash = SHA256.hash(data: Data("account:second".utf8)).map { String(format: "%02x", $0) }.joined()
        let localFolder = root.appendingPathComponent("archive").appendingPathComponent(localHash)
            .appendingPathComponent(freshID.uuidString)
        try Data().write(to: localFolder.appendingPathComponent(".first-owner-" + foreignHash))
        for scope in ["account:first", "account:second"] {
            let conflicting = HealthAccess(babyID: freshID, scope: scope, localMode: true)
            try await archive.configureScope(conflicting, bound: false)
            do {
                _ = try await archive.items(conflicting)
                XCTFail("Conflicting first-owner markers must not expose the archive")
            } catch HealthArchiveAccessError.unavailable {}
        }
    }
}
