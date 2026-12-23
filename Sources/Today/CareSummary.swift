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
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone

    let state: CareSummaryState
    let actions: CareSummaryActions
    let isRevealed: Bool
    var fixedNow: Date?
    let feedingDialogIsPresented: Binding<Bool>
    @ViewBuilder let feedingDialog: () -> FeedingDialog

    var body: some View {
        if let balanced = balancedAwakeSummary {
            BalancedCareSummary(
                awakeDuration: elapsedText(balanced.wakeTime),
                awakeStart: String(localized: "с \(clockText(balanced.wakeTime))"),
                countdown: balanced.schedule.countdown(at: state.now),
                due: clockText(balanced.schedule.dueAt),
                lastFeedingAgo: elapsedText(balanced.schedule.lastFeeding)
            )
        } else {
            // Sleep and feeding keep fixed slots while only the group chrome follows their presence.
            // Rebuilding this container would replay the active card's flip animation.
            CareSummaryGroup(grouped: state.sleep != .empty && state.feeding != .empty) {
                sleepContent
                feedingContent
            }
        }
    }

    @ViewBuilder
    private var sleepContent: some View {
        switch state.sleep {
        case let .sleeping(sleepEvents):
            ForEach(sleepEvents) { sleepTimer($0) }
        case let .awake(wakeTime):
            awakeSummary(wakeTime)
        case .empty:
            EmptyView()
        }
    }

    @ViewBuilder
    private var feedingContent: some View {
        switch state.feeding {
        case .empty:
            if case .empty = state.sleep {
                EmptySummary(includesBreastfeeding: state.includesBreastfeeding)
            }
        case let .active(events):
            ForEach(events) { feedingTimer($0) }
        case let .last(date):
            if case .empty = state.sleep {
                LastFeedingSummary(ago: String(localized: "\(elapsedText(date)) назад"))
            } else {
                lastFeedingCard(date)
            }
        case let .upcoming(schedule):
            if case .empty = state.sleep {
                nextFeedingCard(schedule, inset: AppDesign.Spacing.contentInset)
            } else if case .sleeping = state.sleep {
                compactFeedingCountdown(schedule)
            } else {
                switch schedule.proximity(at: state.now) {
                case .balanced:
                    EmptyView()
                case .soon:
                    nextFeedingCard(schedule, inset: AppDesign.Spacing.row)
                case .distant:
                    compactFeedingCountdown(schedule)
                }
            }
        case let .overdue(schedule):
            feedingReminder(
                duration: elapsedText(schedule.lastFeeding),
                style: state.sleep == .empty ? .full : .compact
            )
        }
    }

    private var balancedAwakeSummary: (wakeTime: Date, schedule: FeedingSchedule)? {
        guard case let .awake(wakeTime) = state.sleep,
              case let .upcoming(schedule) = state.feeding,
              case .balanced = schedule.proximity(at: state.now)
        else {
            return nil
        }
        return (wakeTime, schedule)
    }

    @ViewBuilder
    private func awakeSummary(_ wakeTime: Date) -> some View {
        let awakeDuration = elapsedText(wakeTime)
        let awakeStart = String(localized: "с \(clockText(wakeTime))")

        switch state.feeding {
        case .empty:
            AwakeSummary(
                title: "После пробуждения",
                duration: awakeDuration,
                caption: awakeStart
            )
            .diaryCard(color: AppDesign.Palette.sleep)
        case .active:
            awakeCompact(duration: awakeDuration, caption: awakeStart)
        case .last:
            awakeInset(duration: awakeDuration, caption: awakeStart)
        case let .upcoming(schedule):
            switch schedule.proximity(at: state.now) {
            case .balanced:
                EmptyView()
            case .soon:
                awakeCompact(duration: awakeDuration, caption: awakeStart)
            case .distant:
                awakeInset(duration: awakeDuration, caption: awakeStart)
            }
        case .overdue:
            awakeCompact(duration: awakeDuration, caption: awakeStart)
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
        CompactStatusCard(kind: .lastFeeding(caption: String(localized: "\(elapsedText(date)) назад")))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("today.feeding.last")
    }

    private func compactFeedingCountdown(_ schedule: FeedingSchedule) -> some View {
        CompactStatusCard(
            kind: .feedingCountdown(
                value: schedule.countdown(at: state.now),
                caption: String(
                    localized: "в \(clockText(schedule.dueAt)) · Последнее \(elapsedText(schedule.lastFeeding)) назад"
                )
            )
        )
    }

    private func nextFeedingCard(_ schedule: FeedingSchedule, inset: CGFloat) -> some View {
        NextFeedingSummary(
            value: schedule.countdown(at: state.now),
            due: clockText(schedule.dueAt),
            footnote: String(
                localized: "Последнее кормление \(elapsedText(schedule.lastFeeding)) назад"
            )
        )
        .diaryCard(color: AppDesign.Palette.feeding, inset: inset)
    }

    private func feedingReminder(duration: String, style: FeedingReminderStyle) -> some View {
        FeedingReminderCard(duration: duration, style: style) {
            feedingReminderButton
        }
    }

    private var feedingReminderButton: some View {
        PrimaryCardButton(String(localized: "Записать кормление"), symbol: "plus") {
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

    private func clockText(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar,
                             timeZone: timeZone)
        )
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
