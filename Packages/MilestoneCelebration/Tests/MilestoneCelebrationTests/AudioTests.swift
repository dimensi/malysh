import AVFoundation
import Dispatch
import Foundation
@testable import MilestoneCelebration
import XCTest

final class AudioTests: XCTestCase {
    func testDayNotesFollowProgressAndResolveToTheSameLastStep() throws {
        for days in [7, 28, 29, 30, 31] {
            let timeline = AudioTimeline(payload: payload(days: days), birthday: false)
            let notes = timeline.cues.filter { $0.event == .dayFilled }
            XCTAssertEqual(notes.map(\.day), (1 ... days).map(Optional.some))
            XCTAssertEqual(Set(timeline.cues.map(\.id)).count, timeline.cues.count)
            XCTAssertEqual(notes.first?.variation, 0)
            XCTAssertEqual(notes.last?.variation, 10)
            XCTAssertEqual(notes.last?.position, 1)

            for (index, note) in notes.enumerated() {
                let day = index + 1
                XCTAssertEqual(note.scene, .experience)
                XCTAssertEqual(ExperienceProgress.days(at: note.time, total: days), Double(day), accuracy: 1e-8)
                XCTAssertEqual(note.absoluteTime, CelebrationScene.greeting.duration + note.time, accuracy: 1e-9)
                XCTAssertEqual(note.variation, Int((Double(index) / Double(days - 1) * 10).rounded()))
                let haptic = CelebrationCue.crossed(
                    scene: .experience, effect: nil, from: note.time - 1e-6, to: note.time + 1e-6, days: days
                )
                XCTAssertEqual(note.haptic, haptic?.kind.rawValue)
            }

            let last = try XCTUnwrap(notes.last)
            XCTAssertEqual(last.time, ExperienceProgress.full, accuracy: 1e-9)
        }
    }

    func testSeededAudioFlightsMatchVisibleLandingsAndLaunches() {
        let payload = payload(days: 31, dense: true)
        for seed: UInt64 in [1, 42] {
            let timeline = AudioTimeline(payload: payload, birthday: false, seed: seed, intensity: 4)
            let collisions = timeline.cues.filter { $0.event == .itemCollected }
            let launches = timeline.cues.filter { $0.event == .itemLaunched }
            XCTAssertFalse(collisions.isEmpty)
            XCTAssertEqual(launches.count, collisions.count)

            for day in 1 ... payload.totalDays {
                let impact = ExperienceProgress.arrival(after: day, total: payload.totalDays)
                let position = Double(day) / Double(payload.totalDays)
                let flights = ExperienceFlight.active(
                    payload: payload,
                    time: impact,
                    seed: seed,
                    intensity: 1,
                    effect: nil
                )
                .filter { $0.landing == position }
                let landings = collisions.filter { $0.day == day }
                let departures = launches.filter { $0.day == day }
                let items = flights.map(\.item.rawValue).sorted()
                XCTAssertEqual(landings.compactMap(\.item).sorted(), items)
                XCTAssertEqual(departures.compactMap(\.item).sorted(), items)
                for cue in landings {
                    XCTAssertEqual(cue.time, impact, accuracy: 1e-9)
                    XCTAssertEqual(cue.position, position)
                }
                for cue in departures {
                    XCTAssertEqual(
                        cue.time,
                        max(ExperienceProgress.fillStart, impact - ExperienceFlight.travel),
                        accuracy: 1e-9
                    )
                    XCTAssertEqual(cue.time + cue.duration, impact, accuracy: 1e-9)
                }
            }
        }
    }

    func testYearRevealsAndCandleUseTheBirthdaySceneClock() throws {
        for reduced in [false, true] {
            let timeline = AudioTimeline(payload: payload(days: 31), birthday: true, reduced: reduced)
            let monthTimes: [Double] = BirthdayBeat.sequence(reduced: reduced).compactMap { time, beat in
                if case .month = beat {
                    return time
                }

                return nil
            }
            let reveals = timeline.cues.filter { $0.event == .monthRevealed }
            XCTAssertEqual(reveals.count, reduced ? 0 : 12)
            if reduced {
                XCTAssertFalse(timeline.cues.contains { $0.event == .memoryTransition })
            }
            XCTAssertEqual(reveals.map(\.absoluteTime), monthTimes)
            XCTAssertTrue(timeline.cues.allSatisfy { $0.scene == .birthday && $0.time == $0.absoluteTime })
            XCTAssertEqual(Set(timeline.cues.map(\.id)).count, timeline.cues.count)
            XCTAssertEqual(timeline.duration, CelebrationScene.birthday.duration)
            XCTAssertEqual(timeline.duration, 50)

            let candle = try XCTUnwrap(timeline.cues.first { $0.event == .candleExtinguished })
            XCTAssertEqual(candle.time, CelebrationCue.birthdayCandleOutTime)
            XCTAssertGreaterThan(candle.time, BirthdayBeat.wishTime)
            XCTAssertGreaterThan(BirthdayBeat.finaleTime, candle.time)
            XCTAssertEqual(candle.haptic, reduced ? nil : CelebrationCue.Kind.candleOut.rawValue)
            let firstCake = try XCTUnwrap(timeline.cues.first { $0.event == .cakeAppeared })
            XCTAssertEqual(firstCake.time, BirthdayBeat.cakeTime)
            let finale = try XCTUnwrap(timeline.cues.first { $0.event == .finalMessage })
            XCTAssertEqual(finale.time, BirthdayBeat.finaleTime)
            let outro = try XCTUnwrap(timeline.cues.first { $0.event == .yearOutro })
            XCTAssertEqual(outro.time, BirthdayBeat.outroTime)
        }
    }

    func testBirthdayMixFadesBeforeWishAndKeepsFinalFiftySeconds() throws {
        try withAudioDirectory { directory in
            let frames = Int(50 * 48000)
            try writeWAV("score", in: directory, frames: frames) { _ in 0.25 }
            let timeline = AudioTimeline(payload: payload(days: 31), birthday: true)
            var theme = AudioTheme()
            theme.tracks = [AudioTrack(asset: "score", birthday: true)]
            let mixer = try AudioMixer(
                timeline: timeline, theme: theme, provider: AudioAssetProvider(directory: directory)
            )
            XCTAssertEqual(mixer.duration, 50)
            let before = samples(mixer.render(startFrame: frame(35), count: 1))[0]
            let fading = samples(mixer.render(startFrame: frame(36), count: 1))[0]
            let wish = samples(mixer.render(startFrame: frame(BirthdayBeat.wishTime + 0.1), count: 1))[0]
            let after = samples(mixer.render(startFrame: frame(41), count: 1))[0]
            let end = samples(mixer.render(startFrame: frame(49.8), count: 1))[0]
            XCTAssertGreaterThan(before, 0.1)
            XCTAssertGreaterThan(before, fading)
            XCTAssertEqual(wish, 0, accuracy: 1e-6)
            XCTAssertGreaterThan(after, 0.1)
            XCTAssertGreaterThan(end, 0)
        }
    }

    func testSplitBuffersKeepFXWithinTheirScheduledInterval() throws {
        try withAudioDirectory { directory in
            try writeWAV("pulse", in: directory, frames: 2400) { _ in 0.5 }
            let timeline = AudioTimeline(payload: payload(), birthday: false)
            var theme = AudioTheme()
            theme.events[AudioEvent.celebrationAppeared.rawValue] = AudioMapping(assets: ["pulse"], offsetMS: 25)
            let mixer = try AudioMixer(
                timeline: timeline,
                theme: theme,
                provider: AudioAssetProvider(directory: directory)
            )
            let whole = mixer.render(startFrame: 1000, count: 3000)
            let splits = [1000, 1200, 2107, 3600, 4000]
            let chunks = zip(splits, splits.dropFirst()).map { start, end in
                mixer.render(startFrame: start, count: end - start)
            }

            XCTAssertEqual(whole.format.sampleRate, 48000)
            XCTAssertEqual(whole.format.channelCount, 2)
            for channel in 0 ..< 2 {
                let output = samples(whole, channel: channel)
                XCTAssertEqual(chunks.flatMap { samples($0, channel: channel) }, output)
                XCTAssertTrue(output.prefix(200).allSatisfy { $0 == 0 })
                XCTAssertGreaterThan(output[1000], 0.1)
                XCTAssertTrue(output.suffix(400).allSatisfy { $0 == 0 })
            }
        }
    }

    func testSeekingSkipsPastFXButKeepsExactMusicPositionAndFiniteBoundaries() throws {
        try withAudioDirectory { directory in
            // Linear PCM slope makes even a one-frame phase error observable.
            try writeWAV("score", in: directory, frames: 24000) { Float($0) / 32768 }
            try writeWAV("pulse", in: directory, frames: 24000) { _ in 0.5 }
            let timeline = AudioTimeline(payload: payload(), birthday: false)
            var theme = AudioTheme()
            var track = AudioTrack(asset: "score", birthday: false, start: 0.125)
            track.sourceOffset = 0.125
            theme.tracks = [track]
            theme.events[AudioEvent.celebrationAppeared.rawValue] = AudioMapping(assets: ["pulse"])
            let mixer = try AudioMixer(
                timeline: timeline,
                theme: theme,
                provider: AudioAssetProvider(directory: directory)
            )
            let beforeSeek = samples(mixer.render(startFrame: 12000, count: 3))
            let sought = samples(mixer.render(startFrame: 12000, count: 3, ignoreEffectsBefore: 0.25))
            for (index, sample) in sought.enumerated() {
                XCTAssertEqual(sample, Float(12000 + index) / 32768 * Float(0.5.squareRoot()), accuracy: 1e-6)
                XCTAssertGreaterThan(beforeSeek[index], sample)
            }

            XCTAssertEqual(mixer.activeVoices(at: 0.25), 2)
            XCTAssertEqual(mixer.activeVoices(at: 0.25, ignoreEffectsBefore: 0.25), 1)
            XCTAssertEqual(mixer.activeVoices(at: 0.5.nextDown), 2)
            XCTAssertEqual(mixer.activeVoices(at: 0.5.nextDown, ignoreEffectsBefore: 0.25), 1)
            XCTAssertEqual(mixer.activeVoices(at: 0.5, ignoreEffectsBefore: 0.25), 0)
            for start in [-4, 24000, frame(timeline.duration) - 1] {
                let outside = samples(mixer.render(startFrame: start, count: 4))
                XCTAssertEqual(outside, [0, 0, 0, 0])
            }
        }
    }

    func testDuckingRampsIntoSilenceAndRecoversAfterExplosion() throws {
        try withAudioDirectory { directory in
            try writeWAV("score", in: directory, frames: 4800) { _ in 0.5 }
            let timeline = AudioTimeline(payload: payload(), birthday: false, silence: 0.17)
            var theme = AudioTheme()
            theme.silence = 0.17
            var track = AudioTrack(asset: "score", birthday: false)
            track.loop = true
            theme.tracks = [track]
            theme.duckGain = 0.25
            theme.release = 0.4
            let mixer = try AudioMixer(
                timeline: timeline,
                theme: theme,
                provider: AudioAssetProvider(directory: directory)
            )
            let burst = try XCTUnwrap(timeline.cues.first { $0.event == .levelUpExplosion }).absoluteTime
            let gap = try XCTUnwrap(timeline.cues.first { $0.event == .preExplosionSilence })
            let levels = [burst - 0.6, burst - 0.35, gap.absoluteTime + gap.duration / 2, burst + 0.1, burst + 0.5]
                .map { samples(mixer.render(startFrame: frame($0), count: 1))[0] }

            XCTAssertGreaterThan(levels[0], 0.2)
            XCTAssertGreaterThan(levels[1], 0)
            XCTAssertLessThan(levels[1], levels[0])
            XCTAssertEqual(levels[2], 0)
            XCTAssertGreaterThan(levels[3], 0)
            XCTAssertLessThan(levels[3], levels[4])
            XCTAssertEqual(levels[4], levels[0], accuracy: 1e-6)

            let end = samples(mixer.render(startFrame: frame(timeline.duration) - 2, count: 4))
            XCTAssertTrue(end.prefix(2).allSatisfy { $0.isFinite && $0 > 0 })
            XCTAssertEqual(Array(end.suffix(2)), [0, 0])
        }
    }

    func testVoiceLimitReservesPriorityAndOverlappingVoicesDoNotClipPastUnity() throws {
        try withAudioDirectory { directory in
            try writeWAV("pulse", in: directory, frames: 12000) { _ in 0.875 }
            let timeline = AudioTimeline(payload: payload(), birthday: false)
            let high = try XCTUnwrap(timeline.cues.first { $0.event == .balloonPop })
            let overlap = high.absoluteTime + 0.05
            var theme = AudioTheme()
            theme.events[AudioEvent.celebrationAppeared.rawValue] = AudioMapping(
                assets: ["pulse"], gain: 2, offsetMS: (high.absoluteTime - 0.1) * 1000
            )
            theme.events[high.event.rawValue] = AudioMapping(assets: ["pulse"], gain: 2)
            theme.maxVoices = 1
            let plan = AudioPlan(timeline: timeline, theme: theme, durations: ["pulse": 0.25])
            XCTAssertEqual(plan.voices.filter { $0.start <= overlap && overlap < $0.end }.map(\.event), [high.event])

            let provider = AudioAssetProvider(directory: directory)
            let capped = try AudioMixer(timeline: timeline, theme: theme, provider: provider)
            XCTAssertEqual(capped.activeVoices(at: overlap), 1)
            theme.maxVoices = 2
            let layered = try AudioMixer(timeline: timeline, theme: theme, provider: provider)
            XCTAssertEqual(layered.activeVoices(at: overlap), 2)
            let buffer = layered.render(startFrame: frame(overlap), count: 8)
            for channel in 0 ..< 2 {
                let output = samples(buffer, channel: channel)
                XCTAssertTrue(output.allSatisfy { $0.isFinite && abs($0) < 1 })
                XCTAssertGreaterThan(try XCTUnwrap(output.max()), 0.95)
                XCTAssertLessThanOrEqual(try XCTUnwrap(output.max()), 0.98)
            }
        }
    }

    func testReplacementThemeAppliesMuteAndSoloWithoutReusingMissingAssets() throws {
        try withAudioDirectory { directory in
            try writeWAV("score", in: directory, frames: 4800) { _ in 0.25 }
            try writeWAV("pulse", in: directory, frames: 4800) { _ in -0.5 }
            let timeline = AudioTimeline(payload: payload(), birthday: false)
            let provider = AudioAssetProvider(directory: directory)
            var theme = AudioTheme()
            theme.tracks = [AudioTrack(asset: "score", birthday: false)]
            theme.events[AudioEvent.celebrationAppeared.rawValue] = AudioMapping(assets: ["pulse"])
            theme.solo = [.ui]
            let effects = try AudioMixer(timeline: timeline, theme: theme, provider: provider)
            XCTAssertLessThan(samples(effects.render(startFrame: 1200, count: 1))[0], -0.1)

            theme.solo = []
            theme.muted = [.ui]
            let music = try AudioMixer(timeline: timeline, theme: theme, provider: provider)
            XCTAssertGreaterThan(samples(music.render(startFrame: 1200, count: 1))[0], 0.1)

            theme.muted = []
            theme.solo = [.ui]
            theme.events[AudioEvent.celebrationAppeared.rawValue] = AudioMapping(assets: ["missing"])
            let missing = try AudioMixer(timeline: timeline, theme: theme, provider: provider)
            XCTAssertEqual(missing.missingAssets, ["missing"])
            XCTAssertEqual(samples(missing.render(startFrame: 1200, count: 1)), [0])

            try Data("not a WAV".utf8).write(to: directory.appendingPathComponent("broken.wav"))
            theme.solo = []
            theme.tracks.append(AudioTrack(asset: "broken", birthday: false))
            let partial = try AudioMixer(timeline: timeline, theme: theme, provider: provider)
            XCTAssertEqual(partial.missingAssets, ["broken", "missing"])
            XCTAssertEqual(partial.activeVoices(at: 0.025), 1)
            XCTAssertEqual(samples(partial.render(startFrame: 1200, count: 1)),
                           samples(music.render(startFrame: 1200, count: 1)))
        }
    }

    func testTransportTimelineUsesPresentationTimestampInsteadOfCallbackTime() {
        // A UI frame presented at 100.0 can be handled 0.08 s late while audio is already at 100.1.
        let expected = AudioTransportClock.expectedTimeline(time: 5, transportUptime: 100, queueUptime: 100.1)
        XCTAssertEqual(expected, 5.1, accuracy: 1e-9)
        // The former callback-time reference produced 5.02 and looked like 80 ms of drift.
        let previous = 5 + (100.1 - 100.08)
        XCTAssertEqual(expected - previous, 0.08, accuracy: 1e-9)
        XCTAssertFalse(AudioTransportClock.exceedsDriftTolerance(0.08, tolerance: 0.2))
        XCTAssertTrue(AudioTransportClock.exceedsDriftTolerance(0.25, tolerance: 0.2))
    }

    func testDuckFlagAttenuatesMusicSmoothlyOnlyForMarkedAccents() throws {
        try withAudioDirectory { directory in
            try writeWAV("score", in: directory, frames: 48000) { _ in 0.5 }
            try writeWAV("silent", in: directory, frames: 4800) { _ in 0 }
            let timeline = AudioTimeline(payload: payload(), birthday: false, silence: 0)
            let accent = try XCTUnwrap(timeline.cues.first { $0.event == .heroRevealed })
            let provider = AudioAssetProvider(directory: directory)

            func makeMixer(ducksMusic: Bool) throws -> AudioMixer {
                var theme = AudioTheme()
                var track = AudioTrack(asset: "score", birthday: false, start: 0)
                track.loop = true
                theme.tracks = [track]
                theme.duckGain = 0.5
                theme.attack = 0.05
                theme.release = 0.3
                var mapping = AudioMapping(assets: ["silent"], channel: .reward, ducksMusic: ducksMusic)
                mapping.duration = 0.5
                theme.events[accent.event.rawValue] = mapping

                return try AudioMixer(timeline: timeline, theme: theme, provider: provider)
            }

            func sample(_ mixer: AudioMixer, at time: Double) -> Float {
                samples(mixer.render(startFrame: frame(time), count: 1))[0]
            }

            let before = accent.absoluteTime - 0.2
            let during = accent.absoluteTime + 0.05
            let after = accent.absoluteTime + 0.5
            let marked = try makeMixer(ducksMusic: true)
            let plain = try makeMixer(ducksMusic: false)
            let reference = sample(plain, at: before)
            XCTAssertEqual(sample(plain, at: during), reference, accuracy: 1e-5)
            XCTAssertEqual(sample(marked, at: before), reference, accuracy: 1e-5)
            XCTAssertLessThan(sample(marked, at: during), reference * 0.6)
            XCTAssertGreaterThan(sample(marked, at: during), 0)
            XCTAssertEqual(sample(marked, at: after), reference, accuracy: 1e-5)
        }
    }

    func testBundledThemePreservesGreetingBalanceAndAvoidsDropouts() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = root.appending(path: "Examples/MilestoneDemo/MilestoneAudio", directoryHint: .isDirectory)
        let data = try Data(contentsOf: directory.appending(path: "theme.json"))
        let theme = try JSONDecoder().decode(AudioTheme.self, from: data)
        try theme.validate()
        XCTAssertEqual(Set(AudioChannel.allCases), [.music, .ui, .celebration, .reward])
        XCTAssertEqual(theme.silence, 0)
        XCTAssertEqual(theme.events["itemLaunched"]?.enabled, false)
        XCTAssertEqual(theme.events["rewardCompleted"]?.enabled, false)
        XCTAssertGreaterThanOrEqual(theme.events["dayFilled"]?.minimumInterval ?? 0, 0.2)
        XCTAssertEqual(theme.events["levelUpExplosion"]?.ducksMusic, true)
        XCTAssertEqual(theme.events["levelUpExplosion"]?.overlays?.isEmpty ?? true, true)
        XCTAssertEqual(theme.events["heroRevealed"]?.assets, ["welcome"])
        XCTAssertEqual(theme.events["heroRevealed"]?.ducksMusic, true)

        let provider = AudioAssetProvider(directory: directory)
        for days in [7, 31] {
            let payload = payload(days: days, dense: true)
            let timeline = AudioTimeline(payload: payload, birthday: false, silence: theme.silence)
            XCTAssertFalse(timeline.cues.contains { $0.event == .preExplosionSilence })
            let mixer = try AudioMixer(timeline: timeline, theme: theme, provider: provider)
            XCTAssertTrue(mixer.missingAssets.isEmpty)
            XCTAssertEqual(mixer.voices.filter { $0.event == .itemLaunched }.count, 0)
            let dayNotes = mixer.voices.filter { $0.event == .dayFilled }
            XCTAssertGreaterThan(dayNotes.count, 0)
            if days > 7 {
                XCTAssertLessThan(dayNotes.count, days)
            }
            let welcomeAccents = mixer.voices.filter { $0.asset == "welcome" && $0.scene == .experience }
            XCTAssertEqual(welcomeAccents.count, 1)
            XCTAssertEqual(welcomeAccents.first?.scene, .experience)

            let whole = mixer.render(startFrame: 0, count: frame(timeline.duration))
            let left = samples(whole)
            let right = samples(whole, channel: 1)
            let greetingPeak = (0 ..< frame(4)).map { max(abs(left[$0]), abs(right[$0])) }.max() ?? 0
            XCTAssertGreaterThan(greetingPeak, 0.05)
            if days == 31 {
                XCTAssertLessThan(greetingPeak, 0.4)
            }
            // Music must stay continuously audible through experience and summary.
            for start in stride(from: 4.1, to: 14.5, by: 0.1) {
                let begin = frame(start)
                let end = frame(start + 0.1)
                let window = (begin ..< end).map { max(abs(left[$0]), abs(right[$0])) }.max() ?? 0
                XCTAssertGreaterThan(window, 0.0005, "silent audio window at \(start)s")
            }
            // The softened celebration must not recreate the old transient spike.
            let experiencePeak = (frame(4) ..< frame(12)).map { max(abs(left[$0]), abs(right[$0])) }.max() ?? 0
            XCTAssertLessThan(experiencePeak, 0.3)
        }
    }

    func testLegacyChannelThemesKeepVolumesAndAccentDucking() throws {
        let json = """
        {"version":1,"master":1,"volumes":{"music":1,"ambience":0.78,"sfx":0.92,"accents":0.92},"muted":["sfx"],"solo":["ambience"],"events":{"levelUpExplosion":{"assets":[],"channel":"accents","gain":1,"pitch":0,"offsetMS":0,"enabled":true,"overlays":[{"assets":[],"channel":"accents","gain":0.5,"pitch":0,"offsetMS":0,"enabled":true}]},"cakeAppeared":{"assets":[],"channel":"sfx","gain":1,"pitch":0,"offsetMS":0,"enabled":true}},"tracks":[],"silence":0.17,"maxVoices":12,"duckGain":0.45,"attack":0.04,"release":0.35}
        """
        let theme = try JSONDecoder().decode(AudioTheme.self, from: Data(json.utf8))
        XCTAssertNoThrow(try theme.validate())
        XCTAssertEqual(theme.volumes, ["music": 1, "ui": 0.92, "celebration": 0.78, "reward": 0.92])
        XCTAssertEqual(theme.muted, [.ui])
        XCTAssertEqual(theme.solo, [.celebration])
        XCTAssertEqual(theme.events["levelUpExplosion"]?.channel, .reward)
        XCTAssertEqual(theme.events["levelUpExplosion"]?.ducksMusic, true)
        XCTAssertEqual(theme.events["levelUpExplosion"]?.overlays?.first?.channel, .reward)
        XCTAssertEqual(theme.events["levelUpExplosion"]?.overlays?.first?.ducksMusic, true)
        XCTAssertEqual(theme.events["cakeAppeared"]?.channel, .ui)
        XCTAssertNil(theme.events["cakeAppeared"]?.ducksMusic)
        let reopened = try JSONDecoder().decode(AudioTheme.self, from: JSONEncoder().encode(theme))
        XCTAssertEqual(reopened, theme)
        let sparseJSON = """
        {"version":1,"master":1,"volumes":{"music":1},"muted":[],"solo":[],"events":{"levelUpExplosion":{"assets":[],"channel":"accents","gain":1,"pitch":0,"offsetMS":0,"enabled":true}},"tracks":[],"silence":0,"maxVoices":12,"duckGain":0.62,"attack":0.08,"release":0.5}
        """
        let sparse = try JSONDecoder().decode(AudioTheme.self, from: Data(sparseJSON.utf8))
        XCTAssertNoThrow(try sparse.validate())
        XCTAssertEqual(sparse.volumes, ["music": 1])
        XCTAssertEqual(sparse.events["levelUpExplosion"]?.channel, .reward)
        XCTAssertEqual(sparse.events["levelUpExplosion"]?.ducksMusic, true)
    }

    @MainActor
    func testLoopCarriesRemainderRestartResetsAndMuteIsPerUser() {
        let users = [UUID().uuidString, UUID().uuidString]
        defer {
            for user in users {
                UserDefaults.standard.removeObject(forKey: "MilestoneCelebration.soundEnabled.\(user)")
            }
        }
        let provider = AudioAssetProvider { _ in nil }
        let player = CelebrationPlayer()
        player.haptics = false
        player.configureAudio(
            theme: AudioTheme(),
            provider: provider,
            userID: users[0],
            defaultEnabled: true,
            managesSession: false
        )
        XCTAssertTrue(player.soundEnabled)
        player.soundEnabled = false
        player.configureAudio(
            theme: AudioTheme(),
            provider: provider,
            userID: users[1],
            defaultEnabled: true,
            managesSession: false
        )
        XCTAssertTrue(player.soundEnabled)

        player.audioLoop = 1 ... 2
        player.seek(1.75)
        player.tick(10, days: 7)
        player.tick(10.5, days: 7)
        XCTAssertEqual(player.time, 1.25, accuracy: 1e-9)
        player.pause()
        player.restart()
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.time, 0)

        player.configureAudio(
            theme: AudioTheme(),
            provider: provider,
            userID: users[0],
            defaultEnabled: true,
            managesSession: false
        )
        XCTAssertFalse(player.soundEnabled)

        let preferenceKey = "MilestoneCelebration.soundEnabled.\(users[1])"
        UserDefaults.standard.set(true, forKey: preferenceKey)
        player.configureAudio(
            theme: AudioTheme(),
            provider: provider,
            userID: users[1],
            defaultEnabled: true,
            managesSession: false,
            manualPlayback: true
        )
        XCTAssertFalse(player.soundEnabled)
        player.soundEnabled = true
        XCTAssertTrue(player.soundEnabled)
        player.soundEnabled = false
        XCTAssertTrue(UserDefaults.standard.bool(forKey: preferenceKey))
    }

    @MainActor
    func testPendingAudioPreparationCannotPublishAfterReplacementOrClose() async throws {
        let directory = try makeAudioDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeWAV("score", in: directory, frames: 4800) { _ in 0.25 }

        let timeline = AudioTimeline(payload: payload(), birthday: false)
        let provider = AudioAssetProvider(directory: directory)
        var freshTheme = AudioTheme()
        freshTheme.tracks = [AudioTrack(asset: "score", birthday: false), AudioTrack(asset: "fresh", birthday: false)]
        var staleTheme = AudioTheme()
        staleTheme.tracks = [AudioTrack(asset: "stale", birthday: false)]

        weak var releasedDirector: AudioDirector?
        do {
            let director = AudioDirector(managesSession: false)
            releasedDirector = director
            for replacing in [true, false] {
                let entered = AsyncStream<Bool>.makeStream()
                let resume = DispatchSemaphore(value: 0)
                let blocked = AudioAssetProvider { _ in
                    let offMain = !Thread.isMainThread
                    entered.continuation.yield(offMain)
                    entered.continuation.finish()
                    if offMain {
                        resume.wait()
                    }

                    return nil
                }
                let pending = Task { [staleTheme] in
                    await director.prepare(timeline: timeline, theme: staleTheme, provider: blocked, warmUp: false)
                }
                var entry = entered.stream.makeAsyncIterator()
                let offMain = await entry.next()
                XCTAssertEqual(offMain, true)

                if replacing {
                    await director.prepare(timeline: timeline, theme: freshTheme, provider: provider, warmUp: false)
                } else {
                    director.release()
                }
                resume.signal()
                await pending.value
                XCTAssertEqual(director.missingAssets, replacing ? ["fresh"] : [])
                XCTAssertEqual(director.activeVoices, 0)
            }

            await director.prepare(timeline: timeline, theme: freshTheme, provider: provider, warmUp: false)
            XCTAssertEqual(director.missingAssets, ["fresh"])
            director.release()
            XCTAssertTrue(director.missingAssets.isEmpty)
        }
        XCTAssertNil(releasedDirector)
    }

    private func payload(days: Int = 7, dense: Bool = false) -> MilestoneCelebrationPayload {
        let day = CelebrationMetrics(feedings: 8, sleepSeconds: 50400, diapers: 7)
        return MilestoneCelebrationPayload(
            kind: days == 7 ? "week01" : "month01", babyName: "Мира", period: "", totalDays: days, livedDays: days,
            daily: dense ? Array(repeating: day, count: days) : [],
            totals: dense ? CelebrationMetrics(
                feedings: days * 8,
                sleepSeconds: Double(days) * 50400,
                diapers: days * 7
            ) :
                CelebrationMetrics()
        )
    }

    private func withAudioDirectory(_ body: (URL) throws -> Void) throws {
        let directory = try makeAudioDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    private func makeAudioDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)

        return directory
    }

    private func writeWAV(_ name: String, in directory: URL, frames: Int, sample: (Int) -> Float) throws {
        let url = directory.appendingPathComponent(name).appendingPathExtension("wav")
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: AVAudioFrameCount(frames)
        ))
        buffer.frameLength = AVAudioFrameCount(frames)
        let data = try XCTUnwrap(buffer.floatChannelData)[0]
        for index in 0 ..< frames {
            data[index] = sample(index)
        }
        try file.write(from: buffer)
    }

    private func frame(_ time: Double) -> Int {
        Int((time * 48000).rounded())
    }

    private func samples(_ buffer: AVAudioPCMBuffer, channel: Int = 0) -> [Float] {
        Array(UnsafeBufferPointer(start: buffer.floatChannelData?[channel], count: Int(buffer.frameLength)))
    }
}
