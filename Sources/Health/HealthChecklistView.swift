import SwiftUI

struct HealthChecklistSections: View {
    let projection: HealthProjection
    let baby: Baby

    var body: some View {
        let items = projection.planItems.filter { $0.source == "ru-checkups" && $0.age != nil }
        let groups = Dictionary(grouping: items, by: { $0.age ?? "" })
        let ages = items.map { $0.age ?? "" }.uniqued()
        let links = checklistLinks

        if items.isEmpty {
            Section {
                if projection.calendarMode == .off {
                    Text("Возрастной календарь выключен.")
                } else if !baby.healthHomeHasBirthDay {
                    Text("Подтвердите дату рождения в профиле малыша, чтобы увидеть осмотры по возрастам.")
                } else {
                    Text("Возрастные рекомендации недоступны.")
                }
            }
            .foregroundStyle(.secondary)
        } else {
            Section {
                Text("Условия указаны для отдельных осмотров. Подходят ли они ребёнку, уточните у врача.")
                    .foregroundStyle(.secondary)
            }
            ForEach(ages, id: \.self) { age in
                let items = groups[age, default: []]
                let required = items.filter {
                    $0.condition == nil && $0.approximate != true
                        && $0.disposition != .notApplicable && $0.disposition != .exempt
                }
                let completed = required.filter { projection.completedKeys.contains($0.key) }.count
                let total = required.count

                DisclosureGroup {
                    ForEach(items) { item in
                        HealthChecklistPlanLink(item: item, completed: projection.completedKeys.contains(item.key))
                        ForEach(links[item.key, default: []]) { link in
                            NavigationLink(value: link.id) {
                                Label(link.title, systemImage: link.symbol)
                                    .font(AppDesign.Typography.detail)
                                    .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                            }
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text(age)
                            .font(AppDesign.Typography.itemTitle)
                        if total > 0 {
                            ProgressView(value: Double(completed), total: Double(total)) {
                                Text("Выполнено \(completed) из \(total) основных пунктов")
                                    .font(AppDesign.Typography.detail)
                            }
                        } else {
                            Text("Нет основных пунктов")
                                .font(AppDesign.Typography.detail)
                                .foregroundStyle(.secondary)
                        }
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
                                                           symbol: "checkmark.circle"))
            }
        }
        for record in projection.visits {
            guard case let .visit(visit) = record.body else { continue }
            for key in Set(visit.items.map(\.key)) {
                links[key, default: []].append(LinkedEntry(id: .visit(record.id), title: "Визит: \(visit.title)",
                                                           symbol: "calendar"))
            }
        }

        return links
    }

    private struct LinkedEntry: Identifiable {
        let id: HealthRoute
        let title: String
        let symbol: String
    }
}

struct HealthChecklistPlanLink: View {
    let item: HealthPlanItem
    let completed: Bool

    private var detail: String {
        var parts = [status]
        if let start = item.recommended?.healthDate {
            let firstDay = healthHomeDayLabel(start)
            if let end = item.recommendedUntil?.healthDate, end != start {
                parts.append("\(firstDay) — \(healthHomeDayLabel(end))")
            } else {
                parts.append(firstDay)
            }
        }
        if let dose = item.dose {
            parts.append(dose)
        }
        if let condition = item.condition {
            parts.append(condition)
        }
        if let guidance = item.guidance {
            parts.append(guidance)
        }

        return parts.joined(separator: " · ")
    }

    private var status: String {
        if completed {
            return "Выполнено"
        }
        switch item.disposition {
        case .normal:
            if item.condition != nil {
                return "При условии"
            }
            return item.approximate == true ? "Примерный срок" : "В плане"
        case .deferred: return "Отложено"
        case .exempt: return "Медотвод"
        case .notApplicable: return "Не применяется"
        }
    }

    var body: some View {
        NavigationLink(value: HealthRoute.plan(item.key)) {
            HealthHomeRow(title: item.title, detail: detail,
                          symbol: completed ? "checkmark.circle" : item.kind.healthHomeSymbol)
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

private extension [String] {
    func uniqued() -> [String] {
        var seen = Set<String>()
        return filter { seen.insert($0).inserted }
    }
}
