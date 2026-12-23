import SwiftUI

struct HealthChecklistSections: View {
    enum Selection {
        case kind(HealthKind), stage(String)
    }

    let projection: HealthProjection
    let baby: Baby
    let selection: Selection
    let isWriting: Bool
    let toggle: (HealthPlanItem, Bool) -> Void
    var onSetBirthDate: (() -> Void)?

    @State private var showMore = false
    @State private var expansion: [String: Bool] = [:]

    var body: some View {
        switch selection {
        case let .kind(kind):
            category(kind)
        case let .stage(age):
            let items = projection.planItems.filter {
                $0.kind != .vaccine && $0.source == "ru-checkups" && $0.age == age
            }
            if items.isEmpty {
                unavailable
            } else {
                let doctors = items.filter { $0.kind == .doctor }
                let exams = items.filter { $0.kind == .exam }
                if !doctors.isEmpty {
                    Section("Врачи") { itemRows(doctors) }
                }
                if !exams.isEmpty {
                    Section("Обследования") { itemRows(exams) }
                }
            }
        }
    }

    @ViewBuilder
    private func category(_ kind: HealthKind) -> some View {
        let visible = projection.visiblePlanItems.filter { $0.kind == kind && !$0.key.hasPrefix("optional-vaccine:") }
        let all = projection.planItems.filter { $0.kind == kind && !$0.key.hasPrefix("optional-vaccine:") }
        let items = showMore ? all : visible
        let byAge = Dictionary(grouping: items.filter { $0.source != nil && $0.age != nil && !$0.isReferenceOnly },
                               by: { $0.age ?? "" })
        let other = items.filter { $0.source == nil || $0.age == nil || $0.isReferenceOnly }
        let stages = ageStages(byAge, kind: kind)
        let active = stages.filter { $0.time == .current }
        let future = stages.filter { $0.time == .future }
        let past = stages.filter { $0.time == .past }.reversed()
        let isVaccine = kind == .vaccine

        if isVaccine, let source = projection.scheduleSources.first(where: { $0.id == "ru-vaccines" }) {
            Section { Link("Россия · Национальный календарь", destination: source.url) }
        }
        if stages.isEmpty, other.allSatisfy(\.isReferenceOnly) {
            unavailable
        }
        ForEach(active + future) { stage in
            Section {
                stageGroup(stage, items: byAge[stage.age, default: []], isVaccine: isVaccine,
                           open: stage.id == active.first?.id || stage.id == future.first?.id)
            }
        }
        if !other.isEmpty {
            Section("Другие пункты") { itemRows(other, showDate: true) }
        }
        if !showMore, all.count > visible.count {
            Button("Показать больше") { showMore = true }
        }
        if !past.isEmpty {
            Section("Прошедшие этапы") {
                ForEach(past) { stage in
                    stageGroup(stage, items: byAge[stage.age, default: []], isVaccine: isVaccine, open: false)
                }
            }
        }
    }

    private var unavailable: some View {
        Section {
            if projection.calendarMode == .off {
                Text("Возрастной календарь выключен.")
                    .foregroundStyle(.secondary)
            } else if !baby.healthHomeHasBirthDay {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                    Text("Укажите дату рождения, чтобы видеть рекомендации по возрасту.")
                        .foregroundStyle(.secondary)
                    if let onSetBirthDate {
                        Button("Указать дату рождения") { onSetBirthDate() }
                            .accessibilityIdentifier("health.birthdate.set")
                    }
                }
            } else {
                Text("Возрастные рекомендации недоступны.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private enum StageTime {
        case past, current, future
    }

    private struct Stage: Identifiable {
        let age: String
        let time: StageTime
        let start: Date?
        let end: Date?

        var id: String {
            age
        }
    }

    private func ageStages(_ byAge: [String: [HealthPlanItem]], kind: HealthKind) -> [Stage] {
        let today = CivilDay(date: .now, timeZone: .current)
        guard let day = today.healthDate else { return [] }

        // The published windows anchor stage ordering independently of edited recommendations.
        let schedule = HealthSchedule.russian?.plan(for: baby, today: today, allAges: true) ?? []
        let baseline = schedule.filter { $0.kind == kind && !$0.isReferenceOnly }
        let anchors = Dictionary(grouping: baseline, by: { $0.age ?? "" })
        let currentMilestone = baseline.filter { $0.recommendedUntil == nil }
            .compactMap { $0.recommended?.healthDate }.filter { $0 <= day }.max()
        let calendar = CivilDay.healthCalendar
        let orderedAges = Set(anchors.keys).union(byAge.keys).map { age in
            let items = anchors[age] ?? byAge[age, default: []]
            let start = items.compactMap { $0.recommended?.healthDate }.min()
            let end = items.compactMap { $0.recommendedUntil?.healthDate }.max()
            return (age: age, start: start, end: end)
        }.sorted {
            let left = $0.end ?? $0.start ?? .distantFuture
            let right = $1.end ?? $1.start ?? .distantFuture
            return left == right ? $0.age < $1.age : left < right
        }
        return orderedAges.compactMap { window -> Stage? in
            guard byAge[window.age] != nil else { return nil }
            let time: StageTime
            if let start = window.start, start <= day {
                let withinCheckupAge = kind != .vaccine && start == currentMilestone
                    && (calendar.date(byAdding: .year, value: 1, to: start) ?? start) > day
                if let end = window.end {
                    time = end >= day ? .current : .past
                } else {
                    time = start == day || withinCheckupAge ? .current : .past
                }
            } else {
                time = .future
            }
            return Stage(age: window.age, time: time, start: window.start, end: window.end)
        }
    }

    private func stageGroup(_ stage: Stage, items: [HealthPlanItem], isVaccine: Bool, open: Bool) -> some View {
        let required = items.filter {
            $0.key != "doctor-pediatrician-0m" && $0.condition == nil && $0.approximate != true
                && $0.disposition != .notApplicable && $0.disposition != .exempt
        }
        let done = required.count { projection.completedKeys.contains($0.key) }
        return DisclosureGroup(isExpanded: Binding(
            get: { expansion[stage.age] ?? open },
            set: { expansion[stage.age] = $0 }
        )) {
            itemRows(items)
        } label: {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(items.compactMap(\.displayAge).first ?? stage.age)
                    .font(AppDesign.Typography.itemTitle)
                if isVaccine, let start = stage.start {
                    Text(stage.end.map { "\(compactDate(start)) — \(compactDate($0))" } ?? compactDate(start))
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
                if stage.time == .current {
                    Text("Актуально")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(AppDesign.Palette.diaperInk)
                }
                if !isVaccine, !required.isEmpty, stage.time != .past || done > 0 {
                    ProgressView(value: Double(done), total: Double(required.count)) {
                        Text("Выполнено \(done) из \(required.count)")
                            .font(AppDesign.Typography.detail)
                    }
                }
            }
        }
    }

    private func itemRows(_ items: [HealthPlanItem], showDate: Bool = false) -> some View {
        let ordered = items.sorted {
            let left = ($0.recommendedUntil ?? $0.recommended)?.healthDate ?? .distantFuture
            let right = ($1.recommendedUntil ?? $1.recommended)?.healthDate ?? .distantFuture
            return left == right ? $0.key < $1.key : left < right
        }
        return ForEach(ordered) { item in
            let completed = projection.completedKeys.contains(item.key)
            if item.key == "doctor-pediatrician-0m", item.disposition == .normal, !completed {
                NavigationLink(value: HealthRoute.plan(item.key)) {
                    HealthHomeRow(
                        title: item.displayTitle,
                        detail: String(localized: "Профилактический осмотр в первые 28 дней жизни."),
                        icon: .kind(item.kind)
                    )
                }
                .listRowInsets(.vertical, AppDesign.Spacing.related)
            } else {
                let actualDay = projection.facts.lazy.compactMap { record -> CivilDay? in
                    guard case let .fact(fact) = record.body,
                          fact.items.contains(where: { $0.key == item.key }) else { return nil }
                    return fact.day
                }.first
                HealthChecklistPlanLink(item: item, completed: completed, actualDay: actualDay,
                                        canRemove: completed && projection.removableQuickMark(for: item.key) != nil,
                                        showDate: showDate, isWriting: isWriting)
                {
                    toggle(item, completed)
                }
            }
        }
    }
}

private struct HealthChecklistPlanLink: View {
    let item: HealthPlanItem
    let completed: Bool
    let actualDay: CivilDay?
    let canRemove: Bool
    let showDate: Bool
    let isWriting: Bool
    let toggle: () -> Void

    private var title: String {
        guard item.kind == .vaccine, item.source != nil, !item.infections.isEmpty else { return item.displayTitle }
        let infection = HealthLocalization.joinedInfections(item.displayInfections)
        guard let dose = item.displayDose else { return infection }
        return "\(infection) · \(dose.components(separatedBy: " (")[0].healthUnbreakableDose)"
    }

    private var status: String? {
        if completed {
            return String(localized: "Выполнено")
        }
        switch item.disposition {
        case .normal:
            if item.approximate == true {
                return String(localized: "Примерный срок")
            }
            return item.isReferenceOnly ? String(localized: "Сезонная вакцинация") : nil
        case .deferred: return String(localized: "Перенесено")
        case .exempt:
            return HealthExemptionPolicy.isExpired(item.exemptionUntil)
                ? String(localized: "Срок медотвода истёк") : String(localized: "Медотвод")
        case .notApplicable: return String(localized: "Неприменимо")
        }
    }

    private var detail: String {
        var parts = [status, item.displayCondition].compactMap(\.self)
        if let risk = item.dose?.components(separatedBy: "; ").last, risk.hasPrefix("для групп риска") {
            let value = String(risk.trimmingCharacters(in: CharacterSet(charactersIn: ")")))
            parts.append(HealthLocalization.localized(value))
        }
        if item.disposition == .exempt, let until = item.exemptionUntil, let date = until.healthDate {
            parts.append(String(localized: "до \(compactDate(date))"))
        }
        if let day = actualDay?.healthDate, completed {
            parts.append(compactDate(day))
        } else if showDate || item.disposition == .deferred || item.recommendedUntil != nil,
                  let start = item.recommended?.healthDate
        {
            let end = item.recommendedUntil?.healthDate
            parts.append(end.map { "\(compactDate(start)) — \(compactDate($0))" } ?? compactDate(start))
        }
        return parts.joined(separator: " · ")
    }

    private var canToggle: Bool {
        !item.isReferenceOnly && (completed || item.disposition == .normal || item.disposition == .deferred)
    }

    private var tint: Color {
        if completed {
            return AppDesign.Palette.success
        }
        if canToggle {
            return AppDesign.Palette.accent
        }
        return .secondary
    }

    private var toggleLabel: String {
        if !completed {
            return String(localized: "Отметить выполнение: \(item.displayTitle)")
        }
        if canRemove {
            return String(localized: "Снять отметку о выполнении: \(item.displayTitle)")
        }
        return String(localized: "Открыть подробности: \(item.displayTitle)")
    }

    private var marker: some View {
        Image(systemName: completed ? "checkmark.circle" : "circle")
            .font(.title3)
            .foregroundStyle(tint)
            .frame(width: AppDesign.Metrics.minimumTouch, height: AppDesign.Metrics.minimumTouch)
            .contentShape(Rectangle())
    }

    var body: some View {
        HStack(spacing: 0) {
            if canToggle {
                Button(action: toggle) { marker }
                    .buttonStyle(.borderless)
                    .disabled(isWriting)
                    .accessibilityLabel(Text(toggleLabel))
                    .accessibilityValue(detail.isEmpty ? String(localized: "Не выполнено") : detail)
            } else if item.kind == .vaccine, !item.isReferenceOnly {
                marker.accessibilityHidden(true)
            }
            NavigationLink(value: HealthRoute.plan(item.key)) {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(title)
                        .font(AppDesign.Typography.itemTitle)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            }
            .accessibilityLabel(Text(item.displayTitle))
            .accessibilityValue(
                detail.isEmpty && !item.isReferenceOnly ? String(localized: "Не выполнено") : detail
            )
        }
        .listRowInsets(.vertical, AppDesign.Spacing.related)
        .listRowInsets(.leading, AppDesign.Spacing.related)
    }
}

private func compactDate(_ date: Date) -> String {
    let calendar = CivilDay.healthCalendar
    let format = Date.FormatStyle(locale: .current, calendar: calendar,
                                  timeZone: calendar.timeZone).day().month(.abbreviated)
    return date.formatted(calendar.isDate(date, equalTo: .now, toGranularity: .year) ? format : format.year())
}

extension HealthProjection {
    func removableQuickMark(for key: String) -> HealthRecord? {
        let matches = facts.filter { record in
            guard case let .fact(fact) = record.body else { return false }
            return fact.items.contains { $0.key == key && !$0.isReferenceOnly }
        }
        guard matches.count == 1, let mark = matches.first, case let .fact(fact) = mark.body,
              fact.quickMark == true, fact.items.count == 1, fact.visitID == nil,
              fact.facility == fact.items.first?.facility,
              fact.doctor == nil, fact.note == nil, fact.vaccine == nil, fact.lot == nil,
              fact.manufacturer == nil, fact.reaction == nil
        else { return nil }

        return mark
    }

    func outcomeVisits(for key: String, now: Date = .now) -> [HealthRecord] {
        visits.filter { record in
            guard let visit = record.healthLinkedVisit, visit.status != .cancelled,
                  visit.items.contains(where: { $0.key == key }) else { return false }

            return visit.actualDay != nil || visit.status == .completed || visit.status == .partial
                || visit.status == .awaiting || (visit.status.hasScheduledTime && visit.end <= now)
        }
    }
}

extension Baby {
    var healthHomeHasBirthDay: Bool {
        guard birthDateConfirmed, let birth = birthDay?.healthDate,
              let today = CivilDay(date: Date(), timeZone: .current).healthDate
        else { return false }

        return birth <= today
    }
}
