import Foundation
@testable import Malysh
import UIKit
import XCTest

@MainActor
final class MilestonePhotoProviderTests: XCTestCase {
    private struct Fixture {
        let store: AppStore
        let baby: Baby
        let other: Baby
        let payload: MilestonePayload
    }

    // MI-PHOTO: catch fixed-duration weeks, inclusive ends and overrides leaking across slices.
    func testSelectionUsesCivilBoundariesAndOnlyOverridesWithinTheMonth() async throws {
        let fixture = try await makeFixture()
        let (store, payload) = (fixture.store, fixture.payload)
        let periods = payload.window.monthPeriods
        let first = try save(1, child: fixture.baby, at: periods[0].start, in: store)
        let tie = try save(2, child: fixture.baby, at: first.capturedAt, in: store)
        let afterWeek = try save(3, child: fixture.baby, at: MilestoneFixture.date("2024-03-13T04:30:00Z"),
                                 in: store, favorite: true)
        let secondMonth = try save(4, child: fixture.baby, at: periods[1].start, in: store)
        let lastMonth = try save(7, child: fixture.baby, at: payload.window.period.start, in: store)
        _ = try save(5, child: fixture.baby, at: periods[11].endExclusive, in: store, favorite: true)
        _ = try save(6, child: fixture.other, at: first.capturedAt, in: store, favorite: true)

        let provider = MilestonePhotoProvider(store: store, payload: payload)
        let candidates = try await provider.photos(in: periods[0])
        XCTAssertEqual(candidates.map(\.id), [first.id, tie.id, afterWeek.id])
        let automatic = try await provider.selection(overrides: [1: secondMonth.id, 2: UUID()])
        XCTAssertEqual(automatic.first?.id, first.id)
        XCTAssertEqual(automatic.last?.id, lastMonth.id)
        XCTAssertEqual(automatic.newborn?.id, first.id)
        XCTAssertEqual(automatic.months.mapValues(\.id), [1: afterWeek.id, 2: secondMonth.id, 12: lastMonth.id])
        let overridden = try await provider.selection(overrides: [1: tie.id])
        XCTAssertEqual(overridden.months[1]?.id, tie.id)

        let year = MilestonePeriod(startDay: periods[0].startDay, endDayExclusive: periods[11].endDayExclusive,
                                   start: periods[0].start, endExclusive: periods[11].endExclusive)
        let all = try await provider.photos(in: year)
        XCTAssertEqual(all.map(\.id), [first.id, tie.id, afterWeek.id, secondMonth.id, lastMonth.id])
        let milestonePeriod = try await provider.photos(in: payload.window.period)
        XCTAssertEqual(milestonePeriod.map(\.id), [lastMonth.id])
        let subperiod = MilestonePeriod(startDay: periods[0].startDay, endDayExclusive: periods[1].endDayExclusive,
                                        start: afterWeek.capturedAt, endExclusive: secondMonth.capturedAt + 1)
        let subset = try await provider.photos(in: subperiod)
        XCTAssertEqual(subset.map(\.id), [afterWeek.id, secondMonth.id])

        let monthWindow = try XCTUnwrap(MilestoneCalendar.windows(for: fixture.baby).first { $0.id.kind == .month02 })
        let monthPayload = Self.payload(for: monthWindow, baby: fixture.baby)
        let monthProvider = MilestonePhotoProvider(store: store, payload: monthPayload)
        let monthPhotos = try await monthProvider.photos(in: monthWindow.period)
        XCTAssertEqual(monthPhotos.map(\.id), [secondMonth.id])
        let monthSelection = try await monthProvider.selection()
        XCTAssertEqual(monthSelection.months.mapValues(\.id), [2: secondMonth.id])
        let outside = try await monthProvider.photos(in: year)
        XCTAssertTrue(outside.isEmpty)
    }

    // MI-PHOTO: a caller cannot fetch another child's bytes by relabelling a known UUID.
    func testImageIsBoundedAndCannotEscapeChildOrCancelledRequest() async throws {
        let fixture = try await makeFixture()
        let store = fixture.store
        let week = try XCTUnwrap(MilestoneCalendar.windows(for: fixture.baby).first)
        let payload = Self.payload(for: week, baby: fixture.baby)
        let date = week.period.start
        let data = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60)).image {
            UIColor.systemOrange.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        }.jpegData(compressionQuality: 0.8))
        let photo = try save(1, child: fixture.baby, at: date, in: store, data: data)
        var foreign = try save(2, child: fixture.other, at: date, in: store, data: data)
        foreign.babyID = fixture.baby.id
        let outside = try save(3, child: fixture.baby, at: week.period.endExclusive, in: store, data: data)

        let provider = MilestonePhotoProvider(store: store, payload: payload)
        let photos = try await provider.photos(in: week.period)
        XCTAssertEqual(photos.map(\.id), [photo.id])
        let selection = try await provider.selection()
        XCTAssertTrue(selection.months.isEmpty)
        let decoded = try await provider.image(for: photo, maxPixelSize: 32)
        let image = try XCTUnwrap(decoded)
        XCTAssertLessThanOrEqual(max(image.width, image.height), 32)
        let forged = try await provider.image(for: foreign, maxPixelSize: 32)
        XCTAssertNil(forged)
        let outOfWindow = try await provider.image(for: outside, maxPixelSize: 32)
        XCTAssertNil(outOfWindow)

        let cancelled = Task { try await provider.image(for: photo, maxPixelSize: 32) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("A cancelled request returned an image")
        } catch is CancellationError {}

        try store.selectAndReload(fixture.other.id)
        do {
            _ = try await provider.image(for: photo, maxPixelSize: 32)
            XCTFail("An old provider read an image after selection changed")
        } catch is CancellationError {}
    }

    /// MI-U / DR: catch lost local achievement photos, cross-viewer visibility and writes racing cleanup.
    func testAchievementOverridesStayLocalPerViewerAndPurgeSafely() async throws {
        let storage = try beginTemporaryOverrideStorage()
        defer { endTemporaryOverrideStorage(storage) }
        let viewer = MilestoneViewerID(rawValue: "test:\(UUID().uuidString)")
        let otherViewer = MilestoneViewerID(rawValue: "test:\(UUID().uuidString)")
        let babyID = UUID()
        let otherBabyID = UUID()
        let id = MilestoneID(babyID: babyID, kind: .month03)
        let otherKind = MilestoneID(babyID: babyID, kind: .week01)
        let otherBaby = MilestoneID(babyID: otherBabyID, kind: .month03)
        defer {
            MilestonePhotoOverrideStore.removeOverrides(for: babyID)
            MilestonePhotoOverrideStore.removeOverrides(for: otherBabyID)
        }
        let diaryID = UUID()
        let preparedLibrary = try await MilestonePhotoOverrideStore.prepareLibraryPhoto(
            solidImageData(RGB(r: 40, g: 220, b: 40))
        )
        let libraryData = preparedLibrary.encoded
        let generation = MilestonePhotoOverrideStore.removalGeneration(for: id, viewer: viewer)
        let saved = try await MilestonePhotoOverrideStore.set(
            .diary(diaryID), for: id, viewer: viewer, ifCurrent: generation
        )
        XCTAssertTrue(saved)
        let libraryGeneration = MilestonePhotoOverrideStore.removalGeneration(for: otherKind, viewer: viewer)
        let savedLibrary = try await MilestonePhotoOverrideStore.set(
            .library(libraryData), for: otherKind, viewer: viewer, ifCurrent: libraryGeneration
        )
        XCTAssertTrue(savedLibrary)

        let missingViewer = await MilestonePhotoOverrideStore.override(for: id, viewer: otherViewer)
        let missingBaby = await MilestonePhotoOverrideStore.override(for: otherBaby, viewer: viewer)
        XCTAssertNil(missingViewer)
        XCTAssertNil(missingBaby)
        let reopened = await MilestonePhotoOverrideStore.override(for: id, viewer: viewer)
        XCTAssertEqual(reopened, .diary(diaryID))
        let storedLibrary = await MilestonePhotoOverrideStore.override(for: otherKind, viewer: viewer)
        guard case let .library(libraryBytes)? = storedLibrary else {
            XCTFail("Expected a stored library override")
            return
        }
        let decoded = try await MilestonePhotoOverrideStore.decodeLibraryPhoto(libraryBytes, maxPixelSize: 32)
        XCTAssertLessThanOrEqual(max(decoded.width, decoded.height), 32)
        let noViewer = try await MilestonePhotoOverrideStore.set(
            .diary(diaryID), for: id, viewer: nil,
            ifCurrent: MilestonePhotoOverrideStore.removalGeneration(for: id, viewer: nil)
        )
        XCTAssertFalse(noViewer)

        let ownerID = UUID()
        let ownerGeneration = MilestonePhotoOverrideStore.removalGeneration(for: otherBaby, viewer: otherViewer)
        let savedOwner = try await MilestonePhotoOverrideStore.set(
            .diary(ownerID), for: otherBaby, viewer: otherViewer, ifCurrent: ownerGeneration
        )
        XCTAssertTrue(savedOwner)
        let delayedID = MilestoneID(babyID: babyID, kind: .month05)
        let delayedGeneration = MilestonePhotoOverrideStore.removalGeneration(for: delayedID, viewer: viewer)
        MilestonePhotoOverrideStore.removeOverrides(for: babyID, viewer: viewer)
        let stale = try await MilestonePhotoOverrideStore.set(
            .library(libraryData), for: delayedID, viewer: viewer, ifCurrent: delayedGeneration
        )
        XCTAssertFalse(stale)
        let raceID = MilestoneID(babyID: babyID, kind: .month06)
        let raceGeneration = MilestonePhotoOverrideStore.removalGeneration(for: raceID, viewer: otherViewer)
        let raceWrite = Task { @MainActor in
            try await MilestonePhotoOverrideStore.set(
                .library(libraryData), for: raceID, viewer: otherViewer, ifCurrent: raceGeneration
            )
        }
        await Task.yield()
        MilestonePhotoOverrideStore.removeOverrides(for: babyID, viewer: otherViewer)
        _ = try await raceWrite.value
        await MilestonePhotoOverrideStore.waitForPendingOperations()
        let raceResult = await MilestonePhotoOverrideStore.override(for: raceID, viewer: otherViewer)
        XCTAssertNil(raceResult)
        let purgedViewer = await MilestonePhotoOverrideStore.override(for: id, viewer: viewer)
        let purgedLibrary = await MilestonePhotoOverrideStore.override(for: otherKind, viewer: viewer)
        let staleResult = await MilestonePhotoOverrideStore.override(for: delayedID, viewer: viewer)
        let retainedOwner = await MilestonePhotoOverrideStore.override(for: otherBaby, viewer: otherViewer)
        XCTAssertNil(purgedViewer)
        XCTAssertNil(purgedLibrary)
        XCTAssertNil(staleResult)
        XCTAssertEqual(retainedOwner, .diary(ownerID))

        let retainedOtherViewerID = UUID()
        let otherViewerGeneration = MilestonePhotoOverrideStore.removalGeneration(for: id, viewer: otherViewer)
        let savedOtherViewer = try await MilestonePhotoOverrideStore.set(
            .diary(retainedOtherViewerID), for: id, viewer: otherViewer, ifCurrent: otherViewerGeneration
        )
        XCTAssertTrue(savedOtherViewer)
        MilestonePhotoOverrideStore.removeOverrides(for: babyID)
        await MilestonePhotoOverrideStore.waitForPendingOperations()
        let purgedOtherViewer = await MilestonePhotoOverrideStore.override(for: id, viewer: otherViewer)
        let retainedOtherBaby = await MilestonePhotoOverrideStore.override(for: otherBaby, viewer: otherViewer)
        XCTAssertNil(purgedOtherViewer)
        XCTAssertEqual(retainedOtherBaby, .diary(ownerID))

        MilestonePhotoOverrideStore.removeAllOverrides()
        await MilestonePhotoOverrideStore.waitForPendingOperations()
        let purgedAll = await MilestonePhotoOverrideStore.override(for: otherBaby, viewer: otherViewer)
        XCTAssertNil(purgedAll)
    }

    // MI-PHOTO: catch wrong achievement slot mapping, library overrides lost in the film, or stale sources winning.
    func testAchievementOverridesMapToPersonalAndFilmSlotsWithFallback() async throws {
        let storage = try beginTemporaryOverrideStorage()
        defer { endTemporaryOverrideStorage(storage) }
        let fixture = try await makeFixture()
        let store = fixture.store
        let viewer = try XCTUnwrap(store.milestoneViewer)
        let payload = fixture.payload
        let periods = payload.window.monthPeriods
        defer {
            MilestonePhotoOverrideStore.removeOverrides(for: fixture.baby.id)
            MilestonePhotoOverrideStore.removeOverrides(for: fixture.other.id)
        }
        let autoWeekColor = RGB(r: 240, g: 40, b: 40)
        let customWeekColor = RGB(r: 40, g: 220, b: 40)
        let autoMonth01Color = RGB(r: 40, g: 40, b: 240)
        let autoMonth02Color = RGB(r: 240, g: 220, b: 40)
        let customMonth02Color = RGB(r: 40, g: 220, b: 220)
        let autoMonth03Color = RGB(r: 240, g: 40, b: 220)
        let libraryMonth03Color = RGB(r: 240, g: 140, b: 40)
        let autoMonth05Color = RGB(r: 140, g: 40, b: 240)
        let autoMonth06Color = RGB(r: 160, g: 100, b: 80)
        let autoMonth07Color = RGB(r: 200, g: 200, b: 200)
        let autoMonth08Color = RGB(r: 120, g: 220, b: 200)
        let autoMonth09Color = RGB(r: 180, g: 100, b: 140)
        let autoMonth10Color = RGB(r: 90, g: 150, b: 90)
        let autoMonth12Color = RGB(r: 80, g: 200, b: 120)
        let customMonth12Color = RGB(r: 200, g: 120, b: 40)
        let autoLastColor = RGB(r: 100, g: 120, b: 200)

        _ = try save(101, child: fixture.baby, at: time(periods[0], 0.1), in: store,
                     data: solidImageData(autoWeekColor))
        let customWeek = try save(102, child: fixture.baby, at: time(periods[0], 0.2), in: store,
                                  data: solidImageData(customWeekColor))
        let autoMonth01 = try save(103, child: fixture.baby, at: time(periods[0], 0.8), in: store,
                                   data: solidImageData(autoMonth01Color), favorite: true)
        let autoMonth02 = try save(104, child: fixture.baby, at: time(periods[1], 0.1), in: store,
                                   data: solidImageData(autoMonth02Color), favorite: true)
        let customMonth02 = try save(105, child: fixture.baby, at: time(periods[1], 0.2), in: store,
                                     data: solidImageData(customMonth02Color))
        _ = try save(106, child: fixture.baby, at: time(periods[2], 0.1), in: store,
                     data: solidImageData(autoMonth03Color), favorite: true)
        let autoMonth05 = try save(107, child: fixture.baby, at: time(periods[4], 0.1), in: store,
                                   data: solidImageData(autoMonth05Color), favorite: true)
        let autoMonth06 = try save(108, child: fixture.baby, at: time(periods[5], 0.1), in: store,
                                   data: solidImageData(autoMonth06Color), favorite: true)
        let foreignMonth06 = try save(109, child: fixture.other, at: time(periods[5], 0.2), in: store,
                                      data: solidImageData(RGB(r: 20, g: 20, b: 20)))
        let autoMonth07 = try save(110, child: fixture.baby, at: time(periods[6], 0.1), in: store,
                                   data: solidImageData(autoMonth07Color), favorite: true)
        _ = try save(111, child: fixture.baby, at: time(periods[7], 0.1), in: store,
                     data: solidImageData(autoMonth08Color), favorite: true)
        let brokenMonth08 = try save(112, child: fixture.baby, at: time(periods[7], 0.2), in: store)
        let autoMonth09 = try save(113, child: fixture.baby, at: time(periods[8], 0.1), in: store,
                                   data: solidImageData(autoMonth09Color), favorite: true)
        let brokenPinMonth09 = try save(114, child: fixture.baby, at: time(periods[8], 0.2), in: store)
        _ = try save(115, child: fixture.baby, at: time(periods[9], 0.1), in: store,
                     data: solidImageData(autoMonth10Color), favorite: true)
        let autoMonth12 = try save(116, child: fixture.baby, at: time(periods[11], 0.05), in: store,
                                   data: solidImageData(autoMonth12Color), favorite: true)
        let customMonth12 = try save(117, child: fixture.baby, at: time(periods[11], 0.2), in: store,
                                     data: solidImageData(customMonth12Color))
        _ = try save(118, child: fixture.baby, at: time(periods[11], 0.8), in: store,
                     data: solidImageData(autoLastColor))
        let preparedLibrary = try await MilestonePhotoOverrideStore.prepareLibraryPhoto(
            solidImageData(libraryMonth03Color)
        )
        let libraryData = preparedLibrary.encoded
        let overrides: [(MilestoneKind, MilestonePhotoOverride?)] = [
            (.week01, .diary(customWeek.id)),
            (.month02, .diary(customMonth02.id)),
            (.month03, .library(libraryData)),
            (.month05, .diary(autoMonth12.id)),
            (.month06, .diary(foreignMonth06.id)),
            (.month07, .library(Data([1, 2, 3]))),
            (.month08, .diary(brokenMonth08.id)),
            (.month12, .diary(customMonth12.id)),
        ]
        for (kind, override) in overrides {
            let committed = try await setOverride(override, kind: kind, babyID: fixture.baby.id, viewer: viewer)
            XCTAssertTrue(committed, kind.rawValue)
        }

        let filmProvider = MilestonePhotoProvider(store: store, payload: payload)
        let film = try await MilestoneAchievementPhotoLoader.celebrationPhotos(
            provider: filmProvider, payload: payload, viewer: viewer
        )
        assertColor(film.newborn, customWeekColor, "newborn override")
        assertColor(film.first, customWeekColor, "finale first uses week override")
        assertColor(film.months[1], autoMonth01Color, "month 1 automatic")
        assertColor(film.months[2], customMonth02Color, "month 2 diary override")
        assertColor(film.months[3], libraryMonth03Color, "month 3 library override")
        XCTAssertNil(film.months[4])
        assertColor(film.months[5], autoMonth05Color, "foreign-month override falls back")
        assertColor(film.months[6], autoMonth06Color, "foreign-child override falls back")
        assertColor(film.months[7], autoMonth07Color, "corrupt library override falls back")
        assertColor(film.months[8], autoMonth08Color, "unreadable diary override falls back to automatic")
        assertColor(film.months[12], customMonth12Color, "month 12 override")
        assertColor(film.last, customMonth12Color, "finale last uses month 12 override")

        let postcard = try await MilestonePostcardMonthPhotoLoader.load(
            provider: MilestonePhotoProvider(store: store, payload: payload),
            request: MilestonePostcardMonthPhotoRequest(
                payload: payload, viewer: viewer,
                pins: [2: autoMonth02.id, 9: brokenPinMonth09.id],
                illustrated: [10], maxPixelSize: 300,
                canReuse: false, reusableImages: [:], reusableIDs: [:]
            )
        )
        assertColor(postcard.images[1], autoMonth01Color, "postcard month 1 automatic")
        assertColor(postcard.images[2], autoMonth02Color, "postcard pin wins over achievement")
        assertColor(postcard.images[3], libraryMonth03Color, "postcard library achievement")
        assertColor(postcard.images[5], autoMonth05Color, "postcard foreign-month fallback")
        assertColor(postcard.images[6], autoMonth06Color, "postcard foreign-child fallback")
        assertColor(postcard.images[7], autoMonth07Color, "postcard corrupt library fallback")
        assertColor(postcard.images[8], autoMonth08Color, "postcard unreadable diary fallback")
        assertColor(postcard.images[9], autoMonth09Color, "postcard unreadable pin falls back")
        XCTAssertNil(postcard.images[10])
        assertColor(postcard.images[12], customMonth12Color, "postcard month 12 override")
        XCTAssertEqual(postcard.diaryIDs[2], autoMonth02.id)
        XCTAssertEqual(postcard.diaryIDs[9], autoMonth09.id)
        XCTAssertNil(postcard.diaryIDs[3])

        let weekWindow = try XCTUnwrap(MilestoneCalendar.windows(for: fixture.baby).first { $0.id.kind == .week01 })
        let weekPayload = Self.payload(for: weekWindow, baby: fixture.baby)
        let weekProvider = MilestonePhotoProvider(store: store, payload: weekPayload)
        let weekPhoto = try await MilestoneAchievementPhotoLoader.personalPhoto(
            provider: weekProvider, payload: weekPayload, viewer: viewer, maxPixelSize: 300
        )
        XCTAssertEqual(weekPhoto?.source, .diary(customWeek.id))
        XCTAssertEqual(weekPhoto?.date, customWeek.capturedAt)
        assertColor(weekPhoto?.image, customWeekColor, "week keepsake override")

        let month03Window = try XCTUnwrap(MilestoneCalendar.windows(for: fixture.baby).first { $0.id.kind == .month03 })
        let month03Payload = Self.payload(for: month03Window, baby: fixture.baby)
        let month03Provider = MilestonePhotoProvider(store: store, payload: month03Payload)
        let month03Photo = try await MilestoneAchievementPhotoLoader.personalPhoto(
            provider: month03Provider, payload: month03Payload, viewer: viewer, maxPixelSize: 300
        )
        XCTAssertEqual(month03Photo?.source, .library)
        XCTAssertNil(month03Photo?.date)
        assertColor(month03Photo?.image, libraryMonth03Color, "month 3 library keepsake")

        let month01Window = try XCTUnwrap(MilestoneCalendar.windows(for: fixture.baby).first { $0.id.kind == .month01 })
        let month01Payload = Self.payload(for: month01Window, baby: fixture.baby)
        let month01Provider = MilestonePhotoProvider(store: store, payload: month01Payload)
        let month01Photo = try await MilestoneAchievementPhotoLoader.personalPhoto(
            provider: month01Provider, payload: month01Payload, viewer: viewer, maxPixelSize: 300
        )
        XCTAssertEqual(month01Photo?.source, .automatic)
        assertColor(month01Photo?.image, autoMonth01Color, "month 1 automatic keepsake")

        let month05Window = try XCTUnwrap(MilestoneCalendar.windows(for: fixture.baby).first { $0.id.kind == .month05 })
        let month05Payload = Self.payload(for: month05Window, baby: fixture.baby)
        let month05Provider = MilestonePhotoProvider(store: store, payload: month05Payload)
        let month05Photo = try await MilestoneAchievementPhotoLoader.personalPhoto(
            provider: month05Provider, payload: month05Payload, viewer: viewer, maxPixelSize: 300
        )
        XCTAssertEqual(month05Photo?.source, .automatic)
        assertColor(month05Photo?.image, autoMonth05Color, "invalid override falls back to automatic keepsake")
    }

    private struct RGB: Equatable {
        let r: Int
        let g: Int
        let b: Int
    }

    private func time(_ period: MilestonePeriod, _ fraction: Double) -> Date {
        period.start.addingTimeInterval(period.endExclusive.timeIntervalSince(period.start) * fraction)
    }

    private func solidImageData(_ color: RGB) throws -> Data {
        let size = CGSize(width: 80, height: 60)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor(
                red: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255, blue: CGFloat(color.b) / 255, alpha: 1
            ).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        return try XCTUnwrap(image.pngData())
    }

    private func assertColor(
        _ image: CGImage?, _ expected: RGB, _ message: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        guard let image else {
            XCTFail("Missing image: \(message)", file: file, line: line)
            return
        }
        let actual = pixelColor(image)
        let tolerance = 12
        XCTAssertLessThanOrEqual(abs(actual.r - expected.r), tolerance,
                                 "\(message): \(actual) != \(expected)", file: file, line: line)
        XCTAssertLessThanOrEqual(abs(actual.g - expected.g), tolerance,
                                 "\(message): \(actual) != \(expected)", file: file, line: line)
        XCTAssertLessThanOrEqual(abs(actual.b - expected.b), tolerance,
                                 "\(message): \(actual) != \(expected)", file: file, line: line)
    }

    private func pixelColor(_ image: CGImage) -> RGB {
        var bytes = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return RGB(r: 0, g: 0, b: 0)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return RGB(r: Int(bytes[0]), g: Int(bytes[1]), b: Int(bytes[2]))
    }

    private func beginTemporaryOverrideStorage() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MilestonePhotoOverrides-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        MilestonePhotoOverrideStore.setStorageRootForTesting(root)
        return root
    }

    private func endTemporaryOverrideStorage(_ root: URL) {
        MilestonePhotoOverrideStore.setStorageRootForTesting(nil)
        try? FileManager.default.removeItem(at: root)
    }

    private func setOverride(
        _ override: MilestonePhotoOverride?, kind: MilestoneKind, babyID: UUID, viewer: MilestoneViewerID
    ) async throws -> Bool {
        let id = MilestoneID(babyID: babyID, kind: kind)
        let generation = MilestonePhotoOverrideStore.removalGeneration(for: id, viewer: viewer)
        return try await MilestonePhotoOverrideStore.set(
            override, for: id, viewer: viewer, ifCurrent: generation
        )
    }

    private func makeFixture() async throws -> Fixture {
        let baby = MilestoneFixture.baby(born: "2024-03-06T17:00:00Z")
        let other = MilestoneFixture.baby(born: "2024-03-06T17:00:00Z", key: 2)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: false)
        try await persistence.load()
        try persistence.saveBaby(baby)
        try persistence.saveBaby(other)
        let store = AppStore(persistence: persistence, milestonesEnabled: true)
        await store.load(checkCloudAccount: false)
        try store.selectAndReload(baby.id)
        let window = try XCTUnwrap(MilestoneCalendar.windows(for: baby).last)
        return Fixture(store: store, baby: baby, other: other, payload: Self.payload(for: window, baby: baby))
    }

    private static func payload(for window: MilestoneWindow, baby: Baby) -> MilestonePayload {
        MilestoneAggregation.makePayload(
            window: window, babyName: baby.name, events: [], measurements: [],
            asOf: window.period.endExclusive, status: .complete
        )
    }

    private func save(_ id: Int, child: Baby, at date: Date, in store: AppStore,
                      data: Data = Data([0]), favorite: Bool = false) throws -> BabyPhoto
    {
        let photo = BabyPhoto(id: MilestoneFixture.uuid(id), babyID: child.id, capturedAt: date, addedBy: "local",
                              pixelWidth: 80, pixelHeight: 60, isFavorite: favorite)
        try store.persistence.savePhoto(photo, imageData: data, thumbnailData: data)
        return photo
    }
}
