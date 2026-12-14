import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct HealthSyncView: View {
    let sync: HealthSyncController

    @Environment(\.scenePhase) private var scenePhase
    @State private var consentsToSync = false
    @State private var joining = false
    @State private var joinCode = ""
    @State private var revealsCode = false
    @State private var confirmsRotation = false
    @State private var confirmsDisconnect = false
    @State private var confirmsErase = false
    @State private var confirmsLocalResolution = false
    @State private var confirmsFamilyResolution = false

    var body: some View {
        Form {
            Section {
                if sync.busy {
                    ProgressView(sync.status)
                } else {
                    Text(sync.available ? sync.status : "Недоступна")
                }
                if !sync.available {
                    #if targetEnvironment(simulator)
                        Text("На симуляторе синхронизация выключена.")
                            .foregroundStyle(.secondary)
                    #else
                        Text("""
                        Синхронизация доступна только в «Малыш Dev» для открытого семейного дневника iCloud \
                        с подтверждённым аккаунтом.
                        """)
                        .foregroundStyle(.secondary)
                    #endif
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
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                clearSecrets()
            }
        }
        .onChange(of: sync.connected) { _, _ in
            consentsToSync = false
            clearSecrets()
        }
        .onDisappear {
            clearSecrets()
        }
    }

    private var connectionControls: some View {
        Section {
            Toggle("Согласен на передачу данных", isOn: $consentsToSync)
            if sync.isOwner {
                Button("Включить синхронизацию") { sync.start() }
                    .disabled(!consentsToSync || sync.busy)
            }
            if joining, scenePhase == .active {
                joinEditor(replacing: false)
            } else {
                Button("Вставить секретный код") { joining = true }
                    .disabled(!consentsToSync || sync.busy)
            }
        } footer: {
            Text("""
            Записи «Здоровья» шифруются на iPhone до отправки. В Yandex Cloud передаются зашифрованные \
            записи и служебные данные: идентификаторы дневника и аккаунта, данные проверки доступа и версии копии. \
            Введите секретный код один раз на каждом устройстве, которое хотите подключить. \
            Если кода нет, попросите его у владельца дневника.
            """)
        }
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
        .disabled(!consentsToSync || sync.busy || code.isEmpty)
        Button("Отмена", role: .cancel, action: clearSecrets)
    }

    @ViewBuilder
    private var connectedControls: some View {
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
        } else {
            Section {
                Button("Синхронизировать сейчас") { sync.retry() }
                    .disabled(sync.busy)
            }
        }

        Section {
            if joining, scenePhase == .active {
                Toggle("Согласен заменить код и продолжить синхронизацию", isOn: $consentsToSync)
                joinEditor(replacing: true)
            } else {
                Button("Ввести новый код") {
                    consentsToSync = false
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

        if let code = sync.code, scenePhase == .active {
            Section("Подключение устройств") {
                if revealsCode {
                    Text(code)
                        .font(.body.monospaced())
                        .privacySensitive()
                        .accessibilityLabel("Секретный код")
                    Button("Скопировать код") {
                        UIPasteboard.general.setItems(
                            [[UTType.plainText.identifier: code]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
                        )
                    }
                    Button("Скрыть код") { revealsCode = false }
                } else {
                    Button("Показать секретный код") { revealsCode = true }
                }
            }
            .onChange(of: code) { _, _ in revealsCode = false }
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

    private func clearSecrets() {
        joining = false
        joinCode = ""
        revealsCode = false
    }
}
