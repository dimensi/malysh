import Foundation
import ImageIO
import PDFKit
import UIKit
import Vision

enum LocalMedicalDocumentRecognition {
    static func image(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ] as CFDictionary)
    }

    static func suggestion(_ data: Data, kind: MedicalArchiveItem.Kind) throws -> MedicalArchiveSuggestion? {
        let image: CGImage?
        if kind == .pdf {
            guard let page = PDFDocument(data: data)?.page(at: 0) else { return nil }
            if let text = page.string, let found = filingSuggestion(from: text) {
                return found
            }
            image = page.thumbnail(of: CGSize(width: 1400, height: 1800), for: .mediaBox).cgImage
        } else {
            image = self.image(data)
        }
        guard let image else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = try request.supportedRecognitionLanguages()
        let languages = ["ru-RU", "kk-KZ", "en-US"].filter(supported.contains)
        if !languages.isEmpty {
            request.recognitionLanguages = languages
        }
        try VNImageRequestHandler(cgImage: image).perform([request])
        let text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        return text.flatMap(filingSuggestion(from:))
    }

    static func filingSuggestion(from text: String) -> MedicalArchiveSuggestion? {
        let lines = text.split(whereSeparator: \.isNewline).prefix(12)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }
        let header = lines.joined(separator: " ").lowercased()
        let matcher: [(MedicalArchiveCategory, [String])] = [
            (.discharge, ["выписной эпикриз", "выписка из", "discharge summary", "шығарылу қорытындысы"]),
            (.vaccines, ["сертификат прививок", "профилактические прививки", "vaccination record", "егу паспорты"]),
            (.labs, ["результаты анализов", "лабораторное исследование", "общий анализ крови", "lab results",
                     "қан талдауы", "зертханалық зерттеу"]),
            (.exams, ["ультразвуковое исследование", "протокол узи", "ultrasound report",
                      "ультрадыбыстық зерттеу"]),
            (.visits, ["заключение врача", "консультация специалиста", "clinical consultation", "дәрігер қорытындысы"]),
            (.treatments, ["лист назначений", "рецептурный бланк", "prescription form", "тағайындау парағы"]),
        ]
        // A conflict is a cue for manual review, never a medical inference.
        let matched = matcher.filter { row in row.1.contains(where: header.contains) }
        let category = matched.count == 1 ? matched.first?.0 : nil
        let dates = Set(lines.compactMap(MedicalArchiveDocumentDate.explicitDate(in:)))
        return MedicalArchiveSuggestion(title: String(first.prefix(160)), category: category,
                                        documentDate: dates.count == 1 ? dates.first : nil)
    }
}

struct MedicalArchiveSuggestion: Sendable {
    let title: String
    let category: MedicalArchiveCategory?
    let documentDate: String?

    var summary: String {
        if let category {
            return String(localized: "Похоже на документ из раздела «\(category.label)».")
        }
        return String(localized: "Тип документа не определён. Выберите категорию вручную.")
    }
}

enum MedicalArchiveDocumentDate {
    static func explicitDate(in line: String) -> String? {
        let lower = line.lowercased()
        let prefixes = ["дата документа:", "document date:", "құжат күні:"]
        guard let prefix = prefixes.first(where: lower.hasPrefix) else { return nil }
        let date = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return isValid(date) ? date : nil
    }

    static func isValid(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
              bytes.enumerated().allSatisfy({ $0.offset == 4 || $0.offset == 7 || (48 ... 57).contains($0.element) })
        else { return false }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1 ... 9999).contains(parts[0]), (1 ... 12).contains(parts[1]),
              (1 ... 31).contains(parts[2]) else { return false }
        let n = parts[0]
        let leap = n % 4 == 0 && (n % 100 != 0 || n % 400 == 0)
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return parts[2] <= days[parts[1] - 1]
    }
}
