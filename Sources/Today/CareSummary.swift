import SwiftUI

struct CareSummaryActions {
    let isPending: (CareEvent) -> Bool
    let finish: (CareEvent) -> Void
    let switchSide: (CareEvent) -> Void
    let editStart: (CareEvent) -> Void
    let openFeedingReminder: () -> Void
    let activityVisibilityChanged: (CareEvent, Bool) -> Void
}

struct CareSummary<FeedingDialog: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let state: CareSummaryState
    let actions: CareSummaryActions
    let isRevealed: Bool
    var fixedNow: Date?
    let feedingDialogIsPresented: Binding<Bool>
    @ViewBuilder let feedingDialog: () -> FeedingDialog

    var body: some View {
        switch state.sleep {
        case let .sleeping(sleepEvents):
            sleepingContent(sleepEvents)
        case let .awake(wakeTime):
            awakeContent(wakeTime)
        case .empty:
            feedingOnlyContent
        }
    }

    @ViewBuilder
    private func sleepingContent(_ sleepEvents: [CareEvent]) -> some View {
        if case .empty = state.feeding {
            ForEach(sleepEvents) { sleepTimer($0) }
        } else {
            CareSummaryGroup {
                ForEach(sleepEvents) { sleepTimer($0) }
                sleepingFeedingContent
            }
        }
    }

    @ViewBuilder
    private var sleepingFeedingContent: some View {
        switch state.feeding {
        case .empty:
            EmptyView()
        case let .active(events):
            ForEach(events) { feedingTimer($0) }
        case let .last(date):
            lastFeedingCard(date)
        case let .upcoming(schedule):
            CompactStatusCard(
                kind: .feedingCountdown(
                    value: schedule.countdown(at: state.now),
                    caption: "в \(dueText(schedule.dueAt)) · Последнее \(elapsedText(schedule.lastFeeding)) назад"
                )
            )
        case let .overdue(since):
            feedingReminder(duration: elapsedText(since), style: .compact)
        }
    }

    @ViewBuilder
    private func awakeContent(_ wakeTime: Date) -> some View {
        let awakeDuration = elapsedText(wakeTime)
        let awakeStart = "с \(timeText(wakeTime))"

        switch state.feeding {
        case .empty:
            AwakeSummary(
                title: "После пробуждения",
                duration: awakeDuration,
                caption: awakeStart
            )
            .diaryCard(color: AppDesign.Palette.sleep)
        case let .active(events):
            CareSummaryGroup {
                awakeCompact(duration: awakeDuration, caption: awakeStart)
                ForEach(events) { feedingTimer($0) }
            }
        case let .last(date):
            CareSummaryGroup {
                awakeInset(duration: awakeDuration, caption: awakeStart)
                lastFeedingCard(date)
            }
        case let .upcoming(schedule):
            switch schedule.proximity(at: state.now) {
            case .balanced:
                BalancedCareSummary(
                    awakeDuration: awakeDuration,
                    awakeStart: awakeStart,
                    countdown: schedule.countdown(at: state.now),
                    due: dueText(schedule.dueAt),
                    lastFeedingAgo: elapsedText(schedule.lastFeeding)
                )
            case .soon:
                CareSummaryGroup {
                    awakeCompact(duration: awakeDuration, caption: awakeStart)
                    nextFeedingCard(schedule, inset: AppDesign.Spacing.row)
                }
            case .distant:
                CareSummaryGroup {
                    awakeInset(duration: awakeDuration, caption: awakeStart)
                    CompactStatusCard(
                        kind: .feedingCountdown(
                            value: schedule.countdown(at: state.now),
                            caption: "в \(dueText(schedule.dueAt)) · Последнее \(elapsedText(schedule.lastFeeding)) назад"
                        )
                    )
                }
            }
        case let .overdue(since):
            CareSummaryGroup {
                awakeCompact(duration: awakeDuration, caption: awakeStart)
                feedingReminder(duration: elapsedText(since), style: .compact)
            }
        }
    }

    @ViewBuilder
    private var feedingOnlyContent: some View {
        switch state.feeding {
        case .empty:
            EmptySummary(includesBreastfeeding: state.includesBreastfeeding)
        case let .active(events):
            ForEach(events) { feedingTimer($0) }
        case let .last(date):
            LastFeedingSummary(ago: "\(elapsedText(date)) назад")
        case let .upcoming(schedule):
            nextFeedingCard(schedule, inset: AppDesign.Spacing.contentInset)
        case let .overdue(since):
            feedingReminder(duration: elapsedText(since), style: .full)
        }
    }

    private func awakeCompact(duration: String, caption: String) -> some View {
        CompactStatusCard(kind: .awake(duration: duration, caption: caption))
    }

    private func awakeInset(duration: String, caption: String) -> some View {
        AwakeSummary(title: "После пробуждения", duration: duration, caption: caption)
            .diaryCard(color: AppDesign.Palette.sleep, inset: AppDesign.Spacing.row)
    }

    private func lastFeedingCard(_ date: Date) -> some View {
        CompactStatusCard(kind: .lastFeeding(caption: "\(elapsedText(date)) назад"))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("today.feeding.last")
    }

    private func nextFeedingCard(_ schedule: FeedingSchedule, inset: CGFloat) -> some View {
        NextFeedingSummary(
            value: schedule.countdown(at: state.now),
            due: dueText(schedule.dueAt),
            footnote: "Последнее кормление \(elapsedText(schedule.lastFeeding)) назад"
        )
        .diaryCard(color: AppDesign.Palette.feeding, inset: inset)
    }

    private func feedingReminder(duration: String, style: FeedingReminderStyle) -> some View {
        FeedingReminderCard(duration: duration, style: style) {
            feedingReminderButton
        }
    }

    private var feedingReminderButton: some View {
        PrimaryCardButton("Записать кормление", symbol: "plus") {
            actions.openFeedingReminder()
        }
        .accessibilityIdentifier("today.reminder.feed")
        .confirmationDialog("Кормление", isPresented: feedingDialogIsPresented, titleVisibility: .visible) {
            feedingDialog()
        }
    }

    private func feedingTimer(_ event: CareEvent) -> some View {
        let isPending = actions.isPending(event)
        return FeedingTimerCard(
            event: event,
            isPending: isPending,
            editStart: isPending ? nil : { actions.editStart(event) },
            finish: { actions.finish(event) },
            switchSide: { actions.switchSide(event) },
            fixedNow: fixedNow
        )
        .activeCardAppearance(enabled: isRevealed, backdrop: .clear)
        .id("activity.\(event.id.uuidString)")
        .onScrollVisibilityChange(threshold: 0.9) { visible in
            actions.activityVisibilityChanged(event, visible)
        }
        .transition(.asymmetric(insertion: .identity, removal: activeCardRemoval))
    }

    private func sleepTimer(_ event: CareEvent) -> some View {
        let isPending = actions.isPending(event)
        return SleepTimerCard(
            event: event,
            isPending: isPending,
            editStart: isPending ? nil : { actions.editStart(event) },
            finish: { actions.finish(event) },
            fixedNow: fixedNow
        )
        .activeCardAppearance(enabled: isRevealed, backdrop: .clear)
        .id("activity.\(event.id.uuidString)")
        .onScrollVisibilityChange(threshold: 0.9) { visible in
            actions.activityVisibilityChanged(event, visible)
        }
        .transition(.asymmetric(insertion: .identity, removal: activeCardRemoval))
    }

    private var activeCardRemoval: AnyTransition {
        guard AppDesign.Motion.animationsEnabled else { return .identity }
        if reduceMotion {
            return .opacity.animation(.linear(duration: 0.15))
        }
        return .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
    }

    private func elapsedText(_ date: Date) -> String {
        durationText(state.now.timeIntervalSince(date))
    }

    private func dueText(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private func timeText(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

extension CareSummary where FeedingDialog == EmptyView {
    init(
        state: CareSummaryState,
        actions: CareSummaryActions,
        isRevealed: Bool = true,
        fixedNow: Date? = nil
    ) {
        self.init(
            state: state,
            actions: actions,
            isRevealed: isRevealed,
            fixedNow: fixedNow,
            feedingDialogIsPresented: .constant(false),
            feedingDialog: { EmptyView() }
        )
    }
}
