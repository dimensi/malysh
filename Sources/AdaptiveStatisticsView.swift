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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    let store: AppStore
    let edit: (CareEvent) -> Void
    @State private var selectedDay = StatisticsDaySelection.today
    @State private var selectedEventID: UUID?
    @State private var clockAnchor = Date()

    var body: some View {
        TimelineView(.periodic(from: clockAnchor, by: 60)) { _ in
            statistics(now: Date(), calendar: .autoupdatingCurrent)
        }
        .navigationTitle("Статистика")
        .navigationDestination(for: CareObservationRoute.self) { route in
            CareObservationDestination(store: store, route: route, edit: edit)
        }
        .onChange(of: store.selectedID) { selectedEventID = nil }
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
        let selection = Binding(get: { day }, set: { date in
            guard !calendar.isDate(date, inSameDayAs: day) else { return }
            selectedDay = StatisticsDaySelection(day: date, now: Date(), calendar: calendar)
            selectedEventID = nil
        })
        let rhythm = StatisticsRhythm(
            events: dayEvents,
            day: dayInterval,
            currentTime: isToday ? now : nil,
            selectedID: $selectedEventID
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
                    if !isExpanded {
                        rhythm
                    }
                }
                .padding(.trailing, isExpanded ? AppDesign.Spacing.contentInset : 0)
            } detail: {
                List { rhythm }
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

private struct RhythmEvent: Identifiable {
    let event: CareEvent
    let start: Date
    let end: Date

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
            start = max(event.start, day.start)
            end = min(event.end ?? now, now, day.end)
            guard start < end else { return nil }
        } else {
            guard event.start >= day.start, event.start < day.end else { return nil }
            start = event.start
            end = event.start
        }
        self.event = event
    }
}

private struct StatisticsRhythm: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var chartHeight = 200
    let events: [RhythmEvent]
    let day: DateInterval
    let currentTime: Date?
    @Binding var selectedID: UUID?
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
            if let selected = events.first(where: { $0.id == selectedID }) {
                selectedDetail(selected)
                    .diaryCard(color: AppDesign.Palette.cardBackground)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            if events.isEmpty {
                Text("Запишите первое событие, чтобы увидеть ритм дня.").foregroundStyle(.secondary)
            } else {
                ForEach(events.filter { $0.id != selectedID }) { item in
                    Button {
                        selectedID = item.id
                    } label: {
                        eventRow(item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(accessibilityDetail(item))
                    .accessibilityAddTraits(item.id == selectedID ? [.isSelected] : [])
                    .accessibilityIdentifier("statistics.event.\(item.id.uuidString)")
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
                    RuleMark(
                        xStart: .value("Начало", item.start),
                        xEnd: .value("Конец", item.end),
                        y: .value("Событие", lane)
                    )
                    .lineStyle(StrokeStyle(lineWidth: 8, lineCap: .butt))
                    .foregroundStyle(item.chartColor.opacity(hasSelectedSleep && item.id != selectedID ? 0.6 : 1))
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

    private func selectedDetail(_ item: RhythmEvent) -> some View {
        let event = item.event
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    detailTitle(event)
                    detailValues(item)
                }
            } else {
                HStack(alignment: .center, spacing: AppDesign.Spacing.row) {
                    detailTitle(event)
                    Spacer(minLength: AppDesign.Spacing.row)
                    detailValues(item)
                }
            }
            if !event.note.isEmpty {
                Text(event.note)
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("statistics.event.detail")
    }

    private func detailTitle(_ event: CareEvent) -> some View {
        Label(event.kind.label, systemImage: event.kind.symbol)
            .font(AppDesign.Typography.itemTitle)
    }

    @ViewBuilder
    private func detailValues(_ item: RhythmEvent) -> some View {
        let event = item.event
        Group {
            if event.kind == .sleep {
                if event.isActive {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Спит сейчас")
                        Text("с \(item.start.formatted(date: .omitted, time: .shortened))")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(alignment: .trailing, spacing: 2) {
                        let range = [
                            item.start.formatted(date: .omitted, time: .shortened),
                            item.end.formatted(date: .omitted, time: .shortened),
                        ].joined(separator: " – ")
                        Text(range)
                        Text(sleepDurationText(from: item.start, to: item.end))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(item.start, style: .time)
                    Text(displayedDetail(item)).foregroundStyle(.secondary)
                }
            }
        }
        .font(AppDesign.Typography.detail)
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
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
        return sleepDurationText(from: item.start, to: item.end)
    }

    private func lane(for kind: EventKind) -> Double {
        Double(lanes.firstIndex(of: kind) ?? 0)
    }

    private func event(at point: CGPoint, in chart: ChartProxy) -> UUID? {
        let hitRadius = AppDesign.Metrics.minimumTouch / 2
        var best: (event: UUID, distance: CGFloat)?
        for item in events {
            guard let start = chart.position(forX: item.start),
                  let end = chart.position(forX: item.end),
                  let row = chart.position(forY: lane(for: item.event.kind))
            else { continue }
            let dx = max(min(start, end) - point.x, point.x - max(start, end), 0)
            let dy = point.y - row
            let distance = dx * dx + dy * dy
            if distance <= hitRadius * hitRadius, distance < (best?.distance ?? .infinity) {
                best = (item.id, distance)
            }
        }
        return best?.event
    }
}
