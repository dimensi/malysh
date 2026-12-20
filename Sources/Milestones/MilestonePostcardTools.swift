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
        case .template: "Стиль"
        case .photo: "Фото"
        case .content: "Текст"
        case .format: "Формат"
        }
    }

    var icon: String {
        switch self {
        case .template: "rectangle.on.rectangle"
        case .photo: "photo"
        case .content: "textformat"
        case .format: "aspectratio"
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
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(spacing: AppDesign.Spacing.related) {
                thumbnail
                Text(label)
                    .font(AppDesign.Typography.note.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? AppDesign.Palette.accent : AppDesign.Palette.primaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .top)
            .contentShape(.rect)
            .foregroundStyle(AppDesign.Palette.primaryText)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(template.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var label: String {
        switch template {
        case .photo: "Фото"
        case .circle: "Круг"
        case .album: "Альбом"
        case .fairytale, .minimal: template.label
        }
    }

    private var thumbnail: some View {
        let size = artwork.options.format.size
        let shape = RoundedRectangle(cornerRadius: AppDesign.Spacing.group)
        return GeometryReader { geometry in
            let width = geometry.size.width
            let height = width * size.height / size.width
            let y = geometry.size.height / 2 + max(0, height - geometry.size.height) * (0.5 - cropPosition)
            MilestonePostcardPreview(artwork: artwork)
                .frame(width: width, height: height)
                .position(x: geometry.size.width / 2, y: y)
        }
        .frame(height: 64)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(selected ? AppDesign.Palette.accent : Color.secondary.opacity(0.25),
                               lineWidth: selected ? 2 : 1)
        }
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Frames the illustration, portrait or photo arrangement rather than the surrounding paper.
    private var cropPosition: CGFloat {
        switch template {
        case .fairytale, .circle: 0.5
        case .photo, .album: 0.35
        case .minimal: 0.65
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
            .navigationTitle("Открытка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть", systemImage: "xmark") { dismiss() }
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
        .accessibilityValue(image == nil ? "Без фото" : "С фото")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct MilestonePostcardCropControls: View {
    @Binding var crop: MilestonePostcardCrop

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            Text("Кадрирование").font(AppDesign.Typography.itemTitle)
            cropSlider("Масштаб", value: $crop.zoom, range: 1 ... 3)
            cropSlider("Сдвиг по горизонтали", value: $crop.x, range: -1 ... 1)
            cropSlider("Сдвиг по вертикали", value: $crop.y, range: -1 ... 1)
            Button("Сбросить кадрирование") { crop = MilestonePostcardCrop() }
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
        }
    }

    private func cropSlider(_ label: String, value: Binding<CGFloat>, range: ClosedRange<CGFloat>) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(label)
                .font(AppDesign.Typography.detail)
                .accessibilityHidden(true)
            Slider(value: value, in: range, step: 0.05) { Text(label) }
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
        }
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

    @Environment(\.dismiss) private var dismiss
    @State private var photos: [BabyPhoto]?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                Button("Автовыбор", systemImage: "wand.and.stars") { choose(nil) }
                    .accessibilityAddTraits(override == nil && !illustrated ? .isSelected : [])
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                if failed {
                    Text("Не удалось загрузить снимки этого месяца.")
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                } else if let photos {
                    if photos.isEmpty {
                        Text("В дневнике нет снимков за этот месяц.")
                            .foregroundStyle(AppDesign.Palette.secondaryText)
                    }
                    ForEach(photos) { photo in
                        Button {
                            choose(photo.id)
                        } label: {
                            MilestonePostcardPhotoRow(photo: photo, provider: provider)
                        }
                        .accessibilityAddTraits(override == photo.id ? .isSelected : [])
                    }
                } else {
                    ProgressView("Загрузка снимков…")
                }
            }
            .navigationTitle("Месяц \(month)")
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
