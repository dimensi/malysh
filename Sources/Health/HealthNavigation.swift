import SwiftUI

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

struct HealthLink: Equatable {
    let babyID: UUID
    let route: HealthRoute?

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

enum HealthTodayEditor {
    case book(HealthPlanItem)
    case reschedule(HealthRecord)
    case outcome(HealthRecord, MedicalVisit)
}

extension EnvironmentValues {
    /// Health editors keep this true until their draft is saved or dismissed.
    @Entry var healthDraftPresented: Binding<Bool> = .constant(false)
}
