import AppIntents
import Foundation

@MainActor
enum CareShortcutAccess {
    enum Failure: LocalizedError, CustomLocalizedStringResourceConvertible {
        case locked, diaryUnavailable, setupRequired

        var errorDescription: String? {
            String(localized: localizedStringResource)
        }

        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .locked:
                "Для команд нужен Малыш Про. Откройте „Настройки“ → „Команды Siri“ в приложении „Малыш“."
            case .diaryUnavailable:
                "Дневник недоступен. Откройте приложение «Малыш» и выберите доступный дневник."
            case .setupRequired:
                "Сначала откройте приложение «Малыш» и настройте дневник, затем подключите Малыш Про."
            }
        }
    }

    #if DEBUG
        @TaskLocal static var testAccess: Bool?
    #endif

    private static var accessOverride: Bool? {
        #if DEBUG
            NSClassFromString("XCTestCase") != nil ? testAccess : nil
        #else
            nil
        #endif
    }

    static var isAllowed: Bool {
        accessOverride ?? MalyshPro.shared.access.allowsAutomation
    }

    static func require(writing: Bool = false) async throws -> CareActivityRuntime {
        try Task.checkCancellation()
        let runtime = CareActivityRuntime.current
        let store = runtime.store
        let initialSelection: (id: UUID?, generation: UUID)? = store.ready
            ? (store.selectedID, store.persistence.generation) : nil

        let allowed = if let override = accessOverride {
            override
        } else {
            await MalyshPro.shared.refreshAccess().allowsAutomation
        }
        try Task.checkCancellation()
        guard allowed else { throw Failure.locked }

        await runtime.ensureReady(checkCloudAccount: false)
        try Task.checkCancellation()
        guard store.ready else { throw Failure.diaryUnavailable }
        let selection = initialSelection ?? (id: store.selectedID, generation: store.persistence.generation)
        try await store.refresh()
        try Task.checkCancellation()

        guard isAllowed else { throw Failure.locked }
        guard let babyID = selection.id,
              store.canUseCareShortcuts(for: babyID, generation: selection.generation, writing: writing)
        else { throw Failure.diaryUnavailable }

        return runtime
    }

    fileprivate static func open(_ destination: WidgetRoute.Destination) async throws -> some IntentResult {
        do {
            let runtime = try await require()
            try Task.checkCancellation()
            guard let babyID = runtime.store.selectedID else { throw Failure.diaryUnavailable }
            WidgetRouteInbox.shared.receive(WidgetRoute(destination, babyID: babyID))
        } catch Failure.locked {
            let runtime = CareActivityRuntime.current
            await runtime.ensureReady(checkCloudAccount: false)
            try Task.checkCancellation()
            guard runtime.store.launchState == .diary else {
                throw AppIntentError(wrapping: Failure.setupRequired)
            }
            MalyshPro.shared.showsShortcutPaywall = true
        } catch let error as Failure {
            throw AppIntentError(wrapping: error)
        }

        return .result()
    }
}

struct OpenFeedingIntent: AppIntent {
    static let title: LocalizedStringResource = "Открыть кормление"
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        try await CareShortcutAccess.open(.breast)
    }
}

struct OpenDiaperIntent: AppIntent {
    static let title: LocalizedStringResource = "Открыть подгузник"
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        try await CareShortcutAccess.open(.diaper)
    }
}

struct OpenSleepIntent: AppIntent {
    static let title: LocalizedStringResource = "Открыть сон"
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        try await CareShortcutAccess.open(.sleep)
    }
}

struct OpenHistoryIntent: AppIntent {
    static let title: LocalizedStringResource = "Открыть историю"
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        try await CareShortcutAccess.open(.history)
    }
}
