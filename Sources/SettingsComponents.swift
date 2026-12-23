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
            Text("Здоровье, расширенный экспорт и команды Siri")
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

struct PartnerNotificationPreview: View {
    let kinds: [EventKind]

    var body: some View {
        Group {
            if let kind = kinds.contains(.bottle) ? EventKind.bottle : kinds.first {
                NotificationPreview(
                    title: String(localized: "app.name"),
                    message: sampleMessage(for: kind),
                    time: String(localized: "сейчас")
                )
            } else {
                Text("Не выбран ни один вид событий. Уведомления не будут приходить.")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, AppDesign.Spacing.related)
    }

    /// Mirrors the remote alert copy in Server/PartnerPushRelay/apns.go, not the local fallback.
    private func sampleMessage(for kind: EventKind) -> String {
        switch kind {
        case .bottle: String(localized: "Папа записал бутылочку")
        case .breast: String(localized: "Мама начала кормление грудью")
        case .diaper: String(localized: "Папа сменил подгузник")
        case .sleep: String(localized: "Папа начал сон")
        }
    }
}

struct NotificationPreview: View {
    let title: String
    let message: String
    let time: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        banner
            .padding(.horizontal, AppDesign.Spacing.row)
            .padding(.vertical, AppDesign.Spacing.section)
            .background {
                wallpaper
                    .clipShape(RoundedRectangle(cornerRadius: AppDesign.Radius.card))
                    .accessibilityHidden(true)
            }
    }

    private var banner: some View {
        let shape = RoundedRectangle(cornerRadius: AppDesign.Radius.card)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.related))
            : AnyLayout(HStackLayout(alignment: .top, spacing: AppDesign.Spacing.group))

        return layout {
            Image("BrandMark")
                .resizable()
                .scaledToFill()
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                layout {
                    Text(title)
                        .font(AppDesign.Typography.detail.weight(.semibold))
                        .contentTransition(.opacity)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(time)
                        .font(AppDesign.Typography.note)
                        .foregroundStyle(.secondary)
                }
                Text(message)
                    .font(AppDesign.Typography.detail)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
        }
        .foregroundStyle(.primary)
        .padding(AppDesign.Spacing.row)
        .background {
            if reduceTransparency || contrast == .increased {
                shape.fill(AppDesign.Palette.cardBackground)
            } else {
                shape.fill(.regularMaterial)
            }
        }
        .overlay {
            shape.strokeBorder(.white.opacity(colorScheme == .dark ? 0.24 : 0.60), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
        .accessibilityElement(children: .combine)
        .animation(reduceMotion ? nil : AppDesign.Motion.reveal, value: message)
    }

    private var wallpaper: some View {
        let dark = colorScheme == .dark
        return Canvas { context, size in
            let w = size.width
            let h = size.height
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(bounds), with: .linearGradient(
                Gradient(colors: [.indigo.opacity(dark ? 0.62 : 0.88), .blue.opacity(dark ? 0.44 : 0.60)]),
                startPoint: .zero, endPoint: CGPoint(x: w, y: h)
            ))

            var wave = Path()
            wave.move(to: CGPoint(x: 0, y: h * 0.42))
            wave.addCurve(to: CGPoint(x: w, y: h * 0.15),
                          control1: CGPoint(x: w * 0.43, y: -h * 0.34),
                          control2: CGPoint(x: w * 0.64, y: h * 0.68))
            wave.addLine(to: CGPoint(x: w, y: h))
            wave.addLine(to: CGPoint(x: 0, y: h))
            wave.closeSubpath()
            context.fill(wave, with: .linearGradient(
                Gradient(colors: [.cyan.opacity(dark ? 0.54 : 0.72), .indigo.opacity(0.66)]),
                startPoint: CGPoint(x: w * 0.20, y: 0), endPoint: CGPoint(x: w, y: h)
            ))

            var crest = Path()
            crest.move(to: CGPoint(x: 0, y: h * 0.82))
            crest.addCurve(to: CGPoint(x: w, y: h * 0.38),
                           control1: CGPoint(x: w * 0.40, y: h * 1.23),
                           control2: CGPoint(x: w * 0.67, y: h * 0.70))
            crest.addLine(to: CGPoint(x: w, y: h))
            crest.addLine(to: CGPoint(x: 0, y: h))
            crest.closeSubpath()
            context.fill(crest, with: .linearGradient(
                Gradient(colors: [.pink.opacity(dark ? 0.38 : 0.52), .orange.opacity(dark ? 0.55 : 0.62),
                                  .yellow.opacity(dark ? 0.38 : 0.56)]),
                startPoint: CGPoint(x: 0, y: h), endPoint: CGPoint(x: w, y: h * 0.45)
            ))
        }
        .background(dark ? Color.black : Color.white)
    }
}
