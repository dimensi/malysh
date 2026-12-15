import AppIntents
import Foundation

struct DiaryExportIntent: AppIntent {
    static let title: LocalizedStringResource = "Отправить дневник на сервер"
    static let description = IntentDescription("Отправляет выбранный дневник получателю, настроенному в «Малыше».")
    static let supportedModes: IntentModes = .background
    /// A saved automation may run after the first unlock. Keychain and the
    /// existing store protection still decide whether the data can be read.
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(
        title: "Дневник",
        description: "Если список пуст, включите «Автоэкспорт» для нужного дневника в «Малыше»: Настройки → Расширенный экспорт.",
        requestValueDialog: "Выберите дневник. Если список пуст, включите «Автоэкспорт» в «Малыше»: Настройки → Расширенный экспорт.",
        inputConnectionBehavior: .never,
        query: DiaryExportShortcutProfileQuery()
    )
    var profile: DiaryExportShortcutProfile

    @Parameter(title: "Период", default: .yesterday, inputConnectionBehavior: .never)
    var period: DiaryExportShortcutPeriod

    static var parameterSummary: some ParameterSummary {
        Summary("Отправить \(\.$profile) на сервер за период \(\.$period)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await DiaryExportShortcut.performIntent { shortcut in
            try await shortcut.send(profileID: profile.id, period: period.exportPeriod)
        }
    }
}

struct FullDiaryExportIntent: AppIntent {
    static let title: LocalizedStringResource = "Полный экспорт на сервер"
    static let description = IntentDescription("Отправляет весь выбранный дневник получателю, настроенному в «Малыше».")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(
        title: "Дневник",
        description: "Если список пуст, включите «Автоэкспорт» для нужного дневника в «Малыше»: Настройки → Расширенный экспорт.",
        requestValueDialog: "Выберите дневник. Если список пуст, включите «Автоэкспорт» в «Малыше»: Настройки → Расширенный экспорт.",
        inputConnectionBehavior: .never,
        query: DiaryExportShortcutProfileQuery()
    )
    var profile: DiaryExportShortcutProfile

    static var parameterSummary: some ParameterSummary {
        Summary("Полный экспорт \(\.$profile) на сервер")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await DiaryExportShortcut.performIntent { shortcut in
            try await shortcut.sendAll(profileID: profile.id)
        }
    }
}

extension DiaryAutoExportError: CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        "\(localizedDescription)"
    }
}

enum DiaryExportShortcutPeriod: String, AppEnum {
    case today, yesterday, last3Days, last7Days, last30Days
    case last1Hour, last2Hours, last3Hours, last4Hours, last5Hours, last6Hours
    case last8Hours, last10Hours, last12Hours, last24Hours

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Период выгрузки"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .today: "Сегодня", .yesterday: "Вчера", .last3Days: "Последние 3 дня",
        .last7Days: "Последние 7 дней", .last30Days: "Последние 30 дней",
        .last1Hour: "Последний час", .last2Hours: "Последние 2 часа", .last3Hours: "Последние 3 часа",
        .last4Hours: "Последние 4 часа", .last5Hours: "Последние 5 часов", .last6Hours: "Последние 6 часов",
        .last8Hours: "Последние 8 часов", .last10Hours: "Последние 10 часов",
        .last12Hours: "Последние 12 часов", .last24Hours: "Последние 24 часа",
    ]

    var exportPeriod: DiaryExportPeriod {
        switch self {
        case .last1Hour: .last1Hour
        case .last2Hours: .last2Hours
        case .last3Hours: .last3Hours
        case .last4Hours: .last4Hours
        case .last5Hours: .last5Hours
        case .last6Hours: .last6Hours
        case .last8Hours: .last8Hours
        case .last10Hours: .last10Hours
        case .last12Hours: .last12Hours
        case .last24Hours: .last24Hours
        case .today: .today
        case .yesterday: .yesterday
        case .last3Days: .last3Days
        case .last7Days: .last7Days
        case .last30Days: .last30Days
        }
    }
}

struct DiaryExportShortcutProfile: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Дневник"
    static let defaultQuery = DiaryExportShortcutProfileQuery()

    let id: UUID
    let name: String
    let detail: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(detail)")
    }
}

struct DiaryExportShortcutProfileQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [DiaryExportShortcutProfile] {
        try await DiaryExportShortcut.current.profiles(matching: identifiers)
    }

    @MainActor
    func suggestedEntities() async throws -> [DiaryExportShortcutProfile] {
        try await DiaryExportShortcut.current.profiles().sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
}

/// Both App Intents entry points use the same opaque-ID catalogue. The
/// service, not the entity or its display name, authorizes the actual send.
@MainActor
struct DiaryExportShortcut {
    static var current: Self {
        let runtime = DiaryAutoExportRuntime.shared
        return Self(service: runtime.service, descriptor: runtime.shortcutDescriptor(for:))
    }

    let service: DiaryAutoExport
    let descriptor: (DiaryAutoExportBinding) async throws -> DiaryAutoExportRuntime.ShortcutDescriptor

    fileprivate static func performIntent(
        _ send: (Self) async throws -> Void
    ) async throws -> some IntentResult & ProvidesDialog {
        do {
            // A background command may run without a scene to refresh the session.
            await MalyshPro.shared.refreshAccess()
            try Task.checkCancellation()
            try await send(current)
        } catch let error as DiaryAutoExportError {
            throw AppIntentError(wrapping: error)
        }
        return .result(dialog: "Дневник отправлен.")
    }

    func profiles(matching identifiers: [UUID]? = nil) async throws -> [DiaryExportShortcutProfile] {
        let saved = try await service.shortcutProfiles()
        let catalogue = Dictionary(uniqueKeysWithValues: saved.map { ($0.profile.id, $0.binding) })
        var profiles: [DiaryExportShortcutProfile] = []
        for identifier in identifiers ?? Array(catalogue.keys) {
            guard let binding = catalogue[identifier] else { continue }
            do {
                let descriptor = try await descriptor(binding)
                let detail = "\(descriptor.kind.label) · \(identifier.uuidString.prefix(8))"
                profiles.append(DiaryExportShortcutProfile(id: identifier, name: descriptor.name, detail: detail))
            } catch DiaryAutoExportError.diaryUnavailable {
                continue
            }
        }
        return profiles
    }

    func send(profileID: UUID, period: DiaryExportPeriod? = nil) async throws {
        try await send(profileID: profileID) { binding, revision in
            try await service.send(
                for: binding, profileID: profileID, period: period, expectedRevision: revision, source: .shortcut
            )
        }
    }

    func sendAll(profileID: UUID) async throws {
        try await send(profileID: profileID) { binding, revision in
            try await service.sendAll(
                for: binding, profileID: profileID, expectedRevision: revision, source: .shortcut
            )
        }
    }

    private func send(
        profileID: UUID,
        deliver: (DiaryAutoExportBinding, UUID) async throws -> DiaryAutoExportAttempt
    ) async throws {
        guard let entry = try await service.shortcutProfiles().first(where: { $0.profile.id == profileID }) else {
            throw DiaryAutoExportError.profileChanged
        }
        let attempt = try await deliver(entry.binding, entry.profile.revision)
        if let failure = attempt.failure {
            throw failure
        }
    }
}
