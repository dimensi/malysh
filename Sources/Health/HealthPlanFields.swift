import SwiftUI

extension String {
    var healthFieldValue: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    var healthInfections: [String] {
        var seen = Set<String>()
        return components(separatedBy: ",")
            .compactMap(\.healthFieldValue)
            .filter { seen.insert($0).inserted }
    }
}

extension String? {
    var healthField: String {
        get { self ?? "" }
        set { self = newValue.isEmpty ? nil : newValue }
    }
}

extension CivilDay {
    var healthPickerDate: Date {
        get { healthDate ?? Date() }
        set { self = CivilDay(date: newValue, timeZone: Self.healthCalendar.timeZone) }
    }

    var healthDayLabel: String {
        guard let healthDate else { return "\(day).\(month).\(year)" }
        var format = Date.FormatStyle(date: .abbreviated, time: .omitted)
        format.calendar = Self.healthCalendar
        format.timeZone = Self.healthCalendar.timeZone
        return healthDate.formatted(format)
    }
}

@MainActor
extension Binding where Value == HealthFacilitySnapshot? {
    func healthPickerRecord(in store: HealthStore, babyID: UUID) -> Binding<HealthRecord?> {
        Binding<HealthRecord?> {
            store.records.first { $0.babyID == babyID && $0.id == wrappedValue?.id }
        } set: { record in
            if let record, case let .facility(facility) = record.body {
                wrappedValue = HealthFacilitySnapshot(id: record.id, facility: facility)
            } else {
                wrappedValue = nil
            }
        }
    }
}

extension Binding where Value == Bool {
    static func healthError(_ error: Binding<String?>) -> Self {
        Binding { error.wrappedValue != nil } set: { shown in
            if !shown {
                error.wrappedValue = nil
            }
        }
    }
}

extension HealthDisposition {
    var healthDispositionLabel: String {
        switch self {
        case .normal: "По плану"
        case .deferred: "Перенесено"
        case .exempt: "Медотвод"
        case .notApplicable: "Не применимо"
        }
    }
}

struct HealthSavedFacilityRows: View {
    let snapshot: HealthFacilitySnapshot

    var body: some View {
        LabeledContent("Клиника", value: snapshot.facility.name)
        if let address = snapshot.facility.address {
            LabeledContent("Адрес", value: address)
        }
    }
}
