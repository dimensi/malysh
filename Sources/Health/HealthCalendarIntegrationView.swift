import EventKit
import SwiftUI

struct HealthCalendarIntegrationView: View {
    let health: HealthStore
    let epoch: UUID
    let babyID: UUID
    let visitID: UUID
    let visitSnapshot: HealthRecord
    let title: String
    let displayTitle: String
    let doctor: String
    let facility: String
    let start: Date
    let durationMinutes: Int
    let timeZoneID: String
    @Binding var calendarSheet: CalendarSheet?
    let calendarDismissals: Int
    let applyTime: (
        HealthCalendarIntegrationStore.Event, HealthCalendarIntegrationStore.Link,
        HealthCalendarVisitIdentity, UUID?
    ) async throws -> Bool

    @State private var record: HealthCalendarIntegrationStore.Record?
    @State private var identity: HealthCalendarVisitIdentity?
    @State private var loadFailed = false
    @State private var resolution: HealthCalendarIntegrationStore.Resolution?
    @State private var refresh = 0
    @State private var checkingLink = false
    @State private var confirmingUnlink = false
    @State private var unlinkTarget: (identity: HealthCalendarVisitIdentity, revision: UUID?)?
    @State private var applyingTime = false
    @State private var proposal: HealthCalendarIntegrationStore.Event?
    @State private var message: String?

    private let store = HealthCalendarIntegrationStore.shared

    private struct LoadKey: Equatable {
        let refresh: Int
        let visitSnapshot: HealthRecord
    }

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
        record?.copied == true
    }

    private var canChangeCalendar: Bool {
        identity != nil && record != nil && health.canAccessEditor(babyID: babyID, epoch: epoch)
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
                    let openedIdentity = identity
                    let openedRecord = record
                    calendarSheet = .copy(visit, HealthLink.visitURL(babyID: babyID, visitID: visitID)) { saved in
                        calendarSheet = nil
                        guard saved else { return }
                        Task {
                            do {
                                guard let target = openedIdentity, let openedRecord else {
                                    throw HealthStorageError.contextChanged
                                }
                                try await health.writeCalendar(
                                    .copied, identity: target, expectedRevision: openedRecord.revision, epoch: epoch
                                )
                            } catch {
                                message = String(localized: """
                                Событие сохранено в Календаре, но отметку сохранить не удалось. \
                                Проверьте Календарь перед повторным добавлением.
                                """)
                            }
                            reloadLink()
                        }
                    }
                } label: {
                    Label(
                        copied ? "Добавить в Календарь ещё раз" : "Добавить в Календарь",
                        systemImage: "calendar.badge.plus"
                    )
                }
                // The system editor does not need an existing local link.
                // If its sidecar is unreadable, saving still works and the
                // callback reports that the local copied flag was not stored.
                .disabled(!health.canAccessEditor(babyID: babyID, epoch: epoch)
                    || (!loadFailed && (identity == nil || record == nil)))
            }

            if let link = record?.link {
                Label("Связь на этом устройстве", systemImage: "link")
                linkedEvent(link)
                Button("Проверить связанное событие") { checkingLink = true }
                    .disabled(checkingLink)
                Button("Выбрать другое событие", action: showPicker)
                    .disabled(!canChangeCalendar)
                Button("Отвязать событие", role: .destructive) {
                    guard let identity, let record else { return }
                    unlinkTarget = (identity, record.revision)
                    confirmingUnlink = true
                }
                .alert("Отвязать событие?", isPresented: $confirmingUnlink) {
                    Button("Отвязать", role: .destructive) {
                        guard let target = unlinkTarget else { return }
                        unlinkTarget = nil
                        Task {
                            await perform {
                                try await health.writeCalendar(
                                    .unlink, identity: target.identity, expectedRevision: target.revision,
                                    epoch: epoch
                                )
                            }
                        }
                    }
                    Button("Отмена", role: .cancel) { unlinkTarget = nil }
                } message: {
                    Text("Визит и событие останутся без изменений.")
                }
                .disabled(!canChangeCalendar)
            } else {
                Button("Связать с событием", action: showPicker)
                    .disabled(!canChangeCalendar)
            }
            if loadFailed {
                Button("Повторить") { reloadLink() }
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
            reloadLink()
        }
        .onChange(of: visitSnapshot) {
            resetLoadedLink()
        }
        .task(id: LoadKey(refresh: refresh, visitSnapshot: visitSnapshot)) {
            do {
                let target = try await health.calendarVisitIdentity(visitSnapshot, epoch: epoch)
                let current = try await health.calendarRecord(target, epoch: epoch)
                try Task.checkCancellation()
                if current.link?.salt != record?.link?.salt {
                    resolution = nil
                }
                identity = target
                record = current
                loadFailed = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                resetLoadedLink()
                loadFailed = true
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

    private func resetLoadedLink() {
        identity = nil
        record = nil
        resolution = nil
        loadFailed = false
    }

    private func reloadLink() {
        loadFailed = false
        refresh += 1
    }

    private func showPicker() {
        guard let identity, let record else { return }
        let selectedVisit = visit
        let expected = record.revision
        calendarSheet = .picker(visit) { event in
            try await health.writeCalendar(
                .select(event, selectedVisit), identity: identity,
                expectedRevision: expected, epoch: epoch
            )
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
                    .disabled(!canChangeCalendar)
            }
        case .revoked:
            Text("Нет полного доступа к календарю. Доступ можно вернуть в настройках iOS.")
                .foregroundStyle(.secondary)
        case .unavailable:
            Text(canChangeCalendar
                ? String(localized: "Событие удалено или недоступно. Выберите событие заново или отвяжите его.")
                : String(localized: "Событие удалено или недоступно. Дневник доступен только для чтения."))
                .foregroundStyle(.secondary)
        case .ambiguous:
            Text(canChangeCalendar
                ? String(localized: "Найдено несколько совпадений. Выберите событие заново или отвяжите его.")
                : String(localized: "Найдено несколько совпадений. Дневник доступен только для чтения."))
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
        guard let identity, let record else { return }
        let expected = record.revision
        applyingTime = true
        Task {
            defer { applyingTime = false }
            await perform {
                let savedLink = try await applyTime(event, link, identity, expected)
                if !savedLink {
                    message = String(localized: "Время визита сохранено, но связь с календарём не удалось обновить.")
                }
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
        reloadLink()
    }
}
