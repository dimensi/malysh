import Foundation
@testable import Malysh
import UIKit
import XCTest

final class HoldingGuideTests: XCTestCase {
    private func loadedCatalog() throws -> HoldingGuideCatalog {
        if case let .loaded(catalog) = HoldingGuideCatalogLoader.bundled {
            return catalog
        }
        XCTFail("Bundled holding guide is unavailable")
        throw HoldingGuideCatalogError.missingResource
    }

    private func bundledData() throws -> Data {
        let url = try XCTUnwrap(
            Bundle.main.url(forResource: "poses", withExtension: "json")
                ?? Bundle.main.url(forResource: "poses", withExtension: "json", subdirectory: "HoldingGuide")
        )
        return try Data(contentsOf: url)
    }

    func testBundledCatalogDecodesSchemaTwoReferencesAndIllustrations() throws {
        let catalog = try loadedCatalog()
        XCTAssertEqual(catalog.schemaVersion, 2)
        XCTAssertEqual(catalog.contentVersion, "1.1.1")
        XCTAssertEqual(catalog.review.publicationStatus, .sourcesChecked)
        XCTAssertEqual(
            catalog.poses.map(\.id),
            ["cradle", "shoulder", "forearm", "outward", "hip", "chest-to-chest-bent-legs"]
        )
        XCTAssertFalse(catalog.poses.contains { $0.debugOnly })

        let sixth = try XCTUnwrap(catalog.poses.last)
        XCTAssertEqual(sixth.title, "Животом к груди с согнутыми ногами")
        XCTAssertEqual(sixth.age.displayFromMonths, 0)
        XCTAssertEqual(sixth.age.label, "С рождения")
        XCTAssertTrue(sixth.age.skillIds.isEmpty)
        XCTAssertEqual(sixth.illustration.assetName, "HoldingGuide-chest-to-chest-bent-legs")
        XCTAssertEqual(sixth.illustration.file, "images/chest-to-chest-bent-legs.png")
        XCTAssertTrue(sixth.sourceNotes.contains { $0.sourceId == "uw-activities-at-home" })
        XCTAssertNotNil(catalog.source(id: "uw-activities-at-home"))
        for source in catalog.sources {
            XCTAssertFalse(source.checkedOnLabel.isEmpty)
            XCTAssertNotEqual(source.checkedOnLabel, source.checkedOn)
        }

        for pose in catalog.poses {
            XCTAssertNotNil(
                UIImage(named: pose.illustration.assetName),
                "Missing illustration \(pose.illustration.assetName)"
            )
            for note in pose.sourceNotes {
                XCTAssertNotNil(catalog.source(id: note.sourceId), "Missing source \(note.sourceId)")
            }
            for skillID in pose.age.skillIds {
                XCTAssertNotNil(catalog.skill(id: skillID), "Missing skill \(skillID)")
            }
        }
    }

    func testLoaderRejectsUnknownSchemaAndMissingImages() throws {
        let data = try bundledData()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["schemaVersion"] = 3
        let unsupported = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(
            HoldingGuideCatalogLoader.decode(unsupported, imagesExist: { _ in true }),
            .unavailable(.unsupportedSchemaVersion(3))
        )
        XCTAssertEqual(
            HoldingGuideCatalogLoader.decode(data, imagesExist: { $0 != "HoldingGuide-hip" }),
            .unavailable(.missingImages(["HoldingGuide-hip"]))
        )

        var withoutSleep = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var safety = try XCTUnwrap(withoutSleep["generalSafety"] as? [[String: Any]])
        safety.removeAll { ($0["id"] as? String) == "sleep" }
        withoutSleep["generalSafety"] = safety
        let invalidSafety = try JSONSerialization.data(withJSONObject: withoutSleep)
        XCTAssertEqual(
            HoldingGuideCatalogLoader.decode(invalidSafety, imagesExist: { _ in true }),
            .unavailable(.invalidReferences)
        )
    }

    func testAgeGroupingUsesMonthBoundaryAndFallsBackWithoutUsableBirthday() throws {
        let catalog = try loadedCatalog()
        let poses = HoldingGuidePresentation.availablePoses(in: catalog, isDebugBuild: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Moscow"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 12)))

        let atBirth = HoldingGuideGrouping.sections(
            poses: poses,
            baby: baby(bornMonthsBefore: 0, now: now, calendar: calendar),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(atBirth.map(\.kind), [.fromBirth, .upcoming])
        XCTAssertEqual(
            atBirth.first?.poses.map(\.id),
            ["cradle", "shoulder", "forearm", "chest-to-chest-bent-legs"]
        )

        let atFourMonths = HoldingGuideGrouping.sections(
            poses: poses,
            baby: baby(bornMonthsBefore: 4, now: now, calendar: calendar),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(atFourMonths.map(\.kind), [.fromBirth, .byAge, .upcoming])
        XCTAssertEqual(atFourMonths.first { $0.kind == .byAge }?.poses.map(\.id), ["outward"])
        XCTAssertEqual(atFourMonths.first { $0.kind == .upcoming }?.poses.map(\.id), ["hip"])

        let beforeBoundary = HoldingGuideGrouping.sections(
            poses: poses,
            baby: baby(bornMonthsBefore: 4, daysBefore: 1, now: now, calendar: calendar),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(beforeBoundary.map(\.kind), [.fromBirth, .upcoming])
        XCTAssertNil(beforeBoundary.first { $0.kind == .byAge })
        XCTAssertEqual(beforeBoundary.first { $0.kind == .upcoming }?.poses.map(\.id), ["outward", "hip"])

        let atNineMonths = HoldingGuideGrouping.sections(
            poses: poses,
            baby: baby(bornMonthsBefore: 9, now: now, calendar: calendar),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(atNineMonths.map(\.kind), [.fromBirth, .byAge])
        XCTAssertEqual(atNineMonths.first { $0.kind == .byAge }?.poses.map(\.id), ["outward", "hip"])

        let unknown = HoldingGuideGrouping.sections(
            poses: poses,
            baby: Baby(name: "Малыш"),
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(unknown.map(\.kind), [.fromBirth, .bySkills])
        XCTAssertEqual(unknown.first { $0.kind == .bySkills }?.poses.map(\.id), ["outward", "hip"])
        XCTAssertEqual(
            unknown.first { $0.kind == .fromBirth }?.poses.last?.id,
            "chest-to-chest-bent-legs"
        )

        var future = Baby(name: "Малыш", birthDate: now.addingTimeInterval(86400), birthDateConfirmed: true)
        future.birthDay = CivilDay(date: future.birthDate, timeZone: calendar.timeZone)
        XCTAssertNil(HoldingGuideGrouping.ageInMonths(baby: future, now: now, calendar: calendar))
        XCTAssertEqual(
            HoldingGuideGrouping.sections(poses: poses, baby: future, now: now, calendar: calendar).map(\.kind),
            [.fromBirth, .bySkills]
        )

        var futureTime = baby(bornMonthsBefore: 0, now: now, calendar: calendar)
        futureTime.birthTime = CivilTime(date: now.addingTimeInterval(3600), calendar: calendar)
        futureTime.birthTimeZoneIdentifier = calendar.timeZone.identifier
        XCTAssertNil(HoldingGuideGrouping.ageInMonths(baby: futureTime, now: now, calendar: calendar))
        XCTAssertEqual(
            HoldingGuideGrouping.sections(poses: poses, baby: futureTime, now: now, calendar: calendar).map(\.kind),
            [.fromBirth, .bySkills]
        )

        var legacy = baby(bornMonthsBefore: 4, now: now, calendar: calendar)
        legacy.birthDay = nil
        XCTAssertEqual(HoldingGuideGrouping.ageInMonths(baby: legacy, now: now, calendar: calendar), 4)
    }

    func testSourcesCheckedCatalogIsPublishedAndDebugOnlyEntriesStayDebugOnly() throws {
        let allIDs = ["cradle", "shoulder", "forearm", "outward", "hip", "chest-to-chest-bent-legs"]
        let catalog = try loadedCatalog()
        XCTAssertEqual(HoldingGuidePresentation.availablePoses(in: catalog, isDebugBuild: false).map(\.id), allIDs)
        XCTAssertTrue(HoldingGuidePresentation.isEntryVisible(.loaded(catalog), isDebugBuild: false))

        let data = try bundledData()
        var reviewRequiredObject = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var reviewRequired = try XCTUnwrap(reviewRequiredObject["review"] as? [String: Any])
        reviewRequired["publicationStatus"] = "expert-review-required"
        reviewRequiredObject["review"] = reviewRequired
        let reviewRequiredData = try JSONSerialization.data(withJSONObject: reviewRequiredObject)
        guard case let .loaded(reviewRequiredCatalog) = HoldingGuideCatalogLoader.decode(
            reviewRequiredData,
            imagesExist: { _ in true }
        ) else {
            return XCTFail("Expert-review-required catalog should decode")
        }
        XCTAssertEqual(
            HoldingGuidePresentation.availablePoses(in: reviewRequiredCatalog, isDebugBuild: false),
            []
        )
        XCTAssertFalse(HoldingGuidePresentation.isEntryVisible(.loaded(reviewRequiredCatalog), isDebugBuild: false))
        XCTAssertEqual(
            HoldingGuidePresentation.availablePoses(in: reviewRequiredCatalog, isDebugBuild: true).count,
            allIDs.count
        )

        var debugOnlyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var poses = try XCTUnwrap(debugOnlyObject["poses"] as? [[String: Any]])
        var debugOnlySixth = try XCTUnwrap(poses.last)
        debugOnlySixth["debugOnly"] = true
        poses[poses.count - 1] = debugOnlySixth
        debugOnlyObject["poses"] = poses
        let debugOnlyData = try JSONSerialization.data(withJSONObject: debugOnlyObject)
        guard case let .loaded(debugOnlyCatalog) = HoldingGuideCatalogLoader.decode(
            debugOnlyData,
            imagesExist: { _ in true }
        ) else {
            return XCTFail("Debug-only catalog should decode")
        }
        XCTAssertEqual(
            HoldingGuidePresentation.availablePoses(in: debugOnlyCatalog, isDebugBuild: false).map(\.id),
            Array(allIDs.dropLast())
        )
        XCTAssertNil(
            HoldingGuidePresentation.pose(
                id: "chest-to-chest-bent-legs",
                in: debugOnlyCatalog,
                isDebugBuild: false
            )
        )
        XCTAssertEqual(
            HoldingGuidePresentation.availablePoses(in: debugOnlyCatalog, isDebugBuild: true).count,
            allIDs.count
        )
    }

    private func baby(bornMonthsBefore months: Int, daysBefore: Int = 0, now: Date, calendar: Calendar) -> Baby {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let birthday = gregorian.date(
            byAdding: DateComponents(month: -months, day: daysBefore),
            to: gregorian.startOfDay(for: now)
        )!
        var baby = Baby(name: "Малыш", birthDate: birthday, birthDateConfirmed: true)
        baby.birthDay = CivilDay(date: birthday, timeZone: calendar.timeZone)
        return baby
    }
}
