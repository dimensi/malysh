import SwiftUI

struct SettingsIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(color, in: RoundedRectangle(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}

struct SettingsProBanner: View {
    let unlocked: Bool
    let onUpgrade: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if unlocked {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text("Малыш Про")
                    .font(AppDesign.Typography.itemTitle)

                Label {
                    Text("Доступ открыт")
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AppDesign.Palette.success)
                        .accessibilityHidden(true)
                }
                .font(AppDesign.Typography.detail)
            }
            .accessibilityElement(children: .combine)
        } else {
            Button(action: onUpgrade) {
                upgradeContent
                    .multilineTextAlignment(.leading)
                    .padding(.leading, AppDesign.Spacing.actionInset)
                    .padding(.vertical, AppDesign.Spacing.row)
                    .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Показывает условия покупки")
            .accessibilityIdentifier("settings.pro.upgrade")
            .listRowInsets(EdgeInsets())
            .listRowBackground(
                LinearGradient(
                    colors: [AppDesign.Palette.accent.opacity(0.10), AppDesign.Palette.accent.opacity(0.23)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .background(AppDesign.Palette.cardBackground)
            )
        }
    }

    @ViewBuilder private var upgradeContent: some View {
        let stacked = VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            message
                .padding(.trailing, AppDesign.Spacing.actionInset)
            illustration(width: 144)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }

        if dynamicTypeSize.isAccessibilitySize {
            stacked
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    message
                    Spacer(minLength: 0)
                    illustration(width: 132)
                }
                stacked
            }
        }
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text("Малыш Про")
                .font(.title2.bold())
            Text("Расширенный экспорт и команды Siri")
                .font(AppDesign.Typography.detail)
            Text("Открыть Малыш Про")
                .font(AppDesign.Typography.detail.weight(.semibold))
                .foregroundStyle(AppDesign.Palette.accent)
        }
        .frame(idealWidth: 150, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func illustration(width: CGFloat) -> some View {
        Image("ProDiary")
            .resizable()
            .scaledToFit()
            .frame(width: width)
            .accessibilityHidden(true)
    }
}
