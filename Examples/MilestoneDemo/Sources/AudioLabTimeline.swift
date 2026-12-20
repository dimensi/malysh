import MilestoneCelebration
import SwiftUI

struct AudioLabTimeline: View {
    let player: CelebrationPlayer
    let payload: MilestoneCelebrationPayload
    let silence: Double
    let event: AudioEvent
    let isShowing: Bool

    private struct Inputs: Equatable, Sendable {
        let payload: MilestoneCelebrationPayload
        let birthday: Bool
        let seed: UInt64
        let intensity: Double
        let reduced: Bool
        let silence: Double

        @concurrent func makeTimeline() async -> AudioTimeline {
            AudioTimeline(payload: payload, birthday: birthday, seed: seed, intensity: intensity,
                          reduced: reduced, silence: silence)
        }
    }

    @State private var score: AudioTimeline?
    @State private var lower = 0.0
    @State private var upper = 2.0

    var body: some View {
        let scene = isShowing ? player.scene : (payload.kind == "month12" ? .birthday : .greeting)
        let duration = player.effect == .cake && isShowing ? 6 : scene.duration
        let time = isShowing ? min(player.time, duration) : 0
        let cues = (score?.cues ?? []).filter { $0.scene == scene && $0.time <= duration }
        let inputs = Inputs(payload: payload, birthday: scene == .birthday, seed: player.seed,
                            intensity: player.intensity, reduced: player.reduceMotion || player.systemReduceMotion,
                            silence: silence)

        VStack(alignment: .leading, spacing: 6) {
            Text("Шкала сцены").font(.headline).accessibilityAddTraits(.isHeader)
            Text("\(DemoItem.scene(scene).title) · \(time, specifier: "%.2f") / \(duration, specifier: "%.2f") с")
                .monospacedDigit()
                .accessibilityIdentifier("demo.audio.time")
            Text("Активных голосов: \(player.activeVoices)")
                .accessibilityIdentifier("demo.audio.voices")

            Canvas { context, size in
                func x(_ seconds: Double) -> Double {
                    size.width * seconds / duration
                }

                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.secondary.opacity(0.13)))
                if let loop = player.audioLoop {
                    let width = x(loop.upperBound - loop.lowerBound)
                    let rect = CGRect(x: x(loop.lowerBound), y: 0, width: width, height: size.height)
                    context.fill(Path(rect), with: .color(.accentColor.opacity(0.22)))
                }
                for cue in cues {
                    let selected = cue.event == event
                    let rect = CGRect(x: x(cue.time), y: selected ? 4 : 16, width: selected ? 3 : 1,
                                      height: selected ? 25 : 13)
                    context.fill(Path(rect), with: .color(selected ? .accentColor : .secondary))
                }
                let rect = CGRect(x: min(x(time), max(0, size.width - 2)), y: 0, width: 2, height: size.height)
                context.fill(Path(rect), with: .color(.primary))
            }
            .frame(height: 34)
            .accessibilityHidden(true)

            if isShowing, player.effect != nil {
                Text("В галерее эффектов звук анимации выключен.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Slider(value: Binding(get: { time }, set: seek), in: 0 ... duration) { Text("Позиция воспроизведения") }
                .accessibilityIdentifier("demo.audio.playhead")
                .disabled(!isShowing)

            let selectedTimes = cues.filter { $0.event == event }
            if !selectedTimes.isEmpty {
                DisclosureGroup("Отметки: \(event.title) (\(selectedTimes.count))") {
                    LazyVStack(alignment: .leading) {
                        ForEach(selectedTimes) { cue in
                            Button("\(cue.time, specifier: "%.2f") с") { seek(cue.time) }
                                .frame(minHeight: 44)
                        }
                    }
                }
                .disabled(!isShowing)
            }

            Text("Начало фрагмента: \(lower, specifier: "%.2f") с")
            Slider(value: Binding(get: { lower }, set: { lower = min($0, upper - 0.1); updateLoop() }),
                   in: 0 ... duration) { Text("Начало фрагмента") }
            Text("Конец фрагмента: \(upper, specifier: "%.2f") с")
            Slider(value: Binding(get: { upper }, set: { upper = max($0, lower + 0.1); updateLoop() }),
                   in: 0 ... duration) { Text("Конец фрагмента") }
            Toggle("Зациклить фрагмент", isOn: Binding(
                get: { player.audioLoop != nil },
                set: { enabled in
                    if enabled {
                        player.audioLoop = lower ... upper
                        player.seek(lower)
                        player.play()
                    } else {
                        player.audioLoop = nil
                    }
                }
            ))
            .disabled(!isShowing)
            .accessibilityIdentifier("demo.audio.loop")
        }
        .task(id: inputs) {
            let timeline = await inputs.makeTimeline()
            if !Task.isCancelled {
                score = timeline
            }
        }
        .onChange(of: scene, initial: true) { _, _ in
            lower = player.audioLoop?.lowerBound ?? 0
            upper = player.audioLoop?.upperBound ?? min(2, duration)
        }
        .onChange(of: duration) { _, duration in
            upper = min(upper, duration)
            lower = min(lower, upper - 0.1)
        }
    }

    private func seek(_ time: Double) {
        player.pause()
        player.seek(time)
    }

    private func updateLoop() {
        guard player.audioLoop != nil else { return }
        player.audioLoop = lower ... upper
        if !((lower ... upper).contains(player.time)) {
            player.seek(lower)
        }
    }
}
