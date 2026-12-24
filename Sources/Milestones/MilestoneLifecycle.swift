import Foundation
import Observation
import OSLog

enum MilestoneFeature {
    #if DEBUG
        static let isEnabled: Bool = {
            let process = ProcessInfo.processInfo
            let arguments = process.arguments
            let enabled = arguments.contains("--enable-milestones")
            guard Bundle.main.bundleIdentifier == "dev.dimensi.malysh.dev",
                  !arguments.contains("--ui-testing"),
                  !arguments.contains("--widget-testing"),
                  !arguments.contains("--end-widget-testing"),
                  !arguments.contains("--initialize-cloudkit-schema"),
                  NSClassFromString("XCTestCase") == nil,
                  process.environment["XCTestConfigurationFilePath"] == nil,
                  process.environment["MALYSH_STOREKIT_TESTS"] != "1"
            else { return enabled }

            let defaults = UserDefaults.standard
            // Widget intents can relaunch the isolated test session without its original arguments.
            guard !defaults.bool(forKey: "debug.widgetTestingSession") else { return enabled }
            let key = "debug.milestonesEnabled"
            if arguments.contains("--disable-milestones") {
                defaults.removeObject(forKey: key)
                return false
            }
            if enabled {
                defaults.set(true, forKey: key)
                return true
            }
            return defaults.bool(forKey: key)
        }()
    #else
        static let isEnabled = true
    #endif
}

enum MilestoneRefreshReason: Sendable {
    case bootstrap, foreground, calendar, selection, profile, diary, access, remote
}

@MainActor
@Observable
final class MilestoneLifecycle {
    struct Scope: Equatable {
        let babyID: UUID
        let generation: UUID
        let viewer: MilestoneViewerID?
        let profile: Profile
    }

    struct Profile: Equatable {
        let name: String
        let birthConfirmed: Bool
        let birthDate: Date
        let birthDay: CivilDay?
        let timeZoneIdentifier: String?

        init(_ baby: Baby) {
            name = baby.name
            birthConfirmed = baby.birthDateConfirmed
            birthDate = baby.birthDate
            birthDay = baby.birthDay
            timeZoneIdentifier = baby.birthTimeZoneIdentifier
        }
    }

    private(set) var scope: Scope?
    private(set) var snapshots: [MilestoneSnapshot] = []
    private(set) var loaded = false
    private(set) var generatedDay: CivilDay?
    private(set) var today: MilestoneSnapshot?
    private var dismissed: Set<MilestoneID> = []
    @ObservationIgnored var notificationViewer: MilestoneViewerID?
    @ObservationIgnored private var requests: Set<MilestoneRefreshReason> = []
    @ObservationIgnored private var processing: Set<MilestoneRefreshReason> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var manual: Task<MilestoneSnapshot, Error>?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored let repository: (any MilestoneRepository)?
    @ObservationIgnored private let personal: (any MilestonePersonalStoring)?

    private static let log = Logger(subsystem: "dev.dimensi.malysh", category: "Milestones")

    init(repository: (any MilestoneRepository)?, personal: (any MilestonePersonalStoring)?) {
        self.repository = repository
        self.personal = personal
    }

    static func production(persistence: Persistence, repository: (any MilestoneRepository)?,
                           personal: (any MilestonePersonalStoring)?, testing: Bool,
                           reset: Bool) -> MilestoneLifecycle
    {
        let suite = "MilestoneUITesting"
        let defaults = testing ? UserDefaults(suiteName: suite)! : .standard
        if testing, reset {
            defaults.removePersistentDomain(forName: suite)
        }
        let lifecycle = MilestoneLifecycle(
            repository: repository ?? CoreDataMilestoneRepository(persistence: persistence),
            personal: personal ?? MilestonePersonalStore(defaults: defaults)
        )
        if let owner = defaults.string(forKey: MilestoneNotification.ownerKey) {
            lifecycle.notificationViewer = MilestoneViewerID(rawValue: owner)
        }
        return lifecycle
    }

    func setScope(_ next: Scope?) {
        guard scope != next else { return }
        if scope?.viewer != next?.viewer {
            dismissed.removeAll()
        }
        invalidate()
        scope = next
    }

    private func invalidate() {
        revision = UUID()
        worker?.cancel()
        manual?.cancel()
        manual = nil
        requests.removeAll()
        processing.removeAll()
        snapshots = []
        today = nil
        loaded = false
        generatedDay = nil
    }

    func suspend() async {
        setScope(nil)
        await repository?.waitForPendingOperations()
    }

    func schedule(_ reason: MilestoneRefreshReason, store: AppStore) {
        setScope(store.milestoneScope)
        guard scope != nil, repository != nil else { return }
        requests.insert(reason)
        updateToday()
        startWorker(store: store)
    }

    private func startWorker(store: AppStore) {
        guard worker == nil, !requests.isEmpty, manual == nil, scope == store.milestoneScope else { return }
        worker = Task { [weak self, weak store] in
            // Coalesce adjacent writes without adding repository work to their critical path.
            try? await Task.sleep(for: .milliseconds(150))
            while !Task.isCancelled {
                guard let self, let store, !requests.isEmpty, manual == nil,
                      let scope, scope == store.milestoneScope, let repository else { break }
                let reasons = requests
                requests.removeAll()
                processing = reasons
                let token = revision
                do {
                    if !loaded || reasons.contains(.remote) {
                        let fetched = try await repository.fetch(babyID: scope.babyID, generation: scope.generation)
                        try validate(token, scope: scope, store: store)
                        snapshots = fetched
                        updateToday()
                    }
                    if !loaded || !reasons.subtracting([.remote, .access]).isEmpty {
                        let asOf = Date()
                        let day = CivilDay(date: asOf, timeZone: .current)
                        let result = try await repository.generate(babyID: scope.babyID, generation: scope.generation,
                                                                   asOf: asOf)
                        try validate(token, scope: scope, store: store)
                        snapshots = result
                        generatedDay = day
                    }
                    loaded = true
                    updateToday()
                } catch is CancellationError {
                    break
                } catch {
                    Self.log.error("Milestone synchronization failed: \(String(describing: error), privacy: .private)")
                }
            }
            guard let self else { return }
            processing.removeAll()
            worker = nil
            if let store {
                startWorker(store: store)
            }
        }
    }

    func refresh(_ id: MilestoneID, store: AppStore) async throws {
        guard let repository, let scope, scope.babyID == id.babyID, scope == store.milestoneScope, manual == nil
        else { throw MilestoneLifecycleError.unavailable }
        requests.formUnion(processing)
        worker?.cancel()
        let token = revision
        let task = Task {
            try await repository.refresh(id: id, generation: scope.generation, asOf: Date())
        }
        manual = task
        defer {
            if revision == token {
                manual = nil
                startWorker(store: store)
            }
        }
        let snapshot = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try validate(token, scope: scope, store: store)
        snapshots.removeAll { $0.id == id }
        snapshots.append(snapshot)
        snapshots.sort { Self.order($0.id.kind) < Self.order($1.id.kind) }
        updateToday()
    }

    private func validate(_ token: UUID, scope: Scope, store: AppStore) throws {
        try Task.checkCancellation()
        guard token == revision, scope == store.milestoneScope else { throw CancellationError() }
    }

    func viewed(_ id: MilestoneID, at date: Date) {
        guard let viewer = scope?.viewer else { return }
        personal?.markViewed(id, viewer: viewer, at: date)
        dismissed.insert(id)
        updateToday(at: date)
    }

    func dismiss(_ id: MilestoneID) {
        dismissed.insert(id)
        updateToday()
    }

    func isViewed(_ id: MilestoneID, viewer: MilestoneViewerID) -> Bool {
        personal?.state(for: id, viewer: viewer).viewedAt != nil
    }

    func offered(_ id: MilestoneID, viewer: MilestoneViewerID) {
        personal?.markNotificationOffered(id, viewer: viewer, at: Date())
    }

    private func updateToday(at date: Date = Date()) {
        guard let viewer = scope?.viewer else {
            today = nil
            return
        }
        let day = CivilDay(date: date, timeZone: .current)
        today = snapshots.filter {
            $0.payload.window.period.endDayExclusive == day && !dismissed.contains($0.id)
                && !isViewed($0.id, viewer: viewer)
        }.max {
            let lhs = $0.payload.window.period.endExclusive
            let rhs = $1.payload.window.period.endExclusive

            return lhs == rhs ? Self.order($0.id.kind) < Self.order($1.id.kind) : lhs < rhs
        }
    }

    private static func order(_ kind: MilestoneKind) -> Int {
        MilestoneKind.allCases.firstIndex(of: kind)!
    }

    deinit {
        worker?.cancel()
        manual?.cancel()
    }
}

enum MilestoneLifecycleError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        String(localized: "Достижение недоступно в этом дневнике.")
    }
}
