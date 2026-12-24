import AVFoundation
import CoreTransferable
import PDFKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

private struct MedicalArchivePhoto: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image, shouldAttemptToOpenInPlace: true) { received in
            try MedicalArchivePhoto(data: MedicalArchive.boundedData(from: received.file))
        }
    }
}

struct MedicalArchiveRoute: View {
    @Binding var hasPendingScan: Bool
    @State private var access = MedicalArchiveAccess()

    var body: some View {
        MedicalArchiveView(access: access, archive: .shared, hasPendingScan: $hasPendingScan)
    }
}

private struct MedicalArchiveView: View {
    let access: MedicalArchiveAccess
    let archive: MedicalArchive
    @Binding var hasPendingScan: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var items: [MedicalArchiveItem] = []
    @State private var unavailableEntries: [String] = []
    @State private var selectedUnavailable: String?
    @State private var confirmUnavailableRemoval = false
    @State private var picking = false
    @State private var choosingExportFolder = false
    @State private var exportTask: Task<Void, Never>?
    @State private var importTask: Task<Void, Never>?
    @State private var importing = false
    @State private var confirmExport = false
    @State private var exported = false
    @State private var working = false
    @State private var loaded = false
    @State private var failure: String?
    @State private var search = ""
    @State private var showingCamera = false
    @State private var cameraHelp: CameraHelp?
    @State private var scanned: Result<Data, Error>?
    @State private var pendingScan: Data?
    @State private var confirmDiscardScan = false
    @State private var scanReview: MedicalArchiveItem?
    @State private var showingPhotos = false
    @State private var photo: PhotosPickerItem?

    private enum CameraHelp: Identifiable, Equatable {
        case unavailable, denied
        var id: Self {
            self
        }
    }

    private var visible: [MedicalArchiveItem] {
        guard !search.isEmpty else { return items }
        return items.filter { $0.title.localizedCaseInsensitiveContains(search)
            || $0.category.label.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        List {
            #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--ui-testing"),
                   ProcessInfo.processInfo.arguments.contains("--medical-archive-pending-scan-fixture")
                {
                    Button("Тестовый маршрут виджета") {
                        UIApplication.shared.open(WidgetRoute(.diaper).url)
                    }
                    .accessibilityIdentifier("medical.archive.test.widget")
                }
            #endif
            if dynamicTypeSize.isAccessibilitySize {
                Text("Медицинский архив")
                    .font(.largeTitle.bold())
                    .listRowBackground(Color.clear)
                    .accessibilityHidden(true)
            }
            Section {
                Text("Файлы хранятся только на этом устройстве и не входят в резервную копию. Не удаляйте исходники.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Документы не связаны с дневником и не отправляются семье.")
                    .font(.footnote).foregroundStyle(.secondary)
                Menu {
                    Button("Сканировать документ", systemImage: "doc.viewfinder") {
                        choosingExportFolder = false
                        Task { await prepareCamera() }
                    }
                    .accessibilityIdentifier("health.archive.scan")
                    Button("Выбрать из Фото", systemImage: "photo") {
                        choosingExportFolder = false
                        showingPhotos = true
                    }
                    Button("Выбрать PDF или фото из Файлов", systemImage: "folder") {
                        choosingExportFolder = false
                        picking = true
                    }
                } label: {
                    Label("Добавить документ", systemImage: "doc.badge.plus")
                }
                .disabled(working || !loaded || pendingScan != nil)
                .accessibilityIdentifier("health.archive.add")
                Button("Экспортировать копию", systemImage: "folder.badge.plus") {
                    confirmExport = true
                }
                .disabled(working || items.isEmpty)
                .confirmationDialog("Создать копию в Файлах?", isPresented: $confirmExport, titleVisibility: .visible) {
                    Button("Выбрать папку") {
                        choosingExportFolder = true
                        picking = true
                    }
                } message: {
                    Text("""
                    В копии будут оригиналы и названия документов. Малыш не шифрует копию в выбранной папке. \
                    Не выбирайте общую папку, если не хотите раскрывать эти данные.
                    """)
                    Text(
                        "При отмене проверьте папку: незавершённая копия с пометкой INCOMPLETE может остаться, если Файлы не позволят её удалить."
                    )
                }
            }
            if working {
                ProgressView()
                if importing {
                    Button("Отменить импорт") {
                        importTask?.cancel()
                        importing = false
                    }
                    Text("Если сохранение уже началось, документ может появиться в архиве.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let failure {
                VStack(alignment: .leading) {
                    Text(failure).foregroundStyle(.secondary)
                    if !loaded {
                        Button("Повторить") { Task { await perform {} } }
                            .disabled(working)
                    }
                }
            }
            if pendingScan != nil {
                VStack(alignment: .leading) {
                    Text("Скан не сохранён. Не закрывайте экран, пока не повторите сохранение.")
                        .foregroundStyle(.secondary)
                    Button("Повторить сохранение скана", action: savePendingScan)
                        .buttonStyle(.borderless)
                        .disabled(working)
                    Button("Отбросить скан", role: .destructive) { confirmDiscardScan = true }
                        .buttonStyle(.borderless)
                        .disabled(working)
                }
            }
            if !unavailableEntries.isEmpty {
                Section("Недоступные документы") {
                    Text("Некоторые оригиналы недоступны или повреждены. Остальные документы сохранены.")
                        .foregroundStyle(.secondary)
                    Button("Обновить") { Task { await perform {} } }
                        .disabled(working)
                    ForEach(unavailableEntries, id: \.self) { entry in
                        Button {
                            selectedUnavailable = entry
                            confirmUnavailableRemoval = true
                        } label: {
                            VStack(alignment: .leading) {
                                Text("Недоступный документ")
                                Text(entry).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(working)
                    }
                }
            }
            if loaded, visible.isEmpty, !working, unavailableEntries.isEmpty {
                Text(search.isEmpty
                    ? String(localized: "В архиве пока нет документов.")
                    : String(localized: "Ничего не найдено."))
                    .foregroundStyle(.secondary)
            }
            archiveRows(visible.filter { !$0.reviewed }, title: "Входящие · На проверке")
            if search.isEmpty, loaded {
                Section("Категории") {
                    ForEach(MedicalArchiveCategory.allCases, id: \.self) { category in
                        let filed = items.filter { $0.reviewed && $0.category == category }
                        NavigationLink {
                            List {
                                if filed.isEmpty {
                                    ContentUnavailableView("Нет документов", systemImage: "folder")
                                } else {
                                    archiveRows(filed, title: "Документы")
                                }
                            }
                            .navigationTitle(category.label)
                            .privacySensitive()
                        } label: {
                            LabeledContent(category.label, value: "\(filed.count)")
                        }
                        .disabled(working)
                    }
                }
            } else {
                archiveRows(visible.filter(\.reviewed), title: "Документы")
            }
        }
        .navigationTitle("Медицинский архив")
        .navigationBarBackButtonHidden(pendingScan != nil || importing)
        .interactiveDismissDisabled(pendingScan != nil || importing)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Название или категория")
        .privacySensitive()
        .accessibilityIdentifier("health.archive")
        .task {
            await perform {
                #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--medical-archive-fixture") {
                        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 240, height: 300))
                            .pdfData { context in
                                context.beginPage()
                                ("Synthetic report" as NSString).draw(at: CGPoint(x: 20, y: 20))
                            }
                        try await archive.prepareFixtureForTesting(data, access: access)
                        if ProcessInfo.processInfo.arguments.contains("--ui-testing"),
                           ProcessInfo.processInfo.arguments.contains("--medical-archive-pending-scan-fixture")
                        {
                            pendingScan = data
                        }
                    }
                #endif
            }
        }
        .sheet(isPresented: $showingCamera, onDismiss: finishScan) {
            MedicalArchiveCamera { result in
                scanned = result
                showingCamera = false
            }
            .ignoresSafeArea()
        }
        .sheet(item: $scanReview) { item in
            NavigationStack {
                MedicalArchiveDetail(item: item, access: access, archive: archive) {
                    await perform {}
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Позже") { scanReview = nil }
                    }
                }
            }
        }
        .photosPicker(isPresented: $showingPhotos, selection: $photo, matching: .images,
                      preferredItemEncoding: .current)
        .onChange(of: photo) { _, selected in
            guard let selected else { return }
            importing = true
            importTask = Task {
                defer {
                    photo = nil
                    importing = false
                }
                var imported: MedicalArchiveItem?
                await perform {
                    guard let photo = try await selected.loadTransferable(type: MedicalArchivePhoto.self)
                    else { throw MedicalArchive.Failure.invalid }
                    try Task.checkCancellation()
                    imported = try await archive.importPhoto(photo.data, access: access)
                }
                if !Task.isCancelled {
                    scanReview = imported
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: choosingExportFolder ? [.folder] : [
            .pdf,
            .image,
        ]) { result in
            let exporting = choosingExportFolder
            if case let .failure(error) = result {
                let failure = error as NSError
                if failure.domain == NSCocoaErrorDomain, failure.code == NSUserCancelledError {
                    return
                }
            }
            if !exporting {
                importing = true
            }
            let operation = Task {
                defer {
                    if !exporting {
                        importing = false
                    }
                }
                await perform(exporting: exporting) {
                    if exporting {
                        try await archive.export(to: result.get(), access: access)
                        exported = true
                    } else {
                        try await archive.importFile(result.get(), access: access)
                    }
                }
            }
            if exporting {
                exportTask = operation
            } else {
                importTask = operation
            }
        }
        .onDisappear {
            exportTask?.cancel()
            importTask?.cancel()
        }
        .onAppear {
            if loaded, !working {
                Task { await perform {} }
            }
        }
        .onChange(of: pendingScan != nil || importing) { _, blocked in hasPendingScan = blocked }
        .alert("Отбросить несохранённый скан?", isPresented: $confirmDiscardScan) {
            Button("Отмена", role: .cancel) {}
            Button("Отбросить", role: .destructive) { pendingScan = nil }
        } message: {
            Text("Несохранённый скан будет потерян.")
        }
        .alert("Удалить недоступный документ?", isPresented: $confirmUnavailableRemoval,
               presenting: selectedUnavailable)
        { entry in
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) {
                Task {
                    await perform {
                        try await archive.removeUnavailable(entry, access: access)
                    }
                }
            }
        } message: { _ in
            Text(
                "Возможно, файл станет доступен после разблокировки устройства. Удаление необратимо и удалит локальную копию."
            )
        }
        .alert("Копия создана в выбранной папке", isPresented: $exported) {
            Button("Готово", role: .cancel) {}
        } message: {
            Text("Если папка облачная, отправку копии завершает её приложение. Малыш не проверяет её загрузку.")
        }
        .alert(
            cameraHelp == .denied ? String(localized: "Нет доступа к камере") : String(localized: "Камера недоступна"),
            isPresented: Binding(get: { cameraHelp != nil }, set: {
                if !$0 {
                    cameraHelp = nil
                }
            })
        ) {
            if cameraHelp == .denied {
                Button("Открыть Настройки") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
            }
            Button("Готово", role: .cancel) {}
        } message: {
            Text("Можно выбрать документ из Фото или Файлов.")
        }
    }

    @MainActor private func prepareCamera() async {
        #if targetEnvironment(simulator)
            cameraHelp = .unavailable
        #else
            guard VNDocumentCameraViewController.isSupported else {
                cameraHelp = .unavailable
                return
            }
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard (try? access.check()) != nil else { return }
            if allowed {
                showingCamera = true
            } else {
                cameraHelp = .denied
            }
        #endif
    }

    private func finishScan() {
        guard let scanned else { return }
        self.scanned = nil
        switch scanned {
        case let .failure(error):
            if (error as? MedicalArchive.Failure) == .tooLarge {
                failure = String(localized: "Скан слишком большой. Разделите его на части или выберите PDF из Файлов.")
            } else {
                failure = String(localized: "Не удалось отсканировать. Проверьте доступ к камере или выберите файл.")
            }
        case let .success(data):
            pendingScan = data
            savePendingScan()
        }
    }

    private func savePendingScan() {
        guard let data = pendingScan else { return }
        Task {
            var imported: MedicalArchiveItem?
            await perform {
                do {
                    imported = try await archive.importScan(data, access: access)
                } catch MedicalArchive.Failure.duplicate {
                    pendingScan = nil
                }
            }
            if imported != nil {
                pendingScan = nil
            }
            scanReview = imported
        }
    }

    @ViewBuilder private func archiveRows(_ rows: [MedicalArchiveItem], title: LocalizedStringKey) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { item in
                    NavigationLink {
                        MedicalArchiveDetail(item: item, access: access, archive: archive) {
                            await perform {}
                        }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(item.title)
                            Text(item.reviewed ? item.category.label : String(localized: "Сведения не подтверждены"))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(working)
                }
            }
        }
    }

    @MainActor private func perform(exporting: Bool = false, _ operation: () async throws -> Void) async {
        guard !working else { return }
        working = true
        defer { finishWorking() }
        failure = nil
        do {
            try await operation()
            try await refreshArchive()
        } catch is CancellationError {
            failure = exporting
                ? String(localized: "Экспорт отменён. Проверьте выбранную папку перед повторной попыткой.")
                : nil
        } catch MedicalArchive.Failure.duplicate {
            failure = String(localized: "Такой файл уже в архиве.")
        } catch MedicalArchive.Failure.tooLarge {
            failure = String(localized: "Выберите файл не больше 15 МБ.")
        } catch MedicalArchive.Failure.emptyExport {
            failure = String(localized: "В архиве больше нет документов для экспорта.")
        } catch MedicalArchive.Failure.incompleteExport {
            failure = String(localized: """
            Не удалось удалить незавершённую копию. Проверьте выбранную папку и удалите её вручную.
            """)
        } catch MedicalArchive.Failure.damagedArchive {
            try? await refreshArchive()
            failure = String(localized: "Не удалось экспортировать все оригиналы: некоторые недоступны или повреждены.")
        } catch MedicalArchive.Failure.invalid {
            failure = choosingExportFolder
                ? String(localized: "Не удалось создать копию в выбранной папке.")
                : String(localized: "Не удалось прочитать файл. Выберите изображение или PDF без пароля.")
        } catch {
            failure = String(localized: "Не удалось открыть архив или сохранить документ.")
        }
    }

    private func finishWorking() {
        working = false
    }

    @MainActor private func refreshArchive() async throws {
        let snapshot = try await archive.inspection(access)
        items = snapshot.items
        unavailableEntries = snapshot.unavailableEntries
        loaded = true
    }
}

private struct MedicalArchiveDetail: View {
    let item: MedicalArchiveItem
    let access: MedicalArchiveAccess
    let archive: MedicalArchive
    let changed: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var title = ""
    @State private var category = MedicalArchiveCategory.other
    @State private var documentDate = ""
    @State private var data: Data?
    @State private var failed = false
    @State private var saving = false
    @State private var confirmRemoval = false
    @State private var suggestion: MedicalArchiveSuggestion?
    @State private var recognitionFailed = false
    @State private var recognizing = false

    var body: some View {
        Form {
            Section("Сведения") {
                HealthInputField(label: "Название", text: $title)
                Button("Распознать первую страницу", systemImage: "text.viewfinder") {
                    Task { await recognize() }
                }.disabled(saving || data == nil)
                if recognizing {
                    ProgressView("Распознавание на устройстве…")
                }
                if let suggestion {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Предложение распознавания").font(.footnote.bold())
                        Text(suggestion.summary).foregroundStyle(.secondary)
                        Text(suggestion.title)
                        if let date = suggestion.documentDate {
                            Text("Возможная дата: \(date)")
                        }
                        Button("Подставить предложение") {
                            title = suggestion.title
                            if let suggested = suggestion.category {
                                category = suggested
                            }
                            if let date = suggestion.documentDate {
                                documentDate = date
                            }
                            self.suggestion = nil
                        }
                    }
                }
                if recognitionFailed {
                    Text("Не нашли текст. Название и категорию можно указать вручную.").foregroundStyle(.secondary)
                }
                Picker("Категория", selection: $category) {
                    ForEach(MedicalArchiveCategory.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                HealthInputField(
                    label: "Дата документа (необязательно)",
                    text: $documentDate,
                    prompt: "ГГГГ-ММ-ДД",
                    autocorrectionDisabled: true
                )
                if !documentDate.isEmpty, !MedicalArchiveDocumentDate.isValid(documentDate) {
                    Text("Проверьте дату или оставьте поле пустым.").foregroundStyle(.secondary)
                }
                Label("Папка архива: \(category.label)", systemImage: "folder")
                    .foregroundStyle(.secondary)
                Button("Подтвердить и сохранить", action: save)
                    .disabled(saving || data == nil || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || (!documentDate.isEmpty && !MedicalArchiveDocumentDate.isValid(documentDate)))
            }
            if let data, scenePhase == .active {
                Section("Оригинал") {
                    if item.kind == .pdf {
                        MedicalArchivePDF(data: data).frame(height: 360)
                    } else if let thumbnail = LocalMedicalDocumentRecognition.image(data) {
                        Image(uiImage: UIImage(cgImage: thumbnail)).resizable().scaledToFit()
                            .accessibilityLabel("Документ")
                    }
                }
            }
            if failed {
                Text("Не удалось выполнить действие.").foregroundStyle(.secondary)
            }
            Section {
                Button("Удалить из архива", role: .destructive) { confirmRemoval = true }
                    .disabled(saving)
                    .alert("Удалить копию из архива?", isPresented: $confirmRemoval) {
                        Button("Отмена", role: .cancel) {}
                        Button("Удалить", role: .destructive) {
                            update { try await archive.remove(item, access: access) }
                        }
                    }
            }
        }
        .navigationTitle("Документ")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .task {
            title = item.title
            category = item.category
            documentDate = item.documentDate ?? ""
            do {
                data = try await archive.original(item, access: access)
                if !item.reviewed {
                    await recognize()
                }
            } catch { failed = true }
        }
    }

    @MainActor private func recognize() async {
        guard !saving else { return }
        saving = true
        recognizing = true
        recognitionFailed = false
        defer {
            recognizing = false
            saving = false
        }
        do {
            suggestion = try await archive.suggestFiling(item, access: access)
            recognitionFailed = suggestion == nil
        } catch {
            recognitionFailed = true
        }
    }

    private func save() {
        let title = title
        let category = category
        let date = documentDate.isEmpty ? nil : documentDate
        update { try await archive.review(item, title: title, category: category,
                                          documentDate: date, access: access) }
    }

    @MainActor private func update(_ operation: @escaping () async throws -> Void) {
        guard !saving else { return }
        saving = true
        failed = false
        Task {
            defer { saving = false }
            do {
                try await operation()
                await changed()
                dismiss()
            } catch { failed = true }
        }
    }
}

struct MedicalArchivePDF: UIViewRepresentable {
    let data: Data
    func makeUIView(context _: Context) -> PDFView {
        let view = PDFView()
        view.document = PDFDocument(data: data)
        view.autoScales = true
        return view
    }

    func updateUIView(_: PDFView, context _: Context) {}
}
