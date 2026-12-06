import SwiftUI

struct TodayRecentPane: View {
    let store: AppStore
    @Binding var selectedID: UUID?
    let openHistory: () -> Void
    let edit: (CareEvent) -> Void

    private var selectedEvent: CareEvent? {
        guard let selectedID else { return nil }
        return store.selectedEvent(id: selectedID)
    }

    var body: some View {
        if let selectedEvent {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    selectedID = nil
                } label: {
                    Label("Последние события", systemImage: "chevron.backward")
                        .frame(minHeight: AppDesign.Metrics.minimumTouch)
                }
                .padding(.horizontal, AppDesign.Spacing.contentInset)
                .accessibilityIdentifier("today.recent.back")
                DiaryEventDetail(store: store, event: selectedEvent, edit: edit)
            }
        } else {
            ScrollView {
                TodayRecentEvents(store: store, openHistory: openHistory) { event in
                    selectedID = event.id
                }
                .padding(AppDesign.Spacing.contentInset)
            }
        }
    }
}

struct TodayRecentEvents: View {
    let store: AppStore
    let openHistory: () -> Void
    let openEvent: (CareEvent) -> Void

    var body: some View {
        let recent = store.recentEvents
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            HStack {
                Text("Последние события").font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: AppDesign.Spacing.group)
                Button("Все", action: openHistory)
                    .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
                    .accessibilityLabel("Все события")
            }
            if recent.isEmpty {
                Text("Первый день вашей истории").font(.headline)
                Text("Запишите кормление, смену подгузника или начало сна. Всё сохранится на iPhone сразу.")
                    .foregroundStyle(.secondary)
            } else {
                TimelineView(.everyMinute) { _ in
                    let now = Date.now
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                        ForEach(recent) { event in
                            EventRow(event: event, authorLabel: store.eventAuthorLabel(for: event),
                                     referenceDate: now)
                            {
                                openEvent(event)
                            }
                            if event.id != recent.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }
}
