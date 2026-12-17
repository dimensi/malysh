import PDFKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

struct MedicalArchiveRoute: View {
    let store: HealthStore
    let babyID: UUID
    let epoch: UUID

    var body: some View {
        if store.babyID == babyID, let access = store.documentArchiveAccess(epoch: epoch) {
            MedicalArchiveView(access: access)
        } else {
            ContentUnavailableView("Архив недоступен", systemImage: "lock")
        }
    }
}

private struct MedicalArchiveView: View {
    let access: HealthAccess
    @State private var items: [MedicalArchiveItem] = []
    @State private var picking = false
    @State private var choosingExportFolder = false
    @State private var confirmExport = false
    @State private var exported = false
    @State private var working = false
    @State private var loaded = false
    @State private var failure: String?
    @State private var search = ""
    @State private var showingCamera = false
    @State private var scanned: Result<Data, Error>?
    @State private var scanReview: MedicalArchiveItem?
    @State private var showingPhotos = false
    @State private var photo: PhotosPickerItem?

    private var visible: [MedicalArchiveItem] {
        guard !search.isEmpty else { return items }
        return items.filter { $0.title.localizedCaseInsensitiveContains(search)
                           || $0.category.label.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            Section {
                Text("Файлы хранятся только на этом устройстве и не входят в резервную копию. Не удаляйте исходники.")
                    .font(.footnote).foregroundStyle(.secondary)
                Menu {
                    if VNDocumentCameraViewController.isSupported {
                        Button("Сканировать документ", systemImage: "doc.viewfinder") {
                            showingCamera = true
                        }
                        .accessibilityIdentifier("health.archive.scan")
                    }
                    Button("Выбрать из Фото", systemImage: "photo") { showingPhotos = true }
                    Button("Выбрать PDF или фото из Файлов", systemImage: "folder") {
                        choosingExportFolder = false
                        picking = true
                    }
                } label: {
                    Label("Добавить документ", systemImage: "doc.badge.plus")
                }
                .disabled(working || !loaded)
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
                    Text("В копии будут оригиналы и названия документов. Малыш не шифрует копию в выбранной папке. Не выбирайте общую папку, если не хотите раскрывать эти данные.")
                }
            }
            if working, items.isEmpty { ProgressView() }
            if let failure { Text(failure).foregroundStyle(.secondary) }
            if loaded, visible.isEmpty, !working {
                Text(search.isEmpty ? "В архиве пока нет документов." : "Ничего не найдено.")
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
                    }
                }
            } else {
                archiveRows(visible.filter(\.reviewed), title: "Документы")
            }
        }
        .navigationTitle("Медицинский архив")
        .searchable(text: $search, prompt: "Название или категория")
        .privacySensitive()
        .accessibilityIdentifier("health.archive")
        .task { await perform {} }
        .sheet(isPresented: $showingCamera, onDismiss: finishScan) {
            MedicalArchiveCamera { result in
                scanned = result
                showingCamera = false
            }
            .ignoresSafeArea()
        }
        .sheet(item: $scanReview) { item in
            NavigationStack {
                MedicalArchiveDetail(item: item, access: access) { await perform {} }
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
            Task {
                defer { photo = nil }
                var imported: MedicalArchiveItem?
                await perform {
                    guard let bytes = try await selected.loadTransferable(type: Data.self)
                    else { throw MedicalArchive.Failure.invalid }
                    imported = try await MedicalArchive.shared.importPhoto(bytes, access: access)
                }
                scanReview = imported
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: choosingExportFolder ? [.folder] : [.pdf, .image]) { result in
            let exporting = choosingExportFolder
            Task {
                await perform {
                    if exporting {
                        try await MedicalArchive.shared.export(to: result.get(), access: access)
                        exported = true
                    } else {
                        try await MedicalArchive.shared.importFile(result.get(), access: access)
                    }
                }
            }
        }
        .alert("Копия создана в выбранной папке", isPresented: $exported) {
            Button("Готово", role: .cancel) {}
        } message: {
            Text("Если папка облачная, отправку копии завершает её приложение. Малыш не проверяет её загрузку.")
        }
    }

    private func finishScan() {
        guard let scanned else { return }
        self.scanned = nil
        switch scanned {
        case let .failure(error):
            if (error as? MedicalArchive.Failure) == .tooLarge {
                failure = "Скан слишком большой. Разделите его на части или выберите PDF из Файлов."
            } else {
                failure = "Не удалось отсканировать. Проверьте доступ к камере или выберите файл."
            }
        case .success(let data):
            Task {
                var imported: MedicalArchiveItem?
                await perform { imported = try await MedicalArchive.shared.importScan(data, access: access) }
                scanReview = imported
            }
        }
    }

    @ViewBuilder private func archiveRows(_ rows: [MedicalArchiveItem], title: String) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { item in
                    NavigationLink {
                        MedicalArchiveDetail(item: item, access: access) { await perform {} }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(item.title)
                            Text(item.category.label).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    @MainActor private func perform(_ operation: () async throws -> Void) async {
        guard !working else { return }
        working = true
        defer { working = false }
        failure = nil
        do {
            try await operation()
            items = try await MedicalArchive.shared.items(access)
            loaded = true
        } catch MedicalArchive.Failure.duplicate {
            failure = "Такой файл уже в архиве."
        } catch MedicalArchive.Failure.tooLarge {
            failure = "Выберите файл не больше 15 МБ."
        } catch MedicalArchive.Failure.emptyExport {
            failure = "В архиве больше нет документов для экспорта."
            items = []
        } catch MedicalArchive.Failure.invalid {
            failure = choosingExportFolder ? "Не удалось создать копию в выбранной папке." : "Не удалось прочитать файл. Выберите изображение или PDF без пароля."
        } catch {
            failure = "Не удалось открыть архив или сохранить документ."
        }
    }
}

private struct MedicalArchiveDetail: View {
    let item: MedicalArchiveItem
    let access: HealthAccess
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

    var body: some View {
        Form {
            Section("Сведения") {
                TextField("Название", text: $title)
                Button("Распознать первую страницу", systemImage: "text.viewfinder") {
                    Task { await recognize() }
                }.disabled(saving || data == nil)
                if let suggestion {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Предложение распознавания").font(.footnote.bold())
                        Text(suggestion.summary).foregroundStyle(.secondary)
                        Text(suggestion.title)
                        if let date = suggestion.documentDate { Text("Возможная дата: \(date)") }
                        Button("Подставить предложение") {
                            title = suggestion.title
                            if let suggested = suggestion.category { category = suggested }
                            if let date = suggestion.documentDate { documentDate = date }
                            self.suggestion = nil
                        }
                    }
                }
                if recognitionFailed { Text("Не нашли текст. Название и категорию можно указать вручную.").foregroundStyle(.secondary) }
                Picker("Категория", selection: $category) {
                    ForEach(MedicalArchiveCategory.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                TextField("Дата документа, ГГГГ-ММ-ДД (необязательно)", text: $documentDate)
                    .autocorrectionDisabled()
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
                        Image(uiImage: UIImage(cgImage: thumbnail)).resizable().scaledToFit().accessibilityLabel("Документ")
                    }
                }
            }
            if failed { Text("Не удалось выполнить действие.").foregroundStyle(.secondary) }
            Section {
                Button("Удалить из архива", role: .destructive) { confirmRemoval = true }
                    .disabled(saving)
                    .alert("Удалить копию из архива?", isPresented: $confirmRemoval) {
                        Button("Отмена", role: .cancel) {}
                        Button("Удалить", role: .destructive) {
                            update { try await MedicalArchive.shared.remove(item, access: access) }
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
                data = try await MedicalArchive.shared.original(item, access: access)
                if !item.reviewed { await recognize() }
            } catch { failed = true }
        }

    }

    @MainActor private func recognize() async {
        guard !saving else { return }
        saving = true
        recognitionFailed = false
        defer { saving = false }
        do {
            suggestion = try await MedicalArchive.shared.suggestFiling(item, access: access)
            recognitionFailed = suggestion == nil
        } catch {
            recognitionFailed = true
        }
    }

    private func save() {
        let title = title
        let category = category
        let date = documentDate.isEmpty ? nil : documentDate
        update { try await MedicalArchive.shared.review(item, title: title, category: category,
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

private struct MedicalArchivePDF: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = PDFDocument(data: data)
        view.autoScales = true
        return view
    }
    func updateUIView(_ uiView: PDFView, context: Context) {}
}
