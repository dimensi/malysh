import CryptoKit
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum MedicalArchiveCategory: String, Codable, CaseIterable, Sendable {
    case labs, visits, exams, treatments, vaccines, discharge, other

    var label: String {
        switch self {
        case .labs: String(localized: "Анализы")
        case .visits: String(localized: "Осмотры и заключения")
        case .exams: String(localized: "Обследования")
        case .treatments: String(localized: "Лечение и препараты")
        case .vaccines: String(localized: "Прививки")
        case .discharge: String(localized: "Выписки")
        case .other: String(localized: "Другое")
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
    var documentDate: String?
}

actor MedicalArchive {
    static let shared = MedicalArchive()
    static let maxBytes = 15 * 1024 * 1024
    enum Failure: Error, Equatable { case tooLarge, invalid, duplicate, emptyExport, incompleteExport, damagedArchive }

    struct Inspection: Sendable {
        let items: [MedicalArchiveItem]
        let unavailableOriginals: Int
    }

    private let root: URL?
    init(root: URL? = nil) {
        self.root = root
    }

    private func directory(_ access: HealthAccess) throws -> URL {
        try access.check()
        let manager = FileManager.default
        let base = try baseDirectory()
        let archiveScope = try access.archiveScope()
        let scope = scopeFolder(archiveScope)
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
        if let root {
            return root
        }
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: true)
            .appendingPathComponent("MedicalArchive", isDirectory: true)
    }

    private nonisolated static func scopeFolder(_ scope: String) -> String {
        SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain
            && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)
    }

    private nonisolated static func exists(_ url: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch where isMissing(error) {
            return false
        }
    }

    private func scopeFolder(_ scope: String) -> String {
        Self.scopeFolder(scope)
    }

    func bindingRoot() throws -> URL {
        try baseDirectory()
    }

    /// The original stays in the local-mode folder; the marker authorizes only
    /// the first confirmed owner to see it again after the Health DB is bound.
    nonisolated static func prepareFirstBinding(root: URL, access: HealthAccess, adopted: Bool) throws {
        try access.check()
        let local = root.appendingPathComponent(scopeFolder("local"), isDirectory: true)
            .appendingPathComponent(access.babyID.uuidString, isDirectory: true)
        let manager = FileManager.default
        let entries: [URL]
        do {
            entries = try manager.contentsOfDirectory(at: local, includingPropertiesForKeys: nil)
        } catch where isMissing(error) {
            return
        }
        let prefix = ".first-owner-"
        let marker = local.appendingPathComponent(prefix + scopeFolder(access.scope))
        let existingMarkers = entries.filter { $0.lastPathComponent.hasPrefix(prefix) }
        if adopted, existingMarkers.isEmpty {
            try access.check()
            try Data().write(to: marker, options: [.atomic, .completeFileProtection])
        }
        try access.check()
    }

    func configureScope(_ access: HealthAccess, bound: Bool) throws {
        var scope = access.scope
        if access.localMode {
            let local = try baseDirectory().appendingPathComponent(scopeFolder("local"), isDirectory: true)
                .appendingPathComponent(access.babyID.uuidString, isDirectory: true)
            let manager = FileManager.default
            let exists = try Self.exists(local)
            let entries = exists ? try manager.contentsOfDirectory(at: local, includingPropertiesForKeys: nil) : []
            let markers = entries.filter { $0.lastPathComponent.hasPrefix(".first-owner-") }
            if access.scope == "local" {
                if !markers.isEmpty {
                    try access.blockArchive(.needsAccount)
                    return
                }
                scope = "local"
            } else if exists, markers.isEmpty, !bound {
                let marker = local.appendingPathComponent(".first-owner-" + scopeFolder(access.scope))
                try access.check()
                try Data().write(to: marker, options: [.atomic, .completeFileProtection])
                scope = "local"
            } else {
                let marker = ".first-owner-" + scopeFolder(access.scope)
                scope = markers.contains(where: { $0.lastPathComponent == marker }) ? "local" : "offline:" + access
                    .scope
            }
        }
        try access.setArchiveScope(scope)
    }

    func occupiedDiaries(_ candidates: Set<UUID>) throws -> Set<UUID> {
        guard !candidates.isEmpty else { return [] }
        let base = try baseDirectory()
        let files = FileManager.default
        guard try Self.exists(base) else { return [] }
        let scopes = try files.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey],
                                                   options: [.skipsHiddenFiles])
        var occupied = Set<UUID>()
        for scope in scopes where try scope.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            for candidate in candidates {
                let folder = scope.appendingPathComponent(candidate.uuidString, isDirectory: true)
                guard try Self.exists(folder) else { continue }
                let entries = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                if entries.contains(where: {
                    let name = $0.lastPathComponent
                    return UUID(uuidString: name) != nil
                        || (name.hasPrefix(".") && UUID(uuidString: String(name.dropFirst())) != nil)
                }) {
                    occupied.insert(candidate)
                }
            }
        }
        return occupied
    }

    func purge(_ ids: Set<UUID>?, scopes: Set<String>) throws {
        let base = try baseDirectory()
        let files = FileManager.default
        let local = base.appendingPathComponent(scopeFolder("local"), isDirectory: true)
        if try Self.exists(local) {
            let candidates = try ids.map(Array.init) ?? files.contentsOfDirectory(
                at: local,
                includingPropertiesForKeys: nil
            )
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
            let allowedMarkers = Set(scopes.filter { $0.hasPrefix("account:") }
                .map { ".first-owner-" + scopeFolder($0) })
            for id in candidates {
                let folder = local.appendingPathComponent(id.uuidString, isDirectory: true)
                guard try Self.exists(folder) else { continue }
                let entries = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                let markers = Set(entries.map(\.lastPathComponent).filter { $0.hasPrefix(".first-owner-") })
                if !markers.isDisjoint(with: allowedMarkers) || (markers.isEmpty && scopes.contains("local")) {
                    try files.removeItem(at: folder)
                }
            }
        }
        for scope in scopes where scope != "local" {
            let folder = base.appendingPathComponent(scopeFolder(scope), isDirectory: true)
            let targets = ids?.map { folder.appendingPathComponent($0.uuidString, isDirectory: true) } ?? [folder]
            for target in targets {
                do {
                    try files.removeItem(at: target)
                } catch where Self.isMissing(error) {}
            }
        }
    }

    func inspection(_ access: HealthAccess) throws -> Inspection {
        let folder = try directory(access)
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        try recoverInterrupted(entries, in: folder, access: access)
        var items: [MedicalArchiveItem] = []
        var unavailable = 0
        let current = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for entry in current {
            guard let id = UUID(uuidString: entry.lastPathComponent) else {
                if entry.lastPathComponent.hasPrefix("."),
                   UUID(uuidString: String(entry.lastPathComponent.dropFirst())) != nil
                {
                    unavailable += 1
                }
                continue
            }
            let metadata: Data?
            do {
                metadata = try Data(contentsOf: entry.appendingPathComponent("metadata.json"))
            } catch where Self.isMissing(error) {
                metadata = nil
            } catch {
                unavailable += 1
                continue
            }
            if let metadata,
               let item = try? JSONDecoder().decode(MedicalArchiveItem.self, from: metadata), item.id == id
            {
                guard let data = try? Data(contentsOf: entry.appendingPathComponent("original")),
                      data.count <= Self.maxBytes, Self.fingerprint(data) == item.fingerprint,
                      Self.kind(of: data) == item.kind
                else {
                    unavailable += 1
                    continue
                }
                items.append(item)
            } else if let data = try? Data(contentsOf: entry.appendingPathComponent("original")),
                      data.count <= Self.maxBytes, let kind = Self.kind(of: data)
            {
                let date = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                items.append(MedicalArchiveItem(
                    id: id, kind: kind, fingerprint: Self.fingerprint(data), added: date ?? .distantPast,
                    title: String(localized: "Документ без сведений"), category: .other, reviewed: false
                ))
            } else {
                unavailable += 1
            }
        }
        try access.check()
        return Inspection(items: items.sorted { $0.added > $1.added }, unavailableOriginals: unavailable)
    }

    private func recoverInterrupted(_ entries: [URL], in folder: URL, access: HealthAccess) throws {
        let fm = FileManager.default
        for entry in entries where entry.lastPathComponent.hasPrefix(".export-") {
            try access.check()
            try fm.removeItem(at: entry)
        }
        for entry in entries where entry.lastPathComponent.hasPrefix(".") {
            let name = String(entry.lastPathComponent.dropFirst())
            guard let id = UUID(uuidString: name) else { continue }
            let target = folder.appendingPathComponent(id.uuidString, isDirectory: true)
            guard try !Self.exists(target),
                  let metadata = try? Data(contentsOf: entry.appendingPathComponent("metadata.json")),
                  let item = try? JSONDecoder().decode(MedicalArchiveItem.self, from: metadata),
                  item.id == id,
                  let original = try? Data(contentsOf: entry.appendingPathComponent("original")),
                  original.count <= Self.maxBytes,
                  Self.fingerprint(original) == item.fingerprint
            else { continue }
            try access.withValidAccess { try fm.moveItem(at: entry, to: target) }
        }
    }

    func items(_ access: HealthAccess) throws -> [MedicalArchiveItem] {
        try inspection(access).items
    }

    private nonisolated static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func boundedData(from url: URL) throws -> Data {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Failure.invalid }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(65536, Self.maxBytes + 1 - data.count)), !chunk.isEmpty {
            try Task.checkCancellation()
            data.append(chunk)
            if data.count > Self.maxBytes {
                throw Failure.tooLarge
            }
        }
        return data
    }

    private nonisolated static func kind(of data: Data) -> MedicalArchiveItem.Kind? {
        if data.starts(with: Data("%PDF-".utf8)), let pdf = PDFDocument(data: data),
           !pdf.isLocked, pdf.pageCount > 0, pdf.page(at: 0) != nil
        {
            return .pdf
        }
        if let image = CGImageSourceCreateWithData(data as CFData, nil),
           CGImageSourceGetCount(image) > 0,
           let type = CGImageSourceGetType(image), UTType(type as String)?.conforms(to: .image) == true,
           CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete,
           CGImageSourceCreateThumbnailAtIndex(image, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceThumbnailMaxPixelSize: 64,
           ] as CFDictionary) != nil
        {
            return .image
        }
        return nil
    }

    func importFile(_ url: URL, access: HealthAccess) throws {
        try access.check()
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        var error: NSError?
        var read: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { source in
            read = Result { try Self.boundedData(from: source) }
        }
        if let error {
            throw error
        }
        guard let read else { throw Failure.invalid }
        _ = try store(read.get(), title: url.deletingPathExtension().lastPathComponent, access: access)
    }

    func importScan(_ data: Data, access: HealthAccess) throws -> MedicalArchiveItem {
        try store(data, title: String(localized: "Скан документа"), access: access)
    }

    func importPhoto(_ data: Data, access: HealthAccess) throws -> MedicalArchiveItem {
        try store(data, title: String(localized: "Фото документа"), access: access)
    }

    private func store(_ data: Data, title: String, access: HealthAccess) throws -> MedicalArchiveItem {
        try access.check()
        guard data.count <= Self.maxBytes else { throw Failure.tooLarge }
        guard let kind = Self.kind(of: data) else { throw Failure.invalid }
        let digest = Self.fingerprint(data)
        guard try !items(access).contains(where: { $0.fingerprint == digest }) else { throw Failure.duplicate }
        let name = String(title.prefix(160))
        let item = MedicalArchiveItem(id: UUID(), kind: kind, fingerprint: digest, added: Date(),
                                      title: name.isEmpty ? String(localized: "Документ") : name,
                                      category: .other, reviewed: false)
        let folder = try directory(access)
        let draft = folder.appendingPathComponent(".\(item.id.uuidString)", isDirectory: true)
        let final = folder.appendingPathComponent(item.id.uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: draft, withIntermediateDirectories: false,
                               attributes: [.protectionKey: FileProtectionType.complete])
        do {
            try JSONEncoder().encode(item).write(to: draft.appendingPathComponent("metadata.json"),
                                                 options: [.atomic, .completeFileProtection])
            try data.write(to: draft.appendingPathComponent("original"), options: [.atomic, .completeFileProtection])
            try access.withValidAccess { try fm.moveItem(at: draft, to: final) }
        } catch {
            // Keep a complete original for recovery if metadata or publication failed.
            if (try? Self.exists(draft.appendingPathComponent("original"))) == false {
                try? fm.removeItem(at: draft)
            }
            throw error
        }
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
                documentDate: String? = nil, access: HealthAccess) throws
    {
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
        let metadata = try JSONEncoder().encode(saved)
        try access.withValidAccess {
            try metadata.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }

    func remove(_ item: MedicalArchiveItem, access: HealthAccess) throws {
        let url = try directory(access).appendingPathComponent(item.id.uuidString)
        try access.withValidAccess { try FileManager.default.removeItem(at: url) }
    }
}

extension MedicalArchive {
    func export(to destination: URL, access: HealthAccess) throws {
        let snapshot = try inspection(access)
        guard snapshot.unavailableOriginals == 0 else { throw Failure.damagedArchive }
        let entries = snapshot.items
        guard !entries.isEmpty else { throw Failure.emptyExport }
        let temp = try directory(access).appendingPathComponent(".export-\(UUID().uuidString)", isDirectory: true)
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
            result = Result { try copySnapshot(paths, from: temp, to: folder, access: access) }
        }
        if let coordinationError {
            throw coordinationError
        }
        guard let result else { throw Failure.invalid }
        try result.get()
    }

    func copySnapshot(_ paths: [String], from temp: URL, to folder: URL, access: HealthAccess) throws {
        let manager = FileManager.default
        try Task.checkCancellation()
        try access.check()
        let properties = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard properties.isDirectory == true, properties.isSymbolicLink != true else { throw Failure.invalid }
        let target = folder.appendingPathComponent("Malysh-medical-archive-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: target, withIntermediateDirectories: false)
        do {
            for path in paths {
                try Task.checkCancellation()
                try access.check()
                let from = temp.appendingPathComponent(path)
                let to = target.appendingPathComponent(path)
                try manager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: from, to: to)
                guard try Data(contentsOf: to) == Data(contentsOf: from) else { throw Failure.invalid }
            }
            try Task.checkCancellation()
            try access.check()
            let sourceManifest = temp.appendingPathComponent("manifest.json")
            let copiedManifest = target.appendingPathComponent("manifest.json")
            try manager.copyItem(at: sourceManifest, to: copiedManifest)
            guard try Data(contentsOf: copiedManifest) == Data(contentsOf: sourceManifest)
            else { throw Failure.invalid }
            try access.check()
            try Task.checkCancellation()
        } catch {
            // Never remove the selected location or any older archive.
            try? manager.removeItem(at: target.appendingPathComponent("manifest.json"))
            do {
                try manager.removeItem(at: target)
            } catch {
                throw Failure.incompleteExport
            }
            throw error
        }
    }
}
