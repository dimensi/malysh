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
                start(.startBreastLeft, label: "Начать кормление левой грудью", id: "widget.breast.left")
            case .right:
                start(.startBreastRight, label: "Начать кормление правой грудью", id: "widget.breast.right")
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
                    finish(breast, label: "Завершить кормление", id: "widget.breast.finish")
                        .accessibilityValue(Text("\(breast.side.label) грудь, \(breast.start, style: .timer)"))
                }
            case .wet:
                start(.wetDiaper, label: "Мокрый подгузник", id: "widget.diaper.wet")
                    .accessibilityValue(lastRecord(scene.summary.lastWetDiaper))
            case .stool:
                start(.dirtyDiaper, label: "Стул", id: "widget.diaper.dirty")
                    .accessibilityValue(lastRecord(scene.summary.lastStool))
            case .sleep:
                if let sleep = scene.sleep {
                    finish(sleep, label: "Завершить сон", id: "widget.sleep.finish")
                        .accessibilityValue(Text("Спит \(sleep.start, style: .timer)"))
                } else {
                    start(.startSleep, label: "Начать сон", id: "widget.sleep.start")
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
        return "Последняя запись: " + timestamp
    }
}

struct SceneCircle: View {
    let action: SceneAction
    let scene: WidgetScene
    let diameter: CGFloat
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(_ action: SceneAction, scene: WidgetScene, diameter: CGFloat = 44) {
        self.action = action
        self.scene = scene
        self.diameter = diameter
    }

    var body: some View {
        SceneButton(action, scene: scene) {
            let style = colors
            mark
                .font(.system(size: markSize, weight: .semibold))
                .foregroundStyle(renderingMode == .fullColor ? style.ink : Color.primary)
                .frame(width: diameter, height: diameter)
                .background(renderingMode == .fullColor ? style.fill : Color.primary.opacity(0.16), in: Circle())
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
        case .switchSide:
            (reduceTransparency ? AppDesign.Palette.cardBackground : SceneColor.switchFill, SceneColor.switchInk)
        case .finishFeed: (SceneColor.feedStop, SceneColor.feedStopInk)
        case .sleep where scene.sleep != nil: (SceneColor.sleepStop, SceneColor.sleepStopInk)
        default: (SceneColor.plusFill, SceneColor.plusInk)
        }
    }
}
