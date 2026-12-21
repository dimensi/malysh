import PhotosUI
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
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
    }
}

@MainActor
private struct MilestoneDetailContent: View {
    private enum Presentation: Identifiable {
        case celebration(MilestonePayload, soundEnabled: Bool), postcard(MilestonePayload)

        var id: String {
            switch self {
            case .celebration: "celebration"
            case .postcard: "postcard"
            }
        }
    }

    let store: AppStore
    let snapshot: MilestoneSnapshot
    @State private var celebrationPromptScope: MilestoneLifecycle.Scope?
    @State private var presentation: Presentation?
    @State private var pendingPostcard: MilestonePayload?
    @State private var replay = 0
    @State private var refreshRequested = false
    @State private var refreshError: String?
    @State private var keepsake: Keepsake?
    @State private var keepsakeLoaded: PhotoScope?
    @State private var photoChoice = 0
    @State private var photoError: String?
    @State private var showsPhotoLibrary = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var photoImport: PhotoImportRequest?
    @State private var isImportingPhoto = false
    @State private var choosingDiaryPhoto = false
    @Environment(\.milestoneReplayHandoff) private var replayHandoff
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .headline) private var replayIconSize: CGFloat = 24

    private struct PhotoBaseScope: Equatable {
        let diary: MilestoneLifecycle.Scope?
        let window: MilestoneWindow
        let revision: Int
    }

    private struct PhotoScope: Equatable {
        let base: PhotoBaseScope
        let choice: Int
    }

    private struct Keepsake {
        let base: PhotoBaseScope
        let image: CGImage
        let date: Date?
        let source: MilestonePersonalPhotoSource

        var diaryID: UUID? {
            if case let .diary(id) = source {
                id
            } else {
                nil
            }
        }
    }

    private struct PhotoImportRequest: Equatable {
        let scope: MilestoneLifecycle.Scope?
        let window: MilestoneWindow

        @MainActor
        func isCurrent(store: AppStore, payload: MilestonePayload) -> Bool {
            scope == store.milestoneScope && window == payload.window
        }
    }

    private var payload: MilestonePayload {
        snapshot.payload
    }

    private var photoBaseScope: PhotoBaseScope {
        PhotoBaseScope(diary: store.milestoneScope, window: payload.window, revision: store.photoGallery.revision)
    }

    private var photoScope: PhotoScope {
        PhotoScope(base: photoBaseScope, choice: photoChoice)
    }

    private var visibleKeepsake: Keepsake? {
        guard let keepsake, keepsake.base == photoBaseScope else { return nil }
        return keepsake
    }

    private var hasSummary: Bool {
        if let yearlyStatistics = payload.yearlyStatistics {
            return yearlyStatistics.hasDetailMetrics || payload.months.contains { $0.metrics.hasDetailMetrics }
        }
        return payload.totals.hasDetailMetrics
    }

    private var postcardSettingsKey: String? {
        guard let viewer = store.milestoneViewer else { return nil }
        let id = payload.id
        // Match the editor's per-child, per-milestone, per-viewer settings key.
        return "milestone.postcard.viewer.\(id.babyID.uuidString).\(id.kind.rawValue).\(viewer.rawValue)"
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    hero(height: heroHeight(in: geometry))
                    VStack(spacing: AppDesign.Spacing.row) {
                        header
                        summary
                        if photoBaseScope.diary != nil {
                            personalPhotoSection
                        }
                    }
                    .padding(.horizontal, AppDesign.Spacing.contentInset)
                    .padding(.bottom, AppDesign.Spacing.section)
                    .frame(maxWidth: 600)
                    .frame(maxWidth: .infinity)
                }
            }
            .ignoresSafeArea(.container, edges: opaqueNavigationBar ? Edge.Set() : .top)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                postcardAction
                    .padding(.horizontal, AppDesign.Spacing.contentInset)
                    .padding(.vertical, AppDesign.Spacing.row)
                    .frame(maxWidth: 600)
                    .frame(maxWidth: .infinity)
                    .background(AppDesign.Palette.groupedBackground)
            }
        }
        .background(AppDesign.Palette.groupedBackground)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarRole(.editor)
        .tint(AppDesign.Palette.primaryText)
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
        .task(id: photoScope) { [request = photoScope] in
            guard !Task.isCancelled, request.base.diary != nil, request == photoScope else { return }
            let provider = MilestonePhotoProvider(store: store, payload: payload)
            do {
                let result = try await MilestoneAchievementPhotoLoader.personalPhoto(
                    provider: provider, payload: payload, viewer: request.base.diary?.viewer,
                    maxPixelSize: 1000
                )
                guard !Task.isCancelled, request == photoScope else { return }
                keepsake = result.map {
                    Keepsake(base: request.base, image: $0.image, date: $0.date, source: $0.source)
                }
                keepsakeLoaded = request
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, request == photoScope else { return }
                keepsake = nil
                keepsakeLoaded = request
            }
        }
        .task(id: pickerItem) {
            if let pickerItem {
                await importLibraryPhoto(pickerItem)
            }
        }
        .photosPicker(isPresented: $showsPhotoLibrary, selection: $pickerItem, matching: .images)
        .sheet(isPresented: $choosingDiaryPhoto) {
            if photoBaseScope.diary != nil {
                let selected = visibleKeepsake
                MilestoneDiaryPhotoPicker(
                    title: String(localized: "Фото достижения"),
                    period: payload.window.period,
                    provider: MilestonePhotoProvider(store: store, payload: payload),
                    selectedID: selected?.diaryID,
                    autoSelected: selected == nil || selected?.source == .automatic,
                    emptyMessage: String(localized: "В дневнике нет снимков за этот период."),
                    failureMessage: String(localized: "Не удалось загрузить снимки из дневника.")
                ) { photoID in
                    chooseDiaryPhoto(photoID)
                }
                .id(photoChoice)
            } else {
                ContentUnavailableView("Дневник недоступен", systemImage: "photo")
            }
        }
        .fullScreenCover(item: $presentation, onDismiss: openPendingPostcard) { item in
            switch item {
            case let .celebration(payload, soundEnabled):
                MilestoneCelebrationView(
                    payload: payload,
                    onClose: { presentation = nil },
                    onCreatePostcard: {
                        pendingPostcard = payload
                        presentation = nil
                    },
                    onReplay: { replay += 1 }
                )
                .environment(\.milestoneInitialSound, soundEnabled)
                .id(replay)
            case let .postcard(payload):
                MilestonePostcardView(payload: payload, viewer: store.milestoneViewer, store: store)
            }
        }
        .onChange(of: store.milestoneScope) {
            if celebrationPromptScope != store.milestoneScope {
                celebrationPromptScope = nil
            }
            showsPhotoLibrary = false
            pickerItem = nil
            photoImport = nil
            isImportingPhoto = false
            choosingDiaryPhoto = false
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

    /// Reduce Transparency and Increase Contrast disable Liquid Glass and make the navigation bar
    /// opaque, so content must start below it instead of drawing underneath and being clipped.
    private var opaqueNavigationBar: Bool {
        reduceTransparency || contrast == .increased
    }

    private func heroHeight(in geometry: GeometryProxy) -> CGFloat {
        // Measure the whole window before the postcard inset reduces the scroll viewport.
        let screenHeight = geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
        if hasSummary, geometry.size.width >= 652, geometry.size.width > screenHeight, screenHeight <= 700 {
            let fraction = dynamicTypeSize.isAccessibilitySize ? 0.29 : 0.315
            return max(screenHeight * fraction, geometry.safeAreaInsets.top + AppDesign.Spacing.row)
        }
        let tallerHero = !hasSummary && visibleKeepsake == nil
        let availableHeight = opaqueNavigationBar ? geometry.size.height : screenHeight
        return min(availableHeight * (tallerHero ? 0.48 : 0.42), tallerHero ? 410 : 370)
    }

    private func hero(height: CGFloat) -> some View {
        MilestonePosterArt(kind: payload.id.kind, locked: false, hero: true)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .clipped()
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, AppDesign.Palette.groupedBackground],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: min(height * 0.24, 72))
            }
            .accessibilityHidden(true)
    }

    private var header: some View {
        VStack(spacing: AppDesign.Spacing.related) {
            Text(detailTitle)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("milestone.detail.title")
            Text("\(payload.babyName) · \(milestoneDate)")
                .font(.body.weight(.medium))
                .foregroundStyle(CardAppearance.meta)
            if payload.status == .preliminary {
                Text("Предварительные итоги")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                celebrationPromptScope = store.milestoneScope
            } label: {
                Label {
                    Text("Повторить поздравление")
                        .font(.headline)
                } icon: {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: replayIconSize))
                }
                .foregroundStyle(AppDesign.Palette.accent)
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("milestone.detail.replay")
            .milestoneSoundAlert(isPresented: Binding(
                get: { celebrationPromptScope != nil },
                set: {
                    if !$0 {
                        celebrationPromptScope = nil
                    }
                }
            ), onChoose: openCelebration)
            if refreshRequested {
                ProgressView("Обновляем итоги")
            }
        }
        .multilineTextAlignment(.center)
    }

    private var detailTitle: LocalizedStringKey {
        switch payload.id.kind {
        case .week01: "Первая неделя"
        case .month01: "Первый месяц"
        case .month02: "Два месяца"
        case .month03: "Три месяца"
        case .month04: "Четыре месяца"
        case .month05: "Пять месяцев"
        case .month06: "Полгода"
        case .month07: "Семь месяцев"
        case .month08: "Восемь месяцев"
        case .month09: "Девять месяцев"
        case .month10: "Десять месяцев"
        case .month11: "Одиннадцать месяцев"
        case .month12: "Первый день рождения"
        }
    }

    private var milestoneDate: String {
        var format = Date.FormatStyle(date: .long, time: .omitted, locale: locale)
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = TimeZone(identifier: payload.window.timeZoneIdentifier) ?? .gmt
        let date = payload.window.period.endExclusive.formatted(format)
        guard locale.language.languageCode?.identifier == "ru", date.hasSuffix("г.") else { return date }
        return date.dropLast(2).trimmingCharacters(in: .whitespaces)
    }

    private var personalPhotoSection: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            HStack(alignment: .firstTextBaseline) {
                Text("На память")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: AppDesign.Spacing.related)
                if visibleKeepsake != nil {
                    photoActionsMenu(label: "Заменить", systemImage: "photo.on.rectangle.angled", prominent: false)
                }
            }
            if let keepsake = visibleKeepsake {
                Image(keepsake.image, scale: 1, label: Text("Фотография ребёнка"))
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 300)
                    .frame(maxWidth: .infinity)
                    .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
                    .accessibilityIdentifier("milestone.detail.photo.image")
                if let date = keepsake.date {
                    Text(payload.window.displayDate(date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if keepsake.source == .library {
                    Text("Выбрано из «Фото»")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if keepsakeLoaded == photoScope {
                VStack(spacing: AppDesign.Spacing.related) {
                    Image(systemName: "photo.badge.plus")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("В дневнике пока нет фото за этот период.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    photoActionsMenu(label: "Выбрать фото", systemImage: "photo.badge.plus", prominent: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, AppDesign.Spacing.group)
            } else {
                ProgressView("Подбираем фото…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, AppDesign.Spacing.group)
            }
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
        .alert("Не удалось выбрать фото", isPresented: Binding(
            get: { photoError != nil },
            set: {
                if !$0 {
                    photoError = nil
                }
            }
        )) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text(photoError ?? "")
        }
    }

    private func photoActionsMenu(label: String, systemImage: String, prominent: Bool) -> some View {
        Menu {
            Button("Выбрать из «Фото»", systemImage: "photo") {
                startLibraryImport()
            }
            .accessibilityIdentifier("milestone.detail.photo.library")
            Button("Выбрать из дневника", systemImage: "photo.on.rectangle") {
                choosingDiaryPhoto = true
            }
            .accessibilityIdentifier("milestone.detail.photo.diary")
            if let keepsake = visibleKeepsake, keepsake.source != .automatic {
                Divider()
                Button("Вернуть автовыбор", systemImage: "arrow.uturn.backward") {
                    restoreAutomaticPhoto()
                }
                .accessibilityIdentifier("milestone.detail.photo.reset")
            }
        } label: {
            Label(label, systemImage: systemImage)
                .font(prominent ? .headline : .subheadline.weight(.semibold))
                .foregroundStyle(AppDesign.Palette.accent)
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                .contentShape(.rect)
        }
        .disabled(isImportingPhoto || pickerItem != nil)
        .accessibilityLabel("Выбрать или заменить фото")
        .accessibilityIdentifier("milestone.detail.photo")
    }

    private func startLibraryImport() {
        guard let scope = store.milestoneScope else { return }
        photoError = nil
        photoImport = PhotoImportRequest(scope: scope, window: payload.window)
        showsPhotoLibrary = true
    }

    private func importLibraryPhoto(_ item: PhotosPickerItem) async {
        guard let request = photoImport, request.isCurrent(store: store, payload: payload),
              let viewer = store.milestoneViewer
        else { return }
        let generation = MilestonePhotoOverrideStore.removalGeneration(for: payload.id, viewer: viewer)
        isImportingPhoto = true
        defer {
            isImportingPhoto = false
            if pickerItem == item {
                pickerItem = nil
            }
            photoImport = nil
        }
        do {
            let data = try await item.loadTransferable(type: Data.self)
            try Task.checkCancellation()
            guard let data else {
                photoError = String(localized: "Не удалось открыть выбранное фото.")
                return
            }
            let prepared = try await MilestonePhotoOverrideStore.prepareLibraryPhoto(data)
            try Task.checkCancellation()
            guard request.isCurrent(store: store, payload: payload) else { return }
            let committed = try await MilestonePhotoOverrideStore.set(
                .library(prepared.encoded), for: payload.id, viewer: viewer, ifCurrent: generation
            )
            guard committed, request.isCurrent(store: store, payload: payload), !Task.isCancelled else { return }
            photoChoice += 1
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, request.isCurrent(store: store, payload: payload) else { return }
            photoError = String(localized: "Фото недоступно. Выберите снимок, сохранённый на устройстве.")
        }
    }

    private func chooseDiaryPhoto(_ photoID: UUID?) {
        guard let scope = store.milestoneScope, let viewer = store.milestoneViewer else { return }
        let generation = MilestonePhotoOverrideStore.removalGeneration(for: payload.id, viewer: viewer)
        let override = photoID.map(MilestonePhotoOverride.diary)
        Task { @MainActor in
            do {
                let committed = try await MilestonePhotoOverrideStore.set(
                    override, for: payload.id, viewer: viewer, ifCurrent: generation
                )
                guard committed, store.milestoneScope == scope, store.milestoneViewer == viewer else { return }
                photoChoice += 1
            } catch is CancellationError {
                return
            } catch {
                guard store.milestoneScope == scope else { return }
                photoError = String(localized: "Не удалось сохранить выбранное фото.")
            }
        }
    }

    private func restoreAutomaticPhoto() {
        chooseDiaryPhoto(nil)
    }

    private var postcardAction: some View {
        Group {
            if let key = postcardSettingsKey {
                PostcardAction(settingsKey: key) { presentation = .postcard(payload) }
                    .id(key)
            } else {
                PrimaryCardButton(String(localized: "Создать открытку"), symbol: "photo.badge.plus") {
                    presentation = .postcard(payload)
                }
            }
        }
        .accessibilityHint("Открыть редактор, сохранить или поделиться открыткой")
        .accessibilityIdentifier("milestone.detail.postcard")
    }

    @ViewBuilder private var summary: some View {
        if let yearlyStatistics = payload.yearlyStatistics {
            let months = payload.months.filter(\.metrics.hasDetailMetrics)
            if yearlyStatistics.hasDetailMetrics || !months.isEmpty {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                    if yearlyStatistics.hasDetailMetrics {
                        metricsSection(yearlyStatistics, title: "За первый год")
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
            metricsSection(payload.totals, title: periodTitle)
        }
    }

    private var periodTitle: LocalizedStringKey {
        switch payload.id.kind {
        case .week01: "За первую неделю"
        case .month01: "За первый месяц"
        case .month02: "За второй месяц"
        case .month03: "За третий месяц"
        case .month04: "За четвёртый месяц"
        case .month05: "За пятый месяц"
        case .month06: "За шестой месяц"
        case .month07: "За седьмой месяц"
        case .month08: "За восьмой месяц"
        case .month09: "За девятый месяц"
        case .month10: "За десятый месяц"
        case .month11: "За одиннадцатый месяц"
        case .month12: "За двенадцатый месяц"
        }
    }

    private func metricsSection(_ metrics: MilestoneMetrics, title: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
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

    private func openCelebration(soundEnabled: Bool) {
        guard let scope = celebrationPromptScope else { return }
        celebrationPromptScope = nil
        guard scope == store.milestoneScope, presentation == nil,
              let snapshot = store.milestoneSnapshot(for: snapshot.id)
        else { return }
        replayHandoff?.clear()
        replay = 0
        presentation = .celebration(snapshot.payload, soundEnabled: soundEnabled)
    }

    private struct PostcardAction: View {
        @AppStorage private var savedOptions: Data?
        let action: () -> Void

        init(settingsKey: String, action: @escaping () -> Void) {
            _savedOptions = AppStorage(settingsKey, store: .standard)
            self.action = action
        }

        var body: some View {
            if let savedOptions, (try? JSONDecoder().decode(MilestonePostcardOptions.self, from: savedOptions)) != nil {
                PrimaryCardButton(String(localized: "Продолжить оформление"), symbol: "photo", action: action)
            } else {
                PrimaryCardButton(String(localized: "Создать открытку"), symbol: "photo.badge.plus", action: action)
            }
        }
    }
}
