import AVFoundation
import Foundation

public struct AudioMixer: Sendable {
    private static let sampleRate = 48000.0
    private static let explosion = CelebrationScene.greeting.duration + ExperienceProgress.burst
    private static let duckStart = CelebrationScene.greeting.duration + ExperienceProgress.full
    private static let declick = 0.005
    private static let bankByteLimit = 96 * 1024 * 1024
    private static let limiterKnee = 0.80
    private static let limiterCeiling = 0.98

    public let duration: Double
    public let missingAssets: [String]

    let voices: [AudioVoice]
    private let bank: [String: Source]
    private let duckGain: Double
    private let attack: Double
    private let release: Double
    private let silenceStart: Double?
    private let birthday: Bool

    public var isEmpty: Bool {
        voices.isEmpty
    }

    var voiceCount: Int {
        voices.count
    }

    /// Voices that begin in the given frame range, used for diagnostic logging when a buffer renders.
    func voices(startingIn frames: Range<Int>) -> [AudioVoice] {
        guard !frames.isEmpty else { return [] }

        return voices.filter { voice in
            let startFrame = Int((voice.start * Self.sampleRate).rounded(.up))

            return frames.contains(startFrame)
        }
    }

    /// Resolves and decodes assets synchronously. Call off the main actor.
    public init(timeline: AudioTimeline, theme: AudioTheme, provider: AudioAssetProvider) throws {
        try theme.validate()
        var bank: [String: Source] = [:]
        var missing: [String] = []
        var remaining = Self.bankByteLimit
        for name in Self.requiredAssets(timeline: timeline, theme: theme).sorted() {
            let source: Source?
            do {
                source = try Source.load(name, provider: provider, remainingBytes: remaining)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                source = nil
            }
            guard let source else {
                missing.append(name)
                continue
            }
            bank[name] = source
            remaining -= source.byteCount
        }
        try Task.checkCancellation()

        let plan = AudioPlan(timeline: timeline, theme: theme, durations: bank.mapValues(\.duration))
        let hasClimax = !timeline.birthday && timeline.cues.contains { $0.event == .levelUpExplosion }
        self.init(
            duration: timeline.duration,
            voices: plan.voices,
            bank: bank,
            missingAssets: missing,
            duckGain: theme.duckGain,
            attack: theme.attack,
            release: theme.release,
            silenceStart: hasClimax && theme.silence > 0 ? Self.explosion - theme.silence : nil,
            birthday: timeline.birthday
        )
    }

    /// Resolves and decodes one asset synchronously. Call off the main actor.
    public static func audition(
        asset: String,
        provider: AudioAssetProvider,
        gain: Double,
        pitch: Double
    ) throws -> AudioMixer {
        guard gain.isFinite, gain >= 0, (-24 ... 24).contains(pitch) else {
            throw AuditionError.invalidGainOrPitch
        }
        guard let source = try Source.load(asset, provider: provider, remainingBytes: bankByteLimit) else {
            return AudioMixer(duration: 0, voices: [], bank: [:], missingAssets: [asset])
        }

        let rate = pow(2, pitch / 12)
        let duration = source.duration / rate
        let voice = AudioVoice(
            start: 0, end: duration, asset: asset, sourceOffset: 0, rate: rate,
            gain: gain, pan: 0, fadeIn: 0, fadeOut: 0, loop: false,
            channel: .ui, event: nil, priority: 0, loopCrossfade: 0
        )

        return AudioMixer(duration: duration, voices: [voice], bank: [asset: source], missingAssets: [])
    }

    private init(
        duration: Double,
        voices: [AudioVoice],
        bank: [String: Source],
        missingAssets: [String],
        duckGain: Double = 1,
        attack: Double = 0,
        release: Double = 0,
        silenceStart: Double? = nil,
        birthday: Bool = false
    ) {
        self.duration = duration
        self.voices = voices
        self.bank = bank
        self.missingAssets = missingAssets
        self.duckGain = duckGain
        self.attack = attack
        self.release = release
        self.silenceStart = silenceStart
        self.birthday = birthday
    }

    private static func requiredAssets(timeline: AudioTimeline, theme: AudioTheme) -> Set<String> {
        func audible(_ channel: AudioChannel) -> Bool {
            theme.master > 0 && (theme.volumes[channel.rawValue] ?? 1) > 0
                && !theme.muted.contains(channel) && (theme.solo.isEmpty || theme.solo.contains(channel))
        }

        var names = Set<String>()
        if audible(.music) {
            for track in theme.tracks where track.birthday == timeline.birthday && track.gain > 0
                && track.start < timeline.duration
            {
                names.insert(track.asset)
            }
        }

        func collect(_ mapping: AudioMapping, cue: AudioCue) {
            guard mapping.enabled else { return }
            if audible(mapping.channel), mapping.gain > 0, !mapping.assets.isEmpty,
               cue.absoluteTime + mapping.offsetMS / 1000 < timeline.duration
            {
                var index = max(0, cue.variation) % mapping.assets.count
                if mapping.useSteps == true, let steps = theme.steps {
                    index = steps.sequence[min(10, max(0, cue.variation))]
                }
                names.insert(mapping.assets[index])
            }
            for overlay in mapping.overlays ?? [] {
                collect(overlay, cue: cue)
            }
        }

        for cue in timeline.cues where cue.intensity > 0 {
            if let mapping = theme.events[cue.event.rawValue] {
                collect(mapping, cue: cue)
            }
        }

        return names
    }

    public func activeVoices(at time: Double, ignoreEffectsBefore: Double = 0) -> Int {
        guard time >= 0, time < duration else { return 0 }
        if let silenceStart, time >= silenceStart, time < Self.explosion {
            return 0
        }

        return voices.reduce(into: 0) { count, voice in
            if voice.start <= time, time < voice.end, includes(voice, ignoreEffectsBefore: ignoreEffectsBefore) {
                count += 1
            }
        }
    }

    @_optimize(speed)
    public func render(startFrame: Int, count: Int, ignoreEffectsBefore: Double = 0) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(max(1, count)))!
        buffer.frameLength = AVAudioFrameCount(count)
        let left = buffer.floatChannelData![0]
        let right = buffer.floatChannelData![1]
        left.update(repeating: 0, count: count)
        right.update(repeating: 0, count: count)

        let first = max(0, startFrame)
        let end = startFrame + count
        guard first < end, Double(first) / Self.sampleRate < duration, !isEmpty else { return buffer }
        let upper = frame(at: duration, clippedTo: first ..< end)
        let range = first ..< upper
        let music = voices.contains { $0.channel == .music && overlaps($0, frames: range) }
        let attenuation = music ? musicGain(frames: range, ignoreEffectsBefore: ignoreEffectsBefore) : []
        for voice in voices where includes(voice, ignoreEffectsBefore: ignoreEffectsBefore) {
            guard overlaps(voice, frames: range), let source = bank[voice.asset] else { continue }
            let begin = frame(at: voice.start, clippedTo: range)
            let finish = frame(at: voice.end, clippedTo: range)
            guard begin < finish else { continue }
            mix(source, voice: voice, frames: begin ..< finish, bufferStart: startFrame,
                duckStartFrame: first, attenuation: attenuation, left: left, right: right)
        }

        for frame in range {
            let index = frame - startFrame
            let time = Double(frame) / Self.sampleRate
            let gain = Float(silenceGain(at: time) * birthdayWishGain(at: time))
            var l = left[index].isFinite ? left[index] * gain : 0
            var r = right[index].isFinite ? right[index] * gain : 0
            // A shared, memoryless soft limiter keeps the result independent of block boundaries
            // and preserves the stereo image while preventing hard clipping.
            let magnitude = Double(max(abs(l), abs(r)))
            if magnitude > Self.limiterKnee {
                let span = Self.limiterCeiling - Self.limiterKnee
                let limited = Self.limiterKnee + span * tanh((magnitude - Self.limiterKnee) / span)
                let scale = Float(limited / magnitude)
                l *= scale
                r *= scale
            }
            left[index] = l
            right[index] = r
        }

        return buffer
    }

    /// Renders and writes synchronously. Call off the main actor.
    public func exportWAV(to url: URL) throws {
        try Task.checkCancellation()
        let frames = (duration * Self.sampleRate).rounded()
        // RIFF stores the data size in 32 bits, four bytes per stereo frame.
        guard frames >= 0, frames <= Double((UInt32.max - 36) / 4) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let total = Int(frames)
        let bytes = UInt32(total * 4)
        var header = Data("RIFF".utf8)
        func append(_ number: some FixedWidthInteger) {
            var littleEndian = number.littleEndian
            withUnsafeBytes(of: &littleEndian) { header.append(contentsOf: $0) }
        }
        append(bytes + 36)
        header.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)) // PCM format chunk size
        append(UInt16(1)) // linear PCM
        append(UInt16(2))
        append(UInt32(Self.sampleRate))
        append(UInt32(Self.sampleRate) * 4)
        append(UInt16(4))
        append(UInt16(16))
        header.append(contentsOf: "data".utf8)
        append(bytes)

        let staging = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: staging) }
        try header.write(to: staging)
        try writePCM(to: staging, total: total)
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: url)
        }
    }

    @_optimize(speed)
    private func writePCM(to staging: URL, total: Int) throws {
        let file = try FileHandle(forWritingTo: staging)
        defer { try? file.close() }
        try file.seekToEnd()
        var pcm = [Int16](repeating: 0, count: 8192)

        func quantize(_ sample: Float) -> Int16 {
            // Explicit, deterministic rounding without converter dither.
            Int16(min(32767, (sample * 32768).rounded())).littleEndian
        }

        for start in stride(from: 0, to: total, by: 4096) {
            try Task.checkCancellation()
            let count = min(4096, total - start)
            let buffer = render(startFrame: start, count: count)
            let channels = buffer.floatChannelData!
            for frame in 0 ..< count {
                pcm[2 * frame] = quantize(channels[0][frame])
                pcm[2 * frame + 1] = quantize(channels[1][frame])
            }
            try pcm.withUnsafeBytes { try file.write(contentsOf: Data($0.prefix(count * 4))) }
        }
    }

    private static var format: AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
    }

    private func frame(at time: Double, clippedTo range: Range<Int>) -> Int {
        Int(min(Double(range.upperBound), max(Double(range.lowerBound), (time * Self.sampleRate).rounded(.up))))
    }

    private func overlaps(_ voice: AudioVoice, frames: Range<Int>) -> Bool {
        voice.start * Self.sampleRate < Double(frames.upperBound)
            && voice.end * Self.sampleRate > Double(frames.lowerBound)
    }

    private func includes(_ voice: AudioVoice, ignoreEffectsBefore time: Double) -> Bool {
        voice.channel == .music || voice.channel == .celebration || voice.start >= time
    }

    @inline(__always)
    private func birthdayWishGain(at time: Double) -> Double {
        guard birthday else { return 1 }
        let fadeStart = BirthdayBeat.wishTime - 1.5
        let candleOut = CelebrationCue.birthdayCandleOutTime
        let resumeEnd = candleOut + 0.8
        if time < fadeStart {
            return 1
        }
        if time < BirthdayBeat.wishTime {
            return 1 - Motion.smooth(fadeStart, BirthdayBeat.wishTime, time)
        }
        if time < candleOut {
            return 0
        }
        if time < resumeEnd {
            return Motion.smooth(candleOut, resumeEnd, time)
        }
        return 1
    }

    @inline(__always)
    private func silenceGain(at time: Double) -> Double {
        guard let silenceStart, silenceStart < Self.explosion else { return 1 }
        if time < Self.explosion {
            return min(1, max(0, (silenceStart - time) / Self.declick))
        }

        return min(1, (time - Self.explosion) / Self.declick)
    }

    @_optimize(speed)
    private func musicGain(frames: Range<Int>, ignoreEffectsBefore: Double) -> [Float] {
        var gains = [Float](repeating: 1, count: frames.count)
        let depth = 1 - duckGain
        let fall = max(Self.declick, release)
        if let silenceStart {
            let rampEnd = max(silenceStart, Self.duckStart + Self.declick)
            let begin = frame(at: Self.duckStart, clippedTo: frames)
            let end = frame(at: Self.explosion + fall, clippedTo: frames)
            for frame in begin ..< end {
                let time = Double(frame) / Self.sampleRate
                let amount = time < Self.explosion
                    ? min(1, max(0, (time - Self.duckStart) / (rampEnd - Self.duckStart)))
                    : max(0, 1 - (time - Self.explosion) / fall)
                gains[frame - frames.lowerBound] = Float(1 - depth * amount)
            }
        }

        for voice in voices where voice.ducksMusic {
            guard includes(voice, ignoreEffectsBefore: ignoreEffectsBefore) else { continue }
            let begin = frame(at: voice.start, clippedTo: frames)
            let end = frame(at: voice.end + fall, clippedTo: frames)
            guard begin < end else { continue }
            let rise = max(Self.declick, attack)
            let peak = min(1, (voice.end - voice.start) / rise)
            for frame in begin ..< end {
                let time = Double(frame) / Self.sampleRate
                let amount = time < voice.end
                    ? min(1, max(0, (time - voice.start) / rise))
                    : peak * max(0, 1 - (time - voice.end) / fall)
                let index = frame - frames.lowerBound
                gains[index] = min(gains[index], Float(1 - depth * amount))
            }
        }

        return gains
    }

    @_optimize(speed)
    private func mix(
        _ source: Source,
        voice: AudioVoice,
        frames: Range<Int>,
        bufferStart: Int,
        duckStartFrame: Int,
        attenuation: [Float],
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>
    ) {
        let angle = (voice.pan + 1) * (.pi / 4)
        let leftGain = Float(voice.gain * cos(angle))
        let rightGain = Float(voice.gain * sin(angle))
        let edge = min(Self.declick, (voice.end - voice.start) / 2)
        let fadeIn = max(edge, voice.fadeIn)
        let fadeOut = max(edge, voice.fadeOut)
        let duck = voice.channel == .music
        let length = Double(source.left.count)
        let offset = voice.sourceOffset * source.rate
        let crossfade = min(voice.loopCrossfade * source.rate, (length - offset) / 2)
        let seam = length - crossfade
        let loopStart = offset + crossfade
        let period = length - loopStart

        source.left.withUnsafeBufferPointer { sourceLeft in
            (source.right ?? source.left).withUnsafeBufferPointer { sourceRight in
                attenuation.withUnsafeBufferPointer { duckGain in
                    for frame in frames {
                        let time = Double(frame) / Self.sampleRate
                        let elapsed = max(0, time - voice.start)
                        var position = offset + elapsed * voice.rate * source.rate
                        if voice.loop, position >= length {
                            position = loopStart + (position - length).truncatingRemainder(dividingBy: period)
                        }
                        guard position >= 0, position < length else { continue }
                        var l = Self.sample(sourceLeft, at: position)
                        var r = Self.sample(sourceRight, at: position)
                        if voice.loop, crossfade > 0, position >= seam {
                            let overlap = position - seam
                            let blend = Float(overlap / crossfade)
                            l += (Self.sample(sourceLeft, at: offset + overlap) - l) * blend
                            r += (Self.sample(sourceRight, at: offset + overlap) - r) * blend
                        }
                        let envelope = Float(min(1, elapsed / fadeIn, max(0, voice.end - time) / fadeOut))
                        let gain = duck ? envelope * duckGain[frame - duckStartFrame] : envelope
                        let index = frame - bufferStart
                        left[index] += l * leftGain * gain
                        right[index] += r * rightGain * gain
                    }
                }
            }
        }
    }

    @inline(__always)
    private static func sample(_ samples: UnsafeBufferPointer<Float>, at position: Double) -> Float {
        let a = Int(position)
        let b = min(a + 1, samples.count - 1)

        return samples[a] + (samples[b] - samples[a]) * Float(position - Double(a))
    }

    private enum AuditionError: Error {
        case invalidGainOrPitch
    }

    private struct Source: Sendable {
        let rate: Double
        let left: [Float]
        let right: [Float]?

        var duration: Double {
            Double(left.count) / rate
        }

        var byteCount: Int {
            (left.count + (right?.count ?? 0)) * MemoryLayout<Float>.stride
        }

        static func load(_ name: String, provider: AudioAssetProvider, remainingBytes: Int) throws -> Self? {
            try Task.checkCancellation()
            guard let url = provider.url(for: name), FileManager.default.fileExists(atPath: url.path) else {
                return nil
            }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            let limit = 32 * 1024 * 1024
            guard values.isRegularFile == true, let size = values.fileSize, size <= limit else {
                throw CocoaError(.fileReadCorruptFile)
            }

            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let format = file.processingFormat
            let channels = Int(format.channelCount)
            let length = file.length
            guard channels == 1 || channels == 2,
                  format.sampleRate.isFinite, format.sampleRate > 0,
                  length > 0, length <= Int64(limit / (channels * MemoryLayout<Float>.stride))
            else { throw CocoaError(.fileReadCorruptFile) }
            guard length <= Int64(remainingBytes / (channels * MemoryLayout<Float>.stride)) else {
                throw CocoaError(.fileReadTooLarge)
            }
            guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(length)) else {
                throw CocoaError(.fileReadCorruptFile)
            }

            try file.read(into: pcm)
            try Task.checkCancellation()
            guard pcm.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let data = pcm.floatChannelData!
            let count = Int(pcm.frameLength)
            let left = Array(UnsafeBufferPointer(start: data[0], count: count))
            let right = channels == 2 ? Array(UnsafeBufferPointer(start: data[1], count: count)) : nil

            return Self(rate: format.sampleRate, left: left, right: right)
        }
    }
}
