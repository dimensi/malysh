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
        XCTAssertEqual(player.time, 40)
        XCTAssertFalse(player.isPlaying)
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
