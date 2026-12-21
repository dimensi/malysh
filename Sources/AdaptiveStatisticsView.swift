import Charts
import SwiftUI

enum StatisticsDaySelection {
    case today
    case historical(day: DateComponents, selectedOn: DateComponents)

    private static let dayComponents: Set<Calendar.Component> = [.era, .year, .month, .day]

    init(day: Date, now: Date, calendar: Calendar) {
        let selected = calendar.dateComponents(Self.dayComponents, from: day)
        let current = calendar.dateComponents(Self.dayComponents, from: now)
        self = calendar.compare(day, to: now, toGranularity: .day) == .orderedAscending
            ? .historical(day: selected, selectedOn: current) : .today
    }

    func day(at now: Date, calendar: Calendar) -> Date {
        guard case let .historical(day, selectedOn) = self,
              selectedOn == calendar.dateComponents(Self.dayComponents, from: now),
              let date = calendar.date(from: day)
        else { return now }
        return date
    }
}

struct AdaptiveStatisticsView: View {
    private struct ViewedEvent: Identifiable {
        let id: UUID
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    let store: AppStore
    let edit: (CareEvent) -> Void
    @State private var selectedDay = StatisticsDaySelection.today
    @State private var selectedEventID: UUID?
    @State private var viewedEvent: ViewedEvent?
    @State private var pendingEditID: UUID?
    @State private var scrolledEventID: String?
    @State private var clockAnchor = Date()

    var body: some View {
        TimelineView(.periodic(from: clockAnchor, by: 60)) { _ in
            statistics(now: Date(), calendar: .autoupdatingCurrent)
        }
        .navigationTitle("Статистика")
        .navigationDestination(for: CareObservationRoute.self) { route in
            CareObservationDestination(store: store, route: route, edit: edit)
        }
        .sheet(item: $viewedEvent, onDismiss: {
            selectedEventID = nil
            scrolledEventID = nil
            guard let id = pendingEditID else { return }
            pendingEditID = nil
            guard let event = store.selectedEvent(id: id) else { return }
            edit(event)
        }) { presented in
            Group {
                if let event = store.selectedEvent(id: presented.id) {
                    let isPending = store.isPendingPartnerEvent(event.id)
                    NavigationStack {
                        DiaryEventDetail(
                            store: store,
                            event: event,
                            edit: { _ in
                                pendingEditID = presented.id
                                viewedEvent = nil
                            },
                            onDelete: isPending ? nil : {
                                Task { await store.deleteEventFromUIReportingErrors(event) }
                                if store.selectedEvent(id: event.id) == nil {
                                    selectedEventID = nil
                                    viewedEvent = nil
                                }
                            },
                            isPending: isPending
                        )
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Готово") { viewedEvent = nil }
                                    .accessibilityIdentifier("statistics.event.done")
                            }
                        }
                    }
                } else {
                    Color.clear
                        .onAppear { viewedEvent = nil }
                }
            }
        }
        .onChange(of: store.selectedID) {
            selectedEventID = nil
            viewedEvent = nil
            pendingEditID = nil
            scrolledEventID = nil
        }
        .onAppear { refreshClock() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshClock()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification))
            .receive(on: DispatchQueue.main))
        { _ in
            refreshClock()
        }
    }

    private func refreshClock() {
        let now = Date()
        let calendar = Calendar.autoupdatingCurrent
        if calendar.isDate(selectedDay.day(at: now, calendar: calendar), inSameDayAs: now) {
            selectedDay = .today
        }
        clockAnchor = now
    }

    private func statistics(now: Date, calendar: Calendar) -> some View {
        let day = selectedDay.day(at: now, calendar: calendar)
        let isToday = calendar.isDate(day, inSameDayAs: now)
        let dayInterval = calendar.dateInterval(of: .day, for: day)
            ?? DateInterval(start: day, end: day)
        let summary = DailyStatistics(events: store.events, day: day, calendar: calendar, now: now)
        let dayEvents = store.events.compactMap { RhythmEvent(event: $0, day: dayInterval, now: now) }
            .sorted { $0.event.start < $1.event.start }
        let stool = StoolDaySummary(dayEvents: dayEvents)
        let selection = Binding(get: { day }, set: { date in
            guard !calendar.isDate(date, inSameDayAs: day) else { return }
            selectedDay = StatisticsDaySelection(day: date, now: Date(), calendar: calendar)
            selectedEventID = nil
            scrolledEventID = nil
        })
        let rhythm = StatisticsRhythm(
            events: dayEvents,
            day: dayInterval,
            currentTime: isToday ? now : nil,
            selectedID: $selectedEventID,
            openEvent: { event in
                viewedEvent = ViewedEvent(id: event.id)
            },
            onChartSelect: { id in
                selectedEventID = id
                scrolledEventID = "statistics.event.\(id.uuidString)"
            }
        )

        return DiaryAdaptiveLayout(paneInset: AppDesign.Spacing.contentInset) { isExpanded in
            DiaryPanes(isExpanded: isExpanded) {
                List {
                    CareObservationSection(store: store)
                    Section {
                        DatePicker(
                            isToday ? "Сегодня" : "За день",
                            selection: selection,
                            in: ...now,
                            displayedComponents: .date
                        )
                        .accessibilityIdentifier("statistics.date")
                        if !isToday {
                            Button("Сегодня") {
                                selectedDay = .today
                                selectedEventID = nil
                                scrolledEventID = nil
                            }
                            .accessibilityIdentifier("statistics.today")
                        }
                    }
                    Section("Итоги дня") {
                        metric("Кормления", value: "\(summary.feeds)", symbol: "heart.fill")
                        metric("Из бутылочки", value: "\(summary.bottleML) мл", symbol: "waterbottle.fill")
                        metric("Мокрые подгузники", value: "\(summary.wetDiapers)", symbol: "drop.fill")
                        metric("Стул", value: "\(summary.dirtyDiapers)", symbol: "checkmark.circle.fill")
                        metric("Сон", value: durationText(summary.sleepSeconds), symbol: "moon.zzz.fill")
                    }
                    if summary.sleepSessionCount > 0 || summary.sleepInterruptionSeconds > 0 {
                        Section("Подробнее о сне") {
                            metric("Сессии сна", value: "\(summary.sleepSessionCount)", symbol: "moon.zzz")
                            metric("Дневной сон", value: durationText(summary.daytimeSleepSeconds), symbol: "sun.max")
                            metric("Ночной сон", value: durationText(summary.nighttimeSleepSeconds), symbol: "moon")
                            metric("В среднем за сон", value: durationText(summary.averageSleepSessionSeconds), symbol: "clock")
                            metric("Самый долгий отрезок", value: durationText(summary.longestContinuousSleepSeconds), symbol: "timer")
                            if summary.sleepInterruptionSeconds > 0 {
                                metric("Паузы внутри сна", value: durationText(summary.sleepInterruptionSeconds), symbol: "pause.circle")
                            }
                        }
                    }
                    if stool.total > 0 {
                        StatisticsStool(summary: stool) { id in
                            viewedEvent = ViewedEvent(id: id)
                        }
                        .id(StoolSectionIdentity(day: dayInterval, diaryID: store.selectedID))
                    }
                    if !isExpanded {
                        rhythm
                    }
                }
                .scrollPosition(id: $scrolledEventID)
                .padding(.trailing, isExpanded ? AppDesign.Spacing.contentInset : 0)
            } detail: {
                List { rhythm }
                    .scrollPosition(id: $scrolledEventID)
                    .padding(.leading, AppDesign.Spacing.contentInset)
            }
        }
    }

    private func metric(_ label: String, value: String, symbol: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.group))
            : AnyLayout(HStackLayout(spacing: AppDesign.Spacing.group))

        return layout {
            Label(label, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
        .padding(.vertical, AppDesign.Spacing.related)
        .accessibilityElement(children: .combine)
    }
}

struct RhythmEvent: Identifiable {
    let event: CareEvent
    let start: Date
    let end: Date
    let sleepSpans: [Range<Date>]

    var id: UUID {
        event.id
    }

    var chartColor: Color {
        switch event.kind {
        case .breast, .bottle: AppDesign.Palette.chartFeeding
        case .diaper: AppDesign.Palette.chartDiaper
        case .sleep: AppDesign.Palette.chartSleep
        }
    }

    init?(event: CareEvent, day: DateInterval, now: Date) {
        guard event.start <= now else { return nil }
        if event.kind == .sleep {
            let spans = event.sleepIntervals(asOf: now).compactMap { span -> Range<Date>? in
                let start = max(span.lowerBound, day.start)
                let end = min(span.upperBound, day.end)
                return start < end ? start ..< end : nil
            }
            guard let first = spans.first, let last = spans.last else { return nil }
            sleepSpans = spans
            start = first.lowerBound
            end = last.upperBound
        } else {
            guard event.start >= day.start, event.start < day.end else { return nil }
            sleepSpans = []
            start = event.start
            end = event.start
        }
        self.event = event
    }
}

struct StoolDaySummary {
    struct ColorCount: Identifiable {
        let color: StoolColor
        var count = 0

        var id: String {
            color.label
        }
    }

    struct Observation: Identifiable {
        let id: UUID
        let time: Date
        let facts: [String]
    }

    private(set) var total = 0
    private(set) var characterized = 0
    private(set) var withConsistency = 0
    private(set) var colors: [ColorCount] = []
    private(set) var observations: [Observation] = []

    /// `dayEvents` already belongs to the selected local day and is in chronological order.
    init(dayEvents: [RhythmEvent]) {
        var colorCounts: [String: ColorCount] = [:]
        for item in dayEvents where item.event.kind == .diaper && item.event.diaperType != .wet {
            total += 1
            guard let details = item.event.stoolDetails else { continue }

            characterized += 1
            if details.consistency != nil {
                withConsistency += 1
            }
            if let color = details.color {
                colorCounts[color.label, default: ColorCount(color: color)].count += 1
            }
            if StoolObservationEngine.needsAttention(details) {
                observations.append(Observation(id: item.id, time: item.start, facts: details.recordedLabels))
            }
        }
        colors = colorCounts.values.sorted { $0.id < $1.id }
    }
}

private struct StoolSectionIdentity: Hashable {
    let day: DateInterval
    let diaryID: UUID?
}

private struct StatisticsStool: View {
    let summary: StoolDaySummary
    let openEvent: (UUID) -> Void

    var body: some View {
        Section {
            if summary.colors.isEmpty, summary.observations.isEmpty {
                totals
            } else {
                DisclosureGroup {
                    if !summary.colors.isEmpty {
                        Text("Указанные цвета")
                            .font(AppDesign.Typography.itemTitle)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(summary.colors) { item in
                        HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.group) {
                            StoolSwatch(color: item.color)
                                .frame(width: 14, height: 14)
                                .accessibilityHidden(true)
                            Text("\(item.color.label): \(item.count)")
                        }
                    }
                    ForEach(summary.observations) { observation in
                        Button {
                            openEvent(observation.id)
                        } label: {
                            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                                Text(observation.time, style: .time)
                                    .monospacedDigit()
                                Text(observation.facts.joined(separator: " · "))
                                    .foregroundStyle(.secondary)
                            }
                            .font(AppDesign.Typography.detail)
                            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("Открывает запись дневника")
                        .accessibilityIdentifier("statistics.stool.event.\(observation.id.uuidString)")
                    }
                } label: {
                    totals
                }
            }
        } header: {
            Text("Стул")
                .accessibilityIdentifier("statistics.stool")
        }
    }

    private var totals: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text("С характеристиками: \(summary.characterized) из \(summary.total)")
            Text("С указанной консистенцией: \(summary.withConsistency)")
            if !summary.observations.isEmpty {
                Text("Необычные наблюдения: \(summary.observations.count)")
            }
        }
        .font(AppDesign.Typography.detail)
        .frame(minHeight: AppDesign.Metrics.minimumTouch)
        .accessibilityElement(children: .combine)
    }
}

private struct StatisticsRhythm: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var chartHeight = 200
    let events: [RhythmEvent]
    let day: DateInterval
    let currentTime: Date?
    @Binding var selectedID: UUID?
    let openEvent: (CareEvent) -> Void
    let onChartSelect: (UUID) -> Void
    private let lanes = Array(EventKind.allCases.reversed())

    private var axisTimes: [Date] {
        let hours = dynamicTypeSize.isAccessibilitySize ? [12] : [6, 12, 18]
        let ticks = hours.compactMap { Calendar.autoupdatingCurrent.date(
            bySettingHour: $0,
            minute: 0,
            second: 0,
            of: day.start
        ) }
        return [day.start] + ticks + [day.end]
    }

    var body: some View {
        Section("Ритм дня") {
            if day.duration > 0, !events.isEmpty || currentTime != nil {
                chart
            }
            if events.isEmpty {
                Text("Запишите первое событие, чтобы увидеть ритм дня.").foregroundStyle(.secondary)
            } else {
                ForEach(events) { item in
                    Button {
                        selectedID = item.id
                        openEvent(item.event)
                    } label: {
                        eventRow(item)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(
                        ZStack {
                            Color(uiColor: .secondarySystemGroupedBackground)
                            if item.id == selectedID {
                                Color(uiColor: .tertiarySystemFill)
                            }
                        }
                    )
                    .accessibilityValue(accessibilityDetail(item))
                    .accessibilityAddTraits(item.id == selectedID ? [.isSelected] : [])
                    .accessibilityIdentifier("statistics.event.\(item.id.uuidString)")
                    .id("statistics.event.\(item.id.uuidString)")
                }
            }
        }
    }

    private var chart: some View {
        let hasSelectedSleep = events.contains { $0.id == selectedID && $0.event.kind == .sleep }
        return Chart {
            if let currentTime {
                RectangleMark(xStart: .value("Сейчас", currentTime), xEnd: .value("Конец дня", day.end))
                    .foregroundStyle(AppDesign.Palette.secondaryText.opacity(0.12))
            }
            ForEach(events) { item in
                let kind = item.event.kind
                let lane = lane(for: kind)
                if kind == .sleep {
                    ForEach(item.sleepSpans, id: \.lowerBound) { span in
                        RuleMark(
                            xStart: .value("Начало", span.lowerBound),
                            xEnd: .value("Конец", span.upperBound),
                            y: .value("Событие", lane)
                        )
                        .lineStyle(StrokeStyle(lineWidth: 8, lineCap: .butt))
                        .foregroundStyle(item.chartColor.opacity(hasSelectedSleep && item.id != selectedID ? 0.6 : 1))
                    }
                } else {
                    PointMark(x: .value("Время", item.start), y: .value("Событие", lane))
                        .foregroundStyle(item.chartColor)
                        .symbolSize(item.id == selectedID ? 150 : 90)
                }
            }
            if let currentTime {
                RuleMark(x: .value("Сейчас", currentTime))
                    .foregroundStyle(AppDesign.Palette.secondaryText)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Text("Сейчас").font(AppDesign.Typography.note)
                    }
            }
        }
        .chartXScale(domain: day.start ... day.end)
        .chartYScale(domain: -0.5 ... (Double(lanes.count) - 0.5))
        .chartXAxis {
            AxisMarks(preset: .aligned, values: axisTimes) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(date == day.end ? "24" : date.formatted(.dateTime.hour()))
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(preset: .aligned, position: .leading, values: lanes.map { lane(for: $0) }) { value in
                if let lane = value.as(Double.self), lanes.indices.contains(Int(lane)) {
                    AxisValueLabel(lanes[Int(lane)].label)
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        guard let frame = proxy.plotFrame.map({ geometry[$0] }),
                              frame.contains(location) else { return }
                        let plotPoint = CGPoint(x: location.x - frame.minX, y: location.y - frame.minY)
                        if let eventID = event(at: plotPoint, in: proxy) {
                            selectedID = eventID
                            onChartSelect(eventID)
                        }
                    }
                    .accessibilityHidden(true)
            }
        }
        .frame(height: chartHeight)
        .padding(.top, currentTime != nil ? AppDesign.Spacing.contentInset : AppDesign.Spacing.row)
        .padding(.bottom, AppDesign.Spacing.row)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Временная шкала событий за день")
        .accessibilityValue(currentTime.map { "Сейчас \($0.formatted(date: .omitted, time: .shortened))" } ?? "")
    }

    private func eventRow(_ item: RhythmEvent) -> some View {
        let event = item.event
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.related))
            : AnyLayout(HStackLayout(spacing: AppDesign.Spacing.group))

        return layout {
            Text(item.start, style: .time).monospacedDigit()
            Text(event.kind.label).frame(maxWidth: .infinity, alignment: .leading)
            Text(displayedDetail(item)).foregroundStyle(.secondary)
        }
        .font(AppDesign.Typography.detail)
        .frame(minHeight: AppDesign.Metrics.minimumTouch)
        .contentShape(Rectangle())
    }

    private func accessibilityDetail(_ item: RhythmEvent) -> String {
        let end = item.event.kind == .sleep
            ? "До \(item.end.formatted(date: .omitted, time: .shortened))"
            : nil
        let note = item.event.note.isEmpty ? nil : item.event.note
        return [end, note].compactMap(\.self).joined(separator: ". ")
    }

    private func displayedDetail(_ item: RhythmEvent) -> String {
        guard item.event.kind == .sleep, !item.event.isActive || currentTime == nil else { return item.event.detail }
        return durationText(item.sleepSpans.reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) })
    }

    private func lane(for kind: EventKind) -> Double {
        Double(lanes.firstIndex(of: kind) ?? 0)
    }

    private func event(at point: CGPoint, in chart: ChartProxy) -> UUID? {
        let hitRadius = AppDesign.Metrics.minimumTouch / 2
        var best: (event: UUID, distance: CGFloat)?
        for item in events {
            guard let row = chart.position(forY: lane(for: item.event.kind)) else { continue }
            let spans = item.sleepSpans.isEmpty ? [item.start ..< item.end] : item.sleepSpans
            for span in spans {
                guard let start = chart.position(forX: span.lowerBound),
                      let end = chart.position(forX: span.upperBound)
                else { continue }
                let dx = max(min(start, end) - point.x, point.x - max(start, end), 0)
                let dy = point.y - row
                let distance = dx * dx + dy * dy
                if distance <= hitRadius * hitRadius, distance < (best?.distance ?? .infinity) {
                    best = (item.id, distance)
                }
            }
        }
        return best?.event
    }
}
