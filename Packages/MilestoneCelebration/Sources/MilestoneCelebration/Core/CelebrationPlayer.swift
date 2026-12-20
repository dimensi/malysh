import Observation

public enum CelebrationScene: String, CaseIterable {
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

public enum CelebrationEffect: String, CaseIterable {
    case fireworks, confetti, number, trumpets, bar, bottle, moon, diaper, explosion, hero, cake
}

@MainActor @Observable public final class CelebrationPlayer {
    public private(set) var scene: CelebrationScene
    public private(set) var time: Double = 0
    public private(set) var isPlaying = true
    public var speed: Double = 1 {
        didSet {
            if speed != oldValue, let lastUptime {
                anchor = (lastUptime, time)
            }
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
    public var soundEnabled = false
    public var onSoundCue: (@MainActor (String) -> Void)?

    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var lastUptime: Double?
    @ObservationIgnored private var anchor = (uptime: 0.0, sceneTime: 0.0)
    @ObservationIgnored private let hapticPlayer = HapticPlayer()

    public init(scene: CelebrationScene = .greeting) {
        self.scene = scene
    }

    public func play() {
        guard !isPlaying, !isFinished else { return }
        isPlaying = true
        lastUptime = nil
    }

    public func pause() {
        isPlaying = false
        lastUptime = nil
        hapticPlayer.stop()
    }

    public func restart() {
        seek(0)
        play()
    }

    public func start(_ scene: CelebrationScene) {
        self.scene = scene
        restart()
    }

    public func seek(_ time: Double) {
        self.time = min(max(time, 0), duration)
        if isFinished {
            isPlaying = false
        }
        lastUptime = nil
        hapticPlayer.stop()
    }

    public func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        lastUptime = nil
        fps = 0
        if !active {
            hapticPlayer.stop()
        }
    }

    public func tick(_ uptime: Double, days: Int) {
        guard isActive, isPlaying else { return }
        let previousUptime = lastUptime
        lastUptime = uptime
        guard let previousUptime else {
            anchor = (uptime, playbackTime)
            return
        }
        guard uptime > previousUptime else { return }

        let elapsed = uptime - previousUptime
        fps = 1 / elapsed
        guard speed > 0 else { return }

        let previousTime = playbackTime
        let nextTime = anchor.sceneTime + (uptime - anchor.uptime) * speed
        let end = duration
        let cue = CelebrationCue.crossed(
            scene: scene, effect: effect, from: previousTime, to: min(nextTime, end), days: days
        )

        if effect == nil, nextTime >= end, scene == .experience || (scene == .greeting && autoAdvance) {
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

        if let cue {
            if haptics, !prefersReducedMotion {
                hapticPlayer.play(cue)
            }
            if soundEnabled {
                onSoundCue?(cue.kind.rawValue)
            }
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
