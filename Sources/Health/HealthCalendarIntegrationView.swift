import EventKit
import SwiftUI

struct HealthCalendarIntegrationView: View {
    let babyID: UUID
    let visitID: UUID
    let title: String
    let displayTitle: String
    let doctor: String
    let facility: String
    let start: Date
    let durationMinutes: Int
    let timeZoneID: String
    @Binding var calendarSheet: CalendarSheet?
    let calendarDismissals: Int
    let applyTime: (Date, Int) async throws -> Void

    @State private var record: HealthCalendarIntegrationStore.Record?
    @State private var resolution: HealthCalendarIntegrationStore.Resolution?
    @State private var refresh = 0
    @State private var checkingLink = false
    @State private var savedCopy = false
    @State private var confirmingUnlink = false
    @State private var applyingTime = false
    @State private var proposal: HealthCalendarIntegrationStore.Event?
    @State private var message: String?

    private let store = HealthCalendarIntegrationStore.shared

    enum CalendarSheet: Identifiable {
        case copy(HealthCalendarIntegrationStore.Visit, URL, (Bool) -> Void)
        case picker(HealthCalendarIntegrationStore.Visit, (HealthCalendarIntegrationStore.Event) async throws -> Void)

        var id: String {
            switch self {
            case .copy: "copy"
            case .picker: "picker"
            }
        }
    }

    private var visit: HealthCalendarIntegrationStore.Visit {
        .init(
            title: title,
            displayTitle: displayTitle,
            doctor: doctor,
            facility: facility,
            start: start,
            minutes: durationMinutes,
            timeZoneID: timeZoneID
        )
    }

    private var copied: Bool {
        savedCopy || record?.copied == true
    }

    private var canAddCopy: Bool {
        if case .unavailable = resolution {
            return true
        }

        return copied || record?.link == nil
    }

    var body: some View {
        Section {
            if canAddCopy {
                Button {
                    calendarSheet = .copy(visit, HealthLink.visitURL(babyID: babyID, visitID: visitID)) { saved in
                        calendarSheet = nil
                        guard saved else { return }
                        savedCopy = true
                        Task {
                            await perform { try await store.markCopied(babyID: babyID, visitID: visitID) }
                        }
                    }
                } label: {
                    Label(
                        copied ? "Добавить в Календарь ещё раз" : "Добавить в Календарь",
                        systemImage: "calendar.badge.plus"
                    )
                }
            }

            if let link = record?.link {
                Label("Связь на этом устройстве", systemImage: "link")
                linkedEvent(link)
                Button("Проверить связанное событие") { checkingLink = true }
                    .disabled(checkingLink)
                Button("Выбрать другое событие", action: showPicker)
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
            } else {
                Button("Связать с событием", action: showPicker)
            }
        } header: {
            Text("Apple Календарь")
        } footer: {
            Text(
                """
                Событие со ссылкой на визит появится после сохранения в Календаре. Изменения не синхронизируются. \
                Связь с существующим событием сохраняется только на этом устройстве.
                """
            )
        }
        .disabled(applyingTime)
        .onChange(of: calendarDismissals) {
            refresh += 1
        }
        .task(id: refresh) {
            do {
                let current = try await store.record(babyID: babyID, visitID: visitID)
                try Task.checkCancellation()
                if current.link?.salt != record?.link?.salt {
                    resolution = nil
                }
                record = current
            } catch is CancellationError {
                return
            } catch {
                message = String(localized: "Не удалось прочитать локальную связь с календарём.")
            }
        }
        .task(id: checkingLink) {
            guard checkingLink, let link = record?.link else { return }
            let status = await store.resolve(link.id, near: link.calendarStart)
            guard !Task.isCancelled else { return }
            if record?.link?.salt == link.salt {
                resolution = status
            }
            checkingLink = false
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

    private func showPicker() {
        calendarSheet = .picker(visit) { event in
            try await store.link(event, visit: visit, babyID: babyID, visitID: visitID)
        }
    }

    @ViewBuilder
    private func linkedEvent(_ link: HealthCalendarIntegrationStore.Link) -> some View {
        switch resolution {
        case let .event(event):
            LabeledContent(
                "Событие",
                value: event.title.isEmpty ? String(localized: "Без названия") : event.title
            )
            if event.id.occurrence != nil {
                Text("Связь только с этим повтором события.").foregroundStyle(.secondary)
            }
            titleChangeNotice(event, link: link)
            if event.start != start || event.minutes != durationMinutes {
                let dateFormat = Date.FormatStyle(
                    date: .abbreviated, time: .shortened, locale: .current, timeZone: visit.timeZone
                )
                let calendarChanged = event.start != link.calendarStart || event.end != link.calendarEnd
                let visitChanged = start != link.visitStart || durationMinutes != link.visitMinutes
                if calendarChanged, visitChanged {
                    Text("Время изменилось и в визите, и в календаре.").foregroundStyle(.secondary)
                }
                LabeledContent("Время в календаре") {
                    Text(event.start, format: dateFormat)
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
                        let date = confirmed.start.formatted(dateFormat)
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
            if checkingLink {
                ProgressView()
            }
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
            message = String(localized: "Событие изменилось. Проверьте его и повторите действие.")
        } catch {
            message = String(localized: "Не удалось завершить действие. Проверьте визит и попробуйте снова.")
        }
        refresh += 1
    }
}
