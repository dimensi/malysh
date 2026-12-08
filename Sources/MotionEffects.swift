import SwiftUI

struct RevealEffect: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let revealed: Bool
    let delay: Double

    func body(content: Content) -> some View {
        content
            .opacity(revealed ? 1 : 0)
            .offset(y: revealed || reduceMotion ? 0 : 8)
            .scaleEffect(revealed || reduceMotion ? 1 : 0.98)
            .animation(animation, value: revealed)
    }

    private var animation: Animation? {
        guard AppDesign.Motion.animationsEnabled else { return nil }
        return reduceMotion ? .linear(duration: 0.15) : AppDesign.Motion.entrance.delay(delay)
    }
}

struct CardDrawingReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let progress: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(progress)
            .scaleEffect(reduceMotion ? 1 : 0.985 + 0.015 * progress, anchor: .top)
    }
}

struct ActiveCardAppearance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let enabled: Bool
    let backdrop: Color
    @State private var progress: CGFloat = 0
    @State private var hasAppeared = false

    func body(content: Content) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: AppDesign.Radius.card)
                .fill(backdrop)
                .opacity(enabled ? 1 : 0)
            content
                .opacity(enabled ? progress : 1)
        }
        .offset(y: enabled && !reduceMotion ? (1 - progress) * 160 : 0)
        .scaleEffect(enabled && !reduceMotion ? 0.92 + 0.08 * progress : 1, anchor: .bottom)
        .rotation3DEffect(
            .degrees(enabled && !reduceMotion ? (1 - progress) * -78 : 0),
            axis: (x: 1, y: 0, z: 0),
            anchor: .bottom,
            perspective: 0.35
        )
        .onAppear {
            guard !hasAppeared else { return }
            hasAppeared = true
            guard enabled, AppDesign.Motion.animationsEnabled else {
                progress = 1
                return
            }
            if reduceMotion {
                progress = 0
                withAnimation(.linear(duration: 0.15)) {
                    progress = 1
                }
                return
            }
            progress = 0
            withAnimation(AppDesign.Motion.flip) {
                progress = 1
            }
        }
    }
}

struct CardPressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        PressableCardLabel(configuration: configuration, pressedScale: pressedScale)
    }

    private struct PressableCardLabel: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        let configuration: ButtonStyleConfiguration
        let pressedScale: CGFloat

        var body: some View {
            configuration.label
                .scaleEffect(
                    !isEnabled || reduceMotion ? 1 : (configuration.isPressed ? pressedScale : 1)
                )
                .opacity(isEnabled ? (configuration.isPressed ? 0.94 : 1) : 0.5)
                .saturation(isEnabled ? 1 : 0.4)
                .animation(AppDesign.Motion.press, value: configuration.isPressed)
        }
    }
}

extension View {
    func revealEffect(_ revealed: Bool, delay: Double = 0) -> some View {
        modifier(RevealEffect(revealed: revealed, delay: delay))
    }

    func cardDrawingReveal(progress: CGFloat) -> some View {
        modifier(CardDrawingReveal(progress: progress))
    }

    func activeCardAppearance(enabled: Bool, backdrop: Color) -> some View {
        modifier(ActiveCardAppearance(enabled: enabled, backdrop: backdrop))
    }
}
