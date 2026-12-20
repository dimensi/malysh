import AVFoundation
import MilestoneCelebration
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class AudioLabSettings {
    private struct Kit: Codable, Identifiable {
        let id: UUID
        let name: String
        var theme: AudioTheme
    }

    private struct Saved: Codable {
        var theme: AudioTheme
        var kitID: UUID?
        var kits: [Kit]
        var builtInDraft: AudioTheme?
    }

    private static let defaultsKey = "demo.audioLab.settings"
    private static let bundled = Bundle.main.resourceURL!.appendingPathComponent("MilestoneAudio", isDirectory: true)
    static let overrides = URL.applicationSupportDirectory.appendingPathComponent(
        "AudioLabOverrides",
        isDirectory: true
    )

    private let capture = ProcessInfo.processInfo.arguments.contains("-audioCapture")
    #if DEBUG
        private let probe = AudioLabProbe.mode
    #endif
    private var base = AudioTheme()
    private var builtInDraft: AudioTheme?
    private var kits: [Kit] = []
    private(set) var isReady = false
    private(set) var loadError: String?
    var theme = AudioTheme()
    var kitID: UUID?
    var event = AudioEvent.celebrationAppeared
    var assetSlot = 0
    var trackIndex = 0
    @ObservationIgnored lazy var eventAudio = AudioDirector(manualPlayback: manualPlayback)
    @ObservationIgnored lazy var musicAudio = AudioDirector(manualPlayback: manualPlayback)

    var manualPlayback: Bool {
        #if DEBUG
            if probe != nil {
                return false
            }
        #endif
        return !capture
    }

    var kitChoices: [(id: UUID, name: String)] {
        kits.map { ($0.id, $0.name) }
    }

    var assetChoices: [String] {
        base.assetNames.union(theme.assetNames).union(kits.flatMap(\.theme.assetNames)).sorted()
    }

    var provider: AudioAssetProvider {
        let bundle = Self.bundled
        let overrides = Self.overrides
        let names = theme.assetNames
        let useOverrides = allowsOverrides
        return AudioAssetProvider { name in
            guard names.contains(name) else { return nil }
            let local = overrides.appendingPathComponent(name).appendingPathExtension("wav")
            if useOverrides, FileManager.default.fileExists(atPath: local.path) {
                return local
            }
            let original = bundle.appendingPathComponent(name).appendingPathExtension("wav")
            return FileManager.default.fileExists(atPath: original.path) ? original : nil
        }
    }

    var allowsOverrides: Bool {
        #if DEBUG
            if probe != nil {
                return false
            }
        #endif
        return !capture
    }

    func load(for player: CelebrationPlayer) async {
        guard !isReady else { return }
        do {
            base = try await AudioLabFiles.readTheme(Self.bundled.appendingPathComponent("theme.json"))
        } catch is CancellationError {
            return
        } catch {
            loadError = "Не удалось загрузить встроенный набор: \(error.localizedDescription)"
        }
        guard !Task.isCancelled else { return }

        theme = base
        if allowsOverrides,
           let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(Saved.self, from: data),
           (try? saved.theme.validate()) != nil
        {
            theme = saved.theme
            kits = saved.kits
            kitID = saved.kitID
            builtInDraft = saved.builtInDraft
            storeDraft()
        }
        configure(player)
        isReady = true
    }

    func apply(to player: CelebrationPlayer) {
        guard isReady else { return }
        storeDraft()
        configure(player)
        save()
    }

    func selectKit(_ id: UUID?) {
        kitID = id
        theme = kits.first { $0.id == id }?.theme ?? builtInDraft ?? base
        assetSlot = 0
        trackIndex = 0
    }

    func resetToBuiltIn() {
        builtInDraft = nil
        selectKit(nil)
    }

    func importKit(_ imported: AudioTheme, name: String) {
        let kit = Kit(id: UUID(), name: name, theme: imported)
        kits.append(kit)
        selectKit(kit.id)
    }

    func hasOverride(_ asset: String) -> Bool {
        allowsOverrides && FileManager.default.fileExists(
            atPath: Self.overrides.appendingPathComponent(asset).appendingPathExtension("wav").path
        )
    }

    private func configure(_ player: CelebrationPlayer) {
        var userID = capture ? "demo.audio.capture" : "demo.audio"
        var override: Bool? = capture ? true : nil
        #if DEBUG
            if !capture, let probe {
                userID = "demo.audio.probe.\(probe.rawValue)"
                override = probe == .on
            }
        #endif
        player.configureAudio(
            theme: theme, provider: provider, userID: userID, defaultEnabled: override ?? true,
            manualPlayback: manualPlayback
        )
        if let override, player.soundEnabled != override {
            player.soundEnabled = override
        }
    }

    private func save() {
        guard allowsOverrides,
              let data = try? JSONEncoder().encode(Saved(theme: theme, kitID: kitID, kits: kits,
                                                         builtInDraft: builtInDraft))
        else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    private func storeDraft() {
        if let index = kits.firstIndex(where: { $0.id == kitID }) {
            kits[index].theme = theme
        } else {
            builtInDraft = theme
        }
    }
}

enum AudioLabFiles {
    static let themeLimit = 256 * 1024
    private static let wavLimit = 32 * 1024 * 1024

    enum FileError: LocalizedError {
        case tooLarge, invalidWAV, decodedWAVTooLarge, unavailable

        var errorDescription: String? {
            switch self {
            case .tooLarge: "Файл превышает допустимый размер."
            case .invalidWAV: "Нужен непустой PCM WAV: моно или стерео."
            case .decodedWAVTooLarge: "После декодирования в Float32 WAV превышает 32 МиБ. Сократите запись или используйте моно."
            case .unavailable: "Файл недоступен."
            }
        }
    }

    @concurrent static func readTheme(_ url: URL) async throws -> AudioTheme {
        try decodeTheme(read(url, limit: themeLimit))
    }

    static func decodeTheme(_ data: Data) throws -> AudioTheme {
        guard data.count <= themeLimit else { throw FileError.tooLarge }
        let theme = try JSONDecoder().decode(AudioTheme.self, from: data)
        try theme.validate()
        return theme
    }

    @concurrent static func replaceWAV(_ url: URL, asset: String, directory: URL) async throws {
        let data = try read(url, limit: wavLimit)
        guard data.starts(with: [82, 73, 70, 70]), data.dropFirst(8).starts(with: [87, 65, 86, 69]) else {
            throw FileError.invalidWAV
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: staging) }
        try data.write(to: staging)
        let file = try AVAudioFile(forReading: staging, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.fileFormat
        let channels = Int(file.processingFormat.channelCount)
        let length = file.length
        guard format.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM,
              (1 ... 2).contains(channels), format.sampleRate.isFinite, format.sampleRate > 0, length > 0
        else { throw FileError.invalidWAV }

        // The mixer limits decoded Float32 samples, not just bytes in the WAV container.
        guard length <= Int64(wavLimit / (channels * MemoryLayout<Float>.stride)) else {
            throw FileError.decodedWAVTooLarge
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else {
            throw FileError.invalidWAV
        }
        var left = length
        while left > 0 {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(left, 4096)))
            guard buffer.frameLength > 0 else { throw FileError.invalidWAV }
            left -= Int64(buffer.frameLength)
        }

        try Task.checkCancellation()
        try data.write(to: directory.appendingPathComponent(asset).appendingPathExtension("wav"), options: .atomic)
    }

    @concurrent static func removeWAV(asset: String, directory: URL) async throws {
        try Task.checkCancellation()
        try FileManager.default.removeItem(at: directory.appendingPathComponent(asset).appendingPathExtension("wav"))
    }

    private static func read(_ url: URL, limit: Int) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw FileError.unavailable
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }

        var data = Data()
        while let chunk = try file.read(upToCount: min(64 * 1024, limit + 1 - data.count)), !chunk.isEmpty {
            try Task.checkCancellation()
            data.append(chunk)
            guard data.count <= limit else { throw FileError.tooLarge }
        }

        return data
    }
}

struct AudioLabThemeDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let theme: AudioTheme

    init(theme: AudioTheme) {
        self.theme = theme
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw AudioLabFiles.FileError.unavailable }
        theme = try AudioLabFiles.decodeTheme(data)
    }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        try theme.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(theme)
        guard data.count <= AudioLabFiles.themeLimit else { throw AudioLabFiles.FileError.tooLarge }
        return FileWrapper(regularFileWithContents: data)
    }
}
