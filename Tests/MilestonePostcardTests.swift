import ImageIO
@testable import Malysh
import UIKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class MilestonePostcardTests: XCTestCase {
    // MI-U: catch lost or cross-key photo drafts and deletion that leaves the private copy behind.
    func testPhotoDraftRoundTripAndSelectiveRemoval() async throws {
        let defaults = UserDefaults.standard
        let viewer = MilestoneViewerID(rawValue: UUID().uuidString)
        let owner = MilestoneViewerID(rawValue: UUID().uuidString)
        let id = MilestoneID(babyID: UUID(), kind: .month01)
        let otherBaby = MilestoneID(babyID: UUID(), kind: id.kind)
        let key = MilestonePostcardDraft.settingsKey(for: id, viewer: viewer)
        let ownerKey = MilestonePostcardDraft.settingsKey(for: id, viewer: owner)
        let otherBabyKey = MilestonePostcardDraft.settingsKey(for: otherBaby, viewer: viewer)
        let libraryID = UUID()
        let diaryID = UUID()
        let ownerPhotoID = UUID()
        let barrierID = UUID()
        defer {
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: ownerKey)
            defaults.removeObject(forKey: otherBabyKey)
            MilestonePostcardDraft.discard(.library(libraryID))
            MilestonePostcardDraft.discard(.library(barrierID))
        }

        let options = MilestonePostcardOptions(
            caption: "Черновик", template: .photo, crop: .init(zoom: 2, x: 0.25, y: -0.5)
        )
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image {
            $0.cgContext.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        try await MilestonePostcardDraft.writeLibraryPhoto(jpeg, id: libraryID)
        let draft = MilestonePostcardDraft(options: options, singlePhoto: .library(libraryID))
        try defaults.set(encoder.encode(draft), forKey: key)

        let saved = try XCTUnwrap(defaults.data(forKey: key))
        let restored = try decoder.decode(MilestonePostcardDraft.self, from: saved)
        XCTAssertEqual(restored.options, options)
        XCTAssertEqual(restored.singlePhoto, .library(libraryID))
        _ = try await MilestonePostcardDraft.libraryPhoto(libraryID)
        // Continue still reads the options directly; old options-only saves still open as drafts.
        XCTAssertEqual(try decoder.decode(MilestonePostcardOptions.self, from: saved), options)
        let legacy = try decoder.decode(MilestonePostcardDraft.self, from: encoder.encode(options))
        XCTAssertEqual(legacy.options, options)
        XCTAssertNil(legacy.singlePhoto)

        for (dimension, otherKey) in [
            ("baby", otherBabyKey),
            ("kind", MilestonePostcardDraft.settingsKey(for: .init(babyID: id.babyID, kind: .month02), viewer: viewer)),
            ("viewer", ownerKey),
        ] {
            XCTAssertNil(defaults.data(forKey: otherKey), dimension)
        }
        let retainedDrafts = [(ownerKey, ownerPhotoID), (otherBabyKey, diaryID)]
        for (key, photoID) in retainedDrafts {
            let diary = MilestonePostcardDraft(options: options, singlePhoto: .diary(photoID))
            try defaults.set(encoder.encode(diary), forKey: key)
        }

        MilestonePostcardDraft.removeDrafts(for: id.babyID, viewer: viewer)
        // The next write completes on the same serial queue after the pending file deletion.
        try await MilestonePostcardDraft.writeLibraryPhoto(jpeg, id: barrierID)
        XCTAssertNil(defaults.data(forKey: key))
        do {
            _ = try await MilestonePostcardDraft.libraryPhoto(libraryID)
            XCTFail("Removing the draft left its private photo on disk")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileReadNoSuchFile)
        }
        for (key, photoID) in retainedDrafts {
            let retained = try XCTUnwrap(defaults.data(forKey: key))
            XCTAssertEqual(try decoder.decode(MilestonePostcardDraft.self, from: retained).singlePhoto, .diary(photoID))
        }
    }

    // MI-PHOTO: catch postcard months losing the achievement fallback or a stale pin winning.
    func testPostcardMonthSourcesPreferIllustrationThenPinThenAchievement() {
        let validPin = UUID()
        let pin = UUID()
        let diaryAchievement = UUID()
        let invalidPin = UUID()
        let replacementDiary = UUID()
        let libraryData = Data([7, 8, 9])
        let overrides: [MilestoneKind: MilestonePhotoOverride] = [
            .month02: .library(libraryData),
            .month03: .diary(diaryAchievement),
            .month05: .library(Data([1])),
            .month07: .diary(replacementDiary),
        ]
        let sources = MilestonePostcardMonthResolver.sources(
            pins: [1: validPin, 2: pin, 7: invalidPin], illustrated: [5], achievement: overrides
        )
        XCTAssertEqual(sources.diary[1], validPin)
        XCTAssertEqual(sources.diary[2], pin)
        XCTAssertNil(sources.library[2])
        XCTAssertEqual(sources.diary[3], diaryAchievement)
        XCTAssertNil(sources.library[5])
        XCTAssertNil(sources.diary[5])
        let libraryFallback = MilestonePostcardMonthResolver.corrected(
            sources, pins: [1: validPin, 2: pin, 7: invalidPin], illustrated: [5],
            achievement: overrides, selectedIDs: [1: validPin, 2: UUID(), 3: diaryAchievement, 7: invalidPin]
        )
        XCTAssertEqual(libraryFallback.sources.diary[1], validPin)
        XCTAssertNil(libraryFallback.sources.diary[2])
        XCTAssertEqual(libraryFallback.sources.library[2], libraryData)
        XCTAssertFalse(libraryFallback.needsReselection)
        let diaryFallback = MilestonePostcardMonthResolver.corrected(
            sources, pins: [1: validPin, 2: pin, 7: invalidPin], illustrated: [5],
            achievement: overrides, selectedIDs: [1: validPin, 2: pin, 7: UUID()]
        )
        XCTAssertEqual(diaryFallback.sources.diary[7], replacementDiary)
        XCTAssertTrue(diaryFallback.needsReselection)
        let autoFallback = MilestonePostcardMonthResolver.corrected(
            sources, pins: [7: invalidPin], illustrated: [], achievement: [:], selectedIDs: [7: UUID()]
        )
        XCTAssertNil(autoFallback.sources.diary[7])
        XCTAssertFalse(autoFallback.needsReselection)
    }

    // MI-U: catch layout fallback, photo choice regressions, hidden data leaks, and missing annual month labels.
    func testPNGExportDimensionsAndHiddenPersonalDetails() async throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/milestones/fixtures", isDirectory: true)
        let payload = try MilestoneJSON
            .decodePayload(Data(contentsOf: fixture.appendingPathComponent("long-name.json")))
        let empty = try MilestoneJSON.decodePayload(Data(contentsOf: fixture.appendingPathComponent("empty.json")))
        let emptyArtwork = MilestonePostcardArtwork(
            payload: empty, options: .init(), photo: nil, illustration: nil, crop: .init()
        )
        for field in [MilestonePostcardField.feedings, .diapers, .sleep] {
            XCTAssertNil(emptyArtwork.value(for: field), field.rawValue)
            XCTAssertFalse(emptyArtwork.accessibilityText.contains("\(field.label):"), field.rawValue)
        }

        let caption = "Личная подпись"
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image {
            $0.cgContext.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let formats: [(MilestonePostcardFormat, CGSize)] = [
            (.portrait, CGSize(width: 1080, height: 1920)),
            (.square, CGSize(width: 1080, height: 1080)),
        ]

        for (format, size) in formats {
            for template in MilestonePostcardTemplate.allCases {
                let variant = "\(template.rawValue) \(format.rawValue)"
                let visible = MilestonePostcardArtwork(
                    payload: payload, options: .init(format: format, hidden: [], caption: caption, template: template),
                    photo: photo, illustration: nil, crop: .init(), monthPhotos: [1: photo, 2: photo]
                )
                let layout = try XCTUnwrap(visible.layout, variant)
                XCTAssertTrue(visible.accessibilityText.contains(payload.babyName), variant)
                XCTAssertTrue(visible.accessibilityText.contains(caption), variant)
                XCTAssertTrue(layout.layers.compactMap { visible.text(for: $0) }.contains(caption), variant)

                let hidden = MilestonePostcardArtwork(
                    payload: payload,
                    options: .init(
                        format: format, hidden: Set(MilestonePostcardField.allCases), caption: caption,
                        template: template, illustratedMonths: [1]
                    ),
                    photo: photo, illustration: nil, crop: .init(), monthPhotos: [1: photo, 2: photo]
                )
                XCTAssertEqual(hidden.accessibilityText, "Памятная открытка", variant)
                XCTAssertTrue(layout.layers.compactMap { hidden.text(for: $0) }.isEmpty, variant)
                XCTAssertTrue(hidden.statistics.isEmpty, variant)
                try assertAuthoredLayout(visible, hidden: hidden, photo: photo, variant: variant)
                try await assertPNG(hidden, size: size, variant: variant)
            }
        }
        try assertOptionsCompatibility()
    }

    private func assertAuthoredLayout(
        _ visible: MilestonePostcardArtwork, hidden: MilestonePostcardArtwork, photo: UIImage, variant: String
    ) throws {
        // Each manifest has a distinct first name position; shared backgrounds alone cannot identify the layout.
        let namePositions: [MilestonePostcardTemplate: (portrait: CGFloat, square: CGFloat)] = [
            .fairytale: (0.109375, 0.130556), .photo: (0.682813, 0.191667), .minimal: (0.191146, 0.169444),
            .circle: (0.095312, 0.253704), .album: (0.0625, 0.063889),
        ]
        let template = visible.options.template
        let position = try XCTUnwrap(namePositions[template], variant)
        let layout = try XCTUnwrap(visible.layout, variant)
        let nameY = try XCTUnwrap(layout.layers.first { $0.role == "name" }?.rect.dropFirst().first, variant)
        XCTAssertEqual(nameY, visible.options.format == .portrait ? position.portrait : position.square, variant)
        let size = visible.options.format.size
        switch template {
        case .fairytale:
            XCTAssertNil(visible.photoFrame(in: size), variant)
            XCTAssertFalse(visible.statistics.isEmpty, variant)
        case .photo, .minimal:
            XCTAssertNotNil(visible.photoFrame(in: size), variant)
            XCTAssertTrue(hidden.photo(forMonth: nil) === photo, variant)
        case .circle, .album:
            let captionOnly = MilestonePostcardArtwork(
                payload: visible.payload,
                options: .init(
                    format: visible.options.format, hidden: [.age], caption: visible.options.caption, template: template
                ),
                photo: nil, illustration: nil, crop: .init()
            )
            let captionText = layout.layers.compactMap { captionOnly.text(for: $0) }
            XCTAssertTrue(captionText.contains(visible.options.caption), variant)
            let expectedLabels = (1 ... 12).map { "\($0.formatted()) мес." }
            for artwork in [visible, hidden, captionOnly] {
                let labels = layout.layers.compactMap { artwork.timelineLabel(for: $0) }
                XCTAssertEqual(labels.sorted(), expectedLabels.sorted(), variant)
            }
            for month in 1 ... 12 {
                XCTAssertNotNil(visible.photoFrame(in: size, month: month), "\(variant) month \(month)")
            }
            XCTAssertTrue(visible.photo(forMonth: 1) === photo, variant)
            XCTAssertNil(hidden.photo(forMonth: 1), variant)
            XCTAssertTrue(hidden.photo(forMonth: 2) === photo, variant)
        }
    }

    private func assertPNG(_ artwork: MilestonePostcardArtwork, size: CGSize, variant: String) async throws {
        let exported = await artwork.png(colorScheme: .light)
        let png = try XCTUnwrap(exported, variant)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil), variant)
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier, variant)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), variant)
        XCTAssertEqual(CGSize(width: image.width, height: image.height), size, variant)
    }

    private func assertOptionsCompatibility() throws {
        let caption = String(repeating: "👨‍👩‍👧", count: 81)
        let bounded = String(caption.prefix(80))
        let legacy = try JSONDecoder().decode(
            MilestonePostcardOptions.self, from: Data(#"{"caption":"\#(caption)"}"#.utf8)
        )
        XCTAssertTrue(legacy.illustratedMonths.isEmpty)
        XCTAssertEqual(legacy.caption, bounded)
        var edited = MilestonePostcardOptions(caption: caption, illustratedMonths: [1])
        XCTAssertEqual(edited.caption, bounded)
        edited.caption = " " + caption
        XCTAssertEqual(edited.caption, String((" " + caption).prefix(80)))
        let saved = try JSONEncoder().encode(edited)
        XCTAssertEqual(try JSONDecoder().decode(MilestonePostcardOptions.self, from: saved), edited)
    }
}
