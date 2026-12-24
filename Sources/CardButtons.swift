import SwiftUI

enum CardAppearance {
    static let meta = AppDesign.Palette.primaryText.opacity(0.72)
    static let buttonShape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    static let buttonMinHeight: CGFloat = 50
}

extension View {
    /// Форма главных кнопок карточек: continuous radius 14, высота от 50 pt, боковые отступы 16 pt.
    func cardButtonSurface(fill: Color, foreground: Color) -> some View {
        font(.subheadline.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, AppDesign.Spacing.actionInset)
            .padding(.vertical, AppDesign.Spacing.group)
            .frame(maxWidth: .infinity, minHeight: CardAppearance.buttonMinHeight)
            .background(fill, in: CardAppearance.buttonShape)
            .contentShape(CardAppearance.buttonShape)
    }
}

struct PrimaryCardButton: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    let symbol: String
    var tint: Color = AppDesign.Palette.accent
    var inlineLabel = false
    let action: () -> Void

    init(
        _ title: String,
        symbol: String,
        tint: Color = AppDesign.Palette.accent,
        inlineLabel: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
        self.inlineLabel = inlineLabel
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .fixedSize(horizontal: inlineLabel, vertical: false)
                .cardButtonSurface(fill: tint, foreground: AppDesign.Palette.onAccent)
                .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
    }
}

struct SecondaryCardButton: View {
    private enum Content {
        case text(String)
        case icon
    }

    private let content: Content
    private let symbol: String
    private let inlineLabel: Bool
    private let accessibilityLabel: String
    private let action: () -> Void

    init(
        _ title: String,
        symbol: String,
        inlineLabel: Bool = false,
        accessibilityLabel: String? = nil,
        action: @escaping () -> Void
    ) {
        content = .text(title)
        self.symbol = symbol
        self.inlineLabel = inlineLabel
        self.accessibilityLabel = accessibilityLabel ?? title
        self.action = action
    }

    init(symbol: String, accessibilityLabel: String, action: @escaping () -> Void) {
        content = .icon
        self.symbol = symbol
        inlineLabel = false
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            label
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(Text(accessibilityLabel))
    }

    @ViewBuilder private var label: some View {
        switch content {
        case let .text(title):
            Label(title, systemImage: symbol)
                .fixedSize(horizontal: inlineLabel, vertical: false)
                .cardButtonSurface(
                    fill: AppDesign.Palette.accent.opacity(0.14),
                    foreground: AppDesign.Palette.accent
                )
        case .icon:
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(AppDesign.Palette.accent)
                .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
                .background(AppDesign.Palette.accent.opacity(0.14), in: CardAppearance.buttonShape)
                .contentShape(CardAppearance.buttonShape)
        }
    }
}
