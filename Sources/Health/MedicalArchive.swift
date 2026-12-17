import CryptoKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum MedicalArchiveCategory: String, Codable, CaseIterable, Sendable {
    case labs, visits, exams, treatments, vaccines, discharge, other

    var label: String {
        switch self {
        case .labs: "Анализы"
        case .visits: "Осмотры и заключения"
        case .exams: "Обследования"
        case .treatments: "Лечение и препараты"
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
    var documentDate: String? = nil
}

actor MedicalArchive {
    static let shared = MedicalArchive()
    static let maxBytes = 15 * 1_024 * 1_024
    enum Failure: Error, Equatable { case tooLarge, invalid, duplicate, emptyExport }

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
        _ = try store(try read.get(), title: url.deletingPathExtension().lastPathComponent, access: access)
    }

    func importScan(_ data: Data, access: HealthAccess) throws -> MedicalArchiveItem {
        try store(data, title: "Скан документа", access: access)
    }

    func importPhoto(_ data: Data, access: HealthAccess) throws -> MedicalArchiveItem {
        try store(data, title: "Фото документа", access: access)
    }

    private func store(_ data: Data, title: String, access: HealthAccess) throws -> MedicalArchiveItem {
        try access.check()
        guard data.count <= Self.maxBytes else { throw Failure.tooLarge }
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
        let name = String(title.prefix(160))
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
        return item
    }

    func original(_ item: MedicalArchiveItem, access: HealthAccess) throws -> Data {
        let url = try directory(access).appendingPathComponent(item.id.uuidString)
            .appendingPathComponent("original")
        let data = try Data(contentsOf: url)
        try access.check()
        return data
    }

    func suggestTitle(_ item: MedicalArchiveItem, access: HealthAccess) throws -> String? {
        try suggestFiling(item, access: access)?.title
    }

    func suggestFiling(_ item: MedicalArchiveItem, access: HealthAccess) throws -> MedicalArchiveSuggestion? {
        let data = try original(item, access: access)
        let suggestion = try LocalMedicalDocumentRecognition.suggestion(data, kind: item.kind)
        try access.check()
        return suggestion
    }

    func review(_ item: MedicalArchiveItem, title: String, category: MedicalArchiveCategory,
                documentDate: String? = nil, access: HealthAccess) throws {
        let clean = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !clean.isEmpty, documentDate.map(MedicalArchiveDocumentDate.isValid) != false,
              var saved = try items(access).first(where: { $0.id == item.id })
        else { throw Failure.invalid }
        saved.title = clean
        saved.category = category
        saved.documentDate = documentDate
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

