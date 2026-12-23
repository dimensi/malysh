import SwiftUI
import UIKit

@MainActor
struct PhotoZoomView: UIViewRepresentable {
    let photoID: UUID
    let image: UIImage
    let accessibilityIdentifier: String
    let accessibilityLabel: String
    let resetToken: UUID
    let onZoomChange: (Bool) -> Void
    let onTap: () -> Void
    let onSwipeDown: () -> Void

    func makeUIView(context _: Context) -> PhotoZoomContainerView {
        let view = PhotoZoomContainerView()
        configure(view)
        return view
    }

    func updateUIView(_ view: PhotoZoomContainerView, context _: Context) {
        configure(view)
    }

    private func configure(_ view: PhotoZoomContainerView) {
        view.configure(
            photoID: photoID,
            image: image,
            identifier: accessibilityIdentifier,
            label: accessibilityLabel,
            resetToken: resetToken
        )
        view.onZoomChange = onZoomChange
        view.onSwipeDown = onSwipeDown
        view.setHandlers(onTap: onTap)
    }
}

@MainActor
final class PhotoZoomContainerView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let scrollView = PhotoZoomScrollView()
    private let imageView = PhotoZoomImageView()
    private var photoID: UUID?
    private var resetToken: UUID?
    private var viewportSize: CGSize = .zero
    private var onTap: (() -> Void)?
    var onZoomChange: ((Bool) -> Void)?
    var onSwipeDown: (() -> Void)?
    private var isZoomed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = .clear

        scrollView.delegate = self
        scrollView.backgroundColor = .clear
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.isAccessibilityElement = false

        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        imageView.onActivate = { [weak self] in self?.onTap?() }
        scrollView.addSubview(imageView)
        addSubview(scrollView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
        doubleTap.numberOfTapsRequired = 2
        tap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(doubleTap)
        tap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(tap)
        let swipe = UIPanGestureRecognizer(target: self, action: #selector(swipeDown))
        swipe.maximumNumberOfTouches = 1
        swipe.delegate = self
        addGestureRecognizer(swipe)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        photoID: UUID,
        image: UIImage,
        identifier: String,
        label: String,
        resetToken: UUID
    ) {
        let photoChanged = self.photoID != photoID
        self.photoID = photoID
        if photoChanged {
            imageView.image = image
        }
        imageView.accessibilityIdentifier = identifier
        imageView.accessibilityLabel = label
        imageView.accessibilityHint = String(
            localized: "Двойное касание скрывает или показывает элементы управления."
        )
        if photoChanged || self.resetToken != resetToken {
            self.resetToken = resetToken
            resetZoom()
        }
    }

    func setHandlers(onTap: @escaping () -> Void) {
        self.onTap = onTap
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != viewportSize else { return }
        let zoom = scrollView.zoomScale
        let center = scrollView.convert(CGPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY), to: imageView)
        let size = imageView.bounds.size
        viewportSize = bounds.size
        scrollView.frame = bounds
        resetZoom()
        if zoom > 1, size.width > 0, size.height > 0, !bounds.isEmpty {
            let fitted = imageView.bounds.size
            let rect = CGSize(width: bounds.width / zoom, height: bounds.height / zoom)
            scrollView.zoom(to: CGRect(x: center.x / size.width * fitted.width - rect.width / 2,
                                       y: center.y / size.height * fitted.height - rect.height / 2,
                                       width: rect.width, height: rect.height), animated: false)
        }
    }

    func viewForZooming(in _: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_: UIScrollView) {
        centerImage()
        let zoomed = scrollView.zoomScale > 1.01
        if zoomed != isZoomed {
            isZoomed = zoomed
            DispatchQueue.main.async { [weak self] in self?.onZoomChange?(zoomed) }
        }
    }

    func scrollViewDidEndZooming(_: UIScrollView, with _: UIView?, atScale _: CGFloat) {
        centerImage()
    }

    private func centerImage() {
        let horizontal = max((scrollView.bounds.width - scrollView.contentSize.width) / 2, 0)
        let vertical = max((scrollView.bounds.height - scrollView.contentSize.height) / 2, 0)
        let inset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        if scrollView.contentInset != inset {
            scrollView.contentInset = inset
        }
    }

    private func resetZoom() {
        if scrollView.zoomScale != scrollView.minimumZoomScale {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: false)
        }
        if let size = imageView.image?.size, size.width > 0, size.height > 0, !bounds.isEmpty {
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            let fitted = CGSize(width: size.width * scale, height: size.height * scale)
            imageView.frame = CGRect(origin: .zero, size: fitted)
            scrollView.contentSize = fitted
            centerImage()
            scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
        }
    }

    @objc private func handleTap() {
        onTap?()
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool {
        true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: self)
        return !isZoomed && velocity.y > abs(velocity.x)
    }

    @objc private func swipeDown(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .ended, gesture.translation(in: self).y > 90 else { return }
        onSwipeDown?()
    }

    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
            return
        }
        let center = gesture.location(in: imageView)
        let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        scrollView.zoom(to: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                                   width: size.width, height: size.height), animated: true)
    }
}

private final class PhotoZoomScrollView: UIScrollView {
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer,
           zoomScale <= minimumZoomScale + 0.01,
           gestureRecognizer.numberOfTouches < 2
        {
            return false
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}

private final class PhotoZoomImageView: UIImageView {
    var onActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return super.accessibilityActivate() }
        onActivate()
        return true
    }
}
