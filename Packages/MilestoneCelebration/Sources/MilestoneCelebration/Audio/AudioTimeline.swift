public enum AudioEvent: String, Codable, CaseIterable, Sendable {
    case celebrationAppeared, magicGather, trumpetsAppeared, balloonPop, balloonShimmer, fireworkBurst, subtitleAppeared
    case transitionStarted, progressAppeared, dayFilled, itemLaunched, itemCollected
    case energyCharging, energyCritical, preExplosionSilence, levelUpExplosion
    case heroRevealed, statisticsRevealed, rewardCompleted, postcardAppeared
    case yearIntro, firstWeekRevealed, monthRevealed, memoryTransition, circleAssembled
    case cakeAppeared, candleIgnited, candleExtinguished, birthdayFireworks, yearStatistics, finalMessage, yearOutro
}

public struct AudioCue: Codable, Sendable, Identifiable {
    public let id: String
    public let scene: CelebrationScene
    public let time: Double
    public let absoluteTime: Double
    public let duration: Double
    public let event: AudioEvent
    public let intensity: Double
    public let position: Double?
    public let variation: Int
    public let priority: Int
    public let visual: String
    public let haptic: String?
    public let day: Int?
    public let item: String?
}

/// Semantic cues on the nominal scene clock, independent of playback speed, frame rate and loaded assets.
public struct AudioTimeline: Sendable {
    public let cues: [AudioCue]
    public let duration: Double
    public let birthday: Bool

    public init(
        payload: MilestoneCelebrationPayload, birthday: Bool, seed: UInt64 = 1, intensity: Double = 1,
        reduced: Bool = false, silence: Double = 0.17
    ) {
        self.birthday = birthday
        duration = birthday ? CelebrationScene.birthday.duration : Self.summaryStart + CelebrationScene.summary.duration

        let theme = CelebrationTheme(kind: payload.kind, name: payload.babyName)
        var score = Score(level: Motion.unit(intensity * theme.intensity), reduced: reduced)
        if birthday {
            score.year()
        } else {
            score.greeting()
            score.experience(payload: payload, seed: seed, ascent: theme.ascent, silence: silence)
            score.summary()
        }
        cues = score.cues.sorted {
            if $0.absoluteTime != $1.absoluteTime {
                return $0.absoluteTime < $1.absoluteTime
            }
            if $0.priority != $1.priority {
                return $0.priority > $1.priority
            }
            return $0.id < $1.id
        }
    }

    private static let summaryStart = CelebrationScene.greeting.duration + CelebrationScene.experience.duration

    private struct Score {
        let level: Double
        let reduced: Bool
        var cues: [AudioCue] = []
        var scene: CelebrationScene = .greeting

        mutating func add(
            _ event: AudioEvent, _ time: Double, _ visual: String, duration: Double = 0,
            strength: Double = 1, position: Double? = nil, variation: Int = 0, priority: Int = 50,
            haptic: CelebrationCue.Kind? = nil, day: Int? = nil, item: ExperienceItem? = nil, ordinal: Int? = nil
        ) {
            let offset: Double = switch scene {
            case .greeting, .birthday: 0
            case .experience: CelebrationScene.greeting.duration
            case .summary: AudioTimeline.summaryStart
            }
            let id = "\(scene.rawValue).\(event.rawValue)"
                + ((day ?? ordinal).map { ".\($0)" } ?? "") + (item.map { ".\($0.rawValue)" } ?? "")
            cues.append(AudioCue(
                id: id, scene: scene, time: time, absoluteTime: offset + time, duration: duration,
                event: event, intensity: Motion.unit(level * strength), position: position,
                variation: variation, priority: priority, visual: visual,
                haptic: reduced ? nil : haptic?.rawValue, day: day, item: item?.rawValue
            ))
        }

        mutating func greeting() {
            scene = .greeting
            add(.celebrationAppeared, 0, "Greeting backdrop fades in", duration: 0.35, priority: 70)
            if !reduced, level > 0 {
                add(.magicGather, ParticleLayer.magicGatherStart, "Sparkles gather around the number",
                    strength: 0.55, position: 0.5, priority: 30)
            }
            add(.trumpetsAppeared, reduced ? 0.25 : 0.55, "Trumpets enter", duration: reduced ? 0.30 : 0.55)
            // The 1.02 s number haptic marks the near-peak settle impulse of the golden number,
            // where sin(lift * .pi) * (1 - lift) stretches it most.
            add(.balloonPop, reduced ? 0.08 : CelebrationCue.numberTime, reduced ? "Golden number fades in" :
                "Golden number overshoots", position: 0.5, priority: 80, haptic: .number)
            if !reduced {
                // The later shimmer cycles belong to the decorative hold, not the four-second sequence.
                add(.balloonShimmer, 1.45, "Shine crosses the golden number", duration: 0.75,
                    strength: 0.45, position: 0.5, priority: 30)
                fireworks(birthday: false, start: 0, end: scene.duration)
            }
            add(.subtitleAppeared, reduced ? 0.18 : 1.58, "Greeting subtitle fades in",
                duration: reduced ? 0.37 : 0.52, strength: 0.55)
        }

        mutating func experience(payload: MilestoneCelebrationPayload, seed: UInt64, ascent: Double, silence: Double) {
            scene = .experience
            add(.transitionStarted, 0, "Greeting crossfades to results", duration: reduced ? 0.35 : 0.8, priority: 70)
            add(.progressAppeared, 0.12, "Progress bar fades in", duration: 0.64, strength: 0.55)
            progress(payload: payload, seed: seed)

            let burst = ExperienceProgress.burst
            if !reduced, level > 0 {
                let charge = CelebrationCue.energyBuildTime
                let critical = CelebrationCue.energyCriticalTime
                let silenceDuration = min(max(silence, 0), burst - ExperienceProgress.full)
                add(.energyCharging, charge, "Filled track gathers energy", duration: critical - charge,
                    strength: 0.65, position: 1, priority: 70, haptic: .energyBuild)
                add(.energyCritical, critical, "Energy peaks at the end of the track",
                    duration: burst - critical, strength: 0.8, position: 1, priority: 80, haptic: .energyBuild)
                // The mixer only opens the silence window when the timeline contains a climax.
                if silenceDuration > 0 {
                    add(.preExplosionSilence, burst - silenceDuration, "Pause before the burst",
                        duration: silenceDuration, strength: 0, priority: 100)
                }
                add(.levelUpExplosion, burst, "Track bursts into fragments and a shock wave",
                    duration: ExperienceProgress.burstEnd - burst, position: 0.5, priority: 100, haptic: .explosion)
            }
            add(.heroRevealed, 6.55, "Hero illustration appears", duration: reduced ? 0.45 : min(ascent, 1.45),
                position: 0.5, priority: 80)
            let rows = ExperienceItem.allCases.filter { $0.value(in: ExperienceValues(payload.totals)) > 0 }.count
            if rows > 0 {
                add(.statisticsRevealed, reduced ? 0 : 7, reduced ? "Statistic cards fade in" :
                    "Statistic cards return after the burst",
                    duration: (reduced ? 0.34 : 0.52) + Double(rows - 1) * 0.15)
            }
        }

        mutating func progress(payload: MilestoneCelebrationPayload, seed: UInt64) {
            let total = payload.totalDays
            guard total > 0 else { return }

            let stride = CelebrationCue.accentStride(days: total)
            for day in 1 ... total {
                let impact = ExperienceProgress.arrival(after: day, total: total)
                let fraction = Double(day) / Double(total)
                let variation = Int((Double(day - 1) / Double(max(total - 1, 1)) * 10).rounded())
                let haptic: CelebrationCue.Kind? = if day == 1 {
                    .firstSegment
                } else {
                    day.isMultiple(of: stride) ? .accent : nil
                }
                add(.dayFilled, impact, "Progress fills another day", strength: 0.35 + 0.45 * fraction,
                    position: fraction, variation: variation, priority: haptic == nil ? 55 : 65, haptic: haptic,
                    day: day)

                guard !reduced, level > 0, day <= payload.daily.count else { continue }

                // The renderer reserves slots at launch. At impact, its active set still contains
                // exactly the surviving flights for this landing, even when the launch was clipped.
                let flights = ExperienceFlight.active(
                    payload: payload, time: impact, seed: seed, intensity: level, effect: nil
                )
                for flight in flights where flight.landing == fraction {
                    let launch = max(ExperienceProgress.fillStart, impact - ExperienceFlight.travel)
                    let strength = min(1, 0.4 + 0.3 * flight.weight)
                    add(.itemLaunched, launch, "Item enters on a curved trail", duration: impact - launch,
                        strength: strength, position: flight.side < 0 ? 0 : 1, variation: variation,
                        priority: 25, day: day, item: flight.item)
                    add(
                        .itemCollected,
                        impact,
                        "Item lands on the track in a spark",
                        duration: ExperienceFlight.impactTail,
                        strength: strength,
                        position: flight.landing,
                        variation: variation,
                        priority: 45,
                        day: day,
                        item: flight.item
                    )
                }
            }
        }

        mutating func summary() {
            scene = .summary
            add(.rewardCompleted, 0, "Hero and completed progress settle into the reward", priority: 90, haptic: .award)
            add(.postcardAppeared, 0, "Postcard action fades in", duration: 0.50, strength: 0.6)
        }

        mutating func year() {
            scene = .birthday
            let blend = BirthdayBeat.blendDuration(reduced: reduced)
            for (time, beat) in BirthdayBeat.sequence(reduced: reduced) {
                switch beat {
                case .intro:
                    add(.yearIntro, time, "First-year introduction", priority: 70)
                case .week:
                    add(.firstWeekRevealed, time, "First-week panel appears", duration: blend)
                case let .month(month):
                    let variation = Int((Double(month - 1) * 10 / 11).rounded())
                    add(.memoryTransition, time, "Previous memory crossfades out", duration: blend,
                        strength: 0.35, variation: variation, priority: 20, ordinal: month - 1)
                    add(.monthRevealed, time, "Month \(month) panel appears", duration: blend,
                        variation: variation, ordinal: month - 1)
                case .collect:
                    add(.circleAssembled, time, "Twelve memories form a constellation",
                        duration: reduced ? blend : BirthdayBeat.circleEnd - time, priority: 70)
                case .cake:
                    add(.cakeAppeared, time, "Birthday cake panel appears", duration: blend, priority: 70)
                case .stats:
                    add(.yearStatistics, time, "First-year statistics panel appears", duration: blend)
                case .finale:
                    add(.finalMessage, time, "Final birthday message appears", duration: blend, priority: 80)
                }
            }
            add(.candleIgnited, CelebrationCue.birthdayCandleIgniteTime, "Candle flame appears", duration: 0.18,
                strength: 0.65, position: 0.5, haptic: .candleIgnite)
            let candleOut = CelebrationCue.birthdayCandleOutTime
            add(.candleExtinguished, candleOut, "Candle flame goes out", strength: 0.45,
                position: 0.5, priority: 80, haptic: .candleOut)
            if !reduced {
                fireworks(birthday: true, start: candleOut, end: BirthdayBeat.finaleTime)
            }
            add(
                .yearOutro,
                BirthdayBeat.outroTime,
                "Final actions become available",
                duration: scene.duration - BirthdayBeat.outroTime,
                strength: 0.65
            )
            add(.postcardAppeared, BirthdayBeat.outroTime, "Birthday postcard action appears", strength: 0.6)
        }

        mutating func fireworks(birthday: Bool, start: Double, end: Double) {
            guard level > 0 else { return }

            for (index, emitter) in ParticleLayer.fireworkEmitters(birthday: birthday).enumerated() {
                let time = start + emitter.start
                add(birthday ? .birthdayFireworks : .fireworkBurst, time, "Firework fan emits a burst",
                    duration: min(emitter.duration, end - time), strength: 0.8,
                    position: emitter.x, variation: index, priority: 60, ordinal: index)
            }
        }
    }
}
