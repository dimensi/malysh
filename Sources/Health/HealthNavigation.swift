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
}
