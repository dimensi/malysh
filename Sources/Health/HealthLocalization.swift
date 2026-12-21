import Foundation

/// Presentation-only localization for the Russian medical reference data.
/// Stored Health records keep their canonical Russian reference fields; a translation is
/// shown only when the saved field matches the canonical schedule/catalog value.
enum HealthLocalization {
    static let scheduleItems: [HealthPlanItem] = HealthSchedule.russian?.referenceItems ?? []

    private static let scheduleByKey: [String: HealthPlanItem] = Dictionary(
        scheduleItems.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }
    )

    private static let scheduleByReference: [String: [HealthPlanItem]] = Dictionary(
        grouping: scheduleItems, by: \.referenceKey
    )

    private static let catalog = HealthVaccineCatalog.russian
    private static let optionalCatalog = HealthOptionalVaccineCatalog.russian

    static let knownInfections: Set<String> = {
        var values = Set(scheduleItems.flatMap(\.infections))
        if let catalog {
            values.formUnion(catalog.infectionNames)
        }
        for direction in HealthVaccineDirection.allCases {
            values.insert(direction.title)
            values.insert(direction.referenceInfection)
        }
        return values
    }()

    private static let knownStages: Set<String> = Set((catalog?.stages ?? []) + ["Ревакцинация"])

    private static let knownDoseUnits: Set<String> = Set((catalog?.doseUnits ?? []) + ["Ед."])

    private static let knownDrugNames: Set<String> = {
        var values = Set(catalog?.drugs.flatMap(\.allNames) ?? [])
        values.formUnion(optionalCatalog?.products.map(\.title) ?? [])
        values.formUnion(HealthOptionalVaccineCatalog.productAliases.values.flatMap(\.self))
        return values
    }()

    private static let knownManufacturers: Set<String> = Set(catalog?.drugs.compactMap(\.manufacturer) ?? [])

    private static let knownNotes: Set<String> = {
        var values = Set(catalog?.drugs.compactMap(\.note) ?? [])
        values.formUnion(catalog?.extraInfections.compactMap(\.note) ?? [])
        return values
    }()

    private static let optionalGuidance = "Справочный план. Схему и дату уточните с педиатром."

    /// Canonical Russian age labels mapped to complete catalog phrases (preposition/case applied).
    private static let canonicalAgePhrases: [String: String] = {
        let ages = [
            "1 месяц", "2 месяца", "3 месяца", "4 месяца", "4,5 месяца", "5 месяцев",
            "6 месяцев", "7 месяцев", "8 месяцев", "9 месяцев", "10 месяцев", "11 месяцев",
            "12 месяцев", "1 год 3 месяца", "1 год 6 месяцев", "20 месяцев", "2 года", "3 года",
            "4 года", "5 лет", "6 лет", "6–7 лет", "7 лет", "8 лет", "9 лет", "10 лет",
            "11 лет", "12 лет", "13 лет", "14 лет", "15 лет", "16 лет", "17 лет",
        ]
        var phrases = Dictionary(uniqueKeysWithValues: ages.map { ($0, "в \($0)") })
        phrases.merge([
            "Первые 24 часа жизни": "в первые 24 часа жизни",
            "Первые 28 дней": "в первые 28 дней",
            "3–7-й день жизни": "на 3–7-й день жизни",
            "В течение первого года жизни": "в течение первого года жизни",
            "Не позднее 28-го дня жизни": "не позднее 28-го дня жизни",
            "От 1 года до 17 лет включительно": "от 1 года до 17 лет включительно",
            "С 6 месяцев": "с 6 месяцев",
        ]) { _, new in new }
        return phrases
    }()

    /// Looks up a canonical Russian catalog string through the compiled String Catalog.
    /// Missing entries fall back to the canonical source text.
    static func localized(_ canonical: String, bundle: Bundle) -> String {
        guard !canonical.isEmpty else { return canonical }
        return bundle.localizedString(forKey: canonical, value: canonical, table: nil)
    }

    private static func localizedKnown(_ value: String, in set: Set<String>, bundle: Bundle) -> String? {
        guard set.contains(value) else { return nil }
        return localized(value, bundle: bundle)
    }

    static func localizedInfection(_ value: String, bundle: Bundle) -> String {
        localizedKnown(value, in: knownInfections, bundle: bundle) ?? value
    }

    static func localizedStage(_ value: String, bundle: Bundle) -> String {
        localizedKnown(value, in: knownStages, bundle: bundle) ?? value
    }

    static func localizedDoseUnit(_ value: String, bundle: Bundle) -> String {
        localizedKnown(value, in: knownDoseUnits, bundle: bundle) ?? value
    }

    static func localizedDrugName(_ value: String, bundle: Bundle) -> String {
        localizedKnown(value, in: knownDrugNames, bundle: bundle) ?? value
    }

    static func localizedManufacturer(_ value: String, bundle: Bundle) -> String {
        localizedKnown(value, in: knownManufacturers, bundle: bundle) ?? value
    }

    static func localizedNote(_ value: String, bundle: Bundle) -> String {
        localizedKnown(value, in: knownNotes, bundle: bundle) ?? value
    }

    static func joinedInfections(_ infections: [String]) -> String {
        infections.formatted(.list(type: .and))
    }

    static func localizedDirectionTitle(_ direction: HealthVaccineDirection) -> String {
        localized(direction.title)
    }

    static func localizedScheduleSource(_ source: HealthSchedule.Source) -> (title: String, limitations: String?) {
        (
            localized(source.title),
            source.limitations.map(localized)
        )
    }

    static func localizedScheduleVersion(_ source: HealthSchedule.Source) -> String {
        guard let canonical = HealthSchedule.russian?.sources.first(where: { $0.id == source.id }),
              canonical.version == source.version
        else { return source.version }
        return localized(source.version)
    }

    static func localizedScheduleVersion(_ source: HealthSchedule.Source, bundle: Bundle) -> String {
        guard let canonical = HealthSchedule.russian?.sources.first(where: { $0.id == source.id }),
              canonical.version == source.version
        else { return source.version }
        return localized(source.version, bundle: bundle)
    }

    static func localizedVaccineSource(_ source: HealthVaccineSource) -> String {
        localized(source.title)
    }

    static func localizedVaccineLimitations() -> String? {
        catalog?.limitations.map(localized)
    }

    static func localizedOptionalSourceRevision(_ value: String) -> String {
        // Source revision notes are reference metadata, not user input.
        localized(value)
    }

    /// Formats ISO reference dates from the bundled medical sources with the user's calendar settings.
    static func referenceDate(_ iso: String?) -> String? {
        guard let iso else { return nil }
        let style = Date.ISO8601FormatStyle(timeZone: TimeZone(secondsFromGMT: 0) ?? .gmt)
            .year().month().day()
        guard let date = try? style.parse(iso), style.format(date) == iso else { return iso }
        return HealthDateFormatting.day(CivilDay(date: date, timeZone: style.timeZone))
    }

    // Convenience overloads for method references and default main-bundle display.

    static func localized(_ canonical: String) -> String {
        localized(canonical, bundle: .main)
    }

    static func localizedInfection(_ value: String) -> String {
        localizedInfection(value, bundle: .main)
    }

    static func localizedStage(_ value: String) -> String {
        localizedStage(value, bundle: .main)
    }

    static func localizedDoseUnit(_ value: String) -> String {
        localizedDoseUnit(value, bundle: .main)
    }

    static func localizedDrugName(_ value: String) -> String {
        localizedDrugName(value, bundle: .main)
    }

    static func localizedManufacturer(_ value: String) -> String {
        localizedManufacturer(value, bundle: .main)
    }

    static func localizedNote(_ value: String) -> String {
        localizedNote(value, bundle: .main)
    }

    // MARK: Canonical plan snapshot matching

    static func canonicalItem(for item: HealthPlanItem) -> HealthPlanItem? {
        guard let source = item.source, !source.isEmpty else { return nil }
        if let sameKey = scheduleByKey[item.key], sameKey.source == source,
           sameKey.referenceKey == item.referenceKey
        {
            return sameKey
        }
        return scheduleByReference[item.referenceKey]?.first {
            $0.source == source && $0.referenceKey == item.referenceKey
        }
    }

    private struct OptionalReference {
        let product: HealthVaccineProduct
        let scheme: HealthVaccineProduct.Scheme
        let ordinal: Int
        let window: HealthVaccineProduct.Window
    }

    /// Confirms an optional-course plan item through its full canonical key and optional
    /// structured dose. Requires the referenced scheme and dose ordinal to exist.
    private static func optionalReference(for item: HealthPlanItem) -> OptionalReference? {
        guard item.key.hasPrefix("optional-vaccine:") else { return nil }
        let parts = item.key.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == "optional-vaccine",
              let product = optionalCatalog?.product(id: String(parts[2])),
              item.source == product.source,
              String(parts[1]) == product.direction.rawValue,
              let scheme = product.schemes.first(where: { $0.id == String(parts[3]) }),
              let ordinal = Int(parts[4]), (1 ... scheme.doses.count).contains(ordinal)
        else { return nil }
        if let dose = item.vaccineDose {
            guard dose.rulesVersion == 1, dose.direction == product.direction,
                  dose.productID == product.id, dose.schemeID == scheme.id, dose.ordinal == ordinal
            else { return nil }
        }
        return OptionalReference(product: product, scheme: scheme, ordinal: ordinal,
                                 window: scheme.doses[ordinal - 1])
    }

    static func confirmsReference(_ item: HealthPlanItem) -> Bool {
        canonicalItem(for: item) != nil || optionalReference(for: item) != nil
    }

    static func planTitle(_ item: HealthPlanItem, bundle: Bundle) -> String {
        if let canonical = canonicalItem(for: item), item.title == canonical.title {
            return localized(canonical.title, bundle: bundle)
        }
        if let product = optionalReference(for: item)?.product, item.title == product.title {
            return localizedDrugName(product.title, bundle: bundle)
        }
        return item.title
    }

    static func confirmsCanonicalAge(_ item: HealthPlanItem) -> Bool {
        guard let canonical = canonicalItem(for: item) else { return false }
        return item.age == canonical.age
    }

    static func planAge(_ item: HealthPlanItem, bundle: Bundle) -> String? {
        guard let age = item.age else { return nil }
        guard let canonical = canonicalItem(for: item), item.age == canonical.age else { return age }
        return localized(age, bundle: bundle)
    }

    static func planAgePhrase(_ item: HealthPlanItem, bundle: Bundle) -> String? {
        guard let age = item.age else { return nil }
        guard let canonical = canonicalItem(for: item), item.age == canonical.age,
              let phraseKey = canonicalAgePhrases[age]
        else { return age }
        return localized(phraseKey, bundle: bundle)
    }

    static func planAgePhrase(_ item: HealthPlanItem) -> String? {
        planAgePhrase(item, bundle: .main)
    }

    static func planCondition(_ item: HealthPlanItem, bundle: Bundle) -> String? {
        guard let condition = item.condition else { return nil }
        guard let canonical = canonicalItem(for: item), item.condition == canonical.condition else {
            return condition
        }
        return localized(condition, bundle: bundle)
    }

    static func planDose(_ item: HealthPlanItem, bundle: Bundle) -> String? {
        guard let dose = item.dose else { return nil }
        if let canonical = canonicalItem(for: item) {
            return item.dose == canonical.dose ? localized(dose, bundle: bundle) : dose
        }
        if manualCatalogSelection(item.doseIsCatalogSelection, item: item) {
            return localizedStage(dose, bundle: bundle)
        }
        guard let reference = optionalReference(for: item) else { return dose }
        let expected = reference.window.booster == true ? "Ревакцинация" : "Доза \(reference.ordinal)"
        guard dose == expected else { return dose }
        return expected == "Ревакцинация"
            ? localizedStage(dose, bundle: bundle)
            : String(localized: "Доза \(reference.ordinal)", bundle: bundle)
    }

    static func planGuidance(_ item: HealthPlanItem, bundle: Bundle) -> String? {
        guard let guidance = item.guidance else { return nil }
        if let canonical = canonicalItem(for: item), item.guidance == canonical.guidance {
            return localized(guidance, bundle: bundle)
        }
        if optionalReference(for: item) != nil, guidance == optionalGuidance {
            return localized(optionalGuidance, bundle: bundle)
        }
        return guidance
    }

    static func planInfections(_ item: HealthPlanItem, bundle: Bundle) -> [String] {
        if let canonical = canonicalItem(for: item), item.infections == canonical.infections {
            return item.infections.map { localized($0, bundle: bundle) }
        }
        if let product = optionalReference(for: item)?.product {
            let infections = [product.direction.title]
            if item.infections == infections {
                return infections.map { localized($0, bundle: bundle) }
            }
        }
        if manualCatalogSelection(item.infectionsAreCatalogSelections, item: item) {
            return item.infections.map { localizedInfection($0, bundle: bundle) }
        }
        return item.infections
    }

    /// Manually created plan rows use UUID keys; their closed pickers store canonical catalog
    /// values, while arbitrary free input still falls back to its original text. Records written
    /// before explicit provenance flags existed keep the previous UUID-based fallback.
    private static func manualCatalogSelection(_ flag: Bool?, item: HealthPlanItem) -> Bool {
        if let flag {
            return flag
        }
        return item.source == nil && !item.isReferenceOnly && UUID(uuidString: item.key) != nil
    }

    static func planTitle(_ item: HealthPlanItem) -> String {
        planTitle(item, bundle: .main)
    }

    static func planAge(_ item: HealthPlanItem) -> String? {
        planAge(item, bundle: .main)
    }

    static func planCondition(_ item: HealthPlanItem) -> String? {
        planCondition(item, bundle: .main)
    }

    static func planDose(_ item: HealthPlanItem) -> String? {
        planDose(item, bundle: .main)
    }

    static func planGuidance(_ item: HealthPlanItem) -> String? {
        planGuidance(item, bundle: .main)
    }

    static func planInfections(_ item: HealthPlanItem) -> [String] {
        planInfections(item, bundle: .main)
    }

    // MARK: Fact presentation

    static func factTitle(_ fact: HealthFact, bundle: Bundle) -> String {
        guard !fact.title.isEmpty else { return "" }
        guard HealthFactTitlePolicy.isAutomatic(fact) else { return fact.title }

        if fact.kind == .vaccine, fact.items.isEmpty {
            if let vaccine = fact.vaccine, fact.title == "Прививка: \(vaccine)" {
                // The prefix is app copy; an unrecognized vaccine name stays user content.
                let displayed = factVaccine(fact, bundle: bundle) ?? vaccine
                return String(localized: "Прививка: \(displayed)", bundle: bundle)
            }
            if let vaccine = fact.vaccine, fact.title == vaccine, knownDrugNames.contains(vaccine) {
                return factVaccine(fact, bundle: bundle) ?? vaccine
            }
            let canonical = fact.infections.joined(separator: ", ")
            if !fact.infections.isEmpty, fact.title == "Прививка: \(canonical)" {
                let names = joinedInfections(fact.infections.map { localizedInfection($0, bundle: bundle) })
                return String(localized: "Прививка: \(names)", bundle: bundle)
            }
            return fact.title
        }

        if let title = confirmedFactInfectionsTitle(fact, bundle: bundle) {
            return title
        }

        var seen = Set<String>()
        let itemTitles = fact.items.map(\.title).compactMap(\.healthFieldValue)
            .filter { seen.insert($0).inserted }
        guard !itemTitles.isEmpty, fact.title == itemTitles.joined(separator: " · ") else {
            return fact.title
        }
        let displayed = fact.items.map { planTitle($0, bundle: bundle) }
        var displayedSeen = Set<String>()
        let uniqueDisplayed = displayed.filter { displayedSeen.insert($0).inserted }
        guard uniqueDisplayed.count == itemTitles.count else { return fact.title }
        return uniqueDisplayed.joined(separator: " · ")
    }

    private static func confirmedFactInfectionsTitle(_ fact: HealthFact, bundle: Bundle) -> String? {
        guard fact.kind == .vaccine, fact.items.allSatisfy(confirmsReference) else { return nil }
        var seen = Set<String>()
        let infections = fact.items.flatMap(\.infections)
            .compactMap(\.healthFieldValue).filter { seen.insert($0).inserted }
        guard !infections.isEmpty, fact.title == infections.joined(separator: ", ") else { return nil }
        var displayed = [String]()
        var displayedSeen = Set<String>()
        for item in fact.items {
            for infection in planInfections(item, bundle: bundle)
                where displayedSeen.insert(infection).inserted
            {
                displayed.append(infection)
            }
        }
        guard displayed.count == infections.count else { return nil }
        return joinedInfections(displayed)
    }

    static func factInfections(_ fact: HealthFact) -> [String] {
        factInfections(fact, bundle: .main)
    }

    private static func structuredVaccineDose(for fact: HealthFact) -> HealthVaccineDose? {
        fact.vaccineDose ?? fact.items.compactMap(\.vaccineDose).first
    }

    private static func optionalFactProduct(for fact: HealthFact) -> HealthVaccineProduct? {
        guard fact.kind == .vaccine, let dose = structuredVaccineDose(for: fact), dose.rulesVersion == 1,
              let product = optionalCatalog?.product(id: dose.productID),
              product.direction == dose.direction
        else { return nil }
        if dose.schemeID == "manual" {
            return (1 ... 8).contains(dose.ordinal) ? product : nil
        }
        guard let scheme = product.schemes.first(where: { $0.id == dose.schemeID }),
              (1 ... scheme.doses.count).contains(dose.ordinal)
        else { return nil }
        return product
    }

    static func factInfections(_ fact: HealthFact, bundle: Bundle) -> [String] {
        displayedInfections(fact.infections, for: fact, bundle: bundle)
    }

    static func displayedInfections(
        _ infections: [String], for fact: HealthFact, bundle: Bundle
    ) -> [String] {
        if fact.items.isEmpty {
            if fact.vaccineDose != nil {
                guard let product = optionalFactProduct(for: fact) else { return infections }
                let known = Set([product.direction.title].compactMap(\.healthFieldValue))
                return infections.map { infection in
                    known.contains(infection) ? localizedInfection(infection, bundle: bundle) : infection
                }
            }
            // Standalone facts take infection values from the catalog picker (or free input);
            // exact known catalog values are presentation-only translated, unknown edits stay raw.
            return infections.map { localizedInfection($0, bundle: bundle) }
        }
        return confirmedInfections(infections, items: fact.items, bundle: bundle)
    }

    /// Maps stored infections through confirmed plan items only; an edited/unconfirmed plan
    /// link keeps the original Russian value even when it happens to equal a catalog string.
    static func confirmedInfections(
        _ infections: [String], items: [HealthPlanItem], bundle: Bundle
    ) -> [String] {
        guard items.allSatisfy(confirmsReference) else { return infections }
        var translations = [String: String]()
        for item in items {
            let source = item.infections.compactMap(\.healthFieldValue)
            let displayed = planInfections(item, bundle: bundle)
            guard source.count == displayed.count else { continue }
            for (original, translation) in zip(source, displayed) {
                translations[original] = translation
            }
        }
        return infections.map { translations[$0] ?? $0 }
    }

    static func factVaccine(_ fact: HealthFact) -> String? {
        factVaccine(fact, bundle: .main)
    }

    static func factVaccine(_ fact: HealthFact, bundle: Bundle) -> String? {
        guard let vaccine = fact.vaccine else { return nil }
        if structuredVaccineDose(for: fact) != nil {
            guard let product = optionalFactProduct(for: fact), product.title == vaccine else {
                return vaccine
            }
        }
        return localizedDrugName(vaccine, bundle: bundle)
    }

    static func factDose(_ fact: HealthFact) -> String? {
        factDose(fact, bundle: .main)
    }

    static func factDose(_ fact: HealthFact, bundle: Bundle) -> String? {
        guard let dose = fact.dose else { return nil }
        if let structured = structuredVaccineDose(for: fact), let product = optionalFactProduct(for: fact) {
            let expected: String = if structured.schemeID == "manual" {
                "Доза \(structured.ordinal)"
            } else if let scheme = product.schemes.first(where: { $0.id == structured.schemeID }) {
                scheme.doses[structured.ordinal - 1].booster == true
                    ? "Ревакцинация" : "Доза \(structured.ordinal)"
            } else {
                ""
            }
            if dose == expected {
                return expected == "Ревакцинация"
                    ? localizedStage(dose, bundle: bundle)
                    : String(localized: "Доза \(structured.ordinal)", bundle: bundle)
            }
        }
        if let item = fact.items.first(where: { $0.dose == dose }), confirmsReference(item) {
            return planDose(item, bundle: bundle)
        }
        return dose
    }

    static func factVaccinationStage(_ fact: HealthFact) -> String? {
        factVaccinationStage(fact, bundle: .main)
    }

    static func factVaccinationStage(_ fact: HealthFact, bundle: Bundle) -> String? {
        fact.vaccinationStage.map { localizedStage($0, bundle: bundle) }
    }

    static func factDoseUnit(_ fact: HealthFact) -> String? {
        factDoseUnit(fact, bundle: .main)
    }

    static func factDoseUnit(_ fact: HealthFact, bundle: Bundle) -> String? {
        fact.doseUnit.map { localizedDoseUnit($0, bundle: bundle) }
    }

    static func factManufacturer(_ fact: HealthFact) -> String? {
        // The manufacturer field is free text; only catalog rows may show a translated spelling.
        fact.manufacturer
    }

    static func factTitle(_ fact: HealthFact) -> String {
        factTitle(fact, bundle: .main)
    }
}

extension HealthPlanItem {
    var displayTitle: String {
        HealthLocalization.planTitle(self)
    }

    var displayAge: String? {
        HealthLocalization.planAge(self)
    }

    var displayCondition: String? {
        HealthLocalization.planCondition(self)
    }

    var displayDose: String? {
        HealthLocalization.planDose(self)
    }

    var displayGuidance: String? {
        HealthLocalization.planGuidance(self)
    }

    var displayInfections: [String] {
        HealthLocalization.planInfections(self)
    }
}

extension HealthFact {
    var displayTitle: String {
        HealthLocalization.factTitle(self)
    }

    var displayInfections: [String] {
        HealthLocalization.factInfections(self)
    }

    var displayVaccine: String? {
        HealthLocalization.factVaccine(self)
    }

    var displayDose: String? {
        HealthLocalization.factDose(self)
    }

    var displayVaccinationStage: String? {
        HealthLocalization.factVaccinationStage(self)
    }

    var displayDoseUnit: String? {
        HealthLocalization.factDoseUnit(self)
    }

    var displayManufacturer: String? {
        HealthLocalization.factManufacturer(self)
    }
}

extension MedicalVisit {
    /// Renders a visit title copied from a canonical plan item (matched by the linked item's
    /// source/referenceKey), while preserving a user-edited title verbatim.
    var displayTitle: String {
        displayTitle(in: .main)
    }

    func displayTitle(in bundle: Bundle) -> String {
        if titleIsAutomatic == false {
            return title
        }
        if let linked = items.first(where: { $0.title == title }),
           HealthLocalization.confirmsReference(linked)
        {
            return HealthLocalization.planTitle(linked, bundle: bundle)
        }
        if title == "Визит", titleIsAutomatic == true {
            return String(localized: "Визит", bundle: bundle)
        }
        return title
    }
}
