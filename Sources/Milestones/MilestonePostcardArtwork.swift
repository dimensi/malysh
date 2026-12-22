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

enum MilestonePostcardTemplate: String, Codable, CaseIterable {
    case fairytale, photo, minimal, circle, album

    var label: String {
        switch self {
        case .fairytale: String(localized: "Сказка")
        case .photo: String(localized: "Фотография")
        case .minimal: String(localized: "Минимализм")
        case .circle: String(localized: "Круг воспоминаний")
        case .album: String(localized: "Семейный альбом")
        }
    }

    var supportsStatistics: Bool {
        self == .fairytale
    }

    var supportsSinglePhoto: Bool {
        self == .photo || self == .minimal
    }
}

enum MilestonePostcardField: String, CaseIterable, Codable {
    case name, age, date, weight, height, weightGain, heightGain, feedings, diapers, sleep, caption, logo

    var label: String {
        switch self {
        case .name: String(localized: "Имя")
        case .age: String(localized: "Возраст")
        case .date: String(localized: "Дата")
        case .weight: String(localized: "Вес")
        case .height: String(localized: "Рост")
        case .weightGain: String(localized: "Прибавка веса")
        case .heightGain: String(localized: "Прибавка роста")
        case .feedings: String(localized: "Кормления")
        case .diapers: String(localized: "Подгузники")
        case .sleep: String(localized: "Сон")
        case .caption: String(localized: "Подпись")
        case .logo: String(localized: "Логотип")
        }
    }
}

struct MilestonePostcardOptions: Codable, Equatable {
    private static let privateFields: Set<MilestonePostcardField> = [.weight, .height, .feedings, .diapers, .sleep]
    private static let captionLimit = 80

    var format: MilestonePostcardFormat
    var hidden: Set<MilestonePostcardField>
    var caption: String {
        didSet {
            caption = Self.boundedCaption(caption)
        }
    }

    var template: MilestonePostcardTemplate
    var monthCrops: [Int: MilestonePostcardCrop]
    var monthOverrides: [Int: UUID]
    var illustratedMonths: Set<Int>
    var crop: MilestonePostcardCrop

    init(
        format: MilestonePostcardFormat = .portrait,
        hidden: Set<MilestonePostcardField>? = nil,
        caption: String = "",
        template: MilestonePostcardTemplate = .fairytale,
        monthCrops: [Int: MilestonePostcardCrop] = [:],
        monthOverrides: [Int: UUID] = [:],
        illustratedMonths: Set<Int> = [],
        crop: MilestonePostcardCrop = .init()
    ) {
        self.format = format
        self.hidden = hidden ?? Self.privateFields
        self.caption = Self.boundedCaption(caption)
        self.template = template
        self.monthCrops = monthCrops
        self.monthOverrides = monthOverrides
        self.illustratedMonths = illustratedMonths
        self.crop = crop
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let savedTemplate = try values.decodeIfPresent(MilestonePostcardTemplate.self, forKey: .template)
        let hidden = try values.decodeIfPresent(Set<MilestonePostcardField>.self, forKey: .hidden)
        let caption = try values.decodeIfPresent(String.self, forKey: .caption) ?? ""
        // The former editor showed care statistics by default, so legacy visibility is not consent.
        try self.init(
            format: values.decodeIfPresent(MilestonePostcardFormat.self, forKey: .format) ?? .portrait,
            hidden: savedTemplate == nil ? (hidden ?? []).union(Self.privateFields) : hidden,
            caption: savedTemplate == nil && caption == "Растём вместе" ? "" : caption,
            template: savedTemplate ?? .fairytale,
            monthCrops: values.decodeIfPresent([Int: MilestonePostcardCrop].self, forKey: .monthCrops) ?? [:],
            monthOverrides: values.decodeIfPresent([Int: UUID].self, forKey: .monthOverrides) ?? [:],
            illustratedMonths: values.decodeIfPresent(Set<Int>.self, forKey: .illustratedMonths) ?? [],
            crop: values.decodeIfPresent(MilestonePostcardCrop.self, forKey: .crop) ?? .init()
        )
    }

    private static func boundedCaption(_ caption: String) -> String {
        guard let end = caption.index(caption.startIndex, offsetBy: captionLimit, limitedBy: caption.endIndex),
              end < caption.endIndex
        else { return caption }
        return String(caption[..<end])
    }
}

struct MilestonePostcardCrop: Codable, Equatable {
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

struct MilestonePostcardArtwork: Sendable, Equatable {
    let payload: MilestonePayload
    let options: MilestonePostcardOptions
    let photo: UIImage?
    let illustration: UIImage?
    let crop: MilestonePostcardCrop
    var monthPhotos: [Int: UIImage] = [:]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.options == rhs.options && lhs.crop == rhs.crop && lhs.photo === rhs.photo
            && lhs.illustration === rhs.illustration && lhs.monthPhotos.count == rhs.monthPhotos.count
            && lhs.monthPhotos.allSatisfy { $0.value === rhs.monthPhotos[$0.key] }
            && lhs.payload == rhs.payload
    }

    var accessibilityText: String {
        let content = [visibleValue(for: .name), greeting, dateLine].compactMap(\.self)
        let stats = options.template.supportsStatistics
            ? statistics.map { String(localized: "\($0.label): \($0.value)") } : []
        let logo = showsLogo ? [String(localized: "Логотип «Малыш»")] : []
        return ([String(localized: "Памятная открытка")] + content + stats + logo)
            .joined(separator: ", ")
    }

    func value(for field: MilestonePostcardField) -> String? {
        switch field {
        case .name:
            payload.babyName
        case .age:
            anniversaryGreeting
        case .date:
            formattedDate(payload.window.period.endExclusive)
        case .caption:
            options.caption.trimmingCharacters(in: .whitespacesAndNewlines)
        case .logo:
            nil
        default:
            statistic(for: field)
        }
    }

    private var anniversaryGreeting: String {
        if payload.id.kind == .week01 {
            return String(localized: "Мне сегодня 1 неделя!")
        }
        if payload.id.kind == .month12 {
            return String(localized: "Мне сегодня 1 год!")
        }
        let month = Int(payload.id.kind.rawValue.suffix(2)) ?? 1
        return String(localized: "Мне сегодня \(month) месяцев!")
    }

    private func visibleValue(for field: MilestonePostcardField) -> String? {
        guard !options.hidden.contains(field), let text = value(for: field), !text.isEmpty else { return nil }
        return text
    }

    private var isYearTemplate: Bool {
        options.template == .circle || options.template == .album
    }

    private var greeting: String? {
        if let caption = visibleValue(for: .caption) {
            return caption
        }
        guard !options.hidden.contains(.age) else { return nil }
        return isYearTemplate ? String(localized: "Мой первый год") : value(for: .age)
    }

    private var dateLine: String? {
        guard !options.hidden.contains(.date) else { return nil }
        guard isYearTemplate, let start = payload.window.monthPeriods.first?.start else {
            return value(for: .date)
        }
        let end = payload.window.period.endExclusive
        guard end > start else { return formattedDate(end) }
        let style = Date.IntervalFormatStyle(
            locale: .current, calendar: Calendar(identifier: .gregorian),
            timeZone: TimeZone(identifier: payload.window.timeZoneIdentifier) ?? .gmt
        ).year().month(.wide).day()
        return style.format(start ..< end)
    }

    private func formattedDate(_ date: Date) -> String {
        let style = Date.FormatStyle(
            locale: .current, calendar: Calendar(identifier: .gregorian),
            timeZone: TimeZone(identifier: payload.window.timeZoneIdentifier) ?? .gmt
        ).day().month(.wide).year()
        return date.formatted(style)
    }

    private func statistic(for field: MilestonePostcardField) -> String? {
        let totals = payload.yearlyStatistics ?? payload.totals
        switch field {
        case .weight:
            return totals.growth.weight.last.map { measurement($0.value, type: .weight) }
        case .height:
            return totals.growth.height.last.map { measurement($0.value, type: .height) }
        case .weightGain:
            return gain(totals.growth.weight, type: .weight)
        case .heightGain:
            return gain(totals.growth.height, type: .height)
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
        guard sleep.totalSeconds >= 60 else { return String(localized: "меньше минуты") }
        let minutes = Int(sleep.totalSeconds / 60)
        return Duration.seconds(minutes * 60).formatted(
            .units(allowed: [.hours, .minutes], width: .abbreviated)
        )
    }

    func png(colorScheme: ColorScheme) async -> Data? {
        guard let image = await PostcardRenderWorker.shared.render(self, width: 1080, colorScheme: colorScheme)
        else { return nil }
        return await Self.encodePNG(image)
    }

    fileprivate func rasterize(width: CGFloat, colorScheme: ColorScheme) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let ratio = canvas.height / canvas.width
        let size = CGSize(width: width, height: (width * ratio).rounded())
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        var image: CGImage?
        traits.performAsCurrent {
            image = UIGraphicsImageRenderer(size: size, format: format).image { draw(in: $0.cgContext, size: size) }
                .cgImage
        }

        return Task.isCancelled ? nil : image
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
        let bounds = canvas
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: size.width / bounds.width, y: size.height / bounds.height)
        context.interpolationQuality = .high
        Self.paperColor.setFill()
        context.fill(bounds)

        let stats = statistics
        guard let layout else {
            drawFallback(in: bounds, context: context)
            return
        }
        let ink = UIColor(postcardHex: layout.ink)
        for layer in layout.layers where isVisible(layer, hasStats: !stats.isEmpty) {
            guard !Task.isCancelled else { return }
            guard let frame = layer.frame(in: bounds) else { continue }
            context.saveGState()
            if let angle = layer.rotation, angle != 0 {
                context.translateBy(x: frame.midX, y: frame.midY)
                context.rotate(by: angle * .pi / 180)
                context.translateBy(x: -frame.midX, y: -frame.midY)
            }
            switch layer.role {
            case "scene":
                drawScene(in: frame, context: context)
            case "photo":
                drawPhoto(layer, in: frame, context: context)
            case "stats":
                drawStatistics(stats, layer: layer, in: frame, ink: ink, context: context)
            case "name", "greeting", "title", "date", "dates", "brand", "age":
                drawText(
                    timelineLabel(for: layer) ?? text(for: layer), in: frame, ink: ink,
                    font: layer.font ?? "Georgia", size: layer.size ?? 42,
                    multiline: layer.lines != 1 && ["name", "greeting", "title"].contains(layer.role),
                    preferWrapping: layer.lines == 2
                )
            default:
                let image = PostcardArt.image(layer.file, in: frame, context: context)
                    ?? (layer.role == "bear" ? illustration : nil)
                image?.draw(in: frame)
            }
            context.restoreGState()
        }
    }

    fileprivate static let paperColor = UIColor(postcardHex: "#FFF4EB")

    /// The unrotated photo opening in preview coordinates, used by the crop gesture.
    func photoFrame(in size: CGSize, month: Int? = nil) -> CGRect? {
        let bounds = CGRect(origin: .zero, size: size)
        guard let layer = layout?.layers.first(where: { $0.role == "photo" && $0.month == month }),
              let frame = layer.frame(in: bounds)
        else { return nil }
        return layer.opening(in: frame)
    }

    private var canvas: CGRect {
        let size = options.format.size
        return CGRect(x: 0, y: 0, width: size.width * 3, height: size.height * 3)
    }

    var layout: PostcardLayout? {
        let format = options.format == .portrait ? "story" : "square"
        return PostcardArt.layouts["\(options.template.rawValue)-\(format)"]
    }

    private func isVisible(_ layer: PostcardLayer, hasStats: Bool) -> Bool {
        switch layer.when {
        case "photo": photo != nil
        case "noPhoto": photo == nil
        case "stats": hasStats
        case "noStats": !hasStats
        default: true
        }
    }

    func text(for layer: PostcardLayer) -> String? {
        switch layer.role {
        case "name": visibleValue(for: .name)
        case "greeting", "title": greeting
        case "date", "dates": dateLine
        case "brand": showsLogo ? String(localized: "app.name") : nil
        default: nil
        }
    }

    /// The authored "age" layers number timeline slots, not the child's age or greeting.
    func timelineLabel(for layer: PostcardLayer) -> String? {
        guard layer.role == "age" else { return nil }
        return layer.month.map { String(localized: "\($0.formatted()) мес.") }
    }

    private var showsLogo: Bool {
        !options.hidden.contains(.logo)
    }

    var statistics: [(value: String, label: String)] {
        let fields: [MilestonePostcardField] = [.weightGain, .heightGain, .weight, .height, .feedings, .diapers, .sleep]
        return fields.compactMap { field in
            guard let value = visibleValue(for: field) else { return nil }
            let label = switch field {
            case .weightGain: String(localized: "Вес")
            case .heightGain: String(localized: "Рост")
            case .weight where visibleValue(for: .weightGain) != nil: String(localized: "Текущий вес")
            case .height where visibleValue(for: .heightGain) != nil: String(localized: "Текущий рост")
            default: field.label
            }
            return (value, label)
        }
    }

    private func measurement(_ value: Double, type: MeasurementType, signed: Bool = false) -> String {
        var number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0 ... 1))
        if signed {
            number = number.sign(strategy: .always(includingZero: false))
        }
        return switch type {
        case .weight:
            Measurement(value: value, unit: UnitMass.grams)
                .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: number))
        case .height, .headCircumference:
            Measurement(value: value, unit: UnitLength.centimeters)
                .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: number))
        }
    }

    private func gain(_ summary: MilestoneMeasurementSummary, type: MeasurementType) -> String? {
        guard summary.count > 1, let first = summary.first, let last = summary.last else { return nil }
        let difference = last.value - first.value
        guard abs(difference) >= 0.05 else { return nil }
        return measurement(difference, type: type, signed: true)
    }

    private func drawScene(in frame: CGRect, context: CGContext) {
        guard let theme = PostcardArt.themes[payload.id.kind.rawValue] else {
            drawBear(illustration, in: frame)
            return
        }
        var hasBear = false
        for layer in theme.layers {
            guard !Task.isCancelled else { return }
            guard let rect = layer.frame(in: frame) else { continue }
            let isBear = layer.file == theme.bear
            guard let image = PostcardArt.image(layer.file, in: rect, context: context) ?? (isBear ? illustration : nil)
            else { continue }
            hasBear = hasBear || isBear
            context.saveGState()
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: (layer.rotation ?? 0) * .pi / 180)
            image.draw(in: CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height))
            context.restoreGState()
        }
        if payload.id.kind == .month12 {
            drawCandleFlame(in: frame, context: context)
        }
        if !hasBear {
            drawBear(illustration, in: frame.insetBy(dx: frame.width / 5, dy: frame.height / 5))
        }
    }

    /// The artist sheet marks the postcard wick tip at (386, 224) in the 480 × 400 scene.
    private func drawCandleFlame(in frame: CGRect, context: CGContext) {
        let unit = frame.width / 480
        let x = frame.minX + 386 * unit
        let y = frame.minY + 224 * unit
        let width = 8 * unit
        let height = 12 * unit
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x, y: y - height))
        path.addCurve(
            to: CGPoint(x: x, y: y),
            control1: CGPoint(x: x, y: y - height * 0.60),
            control2: CGPoint(x: x + width * 0.50, y: y - height * 0.07)
        )
        path.addQuadCurve(
            to: CGPoint(x: x, y: y - height),
            control: CGPoint(x: x - width * 0.40, y: y - height * 0.07)
        )
        path.closeSubpath()
        let colors = [
            UIColor.orange.cgColor,
            UIColor(red: 1, green: 0.81, blue: 0.44, alpha: 1).cgColor,
            UIColor.white.cgColor,
        ] as CFArray
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.55, 1]
        ) else { return }
        context.saveGState()
        context.setShadow(
            offset: .zero, blur: 4 * unit, color: UIColor.orange.withAlphaComponent(0.75).cgColor
        )
        context.addPath(path)
        context.clip()
        context.drawLinearGradient(
            gradient, start: CGPoint(x: x, y: y - height), end: CGPoint(x: x, y: y), options: []
        )
        context.restoreGState()
    }

    func photo(forMonth month: Int?) -> UIImage? {
        guard let month else { return photo }
        return options.illustratedMonths.contains(month) ? nil : monthPhotos[month]
    }

    private func drawPhoto(_ layer: PostcardLayer, in frame: CGRect, context: CGContext) {
        let image = photo(forMonth: layer.month)
        guard image != nil || layer.month != nil else { return }
        let opening = layer.opening(in: frame)
        let mask = PostcardArt.image(layer.mask, in: frame, context: context)
        context.saveGState()
        if mask == nil, options.template == .circle || options.template == .minimal {
            context.addEllipse(in: opening)
            context.clip()
        } else {
            context.clip(to: mask == nil ? opening : frame)
        }
        // Group only the contents. Destination-in multiplies their alpha by the artist mask,
        // leaving the paper beneath it and the frame above it untouched.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        if let image, image.size.width > 0, image.size.height > 0 {
            let selection = layer.month.map { options.monthCrops[$0] ?? .init() } ?? crop
            let size = selection.imageSize(for: image, in: opening.size)
            let travel = selection.travel(for: image, in: opening.size)
            image.draw(in: CGRect(
                x: opening.midX - size.width / 2 + selection.x * travel.width,
                y: opening.midY - size.height / 2 + selection.y * travel.height,
                width: size.width,
                height: size.height
            ))
        } else {
            drawMonthFallback(layer, in: frame, opening: opening, context: context)
        }
        mask?.draw(in: frame, blendMode: .destinationIn, alpha: 1)
        context.endTransparencyLayer()
        context.restoreGState()
        PostcardArt.image(layer.frame, in: frame, context: context)?.draw(in: frame)
    }

    private func drawMonthFallback(_ layer: PostcardLayer, in frame: CGRect, opening: CGRect, context: CGContext) {
        let theme = layer.fallback.flatMap { PostcardArt.themes[$0] }
        UIColor(postcardHex: theme?.tint ?? "#EBDDF6").setFill()
        context.fill(frame)
        let circle = options.template == .circle
        let crowned = layer.month == 12
        let fraction: CGFloat = circle ? (crowned ? 0.71 : 0.82) : (crowned ? 0.54 : 0.68)
        let side = frame.width * fraction
        let bearFrame = CGRect(x: opening.midX - side / 2, y: opening.midY - side / 2, width: side, height: side)
        drawBear(PostcardArt.image(theme?.bear, in: bearFrame, context: context), in: bearFrame)
        let width = side * 0.39
        let crownFrame = CGRect(x: 0, y: 0, width: width, height: width)
        if crowned, let crown = PostcardArt.image(theme?.crown, in: crownFrame, context: context),
           crown.size.width > 0
        {
            let height = width * crown.size.height / crown.size.width
            crown.draw(in: CGRect(x: bearFrame.midX - width / 2, y: bearFrame.minY - height / 2,
                                  width: width, height: height))
        }
    }

    private func drawBear(_ image: UIImage?, in frame: CGRect) {
        if let image, image.size.width > 0, image.size.height > 0 {
            let scale = min(frame.width / image.size.width, frame.height / image.size.height)
            let width = image.size.width * scale
            let height = image.size.height * scale
            image.draw(in: CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2,
                                  width: width, height: height))
        } else {
            let width = min(frame.width, frame.height) * 0.36
            UIImage(systemName: "sparkles")?.withTintColor(
                UIColor(postcardHex: "#C78A3B"),
                renderingMode: .alwaysOriginal
            )
            .draw(in: CGRect(x: frame.midX - width / 2, y: frame.midY - width / 2, width: width, height: width))
        }
    }

    private func drawFallback(in bounds: CGRect, context: CGContext) {
        let ink = UIColor(postcardHex: "#421D40")
        func section(y: CGFloat, height: CGFloat, margin: CGFloat = 0.1) -> CGRect {
            CGRect(x: bounds.width * margin, y: bounds.height * y,
                   width: bounds.width * (1 - 2 * margin), height: bounds.height * height)
        }
        drawText(visibleValue(for: .name), in: section(y: 0.10, height: 0.10), ink: ink, size: 100, multiline: true)
        drawText(greeting, in: section(y: 0.21, height: 0.08), ink: ink, size: 68, multiline: true)
        drawText(dateLine, in: section(y: 0.30, height: 0.06), ink: ink, size: 48)
        drawScene(in: section(y: 0.38, height: 0.40, margin: 0.14), context: context)
        drawText(showsLogo ? String(localized: "app.name") : nil, in: section(y: 0.90, height: 0.06), ink: ink,
                 font: "Georgia-Italic", size: 42)
    }

    private func drawStatistics(
        _ stats: [(value: String, label: String)], layer: PostcardLayer, in frame: CGRect,
        ink: UIColor, context: CGContext
    ) {
        guard !stats.isEmpty else { return }
        let rows = stats.count > 4 ? 2 : 1
        let columns = (stats.count + rows - 1) / rows
        let height = frame.height / CGFloat(rows)
        for (index, stat) in stats.enumerated() {
            let row = index / columns
            let count = min(columns, stats.count - row * columns)
            let width = frame.width / CGFloat(count)
            let x = frame.minX + CGFloat(index % columns) * width
            let y = frame.minY + CGFloat(row) * height
            let cell = CGRect(x: x, y: y, width: width, height: height).insetBy(dx: 10, dy: 0)
            let split = cell.divided(atDistance: cell.height * 0.60, from: .minYEdge)
            drawText(stat.value, in: split.slice, ink: ink, size: layer.size ?? 78)
            drawText(stat.label, in: split.remainder, ink: ink, size: layer.labelSize ?? 46)
            if index % columns > 0 {
                UIColor(postcardHex: "#C78A3B").setFill()
                context.fill(CGRect(x: x - 1, y: y + height * 0.12, width: 2, height: height * 0.76))
            }
        }
    }

    private func drawText(
        _ string: String?, in frame: CGRect, ink: UIColor, font name: String = "Georgia", size: CGFloat,
        multiline: Bool = false, preferWrapping: Bool = false
    ) {
        guard let string, !string.isEmpty else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        let drawing: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let words = string.split(whereSeparator: \.isWhitespace)
        let inline = words.joined(separator: " ")
        func fit(_ value: String, at pointSize: CGFloat) -> (NSAttributedString, CGFloat)? {
            let fallback = UIFont.systemFont(ofSize: pointSize).fontDescriptor.withDesign(.serif)
            let font = UIFont(name: name, size: pointSize)
                ?? fallback.map { UIFont(descriptor: $0, size: pointSize) }
                ?? .systemFont(ofSize: pointSize)
            let attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: style, .foregroundColor: ink, .font: font]
            let textRows = value.split(separator: "\n")
            guard textRows
                .allSatisfy({
                    NSAttributedString(string: String($0), attributes: attributes).size().width <= frame.width })
            else { return nil }
            let text = NSAttributedString(string: value, attributes: attributes)
            let measure = CGSize(width: frame.width, height: .greatestFiniteMagnitude)
            let height = ceil(text.boundingRect(with: measure, options: drawing, context: nil).height)
            return height <= frame.height ? (text, height) : nil
        }

        let wrappedText = multiline ? balancedLines(words) : nil
        for scale in stride(from: CGFloat(1), through: 0.01, by: -0.04) {
            let pointSize = size * scale
            // Prefer the authored one-line name unless the font would shrink noticeably.
            let useWrapped = preferWrapping || scale <= 0.80
            if let (text, height) = (useWrapped ? wrappedText.flatMap { fit($0, at: pointSize) } : nil)
                ?? fit(inline, at: pointSize)
            {
                text.draw(with: CGRect(x: frame.minX, y: frame.midY - height / 2, width: frame.width, height: height),
                          options: drawing, context: nil)
                return
            }
        }
    }

    private func balancedLines(_ words: [Substring]) -> String? {
        guard words.count > 1 else { return nil }
        let lengths = words.map(\.count)
        let total = lengths.reduce(0, +) + words.count - 1
        var leftLength = 0
        var best = 1
        var difference = Int.max
        for index in words.indices.dropLast() {
            leftLength += lengths[index]
            let imbalance = abs(leftLength - (total - leftLength - 1))
            guard imbalance < difference else { break }
            best = index + 1
            difference = imbalance
            leftLength += 1
        }
        return words[..<best].joined(separator: " ") + "\n" + words[best...].joined(separator: " ")
    }
}

struct PostcardLayout: Decodable, Sendable {
    let ink: String
    let layers: [PostcardLayer]
}

struct PostcardLayer: Decodable, Sendable {
    let role: String?
    let rect: [CGFloat]
    let file: String?
    let rotation: CGFloat?
    let when: String?
    let month: Int?
    let mask: String?
    let frame: String?
    let inner: [CGFloat]?
    let fallback: String?
    let font: String?
    let size: CGFloat?
    let labelSize: CGFloat?
    let lines: Int?

    func frame(in bounds: CGRect) -> CGRect? {
        rect.rect(in: bounds)
    }

    func opening(in frame: CGRect) -> CGRect {
        inner?.rect(in: frame) ?? frame
    }
}

private struct PostcardTheme: Decodable, Sendable {
    let tint: String
    let layers: [PostcardLayer]
    let bear: String
    let crown: String?
}

private enum PostcardArt {
    static let layouts: [String: PostcardLayout] = {
        let names = MilestonePostcardTemplate.allCases.flatMap { template in
            ["\(template.rawValue)-story", "\(template.rawValue)-square"]
        }
        return Dictionary(uniqueKeysWithValues: names.compactMap { name in
            load("Cards/Layouts/\(name).json", as: PostcardLayout.self).map { (name, $0) }
        })
    }()

    static let themes = load("Cards/themes.json", as: [String: PostcardTheme].self) ?? [:]

    /// NSCache synchronizes its own operations. Its keys and cached rasters are immutable.
    private final class ImageCache: @unchecked Sendable {
        let images = NSCache<NSString, UIImage>()

        init() {
            images.totalCostLimit = 40 * 1024 * 1024
        }
    }

    private static let cache = ImageCache()

    static func image(_ path: String?, in frame: CGRect, context: CGContext) -> UIImage? {
        guard !Task.isCancelled, let path else { return nil }
        // Sample at the actual output scale, not the artist canvas. Use a few shared tiers
        // so tiles can reuse decoded layers without evicting full-preview assets.
        let pixels = context.convertToDeviceSpace(frame).size
        let edge = max(pixels.width, pixels.height)
        let limit = [64, 128, 256, 512, 1024, 2048].first { CGFloat($0) >= edge } ?? 2048
        let key = "\(path)#\(limit)" as NSString
        if let image = cache.images.object(forKey: key) {
            return image
        }
        guard let url = url(path),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let raster = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: limit,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary)
        else { return nil }
        let image = UIImage(cgImage: raster)
        let cost = raster.height * raster.bytesPerRow
        cache.images.setObject(image, forKey: key, cost: cost)
        return image
    }

    private static func load<T: Decodable>(_ path: String, as type: T.Type) -> T? {
        guard let url = url(path), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func url(_ path: String) -> URL? {
        Bundle.main.resourceURL?.appendingPathComponent("Milestones").appendingPathComponent(path)
    }
}

private extension [CGFloat] {
    func rect(in bounds: CGRect) -> CGRect? {
        guard count == 4, self[2] > 0, self[3] > 0 else { return nil }
        return CGRect(x: bounds.minX + self[0] * bounds.width, y: bounds.minY + self[1] * bounds.height,
                      width: self[2] * bounds.width, height: self[3] * bounds.height)
    }
}

private extension UIColor {
    convenience init(postcardHex: String) {
        let rgb = UInt32(postcardHex.dropFirst(), radix: 16) ?? 0x421D40
        self.init(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                  blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

private actor PostcardRenderWorker {
    static let shared = PostcardRenderWorker()

    /// No suspension inside a render: the editor and its tiles share one rasterizer slot.
    func render(_ artwork: MilestonePostcardArtwork, width: CGFloat, colorScheme: ColorScheme) -> CGImage? {
        autoreleasepool { artwork.rasterize(width: width, colorScheme: colorScheme) }
    }
}

struct MilestonePostcardPreview: UIViewRepresentable {
    let artwork: MilestonePostcardArtwork
    var showsLoadingIndicator = false
    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context _: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = MilestonePostcardArtwork.paperColor
        if showsLoadingIndicator {
            view.showLoadingIndicator()
        }
        return view
    }

    func updateUIView(_ view: PreviewView, context _: Context) {
        view.configure(artwork, colorScheme: colorScheme)
    }

    static func dismantleUIView(_ view: PreviewView, coordinator _: ()) {
        view.cancel()
    }

    final class PreviewView: UIImageView {
        private var artwork: MilestonePostcardArtwork?
        private var colorScheme: ColorScheme = .light
        private var lastRequest: Request?
        private var renderTask: Task<Void, Never>?
        private weak var loadingIndicator: UIActivityIndicatorView?

        fileprivate func showLoadingIndicator() {
            let indicator = UIActivityIndicatorView(style: .medium)
            indicator.color = .darkGray
            indicator.translatesAutoresizingMaskIntoConstraints = false
            addSubview(indicator)
            NSLayoutConstraint.activate([
                indicator.centerXAnchor.constraint(equalTo: centerXAnchor),
                indicator.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            indicator.startAnimating()
            loadingIndicator = indicator
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }

        fileprivate func configure(_ artwork: MilestonePostcardArtwork, colorScheme: ColorScheme) {
            self.artwork = artwork
            self.colorScheme = colorScheme
            contentMode = .scaleAspectFit
            requestRender()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            requestRender()
        }

        fileprivate func cancel() {
            renderTask?.cancel()
            renderTask = nil
            lastRequest = nil
            artwork = nil
        }

        private func requestRender() {
            guard let artwork, bounds.width > 0, bounds.height > 0 else { return }
            let size = artwork.options.format.size
            let visibleWidth = min(bounds.width, bounds.height * size.width / size.height)
            let pixels = visibleWidth * traitCollection.displayScale
            let width = [128, 256, 512, 768, 1080].first { CGFloat($0) >= pixels } ?? 1080
            let request = Request(artwork: artwork, width: width, colorScheme: colorScheme)
            guard request != lastRequest else { return }
            lastRequest = request
            renderTask?.cancel()
            // Keep the displayed image while updating; a cancelled render never replaces it.
            renderTask = Task { [weak self] in
                let raster = await PostcardRenderWorker.shared.render(
                    request.artwork, width: CGFloat(request.width), colorScheme: request.colorScheme
                )
                guard !Task.isCancelled, let self else { return }
                if let raster {
                    image = UIImage(cgImage: raster)
                }
                loadingIndicator?.stopAnimating()
            }
        }
    }

    private struct Request: Equatable {
        let artwork: MilestonePostcardArtwork
        let width: Int
        let colorScheme: ColorScheme
    }
}
