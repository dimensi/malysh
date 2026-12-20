import Foundation
@testable import MilestoneCelebration
import UIKit
import XCTest

final class EffectsAndAssetsTests: XCTestCase {
    @MainActor
    func testPlaybackAndSeekProduceTheSameFlightFrameAtDifferentFPS() {
        let payload = Self.densePayload(days: 31)
        let baseline = CelebrationPlayer(scene: .experience)
        let sought = CelebrationPlayer(scene: .experience)
        baseline.haptics = false
        sought.haptics = false
        let target = 3.5

        let expected = frame(baseline, payload: payload, fps: 30, at: target)
        XCTAssertEqual(baseline.time, target, accuracy: 1e-9)
        XCTAssertFalse(expected.isEmpty)
        for fps in [60, 120] {
            let player = CelebrationPlayer(scene: .experience)
            player.haptics = false
            assertSameFlights(expected, frame(player, payload: payload, fps: fps, at: target))
            XCTAssertEqual(player.time, target, accuracy: 1e-9)
            XCTAssertEqual(player.fps, Double(fps), accuracy: 1e-9)
        }

        sought.seek(target)
        assertSameFlights(expected, flights(sought, payload: payload))
        sought.seek(7)
        sought.seek(target)
        assertSameFlights(expected, flights(sought, payload: payload))

        sought.seed += 1
        XCTAssertNotEqual(expected.map(\.phase), flights(sought, payload: payload).map(\.phase))
    }

    @MainActor
    func testParticleCountsAreOrderIndependentAndCappedAtMaximumIntensity() {
        let samples = (0 ... 540).map { Double($0) / 60 }
        let payload = Self.densePayload(days: 31)
        let modes: [(ParticleMode, Int)] = [
            (.greetingBack, 184), (.greetingFront, 36), (.stars, 58), (.fireworks, 120), (.confetti, 96),
        ]
        for (mode, limit) in modes {
            let counts = samples.map { ParticleLayer.count(mode: mode, time: $0, seed: 42, intensity: 1) }
            let reverse = samples.reversed().map { ParticleLayer.count(mode: mode, time: $0, seed: 42, intensity: 4) }
            XCTAssertEqual(counts, Array(reverse.reversed()), "\(mode)")
            XCTAssertGreaterThan(counts.max() ?? 0, 0, "\(mode)")
            XCTAssertLessThanOrEqual(counts.max() ?? 0, limit, "\(mode)")
            XCTAssertEqual(ParticleLayer.count(mode: mode, time: 1.5, seed: 42, intensity: 0), 0)
        }

        let experience = samples.map {
            ExperienceStage.particleCount(payload: payload, time: $0, seed: 42, intensity: 1, effect: nil)
        }
        let peak = experience.max() ?? 0
        XCTAssertGreaterThan(peak, 0)
        XCTAssertLessThanOrEqual(peak, 31 * 3 + 26 + 1)
    }

    @MainActor
    func testMissingAssetsStayAbsentAndReleaseDropsPreparedArt() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: UUID().uuidString,
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appending(path: "hero.png")
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
        let data = renderer.pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        try data.write(to: url)

        let assets = CelebrationAssets(bundle: Bundle(for: Self.self), provider: {
            $0 == "week01/hero" ? url : nil
        })
        defer { assets.release() }
        await assets.prepare(kind: "week01", birthday: false)
        XCTAssertNotNil(assets.image("week01/hero"))
        XCTAssertNil(assets.image("week01/foreground"))

        assets.release()
        XCTAssertNil(assets.image("week01/hero"))
    }

    @MainActor
    private func frame(
        _ player: CelebrationPlayer, payload: MilestoneCelebrationPayload, fps: Int, at time: Double
    ) -> [ExperienceFlight] {
        for index in 0 ... Int(time * Double(fps)) {
            player.tick(Double(index) / Double(fps), days: payload.totalDays)
        }

        return flights(player, payload: payload)
    }

    @MainActor
    private func flights(_ player: CelebrationPlayer, payload: MilestoneCelebrationPayload) -> [ExperienceFlight] {
        ExperienceFlight.active(
            payload: payload, time: player.time, seed: player.seed, intensity: player.intensity, effect: player.effect
        )
    }

    private func assertSameFlights(
        _ expected: [ExperienceFlight], _ actual: [ExperienceFlight],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(actual.count, expected.count, file: file, line: line)
        for (lhs, rhs) in zip(expected, actual) {
            XCTAssertEqual(lhs.item, rhs.item, file: file, line: line)
            XCTAssertEqual(lhs.landing, rhs.landing, file: file, line: line)
            XCTAssertEqual(lhs.age, rhs.age, accuracy: 1e-9, file: file, line: line)
            XCTAssertEqual(lhs.weight, rhs.weight, file: file, line: line)
            XCTAssertEqual(lhs.side, rhs.side, file: file, line: line)
            XCTAssertEqual(lhs.phase, rhs.phase, file: file, line: line)
        }
    }

    private static func densePayload(days: Int) -> MilestoneCelebrationPayload {
        let day = CelebrationMetrics(feedings: 8, sleepSeconds: 50400, diapers: 7)

        return MilestoneCelebrationPayload(
            kind: "month01", babyName: "Мира", period: "", totalDays: days, livedDays: days,
            daily: Array(repeating: day, count: days),
            totals: CelebrationMetrics(feedings: days * 8, sleepSeconds: Double(days) * 50400, diapers: days * 7)
        )
    }
}
