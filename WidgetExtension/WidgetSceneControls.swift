import AppIntents
import SwiftUI
import WidgetKit

enum SceneAction {
    case feed, left, right, switchSide, finishFeed, wet, stool, sleep
}

struct SceneButton<Label: View>: View {
    let action: SceneAction
    let scene: WidgetScene
    let label: Label

    init(_ action: SceneAction, scene: WidgetScene, @ViewBuilder label: () -> Label) {
        self.action = action
        self.scene = scene
        self.label = label()
    }

    var body: some View {
        Group {
            switch action {
            case .feed:
                Link(destination: WidgetRoute(.breast, babyID: scene.babyID).url) { target }
                    .accessibilityLabel("Открыть выбор кормления")
                    .accessibilityIdentifier("widget.breast.open")
            case .left:
                start(
                    .startBreastLeft,
                    label: String(localized: "Начать кормление левой грудью"),
                    id: "widget.breast.left"
                )
            case .right:
                start(
                    .startBreastRight,
                    label: String(localized: "Начать кормление правой грудью"),
                    id: "widget.breast.right"
                )
            case .switchSide:
                if let breast = scene.breast, breast.pending != true {
                    let right = breast.side == .left
                    Button(intent: SwitchCareSideIntent(eventID: breast.id, babyID: scene.babyID,
                                                        side: right ? "right" : "left")) { target }
                        .accessibilityLabel(right ? "Сменить грудь на правую" : "Сменить грудь на левую")
                        .accessibilityIdentifier("widget.breast.switch")
                }
            case .finishFeed:
                if let breast = scene.breast {
                    finish(
                        breast,
                        label: String(localized: "Завершить кормление"),
                        id: "widget.breast.finish"
                    )
                    .accessibilityValue(
                        breast.side == .left
                            ? Text("Левая грудь, \(breast.start, style: .timer)")
                            : Text("Правая грудь, \(breast.start, style: .timer)")
                    )
                }
            case .wet:
                start(.wetDiaper, label: String(localized: "Мокрый подгузник"), id: "widget.diaper.wet")
                    .accessibilityValue(lastRecord(scene.summary.lastWetDiaper))
            case .stool:
                start(.dirtyDiaper, label: String(localized: "Стул"), id: "widget.diaper.dirty")
                    .accessibilityValue(lastRecord(scene.summary.lastStool))
            case .sleep:
                if let sleep = scene.sleep {
                    finish(sleep, label: String(localized: "Завершить сон"), id: "widget.sleep.finish")
                        .accessibilityValue(Text("Спит \(sleep.start, style: .timer)"))
                } else {
                    start(.startSleep, label: String(localized: "Начать сон"), id: "widget.sleep.start")
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var target: some View {
        label
            .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
            .contentShape(Rectangle())
    }

    private func start(_ action: WidgetCareAction, label: String, id: String) -> some View {
        Button(intent: WidgetCareIntent(babyID: scene.babyID, commandID: scene.snapshot.commandID(for: action),
                                        action: action)) { target }
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }

    private func finish(_ event: WidgetActiveEvent, label: String, id: String) -> some View {
        Button(intent: FinishCareActivityIntent(eventID: event.id, babyID: scene.babyID)) { target }
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }

    private func lastRecord(_ event: WidgetSnapshotEvent?) -> String {
        guard let date = event?.start else { return "" }
        let timestamp = Calendar.current.isDate(date, inSameDayAs: scene.entry.date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.day().month(.twoDigits))
        return String(localized: "Последняя запись: \(timestamp)")
    }
}

struct SceneCircle: View {
    let action: SceneAction
    let scene: WidgetScene
    let diameter: CGFloat
    @Environment(\.widgetRenderingMode) private var renderingMode

    init(_ action: SceneAction, scene: WidgetScene, diameter: CGFloat = 44) {
        self.action = action
        self.scene = scene
        self.diameter = diameter
    }

    var body: some View {
        SceneButton(action, scene: scene) {
            let label = mark
                .font(.system(size: markSize, weight: .semibold))
                .frame(width: diameter, height: diameter)

            if renderingMode == .fullColor {
                let style = colors
                label
                    .foregroundStyle(style.ink)
                    .sceneControlSurface(fill: style.fill, shape: Circle())
            } else {
                label
                    .foregroundStyle(Color.primary)
                    .background(Color.primary.opacity(0.16), in: Circle())
            }
        }
    }

    @ViewBuilder private var mark: some View {
        switch action {
        case .left: Text("Л")
        case .right: Text("П")
        case .switchSide: Image(systemName: "arrow.left.arrow.right")
        case .finishFeed: Image(systemName: "stop.fill")
        case .sleep where scene.sleep != nil: Image(systemName: "stop.fill")
        default: Image(systemName: "plus")
        }
    }

    private var markSize: CGFloat {
        action == .switchSide ? 20 : 16
    }

    private var colors: (fill: Color, ink: Color) {
        switch action {
        case .switchSide: (SceneColor.switchFill, SceneColor.switchInk)
        case .finishFeed: (SceneColor.feedStop, SceneColor.feedStopInk)
        case .sleep where scene.sleep != nil: (SceneColor.sleepStop, SceneColor.sleepStopInk)
        default:
            if scene.breast != nil || scene.sleep != nil {
                (SceneColor.activePlusFill, SceneColor.activePlusInk)
            } else {
                (SceneColor.plusFill, SceneColor.plusInk)
            }
        }
    }
}

extension View {
    /// Apply to the visible control frame in full-color widgets, before expanding its hit target.
    func sceneControlSurface(fill: Color, shape: some Shape) -> some View {
        modifier(SceneControlSurface(fill: fill, shape: shape))
    }
}

private struct SceneControlSurface<Outline: Shape>: ViewModifier {
    let fill: Color
    let shape: Outline
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.background {
            if reduceTransparency {
                shape.fill(fill)
            } else {
                shape.fill(fill.opacity(0.92))
                    .overlay {
                        shape.fill(.linearGradient(colors: [SceneColor.controlHighlight, SceneColor.controlShade],
                                                   startPoint: .top, endPoint: .bottom))
                    }
                    .overlay {
                        shape.stroke(.linearGradient(colors: [SceneColor.controlEdge,
                                                              SceneColor.controlEdge.opacity(0.35)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 1)
                            .clipShape(shape)
                    }
            }
        }
    }
}
