import CoreGraphics
import Foundation
import Vision

/// Local, offline face-aware crop for birthday film photos. Runs off MainActor.
enum MilestonePhotoCropper {
    @concurrent
    static func cropped(_ image: CGImage) async -> CGImage {
        guard !Task.isCancelled else { return image }
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        guard !Task.isCancelled, let faces = request.results, !faces.isEmpty else { return image }
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let largest = faces.max { lhs, rhs in
            lhs.boundingBox.width * lhs.boundingBox.height < rhs.boundingBox.width * rhs.boundingBox.height
        }
        guard let box = largest?.boundingBox else { return image }
        let face = CGRect(
            x: box.minX * width,
            y: (1 - box.maxY) * height,
            width: box.width * width,
            height: box.height * height
        )
        let side = min(max(face.width, face.height) * 2.6, min(width, height))
        guard side > 1 else { return image }
        let centerX = face.midX
        let centerY = face.midY
        let x = max(0, min(width - side, centerX - side / 2)).rounded()
        let y = max(0, min(height - side, centerY - side / 2)).rounded()
        let rect = CGRect(x: x, y: y, width: side.rounded(), height: side.rounded())
        return image.cropping(to: rect) ?? image
    }
}
