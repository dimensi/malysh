import Foundation
import ImageIO
import Observation
import UIKit

@MainActor
@Observable
public final class CelebrationAssets {
    /// Returns the file URL for a suffix-free asset key. Called off the main actor.
    public typealias Provider = @Sendable (String) -> URL?

    private let bundle: Bundle
    private let provider: Provider?
    private let familyPhotoURL: URL?
    private var images: [String: UIImage] = [:]
    @ObservationIgnored private var loading: Task<[String: CGImage], Never>?
    @ObservationIgnored private var generation = 0

    public convenience init(bundle: Bundle = .main) {
        self.init(bundle: bundle, provider: nil)
    }

    public init(bundle: Bundle = .main, provider: Provider?, familyPhotoURL: URL? = nil) {
        self.bundle = bundle
        self.provider = provider
        self.familyPhotoURL = familyPhotoURL
    }

    public func image(_ name: String) -> UIImage? {
        images[name]
    }

    public func prepare(kind: String, birthday: Bool) async {
        release()
        let revision = generation
        let bundle = bundle
        let provider = provider
        let photo = familyPhotoURL
        let requests = Self.requests(kind: kind, birthday: birthday)
        let task = Task.detached(priority: .userInitiated) {
            var decoded: [String: CGImage] = [:]
            for (key, length) in requests {
                if Task.isCancelled {
                    break
                }
                if let image = Self.load(key, length: length, bundle: bundle, provider: provider, photo: photo) {
                    decoded[key] = image
                }
            }

            return decoded
        }
        loading = task

        let decoded = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }

        guard revision == generation else { return }
        loading = nil
        guard !Task.isCancelled else { return }
        images = decoded.mapValues { UIImage(cgImage: $0) }
        hasBirthdayLayers = birthday && Self.birthdayLayers.allSatisfy { images["Birthday/\($0)"] != nil }
    }

    public func release() {
        generation += 1
        loading?.cancel()
        loading = nil
        images.removeAll()
        hasBirthdayLayers = false
    }

    static let pawLiftFrames = [
        "bear_lift_01", "bear_lift_02", "bear_lift_03",
        "bear_lift_04", "bear_lift_05", "bear_lift_06",
    ]

    private static let birthdayLayers = [
        "background", "balloon_left", "balloon_right", "garland", "cake_shadow", "cake", "paw_shadow",
        "bear_waiting", "bear_inhale", "bear_eyes_closed", "bear_blowing", "bear_celebrating",
        "candle_shadow", "candle_1", "foreground",
    ]

    private(set) var hasBirthdayLayers = false

    private static func requests(kind: String, birthday: Bool) -> [String: Int] {
        var requests: [String: Int] = [
            "Shared/trumpet": 420, "Shared/bottle_mini": 180,
            "Shared/moon_mini": 180, "Shared/diaper": 240,
        ]
        let kits = birthday ? ["week01"] + (1 ... 12).map(monthArtKey) : [kind]
        for kit in kits {
            requests["\(kit)/hero"] = birthday ? 480 : 960
            if kit == "month09" {
                requests["\(kit)/hide"] = birthday ? 480 : 960
            }
            if birthday {
                requests["\(kit)/thumbnail"] = 144
            } else {
                requests["\(kit)/foreground"] = 1000
                requests["\(kit)/background"] = 1600
                requests["\(kit)/postcard"] = 820
                requests["\(kit)/thumbnail"] = 280
                if kit == "month03" || kit == "month04" {
                    requests["\(kit)/cloud_back"] = 1000
                }
            }
            for prop in heroProps(kit) {
                requests[prop.key(in: kit)] = birthday ? 260 : 560
            }
        }
        let digits = birthday ? "1" : CelebrationTheme(kind: kind, name: "").digits
        for digit in digits {
            requests["Shared/balloon_\(digit)"] = 760
        }
        if birthday {
            for layer in birthdayLayers + pawLiftFrames {
                requests["Birthday/\(layer)"] = 1920
            }
            requests["Shared/cake"] = 860
            requests["Shared/candle"] = 520
            requests["Shared/familyPhoto"] = 720
        } else {
            let themeProps = CelebrationTheme(kind: kind, name: "").ornaments.map(\.asset)
            for name in themeProps + ["cloud_back", "bottle", "moon"] {
                requests["Shared/\(name)"] = 480
            }
        }

        return requests
    }

    private nonisolated static func load(
        _ key: String, length: Int, bundle: Bundle, provider: Provider?, photo: URL?
    ) -> CGImage? {
        let parts = key.split(separator: "/", maxSplits: 1)
        let folder = String(parts[0])
        let name = String(parts[1])
        for directory in folder == "Shared" || folder == "Birthday" ? [folder] : [folder, "Shared"] {
            let candidate = "\(directory)/\(name)"
            // Months three and four share the same two cloud layers.
            let animationDirectory = directory == "month04" && (name == "foreground" || name == "cloud_back")
                ? "month03" : directory
            let urls = [
                candidate == "Shared/familyPhoto" ? photo : nil,
                provider?(candidate),
                bundle.url(
                    forResource: name, withExtension: "png", subdirectory: "MilestoneAnimation/\(animationDirectory)"
                ),
                bundle.url(forResource: name, withExtension: "png", subdirectory: "Milestones/\(directory)"),
                bundle.url(forResource: name, withExtension: "png", subdirectory: directory),
            ]
            for url in urls.compactMap(\.self) {
                guard !Task.isCancelled else { return nil }
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                          kCGImageSourceShouldCacheImmediately: true,
                          kCGImageSourceThumbnailMaxPixelSize: length,
                      ] as CFDictionary),
                      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
                else { continue }

                return image
            }
        }

        return nil
    }
}
