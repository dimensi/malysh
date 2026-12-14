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
        Form {
            Section {
                Group {
                    Picker("Календарь", selection: Binding(
                        get: { mode == .off ? HealthCalendarMode.off : .russian },
                        set: { selectCalendar($0 == .off || mode == .off ? $0 : mode) }
                    )) {
                        Text("Россия").tag(HealthCalendarMode.russian)
                        Text("Выключен").tag(HealthCalendarMode.off)
                    }
                    if mode != .off {
                        Toggle("Показывать все возрасты", isOn: Binding(
                            get: { mode == .russianAllAges },
                            set: { selectCalendar($0 ? .russianAllAges : .russian) }
                        ))
                    }
                }
                .disabled(
                    baby == nil || requestedCalendar != nil || !store.isReady || store.babyID != baby?.id
                        || store.epoch != epoch
                )

                if baby == nil {
                    Text("Выберите дневник малыша, чтобы настроить календарь.")
                        .foregroundStyle(.secondary)
                } else if store.epoch != epoch {
                    Text("Дневник изменился. Откройте настройки календаря заново.")
                        .foregroundStyle(.secondary)
                } else if mode != .off, baby?.healthHomeHasBirthDay == false {
                    Text("Подтвердите дату рождения в профиле малыша для рекомендаций по возрасту.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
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
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                            Link(destination: source.url) {
                                Label(source.title, systemImage: "arrow.up.right.square")
                                    .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                            }
                            Text("Документ: \(source.version) · Проверено: \(source.checked)")
                            if let from = source.from, let until = source.until {
                                Text("Период действия: \(from) — \(until)")
                            }
                            if let limitations = source.limitations {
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
        .navigationTitle("Календарь и источники")
        .task(id: requestedCalendar) {
            guard let requestedCalendar else { return }
            defer { self.requestedCalendar = nil }
            guard let baby, requestedCalendar != calendar else { return }
            do {
                if var existing = settingsRecord {
                    existing.body = .calendar(requestedCalendar.rawValue)
                    try await store.save([existing], epoch: epoch)
                } else {
                    let record = HealthRecord(babyID: baby.id, body: .calendar(requestedCalendar.rawValue))
                    try await store.create([record], epoch: epoch)
                }
            } catch is CancellationError {
                // The settings screen was dismissed before the write completed.
            } catch {
                if !Task.isCancelled {
                    saveError = error.localizedDescription
                }
            }
        }
        .alert("Не удалось изменить календарь", isPresented: .healthError($saveError)) {
            Button("ОК", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private func selectCalendar(_ value: HealthCalendarMode) {
        guard value != calendar, requestedCalendar == nil else { return }
        requestedCalendar = value
    }
}
