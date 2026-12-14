import SwiftUI
import UIKit

@MainActor
struct HealthSyncView: View {
    private enum SetupStep {
        case backup, enable, starting, share
    }

    let store: AppStore

    @Environment(\.scenePhase) private var scenePhase
    @State private var setupStep: SetupStep = .backup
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
        Form {
            if !sync.connected || setupStep == .starting || setupStep == .share {
                intro
            }
            syncFeedback

            if sync.available {
                if setupStep == .starting, sync.busy {
                    setupControls
                } else if sync.connected {
                    connectedControls
                } else {
                    connectionControls
                }
            }
        }
        .navigationTitle("Семейная синхронизация")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.updateHealthSyncBinding() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                clearSecrets()
            }
        }
        .onChange(of: sync.connected) { _, connected in
            if !connected {
                resetSetup()
            } else {
                clearSecrets()
            }
        }
        .onChange(of: sync.busy) { _, busy in
            guard !busy else { return }

            if setupStep == .starting, sync.connected {
                setupStep = sync.status == "Синхронизировано" ? .share : .backup
            } else if joining, sync.connected,
                      sync.status == "Синхронизировано" || sync.status == "Есть конфликт изменений"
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
        .onDisappear {
            clearSecrets()
        }
    }

    private var intro: some View {
        Section {
            VStack(spacing: AppDesign.Spacing.row) {
                if let illustration = UIImage(named: "HealthFamily") {
                    Image(uiImage: illustration)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 108, maxHeight: 108)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "person.2.badge.key")
                        .font(.largeTitle)
                        .foregroundStyle(AppDesign.Palette.accent)
                        .accessibilityHidden(true)
                }
                Text("Здоровье малыша — вместе")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Обновляйте записи раздела «Здоровье» с двух iPhone, не пересылая их друг другу.")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, AppDesign.Spacing.row)
        }
    }

    private var syncIssue: String? {
        switch sync.status {
        case "Синхронизация недоступна", "Синхронизация выключена", "Синхронизировано", "Есть конфликт изменений":
            nil
        default:
            sync.status
        }
    }

    @ViewBuilder
    private var syncFeedback: some View {
        if !sync.available {
            Section {
                Text(store.healthSyncUnavailableReason ?? "Проверьте доступ к общему дневнику в разделе «Семья».")
                #if !targetEnvironment(simulator)
                    Button("Проверить доступ снова") { store.updateHealthSyncBinding() }
                #endif
            }
        } else if sync.busy, setupStep != .starting {
            Section {
                ProgressView(joining ? "Проверяем код подключения" : "Выполняем запрос")
            }
        } else if !sync.busy, let syncIssue {
            Section {
                Text(syncIssue)
                if syncIssue == "Неверный код подключения" {
                    Text("Попросите владельца прислать действующий код и введите его снова.")
                        .foregroundStyle(.secondary)
                } else if syncIssue == "Не удалось прочитать данные синхронизации." {
                    Text("Проверьте, что используете действующий код, и повторите попытку.")
                        .foregroundStyle(.secondary)
                } else if syncIssue == "Облачная копия слишком большая." {
                    Text("Повторите попытку позже. Если ошибка останется, обратитесь в поддержку.")
                        .foregroundStyle(.secondary)
                } else if syncIssue == "Облачная копия удалена" {
                    Text(sync.isOwner
                        ? "Чтобы создать новую семейную копию, включите синхронизацию снова."
                        : "Попросите владельца настроить синхронизацию и прислать новый код.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var connectionControls: some View {
        if sync.isOwner, !joining {
            setupControls
        }

        Section {
            if joining, scenePhase == .active {
                joinEditor(replacing: false)
            } else if sync.isOwner {
                Button("Восстановить подключение по коду", action: beginJoining)
                    .disabled(sync.busy)
            } else {
                Button("Ввести секретный код", action: beginJoining)
                    .buttonStyle(.borderedProminent)
                    .disabled(sync.busy)
            }
        } footer: {
            if joining {
                Text("Нажимая «Подключить», вы соглашаетесь на передачу данных. \(transferDetails)")
            } else if sync.isOwner {
                Text("Если семейная копия уже есть, используйте её действующий код.")
            } else {
                Text("Попросите код у владельца того же общего дневника iCloud.")
            }
        }
    }

    private func beginJoining() {
        if setupStep == .starting {
            setupStep = .enable
        }
        joining = true
    }

    @ViewBuilder
    private var setupControls: some View {
        if setupStep == .backup {
            Section {
                if store.health.records.isEmpty {
                    Text("В разделе «Здоровье» пока нет записей для копии.")
                } else {
                    NavigationLink("Создать зашифрованную копию") {
                        HealthBackupView(store: store.health, exportOnly: true)
                    }
                }
                Button("Продолжить") { setupStep = .enable }
                    .buttonStyle(.borderedProminent)
            } header: {
                Text("Шаг 1 из 3 — Резервная копия")
            } footer: {
                if !store.health.records.isEmpty {
                    Text(
                        "Перед включением можно сохранить зашифрованную копию. Храните ключ отдельно от файла. Можно продолжить без копии."
                    )
                }
            }
            .disabled(sync.busy)
        } else {
            Section {
                if sync.busy {
                    ProgressView("Включаем семейную синхронизацию")
                } else {
                    Button(setupStep == .starting ? "Повторить включение" : "Включить синхронизацию") {
                        setupStep = .starting
                        sync.start()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Назад к резервной копии") { setupStep = .backup }
                }
            } header: {
                Text("Шаг 2 из 3 — Включение")
            } footer: {
                Text("Нажимая кнопку включения, вы соглашаетесь на передачу данных. \(transferDetails)")
            }
            .disabled(sync.busy)
        }
    }

    private var transferDetails: String {
        """
        Записи «Здоровья» шифруются на iPhone до отправки. В Yandex Cloud передаются зашифрованные \
        записи и служебные данные: идентификаторы дневника и аккаунта, данные проверки доступа и версии копии.
        """
    }

    @ViewBuilder
    private func joinEditor(replacing: Bool) -> some View {
        let code = joinCode.trimmingCharacters(in: .whitespacesAndNewlines)

        SecureField("Секретный код", text: $joinCode)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .privacySensitive()
            .disabled(sync.busy)
        Button(replacing ? "Заменить код и подключиться" : "Подключить") {
            sync.join(code)
        }
        .buttonStyle(.borderedProminent)
        .disabled((replacing && !consentsToReplace) || sync.busy || code.isEmpty)
        Button("Отмена", role: .cancel, action: clearSecrets)
            .disabled(sync.busy)
    }

    @ViewBuilder
    private var connectedControls: some View {
        if let code = sync.code, !sync.busy, !joining, scenePhase == .active {
            codeControls(code)
        }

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

        if setupStep != .starting, setupStep != .share {
            if !sync.hasConflict, !joining {
                Section {
                    Button(syncIssue == nil ? "Синхронизировать сейчас" : "Повторить синхронизацию") { sync.retry() }
                        .disabled(sync.busy)
                }
            }
            managementControls
        }
    }

    @ViewBuilder
    private var managementControls: some View {
        Section {
            if joining, scenePhase == .active {
                Toggle("Согласен заменить код и продолжить синхронизацию", isOn: $consentsToReplace)
                    .disabled(sync.busy)
                joinEditor(replacing: true)
            } else {
                Button("Ввести новый код") {
                    consentsToReplace = false
                    joining = true
                }
                .disabled(sync.busy)
            }
        } footer: {
            if joining {
                Text(
                    "Код на этом iPhone будет заменён после проверки. Зашифрованная синхронизация через Yandex Cloud продолжится."
                )
            }
        }

        Section {
            if sync.isOwner {
                Button("Сменить секретный код") { confirmsRotation = true }
                    .confirmationDialog("Сменить секретный код?", isPresented: $confirmsRotation,
                                        titleVisibility: .visible)
                    {
                        Button("Сменить код") {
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
                            clearSecrets()
                            sync.erase()
                        }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        Text("Копия в Yandex Cloud будет удалена для всех участников. Записи на iPhone останутся.")
                    }
            }
            Button("Отключить этот iPhone", role: .destructive) { confirmsDisconnect = true }
                .confirmationDialog(
                    "Отключить этот iPhone?",
                    isPresented: $confirmsDisconnect,
                    titleVisibility: .visible
                ) {
                    Button("Отключить", role: .destructive) {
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

    private func codeControls(_ code: String) -> some View {
        Section {
            HealthSecretField(value: code, label: "Код подключения", copyTitle: "Скопировать код")
            ShareLink(item: code) {
                Label("Поделиться кодом", systemImage: "square.and.arrow.up")
            }
            .privacySensitive()
            if setupStep == .share {
                Button("Готово") {
                    resetSetup()
                }
                .buttonStyle(.borderedProminent)
            }
        } header: {
            Text(setupStep == .share ? "Шаг 3 из 3 — Передача кода" : "Подключение устройств")
        } footer: {
            Text("""
            Передавайте код только тому, кому доверяете. \
            Партнёру нужно открыть тот же общий дневник iCloud и ввести код в настройках семейной синхронизации.
            """)
        }
    }

    private func resetSetup() {
        setupStep = .backup
        confirmsRotation = false
        confirmsDisconnect = false
        confirmsErase = false
        confirmsLocalResolution = false
        confirmsFamilyResolution = false
        clearSecrets()
    }

    private func clearSecrets() {
        consentsToReplace = false
        joining = false
        joinCode = ""
    }
}
