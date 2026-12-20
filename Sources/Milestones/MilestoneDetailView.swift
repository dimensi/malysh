import SwiftUI

@MainActor struct MilestoneDetailView: View {
    let store: AppStore
    let id: MilestoneID

    var body: some View {
        Group {
            if store.baby?.id == id.babyID, let snapshot = store.milestoneSnapshot(for: id) {
                MilestoneDetailContent(store: store, snapshot: snapshot)
                    .task(id: id) {
                        guard !Task.isCancelled else { return }
                        store.markMilestoneViewed(id)
                    }
            } else if store.baby?.id == id.babyID, store.canOpenMilestones(for: id.babyID), !store.milestonesLoaded {
                ProgressView("Загружаем итоги")
            } else {
                ContentUnavailableView("Достижение недоступно", systemImage: "calendar")
            }
        }
        .navigationTitle(id.kind.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MilestoneDetailContent: View {
    private enum Presentation: Identifiable {
        case celebration(MilestonePayload), postcard(MilestonePayload)

        var id: String {
            switch self {
            case .celebration: "celebration"
            case .postcard: "postcard"
            }
        }
    }

    let store: AppStore
    let snapshot: MilestoneSnapshot
    @State private var presentation: Presentation?
    @State private var pendingPostcard: MilestonePayload?
    @State private var replay = 0
    @State private var refreshRequested = false
    @State private var refreshError: String?

    private var payload: MilestonePayload {
        snapshot.payload
    }

    var body: some View {
        DiaryRootScroll {
            header
            actions
            coverage
            metricsSection(payload.totals, title: payload.id.kind == .month12 ? "Итоги 12-го месяца" : "Итоги периода")
            if let yearlyStatistics = payload.yearlyStatistics {
                metricsSection(yearlyStatistics, title: "Итоги первого года")
                ForEach(payload.months, id: \.ageMonth) { month in
                    DisclosureGroup("Месяц \(month.ageMonth)") {
                        MilestoneDetailMetrics(metrics: month.metrics, window: payload.window)
                    }
                    .diaryCard(color: AppDesign.Palette.cardBackground)
                }
            }
        }
        .fullScreenCover(item: $presentation, onDismiss: openPendingPostcard) { item in
            switch item {
            case let .celebration(payload):
                MilestoneCelebrationView(
                    payload: payload,
                    onClose: { presentation = nil },
                    onCreatePostcard: {
                        pendingPostcard = payload
                        presentation = nil
                    },
                    onReplay: { replay += 1 }
                )
                .id(replay)
            case let .postcard(payload):
                MilestonePostcardView(payload: payload, viewer: store.milestoneViewer)
            }
        }
        .task(id: refreshRequested) {
            guard refreshRequested else { return }
            defer { refreshRequested = false }
            do {
                try await store.refreshMilestone(snapshot.id)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled {
                    refreshError = error.localizedDescription
                }
            }
        }
        .alert("Не удалось обновить итоги", isPresented: Binding(
            get: { refreshError != nil },
            set: {
                if !$0 {
                    refreshError = nil
                }
            }
        )) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(refreshError ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            MilestoneArtView(kind: payload.id.kind, role: .thumbnail)
                .frame(width: 144, height: 144)
                .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
                .frame(maxWidth: .infinity)
            Text(payload.babyName)
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Text(payload.window.displayDate(payload.window.period.endExclusive))
            Text("Дней с рождения: \(payload.livedDays)")
            if payload.status == .preliminary {
                Text("Предварительные итоги")
                    .foregroundStyle(.secondary)
            }
        }
        .diaryCard(color: payload.id.kind == .month12 ? AppDesign.Palette.feeding : AppDesign.Palette.cardBackground)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Button {
                presentation = .celebration(payload)
            } label: {
                Label("Повторить поздравление", systemImage: "sparkles")
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
            }
            .accessibilityIdentifier("milestone.detail.replay")
            Button {
                presentation = .postcard(payload)
            } label: {
                Label("Создать открытку", systemImage: "photo")
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
            }
            .accessibilityIdentifier("milestone.detail.postcard")
            Button {
                refreshRequested = true
            } label: {
                Label("Обновить итоги", systemImage: "arrow.clockwise")
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
            }
            .disabled(refreshRequested)
            .accessibilityIdentifier("milestone.detail.refresh")
            if refreshRequested {
                ProgressView("Обновляем итоги")
            }
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    private var coverage: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text("Записи за период").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Дней с данными: \(payload.coverage.daysWithAnyData) из \(payload.totalDays)")
            Text("Дней с событиями: \(payload.coverage.daysWithEvents)")
            Text("Дней с измерениями: \(payload.coverage.daysWithMeasurements)")
            Text("Событий: \(payload.coverage.eventCount)")
            Text("Измерений: \(payload.coverage.measurementCount)")
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    private func metricsSection(_ metrics: MilestoneMetrics, title: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            MilestoneDetailMetrics(metrics: metrics, window: payload.window)
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    private func openPendingPostcard() {
        guard let payload = pendingPostcard else { return }
        pendingPostcard = nil
        guard store.baby?.id == snapshot.id.babyID, store.milestoneSnapshot(for: snapshot.id) != nil else { return }
        presentation = .postcard(payload)
    }
}
