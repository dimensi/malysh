import ImageIO
import SwiftUI

enum MilestoneArtRole: String, CaseIterable, Sendable {
    case hero, postcard, background, foreground, thumbnail
}

enum MilestoneArt {
    static func url(for kind: MilestoneKind, role: MilestoneArtRole, bundle: Bundle) -> URL? {
        load(kind, role: role, bundle: bundle, maxPixelSize: 96)?.url
    }

    @concurrent
    static func image(for kind: MilestoneKind, role: MilestoneArtRole) async -> CGImage? {
        let maxPixelSize = switch role {
        case .thumbnail: 256
        case .postcard: 1080
        case .hero, .background, .foreground: 960
        }
        return load(kind, role: role, bundle: .main, maxPixelSize: maxPixelSize)?.image
    }

    private static func load(
        _ kind: MilestoneKind,
        role: MilestoneArtRole,
        bundle: Bundle,
        maxPixelSize: Int
    ) -> (url: URL, image: CGImage)? {
        // Shared contains temporary artwork; period-specific art takes precedence.
        for directory in [kind.rawValue, "Shared"] {
            guard !Task.isCancelled else { return nil }
            guard let url = bundle.url(
                      forResource: role.rawValue,
                      withExtension: "png",
                      subdirectory: "Milestones/\(directory)"
                  ),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                      kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary),
                  CGImageSourceGetStatus(source) == .statusComplete
            else { continue }

            return (url, image)
        }

        return nil
    }
}

struct MilestoneArtView: View {
    let kind: MilestoneKind
    let role: MilestoneArtRole
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else if role != .foreground, role != .background {
                Image(systemName: kind == .month12 ? "birthday.cake" : "sparkles")
                    .font(.largeTitle)
                    .foregroundStyle(AppDesign.Palette.accent)
            }
        }
        .accessibilityHidden(true)
        .task(id: kind) {
            let decodedImage = await MilestoneArt.image(for: kind, role: role)
            guard !Task.isCancelled else { return }
            image = decodedImage
        }
    }
}
