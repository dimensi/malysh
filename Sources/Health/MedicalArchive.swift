import CryptoKit
import Foundation
import ImageIO
import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

enum MedicalArchiveCategory: String, Codable, CaseIterable, Sendable {
    case labs, visits, exams, vaccines, discharge, other

    var label: String {
        switch self {
        case .labs: "Анализы"
        case .visits: "Осмотры и заключения"
        case .exams: "Обследования"
        case .vaccines: "Прививки"
        case .discharge: "Выписки"
        case .other: "Другое"
        }
    }
}

struct MedicalArchiveItem: Codable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case pdf, image }
    let id: UUID
    let kind: Kind
    let fingerprint: String
    let added: Date
    var title: String
    var category: MedicalArchiveCategory
    var reviewed: Bool
}

actor MedicalArchive {
    static let shared = MedicalArchive()
    static let maxBytes = 15 * 1_024 * 1_024
    enum Failure: Error { case tooLarge, invalid, duplicate, emptyExport }

    private let root: URL?
    init(root: URL? = nil) { self.root = root }

    private func directory(_ access: HealthAccess) throws -> URL {
        try access.check()
        let manager = FileManager.default
        let base = try baseDirectory()
        let scope = scopeFolder(access.scope)
        let folder = base.appendingPathComponent(scope, isDirectory: true)
            .appendingPathComponent(access.babyID.uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        var excluded = base
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
        return folder
    }

    private func baseDirectory() throws -> URL {
        if let root { return root }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: true)
            .appendingPathComponent("MedicalArchive", isDirectory: true)
    }

    private func scopeFolder(_ scope: String) -> String {
        SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func purge(_ ids: Set<UUID>?, scopes: Set<String>) throws {
        let base = try baseDirectory()
        let files = FileManager.default
        for scope in scopes {
            let folder = base.appendingPathComponent(scopeFolder(scope), isDirectory: true)
            let targets = ids?.map { folder.appendingPathComponent($0.uuidString, isDirectory: true) } ?? [folder]
            for target in targets {
                do { try files.removeItem(at: target) }
                catch let error as NSError where error.domain == NSCocoaErrorDomain
                    && error.code == NSFileNoSuchFileError { }
            }
        }
    }

    func items(_ access: HealthAccess) throws -> [MedicalArchiveItem] {
        let folder = try directory(access)
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                           options: [.skipsHiddenFiles])
            .filter { UUID(uuidString: $0.lastPathComponent) != nil }
            .map {
                let item = try JSONDecoder().decode(MedicalArchiveItem.self,
                    from: Data(contentsOf: $0.appendingPathComponent("metadata.json")))
                guard item.id.uuidString == $0.lastPathComponent else { throw Failure.invalid }
                return item
            }.sorted { $0.added > $1.added }
    }

    func importFile(_ url: URL, access: HealthAccess) throws {
        try access.check()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var read: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { source in
            read = Result {
                guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                else { throw Failure.invalid }
                let handle = try FileHandle(forReadingFrom: source)
                defer { try? handle.close() }
                var data = Data()
                while let chunk = try handle.read(upToCount: min(65_536, Self.maxBytes + 1 - data.count)), !chunk.isEmpty {
                    data.append(chunk)
                    if data.count > Self.maxBytes { throw Failure.tooLarge }
                }
                return data
            }
        }
        if let error { throw error }
        guard let read else { throw Failure.invalid }
        let data = try read.get()
        let kind: MedicalArchiveItem.Kind
        if data.starts(with: Data("%PDF-".utf8)), let pdf = PDFDocument(data: data),
           !pdf.isLocked, pdf.pageCount > 0 {
            kind = .pdf
        } else if let image = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(image) > 0,
                  let type = CGImageSourceGetType(image), UTType(type as String)?.conforms(to: .image) == true {
            kind = .image
        } else {
            throw Failure.invalid
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard try !items(access).contains(where: { $0.fingerprint == digest }) else { throw Failure.duplicate }
        let name = String(url.deletingPathExtension().lastPathComponent.prefix(160))
        let item = MedicalArchiveItem(id: UUID(), kind: kind, fingerprint: digest, added: Date(),
                                      title: name.isEmpty ? "Документ" : name, category: .other, reviewed: false)
        let folder = try directory(access)
        let draft = folder.appendingPathComponent(".\(item.id.uuidString)", isDirectory: true)
        let final = folder.appendingPathComponent(item.id.uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: draft, withIntermediateDirectories: false,
                               attributes: [.protectionKey: FileProtectionType.complete])
        defer { try? fm.removeItem(at: draft) }
        try data.write(to: draft.appendingPathComponent("original"), options: [.atomic, .completeFileProtection])
        try JSONEncoder().encode(item).write(to: draft.appendingPathComponent("metadata.json"),
                                             options: [.atomic, .completeFileProtection])
        try access.check()
        try fm.moveItem(at: draft, to: final)
    }

    func original(_ item: MedicalArchiveItem, access: HealthAccess) throws -> Data {
        let url = try directory(access).appendingPathComponent(item.id.uuidString)
            .appendingPathComponent("original")
        let data = try Data(contentsOf: url)
        try access.check()
        return data
    }

    func suggestTitle(_ item: MedicalArchiveItem, access: HealthAccess) throws -> String? {
        let data = try original(item, access: access)
        let suggestion = try LocalMedicalDocumentRecognition.firstLine(data, kind: item.kind)
        try access.check()
        return suggestion
    }

    func review(_ item: MedicalArchiveItem, title: String, category: MedicalArchiveCategory,
                access: HealthAccess) throws {
        let clean = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !clean.isEmpty, var saved = try items(access).first(where: { $0.id == item.id })
        else { throw Failure.invalid }
        saved.title = clean
        saved.category = category
        saved.reviewed = true
        let url = try directory(access).appendingPathComponent(item.id.uuidString)
            .appendingPathComponent("metadata.json")
        try access.check()
        try JSONEncoder().encode(saved).write(to: url, options: [.atomic, .completeFileProtection])
    }

    func remove(_ item: MedicalArchiveItem, access: HealthAccess) throws {
        let url = try directory(access).appendingPathComponent(item.id.uuidString)
        try access.check()
        try FileManager.default.removeItem(at: url)
    }
}

extension MedicalArchive {
    func export(to destination: URL, access: HealthAccess) throws {
        let entries = try items(access)
        guard !entries.isEmpty else { throw Failure.emptyExport }
        let temp = try baseDirectory().appendingPathComponent(".export-\(UUID().uuidString)", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: temp, withIntermediateDirectories: false,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        defer { try? manager.removeItem(at: temp) }
        let paths = try MedicalArchivePortable.stage(entries, at: temp) { try original($0, access: access) }
        guard destination.startAccessingSecurityScopedResource() else { throw Failure.invalid }
        defer { destination.stopAccessingSecurityScopedResource() }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: destination, options: [], error: &coordinationError) { folder in
            result = Result {
                try access.check()
                let properties = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard properties.isDirectory == true, properties.isSymbolicLink != true else { throw Failure.invalid }
                let target = folder.appendingPathComponent("Malysh-medical-archive-\(UUID().uuidString)", isDirectory: true)
                try manager.createDirectory(at: target, withIntermediateDirectories: false)
                do {
                    for path in paths {
                        try access.check()
                        let from = temp.appendingPathComponent(path)
                        let to = target.appendingPathComponent(path)
                        try manager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try manager.copyItem(at: from, to: to)
                        let expected = try Data(contentsOf: from)
                        guard try Data(contentsOf: to) == expected else { throw Failure.invalid }
                    }
                    try access.check()
                    let sourceManifest = temp.appendingPathComponent("manifest.json")
                    let copiedManifest = target.appendingPathComponent("manifest.json")
                    try manager.copyItem(at: sourceManifest, to: copiedManifest)
                    guard try Data(contentsOf: copiedManifest) == Data(contentsOf: sourceManifest)
                    else { throw Failure.invalid }
                } catch {
                    // Never remove the selected location or any older archive.
                    try? manager.removeItem(at: target)
                    throw error
                }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw Failure.invalid }
        try result.get()
    }
}

enum MedicalArchivePortable {
    struct Manifest: Codable {
        var format = "malysh.medical-archive"
        var schemaVersion = 1
        let createdAt: Date
        let documents: [Document]
    }

    struct Document: Codable {
        let id: UUID
        let title: String
        let category: MedicalArchiveCategory
        let reviewed: Bool
        let importedAt: Date
        let original: Original
    }

    struct Original: Codable {
        let path: String
        let mimeType: String
        let byteCount: Int
        let sha256: String
    }

    static func stage(_ entries: [MedicalArchiveItem], at root: URL,
                      read: (MedicalArchiveItem) throws -> Data) throws -> [String] {
        let fm = FileManager.default
        var paths = ["README.txt", "index.csv"]
        var documents: [Document] = []
        var rows = ["date,category,title,reviewed,path"]
        for item in entries {
            let data = try read(item)
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard data.count <= MedicalArchive.maxBytes, hash == item.fingerprint else {
                throw MedicalArchive.Failure.invalid
            }
            let type: UTType
            if item.kind == .pdf {
                type = .pdf
            } else if let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let identifier = CGImageSourceGetType(source),
                      let image = UTType(identifier as String), image.conforms(to: .image) {
                type = image
            } else {
                throw MedicalArchive.Failure.invalid
            }
            guard let mime = type.preferredMIMEType, let ext = type.preferredFilenameExtension,
                  !ext.isEmpty, ext.utf8.count <= 12,
                  ext.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
            else { throw MedicalArchive.Failure.invalid }
            let basename = safeBase(item.title)
            let path = "documents/\(item.category.rawValue)/undated-\(basename)--\(item.id.uuidString.lowercased()).\(ext)"
            guard !paths.contains(path) else { throw MedicalArchive.Failure.duplicate }
            let file = root.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileProtectionType.complete])
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            paths.append(path)
            documents.append(Document(id: item.id, title: item.title, category: item.category,
                reviewed: item.reviewed, importedAt: item.added,
                original: Original(path: path, mimeType: mime, byteCount: data.count, sha256: hash)))
            rows.append(["", item.category.label, item.title, item.reviewed ? "yes" : "no", path]
                .map(csvCell).joined(separator: ","))
        }
        let readme = "Медицинский архив Малыша\\n\\nОригиналы находятся в documents. index.csv — список для чтения; manifest.json — метаданные и SHA-256. Копия содержит личные данные и не зашифрована самим приложением.\\n".replacingOccurrences(of: "\\n", with: "\n")
        try Data(readme.utf8).write(to: root.appendingPathComponent("README.txt"),
                                    options: [.atomic, .completeFileProtection])
        try Data((rows.joined(separator: "\r\n") + "\r\n").utf8)
            .write(to: root.appendingPathComponent("index.csv"), options: [.atomic, .completeFileProtection])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Manifest(createdAt: Date(), documents: documents))
            .write(to: root.appendingPathComponent("manifest.json"), options: [.atomic, .completeFileProtection])
        return paths
    }

    private static func safeBase(_ title: String) -> String {
        let scalars = title.precomposedStringWithCanonicalMapping.unicodeScalars.prefix(40)
        let result = scalars.reduce(into: "") { value, scalar in
            if CharacterSet.alphanumerics.contains(scalar) { value.unicodeScalars.append(scalar) }
            else if !value.isEmpty, value.last != "-" { value.append("-") }
        }.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return result.isEmpty ? "document" : result
    }

    private static func csvCell(_ string: String) -> String {
        let visible = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = (visible.first.map { "=+-@".contains($0) } == true ? "'" : "") + string
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

private enum LocalMedicalDocumentRecognition {
    static func image(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ] as CFDictionary)
    }

    static func firstLine(_ data: Data, kind: MedicalArchiveItem.Kind) throws -> String? {
        let image: CGImage?
        if kind == .pdf {
            guard let page = PDFDocument(data: data)?.page(at: 0) else { return nil }
            if let line = cleaned(page.string) { return line }
            image = page.thumbnail(of: CGSize(width: 1400, height: 1800), for: .mediaBox).cgImage
        } else {
            image = self.image(data)
        }
        guard let image else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = try request.supportedRecognitionLanguages()
        let languages = ["ru-RU", "en-US"].filter(supported.contains)
        if !languages.isEmpty { request.recognitionLanguages = languages }
        try VNImageRequestHandler(cgImage: image).perform([request])
        return request.results?.lazy.compactMap { cleaned($0.topCandidates(1).first?.string) }.first
    }

    private static func cleaned(_ text: String?) -> String? {
        guard let line = text?.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) else { return nil }
        return String(line.prefix(160))
    }
}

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
                Button("Добавить документ", systemImage: "doc.badge.plus") { choosingExportFolder = false; picking = true }
                    .disabled(working || !loaded)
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
            archiveRows(visible.filter { !$0.reviewed }, title: "На проверке")
            archiveRows(visible.filter(\.reviewed), title: "Документы")
        }
        .navigationTitle("Медицинский архив")
        .searchable(text: $search, prompt: "Название или категория")
        .privacySensitive()
        .accessibilityIdentifier("health.archive")
        .task { await perform {} }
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
    @State private var data: Data?
    @State private var failed = false
    @State private var saving = false
    @State private var confirmRemoval = false
    @State private var suggestion: String?
    @State private var recognitionFailed = false

    var body: some View {
        Form {
            Section("Сведения") {
                TextField("Название", text: $title)
                Button("Распознать первую страницу", systemImage: "text.viewfinder") {
                    saving = true
                    recognitionFailed = false
                    Task {
                        defer { saving = false }
                        do {
                            suggestion = try await MedicalArchive.shared.suggestTitle(item, access: access)
                            recognitionFailed = suggestion == nil
                        } catch { recognitionFailed = true }
                    }
                }.disabled(saving || data == nil)
                if let suggestion {
                    Text(suggestion).foregroundStyle(.secondary)
                    Button("Использовать как название") { title = suggestion; self.suggestion = nil }
                }
                if recognitionFailed { Text("Не нашли текст. Название можно ввести вручную.").foregroundStyle(.secondary) }
                Picker("Категория", selection: $category) {
                    ForEach(MedicalArchiveCategory.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Button("Сохранить", action: save)
                    .disabled(saving || data == nil || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
            do { data = try await MedicalArchive.shared.original(item, access: access) }
            catch { failed = true }
        }

    }

    private func save() {
        let title = title
        let category = category
        update { try await MedicalArchive.shared.review(item, title: title, category: category, access: access) }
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
