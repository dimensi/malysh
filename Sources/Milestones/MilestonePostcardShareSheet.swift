import SwiftUI

final class MilestonePostcardFile: Identifiable, Sendable {
    let url: URL
    private let directory: URL

    @concurrent
    static func write(_ data: Data) async throws -> MilestonePostcardFile {
        try Task.checkCancellation()
        let file = try MilestonePostcardFile(data: data)
        try Task.checkCancellation()
        return file
    }

    private init(data: Data) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        let url = directory.appendingPathComponent(String(localized: "Открытка.png"))
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        self.directory = directory
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

struct MilestonePostcardShareSheet: UIViewControllerRepresentable {
    let file: MilestonePostcardFile
    let onError: () -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> MilestonePostcardFile {
        file
    }

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        // Present via SwiftUI's sheet on iPhone and iPad; no unanchored UIKit popover.
        let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, error in
            if let error = error as NSError?, error.domain != NSCocoaErrorDomain || error.code != NSUserCancelledError {
                onError()
            }
            dismiss()
        }
        return controller
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) {}

    static func dismantleUIViewController(_ controller: UIActivityViewController,
                                          coordinator _: MilestonePostcardFile)
    {
        controller.completionWithItemsHandler = nil
    }
}
