@preconcurrency import CoreData
import Foundation
import ImageIO
import os

struct MilestonePhotoSelection: Sendable {
    let first: BabyPhoto?
    let last: BabyPhoto?
    let newborn: BabyPhoto?
    let months: [Int: BabyPhoto]
}

@MainActor
final class MilestonePhotoProvider {
    private let store: AppStore
    private let window: MilestoneWindow
    private let scope: MilestoneLifecycle.Scope?
    private var context: NSManagedObjectContext?

    init(store: AppStore, payload: MilestonePayload) {
        self.store = store
        window = payload.window
        scope = store.milestoneScope
    }

    func photos(in period: MilestonePeriod) async throws -> [BabyPhoto] {
        try validate()
        guard period.start < period.endExclusive,
              period.start >= authorizedStart, period.endExclusive <= authorizedEnd
        else { return [] }
        return try await read { album in
            try album.photos(in: [period])
        }
    }

    func selection(overrides: [Int: UUID] = [:]) async throws -> MilestonePhotoSelection {
        let window = window
        let periods = window.monthPeriods.isEmpty ? [window.period] : Array(window.monthPeriods.prefix(12))
        let firstMonth = window.monthPeriods.isEmpty
            ? MilestoneKind.allCases.firstIndex(of: window.id.kind) ?? 0
            : 1
        let newbornPeriod = newbornPeriod
        return try await read { album in
            let photos = try album.photos(in: periods)
            let newborn: BabyPhoto? = newbornPeriod.flatMap { period in
                Self.preferred(photos.filter { period.contains($0.capturedAt) })
            }

            var months: [Int: BabyPhoto] = [:]
            for (index, period) in periods.enumerated() {
                try album.checkCancellation()
                let month = firstMonth + index
                guard (1 ... 12).contains(month) else { continue }
                let candidates = photos.filter { period.contains($0.capturedAt) }
                months[month] = candidates.first { $0.id == overrides[month] } ?? Self.preferred(candidates)
            }
            return MilestonePhotoSelection(first: photos.first, last: photos.last, newborn: newborn, months: months)
        }
    }

    func period(for kind: MilestoneKind) -> MilestonePeriod? {
        switch kind {
        case .week01:
            return newbornPeriod
        default:
            guard let month = kind.monthNumber else { return nil }
            if !window.monthPeriods.isEmpty {
                guard window.monthPeriods.indices.contains(month - 1) else { return nil }
                return window.monthPeriods[month - 1]
            }
            return kind == window.id.kind ? window.period : nil
        }
    }

    func photo(id: UUID) async throws -> BabyPhoto? {
        try validate()
        let periods = window.monthPeriods.isEmpty ? [window.period] : Array(window.monthPeriods.prefix(12))
        return try await read { album in
            try album.photos(in: periods).first { $0.id == id }
        }
    }

    func photoImage(
        id: UUID, in period: MilestonePeriod, maxPixelSize: Int
    ) async throws -> (image: CGImage, date: Date)? {
        try validate()
        guard maxPixelSize > 0, period.start >= authorizedStart, period.endExclusive <= authorizedEnd else {
            return nil
        }
        return try await read { album in
            guard let photo = try album.photos(in: [period]).first(where: { $0.id == id }),
                  let image = try album.image(id: id, start: period.start, end: period.endExclusive,
                                              edge: min(maxPixelSize, 2048))
            else { return nil }
            return (image, photo.capturedAt)
        }
    }

    func image(for photo: BabyPhoto, maxPixelSize: Int) async throws -> CGImage? {
        try validate()
        guard photo.babyID == window.id.babyID, maxPixelSize > 0 else { return nil }
        let start = authorizedStart
        let end = authorizedEnd
        return try await read { album in
            try album.image(id: photo.id, start: start, end: end, edge: min(maxPixelSize, 2048))
        }
    }

    private var newbornPeriod: MilestonePeriod? {
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(identifier: window.timeZoneIdentifier) else { return nil }
        calendar.timeZone = zone
        guard let birth = window.birthDay.date(calendar: calendar),
              let daySeven = calendar.date(byAdding: .day, value: 7, to: birth)
        else { return nil }
        let start = calendar.startOfDay(for: birth)
        let end = calendar.startOfDay(for: daySeven)
        return MilestonePeriod(
            startDay: CivilDay(date: start, timeZone: zone),
            endDayExclusive: CivilDay(date: end, timeZone: zone),
            start: start,
            endExclusive: end
        )
    }

    private var authorizedStart: Date {
        min(window.period.start, window.monthPeriods.first?.start ?? window.period.start)
    }

    private var authorizedEnd: Date {
        max(window.period.endExclusive, window.monthPeriods.last?.endExclusive ?? window.period.endExclusive)
    }

    private nonisolated static func preferred(_ photos: [BabyPhoto]) -> BabyPhoto? {
        photos.first(where: \.isFavorite) ?? photos.first
    }

    private func validate() throws {
        try Task.checkCancellation()
        guard let scope, scope.babyID == window.id.babyID, store.milestoneScope == scope else {
            throw CancellationError()
        }
    }

    private func read<Value: Sendable>(_ operation: @escaping @Sendable (MilestonePhotoRead) throws -> Value)
        async throws -> Value
    {
        try validate()
        let queue = context ?? store.persistence.container.newBackgroundContext()
        context = queue
        let babyID = window.id.babyID
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        do {
            let result = try await withTaskCancellationHandler {
                try await queue.perform {
                    defer {
                        queue.reset()
                        try? queue.setQueryGenerationFrom(nil)
                    }
                    let album = try MilestonePhotoRead(context: queue, babyID: babyID, cancelled: cancelled)
                    return try operation(album)
                }
            } onCancel: {
                cancelled.withLock { $0 = true }
            }
            try validate()
            return result
        } catch {
            try validate()
            throw error
        }
    }
}

private extension MilestonePeriod {
    func contains(_ date: Date) -> Bool {
        start <= date && date < endExclusive
    }
}

/// Confined to the provider's serial Core Data queue, including ImageIO work.
private struct MilestonePhotoRead {
    let context: NSManagedObjectContext
    let babyID: UUID
    let cancelled: OSAllocatedUnfairLock<Bool>
    let root: NSManagedObjectID
    let store: NSPersistentStore

    init(context: NSManagedObjectContext, babyID: UUID, cancelled: OSAllocatedUnfairLock<Bool>) throws {
        self.context = context
        self.babyID = babyID
        self.cancelled = cancelled
        if cancelled.withLock({ $0 }) {
            throw CancellationError()
        }
        if context.persistentStoreCoordinator?.persistentStores.allSatisfy({
            $0.type == NSSQLiteStoreType && !$0.isReadOnly
        }) == true {
            try context.setQueryGenerationFrom(.current)
        }
        let request = NSFetchRequest<NSManagedObjectID>(entityName: "BabyRecord")
        request.resultType = .managedObjectIDResultType
        request.predicate = NSPredicate(format: "id == %@", babyID as NSUUID)
        request.fetchLimit = 2
        let roots = try context.fetch(request)
        guard roots.count == 1, let root = roots.first, let store = root.persistentStore else {
            throw Persistence.Failure.diaryChanged
        }
        self.root = root
        self.store = store
    }

    func checkCancellation() throws {
        if cancelled.withLock({ $0 }) {
            throw CancellationError()
        }
    }

    func photos(in periods: [MilestonePeriod]) throws -> [BabyPhoto] {
        guard let start = periods.map(\.start).min(), let end = periods.map(\.endExclusive).max() else { return [] }
        let request = NSFetchRequest<NSDictionary>(entityName: "PhotoRecord")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id", "babyID", "capturedAt", "payload"]
        request.affectedStores = [store]
        request.predicate = NSPredicate(format: "babyID == %@ AND baby == %@ AND capturedAt >= %@ AND capturedAt < %@",
                                        babyID as NSUUID, root, start as NSDate, end as NSDate)
        request.sortDescriptors = [NSSortDescriptor(key: "capturedAt", ascending: true),
                                   NSSortDescriptor(key: "id", ascending: true)]
        request.fetchLimit = 128
        var photos: [BabyPhoto] = []
        while true {
            try checkCancellation()
            let count = try autoreleasepool {
                let rows = try context.fetch(request)
                for row in rows {
                    try checkCancellation()
                    if let photo = validatedPhoto(id: row["id"], child: row["babyID"],
                                                  date: row["capturedAt"], payload: row["payload"]),
                        periods.contains(where: { $0.contains(photo.capturedAt) })
                    {
                        photos.append(photo)
                    }
                }
                return rows.count
            }
            if count < request.fetchLimit {
                break
            }
            request.fetchOffset += count
        }
        return photos.sorted {
            if $0.capturedAt != $1.capturedAt {
                return $0.capturedAt < $1.capturedAt
            }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    func image(id: UUID, start: Date, end: Date, edge: Int) throws -> CGImage? {
        try checkCancellation()
        let request = NSFetchRequest<NSDictionary>(entityName: "PhotoRecord")
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["id", "babyID", "capturedAt", "payload"]
        request.affectedStores = [store]
        request.predicate = NSPredicate(format: "id == %@ AND babyID == %@ AND baby == %@",
                                        id as NSUUID, babyID as NSUUID, root)
        request.fetchLimit = 2
        let rows = try context.fetch(request)
        guard rows.count == 1, let row = rows.first,
              let photo = validatedPhoto(id: row["id"], child: row["babyID"],
                                         date: row["capturedAt"], payload: row["payload"]),
              photo.id == id, photo.capturedAt >= start, photo.capturedAt < end
        else { return nil }
        let keys = edge <= 400 ? ["thumbnailData", "imageData"] : ["imageData", "thumbnailData"]
        for key in keys {
            try checkCancellation()
            request.propertiesToFetch = [key]
            let image = try autoreleasepool {
                let matches = try context.fetch(request)
                guard matches.count == 1, let data = matches.first?[key] as? Data else { return nil as CGImage? }
                return Self.decode(data, edge: edge)
            }
            if let image {
                return image
            }
        }
        return nil
    }

    private func validatedPhoto(id: Any?, child: Any?, date: Any?, payload: Any?) -> BabyPhoto? {
        guard let id = id as? UUID, child as? UUID == babyID, let date = date as? Date,
              let data = payload as? Data, data.count <= 64 * 1024,
              let photo = try? JSONDecoder().decode(BabyPhoto.self, from: data),
              photo.id == id, photo.babyID == babyID, photo.capturedAt == date
        else { return nil }
        return photo
    }

    private static func decode(_ data: Data, edge: Int) -> CGImage? {
        guard data.count <= 3_000_000,
              let source = CGImageSourceCreateWithData(data as CFData,
                                                       [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1 ... 2048).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1 ... 2048).contains(height)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
