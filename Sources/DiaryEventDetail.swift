import SwiftUI

struct DiaryEventDetail: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @State private var confirmsDelete = false
    @State private var adjustingStart: CareEvent?
    @State private var stoolObservationContext = StoolObservationContext()
    let store: AppStore
    let event: CareEvent
    let edit: (CareEvent) -> Void
    var onDelete: (() -> Void)?
    /// A pending partner event has no local row: it is displayed read-only until
    /// the CloudKit import lands, so editing and deleting stay hidden.
    var isPending: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                header

                if isPending {
                    pendingSyncBanner
                }

                if event.isActive {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        information(now: context.date)
                    }
                } else {
                    information(now: .now)
                }

                if event.kind == .diaper, event.diaperType != .wet {
                    let observations = stoolObservationContext.observations(
                        for: event,
                        store: store,
                        calendar: calendar
                    )
                    ForEach(observations, id: \.field) { observation in
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                            StoolObservationHint(observation: observation)
                        }
                        .diaryCard(color: AppDesign.Palette.cardBackground)
                    }
                }
            }
            .padding(AppDesign.Spacing.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(StoolHistoryLoader(event: event, store: store, context: $stoolObservationContext))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !isPending {
                    if event.isActive {
                        Button("Изменить время начала", systemImage: "pencil") {
                            adjustingStart = store.selectedEvent(id: event.id) ?? event
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("Изменить время начала")
                        .accessibilityIdentifier("event.detail.editStart")
                    } else {
                        Button("Изменить", systemImage: "pencil") { edit(event) }
                            .accessibilityIdentifier("event.detail.edit")
                    }
                }
            }
            if !isPending, onDelete != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Удалить запись", systemImage: "trash", role: .destructive) {
                        confirmsDelete = true
                    }
                    .accessibilityIdentifier("event.detail.delete")
                }
            }
        }
        .alert("Удалить запись?", isPresented: deleteConfirmation) {
            Button("Удалить", role: .destructive) { onDelete?() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Запись будет удалена без возможности восстановления.")
        }
        .sheet(item: $adjustingStart) { current in
            ActiveTimerStartEditor(store: store, event: current)
        }
    }

    /// A pending overlay must not confirm a destructive action even if its
    /// canonical row disappeared while the alert state was already set.
    private var deleteConfirmation: Binding<Bool> {
        Binding(
            get: { !isPending && confirmsDelete },
            set: { confirmsDelete = $0 }
        )
    }

    private var pendingSyncBanner: some View {
        Label("Ожидает синхронизации с iCloud", systemImage: "icloud")
            .font(.subheadline)
            .foregroundStyle(AppDesign.Palette.secondaryText)
            .accessibilityIdentifier("event.detail.pending")
    }

    private var header: some View {
        Label {
            Text(event.kind.label)
                .font(.title2.bold())
                .accessibilityIdentifier("event.detail.title")
        } icon: {
            Image(systemName: event.kind.symbol)
                .font(.title3)
                .frame(width: AppDesign.Metrics.minimumTouch, height: AppDesign.Metrics.minimumTouch)
                .background(event.kind.tint, in: Circle())
                .accessibilityHidden(true)
        }
        .accessibilityAddTraits(.isHeader)
    }

    private func information(now: Date) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            field(event.kind == .sleep || event.kind == .breast ? "Начало" : "Время", value: formattedDate(event.start))

            switch event.kind {
            case .sleep:
                if let end = event.end {
                    field("Пробуждение", value: formattedDate(end))
                }
                if event.sleepSessionID != nil {
                    Label("Часть сна с паузами", systemImage: "link")
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                }
                field(
                    event.isActive ? (event.isSleepPaused ? "Сон на паузе" : "Спит сейчас") : "Продолжительность",
                    value: event.end == nil ? durationText(event.elapsed(now: now)) : event.detail
                )
            case .breast:
                if let end = event.end {
                    field("Окончание", value: formattedDate(end))
                }
                let durations = event.breastDurations(now: now)
                field("Левая грудь", value: durationText(durations.left))
                field("Правая грудь", value: durationText(durations.right))
            case .bottle:
                field("Содержимое", value: event.bottleType.label)
                field("Объём", value: "\(event.volumeML) мл")
            case .diaper:
                field("Тип", value: event.diaperType.label)
                if let details = event.stoolDetails {
                    field("Подробности стула", value: details.recordedLabels.joined(separator: "\n"))
                }
            }

            if let author = store.eventAuthorLabel(for: event) {
                field("Автор", value: author)
            }
            if let editor = event.lastEditedBy {
                field("Последний редактор", value: store.authorLabel(for: editor, babyID: event.babyID))
            }
            if !event.note.isEmpty {
                field("Заметка", value: event.note)
            }
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    private func field(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(title)
                .font(AppDesign.Typography.detail)
                .foregroundStyle(AppDesign.Palette.secondaryText)
            Text(value)
        }
        .accessibilityElement(children: .combine)
    }

    private func formattedDate(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .abbreviated,
                time: .shortened,
                locale: locale,
                calendar: calendar,
                timeZone: timeZone
            )
        )
    }
}
