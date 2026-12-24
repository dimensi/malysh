import Foundation
import os

/// Structured diagnostics for the celebration audio transport.
///
/// Filter device or simulator logs with:
/// `log stream --predicate 'subsystem == "dev.dimensi.malysh.milestone.audio"'`
enum AudioDiagnostics {
    private static let logger = Logger(subsystem: "dev.dimensi.malysh.milestone.audio", category: "transport")

    static func log(_ message: String) {
        logger.info("\(message, privacy: .public)")
    }

    static func timecode(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let minutes = Int(clamped) / 60

        return String(format: "%02d:%06.3f", minutes, clamped - Double(minutes * 60))
    }

    static func sceneTime(_ absoluteTime: Double, scene: CelebrationScene?) -> Double {
        let offset: Double = switch scene {
        case .experience: CelebrationScene.greeting.duration
        case .summary: CelebrationScene.greeting.duration + CelebrationScene.experience.duration
        default: 0
        }

        return max(0, absoluteTime - offset)
    }

    static func describe(_ voice: AudioVoice) -> String {
        let event = voice.event?.rawValue ?? "music"
        let scene = voice.scene?.rawValue ?? "track"
        let relativeTime = sceneTime(voice.start, scene: voice.scene)
        let pitch = 12 * log2(voice.rate)

        return "voice timeline=\(timecode(voice.start)) scene=\(scene) sceneTime=\(timecode(relativeTime)) "
            + "event=\(event) asset=\(voice.asset) channel=\(voice.channel.rawValue) "
            + "gain=\(String(format: "%.3f", voice.gain)) pitch=\(String(format: "%+.2f", pitch)) "
            + "pan=\(String(format: "%.2f", voice.pan)) priority=\(voice.priority) "
            + "end=\(timecode(voice.end)) ducksMusic=\(voice.ducksMusic)"
    }
}
