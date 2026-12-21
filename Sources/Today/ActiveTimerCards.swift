import SwiftUI

private func timerClockText(_ elapsed: TimeInterval) -> String {
    let total = Int(elapsed)
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let seconds = total % 60
    if hours > 0 {
        return "\(hours):\(String(format: "%02d:%02d", minutes, seconds))"
    }
    return "\(minutes):\(String(format: "%02d", seconds))"
}

private struct TimerCardHeader: View {
    @ScaledMetric(relativeTo: .title3) private var iconColumnWidth: CGFloat = 24
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone

    let event: CareEvent
    let symbol: String
    let title: String
    var subtitle: String?
    let isPending: Bool
    let editStart: (() -> Void)?
    let now: Date

    var body: some View {
        HStack(alignment: .center, spacing: AppDesign.Spacing.group) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(minWidth: iconColumnWidth, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppDesign.Typography.itemTitle)
                if let subtitle {
                    Text(subtitle)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(CardAppearance.meta)
                }
            }
            Spacer(minLength: 0)
            if let editStart, !isPending {
                SecondaryCardButton(
                    symbol: "pencil",
                    accessibilityLabel: "Изменить время начала",
                    action: editStart
                )
                .accessibilityValue(Text(activeTimerStartText(
                    for: event.start,
                    now: now,
                    locale: locale,
                    calendar: calendar,
                    timeZone: timeZone
                )))
                .accessibilityHint(Text("Открыть изменение времени начала"))
                .accessibilityIdentifier("timer.start.\(event.id.uuidString)")
            }
        }
    }
}

private struct PendingSyncLabel: View {
    var body: some View {
        Label("Ожидает синхронизации", systemImage: "icloud")
            .font(AppDesign.Typography.note)
            .foregroundStyle(AppDesign.Palette.secondaryText)
    }
}

private struct BreastfeedingStats: View {
    let left: String
    let right: String
    var showsRows = false

    var body: some View {
        if showsRows {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                sideRow(title: "Левая", value: left)
                sideRow(title: "Правая", value: right)
            }
        } else {
            HStack(alignment: .bottom, spacing: AppDesign.Spacing.contentInset) {
                side(title: "Левая", value: left)
                side(title: "Правая", value: right)
            }
        }
    }

    private func side(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(CardAppearance.meta)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
    }

    private func sideRow(title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.group) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(CardAppearance.meta)
            Spacer(minLength: 0)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
    }
}

struct FeedingTimerActions: View {
    let isPending: Bool
    let finish: () -> Void
    let switchSide: () -> Void
    let finishIdentifier: String
    let switchIdentifier: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppDesign.Spacing.group) {
                switchSideButton(title: "Сменить", inlineLabel: true)
                PrimaryCardButton(
                    "Завершить",
                    symbol: "checkmark.circle.fill",
                    inlineLabel: true,
                    action: finish
                )
                .accessibilityLabel(Text("Завершить кормление"))
                .accessibilityIdentifier(finishIdentifier)
            }
            VStack(spacing: AppDesign.Spacing.row) {
                switchSideButton(title: "Сменить грудь", inlineLabel: false)
                PrimaryCardButton(
                    "Завершить кормление",
                    symbol: "checkmark.circle.fill",
                    action: finish
                )
                .accessibilityIdentifier(finishIdentifier)
            }
        }
    }

    private func switchSideButton(title: String, inlineLabel: Bool) -> some View {
        SecondaryCardButton(
            title,
            symbol: "arrow.left.arrow.right",
            inlineLabel: inlineLabel,
            accessibilityLabel: "Сменить грудь",
            action: switchSide
        )
        .disabled(isPending)
        .accessibilityIdentifier(switchIdentifier)
    }
}

struct FeedingTimerCard: View {
    let event: CareEvent
    let isPending: Bool
    let editStart: (() -> Void)?
    let finish: () -> Void
    let switchSide: () -> Void
    var fixedNow: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = fixedNow ?? context.date
            let sides = event.breastDurations(now: now)
            VStack(alignment: .leading, spacing: 0) {
                TimerCardHeader(
                    event: event,
                    symbol: "heart.fill",
                    title: "Кормление",
                    subtitle: "\(event.side.label.lowercased()) грудь",
                    isPending: isPending,
                    editStart: editStart,
                    now: now
                )
                if isPending {
                    PendingSyncLabel()
                        .padding(.top, AppDesign.Spacing.related)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: AppDesign.Spacing.row) {
                        timerText(now: now)
                        Spacer(minLength: AppDesign.Spacing.group)
                        BreastfeedingStats(left: durationText(sides.left), right: durationText(sides.right))
                    }
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                        timerText(now: now)
                        BreastfeedingStats(
                            left: durationText(sides.left),
                            right: durationText(sides.right),
                            showsRows: true
                        )
                    }
                }
                .padding(.top, AppDesign.Spacing.group)
                ActiveTimerStartLine(
                    start: event.start,
                    now: now,
                    isHiddenFromAccessibility: editStart != nil && !isPending
                )
                .padding(.top, AppDesign.Spacing.related)
                FeedingTimerActions(
                    isPending: isPending,
                    finish: finish,
                    switchSide: switchSide,
                    finishIdentifier: "timer.finish.\(event.id.uuidString)",
                    switchIdentifier: "timer.switch.\(event.id.uuidString)"
                )
                .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.feeding)
        }
    }

    private func timerText(now: Date) -> some View {
        Group {
            if fixedNow != nil {
                Text(timerClockText(event.elapsed(now: now)))
            } else {
                Text(event.start, style: .timer)
            }
        }
        .font(.largeTitle.bold())
        .monospacedDigit()
        .accessibilityLabel("Прошло \(durationText(event.elapsed(now: now)))")
    }
}

struct SleepTimerCard: View {
    let event: CareEvent
    let isPending: Bool
    let editStart: (() -> Void)?
    let finish: () -> Void
    var fixedNow: Date?
    var changePause: (() -> Void)? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = fixedNow ?? context.date
            VStack(alignment: .leading, spacing: 0) {
                TimerCardHeader(
                    event: event,
                    symbol: event.isSleepPaused ? "pause.circle.fill" : "moon.zzz.fill",
                    title: event.isSleepPaused ? "Сон на паузе" : "Малыш спит",
                    isPending: isPending,
                    editStart: editStart,
                    now: now
                )
                if isPending {
                    PendingSyncLabel()
                        .padding(.top, AppDesign.Spacing.related)
                }
                Group {
                    if let origin = event.sleepTimerOrigin, fixedNow == nil {
                        Text(origin, style: .timer)
                    } else {
                        Text(timerClockText(event.sleepElapsed(at: now)))
                    }
                }
                .font(.largeTitle.bold())
                .monospacedDigit()
                .padding(.top, AppDesign.Spacing.group)
                .accessibilityLabel("Время сна: \(durationText(event.sleepElapsed(at: now)))")
                if let pauseStartedAt = event.sleepSession?.pauseStartedAt {
                    Text("Пауза: \(durationText(now.timeIntervalSince(pauseStartedAt)))")
                        .foregroundStyle(.secondary)
                        .padding(.top, AppDesign.Spacing.related)
                }
                if let count = event.sleepSession?.completedPauseCount, count > 0 {
                    Label("\(count) пробужд.", systemImage: "sun.horizon")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                        .padding(.top, AppDesign.Spacing.related)
                }
                ActiveTimerStartLine(
                    start: event.start,
                    now: now,
                    isHiddenFromAccessibility: editStart != nil && !isPending
                )
                .padding(.top, AppDesign.Spacing.related)
                if let changePause {
                    Button(action: changePause) {
                        Label(event.isSleepPaused ? "Продолжить сон" : "Пауза",
                              systemImage: event.isSleepPaused ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("timer.sleep.pause")
                    .padding(.top, AppDesign.Spacing.contentInset)
                }
                PrimaryCardButton(
                    "Завершить сон",
                    symbol: "sun.max.fill",
                    action: finish
                )
                .accessibilityIdentifier("timer.finish.\(event.id.uuidString)")
                .padding(.top, AppDesign.Spacing.contentInset)
            }
            .diaryCard(color: AppDesign.Palette.sleep)
        }
    }
}
