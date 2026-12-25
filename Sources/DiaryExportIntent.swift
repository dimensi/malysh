import AppIntents
import Foundation

struct DiaryExportIntent: AppIntent {
    static let title: LocalizedStringResource = "Отправить дневник на сервер"
    static let description = IntentDescription(
        "Отправляет записи и замеры с заметками, без фото, на сервер, настроенный в «Малыше»."
    )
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

    @Parameter(
        title: "Период",
        requestValueDialog: "За какой период отправить дневник?",
        inputConnectionBehavior: .never
    )
    var period: DiaryExportShortcutPeriod

    static var parameterSummary: some ParameterSummary {
        Summary("Отправить \(\.$profile) на сервер (период: \(\.$period))")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let selectedPeriod = period

        return try await DiaryExportShortcut.performIntent(dialog: selectedPeriod.successDialog) { shortcut in
            try await shortcut.send(profileID: profile.id, period: selectedPeriod)
        }
    }
}

struct FullDiaryExportIntent: AppIntent {
    static let title: LocalizedStringResource = "Полный экспорт на сервер"
    static let isDiscoverable = false
    static let description = IntentDescription(
        "Отправляет все записи и замеры с заметками, без фото, на сервер, настроенный в «Малыше»."
    )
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
        try await DiaryExportShortcut.performIntent(dialog: DiaryExportShortcutPeriod.all.successDialog) { shortcut in
            try await shortcut.sendAll(profileID: profile.id)
        }
    }
}

extension DiaryAutoExportError: CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: localizedDescription)
    }
}

enum DiaryExportShortcutPeriod: String, AppEnum {
    case all
    case today, yesterday, last3Days, last7Days, last30Days
    case last1Hour, last2Hours, last3Hours, last4Hours, last5Hours, last6Hours
    case last8Hours, last10Hours, last12Hours, last24Hours

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Период выгрузки"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .all: "Весь дневник",
        .today: "Сегодня", .yesterday: "Вчера", .last3Days: "Последние 3 дня",
        .last7Days: "Последние 7 дней", .last30Days: "Последние 30 дней",
        .last1Hour: "Последний час", .last2Hours: "Последние 2 часа", .last3Hours: "Последние 3 часа",
        .last4Hours: "Последние 4 часа", .last5Hours: "Последние 5 часов", .last6Hours: "Последние 6 часов",
        .last8Hours: "Последние 8 часов", .last10Hours: "Последние 10 часов",
        .last12Hours: "Последние 12 часов", .last24Hours: "Последние 24 часа",
    ]

    fileprivate var successDialog: IntentDialog {
        if self == .all {
            return "Весь дневник отправлен."
        }

        return "Дневник отправлен. Период: \(localizedStringResource)."
    }

    enum Selection {
        case all
        case range(DiaryExportPeriod)
    }

    var selection: Selection {
        switch self {
        case .all: .all
        case .last1Hour: .range(.last1Hour)
        case .last2Hours: .range(.last2Hours)
        case .last3Hours: .range(.last3Hours)
        case .last4Hours: .range(.last4Hours)
        case .last5Hours: .range(.last5Hours)
        case .last6Hours: .range(.last6Hours)
        case .last8Hours: .range(.last8Hours)
        case .last10Hours: .range(.last10Hours)
        case .last12Hours: .range(.last12Hours)
        case .last24Hours: .range(.last24Hours)
        case .today: .range(.today)
        case .yesterday: .range(.yesterday)
        case .last3Days: .range(.last3Days)
        case .last7Days: .range(.last7Days)
        case .last30Days: .range(.last30Days)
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
        return Self(service: runtime.service, descriptor: runtime.shortcutDescriptor(for:),
                    catalogueGuard: runtime.catalogueGuard, validateCatalogue: runtime.validateCatalogue)
    }

    let service: DiaryAutoExport
    let descriptor: (DiaryAutoExportBinding) async throws -> DiaryAutoExportRuntime.ShortcutDescriptor
    var catalogueGuard: @MainActor () async throws -> (@MainActor () -> Bool) = { { true } }
    var validateCatalogue: @MainActor ([DiaryAutoExportBinding]) async throws -> Bool = { _ in true }

    fileprivate static func performIntent(
        dialog: IntentDialog,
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
        return .result(dialog: dialog)
    }

    func profiles(matching identifiers: [UUID]? = nil) async throws -> [DiaryExportShortcutProfile] {
        let saved = try await service.shortcutProfiles()
        guard !saved.isEmpty else { return [] }
        let stillValid: @MainActor () -> Bool
        do {
            stillValid = try await catalogueGuard()
        } catch DiaryAutoExportError.diaryUnavailable {
            return []
        }
        let catalogue = Dictionary(uniqueKeysWithValues: saved.map { ($0.profile.id, $0.binding) })
        var profiles: [DiaryExportShortcutProfile] = []
        var collected: [DiaryAutoExportBinding] = []
        for identifier in identifiers ?? Array(catalogue.keys) {
            guard let binding = catalogue[identifier] else { continue }
            do {
                let descriptor = try await descriptor(binding)
                let detail = String(localized: "\(descriptor.kind.label) · \(identifier.uuidString.prefix(8))")
                profiles.append(DiaryExportShortcutProfile(id: identifier, name: descriptor.name, detail: detail))
                collected.append(binding)
            } catch DiaryAutoExportError.diaryUnavailable {
                continue
            }
        }
        do {
            guard stillValid(), try await validateCatalogue(collected), stillValid() else { return [] }
            return profiles
        } catch DiaryAutoExportError.diaryUnavailable {
            return []
        }
    }

    func send(profileID: UUID, period: DiaryExportShortcutPeriod) async throws {
        switch period.selection {
        case .all:
            try await sendAll(profileID: profileID)
        case let .range(range):
            try await send(profileID: profileID) { binding, revision in
                try await service.send(
                    for: binding, profileID: profileID, period: range, expectedRevision: revision, source: .shortcut
                )
            }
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
