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
    let id: UUID
    let revision: UUID
    let url: URL
    let period: DiaryExportPeriod
    let method: DiaryHTTPMethod
    let headerNames: [String]
    let isEnabled: Bool
    let hasToken: Bool
    let hasSuccessfulTest: Bool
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
    case retryUnavailable, storageUnavailable, network, offline, tls, timedOut, redirect, http
    case badRequest, unauthorized, receiverNotFound, payloadTooLarge, rateLimited, serverError

    var errorDescription: String? {
        switch self {
        case .notEntitled: String(localized: "Для отправки нужен Малыш Pro.")
        case .diaryUnavailable: String(localized: "Дневник недоступен.")
        case .protectedDataUnavailable: String(localized: "Разблокируйте устройство и попробуйте снова.")
        case .cancelled: String(localized: "Отправка отменена.")
        case .invalidURL: String(localized: "Укажите адрес HTTPS без логина, пароля и фрагмента.")
        case .invalidToken: String(localized: "Проверьте токен получателя.")
        case .invalidHeaders: String(localized: "Проверьте заголовки запроса и настройки авторизации.")
        case .invalidPeriod: String(localized: "Выберите готовый период выгрузки.")
        case .profileChanged: String(
                localized: "Выберите дневник заново: настройки автоэкспорта изменились или были удалены."
            )
        case .notEnabled: String(localized: "Включите автоэкспорт для этого дневника в настройках.")
        case .testRequired: String(localized: "Сначала успешно проверьте подключение к получателю.")
        case .alreadySending: String(localized: "Выгрузка для этого дневника уже выполняется.")
        case .retryUnavailable: String(localized: "Эту выгрузку нельзя повторить.")
        case .storageUnavailable: String(localized: "Не удалось получить доступ к настройкам выгрузки.")
        case .network: String(localized: "Не удалось связаться с получателем.")
        case .offline: String(localized: "Нет подключения к интернету.")
        case .tls: String(localized: "Не удалось установить защищённое соединение с получателем.")
        case .timedOut: String(localized: "Получатель не ответил вовремя.")
        case .redirect: String(localized: "Получатель перенаправил запрос. Перенаправления запрещены.")
        case .http: String(localized: "Получатель не принял запрос.")
        case .badRequest: String(localized: "Получатель отклонил формат запроса.")
        case .unauthorized: String(localized: "Получатель отказал в доступе. Проверьте токен.")
        case .receiverNotFound: String(localized: "Адрес приёма выгрузки не найден.")
        case .payloadTooLarge: String(localized: "Выгрузка слишком большая для получателя.")
        case .rateLimited: String(localized: "Получатель ограничил частоту запросов. Попробуйте позже.")
        case .serverError: String(localized: "На стороне получателя произошла ошибка.")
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
    var isEnabled: Bool
    var hasSuccessfulTest: Bool
    var history: [DiaryAutoExportAttempt]

    var effectiveHeaders: [String: String] {
        Self.effectiveHeaders(headers, token: token)
    }

    static func effectiveHeaders(_ headers: [String: String], token: String?) -> [String: String] {
        guard let token else { return headers }
        var headers = headers
        headers["Authorization"] = "Bearer \(token)"

        return headers
    }

    var profile: DiaryAutoExportProfile {
        DiaryAutoExportProfile(
            id: id, revision: revision, url: url, period: period, method: method,
            headerNames: headers.keys.sorted(), isEnabled: isEnabled,
            hasToken: token != nil, hasSuccessfulTest: hasSuccessfulTest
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
