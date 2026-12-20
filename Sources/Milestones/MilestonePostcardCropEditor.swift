import SwiftUI

@MainActor
struct MilestonePostcardCropEditor: View {
    let artwork: MilestonePostcardArtwork
    let month: Int?
    let onApply: (MilestonePostcardCrop) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @State private var draft: MilestonePostcardCrop
    @State private var preparation: Preparation?
    @State private var interacting = false

    init(artwork: MilestonePostcardArtwork, month: Int?, onApply: @escaping (MilestonePostcardCrop) -> Void) {
        self.artwork = artwork
        self.month = month
        self.onApply = onApply
        _draft = State(initialValue: month.map { artwork.options.monthCrops[$0] ?? .init() } ?? artwork.crop)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let photo = artwork.photo(forMonth: month), photo.size.width > 0, photo.size.height > 0,
                   let layer = artwork.layout?.layers.first(where: { $0.role == "photo" && $0.month == month }),
                   let frame = layer.frame(in: CGRect(origin: .zero, size: artwork.options.format.size))
                {
                    GeometryReader { geometry in
                        let viewport = CropViewport(size: geometry.size, frame: frame, layer: layer)
                        let request = RenderRequest(artwork: artwork, month: month, viewport: viewport,
                                                    scale: min(displayScale, 2))
                        Group {
                            if let preparation, preparation.request == request {
                                if let layers = preparation.layers {
                                    canvas(photo: photo, viewport: viewport, layers: layers)
                                } else {
                                    ContentUnavailableView("Не удалось открыть фото", systemImage: "photo")
                                }
                            } else {
                                ProgressView()
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .task(id: request) {
                            guard viewport.scale > 0, preparation?.request != request else { return }
                            let layers = await Self.prepare(request)
                            guard !Task.isCancelled else { return }
                            preparation = Preparation(request: request, layers: layers)
                        }
                    }
                } else {
                    ContentUnavailableView("Фото недоступно", systemImage: "photo")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: AppDesign.Spacing.group) {
                Button("Сбросить", action: reset)
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    .disabled(draft == .init())
                    .accessibilityIdentifier("milestone.postcard.crop.reset")
            }
            .background { Color.black.ignoresSafeArea() }
            .navigationTitle("Кадрирование")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("milestone.postcard.crop.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Применить", systemImage: "checkmark") {
                        onApply(draft)
                        dismiss()
                    }
                    .labelStyle(.iconOnly)
                    .disabled(preparation?.layers == nil)
                    .accessibilityIdentifier("milestone.postcard.crop.apply")
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func canvas(photo: UIImage, viewport: CropViewport, layers: CompositeLayers) -> some View {
        let opening = viewport.opening
        let imageSize = draft.imageSize(for: photo, in: opening.size)
        let travel = draft.travel(for: photo, in: opening.size)
        return ZStack(alignment: .topLeading) {
            Image(decorative: layers.belowPhoto, scale: 1).resizable()
            ZStack(alignment: .topLeading) {
                Image(uiImage: photo)
                    .resizable()
                    .frame(width: imageSize.width, height: imageSize.height)
                    .position(x: opening.midX + draft.x * travel.width, y: opening.midY + draft.y * travel.height)
                if interacting {
                    grid(in: opening)
                }
            }
            .frame(width: viewport.frame.width, height: viewport.frame.height)
            .rotationEffect(.radians(viewport.angle))
            .position(viewport.project(CGPoint(x: viewport.layerFrame.midX, y: viewport.layerFrame.midY)))
            Image(decorative: layers.abovePhoto, scale: 1).resizable()
        }
        .allowsHitTesting(false)
        .frame(width: viewport.size.width, height: viewport.size.height)
        .clipped()
        .overlay {
            CropGestureSurface(
                onPan: { delta in
                    let movement = viewport.unrotate(delta)
                    update(photo, opening: opening, zoom: draft.zoom, translation: movement)
                },
                onPinch: { scale, from, to in
                    update(photo, opening: opening, zoom: draft.zoom * scale,
                           anchor: viewport.unrotate(CGPoint(
                               x: from.x - viewport.center.x,
                               y: from.y - viewport.center.y
                           )),
                           translation: viewport.unrotate(CGPoint(x: to.x - from.x, y: to.y - from.y)))
                },
                onInteraction: { interacting = $0 },
                onReset: reset
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Кадрирование фото")
        .accessibilityValue(Double(draft.zoom).formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: update(photo, opening: opening, zoom: draft.zoom + 0.25)
            case .decrement: update(photo, opening: opening, zoom: draft.zoom - 0.25)
            @unknown default: break
            }
        }
        .accessibilityActions {
            Button("Сдвинуть влево") {
                update(photo, opening: opening, zoom: draft.zoom, translation: CGPoint(x: -opening.width / 10, y: 0))
            }
            Button("Сдвинуть вправо") {
                update(photo, opening: opening, zoom: draft.zoom, translation: CGPoint(x: opening.width / 10, y: 0))
            }
            Button("Сдвинуть вверх") {
                update(photo, opening: opening, zoom: draft.zoom, translation: CGPoint(x: 0, y: -opening.height / 10))
            }
            Button("Сдвинуть вниз") {
                update(photo, opening: opening, zoom: draft.zoom, translation: CGPoint(x: 0, y: opening.height / 10))
            }
        }
    }

    private func grid(in opening: CGRect) -> some View {
        Path { path in
            for fraction in [1.0 / 3, 2.0 / 3] {
                let x = opening.minX + fraction * opening.width
                let y = opening.minY + fraction * opening.height
                path.move(to: CGPoint(x: x, y: opening.minY))
                path.addLine(to: CGPoint(x: x, y: opening.maxY))
                path.move(to: CGPoint(x: opening.minX, y: y))
                path.addLine(to: CGPoint(x: opening.maxX, y: y))
            }
        }
        .stroke(.white.opacity(0.55), lineWidth: 0.75)
    }

    private func update(
        _ photo: UIImage, opening: CGRect, zoom: CGFloat, anchor: CGPoint = .zero, translation: CGPoint = .zero
    ) {
        let nextZoom = min(max(zoom, 1), 3)
        let ratio = nextZoom / draft.zoom
        let oldTravel = draft.travel(for: photo, in: opening.size)
        let next = MilestonePostcardCrop(zoom: nextZoom)
        let travel = next.travel(for: photo, in: opening.size)
        // Keep the source point under the pinch midpoint fixed unless the edge clamps.
        let x = (draft.x * oldTravel.width - anchor.x) * ratio + anchor.x + translation.x
        let y = (draft.y * oldTravel.height - anchor.y) * ratio + anchor.y + translation.y
        draft = MilestonePostcardCrop(
            zoom: nextZoom,
            x: travel.width > 0 ? min(max(x / travel.width, -1), 1) : 0,
            y: travel.height > 0 ? min(max(y / travel.height, -1), 1) : 0
        )
    }

    private func reset() {
        draft = .init()
    }

    private struct RenderRequest: Equatable, Sendable {
        let artwork: MilestonePostcardArtwork
        let month: Int?
        let viewport: CropViewport
        let scale: CGFloat
    }

    private struct Preparation {
        let request: RenderRequest
        let layers: CompositeLayers?
    }

    private struct CompositeLayers: Sendable {
        let belowPhoto: CGImage
        let abovePhoto: CGImage
    }

    @concurrent
    private static func prepare(_ request: RenderRequest) async -> CompositeLayers? {
        autoreleasepool {
            guard let black = render(.black, request: request),
                  let white = render(.white, request: request),
                  let clear = render(.clear, request: request),
                  let blackBytes = black.data?.assumingMemoryBound(to: UInt8.self),
                  let whiteBytes = white.data?.assumingMemoryBound(to: UInt8.self),
                  let clearBytes = clear.data?.assumingMemoryBound(to: UInt8.self)
            else { return nil }

            // White minus black measures how much of the photo the renderer lets through.
            // Black is the premultiplied foreground; the clear pass recovers the paper
            // behind transparent source pixels and where a photo stops at the mask fringe.
            for row in 0 ..< black.height {
                guard !Task.isCancelled else { return nil }
                for column in 0 ..< black.width {
                    let pixel = row * black.bytesPerRow + column * 4
                    let red = Int(whiteBytes[pixel]) - Int(blackBytes[pixel])
                    let green = Int(whiteBytes[pixel + 1]) - Int(blackBytes[pixel + 1])
                    let blue = Int(whiteBytes[pixel + 2]) - Int(blackBytes[pixel + 2])
                    let transmission = max(0, (red + green + blue + 1) / 3)
                    guard transmission > 0 else { continue }
                    let alpha = 255 - transmission
                    for offset in pixel ..< pixel + 3 {
                        let foreground = Int(blackBytes[offset])
                        let residual = max(0, Int(clearBytes[offset]) - foreground)
                        clearBytes[offset] = UInt8(clamping: (residual * 255 + transmission / 2) / transmission)
                        blackBytes[offset] = UInt8(min(foreground, alpha))
                    }
                    blackBytes[pixel + 3] = UInt8(alpha)
                }
            }
            guard let below = clear.makeImage(), let above = black.makeImage() else { return nil }
            return CompositeLayers(belowPhoto: below, abovePhoto: above)
        }
    }

    private nonisolated static func render(_ color: UIColor, request: RenderRequest) -> CGContext? {
        guard !Task.isCancelled, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let viewport = request.viewport
        let width = Int(ceil(viewport.size.width * request.scale))
        let height = Int(ceil(viewport.size.height * request.scale))
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: bitmapInfo
        )
        else { return nil }
        let traits = UITraitCollection(userInterfaceStyle: .dark)
        traits.performAsCurrent {
            context.setFillColor(UIColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: CGFloat(width) / viewport.size.width, y: -CGFloat(height) / viewport.size.height)
            let origin = viewport.project(.zero)
            context.translateBy(x: origin.x, y: origin.y)
            let marker = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { renderer in
                renderer.cgContext.setFillColor(color.cgColor)
                renderer.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            let artwork = request.artwork
            var options = artwork.options
            var photos = artwork.monthPhotos
            // Cover the entire authored layer, including mask pixels beyond `inner`.
            let opening = viewport.opening
            let edge = 2 * max(opening.midX, viewport.frame.width - opening.midX,
                               opening.midY, viewport.frame.height - opening.midY)
            let crop = MilestonePostcardCrop(zoom: edge / max(opening.width, opening.height))
            if let month = request.month {
                photos[month] = marker
                options.monthCrops[month] = crop
            }
            let markedArtwork = MilestonePostcardArtwork(
                payload: artwork.payload, options: options, photo: request.month == nil ? marker : artwork.photo,
                illustration: artwork.illustration, crop: request.month == nil ? crop : artwork.crop,
                monthPhotos: photos
            )
            let size = options.format.size
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            markedArtwork.draw(
                in: context,
                size: CGSize(width: size.width * viewport.scale, height: size.height * viewport.scale)
            )
        }
        return context
    }
}

private struct CropViewport: Equatable, Sendable {
    let size: CGSize
    let layerFrame: CGRect
    let frame: CGRect
    let opening: CGRect
    let angle: CGFloat
    let scale: CGFloat
    let center: CGPoint
    private let openingCenter: CGPoint

    init(size: CGSize, frame: CGRect, layer: PostcardLayer) {
        self.size = size
        layerFrame = frame
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        angle = (layer.rotation ?? 0) * .pi / 180
        let source = layer.opening(in: frame)
        let rotation = CGAffineTransform(rotationAngle: angle)
        let rotatedSize = CGRect(origin: .zero, size: source.size).applying(rotation).size
        let margin = AppDesign.Spacing.actionInset * 2
        scale = max(0, min((size.width - margin) / rotatedSize.width, (size.height - margin) / rotatedSize.height))
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        self.frame = CGRect(origin: .zero, size: frame.size).applying(transform)
        opening = source.offsetBy(dx: -frame.minX, dy: -frame.minY).applying(transform)
        let offset = CGPoint(x: source.midX - frame.midX, y: source.midY - frame.midY).applying(rotation)
        openingCenter = CGPoint(x: frame.midX + offset.x, y: frame.midY + offset.y)
    }

    func project(_ point: CGPoint) -> CGPoint {
        CGPoint(x: center.x + (point.x - openingCenter.x) * scale, y: center.y + (point.y - openingCenter.y) * scale)
    }

    func unrotate(_ point: CGPoint) -> CGPoint {
        point.applying(CGAffineTransform(rotationAngle: -angle))
    }
}

private struct CropGestureSurface: UIViewRepresentable {
    var onPan: (CGPoint) -> Void
    var onPinch: (CGFloat, CGPoint, CGPoint) -> Void
    var onInteraction: (Bool) -> Void
    var onReset: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let coordinator = context.coordinator
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinch(_:)))
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        pinch.delegate = coordinator
        pan.delegate = coordinator
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.reset))
        tap.numberOfTapsRequired = 2
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_: UIView, context: Context) {
        context.coordinator.surface = self
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var surface: CropGestureSurface
        private var previousCenter: CGPoint?

        init(_ surface: CropGestureSurface) {
            self.surface = surface
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            (gestureRecognizer is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
                || (gestureRecognizer is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
        }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard previousCenter == nil else { return }
            switch gesture.state {
            case .began, .changed:
                surface.onInteraction(true)
                surface.onPan(gesture.translation(in: gesture.view))
                gesture.setTranslation(.zero, in: gesture.view)
            default:
                surface.onInteraction(false)
            }
        }

        @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began, .changed:
                guard gesture.numberOfTouches == 2 else { return }
                let center = gesture.location(in: gesture.view)
                surface.onInteraction(true)
                if let previousCenter {
                    surface.onPinch(gesture.scale, previousCenter, center)
                }
                gesture.scale = 1
                previousCenter = center
            default:
                previousCenter = nil
                surface.onInteraction(false)
            }
        }

        @objc func reset() {
            surface.onReset()
        }
    }
}
