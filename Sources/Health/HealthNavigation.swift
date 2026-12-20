import SwiftUI

let healthOnboardingCompletedKey = "health.onboardingCompleted"

struct HealthEntryCover: View {
    let pro: MalyshPro
    let store: AppStore
    @Binding var showsOnboarding: Bool
    let onFinish: () -> Void
    let onClose: () -> Void

    var body: some View {
        if showsOnboarding {
            HealthOnboardingView(unlocked: store.healthProAccess.allowsHealth, onFinish: onFinish, onClose: onClose)
        } else {
            NavigationStack { MalyshProPaywall(pro: pro, isPresentedModally: true) }
        }
    }
}

enum HealthRoute: Hashable {
    case visit(UUID)
    case fact(UUID)
    case plan(String)

    fileprivate func matches(_ record: HealthRecord) -> Bool {
        switch (self, record.body) {
        case let (.visit(id), .visit):
            record.id == id
        case let (.fact(id), .fact(fact)):
            record.id == id && fact.kind == .vaccine
        default:
            false
        }
    }
}

struct HealthDetailLink<Label: View>: View {
    let store: HealthStore
    let baby: Baby
    let route: HealthRoute
    let path: Set<HealthRoute>
    @ViewBuilder let label: () -> Label

    var body: some View {
        if path.contains(route) {
            label()
        } else {
            NavigationLink(
                destination: HealthDestinationView(store: store, baby: baby, route: route, ancestors: path),
                label: label
            )
        }
    }
}

struct HealthLink: Equatable {
    let babyID: UUID
    let route: HealthRoute?

    static func visitURL(babyID: UUID, visitID: UUID) -> URL {
        let path = "/visits/\(visitID.uuidString)"

        return URL(string: "\(AppConfiguration.widgetURLScheme)://health\(path)?baby=\(babyID.uuidString)")!
    }

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == AppConfiguration.widgetURLScheme, parts.host == "health",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let query = parts.queryItems, query.count == 1, query[0].name == "baby",
              let value = query[0].value, let babyID = UUID(uuidString: value) else { return nil }

        switch parts.path {
        case "", "/":
            route = nil
        default:
            let path = parts.path.split(separator: "/", omittingEmptySubsequences: false)
            guard path.count == 3, path[0].isEmpty,
                  let id = UUID(uuidString: String(path[2])) else { return nil }
            switch path[1] {
            case "visits": route = .visit(id)
            case "vaccinations": route = .fact(id)
            default: return nil
            }
        }
        self.babyID = babyID
    }

    func containsTarget(in records: [HealthRecord]) -> Bool {
        guard let route else { return true }
        return records.contains { $0.babyID == babyID && route.matches($0) }
    }
}

enum HealthLinkResolution: Equatable {
    case wait
    case paywall
    case unavailable
    case open(HealthRoute?)
}

struct HealthLinkContext: Equatable {
    var access: MalyshPro.Access
    var storeReady: Bool
    var hasBlockingPresentation: Bool
    var healthAccessPending: Bool
    var selectedBabyID: UUID?
    var healthBabyID: UUID?
    var healthReady: Bool
    var healthHasError: Bool
    var records: [HealthRecord]
}

/// Decides what a pending Health link may do without touching SwiftUI state.
/// `consume` also applies the pending-link lifecycle for terminal decisions.
enum HealthLinkResolver {
    static func resolve(_ link: HealthLink?, in context: HealthLinkContext) -> HealthLinkResolution {
        guard context.storeReady, !context.hasBlockingPresentation else { return .wait }
        if context.access == .checking {
            return .wait
        }
        guard let link else { return .wait }
        if !context.access.allowsHealth {
            return .paywall
        }
        guard link.babyID == context.selectedBabyID else { return .unavailable }
        guard !context.healthAccessPending else { return .wait }
        return target(of: link, in: context)
    }

    private static func target(of link: HealthLink, in context: HealthLinkContext) -> HealthLinkResolution {
        guard link.babyID == context.healthBabyID else { return .unavailable }
        guard let route = link.route else { return .open(nil) }
        guard context.healthReady || context.healthHasError else { return .wait }
        guard context.healthReady, link.containsTarget(in: context.records) else { return .unavailable }
        return .open(route)
    }

    @MainActor
    static func consume(_ inbox: WidgetRouteInbox, in context: HealthLinkContext) -> HealthLinkResolution {
        let resolution = resolve(inbox.pendingHealth, in: context)
        switch resolution {
        case .open, .unavailable:
            inbox.clearHealth()
        case .wait, .paywall:
            break
        }
        return resolution
    }
}

enum HealthProfileDestination: Hashable {
    case home
}

enum HealthHomeRoute: Hashable {
    case page(HealthHomePage)
    case facilities
}

enum HealthTodayEditor {
    case book(HealthPlanItem)
    case reschedule(HealthRecord)
    case outcome(HealthRecord, MedicalVisit)
}

extension EnvironmentValues {
    /// Health editors keep this true until their draft is saved or dismissed.
    @Entry var healthDraftPresented: Binding<Bool> = .constant(false)

    /// Stack of the currently open health form; helper screens push inside it instead of nested sheets.
    @Entry var healthFormRouter: HealthFormRouter?
}
