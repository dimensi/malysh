import MilestoneCelebration
import SwiftUI

struct DemoControls: View {
    @Bindable var player: CelebrationPlayer
    @Binding var kind: String
    @Binding var fixture: DemoFixture
    let onStart: (CelebrationScene, CelebrationEffect?) -> Void
    let onAutoAdvance: () -> Void
    let onRepeat: () -> Void
    let onHide: (() -> Void)?
    let onAudioLab: (() -> Void)?
    let onDismiss: () -> Void

    private let presets: [Double] = [0.25, 0.5, 1, 2]
    private let frame = 1.0 / 60

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Демо").font(.headline)
                Spacer()
                if let onHide {
                    Button("Скрыть всё", action: onHide)
                }
                Button("Закрыть", systemImage: "xmark", action: onDismiss)
                    .labelStyle(.iconOnly)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let onAudioLab {
                        Button("Лаборатория звука", systemImage: "waveform", action: onAudioLab)
                            .accessibilityIdentifier("demo.audioLab")
                    }
                    HStack {
                        Picker("Веха", selection: $kind) {
                            ForEach(DemoFixture.kinds, id: \.self) { Text($0).tag($0) }
                        }
                        Picker("Данные", selection: $fixture) {
                            ForEach(DemoFixture.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    }
                    HStack {
                        Menu("Сцена") {
                            ForEach(CelebrationScene.allCases, id: \.rawValue) { scene in
                                Button(scene.rawValue) {
                                    player.autoAdvance = false
                                    onStart(scene, nil)
                                }
                            }
                        }
                        Button("Полный прогон", action: onAutoAdvance)
                        Menu("Галерея") {
                            ForEach(CelebrationEffect.allCases, id: \.rawValue) { effect in
                                Button(effect.rawValue) { onStart(effect.demoScene(kind: kind), effect) }
                            }
                        }
                    }
                    Text("\(player.effect?.rawValue ?? player.scene.rawValue) · \(player.time, specifier: "%.3f") с")
                        .monospacedDigit()
                    Slider(
                        value: Binding(get: { min(player.time, duration) }, set: seek),
                        in: 0 ... duration
                    ) { Text("Время кадра") }
                    HStack {
                        Button(player.isPlaying ? "Пауза" : "Играть",
                               systemImage: player.isPlaying ? "pause" : "play")
                        {
                            if player.isPlaying {
                                player.pause()
                            } else {
                                player.play()
                            }
                        }
                        Button("Повтор", systemImage: "arrow.counterclockwise", action: onRepeat)
                        Button("−1/60", systemImage: "backward.frame") { seek(min(player.time, duration) - frame) }
                        Button("+1/60", systemImage: "forward.frame") { seek(min(player.time, duration) + frame) }
                    }
                    .labelStyle(.iconOnly)
                    Menu("Ключевые кадры") {
                        ForEach(keyTimes, id: \.self) { time in
                            Button("\(time.formatted()) с") { seek(time) }
                        }
                    }

                    Picker("Скорость", selection: $player.speed) {
                        ForEach(presets, id: \.self) { Text("\($0.formatted())×").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    HStack {
                        Text("Seed")
                        TextField("Seed", value: $player.seed, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.numberPad)
                    }
                    Text("Частицы · интенсивность \(player.intensity, specifier: "%.2f")")
                    Slider(value: $player.intensity, in: 0 ... 1) { Text("Интенсивность частиц") }
                    Toggle("Вибрация", isOn: $player.haptics)
                    Toggle("Уменьшение движения", isOn: $player.reduceMotion)
                    Text("\(player.fps, specifier: "%.0f") FPS · \(player.activeParticles) частиц")
                        .monospacedDigit()
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(12)
        .frame(maxHeight: 350)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private var duration: Double {
        switch player.effect {
        case .cake: 6
        case .fireworks, .confetti, .number, .trumpets: CelebrationScene.greeting.duration
        case .bar, .bottle, .moon, .diaper, .explosion, .hero: CelebrationScene.experience.duration
        case nil: player.scene.duration
        }
    }

    private var keyTimes: [Double] {
        if player.effect == .cake {
            return [0, 0.8, 2, 3.3, 4.5, duration]
        }

        return switch duration {
        case CelebrationScene.greeting.duration: [0, 0.5, 1, 2, 3, 4]
        case CelebrationScene.experience.duration: [0, 1, 2, 4, 6.3, 8]
        case CelebrationScene.birthday.duration: [0, 4, 8, 12, 16, 20, 24, 28, 32, 36, 40]
        default: [0, 0.5, 1, 2, 3]
        }
    }

    private func seek(_ time: Double) {
        player.pause()
        player.seek(time)
    }
}
