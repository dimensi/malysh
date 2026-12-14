import SwiftUI

struct HealthHomeSourcesView: View {
    let store: HealthStore
    let baby: Baby

    @State private var epoch: UUID
    @State private var requestedCalendar: String?
    @State private var saveError: String?

    init(store: HealthStore, baby: Baby) {
        self.store = store
        self.baby = baby
        _epoch = State(initialValue: store.epoch)
    }

    private var settingsRecord: HealthRecord? {
        store.records.filter { record in
            guard record.babyID == baby.id, case .calendar = record.body else { return false }
            return true
        }.max { lhs, rhs in
            lhs.modifiedAt == rhs.modifiedAt ? lhs.id.uuidString > rhs.id.uuidString : lhs.modifiedAt < rhs.modifiedAt
        }
    }

    private var calendar: String {
        if let settingsRecord, case let .calendar(value) = settingsRecord.body {
            return value
        }
        return "RU"
    }

    var body: some View {
        Form {
            Section {
                Picker("Календарь", selection: Binding(get: { requestedCalendar ?? calendar }, set: selectCalendar)) {
                    Text("Россия").tag("RU")
                    Text("Выключен").tag("off")
                }
                .disabled(requestedCalendar != nil || !store.isReady || store.babyID != baby.id || store.epoch != epoch)

                if store.epoch != epoch {
                    Text("Дневник изменился. Откройте настройки календаря заново.")
                        .foregroundStyle(.secondary)
                } else if !baby.healthHomeHasBirthDay {
                    Text("Подтвердите дату рождения в профиле малыша для рекомендаций по возрасту.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text(
                    """
                    Выключение скрывает автоматические рекомендации. Ручные записи и сохранённые изменения остаются. \
                    Индивидуальный график определяет врач.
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
            guard requestedCalendar != calendar else { return }
            do {
                if var existing = settingsRecord {
                    existing.body = .calendar(requestedCalendar)
                    try await store.save([existing], epoch: epoch)
                } else {
                    try await store.create([HealthRecord(babyID: baby.id, body: .calendar(requestedCalendar))],
                                           epoch: epoch)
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

    private func selectCalendar(_ value: String) {
        guard value != calendar, requestedCalendar == nil else { return }
        requestedCalendar = value
    }
}
