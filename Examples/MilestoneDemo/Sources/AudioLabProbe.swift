#if DEBUG
    import MilestoneCelebration
    import SwiftUI

    struct AudioLabProbe: View {
        enum Mode: String {
            case on, off
        }

        private struct Sample: Encodable, Sendable {
            let scene: String
            let time: Double
            let fps: Double
            let activeVoices: Int
            let uptime: Double
        }

        static var mode: Mode? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let flag = arguments.firstIndex(of: "-audioProbe"),
                  let value = arguments.dropFirst(flag + 1).first,
                  let demo = arguments.firstIndex(of: "-demo"),
                  let scene = arguments.dropFirst(demo + 1).first,
                  ["month", "year"].contains(scene)
            else { return nil }

            return Mode(rawValue: value)
        }

        let player: CelebrationPlayer
        let mode: Mode
        @State private var samples: [Sample] = []
        @State private var finished = false

        var body: some View {
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onChange(of: player.time) { _, time in
                    guard !finished else { return }
                    samples.append(Sample(scene: player.scene.rawValue, time: time, fps: player.fps,
                                          activeVoices: player.activeVoices,
                                          uptime: ProcessInfo.processInfo.systemUptime))
                    if player.scene == .summary || player.scene == .birthday, time >= player.scene.duration {
                        finished = true
                        let result = samples
                        let mode = mode.rawValue
                        Task { await Self.write(result, mode: mode) }
                    }
                }
        }

        @concurrent private static func write(_ samples: [Sample], mode: String) async {
            do {
                let url = URL.documentsDirectory.appendingPathComponent("AudioProbe.\(mode).json")
                try JSONEncoder().encode(samples).write(to: url, options: .atomic)
            } catch {
                print("Audio probe: \(error.localizedDescription)")
            }
        }
    }

    struct AudioLabCaptureObserver: View {
        let player: CelebrationPlayer

        var body: some View {
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onChange(of: player.time) { _, _ in AudioCapture.mark(player: player) }
        }
    }
#endif
