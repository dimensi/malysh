import SwiftUI
import UIKit.UIGestureRecognizerSubclass

@MainActor
struct MilestonePostcardCropEditor: View {
    let artwork: MilestonePostcardArtwork
    let size: CGSize
    let month: Int?
    let onCommit: (MilestonePostcardCrop) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var draft: MilestonePostcardCrop
    @State private var preparation: Preparation?
    @State private var interacting = false

    init(
        artwork: MilestonePostcardArtwork, size: CGSize, month: Int?,
        onCommit: @escaping (MilestonePostcardCrop) -> Void
    ) {
        self.artwork = artwork
        self.size = size
        self.month = month
        self.onCommit = onCommit
        _draft = State(initialValue: month.map { artwork.options.monthCrops[$0] ?? .init() } ?? artwork.crop)
    }

    private var savedCrop: MilestonePostcardCrop {
        month.map { artwork.options.monthCrops[$0] ?? .init() } ?? artwork.crop
    }

    var body: some View {
        let format = artwork.options.format.size
        if size.width > 0, size.height > 0, let photo = artwork.photo(forMonth: month),
           photo.size.width > 0, photo.size.height > 0,
           let layer = artwork.layout?.layers.first(where: { $0.role == "photo" && $0.month == month }),
           let frame = layer.frame(in: CGRect(origin: .zero, size: format))
        {
            let viewport = CropViewport(size: size, format: format, frame: frame, layer: layer)
            let request = renderRequest(viewport: viewport)
            ZStack(alignment: .topLeading) {
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                if let preparation, preparation.request == request, let layers = preparation.layers {
                    canvas(photo: photo, viewport: viewport, layers: layers)
                        .overlay(alignment: .topLeading) {
                            gestureSurface(photo: photo, viewport: viewport)
                        }
                }
            }
            .frame(width: size.width, height: size.height)
            .task(id: request) {
                guard preparation?.request != request else { return }
                let layers = await Self.prepare(request)
                guard !Task.isCancelled else { return }
                preparation = Preparation(request: request, layers: layers)
            }
            .onChange(of: savedCrop) {
                draft = savedCrop
            }
            .onChange(of: request) {
                interacting = false
                draft = savedCrop
            }
        }
    }

    private func renderRequest(viewport: CropViewport) -> RenderRequest {
        // The renderer substitutes a marker for the edited photo; its crop cannot affect either composite layer.
        var options = artwork.options
        if let month {
            options.monthCrops[month] = nil
        } else {
            options.crop = .init()
            options.monthCrops = [:]
            options.monthOverrides = [:]
            options.illustratedMonths = []
        }
        let composite = MilestonePostcardArtwork(payload: artwork.payload, options: options, photo: artwork.photo,
                                                 illustration: artwork.illustration, crop: options.crop,
                                                 monthPhotos: month == nil ? [:] : artwork.monthPhotos)
        return RenderRequest(artwork: composite, month: month, viewport: viewport,
                             scale: min(displayScale, 2), isDark: colorScheme == .dark)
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
            .position(viewport.layerCenter)
            Image(decorative: layers.abovePhoto, scale: 1).resizable()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .frame(width: viewport.size.width, height: viewport.size.height)
        .clipped()
    }

    private func gestureSurface(photo: UIImage, viewport: CropViewport) -> some View {
        let opening = viewport.opening
        let isEllipse = artwork.options.template == .minimal || artwork.options.template == .circle
        return CropGestureSurface(
            isEllipse: isEllipse,
            containsPreviewPoint: { point in
                let offset = CGPoint(x: point.x - opening.width / 2, y: point.y - opening.height / 2)
                    .applying(CGAffineTransform(rotationAngle: viewport.angle))
                let position = CGPoint(x: viewport.openingCenter.x + offset.x, y: viewport.openingCenter.y + offset.y)
                return CGRect(origin: .zero, size: viewport.size).contains(position)
            },
            onPan: { delta in
                update(photo, opening: opening, zoom: draft.zoom, translation: delta)
            },
            onPinch: { scale, from, to in
                update(photo, opening: opening, zoom: draft.zoom * scale,
                       anchor: CGPoint(x: from.x - opening.width / 2, y: from.y - opening.height / 2),
                       translation: CGPoint(x: to.x - from.x, y: to.y - from.y))
            },
            onInteraction: {
                if interacting, !$0 {
                    onCommit(draft)
                }
                interacting = $0
            },
            onReset: reset
        )
        .frame(width: opening.width, height: opening.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(month.map { String(localized: "Кадрирование фото, месяц \($0)") }
            ?? String(localized: "Кадрирование фото"))
        .accessibilityValue(Double(draft.zoom).formatted(.percent.precision(.fractionLength(0))))
        .accessibilityIdentifier("milestone.postcard.preview.photo")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: update(photo, opening: opening, zoom: draft.zoom + 0.25)
            case .decrement: update(photo, opening: opening, zoom: draft.zoom - 0.25)
            @unknown default: return
            }
            onCommit(draft)
        }
        .accessibilityActions {
            Button("Сдвинуть влево") {
                update(photo, opening: opening, zoom: draft.zoom, translation: CGPoint(x: -opening.width / 10, y: 0))
                onCommit(draft)
            }
            Button("Сдвинуть вправо") {
                update(photo, opening: opening, zoom: draft.zoom, translation: CGPoint(x: opening.width / 10, y: 0))
                onCommit(draft)
            }
            Button("Сдвинуть вверх") {
                update(photo, opening: opening, zoom: draft.zoom, translation: CGPoint(x: 0, y: -opening.height / 10))
                onCommit(draft)
            }
            Button("Сдвинуть вниз") {
                update(photo, opening: opening, zoom: draft.zoom, translation: CGPoint(x: 0, y: opening.height / 10))
                onCommit(draft)
            }
        }
        .rotationEffect(.radians(viewport.angle))
        .position(viewport.openingCenter)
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
        onCommit(draft)
    }

    private struct RenderRequest: Equatable, Sendable {
        let artwork: MilestonePostcardArtwork
        let month: Int?
        let viewport: CropViewport
        let scale: CGFloat
        let isDark: Bool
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
        let traits = UITraitCollection(userInterfaceStyle: request.isDark ? .dark : .light)
        traits.performAsCurrent {
            context.setFillColor(UIColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: CGFloat(width) / viewport.size.width, y: -CGFloat(height) / viewport.size.height)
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
    let frame: CGRect
    let opening: CGRect
    let angle: CGFloat
    let scale: CGFloat
    let layerCenter: CGPoint
    let openingCenter: CGPoint

    init(size: CGSize, format: CGSize, frame: CGRect, layer: PostcardLayer) {
        self.size = size
        scale = size.width / format.width
        angle = (layer.rotation ?? 0) * .pi / 180
        let source = layer.opening(in: frame)
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        self.frame = CGRect(origin: .zero, size: frame.size).applying(transform)
        opening = source.offsetBy(dx: -frame.minX, dy: -frame.minY).applying(transform)
        layerCenter = CGPoint(x: frame.midX, y: frame.midY).applying(transform)
        let offset = CGPoint(x: opening.midX - self.frame.midX, y: opening.midY - self.frame.midY)
            .applying(CGAffineTransform(rotationAngle: angle))
        openingCenter = CGPoint(x: layerCenter.x + offset.x, y: layerCenter.y + offset.y)
    }
}

private struct CropGestureSurface: UIViewRepresentable {
    var isEllipse: Bool
    var containsPreviewPoint: (CGPoint) -> Bool
    var onPan: (CGPoint) -> Void
    var onPinch: (CGFloat, CGPoint, CGPoint) -> Void
    var onInteraction: (Bool) -> Void
    var onReset: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> GestureView {
        let view = GestureView()
        let coordinator = context.coordinator
        let pinch = PreviewPinch(target: coordinator, action: #selector(Coordinator.pinch(_:)))
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        pinch.delegate = coordinator
        pan.delegate = coordinator
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.reset))
        tap.numberOfTapsRequired = 2
        view.previewPinch = pinch
        pinch.aperture = view
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: GestureView, context: Context) {
        view.isEllipse = isEllipse
        context.coordinator.surface = self
    }

    static func dismantleUIView(_ view: GestureView, coordinator _: Coordinator) {
        view.detachPinch()
    }

    final class GestureView: UIView {
        var isEllipse = false
        var previewPinch: PreviewPinch?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detachPinch()
            guard window != nil, let previewPinch else { return }
            // The hosting view receives both preview touches; the tiny aperture still owns pan, tap and VoiceOver.
            var responder = next
            while let current = responder {
                if let controller = current as? UIViewController {
                    controller.view.addGestureRecognizer(previewPinch)
                    return
                }
                responder = current.next
            }
        }

        func detachPinch() {
            if let previewPinch {
                previewPinch.view?.removeGestureRecognizer(previewPinch)
            }
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            isEllipse ? UIBezierPath(ovalIn: bounds).contains(point) : super.point(inside: point, with: event)
        }
    }

    final class PreviewPinch: UIPinchGestureRecognizer {
        weak var aperture: GestureView?
        private var hasFirstTouch = false

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if !hasFirstTouch {
                guard let aperture, let firstTime = touches.map(\.timestamp).min(),
                      touches.contains(where: {
                          $0.timestamp == firstTime && $0.view?.isDescendant(of: aperture) == true
                              && aperture.point(inside: $0.location(in: aperture), with: event)
                      })
                else {
                    state = .failed
                    return
                }
                hasFirstTouch = true
            }
            super.touchesBegan(touches, with: event)
        }

        override func reset() {
            super.reset()
            hasFirstTouch = false
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var surface: CropGestureSurface
        private var previousCenter: CGPoint?
        private var isPanning = false

        init(_ surface: CropGestureSurface) {
            self.surface = surface
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            (gestureRecognizer is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
                || (gestureRecognizer is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
        }

        func gestureRecognizer(
            _: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            (other.view as? UIScrollView)?.panGestureRecognizer === other
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let pinch = gestureRecognizer as? PreviewPinch else { return true }
            guard let aperture = pinch.aperture else { return false }
            return surface.containsPreviewPoint(touch.location(in: aperture))
        }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began, .changed:
                isPanning = true
                guard previousCenter == nil else { return }
                surface.onInteraction(true)
                surface.onPan(gesture.translation(in: gesture.view))
                gesture.setTranslation(.zero, in: gesture.view)
            default:
                isPanning = false
                if previousCenter == nil {
                    surface.onInteraction(false)
                }
            }
        }

        @objc func pinch(_ gesture: PreviewPinch) {
            switch gesture.state {
            case .began, .changed:
                guard gesture.numberOfTouches == 2, let aperture = gesture.aperture else { return }
                let center = gesture.location(in: aperture)
                surface.onInteraction(true)
                if let previousCenter {
                    surface.onPinch(gesture.scale, previousCenter, center)
                }
                gesture.scale = 1
                previousCenter = center
            default:
                previousCenter = nil
                if !isPanning {
                    surface.onInteraction(false)
                }
            }
        }

        @objc func reset() {
            surface.onReset()
        }
    }
}
