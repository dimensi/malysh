import Foundation

struct HealthVaccineSource: Decodable, Sendable {
    let id: String
    let title: String
    let url: String
    let version: String?
    let checked: String?
}

struct HealthVaccineDrug: Decodable, Sendable {
    let id: String
    let name: String
    let aliases: [String]?
    let infections: [String]
    let manufacturer: String?
    let source: String?
    let note: String?

    var allNames: [String] {
        [name] + (aliases ?? [])
    }
}

struct HealthVaccineExtraInfection: Decodable, Sendable {
    let name: String
    let source: String?
    let note: String?
}

/// Offline reference of registered Russian vaccine names with infections and manufacturers.
/// It is a non-exhaustive suggestion list: free input always stays available and choosing a
/// preparation is a medical decision, not something the app recommends.
struct HealthVaccineCatalog: Decodable, Sendable {
    let schemaVersion: Int
    let checked: String
    let sources: [HealthVaccineSource]
    let drugs: [HealthVaccineDrug]
    let infections: [String]
    let extraInfections: [HealthVaccineExtraInfection]
    let stages: [String]
    let doseUnits: [String]
    let limitations: String?

    /// Loads the bundled Russian catalog once; `nil` when the resource is missing or malformed.
    static let russian: HealthVaccineCatalog? = {
        guard let url = Bundle.main.url(forResource: "vaccine-catalog-ru", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }

        return try? JSONDecoder().decode(HealthVaccineCatalog.self, from: data)
    }()

    var knownDrugNames: [String] {
        drugs.map(\.name)
    }

    /// Calendar infections plus epidemic-indication infections from the same sources.
    var infectionNames: [String] {
        infections + extraInfections.map(\.name)
    }

    var drugItems: [HealthValueItem] {
        drugs.map { HealthValueItem(value: $0.name, detail: $0.manufacturer) }
    }

    /// Finds a drug by name or alias, ignoring case and diacritics.
    func drug(named value: String) -> HealthVaccineDrug? {
        let query = Self.identityFold(value)
        guard !query.isEmpty else { return nil }

        return drugs.first { drug in drug.allNames.contains { Self.identityFold($0) == query } }
    }

    func infections(forDrug value: String) -> [String] {
        drug(named: value)?.infections ?? []
    }

    private static func identityFold(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "ru_RU"))
    }
}
