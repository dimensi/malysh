import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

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
        let documentDate: String?
        let original: Original
    }

    struct Original: Codable {
        let path: String
        let mimeType: String
        let byteCount: Int
        let sha256: String
    }

    static func stage(_ entries: [MedicalArchiveItem], at root: URL,
                      read: (MedicalArchiveItem) throws -> Data) throws -> [String]
    {
        let fm = FileManager.default
        var paths = ["README.txt", "index.csv"]
        var documents: [Document] = []
        var rows = ["date,category,title,reviewed,path"]
        for item in entries {
            try Task.checkCancellation()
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
                      let image = UTType(identifier as String), image.conforms(to: .image)
            {
                type = image
            } else {
                throw MedicalArchive.Failure.invalid
            }
            guard let mime = type.preferredMIMEType, let ext = type.preferredFilenameExtension,
                  !ext.isEmpty, ext.utf8.count <= 12,
                  ext.utf8
                      .allSatisfy({ (48 ... 57).contains($0) || (65 ... 90).contains($0) || (97 ... 122).contains($0) })
            else { throw MedicalArchive.Failure.invalid }
            let basename = safeBase(item.title)
            let safeDate = item.documentDate.flatMap { MedicalArchiveDocumentDate.isValid($0) ? $0 : nil }
            let path = "documents/\(item.category.rawValue)/\(safeDate ?? "undated")-\(basename)--\(item.id.uuidString.lowercased()).\(ext)"
            guard !paths.contains(path) else { throw MedicalArchive.Failure.duplicate }
            let file = root.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileProtectionType.complete])
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            paths.append(path)
            documents.append(Document(id: item.id, title: item.title, category: item.category,
                                      reviewed: item.reviewed, importedAt: item.added, documentDate: safeDate,
                                      original: Original(
                                          path: path,
                                          mimeType: mime,
                                          byteCount: data.count,
                                          sha256: hash
                                      )))
            rows.append([safeDate ?? "", item.category.label, item.title, item.reviewed ? "yes" : "no", path]
                .map(csvCell).joined(separator: ","))
        }
        let readme = String(localized: """
        Медицинский архив Малыша

        Оригиналы находятся в documents. index.csv — список для чтения; manifest.json — метаданные и SHA-256.
        Копия содержит личные данные и не зашифрована самим приложением.
        Чтобы проверить оригинал на Mac, выполните shasum -a 256 "путь/к/файлу" и сравните результат с sha256 в manifest.json.

        """)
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
            if CharacterSet.alphanumerics.contains(scalar) {
                value.unicodeScalars.append(scalar)
            } else if !value.isEmpty, value.last != "-" {
                value.append("-")
            }
        }.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return result.isEmpty ? "document" : result
    }

    private static func csvCell(_ string: String) -> String {
        let visible = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = (visible.first.map { "=+-@".contains($0) } == true ? "'" : "") + string
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
