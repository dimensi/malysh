import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct PairedRecoveryView: View {
    private struct Preview {
        let journal: PairedRecoveryJournal
        let diaryData: Data
        let healthData: Data
        let key: String
        let resuming: Bool
    }

    let store: AppStore
    @State private var diaryURL: URL?
    @State private var healthURL: URL?
    @State private var key = ""
    @State private var choosingDiary = false
    @State private var choosingHealth = false
    @State private var preview: Preview?
    @State private var confirmsRestore = false
    @State private var confirmsDiscard = false
    @State private var pendingDiscard: PairedRecoveryDiscard?
    @State private var operation: Task<Void, Never>?
    @State private var failure: String?
    @State private var message: String?
    #if DEBUG
        @State private var fixtureDirectory: URL?
        @State private var fixturePrepared = false
    #endif

    var body: some View {
        Form {
            if store.persistence.hasPendingPairedRecovery {
                Section {
                    Text("Восстановление было прервано. Выберите те же два файла и введите ключ ещё раз.")
                    Button("Прекратить восстановление", role: .destructive, action: prepareDiscard)
                        .disabled(operation != nil || store.pairedRecoveryInProgress)
                        .accessibilityIdentifier("pairedRecovery.discard")
                        .alert("Прекратить восстановление?", isPresented: $confirmsDiscard) {
                            Button("Прекратить", role: .destructive, action: discard)
                            Button("Отмена", role: .cancel) { pendingDiscard = nil }
                        } message: {
                            Text("""
                            Уже записанные данные сохранятся, но копия может быть неполной. \
                            Новый импорт создаст ещё одну копию.
                            """)
                        }
                }
            }
            Section {
                Button {
                    choosingDiary = true
                } label: {
                    Label {
                        Text(diaryURL?.lastPathComponent ?? String(localized: "Выбрать файл дневника"))
                    } icon: {
                        SettingsIcon(symbol: "doc", color: .teal)
                    }
                }
                .accessibilityIdentifier("pairedRecovery.chooseDiary")
                .fileImporter(isPresented: $choosingDiary, allowedContentTypes: [.json],
                              allowsMultipleSelection: false, onCompletion: selectDiary,
                              onCancellation: {})

                Button {
                    choosingHealth = true
                } label: {
                    Label {
                        Text(healthURL?.lastPathComponent ?? String(localized: "Выбрать копию здоровья"))
                    } icon: {
                        SettingsIcon(symbol: "lock.doc", color: .blue)
                    }
                }
                .accessibilityIdentifier("pairedRecovery.chooseHealth")
                .fileImporter(isPresented: $choosingHealth, allowedContentTypes: [.data],
                              allowsMultipleSelection: false, onCompletion: selectHealth,
                              onCancellation: {})
                SecureField("Ключ копии здоровья", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("pairedRecovery.key")
                Button("Проверить копии", action: prepare)
                    .disabled(diaryURL == nil || healthURL == nil || key.isEmpty || operation != nil)
                    .accessibilityIdentifier("pairedRecovery.check")
            } header: {
                Text("Два файла и ключ")
            } footer: {
                Text("Выберите полный JSON дневника и зашифрованную копию здоровья этого же ребёнка.")
            }
            .disabled(preview != nil || operation != nil)

            if let preview {
                Section("Предпросмотр") {
                    LabeledContent("Дневник", value: preview.journal.diary.baby.name)
                    LabeledContent("Получатель", value: recipient(preview.journal.ownership))
                    LabeledContent("Здоровье", value: String(localized: "На этом устройстве"))
                    if preview.resuming {
                        Text("""
                        Восстановление личной копии будет продолжено. Семейный доступ и ключ синхронизации \
                        не переносятся. Фото и документы, которых нет в файлах, не восстанавливаются.
                        """)
                    } else {
                        Text("""
                        Будет создана личная копия. Семейный доступ и ключ синхронизации не переносятся. \
                        Фото и документы, которых нет в файлах, не восстанавливаются.
                        """)
                    }
                    Button(preview.resuming ? String(localized: "Продолжить восстановление")
                        : String(localized: "Восстановить личную копию"))
                    {
                        confirmsRestore = true
                    }
                    .accessibilityIdentifier("pairedRecovery.restore")
                    .alert(preview.resuming ? String(localized: "Продолжить восстановление?")
                        : String(localized: "Восстановить личную копию?"), isPresented: $confirmsRestore)
                    {
                        Button(preview.resuming ? String(localized: "Продолжить")
                            : String(localized: "Восстановить")) { restore(preview) }
                        Button("Отмена", role: .cancel) {}
                    } message: {
                        if preview.resuming {
                            Text(
                                "Восстановление личной копии продолжится. Данные здоровья сохраняются на этом устройстве."
                            )
                        } else if preview.journal.ownership.scope == .cloud, store.persistence.cloudEnabled {
                            Text(
                                "Будет создан личный дневник в iCloud текущей учётной записи. Данные здоровья останутся на этом устройстве."
                            )
                        } else {
                            Text(
                                "Будет создан личный дневник на этом устройстве. Данные здоровья останутся на этом устройстве."
                            )
                        }
                    }
                    Button("Отменить", role: .cancel) { clearSelection() }
                }
                .disabled(operation != nil)
            }
            if operation != nil {
                ProgressView("Обрабатываем копии…")
            } else if let message {
                Text(message)
            }
        }
        .navigationTitle("Восстановление")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(operation != nil)
        .interactiveDismissDisabled(operation != nil)
        .alert("Не удалось восстановить копии", isPresented: Binding(
            get: { failure != nil },
            set: {
                if !$0 {
                    failure = nil
                }
            }
        )) {
            Button("Понятно", role: .cancel) { failure = nil }
        } message: {
            Text(failure ?? "")
        }
        .onDisappear {
            guard !choosingDiary, !choosingHealth, operation == nil else { return }
            clearSelection()
            #if DEBUG
                if let fixtureDirectory {
                    try? FileManager.default.removeItem(at: fixtureDirectory)
                }
            #endif
        }
        #if DEBUG
        .task { await prepareUITestFixture() }
        #endif
    }

    private func recipient(_ ownership: DiaryStoreOwnership) -> String {
        ownership.scope == .cloud && store.persistence.cloudEnabled
            ? String(localized: "Личный дневник в iCloud текущей учётной записи")
            : String(localized: "Личный дневник на этом устройстве")
    }

    private func selectDiary(_ result: Result<[URL], Error>) {
        select(result) { diaryURL = $0 }
    }

    private func selectHealth(_ result: Result<[URL], Error>) {
        select(result) { healthURL = $0 }
    }

    private func select(_ result: Result<[URL], Error>, assign: (URL?) -> Void) {
        switch result {
        case let .success(urls):
            assign(urls.first)
            preview = nil
            message = nil
        case let .failure(error):
            failure = error.localizedDescription
        }
    }

    private func prepare() {
        guard let diaryURL, let healthURL, operation == nil else { return }
        let suppliedKey = key
        operation = Task {
            defer { operation = nil }
            do {
                let diaryData = try await Task.detached(priority: .userInitiated) {
                    let accessing = diaryURL.startAccessingSecurityScopedResource()
                    defer {
                        if accessing {
                            diaryURL.stopAccessingSecurityScopedResource()
                        }
                    }
                    return try Data(contentsOf: diaryURL)
                }.value
                let healthData = try await HealthBackup().readEncryptedFile(healthURL)
                try Task.checkCancellation()
                let resuming = store.persistence.hasPendingPairedRecovery
                let journal = try await (resuming
                    ? store.preparePendingPairedRecovery(diaryData: diaryData, healthData: healthData, key: suppliedKey)
                    : store.preparePairedRecovery(diaryData: diaryData, healthData: healthData, key: suppliedKey))
                preview = Preview(journal: journal, diaryData: diaryData, healthData: healthData,
                                  key: suppliedKey, resuming: resuming)
                message = nil
            } catch is CancellationError {
                return
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func restore(_ preview: Preview) {
        guard operation == nil else { return }
        operation = Task {
            defer { operation = nil }
            do {
                if preview.resuming {
                    try await store.resumePairedRecovery(
                        diaryData: preview.diaryData, healthData: preview.healthData, key: preview.key
                    )
                } else {
                    try await store.startPairedRecovery(
                        preview.journal, diaryData: preview.diaryData, healthData: preview.healthData, key: preview.key
                    )
                }
                clearSelection()
                message = String(localized: "Личная копия дневника и здоровья восстановлена.")
            } catch is CancellationError {
                clearSelection()
            } catch {
                clearSelection()
                failure = error.localizedDescription
            }
        }
    }

    private func prepareDiscard() {
        guard operation == nil else { return }
        operation = Task {
            defer { operation = nil }
            do {
                pendingDiscard = try await store.preparePairedRecoveryDiscard()
                confirmsDiscard = true
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func discard() {
        guard operation == nil, let pending = pendingDiscard else { return }
        pendingDiscard = nil
        operation = Task {
            defer { operation = nil }
            do {
                try await store.discardPairedRecovery(pending)
                clearSelection()
                message = String(localized: "Восстановление прекращено. Уже записанные данные сохранены.")
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func clearSelection() {
        preview = nil
        pendingDiscard = nil
        diaryURL = nil
        healthURL = nil
        key = ""
    }

    #if DEBUG
        private func prepareUITestFixture() async {
            guard ProcessInfo.processInfo.arguments.contains("--ui-testing"),
                  ProcessInfo.processInfo.arguments.contains("--paired-recovery-fixture"),
                  !fixturePrepared, let babyID = store.baby?.id else { return }
            fixturePrepared = true
            if ProcessInfo.processInfo.arguments.contains("--paired-recovery-interrupt") {
                store.afterPairedDiaryWrite = { throw CocoaError(.userCancelled) }
            }
            do {
                let diaryData = try await store.persistence.exportDiary(id: babyID).data
                let visit = HealthRecord(
                    babyID: babyID, body: .visit(MedicalVisit(title: "Тестовый визит", start: .now))
                )
                let health = try await HealthBackup().makeExport(babyID: babyID, records: [visit])
                let location = FileManager.default.temporaryDirectory
                    .appendingPathComponent("PairedRecoveryUITest-" + UUID().uuidString, isDirectory: true)
                let urls = try await Task.detached {
                    try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
                    let diary = location.appendingPathComponent("Diary.json")
                    let healthFile = location.appendingPathComponent("Health.bin")
                    try diaryData.write(to: diary)
                    try health.data.write(to: healthFile)
                    return (diary, healthFile)
                }.value
                fixtureDirectory = location
                diaryURL = urls.0
                healthURL = urls.1
                key = health.key
            } catch {
                failure = error.localizedDescription
            }
        }
    #endif
}
