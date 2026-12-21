import SwiftUI

struct AdaptiveHistoryView: View {
    let store: AppStore
    let edit: (CareEvent) -> Void
    let activityTarget: UUID?
    @Binding var activityScrollRequest: Int
    @State private var filter: EventKind?
    @State private var selectedEventID: UUID?
    @State private var handledActivityScrollRequest = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedEvent: CareEvent? {
        guard let selectedEventID, let event = store.selectedEvent(id: selectedEventID),
              filter == nil || event.kind == filter
        else { return nil }
        return event
    }

    private var detailTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98))
    }

    private var selectionAnimation: Animation {
        reduceMotion ? .linear(duration: 0.15) : AppDesign.Motion.state
    }

    var body: some View {
        DiaryAdaptiveLayout { isExpanded in
            DiaryPanes(isExpanded: isExpanded) {
                historyList(isExpanded: isExpanded)
            } detail: {
                ZStack {
                    if let selectedEvent {
                        let isPending = store.isPendingPartnerEvent(selectedEvent.id)
                        DiaryEventDetail(
                            store: store,
                            event: selectedEvent,
                            edit: edit,
                            onDelete: isPending ? nil : {
                                Task { await store.deleteEventFromUIReportingErrors(selectedEvent) }
                                if store.selectedEvent(id: selectedEvent.id) == nil {
                                    selectedEventID = nil
                                }
                            },
                            isPending: isPending
                        )
                        .id(selectedEvent.id)
                        .transition(detailTransition)
                    } else {
                        ContentUnavailableView(
                            "Запись не выбрана",
                            systemImage: "clock",
                            description: Text("Выберите запись в истории.")
                        )
                        .accessibilityIdentifier("history.detail.empty")
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(selectionAnimation, value: selectedEvent?.id)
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
        let eventsByDay = filter.map { kind in
            store.daySections.mapValues { events in events.filter { $0.kind == kind } }
                .filter { !$0.value.isEmpty }
        } ?? store.daySections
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
        .listRowBackground(
            ZStack {
                Color(uiColor: .secondarySystemGroupedBackground)
                if isSelected {
                    Color(uiColor: .tertiarySystemFill)
                }
            }
        )
        .animation(selectionAnimation, value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(isExpanded ? "Показывает подробности справа" : "Открыть запись")
        .id(event.id)
        .swipeActions {
            // A pending partner row has no local row to delete.
            if !store.isPendingPartnerEvent(event.id) {
                Button("Удалить", role: .destructive) { Task { await store.deleteEventFromUIReportingErrors(event) } }
                    .tint(AppDesign.Palette.error)
            }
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
