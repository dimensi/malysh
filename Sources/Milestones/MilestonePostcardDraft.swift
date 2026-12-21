import Foundation
import ImageIO
import UniformTypeIdentifiers

struct MilestonePostcardDraft: Codable {
    enum Photo: Codable, Equatable {
        case library(UUID)
        case diary(UUID)
    }

    var options: MilestonePostcardOptions
    var singlePhoto: Photo?

    private enum CodingKeys: String, CodingKey {
        case singlePhoto
    }

    @MainActor private static var removalGenerations: [UUID: UUID] = [:]
    @MainActor private static var scopedRemovalGenerations: [String: UUID] = [:]
    @MainActor private static var fullRemovalGeneration: UUID?
    private static let fileQueue = DispatchQueue(label: "MilestonePostcardDraft.files")
    private static let settingsPrefix = "milestone.postcard.viewer."

    @MainActor
    static func removalGeneration(for babyID: UUID, settingsKey: String?) -> UUID? {
        settingsKey.flatMap { scopedRemovalGenerations[$0] } ?? removalGenerations[babyID] ?? fullRemovalGeneration
    }

    static func settingsKey(for id: MilestoneID, viewer: MilestoneViewerID) -> String {
        "\(settingsPrefix)\(id.babyID.uuidString).\(id.kind.rawValue).\(viewer.rawValue)"
    }

    /// Removes private library copies left by interrupted saves or corrupt drafts.
    @MainActor
    static func sweepOrphanedLibraryPhotos() {
        let defaults = UserDefaults.standard
        let referenced = Set(defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(settingsPrefix) }
            .compactMap { key -> UUID? in
                guard let data = defaults.data(forKey: key),
                      let draft = try? JSONDecoder().decode(Self.self, from: data),
                      case let .library(id) = draft.singlePhoto
                else { return nil }
                return id
            })
        fileQueue.async {
            guard let directory = try? directoryURL(),
                  let files = try? FileManager.default.contentsOfDirectory(
                      at: directory, includingPropertiesForKeys: nil
                  )
            else { return }
            for file in files where file.pathExtension == "image" {
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                      !referenced.contains(id)
                else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    @MainActor
    static func removeDrafts(for babyID: UUID, viewer: MilestoneViewerID? = nil) {
        let defaults = UserDefaults.standard
        let prefix = "\(settingsPrefix)\(babyID.uuidString)."
        let keys: [String]
        if let viewer {
            keys = MilestoneKind.allCases
                .map { settingsKey(for: MilestoneID(babyID: babyID, kind: $0), viewer: viewer) }
            let generation = UUID()
            for key in keys {
                scopedRemovalGenerations[key] = generation
            }
        } else {
            removalGenerations[babyID] = UUID()
            scopedRemovalGenerations = scopedRemovalGenerations.filter { !$0.key.hasPrefix(prefix) }
            keys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
        }
        for key in keys {
            let draft = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
            defaults.removeObject(forKey: key)
            discard(draft?.singlePhoto)
        }
    }

    @MainActor
    static func removeAllDrafts() {
        fullRemovalGeneration = UUID()
        removalGenerations.removeAll()
        scopedRemovalGenerations.removeAll()
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(settingsPrefix) {
            defaults.removeObject(forKey: key)
        }
        fileQueue.async {
            try? FileManager.default.removeItem(at: directoryURL())
        }
    }

    @MainActor
    static func discard(_ photo: Photo?) {
        guard case let .library(id) = photo else { return }
        fileQueue.async {
            try? FileManager.default.removeItem(at: fileURL(id, in: directoryURL()))
        }
    }

    init(from decoder: Decoder) throws {
        options = try MilestonePostcardOptions(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        singlePhoto = try? values.decode(Photo.self, forKey: .singlePhoto)
    }

    init(options: MilestonePostcardOptions, singlePhoto: Photo?) {
        self.options = options
        self.singlePhoto = singlePhoto
    }

    func encode(to encoder: Encoder) throws {
        // Keep the original options at the root, including for readers that predate photo drafts.
        try options.encode(to: encoder)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(singlePhoto, forKey: .singlePhoto)
    }

    @concurrent
    static func prepareLibraryPhoto(
        _ data: Data, persist: Bool, maxPixelSize: Int = 3240
    ) async throws -> (image: CGImage, encoded: Data?) {
        try Task.checkCancellation()
        guard let image = decode(data, maxPixelSize: maxPixelSize) else { throw ImageFailure.invalidImage }
        guard persist else { return (image, nil) }
        let format: UTType = switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly: .png
        default: .jpeg
        }
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, format.identifier as CFString, 1, nil)
        else { throw ImageFailure.invalidImage }
        // Encode pixels only, not the source container or any of its metadata.
        let properties = format == .jpeg ? [
            kCGImageDestinationLossyCompressionQuality: 0.9,
        ] as CFDictionary : nil
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { throw ImageFailure.invalidImage }
        let bytes = encoded as Data
        guard let normalized = decode(bytes, maxPixelSize: maxPixelSize) else { throw ImageFailure.invalidImage }
        return (normalized, bytes)
    }

    /// Enqueue on the main actor, in the same order as reference changes and cleanup.
    @MainActor
    static func writeLibraryPhoto(_ data: Data, id: UUID) async throws {
        try await withCheckedThrowingContinuation { continuation in
            fileQueue.async {
                continuation.resume(with: Result {
                    var directory = try directoryURL()
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    var values = URLResourceValues()
                    values.isExcludedFromBackup = true
                    try directory.setResourceValues(values)
                    try data.write(to: fileURL(id, in: directory), options: [.atomic, .completeFileProtection])
                })
            }
        }
    }

    @concurrent
    static func libraryPhoto(_ id: UUID) async throws -> CGImage {
        try Task.checkCancellation()
        let data = try Data(contentsOf: fileURL(id, in: directoryURL()))
        guard let image = decode(data) else { throw ImageFailure.invalidImage }
        return image
    }

    private nonisolated static func directoryURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: false)
            .appending(path: "MilestonePostcardDrafts", directoryHint: .isDirectory)
    }

    private nonisolated static func fileURL(_ id: UUID, in directory: URL) -> URL {
        directory.appending(path: "\(id.uuidString).image", directoryHint: .notDirectory)
    }

    private nonisolated static func decode(_ data: Data, maxPixelSize: Int = 3240) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    private enum ImageFailure: Error {
        case invalidImage
    }
}
