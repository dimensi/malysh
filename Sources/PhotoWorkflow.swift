import CryptoKit
import Foundation
import Observation
import Photos
#if DEBUG
    import UIKit
#endif

@MainActor @Observable
final class PhotoGalleryStore {
    private let persistence: Persistence
    private let library: any PhotoLibraryWriting
    private let directory: URL
    private var journal: Journal
    private var issuedTargets: [Target] = []
    private var transferredTargets: [(old: Target, new: Target)] = []
    private var exclusiveTargets: [Target] = []
    private var collectingLocalTargets = false
    private var lateLocalTargets: [Target] = []
    private var journalUnavailable = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    var isBusy = false
    var errorMessage: String?
    var revision = 0
    var pendingCount: Int {
        pendingPhotos.count
    }

    func hasPendingImport(babyID: UUID) -> Bool {
        journal.pending.contains { $0.photo.babyID == babyID && targetMatches($0.target) }
    }

    /// Called after the Core Data commit, while the caller still owns gallery access.
    func moveImportKeys(from oldID: UUID, to newID: UUID, preserving photoIDs: Set<UUID>) {
        let prefix = oldID.uuidString + ":"
        let oldEntries = journal.imports.filter { $0.key.hasPrefix(prefix) }
        for (key, photoID) in oldEntries {
            journal.imports.removeValue(forKey: key)
            if photoIDs.contains(photoID) {
                journal.imports[newID.uuidString + ":" + key.dropFirst(prefix.count)] = photoID
            }
        }
        if let destination = try? target(for: newID) {
            for (key, source) in journal.assetTargets ?? [:] {
                let raw = key.hasPrefix("saving:") ? String(key.dropFirst("saving:".count)) : key
                guard let id = UUID(uuidString: raw), photoIDs.contains(id), source.babyID == oldID,
                      exclusiveTargets.contains(source), source.ownership == destination.ownership
                else { continue }
                journal.assetTargets?[key] = destination
            }
        }
        persistOrReport()
    }

    var pendingPhotos: [BabyPhoto] {
        let exports = ((try? persistence.babies()) ?? []).flatMap { (try? persistence.photos(babyID: $0.id)) ?? [] }
            .filter {
                let key = "saving:" + $0.id.uuidString
                return journal.assets[key] != nil && targetReadable(journal.assetTargets?[key])
            }
        return journal.pending.filter { targetReadable($0.target) }.map(\.photo) + exports
    }

    func needsReconciliation(_ photo: BabyPhoto) -> Bool {
        if let pending = journal.pending.first(where: { $0.photo.id == photo.id }) {
            return pending.writing && targetReadable(pending.target)
        }
        let key = "saving:" + photo.id.uuidString
        return journal.assets[key] != nil && targetReadable(journal.assetTargets?[key])
    }

    private(set) var autoSaveReceived: Bool {
        get { journal.autoSaveReceived }
        set { journal.autoSaveReceived = newValue; persistOrReport() }
    }

    private var fixtureBabyIDs: Set<UUID> = []
    struct Target: Codable, Equatable {
        let babyID: UUID
        let rootURI: URL
        let ownership: DiaryStoreOwnership
    }

    private struct Pending: Codable {
        var photo: BabyPhoto
        var sourceKey: String
        var needsPhotos: Bool
        var writing = false
        var assetID: String?
        var target: Target?
    }

    private struct Journal: Codable {
        var pending: [Pending] = []
        var assets: [String: String] = [:]
        var assetTargets: [String: Target]?
        var imports: [String: UUID] = [:]
        var autoSaveReceived = false
    }

    func target(for babyID: UUID) throws -> Target {
        guard persistence.isLoaded, let ownership = persistence.confirmedStoreOwnership,
              let root = try persistence.babyObject(id: babyID), !root.objectID.isTemporaryID,
              root.objectID.persistentStore === persistence.privateStore
              || root.objectID.persistentStore === persistence.sharedStore
        else { throw PhotoFailure.sharedDiaryUnavailable }
        return Target(babyID: babyID, rootURI: root.objectID.uriRepresentation(), ownership: ownership)
    }

    private func targetMatches(_ target: Target?) -> Bool {
        guard let target, persistence.confirmedStoreOwnership == target.ownership else { return false }
        return (try? self.target(for: target.babyID)) == target
    }

    func captureTarget(for babyID: UUID) throws -> Target {
        let target = try target(for: babyID)
        track(target)
        return target
    }

    private func track(_ target: Target) {
        guard target.ownership == .local, targetMatches(target) else { return }
        if !issuedTargets.contains(target) {
            issuedTargets.append(target)
        }
        if collectingLocalTargets, !lateLocalTargets.contains(target) {
            lateLocalTargets.append(target)
        }
    }

    private func resolvedTarget(_ target: Target) -> Target {
        guard let moved = transferredTargets.last(where: { $0.old == target }), targetMatches(moved.new)
        else { return target }
        return moved.new
    }

    private func targetReadable(_ target: Target?) -> Bool {
        guard let target, targetMatches(target) else { return false }
        return (try? persistence.diaryAccess(babyID: target.babyID).canRead) == true
    }

    private func requireTargetWrite(_ target: Target) throws {
        guard targetMatches(target) else { throw PhotoFailure.sharedDiaryUnavailable }
        try persistence.requirePhotoWriteAccess(babyID: target.babyID)
    }

    func isTargetWritable(_ target: Target) -> Bool {
        do { try validateTargetWrite(target); return true } catch { return false }
    }

    func validateTargetWrite(_ target: Target) throws {
        try requireTargetWrite(resolvedTarget(target))
    }

    func waitForTargetWrite(_ target: Target) async throws {
        await acquire(); defer { release() }
        try Task.checkCancellation()
        try validateTargetWrite(target)
    }

    init(persistence: Persistence, library: (any PhotoLibraryWriting)? = nil, directory: URL? = nil) {
        self.persistence = persistence
        #if DEBUG
            self
                .library = library ??
                (ProcessInfo.processInfo.arguments
                    .contains("--ui-testing") ? FixturePhotoWriter() : PhotoLibraryService())
        #else
            self.library = library ?? PhotoLibraryService()
        #endif
        self.directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(
                "PhotoWorkflow",
                isDirectory: true
            )
        let url = self.directory.appendingPathComponent("journal.json")
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: url))
            } catch {
                journal = Journal(); journalUnavailable = true; errorMessage = String(
                    localized: "Не удалось прочитать журнал сохранения фото. Сохранение остановлено, чтобы не создавать дубликаты."
                )
            }
        } else {
            journal = Journal()
        }
        if !journalUnavailable {
            do { try prepareDirectory() } catch { errorMessage = error.localizedDescription }
            let retained = Set(journal.pending.map { $0.photo.id.uuidString + ".original" })
            for file in (try? FileManager.default.contentsOfDirectory(
                at: self.directory,
                includingPropertiesForKeys: nil
            )) ?? []
                where file.pathExtension == "original" && !retained.contains(file.lastPathComponent)
            {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func setAutoSaveReceived(_ enabled: Bool) async {
        if enabled,
           await !(library.authorizeAdding())
        {
            errorMessage = PhotoFailure.permission.localizedDescription; return
        }
        autoSaveReceived = enabled
        if enabled {
            await saveReceivedIfEnabled()
        }
    }

    func hasLocalAsset(_ photo: BabyPhoto) -> Bool {
        let key = photo.id.uuidString
        guard let target = journal.assetTargets?[key], target.babyID == photo.babyID else { return false }
        return journal.assets[key] != nil && targetReadable(target)
    }

    func reconciliationTarget(for id: UUID) -> Target? {
        let rows = journal.pending.filter { $0.photo.id == id }
        let key = "saving:" + id.uuidString
        guard rows.count <= 1, rows.isEmpty || journal.assets[key] == nil else { return nil }
        let target = rows.isEmpty ? journal.assetTargets?[key] : rows.first?.target
        guard let target, targetReadable(target) else { return nil }
        return target
    }

    /// Resolve an interrupted write only after the user explicitly selects its existing original.
    func reconcilePending(_ id: UUID, existingAssetIdentifier: String, expectedTarget: Target? = nil) async {
        guard let captured = expectedTarget ?? reconciliationTarget(for: id) else { return }
        await acquire(); defer { release() }
        guard !existingAssetIdentifier.isEmpty else { return }
        let target = resolvedTarget(captured)
        guard reconciliationTarget(for: id) == target else { return }
        let savingKey = "saving:" + id.uuidString
        if journal.assets[savingKey] != nil {
            guard journal.assetTargets?[savingKey] == target, targetReadable(target) else { return }
            journal.assets[id.uuidString] = existingAssetIdentifier
            journal.assetTargets?[id.uuidString] = target
            journal.assets.removeValue(forKey: savingKey)
            journal.assetTargets?.removeValue(forKey: savingKey)
            persistOrReport()
            revision += 1
            return
        }
        guard let index = journal.pending.firstIndex(where: { $0.photo.id == id }),
              journal.pending[index].target == target else { return }
        do { try requireTargetWrite(target) } catch { errorMessage = error.localizedDescription; return }
        journal.pending[index].assetID = existingAssetIdentifier
        journal.pending[index].writing = false
        do { try persist(); try await finish(id) } catch { errorMessage = error.localizedDescription }
    }

    func photos(babyID: UUID) throws -> [BabyPhoto] {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing"),
               ProcessInfo.processInfo.arguments.contains("--photo-fixtures"), !fixtureBabyIDs.contains(babyID)
            {
                fixtureBabyIDs.insert(babyID)
                let count = ProcessInfo.processInfo.arguments.contains("--photo-selection-fixture") ? 3 : 2
                for index in 0 ..< count {
                    let size = index == 0 ? CGSize(width: 240, height: 350) : CGSize(width: 240, height: 144)
                    let renderer = UIGraphicsImageRenderer(size: size)
                    let image = renderer.image { context in
                        (index == 0 ? UIColor.systemOrange : UIColor.systemTeal).setFill()
                        context.fill(CGRect(origin: .zero, size: size))
                    }.jpegData(compressionQuality: 0.8)!
                    let photo = BabyPhoto(
                        id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index + 1)")!,
                        babyID: babyID,
                        capturedAt: Date(timeIntervalSince1970: 1_790_000_000 + Double(index) * 31 * 86400),
                        addedBy: index == 0 ? "owner" : "user-fixture",
                        pixelWidth: Int(size.width),
                        pixelHeight: Int(size.height)
                    )
                    try persistence.savePhoto(photo, imageData: image, thumbnailData: image)
                }
            }
        #endif
        return try persistence.photos(babyID: babyID)
    }

    func data(for photo: BabyPhoto, target: Target, thumbnail: Bool = false) -> Data? {
        let target = resolvedTarget(target)
        guard photo.babyID == target.babyID, targetReadable(target) else { return nil }
        return try? persistence.photoData(
            id: photo.id,
            babyID: target.babyID,
            expectedRootURI: target.rootURI,
            thumbnail: thumbnail
        )
    }

    func capture(data: Data, babyID: UUID, target: Target? = nil) async {
        await add(
            data: data,
            assetIdentifier: nil,
            babyID: babyID,
            camera: true,
            expectedTarget: target
        )
    }

    func importPhoto(data: Data, assetIdentifier: String?, babyID: UUID, capturedAt: Date? = nil,
                     target: Target? = nil) async
    {
        await add(
            data: data,
            assetIdentifier: assetIdentifier,
            babyID: babyID,
            camera: false,
            capturedAt: capturedAt,
            expectedTarget: target
        )
    }

    func importDate(for data: Data, assetIdentifier: String?) async -> Date? {
        if let metadataDate = await Task.detached(operation: { PhotoMedia.metadataDate(data) }).value {
            return metadataDate
        }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard let assetIdentifier, status == .authorized || status == .limited else { return nil }
        return PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil).firstObject?.creationDate
    }

    private func add(data: Data, assetIdentifier: String?, babyID: UUID, camera: Bool, capturedAt: Date? = nil,
                     expectedTarget: Target? = nil) async
    {
        guard !journalUnavailable else { return }
        let captured: Target
        do {
            captured = try expectedTarget ?? captureTarget(for: babyID)
            guard captured.babyID == babyID else { throw PhotoFailure.sharedDiaryUnavailable }
            track(captured)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        await acquire()
        defer { release() }
        let target = resolvedTarget(captured)
        do {
            let source = assetIdentifier ?? SHA256.hash(data: data).map { String(
                format: "%02x",
                $0
            ) }.joined()
            let key = babyID.uuidString + ":" + source
            if !camera {
                try requireTargetWrite(target)
            }
            if targetReadable(target),
               try alreadyImported(key: key, source: source, assetIdentifier: assetIdentifier, babyID: babyID)
            {
                return
            }
            if try await resumePending(key: key, assetIdentifier: assetIdentifier, target: target) {
                return
            }
            let knownDate = await importDate(for: data, assetIdentifier: assetIdentifier)
            let sourceDate = knownDate ?? capturedAt
            guard camera || sourceDate != nil else { throw PhotoFailure.missingDate }
            let media = try await Task.detached { try PhotoMedia.prepare(data, fallbackDate: sourceDate) }.value
            let photo = BabyPhoto(
                babyID: babyID,
                capturedAt: media.capturedAt,
                addedBy: "",
                pixelWidth: media.width,
                pixelHeight: media.height
            )
            // The picker retains its source. A camera original needs a durable retry after access changes.
            if !camera {
                try requireTargetWrite(target)
            }
            if targetMatches(target) {
                try requireStagingSpace(for: data.count)
            }
            try prepareDirectory()
            try data.write(
                to: originalURL(photo.id),
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
            journal.pending.append(Pending(photo: photo, sourceKey: key, needsPhotos: camera,
                                           assetID: assetIdentifier, target: target))
            try persist()
            try await finish(photo.id)
        } catch { errorMessage = error.localizedDescription }
    }

    private func requireStagingSpace(for bytes: Int) throws {
        let active = journal.pending.filter { targetMatches($0.target) }
        let stagedBytes = active.reduce(0) { total, item in
            let attributes = try? FileManager.default.attributesOfItem(atPath: originalURL(item.photo.id).path)
            return total + ((attributes?[.size] as? NSNumber)?.intValue ?? 0)
        }
        guard active.count < 30, stagedBytes + bytes <= 256_000_000 else { throw PhotoFailure.storageFull }
    }

    private func resumePending(key: String, assetIdentifier: String?, target: Target) async throws -> Bool {
        guard targetMatches(target) else { return false }
        let byAsset = journal.pending.first {
            $0.target == target && assetIdentifier != nil && $0.assetID == assetIdentifier
        }
        guard let pending = byAsset ?? journal.pending.first(where: { $0.target == target && $0.sourceKey == key })
        else { return false }
        try await finish(pending.photo.id)
        return true
    }

    private func alreadyImported(key: String, source: String, assetIdentifier: String?, babyID: UUID) throws -> Bool {
        let currentID = journal.imports[key]
        if let assetIdentifier {
            return try persistence.photos(babyID: babyID).contains {
                $0.id == currentID || journal.assets[$0.id.uuidString] == assetIdentifier
            }
        }

        // A committed replacement can outlive a failed journal write. Only a matching
        // photo that now belongs to this diary proves that a hash was imported.
        let suffix = ":" + source
        let matchingIDs = Set(journal.imports.lazy.filter { $0.key.hasSuffix(suffix) }.map(\.value))
        guard !matchingIDs.isEmpty else { return false }
        return try persistence.photos(babyID: babyID).contains { matchingIDs.contains($0.id) }
    }

    func retryPending() async {
        guard !journalUnavailable else { return }
        await acquire()
        defer { release() }
        do { try persist() } catch { errorMessage = error.localizedDescription; return }
        for id in journal.pending.filter({ targetMatches($0.target) }).map(\.photo.id) {
            do { try await finish(id) } catch { errorMessage = error.localizedDescription }
        }
    }

    private func finish(_ id: UUID) async throws {
        guard let index = journal.pending.firstIndex(where: { $0.photo.id == id }) else { return }
        var pending = journal.pending[index]
        guard let target = pending.target else { throw PhotoFailure.sharedDiaryUnavailable }
        try requireTargetWrite(target)
        let generation = persistence.generation
        let original = try Data(contentsOf: originalURL(id))
        if pending.needsPhotos, pending.assetID == nil {
            guard !pending.writing else { throw PhotoFailure.unknownWrite }
            journal.pending[index].writing = true
            try persist()
            do {
                let asset = try await library.saveOriginal(
                    original,
                    capturedAt: pending.photo.capturedAt,
                    requestPermission: true,
                    validateAccess: {
                        try self.persistence.requireStoreGeneration(generation)
                        try self.requireTargetWrite(target)
                    }
                )
                journal.pending[index].assetID = asset
                journal.pending[index].writing = false
                // A persistence failure after confirmed Photos success must not reset to an unsafe retry.
                try persist()
                pending = journal.pending[index]
                try persistence.requireStoreGeneration(generation)
                try requireTargetWrite(target)
            } catch {
                // A known Photos failure can retry. Unknown outcome remains quarantined.
                if journal.pending[index].assetID == nil,
                   !(error is PhotoFailure && (error as? PhotoFailure) == .unknownWrite)
                {
                    journal.pending[index].writing = false
                    try? persist()
                }
                throw error
            }
        }
        if pending.photo.addedBy.isEmpty,
           let author = try? persistence.currentEventAuthor(babyID: pending.photo.babyID)
        {
            pending.photo.addedBy = author.id
            journal.pending[index].photo = pending.photo
            try persist()
        }
        let media = try await Task.detached { try PhotoMedia.prepare(original) }.value
        try persistence.requireStoreGeneration(generation)
        try requireTargetWrite(target)
        try persistence.savePhoto(pending.photo, imageData: media.image, thumbnailData: media.thumbnail,
                                  expectedRootURI: target.rootURI)
        journal.imports[pending.sourceKey] = id
        if let asset = pending.assetID {
            rememberAsset(asset, id: id, target: target)
            journal.imports[pending.photo.babyID.uuidString + ":" + asset] = id
        } else if !pending.needsPhotos {
            // Picker data already comes from Photos even when its identifier is unavailable.
            rememberAsset("picker-existing-no-identifier", id: id, target: target)
        }
        journal.pending.removeAll { $0.photo.id == id }
        try persist()
        try? FileManager.default.removeItem(at: originalURL(id))
        revision += 1
    }

    private func rememberAsset(_ asset: String, id: UUID, target: Target) {
        journal.assets[id.uuidString] = asset
        if journal.assetTargets == nil {
            journal.assetTargets = [:]
        }
        journal.assetTargets?[id.uuidString] = target
    }

    func saveToPhotos(_ photo: BabyPhoto, requestPermission: Bool = true) async {
        guard let target = try? captureTarget(for: photo.babyID), targetReadable(target) else { return }
        await acquire(); defer { release() }
        await saveToPhotosImpl(photo, target: resolvedTarget(target), requestPermission: requestPermission)
    }

    private func saveToPhotosImpl(_ photo: BabyPhoto, target: Target, requestPermission: Bool) async {
        guard !journalUnavailable, targetReadable(target),
              !journal.pending.contains(where: { $0.photo.id == photo.id && $0.target != target }),
              !hasExistingAsset(photo, target: target, reportError: requestPermission)
        else { return }
        let key = "saving:" + photo.id.uuidString
        guard journal.assets[key] == nil else {
            if requestPermission || journal.assetTargets?[key] == target {
                errorMessage = (journal.assetTargets?[key] == target ? PhotoFailure.unknownWrite
                    : .sharedDiaryUnavailable).localizedDescription
            }
            return
        }
        do {
            guard let bytes = data(for: photo, target: target) else { throw PhotoFailure.invalidImage }
            let generation = persistence.generation
            journal.assets[key] = "pending"
            if journal.assetTargets == nil {
                journal.assetTargets = [:]
            }
            journal.assetTargets?[key] = target
            try persist()
            do {
                let asset = try await library.saveOriginal(
                    bytes,
                    capturedAt: photo.capturedAt,
                    requestPermission: requestPermission,
                    validateAccess: {
                        try self.persistence.requireStoreGeneration(generation)
                        guard self.data(for: photo, target: target) == bytes
                        else { throw PhotoFailure.sharedDiaryUnavailable }
                    }
                )
                journal.assets[photo.id.uuidString] = asset
                journal.assetTargets?[photo.id.uuidString] = target
                journal.assets.removeValue(forKey: key)
                journal.assetTargets?.removeValue(forKey: key)
                try persist()
                try persistence.requireStoreGeneration(generation)
                guard targetReadable(target) else { throw PhotoFailure.sharedDiaryUnavailable }
            } catch {
                if journal.assets[photo.id.uuidString] == nil,
                   !(error is PhotoFailure && (error as? PhotoFailure) == .unknownWrite)
                {
                    journal.assets.removeValue(forKey: key)
                    journal.assetTargets?.removeValue(forKey: key)
                    try? persist()
                }
                throw error
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private func hasExistingAsset(_ photo: BabyPhoto, target: Target, reportError: Bool) -> Bool {
        guard journal.assets[photo.id.uuidString] != nil else { return false }
        if reportError, journal.assetTargets?[photo.id.uuidString] != target {
            errorMessage = PhotoFailure.sharedDiaryUnavailable.localizedDescription
        }
        return true
    }

    func saveReceivedIfEnabled() async {
        guard autoSaveReceived else { return }
        await acquire(); defer { release() }
        guard autoSaveReceived else { return }
        do {
            for baby in try persistence.babies() {
                guard let current = try persistence.currentEventAuthor(babyID: baby.id)?.id else { continue }
                let target = try target(for: baby.id)
                for photo in try photos(babyID: baby.id) where !photo.addedBy.isEmpty && photo.addedBy != current {
                    guard autoSaveReceived else { return }
                    await saveToPhotosImpl(photo, target: target, requestPermission: false)
                }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func delete(_ photo: BabyPhoto) throws {
        try persistence.deletePhoto(id: photo.id); revision += 1
    }

    func toggleFavorite(_ photo: BabyPhoto) throws {
        var value = photo; value.isFavorite.toggle(); try persistence.updatePhoto(value); revision += 1
    }

    func pin(_ photo: BabyPhoto?, babyID: UUID) throws {
        guard var baby = try persistence.babies().first(where: { $0.id == babyID }) else { return }
        baby.pinnedPhotoID = photo?.id
        try persistence.saveBaby(baby); revision += 1
    }

    /// Serialize work that needs an open store with the photo journal's writes.
    func withExclusiveAccess<Value>(_ action: () async throws -> Value) async rethrows -> Value {
        await acquire()
        defer {
            exclusiveTargets = []; lateLocalTargets = []; collectingLocalTargets = false
            release()
        }
        let previousOwner = persistence.confirmedStoreOwnership
        let previousGeneration = persistence.generation
        collectingLocalTargets = previousOwner == .local
        let all = journal.pending.compactMap(\.target) + Array((journal.assetTargets ?? [:]).values) + issuedTargets
        for target in all where !exclusiveTargets.contains(target) && targetMatches(target) {
            exclusiveTargets.append(target)
        }
        let result = try await action()
        if previousOwner == .local, persistence.generation != previousGeneration,
           let owner = persistence.confirmedStoreOwnership, owner.scope == .cloud, owner.pairID != nil
        {
            var candidates = exclusiveTargets.filter { $0.ownership == .local }
            for target in lateLocalTargets where !candidates.contains(target) {
                candidates.append(target)
            }
            rebindLocalTargets(candidates, to: owner)
        }
        return result
    }

    /// Only the serialized, observed local-to-cloud copy can transfer a
    /// pending intent. A transition whose proof was lost stays quarantined.
    private func rebindLocalTargets(_ candidates: [Target], to owner: DiaryStoreOwnership) {
        let original = journal
        let transfers = candidates.compactMap { old -> (old: Target, new: Target)? in
            guard let current = try? target(for: old.babyID),
                  current.ownership == owner, current.rootURI == old.rootURI else { return nil }
            return (old, current)
        }
        transferredTargets.append(contentsOf: transfers)
        func migrated(_ target: Target?) -> Target? {
            guard let target else { return nil }
            return transfers.first(where: { $0.old == target })?.new ?? target
        }
        for index in journal.pending.indices {
            journal.pending[index].target = migrated(journal.pending[index].target)
        }
        for (key, target) in journal.assetTargets ?? [:] {
            journal.assetTargets?[key] = migrated(target)
        }
        guard journal.pending.map(\.target) != original.pending.map(\.target)
            || journal.assetTargets != original.assetTargets else { return }
        do {
            try persist()
        } catch { errorMessage = error.localizedDescription }
    }

    private func acquire() async {
        while isBusy {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
        isBusy = true
    }

    private func release() {
        isBusy = false
        let waiters = idleWaiters; idleWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func originalURL(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".original")
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var localDirectory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try localDirectory.setResourceValues(values)
    }

    private func persist() throws {
        guard !journalUnavailable else { throw PhotoFailure.unknownWrite }
        try prepareDirectory()
        try JSONEncoder().encode(journal).write(
            to: directory.appendingPathComponent("journal.json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    private func persistOrReport() {
        do { try persist() } catch { errorMessage = error.localizedDescription }
    }
}

#if DEBUG
    @MainActor
    private final class FixturePhotoWriter: PhotoLibraryWriting {
        func authorizeAdding() async -> Bool {
            true
        }

        func saveOriginal(_: Data, capturedAt _: Date, requestPermission _: Bool,
                          validateAccess: @MainActor () throws -> Void) async throws -> String
        {
            try validateAccess()
            return "fixture-" + UUID().uuidString
        }
    }
#endif
