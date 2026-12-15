import Foundation
import Security

enum DiaryHTTPMethod: String, CaseIterable, Codable, Sendable {
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
}

struct DiaryAutoExportBinding: Codable, Hashable, Sendable {
    let diaryID: UUID
    let scope: String
    let expectedRecordURI: URL?

    init(diaryID: UUID, scope: String, expectedRecordURI: URL? = nil) {
        self.diaryID = diaryID
        self.scope = scope
        self.expectedRecordURI = expectedRecordURI
    }
}

struct DiaryAutoExportProfile: Equatable, Sendable {
    static let supportedMinimumIntervalHours = [0, 1, 2, 3, 4, 5, 6, 8, 10, 12, 24]

    let id: UUID
    let revision: UUID
    let url: URL
    let period: DiaryExportPeriod
    let method: DiaryHTTPMethod
    let headerNames: [String]
    let isEnabled: Bool
    let hasToken: Bool
    let hasSuccessfulTest: Bool
    let minimumIntervalHours: Int
}

enum DiaryAutoExportTokenChange: Sendable {
    case keep
    case replace(String)
    case remove
}

enum DiaryAutoExportSource: String, Codable, Sendable {
    case manual, shortcut, retry, test
}

struct DiaryAutoExportAttempt: Codable, Identifiable, Sendable {
    let id: UUID
    let attemptedAt: Date
    let range: DiaryExportRange?
    let eventCount: Int?
    let measurementCount: Int?
    let source: DiaryAutoExportSource
    let httpStatus: Int?
    let failure: DiaryAutoExportError?
}

enum DiaryAutoExportError: String, Error, Codable, LocalizedError, Sendable, Equatable {
    case notEntitled, diaryUnavailable, protectedDataUnavailable, cancelled
    case invalidURL, invalidToken, invalidHeaders, invalidPeriod, profileChanged, notEnabled, testRequired,
         alreadySending
    case invalidMinimumInterval, shortcutTooSoon
    case retryUnavailable, storageUnavailable, network, offline, tls, timedOut, redirect, http
    case badRequest, unauthorized, receiverNotFound, payloadTooLarge, rateLimited, serverError

    var errorDescription: String? {
        switch self {
        case .notEntitled: "Для отправки нужен Малыш Pro."
        case .diaryUnavailable: "Дневник недоступен."
        case .protectedDataUnavailable: "Разблокируйте устройство и попробуйте снова."
        case .cancelled: "Отправка отменена."
        case .invalidURL: "Укажите адрес HTTPS без логина, пароля и фрагмента."
        case .invalidToken: "Проверьте токен получателя."
        case .invalidHeaders: "Проверьте заголовки запроса и настройки авторизации."
        case .invalidPeriod: "Выберите готовый период выгрузки."
        case .profileChanged: "Профиль выгрузки изменился или удалён."
        case .notEnabled: "Подтвердите отправку данных дневника получателю."
        case .testRequired: "Сначала успешно проверьте подключение к получателю."
        case .alreadySending: "Выгрузка для этого дневника уже выполняется."
        case .invalidMinimumInterval: "Выберите доступный интервал запуска из «Команд»."
        case .shortcutTooSoon: "Отправка пропущена: ещё не прошёл минимальный интервал после предыдущей отправки из «Команд»."
        case .retryUnavailable: "Эту выгрузку нельзя повторить."
        case .storageUnavailable: "Не удалось получить доступ к настройкам выгрузки."
        case .network: "Не удалось связаться с получателем."
        case .offline: "Нет подключения к интернету."
        case .tls: "Не удалось установить защищённое соединение с получателем."
        case .timedOut: "Получатель не ответил вовремя."
        case .redirect: "Получатель перенаправил запрос. Перенаправления запрещены."
        case .http: "Получатель не принял запрос."
        case .badRequest: "Получатель отклонил формат запроса."
        case .unauthorized: "Получатель отказал в доступе. Проверьте токен."
        case .receiverNotFound: "Адрес приёма выгрузки не найден."
        case .payloadTooLarge: "Выгрузка слишком большая для получателя."
        case .rateLimited: "Получатель ограничил частоту запросов. Попробуйте позже."
        case .serverError: "На стороне получателя произошла ошибка."
        }
    }
}

struct DiaryAutoExportConfiguration: Codable {
    let binding: DiaryAutoExportBinding
    let id: UUID
    var revision: UUID
    let url: URL
    let period: DiaryExportPeriod
    let token: String?
    let method: DiaryHTTPMethod
    let headers: [String: String]
    let minimumIntervalHours: Int
    var lastSuccessfulShortcutAt: Date?
    var isEnabled: Bool
    var hasSuccessfulTest: Bool
    var history: [DiaryAutoExportAttempt]

    var profile: DiaryAutoExportProfile {
        DiaryAutoExportProfile(
            id: id, revision: revision, url: url, period: period, method: method,
            headerNames: headers.keys.sorted(), isEnabled: isEnabled,
            hasToken: token != nil, hasSuccessfulTest: hasSuccessfulTest,
            minimumIntervalHours: minimumIntervalHours
        )
    }
}

extension DiaryAutoExportConfiguration {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        binding = try values.decode(DiaryAutoExportBinding.self, forKey: .binding)
        id = try values.decode(UUID.self, forKey: .id)
        revision = try values.decode(UUID.self, forKey: .revision)
        url = try values.decode(URL.self, forKey: .url)
        period = try values.decode(DiaryExportPeriod.self, forKey: .period)
        token = try values.decodeIfPresent(String.self, forKey: .token)
        method = try values.decodeIfPresent(DiaryHTTPMethod.self, forKey: .method) ?? .post
        headers = try values.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
        minimumIntervalHours = try values.decodeIfPresent(Int.self, forKey: .minimumIntervalHours) ?? 0
        lastSuccessfulShortcutAt = try values.decodeIfPresent(Date.self, forKey: .lastSuccessfulShortcutAt)
        isEnabled = try values.decode(Bool.self, forKey: .isEnabled)
        hasSuccessfulTest = try values.decode(Bool.self, forKey: .hasSuccessfulTest)
        history = try values.decode([DiaryAutoExportAttempt].self, forKey: .history)
    }
}

struct DiaryAutoExportKeychain: Sendable {
    let service: String

    func contains(diaryID: UUID) throws -> Bool {
        let status = SecItemCopyMatching(item(for: diaryID) as CFDictionary, nil)
        if status == errSecItemNotFound {
            return false
        }
        try check(status)

        return true
    }

    func configuration(for diaryID: UUID) throws -> DiaryAutoExportConfiguration? {
        var query = item(for: diaryID)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        try check(status)
        guard let data = result as? Data,
              let configuration = try? JSONDecoder().decode(DiaryAutoExportConfiguration.self, from: data)
        else { throw DiaryAutoExportError.storageUnavailable }

        return configuration
    }

    func configurations() throws -> [DiaryAutoExportConfiguration] {
        var query = items
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        try check(status)
        guard let records = result as? [Data] else { throw DiaryAutoExportError.storageUnavailable }

        return try records.map { data in
            guard let configuration = try? JSONDecoder().decode(DiaryAutoExportConfiguration.self, from: data)
            else { throw DiaryAutoExportError.storageUnavailable }

            return configuration
        }
    }

    func write(_ configuration: DiaryAutoExportConfiguration) throws {
        let data = try JSONEncoder().encode(configuration)
        var query = item(for: configuration.binding.diaryID)
        let values: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data,
        ]

        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            query.merge(values) { _, value in value }
            try check(SecItemAdd(query as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    func remove(for diaryID: UUID) throws {
        try remove(item(for: diaryID))
    }

    func removeAll() throws {
        try remove(items)
    }

    private func remove(_ query: [String: Any]) throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound {
            try check(status)
        }
    }

    private func item(for diaryID: UUID) -> [String: Any] {
        var query = items
        query[kSecAttrAccount as String] = diaryID.uuidString

        return query
    }

    private var items: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
        ]
    }

    private func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: break
        case errSecInteractionNotAllowed: throw DiaryAutoExportError.protectedDataUnavailable
        default: throw DiaryAutoExportError.storageUnavailable
        }
    }
}
