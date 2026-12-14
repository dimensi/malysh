import SwiftUI

@MainActor
struct DiaryAutoExportView: View {
    let store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var diaryID: UUID
    @State private var generation: UUID
    @State private var binding: DiaryAutoExportBinding?
    @State private var profile: DiaryAutoExportProfile?
    @State private var history: [DiaryAutoExportAttempt] = []
    @State private var loadedRevision: UUID?
    @State private var verifying = false
    @State private var loadError: String?
    @State private var loadRetry = 0
    @State private var address = ""
    @State private var token = ""
    @State private var removesToken = false
    @State private var period: DiaryExportPeriod = .yesterday
    @State private var job: Job?
    @State private var confirmation: DiaryAutoExportProfile?
    @State private var deletion: DiaryAutoExportProfile?
    @State private var showsUpgrade = false
    @State private var message: String?
    @State private var confirmsLocalStop = false
    @State private var confirmsLocalRemoval = false

    private enum Action {
        case save(String, DiaryAutoExportTokenChange, DiaryExportPeriod)
        case test(UUID)
        case enable(Bool, UUID)
        case remove(UUID)
        case send(UUID, UUID)
        case retry(UUID, UUID)
        case revokeLocal, removeLocal

        var requiresPro: Bool {
            switch self {
            case .enable(false, _), .remove, .revokeLocal, .removeLocal: false
            default: true
            }
        }

        var isRedacted: Bool {
            switch self {
            case .revokeLocal, .removeLocal: true
            default: false
            }
        }

        var recordsAttempt: Bool {
            switch self {
            case .test, .send, .retry: true
            default: false
            }
        }
    }

    private func offlineSettings(reason: String) -> some View {
        Form {
            Section {
                Text(reason)
                if hasAccess {
                    Button("Проверить доступ снова") { loadRetry += 1 }
                        .disabled(job != nil)
                }
            } footer: {
                Text("Пока доступ не подтверждён, получатель, токен и журнал не отображаются.")
            }
            Section("На этом устройстве") {
                Button("Отключить автоэкспорт", role: .destructive) { confirmsLocalStop = true }
                    .disabled(job != nil)
                    .alert("Отключить автоэкспорт?", isPresented: $confirmsLocalStop) {
                        Button("Отключить", role: .destructive) { begin(.revokeLocal) }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text(
                            "Если для выбранного дневника была настроена отправка, она будет отключена на этом устройстве."
                        )
                    }
                Button("Удалить настройку", role: .destructive) { confirmsLocalRemoval = true }
                    .disabled(job != nil)
                    .alert("Удалить настройку автоэкспорта?", isPresented: $confirmsLocalRemoval) {
                        Button("Удалить", role: .destructive) { begin(.removeLocal) }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text(
                            "Адрес, токен и журнал выбранного дневника будут удалены с этого устройства, если они сохранены."
                        )
                    }
            }
            if let message {
                Text(message).font(AppDesign.Typography.detail)
            }
        }
        .navigationTitle("Автоэкспорт")
        .navigationBarTitleDisplayMode(.inline)
    }

    private struct Job: Identifiable {
        let id = UUID()
        let binding: DiaryAutoExportBinding?
        let revision: UUID
        let action: Action
    }

    private struct LoadRequest: Equatable {
        let revision: UUID
        let phase: ScenePhase
        let hasAccess: Bool
        let retry: Int
    }

    private var loadRequest: LoadRequest {
        LoadRequest(revision: store.autoExportAccessRevision, phase: scenePhase, hasAccess: hasAccess, retry: loadRetry)
    }

    private var pro: MalyshPro {
        .shared
    }

    private var service: DiaryAutoExport {
        DiaryAutoExportRuntime.shared.service
    }

    private var hasAccess: Bool {
        store.canExportDiary(diaryID, generation: generation)
    }

    private var diaryName: String {
        store.diaryExportDisplayName(for: diaryID)
    }

    private var canEdit: Bool {
        pro.access.allowsAutomation && job == nil
    }

    private var draftMatches: Bool {
        guard let profile else { return false }
        return profile.url.absoluteString == address && profile.period == period && token.isEmpty && !removesToken
    }

    init(store: AppStore, diaryID: UUID, generation: UUID) {
        self.store = store
        _diaryID = State(initialValue: diaryID)
        _generation = State(initialValue: generation)
    }

    var body: some View {
        let load = loadRequest
        let job = job?.revision == load.revision ? job : nil
        Group {
            if !hasAccess {
                offlineSettings(reason: "Дневник недоступен.")
            } else if let loadError, loadedRevision == load.revision {
                offlineSettings(reason: loadError)
            } else if verifying || loadedRevision != load.revision || scenePhase == .background {
                ProgressView("Проверяем доступ…")
            } else if profile == nil, pro.access == .locked || pro.access == .revoked {
                MalyshProPaywall(pro: pro)
            } else if profile == nil, pro.access == .checking {
                ProgressView("Проверяем доступ…")
            } else {
                settings
                    .navigationTitle("Автоэкспорт")
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task(id: load) {
            await reload(load)
        }
        .task(id: scenePhase) {
            if scenePhase == .active, hasAccess {
                await pro.refreshAccess()
            }
        }
        .task(id: job?.id) {
            if let job {
                await perform(job)
            }
        }
        .onChange(of: pro.access) {
            if pro.access.allowsAutomation {
                showsUpgrade = false
            } else {
                if job?.action.requiresPro == true {
                    self.job = nil
                }
                token = ""
                confirmation = nil
            }
        }
        .sheet(isPresented: $showsUpgrade) {
            NavigationStack { MalyshProPaywall(pro: pro) }
        }
    }

    private var settings: some View {
        Form {
            Section("Дневник") {
                Text(diaryName)
                if let profile {
                    Text("Код профиля: \(String(profile.id.uuidString.prefix(8)))")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
                if pro.access == .regional {
                    Text("Автовыгрузка доступна в вашем регионе без покупки.").foregroundStyle(.secondary)
                } else if !pro.access.allowsAutomation {
                    Text("Отправка недоступна. Сохранённый профиль можно отключить или удалить.")
                    if pro.access != .checking {
                        Button("Открыть Малыш Про") { showsUpgrade = true }
                    }
                }
            }
            receiver
            if let profile {
                delivery(profile)
                log(profile)
            }
            if job != nil {
                ProgressView("Выполняем действие…")
            }
            if let message {
                Text(message).font(AppDesign.Typography.detail)
            }
            Section("Команды iOS") {
                Text("""
                Создайте автоматизацию «Время суток», например на 08:00. Добавьте действие выгрузки дневника, \
                выберите этот профиль и период «Вчера». Можно указать другой готовый период вместо периода по умолчанию.
                """)
                Text("""
                iOS не гарантирует точное время запуска. Если защищённые данные недоступны, \
                например после перезапуска до первого разблокирования, выгрузка не выполнится.
                """)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func delivery(_ profile: DiaryAutoExportProfile) -> some View {
        Section("Отправка") {
            Text(profile.isEnabled ? "Отправка разрешена" : "Отправка не разрешена")
                .font(.headline)
            if pro.access.allowsAutomation {
                Button("Проверить соединение") { begin(.test(profile.revision)) }
                    .disabled(!canEdit || !draftMatches)
                    .accessibilityIdentifier("diary.auto.test")
                Text("Проверка отправляет вымышленные записи, а не данные ребёнка.")
                    .foregroundStyle(.secondary)
            }
            if profile.isEnabled {
                Button("Отключить отправку", role: .destructive) {
                    begin(.enable(false, profile.revision))
                }
                if pro.access.allowsAutomation {
                    Button("Отправить сейчас") { begin(.send(profile.id, profile.revision)) }
                        .disabled(!canEdit || !draftMatches)
                        .accessibilityIdentifier("diary.auto.send")
                    Text("Дневник «\(diaryName)» → \(profile.url.absoluteString). Период: \(profile.period.label).")
                        .foregroundStyle(.secondary)
                }
            } else if pro.access.allowsAutomation {
                Text("""
                Дневник «\(diaryName)»: на \(profile.url.absoluteString) будут уходить чувствительные данные — \
                время и детали кормлений, сна и подгузников, характеристики стула и измерения. \
                Получатель самостоятельно хранит и обрабатывает данные.
                """)
                Text("""
                Период по умолчанию — «\(profile.period.label)»; \
                в «Командах» можно выбрать другой готовый период.
                """)
                Button("Разрешить отправку данных") { confirmation = profile }
                    .disabled(!canEdit || !draftMatches || !profile.hasSuccessfulTest)
                    .accessibilityIdentifier("diary.auto.consent")
                    .confirmationDialog("Разрешить отправку данных?", isPresented: Binding(
                        get: { confirmation != nil }, set: {
                            if !$0 {
                                confirmation = nil
                            }
                        }
                    ), titleVisibility: .visible, presenting: confirmation) { saved in
                        Button("Разрешить") {
                            guard draftMatches, self.profile == saved else { return }
                            begin(.enable(true, saved.revision))
                        }
                        Button("Отмена", role: .cancel) {}
                    } message: { saved in
                        Text(
                            "Дневник «\(diaryName)» → \(saved.url.absoluteString). Период по умолчанию: \(saved.period.label)."
                        )
                    }
                if !profile.hasSuccessfulTest {
                    Text("Сначала успешно проверьте соединение.").foregroundStyle(.secondary)
                }
            }
            Button("Удалить настройку", role: .destructive) { deletion = profile }
                .alert("Удалить настройку автовыгрузки?", isPresented: Binding(
                    get: { deletion != nil }, set: {
                        if !$0 {
                            deletion = nil
                        }
                    }
                ), presenting: deletion) { saved in
                    Button("Удалить", role: .destructive) { begin(.remove(saved.revision)) }
                    Button("Отмена", role: .cancel) {}
                } message: { _ in
                    Text(
                        "Адрес, токен и журнал будут удалены с этого устройства. Уже отправленные данные останутся у получателя."
                    )
                }
        }
    }

    private func log(_ profile: DiaryAutoExportProfile) -> some View {
        Section("Последние попытки") {
            if history.isEmpty {
                Text("Попыток пока нет.").foregroundStyle(.secondary)
            }
            ForEach(history) { attempt in
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(attempt.attemptedAt.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                    Text(sourceLabel(attempt.source))
                    if let range = attempt.range, attempt.source != .test {
                        let zone = TimeZone(identifier: range.timeZone) ?? .gmt
                        let style = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: zone)
                        Text(
                            "\(range.start.formatted(style)) — \(range.endExclusive.addingTimeInterval(-1).formatted(style)) (\(range.timeZone))"
                        )
                    }
                    if let events = attempt.eventCount, let measurements = attempt.measurementCount {
                        Text("Записей ухода: \(events). Измерений: \(measurements).")
                    }
                    Text(attempt.failure?.localizedDescription ?? "Успешно")
                    if let status = attempt.httpStatus {
                        Text("HTTP \(status)")
                    }
                    if attempt.failure != nil, attempt.range != nil, attempt.source != .test {
                        Text("При повторе отчёт за те же даты будет сформирован заново из текущих записей.")
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                        Button("Повторить за тот же период") { begin(.retry(attempt.id, profile.revision)) }
                            .disabled(!canEdit || !draftMatches || !profile.isEnabled)
                    }
                }
            }
        }
    }

    private func sourceLabel(_ source: DiaryAutoExportSource) -> String {
        switch source {
        case .test: "Проверка соединения"
        case .manual: "Ручная отправка"
        case .shortcut: "Команды iOS"
        case .retry: "Повтор"
        }
    }

    private var receiver: some View {
        Section("Получатель") {
            if pro.access.allowsAutomation {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text("Адрес HTTPS").accessibilityHidden(true)
                    TextField("https://…", text: $address, axis: .vertical)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Адрес HTTPS")
                        .accessibilityIdentifier("diary.auto.address")
                        .disabled(job != nil)
                }
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    SecureField("Токен", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(job != nil || removesToken)
                    Text(profile?.hasToken == true ? "Токен сохранён. Здесь можно его заменить." : "Необязательно.")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
                if profile?.hasToken == true {
                    Toggle("Удалить сохранённый токен", isOn: $removesToken)
                        .disabled(job != nil)
                }
                Picker("Период по умолчанию", selection: $period) {
                    ForEach(DiaryExportPeriod.allCases.filter { $0 != .custom }) { value in
                        Text(value.label).tag(value)
                    }
                }
                .disabled(job != nil)
                Button("Сохранить получателя") {
                    let change: DiaryAutoExportTokenChange = removesToken ? .remove : token
                        .isEmpty ? .keep : .replace(token)
                    begin(.save(address, change, period))
                }
                .disabled(!canEdit || draftMatches || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("diary.auto.save")
            }
            if let profile {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text("Сохранённый адрес").font(AppDesign.Typography.detail).foregroundStyle(.secondary)
                    Text(profile.url.absoluteString)
                        .textSelection(.enabled)
                        .accessibilityLabel(Text("Сохранённый адрес: \(profile.url.absoluteString)"))
                }
                if !pro.access.allowsAutomation {
                    Text("Период по умолчанию: \(profile.period.label)")
                } else if !draftMatches {
                    Text(
                        "Изменения не сохранены. До сохранения действует прежняя настройка; проверка и отправка с черновиком недоступны."
                    )
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func reload(_ request: LoadRequest) async {
        guard !Task.isCancelled, request == loadRequest else { return }
        if loadedRevision != request.revision || !request.hasAccess {
            clearSensitiveState()
            loadedRevision = nil
        }
        guard request.phase == .active, request.hasAccess, job == nil else { return }
        verifying = true
        loadError = nil
        do {
            let current = try await DiaryAutoExportRuntime.shared.binding(for: diaryID)
            try check(request)
            let saved = try await service.profile(for: current)
            try check(request)
            let attempts = try await service.history(for: current)
            try check(request)
            let resetDraft = binding != current || draftMatches
            binding = current
            history = attempts
            apply(saved, resetDraft: resetDraft)
        } catch {
            guard (try? check(request)) != nil else { return }
            clearSensitiveState()
            loadError = failureMessage(error)
        }
        loadedRevision = request.revision
        verifying = false
    }

    private func clearSensitiveState() {
        binding = nil
        apply(nil, resetDraft: true)
        history = []
        verifying = false
        loadError = nil
        job = nil
        confirmation = nil
        deletion = nil
        showsUpgrade = false
        message = nil
        confirmsLocalStop = false
        confirmsLocalRemoval = false
    }

    private func begin(_ action: Action) {
        let revision = store.autoExportAccessRevision
        if action.isRedacted {
            guard job == nil, !hasAccess || loadedRevision == revision && loadError != nil else { return }
        } else {
            guard hasAccess, loadedRevision == revision, binding != nil, !action.requiresPro || canEdit else { return }
        }
        message = nil
        job = Job(binding: binding, revision: revision, action: action)
    }

    private func perform(_ job: Job) async {
        defer {
            if self.job?.id == job.id {
                self.job = nil
            }
        }
        do {
            try check(job)
            if job.action.isRedacted {
                try await performRedacted(job)
                return
            }
            guard let current = job.binding else { return }
            try await run(job, for: current)
            try check(job)
            try await refresh(current, job: job)
        } catch {
            guard (try? check(job)) != nil else { return }
            message = failureMessage(error)
            let failure = error as? DiaryAutoExportError
            if let current = job.binding, failure != .cancelled,
               failure == .profileChanged || job.action.recordsAttempt
            {
                try? await refresh(current, job: job)
            }
        }
    }

    private func verifySave(_ job: Job, binding: DiaryAutoExportBinding) async throws {
        let access = await pro.refreshAccess()
        try check(job)
        guard access.allowsAutomation, pro.access.allowsAutomation else { throw DiaryAutoExportError.notEntitled }
        let current = try await DiaryAutoExportRuntime.shared.binding(for: diaryID)
        try check(job)
        guard current == binding else { throw DiaryAutoExportError.diaryUnavailable }
        guard pro.access.allowsAutomation else { throw DiaryAutoExportError.notEntitled }
    }

    private func performRedacted(_ job: Job) async throws {
        switch job.action {
        case .revokeLocal:
            try await service.revokeLocalConsent(diaryID: diaryID)
            try check(job)
            message = "Автоэкспорт на этом устройстве отключён."
        case .removeLocal:
            try await service.removeLocalProfile(diaryID: diaryID)
            try check(job)
            message = "Настройка автоэкспорта на этом устройстве удалена."
        default:
            break
        }
    }

    private func run(_ job: Job, for current: DiaryAutoExportBinding) async throws {
        switch job.action {
        case let .save(address, token, period):
            try await verifySave(job, binding: current)
            let saved = try await service.save(for: current, url: address, token: token, period: period)
            try check(job)
            apply(saved, resetDraft: true)
        case let .test(revision):
            _ = try await service.testConnection(for: current, revision: revision)
        case let .enable(enabled, revision):
            _ = try await service.setEnabled(enabled, for: current, revision: revision)
        case let .remove(revision):
            try await service.remove(for: current, revision: revision)
            try check(job)
            apply(nil, resetDraft: true)
        case let .send(id, revision):
            _ = try await service.send(for: current, profileID: id, expectedRevision: revision, source: .manual)
        case let .retry(id, revision):
            _ = try await service.retry(id, for: current, revision: revision)
        case .revokeLocal, .removeLocal:
            break
        }
    }

    private func refresh(_ current: DiaryAutoExportBinding, job: Job) async throws {
        let saved = try await service.profile(for: current)
        try check(job)
        let attempts = try await service.history(for: current)
        try check(job)
        history = attempts
        apply(saved, resetDraft: draftMatches)
    }

    private func apply(_ saved: DiaryAutoExportProfile?, resetDraft: Bool) {
        profile = saved
        if resetDraft {
            address = saved?.url.absoluteString ?? ""
            token = ""
            removesToken = false
            period = saved?.period ?? .yesterday
        }
    }

    private func check(_ job: Job) throws {
        try Task.checkCancellation()
        guard self.job?.id == job.id, job.revision == store.autoExportAccessRevision,
              hasAccess || job.action.isRedacted else { throw CancellationError() }
    }

    private func check(_ request: LoadRequest) throws {
        try Task.checkCancellation()
        guard request == loadRequest else { throw CancellationError() }
    }

    private func failureMessage(_ error: any Error) -> String {
        (error as? DiaryAutoExportError)?.localizedDescription ?? "Не удалось выполнить действие. Попробуйте снова."
    }
}
