import Foundation

public enum AudioChannel: String, Codable, CaseIterable, Sendable {
    case music, ui, celebration, reward

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let channel = AudioChannel(rawValue: raw) ?? Self.migrated(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown audio channel")
        }
        self = channel
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    private static func migrated(_ raw: String) -> AudioChannel? {
        switch raw {
        case "ambience": .celebration
        case "sfx": .ui
        case "accents": .reward
        default: nil
        }
    }
}

public struct AudioMapping: Codable, Equatable, Sendable {
    public var assets: [String]
    public var channel: AudioChannel
    public var gain: Double
    public var pitch: Double
    public var offsetMS: Double
    public var enabled: Bool
    public var sourceOffset: Double?
    public var fadeIn: Double?
    public var fadeOut: Double?
    public var loop: Bool?
    public var loopCrossfade: Double?
    public var duration: Double?
    public var gainVariation: Double?
    public var pan: Double?
    public var panSpread: Double?
    public var minimumInterval: Double?
    public var accentEvery: Int?
    public var accentGain: Double?
    public var useSteps: Bool?
    public var ducksMusic: Bool?
    public var overlays: [AudioMapping]?

    public init(
        assets: [String] = [],
        channel: AudioChannel = .ui,
        gain: Double = 1,
        pitch: Double = 0,
        offsetMS: Double = 0,
        enabled: Bool = true,
        ducksMusic: Bool? = nil
    ) {
        self.assets = assets
        self.channel = channel
        self.gain = gain
        self.pitch = pitch
        self.offsetMS = offsetMS
        self.enabled = enabled
        self.ducksMusic = ducksMusic
    }
}

public struct AudioTrack: Codable, Equatable, Sendable {
    public var asset: String
    public var birthday: Bool
    public var gain: Double
    public var start: Double
    public var sourceOffset: Double?
    public var fadeIn: Double?
    public var fadeOut: Double?
    public var loop: Bool?
    public var loopCrossfade: Double?
    public var duration: Double?

    public init(asset: String, birthday: Bool, gain: Double = 1, start: Double = 0) {
        self.asset = asset
        self.birthday = birthday
        self.gain = gain
        self.start = start
    }
}

/// MIDI root transposition and a remapping of the eleven normalized progress steps.
public struct AudioSteps: Codable, Equatable, Sendable {
    public var sourceRoot: Int
    public var root: Int
    public var sequence: [Int]

    public init(sourceRoot: Int, root: Int, sequence: [Int] = Array(0 ... 10)) {
        self.sourceRoot = sourceRoot
        self.root = root
        self.sequence = sequence
    }
}

public struct AudioTheme: Codable, Equatable, Sendable {
    public var version = 1
    public var master = 1.0
    public var volumes = Dictionary(uniqueKeysWithValues: AudioChannel.allCases.map { ($0.rawValue, 1.0) })
    public var muted: Set<AudioChannel> = []
    public var solo: Set<AudioChannel> = []
    public var events: [String: AudioMapping] = [:]
    public var tracks: [AudioTrack] = []
    public var steps: AudioSteps?
    public var silence = 0.0
    public var maxVoices = 12
    public var duckGain = 0.62
    public var attack = 0.08
    public var release = 0.5

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case version, master, volumes, muted, solo, events, tracks, steps
        case silence, maxVoices, duckGain, attack, release
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        master = try values.decode(Double.self, forKey: .master)
        let rawVolumes = try values.decode([String: Double].self, forKey: .volumes)
        let legacy = rawVolumes.keys.contains(where: Self.isLegacyChannel)
        volumes = Self.migratedVolumes(rawVolumes)
        muted = try values.decode(Set<AudioChannel>.self, forKey: .muted)
        solo = try values.decode(Set<AudioChannel>.self, forKey: .solo)
        events = try values.decode([String: AudioMapping].self, forKey: .events).mapValues { mapping in
            var mapping = mapping
            if legacy {
                mapping.applyLegacyAccentDucking()
            }
            return mapping
        }
        tracks = try values.decode([AudioTrack].self, forKey: .tracks)
        steps = try values.decodeIfPresent(AudioSteps.self, forKey: .steps)
        silence = try values.decode(Double.self, forKey: .silence)
        maxVoices = try values.decode(Int.self, forKey: .maxVoices)
        duckGain = try values.decode(Double.self, forKey: .duckGain)
        attack = try values.decode(Double.self, forKey: .attack)
        release = try values.decode(Double.self, forKey: .release)
    }

    private static func isLegacyChannel(_ key: String) -> Bool {
        key == "ambience" || key == "sfx" || key == "accents"
    }

    private static func migratedVolumes(_ raw: [String: Double]) -> [String: Double] {
        var result = raw
        for (legacy, channel) in [("ambience", AudioChannel.celebration), ("sfx", .ui), ("accents", .reward)] {
            if let value = result.removeValue(forKey: legacy), result[channel.rawValue] == nil {
                result[channel.rawValue] = value
            }
        }
        return result
    }

    public var assetNames: Set<String> {
        Set(tracks.map(\.asset) + events.values.flatMap(\.assetNames))
    }

    public func validate() throws {
        guard version == 1 else { throw ValidationError(field: "version") }
        try Self.check(master, in: 0 ... 2, field: "master")
        try Self.check(silence, in: 0 ... 0.5, field: "silence")
        try Self.check(duckGain, in: 0 ... 1, field: "duckGain")
        try Self.check(attack, in: 0 ... 5, field: "attack")
        try Self.check(release, in: 0 ... 5, field: "release")
        guard (1 ... 64).contains(maxVoices) else { throw ValidationError(field: "maxVoices") }

        if let steps {
            guard (0 ... 103).contains(steps.sourceRoot), (0 ... 103).contains(steps.root),
                  abs(steps.root - steps.sourceRoot) <= 24,
                  steps.sequence.count == 11, steps.sequence.allSatisfy({ (0 ... 10).contains($0) })
            else { throw ValidationError(field: "steps") }
        }

        for (channel, volume) in volumes {
            guard AudioChannel(rawValue: channel) != nil else { throw ValidationError(field: "volumes.\(channel)") }
            try Self.check(volume, in: 0 ... 2, field: "volumes.\(channel)")
        }

        for (event, mapping) in events {
            guard AudioEvent(rawValue: event) != nil else { throw ValidationError(field: "events.\(event)") }
            try validate(mapping, field: "events.\(event)")
        }

        for (index, track) in tracks.enumerated() {
            let field = "tracks[\(index)]"
            try Self.checkName(track.asset, field: field)
            try Self.check(track.gain, in: 0 ... 2, field: "\(field).gain")
            try Self.check(track.start, in: 0 ... 120, field: "\(field).start")
            try Self.checkPlayback(
                sourceOffset: track.sourceOffset, fadeIn: track.fadeIn, fadeOut: track.fadeOut,
                crossfade: track.loopCrossfade, duration: track.duration, field: field
            )
        }
    }

    public struct ValidationError: LocalizedError, Equatable, Sendable {
        public let field: String
        public var errorDescription: String? {
            "Invalid audio theme field: \(field)"
        }
    }

    private func validate(_ mapping: AudioMapping, field: String) throws {
        for asset in mapping.assets {
            try Self.checkName(asset, field: "\(field).assets")
        }
        if mapping.useSteps == true, steps == nil || mapping.assets.count != 11 {
            throw ValidationError(field: "\(field).useSteps")
        }
        try Self.check(mapping.gain, in: 0 ... 2, field: "\(field).gain")
        try Self.check(mapping.pitch, in: -24 ... 24, field: "\(field).pitch")
        try Self.check(mapping.offsetMS, in: -5000 ... 5000, field: "\(field).offsetMS")
        try Self.check(mapping.gainVariation, in: 0 ... 1, field: "\(field).gainVariation")
        try Self.check(mapping.pan, in: -1 ... 1, field: "\(field).pan")
        try Self.check(mapping.panSpread, in: 0 ... 1, field: "\(field).panSpread")
        try Self.check(mapping.minimumInterval, in: 0 ... 5, field: "\(field).minimumInterval")
        try Self.check(mapping.accentGain, in: 0 ... 2, field: "\(field).accentGain")
        if let every = mapping.accentEvery, !(1 ... 128).contains(every) {
            throw ValidationError(field: "\(field).accentEvery")
        }
        try Self.checkPlayback(
            sourceOffset: mapping.sourceOffset, fadeIn: mapping.fadeIn, fadeOut: mapping.fadeOut,
            crossfade: mapping.loopCrossfade, duration: mapping.duration, field: field
        )
        for (index, overlay) in (mapping.overlays ?? []).enumerated() {
            try validate(overlay, field: "\(field).overlays[\(index)]")
        }
    }

    private static func checkPlayback(
        sourceOffset: Double?, fadeIn: Double?, fadeOut: Double?, crossfade: Double?, duration: Double?, field: String
    ) throws {
        try check(sourceOffset, in: 0 ... 120, field: "\(field).sourceOffset")
        try check(fadeIn, in: 0 ... 10, field: "\(field).fadeIn")
        try check(fadeOut, in: 0 ... 10, field: "\(field).fadeOut")
        try check(crossfade, in: 0 ... 5, field: "\(field).loopCrossfade")
        try check(duration, in: 0.001 ... 120, field: "\(field).duration")
    }

    private static func check(_ value: Double?, in range: ClosedRange<Double>, field: String) throws {
        if let value, !range.contains(value) {
            throw ValidationError(field: field)
        }
    }

    private static func checkName(_ name: String, field: String) throws {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard !name.isEmpty, name.unicodeScalars.allSatisfy(allowed.contains) else {
            throw ValidationError(field: field)
        }
    }
}

private extension AudioMapping {
    var assetNames: [String] {
        assets + (overlays ?? []).flatMap(\.assetNames)
    }

    mutating func applyLegacyAccentDucking() {
        if ducksMusic == nil, channel == .reward {
            ducksMusic = true
        }
        if let overlays {
            self.overlays = overlays.map { overlay in
                var overlay = overlay
                overlay.applyLegacyAccentDucking()
                return overlay
            }
        }
    }
}
