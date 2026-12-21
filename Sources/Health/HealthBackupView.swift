import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct HealthBackupView<Content: View>: View {
    private struct Scope: Equatable {
        let babyID: UUID
        let epoch: UUID
    }

    private let store: HealthStore
    private let title: LocalizedStringKey
    private let exportOnly: Bool
    private let allowsAccess: Bool
    private let content: Content

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var backup = HealthBackup()
    @State private var operation: Task<Void, Never>?
    @State private var presentsExport = false
    @State private var pendingExport: (scope: Scope, file: HealthBackup.Export)?
    @State private var exportedKey: String?
    @State private var presentsImport = false
    @State private var importScope: Scope?
    @State private var importURL: URL?
    @State private var importKey = ""
    @State private var preview: (scope: Scope, result: HealthBackup.Preview)?
    @State private var message: String?
    @State private var failure: String?

    init(
        store: HealthStore,
        title: LocalizedStringKey,
        exportOnly: Bool = false,
        allowsAccess: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.store = store
        self.title = title
        self.exportOnly = exportOnly
        self.allowsAccess = allowsAccess
        self.content = content()
    }

    private var scope: Scope? {
        guard allowsAccess, store.isReady, store.error == nil, let babyID = store.babyID else { return nil }
        return Scope(babyID: babyID, epoch: store.epoch)
    }

    private var canStart: Bool {
        scope != nil && operation == nil && importScope == nil && pendingExport == nil && preview == nil
    }

    var body: some View {
        Group {
            if allowsAccess {
                backupForm
            } else {
                Color.clear
            }
        }
        .navigationTitle(title)
        .onChange(of: scope) { _, _ in reset() }
    }

    private var backupForm: some View {
        Form {
            content

            Section {
                Button(action: prepareExport) {
                    Label {
                        Text(dynamicTypeSize.isAccessibilitySize ? "Создать копию" : "Создать зашифрованную копию")
                    } icon: {
                        SettingsIcon(symbol: "lock.document", color: .blue)
                    }
                }
                .accessibilityLabel("Создать зашифрованную копию")
                .disabled(!canStart || store.records.isEmpty)
                if let exportedKey {
                    HealthSecretField(
                        value: exportedKey,
                        label: String(localized: "Ключ копии"),
                        copyTitle: "Скопировать ключ"
                    )
                }

                if !exportOnly {
                    Button(action: chooseImport) {
                        Label {
                            Text(dynamicTypeSize.isAccessibilitySize ? "Выбрать копию" : "Выбрать зашифрованную копию")
                        } icon: {
                            SettingsIcon(symbol: "square.and.arrow.down", color: .teal)
                        }
                    }
                    .accessibilityLabel("Выбрать зашифрованную копию")
                    .disabled(!canStart)
                    if let importURL, let importScope {
                        SecureField("Ключ копии", text: $importKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Проверить копию") {
                            preparePreview(url: importURL, in: importScope)
                        }
                        .disabled(operation != nil || importKey.isEmpty)
                        Button("Отменить", role: .cancel, action: discardImport)
                            .disabled(operation != nil)
                    }
                }
            } header: {
                Text(exportOnly ? "Экспорт" : "Резервная копия")
            } footer: {
                Text(exportOnly
                    ? String(localized: """
                    Копия зашифрована и содержит только записи «Здоровья». Сохраните файл в «На моём iPhone», \
                    не в iCloud Drive. Храните и передавайте ключ отдельно.
                    """)
                    : String(localized: """
                    Копия зашифрована и содержит только записи «Здоровья». Сохраните файл в «На моём iPhone», \
                    не в iCloud Drive. Храните и передавайте ключ отдельно. Восстановить записи можно только в тот \
                    же дневник.
                    """))
            }

            if let preview {
                Section("Предпросмотр копии") {
                    LabeledContent("Будет добавлено", value: preview.result.additionCount.formatted())
                    LabeledContent("Уже есть в дневнике", value: preview.result.unchangedCount.formatted())
                    Text("Существующие записи не заменяются.")
                    if preview.result.additionCount > 0 {
                        Button("Импортировать записи") { restore(preview.result, in: preview.scope) }
                    }
                    Button(preview.result.additionCount == 0 ? "Закрыть" : "Отменить", role: .cancel) {
                        self.preview = nil
                    }
                }
            }

            if operation != nil {
                ProgressView("Обрабатываем копию")
            } else if let message {
                Text(message)
            } else if let error = store.error {
                Text(error)
            }
        }
        .fileExporter(
            isPresented: $presentsExport,
            document: pendingExport.map { BackupDocument(data: $0.file.data) },
            contentTypes: [.data],
            defaultFilename: String(localized: "Медицинская копия Малыша.bin"),
            onCompletion: finishExport,
            onCancellation: { pendingExport = nil }
        )
        .fileImporter(
            isPresented: $presentsImport,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false,
            onCompletion: finishChoosingImport,
            onCancellation: discardImport
        )
        .alert("Не удалось обработать копию", isPresented: Binding(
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
            // The system exporter can cover the form before calling its completion handler.
            guard pendingExport == nil else { return }
            reset()
        }
    }

    private func prepareExport() {
        guard canStart, let scope else { return }
        let records = store.records
        exportedKey = nil

        run(in: scope) {
            let file = try await backup.makeExport(babyID: scope.babyID, records: records)
            guard isCurrent(scope) else { return }
            pendingExport = (scope, file)
            presentsExport = true
        }
    }

    private func finishExport(_ result: Result<URL, Error>) {
        guard let pendingExport else { return }
        self.pendingExport = nil
        guard scope == pendingExport.scope else { return }
        switch result {
        case .success:
            exportedKey = pendingExport.file.key
        case .failure:
            failure = String(localized: "Не удалось сохранить зашифрованный файл.")
        }
    }

    private func chooseImport() {
        guard canStart, let scope else { return }
        message = nil
        importScope = scope
        presentsImport = true
    }

    private func finishChoosingImport(_ result: Result<[URL], Error>) {
        guard let importScope, scope == importScope else { return }
        switch result {
        case let .success(urls):
            importURL = urls.first
            if importURL == nil {
                discardImport()
            }
        case .failure:
            discardImport()
            failure = String(localized: "Не удалось выбрать файл медицинской копии.")
        }
    }

    private func preparePreview(url: URL, in context: Scope) {
        guard scope == context, operation == nil else { return }
        let key = importKey
        let existing = store.records
        importKey = ""

        run(in: context) {
            let result = try await backup.preview(url: url, key: key, babyID: context.babyID, existing: existing)
            guard isCurrent(context) else { return }
            discardImport()
            preview = (context, result)
        }
    }

    private func restore(_ preview: HealthBackup.Preview, in context: Scope) {
        guard scope == context, operation == nil else { return }
        self.preview = nil

        run(in: context) {
            try await store.restore(preview.additions, epoch: context.epoch)
            guard isCurrent(context) else { return }
            message = String(localized: "Медицинские записи добавлены.")
        }
    }

    private func run(in context: Scope, _ action: @escaping @MainActor () async throws -> Void) {
        message = nil
        operation = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    operation = nil
                }
            }
            guard isCurrent(context) else { return }
            do {
                try await action()
            } catch is CancellationError {
                return
            } catch {
                guard isCurrent(context) else { return }
                failure = error.localizedDescription
            }
        }
    }

    private func isCurrent(_ context: Scope) -> Bool {
        !Task.isCancelled && scope == context
    }

    private func discardImport() {
        importScope = nil
        importURL = nil
        importKey = ""
    }

    private func reset() {
        operation?.cancel()
        operation = nil
        presentsExport = false
        pendingExport = nil
        exportedKey = nil
        presentsImport = false
        discardImport()
        preview = nil
        message = nil
        failure = nil
    }
}

extension HealthBackupView where Content == EmptyView {
    init(store: HealthStore, exportOnly: Bool) {
        self.init(store: store, title: exportOnly ? "Резервная копия" : "Настройки здоровья", exportOnly: exportOnly) {
            EmptyView()
        }
    }
}

struct HealthSecretCopyButton: View {
    let value: String
    let title: LocalizedStringKey

    @Environment(\.scenePhase) private var scenePhase
    @State private var copied = false

    private var copyTitle: LocalizedStringKey {
        copied ? "Скопировано" : title
    }

    var body: some View {
        Button(action: copyValue) {
            Label(copyTitle, systemImage: copied ? "checkmark" : "document.on.document")
                .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
                .contentShape(Rectangle())
        }
        .onChange(of: value) { _, _ in copied = false }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                copied = false
            }
        }
        .onDisappear { copied = false }
    }

    private func copyValue() {
        UIPasteboard.general.setItems(
            [[UTType.plainText.identifier: value]],
            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
        )
        copied = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        AccessibilityNotification.Announcement(String(localized: "Скопировано")).post()
    }
}

struct HealthSecretField: View {
    let value: String
    let label: String
    let copyTitle: LocalizedStringKey

    @Environment(\.scenePhase) private var scenePhase
    @State private var revealed = false

    private var showsValue: Bool {
        revealed && scenePhase == .active
    }

    private var visibilityTitle: LocalizedStringKey {
        showsValue ? "Скрыть ключ" : "Показать ключ"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Text(label)
                .accessibilityHidden(true)
            HStack {
                ReadOnlyField(text: showsValue ? value : "••••••••", label: label, hidden: !showsValue)
                    .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                    .privacySensitive()
                Button {
                    revealed = !revealed
                } label: {
                    Image(systemName: showsValue ? "eye.slash" : "eye")
                        .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
                }
                .accessibilityLabel(visibilityTitle)
            }
            HealthSecretCopyButton(value: value, title: copyTitle)
        }
        .buttonStyle(.borderless)
        .onChange(of: value) { _, _ in conceal() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                conceal()
            }
        }
        .onDisappear(perform: conceal)
    }

    private func conceal() {
        revealed = false
    }

    private struct ReadOnlyField: UIViewRepresentable {
        let text: String
        let label: String
        let hidden: Bool

        func makeUIView(context _: Context) -> UITextView {
            let field = UITextView()
            field.isEditable = false
            field.isSelectable = false
            field.isScrollEnabled = false
            field.backgroundColor = .clear
            field.textContainer.lineBreakMode = .byCharWrapping
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
            return field
        }

        func updateUIView(_ field: UITextView, context _: Context) {
            field.text = text
            field.accessibilityLabel = label
            field.accessibilityValue = hidden ? String(localized: "Скрыт") : text
            field.accessibilityTraits = .staticText
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context _: Context) -> CGSize? {
            guard let width = proposal.width else { return nil }
            return uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        }
    }
}

private struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration _: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
