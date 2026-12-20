import CoreHaptics
import UIKit

@MainActor final class HapticPlayer {
    private var engine: CHHapticEngine?
    private var running = false

    func play(_ cue: CelebrationCue) {
        if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            do {
                let engine = try prepareEngine()
                let event = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(cue.energy)),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(cue.energy)),
                    ],
                    relativeTime: 0
                )
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                stop()
            }
        }

        UIImpactFeedbackGenerator(style: cue.energy >= 0.8 ? .heavy : .soft)
            .impactOccurred(intensity: cue.energy)
    }

    func stop() {
        let engine = engine
        self.engine = nil
        running = false
        engine?.stop(completionHandler: nil)
    }

    private func prepareEngine() throws -> CHHapticEngine {
        let engine = try engine ?? makeEngine()
        if !running {
            try engine.start()
            running = true
        }

        return engine
    }

    private func makeEngine() throws -> CHHapticEngine {
        let engine = try CHHapticEngine()
        let id = ObjectIdentifier(engine)
        let interrupted: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.engine.map(ObjectIdentifier.init) == id else { return }
                running = false
            }
        }
        engine.playsHapticsOnly = true
        engine.stoppedHandler = { _ in interrupted() }
        engine.resetHandler = interrupted
        self.engine = engine

        return engine
    }
}
