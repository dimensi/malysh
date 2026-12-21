import AVFoundation
import CoreGraphics
import MilestoneCelebration
import SwiftUI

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
    }
}

enum MilestoneVideoExportError: LocalizedError {
    case rendererUnavailable
    case writerFailed
    case exportFailed

    var errorDescription: String? {
        switch self {
        case .rendererUnavailable:
            "Не удалось подготовить кадр фильма."
        case .writerFailed:
            "Не удалось записать видео."
        case .exportFailed:
            "Не удалось собрать видео со звуком."
        }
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
        let payload = request.payload
        let photos = request.photos
        let assets = request.assets
        let theme = request.theme
        let audioProvider = request.audioProvider
        let reduced = request.reduced
        let progress = request.progress
        let directory = try makeDirectory()
        let videoOnlyURL = directory.appendingPathComponent("video.mp4")
        let wavURL = directory.appendingPathComponent("audio.wav")
        let finalURL = directory.appendingPathComponent("Первый день рождения.mp4")
        var finished = false
        defer {
            if !finished {
                try? FileManager.default.removeItem(at: directory)
            }
        }

        progress(0)
        var audioURL: URL?
        if let theme {
            let timeline = AudioTimeline(payload: payload, birthday: true, reduced: reduced)
            let task = Task.detached(priority: .userInitiated) {
                let mixer = try AudioMixer(timeline: timeline, theme: theme, provider: audioProvider)
                try mixer.exportWAV(to: wavURL)
                return wavURL
            }
            audioURL = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
        }
        progress(0.06)

        try await writeVideo(Input(
            payload: payload, photos: photos, assets: assets, reduced: reduced, url: videoOnlyURL,
            progress: { progress(0.06 + 0.84 * $0) }
        ))
        try Task.checkCancellation()

        try await mux(video: videoOnlyURL, audio: audioURL, to: finalURL)
        try Task.checkCancellation()
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete], ofItemAtPath: finalURL.path
        )
        finished = true
        progress(1)
        return MilestoneVideoFile(directory: directory, url: finalURL)
    }

    private static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        return directory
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
        let payload = input.payload
        let photos = input.photos
        let assets = input.assets
        let reduced = input.reduced
        let url = input.url
        let progress = input.progress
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
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        writerInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        guard writer.canAdd(writerInput) else { throw MilestoneVideoExportError.writerFailed }
        writer.add(writerInput)
        guard writer.startWriting() else { throw MilestoneVideoExportError.writerFailed }
        writer.startSession(atSourceTime: .zero)

        do {
            let totalFrames = Int((duration * Double(fps)).rounded())
            for frame in 0 ..< totalFrames {
                try Task.checkCancellation()
                try await waitUntilReady(writerInput, writer: writer)
                let time = Double(frame) / Double(fps)
                let rendered = MilestoneCelebrationFilmView(
                    payload: payload, time: time, assets: assets, photos: photos,
                    seed: 1, intensity: 1, reduceMotion: reduced
                )
                .frame(width: pointSize.width, height: pointSize.height)
                let renderer = ImageRenderer(content: rendered)
                renderer.scale = CGFloat(width) / pointSize.width
                renderer.proposedSize = ProposedViewSize(pointSize)
                guard let image = renderer.cgImage else {
                    throw MilestoneVideoExportError.rendererUnavailable
                }
                let buffer = try pixelBuffer(from: image)
                let presentation = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
                guard adaptor.append(buffer, withPresentationTime: presentation) else {
                    try checkWriting(writer)
                    throw MilestoneVideoExportError.writerFailed
                }
                progress(Double(frame + 1) / Double(totalFrames))
                if frame.isMultiple(of: 4) {
                    await Task.yield()
                }
            }
            try await finish(writer, input: writerInput)
        } catch {
            if writer.status == .writing || writer.status == .unknown {
                writer.cancelWriting()
            }
            throw error
        }
    }

    private static func checkWriting(_ writer: AVAssetWriter) throws {
        switch writer.status {
        case .failed: throw MilestoneVideoExportError.writerFailed
        case .cancelled: throw CancellationError()
        default: break
        }
    }

    private static func waitUntilReady(_ input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
        while !input.isReadyForMoreMediaData {
            try Task.checkCancellation()
            try checkWriting(writer)
            try await Task.sleep(for: .milliseconds(2))
        }
        try Task.checkCancellation()
        try checkWriting(writer)
    }

    private static func finish(_ writer: AVAssetWriter, input: AVAssetWriterInput) async throws {
        try Task.checkCancellation()
        try checkWriting(writer)
        input.markAsFinished()
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }
        try Task.checkCancellation()
        switch writer.status {
        case .completed: break
        case .cancelled: throw CancellationError()
        default: throw MilestoneVideoExportError.writerFailed
        }
    }

    private static func pixelBuffer(from image: CGImage) throws -> CVPixelBuffer {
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

    private static func mux(video: URL, audio: URL?, to output: URL) async throws {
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

        if let audio {
            let audioAsset = AVURLAsset(url: audio)
            if let sourceAudio = try await audioAsset.loadTracks(withMediaType: .audio).first,
               let targetAudio = composition.addMutableTrack(
                   withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
               )
            {
                try targetAudio.insertTimeRange(range, of: sourceAudio, at: .zero)
            }
        }

        guard let session = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetHighestQuality
        ) else { throw MilestoneVideoExportError.exportFailed }
        try Task.checkCancellation()
        try await session.export(to: output, as: .mp4)
        try Task.checkCancellation()
    }
}
