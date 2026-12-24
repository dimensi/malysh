import CloudKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct SettingsView: View {
    private static let authorGiftURL = URL(string: "https://malysh.dimensi.dev/donate")

    private static var websiteBase: String {
        // The active bundle localization can differ from the device’s region.
        let language = Bundle.main.preferredLocalizations.first?
            .split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased()
        switch language {
        case "en": return "https://malysh.dimensi.dev/en"
        case "kk": return "https://malysh.dimensi.dev/kk"
        default: return "https://malysh.dimensi.dev"
        }
    }

    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismissSettings
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    private var cloudEnabled: Bool {
        store.cloudRequested
    }

    var inviteOnOpen = false
    private let pro = MalyshPro.shared
    @State private var showsSettingsUpgrade = false
    @State private var opensHealthAfterUpgrade = false
    @State private var showsHealthOnboarding = false
    @AppStorage(healthOnboardingCompletedKey) private var healthOnboardingCompleted = false
    @State private var showsShortcutUpgrade = false
    @State private var invitedOnOpen = false
    @State private var path: [Destination] = []
    @State private var confirmsCleanup = false
    @State private var redundantEventCount = 0
    @State private var cleanupError: String?
    @State private var archiveTarget: ArchiveTarget?
    @State private var exportDocument: DiaryExportDocument?
    @State private var preparingExport = false
    @State private var presentsExport = false
    @State private var exportError: String?
    @State private var presentsImport = false
    @State private var importURL: URL?
    @State private var importTarget: ImportTarget?
    @State private var importPreview: ImportPreview?
    @State private var replacementPreview: ImportPreview?
    @State private var importing = false
    @State private var importError: String?
    @State private var importedDiaryID: UUID?

    private var importInProgress: Bool {
        presentsImport || importURL != nil || importPreview != nil || replacementPreview != nil || importing
    }

    private var archiveInProgress: Bool {
        preparingExport || presentsExport || importInProgress
    }

    private struct ArchiveTarget: Equatable {
        let id: UUID
        let generation: UUID
        let accessRevision: UUID
    }

    private enum Destination: Hashable {
        case family
        case cloud
        case health
    }

    private struct ImportTarget {
        let archive: ArchiveTarget
        let name: String
    }

    private struct ImportPreview {
        let snapshot: DiarySnapshot
        let target: ImportTarget?
    }

    private var canContinueArchive: Bool {
        guard let target = archiveTarget else { return false }
        return store.selectedID == target.id && target.accessRevision == store.autoExportAccessRevision
            && store.canExportDiary(target.id, generation: target.generation)
    }

    var body: some View {
        let target = archiveTarget
        NavigationStack(path: $path) {
            Form {
                Section("Дневник и семья") {
                    NavigationLink {
                        DiaryManagementView(store: store)
                            .toolbar { closeSettingsButton }
                    } label: {
                        HStack(spacing: AppDesign.Spacing.row) {
                            ChildPhotoAvatar(store: store)
                                .accessibilityHidden(true)
                            if let baby = store.baby {
                                let isShared = store.isSharedDiary || store.cachedSettingsFamilyMembers != nil
                                HStack(spacing: 6) {
                                    Text(store.diaryExportDisplayName(for: baby.id))
                                    Image(systemName: isShared ? "person.2.fill" : "person.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .accessibilityLabel(isShared ? "Семейный дневник" : "Личный дневник")
                                }
                            } else {
                                Text("Дневники")
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    .disabled(importInProgress)
                    .accessibilityIdentifier("diary.manage")
                    NavigationLink(value: Destination.family) {
                        settingsLabel("Семья и доступ", symbol: "person.2.fill", color: .indigo)
                    }
                    .accessibilityIdentifier("settings.family")
                    NavigationLink(value: Destination.cloud) {
                        settingsLabel(
                            "iCloud",
                            symbol: "icloud.fill",
                            color: .blue,
                            detail: cloudSummary
                        )
                    }
                    .accessibilityIdentifier("settings.icloud")
                }
                Section("Кормление и уведомления") {
                    NavigationLink {
                        Form { FeedingReminderSettings(reminders: store.feedingReminders) }
                            .navigationTitle("Кормление")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { closeSettingsButton }
                    } label: {
                        settingsLabel(
                            "Интервал и напоминания",
                            symbol: "bell.fill",
                            color: .orange,
                            detail: feedingSummary
                        )
                    }
                    .accessibilityIdentifier("settings.feeding")
                    if store.milestonesEnabled {
                        MilestoneNotificationSettings(store: store)
                    }
                    if store.family != nil {
                        NavigationLink {
                            Form { PartnerEventSettings(notifier: store.partnerEventNotifier) }
                                .navigationTitle("Уведомления партнёра")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar { closeSettingsButton }
                        } label: {
                            settingsLabel(
                                "Уведомления партнёра",
                                symbol: "bell.badge.fill",
                                color: .purple,
                                detail: partnerSummary
                            )
                        }
                        .accessibilityIdentifier("settings.partner")
                        .task(id: scenePhase) {
                            if scenePhase == .active {
                                await store.partnerEventNotifier.refreshAuthorization()
                            }
                        }
                    }
                }
                Section {
                    Button {
                        guard !opensHealthAfterUpgrade else { return }
                        if healthOnboardingCompleted, store.healthProAccess.allowsHealth {
                            path.append(.health)
                        } else {
                            opensHealthAfterUpgrade = true
                            showsHealthOnboarding = !healthOnboardingCompleted
                            showsSettingsUpgrade = true
                        }
                    } label: {
                        HStack(spacing: AppDesign.Spacing.group) {
                            settingsLabel(
                                "Здоровье", symbol: "heart.fill", color: .pink,
                                showsProBadge: store.healthProAccess == .locked || store.healthProAccess == .revoked
                            )
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .tint(.primary)
                    .disabled(store.healthProAccess == .checking)
                    .accessibilityIdentifier("health.settings")
                }
                Section {
                    if pro.monetizationEnabled {
                        SettingsProBanner(unlocked: pro.access.allowsAutomation, onUpgrade: {
                            showsSettingsUpgrade = true
                        })
                    }
                    NavigationLink {
                        shortcutGuide
                            .toolbar { closeSettingsButton }
                    } label: {
                        settingsLabel(
                            "Команды Siri", symbol: "waveform", color: .purple,
                            detail: String(localized: "15 действий")
                        )
                    }
                    .accessibilityIdentifier("diary.shortcuts")
                }
                Section {
                    Button {
                        guard let diaryID = store.baby?.id else { return }
                        preparingExport = true
                        archiveTarget = ArchiveTarget(
                            id: diaryID, generation: store.persistence.generation,
                            accessRevision: store.autoExportAccessRevision
                        )
                    } label: {
                        HStack {
                            settingsLabel("Экспорт", symbol: "square.and.arrow.up", color: .blue)
                            Spacer()
                            if preparingExport {
                                ProgressView()
                            }
                        }
                    }
                    .tint(.primary)
                    .disabled(store.baby == nil || archiveInProgress
                        || store.cloudSwitchInProgress || store.diaryRemovalInProgress)
                    .accessibilityIdentifier("diary.export")
                    Button {
                        importedDiaryID = nil
                        importTarget = store.baby.map { baby in
                            ImportTarget(
                                archive: ArchiveTarget(
                                    id: baby.id, generation: store.persistence.generation,
                                    accessRevision: store.autoExportAccessRevision
                                ),
                                name: store.diaryExportDisplayName(for: baby.id)
                            )
                        }
                        presentsImport = true
                    } label: {
                        HStack {
                            settingsLabel("Импорт", symbol: "square.and.arrow.down", color: .teal)
                            Spacer()
                            if importURL != nil || importing {
                                ProgressView()
                            }
                        }
                    }
                    .tint(.primary)
                    .disabled(!store.canChangeCloudMode || archiveInProgress)
                    .accessibilityIdentifier("diary.import")
                    NavigationLink {
                        if let diaryID = store.selectedID {
                            DiaryAutoExportView(
                                store: store,
                                diaryID: diaryID,
                                generation: store.persistence.generation
                            )
                            .toolbar { closeSettingsButton }
                        }
                    } label: {
                        settingsLabel(
                            "Расширенный экспорт", symbol: "arrow.up.circle", color: .indigo,
                            showsProBadge: !pro.access.allowsAutomation
                        )
                    }
                    .disabled(store.selectedID == nil || archiveInProgress
                        || store.cloudSwitchInProgress || store.diaryRemovalInProgress)
                    .accessibilityIdentifier("diary.export.auto")
                } header: {
                    Text("Данные дневника")
                } footer: {
                    if let importedDiaryID, store.selectedID == importedDiaryID {
                        Text("Дневник импортирован.")
                    }
                }
                Section("О приложении") {
                    if store.appReview.environment.allowsReview {
                        Button {
                            openURL(AppReview.writeReviewURL)
                        } label: {
                            settingsLabel("Оценить приложение", symbol: "star.fill", color: .orange)
                        }
                        .accessibilityIdentifier("settings.review")
                    }
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        LabeledContent("Версия", value: version)
                    }
                    if let supportURL = URL(string: Self.websiteBase + "/support"),
                       let privacyURL = URL(string: Self.websiteBase + "/privacy")
                    {
                        Link("Поддержка", destination: supportURL)
                        Link("Политика конфиденциальности", destination: privacyURL)
                    }
                }
                if let url = Self.authorGiftURL {
                    Section {
                        Link(destination: url) {
                            Label("Поддержать автора", systemImage: "heart")
                        }
                        .accessibilityIdentifier("settings.authorGift")
                    } footer: {
                        Text("Перевод разовый и добровольный. Все функции «Малыша» доступны бесплатно.")
                    }
                }
                Section {
                    Button {
                        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                        openURL(url)
                    } label: {
                        settingsLabel("Язык", symbol: "globe", color: .blue)
                    }
                    .accessibilityIdentifier("settings.language")
                } footer: {
                    Text("Язык интерфейса выбирается в настройках iOS.")
                }
                if store.appReview.allowsReviewTestingTools {
                    Section("Тестирование") {
                        #if DEBUG
                            if pro.monetizationEnabled, MalyshPro.showsDebugPicker {
                                MalyshProDebugPicker()
                            }
                        #endif
                        NavigationLink {
                            AppReviewDebugView(store: store)
                                .toolbar { closeSettingsButton }
                        } label: {
                            settingsLabel("Оценка приложения", symbol: "ladybug.fill", color: .gray)
                        }
                        .accessibilityIdentifier("review.debug.open")
                    }
                }
            }
            .navigationTitle("Настройки")
            .toolbar { closeSettingsButton }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .family: familySettings
                case .cloud: cloudSettings
                case .health:
                    HealthSettingsView(store: store, title: "Здоровье")
                        .toolbar { closeSettingsButton }
                }
            }
            .fileExporter(
                isPresented: $presentsExport,
                document: exportDocument,
                contentTypes: [.json],
                defaultFilename: String(localized: "Дневник Малыша.json")
            ) { result in
                clearArchive()
                if case let .failure(error) = result {
                    let underlyingError = error as NSError
                    if underlyingError.domain != NSCocoaErrorDomain || underlyingError.code != NSUserCancelledError {
                        exportError =
                            String(localized: "Не удалось сохранить файл. Попробуйте экспортировать дневник снова.")
                    }
                }
            } onCancellation: {
                clearArchive()
            }
            .task(id: target) {
                if let target {
                    await exportDiary(target)
                }
            }
            .onChange(of: canContinueArchive) {
                if !canContinueArchive {
                    clearArchive()
                }
            }
            .alert("Не удалось экспортировать дневник", isPresented: Binding(
                get: { exportError != nil },
                set: {
                    if !$0 {
                        exportError = nil
                    }
                }
            )) {
                Button("Понятно", role: .cancel) { exportError = nil }
            } message: { Text(exportError ?? "") }
            .fileImporter(isPresented: $presentsImport, allowedContentTypes: [.json]) { result in
                switch result {
                case let .success(url):
                    importURL = url
                case let .failure(error):
                    let underlyingError = error as NSError
                    if underlyingError.domain != NSCocoaErrorDomain || underlyingError.code != NSUserCancelledError {
                        importError = String(localized: "Не удалось выбрать файл архива.")
                    }
                }
            }
            .task(id: importURL) {
                if let importURL {
                    await readImportPreview(from: importURL, target: importTarget)
                }
            }
            .alert("Импорт дневника", isPresented: Binding(
                get: { importPreview != nil },
                set: {
                    if !$0 {
                        importPreview = nil
                    }
                }
            ), presenting: importPreview) { preview in
                Button("Добавить новый") {
                    importDiary(preview.snapshot, replacing: nil)
                }
                .disabled(!store.canChangeCloudMode)
                if let target = preview.target, canReplace(target) {
                    Button("Заменить текущий") { replacementPreview = preview }
                }
                Button("Отмена", role: .cancel) {}
            } message: { preview in
                Text(importSummary(preview))
            }
            .alert("Заменить «\(replacementPreview?.target?.name ?? "")»?", isPresented: Binding(
                get: { replacementPreview != nil },
                set: {
                    if !$0 {
                        replacementPreview = nil
                    }
                }
            ), presenting: replacementPreview) { preview in
                if let target = preview.target {
                    Button("Заменить", role: .destructive) {
                        importDiary(preview.snapshot, replacing: target)
                    }
                    .disabled(!canReplace(target))
                }
                Button("Отмена", role: .cancel) {}
            } message: { _ in
                Text(replacementMessage)
            }
            .alert("Не удалось импортировать дневник", isPresented: Binding(
                get: { importError != nil },
                set: {
                    if !$0 {
                        importError = nil
                    }
                }
            )) {
                Button("Понятно", role: .cancel) { importError = nil }
            } message: { Text(importError ?? "") }
            .onChange(of: store.selectedID) {
                if store.selectedID != importedDiaryID {
                    importedDiaryID = nil
                }
            }
        }
        .onAppear {
            if inviteOnOpen, !store.cloudSharingReady, path.isEmpty {
                path = [.cloud]
            }
        }
        .fullScreenCover(isPresented: $showsSettingsUpgrade, onDismiss: {
            let shouldContinueHealth = !showsHealthOnboarding || healthOnboardingCompleted
            if opensHealthAfterUpgrade, shouldContinueHealth, store.healthProAccess.allowsHealth {
                path.append(.health)
            }
            opensHealthAfterUpgrade = false
            showsHealthOnboarding = false
        }) {
            HealthEntryCover(
                pro: pro,
                store: store,
                showsOnboarding: $showsHealthOnboarding,
                onFinish: {
                    guard showsSettingsUpgrade else { return }
                    healthOnboardingCompleted = true
                    if store.healthProAccess.allowsHealth {
                        showsSettingsUpgrade = false
                    } else {
                        showsHealthOnboarding = false
                    }
                },
                onClose: { showsSettingsUpgrade = false }
            )
        }
        .onChange(of: pro.access.allowsAutomation) { _, allowsAutomation in
            if allowsAutomation, !opensHealthAfterUpgrade {
                showsSettingsUpgrade = false
            }
        }
        .onChange(of: store.healthProAccess.allowsHealth) { _, allowsHealth in
            if allowsHealth, opensHealthAfterUpgrade, !showsHealthOnboarding {
                showsSettingsUpgrade = false
            }
        }
        .task(id: store.cloudSharingReady) {
            if inviteOnOpen, !invitedOnOpen, !store.cloudBusy, store.pendingShare == nil, store.cloudSharingReady {
                invitedOnOpen = true
                await store.invite()
            }
        }
        .alert("Не удалось сохранить фотографии", isPresented: Binding(
            get: { store.photoGallery.errorMessage != nil },
            set: {
                if !$0 {
                    store.photoGallery.errorMessage = nil
                }
            }
        )) {
            Button("Понятно", role: .cancel) { store.photoGallery.errorMessage = nil }
        } message: { Text(store.photoGallery.errorMessage ?? "") }
        .alert("Удалить лишний «Малыш»?", isPresented: $confirmsCleanup) {
            Button("Удалить лишний «Малыш»", role: .destructive) {
                Task {
                    do {
                        try await store.removeRedundantDiaries()
                        cleanupError = nil
                    } catch {
                        cleanupError = String(localized: "Не удалось удалить лишний профиль. Попробуйте снова.")
                    }
                }
            }
            .accessibilityIdentifier("family.cleanup.confirm")
            Button("Отмена", role: .cancel) {}
                .accessibilityIdentifier("family.cleanup.cancel")
        } message: {
            Text(
                "Записей для удаления: \(redundantEventCount). Семейный дневник останется. Восстановить удалённое не получится."
            )
        }
        .sheet(isPresented: Binding(
            get: { store.pendingShare != nil },
            set: {
                if !$0 {
                    store.pendingShare = nil
                }
            }
        )) {
            if let share = store.pendingShare {
                let healthContext = store.pendingHealthShareContext
                ShareSheet(
                    share: share,
                    container: CKContainer(identifier: Persistence.containerIdentifier),
                    onStopSharing: { share in
                        store.enqueueHealthAccessUpdate(healthContext, revoke: true)
                        store.clearStoppedSharingFromSettings()
                        store.revokePartnerRoster(share: share)
                    },
                    onSaveShare: {
                        store.enqueueHealthAccessUpdate(healthContext, revoke: false)
                    }
                ) { error in
                    store.errorMessage = CloudFailure.message(for: error)
                }
            }
        }
    }

    private var closeSettingsButton: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Готово") { dismissSettings() }
                .disabled(store.diaryRemovalInProgress)
                .accessibilityIdentifier("settings.done")
        }
    }

    private func settingsLabel(
        _ title: LocalizedStringKey,
        symbol: String,
        color: Color,
        detail: String? = nil,
        showsProBadge: Bool = false
    ) -> some View {
        Label {
            if let detail {
                let value = Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                let stacked = VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(title)
                    value
                }
                .fixedSize(horizontal: false, vertical: true)

                if dynamicTypeSize.isAccessibilitySize {
                    stacked
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AppDesign.Spacing.group) {
                            Text(title).fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 0)
                            value.fixedSize(horizontal: true, vertical: false)
                        }
                        stacked
                    }
                }
            } else if showsProBadge {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.related))
                    : AnyLayout(HStackLayout(spacing: AppDesign.Spacing.group))
                layout {
                    Text(title)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("Про")
                        .font(AppDesign.Typography.note.weight(.semibold))
                        .foregroundStyle(AppDesign.Palette.accent)
                        .padding(.horizontal, AppDesign.Spacing.group)
                        .padding(.vertical, AppDesign.Spacing.related)
                        .background(AppDesign.Palette.accent.opacity(0.12), in: Capsule())
                }
                .accessibilityElement(children: .combine)
            } else {
                Text(title)
            }
        } icon: {
            SettingsIcon(symbol: symbol, color: color)
                .accessibilityHidden(true)
        }
    }

    private var feedingSummary: String {
        let reminders = store.feedingReminders
        guard reminders.showsInterval || reminders.enabled else {
            return String(localized: "Интервал скрыт · Без напоминаний")
        }

        let interval = FeedingReminderService.intervalLabel(reminders.intervalMinutes)
        let reminder = reminders.enabled
            ? String(localized: "С напоминанием")
            : String(localized: "Без напоминаний")
        let summary = String(localized: "\(interval) · \(reminder)")

        return reminders.includesBreastfeeding
            ? summary
            : String(localized: "\(summary) · Только бутылочки")
    }

    private var partnerSummary: String {
        let notifier = store.partnerEventNotifier
        if !notifier.enabled {
            return String(localized: "Выкл.")
        }
        if notifier.authorization == .denied {
            return String(localized: "Запрещены в iOS")
        }
        if notifier.authorization == .notDetermined {
            return String(localized: "Нужно разрешение")
        }
        if notifier.kinds.isEmpty {
            return String(localized: "Нет выбранных событий")
        }

        return String(localized: "Вкл.")
    }

    private var cloudSummary: String {
        if store.cloudSwitchInProgress {
            return cloudEnabled ? String(localized: "Подключаем") : String(localized: "Отключаем")
        }
        if store.canRetryCloud || store.persistence.cloudStartupError != nil || store.readFailure != nil {
            return String(localized: "Требует внимания")
        }
        if !cloudEnabled {
            return String(localized: "Выкл.")
        }

        return store.cloudSharingReady
            ? String(localized: "Синхронизация включена")
            : String(localized: "Подготовка синхронизации")
    }

    private var cloudSettings: some View {
        Form {
            Section {
                if inviteOnOpen, !store.persistence.cloudEnabled {
                    Text("Чтобы вести дневник вместе, включите iCloud.")
                }
                Toggle("Синхронизация через iCloud", isOn: Binding(
                    get: { cloudEnabled },
                    set: { store.requestCloud($0) }
                ))
                .disabled(!store.canChangeCloudMode || archiveInProgress)
                .accessibilityIdentifier("cloud-toggle")
                if store.cloudSwitchInProgress {
                    ProgressView(cloudEnabled ? "Подключаем iCloud" : "Отключаем iCloud")
                } else {
                    Text(store.syncStatus).font(.subheadline).foregroundStyle(.secondary)
                    if store.canRetryCloud {
                        Button("Попробовать снова") {
                            Task { await store.retryRestoration() }
                        }
                        .disabled(!store.canChangeCloudMode || archiveInProgress)
                        .accessibilityIdentifier("cloud.retry")
                    }
                }
            } footer: {
                if store.showsHealthSyncSettings {
                    Text(
                        "iCloud синхронизирует дневник между устройствами. Для «Здоровья» синхронизация настраивается отдельно."
                    )
                } else {
                    Text("iCloud синхронизирует дневник между устройствами. Данные «Здоровья» остаются на этом iPhone.")
                }
            }
        }
        .navigationTitle("iCloud")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { closeSettingsButton }
    }

    private var familySettings: some View {
        Form {
            familySection
            if !cloudEnabled {
                Section {
                    NavigationLink("Настроить iCloud", value: Destination.cloud)
                } footer: {
                    Text(
                        "Чтобы пригласить второго родителя и вести общий дневник, включите синхронизацию через iCloud."
                    )
                }
            }
            Section {
                Toggle("Копировать фото других участников в «Фото»", isOn: Binding(
                    get: { store.photoGallery.autoSaveReceived },
                    set: { enabled in Task { await store.photoGallery.setAutoSaveReceived(enabled) } }
                ))
                .accessibilityIdentifier("photo.autoSave")
            } header: {
                Text("Фотографии")
            } footer: {
                Text("Снимки с камеры «Малыша» всегда сохраняются в «Фото».")
            }
        }
        .navigationTitle("Семья и доступ")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { closeSettingsButton }
    }

    private var shortcutGuide: some View {
        List {
            if pro.monetizationEnabled {
                Section {
                    let description: LocalizedStringKey = pro.access.allowsAutomation
                        ? "Все действия ниже доступны вам."
                        : "Все действия ниже входят в разовую покупку."

                    let message = VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text("Малыш Про")
                            .font(.title2.bold())
                        Text(description)
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.primary)
                            .frame(idealWidth: 165, alignment: .leading)
                        if !pro.access.allowsAutomation {
                            Text("Открыть Малыш Про")
                                .font(AppDesign.Typography.detail.weight(.semibold))
                                .foregroundStyle(AppDesign.Palette.accent)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    let illustration = Image("ProSchedule")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 120)
                        .accessibilityHidden(true)

                    let banner = ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) {
                            message
                                .padding(.trailing, AppDesign.Spacing.group)
                            Spacer(minLength: 0)
                            illustration
                        }
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                            message
                                .padding(.trailing, AppDesign.Spacing.actionInset)
                            illustration
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, AppDesign.Spacing.actionInset)
                    .padding(.vertical, AppDesign.Spacing.row)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)

                    Group {
                        if pro.access.allowsAutomation {
                            banner
                        } else {
                            Button {
                                showsShortcutUpgrade = true
                            } label: {
                                banner
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Показывает условия покупки")
                            .accessibilityIdentifier("diary.shortcuts.upgrade")
                        }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(
                        LinearGradient(
                            colors: [AppDesign.Palette.accent.opacity(0.10), AppDesign.Palette.accent.opacity(0.23)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .background(AppDesign.Palette.cardBackground)
                    )
                }
            }
            Section {
                Text("В приложении «Команды» создайте команду, нажмите «Добавить действие» и найдите «Малыш».")
                Text("Чтобы запустить сохранённую команду через Siri, произнесите её название.")
                if let id = store.selectedID {
                    LabeledContent("Выбранный дневник", value: store.diaryExportDisplayName(for: id))
                }
            } header: {
                Text("Как найти действия")
            }
            Section("Открыть в «Малыше»") {
                Label(String(localized: OpenFeedingIntent.title), systemImage: "fork.knife")
                Label(String(localized: OpenDiaperIntent.title), systemImage: "drop")
                Label(String(localized: OpenSleepIntent.title), systemImage: "moon")
                Label(String(localized: OpenHistoryIntent.title), systemImage: "clock.arrow.circlepath")
            }
            Section("Записать уход") {
                Label(String(localized: StartBreastIntent.title), systemImage: "play.circle")
                Label(String(localized: SwitchBreastIntent.title), systemImage: "arrow.left.arrow.right")
                Label(String(localized: FinishBreastIntent.title), systemImage: "stop.circle")
                Label(String(localized: StartSleepIntent.title), systemImage: "moon.zzz")
                Label(String(localized: FinishSleepIntent.title), systemImage: "sunrise")
                Label(String(localized: WetDiaperIntent.title), systemImage: "drop.fill")
                Label(String(localized: RecordBottleIntent.title), systemImage: "waterbottle.fill")
            }
            Section("Узнать из дневника") {
                Label(String(localized: LastFeedingIntent.title), systemImage: "fork.knife")
                Label(String(localized: SleepTodayIntent.title), systemImage: "moon.stars")
                Label(String(localized: DiarySummaryIntent.title), systemImage: "chart.bar")
            }
            Section {
                Label(String(localized: DiaryExportIntent.title), systemImage: "calendar.badge.arrow.up")
            } header: {
                Text("Отправить на сервер")
            } footer: {
                Text("""
                Включите «Автоэкспорт» в «Расширенном экспорте». При настройке команды выберите дневник из списка \
                и обязательно укажите период: например, «Вчера» или «Весь дневник» для полной выгрузки.
                """)
            }
        }
        .navigationTitle("Команды Siri")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showsShortcutUpgrade) {
            NavigationStack { MalyshProPaywall(pro: pro, isPresentedModally: true) }
        }
        .onChange(of: pro.access.allowsAutomation) { _, allowsAutomation in
            if allowsAutomation {
                showsShortcutUpgrade = false
            }
        }
    }

    private func exportDiary(_ target: ArchiveTarget) async {
        defer {
            if archiveTarget == target {
                preparingExport = false
            }
        }
        do {
            try checkArchiveAccess(target)
            let document = try await store.photoGallery.withExclusiveAccess {
                try checkArchiveAccess(target)
                return try await store.persistence.exportDiary(id: target.id)
            }
            try checkArchiveAccess(target)
            exportDocument = document
            presentsExport = true
        } catch {
            guard (try? checkArchiveAccess(target)) != nil else { return }
            clearArchive()
            exportError =
                String(localized: "Не удалось прочитать дневник. Проверьте, что он доступен, и попробуйте снова.")
        }
    }

    private func clearArchive() {
        archiveTarget = nil
        preparingExport = false
        presentsExport = false
        exportDocument = nil
    }

    private func readImportPreview(from url: URL, target: ImportTarget?) async {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let data = try Data(contentsOf: url)
            try Task.checkCancellation()
            return try DiarySnapshot.importedCopy(from: data)
        }
        defer { importURL = nil }

        do {
            let snapshot = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            try Task.checkCancellation()
            importPreview = ImportPreview(snapshot: snapshot, target: target)
        } catch where Task.isCancelled {
            return
        } catch {
            importError = (error as? LocalizedError)?.errorDescription
                ?? String(localized: "Не удалось прочитать файл. Выберите полный архив JSON.")
        }
    }

    private func importSummary(_ preview: ImportPreview) -> String {
        let snapshot = preview.snapshot
        var lines = [
            String(localized: "«\(snapshot.baby.name)»"),
            String(
                localized: "Записи: \(snapshot.events.count.formatted()) · Замеры: \(snapshot.measurements.count.formatted())."
            ),
        ]
        if snapshot.activeTimerKinds.contains(.sleep) {
            lines.append(String(localized: "Таймер сна продолжит отсчёт."))
        }
        if snapshot.activeTimerKinds.contains(.breast) {
            lines.append(String(localized: "Таймер кормления продолжит отсчёт."))
        }
        if store.persistence.cloudEnabled {
            lines.append(String(localized: "В архиве нет фото. Новый дневник синхронизируется через iCloud."))
        } else {
            lines.append(String(localized: "В архиве нет фото."))
        }
        if let target = preview.target, canReplace(target) {
            lines.append(String(localized: "Текущий дневник: «\(target.name)»."))
        } else if store.selectedID == preview.target?.archive.id, store.isSharedDiary {
            lines.append(String(localized: "Общий дневник нельзя заменить."))
        } else {
            lines.append(String(localized: "Замена текущего дневника недоступна."))
        }

        return lines.joined(separator: "\n")
    }

    private var replacementMessage: String {
        if store.persistence.cloudEnabled {
            return String(
                localized: """
                Профиль, записи и замеры будут заменены. Фото сохранятся. Автоэкспорт нужно настроить \
                заново.\n\nЗаписи «Здоровья» не входят в JSON. Изменения синхронизируются через iCloud.
                """
            )
        }

        return String(
            localized: """
            Профиль, записи и замеры будут заменены. Фото сохранятся. Автоэкспорт нужно настроить \
            заново.\n\nЗаписи «Здоровья» не входят в JSON.
            """
        )
    }

    private func canReplace(_ target: ImportTarget) -> Bool {
        store.canReplaceSelectedDiary && store.selectedID == target.archive.id
            && store.persistence.generation == target.archive.generation
            && store.autoExportAccessRevision == target.archive.accessRevision
            && store.diaryExportDisplayName(for: target.archive.id) == target.name
    }

    private func importDiary(_ snapshot: DiarySnapshot, replacing target: ImportTarget?) {
        importing = true
        Task {
            defer { importing = false }
            do {
                if let target, !canReplace(target) {
                    importError = String(localized: "Выбранный дневник изменился. Откройте архив снова.")
                    return
                }
                try await store.importDiary(snapshot, replacing: target?.archive.id)
                if let id = store.selectedID, id == snapshot.baby.id || id == target?.archive.id {
                    importedDiaryID = id
                    AccessibilityNotification.Announcement("Архив импортирован.").post()
                }
            } catch {
                importError = (error as? LocalizedError)?.errorDescription
                    ?? String(localized: "Не удалось импортировать архив. Попробуйте снова.")
            }
        }
    }

    private func checkArchiveAccess(_ target: ArchiveTarget) throws {
        try Task.checkCancellation()
        guard archiveTarget == target, canContinueArchive else { throw CancellationError() }
    }

    @ViewBuilder
    private var familySection: some View {
        let cachedMembers = store.cachedSettingsFamilyMembers
        let isShared = cachedMembers != nil || store.isSharedDiary
        // Without iCloud, a shared diary or a family snapshot the invite UI is
        // meaningless; only the owner's own profile row stays reachable.
        if cloudEnabled || isShared {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label(
                        isShared ? "Общий дневник" : "Дневник на этом iPhone",
                        systemImage: isShared ? "person.2.fill" : "person.fill"
                    )
                    .font(.headline)
                    .accessibilityIdentifier("family.status")
                    Text(isShared
                        ? "Записи этого малыша доступны участникам семьи и синхронизируются через iCloud."
                        : "Пригласите второго родителя, чтобы вместе вести дневник малыша.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let baby = store.baby,
                   let members = cachedMembers ?? store.family?.members ?? store.localParent.map({ [$0] })
                {
                    ForEach(members) { member in
                        if member.canEdit {
                            NavigationLink {
                                FamilyProfileEditor(store: store, baby: baby, member: member)
                                    .toolbar { closeSettingsButton }
                            } label: {
                                familyMemberLabel(member)
                            }
                            .accessibilityIdentifier("family.member.\(member.id)")
                        } else {
                            familyMemberLabel(member)
                                .accessibilityIdentifier("family.member.\(member.id)")
                        }
                    }
                } else if isShared {
                    Label("Синхронизируем список участников", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("family.loading")
                }
                Button {
                    Task {
                        guard store.pendingShare == nil else { return }
                        await store.invite()
                    }
                } label: {
                    Group {
                        if store.cloudBusy {
                            ProgressView("Готовим приглашение…")
                        } else {
                            Label(
                                isShared ? "Управлять доступом" : "Пригласить второго родителя",
                                systemImage: isShared ? "person.2.badge.gearshape" : "person.badge.plus"
                            )
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                }
                .disabled(!store.cloudSharingReady || !cloudEnabled || !store.canChangeCloudMode || store.baby == nil)
                .disabled(store.cloudBusy || store.pendingShare != nil || (isShared && store.family == nil))
                .accessibilityIdentifier("invite-family")
                if !store.redundantBabies.isEmpty {
                    Button("Удалить лишний «Малыш»", role: .destructive) {
                        redundantEventCount = store.redundantEventCount
                        cleanupError = nil
                        confirmsCleanup = true
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    .accessibilityIdentifier("family.cleanup")
                }
                if let cleanupError {
                    Text(cleanupError).foregroundStyle(AppDesign.Palette.error)
                }
            } header: {
                Text("Семья")
            } footer: {
                Text(
                    "Для общего дневника нужен iCloud у обоих родителей. Приглашение даёт доступ только к выбранному профилю малыша."
                )
            }
        } else if let baby = store.baby, let owner = store.localParent {
            Section {
                NavigationLink {
                    FamilyProfileEditor(store: store, baby: baby, member: owner)
                        .toolbar { closeSettingsButton }
                } label: {
                    familyMemberLabel(owner)
                }
                .accessibilityIdentifier("family.member.owner")
            } header: {
                Text("Профиль")
            }
        }
    }

    private func familyMemberLabel(_ member: FamilyMember) -> some View {
        let hasName = member.hasCustomName
        return VStack(alignment: .leading, spacing: 4) {
            Text(hasName ? member.name : member.role)
                .font(.body.weight(.medium))
            if hasName {
                Text(member.role).font(.subheadline)
            }
            if member.isCurrentUser {
                Text("Это вы").font(.subheadline).foregroundStyle(.secondary)
            }
            if !member.status.isEmpty {
                Text(member.status).font(.subheadline).foregroundStyle(.secondary)
            }
            if !hasName {
                if member.canEdit {
                    Text("Добавить имя").font(.subheadline).foregroundStyle(.tint)
                } else {
                    Text("Имя пока не указано").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .frame(minHeight: 44, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
struct HealthSettingsView: View {
    let store: AppStore
    var title: LocalizedStringKey = "Настройки здоровья"

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("health.separateTab") private var separateTab = false
    @AppStorage("health.showToday") private var showToday = true
    @State private var presentsIntro = false

    var body: some View {
        HealthBackupView(store: store.health, title: title, allowsAccess: store.healthProAccess.allowsHealth) {
            Section {
                Toggle(isOn: $separateTab) {
                    Label {
                        Text(dynamicTypeSize.isAccessibilitySize ? "Отдельная вкладка" : "Отдельная вкладка «Здоровье»")
                    } icon: {
                        SettingsIcon(symbol: "rectangle.bottomthird.inset.filled", color: .pink)
                    }
                }
                .accessibilityLabel("Отдельная вкладка «Здоровье»")
                .accessibilityIdentifier("health.separateTab")
                Toggle(isOn: $showToday) {
                    Label {
                        Text(dynamicTypeSize.isAccessibilitySize
                            ? "На экране „Сегодня“" : "Показывать здоровье на экране «Сегодня»")
                    } icon: {
                        SettingsIcon(symbol: "calendar", color: .blue)
                    }
                }
                .accessibilityLabel("Показывать здоровье на экране «Сегодня»")
            } header: {
                Text("Отображение")
            }
            if store.showsHealthSyncSettings {
                Section {
                    NavigationLink {
                        HealthSyncView(store: store)
                            .id(store.healthSyncRevision)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                                Text("Семейная синхронизация")
                                if store.healthSync.connected || store.healthSync.hasConflict {
                                    Text(store.healthSync.status)
                                        .font(AppDesign.Typography.detail)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            SettingsIcon(symbol: "person.2.fill", color: .indigo)
                        }
                    }
                }
            }

            HealthHomeSourcesView(store: store.health, baby: store.baby)
            HealthOptionalVaccinesSection(store: store.health, baby: store.baby)
            HealthReminderSettingsView()

            Section {
                Button {
                    presentsIntro = true
                } label: {
                    Label {
                        Text("Знакомство со «Здоровьем»")
                    } icon: {
                        SettingsIcon(symbol: "heart.text.square", color: .pink)
                    }
                }
                .accessibilityIdentifier("health.intro.replay")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $presentsIntro) {
            HealthOnboardingView(
                unlocked: store.healthProAccess.allowsHealth,
                onFinish: { presentsIntro = false },
                onClose: { presentsIntro = false }
            )
        }
        .overlay {
            if store.healthProAccess == .checking {
                ProgressView()
            } else if !store.healthProAccess.allowsHealth {
                ContentUnavailableView("Здоровье доступно в «Малыш Про»", systemImage: "heart")
            }
        }
    }
}

@MainActor
private struct PartnerEventSettings: View {
    let notifier: PartnerEventNotifier
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section {
            Toggle("Уведомлять о новых записях", isOn: Binding(
                get: { notifier.enabled },
                set: { enabled in
                    notifier.setEnabled(enabled)
                    if enabled {
                        Task { await notifier.requestAuthorizationIfNeeded() }
                    }
                }
            ))
            if notifier.enabled, notifier.authorization == .denied {
                Text("Уведомления запрещены в настройках iOS.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Открыть настройки уведомлений") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        openURL(url)
                    }
                }
            } else if notifier.enabled, notifier.authorization == .notDetermined {
                Text("Чтобы получать уведомления, разрешите их в iOS.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Разрешить уведомления") {
                    Task { await notifier.requestAuthorizationIfNeeded() }
                }
            }
        } footer: {
            Text("Уведомления приходят о новых записях другого родителя в общем дневнике.")
        }
        .task(id: scenePhase) {
            if scenePhase == .active {
                await notifier.refreshAuthorization()
            }
        }
        if notifier.enabled {
            Section("Виды уведомлений") {
                ForEach(EventKind.allCases, id: \.self) { kind in
                    Toggle(kind.label, isOn: Binding(
                        get: { notifier.kinds.contains(kind) },
                        set: { notifier.setKind(kind, enabled: $0) }
                    ))
                }
            }
            Section {
                PartnerNotificationPreview(kinds: notifier.kinds)
            } header: {
                Text("Пример уведомления")
            } footer: {
                Text("Показ текста на заблокированном экране настраивается в iOS.")
                if notifier.authorization != .denied {
                    Button("Открыть настройки уведомлений") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            openURL(url)
                        }
                    }
                }
            }
        }
    }
}

@MainActor
private struct FeedingReminderSettings: View {
    let reminders: FeedingReminderService
    @Environment(\.openURL) private var openURL
    @State private var editsCustomInterval = false

    var body: some View {
        Section {
            Toggle("Учитывать кормления грудью", isOn: Binding(
                get: { reminders.includesBreastfeeding },
                set: { reminders.setIncludesBreastfeeding($0) }
            ))
            .accessibilityIdentifier("feeding-reminder.includes-breastfeeding")
            Toggle("Показывать интервал на «Сегодня»", isOn: Binding(
                get: { reminders.showsInterval },
                set: { showsInterval in
                    reminders.setShowsInterval(showsInterval)
                    if !showsInterval {
                        editsCustomInterval = false
                    }
                }
            ))
            .disabled(reminders.enabled)
            .accessibilityIdentifier("feeding-reminder.shows-interval")
            if reminders.showsInterval {
                intervalPicker
                if editsCustomInterval {
                    FeedingReminderIntervalInput(intervalMinutes: reminders.intervalMinutes) { minutes in
                        reminders.setIntervalMinutes(minutes)
                        editsCustomInterval = false
                    }
                }
            }
            Toggle("Напоминать о кормлении", isOn: Binding(
                get: { reminders.enabled },
                set: { enabled in
                    reminders.setEnabled(enabled)
                    if !reminders.showsInterval {
                        editsCustomInterval = false
                    }
                }
            ))
            .accessibilityIdentifier("feeding-reminder.enabled")
            if reminders.enabled, reminders.authorization == .denied {
                Button("Открыть настройки уведомлений") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        openURL(url)
                    }
                }
                .accessibilityIdentifier("feeding-reminder.notification-settings")
            }
        } header: {
            Text("Интервал кормления")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(reminders.enabled
                    ? "При включённых напоминаниях интервал всегда виден на «Сегодня» и на Apple Watch."
                    : "Интервал можно показывать на «Сегодня» и на Apple Watch.")
                Text("Без учёта груди отсчёт и напоминания идут от последней бутылочки.")
                Text(statusText)
                    .accessibilityIdentifier("feeding-reminder.status")
                if reminders.enabled {
                    Text(channelText)
                        .accessibilityIdentifier("feeding-reminder.channel")
                    Text(notificationText)
                        .accessibilityIdentifier("feeding-reminder.notification-status")
                }
            }
        }
    }

    private var intervalPicker: some View {
        Picker("Интервал", selection: Binding<Int?>(
            get: { reminders.intervalMinutes },
            set: { minutes in
                editsCustomInterval = minutes == nil
                if let minutes {
                    reminders.setIntervalMinutes(minutes)
                }
            }
        )) {
            ForEach(FeedingReminderService.presets, id: \.self) { minutes in
                Text(FeedingReminderService.intervalLabel(minutes)).tag(Optional(minutes))
            }
            if !FeedingReminderService.presets.contains(reminders.intervalMinutes) {
                Text(FeedingReminderService.intervalLabel(reminders.intervalMinutes))
                    .tag(Optional(reminders.intervalMinutes))
            }
            Text("Свой интервал").tag(nil as Int?)
        }
        .pickerStyle(.menu)
        .accessibilityValue(FeedingReminderService.intervalLabel(reminders.intervalMinutes))
        .accessibilityIdentifier("feeding-reminder.interval")
    }

    private var statusText: String {
        guard reminders.enabled else {
            return String(localized: "Интервал можно показывать без напоминаний на экране блокировки и уведомлений.")
        }

        switch reminders.status {
        case .off:
            return String(localized: "Подготавливаем напоминание.")
        case .noChild:
            return String(localized: "Выберите дневник, чтобы получать напоминания.")
        case .noFeeding:
            return reminders.includesBreastfeeding
                ? String(localized: "Пока нет кормлений, которые учитываются для напоминаний.")
                : String(localized: "Пока нет бутылочек, которые учитываются для напоминаний.")
        case .feedingActive:
            return String(localized: "Напоминание появится после завершения кормления.")
        case .overdue:
            return String(localized: "Интервал после последнего кормления уже прошёл.")
        case let .scheduled(date):
            return String(localized: "Следующее напоминание — \(date.formatted(date: .abbreviated, time: .shortened)).")
        case .unavailable:
            return String(localized: "Не удалось запланировать напоминание.")
        }
    }

    private var channelText: String {
        switch reminders.deliveryChannel {
        case .liveActivity:
            String(localized: "Напоминание появится на экране блокировки.")
        case .notification:
            String(localized: "Напоминание придёт обычным уведомлением.")
        case nil:
            if reminders.liveActivitiesEnabled {
                String(localized: "Экран блокировки: эфиры включены.")
            } else {
                String(localized: "Эфиры на экране блокировки выключены.")
            }
        }
    }

    private var notificationText: String {
        switch reminders.authorization {
        case .notDetermined:
            String(localized: "Для резервного напоминания разрешите уведомления.")
        case .denied:
            String(localized: "Резервные уведомления выключены в настройках iPhone.")
        case .unavailable:
            String(localized: "Не удалось проверить разрешение на уведомления.")
        case .allowed:
            String(localized: "Резервные уведомления разрешены.")
        }
    }
}

@MainActor
private struct FeedingReminderIntervalInput: View {
    let apply: (Int) -> Void
    @State private var intervalMinutes: Int

    init(intervalMinutes: Int, apply: @escaping (Int) -> Void) {
        self.apply = apply
        _intervalMinutes = State(initialValue: intervalMinutes)
    }

    var body: some View {
        FeedingReminderIntervalWheels(intervalMinutes: $intervalMinutes)
            .frame(height: 150)
        Button("Готово") {
            apply(intervalMinutes)
        }
        .accessibilityIdentifier("feeding-reminder.apply-interval")
    }
}

@MainActor
private struct FeedingReminderIntervalWheels: UIViewRepresentable {
    @Binding var intervalMinutes: Int

    func makeUIView(context: Context) -> UIPickerView {
        let picker = UIPickerView()
        picker.dataSource = context.coordinator
        picker.delegate = context.coordinator
        picker.accessibilityIdentifier = "feeding-reminder.wheels"
        return picker
    }

    func updateUIView(_ picker: UIPickerView, context: Context) {
        context.coordinator.intervalMinutes = $intervalMinutes
        context.coordinator.select(intervalMinutes, in: picker)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(intervalMinutes: $intervalMinutes)
    }

    @MainActor
    final class Coordinator: NSObject, UIPickerViewDataSource, UIPickerViewAccessibilityDelegate {
        private static let step = FeedingReminderService.customStep
        private static let range = FeedingReminderService.customRange

        var intervalMinutes: Binding<Int>
        private var minuteBounds: ClosedRange<Int>
        private var displayedInterval: Int?

        init(intervalMinutes: Binding<Int>) {
            self.intervalMinutes = intervalMinutes
            minuteBounds = Self.minuteBounds(for: intervalMinutes.wrappedValue / 60)
        }

        func numberOfComponents(in _: UIPickerView) -> Int {
            2
        }

        func pickerView(_: UIPickerView, numberOfRowsInComponent component: Int) -> Int {
            if component == 0 {
                return Self.range.upperBound / 60 + 1
            }
            return (minuteBounds.upperBound - minuteBounds.lowerBound) / Self.step + 1
        }

        func pickerView(_: UIPickerView, titleForRow row: Int, forComponent component: Int) -> String? {
            component == 0
                ? String(localized: "\(row) ч")
                : String(localized: "\(minute(at: row)) мин")
        }

        func pickerView(_: UIPickerView, accessibilityLabelForComponent component: Int) -> String? {
            component == 0 ? String(localized: "Часы") : String(localized: "Минуты")
        }

        func pickerView(_ pickerView: UIPickerView, didSelectRow row: Int, inComponent component: Int) {
            if component == 0 {
                let bounds = Self.minuteBounds(for: row)
                let remainder = intervalMinutes.wrappedValue % 60
                let minutes = min(max(remainder, bounds.lowerBound), bounds.upperBound)
                intervalMinutes.wrappedValue = row * 60 + minutes
                select(intervalMinutes.wrappedValue, in: pickerView)
            } else {
                let hours = intervalMinutes.wrappedValue / 60
                intervalMinutes.wrappedValue = hours * 60 + minute(at: row)
            }
        }

        func select(_ interval: Int, in picker: UIPickerView) {
            guard interval != displayedInterval else { return }
            displayedInterval = interval
            let hours = interval / 60
            let bounds = Self.minuteBounds(for: hours)
            if bounds != minuteBounds {
                minuteBounds = bounds
                picker.reloadComponent(1)
            }
            let minuteRow = (interval % 60 - bounds.lowerBound) / Self.step
            if picker.selectedRow(inComponent: 0) != hours {
                picker.selectRow(hours, inComponent: 0, animated: false)
            }
            if picker.selectedRow(inComponent: 1) != minuteRow {
                picker.selectRow(minuteRow, inComponent: 1, animated: false)
            }
        }

        private func minute(at row: Int) -> Int {
            minuteBounds.lowerBound + row * Self.step
        }

        private static func minuteBounds(for hours: Int) -> ClosedRange<Int> {
            let base = hours * 60
            return max(0, range.lowerBound - base) ... min(60 - step, range.upperBound - base)
        }
    }
}

private func archiveEraseNotice() -> String {
    String(localized: """
    Локальные медицинские файлы останутся на устройстве. \
    Их удаление можно отдельно подтвердить в настройках дневников.
    """)
}

private func diaryResetMessage(cloudEnabled: Bool, warnsOnReset: Bool) -> String {
    if cloudEnabled {
        if warnsOnReset {
            return String(
                localized: """
                Ваши дневники и их содержимое будут удалены из iCloud для всех участников. Вы выйдете из чужих \
                дневников. После сброса откроется первоначальная настройка.\n\nЕсли включали семейную синхронизацию, \
                сначала удалите копию в настройках здоровья. После удаления дневника сделать это не получится.
                """
            )
        }
        return String(
            localized: """
            Ваши дневники и их содержимое будут удалены из iCloud для всех участников. Вы выйдете из чужих \
            дневников. После сброса откроется первоначальная настройка.
            """
        )
    }
    if warnsOnReset {
        return String(
            localized: """
            Дневники будут удалены с этого iPhone. Для сброса данных в iCloud сначала включите синхронизацию. \
            После сброса откроется первоначальная настройка.\n\nЕсли включали семейную синхронизацию, сначала \
            удалите копию в настройках здоровья. После удаления дневника сделать это не получится.
            """
        )
    }
    return String(
        localized: """
        Дневники будут удалены с этого iPhone. Для сброса данных в iCloud сначала включите синхронизацию. \
        После сброса откроется первоначальная настройка.
        """
    )
}

private func diaryRemovalMessage(name: String, invited: Bool, warnsOnRemoval: Bool) -> String {
    if invited {
        return String(localized: "Дневник «\(name)» останется у владельца и других участников.")
    }
    if warnsOnRemoval {
        return String(
            localized: """
            Дневник «\(name)» и всё его содержимое будут удалены. Участники потеряют доступ.\n\nЕсли включали \
            семейную синхронизацию, сначала удалите копию в настройках здоровья. После удаления дневника сделать \
            это не получится.
            """
        )
    }
    return String(localized: "Дневник «\(name)» и всё его содержимое будут удалены. Участники потеряют доступ.")
}

@MainActor
struct DiaryManagementView: View {
    let store: AppStore
    private var cloudEnabled: Bool {
        store.cloudRequested
    }

    @State private var confirmsReset = false
    @State private var errorMessage: String?
    @State private var archiveJobs: [MedicalArchiveEraseJob] = []
    @State private var archiveJobsFailed = false
    @State private var archiveJobsIdentity: String?

    private var visibleArchiveJobs: [MedicalArchiveEraseJob] {
        guard let identity = store.archiveEraseIdentity, identity == archiveJobsIdentity else { return [] }
        return archiveJobs
    }

    private var visibleArchiveJobsFailure: Bool {
        guard let identity = store.archiveEraseIdentity, identity == archiveJobsIdentity else { return false }
        return archiveJobsFailed
    }

    private var canRemove: Bool {
        store.canChangeCloudMode && cloudEnabled == store.persistence.cloudEnabled
            && store.persistence.cloudStartupError == nil && (!cloudEnabled || store.cloudSharingReady)
    }

    var body: some View {
        let invitedDiaryIDs = Set(store.babies.lazy.map(\.id).filter { store.persistence.isInvitedDiary(id: $0) })
        let warnsOnReset = store.showsHealthSyncSettings && invitedDiaryIDs.count < store.babies.count

        List {
            if store.visibleBabies.count > 1 {
                Section {
                    Picker(
                        "Дневник",
                        selection: Binding(get: { store.selectedID }, set: {
                            if let id = $0 {
                                store.select(id)
                            }
                        })
                    ) {
                        ForEach(store.visibleBabies) { baby in
                            Text(store.diaryExportDisplayName(for: baby.id)).tag(Optional(baby.id))
                        }
                    }
                    .accessibilityIdentifier("diary-picker")
                }
                .disabled(store.diaryRemovalInProgress)
            }
            Section {
                ForEach(store.babies) { baby in
                    DiaryRemovalRow(
                        baby: baby,
                        invited: invitedDiaryIDs.contains(baby.id),
                        showsHealthSyncSettings: store.showsHealthSyncSettings,
                        remove: remove
                    )
                }
            }
            .disabled(!canRemove || store.diaryRemovalInProgress)
            if !visibleArchiveJobs.isEmpty || visibleArchiveJobsFailure {
                Section {
                    if visibleArchiveJobsFailure {
                        Text("Не удалось проверить отложенную очистку.").foregroundStyle(.secondary)
                        Button("Повторить") { Task { await refreshArchiveJobs() } }
                    }
                    ForEach(visibleArchiveJobs) { job in
                        ArchiveEraseRow(job: job, load: store.archiveEraseLabels, erase: eraseArchiveJob)
                    }
                } header: {
                    Text("Оставшиеся медицинские файлы")
                } footer: {
                    Text("Файлы сохранены на этом устройстве. Удаление дневника само по себе их не удаляет.")
                }
                .disabled(store.diaryRemovalInProgress)
            }
            if !store.babies.isEmpty {
                Section {
                    Button("Начать заново", role: .destructive) { confirmsReset = true }
                        .accessibilityIdentifier("diary.reset")
                        // A full reset keeps a visible Cancel button.
                        .alert("Начать заново?", isPresented: $confirmsReset) {
                            Button("Удалить и начать заново", role: .destructive) { remove(.all) }
                                .accessibilityIdentifier("diary.reset.confirm")
                            Button("Отмена", role: .cancel) {}
                        } message: {
                            Text(diaryResetMessage(cloudEnabled: cloudEnabled, warnsOnReset: warnsOnReset)
                                + "\n\n" + archiveEraseNotice())
                        }
                } footer: {
                    VStack(alignment: .leading) {
                        if !canRemove {
                            Text(store.syncStatus)
                        } else if !cloudEnabled {
                            Text("Чтобы сбросить дневники в iCloud, включите синхронизацию и дождитесь её готовности.")
                        }
                        Text("Если файлы связаны с аккаунтом, для отложенной очистки войдите в прежний Apple ID.")
                    }
                }
                .disabled(!canRemove || store.diaryRemovalInProgress)
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if store.diaryRemovalInProgress {
                ProgressView("Обновляем дневники…")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .navigationTitle("Дневники")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(store.diaryRemovalInProgress)
        .interactiveDismissDisabled(store.diaryRemovalInProgress)
        .task(id: store.archiveEraseIdentity) { await refreshArchiveJobs() }
        .alert("Не удалось завершить действие", isPresented: Binding(
            get: { errorMessage != nil },
            set: {
                if !$0 {
                    errorMessage = nil
                }
            }
        )) {
            Button("Понятно", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func remove(_ removal: AppStore.DiaryRemoval) {
        Task {
            do {
                try await store.removeDiaries(removal)
            } catch {
                let detail = error is Persistence.Failure || error is MedicalArchiveEraseError
                    ? error.localizedDescription
                    : String(localized: "Проверьте подключение к iCloud и повторите действие.")
                if case .all = removal {
                    errorMessage = String(localized: "Часть дневников уже могла быть удалена. \(detail)")
                } else {
                    errorMessage = detail
                }
            }
            await refreshArchiveJobs()
        }
    }

    private func refreshArchiveJobs() async {
        let identity = store.archiveEraseIdentity
        do {
            let jobs = try await store.pendingArchiveEraseJobs()
            guard identity == store.archiveEraseIdentity else { return }
            archiveJobs = jobs
            archiveJobsIdentity = identity
            archiveJobsFailed = false
        } catch {
            guard identity == store.archiveEraseIdentity else { return }
            archiveJobs = []
            archiveJobsIdentity = identity
            archiveJobsFailed = true
        }
    }

    private func eraseArchiveJob(_ job: MedicalArchiveEraseJob) {
        Task {
            do {
                try await store.erasePendingArchiveJob(job)
            } catch {
                errorMessage = error is MedicalArchiveEraseError ? error.localizedDescription
                    : String(localized: "Не удалось удалить локальные медицинские файлы. Повторите попытку.")
            }
            await refreshArchiveJobs()
        }
    }
}

@MainActor
private struct ArchiveEraseRow: View {
    let job: MedicalArchiveEraseJob
    let load: (MedicalArchiveEraseJob) async throws -> [String]
    let erase: (MedicalArchiveEraseJob) -> Void
    @State private var confirmsErase = false
    @State private var labels: [String]?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            LabeledContent("Локальных записей", value: "\(job.entries.count)")
            if let labels {
                ForEach(Array(labels.enumerated()), id: \.offset) { entry in
                    Text(verbatim: entry.element).foregroundStyle(.secondary)
                }
            } else if failed {
                Text("Не удалось проверить отмеченные файлы.").foregroundStyle(.secondary)
                Button("Повторить") { Task { await refresh() } }
            } else {
                ProgressView()
            }
            Button("Удалить отмеченные файлы", role: .destructive) { confirmsErase = true }
                .disabled(labels == nil)
                .accessibilityIdentifier("diary.archive.erase.\(job.id.uuidString)")
                .alert("Удалить отмеченные файлы?", isPresented: $confirmsErase) {
                    Button("Отмена", role: .cancel) {}
                    Button("Удалить", role: .destructive) { erase(job) }
                } message: {
                    Text("""
                    Будут удалены только локальные файлы, отмеченные во время попытки удаления дневника. \
                    Сам дневник мог сохраниться. \
                    Новые документы и внешние копии не затрагиваются. Действие нельзя отменить.
                    """)
                }
        }
        .privacySensitive()
        .task(id: job.id) { await refresh() }
    }

    private func refresh() async {
        do {
            labels = try await load(job)
            failed = false
        } catch {
            labels = nil
            failed = true
        }
    }
}

@MainActor
private struct DiaryRemovalRow: View {
    let baby: Baby
    let invited: Bool
    let showsHealthSyncSettings: Bool
    let remove: (AppStore.DiaryRemoval) -> Void
    @State private var confirmsRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(baby.name).font(AppDesign.Typography.itemTitle)
            if baby.birthDateConfirmed {
                Text(baby.birthDate.formatted(date: .abbreviated, time: .omitted))
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(AppDesign.Palette.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                confirmsRemoval = true
            } label: {
                Label(
                    invited ? "Выйти" : "Удалить",
                    systemImage: invited ? "rectangle.portrait.and.arrow.right" : "trash"
                )
            }
            .tint(AppDesign.Palette.error)
            .accessibilityIdentifier("diary.remove")
        }
        .confirmationDialog(
            invited ? "Выйти из дневника?" : "Удалить дневник?",
            isPresented: $confirmsRemoval,
            titleVisibility: .visible
        ) {
            Button(invited ? "Выйти" : "Удалить", role: .destructive) {
                remove(.one(baby.id, invited: invited))
            }
            .accessibilityIdentifier("diary.remove.confirm")
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(diaryRemovalMessage(
                name: baby.name, invited: invited, warnsOnRemoval: showsHealthSyncSettings
            ) + "\n\n" + archiveEraseNotice())
        }
    }
}

@MainActor
private struct FamilyProfileEditor: View {
    @Environment(\.dismiss) private var dismiss
    let store: AppStore
    let member: FamilyMember
    @State private var babyID: UUID
    @State private var name: String
    @State private var role: ParentRole
    @State private var errorMessage: String?

    init(store: AppStore, baby: Baby, member: FamilyMember) {
        self.store = store
        self.member = member
        _babyID = State(initialValue: baby.id)
        let profile = baby.parentProfiles[member.id]
        let fallbackName = member.hasCustomName ? member.name : ""
        _name = State(initialValue: profile?.name ?? fallbackName)
        _role = State(initialValue: profile?.role ?? member.parentRole ?? .parent)
    }

    var body: some View {
        Form {
            Section {
                TextField("Имя", text: $name)
                    .textContentType(.givenName)
                    .textInputAutocapitalization(.words)
                    .accessibilityIdentifier("family.profile.name")
                Picker("Роль", selection: $role) {
                    ForEach(ParentRole.allCases, id: \.self) { role in Text(role.label).tag(role) }
                }
                .accessibilityIdentifier("family.profile.role")
            } footer: {
                Text(store.isSharedDiary
                    ? "Имя и роль видны участникам семейного дневника."
                    : "Имя и роль будут видны в ваших записях.")
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(AppDesign.Palette.error)
            }
            Button("Сохранить") {
                do {
                    try store.saveFamilyProfile(babyID: babyID, memberID: member.id, name: name, role: role)
                    dismiss()
                } catch {
                    errorMessage = String(localized: "Не удалось сохранить имя и роль. Попробуйте снова.")
                }
            }
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("family.profile.save")
        }
        .navigationTitle("Имя и роль")
        .navigationBarTitleDisplayMode(.inline)
    }
}
