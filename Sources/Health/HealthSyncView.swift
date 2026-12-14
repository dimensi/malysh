import SwiftUI
import UIKit
import UniformTypeIdentifiers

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
    @State private var revealsCode = false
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
            Section {
                if sync.busy {
                    ProgressView(setupStep == .starting ? "Включаем семейную синхронизацию" : sync.status)
                } else {
                    Text(sync.available ? sync.status : "Недоступна")
                }
                if !sync.available, let reason = store.healthSyncUnavailableReason {
                    Text(reason)
                        .foregroundStyle(.secondary)
                }
            }

            if sync.available {
                if sync.connected {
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
                setupStep = .backup
            } else if setupStep == .starting, !sync.busy {
                setupStep = .share
            }
            clearSecrets()
        }
        .onChange(of: sync.busy) { _, busy in
            if !busy, sync.connected, setupStep == .starting {
                setupStep = .share
            }
        }
        .onChange(of: sync.code) { _, _ in
            revealsCode = false
        }
        .onDisappear {
            clearSecrets()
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
            } else {
                Button(sync.isOwner ? "Восстановить подключение по коду" : "Ввести секретный код") {
                    if setupStep == .starting {
                        setupStep = .enable
                    }
                    joining = true
                }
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
                Button(setupStep == .starting && !sync.busy ? "Повторить включение" : "Включить синхронизацию") {
                    setupStep = .starting
                    sync.start()
                }
                Button("Назад к резервной копии") { setupStep = .backup }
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
        Button(replacing ? "Заменить код и подключиться" : "Подключить") {
            clearSecrets()
            sync.join(code)
        }
        .disabled((replacing && !consentsToReplace) || sync.busy || code.isEmpty)
        Button("Отмена", role: .cancel, action: clearSecrets)
    }

    @ViewBuilder
    private var connectedControls: some View {
        if let code = sync.code, !sync.busy, scenePhase == .active {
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
            if !sync.hasConflict {
                Section {
                    Button("Синхронизировать сейчас") { sync.retry() }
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
                joinEditor(replacing: true)
            } else {
                Button("Ввести новый код") {
                    consentsToReplace = false
                    revealsCode = false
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
            ShareLink(item: code) {
                Label("Поделиться кодом", systemImage: "square.and.arrow.up")
            }
            .privacySensitive()
            Button("Скопировать код") {
                UIPasteboard.general.setItems(
                    [[UTType.plainText.identifier: code]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
                )
            }
            if revealsCode {
                Text(code)
                    .font(.body.monospaced())
                    .privacySensitive()
                    .accessibilityLabel("Секретный код")
                Button("Скрыть код") { revealsCode = false }
            } else {
                Button("Показать секретный код") { revealsCode = true }
            }
            if setupStep == .share {
                Button("Готово") {
                    setupStep = .backup
                    clearSecrets()
                }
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

    private func clearSecrets() {
        consentsToReplace = false
        joining = false
        joinCode = ""
        revealsCode = false
    }
}
