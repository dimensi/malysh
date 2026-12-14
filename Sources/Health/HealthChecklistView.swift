import SwiftUI

struct HealthChecklistSections: View {
    let projection: HealthProjection
    let baby: Baby
    let firstKind: HealthKind
    let complete: (HealthPlanItem) -> Void

    @State private var expansion: [String: Bool] = [:]

    private var isVaccine: Bool {
        firstKind == .vaccine
    }

    var body: some View {
        let items = projection.visiblePlanItems.filter { ($0.kind == .vaccine) == isVaccine }
        let byAge = Dictionary(grouping: items.filter { $0.source != nil && $0.age != nil && !$0.isReferenceOnly },
                               by: { $0.age ?? "" })
        let other = items.filter { $0.source == nil || $0.age == nil || $0.isReferenceOnly }
        let links = checklistLinks
        let stages = ageStages(byAge)
        let nextAge = stages.first { $0.time == .future }?.age
        let active = stages.filter { $0.time == .current }.sorted {
            if $0.priority != $1.priority {
                return $0.priority < $1.priority
            }
            if $0.start != $1.start {
                return ($0.start ?? .distantPast) > ($1.start ?? .distantPast)
            }
            return $0.age < $1.age
        }
        let upcoming = active + stages.filter { $0.time == .future }

        if stages.isEmpty, other.allSatisfy(\.isReferenceOnly) {
            Section {
                if projection.calendarMode == .off {
                    Text("Возрастной календарь выключен.")
                } else if !baby.healthHomeHasBirthDay {
                    Text("Подтвердите дату рождения в профиле малыша.")
                } else {
                    Text("Возрастные рекомендации недоступны.")
                }
            }
            .foregroundStyle(.secondary)
        }

        if isVaccine, !upcoming.isEmpty {
            Section {
                ForEach(upcoming, id: \.age) { stage in
                    stageGroup(stage, items: byAge[stage.age, default: []], links: links,
                               open: stage.age == active.first?.age || stage.age == nextAge)
                }
            }
        } else {
            ForEach(upcoming, id: \.age) { stage in
                Section {
                    stageGroup(stage, items: byAge[stage.age, default: []], links: links,
                               open: stage.age == active.first?.age || stage.age == nextAge)
                }
            }
        }
        if !other.isEmpty {
            Section("Другие пункты") {
                itemRows(other, links: links, time: nil)
            }
        }
        let past = stages.filter { $0.time == .past }
        if !past.isEmpty {
            Section {
                DisclosureGroup("Прошедшие этапы") {
                    ForEach(past.reversed(), id: \.age) { stage in
                        stageGroup(stage, items: byAge[stage.age, default: []], links: links, open: false)
                    }
                }
            }
        }
    }

    private struct Stage {
        let age: String
        let time: StageTime
        let start: Date?
        let end: Date?
        let priority: Int
    }

    fileprivate enum StageTime {
        case past, current, future
    }

    private func ageStages(_ byAge: [String: [HealthPlanItem]]) -> [Stage] {
        let today = CivilDay(date: Date(), timeZone: .current)
        guard let day = today.healthDate else { return [] }

        // Unedited age anchors keep a rescheduled item from changing the child's current stage.
        let schedule = HealthSchedule.russian?.plan(for: baby, today: today, allAges: true) ?? []
        let baseline = schedule.filter { ($0.kind == .vaccine) == isVaccine && !$0.isReferenceOnly }
        let anchors = Dictionary(grouping: baseline, by: { $0.age ?? "" })
        let milestones = baseline.filter { $0.recommendedUntil == nil }.compactMap { $0.recommended?.healthDate }
        let currentMilestone = milestones.filter { $0 <= day }.max()
        let calendar = CivilDay.healthCalendar

        return byAge.keys.map { age -> Stage in
            let visible = byAge[age, default: []]
            let items = anchors[age] ?? visible
            let selectedKind = visible.filter { $0.kind == firstKind }
            let priority = if selectedKind.contains(where: { $0.condition == nil && $0.approximate != true }) {
                0
            } else if visible.contains(where: { $0.condition == nil && $0.approximate != true }) {
                1
            } else {
                selectedKind.isEmpty ? 3 : 2
            }
            guard let start = items.compactMap({ $0.recommended?.healthDate }).min() else {
                return Stage(age: age, time: .future, start: nil, end: nil, priority: priority)
            }
            let end = items.compactMap { $0.recommendedUntil?.healthDate }.max()
            let withinCheckupAge = !isVaccine && start == currentMilestone
                && (calendar.date(byAdding: .year, value: 1, to: start) ?? start) > day
            let time: StageTime = if start > day {
                .future
            } else if let end {
                end >= day ? .current : .past
            } else {
                start == day || withinCheckupAge ? .current : .past
            }
            return Stage(age: age, time: time, start: start, end: end, priority: priority)
        }.sorted {
            $0.start == $1.start ? $0.age < $1.age : ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture)
        }
    }

    private func vaccineMarker(for time: StageTime, done: Bool) -> some View {
        let marker = if done {
            "checkmark.circle.fill"
        } else if time == .current {
            "circle.inset.filled"
        } else {
            "circle"
        }
        let tint = done ? AppDesign.Palette.success : time == .current ? AppDesign.Palette.accent : Color.secondary

        return VStack(spacing: 0) {
            Image(systemName: marker)
                .foregroundStyle(tint)
                .font(.headline)
            Rectangle()
                .fill(Color.secondary.opacity(0.3))
                .frame(width: 2, height: AppDesign.Spacing.row)
        }
        .accessibilityHidden(true)
    }

    private func stageGroup(_ stage: Stage, items: [HealthPlanItem], links: [String: [LinkedEntry]],
                            open: Bool) -> some View
    {
        let required = items.filter {
            $0.condition == nil && $0.approximate != true && $0.disposition != .notApplicable && $0
                .disposition != .exempt
        }
        let done = required.count { projection.completedKeys.contains($0.key) }
        let allDone = items.allSatisfy { projection.completedKeys.contains($0.key) }
        return DisclosureGroup(isExpanded: Binding(
            get: { expansion[stage.age] ?? open },
            set: { expansion[stage.age] = $0 }
        )) {
            itemRows(items, links: links, time: stage.time)
        } label: {
            HStack(alignment: .top, spacing: AppDesign.Spacing.group) {
                if isVaccine {
                    vaccineMarker(for: stage.time, done: allDone)
                }
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(stage.age)
                        .font(AppDesign.Typography.itemTitle)
                    if isVaccine, let start = stage.start {
                        Text(stage.end.map { "\(compactDate(start)) — \(compactDate($0))" } ?? compactDate(start))
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                    }
                    if isVaccine, allDone {
                        Text("Выполнено")
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                    } else if items.allSatisfy({ $0.condition != nil }) {
                        Text("При условии")
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                    } else if stage.time == .current {
                        Text("Актуально")
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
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
    }

    private func itemRows(_ items: [HealthPlanItem], links: [String: [LinkedEntry]],
                          time: StageTime?) -> some View
    {
        let kinds: [HealthKind] = switch firstKind {
        case .doctor: [.doctor, .exam]
        case .exam: [.exam, .doctor]
        case .vaccine: [.vaccine]
        }
        return ForEach(kinds, id: \.self) { kind in
            let categoryItems = items.filter { $0.kind == kind }
            if !isVaccine, !categoryItems.isEmpty {
                Text(kind == .doctor ? "Врачи" : "Обследования")
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(categoryItems) { item in
                let entries = links[item.key, default: []]
                HealthChecklistPlanLink(item: item, completed: projection.completedKeys.contains(item.key),
                                        actualDay: entries.first(where: { $0.day != nil })?.day, time: time)
                {
                    complete(item)
                }
                ForEach(entries) { link in
                    NavigationLink(value: link.id) {
                        Text(link.title)
                            .font(AppDesign.Typography.detail)
                            .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                    }
                }
            }
        }
    }

    private var checklistLinks: [String: [LinkedEntry]] {
        var links: [String: [LinkedEntry]] = [:]

        for record in projection.facts {
            guard case let .fact(fact) = record.body else { continue }
            for key in Set(fact.items.map(\.key)) {
                links[key, default: []].append(LinkedEntry(id: .fact(record.id), title: "Запись: \(fact.title)",
                                                           day: fact.day))
            }
        }
        for record in projection.visits {
            guard case let .visit(visit) = record.body else { continue }
            for key in Set(visit.items.map(\.key)) {
                links[key, default: []].append(LinkedEntry(id: .visit(record.id), title: "Визит: \(visit.title)",
                                                           day: nil))
            }
        }

        return links
    }

    private struct LinkedEntry: Identifiable {
        let id: HealthRoute
        let title: String
        let day: CivilDay?
    }
}

struct HealthChecklistCompletion: View {
    let store: HealthStore
    let babyID: UUID
    let item: HealthPlanItem

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var day = CivilDay(date: Date(), timeZone: .current)
    @State private var epoch: UUID
    @State private var operation: Task<Void, Never>?
    @State private var error: String?

    init(store: HealthStore, babyID: UUID, item: HealthPlanItem) {
        self.store = store
        self.babyID = babyID
        self.item = item
        _epoch = State(initialValue: store.epoch)
    }

    var body: some View {
        let today = CivilDay(date: Date(), timeZone: .current)
        Form {
            Section {
                Text(item.title)
                DatePicker("Дата выполнения", selection: $day.healthPickerDate,
                           in: ...today.healthPickerDate, displayedComponents: .date)
                    .environment(\.calendar, CivilDay.healthCalendar)
                    .environment(\.timeZone, CivilDay.healthCalendar.timeZone)
            }
        }
        .navigationTitle("Отметить выполнение")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена", role: .cancel) { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save)
            }
        }
        .disabled(operation != nil)
        .interactiveDismissDisabled(operation != nil)
        .onAppear { draftPresented.wrappedValue = true }
        .onDisappear {
            operation?.cancel()
            draftPresented.wrappedValue = false
        }
        .alert("Не удалось сохранить факт", isPresented: .healthError($error)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private func save() {
        let fact = HealthFact(title: item.title, kind: item.kind, day: day, items: [item],
                              facility: item.facility, infections: item.infections, dose: item.dose)
        let record = HealthRecord(babyID: babyID, body: .fact(fact))
        operation = Task {
            defer { operation = nil }
            do {
                try await store.create([record], epoch: epoch)
                try Task.checkCancellation()
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct HealthChecklistPlanLink: View {
    let item: HealthPlanItem
    let completed: Bool
    let actualDay: CivilDay?
    let time: HealthChecklistSections.StageTime?
    let complete: () -> Void

    private var title: String {
        if item.kind == .vaccine, item.source != nil, !item.infections.isEmpty {
            return item.infections.joined(separator: ", ")
        }
        return item.title
    }

    private var detail: String {
        var parts = [status].compactMap(\.self)
        if item.condition != nil {
            parts.append("При условии")
        }
        if let day = actualDay?.healthDate, completed {
            parts.append(compactDate(day))
        } else if time == nil || item.disposition == .deferred, let start = item.recommended?.healthDate {
            parts.append(compactDate(start))
        }
        if let dose = item.dose {
            parts.append(dose)
        }
        return parts.joined(separator: " · ")
    }

    private var status: String? {
        if completed {
            return "Выполнено"
        }
        switch item.disposition {
        case .normal:
            if item.approximate == true {
                return "Примерный срок"
            }
            return item.isReferenceOnly ? "Сезонная вакцинация" : nil
        case .deferred: return "Отложено"
        case .exempt: return "Медотвод"
        case .notApplicable: return "Не применяется"
        }
    }

    var body: some View {
        HStack(spacing: AppDesign.Spacing.group) {
            if !completed, !item.isReferenceOnly, item.disposition == .normal || item.disposition == .deferred {
                Button(action: complete) {
                    Image(systemName: "circle")
                        .frame(width: AppDesign.Metrics.minimumTouch, height: AppDesign.Metrics.minimumTouch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .tint(time == .current ? AppDesign.Palette.accent : .secondary)
                .accessibilityLabel("Отметить выполнение: \(item.title)")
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
                .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            }
            .accessibilityLabel(item.title)
            .accessibilityValue(detail)
        }
    }
}

private func compactDate(_ date: Date) -> String {
    let calendar = CivilDay.healthCalendar
    let format = Date.FormatStyle(locale: Locale(identifier: "ru_RU"), calendar: calendar,
                                  timeZone: calendar.timeZone).day().month(.abbreviated)
    return date.formatted(calendar.isDate(date, equalTo: Date(), toGranularity: .year) ? format : format.year())
}

extension Baby {
    var healthHomeHasBirthDay: Bool {
        guard birthDateConfirmed, let birth = birthDay?.healthDate,
              let today = CivilDay(date: Date(), timeZone: .current).healthDate
        else { return false }

        return birth <= today
    }
}
