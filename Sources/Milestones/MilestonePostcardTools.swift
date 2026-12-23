import ImageIO
import SwiftUI

extension MilestonePhotoProvider {
    func personalPhoto(for kind: MilestoneKind) async throws -> BabyPhoto? {
        let selection = try await selection()
        return kind == .week01 ? selection.newborn ?? selection.first : selection.last
    }
}

enum MilestonePostcardTool: String, Identifiable, CaseIterable {
    case template, photo, content, format

    var id: Self {
        self
    }

    var label: String {
        switch self {
        case .template: String(localized: "Стиль")
        case .photo: String(localized: "Фото")
        case .content: String(localized: "Текст")
        case .format: String(localized: "Формат")
        }
    }

    var icon: String {
        switch self {
        case .template: "sparkles"
        case .photo: "photo"
        case .content: "textformat"
        case .format: "crop"
        }
    }
}

extension MilestonePostcardTemplate {
    var usesMonths: Bool {
        self == .circle || self == .album
    }
}

struct MilestonePostcardTemplateTile: View {
    let template: MilestonePostcardTemplate
    let artwork: MilestonePostcardArtwork
    let selected: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: AppDesign.Spacing.row) {
                    thumbnail.frame(width: 56)
                    title.multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(spacing: AppDesign.Spacing.related) {
                    thumbnail
                    title.multilineTextAlignment(.center)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .top)
        .contentShape(.rect)
        .foregroundStyle(AppDesign.Palette.primaryText)
    }

    private var title: some View {
        Text(label)
            .font(AppDesign.Typography.note.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? AppDesign.Palette.accent : AppDesign.Palette.primaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var label: String {
        switch template {
        case .photo: String(localized: "Фото")
        case .circle: String(localized: "Круг")
        case .album: String(localized: "Альбом")
        case .fairytale, .minimal: template.label
        }
    }

    private var thumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        return Group {
            if template == .minimal {
                minimalFragment
                    .environment(\.colorScheme, .light)
            } else if template == .photo, artwork.photo == nil {
                emptyPhotoFragment
                    .environment(\.colorScheme, .light)
            } else {
                artworkFragment
            }
        }
        .frame(height: 54)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(selected ? AppDesign.Palette.accent : Color.secondary.opacity(0.25),
                               lineWidth: selected ? 2 : 1)
        }
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var artworkFragment: some View {
        let size = artwork.options.format.size
        return GeometryReader { geometry in
            let width = geometry.size.width
            let height = width * size.height / size.width
            let y = geometry.size.height / 2 + max(0, height - geometry.size.height) * (0.5 - cropPosition)
            MilestonePostcardPreview(artwork: artwork)
                .frame(width: width, height: height)
                .position(x: geometry.size.width / 2, y: y)
        }
    }

    private var emptyPhotoFragment: some View {
        let canvas = CGRect(origin: .zero, size: artwork.options.format.size)
        let layers = artwork.layout?.layers ?? []
        let photo = layers.first { $0.role == "photo" }?.frame(in: canvas)
        let scene = layers.first { $0.role == "scene" && $0.when == "photo" }?.frame(in: canvas)
        let subject = photo?.union(scene ?? .null) ?? canvas
        let preview = MilestonePostcardArtwork(
            payload: artwork.payload,
            options: .init(
                format: artwork.options.format,
                hidden: Set(MilestonePostcardField.allCases),
                template: .photo
            ),
            photo: Self.aperturePaper,
            illustration: artwork.illustration,
            crop: .init()
        )

        return GeometryReader { geometry in
            // Keep the whole arch and the overlapping scene in view, even on the taller card.
            let scale = min(geometry.size.width / canvas.width, max(0, geometry.size.height - 4) / subject.height)
            MilestonePostcardPreview(artwork: preview)
                .frame(width: canvas.width * scale, height: canvas.height * scale)
                .position(x: geometry.size.width / 2,
                          y: geometry.size.height / 2 + (canvas.midY - subject.midY) * scale)
        }
        .background {
            fragmentPaper(Self.photoPaper, fallback: AppDesign.Palette.sleep)
        }
    }

    /// This paper substitute is used only by the template tile; the normal preview still has no photo.
    private static let aperturePaper: UIImage = {
        let size = CGSize(width: 64, height: 64)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let context = renderer.cgContext
            let colors = [UIColor(white: 0.97, alpha: 1).cgColor, UIColor(white: 0.83, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: colors as CFArray, locations: nil)
            {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height),
                                           options: [])
            }
        }
    }()

    private var minimalFragment: some View {
        Color.clear
            .background {
                fragmentPaper(Self.cottonPaper, fallback: AppDesign.Palette.feeding)
            }
            .overlay {
                ZStack {
                    Ellipse()
                        .strokeBorder(lineWidth: 0.7)
                        .frame(width: 52, height: 19)
                        .rotationEffect(.degrees(-22))
                    Image(systemName: "heart")
                        .font(.body)
                        .offset(y: -12)
                    Image(systemName: "sparkle")
                        .font(.caption2)
                        .offset(x: 26, y: -13)
                }
                .foregroundStyle(AppDesign.Palette.feedingInk.opacity(0.85))
            }
    }

    private func fragmentPaper(_ image: UIImage?, fallback: Color) -> some View {
        fallback.overlay {
            if let image {
                GeometryReader { geometry in
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
            }
        }
    }

    private static let photoPaper = fragmentImage("album/story/background.webp")
    private static let cottonPaper = fragmentImage("circle/square/background.webp")

    private static func fragmentImage(_ path: String) -> UIImage? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("Milestones/Cards/\(path)"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let raster = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 320,
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: raster)
    }

    /// Frames the illustration, portrait or photo arrangement rather than the surrounding paper.
    private var cropPosition: CGFloat {
        switch template {
        case .fairytale: 0.54
        case .circle: 0.5
        case .photo, .album: 0.35
        case .minimal: 0.5
        }
    }
}

@MainActor
struct MilestonePostcardFullscreen: View {
    let artwork: MilestonePostcardArtwork

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var imageID = UUID()
    @State private var resetToken = UUID()
    @State private var isZoomed = false
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    PhotoZoomView(
                        photoID: imageID,
                        image: image,
                        accessibilityIdentifier: "milestone.postcard.fullscreen",
                        accessibilityLabel: artwork.accessibilityText,
                        resetToken: resetToken,
                        onZoomChange: { isZoomed = $0 },
                        onTap: {},
                        onSwipeDown: { dismiss() }
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(artwork.accessibilityText)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityActions {
                        if isZoomed {
                            Button("Сбросить масштаб") { resetToken = UUID() }
                        }
                    }
                } else if failed {
                    ContentUnavailableView("Не удалось открыть открытку", systemImage: "photo")
                } else {
                    ProgressView("Подготовка открытки…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppDesign.Palette.groupedBackground)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("milestone.postcard.close")
                }
            }
        }
        .task(id: artwork) {
            image = nil
            failed = false
            isZoomed = false
            let data = await artwork.png(colorScheme: colorScheme)
            guard !Task.isCancelled else { return }
            image = data.flatMap { UIImage(data: $0) }
            imageID = UUID()
            failed = image == nil
        }
    }
}

struct MilestonePostcardMonthTile: View {
    let month: Int
    let image: UIImage?
    let selected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(spacing: AppDesign.Spacing.related) {
                MilestonePostcardPhotoTile(image: image, edge: 48)
                    .overlay {
                        RoundedRectangle(cornerRadius: AppDesign.Spacing.group)
                            .strokeBorder(selected ? AppDesign.Palette.accent : .clear, lineWidth: 2)
                    }
                Text(month.formatted())
                    .font(AppDesign.Typography.note)
                    .monospacedDigit()
            }
            .padding(AppDesign.Spacing.related)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Месяц \(month)")
        .accessibilityValue(image == nil ? String(localized: "Без фото") : String(localized: "С фото"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The authored artwork is not mirrored in RTL. The independent targets use the
/// same canvas coordinates and draw order as the renderer.
struct MilestonePostcardPreviewActions: View {
    let artwork: MilestonePostcardArtwork
    let size: CGSize
    let selectedMonth: Int?
    let openPhoto: (Int) -> Void
    let openText: (MilestonePostcardField) -> Void

    private var bounds: CGRect {
        CGRect(origin: .zero, size: size)
    }

    var body: some View {
        if let layers = artwork.layout?.layers {
            ZStack {
                ForEach(layers.indices, id: \.self) { index in
                    let layer = layers[index]
                    if let frame = layer.frame(in: bounds), isVisible(layer) {
                        layerTarget(layer, frame: frame)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    private func isVisible(_ layer: PostcardLayer) -> Bool {
        switch layer.when {
        case "photo": artwork.photo != nil
        case "noPhoto": artwork.photo == nil
        case "stats": !artwork.statistics.isEmpty
        case "noStats": artwork.statistics.isEmpty
        default: true
        }
    }

    @ViewBuilder
    private func layerTarget(_ layer: PostcardLayer, frame: CGRect) -> some View {
        if let month = layer.month, layer.role == "photo" || layer.role == "age" {
            if month != selectedMonth || artwork.monthPhotos[month] == nil {
                let label = artwork.monthPhotos[month] == nil
                    ? String(localized: "Выбрать фото, месяц \(month)")
                    : String(localized: "Кадрировать, месяц \(month)")
                target(label, frame: frame, rotation: layer.rotation) { openPhoto(month) }
                    .accessibilityHidden(layer.role == "age")
            }
        } else if layer.role == "stats" {
            statisticTargets(frame: frame)
        } else if let field = field(for: layer), artwork.text(for: layer) != nil {
            target(String(localized: "Настроить: \(field.label)"), frame: frame, rotation: layer.rotation) {
                openText(field)
            }
        }
    }

    private func field(for layer: PostcardLayer) -> MilestonePostcardField? {
        switch layer.role {
        case "name": .name
        case "greeting", "title":
            artwork.options.hidden.contains(.caption) || artwork.options.caption.isEmpty ? .age : .caption
        case "date", "dates": .date
        case "brand": .logo
        default: nil
        }
    }

    private func statisticTargets(frame: CGRect) -> some View {
        let fields: [MilestonePostcardField] = [.weightGain, .heightGain, .weight, .height, .feedings, .diapers, .sleep]
        let visible = fields.filter {
            !artwork.options.hidden.contains($0) && artwork.value(for: $0)?.isEmpty == false
        }
        let rows = visible.count > 4 ? 2 : 1
        let columns = max(1, (visible.count + rows - 1) / rows)
        return ForEach(visible.indices, id: \.self) { index in
            let row = index / columns
            let width = frame.width / CGFloat(min(columns, visible.count - row * columns))
            let height = frame.height / CGFloat(rows)
            let cell = CGRect(x: frame.minX + CGFloat(index % columns) * width,
                              y: frame.minY + CGFloat(row) * height, width: width, height: height)
            let field = visible[index]
            target(String(localized: "Настроить: \(field.label)"), frame: cell) { openText(field) }
        }
    }

    private func target(_ label: String, frame: CGRect, rotation: CGFloat? = nil,
                        action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            Color.clear
                .frame(width: frame.width, height: frame.height)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .rotationEffect(.degrees(Double(rotation ?? 0)))
        .position(x: frame.midX, y: frame.midY)
    }
}

@MainActor
struct MilestonePostcardMonthPicker: View {
    let month: Int
    let period: MilestonePeriod
    let provider: MilestonePhotoProvider
    let override: UUID?
    let illustrated: Bool
    let select: (UUID?) -> Void

    var body: some View {
        MilestoneDiaryPhotoPicker(
            title: String(localized: "Месяц \(month)"),
            period: period,
            provider: provider,
            selectedID: override,
            autoSelected: override == nil && !illustrated,
            emptyMessage: String(localized: "В дневнике нет снимков за этот месяц."),
            failureMessage: String(localized: "Не удалось загрузить снимки этого месяца.")
        ) { photoID in
            select(photoID)
        }
    }
}

@MainActor
struct MilestoneDiaryPhotoPicker: View {
    let title: String
    let period: MilestonePeriod
    let provider: MilestonePhotoProvider
    let selectedID: UUID?
    let autoSelected: Bool
    let emptyMessage: String
    let failureMessage: String
    let select: (UUID?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var photos: [BabyPhoto]?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                Button("Автовыбор", systemImage: "wand.and.stars") { choose(nil) }
                    .accessibilityAddTraits(autoSelected ? .isSelected : [])
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                if failed {
                    Text(failureMessage)
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                } else if let photos {
                    if photos.isEmpty {
                        Text(emptyMessage)
                            .foregroundStyle(AppDesign.Palette.secondaryText)
                    }
                    ForEach(photos) { photo in
                        Button {
                            choose(photo.id)
                        } label: {
                            MilestonePostcardPhotoRow(photo: photo, provider: provider)
                        }
                        .accessibilityAddTraits(selectedID == photo.id ? .isSelected : [])
                    }
                } else {
                    ProgressView("Загрузка снимков…")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
        .task {
            do {
                let photos = try await provider.photos(in: period)
                guard !Task.isCancelled else { return }
                self.photos = photos
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled {
                    failed = true
                }
            }
        }
    }

    private func choose(_ photoID: UUID?) {
        select(photoID)
        dismiss()
    }
}

private struct MilestonePostcardPhotoRow: View {
    let photo: BabyPhoto
    let provider: MilestonePhotoProvider
    @State private var image: UIImage?

    var body: some View {
        HStack(spacing: AppDesign.Spacing.row) {
            MilestonePostcardPhotoTile(image: image, edge: 48)
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(photo.capturedAt.formatted(date: .abbreviated, time: .shortened))
                if let caption = photo.caption, !caption.isEmpty {
                    Text(caption)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                }
            }
            if photo.isFavorite {
                Image(systemName: "heart.fill").accessibilityLabel("Избранное")
            }
        }
        .foregroundStyle(AppDesign.Palette.primaryText)
        .task(id: photo.id) {
            image = nil
            if let thumbnail = try? await provider.image(for: photo, maxPixelSize: 140), !Task.isCancelled {
                image = UIImage(cgImage: thumbnail)
            }
        }
    }
}

private struct MilestonePostcardPhotoTile: View {
    let image: UIImage?
    let edge: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(AppDesign.Palette.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: edge, height: edge)
        .background(AppDesign.Palette.groupedBackground)
        .clipShape(.rect(cornerRadius: AppDesign.Spacing.group))
        .accessibilityHidden(true)
    }
}
