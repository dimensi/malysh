import AppIntents
import Foundation

private enum CareIntentFailure: Error, LocalizedError {
    case invalidParameters, appUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidParameters: "Не удалось найти запись для этого действия. Откройте приложение «Малыш»."
        case .appUnavailable: "Для изменения записи откройте приложение «Малыш»."
        }
    }
}

struct FinishCareActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Завершить таймер"
    static let openAppWhenRun = false
    static let isDiscoverable = false

    @Parameter(title: "Запись") var eventID: String
    @Parameter(title: "Ребёнок") var babyID: String
    @Parameter(title: "Версия сна") var sleepRevision: String?
    @Parameter(title: "Команда") var commandID: String?
    @Parameter(title: "Семейный дневник") var sharedSleepBinding: String?

    init() {}

    init(eventID: String, babyID: String, sleepRevision: UUID? = nil, commandID: UUID = UUID(),
         sharedSleepBinding: String? = nil)
    {
        self.eventID = eventID
        self.babyID = babyID
        self.sleepRevision = sleepRevision?.uuidString
        self.commandID = commandID.uuidString
        self.sharedSleepBinding = sharedSleepBinding
    }

    init(eventID: UUID, babyID: UUID, sleepRevision: UUID? = nil, commandID: UUID = UUID(),
         sharedSleepBinding: String? = nil)
    {
        self.init(eventID: eventID.uuidString, babyID: babyID.uuidString,
                  sleepRevision: sleepRevision, commandID: commandID, sharedSleepBinding: sharedSleepBinding)
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await performAction()
        return .result()
    }

    @MainActor
    private func performAction() async throws {
        guard let eventID = UUID(uuidString: eventID), let babyID = UUID(uuidString: babyID)
        else { throw CareIntentFailure.invalidParameters }
        #if MALYSH_WIDGET_EXTENSION
            throw CareIntentFailure.appUnavailable
        #else
            #if DEBUG
                try await WidgetCommandTiming.measure(action: "finish") {
                    try await CareActivityRuntime.current.finish(
                        eventID: eventID, babyID: babyID,
                        expectedSleepRevision: sleepRevision.flatMap(UUID.init(uuidString:)),
                        commandID: commandID.flatMap(UUID.init(uuidString:)), sharedSleepBinding: sharedSleepBinding
                    )
                }
            #else
                try await CareActivityRuntime.current.finish(
                    eventID: eventID, babyID: babyID,
                    expectedSleepRevision: sleepRevision.flatMap(UUID.init(uuidString:)),
                        commandID: commandID.flatMap(UUID.init(uuidString:)), sharedSleepBinding: sharedSleepBinding
                )
            #endif
        #endif
    }
}

struct SwitchCareSideIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Переключить грудь"
    static let openAppWhenRun = false
    static let isDiscoverable = false

    @Parameter(title: "Запись") var eventID: String
    @Parameter(title: "Ребёнок") var babyID: String
    @Parameter(title: "Сторона") var side: String

    init() {}

    init(eventID: String, babyID: String, side: String) {
        self.eventID = eventID
        self.babyID = babyID
        self.side = side
    }

    init(eventID: UUID, babyID: UUID, side: String) {
        self.eventID = eventID.uuidString
        self.babyID = babyID.uuidString
        self.side = side
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await performAction()
        return .result()
    }

    @MainActor
    private func performAction() async throws {
        guard let eventID = UUID(uuidString: eventID), let babyID = UUID(uuidString: babyID),
              let side = BreastSide(rawValue: side)
        else { throw CareIntentFailure.invalidParameters }
        #if MALYSH_WIDGET_EXTENSION
            throw CareIntentFailure.appUnavailable
        #else
            #if DEBUG
                try await WidgetCommandTiming.measure(action: "switchSide") {
                    try await CareActivityRuntime.current.switchSide(eventID: eventID, babyID: babyID, to: side)
                }
            #else
                try await CareActivityRuntime.current.switchSide(eventID: eventID, babyID: babyID, to: side)
            #endif
        #endif
    }
}

/// Sets the state shown by that card, never blindly toggles a later state.
struct SetSleepPauseActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Пауза сна"
    static let openAppWhenRun = false
    static let isDiscoverable = false

    @Parameter(title: "Запись") var eventID: String
    @Parameter(title: "Ребёнок") var babyID: String
    @Parameter(title: "Пауза") var paused: Bool
    @Parameter(title: "Версия") var revision: String
    @Parameter(title: "Команда") var commandID: String?
    @Parameter(title: "Семейный дневник") var sharedSleepBinding: String?

    init() {}

    init(eventID: UUID, babyID: UUID, paused: Bool, revision: UUID?, sharedSleepBinding: String? = nil) {
        self.eventID = eventID.uuidString
        self.babyID = babyID.uuidString
        self.paused = paused
        self.revision = revision?.uuidString ?? ""
        commandID = UUID().uuidString
        self.sharedSleepBinding = sharedSleepBinding
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let eventID = UUID(uuidString: eventID), let babyID = UUID(uuidString: babyID),
              revision.isEmpty || UUID(uuidString: revision) != nil
        else { throw CareIntentFailure.invalidParameters }
        #if MALYSH_WIDGET_EXTENSION
            throw CareIntentFailure.appUnavailable
        #else
            try await CareActivityRuntime.current.setSleepPaused(
                eventID: eventID, babyID: babyID, paused: paused, expectedRevision: UUID(uuidString: revision),
                commandID: commandID.flatMap(UUID.init(uuidString:)), sharedSleepBinding: sharedSleepBinding
            )
            return .result()
        #endif
    }
}
