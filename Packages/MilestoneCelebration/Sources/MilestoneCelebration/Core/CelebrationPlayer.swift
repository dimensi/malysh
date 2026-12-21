import Foundation
import Observation

public enum CelebrationScene: String, CaseIterable, Codable, Sendable {
    case greeting, experience, summary, birthday

    public var duration: Double {
        switch self {
        case .greeting: 4
        case .experience: 8
        case .summary: 3
        case .birthday: 40
        }
    }
}

public enum CelebrationEffect: String, CaseIterable, Sendable {
    case fireworks, confetti, number, trumpets, bar, bottle, moon, diaper, explosion, hero, cake
}

@MainActor @Observable public final class CelebrationPlayer {
    public private(set) var scene: CelebrationScene
    public private(set) var time: Double = 0
    public private(set) var isPlaying = true
    public var speed: Double = 1 {
        didSet {
            guard speed != oldValue else { return }
            if let lastUptime {
                anchor = (lastUptime, time)
            }
            syncAudio(discontinuity: true)
        }
    }

    public var seed: UInt64 = 1
    public var intensity: Double = 1
    public var haptics = true {
        didSet {
            if !haptics {
                hapticPlayer.stop()
            }
        }
    }

    public var reduceMotion = false {
        didSet {
            if reduceMotion {
                applyReducedMotion()
            }
        }
    }

    public var systemReduceMotion = false {
        didSet {
            if systemReduceMotion {
                applyReducedMotion()
            }
        }
    }

    public var autoAdvance = false {
        didSet {
            if autoAdvance, !oldValue, effect == nil, scene == .greeting, time >= scene.duration {
                if isPlaying, let lastUptime {
                    anchor = (lastUptime, scene.duration)
                } else {
                    play()
                }
            }
            syncAudio()
        }
    }

    public var effect: CelebrationEffect? {
        didSet {
            if effect != oldValue {
                restart()
            }
        }
    }

    public var fps: Double = 0
    public var activeParticles = 0
    public var soundEnabled = false {
        didSet {
            guard soundEnabled != oldValue else { return }
            if let audioConfiguration, !audioConfiguration.manualPlayback {
                UserDefaults.standard.set(soundEnabled, forKey: audioConfiguration.preferenceKey)
            }
            if soundEnabled {
                audioDirector?.allowSoundAfterDisconnect()
            } else if hostSoundOverride {
                setHostSoundOverride(false)
            }
            syncAudio(discontinuity: true)
        }
    }

    public private(set) var activeVoices = 0
    public var audioLoop: ClosedRange<Double>? {
        didSet {
            if audioLoop != oldValue {
                syncAudio(discontinuity: true)
            }
        }
    }

    public var onSoundCue: (@MainActor (String) -> Void)?

    private var audioConfiguration: AudioConfiguration?
    private var preparedAudio: AudioRequest?
    private var hostSoundOverride = false
    private var audioPolicyRevision = 0
    @ObservationIgnored private var pendingSoundFeedback = false
    @ObservationIgnored private var audioDirector: AudioDirector?
    @ObservationIgnored private var audioInForeground = true
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var lastUptime: Double?
    @ObservationIgnored private var anchor = (uptime: 0.0, sceneTime: 0.0)
    @ObservationIgnored private let hapticPlayer = HapticPlayer()

    public init(scene: CelebrationScene = .greeting) {
        self.scene = scene
    }

    /// Configure the soundtrack before presenting this player in a celebration view.
    /// Manual playback starts muted and does not read or write the user's sound preference.
    public func configureAudio(
        theme: AudioTheme, provider: AudioAssetProvider, userID: String,
        defaultEnabled: Bool = false, managesSession: Bool = true, manualPlayback: Bool = false
    ) {
        let keepConsent = audioConfiguration?.manualPlayback == true && audioConfiguration?.userID == userID
        releaseAudio()
        hostSoundOverride = false
        let configuration = AudioConfiguration(
            theme: theme, provider: provider, userID: userID, managesSession: managesSession,
            manualPlayback: manualPlayback
        )
        audioConfiguration = configuration
        if manualPlayback {
            soundEnabled = keepConsent && soundEnabled
        } else {
            soundEnabled = UserDefaults.standard.object(forKey: configuration.preferenceKey) as? Bool ?? defaultEnabled
        }
    }

    func toggleHostSound() {
        guard showsSoundControl else { return }
        guard !soundEnabled else {
            soundEnabled = false
            return
        }

        setHostSoundOverride(true)
        soundEnabled = true
        pendingSoundFeedback = scene == .greeting || isFinished
    }

    private func setHostSoundOverride(_ enabled: Bool) {
        releaseAudio()
        hostSoundOverride = enabled
        audioPolicyRevision += 1
    }

    var showsSoundControl: Bool {
        audioConfiguration != nil && effect == nil
    }

    func audioRequest(for payload: MilestoneCelebrationPayload, reduced: Bool) -> AudioRequest? {
        guard let audioConfiguration, effect == nil else { return nil }

        return AudioRequest(
            configuration: audioConfiguration.id, policyRevision: audioPolicyRevision,
            manualPlayback: audioConfiguration.manualPlayback || hostSoundOverride,
            payload: payload, birthday: scene == .birthday,
            seed: seed, intensity: intensity, reduced: reduced
        )
    }

    func waitsForAudio(_ request: AudioRequest?) -> Bool {
        soundEnabled && !hostSoundOverride && request != nil && request != preparedAudio
    }

    func prepareAudio(_ request: AudioRequest?, foreground: Bool) async {
        guard !Task.isCancelled else { return }
        guard let request else {
            releaseAudio()
            return
        }
        guard let audioConfiguration, request.configuration == audioConfiguration.id,
              request.policyRevision == audioPolicyRevision,
              preparedAudio != request else { return }

        let playFeedback = pendingSoundFeedback && soundEnabled && foreground
        releaseAudio()
        let director = AudioDirector(
            managesSession: audioConfiguration.managesSession, manualPlayback: request.manualPlayback
        )
        audioDirector = director
        director.onHeadphonesDisconnected = { [weak self] in self?.soundEnabled = false }
        defer {
            if Task.isCancelled, audioDirector === director {
                releaseAudio()
            }
        }
        // A short cue acknowledges the tap even when no soundtrack event remains at this position.
        let theme = audioConfiguration.theme
        if playFeedback, let cue = theme.events[AudioEvent.balloonPop.rawValue], cue.enabled,
           !theme.muted.contains(cue.channel), theme.solo.isEmpty || theme.solo.contains(cue.channel),
           let asset = cue.assets.first
        {
            await director.audition(
                asset: asset, provider: audioConfiguration.provider,
                gain: cue.gain * theme.master * (theme.volumes[cue.channel.rawValue] ?? 1),
                pitch: cue.pitch
            )
            guard !Task.isCancelled, audioDirector === director else { return }
        }
        await director.prepare(
            timeline: AudioTimeline(
                payload: request.payload, birthday: request.birthday, seed: request.seed,
                intensity: request.intensity, reduced: request.reduced, silence: theme.silence
            ),
            theme: theme, provider: audioConfiguration.provider,
            warmUp: !hostSoundOverride && soundEnabled && isPlaying && speed == 1 && foreground
        )
        guard !Task.isCancelled, audioDirector === director else { return }

        preparedAudio = request
        // The display clock starts audio at the visual position once artwork and audio are ready.
        if !soundEnabled || !isPlaying || speed != 1 || !audioInForeground {
            syncAudio(discontinuity: true)
        }
    }

    func setAudioForeground(_ foreground: Bool) {
        guard audioInForeground != foreground else { return }
        audioInForeground = foreground
        if !foreground, hostSoundOverride, preparedAudio == nil {
            pendingSoundFeedback = false
            audioDirector?.stop()
        }
        if !foreground, !isActive, !isFinished {
            syncAudio(discontinuity: true)
        }
    }

    func releaseAudio() {
        pendingSoundFeedback = false
        audioDirector?.onHeadphonesDisconnected = nil
        audioDirector?.release()
        audioDirector = nil
        preparedAudio = nil
        activeVoices = 0
    }

    func endAudioPresentation() {
        if hostSoundOverride {
            setHostSoundOverride(false)
        } else {
            releaseAudio()
        }
        if audioConfiguration?.manualPlayback == true {
            soundEnabled = false
        }
    }

    public func play() {
        guard !isPlaying, !isFinished else { return }
        isPlaying = true
        lastUptime = nil
        syncAudio(discontinuity: true)
    }

    public func pause() {
        isPlaying = false
        lastUptime = nil
        hapticPlayer.stop()
        syncAudio(discontinuity: true)
    }

    public func restart() {
        seek(0)
        play()
    }

    public func start(_ scene: CelebrationScene) {
        start(scene, at: 0)
    }

    func start(_ scene: CelebrationScene, at time: Double) {
        self.scene = scene
        seek(time)
        play()
    }

    public func seek(_ time: Double) {
        self.time = min(max(time, 0), duration)
        if isFinished {
            isPlaying = false
        }
        lastUptime = nil
        hapticPlayer.stop()
        syncAudio(discontinuity: true)
    }

    public func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        lastUptime = nil
        fps = 0
        if !active {
            hapticPlayer.stop()
        }
        syncAudio(discontinuity: active || !isFinished)
    }

    public func tick(_ uptime: Double, days: Int) {
        guard isActive, isPlaying else { return }
        let previousUptime = lastUptime
        lastUptime = uptime
        guard let previousUptime else {
            anchor = (uptime, playbackTime)
            syncAudio()
            return
        }
        guard uptime > previousUptime else { return }

        let elapsed = uptime - previousUptime
        fps = 1 / elapsed
        guard speed > 0 else {
            syncAudio()
            return
        }

        let previousTime = playbackTime
        let nextTime = anchor.sceneTime + (uptime - anchor.uptime) * speed
        let end = duration
        let loop = playbackLoop
        let wraps = loop.map { nextTime >= $0.upperBound } ?? false
        let cue = CelebrationCue.crossed(
            scene: scene, effect: effect, from: previousTime, to: min(nextTime, loop?.upperBound ?? end), days: days
        )

        if let loop, wraps {
            let overflow = nextTime - loop.upperBound
            time = loop.lowerBound + overflow.truncatingRemainder(dividingBy: loop.upperBound - loop.lowerBound)
            anchor = (uptime, time)
        } else if effect == nil, nextTime >= end, scene == .experience || (scene == .greeting && autoAdvance) {
            let remainder = nextTime - end
            if scene == .greeting, remainder < CelebrationScene.experience.duration {
                scene = .experience
                time = remainder
            } else {
                time = min(
                    scene == .greeting ? remainder - CelebrationScene.experience.duration : remainder,
                    CelebrationScene.summary.duration
                )
                scene = .summary
            }
            anchor = (uptime, time)
        } else {
            time = min(nextTime, end)
        }

        if isFinished {
            isPlaying = false
            lastUptime = nil
        }
        syncAudio(discontinuity: wraps, effectsFrom: wraps ? loop?.lowerBound : nil)

        if let cue {
            if haptics, !prefersReducedMotion {
                hapticPlayer.play(cue)
            }
            if soundEnabled {
                onSoundCue?(cue.kind.rawValue)
            }
        }
    }

    private var playbackLoop: ClosedRange<Double>? {
        guard let audioLoop, audioLoop.lowerBound >= 0, audioLoop.upperBound <= duration,
              audioLoop.lowerBound < audioLoop.upperBound else { return nil }

        return audioLoop
    }

    private func syncAudio(discontinuity: Bool = false, effectsFrom: Double? = nil) {
        guard let audioDirector, let preparedAudio else { return }

        let offset: Double = switch scene {
        case .greeting, .birthday: 0
        case .experience: CelebrationScene.greeting.duration
        case .summary: CelebrationScene.greeting.duration + CelebrationScene.experience.duration
        }
        var limit = scene == .birthday ? CelebrationScene.birthday.duration
            : CelebrationScene.greeting.duration + CelebrationScene.experience.duration + CelebrationScene.summary
            .duration
        if waitsInGreeting {
            limit = scene.duration
        }
        if let playbackLoop {
            limit = min(limit, offset + playbackLoop.upperBound)
        }

        let position = min(offset + playbackTime, limit)
        let playing = soundEnabled && audioInForeground && isActive && isPlaying && effect == nil && speed == 1
            && position < limit
            && preparedAudio.birthday == (scene == .birthday)
        audioDirector.sync(
            time: position, playing: playing, speed: speed, until: limit, discontinuity: discontinuity,
            effectsFrom: effectsFrom.map { offset + $0 }
        )
        let voices = playing ? audioDirector.activeVoices : 0
        if activeVoices != voices {
            activeVoices = voices
        }
    }

    struct AudioRequest: Equatable {
        let configuration: UUID
        let policyRevision: Int
        let manualPlayback: Bool
        let payload: MilestoneCelebrationPayload
        let birthday: Bool
        let seed: UInt64
        let intensity: Double
        let reduced: Bool
    }

    private struct AudioConfiguration {
        let id = UUID()
        let theme: AudioTheme
        let provider: AudioAssetProvider
        let userID: String
        let managesSession: Bool
        let manualPlayback: Bool

        var preferenceKey: String {
            "MilestoneCelebration.soundEnabled.\(userID)"
        }
    }

    private var playbackTime: Double {
        scene == .greeting && effect == nil && autoAdvance ? min(time, scene.duration) : time
    }

    private var prefersReducedMotion: Bool {
        reduceMotion || systemReduceMotion
    }

    private var waitsInGreeting: Bool {
        effect == nil && scene == .greeting && !autoAdvance
    }

    private func applyReducedMotion() {
        if waitsInGreeting, time >= scene.duration {
            seek(scene.duration)
        } else {
            hapticPlayer.stop()
        }
    }

    private var isFinished: Bool {
        (effect != nil || waitsInGreeting || scene == .summary || scene == .birthday) && time >= duration
    }

    private var duration: Double {
        switch effect {
        case .cake: 6
        case .bar, .bottle, .moon, .diaper, .explosion, .hero: CelebrationScene.experience.duration
        case .fireworks, .confetti, .number, .trumpets: CelebrationScene.greeting.duration
        case nil: waitsInGreeting && !prefersReducedMotion ? 8 : scene.duration
        }
    }
}
