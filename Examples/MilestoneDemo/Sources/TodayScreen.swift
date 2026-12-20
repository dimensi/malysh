import MilestoneCelebration
import SwiftUI
import UIKit

struct TodayScreen: View {
    let payload: MilestoneCelebrationPayload
    let onOpen: () -> Void

    private static let portrait = Bundle.main
        .url(forResource: "thumbnail", withExtension: "png", subdirectory: "Milestones/week01")
        .flatMap { UIImage(contentsOfFile: $0.path) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Image(systemName: "teddybear.fill")
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(.purple, in: RoundedRectangle(cornerRadius: 12))
                    Text("Малыш")
                        .font(.headline)
                    Spacer()
                    Image(systemName: "calendar")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Сегодня")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)

                    Button(action: onOpen) { invitation }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("demo.today.celebrate")
                }

                VStack(spacing: 8) {
                    row("Кормление", detail: "Последнее: 8:20", icon: "mug.fill", tint: .orange)
                    row("Сон", detail: "Сейчас спит · 1 ч 12 мин", icon: "moon.fill", tint: .purple)
                    row("Подгузник", detail: "Последний: 7:40", icon: "drop.fill", tint: .blue)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .safeAreaInset(edge: .bottom) {
            HStack(alignment: .top, spacing: 4) {
                tab("Сегодня", icon: "house.fill", selected: true)
                tab("Статистика", icon: "chart.bar.fill")
                tab("Развитие", icon: "book")
                tab("Настройки", icon: "gearshape")
            }
            .padding(.vertical, 8)
            .background(.bar)
            .accessibilityHidden(true)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    private var invitation: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let portrait = Self.portrait {
                    Image(uiImage: portrait).resizable().scaledToFill()
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.title)
                        .foregroundStyle(.purple)
                }
            }
            .frame(width: 56, height: 56)
            .background(.purple.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(payload.babyName)
                    .font(.title3.bold())
                Text(payload.kind == "month01" ? "1 месяц · \(payload.period)" : payload.period)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Label("Открыть поздравление", systemImage: "arrow.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.purple)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func row(_ title: String, detail: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }

    private func tab(_ title: String, icon: String, selected: Bool = false) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.title3)
            Text(title).font(.caption2)
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(selected ? Color.purple : .secondary)
    }
}
