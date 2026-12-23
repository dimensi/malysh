import EventKit
import SwiftUI

struct HealthCalendarEventPicker: View {
    let visit: HealthCalendarIntegrationStore.Visit
    let link: (HealthCalendarIntegrationStore.Event) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var calendars: [HealthCalendarIntegrationStore.CalendarChoice] = []
    @State private var selected: Set<String> = []
    @State private var days = 7
    @State private var events: [HealthCalendarIntegrationStore.Event] = []
    @State private var candidate: HealthCalendarIntegrationStore.Event?
    @State private var pending: HealthCalendarIntegrationStore.Event?
    @State private var hasAccess = false
    @State private var loading = false
    @State private var message: String?
    @State private var revision = 0

    private let store = HealthCalendarIntegrationStore.shared

    private struct Search: Equatable {
        let hasAccess: Bool
        let calendars: Set<String>
        let days: Int
        let revision: Int
    }

    var body: some View {
        NavigationStack {
            Form {
                if hasAccess {
                    Section("Календари") {
                        if calendars.isEmpty {
                            Text("Нет доступных календарей.")
                        }
                        ForEach(calendars) { calendar in
                            Toggle(isOn: Binding(
                                get: { selected.contains(calendar.id) },
                                set: {
                                    if $0 {
                                        selected.insert(calendar.id)
                                    } else {
                                        selected.remove(calendar.id)
                                    }
                                }
                            )) {
                                LabeledContent(calendar.title, value: calendar.source)
                            }
                        }
                        Picker("Диапазон вокруг даты визита", selection: $days) {
                            Text("Только день визита").tag(0)
                            Text("±7 дней").tag(7)
                            Text("±30 дней").tag(30)
                        }
                    }
                    Section("Похожие события") {
                        if loading {
                            ProgressView()
                        } else if selected.isEmpty {
                            Text("Выберите календари для поиска.")
                        } else if events.isEmpty {
                            Text("Нет событий в выбранном диапазоне.")
                        }
                        ForEach(events) { event in
                            Button {
                                candidate = event
                            } label: {
                                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                                    Text(eventTitle(event)).font(.headline)
                                    Text(eventTime(event))
                                        .foregroundStyle(.secondary)
                                    Text(event.calendar)
                                        .foregroundStyle(.secondary)
                                    if !event.location.isEmpty {
                                        Text(event.location)
                                    }
                                    if event.id.occurrence != nil {
                                        Text("Повторяющееся событие")
                                    }
                                }
                                .healthCalendarCard(color: event.calendarColor
                                    .map { Color(cgColor: $0) } ?? .accentColor)
                            }
                        }
                        .disabled(loading)
                    }
                } else if let message {
                    Text(message)
                } else {
                    ProgressView()
                }
            }
            .disabled(pending != nil)
            .navigationTitle("Событие календаря")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .alert("Связать с визитом?", isPresented: Binding(
                get: { candidate != nil },
                set: {
                    if !$0 {
                        candidate = nil
                    }
                }
            ), presenting: candidate) { event in
                Button("Связать") { pending = event }
                Button("Отмена", role: .cancel) {}
            } message: { event in
                let location = event.location.isEmpty ? "" : "\n\(event.location)"
                let details = "\(eventTitle(event))\n\(eventTime(event))\n\(event.calendar)\(location)"
                Text("\(details)\n\nСвязь сохранится только на этом устройстве. Время визита не изменится.")
            }
            .alert("Календарь", isPresented: Binding(
                get: { hasAccess && message != nil },
                set: {
                    if !$0 {
                        message = nil
                    }
                }
            )) {
                Button("ОК", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
        .task {
            do {
                let allowed = try await store.requestAccess()
                try Task.checkCancellation()
                guard allowed else {
                    message = String(
                        localized: "Чтобы выбрать событие, разрешите полный доступ к календарю в настройках iOS."
                    )
                    return
                }
                let choices = await store.calendars()
                try Task.checkCancellation()
                calendars = choices
                hasAccess = true
            } catch is CancellationError {
                return
            } catch {
                message = String(localized: "Не удалось получить доступ к календарю. Проверьте настройки iOS.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            if hasAccess {
                revision += 1
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active, hasAccess {
                revision += 1
            }
        }
        .task(id: Search(hasAccess: hasAccess, calendars: selected, days: days, revision: revision)) {
            guard hasAccess else { return }
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
                hasAccess = false
                calendars = []
                selected = []
                events = []
                candidate = nil
                message = String(localized: "Доступ к календарю отозван. Его можно вернуть в настройках iOS.")
                return
            }
            loading = true
            events = []
            do {
                let choices = await store.calendars()
                try Task.checkCancellation()
                calendars = choices
                let results = try await store.suggestions(calendarIDs: selected, days: days, visit: visit)
                try Task.checkCancellation()
                events = results
                loading = false
            } catch is CancellationError {
                return
            } catch {
                loading = false
                message = String(localized: "Не удалось прочитать события календаря.")
            }
        }
        .task(id: pending?.id) {
            guard let pending else { return }
            do {
                try await link(pending)
                try Task.checkCancellation()
                dismiss()
            } catch is CancellationError {
                return
            } catch is HealthCalendarSelectionChanged {
                self.pending = nil
                message = String(localized: "Событие изменилось или недоступно. Откройте выбор заново.")
            } catch {
                self.pending = nil
                message = String(localized: "Не удалось сохранить локальную связь.")
            }
        }
    }

    private func eventTitle(_ event: HealthCalendarIntegrationStore.Event) -> String {
        event.title.isEmpty ? String(localized: "Без названия") : event.title
    }

    private func eventTime(_ event: HealthCalendarIntegrationStore.Event) -> String {
        healthCalendarTime(start: event.start, end: event.end, timeZone: visit.timeZone, includesDate: true)
    }
}

func healthCalendarTime(start: Date, end: Date, timeZone: TimeZone, includesDate: Bool = false) -> String {
    var calendar = Calendar.current
    calendar.timeZone = timeZone
    let dateTime = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: .current, timeZone: timeZone)
    let time = Date.FormatStyle(date: .omitted, time: .shortened, locale: .current, timeZone: timeZone)
    let startLabel = start.formatted(includesDate ? dateTime : time)
    let endLabel = end.formatted(calendar.isDate(start, inSameDayAs: end) ? time : dateTime)

    return "\(startLabel) — \(endLabel)"
}

extension View {
    func healthCalendarCard(color: Color) -> some View {
        padding(.leading, AppDesign.Spacing.group)
            .overlay(alignment: .leading) {
                Capsule().fill(color).frame(width: 3).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, AppDesign.Spacing.related)
            .contentShape(Rectangle())
    }
}
