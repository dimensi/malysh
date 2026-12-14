import SwiftUI
import UIKit

struct HealthTodayContextCard: View {
    let attention: HealthProjection.Attention
    let openVisit: (UUID) -> Void
    let openEditor: (HealthTodayEditor) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Label("Здоровье", systemImage: "heart.text.square")
                .font(AppDesign.Typography.itemTitle)

            switch attention {
            case let .postVisit(record):
                if case let .visit(visit) = record.body {
                    Text("Сходили на визит?")
                        .font(AppDesign.Typography.itemTitle)
                    visitSummary(visit)
                    actionButton("Перенести") { openEditor(.reschedule(record)) }
                    actionButton("Да, сходили") { openEditor(.outcome(record, visit)) }
                }
            case let .imminent(record), let .upcoming(record):
                upcomingVisit(record)
            case let .booking(item):
                Text("Нужно договориться о записи")
                    .font(AppDesign.Typography.itemTitle)
                Text(item.title)
                    .font(AppDesign.Typography.detail)
                Text(item.healthIsManualPlan
                    ? "Ручное назначение. Сохраните дату и время после записи в клинике."
                    : "Рекомендация по возрасту. Сохраните дату и время после записи в клинике.")
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(.secondary)
                actionButton("Запланировать визит") { openEditor(.book(item)) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    @ViewBuilder
    private func upcomingVisit(_ record: HealthRecord) -> some View {
        if case let .visit(visit) = record.body {
            Text("Запись на приём").font(AppDesign.Typography.itemTitle)
            visitSummary(visit)

            if let facility = visit.facility?.facility {
                HealthFacilityRouteButton(facility: facility)
            }

            actionButton("Открыть визит") { openVisit(record.id) }
        }
    }

    @ViewBuilder
    private func visitSummary(_ visit: MedicalVisit) -> some View {
        Text(visit.title).font(AppDesign.Typography.detail)

        let zone = TimeZone(identifier: visit.timeZoneID) ?? .current
        Text(visit.start.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone)
                .timeZone(.specificName(.short))
        ))
        .font(AppDesign.Typography.note)
        .foregroundStyle(.secondary)

        if let facility = visit.facility?.facility {
            Text(facility.name)
                .font(AppDesign.Typography.detail)
        }
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
        }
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
