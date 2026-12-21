import SwiftUI
import UIKit

struct HealthTodayContextCard: View {
    let projection: HealthProjection
    let openVisit: (UUID) -> Void
    let openStage: (String) -> Void
    let openEditor: (HealthTodayEditor) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        switch projection.today {
        case let .booking(item):
            bookingCard(item)
        case let .upcoming(record):
            if case let .visit(visit) = record.body {
                visitCard(record, visit: visit, now: Date(), presentation: .upcoming)
            }
        case let .imminent(record):
            if case let .visit(visit) = record.body {
                TimelineView(.periodic(from: visit.start.addingTimeInterval(-86400), by: 60)) { context in
                    visitCard(record, visit: visit, now: context.date, presentation: .imminent)
                }
            }
        case let .postVisit(record):
            if case let .visit(visit) = record.body {
                visitCard(record, visit: visit, now: Date(), presentation: .postVisit)
            }
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private func bookingCard(_ item: HealthPlanItem) -> some View {
        let count = specialistCount(for: item)
        if let age = item.age, count > 1, let phrase = agePhrase(item)?.capitalizingFirst {
            CheckupCard(subtitle: "\(phrase) · \(specialistCountLabel(count))") {
                openStage(age)
            }
        } else {
            card(item.displayTitle, subtitle: bookingSubtitle(item), symbol: symbol(for: item.kind)) {
                if dynamicTypeSize.isAccessibilitySize {
                    actionButton(String(localized: "Запись на визит"),
                                 accessibilityTitle: String(localized: "Запланировать визит"))
                    {
                        openEditor(.book(item))
                    }
                } else {
                    actionButton(String(localized: "Запланировать визит"), symbol: "plus") {
                        openEditor(.book(item))
                    }
                }
            }
        }
    }

    private func specialistCount(for item: HealthPlanItem) -> Int {
        guard item.kind == .doctor, item.source == "ru-checkups", let age = item.age,
              let day = item.recommended, !projection.explicitlyDeferredKeys.contains(item.key)
        else { return 0 }

        return Set(projection.attention.compactMap { attention -> String? in
            guard case let .booking(candidate) = attention, candidate.kind == .doctor,
                  candidate.source == "ru-checkups", candidate.age == age, candidate.recommended == day,
                  !projection.explicitlyDeferredKeys.contains(candidate.key)
            else { return nil }

            return candidate.title
        }).count
    }

    private func specialistCountLabel(_ count: Int) -> String {
        String(localized: "\(count) специалист")
    }

    private func bookingSubtitle(_ item: HealthPlanItem) -> String {
        if item.healthIsManualPlan {
            return String(localized: "Назначение врача")
        }
        if projection.explicitlyDeferredKeys.contains(item.key) {
            return String(localized: "Перенесено")
        }

        let category = switch item.kind {
        case .doctor: String(localized: "Плановый осмотр")
        case .vaccine: String(localized: "Вакцинация")
        case .exam: String(localized: "Плановое обследование")
        }

        guard let phrase = agePhrase(item) else { return category }

        return switch item.kind {
        case .doctor: String(localized: "Плановый осмотр \(phrase)")
        case .vaccine: String(localized: "Вакцинация \(phrase)")
        case .exam: String(localized: "Плановое обследование \(phrase)")
        }
    }

    private func agePhrase(_ item: HealthPlanItem) -> String? {
        guard let age = item.age else { return nil }
        guard HealthLocalization.confirmsCanonicalAge(item) else { return age }
        let displayed = item.displayAge ?? age
        return switch age {
        case "Первые 24 часа жизни": String(localized: "в первые 24 часа жизни")
        case "Первые 28 дней": String(localized: "в первые 28 дней")
        case "3–7-й день жизни": String(localized: "на 3–7-й день жизни")
        default:
            if age.first?.isNumber == true {
                String(localized: "в \(displayed)")
            } else {
                displayed.lowercased(with: Locale.current)
            }
        }
    }

    private func symbol(for kind: HealthKind) -> String {
        switch kind {
        case .doctor: "stethoscope"
        case .vaccine: "syringe"
        case .exam: "list.clipboard"
        }
    }

    private enum VisitPresentation {
        case upcoming, imminent, postVisit
    }

    private func visitCard(
        _ record: HealthRecord, visit: MedicalVisit, now: Date, presentation: VisitPresentation
    ) -> some View {
        let zone = TimeZone(identifier: visit.timeZoneID) ?? .current
        let format = Date.FormatStyle(locale: .current, timeZone: zone)
        let timeFormat = format.hour().minute()
        let time = visit.start.formatted(zone == .current ? timeFormat : timeFormat.timeZone(.specificName(.short)))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let dayFormat = format.day().month(.wide)
        let sameYear = calendar.isDate(visit.start, equalTo: now, toGranularity: .year)
        let day = visit.start.formatted(sameYear ? dayFormat : dayFormat.year())

        let displayedTitle = visit.displayTitle
        let title = presentation == .imminent ? countdown(to: visit.start, now: now) : displayedTitle
        let subtitle = switch presentation {
        case .upcoming: String(localized: "\(day) в \(time)")
        case .imminent: "\(displayedTitle) · \(time)"
        case .postVisit: visitDaySubtitle(day, time: time, isToday: calendar.isDate(visit.start, inSameDayAs: now))
        }

        return card(title, subtitle: subtitle) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.related))
                : AnyLayout(HStackLayout(spacing: AppDesign.Spacing.group))
            layout {
                if presentation == .postVisit {
                    actionButton(String(localized: "Отметить посещение")) { openEditor(.outcome(record, visit)) }
                } else {
                    actionButton(String(localized: "Подробнее")) { openVisit(record.id) }
                }
                Menu {
                    Button("Перенести", systemImage: "calendar") { openEditor(.reschedule(record)) }
                    if let facility = visit.facility?.facility {
                        HealthFacilityRouteButton(facility: facility)
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Действия с визитом")
            }
        }
    }

    private func visitDaySubtitle(_ day: String, time: String, isToday: Bool) -> String {
        let displayedDay = isToday ? String(localized: "Сегодня") : day
        return String(localized: "\(displayedDay) в \(time)")
    }

    private func countdown(to start: Date, now: Date) -> String {
        let remaining = start.timeIntervalSince(now)
        guard remaining > 0 else { return String(localized: "Приём начался") }

        let minutes = Int((remaining / 60).rounded(.up))
        let hours = minutes / 60
        let remainder = minutes % 60

        if hours == 0 {
            return String(localized: "Через \(remainder) минуты")
        }
        if remainder == 0 {
            return String(localized: "Через \(hours) часа")
        }

        let hoursLabel = String(localized: "\(hours) часа")
        let duration = String(localized: "\(hoursLabel) \(remainder) минуты")
        return String(localized: "Через \(duration)")
    }

    private func card(
        _ title: String, subtitle: String, symbol: String = "stethoscope", @ViewBuilder actions: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Label(title, systemImage: symbol)
                .font(.title3.bold())
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.primary.opacity(0.75))
            actions()
        }
        .diaryCard(color: AppDesign.Palette.health, inset: AppDesign.Spacing.actionInset)
        .tint(AppDesign.Palette.healthInk)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("health.today.card")
    }

    private func actionButton(
        _ title: String, symbol: String? = nil, trailingSymbol: Bool = false, accessibilityTitle: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if let symbol, !trailingSymbol {
                    Label(title, systemImage: symbol)
                } else if let symbol {
                    Text("\(title) \(Image(systemName: symbol))")
                } else {
                    Text(title)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .accessibilityLabel(Text(accessibilityTitle ?? title))
    }
}

private extension String {
    var capitalizingFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}

/// Rebuilds on record/diary changes and at the next meaningful time boundary, not at each Today tick.
struct HealthTodayProjectionView<Content: View>: View {
    let store: HealthStore
    let baby: Baby?
    @ViewBuilder let content: (HealthProjection?) -> Content

    @Environment(\.scenePhase) private var scenePhase
    @State private var calendarRevision = 0
    @State private var result: Result?

    private struct Input: Equatable {
        let epoch: UUID
        let baby: Baby
        let records: [HealthRecord]
        let calendarRevision: Int
    }

    private struct Result {
        let input: Input
        let projection: HealthProjection
    }

    var body: some View {
        let input = baby.flatMap { baby in
            store.isReady && store.babyID == baby.id
                ? Input(epoch: store.epoch, baby: baby, records: store.records, calendarRevision: calendarRevision)
                : nil
        }
        let projection: HealthProjection? = result.flatMap { snapshot in
            guard let input, snapshot.input.epoch == input.epoch, snapshot.input.baby == input.baby,
                  snapshot.input.records == input.records else { return nil }

            return snapshot.projection
        }

        // The caller supplies a real container even before the first projection is ready.
        content(projection)
            .task(id: input) {
                guard let input else {
                    result = nil
                    return
                }
                while !Task.isCancelled {
                    let snapshot = await HealthTodayProjectionWorker.shared.snapshot(
                        baby: input.baby,
                        records: input.records
                    )
                    guard !Task.isCancelled else { return }
                    result = Result(input: input, projection: snapshot.projection)
                    try? await Task.sleep(for: .seconds(max(0, snapshot.refreshAt.timeIntervalSinceNow)))
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    calendarRevision += 1
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
                .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)))
            { _ in
                calendarRevision += 1
            }
    }
}

private actor HealthTodayProjectionWorker {
    static let shared = HealthTodayProjectionWorker()

    func snapshot(baby: Baby, records: [HealthRecord]) -> (projection: HealthProjection, refreshAt: Date) {
        let now = Date()
        let timeZone = TimeZone.current
        let projection = HealthProjection(baby: baby, records: records, now: now, timeZone: timeZone)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var refreshAt = calendar.dateInterval(of: .day, for: now)?.end ?? now.addingTimeInterval(86400)

        for record in projection.visits {
            guard case let .visit(visit) = record.body else { continue }
            let boundaries: [Date] = switch visit.status {
            case .planned, .rescheduled: [
                    visit.start.addingTimeInterval(-86400),
                    visit.end,
                    visit.snoozeUntil ?? visit.end,
                ]
            case .awaiting: visit.snoozeUntil.map { [$0] } ?? []
            default: []
            }
            for boundary in boundaries where boundary > now {
                refreshAt = min(refreshAt, boundary)
            }
        }

        return (projection, refreshAt)
    }
}
