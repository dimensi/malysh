import ImageIO
@testable import Malysh
import UniformTypeIdentifiers
import XCTest

@MainActor
final class MilestonePostcardTests: XCTestCase {
    // MI-U: share/save must export the selected PNG size and respect hidden personal details in the rendered content.
    func testPNGExportDimensionsAndHiddenPersonalDetails() async throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/milestones/fixtures/long-name.json")
        let payload = try MilestoneJSON.decodePayload(Data(contentsOf: fixture))
        let caption = "Личная подпись"
        let formats: [(MilestonePostcardFormat, CGSize)] = [
            (.portrait, CGSize(width: 1080, height: 1920)),
            (.square, CGSize(width: 1080, height: 1080)),
        ]

        for (format, size) in formats {
            let visible = MilestonePostcardArtwork(
                payload: payload, options: .init(format: format, caption: caption),
                photo: nil, illustration: nil, crop: .init()
            )
            XCTAssertTrue(visible.accessibilityText.contains(payload.babyName), format.rawValue)
            XCTAssertTrue(visible.accessibilityText.contains(caption), format.rawValue)

            let hidden = MilestonePostcardArtwork(
                payload: payload,
                options: .init(format: format, hidden: Set(MilestonePostcardField.allCases), caption: caption),
                photo: nil, illustration: nil, crop: .init()
            )
            XCTAssertEqual(hidden.accessibilityText, "Памятная открытка", format.rawValue)

            let exported = await hidden.png(colorScheme: .light)
            let png = try XCTUnwrap(exported, format.rawValue)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil), format.rawValue)
            XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier, format.rawValue)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), format.rawValue)
            XCTAssertEqual(CGSize(width: image.width, height: image.height), size, format.rawValue)
        }
    }
}
