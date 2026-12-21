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

    var searchTerms: [String] {
        aliases ?? []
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
        drugs.map { HealthValueItem(value: $0.name, detail: $0.manufacturer, searchTerms: $0.searchTerms) }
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

/// One canonical product entry merged from the general vaccine catalog and the optional-course
/// catalog. The general catalog supplies the richer reference data; optional-course products not
/// already listed there are added with their verified direction, aliases and source link.
struct HealthVaccineReferenceDrug: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let aliases: [String]
    /// Display composition from the verified catalogs.
    let infections: [String]
    /// Infection names used only for matching plan items (includes the general infection phrase).
    let matchingInfections: [String]
    let manufacturer: String?
    let sourceURL: String?
    let optionalProductID: String?

    var allNames: [String] {
        [name] + aliases
    }

    var valueItem: HealthValueItem {
        HealthValueItem(value: name, detail: manufacturer, searchTerms: aliases)
    }

    func matches(query: String) -> Bool {
        valueItem.matches(query)
    }
}

/// Unified read-only view over both bundled vaccine references. It never changes medical rules or
/// course scheduling; it only prevents duplicate or conflicting product presentations and search.
enum HealthVaccineReference {
    static let drugs: [HealthVaccineReferenceDrug] = {
        var result: [HealthVaccineReferenceDrug] = []
        var claimedNames = Set<String>()

        if let catalog = HealthVaccineCatalog.russian {
            for drug in catalog.drugs {
                let key = normalizedName(drug.name)
                guard claimedNames.insert(key).inserted else { continue }
                result.append(HealthVaccineReferenceDrug(
                    id: drug.id, name: drug.name, aliases: drug.aliases ?? [],
                    infections: drug.infections, matchingInfections: drug.infections,
                    manufacturer: drug.manufacturer, sourceURL: nil, optionalProductID: nil
                ))
            }
        }

        if let optional = HealthOptionalVaccineCatalog.russian {
            for product in optional.products {
                let names = [product.title] + optional.aliases(for: product)
                let keys = names.map(normalizedName)
                guard keys.allSatisfy({ !claimedNames.contains($0) }) else { continue }
                claimedNames.formUnion(keys)
                result.append(HealthVaccineReferenceDrug(
                    id: product.id, name: product.title, aliases: optional.aliases(for: product),
                    infections: [product.direction.title],
                    matchingInfections: [product.direction.title, product.direction.referenceInfection],
                    manufacturer: nil, sourceURL: product.source, optionalProductID: product.id
                ))
            }
        }

        return result
    }()

    static func drug(named value: String?) -> HealthVaccineReferenceDrug? {
        guard let value, let key = folded(value) else { return nil }
        return drugs.first { entry in
            entry.allNames.contains { folded($0) == key }
        }
    }

    static func drugs(matchingInfections infections: [String]) -> [HealthVaccineReferenceDrug] {
        let keys = Set(infections.compactMap { folded($0) })
        guard !keys.isEmpty else { return [] }

        return drugs.filter { entry in
            entry.matchingInfections.contains { key in
                folded(key).map(keys.contains) ?? false
            }
        }
    }

    /// Infections of the selection that the verified drug composition does not cover. This only
    /// feeds a non-blocking warning: the drug choice stays a manual medical decision, and saving
    /// the record remains available. Unknown drugs and empty selections never warn.
    static func uncoveredInfections(_ infections: [String], ofDrug value: String?) -> [String] {
        guard let drug = drug(named: value) else { return [] }
        let covered = Set(drug.matchingInfections.map(HealthValueItem.inputKey(for:)))
        guard !covered.isEmpty else { return [] }
        var seen = Set<String>()

        return infections.filter {
            let key = HealthValueItem.inputKey(for: $0)
            return seen.insert(key).inserted && !covered.contains(key)
        }
    }

    static func productTitle(forOptionalDoseProductID id: String) -> String? {
        HealthOptionalVaccineCatalog.russian?.product(id: id)?.title
            ?? drugs.first { $0.optionalProductID == id }?.name
    }

    static func normalizedName(_ value: String) -> String {
        folded(value) ?? ""
    }

    private static func folded(_ value: String) -> String? {
        let text = value.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                 locale: Locale(identifier: "ru_RU"))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
