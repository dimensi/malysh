import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum MilestonePostcardFormat: String, CaseIterable, Codable {
    case portrait = "9:16"
    case square = "1:1"

    var size: CGSize {
        CGSize(width: 360, height: self == .portrait ? 640 : 360)
    }
}

enum MilestonePostcardField: String, CaseIterable, Codable {
    case name, age, date, weight, height, weightGain, heightGain, feedings, diapers, sleep, caption, logo

    var label: String {
        switch self {
        case .name: "Имя"
        case .age: "Возраст"
        case .date: "Дата"
        case .weight: "Вес"
        case .height: "Рост"
        case .weightGain: "Прибавка веса"
        case .heightGain: "Прибавка роста"
        case .feedings: "Кормления"
        case .diapers: "Подгузники"
        case .sleep: "Сон"
        case .caption: "Подпись"
        case .logo: "Логотип"
        }
    }
}

struct MilestonePostcardOptions: Codable, Equatable {
    var format: MilestonePostcardFormat = .portrait
    var hidden: Set<MilestonePostcardField> = []
    var caption = "Растём вместе"
}

struct MilestonePostcardCrop {
    static let imageFraction = 0.48

    var zoom: CGFloat = 1
    // Each axis represents a fraction of the available travel after aspect fill.
    var x: CGFloat = 0
    var y: CGFloat = 0

    func imageSize(for image: UIImage, in frame: CGSize) -> CGSize {
        let scale = max(frame.width / image.size.width, frame.height / image.size.height) * zoom
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    func travel(for image: UIImage, in frame: CGSize) -> CGSize {
        let size = imageSize(for: image, in: frame)
        return CGSize(width: max(0, (size.width - frame.width) / 2), height: max(0, (size.height - frame.height) / 2))
    }
}

@MainActor
struct MilestonePostcardArtwork {
    let payload: MilestonePayload
    let options: MilestonePostcardOptions
    let photo: UIImage?
    let illustration: UIImage?
    let crop: MilestonePostcardCrop

    var accessibilityText: String {
        (lines.map(\.text) + (showsLogo ? ["Логотип «Малыш»"] : [])).joined(separator: ", ")
    }

    func value(for field: MilestonePostcardField) -> String? {
        switch field {
        case .name:
            return payload.babyName
        case .age:
            return DateComponentsFormatter.localizedString(
                from: DateComponents(day: payload.livedDays),
                unitsStyle: .full
            )
        case .date:
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(identifier: payload.window.timeZoneIdentifier) ?? .gmt
            formatter.dateStyle = .long
            return formatter.string(from: payload.window.period.endExclusive)
        case .caption:
            return options.caption.trimmingCharacters(in: .whitespacesAndNewlines)
        case .logo:
            return nil
        default:
            return statistic(for: field)
        }
    }

    private func statistic(for field: MilestonePostcardField) -> String? {
        let totals = payload.yearlyStatistics ?? payload.totals
        switch field {
        case .weight:
            return totals.growth.weight.last.map { "\(number($0.value)) г" }
        case .height:
            return totals.growth.height.last.map { "\(number($0.value)) см" }
        case .weightGain:
            return gain(totals.growth.weight, unit: "г")
        case .heightGain:
            return gain(totals.growth.height, unit: "см")
        case .feedings:
            let feeding = totals.feeding
            let count = feeding.breastCount + feeding.formulaCount + feeding.expressedCount
            return count > 0 ? count.formatted() : nil
        case .diapers:
            let diapers = totals.diapers
            let count = diapers.wetOnlyCount + diapers.dirtyOnlyCount + diapers.mixedCount
            return count > 0 ? count.formatted() : nil
        case .sleep:
            return sleepDuration(totals.sleep)
        default:
            return nil
        }
    }

    private func sleepDuration(_ sleep: MilestoneSleepMetrics) -> String? {
        guard sleep.count > 0 else { return nil }
        guard sleep.totalSeconds >= 60 else { return "меньше минуты" }
        return DateComponentsFormatter.localizedString(
            from: DateComponents(minute: Int(sleep.totalSeconds / 60)), unitsStyle: .abbreviated
        )
    }

    func png(colorScheme: ColorScheme) async -> Data? {
        guard !Task.isCancelled, let image = rasterize(colorScheme: colorScheme) else { return nil }
        return await Self.encodePNG(image)
    }

    private func rasterize(colorScheme: ColorScheme) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let size = options.format.size
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        var image: CGImage?
        // Share the preview's UIKit drawing and trait resolution; only ImageIO encoding runs off-main.
        traits.performAsCurrent {
            image = UIGraphicsImageRenderer(size: size, format: format).image { draw(in: $0.cgContext, size: size) }
                .cgImage
        }

        return image
    }

    @concurrent
    private static func encodePNG(_ image: CGImage) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder), !Task.isCancelled else { return nil }
        return data as Data
    }

    func draw(in context: CGContext, size: CGSize) {
        let designSize = options.format.size
        let bounds = CGRect(origin: .zero, size: designSize)
        let imageFrame = CGRect(
            x: 0,
            y: 0,
            width: bounds.width,
            height: bounds.height * MilestonePostcardCrop.imageFraction
        )

        context.saveGState()
        context.scaleBy(x: size.width / bounds.width, y: size.height / bounds.height)
        UIColor.systemBackground.setFill()
        context.fill(bounds)
        drawPicture(in: context, frame: imageFrame)
        drawText(
            in: context,
            frame: bounds.divided(atDistance: imageFrame.height, from: .minYEdge).remainder.insetBy(dx: 20, dy: 14)
        )
        context.restoreGState()
    }

    private var showsLogo: Bool {
        !options.hidden.contains(.logo)
    }

    private var lines: [(text: String, font: UIFont)] {
        var result = [("Памятная открытка", UIFont.systemFont(ofSize: 13, weight: .semibold))]
        for field in MilestonePostcardField.allCases where !options.hidden.contains(field) {
            guard let value = value(for: field), !value.isEmpty else { continue }
            switch field {
            case .name: result.append((value, .boldSystemFont(ofSize: 30)))
            case .age, .date, .caption: result.append((value, .systemFont(ofSize: 16)))
            default: result.append(("\(field.label): \(value)", .systemFont(ofSize: 15)))
            }
        }
        return result
    }

    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0 ... 1)))
    }

    private func gain(_ summary: MilestoneMeasurementSummary, unit: String) -> String? {
        guard summary.count > 1, let first = summary.first, let last = summary.last else { return nil }
        let difference = last.value - first.value
        return "\(difference > 0 ? "+" : "")\(number(difference)) \(unit)"
    }

    private func drawPicture(in context: CGContext, frame: CGRect) {
        context.saveGState()
        context.clip(to: frame)

        if let photo {
            let size = crop.imageSize(for: photo, in: frame.size)
            let travel = crop.travel(for: photo, in: frame.size)
            photo.draw(in: CGRect(x: frame.midX - size.width / 2 + crop.x * travel.width,
                                  y: frame.midY - size.height / 2 + crop.y * travel.height,
                                  width: size.width, height: size.height))
        } else if let illustration {
            let scale = min(frame.width / illustration.size.width, frame.height / illustration.size.height)
            let size = CGSize(width: illustration.size.width * scale, height: illustration.size.height * scale)
            illustration.draw(in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                         width: size.width, height: size.height))
        } else {
            UIImage(systemName: "sparkles")?.withTintColor(.label, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: frame.midX - 32, y: frame.midY - 32, width: 64, height: 64))
        }
        context.restoreGState()
    }

    private func drawText(in context: CGContext, frame: CGRect) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byCharWrapping
        let drawing: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let rows = lines.map { line in
            NSAttributedString(string: line.text, attributes: [
                .paragraphStyle: style, .foregroundColor: UIColor.label, .font: line.font,
            ])
        }.map { text in
            let size = CGSize(width: frame.width, height: .greatestFiniteMagnitude)
            return (text, ceil(text.boundingRect(with: size, options: drawing, context: nil).height) + 2)
        }
        let logo = showsLogo ? UIImage(named: "BrandMark") : nil
        let spacing: CGFloat = 4
        let logoSize: CGFloat = 24
        let height = rows.reduce(0) { $0 + $1.1 + spacing } + (logo == nil ? 0 : logoSize)
        let scale = min(1, frame.height / height)

        // Fit measured, unlimited lines as a block rather than dropping or truncating text.
        context.saveGState()
        context.translateBy(x: frame.midX - frame.width * scale / 2, y: frame.midY - height * scale / 2)
        context.scaleBy(x: scale, y: scale)
        var y: CGFloat = 0
        for (text, height) in rows {
            text.draw(with: CGRect(x: 0, y: y, width: frame.width, height: height), options: drawing, context: nil)
            y += height + spacing
        }
        logo?.draw(in: CGRect(x: (frame.width - logoSize) / 2, y: y, width: logoSize, height: logoSize))
        context.restoreGState()
    }
}

struct MilestonePostcardPreview: UIViewRepresentable {
    let artwork: MilestonePostcardArtwork
    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context _: Context) -> PreviewView {
        PreviewView()
    }

    func updateUIView(_ view: PreviewView, context _: Context) {
        view.artwork = artwork
        view.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        view.setNeedsDisplay()
    }

    final class PreviewView: UIView {
        var artwork: MilestonePostcardArtwork?

        override func draw(_: CGRect) {
            guard let context = UIGraphicsGetCurrentContext() else { return }
            artwork?.draw(in: context, size: bounds.size)
        }
    }
}
