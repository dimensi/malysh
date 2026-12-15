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
    @State private var stateRevision: UUID?
    @State private var loadedRevision: UUID?
    @State private var hasLocalProfile: Bool?
    @State private var loadError: String?
    @State private var loadRetry = 0
    @State private var address = ""
    @State private var method: DiaryHTTPMethod = .post
    @State private var replacesHeaders = false
    @State private var headers: [Header] = []
    @State private var period: DiaryExportPeriod = .yesterday
    @State private var minimumIntervalHours = 0
    @State private var job: Job?
    @State private var confirmation: DiaryAutoExportProfile?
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
        var showsValue = false
    }

    private enum Location: Equatable {
        case receiver, test, consent, delivery, stop, removal
        case retry(UUID)
    }

    private enum Action {
        case save(String, DiaryAutoExportTokenChange, DiaryExportPeriod, DiaryHTTPMethod, [String: String]?, Int)
        case test(UUID)
        case enable(Bool, UUID)
        case remove(UUID)
        case send(UUID, UUID)
        case retry(UUID, UUID)
        case revokeLocal, removeLocal

        var location: Location {
            switch self {
            case .save: .receiver
            case .test: .test
            case .enable(true, _): .consent
            case .enable(false, _), .revokeLocal: .stop
            case .send: .delivery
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
            case .test, .send, .retry: true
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

    private var diaryName: String {
        store.diaryExportDisplayName(for: diaryID)
    }

    private var canEdit: Bool {
        pro.access.allowsAutomation && job == nil
    }

    private var draftMatches: Bool {
        guard let profile else { return false }

        return isSavedAddress && profile.period == period && profile.method == method
            && profile.minimumIntervalHours == minimumIntervalHours && !replacesHeaders && headers.isEmpty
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
            if new.trimmingCharacters(in: .whitespacesAndNewlines) != address
                .trimmingCharacters(in: .whitespacesAndNewlines)
            {
                resetSecrets()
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
        let job: Job? = if let job, job.revision == load.revision, !job.action.requiresPro || load.allowsAutomation {
            job
        } else {
            nil
        }
        Form {
            if load.allowsAutomation {
                DiaryPeriodExportView(store: store, diaryID: diaryID, generation: generation)
            } else {
                Section {
                    lockedRow("Отчёт за период", id: "diary.export.periods")
                }
            }
            automation(load)
        }
        .navigationTitle("Расширенный экспорт")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: load) {
            await reload(load)
        }
        .task(id: job?.id) {
            if let job {
                await perform(job)
            }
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
                lockedRow("Период и отправка", id: "diary.auto.locked.delivery")
            }
            schedule(nil, locked: true)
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
            schedule(nil)
            localControlsOrRemovalStatus
        } else if loadedRevision != load.revision || load.isBackground {
            schedule(nil)
        } else {
            automationSettings
        }
    }

    @ViewBuilder
    private var automationSettings: some View {
        receiver
        headerEditor
        schedule(profile, editable: true)
        receiverActions
        if let profile {
            if profile.isEnabled {
                delivery(profile)
            } else {
                actionStatus(.stop, progress: "Отключаем…")
                if draftMatches, profile.hasSuccessfulTest {
                    consent(profile)
                }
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
        Section("Отправка") {
            Label("Отправка разрешена", systemImage: "checkmark.circle")
            exportDestination(profile)
            Button("Отправить сейчас") { begin(.send(profile.id, profile.revision)) }
                .disabled(!canEdit || !draftMatches)
                .accessibilityIdentifier("diary.auto.send")
            actionStatus(.delivery, progress: "Отправляем…")
            Button("Отключить отправку", role: .destructive) {
                begin(.enable(false, profile.revision))
            }
            .accessibilityIdentifier("diary.auto.stop")
            actionStatus(.stop, progress: "Отключаем…")
        }
    }

    private func exportDestination(_ profile: DiaryAutoExportProfile) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(profile.url.absoluteString)
                .textSelection(.enabled)
            Text("Период по умолчанию: \(profile.period.label)")
        }
        .font(AppDesign.Typography.detail)
        .foregroundStyle(.secondary)
    }

    private func consent(_ profile: DiaryAutoExportProfile) -> some View {
        Section("Согласие на отправку") {
            exportDestination(profile)
            Text("""
            Будут отправляться данные ребёнка: кормления, сон, подгузники, характеристики стула и измерения. \
            Получатель сам хранит и обрабатывает эти данные.
            """)
            Button("Разрешить отправку данных") { confirmation = profile }
                .disabled(!canEdit)
                .accessibilityIdentifier("diary.auto.consent")
                .confirmationDialog("Разрешить будущие отправки?", isPresented: Binding(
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
                    Text("""
                    Будущие отправки из дневника «\(diaryName)» на \(saved.url.absoluteString) включают данные ребёнка: \
                    кормления, сон, подгузники, характеристики стула и измерения. \
                    Период по умолчанию: \(saved.period.label).
                    """)
                }
            actionStatus(.consent, progress: "Подтверждаем…")
        }
    }

    private func schedule(
        _ profile: DiaryAutoExportProfile?, locked: Bool = false, editable: Bool = false
    ) -> some View {
        Section {
            if locked {
                lockedRow("Настроить расписание", id: "diary.auto.locked.schedule")
            }
            if editable {
                Picker("Отправлять", selection: $minimumIntervalHours) {
                    ForEach(DiaryAutoExportProfile.supportedMinimumIntervalHours, id: \.self) { hours in
                        if hours == 0 {
                            Text("При каждом запуске").tag(hours)
                        } else {
                            Text("Не чаще раза в \(hours) ч").tag(hours)
                        }
                    }
                }
                .pickerStyle(.menu)
                .disabled(job != nil)
            }
            if let profile {
                Text("Код профиля: \(String(profile.id.uuidString.prefix(8)))")
            }
            Button("Как настроить") { showsGuide = true }
                .accessibilityIdentifier("diary.auto.guide")
        } header: {
            Text("Расписание")
        } footer: {
            Text(
                "Время запуска задают «Команды». Интервал только ограничивает отправку при их запуске и сам её не запускает."
            )
        }
    }

    private var removal: some View {
        Section {
            if let profile {
                Button("Удалить настройку", role: .destructive) { deletion = profile }
                    .accessibilityIdentifier("diary.auto.remove")
                    .alert("Удалить настройку автоэкспорта?", isPresented: Binding(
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
                        if attempt.failure != nil, attempt.range != nil, attempt.source != .test {
                            Text("Повтор использует текущие записи за тот же период.")
                                .font(AppDesign.Typography.detail)
                                .foregroundStyle(.secondary)
                            Button("Повторить за тот же период") { begin(.retry(attempt.id, profile.revision)) }
                                .disabled(!canEdit || !draftMatches || !profile.isEnabled)
                            actionStatus(.retry(attempt.id), progress: "Повторяем отправку…")
                        }
                    }
                }
            }
        }
    }

    private func rangeLabel(_ range: DiaryExportRange) -> String {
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
                    job = nil
                    feedback = (location, "Запрос остановлен на этом устройстве.")
                }
                .buttonStyle(.borderless)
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
        Section("Автоэкспорт") {
            Picker("Метод HTTP", selection: $method) {
                ForEach(DiaryHTTPMethod.allCases, id: \.self) { value in
                    Text(value.rawValue.uppercased()).tag(value)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("diary.auto.method")
            .disabled(job != nil)
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text("Адрес HTTPS").accessibilityHidden(true)
                TextField("Адрес HTTPS", text: destinationAddress, prompt: Text("https://…"))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Адрес HTTPS")
                    .accessibilityIdentifier("diary.auto.address")
                    .disabled(job != nil)
            }
            Picker("Период", selection: $period) {
                ForEach(DiaryExportPeriod.allCases.filter { $0 != .custom }) { value in
                    Text(value.label).tag(value)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("diary.auto.period")
            .disabled(job != nil)
            if profile != nil, !isSavedAddress {
                Text("При смене адреса сохранённые заголовки не переносятся. Введите новые при необходимости.")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var receiverActions: some View {
        Section {
            Button("Сохранить") {
                let change: DiaryAutoExportTokenChange = replacesHeaders ? .remove : .keep
                let replacement = replacesHeaders ? Dictionary(
                    uniqueKeysWithValues: zip(headerNames, headers.map(\.value))
                ) : nil
                begin(.save(address, change, period, method, replacement, minimumIntervalHours))
            }
            .disabled(!canEdit || draftMatches || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .disabled(hasDuplicateHeaders || hasIncompleteHeaders)
            .accessibilityIdentifier("diary.auto.save")
            actionStatus(.receiver, progress: "Сохраняем…")
            if let profile {
                if !pro.access.allowsAutomation || !draftMatches {
                    if pro.access.allowsAutomation {
                        Text("Изменения не сохранены. Пока действует прежняя настройка.")
                            .foregroundStyle(.secondary)
                    }
                    if !profile.isEnabled {
                        exportDestination(profile)
                    }
                }
                if pro.access.allowsAutomation {
                    Button("Проверить соединение") { begin(.test(profile.revision)) }
                        .disabled(!canEdit || !draftMatches)
                        .accessibilityIdentifier("diary.auto.test")
                    Text("Проверка отправляет только вымышленные записи.")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                    if draftMatches, profile.hasSuccessfulTest, feedback?.0 != .test, job?.action.location != .test {
                        Label("Соединение проверено", systemImage: "checkmark.circle")
                            .font(AppDesign.Typography.detail)
                    }
                    actionStatus(.test, progress: "Проверяем соединение…")
                }
            }
        }
    }

    private var savedHeaderNames: [String] {
        guard let profile, isSavedAddress else { return [] }

        return profile.headerNames + (profile.hasToken ? ["Authorization"] : [])
    }

    private var headerEditor: some View {
        let savedNames = savedHeaderNames

        return Section("HTTP-заголовки") {
            if !savedNames.isEmpty {
                Text("Сохранённые заголовки: \(savedNames.joined(separator: ", "))")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
                Toggle("Заменить HTTP-заголовки", isOn: $replacesHeaders)
                    .accessibilityIdentifier("diary.auto.headers.replace")
                    .onChange(of: replacesHeaders) { _, replaces in
                        if !replaces {
                            headers = []
                        }
                    }
                    .disabled(job != nil)
                if replacesHeaders {
                    Text("Введите весь новый набор. Пустой список удалит сохранённые заголовки.")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
            }
            if replacesHeaders || savedNames.isEmpty {
                ForEach($headers) { header in
                    headerFields(header)
                }
                if hasDuplicateHeaders {
                    Text("Имена заголовков не должны повторяться.").foregroundStyle(.secondary)
                } else if hasIncompleteHeaders {
                    Text("Введите имя и полное значение каждого заголовка.").foregroundStyle(.secondary)
                }
                Menu("Добавить заголовок") {
                    Button("Bearer") { addHeader(name: "Authorization", prefix: "Bearer") }
                    Button("Basic") { addHeader(name: "Authorization", prefix: "Basic") }
                    Button("X-API-Key") { addHeader(name: "X-API-Key") }
                    Button("Свой заголовок") { addHeader() }
                }
                .accessibilityIdentifier("diary.auto.headers.add")
                .disabled(job != nil)
            }
        }
    }

    private func headerFields(_ header: Binding<Header>) -> some View {
        let showsValue = header.wrappedValue.showsValue
        let id = header.wrappedValue.id

        return VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            TextField("Имя заголовка", text: header.name)
                .accessibilityIdentifier("diary.auto.headers.name")
            HStack {
                Group {
                    if showsValue {
                        TextField("Значение заголовка", text: header.value)
                    } else {
                        SecureField("Значение заголовка", text: header.value)
                    }
                }
                .accessibilityIdentifier("diary.auto.headers.value")
                Button {
                    header.wrappedValue.showsValue.toggle()
                } label: {
                    Image(systemName: showsValue ? "eye.slash" : "eye")
                        .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(showsValue ? "Скрыть значение" : "Показать значение")
            }
            Button("Удалить заголовок", role: .destructive) {
                headers.removeAll { $0.id == id }
                if headers.isEmpty, savedHeaderNames.isEmpty {
                    replacesHeaders = false
                }
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("diary.auto.headers.remove")
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .disabled(job != nil)
    }

    private func addHeader(name: String = "", prefix: String = "") {
        replacesHeaders = true
        headers.append(Header(name: name, value: prefix.isEmpty ? "" : "\(prefix) ", prefix: prefix))
    }

    private func reload(_ request: LoadRequest) async {
        guard !Task.isCancelled, request == loadRequest else { return }
        if stateRevision != request.revision {
            clearSensitiveState()
            stateRevision = request.revision
        }
        if request.isBackground {
            if hasLocalProfile != false {
                loadedRevision = nil
            }
            return
        }
        guard job == nil else { return }
        if hasLocalProfile != false {
            loadedRevision = nil
        }
        loadError = nil
        do {
            let exists = try await service.hasLocalProfile(for: diaryID)
            try check(request)
            hasLocalProfile = exists
            guard exists, request.hasAccess, request.allowsAutomation else {
                if !exists, profile != nil {
                    binding = nil
                    history = []
                    apply(nil, resetDraft: true)
                }
                loadedRevision = request.revision
                return
            }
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
            loadError = failureMessage(error)
        }
        loadedRevision = request.revision
    }

    private func clearSensitiveState() {
        binding = nil
        apply(nil, resetDraft: true)
        history = []
        loadedRevision = nil
        hasLocalProfile = nil
        loadError = nil
        job = nil
        confirmation = nil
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
            guard hasAccess, loadedRevision == revision, loadError == nil,
                  !action.requiresPro || canEdit else { return }
        }
        feedback = nil
        job = Job(binding: binding, revision: revision, action: action)
    }

    private func perform(_ job: Job) async {
        defer {
            if self.job?.id == job.id {
                self.job = nil
                if loadedRevision != job.revision, scenePhase != .background {
                    loadRetry += 1
                }
            }
        }
        do {
            try check(job)
            if job.action.isRedacted {
                try await performRedacted(job)
                return
            }
            let current: DiaryAutoExportBinding? = if case .save = job.action {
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
            feedback = (job.action.location, failureMessage(error))
            let failure = error as? DiaryAutoExportError
            if let current = job.binding, failure != .cancelled,
               failure == .profileChanged || job.action.recordsAttempt
            {
                try? await refresh(current, job: job)
            }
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
            feedback = (.removal, "Настройка автоэкспорта на этом устройстве удалена.")
        default:
            break
        }
    }

    private func run(_ job: Job, for current: DiaryAutoExportBinding) async throws {
        switch job.action {
        case let .save(address, token, period, method, headers, minimumIntervalHours):
            let saved = try await service.save(
                for: current, url: address, token: token, period: period, method: method, headers: headers,
                minimumIntervalHours: minimumIntervalHours
            )
            try check(job)
            hasLocalProfile = true
            apply(saved, resetDraft: true)
            feedback = (.receiver, "Получатель сохранён.")
        case let .test(revision):
            let attempt = try await service.testConnection(for: current, revision: revision)
            try check(job)
            report(attempt, for: job, success: "Соединение проверено.")
        case let .enable(enabled, revision):
            _ = try await service.setEnabled(enabled, for: current, revision: revision)
            try check(job)
            if !enabled {
                feedback = (.stop, "Отправка отключена.")
            }
        case let .remove(revision):
            try await service.remove(for: current, revision: revision)
            try check(job)
            hasLocalProfile = false
            apply(nil, resetDraft: true)
            feedback = (.removal, "Настройка удалена.")
        case let .send(id, revision):
            let attempt = try await service.send(
                for: current,
                profileID: id,
                expectedRevision: revision,
                source: .manual
            )
            try check(job)
            report(attempt, for: job, success: "Данные отправлены.")
        case let .retry(id, revision):
            let attempt = try await service.retry(id, for: current, revision: revision)
            try check(job)
            report(attempt, for: job, success: "Данные отправлены.")
        case .revokeLocal, .removeLocal:
            break
        }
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
        history = attempts
        apply(saved, resetDraft: draftMatches)
    }

    private func apply(_ saved: DiaryAutoExportProfile?, resetDraft: Bool) {
        profile = saved
        if resetDraft {
            address = saved?.url.absoluteString ?? ""
            resetSecrets()
            period = saved?.period ?? .yesterday
            method = saved?.method ?? .post
            minimumIntervalHours = saved?.minimumIntervalHours ?? 0
        }
    }

    private func resetSecrets() {
        replacesHeaders = false
        headers = []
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

        return (error as? DiaryAutoExportError)?.localizedDescription ?? "Не удалось выполнить действие. Попробуйте снова."
    }
}
