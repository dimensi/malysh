import Foundation
import MilestoneCelebration

@MainActor
enum MilestoneCelebrationAssets {
    static func make() -> CelebrationAssets {
        CelebrationAssets(provider: { key in
            let parts = key.split(separator: "/", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            // The birthday album uses the same composed bears as the collection.
            guard parts[1] == "thumbnail", let kind = MilestoneKind(rawValue: String(parts[0])) else { return nil }
            return MilestoneArt.url(for: kind, role: .thumbnail, bundle: .main)
        })
    }

    static func audio() -> AudioAssetProvider {
        AudioAssetProvider { name in
            Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "MilestoneAudio")
        }
    }

    static func audioThemeURL() -> URL? {
        Bundle.main.url(forResource: "theme", withExtension: "json", subdirectory: "MilestoneAudio")
    }
}
