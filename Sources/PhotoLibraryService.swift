import Foundation
import Photos
import Synchronization

@MainActor
protocol PhotoLibraryWriting {
    func saveOriginal(_ data: Data, capturedAt: Date, requestPermission: Bool,
                      validateAccess: @MainActor () throws -> Void) async throws -> String
    func saveVideo(_ fileURL: URL, requestPermission: Bool) async throws -> String
    func authorizeAdding() async -> Bool
}

extension PhotoLibraryWriting {
    func saveOriginal(_ data: Data, capturedAt: Date, requestPermission: Bool) async throws -> String {
        try await saveOriginal(data, capturedAt: capturedAt, requestPermission: requestPermission, validateAccess: {})
    }

    func saveVideo(_: URL, requestPermission _: Bool) async throws -> String {
        throw PhotoFailure.invalidImage
    }

    func authorizeAdding() async -> Bool {
        false
    }
}

enum PhotoFailure: LocalizedError, Equatable {
    case permission, invalidImage, unknownWrite, diaryReadOnly, sharedDiaryUnavailable, storageFull, missingDate
    var errorDescription: String? {
        switch self {
        case .permission:
            String(localized: "Разрешите добавление фотографий в настройках iPhone.")
        case .invalidImage:
            String(localized: "Не удалось прочитать фотографию.")
        case .unknownWrite:
            String(
                localized: "Сохранение в Фото было прервано. Проверьте медиатеку: повторное сохранение остановлено, чтобы избежать дубликата."
            )
        case .missingDate:
            String(localized: "У фотографии нет доступной даты съёмки. Выберите дату перед добавлением.")
        case .storageFull:
            String(
                localized: "Недостаточно места для новых снимков. Завершите сохранение ожидающих фотографий и повторите."
            )
        case .diaryReadOnly:
            String(localized: "Для добавления фото попросите владельца дневника дать вам право на изменения.")
        case .sharedDiaryUnavailable:
            String(localized: "Синхронизация iCloud недоступна. Проверьте её состояние в настройках приложения.")
        }
    }
}

@MainActor
final class PhotoLibraryService: PhotoLibraryWriting {
    func authorizeAdding() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    func saveOriginal(_ data: Data, capturedAt: Date, requestPermission: Bool,
                      validateAccess: @MainActor () throws -> Void) async throws -> String
    {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined, requestPermission {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard status == .authorized || status == .limited else { throw PhotoFailure.permission }
        try validateAccess()
        // The resource is passed unchanged; Photos receives the camera original.
        let identifier = PhotoAssetIdentifier()
        try await PHPhotoLibrary.shared().performChanges(Self.creationChanges(
            data: data,
            capturedAt: capturedAt,
            identifier: identifier
        ))
        guard let value = identifier.value else { throw PhotoFailure.unknownWrite }
        return value
    }

    func saveVideo(_ fileURL: URL, requestPermission: Bool) async throws -> String {
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined, requestPermission {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        guard status == .authorized || status == .limited else { throw PhotoFailure.permission }
        let identifier = PhotoAssetIdentifier()
        try await PHPhotoLibrary.shared().performChanges(Self.videoChanges(url: fileURL, identifier: identifier))
        guard let value = identifier.value else { throw PhotoFailure.unknownWrite }
        return value
    }

    /// PhotoKit executes changes on its transaction queue. Build this closure outside
    /// MainActor isolation so the runtime never expects the main executor here.
    private nonisolated static func creationChanges(
        data: Data,
        capturedAt: Date,
        identifier: PhotoAssetIdentifier
    ) -> @Sendable () -> Void {
        {
            let request = PHAssetCreationRequest.forAsset()
            request.creationDate = capturedAt
            request.addResource(with: .photo, data: data, options: nil)
            identifier.set(request.placeholderForCreatedAsset?.localIdentifier)
        }
    }

    private nonisolated static func videoChanges(
        url: URL, identifier: PhotoAssetIdentifier
    ) -> @Sendable () -> Void {
        {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .video, fileURL: url, options: nil)
            identifier.set(request.placeholderForCreatedAsset?.localIdentifier)
        }
    }
}

private final class PhotoAssetIdentifier: Sendable {
    private let storage = Mutex<String?>(nil)
    var value: String? {
        storage.withLock { $0 }
    }

    func set(_ value: String?) {
        storage.withLock { $0 = value }
    }
}
