import AppIntents
import Foundation

enum CareShortcutBreastSide: String, AppEnum {
    case left, right

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Грудь"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .left: "Левая", .right: "Правая",
    ]
}

struct StartBreastIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Начать кормление грудью"
    static let description = IntentDescription("Запускает таймер кормления указанной грудью в выбранном дневнике.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let isDiscoverable = true

    @Parameter(title: "Грудь") var side: CareShortcutBreastSide

    init() {}

    init(side: CareShortcutBreastSide) {
        self.side = side
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let runtime = try await CareShortcutAccess.require(writing: true)
        try await CareShortcutActions(runtime: runtime).record(side == .left ? .startBreastLeft : .startBreastRight)
        return .result()
    }
}

struct SwitchBreastIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Переключить грудь"
    static let description = IntentDescription("Переключает грудь во время кормления в выбранном дневнике.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let isDiscoverable = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let runtime = try await CareShortcutAccess.require(writing: true)
        try await CareShortcutActions(runtime: runtime).switchBreast()
        return .result()
    }
}

struct FinishBreastIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Завершить кормление грудью"
    static let description = IntentDescription("Завершает активный таймер кормления грудью в выбранном дневнике.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let isDiscoverable = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let runtime = try await CareShortcutAccess.require(writing: true)
        try await CareShortcutActions(runtime: runtime).finish(.breast)
        return .result()
    }
}

struct StartSleepIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Начать сон"
    static let description = IntentDescription("Запускает таймер сна в выбранном дневнике.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let isDiscoverable = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let runtime = try await CareShortcutAccess.require(writing: true)
        try await CareShortcutActions(runtime: runtime).record(.startSleep)
        return .result()
    }
}

struct FinishSleepIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Завершить сон"
    static let description = IntentDescription("Завершает активный таймер сна в выбранном дневнике.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let isDiscoverable = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let runtime = try await CareShortcutAccess.require(writing: true)
        try await CareShortcutActions(runtime: runtime).finish(.sleep)
        return .result()
    }
}

struct WetDiaperIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Записать мокрый подгузник"
    static let description = IntentDescription("Записывает смену мокрого подгузника в выбранном дневнике.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let isDiscoverable = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let runtime = try await CareShortcutAccess.require(writing: true)
        try await CareShortcutActions(runtime: runtime).record(.wetDiaper)
        return .result()
    }
}

struct RecordBottleIntent: AppIntent {
    static let title: LocalizedStringResource = "Записать бутылочку"
    static let description = IntentDescription(
        "Записывает кормление из бутылочки с указанным объёмом в выбранном дневнике."
    )
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let isDiscoverable = true

    @Parameter(title: "Объём, мл") var volumeML: Int

    init() {}

    init(volumeML: Int) {
        self.volumeML = volumeML
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let runtime = try await CareShortcutAccess.require(writing: true)
        try await CareShortcutActions(runtime: runtime).recordBottle(volumeML: volumeML)
        return .result()
    }
}

enum CareShortcutActionError: LocalizedError, CustomLocalizedStringResourceConvertible {
    case timerAlreadyActive, noActiveTimer, conflictingTimers, timerChanged, pendingPartnerTimer, invalidVolume

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .timerAlreadyActive: "В выбранном дневнике уже есть активный таймер этого типа."
        case .noActiveTimer: "В выбранном дневнике нет активного таймера этого типа."
        case .conflictingTimers: "В выбранном дневнике несколько активных таймеров этого типа. Выберите запись в «Малыше»."
        case .timerChanged: "Таймер изменился. Проверьте запись в «Малыше»."
        case .pendingPartnerTimer: "Таймер партнёра ещё синхронизируется. Дождитесь его появления в дневнике."
        case .invalidVolume: "Объём должен быть от 1 до 2000 мл."
        }
    }

    var errorDescription: String? {
        String(localized: localizedStringResource)
    }
}

@MainActor
struct CareShortcutActions {
    let runtime: CareActivityRuntime

    func record(_ action: WidgetCareAction) async throws {
        try await mutate { store, babyID in
            let timerKind: EventKind? = switch action {
            case .startBreastLeft, .startBreastRight: .breast
            case .startSleep: .sleep
            case .wetDiaper, .dirtyDiaper: nil
            }
            if let timerKind, !activeTimers(timerKind, babyID: babyID).isEmpty {
                throw AppIntentError(wrapping: CareShortcutActionError.timerAlreadyActive)
            }

            let commandID = UUID()
            if action == .startSleep, try await store.verifySharedSleepStartMode(babyID: babyID) {
                guard let generation = store.sharedSleepGeneration(babyID: babyID) else {
                    throw SharedSleepError.unavailable
                }
                let event = CareEvent(id: commandID, babyID: babyID, kind: .sleep, start: .now)
                try await store.submitSharedSleep(.init(id: commandID, babyID: babyID, eventID: event.id,
                                                        expectedRevision: nil, action: .start(event),
                                                        expectedGeneration: generation))
                return
            }
            try store.recordWidgetAction(action, babyID: babyID, commandID: commandID)
            // The widget path acknowledges duplicate starts without inserting a row.
            if timerKind != nil, try store.persistence.event(id: commandID, babyID: babyID) == nil {
                throw AppIntentError(wrapping: CareShortcutActionError.timerAlreadyActive)
            }
        }
    }

    func switchBreast() async throws {
        try await mutate { store, babyID in
            let event = try activeTimer(.breast, babyID: babyID)
            let side: BreastSide = event.side == .left ? .right : .left
            try store.switchSide(eventID: event.id, babyID: babyID, to: side)
        }
    }

    func finish(_ kind: EventKind) async throws {
        try await mutate { store, babyID in
            if kind == .sleep, try await store.verifySharedSleepStartMode(babyID: babyID) {
                try await store.refreshSharedSleep(for: babyID)
            }
            let event = try activeTimer(kind, babyID: babyID)
            if kind == .sleep, store.isSharedSleepEvent(event.id, babyID: babyID) {
                try await store.submitSharedSleep(.init(id: UUID(), babyID: babyID, eventID: event.id,
                                                        expectedRevision: event.sleepSession?.revision,
                                                        action: .finish(.now)))
            } else {
                try store.finish(eventID: event.id, babyID: babyID)
            }
        }
    }

    func recordBottle(volumeML: Int) async throws {
        try await mutate { store, babyID in
            let event = CareEvent(babyID: babyID, kind: .bottle, start: Date(), volumeML: volumeML)
            do {
                try store.save(event)
            } catch EventValidationError.invalidVolume {
                throw AppIntentError(wrapping: CareShortcutActionError.invalidVolume)
            }
            store.publishOutputsNow()
        }
    }

    private func mutate(_ mutation: @MainActor (AppStore, UUID) async throws -> Void) async throws {
        let store = runtime.store
        let generation = store.persistence.generation
        guard let babyID = store.baby?.id else {
            throw AppIntentError(wrapping: CareShortcutAccess.Failure.diaryUnavailable)
        }
        try await runtime.performShortcutMutation {
            try Task.checkCancellation()
            guard CareShortcutAccess.isAllowed else {
                throw AppIntentError(wrapping: CareShortcutAccess.Failure.locked)
            }
            guard store.canUseCareShortcuts(for: babyID, generation: generation, writing: true) else {
                throw AppIntentError(wrapping: CareShortcutAccess.Failure.diaryUnavailable)
            }
            try await mutation(store, babyID)
        }
    }

    private func activeTimers(_ kind: EventKind, babyID: UUID) -> [CareEvent] {
        // The refreshed payload projection also sees timers hidden by stale SQL scalars.
        runtime.store.activeEvents.values.filter {
            $0.babyID == babyID && $0.kind == kind
        }
    }

    private func activeTimer(_ kind: EventKind, babyID: UUID) throws -> CareEvent {
        let events = activeTimers(kind, babyID: babyID)
        guard let projected = events.first else {
            if runtime.hasActivePartnerTimer(babyID: babyID, kind: kind) {
                throw AppIntentError(wrapping: CareShortcutActionError.pendingPartnerTimer)
            }
            throw AppIntentError(wrapping: CareShortcutActionError.noActiveTimer)
        }
        guard events.count == 1 else {
            throw AppIntentError(wrapping: CareShortcutActionError.conflictingTimers)
        }
        let store = runtime.store
        if kind == .sleep, store.isSharedSleepEvent(projected.id, babyID: babyID) {
            return projected
        }
        guard let event = try store.persistence.event(id: projected.id, babyID: babyID) else {
            let failure: CareShortcutActionError = store.isPendingPartnerEvent(projected.id)
                ? .pendingPartnerTimer : .timerChanged
            throw AppIntentError(wrapping: failure)
        }
        guard event.kind == kind, event.end == nil else {
            throw AppIntentError(wrapping: CareShortcutActionError.timerChanged)
        }
        return event
    }
}
