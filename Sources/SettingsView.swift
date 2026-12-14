import CloudKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct SettingsView: View {
    @Bindable var store: AppStore
    private var cloudEnabled: Bool {
        store.cloudRequested
    }

    var inviteOnOpen = false
    @State private var invitedOnOpen = false
    @State private var confirmsCleanup = false
    @State private var redundantEventCount = 0
    @State private var cleanupError: String?
    @State private var exportDocument: DiaryExportDocument?
    @State private var preparingExport = false
    @State private var presentsExport = false
    @State private var exportError: String?
    @State private var presentsImport = false
    @State private var importURL: URL?
    @State private var importPreview: DiarySnapshot?
    @State private var importing = false
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Дневники") {
                    if store.visibleBabies.count > 1 {
                        Picker(
                            "Дневник",
                            selection: Binding(get: { store.selectedID }, set: {
                                if let id = $0 {
                                    store.select(id)
                                }
                            })
                        ) {
                            ForEach(store.visibleBabies) { baby in Text(baby.name).tag(Optional(baby.id)) }
                        }
                        .accessibilityIdentifier("diary-picker")
                    }
                    NavigationLink("Управление дневниками") {
                        DiaryManagementView(store: store)
                    }
                    .accessibilityIdentifier("diary.manage")
                    Button {
                        guard let diaryID = store.baby?.id else { return }
                        exportDiary(id: diaryID)
                    } label: {
                        HStack {
                            Label("Экспортировать дневник", systemImage: "square.and.arrow.up")
                            Spacer()
                            if preparingExport {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(store.baby == nil || preparingExport || presentsExport || store.cloudSwitchInProgress)
                    .accessibilityIdentifier("diary.export")
                    Button {
                        presentsImport = true
                    } label: {
                        HStack {
                            Label("Импортировать дневник", systemImage: "square.and.arrow.down")
                            Spacer()
                            if importURL != nil || importing {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(!store.canChangeCloudMode || presentsImport || importURL != nil
                        || importPreview != nil || importing || preparingExport || presentsExport)
                    .accessibilityIdentifier("diary.import")
                }
                familySection
                if store.family != nil {
                    PartnerEventSettings(notifier: store.partnerEventNotifier)
                }
                FeedingReminderSettings(reminders: store.feedingReminders)
                Section {
                    Toggle("Копировать фото других участников в «Фото»", isOn: Binding(
                        get: { store.photoGallery.autoSaveReceived },
                        set: { enabled in Task { await store.photoGallery.setAutoSaveReceived(enabled) } }
                    ))
                    .accessibilityIdentifier("photo.autoSave")
                } header: { Text("Фотографии") } footer: {
                    Text("Снимки с камеры «Малыша» всегда сохраняются в «Фото».")
                }
                Section {
                    if inviteOnOpen, !store.persistence.cloudEnabled {
                        Text("Чтобы вести дневник вместе, включите iCloud.")
                    }
                    Toggle("Синхронизация через iCloud", isOn: Binding(
                        get: { cloudEnabled },
                        set: { store.requestCloud($0) }
                    ))
                    .disabled(!store.canChangeCloudMode || preparingExport)
                    .accessibilityIdentifier("cloud-toggle")
                    if store.cloudSwitchInProgress {
                        ProgressView(cloudEnabled ? "Подключаем iCloud" : "Отключаем iCloud")
                    } else {
                        Text(store.syncStatus).font(.subheadline).foregroundStyle(.secondary)
                        if store.canRetryCloud {
                            Button("Попробовать снова") {
                                Task { await store.retryRestoration() }
                            }
                            .disabled(!store.canChangeCloudMode || preparingExport)
                            .accessibilityIdentifier("cloud.retry")
                        }
                    }
                } header: { Text("iCloud") } footer: {
                    if store.showsHealthSyncSettings {
                        Text(
                            "iCloud синхронизирует дневник между устройствами. Для «Здоровья» синхронизация настраивается отдельно."
                        )
                    } else {
                        Text(
                            "iCloud синхронизирует дневник между устройствами. Данные «Здоровья» остаются на этом iPhone."
                        )
                    }
                }
                Section("Здоровье") {
                    NavigationLink("Здоровье") {
                        HealthSettingsView(store: store)
                    }
                    .accessibilityIdentifier("health.settings")
                }
                Section("О приложении") {
                    if let supportURL = URL(string: "https://malysh.dimensi.dev/support"),
                       let privacyURL = URL(string: "https://malysh.dimensi.dev/privacy")
                    {
                        Link("Поддержка", destination: supportURL)
                        Link("Политика конфиденциальности", destination: privacyURL)
                    }
                }
            }
            .navigationTitle("Настройки")
            .fileExporter(
                isPresented: $presentsExport,
                document: exportDocument,
                contentTypes: [.json],
                defaultFilename: "Дневник Малыша.json"
            ) { result in
                exportDocument = nil
                if case let .failure(error) = result {
                    let underlyingError = error as NSError
                    if underlyingError.domain != NSCocoaErrorDomain || underlyingError.code != NSUserCancelledError {
                        exportError = "Не удалось сохранить файл. Попробуйте экспортировать дневник снова."
                    }
                }
            } onCancellation: {
                exportDocument = nil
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
                        importError = "Не удалось выбрать файл дневника."
                    }
                }
            }
            .task(id: importURL) {
                if let importURL {
                    await readImportPreview(from: importURL)
                }
            }
            .alert("Импортировать дневник?", isPresented: Binding(
                get: { importPreview != nil },
                set: {
                    if !$0 {
                        importPreview = nil
                    }
                }
            ), presenting: importPreview) { snapshot in
                Button("Создать копию") { importDiary(snapshot) }
                    .disabled(!store.canChangeCloudMode)
                Button("Отмена", role: .cancel) {}
            } message: { snapshot in
                Text(importSummary(for: snapshot))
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
                            cleanupError = "Не удалось удалить лишний профиль. Попробуйте снова."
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
                    ShareSheet(
                        share: share,
                        container: CKContainer(identifier: Persistence.containerIdentifier),
                        onStopSharing: { share in
                            store.clearStoppedSharingFromSettings()
                            store.revokePartnerRoster(share: share)
                        }
                    ) { error in
                        store.errorMessage = CloudFailure.message(for: error)
                    }
                }
            }
        }
    }

    private func exportDiary(id: UUID) {
        preparingExport = true
        Task {
            defer { preparingExport = false }
            do {
                exportDocument = try await store.photoGallery.withExclusiveAccess {
                    try await store.persistence.exportDiary(id: id)
                }
                presentsExport = true
            } catch {
                exportError = "Не удалось прочитать дневник. Проверьте, что он доступен, и попробуйте снова."
            }
        }
    }

    private func readImportPreview(from url: URL) async {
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
            importPreview = snapshot
        } catch where Task.isCancelled {
            return
        } catch {
            importError = (error as? LocalizedError)?.errorDescription
                ?? "Не удалось прочитать JSON-файл. Выберите файл экспорта дневника."
        }
    }

    private func importSummary(for snapshot: DiarySnapshot) -> String {
        var summary = "«\(snapshot.baby.name)» · События: \(snapshot.events.count.formatted())"
            + " · Замеры: \(snapshot.measurements.count.formatted())."
        let timers = snapshot.activeTimerKinds
        switch timers {
        case [.sleep]:
            summary += "\nТаймер сна продолжит отсчёт."
        case [.breast]:
            summary += "\nТаймер кормления продолжит отсчёт."
        case [.sleep, .breast]:
            summary += "\nТаймеры сна и кормления продолжат отсчёт."
        default:
            break
        }
        summary += "\nБудет создан личный дневник без фото и данных «Здоровья»."
        if store.persistence.cloudEnabled {
            summary += " Копия синхронизируется через iCloud."
        }

        return summary
    }

    private func importDiary(_ snapshot: DiarySnapshot) {
        guard !importing, store.canChangeCloudMode else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                try await store.importDiary(snapshot)
            } catch {
                importError = (error as? LocalizedError)?.errorDescription
                    ?? "Не удалось создать копию дневника. Попробуйте снова."
            }
        }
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
                        systemImage: isShared ? "person.2.fill" : "iphone"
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
        let hasName = !member.name.isEmpty && member.name != member.role
            && !["Вы", "Другой родитель"].contains(member.name)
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

    @AppStorage("health.separateTab") private var separateTab = false
    @AppStorage("health.showToday") private var showToday = true

    var body: some View {
        Form {
            Section {
                Toggle("Отдельная вкладка «Здоровье»", isOn: $separateTab)
                    .accessibilityIdentifier("health.separateTab")
                Toggle("Показывать здоровье на экране «Сегодня»", isOn: $showToday)
            }
            Section {
                NavigationLink("Напоминания") {
                    HealthReminderSettingsView()
                }
                NavigationLink("Возрастной календарь") {
                    HealthHomeSourcesView(store: store.health, baby: store.baby)
                }
            }
            Section {
                NavigationLink("Резервная копия здоровья") {
                    HealthBackupView(store: store.health)
                }
                .disabled(store.baby == nil)
                if store.showsHealthSyncSettings {
                    NavigationLink {
                        HealthSyncView(store: store)
                            .id(store.healthSyncRevision)
                    } label: {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                            Text("Семейная синхронизация")
                            if store.healthSync.connected || store.healthSync.hasConflict {
                                Text(store.healthSync.status)
                                    .font(AppDesign.Typography.detail)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Настройки здоровья")
    }
}

@MainActor
private struct PartnerEventSettings: View {
    let notifier: PartnerEventNotifier
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Section {
            Toggle("События партнёра", isOn: Binding(
                get: { notifier.enabled },
                set: { enabled in
                    notifier.setEnabled(enabled)
                    if enabled {
                        Task { await notifier.requestAuthorizationIfNeeded() }
                    }
                }
            ))
            if notifier.enabled {
                ForEach(EventKind.allCases, id: \.self) { kind in
                    Toggle(kind.label, isOn: Binding(
                        get: { notifier.kinds.contains(kind) },
                        set: { notifier.setKind(kind, enabled: $0) }
                    ))
                }
                Toggle("Показывать детали", isOn: Binding(
                    get: { notifier.showDetails },
                    set: { notifier.setShowDetails($0) }
                ))
                if notifier.authorization == .denied {
                    Button("Открыть настройки уведомлений") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            openURL(url)
                        }
                    }
                } else if notifier.authorization == .notDetermined {
                    Button("Разрешить уведомления") {
                        Task { await notifier.requestAuthorizationIfNeeded() }
                    }
                }
            }
        } footer: {
            Text(notifier.authorization == .denied
                ? "Уведомления запрещены в настройках iOS."
                : "Виды событий и текст уведомлений настраиваются отдельно на каждом iPhone.")
        }
        .task(id: scenePhase) {
            if scenePhase == .active {
                await notifier.refreshAuthorization()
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
            return "Интервал можно показывать без напоминаний на экране блокировки и уведомлений."
        }

        switch reminders.status {
        case .off:
            return "Подготавливаем напоминание."
        case .noChild:
            return "Выберите дневник, чтобы получать напоминания."
        case .noFeeding:
            return "Напоминание появится после первого кормления."
        case .feedingActive:
            return "Напоминание появится после завершения кормления."
        case .overdue:
            return "Интервал после последнего кормления уже прошёл."
        case let .scheduled(date):
            return "Следующее напоминание — \(date.formatted(date: .abbreviated, time: .shortened))."
        case .unavailable:
            return "Не удалось запланировать напоминание."
        }
    }

    private var channelText: String {
        switch reminders.deliveryChannel {
        case .liveActivity:
            "Напоминание появится на экране блокировки."
        case .notification:
            "Напоминание придёт обычным уведомлением."
        case nil:
            reminders.liveActivitiesEnabled
                ? "Экран блокировки: эфиры включены."
                : "Эфиры на экране блокировки выключены."
        }
    }

    private var notificationText: String {
        switch reminders.authorization {
        case .notDetermined:
            "Для резервного напоминания разрешите уведомления."
        case .denied:
            "Резервные уведомления выключены в настройках iPhone."
        case .unavailable:
            "Не удалось проверить разрешение на уведомления."
        case .allowed:
            "Резервные уведомления разрешены."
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
            component == 0 ? "\(row) ч" : "\(minute(at: row)) мин"
        }

        func pickerView(_: UIPickerView, accessibilityLabelForComponent component: Int) -> String? {
            component == 0 ? "Часы" : "Минуты"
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

private let diaryRemovalHealthWarning = """
\n\nЕсли включали семейную синхронизацию, сначала удалите копию в настройках здоровья. \
После удаления дневника сделать это не получится.
"""

@MainActor
private struct DiaryManagementView: View {
    let store: AppStore
    private var cloudEnabled: Bool {
        store.cloudRequested
    }

    @State private var confirmsReset = false
    @State private var errorMessage: String?

    private var canRemove: Bool {
        store.canChangeCloudMode && cloudEnabled == store.persistence.cloudEnabled
            && store.persistence.cloudStartupError == nil && (!cloudEnabled || store.cloudSharingReady)
    }

    var body: some View {
        let invitedDiaryIDs = Set(store.babies.lazy.map(\.id).filter { store.persistence.isInvitedDiary(id: $0) })
        let warnsOnReset = store.showsHealthSyncSettings && invitedDiaryIDs.count < store.babies.count

        List {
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
            Section {
                Button("Начать заново", role: .destructive) { confirmsReset = true }
                    .accessibilityIdentifier("diary.reset")
                    // A full reset keeps a visible Cancel button.
                    .alert("Начать заново?", isPresented: $confirmsReset) {
                        Button("Удалить и начать заново", role: .destructive) { remove(.all) }
                            .accessibilityIdentifier("diary.reset.confirm")
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        let message = cloudEnabled
                            ? "Ваши дневники и их содержимое будут удалены из iCloud для всех участников. "
                            + "Вы выйдете из чужих дневников. После сброса откроется первоначальная настройка."
                            : "Дневники будут удалены с этого iPhone. Для сброса данных в iCloud сначала включите "
                            + "синхронизацию. После сброса откроется первоначальная настройка."
                        Text(message + (warnsOnReset ? diaryRemovalHealthWarning : ""))
                    }
            } footer: {
                if !canRemove {
                    Text(store.syncStatus)
                } else if !cloudEnabled {
                    Text("Чтобы сбросить дневники в iCloud, включите синхронизацию и дождитесь её готовности.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .disabled(!canRemove || store.diaryRemovalInProgress)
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
                let detail = error is Persistence.Failure
                    ? error.localizedDescription : "Проверьте подключение к iCloud и повторите действие."
                if case .all = removal {
                    errorMessage = "Часть дневников уже могла быть удалена. " + detail
                } else {
                    errorMessage = detail
                }
            }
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
            Text(invited
                ? "Дневник «\(baby.name)» останется у владельца и других участников."
                : "Дневник «\(baby.name)» и всё его содержимое будут удалены. Участники потеряют доступ."
                + (showsHealthSyncSettings ? diaryRemovalHealthWarning : ""))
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
        let fallbackName = member.name == member.role || ["Вы", "Другой родитель"].contains(member.name) ? "" : member
            .name
        _name = State(initialValue: profile?.name ?? fallbackName)
        _role = State(initialValue: profile?.role ?? ParentRole.allCases.first { $0.label == member.role } ?? .parent)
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
                    errorMessage = "Не удалось сохранить имя и роль. Попробуйте снова."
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
