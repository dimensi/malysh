import SwiftUI

struct DiaryEventDetail: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @State private var confirmsDelete = false
    let store: AppStore
    let event: CareEvent
    let edit: (CareEvent) -> Void
    var onDelete: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                header

                if event.isActive {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        information(now: context.date)
                    }
                } else {
                    information(now: .now)
                }
            }
            .padding(AppDesign.Spacing.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !event.isActive {
                    Button("Изменить", systemImage: "pencil") { edit(event) }
                        .accessibilityIdentifier("event.detail.edit")
                }
            }
            if onDelete != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Удалить запись", systemImage: "trash", role: .destructive) {
                        confirmsDelete = true
                    }
                    .accessibilityIdentifier("event.detail.delete")
                }
            }
        }
        .alert("Удалить запись?", isPresented: $confirmsDelete) {
            Button("Удалить", role: .destructive) { onDelete?() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Запись будет удалена без возможности восстановления.")
        }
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
                field(
                    event.isActive ? "Спит сейчас" : "Продолжительность",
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
