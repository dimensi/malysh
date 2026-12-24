import SwiftUI

struct HealthPlanChoices: View {
    let title: LocalizedStringKey
    let choices: [HealthPlanItem]
    let selected: [HealthPlanItem]
    let identity: KeyPath<HealthPlanItem, String>
    let groupsByKind: Bool
    @Binding var isExpanded: Bool
    let select: (HealthPlanItem, Bool) -> Void

    @State private var expansion: [String: Bool] = [:]

    var body: some View {
        let selectedKeys = Set(selected.map { $0[keyPath: identity] })
        let today = CivilDay(date: Date(), timeZone: .current).healthPickerDate
        let dated = choices.filter { ageStage($0) != nil }
        let stages = Dictionary(grouping: dated, by: { $0.age ?? "" }).map { entry in
            Stage(age: entry.key, items: entry.value)
        }.sorted { left, right in
            let leftStart = left.start ?? .distantFuture
            let rightStart = right.start ?? .distantFuture
            if leftStart != rightStart {
                return leftStart < rightStart
            }
            let leftEnd = left.end ?? .distantFuture
            let rightEnd = right.end ?? .distantFuture

            return leftEnd == rightEnd ? left.age < right.age : leftEnd < rightEnd
        }
        let newestFirst = stages.sorted { ($0.start ?? .distantFuture) > ($1.start ?? .distantFuture) }
        let past = newestFirst.filter { ($0.end ?? .distantFuture) < today }
        let upcoming = stages.filter { ($0.start ?? .distantFuture) > today }
        let current = newestFirst
            .filter { ($0.start ?? .distantFuture) <= today && ($0.end ?? .distantFuture) >= today }
        let active = current + upcoming
        let nearest = active.first { stage in
            stage.items.contains { $0.condition == nil && !selectedKeys.contains($0[keyPath: identity]) }
        }
        let ordered = nearest.map { first in [first] + active.filter { $0.id != first.id } } ?? active
        let unselected = choices.filter { !selectedKeys.contains($0[keyPath: identity]) }
        let manual = unselected.filter { $0.source == nil && !$0.isReferenceOnly }
        let other = unselected.filter { ageStage($0) == nil && ($0.source != nil || $0.isReferenceOnly) }

        ForEach(selected, id: identity) { item in
            toggle(item, selected: true, showDate: true)
        }
        DisclosureGroup(title, isExpanded: $isExpanded) {
            ForEach(ordered) { stage in
                stageGroup(stage, excluding: selectedKeys, open: stage.id == nearest?.id)
            }
            if !manual.isEmpty {
                DisclosureGroup("Назначения врача", isExpanded: expanded("manual", default: true)) {
                    rows(manual, showDates: true)
                }
            }
            if !other.isEmpty {
                DisclosureGroup("Другие пункты", isExpanded: expanded("other", default: true)) {
                    rows(other, showDates: true)
                }
            }
            if past.contains(where: { !$0.items.allSatisfy { selectedKeys.contains($0[keyPath: identity]) } }) {
                DisclosureGroup("Прошедшие этапы") {
                    ForEach(past) { stage in
                        stageGroup(stage, excluding: selectedKeys, open: false)
                    }
                }
            }
        }
    }

    private struct Stage: Identifiable {
        let age: String
        let items: [HealthPlanItem]
        let start: Date?
        let end: Date?

        var id: String {
            age
        }

        init(age: String, items: [HealthPlanItem]) {
            self.age = age
            self.items = items
            start = items.compactMap { $0.recommended?.healthDate }.min()
            end = items.compactMap { $0.recommendedUntil?.healthDate ?? $0.recommended?.healthDate }.max()
        }

        var dateLabel: String? {
            guard let start, !items.allSatisfy(\.hasOnlyNewbornAge) else { return nil }
            let first = CivilDay(date: start, timeZone: CivilDay.healthCalendar.timeZone).healthDayLabel
            guard let end, end > start else { return first }
            let last = CivilDay(date: end, timeZone: CivilDay.healthCalendar.timeZone).healthDayLabel

            return "\(first) — \(last)"
        }
    }

    private func ageStage(_ item: HealthPlanItem) -> String? {
        item.source != nil && !item.isReferenceOnly ? item.age : nil
    }

    private func expanded(_ key: String, default initialValue: Bool) -> Binding<Bool> {
        Binding { expansion[key] ?? initialValue } set: { expansion[key] = $0 }
    }

    @ViewBuilder
    private func stageGroup(_ stage: Stage, excluding selectedKeys: Set<String>, open: Bool) -> some View {
        let items = stage.items.filter { !selectedKeys.contains($0[keyPath: identity]) }
        if !items.isEmpty {
            DisclosureGroup(isExpanded: expanded("age:\(stage.id)", default: open)) {
                rows(items, showDates: false)
            } label: {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(stage.items.compactMap(\.displayAge).first ?? stage.age)
                    if let date = stage.dateLabel {
                        Text(date)
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private func rows(_ items: [HealthPlanItem], showDates: Bool) -> some View {
        if groupsByKind {
            ForEach([HealthKind.doctor, .exam, .vaccine], id: \.self) { kind in
                let category = items.filter { $0.kind == kind }
                if !category.isEmpty {
                    Text(categoryTitle(kind))
                        .font(AppDesign.Typography.note)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(category, id: identity) { item in
                        toggle(item, selected: false, showDate: showDates)
                    }
                }
            }
        } else {
            ForEach(items, id: identity) { item in
                toggle(item, selected: false, showDate: showDates)
            }
        }
    }

    private func categoryTitle(_ kind: HealthKind) -> LocalizedStringKey {
        switch kind {
        case .doctor: "Врачи"
        case .exam: "Обследования"
        case .vaccine: "Прививки"
        }
    }

    private func toggle(_ item: HealthPlanItem, selected: Bool, showDate: Bool) -> some View {
        let date = item.hasOnlyNewbornAge ? nil : item.recommended?.healthDayLabel
        let timing = if selected {
            item.displayAge ?? date
        } else {
            showDate && !item.isReferenceOnly ? date : nil
        }
        let details = [timing, item.kind == .vaccine ? item.displayDose : nil, item.displayCondition]
            .compactMap(\.self).joined(separator: " · ")

        return Toggle(isOn: Binding(get: { selected }, set: { select(item, $0) })) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(item.displayTitle)
                if !details.isEmpty {
                    Text(details)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

extension HealthPlanItem {
    var hasOnlyNewbornAge: Bool {
        key == "doctor-pediatrician-0m" && disposition != .deferred
    }
}

extension String {
    var healthUnbreakableDose: String {
        replacingOccurrences(of: #"^(\d+)-я (?=доза\b|ревакцинация\b)"#,
                             with: "$1\u{2011}я\u{00A0}", options: .regularExpression)
    }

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
        format.locale = .current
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
        case .normal: String(localized: "По плану")
        case .deferred: String(localized: "Перенесено")
        case .exempt: String(localized: "Медотвод")
        case .notApplicable: String(localized: "Неприменимо")
        }
    }
}

/// Read-only interpretation of an exemption end date. Expiry is only a prompt to review the
/// status with a doctor; it never closes the item or implies permission to vaccinate.
enum HealthExemptionPolicy {
    static func isExpired(_ until: CivilDay?, today: CivilDay = CivilDay(date: Date(), timeZone: .current)) -> Bool {
        guard let until, let end = until.healthDate, let current = today.healthDate else { return false }
        return end < current
    }

    static func defaultEnd(from today: CivilDay = CivilDay(date: Date(), timeZone: .current)) -> CivilDay {
        let calendar = CivilDay.healthCalendar
        let base = today.healthDate ?? Date()
        let date = calendar.date(byAdding: .month, value: 1, to: base) ?? base
        return CivilDay(date: date, timeZone: calendar.timeZone)
    }

    static func summary(until: CivilDay?, today: CivilDay = CivilDay(date: Date(), timeZone: .current)) -> String? {
        guard let until else { return nil }
        return isExpired(until, today: today)
            ? String(localized: "Срок истёк \(HealthDateFormatting.day(until))")
            : String(localized: "до \(HealthDateFormatting.day(until))")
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
