import CoreGraphics
import Foundation
import ImageIO
import os

/// Local photo chosen for one milestone achievement instead of the automatic album pick.
enum MilestonePhotoOverride: Equatable, Sendable {
    case diary(UUID)
    case library(Data)
}

extension MilestonePhotoOverride: Codable {
    private enum Source: String, Codable {
        case diary, library
    }

    private enum CodingKeys: String, CodingKey {
        case source, photoID, imageData
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        switch try values.decode(Source.self, forKey: .source) {
        case .diary:
            self = try .diary(values.decode(UUID.self, forKey: .photoID))
        case .library:
            self = try .library(values.decode(Data.self, forKey: .imageData))
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .diary(id):
            try values.encode(Source.diary, forKey: .source)
            try values.encode(id, forKey: .photoID)
        case let .library(data):
            try values.encode(Source.library, forKey: .source)
            try values.encode(data, forKey: .imageData)
        }
    }
}

/// File-backed local overrides, isolated by diary, achievement and viewer and excluded from backup.
enum MilestonePhotoOverrideStore {
    private static let rootDirectoryName = "MilestonePhotoOverrides"
    private static let schemaVersion = "v1"
    private static let settingsKeyPrefix = "milestone.photo.viewer."
    private static let maxLibraryDataBytes = 24_000_000
    private static let fileQueue = DispatchQueue(label: "MilestonePhotoOverrideStore.files")
    private static let storageRootOverride = OSAllocatedUnfairLock<URL?>(initialState: nil)
    @MainActor private static var babyGenerations: [UUID: UUID] = [:]
    @MainActor private static var scopedGenerations: [String: UUID] = [:]
    @MainActor private static var fullGeneration: UUID?

    @MainActor
    static func removalGeneration(for id: MilestoneID, viewer: MilestoneViewerID?) -> UUID? {
        guard let viewer else { return fullGeneration }
        return scopedGenerations[settingsKey(for: id, viewer: viewer)]
            ?? babyGenerations[id.babyID] ?? fullGeneration
    }

    static func override(for id: MilestoneID, viewer: MilestoneViewerID?) async -> MilestonePhotoOverride? {
        guard let viewer, !Task.isCancelled else { return nil }
        do {
            let url = try fileURL(for: id, viewer: viewer)
            let value = try await enqueue {
                readRecord(at: url)
            }
            try Task.checkCancellation()
            return value
        } catch {
            return nil
        }
    }

    static func overrides(
        for babyID: UUID, viewer: MilestoneViewerID?
    ) async -> [MilestoneKind: MilestonePhotoOverride] {
        guard let viewer, !Task.isCancelled else { return [:] }
        do {
            let directory = try viewerDirectoryURL(babyID: babyID, viewer: viewer)
            let values = try await enqueue {
                var result: [MilestoneKind: MilestonePhotoOverride] = [:]
                for kind in MilestoneKind.allCases {
                    let url = directory.appending(path: "\(kind.rawValue).plist", directoryHint: .notDirectory)
                    if let override = readRecord(at: url) {
                        result[kind] = override
                    }
                }
                return result
            }
            try Task.checkCancellation()
            return values
        } catch {
            return [:]
        }
    }

    /// Writes or clears one override. Returns false when cleanup invalidated `generation`.
    @MainActor
    @discardableResult
    static func set(
        _ override: MilestonePhotoOverride?,
        for id: MilestoneID,
        viewer: MilestoneViewerID?,
        ifCurrent generation: UUID?
    ) async throws -> Bool {
        guard let viewer, removalGeneration(for: id, viewer: viewer) == generation else { return false }
        try Task.checkCancellation()
        let url = try fileURL(for: id, viewer: viewer)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            // Enqueue synchronously on MainActor; cleanup enqueued afterwards runs later on this queue.
            fileQueue.async {
                do {
                    try writeRecord(override, to: url)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        return removalGeneration(for: id, viewer: viewer) == generation
    }

    @MainActor
    static func removeOverrides(for babyID: UUID, viewer: MilestoneViewerID? = nil) {
        let prefix = "\(settingsKeyPrefix)\(babyID.uuidString)."
        if let viewer {
            let generation = UUID()
            for kind in MilestoneKind.allCases {
                let key = settingsKey(for: MilestoneID(babyID: babyID, kind: kind), viewer: viewer)
                scopedGenerations[key] = generation
            }
            if let directory = try? viewerDirectoryURL(babyID: babyID, viewer: viewer) {
                enqueueDeletion(directory)
            }
        } else {
            babyGenerations[babyID] = UUID()
            scopedGenerations = scopedGenerations.filter { !$0.key.hasPrefix(prefix) }
            if let directory = try? babyDirectoryURL(babyID) {
                enqueueDeletion(directory)
            }
        }
    }

    @MainActor
    static func removeAllOverrides() {
        fullGeneration = UUID()
        babyGenerations.removeAll()
        scopedGenerations.removeAll()
        if let root = try? rootDirectoryURL() {
            enqueueDeletion(root)
        }
    }

    /// Test barrier for the serial file queue; production callers rely on generation checks and ordering.
    static func waitForPendingOperations() async {
        _ = try? await enqueue { () }
    }

    /// Isolates tests from the app's Application Support directory.
    static func setStorageRootForTesting(_ root: URL?) {
        storageRootOverride.withLock { $0 = root }
    }

    @concurrent
    static func prepareLibraryPhoto(_ data: Data) async throws -> (image: CGImage, encoded: Data) {
        try Task.checkCancellation()
        let prepared = try await MilestonePostcardDraft.prepareLibraryPhoto(data, persist: true)
        guard let encoded = prepared.encoded else { throw Failure.invalidImage }
        if encoded.count <= maxLibraryDataBytes {
            try Task.checkCancellation()
            return (prepared.image, encoded)
        }
        for edge in [2048, 1440, 1080, 720] {
            try Task.checkCancellation()
            let resized = try await MilestonePostcardDraft.prepareLibraryPhoto(
                data, persist: true, maxPixelSize: edge
            )
            guard let bytes = resized.encoded else { throw Failure.invalidImage }
            if bytes.count <= maxLibraryDataBytes {
                try Task.checkCancellation()
                return (resized.image, bytes)
            }
        }
        throw Failure.imageTooLarge
    }

    @concurrent
    static func decodeLibraryPhoto(_ data: Data, maxPixelSize: Int) async throws -> CGImage {
        try Task.checkCancellation()
        guard maxPixelSize > 0, data.count <= maxLibraryDataBytes,
              let source = CGImageSourceCreateWithData(
                  data as CFData,
                  [kCGImageSourceShouldCache: false] as CFDictionary
              ),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary)
        else { throw Failure.invalidImage }
        try Task.checkCancellation()
        return image
    }

    private static func settingsKey(for id: MilestoneID, viewer: MilestoneViewerID) -> String {
        "\(settingsKeyPrefix)\(id.babyID.uuidString).\(id.kind.rawValue).\(viewer.rawValue)"
    }

    private nonisolated static func enqueue<Value: Sendable>(
        _ operation: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            fileQueue.async {
                do {
                    try continuation.resume(returning: operation())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func enqueueDeletion(_ url: URL) {
        fileQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private nonisolated static func readRecord(at url: URL) -> MilestonePhotoOverride? {
        guard let data = try? Data(contentsOf: url),
              let override = try? PropertyListDecoder().decode(MilestonePhotoOverride.self, from: data)
        else { return nil }
        return override
    }

    private nonisolated static func writeRecord(_ override: MilestonePhotoOverride?, to url: URL) throws {
        guard let override else {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return
        }
        try createDirectory(url.deletingLastPathComponent())
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(override)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    private nonisolated static func createDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }

    private nonisolated static func rootDirectoryURL() throws -> URL {
        if let override = storageRootOverride.withLock({ $0 }) {
            return override
        }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: false)
            .appending(path: rootDirectoryName, directoryHint: .isDirectory)
            .appending(path: schemaVersion, directoryHint: .isDirectory)
    }

    private nonisolated static func babyDirectoryURL(_ babyID: UUID) throws -> URL {
        try rootDirectoryURL().appending(path: babyID.uuidString, directoryHint: .isDirectory)
    }

    private nonisolated static func viewerDirectoryURL(babyID: UUID, viewer: MilestoneViewerID) throws -> URL {
        try babyDirectoryURL(babyID).appending(path: viewerComponent(viewer), directoryHint: .isDirectory)
    }

    private nonisolated static func fileURL(for id: MilestoneID, viewer: MilestoneViewerID) throws -> URL {
        try viewerDirectoryURL(babyID: id.babyID, viewer: viewer)
            .appending(path: "\(id.kind.rawValue).plist", directoryHint: .notDirectory)
    }

    private nonisolated static func viewerComponent(_ viewer: MilestoneViewerID) -> String {
        Data(viewer.rawValue.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
    }

    private enum Failure: Error {
        case invalidImage
        case imageTooLarge
    }
}
