import AVFoundation
import CoreGraphics
import MilestoneCelebration
import SwiftUI
import Synchronization

final class MilestoneVideoFile: Identifiable, Sendable {
    let url: URL
    private let directory: URL
    let id = UUID()

    init(directory: URL, url: URL) {
        self.directory = directory
        self.url = url
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        MilestoneVideoFileStore.release(directory)
    }
}

enum MilestoneVideoExportError: LocalizedError, Sendable {
    case rendererUnavailable
    case writerFailed
    case exportFailed
    case audioUnavailable

    var errorDescription: String? {
        switch self {
        case .rendererUnavailable:
            String(localized: "Не удалось подготовить кадр фильма.")
        case .writerFailed:
            String(localized: "Не удалось записать видео.")
        case .exportFailed:
            String(localized: "Не удалось собрать видео со звуком.")
        case .audioUnavailable:
            String(localized: "Не удалось подготовить музыку для видео.")
        }
    }
}

/// Owns the exporter's temporary directory. Cleanup only touches this directory and skips active files.
enum MilestoneVideoFileStore {
    private static let active = Mutex<Set<URL>>([])

    static func rootDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("MilestoneVideoExports", isDirectory: true)
    }

    static func makeDirectory() throws -> URL {
        let manager = FileManager.default
        let root = rootDirectory()
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        // Reserve before creating so a concurrent cleanup cannot mistake the new directory for an orphan.
        active.withLock { _ = $0.insert(directory) }
        do {
            if !manager.fileExists(atPath: root.path) {
                try manager.createDirectory(
                    at: root, withIntermediateDirectories: false,
                    attributes: [.protectionKey: FileProtectionType.complete]
                )
            }
            try? manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: root.path)
            try manager.createDirectory(
                at: directory, withIntermediateDirectories: false,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
            return directory
        } catch {
            release(directory)
            throw error
        }
    }

    static func release(_ directory: URL) {
        active.withLock { _ = $0.remove(directory) }
    }

    /// Removes only orphaned directories left in our own export root by earlier launches.
    static func cleanupOrphans() {
        let manager = FileManager.default
        let root = rootDirectory()
        guard let entries = try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: []
        ) else { return }
        let activeDirectories = active.withLock { $0 }
        for entry in entries where !activeDirectories.contains(entry) {
            try? manager.removeItem(at: entry)
        }
    }
}

/// Serial writer outside MainActor. Receives immutable rendered frames one at a time and owns backpressure.
actor MilestoneVideoWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let width: Int
    private let height: Int
    private let fps: Int
    private var isCancelled = false

    init(url: URL, width: Int, height: Int, fps: Int) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 6_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        guard writer.canAdd(input) else { throw MilestoneVideoExportError.writerFailed }
        writer.add(input)
        guard writer.startWriting() else { throw MilestoneVideoExportError.writerFailed }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        self.width = width
        self.height = height
        self.fps = fps
    }

    func append(_ image: CGImage, frame: Int) async throws {
        try checkWriting()
        while !input.isReadyForMoreMediaData {
            try checkWriting()
            try await Task.sleep(for: .milliseconds(2))
        }
        try checkWriting()
        let buffer = try Self.pixelBuffer(from: image, width: width, height: height)
        let presentation = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
        guard adaptor.append(buffer, withPresentationTime: presentation) else {
            try checkWriting()
            throw MilestoneVideoExportError.writerFailed
        }
    }

    func finish() async throws {
        try checkWriting()
        input.markAsFinished()
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }
        try checkWriting(allowCompleted: true)
        if writer.status != .completed {
            throw MilestoneVideoExportError.writerFailed
        }
    }

    func cancel() {
        isCancelled = true
        if writer.status == .writing || writer.status == .unknown {
            writer.cancelWriting()
        }
    }

    private func checkWriting(allowCompleted: Bool = false) throws {
        if isCancelled || Task.isCancelled {
            throw CancellationError()
        }
        switch writer.status {
        case .failed:
            throw MilestoneVideoExportError.writerFailed
        case .cancelled:
            throw CancellationError()
        case .completed where !allowCompleted:
            throw MilestoneVideoExportError.writerFailed
        default:
            break
        }
    }

    private nonisolated static func pixelBuffer(from image: CGImage, width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            attributes as CFDictionary, &buffer
        )
        guard status == kCVReturnSuccess, let buffer else {
            throw MilestoneVideoExportError.rendererUnavailable
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            throw MilestoneVideoExportError.rendererUnavailable
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }
}

@MainActor
enum MilestoneVideoExporter {
    static let width = 1080
    static let height = 1920
    static let fps = 30
    static let pointSize = CGSize(width: 360, height: 640)
    static let duration = CelebrationScene.birthday.duration

    struct Request {
        let payload: MilestoneCelebrationPayload
        let photos: CelebrationPhotos?
        let assets: CelebrationAssets
        let theme: AudioTheme?
        let audioProvider: AudioAssetProvider
        let reduced: Bool
        let progress: @MainActor (Double) -> Void
    }

    static func export(_ request: Request) async throws -> MilestoneVideoFile {
        guard let theme = request.theme else { throw MilestoneVideoExportError.audioUnavailable }
        let directory = try MilestoneVideoFileStore.makeDirectory()
        let videoOnlyURL = directory.appendingPathComponent("video.mp4")
        let wavURL = directory.appendingPathComponent("audio.wav")
        let finalURL = directory.appendingPathComponent(String(localized: "Первый день рождения.mp4"))
        var finished = false
        defer {
            if !finished {
                MilestoneVideoFileStore.release(directory)
                try? FileManager.default.removeItem(at: directory)
            }
        }

        request.progress(0)
        let timeline = AudioTimeline(payload: request.payload, birthday: true, reduced: request.reduced)
        let audioProvider = request.audioProvider
        let task = Task.detached(priority: .userInitiated) { () throws -> URL in
            let mixer = try AudioMixer(
                timeline: timeline, theme: theme, provider: audioProvider
            )
            guard !mixer.isEmpty, mixer.missingAssets.isEmpty else {
                throw MilestoneVideoExportError.audioUnavailable
            }
            try mixer.exportWAV(to: wavURL)
            return wavURL
        }
        let audioURL = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        request.progress(0.06)

        try await writeVideo(Input(
            payload: request.payload, photos: request.photos, assets: request.assets,
            reduced: request.reduced, url: videoOnlyURL,
            progress: { request.progress(0.06 + 0.84 * $0) }
        ))
        try Task.checkCancellation()

        try await mux(video: videoOnlyURL, audio: audioURL, to: finalURL)
        try Task.checkCancellation()
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete], ofItemAtPath: finalURL.path
        )
        finished = true
        request.progress(1)
        return MilestoneVideoFile(directory: directory, url: finalURL)
    }

    private struct Input {
        let payload: MilestoneCelebrationPayload
        let photos: CelebrationPhotos?
        let assets: CelebrationAssets
        let reduced: Bool
        let url: URL
        let progress: (Double) -> Void
    }

    private static func writeVideo(_ input: Input) async throws {
        let writer = try MilestoneVideoWriter(url: input.url, width: width, height: height, fps: fps)
        do {
            try await withTaskCancellationHandler {
                let totalFrames = Int((duration * Double(fps)).rounded())
                for frame in 0 ..< totalFrames {
                    try Task.checkCancellation()
                    let time = Double(frame) / Double(fps)
                    let rendered = MilestoneCelebrationFilmView(
                        payload: input.payload, time: time, assets: input.assets, photos: input.photos,
                        seed: 1, intensity: 1, reduceMotion: input.reduced
                    )
                    .frame(width: pointSize.width, height: pointSize.height)
                    let renderer = ImageRenderer(content: rendered)
                    renderer.scale = CGFloat(width) / pointSize.width
                    renderer.proposedSize = ProposedViewSize(pointSize)
                    guard let image = renderer.cgImage else {
                        throw MilestoneVideoExportError.rendererUnavailable
                    }
                    try await writer.append(image, frame: frame)
                    input.progress(Double(frame + 1) / Double(totalFrames))
                    if frame.isMultiple(of: 4) {
                        await Task.yield()
                    }
                }
                try await writer.finish()
            } onCancel: {
                Task { await writer.cancel() }
            }
        } catch {
            await writer.cancel()
            throw error
        }
    }

    private static func mux(video: URL, audio: URL, to output: URL) async throws {
        let composition = AVMutableComposition()
        let range = CMTimeRange(
            start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600)
        )
        let videoAsset = AVURLAsset(url: video)
        guard let sourceVideo = try await videoAsset.loadTracks(withMediaType: .video).first,
              let targetVideo = composition.addMutableTrack(
                  withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
              )
        else { throw MilestoneVideoExportError.exportFailed }
        try targetVideo.insertTimeRange(range, of: sourceVideo, at: .zero)

        let audioAsset = AVURLAsset(url: audio)
        guard let sourceAudio = try await audioAsset.loadTracks(withMediaType: .audio).first,
              let targetAudio = composition.addMutableTrack(
                  withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
              )
        else { throw MilestoneVideoExportError.audioUnavailable }
        try targetAudio.insertTimeRange(range, of: sourceAudio, at: .zero)

        guard let session = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetHighestQuality
        ) else { throw MilestoneVideoExportError.exportFailed }
        try Task.checkCancellation()
        try await session.export(to: output, as: .mp4)
        try Task.checkCancellation()

        let result = AVURLAsset(url: output)
        guard try await result.loadTracks(withMediaType: .video).first != nil,
              let track = try await result.loadTracks(withMediaType: .audio).first
        else { throw MilestoneVideoExportError.audioUnavailable }
        let trackRange = try await track.load(.timeRange)
        guard trackRange.duration.seconds > 0 else { throw MilestoneVideoExportError.audioUnavailable }
    }
}
