import SwiftUI

struct TodayRecentPane: View {
    let store: AppStore
    @Binding var selectedID: UUID?
    let openHistory: () -> Void
    let edit: (CareEvent) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedEvent: CareEvent? {
        guard let selectedID else { return nil }
        return store.selectedEvent(id: selectedID)
    }

    private var paneTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity, removal: .identity)
    }

    private var selectionAnimation: Animation {
        reduceMotion ? .linear(duration: 0.15) : .easeInOut(duration: 0.2)
    }

    var body: some View {
        ZStack {
            if let selectedEvent {
                DiaryEventDetail(
                    store: store,
                    event: selectedEvent,
                    edit: edit,
                    onDelete: {
                        store.perform { try store.delete(selectedEvent) }
                        if store.selectedEvent(id: selectedEvent.id) == nil {
                            selectedID = nil
                        }
                    }
                )
                .transition(paneTransition)
            } else {
                ScrollView {
                    TodayRecentEvents(store: store, openHistory: openHistory) { event in
                        selectedID = event.id
                    }
                    .padding(AppDesign.Spacing.contentInset)
                }
                .transition(paneTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(selectionAnimation, value: selectedID)
        .toolbar {
            if selectedEvent != nil {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        selectedID = nil
                    } label: {
                        Label("Последние события", systemImage: "chevron.backward")
                    }
                    .accessibilityIdentifier("today.recent.back")
                }
            }
        }
    }
}

struct TodayRecentEvents: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let store: AppStore
    let openHistory: () -> Void
    let openEvent: (CareEvent) -> Void

    private var recentAnimation: Animation {
        reduceMotion ? .linear(duration: 0.15) : AppDesign.Motion.state
    }

    var body: some View {
        let recent = store.recentEvents
        let recentIDs = recent.map(\.id)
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
                            .transition(.opacity)
                            .contextMenu {
                                Button("Удалить", systemImage: "trash", role: .destructive) {
                                    store.perform { try store.delete(event) }
                                }
                            }
                            if event.id != recent.last?.id {
                                Divider()
                            }
                        }
                    }
                    .animation(recentAnimation, value: recentIDs)
                }
            }
        }
    }
}
