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

/// Lifetime of an archive operation; it is not tied to a diary or account.
final class MedicalArchiveAccess: Sendable {
    private let lock = NSLock()
    private nonisolated(unsafe) var active = true

    func invalidate() {
        lock.withLock { active = false }
    }

    func check() throws {
        try lock.withLock {
            guard active else { throw CancellationError() }
        }
    }

    func withValidAccess<T>(_ operation: () throws -> T) throws -> T {
        try lock.withLock {
            guard active else { throw CancellationError() }
            return try operation()
        }
    }
}

actor MedicalArchive {
    static let shared = MedicalArchive()
    static let maxBytes = 15 * 1024 * 1024

    enum Failure: Error, Equatable { case tooLarge, invalid, duplicate, emptyExport, incompleteExport, damagedArchive }

    struct Inspection: Sendable {
        let items: [MedicalArchiveItem]
        let unavailableEntries: [String]
        var unavailableOriginals: Int {
            unavailableEntries.count
        }
    }

    private let root: URL?
    #if DEBUG
        private var fixturePrepared = false
    #endif
    init(root: URL? = nil) {
        self.root = root
    }

    private func directory(_ access: MedicalArchiveAccess) throws -> URL {
        try access.check()
        var folder = try baseDirectory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder
    }

    private func baseDirectory() throws -> URL {
        if let root {
            return root
        }
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                return support.appendingPathComponent("UITestingMedicalArchive", isDirectory: true)
            }
        #endif
        return support.appendingPathComponent("MedicalArchiveStandalone", isDirectory: true)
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

    private nonisolated static func recordedFingerprint(_ metadata: Data?) -> String? {
        guard let metadata,
              let object = try? JSONSerialization.jsonObject(with: metadata) as? [String: Any],
              let value = object["fingerprint"] as? String,
              value.utf8.count == 64,
              value.utf8.allSatisfy({ (48 ... 57).contains($0) || (97 ... 102).contains($0) })
        else { return nil }
        return value
    }

    func inspection(_ access: MedicalArchiveAccess) throws -> Inspection {
        let folder = try directory(access)
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        try recoverInterrupted(entries, in: folder, access: access)
        var items: [MedicalArchiveItem] = []
        var unavailable: [String] = []
        let current = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for entry in current {
            guard let id = UUID(uuidString: entry.lastPathComponent) else {
                let name = entry.lastPathComponent
                let interruptedImport = name.hasPrefix(".") && UUID(uuidString: String(name.dropFirst())) != nil
                let interruptedExport = name.hasPrefix(".export-")
                    && UUID(uuidString: String(name.dropFirst(".export-".count))) != nil
                if interruptedImport || interruptedExport {
                    unavailable.append(entry.lastPathComponent)
                }
                continue
            }
            let metadata: Data?
            do {
                metadata = try Data(contentsOf: entry.appendingPathComponent("metadata.json"))
            } catch where Self.isMissing(error) {
                metadata = nil
            } catch {
                metadata = nil
            }
            guard let data = try? Data(contentsOf: entry.appendingPathComponent("original")),
                  data.count <= Self.maxBytes, let kind = Self.kind(of: data)
            else {
                unavailable.append(entry.lastPathComponent)
                continue
            }
            if let metadata,
               let item = try? JSONDecoder().decode(MedicalArchiveItem.self, from: metadata), item.id == id,
               Self.fingerprint(data) == item.fingerprint, kind == item.kind
            {
                items.append(item)
            } else if let fingerprint = Self.recordedFingerprint(metadata),
                      Self.fingerprint(data) != fingerprint
            {
                unavailable.append(entry.lastPathComponent)
            } else {
                let date = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                items.append(MedicalArchiveItem(
                    id: id, kind: kind, fingerprint: Self.fingerprint(data), added: date ?? .distantPast,
                    title: String(localized: "Документ без сведений"), category: .other, reviewed: false
                ))
            }
        }
        try access.check()
        return Inspection(items: items.sorted { $0.added > $1.added }, unavailableEntries: unavailable.sorted())
    }

    private func recoverInterrupted(_ entries: [URL], in folder: URL, access: MedicalArchiveAccess) throws {
        let fm = FileManager.default
        for entry in entries where entry.lastPathComponent.hasPrefix(".export-") {
            try access.check()
            do {
                try fm.removeItem(at: entry)
            } catch {
                try access.check()
            }
        }
        for entry in entries where entry.lastPathComponent.hasPrefix(".") {
            let name = String(entry.lastPathComponent.dropFirst())
            guard let id = UUID(uuidString: name) else { continue }
            let target = folder.appendingPathComponent(id.uuidString, isDirectory: true)
            guard try !Self.exists(target),
                  let original = try? Data(contentsOf: entry.appendingPathComponent("original")),
                  original.count <= Self.maxBytes,
                  Self.kind(of: original) != nil
            else { continue }
            let metadata = try? Data(contentsOf: entry.appendingPathComponent("metadata.json"))
            if let fingerprint = Self.recordedFingerprint(metadata), Self.fingerprint(original) != fingerprint {
                continue
            }
            if let metadata, let item = try? JSONDecoder().decode(MedicalArchiveItem.self, from: metadata),
               item.id != id
            {
                continue
            }
            do {
                try access.withValidAccess { try fm.moveItem(at: entry, to: target) }
            } catch {
                try access.check()
            }
        }
    }

    func items(_ access: MedicalArchiveAccess) throws -> [MedicalArchiveItem] {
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

    func importFile(_ url: URL, access: MedicalArchiveAccess) async throws {
        try access.check()
        let task = Task.detached(priority: .userInitiated) { try Self.readCoordinatedFile(url) }
        let data = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        _ = try store(data, title: url.deletingPathExtension().lastPathComponent, access: access)
    }

    private nonisolated static func readCoordinatedFile(_ url: URL) throws -> Data {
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
        try Task.checkCancellation()
        return try read.get()
    }

    func importScan(_ data: Data, access: MedicalArchiveAccess) throws -> MedicalArchiveItem {
        try store(data, title: String(localized: "Скан документа"), access: access)
    }

    func importPhoto(_ data: Data, access: MedicalArchiveAccess) throws -> MedicalArchiveItem {
        try store(data, title: String(localized: "Фото документа"), access: access)
    }

    private func store(_ data: Data, title: String, access: MedicalArchiveAccess) throws -> MedicalArchiveItem {
        try Task.checkCancellation()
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
            try Task.checkCancellation()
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

    func original(_ item: MedicalArchiveItem, access: MedicalArchiveAccess) throws -> Data {
        let url = try directory(access).appendingPathComponent(item.id.uuidString)
            .appendingPathComponent("original")
        let data = try Data(contentsOf: url)
        try access.check()
        return data
    }

    func suggestTitle(_ item: MedicalArchiveItem, access: MedicalArchiveAccess) throws -> String? {
        try suggestFiling(item, access: access)?.title
    }

    func suggestFiling(_ item: MedicalArchiveItem, access: MedicalArchiveAccess) throws -> MedicalArchiveSuggestion? {
        let data = try original(item, access: access)
        let suggestion = try LocalMedicalDocumentRecognition.suggestion(data, kind: item.kind)
        try access.check()
        return suggestion
    }

    func review(_ item: MedicalArchiveItem, title: String, category: MedicalArchiveCategory,
                documentDate: String? = nil, access: MedicalArchiveAccess) throws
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

    func remove(_ item: MedicalArchiveItem, access: MedicalArchiveAccess) throws {
        let url = try directory(access).appendingPathComponent(item.id.uuidString)
        try access.withValidAccess { try FileManager.default.removeItem(at: url) }
    }

    func removeUnavailable(_ name: String, access: MedicalArchiveAccess) throws {
        guard try inspection(access).unavailableEntries.contains(name) else { throw Failure.invalid }
        let url = try directory(access).appendingPathComponent(name)
        try access.withValidAccess { try FileManager.default.removeItem(at: url) }
    }

    #if DEBUG
        func prepareFixtureForTesting(_ data: Data, access: MedicalArchiveAccess) throws {
            let arguments = ProcessInfo.processInfo.arguments
            guard root == nil, arguments.contains("--ui-testing"),
                  arguments.contains("--medical-archive-fixture"), !fixturePrepared else { return }
            let folder = try baseDirectory()
            guard folder.lastPathComponent == "UITestingMedicalArchive" else { throw Failure.invalid }
            if arguments.contains("--reset-data") {
                try? FileManager.default.removeItem(at: folder)
            }
            fixturePrepared = true
            _ = try store(data, title: String(localized: "Скан документа"), access: access)
        }

        func seedInterruptedImportForTesting(access: MedicalArchiveAccess) throws {
            let folder = try directory(access).appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
    #endif
}

extension MedicalArchive {
    func export(to destination: URL, access: MedicalArchiveAccess) async throws {
        let snapshot = try inspection(access)
        guard snapshot.unavailableOriginals == 0 else { throw Failure.damagedArchive }
        let entries = snapshot.items
        guard !entries.isEmpty else { throw Failure.emptyExport }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("medical-export-\(UUID().uuidString)", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: temp, withIntermediateDirectories: false,
                                    attributes: [.protectionKey: FileProtectionType.complete])
        defer { try? manager.removeItem(at: temp) }
        let paths = try MedicalArchivePortable.stage(entries, at: temp) { try original($0, access: access) }
        let task = Task.detached(priority: .userInitiated) {
            guard destination.startAccessingSecurityScopedResource() else { throw Failure.invalid }
            defer { destination.stopAccessingSecurityScopedResource() }
            var coordinationError: NSError?
            var result: Result<Void, Error>?
            NSFileCoordinator()
                .coordinate(writingItemAt: destination, options: [], error: &coordinationError) { folder in
                    result = Result { try self.copySnapshot(paths, from: temp, to: folder, access: access) }
                }
            if let coordinationError {
                throw coordinationError
            }
            guard let result else { throw Failure.invalid }
            try result.get()
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    nonisolated func copySnapshot(_ paths: [String], from temp: URL, to folder: URL,
                                  access: MedicalArchiveAccess) throws
    {
        let manager = FileManager.default
        try Task.checkCancellation()
        try access.check()
        let properties = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard properties.isDirectory == true, properties.isSymbolicLink != true else { throw Failure.invalid }
        let id = UUID().uuidString
        let target = folder.appendingPathComponent("Malysh-medical-archive-INCOMPLETE-\(id)", isDirectory: true)
        let completed = folder.appendingPathComponent("Malysh-medical-archive-\(id)", isDirectory: true)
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
            try manager.moveItem(at: target, to: completed)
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
