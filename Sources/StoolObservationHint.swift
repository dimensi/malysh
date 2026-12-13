import SwiftUI

struct StoolObservationHint: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.scenePhase) private var scenePhase
    @State private var now = Date()
    @State private var showsSources = false

    let event: CareEvent
    let store: AppStore
    @Binding var historyResult: HistoryResult?

    var body: some View {
        let key = HistoryKey(event: event, store: store, calendar: calendar)
        let observation = observation(for: key)

        if let observation {
            VStack(alignment: .leading, spacing: 0) {
                hint(observation)
                    .id("stool.hint")
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                now = Date()
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    now = Date()
                }
            }
        }
    }

    private func observation(for key: HistoryKey?) -> StoolObservation? {
        let baby = store.baby
        guard let key else {
            return StoolObservationEngine.evaluate(event: event, baby: baby, now: now, calendar: calendar)
        }
        if let historyResult, historyResult.key == key {
            return StoolObservationEngine.evaluate(
                event: event,
                baby: baby,
                history: historyResult.history,
                now: now,
                calendar: calendar
            )
        }

        var provisionalEvent = event
        if StoolObservationEngine.needsColorHistory(for: event, baby: baby, calendar: calendar),
           var details = event.stoolDetails
        {
            details.color = nil
            if details.consistency == .loose, details.containsMucus != true, details.containsBlood != true {
                details.consistency = nil
            }
            provisionalEvent.stoolDetails = details
        }

        return StoolObservationEngine.evaluate(event: provisionalEvent, baby: baby, now: now, calendar: calendar)
    }

    private func hint(_ observation: StoolObservation) -> some View {
        let (title, symbol) = presentation(for: observation)
        let showsSafety = observation.level != .information || event.stoolDetails?.consistency == .watery

        return VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Label {
                    Text(title)
                        .fontWeight(.semibold)
                } icon: {
                    Image(systemName: symbol)
                        .accessibilityHidden(true)
                }
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("stool.hint")

                Text(observation.message)
            }
            .font(AppDesign.Typography.detail)

            if showsSafety {
                Text(StoolObservationEngine.safetyMessage)
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(AppDesign.Palette.primaryText)
            }

            Button {
                showsSources.toggle()
            } label: {
                HStack(spacing: AppDesign.Spacing.group) {
                    Text("Об источниках")
                    Spacer(minLength: 0)
                    Image(systemName: showsSources ? "chevron.down" : "chevron.right")
                        .accessibilityHidden(true)
                }
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                .contentShape(Rectangle())
                .foregroundStyle(AppDesign.Palette.primaryText)
            }
            .buttonStyle(.borderless)
            .font(AppDesign.Typography.note)
            .accessibilityValue(showsSources ? "Развёрнуто" : "Свёрнуто")
            .accessibilityIdentifier("stool.sources")

            if showsSources {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(
                        "Подсказки основаны на общедоступных педиатрических рекомендациях. "
                            + "Они помогают ориентироваться в наблюдениях, но не заменяют медицинский осмотр"
                    )
                    .foregroundStyle(AppDesign.Palette.primaryText)

                    ForEach(sources(for: observation), id: \.self) { source in
                        Link(destination: source.url) {
                            HStack(spacing: AppDesign.Spacing.group) {
                                Text(source.title)
                                    .underline()
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.right")
                                    .accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                            .contentShape(Rectangle())
                            .foregroundStyle(AppDesign.Palette.primaryText)
                        }
                    }
                }
                .font(AppDesign.Typography.note)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func presentation(for observation: StoolObservation) -> (title: String, symbol: String) {
        if observation.isHistorical {
            return ("Подсказка к прошлой записи", "clock")
        }

        switch observation.level {
        case .information: return ("Подсказка", "info.circle")
        case .contact: return ("Свяжитесь с педиатром", "exclamationmark.circle")
        case .urgent: return ("Нужна срочная помощь", "exclamationmark.triangle")
        }
    }

    private func sources(for observation: StoolObservation) -> [StoolSource] {
        let sources = observation.sources + StoolObservationEngine.safetySources
        var seen: Set<StoolSource> = []

        return sources.filter { seen.insert($0).inserted }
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

    struct HistoryResult {
        fileprivate let key: HistoryKey
        fileprivate let history: StoolHistory
    }
}

struct StoolHistoryLoader: ViewModifier {
    @Environment(\.calendar) private var calendar

    let event: CareEvent?
    let store: AppStore
    @Binding var result: StoolObservationHint.HistoryResult?

    func body(content: Content) -> some View {
        let key = event.flatMap { StoolObservationHint.HistoryKey(event: $0, store: store, calendar: calendar) }

        return content.task(id: key) {
            guard let event, let key, !Task.isCancelled, result?.key != key else { return }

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

            result = .init(key: key, history: history)
        }
    }
}
