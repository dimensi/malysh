import AppIntents
import Foundation

struct DiaryExportIntent: AppIntent {
    static let title: LocalizedStringResource = "Отправить дневник на сервер"
    static let description = IntentDescription("Отправляет выбранный дневник получателю, настроенному в «Малыше».")
    static let supportedModes: IntentModes = .background
    /// A saved automation may run after the first unlock. Keychain and the
    /// existing store protection still decide whether the data can be read.
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Профиль выгрузки") var profile: DiaryExportShortcutProfile
    @Parameter(title: "Период") var period: DiaryExportShortcutPeriod?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        do {
            // A background command may run without a scene to refresh the session.
            await MalyshPro.shared.refreshAccess()
            try Task.checkCancellation()
            try await DiaryExportShortcut.current.send(profileID: profile.id, period: period?.exportPeriod)
        } catch let error as DiaryAutoExportError {
            throw AppIntentError(wrapping: error)
        }
        return .result(dialog: "Дневник отправлен.")
    }
}

extension DiaryAutoExportError: CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        "\(localizedDescription)"
    }
}

enum DiaryExportShortcutPeriod: String, AppEnum {
    case today, yesterday, last3Days, last7Days, last30Days

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Период выгрузки"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .today: "Сегодня", .yesterday: "Вчера", .last3Days: "Последние 3 дня",
        .last7Days: "Последние 7 дней", .last30Days: "Последние 30 дней",
    ]

    var exportPeriod: DiaryExportPeriod {
        switch self {
        case .today: .today
        case .yesterday: .yesterday
        case .last3Days: .last3Days
        case .last7Days: .last7Days
        case .last30Days: .last30Days
        }
    }
}

struct DiaryExportShortcutProfile: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Профиль выгрузки"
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
        guard let entry = try await service.shortcutProfiles().first(where: { $0.profile.id == profileID }) else {
            throw DiaryAutoExportError.profileChanged
        }
        let attempt = try await service.send(
            for: entry.binding, profileID: profileID, period: period, expectedRevision: entry.profile.revision,
            source: .shortcut
        )
        if let failure = attempt.failure {
            throw failure
        }
    }
}
