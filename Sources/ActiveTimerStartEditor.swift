import SwiftUI

/// A readable absolute start for an active timer. The day is shown whenever
/// the start is not today, so a correction across midnight is unambiguous.
func activeTimerStartText(for start: Date, now: Date, locale: Locale = .current,
                          calendar: Calendar = .current, timeZone: TimeZone = .current) -> String
{
    let time = start.formatted(Date.FormatStyle(
        date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: timeZone
    ))
    if calendar.isDate(start, inSameDayAs: now) {
        return "Начало в \(time)"
    }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(start, inSameDayAs: yesterday)
    {
        return "Начало вчера в \(time)"
    }
    let date = start.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
        .day().month(.abbreviated).year())
    return "Начало \(date) в \(time)"
}

/// The corner pencil shared by every active-timer card. It stays a full
/// minimum-touch target without reserving an extra row in the card.
struct ActiveTimerEditButton: View {
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    let start: Date
    let now: Date
    let identifier: String
    let action: () -> Void

    var body: some View {
        let text = activeTimerStartText(for: start, now: now, locale: locale, calendar: calendar,
                                        timeZone: timeZone)
        Button(action: action) {
            Image(systemName: "pencil")
                .font(.title3)
                .frame(width: AppDesign.Metrics.minimumTouch, height: AppDesign.Metrics.minimumTouch)
                .background(
                    AppDesign.Palette.accent.opacity(0.14),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(AppDesign.Palette.accent)
        .accessibilityLabel("Изменить время начала")
        .accessibilityValue(Text(text))
        .accessibilityHint("Открыть изменение времени начала")
        .accessibilityIdentifier(identifier)
    }
}

/// The compact start line is informational so it keeps its text height; the
/// 44 pt corner pencil carries the edit action without making this row a
/// smaller-than-minimum touch target.
struct ActiveTimerStartLine: View {
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    let start: Date
    let now: Date

    var body: some View {
        let text = activeTimerStartText(for: start, now: now, locale: locale, calendar: calendar,
                                        timeZone: timeZone)
        Text(text)
            .font(AppDesign.Typography.detail)
            .foregroundStyle(AppDesign.Palette.primaryText.opacity(0.72))
            .accessibilityHidden(true)
    }
}

struct ActiveTimerStartEditor: View {
    private struct Preview {
        let candidate: CareEvent?
        let error: String?
        let overlaps: [CareEvent]
    }

    private enum PresentedAlert: Identifiable {
        case conflict
        case overlap(String)
        case error(String)

        var id: String {
            switch self {
            case .conflict: "conflict"
            case .overlap: "overlap"
            case .error: "error"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone

    private let store: AppStore
    @State private var original: CareEvent
    @State private var selectedStart: Date
    @State private var presentedAlert: PresentedAlert?
    @State private var confirmedOverlapIDs: Set<UUID> = []
    @State private var isSaving = false

    init(store: AppStore, event: CareEvent) {
        self.store = store
        _original = State(initialValue: event)
        _selectedStart = State(initialValue: event.start)
    }

    var body: some View {
        NavigationStack {
            TimelineView(.everyMinute) { _ in
                // TimelineView fires on minute boundaries; the real current
                // date keeps a just-started timer from looking like the future.
                let now = Date()
                let result = validation(now: now)
                Form {
                    Section("Быстрые корректировки") {
                        quickAdjustments
                    }

                    Section("Новое время начала") {
                        DatePicker(
                            "Начало",
                            selection: $selectedStart,
                            in: ...now,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                        .accessibilityIdentifier("timer.start.date")
                        if let error = result.error {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(AppDesign.Palette.error)
                                .accessibilityIdentifier("timer.start.validation")
                        }
                    }

                    Section("Предпросмотр") {
                        if let candidate = result.candidate {
                            Text("Продолжительность — \(durationText(candidate.elapsed(now: now)))")
                                .monospacedDigit()
                                .accessibilityIdentifier("timer.start.preview")
                            if candidate.kind == .breast {
                                let durations = candidate.breastDurations(now: now)
                                Text(
                                    "Левая — \(durationText(durations.left)) · Правая — \(durationText(durations.right))"
                                )
                                .font(AppDesign.Typography.detail)
                                .foregroundStyle(AppDesign.Palette.secondaryText)
                                .accessibilityIdentifier("timer.start.preview.sides")
                            }
                            if !result.overlaps.isEmpty {
                                Label(overlapText(result.overlaps, now: now), systemImage: "exclamationmark.triangle")
                                    .font(.footnote)
                                    .foregroundStyle(AppDesign.Palette.secondaryText)
                                    .accessibilityIdentifier("timer.start.overlap")
                            }
                        } else {
                            Text("—")
                                .foregroundStyle(AppDesign.Palette.secondaryText)
                        }
                    }
                }
            }
            .navigationTitle("Изменить время начала")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("timer.start.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить", systemImage: "checkmark") { requestSave() }
                        .labelStyle(.iconOnly)
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("timer.start.save")
                }
            }
            .alert(item: $presentedAlert) { alert in
                switch alert {
                case .conflict:
                    Alert(
                        title: Text("Таймер изменился"),
                        message: Text(
                            "Таймер завершили, удалили или изменили на другом устройстве. Обновите данные, чтобы не перезаписать чужие изменения."
                        ),
                        primaryButton: .default(Text("Обновить")) { refreshFromStore() },
                        secondaryButton: .cancel(Text("Закрыть")) { dismiss() }
                    )
                case let .overlap(message):
                    Alert(
                        title: Text("Пересечение сна"),
                        message: Text(
                            "\(message)\nСон в статистике учитывается без двойного счёта. Можно сохранить новое время начала."
                        ),
                        primaryButton: .default(Text("Сохранить")) { confirmOverlap() },
                        secondaryButton: .cancel(Text("Изменить время"))
                    )
                case let .error(message):
                    Alert(
                        title: Text("Не удалось сохранить"),
                        message: Text(message),
                        dismissButton: .default(Text("Понятно"))
                    )
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var quickAdjustments: some View {
        LazyVGrid(
            columns: quickColumns,
            spacing: AppDesign.Spacing.group
        ) {
            ForEach([5, 10, 15, 30], id: \.self) { minutes in
                Button {
                    selectedStart = selectedStart.addingTimeInterval(-Double(minutes * 60))
                } label: {
                    Text("−\(minutes) мин")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppDesign.Palette.primaryText)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                        .background(
                            AppDesign.Palette.accent.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(CardPressStyle(pressedScale: 0.97))
                .accessibilityLabel("Уменьшить время начала на \(minutes) минут")
                .accessibilityIdentifier("timer.start.quick.\(minutes)")
            }
        }
    }

    private var quickColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: AppDesign.Spacing.group)]
        }
        let count = dynamicTypeSize <= .large ? 4 : 2
        return Array(repeating: GridItem(.flexible(), spacing: AppDesign.Spacing.group), count: count)
    }

    private func validation(now: Date) -> Preview {
        do {
            let candidate = try original.adjustingActiveStart(to: selectedStart, now: now)
            let overlaps = original.kind == .sleep
                ? store.overlappingSleeps(forEventID: original.id, newStart: selectedStart, now: now)
                : []
            return Preview(candidate: candidate, error: nil, overlaps: overlaps)
        } catch {
            return Preview(candidate: nil, error: error.localizedDescription, overlaps: [])
        }
    }

    private func overlapText(_ overlaps: [CareEvent], now: Date) -> String {
        let time = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar,
                                    timeZone: timeZone)
        let ranges = overlaps.prefix(3).map {
            "\($0.start.formatted(time))–\(($0.end ?? now).formatted(time))"
        }.joined(separator: ", ")
        let suffix = overlaps.count > 3 ? " и ещё \(overlaps.count - 3)" : ""
        return "Пересекается со сном: \(ranges)\(suffix)"
    }

    private func requestSave() {
        let now = Date()
        let result = validation(now: now)
        if let error = result.error {
            presentedAlert = .error(error)
            return
        }
        if !result.overlaps.isEmpty {
            confirmedOverlapIDs = Set(result.overlaps.map(\.id))
            presentedAlert = .overlap(overlapText(result.overlaps, now: now))
            return
        }
        commit(now: now)
    }

    private func confirmOverlap() {
        let now = Date()
        let result = validation(now: now)
        if let error = result.error {
            presentedAlert = .error(error)
            return
        }
        let currentIDs = Set(result.overlaps.map(\.id))
        if !currentIDs.subtracting(confirmedOverlapIDs).isEmpty {
            confirmedOverlapIDs = currentIDs
            let message = overlapText(result.overlaps, now: now)
            presentedAlert = nil
            Task { @MainActor in
                await Task.yield()
                presentedAlert = .overlap(message)
            }
            return
        }
        commit(now: now)
    }

    private func commit(now: Date) {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try store.adjustActiveStart(
                eventID: original.id,
                babyID: original.babyID,
                to: selectedStart,
                expected: original,
                now: now
            )
            presentedAlert = nil
            dismiss()
        } catch let error as ChildProfileError {
            if case .conflict = error {
                presentedAlert = .conflict
            } else {
                presentedAlert = .error(error.localizedDescription)
            }
        } catch {
            presentedAlert = .error(error.localizedDescription)
        }
    }

    private func refreshFromStore() {
        guard let current = store.selectedEvent(id: original.id),
              current.kind == original.kind, current.end == nil
        else {
            dismiss()
            return
        }
        original = current
        selectedStart = current.start
    }
}
