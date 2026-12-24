@testable import MilestoneCelebration
import XCTest

final class PlaybackTests: XCTestCase {
    @MainActor
    func testTransitionsCarryRemainderAndDoNotLeakIntoGallery() {
        let player = CelebrationPlayer()
        player.haptics = false

        player.tick(0, days: 7)
        player.tick(4, days: 7)
        XCTAssertEqual(player.scene, .greeting)
        XCTAssertEqual(player.time, 4)

        player.autoAdvance = true
        player.tick(4.25, days: 7)
        XCTAssertEqual(player.scene, .experience)
        XCTAssertEqual(player.time, 0.25)
        player.tick(12.5, days: 7)
        XCTAssertEqual(player.scene, .summary)
        XCTAssertEqual(player.time, 0.5)
        player.tick(16, days: 7)
        XCTAssertEqual(player.scene, .summary)
        XCTAssertEqual(player.time, 3)
        XCTAssertFalse(player.isPlaying)

        player.start(.experience)
        player.effect = .bar
        player.tick(20, days: 7)
        player.tick(30, days: 7)
        XCTAssertEqual(player.scene, .experience)
        XCTAssertEqual(player.time, 8)
        XCTAssertFalse(player.isPlaying)

        player.effect = nil
        player.start(.birthday)
        player.tick(40, days: 7)
        player.tick(90, days: 7)
        XCTAssertEqual(player.scene, .birthday)
        XCTAssertEqual(player.time, 50)
        XCTAssertFalse(player.isPlaying)

        // MA: an interactive birthday must not run past the lit candle, even on a late frame.
        player.autoAdvance = false
        for reduced in [false, true] {
            player.reduceMotion = reduced
            player.restart()
            player.tick(100, days: 365)
            player.tick(140, days: 365)
            XCTAssertFalse(player.isPlaying)
            let wish = player.time
            XCTAssertGreaterThan(wish, CelebrationCue.birthdayCandleIgniteTime)
            XCTAssertLessThan(wish, CelebrationCue.birthdayCandleOutTime)
            player.tick(200, days: 365)
            XCTAssertEqual(player.time, wish)
            player.play()
            player.tick(210, days: 365)
            player.tick(211, days: 365)
            XCTAssertEqual(player.time, wish + 1, accuracy: 0.001)
            XCTAssertGreaterThan(player.time, CelebrationCue.birthdayCandleOutTime)
        }
    }

    func testWarmFactsUseNeutralRussianFormsAndHideNonPositiveGrowth() {
        let stats = CelebrationMetrics(
            feedings: 21, sleepSeconds: 487 * 3600 + 100, diapers: 999, weightGrams: 6400, heightCM: 24
        )
        let ru = Locale(identifier: "ru_RU")
        XCTAssertEqual(BirthdayFacts.lines(for: stats, locale: ru), [
            "21 тёплое кормление",
            "487 часов сладких снов",
            "На 6,4 кг больше счастья",
            "На 24 см ближе к звёздам",
        ])
        let feedingForms: [(Int, String)] = [
            (1, "1 тёплое кормление"), (2, "2 тёплых кормления"), (5, "5 тёплых кормлений"),
            (11, "11 тёплых кормлений"), (21, "21 тёплое кормление"),
        ]
        for form in feedingForms {
            let lines = BirthdayFacts.lines(for: CelebrationMetrics(feedings: form.0), locale: ru)
            XCTAssertEqual(lines, [form.1])
        }
        let sleepForms: [(Double, String)] = [
            (3600, "1 час сладких снов"), (7200, "2 часа сладких снов"), (18000, "5 часов сладких снов"),
            (39600, "11 часов сладких снов"), (75600, "21 час сладких снов"),
        ]
        for form in sleepForms {
            let lines = BirthdayFacts.lines(for: CelebrationMetrics(sleepSeconds: form.0), locale: ru)
            XCTAssertEqual(lines, [form.1])
        }
        XCTAssertEqual(BirthdayFacts.lines(for: CelebrationMetrics(
            feedings: 0, sleepSeconds: 0, diapers: 40, weightGrams: 0, heightCM: -5
        ), locale: ru), [])
        XCTAssertEqual(BirthdayFacts.lines(for: CelebrationMetrics(weightGrams: 40, heightCM: 0), locale: ru), [])
        XCTAssertEqual(BirthdayFacts.lines(for: CelebrationMetrics(weightGrams: 7200), locale: ru),
                       ["На 7,2 кг больше счастья"])
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(BirthdayFacts.lines(for: stats, locale: en), [
            "21 warm feedings",
            "487 hours of sweet sleep",
            "6.4 kg more happiness",
            "24 cm closer to the stars",
        ])
        let kk = Locale(identifier: "kk_KZ")
        XCTAssertEqual(BirthdayFacts.lines(for: CelebrationMetrics(feedings: 2, sleepSeconds: 7200), locale: kk), [
            "2 жылы тамақтандыру",
            "2 сағат тәтті ұйқы",
        ])
    }

    @MainActor
    func testPauseSpeedAndBackgroundDoNotAccumulateElapsedTime() {
        let player = CelebrationPlayer()
        player.haptics = false
        XCTAssertTrue(player.isPlaying)

        player.tick(10, days: 7)
        player.tick(10.5, days: 7)
        XCTAssertEqual(player.time, 0.5)
        player.pause()
        player.tick(20, days: 7)
        player.tick(21, days: 7)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.time, 0.5)

        player.speed = 2
        player.play()
        player.tick(30, days: 7)
        XCTAssertEqual(player.time, 0.5)
        player.tick(30.25, days: 7)
        XCTAssertEqual(player.time, 1)

        player.setActive(false)
        player.tick(100, days: 7)
        XCTAssertEqual(player.time, 1)
        XCTAssertEqual(player.fps, 0)
        player.setActive(true)
        player.tick(200, days: 7)
        XCTAssertEqual(player.time, 1)
        player.tick(200.25, days: 7)
        XCTAssertEqual(player.time, 1.5)
        XCTAssertEqual(player.fps, 4)

        player.pause()
        player.restart()
        XCTAssertEqual(player.time, 0)
        XCTAssertTrue(player.isPlaying)
        player.tick(300, days: 7)
        player.tick(300.25, days: 7)
        XCTAssertEqual(player.time, 0.5)
    }

    @MainActor
    func testSeekDoesNotDispatchSkippedCuesButPlaybackRecrossesThem() {
        let player = CelebrationPlayer()
        var cues: [String] = []
        // Observe the production crossing shared by sound and haptics, without opening a haptic engine.
        player.haptics = false
        player.soundEnabled = true
        player.onSoundCue = { cues.append($0) }

        player.tick(0, days: 7)
        player.tick(0.5, days: 7)
        player.seek(2)
        XCTAssertEqual(player.time, 2)
        player.tick(1, days: 7)
        player.tick(1.25, days: 7)
        XCTAssertTrue(cues.isEmpty)

        player.seek(0.75)
        XCTAssertEqual(player.time, 0.75)
        player.tick(2, days: 7)
        XCTAssertTrue(cues.isEmpty)
        player.tick(2.5, days: 7)
        player.tick(2.75, days: 7)
        XCTAssertEqual(cues, ["number"])

        player.effect = .cake
        cues.removeAll()
        player.seek(4)
        player.tick(4, days: 7)
        player.tick(4.5, days: 7)
        player.seek(0)
        XCTAssertTrue(cues.isEmpty)

        player.tick(0, days: 7)
        player.tick(Double(0.8).nextDown, days: 7)
        XCTAssertTrue(cues.isEmpty)
        player.tick(0.8, days: 7)
        player.tick(Double(3.3).nextDown, days: 7)
        XCTAssertEqual(cues, ["candleIgnite"])
        player.tick(3.3, days: 7)
        XCTAssertEqual(cues, ["candleIgnite", "candleOut"])
        XCTAssertTrue(player.isPlaying)
        player.tick(6, days: 7)
        player.tick(7, days: 7)
        XCTAssertEqual(player.time, 6)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(cues, ["candleIgnite", "candleOut"])

        player.effect = nil
        player.start(.experience)
        player.seek(5.75)
        player.tick(5.75, days: 7)
        cues.removeAll()

        var expected: [String] = []
        let buildup: [(time: Double, cue: String)] = [(5.92, "energyBuild"), (6.16, "energyBuild"), (6.3, "explosion")]
        for (time, cue) in buildup {
            player.tick(time.nextDown, days: 7)
            XCTAssertEqual(cues, expected)
            player.tick(time, days: 7)
            expected.append(cue)
            XCTAssertEqual(cues, expected)
        }
        player.tick(6.5, days: 7)
        XCTAssertEqual(cues, expected)
    }
}
