import CoreData
import Foundation
import ImageIO
@testable import Malysh
import Photos
import Synchronization
import UIKit
import UniformTypeIdentifiers
import XCTest

@MainActor
final class PhotoWorkflowTests: XCTestCase {
    private final class Writer: PhotoLibraryWriting {
        var calls = 0
        var error: Error?
        var onSave: (() throws -> Void)?
        var holdFirstWrite = false
        var firstWriteContinuation: CheckedContinuation<Void, Never>?
        var firstStartedWaiter: CheckedContinuation<Void, Never>?
        func waitForFirstWrite() async {
            if firstWriteContinuation != nil {
                return
            }
            await withCheckedContinuation { firstStartedWaiter = $0 }
        }

        func authorizeAdding() async -> Bool {
            error == nil
        }

        var onAuthorization: (() -> Void)?
        func saveOriginal(_: Data, capturedAt _: Date, requestPermission _: Bool,
                          validateAccess: @MainActor () throws -> Void) async throws -> String
        {
            onAuthorization?()
            try validateAccess()
            calls += 1
            if holdFirstWrite, calls == 1 {
                await withCheckedContinuation { continuation in
                    firstWriteContinuation = continuation
                    firstStartedWaiter?.resume()
                    firstStartedWaiter = nil
                }
            }
            if let error {
                throw error
            }
            try onSave?()
            return "asset-\(calls)"
        }
    }

    private func image(color: UIColor = .orange) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16), format: format).image { c in
            color.setFill(); c.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }.jpegData(compressionQuality: 0.9)!
    }

    func testDeniedOriginalNeverEntersGalleryAndRetrySavesOnce() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Test"); try persistence.saveBaby(baby)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = Writer(); writer.error = PhotoFailure.permission
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        await gallery.capture(data: image(), babyID: baby.id)
        XCTAssertTrue(try gallery.photos(babyID: baby.id).isEmpty)
        XCTAssertEqual(gallery.pendingCount, 1)
        writer.error = nil
        await gallery.retryPending()
        await gallery.retryPending()
        XCTAssertEqual(try gallery.photos(babyID: baby.id).count, 1)
        XCTAssertEqual(writer.calls, 2)
    }

    func testImportDoesNotWritePhotosDeduplicatesAndAllowsReimportAfterDeletion() async throws {
        let persistence = Persistence(inMemory: true); try await persistence.load()
        let baby = Baby(name: "Test"); try persistence.saveBaby(baby)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = Writer()
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        for _ in 0 ..< 2 {
            await gallery.importPhoto(
                data: image(),
                assetIdentifier: "existing",
                babyID: baby.id,
                capturedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
        }
        XCTAssertEqual(writer.calls, 0)
        let photo = try XCTUnwrap(gallery.photos(babyID: baby.id).first)
        try gallery.delete(photo)
        await gallery.importPhoto(
            data: image(),
            assetIdentifier: "existing",
            babyID: baby.id,
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertEqual(try gallery.photos(babyID: baby.id).count, 1)
        XCTAssertEqual(writer.calls, 0)
    }

    func testUnknownWriteRemainsDurableAndDoesNotBlindlyRetry() async throws {
        let persistence = Persistence(inMemory: true); try await persistence.load()
        let baby = Baby(name: "Test"); try persistence.saveBaby(baby)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = Writer(); writer.error = PhotoFailure.unknownWrite
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        await gallery.capture(data: image(), babyID: baby.id)
        writer.error = nil
        let reopened = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        await reopened.retryPending()
        XCTAssertEqual(writer.calls, 1)
        XCTAssertTrue(try reopened.photos(babyID: baby.id).isEmpty)
    }

    func testAutoSaveDisabledByDefaultAndNeverPromptsInBackground() async throws {
        let persistence = Persistence(inMemory: true); try await persistence.load()
        let baby = Baby(name: "Test"); try persistence.saveBaby(baby)
        let photo = BabyPhoto(
            babyID: baby.id,
            capturedAt: Date(),
            addedBy: "user-other",
            pixelWidth: 16,
            pixelHeight: 16
        )
        let unknownAuthorPhoto = BabyPhoto(
            babyID: baby.id,
            capturedAt: Date(),
            addedBy: "",
            pixelWidth: 16,
            pixelHeight: 16
        )
        try persistence.savePhoto(photo, imageData: image(), thumbnailData: image())
        try persistence.savePhoto(unknownAuthorPhoto, imageData: image(), thumbnailData: image())
        let writer = Writer()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        await gallery.saveReceivedIfEnabled(); XCTAssertEqual(writer.calls, 0)
        await gallery.setAutoSaveReceived(true); XCTAssertEqual(writer.calls, 1)
        await gallery.saveReceivedIfEnabled(); XCTAssertEqual(writer.calls, 1)
        XCTAssertFalse(gallery.hasLocalAsset(unknownAuthorPhoto))
        await gallery.saveToPhotos(unknownAuthorPhoto)
        XCTAssertEqual(writer.calls, 2)
    }

    func testLegacyPhotoReceiptIsSkippedSilentlyDuringAutoSave() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Test"); try persistence.saveBaby(baby)
        let photo = BabyPhoto(babyID: baby.id, capturedAt: Date(), addedBy: "user-other",
                              pixelWidth: 16, pixelHeight: 16)
        let bytes = image()
        try persistence.savePhoto(photo, imageData: bytes, thumbnailData: bytes)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let writer = Writer()
        for key in [photo.id.uuidString, "saving:" + photo.id.uuidString] {
            let oldJournal: [String: Any] = [
                "pending": [], "assets": [key: "legacy-asset"], "imports": [:], "autoSaveReceived": false,
            ]
            try JSONSerialization.data(withJSONObject: oldJournal)
                .write(to: directory.appendingPathComponent("journal.json"))
            let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
            let target = try gallery.captureTarget(for: baby.id)
            let canonical = try XCTUnwrap(gallery.photos(babyID: baby.id).first)
            XCTAssertEqual(gallery.data(for: canonical, target: target), bytes)
            await gallery.setAutoSaveReceived(true)
            XCTAssertEqual(writer.calls, 0)
            XCTAssertNil(gallery.errorMessage)
            await gallery.saveToPhotos(photo)
            XCTAssertEqual(writer.calls, 0)
            XCTAssertNotNil(gallery.errorMessage, "Manual save must not silently claim an unproven legacy receipt")
        }
    }

    func testFamilyMediaKeepsOriginalDimensionsDateAndStripsGPS() throws {
        let original = image()
        let source = try XCTUnwrap(CGImageSourceCreateWithData(original as CFData, nil))
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
            bytes,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ))
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 55.0, kCGImagePropertyGPSLongitude: 37.0],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:11:01 12:30:00",
                "OffsetTimeOriginal": "+03:00",
            ],
        ]
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let media = try PhotoMedia.prepare(bytes as Data)
        XCTAssertEqual(media.width, 16)
        XCTAssertEqual(media.height, 16)
        XCTAssertEqual(media.capturedAt, ISO8601DateFormatter().date(from: "2026-11-01T09:30:00Z"))
        let familySource = try XCTUnwrap(CGImageSourceCreateWithData(media.image as CFData, nil))
        let familyProperties = CGImageSourceCopyPropertiesAtIndex(familySource, 0, nil) as? [CFString: Any]
        XCTAssertNil(familyProperties?[kCGImagePropertyGPSDictionary])
    }

    func testCorruptJournalFailsClosedWithoutPhotosWrite() async throws {
        let persistence = Persistence(inMemory: true); try await persistence.load()
        let baby = Baby(name: "Test"); try persistence.saveBaby(baby)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("corrupt".utf8).write(to: directory.appendingPathComponent("journal.json"))
        let writer = Writer()
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        await gallery.capture(data: image(), babyID: baby.id)
        XCTAssertEqual(writer.calls, 0)
        XCTAssertNotNil(gallery.errorMessage)
        XCTAssertEqual(
            try String(contentsOf: directory.appendingPathComponent("journal.json"), encoding: .utf8),
            "corrupt"
        )
    }

    func testRevocationDuringPhotosAuthorizationDoesNotExportOriginal() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Семейный")
        let context = persistence.container.viewContext
        let root = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(root, to: XCTUnwrap(persistence.sharedStore))
        root.setValue(baby.id, forKey: "id")
        root.setValue(baby.name, forKey: "name")
        root.setValue(baby.birthDate, forKey: "birthDate")
        try root.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()
        var access: DiaryAccessDecision = .readWrite
        persistence.sharedAccessOverride = { _ in access }
        let photo = BabyPhoto(babyID: baby.id, capturedAt: Date(), addedBy: "owner", pixelWidth: 16, pixelHeight: 16)
        let bytes = image()
        try persistence.savePhoto(photo, imageData: bytes, thumbnailData: bytes)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = Writer()
        writer.onAuthorization = { access = .resolving }
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)

        await gallery.saveToPhotos(photo)
        XCTAssertEqual(writer.calls, 0)
        XCTAssertNotNil(gallery.errorMessage)
        access = .readWrite
        XCTAssertEqual(try persistence.photoData(id: photo.id), bytes)
    }

    func testConfirmedPhotosWriteSurvivesFamilySaveFailureAndRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bootstrap = Persistence(directory: directory)
        try await bootstrap.load()
        let baby = Baby(name: "Малыш")
        try bootstrap.saveBaby(baby)
        let rootURI = try XCTUnwrap(bootstrap.babyObject(id: baby.id)?.objectID.uriRepresentation())
        try await bootstrap.closeStoresForTesting()
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let writer = Writer()
        let photoDirectory = directory.appendingPathComponent("PhotoWorkflow")
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: photoDirectory)
        // A read-only store rejects capture before Photos runs. Instead,
        // inject an uncommitted conflicting row after Photos has accepted
        // the original. The failed family transaction must roll it back.
        writer.onSave = { [weak gallery] in
            let pending = try XCTUnwrap(gallery?.pendingPhotos.first)
            let context = persistence.container.viewContext
            let conflict = NSEntityDescription.insertNewObject(forEntityName: "PhotoRecord", into: context)
            try context.assign(conflict, to: XCTUnwrap(persistence.privateStore))
            conflict.setValue(pending.id, forKey: "id")
            conflict.setValue(UUID(), forKey: "babyID")
        }
        await gallery.importPhoto(data: image(), assetIdentifier: nil, babyID: UUID(), capturedAt: Date())
        XCTAssertEqual(writer.calls, 0)
        XCTAssertEqual(gallery.pendingCount, 0)
        let original = image()
        await gallery.capture(data: original, babyID: baby.id)
        XCTAssertEqual(writer.calls, 1)
        XCTAssertEqual(try persistence.babyObject(id: baby.id)?.objectID.uriRepresentation(), rootURI)
        XCTAssertEqual(gallery.pendingCount, 1)
        XCTAssertNotNil(gallery.errorMessage, "The Core Data write must actually fail")
        XCTAssertFalse(persistence.container.viewContext.hasChanges)
        XCTAssertTrue(try persistence.photos(babyID: baby.id).isEmpty)
        let files = try FileManager.default.contentsOfDirectory(at: photoDirectory, includingPropertiesForKeys: nil)
        let originalFile = try XCTUnwrap(files.first { $0.pathExtension == "original" })
        XCTAssertEqual(try Data(contentsOf: originalFile), original)
        try await persistence.closeStoresForTesting()

        let reopenedPersistence = Persistence(directory: directory)
        writer.onSave = nil
        try await reopenedPersistence.load()
        XCTAssertEqual(try reopenedPersistence.babyObject(id: baby.id)?.objectID.uriRepresentation(), rootURI)
        let reopened = PhotoGalleryStore(persistence: reopenedPersistence, library: writer, directory: photoDirectory)
        XCTAssertEqual(reopened.pendingCount, 1)
        await reopened.retryPending()
        await reopened.retryPending()
        XCTAssertEqual(writer.calls, 1)
        XCTAssertEqual(try reopened.photos(babyID: baby.id).count, 1)
        XCTAssertEqual(reopened.pendingCount, 0)
        try await reopenedPersistence.closeStoresForTesting()
    }

    // P2/DA: a confirmed Photos write belongs to the original object, not a
    // replacement root with the same domain UUID.
    func testPendingPhotoCannotFollowReplacementRoot() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Прежний"); try persistence.saveBaby(baby)
        let before = try XCTUnwrap(persistence.babyObject(id: baby.id)?.objectID.uriRepresentation())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = Writer()
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        let oldTarget = try gallery.captureTarget(for: baby.id)
        var oldPending: BabyPhoto?
        writer.onSave = {
            oldPending = gallery.pendingPhotos.first
            let root = try XCTUnwrap(persistence.babyObject(id: baby.id))
            persistence.container.viewContext.delete(root)
            try persistence.container.viewContext.save()
            try persistence.saveBaby(baby)
        }
        let original = image()
        await gallery.capture(data: original, babyID: baby.id)
        let pending = try XCTUnwrap(oldPending)
        XCTAssertNotEqual(try persistence.babyObject(id: baby.id)?.objectID.uriRepresentation(), before)
        XCTAssertEqual(writer.calls, 1)
        XCTAssertTrue(gallery.pendingPhotos.isEmpty)
        XCTAssertNil(gallery.data(for: pending, target: oldTarget))
        XCTAssertFalse(gallery.hasPendingImport(babyID: baby.id))
        writer.onSave = nil
        await gallery.retryPending()
        await gallery.reconcilePending(pending.id, existingAssetIdentifier: "unrelated")
        let reopened = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        await reopened.retryPending()
        XCTAssertEqual(writer.calls, 1)
        XCTAssertTrue(reopened.pendingPhotos.isEmpty)
        XCTAssertTrue(try reopened.photos(babyID: baby.id).isEmpty)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(pending.id.uuidString + ".original")),
                       original)
    }

    // P2/DA: the camera/picker target is captured before their UI waits. A
    // later replacement with the same UUID must not become the recipient.
    func testPresentationTargetSurvivesCameraWaitWithoutFollowingReplacement() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Прежний"); try persistence.saveBaby(baby)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = Writer()
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        let captured = try gallery.captureTarget(for: baby.id)
        let root = try XCTUnwrap(persistence.babyObject(id: baby.id))
        persistence.container.viewContext.delete(root)
        try persistence.container.viewContext.save()
        try persistence.saveBaby(baby)
        XCTAssertFalse(gallery.isTargetWritable(captured))

        // Fill the proven queue in another diary. The returned camera original
        // is quarantined, so neither active queue limit may reject it.
        let otherBaby = Baby(name: "Другой"); try persistence.saveBaby(otherBaby)
        writer.error = PhotoFailure.permission
        await gallery.capture(data: image(color: .blue), babyID: otherBaby.id)
        let active = try XCTUnwrap(gallery.pendingPhotos.first)
        let activeURL = directory.appendingPathComponent(active.id.uuidString + ".original")
        let handle = try FileHandle(forWritingTo: activeURL)
        try handle.truncate(atOffset: 256_000_000)
        try handle.close()
        writer.error = nil
        let bytes = image()
        await gallery.capture(data: bytes, babyID: baby.id, target: captured)
        await gallery.importPhoto(data: bytes, assetIdentifier: "picker", babyID: baby.id,
                                  capturedAt: Date(), target: captured)
        XCTAssertEqual(writer.calls, 1)
        XCTAssertEqual(gallery.pendingPhotos.map(\.id), [active.id])
        XCTAssertTrue(try gallery.photos(babyID: baby.id).isEmpty)
        let originals = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "original" }
        XCTAssertEqual(originals.count, 2)
        let isolated = try XCTUnwrap(originals.first { $0 != activeURL })
        XCTAssertEqual(try Data(contentsOf: isolated), bytes)
    }

    // P2/DA: even the same Core Data URI copied into another account is not
    // evidence that the pending original belongs to that account.
    func testPendingPhotoCannotFollowSameRootIntoAnotherAccount() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstDirectory = directory.appendingPathComponent("account-A")
        let secondDirectory = directory.appendingPathComponent("account-B")
        let photoDirectory = directory.appendingPathComponent("PhotoWorkflow")
        let first = Persistence(directory: firstDirectory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        first.storeAccountProvider = { "account-A" }
        try await first.load()
        let baby = Baby(name: "Исходный"); try first.saveBaby(baby)
        let rootURI = try XCTUnwrap(first.babyObject(id: baby.id)?.objectID.uriRepresentation())
        let writer = Writer(); writer.error = PhotoFailure.permission
        let gallery = PhotoGalleryStore(persistence: first, library: writer, directory: photoDirectory)
        let oldTarget = try gallery.captureTarget(for: baby.id)
        let original = image()
        await gallery.capture(data: original, babyID: baby.id)
        let pending = try XCTUnwrap(gallery.pendingPhotos.first)
        XCTAssertEqual(writer.calls, 1)
        try await first.closeStoresForTesting()

        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
        for name in DiaryStoreOwnership.databaseNames {
            try FileManager.default.copyItem(at: firstDirectory.appendingPathComponent(name),
                                             to: secondDirectory.appendingPathComponent(name))
        }
        try DiaryStoreOwnership.cloud(account: "account-B").write(in: secondDirectory)
        let second = Persistence(directory: secondDirectory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        second.storeAccountProvider = { "account-B" }
        try await second.load()
        XCTAssertEqual(try second.babyObject(id: baby.id)?.objectID.uriRepresentation(), rootURI)
        let otherGallery = PhotoGalleryStore(persistence: second, library: writer, directory: photoDirectory)
        writer.error = nil
        XCTAssertTrue(otherGallery.pendingPhotos.isEmpty)
        XCTAssertNil(otherGallery.data(for: pending, target: oldTarget))
        await otherGallery.retryPending()
        await otherGallery.reconcilePending(pending.id, existingAssetIdentifier: "other-account")
        XCTAssertEqual(writer.calls, 1)
        XCTAssertTrue(try otherGallery.photos(babyID: baby.id).isEmpty)
        XCTAssertEqual(try Data(contentsOf: photoDirectory.appendingPathComponent(pending.id.uuidString + ".original")),
                       original)
        try await second.closeStoresForTesting()

        let reopened = Persistence(directory: firstDirectory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        reopened.storeAccountProvider = { "account-A" }
        try await reopened.load()
        let originalGallery = PhotoGalleryStore(persistence: reopened, library: writer, directory: photoDirectory)
        await originalGallery.retryPending()
        XCTAssertEqual(writer.calls, 2)
        XCTAssertEqual(try originalGallery.photos(babyID: baby.id).count, 1)
        try await reopened.closeStoresForTesting()
    }

    // P2/DA: an interrupted export's saved descriptor cannot expose the old
    // operation to another account, even if its copied store has the same URI.
    func testInterruptedPhotoExportIsIsolatedFromAnotherAccount() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let firstDirectory = directory.appendingPathComponent("account-A")
        let secondDirectory = directory.appendingPathComponent("account-B")
        let photoDirectory = directory.appendingPathComponent("PhotoWorkflow")
        let first = Persistence(directory: firstDirectory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        first.storeAccountProvider = { "account-A" }
        try await first.load()
        let baby = Baby(name: "Исходный"); try first.saveBaby(baby)
        let photo = BabyPhoto(babyID: baby.id, capturedAt: Date(), addedBy: "owner", pixelWidth: 16, pixelHeight: 16)
        let bytes = image()
        try first.savePhoto(photo, imageData: bytes, thumbnailData: bytes)
        let rootURI = try XCTUnwrap(first.babyObject(id: baby.id)?.objectID.uriRepresentation())
        let writer = Writer(); writer.error = PhotoFailure.unknownWrite
        let gallery = PhotoGalleryStore(persistence: first, library: writer, directory: photoDirectory)
        let oldTarget = try gallery.captureTarget(for: baby.id)
        await gallery.saveToPhotos(photo)
        XCTAssertEqual(writer.calls, 1)
        XCTAssertEqual(gallery.pendingPhotos.map(\.id), [photo.id])
        try await first.closeStoresForTesting()

        try FileManager.default.createDirectory(at: secondDirectory, withIntermediateDirectories: true)
        for name in DiaryStoreOwnership.databaseNames {
            try FileManager.default.copyItem(at: firstDirectory.appendingPathComponent(name),
                                             to: secondDirectory.appendingPathComponent(name))
        }
        try DiaryStoreOwnership.cloud(account: "account-B").write(in: secondDirectory)
        let second = Persistence(directory: secondDirectory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        second.storeAccountProvider = { "account-B" }
        try await second.load()
        XCTAssertEqual(try second.babyObject(id: baby.id)?.objectID.uriRepresentation(), rootURI)
        let otherGallery = PhotoGalleryStore(persistence: second, library: writer, directory: photoDirectory)
        writer.error = nil
        XCTAssertTrue(otherGallery.pendingPhotos.isEmpty)
        XCTAssertNil(otherGallery.data(for: photo, target: oldTarget))
        let currentTarget = try otherGallery.captureTarget(for: baby.id)
        let canonical = try XCTUnwrap(otherGallery.photos(babyID: baby.id).first)
        XCTAssertEqual(otherGallery.data(for: canonical, target: currentTarget), bytes)
        await otherGallery.saveToPhotos(photo)
        await otherGallery.reconcilePending(photo.id, existingAssetIdentifier: "other-account")
        XCTAssertEqual(writer.calls, 1)
        try await second.closeStoresForTesting()

        let reopened = Persistence(directory: firstDirectory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        reopened.storeAccountProvider = { "account-A" }
        try await reopened.load()
        let originalGallery = PhotoGalleryStore(persistence: reopened, library: writer, directory: photoDirectory)
        XCTAssertEqual(originalGallery.data(for: photo, target: oldTarget), bytes)
        XCTAssertTrue(originalGallery.needsReconciliation(photo))
        await originalGallery.reconcilePending(photo.id, existingAssetIdentifier: "original-asset")
        XCTAssertEqual(writer.calls, 1)
        XCTAssertTrue(originalGallery.hasLocalAsset(photo))
        try await reopened.closeStoresForTesting()
    }

    // P2/DA: the serialized local-to-cloud copy transfers proof only when
    // the same root is observed on both sides of the switch.
    func testPendingPhotoFollowsObservedLocalToCloudCopy() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "Локальный"); try persistence.saveBaby(baby)
        let rootURI = try XCTUnwrap(persistence.babyObject(id: baby.id)?.objectID.uriRepresentation())
        let writer = Writer(); writer.error = PhotoFailure.permission
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer,
                                        directory: directory.appendingPathComponent("PhotoWorkflow"))
        let presentationTarget = try gallery.captureTarget(for: baby.id)
        await gallery.capture(data: image(), babyID: baby.id)
        XCTAssertEqual(gallery.pendingCount, 1)

        try await gallery.withExclusiveAccess { try await persistence.switchCloud(to: true) }
        XCTAssertEqual(try persistence.babyObject(id: baby.id)?.objectID.uriRepresentation(), rootURI)
        XCTAssertEqual(gallery.pendingCount, 1)
        writer.error = nil
        await gallery.capture(data: image(color: .blue), babyID: baby.id, target: presentationTarget)
        XCTAssertEqual(writer.calls, 2)
        XCTAssertEqual(try gallery.photos(babyID: baby.id).count, 1)
        let reopened = PhotoGalleryStore(persistence: persistence, library: writer,
                                         directory: directory.appendingPathComponent("PhotoWorkflow"))
        await reopened.retryPending()
        XCTAssertEqual(writer.calls, 3)
        XCTAssertEqual(try reopened.photos(babyID: baby.id).count, 2)
        XCTAssertEqual(reopened.pendingCount, 0)
        try await persistence.closeStoresForTesting()
    }

    // P2/DA: a transient journal failure must not discard an observed transfer
    // while the same process still has its proof.
    func testObservedTransferRetriesAfterJournalWriteFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "Локальный"); try persistence.saveBaby(baby)
        let photoDirectory = directory.appendingPathComponent("PhotoWorkflow")
        let backup = directory.appendingPathComponent("PhotoWorkflow-held")
        let writer = Writer(); writer.error = PhotoFailure.permission
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: photoDirectory)
        await gallery.capture(data: image(), babyID: baby.id)
        XCTAssertEqual(gallery.pendingCount, 1)
        try await gallery.withExclusiveAccess {
            try await persistence.switchCloud(to: true)
            try FileManager.default.moveItem(at: photoDirectory, to: backup)
            XCTAssertTrue(FileManager.default.createFile(atPath: photoDirectory.path, contents: Data()))
        }
        XCTAssertNotNil(gallery.errorMessage)
        XCTAssertEqual(gallery.pendingCount, 1)
        try FileManager.default.removeItem(at: photoDirectory)
        try FileManager.default.moveItem(at: backup, to: photoDirectory)
        writer.error = nil
        await gallery.retryPending()
        XCTAssertEqual(writer.calls, 2)
        XCTAssertEqual(gallery.pendingCount, 0)
        XCTAssertEqual(try gallery.photos(babyID: baby.id).count, 1)
        let reopened = PhotoGalleryStore(persistence: persistence, library: writer, directory: photoDirectory)
        await reopened.retryPending()
        XCTAssertEqual(writer.calls, 2)
        try await persistence.closeStoresForTesting()
    }

    // P2/DA: a camera or picker can obtain its target after the switch has
    // taken the gallery lock but before the local pair is detached.
    func testPresentationIssuedDuringLocalToCloudSwitchRemainsUsable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        try await persistence.load()
        let baby = Baby(name: "Локальный"); try persistence.saveBaby(baby)
        let writer = Writer()
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer,
                                        directory: directory.appendingPathComponent("PhotoWorkflow"))
        let started = expectation(description: "cloud identity check suspended")
        var continuation: CheckedContinuation<String, Error>?
        var calls = 0
        persistence.storeAccountProvider = {
            calls += 1
            if calls == 1 {
                return try await withCheckedThrowingContinuation {
                    continuation = $0
                    started.fulfill()
                }
            }
            return "account-A"
        }
        let switching = Task {
            try await gallery.withExclusiveAccess { try await persistence.switchCloud(to: true) }
        }
        await fulfillment(of: [started], timeout: 5)
        let target = try gallery.captureTarget(for: baby.id)
        let waitingForTarget = Task { try await gallery.waitForTargetWrite(target) }
        let capture = Task { await gallery.capture(data: image(), babyID: baby.id, target: target) }
        try XCTUnwrap(continuation).resume(returning: "account-A")
        try await switching.value
        try await waitingForTarget.value
        await capture.value
        XCTAssertEqual(writer.calls, 1)
        XCTAssertEqual(try gallery.photos(babyID: baby.id).count, 1)
        XCTAssertEqual(gallery.pendingCount, 0)
        try await persistence.closeStoresForTesting()
    }

    // E/P2: an explicitly replaced diary carries the Photos receipt for its
    // preserved photo, without creating a second original.
    func testDiaryReplacementPreservesConfirmedPhotosReceipt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        try await persistence.load()
        let baby = Baby(name: "Старый"); try persistence.saveBaby(baby)
        let writer = Writer()
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer,
                                        directory: directory.appendingPathComponent("PhotoWorkflow"))
        await gallery.capture(data: image(), babyID: baby.id)
        let photo = try XCTUnwrap(gallery.photos(babyID: baby.id).first)
        XCTAssertTrue(gallery.hasLocalAsset(photo))
        let replacement = DiarySnapshot(baby: Baby(name: "Импорт"), events: [], measurements: [])
        let result = try await gallery.withExclusiveAccess {
            let imported = try await persistence.importDiary(replacement, replacing: baby.id)
            gallery.moveImportKeys(from: baby.id, to: imported.0.id, preserving: Set(imported.1.map(\.id)))
            return imported
        }
        let moved = try XCTUnwrap(result.1.first)
        XCTAssertEqual(moved.id, photo.id)
        XCTAssertTrue(gallery.hasLocalAsset(moved))
        await gallery.saveToPhotos(moved)
        XCTAssertEqual(writer.calls, 1)
        try await persistence.closeStoresForTesting()
    }

    // P2/DA: if the process did not observe the copy, matching identifiers
    // alone do not prove that a pending local original belongs to the new area.
    func testUnobservedLocalToCloudCopyKeepsPendingIsolated() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "Локальный"); try persistence.saveBaby(baby)
        let writer = Writer(); writer.error = PhotoFailure.permission
        let photoDirectory = directory.appendingPathComponent("PhotoWorkflow")
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: photoDirectory)
        let bytes = image()
        await gallery.capture(data: bytes, babyID: baby.id)
        let pending = try XCTUnwrap(gallery.pendingPhotos.first)
        try await persistence.switchCloud(to: true)
        let reopened = PhotoGalleryStore(persistence: persistence, library: writer, directory: photoDirectory)
        writer.error = nil
        XCTAssertTrue(reopened.pendingPhotos.isEmpty)
        await reopened.retryPending()
        XCTAssertEqual(writer.calls, 1)
        XCTAssertTrue(try reopened.photos(babyID: baby.id).isEmpty)
        XCTAssertEqual(try Data(contentsOf: photoDirectory.appendingPathComponent(pending.id.uuidString + ".original")),
                       bytes)
        try await persistence.closeStoresForTesting()
    }

    // P2/DA: legacy pending rows without a proof remain on disk but are not
    // offered or retried merely because a matching diary UUID exists.
    func testPendingPhotoWithoutOwnershipProofRemainsQuarantined() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Малыш"); try persistence.saveBaby(baby)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = Writer(); writer.error = PhotoFailure.permission
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        let bytes = image()
        await gallery.capture(data: bytes, babyID: baby.id)
        let photo = try XCTUnwrap(gallery.pendingPhotos.first)
        let journalURL = directory.appendingPathComponent("journal.json")
        var journal = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: journalURL)) as? [String: Any])
        var pending = try XCTUnwrap(journal["pending"] as? [[String: Any]])
        pending[0].removeValue(forKey: "target")
        for _ in 1 ..< 30 {
            var other = pending[0]
            var otherPhoto = try XCTUnwrap(other["photo"] as? [String: Any])
            otherPhoto["id"] = UUID().uuidString
            other["photo"] = otherPhoto
            pending.append(other)
        }
        journal["pending"] = pending
        try JSONSerialization.data(withJSONObject: journal).write(to: journalURL, options: .atomic)

        writer.error = nil
        let reopened = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        XCTAssertTrue(reopened.pendingPhotos.isEmpty)
        let target = try reopened.captureTarget(for: baby.id)
        XCTAssertNil(reopened.data(for: photo, target: target))
        await reopened.retryPending()
        await reopened.reconcilePending(photo.id, existingAssetIdentifier: "unrelated")
        XCTAssertEqual(writer.calls, 1)
        XCTAssertTrue(try reopened.photos(babyID: baby.id).isEmpty)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(photo.id.uuidString + ".original")), bytes)
        await reopened.capture(data: image(color: .blue), babyID: baby.id)
        XCTAssertEqual(writer.calls, 2, "Quarantined entries must not exhaust the current target's quota")
        XCTAssertEqual(try reopened.photos(babyID: baby.id).count, 1)
        await reopened.retryPending()
        XCTAssertNil(reopened.errorMessage)
        let retained = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: journalURL)) as? [String: Any]
        )
        let retainedPending = try XCTUnwrap(retained["pending"] as? [[String: Any]])
        XCTAssertEqual(retainedPending.count, 30)
        let retainedPhoto = try XCTUnwrap(retainedPending[1]["photo"] as? [String: Any])
        let retainedID = try XCTUnwrap(retainedPhoto["id"] as? String)
        let largeOriginal = directory.appendingPathComponent(retainedID + ".original")
        XCTAssertTrue(FileManager.default.createFile(atPath: largeOriginal.path, contents: nil))
        let handle = try FileHandle(forWritingTo: largeOriginal)
        try handle.truncate(atOffset: 256_000_000)
        try handle.close()
        await reopened.capture(data: image(color: .purple), babyID: baby.id)
        XCTAssertEqual(writer.calls, 3, "Quarantined bytes must not exhaust the active queue's quota")
        XCTAssertEqual(try reopened.photos(babyID: baby.id).count, 2)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: largeOriginal.path)[.size] as? NSNumber,
                       256_000_000)
        writer.error = PhotoFailure.permission
        await reopened.capture(data: image(color: .green), babyID: baby.id)
        let active = try XCTUnwrap(reopened.pendingPhotos.first)
        let activeOriginal = directory.appendingPathComponent(active.id.uuidString + ".original")
        let activeHandle = try FileHandle(forWritingTo: activeOriginal)
        try activeHandle.truncate(atOffset: 256_000_000)
        try activeHandle.close()
        await reopened.capture(data: image(color: .red), babyID: baby.id)
        XCTAssertEqual(writer.calls, 4)
        XCTAssertEqual(reopened.errorMessage, PhotoFailure.storageFull.localizedDescription)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: largeOriginal.path)[.size] as? NSNumber,
                       256_000_000, "Quota refusal must not delete isolated originals")
    }

    func testSharedDiaryCaptureSucceedsWithoutCurrentAuthor() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "test-account" }
        persistence.sharedAccessOverride = { [weak persistence] _ in
            persistence?.cloudEnabled == true ? .readWrite : .resolving
        }
        try await persistence.load()
        let baby = Baby(name: "Общий")
        let context = persistence.container.viewContext
        let sharedStore = try XCTUnwrap(persistence.sharedStore)
        let root = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        context.assign(root, to: sharedStore)
        root.setValue(baby.id, forKey: "id")
        try root.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()
        XCTAssertNil(try persistence.currentEventAuthor(babyID: baby.id))

        let writer = Writer()
        let photoDirectory = directory.appendingPathComponent("Photos")
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: photoDirectory)
        await gallery.capture(data: image(), babyID: baby.id)
        await gallery.retryPending()

        let photos = try gallery.photos(babyID: baby.id)
        XCTAssertEqual(photos.map(\.addedBy), [""])
        let records = try XCTUnwrap(root.value(forKey: "photos") as? Set<NSManagedObject>)
        XCTAssertEqual(records.first?.objectID.persistentStore, sharedStore)
        XCTAssertEqual(gallery.pendingCount, 0)
        XCTAssertNil(gallery.errorMessage)
        XCTAssertEqual(writer.calls, 1)

        try await persistence.switchCloud(to: false)
        let secondImage = image(color: .blue)
        await gallery.importPhoto(data: secondImage, assetIdentifier: nil, babyID: baby.id, capturedAt: Date())
        XCTAssertEqual(gallery.errorMessage, PhotoFailure.sharedDiaryUnavailable.localizedDescription)
        XCTAssertEqual(gallery.pendingCount, 0)

        await gallery.capture(data: secondImage, babyID: baby.id)
        XCTAssertTrue(gallery.pendingPhotos.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(at: photoDirectory, includingPropertiesForKeys: nil)
        let original = try XCTUnwrap(files.first { $0.pathExtension == "original" })
        XCTAssertEqual(try Data(contentsOf: original), secondImage)
        XCTAssertThrowsError(try gallery.photos(babyID: baby.id))
        XCTAssertEqual(writer.calls, 1)

        try await persistence.switchCloud(to: true)
        XCTAssertEqual(try gallery.photos(babyID: baby.id), photos)
        let reopened = PhotoGalleryStore(persistence: persistence, library: writer, directory: photoDirectory)
        await reopened.retryPending()
        await reopened.retryPending()
        XCTAssertEqual(reopened.pendingCount, 0)
        XCTAssertEqual(try reopened.photos(babyID: baby.id).count, 2)
        XCTAssertEqual(writer.calls, 2)
    }

    func testImportWithoutAssetIdentifierStillNeverWritesBackToPhotos() async throws {
        let persistence = Persistence(inMemory: true); try await persistence.load()
        let baby = Baby(name: "Test"); try persistence.saveBaby(baby)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = Writer()
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        await gallery.importPhoto(
            data: image(),
            assetIdentifier: nil,
            babyID: baby.id,
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let photo = try XCTUnwrap(gallery.photos(babyID: baby.id).first)
        XCTAssertTrue(gallery.hasLocalAsset(photo))
        await gallery.saveToPhotos(photo)
        XCTAssertEqual(writer.calls, 0)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let other = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20), format: format)
            .image { context in
                UIColor.blue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            }.jpegData(compressionQuality: 0.9))
        await gallery.importPhoto(
            data: other,
            assetIdentifier: nil,
            babyID: baby.id,
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertEqual(try gallery.photos(babyID: baby.id).count, 2)
        XCTAssertEqual(writer.calls, 0)
    }

    func testReceivedNotificationDuringBusyWriteQueuesFreshRescan() async throws {
        let persistence = Persistence(inMemory: true); try await persistence.load()
        let baby = Baby(name: "Test"); try persistence.saveBaby(baby)
        let bytes = image()
        let first = BabyPhoto(
            babyID: baby.id,
            capturedAt: Date(),
            addedBy: "user-other",
            pixelWidth: 16,
            pixelHeight: 16
        )
        try persistence.savePhoto(first, imageData: bytes, thumbnailData: bytes)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = Writer(); writer.holdFirstWrite = true
        let gallery = PhotoGalleryStore(persistence: persistence, library: writer, directory: directory)
        let enabling = Task { await gallery.setAutoSaveReceived(true) }
        await writer.waitForFirstWrite()
        let second = BabyPhoto(
            babyID: baby.id,
            capturedAt: Date(),
            addedBy: "user-other",
            pixelWidth: 16,
            pixelHeight: 16
        )
        try persistence.savePhoto(second, imageData: bytes, thumbnailData: bytes)
        let receivedNotification = Task { await gallery.saveReceivedIfEnabled() }
        await Task.yield()
        writer.firstWriteContinuation?.resume()
        writer.firstWriteContinuation = nil
        await enabling.value
        await receivedNotification.value
        XCTAssertEqual(writer.calls, 2)
        XCTAssertTrue(gallery.hasLocalAsset(first))
        XCTAssertTrue(gallery.hasLocalAsset(second))
    }

    private func jpegImagePayload(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 2, bytes[0] == 0xFF, bytes[1] == 0xD8 else { throw PhotoFailure.invalidImage }
        var result = Data(bytes.prefix(2))
        var offset = 2
        while offset < bytes.count {
            let start = offset
            guard bytes[offset] == 0xFF else { throw PhotoFailure.invalidImage }
            while offset < bytes.count, bytes[offset] == 0xFF {
                offset += 1
            }
            guard offset < bytes.count else { throw PhotoFailure.invalidImage }
            let marker = bytes[offset]
            offset += 1
            if marker == 0xDA || marker == 0xD9 {
                result.append(contentsOf: bytes[start...])
                return result
            }
            guard offset + 2 <= bytes.count else { throw PhotoFailure.invalidImage }
            let length = Int(bytes[offset]) * 256 + Int(bytes[offset + 1])
            guard length >= 2, offset + length <= bytes.count else { throw PhotoFailure.invalidImage }
            offset += length
            if !(0xE0 ... 0xEF).contains(marker), marker != 0xFE {
                result.append(contentsOf: bytes[start ..< offset])
            }
        }
        throw PhotoFailure.invalidImage
    }

    func testRealPhotoKitWritesExactOriginalOnTransactionQueue() async throws {
        guard ProcessInfo.processInfo.environment["MALYSH_PHOTOKIT_INTEGRATION"] == "1" else {
            throw XCTSkip(
                "Opt-in integration test requires a dedicated simulator with Photos permissions already granted."
            )
        }
        #if targetEnvironment(simulator)
            XCTAssertEqual(PHPhotoLibrary.authorizationStatus(for: .addOnly), .authorized)
            guard PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized else { return }
            let bytes = image()
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
            try bytes.write(to: documents.appendingPathComponent("PhotoKitIntegrationExpected.jpg"), options: .atomic)
            let capturedAt = Date(timeIntervalSince1970: 1_234_567_890)
            let identifier = try await PhotoLibraryService().saveOriginal(
                bytes,
                capturedAt: capturedAt,
                requestPermission: false
            )
            XCTAssertFalse(identifier.isEmpty)
            let canRead = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized
            let receipt: [String: Any] = [
                "assetIdentifier": identifier,
                "capturedAt": capturedAt.timeIntervalSince1970,
                "readVerificationPerformed": canRead,
            ]
            try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]).write(
                to: documents.appendingPathComponent("PhotoKitIntegrationReceipt.json"), options: .atomic
            )
            // The shipped app deliberately declares add-only access. When read access
            // is unavailable, the dedicated simulator's original is compared from the host.
            guard canRead else { return }
            let asset = try XCTUnwrap(PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject)
            XCTAssertEqual(
                asset.creationDate?.timeIntervalSince1970 ?? 0,
                capturedAt.timeIntervalSince1970,
                accuracy: 1
            )
            let resource = try XCTUnwrap(PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo }))
            let buffer = Mutex(Data())
            let restored: Data = try await withCheckedThrowingContinuation { continuation in
                PHAssetResourceManager.default().requestData(
                    for: resource,
                    options: nil,
                    dataReceivedHandler: { @Sendable chunk in
                        buffer.withLock { $0.append(chunk) }
                    },
                    completionHandler: { @Sendable error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume(returning: buffer.withLock { $0 })
                        }
                    }
                )
            }
            // Photos can enrich EXIF APP segments; the encoded image must remain unchanged.
            XCTAssertEqual(try jpegImagePayload(restored), try jpegImagePayload(bytes))
        #else
            throw XCTSkip("This integration test only writes to a dedicated simulator library.")
        #endif
    }
}
