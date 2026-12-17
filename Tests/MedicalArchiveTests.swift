import CryptoKit
import Foundation
import UIKit
import XCTest
@testable import Malysh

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
            ("Synthetic report" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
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
        try await archive.review(item, title: "Checked", category: .exams, access: access)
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
    }
}
