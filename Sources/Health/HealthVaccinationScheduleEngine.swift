import Foundation

public enum HealthVaccineDirection: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case rotavirus, acwy, menB

    public var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .rotavirus: "Ротавирусная инфекция"
        case .acwy: "Менингококк ACWY"
        case .menB: "Менингококк B"
        }
    }

    var referenceInfection: String {
        switch self {
        case .rotavirus: "Ротавирусная инфекция"
        case .acwy, .menB: "Менингококковая инфекция"
        }
    }
}

public struct HealthVaccinationCourse: Codable, Sendable, Equatable {
    public var direction: HealthVaccineDirection
    public var enabled: Bool
    public var productID: String?
    public var plannedStart: CivilDay?
    public var variant: String?
    public var rulesVersion: Int

    public init(direction: HealthVaccineDirection, enabled: Bool = false, productID: String? = nil,
                plannedStart: CivilDay? = nil, variant: String? = nil, rulesVersion: Int = 1)
    {
        self.direction = direction
        self.enabled = enabled
        self.productID = productID
        self.plannedStart = plannedStart
        self.variant = variant
        self.rulesVersion = rulesVersion
    }
}

public struct HealthVaccineDose: Codable, Sendable, Equatable {
    public var direction: HealthVaccineDirection
    public var productID: String
    public var schemeID: String
    public var ordinal: Int
    public var rulesVersion: Int

    public init(
        direction: HealthVaccineDirection,
        productID: String,
        schemeID: String,
        ordinal: Int,
        rulesVersion: Int
    ) {
        self.direction = direction
        self.productID = productID
        self.schemeID = schemeID
        self.ordinal = ordinal
        self.rulesVersion = rulesVersion
    }
}

struct HealthOptionalVaccineCatalog: Decodable, Sendable {
    let schemaVersion: Int
    let country: String
    let products: [HealthVaccineProduct]

    static let russian: Self? = {
        guard let url = Bundle.main.url(forResource: "health-ru-optional-vaccines", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(Self.self, from: data)
        else { return nil }
        return catalog
    }()

    static let productAliases: [String: [String]] = [
        "rota-v-aid": ["Рота-В-Эйд", "Rota-V-Aid"], "rotateq": ["RotaTeq"],
        "menquadfi": ["MenQuadfi"], "menactra": ["Menactra"], "bexsero": ["Bexsero"],
        "nimenrix": ["Nimenrix"],
    ]

    func aliases(for product: HealthVaccineProduct) -> [String] {
        Self.productAliases[product.id] ?? []
    }

    func identifiesProduct(_ text: String?, in direction: HealthVaccineDirection) -> Bool {
        guard let text else { return false }
        func normalized(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "ru_RU"))
                .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
                .map(String.init).joined()
        }
        let key = normalized(text)
        guard !key.isEmpty else { return false }
        return products.contains { product in
            product.direction == direction
                && ([product.title, product.id] + aliases(for: product))
                .contains { normalized($0) == key }
        }
    }

    func product(id: String) -> HealthVaccineProduct? {
        guard schemaVersion == 1, country == "RU" else { return nil }
        let matches = products.filter { $0.id == id }
        return matches.count == 1 ? matches.first : nil
    }
}

struct HealthVaccineProduct: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let direction: HealthVaccineDirection
    let automatic: Bool
    let historical: Bool
    let source: String
    let checked: String
    let schemes: [Scheme]

    var hasValidSchemes: Bool {
        guard !schemes.isEmpty, Set(schemes.map(\.id)).count == schemes.count else { return false }
        return schemes.allSatisfy { scheme in
            !scheme.id.isEmpty && (1 ... 8).contains(scheme.doses.count)
                && scheme.firstMin.isPositive && (scheme.firstMaxExclusive?.isPositive ?? true)
                && scheme.doses.enumerated().allSatisfy { index, window in
                    (index == 0
                        ? window.minInterval == nil && window.maxInterval == nil
                        : window.minInterval?.isPositive == true && (window.maxInterval?.isPositive ?? true))
                        && (window.fromBirth?.isPositive ?? true)
                        && (window.beforeAge?.isPositive ?? true)
                        && (window.atMostAge?.isPositive ?? true)
                        && (window.beforeAge == nil || window.atMostAge == nil)
                }
        }
    }

    struct Offset: Decodable, Sendable {
        let months: Int?
        let days: Int?

        var isPositive: Bool {
            (0 ... 672).contains(months ?? 0) && (0 ... 366).contains(days ?? 0)
                && ((months ?? 0) > 0 || (days ?? 0) > 0)
        }

        func after(_ date: Date) -> Date? {
            let calendar = CivilDay.healthCalendar
            guard (0 ... 672).contains(months ?? 0), (0 ... 366).contains(days ?? 0),
                  let monthsDate = calendar.date(byAdding: .month, value: months ?? 0, to: date)
            else { return nil }
            return calendar.date(byAdding: .day, value: days ?? 0, to: monthsDate)
        }
    }

    struct Scheme: Decodable, Sendable {
        let id: String
        let variant: String?
        let firstMin: Offset
        let firstMaxExclusive: Offset?
        let doses: [Window]
    }

    struct Window: Decodable, Sendable {
        let fromBirth: Offset?
        let beforeAge: Offset?
        let atMostAge: Offset?
        let minInterval: Offset?
        let maxInterval: Offset?
        let booster: Bool?

        func bounds(birth: Date, previous: Date?) -> (start: Date, end: Date?)? {
            guard let start = latestStart(birth: birth, previous: previous),
                  let ends = windowEnds(birth: birth, previous: previous)
            else { return nil }
            let end = ends.min()
            guard end.map({ $0 >= start }) ?? true else { return nil }
            return (start, end)
        }

        private func latestStart(birth: Date, previous: Date?) -> Date? {
            var start = birth
            if let fromBirth {
                guard let date = fromBirth.after(birth) else { return nil }
                start = max(start, date)
            }
            if let minInterval {
                guard let previous, let date = minInterval.after(previous) else { return nil }
                start = max(start, date)
            }
            return start
        }

        private func windowEnds(birth: Date, previous: Date?) -> [Date]? {
            var ends: [Date] = []
            if let beforeAge {
                guard let limit = beforeAge.after(birth),
                      let date = CivilDay.healthCalendar.date(byAdding: .day, value: -1, to: limit)
                else { return nil }
                ends.append(date)
            }
            if let atMostAge {
                guard let date = atMostAge.after(birth) else { return nil }
                ends.append(date)
            }
            if let maxInterval {
                guard let previous, let date = maxInterval.after(previous) else { return nil }
                ends.append(date)
            }
            return ends
        }
    }
}

struct HealthVaccinationEvaluation {
    let items: [HealthPlanItem]
    let status: String
    let completedCount: Int
    let totalCount: Int?
}

/// The confirmed birth and "today" anchors shared by the evaluation helpers.
private struct CourseDates {
    let birth: Date
    let current: Date
}

enum HealthVaccinationScheduleEngine {
    static func evaluate(
        course: HealthVaccinationCourse, baby: Baby, facts: [HealthFact], today: CivilDay,
        catalog: HealthOptionalVaccineCatalog? = .russian
    ) -> HealthVaccinationEvaluation {
        func unresolved(_ status: String) -> HealthVaccinationEvaluation {
            HealthVaccinationEvaluation(items: [], status: status, completedCount: 0, totalCount: nil)
        }

        let clarify = String(localized: "Уточните схему с педиатром")
        guard course.enabled else { return unresolved(String(localized: "Календарь выключен")) }
        guard let productID = course.productID else { return unresolved(String(localized: "Препарат ещё не выбран")) }
        guard course.rulesVersion == 1,
              let product = catalog?.product(id: productID), product.direction == course.direction,
              product.automatic, !product.historical, product.hasValidSchemes
        else { return unresolved(String(localized: "Ручной учёт")) }
        guard baby.birthDateConfirmed, let birth = baby.birthDay?.healthDate,
              let current = today.healthDate, birth <= current
        else { return unresolved(String(localized: "Нужна подтверждённая дата рождения")) }

        let dates = CourseDates(birth: birth, current: current)
        guard let recorded = recordedDoses(
            facts: facts, course: course, product: product, dates: dates, catalog: catalog
        ) else { return unresolved(clarify) }
        let first = recorded.first?.1 ?? course.plannedStart?.healthDate
        guard let first, first >= birth, let scheme = selectedScheme(
            product: product, course: course, first: first, dates: dates, recorded: recorded
        ) else { return unresolved(clarify) }

        return product.plannedEvaluation(
            scheme: scheme, course: course, first: first, recorded: recorded, dates: dates
        ) ?? unresolved(clarify)
    }

    /// Actual dose evidence from history; nil means the course needs a pediatrician.
    private static func recordedDoses(
        facts: [HealthFact], course: HealthVaccinationCourse, product: HealthVaccineProduct,
        dates: CourseDates, catalog: HealthOptionalVaccineCatalog?
    ) -> [(HealthVaccineDose, Date)]? {
        var recorded: [(HealthVaccineDose, Date)] = []
        for fact in facts where fact.kind == .vaccine {
            let linked = fact.items.compactMap(\.vaccineDose).filter { $0.direction == course.direction }
            let explicit = fact.vaccineDose.flatMap { $0.direction == course.direction ? $0 : nil }
            if explicit == nil && linked.isEmpty {
                // Legacy/manual records are not scheme evidence. Stop a repeated dose if a known
                // same-direction marketed product is named exactly; never infer from notes.
                if catalog?.identifiesProduct(fact.vaccine, in: course.direction) == true
                    || catalog?.identifiesProduct(fact.title, in: course.direction) == true
                {
                    return nil
                }
                continue
            }
            guard fact.vaccineDose == nil || explicit != nil else { return nil }
            let choices = explicit.map { [$0] + linked } ?? linked
            guard let dose = choices.first, choices.allSatisfy({ $0 == dose }),
                  dose.productID == product.id, dose.rulesVersion == course.rulesVersion,
                  let day = fact.day.healthDate, day >= dates.birth, day <= dates.current
            else { return nil }
            recorded.append((dose, day))
        }
        recorded.sort { $0.0.ordinal < $1.0.ordinal }
        guard recorded.enumerated().allSatisfy({ $0.offset + 1 == $0.element.0.ordinal }) else { return nil }
        return recorded
    }

    /// The single scheme matching the first dose date and prior actual doses; nil needs a pediatrician.
    private static func selectedScheme(
        product: HealthVaccineProduct, course: HealthVaccinationCourse, first: Date,
        dates: CourseDates, recorded: [(HealthVaccineDose, Date)]
    ) -> HealthVaccineProduct.Scheme? {
        let matches = product.schemes.filter { scheme in
            guard let least = scheme.firstMin.after(dates.birth), first >= least else { return false }
            if let cutoff = scheme.firstMaxExclusive {
                guard let last = cutoff.after(dates.birth), first < last else { return false }
            }
            if let prior = recorded.first?.0 {
                return scheme.id == prior.schemeID
            }
            return scheme.variant == course.variant || scheme.variant == nil
        }
        guard matches.count == 1, let scheme = matches.first, !scheme.doses.isEmpty,
              recorded.count <= scheme.doses.count
        else { return nil }
        return scheme
    }
}

private extension HealthVaccineProduct {
    /// Forward-planned remaining doses; nil means a window conflict needs a pediatrician.
    func plannedEvaluation(
        scheme: Scheme, course: HealthVaccinationCourse, first: Date,
        recorded: [(HealthVaccineDose, Date)], dates: CourseDates
    ) -> HealthVaccinationEvaluation? {
        var previous: Date?
        var items: [HealthPlanItem] = []
        let calendar = CivilDay.healthCalendar
        for (index, dose) in scheme.doses.enumerated() {
            guard let bounds = dose.bounds(birth: dates.birth, previous: previous) else { return nil }
            var start = index == 0 ? max(first, bounds.start) : bounds.start
            if index < recorded.count {
                let actual = recorded[index]
                guard actual.0.schemeID == scheme.id, actual.1 >= start,
                      bounds.end.map({ actual.1 <= $0 }) ?? true,
                      previous.map({ actual.1 > $0 }) ?? true
                else { return nil }
                previous = actual.1
                continue
            }

            // A past window is not an endless overdue task. Do not silently select a new first-dose regimen.
            guard bounds.end.map({ dates.current <= $0 }) ?? true else { return nil }
            start = max(start, dates.current)
            var last = bounds.end
            // A course cannot start so late that a mandatory later dose falls outside its window.
            // Back-propagate only exact day intervals; calendar months are not invertible at month ends.
            for successor in scheme.doses.dropFirst(index + 1).reversed() {
                guard let days = successor.minInterval?.days, successor.minInterval?.months == nil,
                      let cap = successor.atMostAge?.after(dates.birth), let prior = calendar.date(
                          byAdding: .day, value: -days, to: min(last ?? cap, cap)
                      ) else { break }
                last = prior
            }
            if index == 0, let cutoff = scheme.firstMaxExclusive {
                guard let limit = cutoff.after(dates.birth),
                      let previousDay = calendar.date(byAdding: .day, value: -1, to: limit)
                else { return nil }
                last = min(last ?? previousDay, previousDay)
            }
            guard last.map({ start <= $0 }) ?? true else { return nil }
            let ordinal = index + 1
            let day = CivilDay(date: start, timeZone: calendar.timeZone)
            let end = last.map { CivilDay(date: $0, timeZone: calendar.timeZone) }
            let label = dose.booster == true ? "Ревакцинация" : "Доза \(ordinal)"
            var item = HealthPlanItem(
                key: "optional-vaccine:\(course.direction.rawValue):\(id):\(scheme.id):\(ordinal)",
                title: title, kind: .vaccine, recommended: day, recommendedUntil: end,
                infections: [course.direction.title], dose: label, source: source,
                approximate: !items.isEmpty, guidance: "Справочный план. Схему и дату уточните с педиатром."
            )
            item.vaccineDose = HealthVaccineDose(
                direction: course.direction, productID: id, schemeID: scheme.id,
                ordinal: ordinal, rulesVersion: course.rulesVersion
            )
            items.append(item)
            previous = start
        }

        return HealthVaccinationEvaluation(items: items,
                                           status: items
                                               .isEmpty ? String(localized: "Курс записан полностью") :
                                               String(localized: "Справочный план"),
                                           completedCount: recorded.count, totalCount: scheme.doses.count)
    }
}
