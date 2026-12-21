import Foundation

struct AudioVoice: Sendable {
    let start: Double
    let end: Double
    let asset: String
    let sourceOffset: Double
    let rate: Double
    let gain: Double
    let pan: Double
    let fadeIn: Double
    let fadeOut: Double
    let loop: Bool
    let channel: AudioChannel
    let event: AudioEvent?
    let scene: CelebrationScene?
    let priority: Int
    /// Source seconds around each loop seam; zero leaves the seam unblended.
    let loopCrossfade: Double
    let ducksMusic: Bool

    init(
        start: Double, end: Double, asset: String, sourceOffset: Double, rate: Double, gain: Double,
        pan: Double, fadeIn: Double, fadeOut: Double, loop: Bool, channel: AudioChannel, event: AudioEvent?,
        scene: CelebrationScene? = nil, priority: Int, loopCrossfade: Double = 0, ducksMusic: Bool = false
    ) {
        self.start = start
        self.end = end
        self.asset = asset
        self.sourceOffset = sourceOffset
        self.rate = rate
        self.gain = gain
        self.pan = pan
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.loop = loop
        self.channel = channel
        self.event = event
        self.scene = scene
        self.priority = priority
        self.loopCrossfade = loopCrossfade
        self.ducksMusic = ducksMusic
    }

    fileprivate var poolPriority: Int {
        // Day notes carry the melody; give them precedence over both decorative item cues.
        event == .dayFilled ? priority + 26 : priority
    }
}

struct AudioPlan: Sendable {
    let voices: [AudioVoice]

    init(timeline: AudioTimeline, theme: AudioTheme, durations: [String: Double]) {
        func voice(
            asset: String, start: Double, sourceOffset: Double?, rate: Double, gain: Double,
            pan: Double, fadeIn: Double?, fadeOut: Double?, loop: Bool, loopCrossfade: Double?,
            duration: Double?, channel: AudioChannel, event: AudioEvent?, scene: CelebrationScene? = nil,
            priority: Int, ducksMusic: Bool = false
        ) -> AudioVoice? {
            guard !theme.muted.contains(channel), theme.solo.isEmpty || theme.solo.contains(channel),
                  let sourceDuration = durations[asset]
            else { return nil }

            let gain = gain * theme.master * (theme.volumes[channel.rawValue] ?? 1)
            let offset = sourceOffset ?? 0
            let sourceLength = sourceDuration - offset
            guard gain > 0, sourceLength > 0 else { return nil }

            let start = max(0, start)
            let length = min(duration ?? .infinity, loop ? .infinity : sourceLength / rate)
            let end = min(timeline.duration, start + length)
            guard end > start else { return nil }

            return AudioVoice(
                start: start, end: end, asset: asset, sourceOffset: offset, rate: rate, gain: gain,
                pan: min(1, max(-1, pan)), fadeIn: min(fadeIn ?? 0.005, end - start),
                fadeOut: min(fadeOut ?? 0.025, end - start), loop: loop, channel: channel,
                event: event, scene: scene, priority: priority,
                loopCrossfade: loop ? min(loopCrossfade ?? 0, sourceLength / 2) : 0,
                ducksMusic: ducksMusic
            )
        }

        var candidates = theme.tracks.filter { $0.birthday == timeline.birthday }.compactMap { track in
            voice(
                asset: track.asset, start: track.start, sourceOffset: track.sourceOffset, rate: 1, gain: track.gain,
                pan: 0, fadeIn: track.fadeIn, fadeOut: track.fadeOut, loop: track.loop == true,
                loopCrossfade: track.loopCrossfade, duration: track.duration, channel: .music, event: nil,
                priority: Int.max
            )
        }

        var lastStart: [String: Double] = [:]
        var counts: [String: Int] = [:]

        func add(_ mapping: AudioMapping, for cue: AudioCue, path: String) {
            guard mapping.enabled else { return }
            let start = cue.absoluteTime + mapping.offsetMS / 1000
            let count = counts[path, default: 0]
            counts[path] = count + 1
            if let previous = lastStart[path], start - previous < (mapping.minimumInterval ?? 0) {
                return
            }
            lastStart[path] = start

            if !mapping.assets.isEmpty {
                var index = max(0, cue.variation) % mapping.assets.count
                var pitch = mapping.pitch
                if mapping.useSteps == true, let steps = theme.steps {
                    index = steps.sequence[min(10, max(0, cue.variation))]
                    pitch += Double(steps.root - steps.sourceRoot)
                }

                let variation = Self.variation("\(cue.id)/\(path)")
                let accent = mapping.accentEvery.map { count % $0 == 0 } ?? false
                let gain = mapping.gain * cue.intensity * (1 + variation * (mapping.gainVariation ?? 0))
                    * (accent ? mapping.accentGain ?? 1 : 1)
                let position = cue.position.map { 2 * $0 - 1 } ?? variation
                let pan = (mapping.pan ?? 0) + position * (mapping.panSpread ?? 0)
                let loop = mapping.loop == true
                let duration = mapping.duration ?? (loop && cue.duration > 0 ? cue.duration : nil)

                if let candidate = voice(
                    asset: mapping.assets[index], start: start, sourceOffset: mapping.sourceOffset,
                    rate: pow(2.0, pitch / 12), gain: gain, pan: pan, fadeIn: mapping.fadeIn,
                    fadeOut: mapping.fadeOut, loop: loop, loopCrossfade: mapping.loopCrossfade,
                    duration: duration, channel: mapping.channel, event: cue.event, scene: cue.scene,
                    priority: cue.priority, ducksMusic: mapping.ducksMusic == true
                ) {
                    candidates.append(candidate)
                }
            }

            for (index, overlay) in (mapping.overlays ?? []).enumerated() {
                add(overlay, for: cue, path: "\(path)/\(index)")
            }
        }

        for cue in timeline.cues {
            let key = cue.event.rawValue
            if let mapping = theme.events[key] {
                add(mapping, for: cue, path: key)
            }
        }

        // Reserve higher-priority intervals first. A lower-priority tail cannot mask a later important cue.
        let ranked = candidates.indices.sorted { lhs, rhs in
            let a = candidates[lhs], b = candidates[rhs]
            if a.poolPriority != b.poolPriority {
                return a.poolPriority > b.poolPriority
            }
            if (a.event == .dayFilled) != (b.event == .dayFilled) {
                return a.event == .dayFilled
            }
            return (a.start, lhs) < (b.start, rhs)
        }

        var accepted: [Int] = []
        for index in ranked {
            let candidate = candidates[index]
            var boundaries: [(time: Double, change: Int)] = []
            for otherIndex in accepted {
                let other = candidates[otherIndex]
                if other.start < candidate.end, other.end > candidate.start {
                    boundaries.append((max(candidate.start, other.start), 1))
                    boundaries.append((min(candidate.end, other.end), -1))
                }
            }

            var overlap = 0
            let full = boundaries.sorted { ($0.time, $0.change) < ($1.time, $1.change) }.contains {
                overlap += $0.change
                return overlap >= theme.maxVoices
            }
            if !full {
                accepted.append(index)
            }
        }

        voices = accepted.sorted { (candidates[$0].start, $0) < (candidates[$1].start, $1) }.map { candidates[$0] }
    }

    private static func variation(_ key: String) -> Double {
        let hash = key.utf8.reduce(14_695_981_039_346_656_037 as UInt64) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        return 2 * Double(hash & 0xFFFF) / 65535 - 1
    }
}
