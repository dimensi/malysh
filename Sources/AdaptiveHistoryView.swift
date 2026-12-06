import SwiftUI

struct AdaptiveHistoryView: View {
    let store: AppStore
    let edit: (CareEvent) -> Void
    let activityTarget: UUID?
    @Binding var activityScrollRequest: Int
    @State private var filter: EventKind?
    @State private var selectedEventID: UUID?
    @State private var handledActivityScrollRequest = 0

    private var filtered: [CareEvent] {
        store.events.filter { filter == nil || $0.kind == filter }
    }

    private var selectedEvent: CareEvent? {
        guard let selectedEventID else { return nil }
        return store.events.first {
            $0.id == selectedEventID && $0.babyID == store.selectedID && (filter == nil || $0.kind == filter)
        }
    }

    var body: some View {
        DiaryAdaptiveLayout { isExpanded in
            DiaryPanes(isExpanded: isExpanded) {
                historyList(isExpanded: isExpanded)
            } detail: {
                if let selectedEvent {
                    DiaryEventDetail(store: store, event: selectedEvent, edit: edit)
                        .id(selectedEvent.id)
                } else {
                    ContentUnavailableView(
                        "Запись не выбрана",
                        systemImage: "clock",
                        description: Text("Выберите запись в истории.")
                    )
                    .accessibilityIdentifier("history.detail.empty")
                }
            }
        }
        .navigationTitle("История")
        .onChange(of: selectedEvent?.id) {
            if selectedEvent == nil {
                selectedEventID = nil
            }
        }
    }

    private func historyList(isExpanded: Bool) -> some View {
        let calendar = Calendar.current
        let eventsByDay = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.start) }
        return ScrollViewReader { scrollProxy in
            List {
                Section {
                    Picker("Показать", selection: $filter) {
                        Text("Все события").tag(EventKind?.none)
                        ForEach(EventKind.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                    }
                    .accessibilityIdentifier("history.filter")
                }
                if eventsByDay.isEmpty {
                    ContentUnavailableView(
                        "Пока нет записей",
                        systemImage: "clock",
                        description: Text("Новые события появятся здесь.")
                    )
                }
                ForEach(eventsByDay.keys.sorted(by: >), id: \.self) { day in
                    Section(day.formatted(date: .complete, time: .omitted)) {
                        ForEach(eventsByDay[day, default: []]) { event in
                            eventRow(event, isExpanded: isExpanded)
                        }
                    }
                }
            }
            .padding(.trailing, isExpanded ? AppDesign.Spacing.contentInset : 0)
            .onAppear { handleActivityScroll(using: scrollProxy) }
            .onChange(of: activityScrollRequest) { handleActivityScroll(using: scrollProxy) }
        }
    }

    private func eventRow(_ event: CareEvent, isExpanded: Bool) -> some View {
        let isSelected = isExpanded && event.id == selectedEventID
        return EventRow(event: event, authorLabel: store.eventAuthorLabel(for: event)) {
            selectedEventID = event.id
            if !isExpanded {
                edit(event)
            }
        }
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: AppDesign.Radius.card)
                    .fill(AppDesign.Palette.accent.opacity(0.12))
                    .padding(.horizontal, -AppDesign.Spacing.group)
                    .padding(.vertical, -AppDesign.Spacing.related)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isExpanded ? "Показывает подробности справа" : "Открыть запись")
        .id(event.id)
        .swipeActions {
            Button("Удалить", role: .destructive) { store.perform { try store.delete(event) } }
        }
    }

    private func handleActivityScroll(using scrollProxy: ScrollViewProxy) {
        let request = activityScrollRequest
        guard let activityTarget, handledActivityScrollRequest != request else { return }
        handledActivityScrollRequest = request
        filter = nil
        selectedEventID = activityTarget
        let diaryID = store.selectedID
        Task { @MainActor in
            await Task.yield()
            guard request == activityScrollRequest, store.selectedID == diaryID else { return }
            scrollProxy.scrollTo(activityTarget, anchor: .center)
        }
    }
}
