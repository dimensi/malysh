import SwiftUI
import UIKit
import VisionKit

struct MedicalArchiveCamera: UIViewControllerRepresentable {
    let finish: (Result<Data, Error>?) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_: VNDocumentCameraViewController, context _: Context) {}
    func makeCoordinator() -> Coordinator {
        Coordinator(finish: finish)
    }

    @MainActor final class Coordinator: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
        let finish: (Result<Data, Error>?) -> Void

        init(finish: @escaping (Result<Data, Error>?) -> Void) {
            self.finish = finish
        }

        func documentCameraViewControllerDidCancel(_: VNDocumentCameraViewController) {
            finish(nil)
        }

        func documentCameraViewController(_: VNDocumentCameraViewController,
                                          didFailWithError error: Error)
        {
            finish(.failure(error))
        }

        func documentCameraViewController(_: VNDocumentCameraViewController,
                                          didFinishWith scan: VNDocumentCameraScan)
        {
            guard scan.pageCount > 0 else {
                finish(.failure(MedicalArchive.Failure.invalid))
                return
            }
            guard scan.pageCount <= 12 else {
                finish(.failure(MedicalArchive.Failure.tooLarge))
                return
            }
            // Images returned by VisionKit are already cropped. Bound the
            // image resolution and page count before forming a local PDF.
            let page = CGRect(x: 0, y: 0, width: 595, height: 842)
            let data = UIGraphicsPDFRenderer(bounds: page).pdfData { renderer in
                for index in 0 ..< scan.pageCount {
                    autoreleasepool {
                        let image = scan.imageOfPage(at: index)
                        let factor = min(1, 1600 / max(max(image.size.width, image.size.height), 1))
                        let size = CGSize(width: max(1, image.size.width * factor),
                                          height: max(1, image.size.height * factor))
                        let format = UIGraphicsImageRendererFormat()
                        format.scale = 1
                        format.opaque = true
                        let resized = UIGraphicsImageRenderer(size: size, format: format).image { context in
                            UIColor.white.setFill()
                            context.fill(CGRect(origin: .zero, size: size))
                            image.draw(in: CGRect(origin: .zero, size: size))
                        }
                        let compressed = resized.jpegData(compressionQuality: 0.75)
                            .flatMap { UIImage(data: $0) } ?? resized
                        let fit = min(page.width / size.width, page.height / size.height)
                        let rect = CGRect(x: (page.width - size.width * fit) / 2,
                                          y: (page.height - size.height * fit) / 2,
                                          width: size.width * fit, height: size.height * fit)
                        renderer.beginPage()
                        compressed.draw(in: rect)
                    }
                }
            }
            guard data.count <= MedicalArchive.maxBytes else {
                finish(.failure(MedicalArchive.Failure.tooLarge))
                return
            }
            finish(.success(data))
        }
    }
}
