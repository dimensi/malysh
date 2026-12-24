import Foundation
import Observation
import StoreKit
import SwiftUI
import UIKit

enum AppReviewEnvironment: String, CaseIterable, Hashable, Sendable {
    case debug
    case appStore
    case testFlight

    var allowsReview: Bool {
        self != .testFlight
    }

    /// A TestFlight install carries a sandbox receipt while an App Store install
    /// carries the production receipt. An iOS sandbox receipt can be absent until
    /// the first purchase, so a missing receipt is also treated as TestFlight.
    static func environment(forReceiptURL url: URL?) -> Self {
        guard let url else { return .testFlight }
        return url.lastPathComponent == "sandboxReceipt" ? .testFlight : .appStore
    }

    static var running: Self {
        #if DEBUG
            .debug
        #else
            environment(forReceiptURL: Bundle.main.appStoreReceiptURL)
        #endif
    }
}

enum AppReviewBlockReason: Hashable, Sendable {
    case testFlight
    case firstLaunchUnknown
    case firstLaunchTooRecent
    case notEnoughCreatedEntries
    case lastAttemptCooldown
    case currentVersionAttempted
    case marketingVersionUnknown
    case outsideReviewHours
    case activeTimers
    case appNotActive
    case systemPresentation

    var message: String {
        switch self {
        case .testFlight:
            String(localized: "В TestFlight механизм оценки отключён.")
        case .firstLaunchUnknown:
            String(localized: "Дата первого запуска неизвестна.")
        case .firstLaunchTooRecent:
            String(localized: "С первого запуска прошло меньше 7 дней.")
        case .notEnoughCreatedEntries:
            String(localized: "Создано меньше 30 записей.")
        case .lastAttemptCooldown:
            String(localized: "С последней попытки прошло меньше 120 дней.")
        case .currentVersionAttempted:
            String(localized: "В этой версии запрос уже выполнялся.")
        case .marketingVersionUnknown:
            String(localized: "Не удалось определить маркетинговую версию приложения.")
        case .outsideReviewHours:
            String(localized: "Сейчас не время для запроса: он доступен с 10:00 до 21:00.")
        case .activeTimers:
            String(localized: "Идёт активный таймер.")
        case .appNotActive:
            String(localized: "Приложение не на переднем плане.")
        case .systemPresentation:
            String(localized: "Открыт экран, диалог или системное окно.")
        }
    }
}

@MainActor @Observable
final class AppReview {
    static let writeReviewURL = URL(string: "https://apps.apple.com/app/id6830627364?action=write-review")!
    static let minimumDaysSinceFirstLaunch = 7
    static let minimumCreatedEntries = 30
    static let minimumDaysSinceLastAttempt = 120
    static let earliestRequestHour = 10
    static let latestRequestHour = 21
    static let automaticRequestDelay: Duration = .seconds(2.5)
    private static let day: TimeInterval = 24 * 60 * 60

    static let firstLaunchDateKey = "appReview.firstLaunchDate"
    static let createdEntryCountKey = "appReview.createdEntryCount"
    static let lastAttemptDateKey = "appReview.lastAttemptDate"
    static let lastAttemptVersionKey = "appReview.lastAttemptVersion"
    static let debugEnvironmentKey = "debug.appReview.environment"

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let marketingVersion: () -> String?
    @ObservationIgnored private let requestDelay: Duration
    @ObservationIgnored private var requestReviewAction: (() -> Void)?
    @ObservationIgnored private var scheduledTask: Task<Void, Never>?
    @ObservationIgnored var hasActiveTimers: () -> Bool = { false }

    private(set) var environment: AppReviewEnvironment
    private(set) var firstLaunchDate: Date?
    private(set) var createdEntryCount: Int
    private(set) var lastAttemptDate: Date?
    private(set) var lastAttemptVersion: String?
    private(set) var scheduledRequestID: UUID?
    private(set) var isAppActive = false
    private(set) var hasReviewBlockingPresentation = false
    let installedEnvironment: AppReviewEnvironment

    init(
        defaults: UserDefaults? = .standard,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping () -> Date = Date.init,
        marketingVersion: @escaping () -> String? = {
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        },
        environment: AppReviewEnvironment? = nil,
        firstLaunchEvidence: Date? = nil,
        requestDelay: Duration = AppReview.automaticRequestDelay
    ) {
        self.defaults = defaults
        self.calendar = calendar
        self.now = now
        self.marketingVersion = marketingVersion
        self.requestDelay = requestDelay

        #if DEBUG
            if let environment {
                self.environment = environment
            } else if let raw = defaults?.string(forKey: Self.debugEnvironmentKey),
                      let saved = AppReviewEnvironment(rawValue: raw)
            {
                self.environment = saved
            } else {
                self.environment = .debug
            }
            installedEnvironment = environment ?? .debug
        #else
            let installed = environment ?? .running
            installedEnvironment = installed
            if installed == .testFlight, let raw = defaults?.string(forKey: Self.debugEnvironmentKey),
               let saved = AppReviewEnvironment(rawValue: raw)
            {
                self.environment = saved
            } else {
                self.environment = installed
            }
        #endif

        let savedFirstLaunch = defaults?.object(forKey: Self.firstLaunchDateKey) as? Date
        firstLaunchDate = savedFirstLaunch
        createdEntryCount = max(0, defaults?.integer(forKey: Self.createdEntryCountKey) ?? 0)
        lastAttemptDate = defaults?.object(forKey: Self.lastAttemptDateKey) as? Date
        lastAttemptVersion = defaults?.string(forKey: Self.lastAttemptVersionKey)

        if self.environment.allowsReview, savedFirstLaunch == nil {
            let observed = min(firstLaunchEvidence ?? now(), now())
            firstLaunchDate = observed
            defaults?.set(observed, forKey: Self.firstLaunchDateKey)
        }
    }

    var currentMarketingVersion: String? {
        marketingVersion()
    }

    /// TestFlight installs can open the review diagnostics page to preview the
    /// App Store flow. App Store installs never see it.
    var allowsReviewTestingTools: Bool {
        #if DEBUG
            true
        #else
            Self.allowsReviewTestingTools(for: installedEnvironment)
        #endif
    }

    static func allowsReviewTestingTools(for distribution: AppReviewEnvironment) -> Bool {
        distribution == .testFlight
    }

    var isTestFlightDistribution: Bool {
        installedEnvironment == .testFlight
    }

    func setRequestReviewAction(_ action: (() -> Void)?) {
        requestReviewAction = action
    }

    func setAppActive(_ active: Bool) {
        isAppActive = active
        if !active {
            cancelScheduledRequest()
        }
    }

    /// Called only after the new record has been committed by the local user.
    func recordCreatedEntry() {
        guard environment.allowsReview else { return }
        createdEntryCount += 1
        defaults?.set(createdEntryCount, forKey: Self.createdEntryCountKey)
    }

    func noteSuccessfulUserAction() {
        guard environment.allowsReview, isAppActive else { return }
        scheduleAutomaticRequest()
    }

    func cancelScheduledRequest() {
        scheduledTask?.cancel()
        scheduledTask = nil
        scheduledRequestID = nil
    }

    func setReviewBlockingPresentation(_ isPresented: Bool) {
        hasReviewBlockingPresentation = isPresented
        if isPresented {
            cancelScheduledRequest()
        }
    }

    func blockReasons(
        now: Date,
        isAppActive: Bool,
        hasActiveTimers: Bool,
        hasSystemPresentation: Bool
    ) -> [AppReviewBlockReason] {
        guard environment.allowsReview else { return [.testFlight] }

        var reasons = firstLaunchBlockReasons(now: now)

        if createdEntryCount < Self.minimumCreatedEntries {
            reasons.append(.notEnoughCreatedEntries)
        }

        reasons.append(contentsOf: attemptBlockReasons(now: now))
        if marketingVersion() == nil {
            reasons.append(.marketingVersionUnknown)
        }
        if timeIsOutsideRequestWindow(now: now) {
            reasons.append(.outsideReviewHours)
        }
        if hasActiveTimers {
            reasons.append(.activeTimers)
        }
        if !isAppActive {
            reasons.append(.appNotActive)
        }
        if hasSystemPresentation || hasReviewBlockingPresentation {
            reasons.append(.systemPresentation)
        }
        return reasons
    }

    private func firstLaunchBlockReasons(now: Date) -> [AppReviewBlockReason] {
        guard let firstLaunchDate else { return [.firstLaunchUnknown] }
        let elapsed = now.timeIntervalSince(firstLaunchDate)
        return elapsed < Double(Self.minimumDaysSinceFirstLaunch) * Self.day ? [.firstLaunchTooRecent] : []
    }

    private func attemptBlockReasons(now: Date) -> [AppReviewBlockReason] {
        var reasons: [AppReviewBlockReason] = []
        if let lastAttemptDate,
           now.timeIntervalSince(lastAttemptDate) < Double(Self.minimumDaysSinceLastAttempt) * Self.day
        {
            reasons.append(.lastAttemptCooldown)
        }
        if let version = marketingVersion(), lastAttemptVersion == version {
            reasons.append(.currentVersionAttempted)
        }
        return reasons
    }

    private func timeIsOutsideRequestWindow(now: Date) -> Bool {
        let hour = calendar.component(.hour, from: now)
        return hour < Self.earliestRequestHour || hour >= Self.latestRequestHour
    }

    private func scheduleAutomaticRequest() {
        cancelScheduledRequest()
        let id = UUID()
        scheduledRequestID = id
        let delay = requestDelay
        scheduledTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.deliverScheduledRequest(id)
        }
    }

    private func deliverScheduledRequest(_ id: UUID) {
        guard scheduledRequestID == id else { return }
        scheduledRequestID = nil
        guard environment.allowsReview, let requestReviewAction else { return }

        let date = now()
        let reasons = blockReasons(
            now: date,
            isAppActive: isAppActive,
            hasActiveTimers: hasActiveTimers(),
            hasSystemPresentation: AppReviewPresentation.hasOpenSystemPresentation()
        )
        guard reasons.isEmpty, let version = marketingVersion() else { return }

        lastAttemptDate = date
        lastAttemptVersion = version
        defaults?.set(date, forKey: Self.lastAttemptDateKey)
        defaults?.set(version, forKey: Self.lastAttemptVersionKey)
        requestReviewAction()
    }

    func setDebugEnvironment(_ environment: AppReviewEnvironment) {
        guard allowsReviewTestingTools else { return }
        self.environment = environment
        if environment == .debug {
            if installedEnvironment == .testFlight {
                defaults?.set(environment.rawValue, forKey: Self.debugEnvironmentKey)
            } else {
                defaults?.removeObject(forKey: Self.debugEnvironmentKey)
            }
        } else {
            defaults?.set(environment.rawValue, forKey: Self.debugEnvironmentKey)
        }
        if !environment.allowsReview {
            cancelScheduledRequest()
        }
    }

    func resetForDebug() {
        guard allowsReviewTestingTools, environment.allowsReview else { return }
        cancelScheduledRequest()
        let date = now()
        firstLaunchDate = date
        createdEntryCount = 0
        lastAttemptDate = nil
        lastAttemptVersion = nil
        defaults?.set(date, forKey: Self.firstLaunchDateKey)
        defaults?.set(0, forKey: Self.createdEntryCountKey)
        defaults?.removeObject(forKey: Self.lastAttemptDateKey)
        defaults?.removeObject(forKey: Self.lastAttemptVersionKey)
    }

    @discardableResult
    func recordForcedAttempt(at date: Date = Date()) -> Bool {
        guard allowsReviewTestingTools, environment.allowsReview else { return false }
        cancelScheduledRequest()
        lastAttemptDate = date
        lastAttemptVersion = marketingVersion()
        defaults?.set(date, forKey: Self.lastAttemptDateKey)
        if let ver = lastAttemptVersion {
            defaults?.set(ver, forKey: Self.lastAttemptVersionKey)
        } else {
            defaults?.removeObject(forKey: Self.lastAttemptVersionKey)
        }
        return true
    }

    #if DEBUG
        func waitForScheduledRequest() async {
            await scheduledTask?.value
        }
    #endif
}

@MainActor
enum AppReviewPresentation {
    static func hasOpenSystemPresentation() -> Bool {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.rootViewController?.presentedViewController != nil {
                return true
            }
        }
        return false
    }
}

@MainActor
struct AppReviewPromptHost: ViewModifier {
    let store: AppStore
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear {
                store.appReview.setRequestReviewAction { requestReview() }
                store.appReview.setAppActive(scenePhase == .active)
            }
            .onDisappear {
                store.appReview.setRequestReviewAction(nil)
                store.appReview.setAppActive(false)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                store.appReview.setAppActive(phase == .active)
            }
    }
}
