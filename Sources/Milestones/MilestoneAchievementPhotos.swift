import CoreGraphics
import Foundation

enum MilestonePersonalPhotoSource: Equatable, Sendable {
    case automatic
    case diary(UUID)
    case library
}

struct MilestonePersonalPhotoResult {
    let image: CGImage
    let date: Date?
    let source: MilestonePersonalPhotoSource

    var isOverride: Bool {
        source != .automatic
    }
}

struct MilestoneCelebrationPhotoSet {
    let first: CGImage?
    let last: CGImage?
    let newborn: CGImage?
    let months: [Int: CGImage]

    var hasImages: Bool {
        first != nil || last != nil || newborn != nil || (1 ... 12).contains { months[$0] != nil }
    }
}

struct MilestoneMonthPhotoSources: Equatable {
    var diary: [Int: UUID]
    var library: [Int: Data]
}

enum MilestonePostcardMonthResolver {
    static func sources(
        pins: [Int: UUID], illustrated: Set<Int>, achievement: [MilestoneKind: MilestonePhotoOverride]
    ) -> MilestoneMonthPhotoSources {
        var result = MilestoneMonthPhotoSources(diary: pins, library: [:])
        for month in 1 ... 12 where !illustrated.contains(month) {
            guard pins[month] == nil, let kind = MilestoneKind(month: month),
                  let override = achievement[kind]
            else { continue }
            switch override {
            case let .diary(id):
                result.diary[month] = id
            case let .library(data):
                result.library[month] = data
            }
        }
        return result
    }

    static func corrected(
        _ sources: MilestoneMonthPhotoSources, pins: [Int: UUID], illustrated: Set<Int>,
        achievement: [MilestoneKind: MilestonePhotoOverride], selectedIDs: [Int: UUID]
    ) -> (sources: MilestoneMonthPhotoSources, needsReselection: Bool) {
        var result = sources
        var needsReselection = false
        for month in 1 ... 12 where !illustrated.contains(month) {
            guard let pin = pins[month], selectedIDs[month] != pin else { continue }
            result.diary.removeValue(forKey: month)
            result.library.removeValue(forKey: month)
            guard let kind = MilestoneKind(month: month), let override = achievement[kind] else { continue }
            switch override {
            case let .diary(id):
                result.diary[month] = id
                needsReselection = true
            case let .library(data):
                result.library[month] = data
            }
        }
        return (result, needsReselection)
    }
}

@MainActor
enum MilestoneAchievementPhotoLoader {
    static func personalPhoto(
        provider: MilestonePhotoProvider,
        payload: MilestonePayload,
        viewer: MilestoneViewerID?,
        maxPixelSize: Int
    ) async throws -> MilestonePersonalPhotoResult? {
        if let override = await MilestonePhotoOverrideStore.override(for: payload.id, viewer: viewer) {
            try Task.checkCancellation()
            if let resolved = try await resolve(
                override: override, kind: payload.id.kind, provider: provider, maxPixelSize: maxPixelSize
            ) {
                return MilestonePersonalPhotoResult(
                    image: resolved.image, date: resolved.date, source: resolved.source
                )
            }
        }
        try Task.checkCancellation()
        guard let photo = try await provider.personalPhoto(for: payload.id.kind),
              let image = try await provider.image(for: photo, maxPixelSize: maxPixelSize)
        else { return nil }
        return MilestonePersonalPhotoResult(image: image, date: photo.capturedAt, source: .automatic)
    }

    static func celebrationPhotos(
        provider: MilestonePhotoProvider,
        payload: MilestonePayload,
        viewer: MilestoneViewerID?
    ) async throws -> MilestoneCelebrationPhotoSet {
        let overrides = await MilestonePhotoOverrideStore.overrides(for: payload.id.babyID, viewer: viewer)
        try Task.checkCancellation()
        let diaryMonthOverrides = diaryMonthOverrides(from: overrides)
        let selection = try await automaticSelection(provider: provider, overrides: diaryMonthOverrides)
        let overrideImages = try await celebrationOverrideImages(overrides: overrides, provider: provider)
        let automatic = try await automaticCelebrationImages(
            selection: selection, overrideImages: overrideImages, provider: provider
        )
        return assembleCelebrationPhotos(
            selection: selection, overrideImages: overrideImages, automatic: automatic
        )
    }

    private struct AutomaticCelebrationPhotos {
        let first: BabyPhoto?
        let last: BabyPhoto?
        let newborn: BabyPhoto?
        let images: [UUID: CGImage]
    }

    private static func diaryMonthOverrides(from overrides: [MilestoneKind: MilestonePhotoOverride]) -> [Int: UUID] {
        var result: [Int: UUID] = [:]
        for month in 1 ... 12 {
            if let kind = MilestoneKind(month: month), case let .diary(id) = overrides[kind] {
                result[month] = id
            }
        }
        return result
    }

    private static func automaticSelection(
        provider: MilestonePhotoProvider, overrides: [Int: UUID]
    ) async throws -> MilestonePhotoSelection? {
        do {
            return try await provider.selection(overrides: overrides)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private static func celebrationOverrideImages(
        overrides: [MilestoneKind: MilestonePhotoOverride],
        provider: MilestonePhotoProvider
    ) async throws -> [MilestoneKind: CGImage] {
        var images: [MilestoneKind: CGImage] = [:]
        for kind in MilestoneKind.allCases {
            guard let override = overrides[kind] else { continue }
            let featured = kind == .week01 || kind == .month12
            if let resolved = try await resolveCelebrationOverride(
                override, kind: kind, provider: provider, maxPixelSize: featured ? 1024 : 480
            ) {
                images[kind] = resolved
            }
        }
        return images
    }

    private static func automaticCelebrationImages(
        selection: MilestonePhotoSelection?,
        overrideImages: [MilestoneKind: CGImage],
        provider: MilestonePhotoProvider
    ) async throws -> AutomaticCelebrationPhotos {
        let autoNewborn = overrideImages[.week01] == nil ? selection?.newborn : nil
        let autoFirst = overrideImages[.week01] == nil ? selection?.first : nil
        let autoLast = overrideImages[.month12] == nil ? selection?.last : nil
        var candidates = [autoFirst, autoLast, autoNewborn].compactMap(\.self)
        for month in 1 ... 12 {
            guard let kind = MilestoneKind(month: month), overrideImages[kind] == nil,
                  let photo = selection?.months[month] else { continue }
            candidates.append(photo)
        }
        let featuredIDs = Set([autoFirst, autoLast, autoNewborn].compactMap { $0?.id })
        var images: [UUID: CGImage] = [:]
        var attempted: Set<UUID> = []
        for photo in candidates where attempted.insert(photo.id).inserted {
            try Task.checkCancellation()
            do {
                let size = featuredIDs.contains(photo.id) ? 1024 : 480
                guard let raw = try await provider.image(for: photo, maxPixelSize: size) else { continue }
                let cropped = await MilestonePhotoCropper.cropped(raw)
                try Task.checkCancellation()
                images[photo.id] = cropped
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A missing image must not block the remaining photos or the celebration.
                continue
            }
        }
        return AutomaticCelebrationPhotos(
            first: autoFirst, last: autoLast, newborn: autoNewborn, images: images
        )
    }

    private static func assembleCelebrationPhotos(
        selection: MilestonePhotoSelection?,
        overrideImages: [MilestoneKind: CGImage],
        automatic: AutomaticCelebrationPhotos
    ) -> MilestoneCelebrationPhotoSet {
        var months: [Int: CGImage] = [:]
        for month in 1 ... 12 {
            guard let kind = MilestoneKind(month: month) else { continue }
            if let image = overrideImages[kind] {
                months[month] = image
            } else if let photo = selection?.months[month], let image = automatic.images[photo.id] {
                months[month] = image
            }
        }
        let weekImage = overrideImages[.week01]
        let month12Image = overrideImages[.month12]
        return MilestoneCelebrationPhotoSet(
            first: weekImage ?? automatic.first.flatMap { automatic.images[$0.id] },
            last: month12Image ?? automatic.last.flatMap { automatic.images[$0.id] },
            newborn: weekImage ?? automatic.newborn.flatMap { automatic.images[$0.id] },
            months: months
        )
    }

    private struct Resolved {
        let image: CGImage
        let date: Date?
        let source: MilestonePersonalPhotoSource
    }

    private static func resolve(
        override: MilestonePhotoOverride,
        kind: MilestoneKind,
        provider: MilestonePhotoProvider,
        maxPixelSize: Int
    ) async throws -> Resolved? {
        switch override {
        case let .diary(id):
            guard let period = provider.period(for: kind),
                  let resolved = try await provider.photoImage(id: id, in: period, maxPixelSize: maxPixelSize)
            else { return nil }
            return Resolved(image: resolved.image, date: resolved.date, source: .diary(id))
        case let .library(data):
            do {
                let image = try await MilestonePhotoOverrideStore.decodeLibraryPhoto(data, maxPixelSize: maxPixelSize)
                try Task.checkCancellation()
                return Resolved(image: image, date: nil, source: .library)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return nil
            }
        }
    }

    private static func resolveCelebrationOverride(
        _ override: MilestonePhotoOverride,
        kind: MilestoneKind,
        provider: MilestonePhotoProvider,
        maxPixelSize: Int
    ) async throws -> CGImage? {
        let image: CGImage
        switch override {
        case let .diary(id):
            guard let period = provider.period(for: kind),
                  let resolved = try await provider.photoImage(id: id, in: period, maxPixelSize: maxPixelSize)
            else { return nil }
            image = resolved.image
        case let .library(data):
            do {
                image = try await MilestonePhotoOverrideStore.decodeLibraryPhoto(data, maxPixelSize: maxPixelSize)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return nil
            }
        }
        try Task.checkCancellation()
        let cropped = await MilestonePhotoCropper.cropped(image)
        try Task.checkCancellation()
        return cropped
    }
}
