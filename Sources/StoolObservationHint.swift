import SwiftUI

struct StoolObservationHint: View {
    let observation: StoolObservation

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Label(observation.hintTitle, systemImage: symbol)
                .font(AppDesign.Typography.itemTitle)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(observation.hintTitle)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("stool.hint.\(observation.field.rawValue)")

            if observation.isHistorical {
                Text("К прошлой записи")
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(AppDesign.Palette.secondaryText)
            }

            Text(observation.message)
                .font(AppDesign.Typography.detail)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, AppDesign.Spacing.related)

        NavigationLink {
            StoolObservationDetails(observation: observation)
        } label: {
            Text("Подробнее и источники")
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityLabel("Подробнее и источники: \(observation.hintTitle)")
        .accessibilityIdentifier("stool.sources.\(observation.field.rawValue)")
    }

    private var symbol: String {
        if observation.rule == .black {
            return "exclamationmark.circle"
        }

        switch observation.level {
        case .information: return "info.circle"
        case .contact: return "exclamationmark.circle"
        case .urgent: return "exclamationmark.triangle"
        }
    }
}

private struct StoolObservationDetails: View {
    let observation: StoolObservation

    var body: some View {
        List {
            Section("Рекомендация") {
                if observation.isHistorical {
                    Text("К прошлой записи")
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                }
                Text(observation.message)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Пояснение") {
                Text(observation.explanation)
                    .fixedSize(horizontal: false, vertical: true)
                if observation.field == .color {
                    Text("Цвет зависит от освещения и экрана; образцы не калиброваны.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if showsSafety {
                Section("Когда нужна помощь") {
                    ForEach(StoolObservationEngine.safetyMessage.components(separatedBy: "\n\n"),
                            id: \.self)
                    { paragraph in
                        Text(paragraph)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Section {
                ForEach(sources, id: \.url) { source in
                    Link(destination: source.url) {
                        Text(source.title)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("stool.source.\(source.url.absoluteString)")
                }
            } header: {
                Text("Источники")
            } footer: {
                Text("Подсказки не заменяют консультацию врача.")
            }
        }
        .navigationTitle(observation.hintTitle)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var showsSafety: Bool {
        observation.level != .information || observation.rule == .wateryStool
    }

    private var sources: [StoolSource] {
        let sources = observation.sources + (showsSafety ? StoolObservationEngine.safetySources : [])
        var seen: Set<URL> = []

        return sources.filter { seen.insert($0.url).inserted }
    }
}

private extension StoolObservation {
    var hintTitle: String {
        switch rule {
        case .blood:
            if field == .color {
                String(localized: "Красный стул")
            } else {
                String(localized: "Кровь в стуле")
            }
        case .pale: String(localized: "Белёсый или серый стул")
        case .black: String(localized: "Чёрный стул")
        case .possibleMeconium: String(localized: "Меконий")
        case .recurrentMucus: String(localized: "Слизь появилась снова")
        case .mucusWithLooseStool, .mucus: String(localized: "Слизь в стуле")
        case .looseStool: String(localized: "Жидкий стул")
        case .firmStool: String(localized: "Плотный стул")
        case .wateryStool, .repeatedWateryStoolUnderOneMonth: String(localized: "Водянистый стул")
        }
    }
}

struct StoolObservationContext {
    fileprivate var now = Date()
    fileprivate var historyResult: HistoryResult?

    @MainActor
    func observations(for event: CareEvent, store: AppStore, calendar: Calendar) -> [StoolObservation] {
        let baby = store.baby
        let key = HistoryKey(event: event, store: store, calendar: calendar)
        let history = historyResult.flatMap { $0.key == key ? $0.history : nil }
        let observations = StoolObservationEngine.evaluate(
            event: event,
            baby: baby,
            history: history ?? .init(),
            now: now,
            calendar: calendar
        )
        if key != nil, history == nil, StoolObservationEngine.needsColorHistory(
            for: event,
            baby: baby,
            calendar: calendar
        ) {
            return observations.filter { $0.field != .color }
        }

        return observations
    }

    fileprivate struct HistoryKey: Equatable {
        let eventID: UUID
        let eventBabyID: UUID
        let babyID: UUID?
        let start: Date
        let revision: Int

        @MainActor init?(event: CareEvent, store: AppStore, calendar: Calendar) {
            guard event.kind == .diaper,
                  StoolObservationEngine.needsHistory(for: event, baby: store.baby, calendar: calendar),
                  !store.events.isEmpty else { return nil }

            eventID = event.id
            eventBabyID = event.babyID
            babyID = store.selectedID
            start = event.start
            revision = store.eventsRevision
        }
    }

    fileprivate struct HistoryResult {
        let key: HistoryKey
        let history: StoolHistory
    }
}

struct StoolHistoryLoader: ViewModifier {
    @Environment(\.calendar) private var calendar
    @Environment(\.scenePhase) private var scenePhase

    let event: CareEvent?
    let store: AppStore
    @Binding var context: StoolObservationContext

    func body(content: Content) -> some View {
        let key = event.flatMap { StoolObservationContext.HistoryKey(event: $0, store: store, calendar: calendar) }

        return content
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                context.now = Date()
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    context.now = Date()
                }
            }
            .task(id: key) {
                guard let event, let key, !Task.isCancelled, context.historyResult?.key != key else { return }

                let snapshot = store.events
                let worker = Task.detached(priority: .userInitiated) {
                    StoolObservationEngine.history(for: event, events: snapshot)
                }
                let history = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled else { return }

                context.historyResult = .init(key: key, history: history)
            }
    }
}
