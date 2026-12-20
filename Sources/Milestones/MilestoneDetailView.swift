import SwiftUI

@MainActor struct MilestoneDetailView: View {
    let store: AppStore
    let id: MilestoneID

    var body: some View {
        Group {
            if store.baby?.id == id.babyID, store.canOpenMilestones(for: id.babyID), !store.milestonesLoaded {
                ProgressView("Загружаем итоги")
            } else if let snapshot = store.milestoneSnapshot(for: id) {
                MilestoneDetailContent(store: store, snapshot: snapshot)
                    .task(id: id) {
                        guard !Task.isCancelled else { return }
                        store.markMilestoneViewed(id)
                    }
            } else {
                ContentUnavailableView("Достижение недоступно", systemImage: "calendar")
            }
        }
        .navigationTitle(id.kind.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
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
    @State private var keepsake: Keepsake?

    private struct PhotoScope: Equatable {
        let diary: MilestoneLifecycle.Scope?
        let window: MilestoneWindow
        let revision: Int
    }

    private struct Keepsake {
        let scope: PhotoScope
        let image: CGImage
        let date: Date
    }

    private var payload: MilestonePayload {
        snapshot.payload
    }

    private var photoScope: PhotoScope {
        PhotoScope(diary: store.milestoneScope, window: payload.window, revision: store.photoGallery.revision)
    }

    private var postcardSettingsKey: String? {
        guard let viewer = store.milestoneViewer else { return nil }
        let id = payload.id
        // Match the editor's per-child, per-milestone, per-viewer settings key.
        return "milestone.postcard.viewer.\(id.babyID.uuidString).\(id.kind.rawValue).\(viewer.rawValue)"
    }

    var body: some View {
        DiaryAdaptiveLayout(paneInset: AppDesign.Spacing.contentInset) { expanded in
            DiaryRootScroll {
                let layout = expanded
                    ? AnyLayout(HStackLayout(alignment: .top, spacing: AppDesign.Spacing.section))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.section))
                layout {
                    VStack(spacing: AppDesign.Spacing.section) {
                        header
                        actions
                        if let keepsake, keepsake.scope == photoScope {
                            personalPhoto(keepsake)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    summary
                }
                .frame(maxWidth: 980)
                .frame(maxWidth: .infinity)
            }
        }
        .task(id: photoScope) { [request = photoScope] in
            guard !Task.isCancelled, request.diary != nil, request == photoScope else { return }
            keepsake = nil
            let provider = MilestonePhotoProvider(store: store, payload: payload)
            guard let photo = try? await provider.personalPhoto(for: payload.id.kind),
                  let image = try? await provider.image(for: photo, maxPixelSize: 1000),
                  !Task.isCancelled, request == photoScope
            else { return }
            keepsake = Keepsake(scope: request, image: image, date: photo.capturedAt)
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
                MilestonePostcardView(payload: payload, viewer: store.milestoneViewer, store: store)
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
        let kind = payload.id.kind
        return VStack(spacing: AppDesign.Spacing.group) {
            VStack(spacing: AppDesign.Spacing.related) {
                Text(kind.ageTitle)
                    .font(.system(.largeTitle, design: .rounded, weight: .heavy))
                    .accessibilityAddTraits(.isHeader)
                Text(payload.babyName)
                    .font(.headline)
                Text(payload.window.displayDate(payload.window.period.endExclusive))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if payload.status == .preliminary {
                    Text("Предварительные итоги")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            MilestoneBear(kind: kind)
                .frame(height: kind == .month12 ? 248 : 216)
                .frame(maxWidth: .infinity)
        }
        .padding(AppDesign.Spacing.contentInset)
        .background { MilestoneSurface(kind: kind) }
        .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
    }

    private func personalPhoto(_ keepsake: Keepsake) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Text("На память")
                .font(.title3.bold())
                .accessibilityAddTraits(.isHeader)
            Image(keepsake.image, scale: 1, label: Text("Фотография ребёнка"))
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 300)
                .frame(maxWidth: .infinity)
                .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
            Text(payload.window.displayDate(keepsake.date))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Button {
                presentation = .postcard(payload)
            } label: {
                Group {
                    if let key = postcardSettingsKey {
                        PostcardActionLabel(settingsKey: key)
                            .id(key)
                    } else {
                        Label("Создать открытку", systemImage: "photo.badge.plus")
                    }
                }
                .font(.headline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
            }
            .buttonStyle(.borderedProminent)
            .tint(AppDesign.Palette.accent)
            .foregroundStyle(AppDesign.Palette.onAccent)
            .accessibilityHint("Открыть редактор, сохранить или поделиться открыткой")
            .accessibilityIdentifier("milestone.detail.postcard")
            Button {
                presentation = .celebration(payload)
            } label: {
                Label("Повторить поздравление", systemImage: "sparkles")
                    .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("milestone.detail.replay")
            if refreshRequested {
                ProgressView("Обновляем итоги")
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Обновить итоги", systemImage: "arrow.clockwise") {
                        refreshRequested = true
                    }
                    .disabled(refreshRequested)
                    .accessibilityIdentifier("milestone.detail.refresh")
                } label: {
                    Label("Ещё", systemImage: "ellipsis")
                }
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if let yearlyStatistics = payload.yearlyStatistics {
            let months = payload.months.filter(\.metrics.hasDetailMetrics)
            if yearlyStatistics.hasDetailMetrics || !months.isEmpty {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                    if yearlyStatistics.hasDetailMetrics {
                        metricsSection(yearlyStatistics, title: "Итоги первого года")
                    }
                    if !months.isEmpty {
                        DisclosureGroup("По месяцам") {
                            VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                                ForEach(months, id: \.ageMonth) { month in
                                    DisclosureGroup("Месяц \(month.ageMonth)") {
                                        MilestoneDetailMetrics(metrics: month.metrics, window: payload.window)
                                            .padding(.top, AppDesign.Spacing.group)
                                    }
                                }
                            }
                            .padding(.top, AppDesign.Spacing.row)
                        }
                        .diaryCard(color: AppDesign.Palette.cardBackground)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if payload.totals.hasDetailMetrics {
            metricsSection(payload.totals, title: "Итоги периода")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func metricsSection(_ metrics: MilestoneMetrics, title: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            MilestoneDetailMetrics(metrics: metrics, window: payload.window)
        }
    }

    private func openPendingPostcard() {
        guard let payload = pendingPostcard else { return }
        pendingPostcard = nil
        guard store.baby?.id == snapshot.id.babyID, store.milestoneSnapshot(for: snapshot.id) != nil else { return }
        presentation = .postcard(payload)
    }

    private struct PostcardActionLabel: View {
        @AppStorage private var savedOptions: Data?

        init(settingsKey: String) {
            _savedOptions = AppStorage(settingsKey, store: .standard)
        }

        var body: some View {
            if let savedOptions, (try? JSONDecoder().decode(MilestonePostcardOptions.self, from: savedOptions)) != nil {
                Label("Продолжить оформление", systemImage: "photo")
            } else {
                Label("Создать открытку", systemImage: "photo.badge.plus")
            }
        }
    }
}
