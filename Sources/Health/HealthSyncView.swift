import SwiftUI
import UIKit

@MainActor
struct HealthSyncView: View {
    private enum SetupStep {
        case backup, enable, starting, share
    }

    private enum Detail: Hashable {
        case code, management
    }

    private enum ManagementAction {
        case replaceCode, manageCopy
    }

    private enum OnboardingScreen {
        case unavailable, welcome, enable, join, share

        var title: LocalizedStringKey {
            switch self {
            case .unavailable: "Нет доступа"
            case .welcome: "Здоровье малыша — вместе"
            case .enable: "Защита данных"
            case .join: "Секретный код"
            case .share: "Код для семьи"
            }
        }
    }

    let store: AppStore

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSceneCaptured) private var isSceneCaptured
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var syncIconSize = 22
    @State private var setupStep: SetupStep = .backup
    @State private var detail: Detail?
    @State private var manuallySyncing = false
    @State private var managementAction: ManagementAction?
    @State private var sharesCode = false
    @State private var consentsToReplace = false
    @State private var joining = false
    @State private var joinCode = ""
    @State private var confirmsRotation = false
    @State private var confirmsDisconnect = false
    @State private var confirmsErase = false
    @State private var confirmsLocalResolution = false
    @State private var confirmsFamilyResolution = false

    private var sync: HealthSyncController {
        store.healthSync
    }

    var body: some View {
        Group {
            if let screen = onboardingScreen {
                onboarding(screen)
            } else {
                connectedForm
            }
        }
        .navigationTitle("Семейная синхронизация")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $detail) { detail in
            switch detail {
            case .code:
                onboarding(.share)
                    .navigationBarTitleDisplayMode(.inline)
            case .management:
                managementForm
            }
        }
        .onAppear { store.updateHealthSyncBinding() }
        .onChange(of: showsSecrets) { _, visible in
            if !visible {
                joinCode = ""
                consentsToReplace = false
                sharesCode = false
            }
        }
        .onChange(of: sync.connected) { _, connected in
            if !connected {
                resetSetup()
            }
        }
        .onChange(of: sync.busy) { _, busy in
            guard !busy else { return }

            manuallySyncing = false
            if setupStep == .starting, sync.connected {
                setupStep = sync.phase == .synced ? .share : .backup
            } else if joining, sync.connected,
                      sync.phase == .synced || sync.phase == .conflict || sync.phase == .readOnly
            {
                clearSecrets()
            }
        }
        .onChange(of: store.healthSyncRevision) { _, _ in
            resetSetup()
        }
        .onChange(of: store.health.epoch) { _, _ in
            resetSetup()
        }
        .onChange(of: sync.isOwner) { _, isOwner in
            guard !isOwner else { return }

            if detail == .code {
                detail = nil
            }
            sharesCode = false
        }
        .onChange(of: detail) { previous, current in
            if previous == .management, current == nil {
                clearSecrets()
                clearManagementDialogs()
            }
        }
        .onDisappear {
            clearSecrets()
        }
    }

    private var showsSecrets: Bool {
        scenePhase == .active && !isSceneCaptured
    }

    private var onboardingScreen: OnboardingScreen? {
        if !sync.available {
            return .unavailable
        }
        if setupStep == .starting, sync.busy {
            return .enable
        }
        if joining, sync.busy, detail == nil {
            return .join
        }
        if sync.connected {
            return setupStep == .share && sync.isOwner && !sync.hasConflict ? .share : nil
        }
        if !sync.isOwner || joining {
            return .join
        }

        return setupStep == .backup ? .welcome : .enable
    }

    private func onboarding(_ screen: OnboardingScreen) -> some View {
        let illustrationSize: CGFloat = dynamicTypeSize.isAccessibilitySize ? 72 : 104

        return GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        VStack(spacing: AppDesign.Spacing.section) {
                            VStack(spacing: AppDesign.Spacing.section) {
                                Image("HealthFamily")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: illustrationSize, height: illustrationSize)
                                    .accessibilityHidden(true)
                                VStack(spacing: AppDesign.Spacing.row) {
                                    Text(screen.title)
                                        .font(.title.bold())
                                        .accessibilityAddTraits(.isHeader)
                                    onboardingDescription(screen)
                                        .foregroundStyle(.secondary)
                                }
                                .multilineTextAlignment(.center)
                                .id(screen)
                                .transition(.opacity)
                            }
                            .animation(reduceMotion ? nil : AppDesign.Motion.state, value: screen)
                            if screen != .unavailable, screen != .share {
                                syncFeedback
                            }
                            onboardingDetails(screen)
                        }
                        Spacer(minLength: AppDesign.Spacing.section)
                        onboardingActions(screen)
                    }
                    .frame(maxWidth: 480)
                    .padding([.top, .horizontal], AppDesign.Spacing.contentInset)
                    .padding(.bottom, max(AppDesign.Spacing.group,
                                          AppDesign.Spacing.contentInset - geometry.safeAreaInsets.bottom))
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                    .id("onboardingTop")
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: screen) { _, _ in
                    proxy.scrollTo("onboardingTop", anchor: .top)
                }
            }
        }
        .background(AppDesign.Palette.groupedBackground.ignoresSafeArea())
    }

    @ViewBuilder
    private func onboardingDescription(_ screen: OnboardingScreen) -> some View {
        switch screen {
        case .unavailable:
            Text(
                store.healthSyncUnavailableReason
                    ?? String(localized: "Проверьте доступ к дневнику: «Настройки» → «Семья и доступ».")
            )
        case .welcome:
            Text("""
            Включите синхронизацию на iPhone владельца дневника. После включения появится секретный код — \
            передайте его второму родителю. Если семейная копия уже есть, восстановите подключение по её коду.
            """)
        case .enable:
            Text("""
            После включения нажмите «Поделиться кодом», чтобы отправить его второму родителю.
            Нажимая кнопку включения, вы соглашаетесь на передачу данных. \(transferDetails)
            """)
        case .join:
            Text("""
            Попросите владельца общего дневника iCloud открыть «Настройки здоровья» → «Семейная синхронизация» \
            и нажать «Поделиться кодом» или «Скопировать код».
            """)
        case .share:
            Text(codeInstructions)
        }
    }

    private var syncIssue: String? {
        sync.phase.hasIssue ? sync.status : nil
    }

    @ViewBuilder
    private var syncFeedback: some View {
        if sync.busy, setupStep != .starting {
            ProgressView(joining || onboardingScreen == .join ? "Проверяем код подключения" : "Выполняем запрос")
        } else if !sync.busy, let syncIssue {
            if sync.phase == .readOnly {
                Text(syncIssue)
            } else {
                let tint = AppDesign.Palette.error

                HStack(alignment: .top, spacing: AppDesign.Spacing.group) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text(syncIssue)
                            .font(.headline)
                        if let detail = syncIssueDetail(syncIssue) {
                            Text(detail)
                                .font(AppDesign.Typography.detail)
                        }
                    }
                    .foregroundStyle(Color.primary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AppDesign.Spacing.row)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: AppDesign.Radius.card))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func syncIssueDetail(_: String, phase: HealthSyncPhase? = nil) -> String? {
        switch phase ?? sync.phase {
        case .invalidCode:
            String(localized: "Попросите владельца прислать действующий код и введите его снова.")
        case .failure:
            switch sync.failureIssue {
            case .damaged:
                String(localized: "Проверьте, что используете действующий код, и повторите попытку.")
            case .tooLarge:
                String(localized: "Повторите попытку позже. Если ошибка останется, обратитесь в поддержку.")
            case nil:
                nil
            }
        case .deleted:
            if sync.isOwner {
                String(localized: "Чтобы создать новую семейную копию, включите синхронизацию снова.")
            } else {
                String(localized: "Попросите владельца настроить синхронизацию и прислать новый код.")
            }
        default:
            nil
        }
    }

    @ViewBuilder
    private func onboardingDetails(_ screen: OnboardingScreen) -> some View {
        switch screen {
        case .welcome:
            if !store.health.records.isEmpty {
                VStack(spacing: AppDesign.Spacing.group) {
                    Text("Локальная зашифрованная копия необязательна. Храните ключ отдельно от файла.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    NavigationLink {
                        HealthBackupView(store: store.health, exportOnly: true)
                    } label: {
                        secondaryLabel("Создать зашифрованную копию")
                    }
                    .buttonStyle(.borderless)
                    .disabled(sync.busy)
                }
            }
        case .join:
            VStack(spacing: AppDesign.Spacing.row) {
                codeField
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                Text("Нажимая «Подключить», вы соглашаетесь на передачу данных. \(transferDetails)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        case .share:
            shareCard
                .sheet(isPresented: $sharesCode) {
                    if showsSecrets, sync.isOwner, let code = sync.code {
                        HealthSyncCodeShareSheet(code: code)
                            .privacySensitive()
                    }
                }
                .onDisappear { sharesCode = false }
        case .unavailable, .enable:
            EmptyView()
        }
    }

    private func onboardingActions(_ screen: OnboardingScreen) -> some View {
        VStack(spacing: AppDesign.Spacing.row) {
            switch screen {
            case .unavailable:
                #if !targetEnvironment(simulator)
                    primary("Проверить доступ снова") { store.updateHealthSyncBinding() }
                #endif
            case .welcome:
                primary("Продолжить") { setupStep = .enable }
                    .disabled(sync.busy)
                Button {
                    joining = true
                } label: {
                    secondaryLabel("Восстановить подключение по коду")
                }
                .buttonStyle(.borderless)
                .disabled(sync.busy)
            case .enable:
                if sync.busy {
                    ProgressView("Включаем семейную синхронизацию")
                } else {
                    primary(setupStep == .starting ? "Повторить включение" : "Включить синхронизацию") {
                        setupStep = .starting
                        sync.start()
                    }
                    Button {
                        setupStep = .backup
                    } label: {
                        secondaryLabel("Назад")
                    }
                    .buttonStyle(.borderless)
                }
            case .join:
                let code = joinCode.trimmingCharacters(in: .whitespacesAndNewlines)

                primary("Подключить") { sync.join(code) }
                    .disabled(!showsSecrets || sync.busy || code.isEmpty)
                if sync.isOwner {
                    Button(role: .cancel, action: clearSecrets) {
                        secondaryLabel("Отмена")
                    }
                    .buttonStyle(.borderless)
                    .disabled(sync.busy)
                }
            case .share:
                primary("Готово") {
                    detail = nil
                    setupStep = .backup
                }
            }
        }
    }

    private func secondaryLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .padding(.vertical, AppDesign.Spacing.group)
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
            .contentShape(Rectangle())
    }

    private func primary(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
        }
        .buttonStyle(.borderedProminent)
        .tint(AppDesign.Palette.accent)
        .foregroundStyle(AppDesign.Palette.onAccent)
    }

    private var transferDetails: String {
        String(
            localized: """
            Записи «Здоровья» шифруются на iPhone до отправки. В сервис «Малыш» в Yandex Cloud передаются \
            зашифрованные записи, идентификаторы дневника и аккаунта, данные проверки доступа и версии копии.
            """
        )
    }

    private var codeField: some View {
        TextField("Секретный код", text: showsSecrets ? $joinCode : .constant(""))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .multilineTextAlignment(.leading)
            .privacySensitive()
            .disabled(!showsSecrets || sync.busy)
            .opacity(showsSecrets ? 1 : 0)
            .accessibilityHidden(!showsSecrets)
    }

    @ViewBuilder
    private var replacementEditor: some View {
        let code = joinCode.trimmingCharacters(in: .whitespacesAndNewlines)

        codeField
        Button("Заменить код и подключиться") {
            managementAction = .replaceCode
            sync.join(code)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!showsSecrets || !consentsToReplace || sync.busy || code.isEmpty)
        Button("Отмена", role: .cancel, action: clearSecrets)
            .disabled(sync.busy)
    }

    private var connectedForm: some View {
        Form {
            Section {
                if sync.hasConflict, sync.phase != .conflict {
                    statusLabel(String(localized: "Есть конфликт изменений"), phase: .conflict)
                }
                statusLabel(sync.status, phase: sync.phase)
                LabeledContent("Последнее обновление") {
                    if let date = sync.lastSuccessfulSync {
                        if calendar.isDateInToday(date) {
                            Text("Сегодня, \(date.formatted(.dateTime.hour().minute()))")
                        } else {
                            Text(date, format: .dateTime.day().month().year().hour().minute())
                        }
                    } else {
                        Text("—")
                    }
                }
                Button {
                    guard !sync.busy else { return }

                    sync.retry()
                    manuallySyncing = sync.busy
                } label: {
                    HStack {
                        Text(dynamicTypeSize.isAccessibilitySize ? "Обновить сейчас" : "Синхронизировать сейчас")
                        Spacer()
                        ZStack {
                            Image(systemName: "arrow.clockwise")
                                .opacity(manuallySyncing ? 0 : 1)
                            if manuallySyncing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                        .frame(width: syncIconSize, height: syncIconSize)
                        .accessibilityHidden(true)
                    }
                }
                .disabled(sync.hasConflict || (sync.busy && !manuallySyncing))
                .accessibilityLabel("Синхронизировать сейчас")
                .accessibilityValue(manuallySyncing ? "Выполняется" : "")
            } header: {
                Text("Статус")
            }

            conflictControls

            Section {
                if sync.isOwner {
                    detailLink("Код для семьи", to: .code)
                        .disabled(sync.code == nil)
                }
                detailLink("Управление подключением", to: .management)
            }
        }
    }

    private func detailLink(_ title: LocalizedStringKey, to destination: Detail) -> some View {
        Button {
            detail = destination
        } label: {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func statusLabel(_ status: String, phase: HealthSyncPhase? = nil) -> some View {
        let phase = phase ?? sync.phase
        let (symbol, tint): (String, Color) = switch phase {
        case .synced: ("checkmark.circle.fill", AppDesign.Palette.success)
        case .readOnly: ("lock.circle", .secondary)
        case .conflict: ("exclamationmark.circle", AppDesign.Palette.error)
        default: ("exclamationmark.triangle", AppDesign.Palette.error)
        }

        return Label {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                if phase == .synced, dynamicTypeSize.isAccessibilitySize {
                    Text("Обновлено")
                } else {
                    Text(status)
                }
                if let detail = syncIssueDetail(status, phase: phase) {
                    Text(detail)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var conflictControls: some View {
        if sync.hasConflict {
            Section("Выбор записей") {
                Text("Выбор касается только спорных записей. Все остальные записи сохранятся.")
                Button("Оставить версии с этого iPhone", role: .destructive) { confirmsLocalResolution = true }
                    .confirmationDialog("Оставить версии с этого iPhone?", isPresented: $confirmsLocalResolution,
                                        titleVisibility: .visible)
                    {
                        Button("Оставить местные версии", role: .destructive) { sync.resolve(useLocal: true) }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text("Версии спорных записей из семейной копии будут отброшены.")
                    }
                Button("Оставить версии из семейной копии", role: .destructive) { confirmsFamilyResolution = true }
                    .confirmationDialog("Оставить версии из семейной копии?", isPresented: $confirmsFamilyResolution,
                                        titleVisibility: .visible)
                    {
                        Button("Оставить семейные версии", role: .destructive) { sync.resolve(useLocal: false) }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text("Версии спорных записей с этого iPhone будут отброшены.")
                    }
            }
            .disabled(sync.busy)
        }
    }

    private var managementForm: some View {
        Form {
            managementControls
        }
        .navigationTitle("Управление подключением")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var managementControls: some View {
        Section {
            managementIssue(for: .replaceCode)
            if joining {
                Toggle("Согласен заменить код и продолжить синхронизацию", isOn: $consentsToReplace)
                    .disabled(sync.busy)
                replacementEditor
            } else {
                Button("Ввести новый код") {
                    managementAction = nil
                    consentsToReplace = false
                    joining = true
                }
                .disabled(sync.busy || !showsSecrets)
            }
        } footer: {
            if joining {
                Text(
                    "Код на этом iPhone будет заменён после проверки. Синхронизация с семейной копией продолжится."
                )
            }
        }

        Section {
            managementIssue(for: .manageCopy)
            if sync.isOwner {
                Button("Сменить секретный код") { confirmsRotation = true }
                    .confirmationDialog("Сменить секретный код?", isPresented: $confirmsRotation,
                                        titleVisibility: .visible)
                    {
                        Button("Сменить код") {
                            managementAction = .manageCopy
                            clearSecrets()
                            sync.rotate()
                        }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text("На остальных устройствах нужно будет подключиться заново с новым кодом.")
                    }
                Button("Удалить семейную копию", role: .destructive) { confirmsErase = true }
                    .confirmationDialog("Удалить семейную копию?", isPresented: $confirmsErase,
                                        titleVisibility: .visible)
                    {
                        Button("Удалить копию", role: .destructive) {
                            managementAction = .manageCopy
                            clearSecrets()
                            sync.erase()
                        }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text("Семейная копия будет удалена для всех участников. Записи на iPhone останутся.")
                    }
            }
            Button("Отключить этот iPhone", role: .destructive) { confirmsDisconnect = true }
                .confirmationDialog(
                    "Отключить этот iPhone?",
                    isPresented: $confirmsDisconnect,
                    titleVisibility: .visible
                ) {
                    Button("Отключить", role: .destructive) {
                        managementAction = .manageCopy
                        clearSecrets()
                        sync.disconnect()
                    }
                    Button("Отмена", role: .cancel) {}
                } message: {
                    if sync.isOwner {
                        Text("""
                        Семейная копия и записи на этом iPhone останутся. Сохраните действующий код перед отключением: \
                        если это последняя копия кода, открыть семейную копию или управлять ею больше не получится.
                        """)
                    } else {
                        Text("Семейная копия и записи на этом iPhone останутся.")
                    }
                }
        }
        .disabled(sync.busy)
    }

    @ViewBuilder
    private func managementIssue(for action: ManagementAction) -> some View {
        if managementAction == action, !sync.busy, let syncIssue {
            statusLabel(syncIssue)
        }
    }

    private var shareCard: some View {
        let code = showsSecrets ? sync.code : nil
        // The base64 representation of a 32-byte key occupies 44 monospaced characters.
        let placeholder = String(repeating: "A", count: 43) + "="
        let notice = isSceneCaptured
            ? String(localized: "Код скрыт во время записи или трансляции экрана")
            : String(localized: "Код пока недоступен")
        let showsNotice = code == nil && (isSceneCaptured || scenePhase == .active)

        return ZStack {
            VStack(alignment: .leading, spacing: 0) {
                codeText(code ?? placeholder)
                    .padding(.bottom, AppDesign.Spacing.row)
                Divider()
                HealthSecretCopyButton(value: code ?? "", title: "Скопировать код")
                    .id(code != nil)
                Divider()
                Button {
                    sharesCode = true
                } label: {
                    Label("Поделиться кодом", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.borderless)
            .disabled(code == nil)
            .opacity(code == nil ? 0 : 1)
            .accessibilityHidden(code == nil)

            Text(notice)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .opacity(showsNotice ? 1 : 0)
                .accessibilityHidden(!showsNotice)
        }
        .diaryCard(color: AppDesign.Palette.cardBackground)
    }

    private func codeText(_ code: String) -> some View {
        let wrappedCode = code.enumerated().map { index, character in
            index > 0 && index.isMultiple(of: 4) ? "\u{200B}\(character)" : String(character)
        }.joined()

        return Text(verbatim: wrappedCode)
            .font(.system(.body, design: .monospaced))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(Text(verbatim: code))
            .privacySensitive()
    }

    private var codeInstructions: String {
        String(
            localized: """
            Передавайте код только тому, кому доверяете. Партнёру нужно открыть тот же общий дневник iCloud и \
            ввести код в настройках семейной синхронизации.
            """
        )
    }

    private func resetSetup() {
        setupStep = .backup
        detail = nil
        manuallySyncing = false
        sharesCode = false
        clearManagementDialogs()
        confirmsLocalResolution = false
        confirmsFamilyResolution = false
        clearSecrets()
    }

    private func clearManagementDialogs() {
        managementAction = nil
        confirmsRotation = false
        confirmsDisconnect = false
        confirmsErase = false
    }

    private func clearSecrets() {
        consentsToReplace = false
        joining = false
        joinCode = ""
    }
}

private struct HealthSyncCodeShareSheet: UIViewControllerRepresentable {
    let code: String

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [code], applicationActivities: nil)
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) {}
}
