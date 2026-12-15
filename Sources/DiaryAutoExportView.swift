import SwiftUI

@MainActor
private enum DiaryAutoExportPendingSaves {
    static var jobs: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]

    static func wait(for diaryID: UUID) async {
        while !Task.isCancelled, let entry = jobs[diaryID] {
            await entry.task.value
        }
    }
}

@MainActor
struct DiaryAutoExportView: View {
    let store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var diaryID: UUID
    @State private var generation: UUID
    @State private var binding: DiaryAutoExportBinding?
    @State private var profile: DiaryAutoExportProfile?
    @State private var history: [DiaryAutoExportAttempt] = []
    @State private var stateRevision: UUID?
    @State private var loadedRevision: UUID?
    @State private var hasLocalProfile: Bool?
    @State private var loadError: String?
    @State private var loadRetry = 0
    @State private var address = ""
    @State private var method: DiaryHTTPMethod = .post
    @State private var periodSelection = DiaryExportPeriodSelection()
    @State private var headers: [Header] = []
    @State private var savedHeaders: [String: String] = [:]
    @FocusState private var field: Field?
    @State private var job: Job?
    @State private var jobTask: Task<Void, Never>?
    @State private var pendingAction: Action?
    @State private var deletion: DiaryAutoExportProfile?
    @State private var showsUpgrade = false
    @State private var showsGuide = false
    @State private var feedback: (Location, String)?
    @State private var confirmsLocalStop = false
    @State private var confirmsLocalRemoval = false

    private struct Header: Identifiable {
        let id = UUID()
        var name = ""
        var value = ""
        var prefix = ""
    }

    private enum Field: Hashable {
        case address, headerName(UUID), headerValue(UUID)
    }

    private enum Location: Equatable {
        case receiver, test, toggle, delivery, fullDelivery, stop, removal
        case retry(UUID)
    }

    private enum Action {
        case save, test
        case enable(Bool, UUID)
        case remove(UUID)
        case send(UUID, UUID, DiaryExportRange)
        case sendAll(UUID, UUID)
        case retry(UUID, UUID)
        case revokeLocal, removeLocal

        var location: Location {
            switch self {
            case .save: .receiver
            case .test: .test
            case .enable: .toggle
            case .revokeLocal: .stop
            case .send: .delivery
            case .sendAll: .fullDelivery
            case let .retry(id, _): .retry(id)
            case .remove, .removeLocal: .removal
            }
        }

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
            case .test, .send, .sendAll, .retry: true
            default: false
            }
        }
    }

    @ViewBuilder
    private var localControls: some View {
        Section("На этом устройстве") {
            Button("Отключить автоэкспорт", role: .destructive) { confirmsLocalStop = true }
                .accessibilityIdentifier("diary.auto.stop")
                .disabled(job != nil)
                .alert("Отключить автоэкспорт?", isPresented: $confirmsLocalStop) {
                    Button("Отключить", role: .destructive) { begin(.revokeLocal) }
                    Button("Отмена", role: .cancel) {}
                } message: {
                    Text(
                        "Если для выбранного дневника была настроена отправка, она будет отключена на этом устройстве."
                    )
                }
            actionStatus(.stop, progress: "Отключаем…")
        }
        Section {
            Button("Удалить настройку", role: .destructive) { confirmsLocalRemoval = true }
                .accessibilityIdentifier("diary.auto.remove")
                .disabled(job != nil)
                .alert("Удалить настройку автоэкспорта?", isPresented: $confirmsLocalRemoval) {
                    Button("Удалить", role: .destructive) { begin(.removeLocal) }
                    Button("Отмена", role: .cancel) {}
                } message: {
                    Text(
                        "Адрес, токен, заголовки и журнал будут удалены с этого устройства, если они сохранены."
                    )
                }
            actionStatus(.removal, progress: "Удаляем настройку…")
        }
    }

    private struct Job: Identifiable {
        let id = UUID()
        let binding: DiaryAutoExportBinding?
        let revision: UUID
        let action: Action
    }

    private struct LoadRequest: Equatable {
        let revision: UUID
        let isBackground: Bool
        let hasAccess: Bool
        let allowsAutomation: Bool
        let retry: Int
    }

    private var loadRequest: LoadRequest {
        LoadRequest(
            revision: store.autoExportAccessRevision, isBackground: scenePhase == .background, hasAccess: hasAccess,
            allowsAutomation: pro.access.allowsAutomation, retry: loadRetry
        )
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

    private var canEdit: Bool {
        pro.access.allowsAutomation && job == nil
    }

    private var draftMatches: Bool {
        guard let profile else { return false }

        return isSavedAddress && profile.method == method && draftHeaders == savedHeaders
    }

    private var draftHeaders: [String: String]? {
        guard !hasDuplicateHeaders, !hasIncompleteHeaders else { return nil }

        return Dictionary(uniqueKeysWithValues: zip(headerNames, headers.map(\.value)))
    }

    private var fieldsDisabled: Bool {
        pendingAction?.location == .test || job != nil && job?.action.location != .receiver
    }

    private var canSaveDraft: Bool {
        !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draftHeaders != nil
    }

    private var headerNames: [String] {
        headers.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private var hasDuplicateHeaders: Bool {
        Set(headerNames.map { $0.lowercased() }).count != headerNames.count
    }

    private var hasIncompleteHeaders: Bool {
        zip(headerNames, headers).contains { name, header in
            let value = header.value.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty || value.isEmpty
                || (!header.prefix.isEmpty && value.lowercased() == header.prefix.lowercased())
                || (name.lowercased() == "authorization" && ["bearer", "basic"].contains(value.lowercased()))
        }
    }

    private var isSavedAddress: Bool {
        profile?.url.absoluteString == address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var destinationAddress: Binding<String> {
        Binding(get: { address }, set: { new in
            let destination = new.trimmingCharacters(in: .whitespacesAndNewlines)
            if destination != address.trimmingCharacters(in: .whitespacesAndNewlines) {
                headers = destination == profile?.url.absoluteString ? editableRows(savedHeaders) : []
            }
            address = new
        })
    }

    init(store: AppStore, diaryID: UUID, generation: UUID) {
        self.store = store
        _diaryID = State(initialValue: diaryID)
        _generation = State(initialValue: generation)
    }

    var body: some View {
        let load = loadRequest
        Form {
            if load.allowsAutomation {
                DiaryPeriodExportView(
                    store: store, diaryID: diaryID, generation: generation, selection: $periodSelection
                )
            } else {
                Section {
                    lockedRow("Отчёт за период", id: "diary.export.periods")
                }
            }
            automation(load)
            Button("Как настроить отправку в «Командах»") { showsGuide = true }
                .accessibilityIdentifier("diary.auto.guide")
        }
        .navigationTitle("Расширенный экспорт")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: load) {
            await reload(load)
        }
        .onChange(of: field) { previous, _ in
            if previous != nil {
                begin(.save)
            }
        }
        .onSubmit { begin(.save) }
        .onDisappear {
            pendingAction = nil
            if job?.action.location != .receiver {
                jobTask?.cancel()
            }
            begin(.save)
        }
        .onChange(of: load.allowsAutomation) { _, allowsAutomation in
            if allowsAutomation {
                showsUpgrade = false
            }
            clearSensitiveState()
        }
        .onChange(of: load.hasAccess) { _, hasAccess in
            if !hasAccess {
                clearSensitiveState()
            }
        }
        .fullScreenCover(isPresented: $showsUpgrade) {
            NavigationStack { MalyshProPaywall(pro: pro, isPresentedModally: true) }
        }
        .sheet(isPresented: $showsGuide) {
            DiaryAutomationGuide()
        }
    }

    @ViewBuilder
    private func automation(_ load: LoadRequest) -> some View {
        if !load.allowsAutomation {
            Section("Автоэкспорт") {
                lockedRow("Сервер", id: "diary.auto.locked.server")
                lockedRow("Отправка", id: "diary.auto.locked.delivery")
            }
            Section {
                lockedRow("Журнал отправок", id: "diary.auto.locked.log")
            }
            localControlsOrRemovalStatus
        } else if !load.hasAccess || (loadedRevision == load.revision && loadError != nil) {
            Section("Автоэкспорт") {
                Text(load.hasAccess ? (loadError ?? "") : "Дневник недоступен.")
                if load.hasAccess {
                    Button("Проверить доступ снова") { loadRetry += 1 }
                        .disabled(job != nil)
                }
            }
            localControlsOrRemovalStatus
        } else if loadedRevision == load.revision, !load.isBackground {
            automationSettings
        }
    }

    @ViewBuilder
    private var automationSettings: some View {
        receiver
        headerEditor
        receiverActions
        if let profile, profile.hasSuccessfulTest {
            Section {
                Toggle("Автоэкспорт", isOn: Binding(
                    get: { profile.isEnabled },
                    set: { begin(.enable($0, profile.revision)) }
                ))
                .disabled(!canEdit || (!draftMatches && !profile.isEnabled))
                .accessibilityIdentifier("diary.auto.enabled")
                actionStatus(.toggle, progress: "Обновляем настройку…")
                if profile.isEnabled {
                    let name = store.diaryExportDisplayName(for: diaryID)
                    Text("В „Командах“: \(name) · \(String(profile.id.uuidString.prefix(8)))")
                        .font(AppDesign.Typography.note)
                        .foregroundStyle(.secondary)
                }
            }
            if profile.isEnabled {
                delivery(profile)
            }
        }
        if let profile {
            log(profile)
        }
        if profile != nil || feedback?.0 == .removal || job?.action.location == .removal {
            removal
        }
    }

    @ViewBuilder
    private var localControlsOrRemovalStatus: some View {
        if stateRevision == store.autoExportAccessRevision {
            if hasLocalProfile == true {
                localControls
            } else if hasLocalProfile == false, feedback?.0 == .removal {
                Section {
                    actionStatus(.removal, progress: "Удаляем настройку…")
                }
            }
        }
    }

    private func lockedRow(_ title: LocalizedStringKey, id: String) -> some View {
        Button { showsUpgrade = true } label: {
            Label(title, systemImage: "lock")
        }
        .accessibilityHint("Требуется Малыш Про")
        .accessibilityIdentifier(id)
    }

    private func delivery(_ profile: DiaryAutoExportProfile) -> some View {
        let range = periodSelection.range(at: .now)
        let periodLabel = if periodSelection.period == .custom, let range {
            rangeLabel(range)
        } else {
            periodSelection.period.label
        }

        return Section("Отправка") {
            Button {
                guard let range = periodSelection.range(at: .now) else { return }
                begin(.send(profile.id, profile.revision, range))
            } label: {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text("Отправить сейчас")
                    Text(periodLabel)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(Color.secondary)
                }
            }
            .disabled(!canEdit || !draftMatches || range == nil)
            .accessibilityIdentifier("diary.auto.send")

            Button("Выгрузить весь дневник") { begin(.sendAll(profile.id, profile.revision)) }
                .disabled(!canEdit || !draftMatches)
                .accessibilityIdentifier("diary.auto.sendAll")
            Text("Все записи и замеры без фотографий и заметок")
                .font(AppDesign.Typography.detail)
                .foregroundStyle(.secondary)
            actionStatus(.delivery, progress: "Отправляем за период…")
            actionStatus(.fullDelivery, progress: "Выгружаем весь дневник…")
        }
    }

    private var removal: some View {
        Section {
            if let profile {
                Button("Удалить настройку", role: .destructive) { deletion = profile }
                    .accessibilityIdentifier("diary.auto.remove")
                    .disabled(job != nil)
                    .alert("Удалить настройку автоэкспорта?", isPresented: Binding(
                        get: { deletion != nil }, set: {
                            if !$0 {
                                deletion = nil
                            }
                        }
                    ), presenting: deletion) { saved in
                        Button("Удалить", role: .destructive) { begin(.remove(saved.revision)) }
                            .disabled(job != nil)
                        Button("Отмена", role: .cancel) {}
                    } message: { _ in
                        Text(
                            "Адрес, токен, заголовки и журнал будут удалены. Уже отправленные данные останутся у получателя."
                        )
                    }
            }
            actionStatus(.removal, progress: "Удаляем настройку…")
        }
    }

    private func log(_ profile: DiaryAutoExportProfile) -> some View {
        Section {
            DisclosureGroup("Последние попытки") {
                if history.isEmpty {
                    Text("Попыток пока нет.").foregroundStyle(.secondary)
                }
                ForEach(history) { attempt in
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text(attempt.attemptedAt.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                        Text(sourceLabel(attempt.source))
                        if let range = attempt.range, attempt.source != .test {
                            Text(rangeLabel(range))
                        }
                        if let events = attempt.eventCount, let measurements = attempt.measurementCount {
                            Text("Записей ухода: \(events). Измерений: \(measurements).")
                        }
                        Text(attempt.failure?.localizedDescription ?? "Успешно")
                        if let status = attempt.httpStatus {
                            Text("HTTP \(status)")
                        }
                        if attempt.failure != nil, let range = attempt.range, attempt.source != .test {
                            let isFullDiary = range.start == .distantPast
                            Text(isFullDiary ? "Повтор использует текущие записи дневника." :
                                "Повтор использует текущие записи за тот же период.")
                                .font(AppDesign.Typography.detail)
                                .foregroundStyle(.secondary)
                            Button(isFullDiary ? "Повторить выгрузку" : "Повторить за тот же период") {
                                begin(.retry(attempt.id, profile.revision))
                            }
                            .disabled(!canEdit || !draftMatches || !profile.isEnabled)
                            actionStatus(.retry(attempt.id), progress: "Повторяем отправку…")
                        }
                    }
                }
            }
        }
    }

    private func rangeLabel(_ range: DiaryExportRange) -> String {
        if range.start == .distantPast {
            return "Весь дневник"
        }
        let zone = TimeZone(identifier: range.timeZone) ?? .gmt
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone

        let isCalendarRange = calendar.startOfDay(for: range.start) == range.start
            && calendar.startOfDay(for: range.endExclusive) == range.endExclusive
        let style = Date.FormatStyle(date: .abbreviated, time: isCalendarRange ? .omitted : .shortened, timeZone: zone)
        let end = isCalendarRange ? range.endExclusive.addingTimeInterval(-1) : range.endExclusive

        return "\(range.start.formatted(style)) — \(end.formatted(style)) (\(range.timeZone))"
    }

    @ViewBuilder
    private func actionStatus(_ location: Location, progress: LocalizedStringKey) -> some View {
        if job?.action.location == location {
            ProgressView(progress)
            if job?.action.recordsAttempt == true {
                Button("Отменить запрос", role: .cancel) {
                    jobTask?.cancel()
                    feedback = (location, "Запрос остановлен на этом устройстве.")
                }
                .buttonStyle(.borderless)
                .disabled(jobTask?.isCancelled == true)
                .accessibilityIdentifier("diary.auto.cancel")
            }
        } else if let (source, message) = feedback, source == location {
            Text(message)
                .font(AppDesign.Typography.detail)
                .foregroundStyle(.secondary)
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
        Section {
            Picker("Метод HTTP", selection: $method) {
                ForEach(DiaryHTTPMethod.allCases, id: \.self) { value in
                    Text(value.rawValue.uppercased()).tag(value)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("diary.auto.method")
            .disabled(fieldsDisabled)
            .onChange(of: method) { _, _ in begin(.save) }
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text("Адрес HTTPS").accessibilityHidden(true)
                TextField("Адрес HTTPS", text: destinationAddress, prompt: Text("https://…"))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Адрес HTTPS")
                    .accessibilityIdentifier("diary.auto.address")
                    .focused($field, equals: .address)
                    .disabled(fieldsDisabled)
            }
            if profile != nil, !isSavedAddress {
                Text("При смене адреса сохранённые заголовки не переносятся. Введите новые при необходимости.")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Автоэкспорт")
        }
    }

    private var receiverActions: some View {
        Section {
            Button("Проверить соединение") { begin(.test) }
                .disabled(fieldsDisabled || !canSaveDraft)
                .accessibilityIdentifier("diary.auto.test")
            if pendingAction?.location == .test || job?.action.location == .test {
                ProgressView("Проверяем соединение…")
                Button("Отменить запрос", role: .cancel) {
                    if job?.action.location == .test {
                        jobTask?.cancel()
                    } else {
                        pendingAction = nil
                    }
                    feedback = (.test, "Запрос остановлен на этом устройстве.")
                }
                .buttonStyle(.borderless)
                .disabled(jobTask?.isCancelled == true)
                .accessibilityIdentifier("diary.auto.cancel")
            } else if let (source, message) = feedback, source == .test || source == .receiver {
                Text(message)
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            } else if draftMatches, profile?.hasSuccessfulTest == true {
                let success = history.first { $0.source == .test && $0.failure == nil }
                let message = success?.httpStatus.map { "Соединение проверено · HTTP \($0)" } ?? "Соединение проверено"
                Label(message, systemImage: "checkmark.circle")
                    .font(AppDesign.Typography.detail)
            }
        } footer: {
            Text("Проверка отправляет только вымышленные записи.")
        }
    }

    private var headerEditor: some View {
        Section("HTTP-заголовки") {
            ForEach($headers) { header in
                headerFields(header)
            }
            if hasDuplicateHeaders {
                Text("Имена заголовков не должны повторяться.").foregroundStyle(.secondary)
            }
            Menu("Добавить заголовок") {
                Button("Bearer") { addHeader(name: "Authorization", prefix: "Bearer") }
                Button("Basic") { addHeader(name: "Authorization", prefix: "Basic") }
                Button("X-API-Key") { addHeader(name: "X-API-Key") }
                Button("Свой заголовок") { addHeader() }
            }
            .accessibilityIdentifier("diary.auto.headers.add")
            .disabled(fieldsDisabled)
        }
    }

    private func headerFields(_ header: Binding<Header>) -> some View {
        let id = header.wrappedValue.id

        return VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            TextField("Имя заголовка", text: header.name)
                .focused($field, equals: .headerName(id))
                .accessibilityIdentifier("diary.auto.headers.name")
            TextField("Значение заголовка", text: header.value)
                .focused($field, equals: .headerValue(id))
                .accessibilityIdentifier("diary.auto.headers.value")
            Button("Удалить заголовок", role: .destructive) {
                headers.removeAll { $0.id == id }
                begin(.save)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("diary.auto.headers.remove")
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .disabled(fieldsDisabled)
    }

    private func addHeader(name: String = "", prefix: String = "") {
        headers.append(Header(name: name, value: prefix.isEmpty ? "" : "\(prefix) ", prefix: prefix))
    }

    private func reload(_ request: LoadRequest) async {
        guard !Task.isCancelled, request == loadRequest else { return }
        if stateRevision != request.revision {
            clearSensitiveState()
            stateRevision = request.revision
        }
        if request.isBackground || job == nil, hasLocalProfile != false {
            loadedRevision = nil
        }
        guard !request.isBackground, job == nil else { return }
        loadError = nil
        do {
            await DiaryAutoExportPendingSaves.wait(for: diaryID)
            try check(request)
            let exists = try await service.hasLocalProfile(for: diaryID)
            try check(request)
            hasLocalProfile = exists
            guard exists, request.hasAccess, request.allowsAutomation else {
                if !exists, profile != nil {
                    binding = nil
                    history = []
                    apply(nil, headers: [:], resetDraft: true)
                }
                loadedRevision = request.revision
                return
            }
            let current = try await DiaryAutoExportRuntime.shared.binding(for: diaryID)
            try check(request)
            let saved = try await service.profile(for: current)
            try check(request)
            guard let saved else {
                loadError = "Локальная настройка больше не связана с этим дневником."
                loadedRevision = request.revision
                return
            }
            let credentials = try await service.editableHeaders(for: current, revision: saved.revision)
            try check(request)
            let attempts = try await service.history(for: current)
            try check(request)
            let resetDraft = binding != current || profile?.revision != saved.revision
            binding = current
            history = attempts
            apply(saved, headers: credentials, resetDraft: resetDraft)
        } catch {
            guard (try? check(request)) != nil else { return }
            loadError = failureMessage(error)
        }
        loadedRevision = request.revision
    }

    private func clearSensitiveState() {
        binding = nil
        apply(nil, headers: [:], resetDraft: true)
        history = []
        loadedRevision = nil
        hasLocalProfile = nil
        loadError = nil
        cancelJob()
        deletion = nil
        feedback = nil
        confirmsLocalStop = false
        confirmsLocalRemoval = false
    }

    private func begin(_ action: Action) {
        let revision = store.autoExportAccessRevision
        if action.isRedacted {
            guard job == nil,
                  !pro.access.allowsAutomation || !hasAccess || loadedRevision == revision && loadError != nil
            else { return }
        } else {
            guard hasAccess, loadedRevision == revision, loadError == nil, scenePhase != .background,
                  !action.requiresPro || pro.access.allowsAutomation else { return }
        }
        if action.location == .receiver || action.location == .test {
            guard canSaveDraft else { return }
            if job?.action.location == .receiver {
                if pendingAction?.location != .test {
                    pendingAction = action
                }
                return
            }
        }
        guard job == nil else { return }
        if action.location == .receiver, draftMatches {
            return
        }
        if action.location == .test, !draftMatches {
            begin(.save)
            pendingAction = .test
            return
        }
        feedback = nil
        start(Job(binding: binding, revision: revision, action: action))
    }

    private func start(_ next: Job) {
        job = next
        let task = Task { await perform(next) }
        jobTask = task
        if next.action.location == .receiver {
            DiaryAutoExportPendingSaves.jobs[diaryID] = (next.id, task)
        }
    }

    private func cancelJob() {
        jobTask?.cancel()
        jobTask = nil
        job = nil
        pendingAction = nil
    }

    private func perform(_ job: Job) async {
        defer {
            finish(job)
            if DiaryAutoExportPendingSaves.jobs[diaryID]?.id == job.id {
                DiaryAutoExportPendingSaves.jobs[diaryID] = nil
            }
        }
        do {
            try check(job)
            if job.action.isRedacted {
                try await performRedacted(job)
                return
            }
            let current: DiaryAutoExportBinding? = if job.action.location == .receiver {
                try await verifySave(job)
            } else {
                job.binding
            }
            guard let current else { return }
            try await run(job, for: current)
            try check(job)
            binding = current
            try await refresh(current, job: job)
        } catch {
            guard (try? check(job)) != nil else { return }
            if pendingAction?.location == .test {
                pendingAction = nil
            }
            feedback = (job.action.location, failureMessage(error))
            let failure = error as? DiaryAutoExportError
            if failure == .profileChanged {
                loadedRevision = nil
            } else if let current = binding, failure != .cancelled, job.action.recordsAttempt {
                try? await refresh(current, job: job)
            }
        }
    }

    private func finish(_ job: Job) {
        guard self.job?.id == job.id else { return }
        self.job = nil
        jobTask = nil
        let next = pendingAction
        pendingAction = nil
        if let next {
            begin(next)
        }
        if loadedRevision != job.revision, scenePhase != .background {
            loadRetry += 1
        }
    }

    private func verifySave(_ job: Job) async throws -> DiaryAutoExportBinding {
        let access = await pro.sessionAccess()
        try check(job)
        guard access.allowsAutomation, pro.access.allowsAutomation else { throw DiaryAutoExportError.notEntitled }
        let current = try await DiaryAutoExportRuntime.shared.binding(for: diaryID)
        try check(job)
        if let binding = job.binding, current != binding {
            throw DiaryAutoExportError.diaryUnavailable
        }
        guard pro.access.allowsAutomation else { throw DiaryAutoExportError.notEntitled }

        return current
    }

    private func performRedacted(_ job: Job) async throws {
        switch job.action {
        case .revokeLocal:
            try await service.revokeLocalConsent(diaryID: diaryID)
            try check(job)
            feedback = (.stop, "Автоэкспорт на этом устройстве отключён.")
        case .removeLocal:
            try await service.removeLocalProfile(diaryID: diaryID)
            try check(job)
            hasLocalProfile = false
            if loadError != nil {
                loadedRevision = nil
            }
            feedback = (.removal, "Настройка автоэкспорта на этом устройстве удалена.")
        default:
            break
        }
    }

    private func run(_ job: Job, for current: DiaryAutoExportBinding) async throws {
        switch job.action {
        case .save:
            try await saveDraft(job, for: current)
        case .test:
            guard let profile else { return }
            let attempt = try await service.testConnection(for: current, revision: profile.revision)
            try check(job)
            if let failure = attempt.failure {
                feedback = (.test, failureMessage(failure))
            }
        case let .enable(enabled, revision):
            let updated = try await service.setEnabled(enabled, for: current, revision: revision)
            try check(job)
            profile = updated
        case let .remove(revision):
            try await service.remove(for: current, revision: revision)
            try check(job)
            hasLocalProfile = false
            apply(nil, headers: [:], resetDraft: true)
            feedback = (.removal, "Настройка удалена.")
        case let .send(id, revision, range):
            let attempt = try await service.sendRange(
                for: current, profileID: id, expectedRevision: revision, range: range
            )
            try check(job)
            report(attempt, for: job, success: "Данные за период отправлены.")
        case let .sendAll(id, revision):
            let attempt = try await service.sendAll(for: current, profileID: id, expectedRevision: revision)
            try check(job)
            report(attempt, for: job, success: "Весь дневник отправлен.")
        case let .retry(id, revision):
            let attempt = try await service.retry(id, for: current, revision: revision)
            try check(job)
            report(attempt, for: job, success: "Данные отправлены.")
        case .revokeLocal, .removeLocal:
            break
        }
    }

    private func saveDraft(_ job: Job, for current: DiaryAutoExportBinding) async throws {
        guard let draftHeaders, canSaveDraft else { return }
        let keepsHeaders = draftHeaders == savedHeaders && isSavedAddress
        let saved = try await service.save(
            for: current, url: address, token: keepsHeaders ? .keep : .remove,
            period: profile?.period ?? .yesterday, method: method, headers: keepsHeaders ? nil : draftHeaders
        )
        try check(job)
        hasLocalProfile = true
        apply(saved, headers: draftHeaders, resetDraft: false)
    }

    private func report(_ attempt: DiaryAutoExportAttempt, for job: Job, success: String) {
        let message = attempt.failure.map { failureMessage($0) } ?? success
        feedback = (job.action.location, message)
    }

    private func refresh(_ current: DiaryAutoExportBinding, job: Job) async throws {
        let saved = try await service.profile(for: current)
        try check(job)
        let attempts = try await service.history(for: current)
        try check(job)
        guard saved?.revision == profile?.revision else { throw DiaryAutoExportError.profileChanged }
        history = attempts
        profile = saved
    }

    private func apply(_ saved: DiaryAutoExportProfile?, headers credentials: [String: String], resetDraft: Bool) {
        profile = saved
        savedHeaders = credentials
        if resetDraft {
            address = saved?.url.absoluteString ?? ""
            headers = editableRows(credentials)
            method = saved?.method ?? .post
        }
    }

    private func editableRows(_ credentials: [String: String]) -> [Header] {
        credentials.keys.sorted().map { Header(name: $0, value: credentials[$0, default: ""]) }
    }

    private func check(_ job: Job) throws {
        try Task.checkCancellation()
        guard self.job?.id == job.id, job.revision == store.autoExportAccessRevision,
              hasAccess || job.action.isRedacted,
              !job.action.requiresPro || pro.access.allowsAutomation else { throw CancellationError() }
    }

    private func check(_ request: LoadRequest) throws {
        try Task.checkCancellation()
        guard request == loadRequest else { throw CancellationError() }
    }

    private func failureMessage(_ error: any Error) -> String {
        if (error as? DiaryAutoExportError) == .payloadTooLarge {
            return "Выгрузка слишком большая (HTTP 413). Проверьте лимит размера запроса на сервере."
        }
        if (error as? DiaryAutoExportError) == .profileChanged {
            return "Настройка автоэкспорта изменилась или была удалена."
        }

        return (error as? DiaryAutoExportError)?.localizedDescription ?? "Не удалось выполнить действие. Попробуйте снова."
    }
}
