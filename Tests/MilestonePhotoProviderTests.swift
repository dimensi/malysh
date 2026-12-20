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
