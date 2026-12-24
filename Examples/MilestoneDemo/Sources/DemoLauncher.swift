import MilestoneCelebration
import SwiftUI

enum DemoSection: String, CaseIterable {
    case milestones = "Вехи"
    case scenes = "Сцены"
    case effects = "Эффекты"

    var items: [DemoItem] {
        switch self {
        case .milestones:
            DemoFixture.kinds.dropFirst().map(DemoItem.milestone) + [.birthday, .milestone("week01")]
        case .scenes: CelebrationScene.allCases.map(DemoItem.scene)
        case .effects: CelebrationEffect.allCases.map(DemoItem.effect)
        }
    }
}

enum DemoItem: Hashable {
    case milestone(String)
    case birthday
    case scene(CelebrationScene)
    case effect(CelebrationEffect)

    var id: String {
        switch self {
        case let .milestone(kind): kind
        case .birthday: "birthday"
        case let .scene(scene): scene.rawValue
        case let .effect(effect): effect.rawValue
        }
    }

    var title: String {
        switch self {
        case let .milestone(kind): Self.kindTitle(kind)
        case .birthday: "Первый день рождения"
        case .scene(.greeting): "1. Поздравление"
        case .scene(.experience): "2. Накопление"
        case .scene(.summary): "3. Награда"
        case .scene(.birthday): "4. Первый день рождения"
        case .effect(.fireworks): "Фейерверки"
        case .effect(.confetti): "Конфетти"
        case .effect(.number): "Золотая цифра"
        case .effect(.trumpets): "Фанфары"
        case .effect(.bar): "Шкала опыта"
        case .effect(.bottle): "Бутылочки"
        case .effect(.moon): "Луны"
        case .effect(.diaper): "Подгузники"
        case .effect(.explosion): "Взрыв шкалы"
        case .effect(.hero): "Взлёт мишки"
        case .effect(.cake): "Торт"
        }
    }

    static func kindTitle(_ kind: String) -> String {
        if kind == "week01" {
            return "1 неделя"
        }
        let month = Int(kind.suffix(2)) ?? 1
        return switch month {
        case 1: "1 месяц"
        case 2 ... 4: "\(month) месяца"
        default: "\(month) месяцев"
        }
    }
}

struct DemoLauncher: View {
    @Binding var section: DemoSection
    @Binding var kind: String
    let selected: DemoItem?
    let onPlay: (DemoItem) -> Void
    let onSettings: () -> Void
    let onAudioLab: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Анимации вех")
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)

            Picker("Раздел", selection: $section) {
                ForEach(DemoSection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if section != .milestones {
                Picker("Веха", selection: $kind) {
                    ForEach(DemoFixture.kinds, id: \.self) { Text(DemoItem.kindTitle($0)).tag($0) }
                }
                .pickerStyle(.menu)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(section.items, id: \.self) { item in
                        Button {
                            onPlay(item)
                        } label: {
                            Text(item.title)
                                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                        .tint(item == selected || (selected == nil && item == .milestone("month01")) ? .purple :
                            .primary)
                        .accessibilityAddTraits(item == selected ? .isSelected : [])
                        .accessibilityIdentifier("demo.item.\(item.id)")
                    }
                }
            }

            Button("Настройки демо", systemImage: "slider.horizontal.3", action: onSettings)
                .accessibilityIdentifier("demo.controls")
            Button("Лаборатория звука", systemImage: "waveform", action: onAudioLab)
                .accessibilityIdentifier("demo.audioLab")
        }
        .padding()
        .background(.background)
    }
}
