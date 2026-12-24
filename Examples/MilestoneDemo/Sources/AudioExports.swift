import CoreTransferable
import Foundation
import MilestoneCelebration
import SwiftUI
import UniformTypeIdentifiers

struct AudioExportsView: View {
    let theme: AudioTheme
    let provider: AudioAssetProvider

    @State private var request = 0
    @State private var files: [URL] = []
    @State private var errorMessage: String?

    var body: some View {
        List {
            if !files.isEmpty {
                ForEach(files, id: \.self) { file in
                    ShareLink(item: AudioExportFile(url: file), preview: SharePreview(Text(file.lastPathComponent))) {
                        Label(file.lastPathComponent, systemImage: "square.and.arrow.up")
                    }
                }
            } else if let errorMessage {
                Text(errorMessage)
                Button("Повторить экспорт") { request += 1 }
            } else {
                ProgressView("Подготовка файлов…")
            }
        }
        .navigationTitle("Экспорт звука")
        .task(id: request) {
            errorMessage = nil
            let directory = URL.cachesDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            do {
                let exported = try await AudioExports().export(theme: theme, provider: provider, to: directory)
                try Task.checkCancellation()
                files = exported
            } catch is CancellationError {
                // The view was dismissed before the files could be shared.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct AudioExportFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { file in
            SentTransferredFile(file.url)
        }
        .exportingCondition { $0.url.pathExtension == "json" }

        FileRepresentation(exportedContentType: .wav) { file in
            SentTransferredFile(file.url)
        }
        .exportingCondition { $0.url.pathExtension == "wav" }
    }
}

private actor AudioExports {
    func export(theme: AudioTheme, provider: AudioAssetProvider, to directory: URL) throws -> [URL] {
        try theme.validate()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var files: [URL] = []
        for name in ["month01", "week01", "month06", "month12", "year"] {
            try Task.checkCancellation()
            let birthday = name == "year"
            let fixture: DemoFixture = name == "week01" ? .week : birthday ? .year : .standard
            let payload = fixture.payload(kind: birthday ? "month12" : name)
            let timeline = AudioTimeline(payload: payload, birthday: birthday, silence: theme.silence)
            let sheet = directory.appending(path: "\(name)-cues.json")
            try encoder.encode(timeline.cues).write(to: sheet, options: .atomic)
            files.append(sheet)

            let wavName: String? = switch name {
            case "week01": "week.wav"
            case "month01": "month.wav"
            case "year": "year.wav"
            default: nil
            }
            if let wavName {
                let wav = directory.appending(path: wavName)
                let mixer = try AudioMixer(timeline: timeline, theme: theme, provider: provider)
                guard mixer.missingAssets.isEmpty else {
                    throw MissingAudioAssets(names: mixer.missingAssets)
                }
                try mixer.exportWAV(to: wav)
                files.append(wav)
            }
        }

        return files
    }

    #if DEBUG
        func exportBundledTheme() throws {
            let directory = URL.documentsDirectory.appending(path: "AudioExport", directoryHint: .isDirectory)
            let manager = FileManager.default
            if manager.fileExists(atPath: directory.path) {
                try manager.removeItem(at: directory)
            }
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)

            do {
                let assets = Bundle.main.resourceURL!.appending(path: "MilestoneAudio", directoryHint: .isDirectory)
                let theme = try JSONDecoder().decode(
                    AudioTheme.self,
                    from: Data(contentsOf: assets.appending(path: "theme.json"))
                )
                _ = try export(theme: theme, provider: AudioAssetProvider(directory: assets), to: directory)
                try Data("OK\n".utf8).write(to: directory.appending(path: "success.txt"), options: .atomic)
            } catch {
                try Data("\(error.localizedDescription)\n".utf8)
                    .write(to: directory.appending(path: "failure.txt"), options: .atomic)
                throw error
            }
        }

        func writeAnchor(epoch: Double, elapsed: Double) throws {
            let file = URL.documentsDirectory.appending(path: "AudioAnchor.txt")
            try Data("\(epoch)\n\(elapsed)\n".utf8).write(to: file, options: .atomic)
        }
    #endif
}

private struct MissingAudioAssets: LocalizedError {
    let names: [String]

    var errorDescription: String? {
        "Не найдены звуковые файлы: \(names.joined(separator: ", "))"
    }
}

#if DEBUG
    struct AudioExportScreen: View {
        @State private var status = "Подготовка файлов…"

        var body: some View {
            Text(status)
                .padding()
                .task {
                    do {
                        try await AudioExports().exportBundledTheme()
                        status = "Файлы готовы"
                    } catch {
                        status = error.localizedDescription
                    }
                }
        }
    }

    @MainActor @Observable
    final class AudioCapture {
        static let isEnabled = ProcessInfo.processInfo.arguments.contains("-audioCapture")
        static let shared = AudioCapture()

        private(set) var started = false

        static func mark(player: CelebrationPlayer) {
            guard isEnabled, !shared.started, player.isPlaying, player.time > 0 else { return }

            let elapsed = player.time
            let epoch = Date().timeIntervalSince1970 - elapsed
            shared.started = true
            Task {
                do {
                    try await AudioExports().writeAnchor(epoch: epoch, elapsed: elapsed)
                } catch {
                    print("Audio capture anchor: \(error.localizedDescription)")
                }
            }
        }
    }

    struct AudioCaptureMarker: View {
        var body: some View {
            if AudioCapture.isEnabled {
                (AudioCapture.shared.started ? Color(red: 0, green: 1, blue: 0) : Color(red: 1, green: 0, blue: 1))
                    .frame(width: 8, height: 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transaction { $0.animation = nil }
            }
        }
    }
#endif
