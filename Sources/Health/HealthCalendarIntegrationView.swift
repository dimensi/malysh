import EventKit
import SwiftUI

struct HealthCalendarIntegrationView: View {
    let babyID: UUID
    let visitID: UUID
    let title: String
    let doctor: String
    let facility: String
    let start: Date
    let durationMinutes: Int
    let timeZoneID: String
    let applyTime: (Date, Int) async throws -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var record: HealthCalendarIntegrationStore.Record?
    @State private var resolution: HealthCalendarIntegrationStore.Resolution?
    @State private var refresh = 0
    @State private var editingCopy = false
    @State private var savedCopy = false
    @State private var pickingEvent = false
    @State private var confirmingUnlink = false
    @State private var applyingTime = false
    @State private var proposal: HealthCalendarIntegrationStore.Event?
    @State private var message: String?

    private let store = HealthCalendarIntegrationStore.shared

    private var visit: HealthCalendarIntegrationStore.Visit {
        .init(
            title: title,
            doctor: doctor,
            facility: facility,
            start: start,
            minutes: durationMinutes,
            timeZoneID: timeZoneID
        )
    }

    var body: some View {
        Section("Календарь") {
            if savedCopy || record?.copied == true {
                Text("Копия добавлена. Она не связана с визитом автоматически.")
                    .foregroundStyle(.secondary)
            } else if record != nil, record?.link == nil {
                Button("Добавить нейтральную копию") { editingCopy = true }
            }

            if let link = record?.link {
                linkedEvent(link)
                Button("Выбрать другое событие") { pickingEvent = true }
                Button("Отвязать событие", role: .destructive) { confirmingUnlink = true }
                    .alert("Отвязать событие?", isPresented: $confirmingUnlink) {
                        Button("Отвязать", role: .destructive) {
                            Task {
                                await perform { try await store.setLink(nil, babyID: babyID, visitID: visitID) }
                            }
                        }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text("Визит и событие останутся без изменений.")
                    }
            } else if record != nil {
                Button("Связать с событием календаря") { pickingEvent = true }
            }
        }
        .disabled(applyingTime)
        .sheet(isPresented: $editingCopy) {
            HealthCalendarCopyEditor(start: start, minutes: durationMinutes) { saved in
                editingCopy = false
                guard saved else { return }
                savedCopy = true
                Task {
                    await perform { try await store.markCopied(babyID: babyID, visitID: visitID) }
                }
            }
        }
        .sheet(isPresented: $pickingEvent, onDismiss: { refresh += 1 }) {
            HealthCalendarEventPicker(visit: visit) { event in
                try await store.link(event, visit: visit, babyID: babyID, visitID: visitID)
            }
        }
        .task(id: refresh) {
            do {
                let current = try await store.record(babyID: babyID, visitID: visitID)
                let status: HealthCalendarIntegrationStore.Resolution? = if let link = current.link {
                    await store.resolve(link.id, near: link.calendarStart)
                } else {
                    nil
                }
                try Task.checkCancellation()
                record = current
                resolution = status
            } catch is CancellationError {
                return
            } catch {
                message = "Не удалось прочитать локальную связь с календарём."
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
            if record?.link != nil {
                refresh += 1
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                refresh += 1
            }
        }
        .alert("Календарь", isPresented: Binding(
            get: { message != nil },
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

    @ViewBuilder
    private func linkedEvent(_ link: HealthCalendarIntegrationStore.Link) -> some View {
        switch resolution {
        case let .event(event):
            LabeledContent("Событие", value: event.title.isEmpty ? "Без названия" : event.title)
            if event.id.occurrence != nil {
                Text("Связь только с этим повтором события.").foregroundStyle(.secondary)
            }
            titleChangeNotice(event, link: link)
            if event.start != start || event.minutes != durationMinutes {
                let calendarChanged = event.start != link.calendarStart || event.end != link.calendarEnd
                let visitChanged = start != link.visitStart || durationMinutes != link.visitMinutes
                if calendarChanged, visitChanged {
                    Text("Время изменилось и в визите, и в календаре.").foregroundStyle(.secondary)
                }
                LabeledContent("Время в календаре") {
                    Text(event.start, format: .dateTime.day().month().hour().minute())
                    Text("\(event.minutes) мин")
                }
                Button("Применить время из календаря") { proposal = event }
                    .alert("Изменить время визита?", isPresented: Binding(
                        get: { proposal != nil },
                        set: {
                            if !$0 {
                                proposal = nil
                            }
                        }
                    ), presenting: proposal) { confirmed in
                        Button("Применить") { apply(confirmed, link: link) }
                        Button("Оставить время визита", role: .cancel) {}
                    } message: { confirmed in
                        let date = confirmed.start.formatted(date: .abbreviated, time: .shortened)
                        Text("Новое время: \(date), \(confirmed.minutes) мин. Само событие не изменится.")
                    }
            }
        case .revoked:
            Text("Нет полного доступа к календарю. Доступ можно вернуть в настройках iOS.")
                .foregroundStyle(.secondary)
        case .unavailable:
            Text("Событие удалено или недоступно. Выберите событие заново или отвяжите его.")
                .foregroundStyle(.secondary)
        case .ambiguous:
            Text("Найдено несколько совпадений. Выберите событие заново или отвяжите его.")
                .foregroundStyle(.secondary)
        case nil:
            ProgressView()
        }
    }

    @ViewBuilder
    private func titleChangeNotice(
        _ event: HealthCalendarIntegrationStore.Event, link: HealthCalendarIntegrationStore.Link
    ) -> some View {
        if link.titleChanged(event), link.visitTitleChanged(title) {
            Text("Названия изменились и в визите, и в календаре. Они не синхронизируются.")
                .foregroundStyle(.secondary)
        } else if link.titleChanged(event) {
            Text("Название события изменилось. Название визита не синхронизируется.")
                .foregroundStyle(.secondary)
        } else if link.visitTitleChanged(title) {
            Text("Название визита изменилось. Название события не синхронизируется.")
                .foregroundStyle(.secondary)
        }
    }

    private func apply(_ event: HealthCalendarIntegrationStore.Event, link: HealthCalendarIntegrationStore.Link) {
        applyingTime = true
        Task {
            defer { applyingTime = false }
            await perform {
                try await store.check(event)
                try await applyTime(event.start, event.minutes)
                try await store.recordAppliedTime(event, link: link, babyID: babyID, visitID: visitID)
            }
        }
    }

    private func perform(_ action: () async throws -> Void) async {
        do {
            try await action()
        } catch is HealthCalendarSelectionChanged {
            message = "Событие изменилось. Проверьте его и повторите действие."
        } catch {
            message = "Не удалось завершить действие. Проверьте визит и попробуйте снова."
        }
        refresh += 1
    }
}
