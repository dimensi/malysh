import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct MalyshWidgetBundle: WidgetBundle {
    var body: some Widget {
        CareDiaryWidget(surface: .feeding)
        CareDiaryWidget(surface: .feedingScene)
        CareDiaryWidget(surface: .diaper)
        CareDiaryWidget(surface: .sleep)
        CareDiaryWidget(surface: .sleepScene)
        CareDiaryWidget(surface: .quickActions)
        CareDiaryWidget(surface: .summary)
        CareDiaryWidget(surface: .now)
        CareDiaryWidget(surface: .dashboard)
        CareDiaryWidget(surface: .lastFeeding)
        CareDiaryWidget(surface: .wetDiapers)
        CareDiaryWidget(surface: .sleepStatus)
        CareDiaryWidget(surface: .age)
        WetDiaperControl()
        SleepCareControl()
        CareLiveActivityWidget()
        FeedingReminderLiveActivityWidget()
    }
}

struct CareLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CareActivityAttributes.self) { context in
            CareActivityContent(attributes: context.attributes, state: context.state)
                .widgetURL(activityURL(context))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if context.state.removed != true {
                        CareActivityIslandTimerRow(
                            region: .controls,
                            attributes: context.attributes,
                            state: context.state
                        )
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.removed != true {
                        CareActivityIslandTimerRow(region: .timer, attributes: context.attributes, state: context.state)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.removed != true {
                        CareActivityIslandTimerRow(
                            region: .accessibility, attributes: context.attributes, state: context.state
                        )
                    }
                }
            } compactLeading: {
                if context.state.removed != true {
                    CareActivityIslandIcon(title: context.state.smallTitle, appearance: context.state.appearance,
                                            isPaused: context.state.sleepPauseStartedAt != nil)
                }
            } compactTrailing: {
                if context.state.removed != true {
                    CompactCareActivityTimer(state: context.state)
                }
            } minimal: {
                if context.state.removed != true {
                    CareActivityIslandIcon(title: context.state.smallTitle, appearance: context.state.appearance,
                                            isPaused: context.state.sleepPauseStartedAt != nil)
                }
            }
            .widgetURL(activityURL(context))
            .contentMargins(.horizontal, AppDesign.Spacing.row, for: .expanded)
        }
        .supplementalActivityFamilies([.small])
    }

    private func activityURL(_ context: ActivityViewContext<CareActivityAttributes>) -> URL? {
        guard context.state.removed != true else { return nil }
        return WidgetRoute(.activity, babyID: context.attributes.babyID, eventID: context.attributes.eventID).url
    }
}

private struct CareActivityContent: View {
    let attributes: CareActivityAttributes
    let state: CareActivityAttributes.ContentState

    @Environment(\.activityFamily) private var family

    var body: some View {
        if state.removed == true {
            EmptyView()
        } else if family == .small {
            CareActivitySmallCard(attributes: attributes, state: state)
        } else {
            let isFeeding = state.kind == .breast
            CareActivityLockScreen(attributes: attributes, state: state)
                .activityBackgroundTint(
                    isFeeding ? CareActivityAppearance.feedingLockScreenSurface : state.appearance.surfaceColor
                )
                .activitySystemActionForegroundColor(isFeeding ? .white : .primary)
        }
    }
}

private struct CompactCareActivityTimer: View {
    let state: CareActivityAttributes.ContentState
    @Environment(\.isDynamicIslandLimitedInWidth) private var isLimitedInWidth

    var body: some View {
        if !isLimitedInWidth {
            CareActivityTimer(start: state.sleepPauseStartedAt ?? state.clockStart,
                              end: state.sleepPauseStartedAt == nil ? state.clockEnd : nil, alignment: .trailing)
                .font(.caption2.weight(.medium))
                .frame(width: 64, alignment: .trailing)
                .foregroundStyle(.white)
        }
    }
}

#Preview("Кормление · блокировка", as: .content, using: CareActivityAttributes(
    eventID: UUID(), babyID: UUID()
)) {
    CareLiveActivityWidget()
} contentStates: {
    CareActivityAttributes.ContentState(kind: .breast, start: .now.addingTimeInterval(-263),
                                        side: .left, babyName: "Андрей")
}

#Preview("Сон · остров", as: .dynamicIsland(.expanded), using: CareActivityAttributes(
    eventID: UUID(), babyID: UUID()
)) {
    CareLiveActivityWidget()
} contentStates: {
    CareActivityAttributes.ContentState(kind: .sleep, start: .now.addingTimeInterval(-4542),
                                        side: nil, babyName: "Малыш")
}
