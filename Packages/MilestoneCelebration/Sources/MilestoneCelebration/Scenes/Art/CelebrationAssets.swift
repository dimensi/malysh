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
        func request(_ key: String, _ length: Int) {
            requests[key] = max(requests[key] ?? 0, length)
        }

        let kits = birthday ? ["week01"] + (1 ... 12).map(monthArtKey) : [kind]
        for kit in kits {
            request("\(kit)/hero", birthday ? 760 : 960)
            if kit == "month09" {
                request("\(kit)/hide", birthday ? 760 : 960)
            }
            if birthday {
                request("\(kit)/thumbnail", 144)
            } else {
                request("\(kit)/background", 1600)
                request("\(kit)/postcard", 820)
                request("\(kit)/thumbnail", 280)
            }
            for prop in heroProps(kit) {
                if birthday, kit != "week01", kit != "month12",
                   prop.key.hasSuffix("/foreground") || prop.key.hasSuffix("/cloud_back")
                {
                    continue
                }
                request(prop.key, propLength(prop.key, birthday: birthday))
            }
        }
        let digits = birthday ? "1" : CelebrationTheme(kind: kind, name: "").digits
        for digit in digits {
            request("Shared/balloon_\(digit)", 760)
        }
        if birthday {
            for layer in birthdayLayers + pawLiftFrames {
                request("Birthday/\(layer)", 1920)
            }
            request("Shared/cake", 860)
            request("Shared/candle", 520)
            request("Shared/familyPhoto", 720)
        } else {
            let themeProps = CelebrationTheme(kind: kind, name: "").ornaments.map(\.asset)
            for name in themeProps + ["cloud_back", "bottle", "moon"] {
                request("Shared/\(name)", 480)
            }
        }

        return requests
    }

    private static func propLength(_ key: String, birthday: Bool) -> Int {
        let name = key.split(separator: "/").last.map(String.init) ?? key
        switch name {
        case "hero", "hide":
            return birthday ? 760 : 960
        case "foreground", "cloud_back":
            return birthday ? 960 : 1200
        case "mat":
            return birthday ? 760 : 960
        case "podium":
            return birthday ? 760 : 1200
        case "shadow_bear", "shadow_cart", "shadow_ball", "shadow_tower",
             "shadow_joint", "shadow_paw", "shadow_feet", "shadow_band", "shadow_box", "shadow_base":
            return birthday ? 640 : 800
        case "bunting", "crown", "gift", "cake", "ball", "block_lilac", "block_mint",
             "bowl", "spoon", "grip":
            return birthday ? 480 : 700
        default:
            return birthday ? 320 : 560
        }
    }

    private nonisolated static func load(
        _ key: String, length: Int, bundle: Bundle, provider: Provider?, photo: URL?
    ) -> CGImage? {
        let parts = key.split(separator: "/", maxSplits: 1)
        let folder = String(parts[0])
        let name = String(parts[1])
        for directory in folder == "Shared" || folder == "Birthday" ? [folder] : [folder, "Shared"] {
            let candidate = "\(directory)/\(name)"
            let animationName = directory == "Shared" && name == "foreground" ? "cloud_front" : name
            let urls = [
                candidate == "Shared/familyPhoto" ? photo : nil,
                provider?(candidate),
                bundle.url(
                    forResource: animationName, withExtension: "png",
                    subdirectory: "MilestoneAnimation/\(directory)"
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
