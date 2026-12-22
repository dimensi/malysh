import SwiftUI

struct HealthHomeSourcesView: View {
    let store: HealthStore
    let baby: Baby?

    @State private var epoch: UUID
    @State private var requestedCalendar: HealthCalendarMode?
    @State private var saveError: String?

    init(store: HealthStore, baby: Baby?) {
        self.store = store
        self.baby = baby
        _epoch = State(initialValue: store.epoch)
    }

    private var settingsRecord: HealthRecord? {
        guard let baby else { return nil }
        return store.records.filter { record in
            guard record.babyID == baby.id, case .calendar = record.body else { return false }
            return true
        }.max { lhs, rhs in
            lhs.modifiedAt == rhs.modifiedAt ? lhs.id.uuidString > rhs.id.uuidString : lhs.modifiedAt < rhs.modifiedAt
        }
    }

    private var calendar: HealthCalendarMode {
        if let settingsRecord, case let .calendar(value) = settingsRecord.body {
            return HealthCalendarMode(rawValue: value) ?? .off
        }
        return .russian
    }

    var body: some View {
        let mode = requestedCalendar ?? calendar
        let editingDisabled = baby == nil || requestedCalendar != nil || !store.isReady
            || store.babyID != baby?.id || store.epoch != epoch
        let explanation: LocalizedStringKey = """
        Обычно видны прошедшие и ближайшие этапы. \
        Включите, чтобы увидеть весь календарь до 17 лет включительно.
        """

        Section {
            Picker(selection: Binding(
                get: { mode == .off ? HealthCalendarMode.off : .russian },
                set: { selectCalendar($0 == .off || mode == .off ? $0 : mode) }
            )) {
                Text("Россия").tag(HealthCalendarMode.russian)
                Text("Выключен").tag(HealthCalendarMode.off)
            } label: {
                Label { Text("Календарь") } icon: {
                    SettingsIcon(symbol: "calendar", color: .indigo)
                }
            }
            .disabled(editingDisabled)
            .alert("Не удалось изменить календарь", isPresented: .healthError($saveError)) {
                Button("ОК", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }

            NavigationLink {
                aboutCalendar
            } label: {
                Label { Text("О календаре России") } icon: {
                    SettingsIcon(symbol: "info.circle", color: .blue)
                }
            }

            if mode != .off {
                Toggle(isOn: Binding(
                    get: { mode == .russianAllAges },
                    set: { selectCalendar($0 ? .russianAllAges : .russian) }
                )) {
                    Label { Text("Показывать все возрасты") } icon: {
                        SettingsIcon(symbol: "list.bullet", color: .purple)
                    }
                }
                .accessibilityLabel("Показывать все возрасты")
                .accessibilityHint(Text(explanation))
                .disabled(editingDisabled)
            }
        } header: {
            Text("Возрастной календарь")
        } footer: {
            if baby == nil {
                Text("Выберите дневник малыша, чтобы настроить календарь.")
            } else if store.epoch != epoch {
                Text("Дневник изменился. Откройте настройки календаря заново.")
            } else if mode != .off, baby?.healthHomeHasBirthDay == false {
                Text("Подтвердите дату рождения в профиле малыша.")
            } else if mode != .off {
                Text(explanation)
            }
        }
    }

    private var aboutCalendar: some View {
        Form {
            Section {
                Text(
                    """
                    Календарь подсказывает, когда по возрасту запланировать осмотры, исследования и прививки. \
                    Обычно видны прошедшие и ближайшие этапы. Можно показать все этапы до 17 лет включительно \
                    или выключить подсказки — сохранённые записи останутся. Индивидуальный график определяет врач.
                    """
                )
            }

            Section {
                if let schedule = HealthSchedule.russian {
                    ForEach(schedule.sources) { source in
                        let localized = HealthLocalization.localizedScheduleSource(source)
                        let version = HealthLocalization.localizedScheduleVersion(source)
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                            Link(destination: source.url) {
                                Label(localized.title, systemImage: "arrow.up.right.square")
                                    .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                            }
                            Text(
                                "Документ: \(version) · Проверено: \(HealthLocalization.referenceDate(source.checked) ?? source.checked)"
                            )
                            if let from = HealthLocalization.referenceDate(source.from),
                               let until = HealthLocalization.referenceDate(source.until)
                            {
                                Text("Период действия: \(from) — \(until)")
                            }
                            if let limitations = localized.limitations {
                                Text(limitations)
                            }
                        }
                        .font(AppDesign.Typography.detail)
                    }
                } else {
                    Text("Не удалось открыть встроенные источники.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Источники календаря России")
            } footer: {
                Text("Рекомендации доступны без интернета. Для открытия оригиналов документов нужен интернет.")
            }
        }
        .navigationTitle("О календаре России")
    }

    private func selectCalendar(_ value: HealthCalendarMode) {
        guard let baby, value != calendar, requestedCalendar == nil else { return }
        requestedCalendar = value

        // A Form row can disappear while scrolling; the selected change still needs to be saved.
        Task {
            defer { requestedCalendar = nil }
            do {
                if var existing = settingsRecord {
                    existing.body = .calendar(value.rawValue)
                    try await store.save([existing], epoch: epoch)
                } else {
                    let record = HealthRecord(babyID: baby.id, body: .calendar(value.rawValue))
                    try await store.create([record], epoch: epoch)
                }
            } catch {
                saveError = error.localizedDescription
            }
        }
    }
}
