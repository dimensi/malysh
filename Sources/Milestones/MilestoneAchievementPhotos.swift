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
    let diaryID: UUID?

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

struct MilestonePostcardMonthPhotoRequest {
    let payload: MilestonePayload
    let viewer: MilestoneViewerID?
    let pins: [Int: UUID]
    let illustrated: Set<Int>
    let maxPixelSize: Int
    let canReuse: Bool
    let reusableImages: [Int: CGImage]
    let reusableIDs: [Int: UUID]
}

struct MilestonePostcardMonthPhotoResult {
    let images: [Int: CGImage]
    let diaryIDs: [Int: UUID]
}

@MainActor
enum MilestonePostcardMonthPhotoLoader {
    static func load(
        provider: MilestonePhotoProvider,
        request: MilestonePostcardMonthPhotoRequest
    ) async throws -> MilestonePostcardMonthPhotoResult {
        let overrides = await MilestonePhotoOverrideStore.overrides(
            for: request.payload.id.babyID, viewer: request.viewer
        )
        try Task.checkCancellation()
        let automatic = try await provider.selection()
        try Task.checkCancellation()
        var images: [Int: CGImage] = [:]
        var ids: [Int: UUID] = [:]
        for month in 1 ... 12 where !request.illustrated.contains(month) {
            try Task.checkCancellation()
            guard request.payload.window.monthPeriods.indices.contains(month - 1),
                  let kind = MilestoneKind(month: month)
            else { continue }
            let context = MonthContext(
                month: month,
                period: request.payload.window.monthPeriods[month - 1],
                provider: provider,
                request: request
            )
            guard let loaded = try await monthImage(
                context, automatic: automatic.months[month], override: overrides[kind]
            ) else { continue }
            images[month] = loaded.image
            if let diaryID = loaded.diaryID {
                ids[month] = diaryID
            }
        }
        return MilestonePostcardMonthPhotoResult(images: images, diaryIDs: ids)
    }

    private struct MonthContext {
        let month: Int
        let period: MilestonePeriod
        let provider: MilestonePhotoProvider
        let request: MilestonePostcardMonthPhotoRequest
    }

    private static func monthImage(
        _ context: MonthContext, automatic: BabyPhoto?, override: MilestonePhotoOverride?
    ) async throws -> (image: CGImage, diaryID: UUID?)? {
        if let pin = context.request.pins[context.month],
           let image = try await diaryImage(id: pin, context: context)
        {
            return (image, pin)
        }
        if let override, let image = try await achievementImage(override, context: context) {
            return (image, diaryOverrideID(override))
        }
        guard let automatic else { return nil }
        if let reused = reusableImage(id: automatic.id, month: context.month, request: context.request) {
            return (reused, automatic.id)
        }
        do {
            guard let image = try await context.provider.image(
                for: automatic, maxPixelSize: context.request.maxPixelSize
            ) else { return nil }
            return (image, automatic.id)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private static func diaryImage(id: UUID, context: MonthContext) async throws -> CGImage? {
        if let reused = reusableImage(id: id, month: context.month, request: context.request) {
            return reused
        }
        do {
            return try await context.provider.photoImage(
                id: id, in: context.period, maxPixelSize: context.request.maxPixelSize
            )?.image
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private static func achievementImage(
        _ override: MilestonePhotoOverride, context: MonthContext
    ) async throws -> CGImage? {
        switch override {
        case let .diary(id):
            return try await diaryImage(id: id, context: context)
        case let .library(data):
            do {
                let image = try await MilestonePhotoOverrideStore.decodeLibraryPhoto(
                    data, maxPixelSize: context.request.maxPixelSize
                )
                try Task.checkCancellation()
                return image
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return nil
            }
        }
    }

    private static func diaryOverrideID(_ override: MilestonePhotoOverride) -> UUID? {
        if case let .diary(id) = override {
            id
        } else {
            nil
        }
    }

    private static func reusableImage(
        id: UUID, month: Int, request: MilestonePostcardMonthPhotoRequest
    ) -> CGImage? {
        guard request.canReuse, request.reusableIDs[month] == id else { return nil }
        return request.reusableImages[month]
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
                    image: resolved.image, date: resolved.date, source: resolved.source, diaryID: resolved.diaryID
                )
            }
        }
        try Task.checkCancellation()
        guard let photo = try await provider.personalPhoto(for: payload.id.kind),
              let image = try await provider.image(for: photo, maxPixelSize: maxPixelSize)
        else { return nil }
        return MilestonePersonalPhotoResult(
            image: image, date: photo.capturedAt, source: .automatic, diaryID: photo.id
        )
    }

    static func celebrationPhotos(
        provider: MilestonePhotoProvider,
        payload: MilestonePayload,
        viewer: MilestoneViewerID?
    ) async throws -> MilestoneCelebrationPhotoSet {
        let overrides = await MilestonePhotoOverrideStore.overrides(for: payload.id.babyID, viewer: viewer)
        try Task.checkCancellation()
        let selection = try await automaticSelection(provider: provider)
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

    private static func automaticSelection(
        provider: MilestonePhotoProvider
    ) async throws -> MilestonePhotoSelection? {
        do {
            return try await provider.selection()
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
        let diaryID: UUID?
    }

    private static func resolve(
        override: MilestonePhotoOverride,
        kind: MilestoneKind,
        provider: MilestonePhotoProvider,
        maxPixelSize: Int
    ) async throws -> Resolved? {
        switch override {
        case let .diary(id):
            guard let resolved = try await diaryImage(
                id: id, kind: kind, provider: provider, maxPixelSize: maxPixelSize
            ) else { return nil }
            return Resolved(image: resolved.image, date: resolved.date, source: .diary(id), diaryID: id)
        case let .library(data):
            do {
                let image = try await MilestonePhotoOverrideStore.decodeLibraryPhoto(data, maxPixelSize: maxPixelSize)
                try Task.checkCancellation()
                return Resolved(image: image, date: nil, source: .library, diaryID: nil)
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
            guard let resolved = try await diaryImage(
                id: id, kind: kind, provider: provider, maxPixelSize: maxPixelSize
            ) else { return nil }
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

    private static func diaryImage(
        id: UUID, kind: MilestoneKind, provider: MilestonePhotoProvider, maxPixelSize: Int
    ) async throws -> (image: CGImage, date: Date)? {
        do {
            guard let period = provider.period(for: kind) else { return nil }
            return try await provider.photoImage(id: id, in: period, maxPixelSize: maxPixelSize)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }
}
