import Foundation
import UIKit

struct HoldingGuideCatalog: Decodable, Equatable, Sendable {
    let schemaVersion: Int
    let contentVersion: String
    let locale: String
    let title: String
    let subtitle: String
    let scope: String
    let review: HoldingGuideReview
    let ageNotice: String
    let generalSafety: [HoldingGuideSafety]
    let skills: [HoldingGuideSkill]
    let sources: [HoldingGuideSource]
    let poses: [HoldingGuidePose]

    func source(id: String) -> HoldingGuideSource? {
        sources.first { $0.id == id }
    }

    func skill(id: String) -> HoldingGuideSkill? {
        skills.first { $0.id == id }
    }

    func generalSafetyRule(id: String) -> HoldingGuideSafety? {
        generalSafety.first { $0.id == id }
    }
}

struct HoldingGuideReview: Decodable, Equatable, Sendable {
    enum Status: String, Decodable, Sendable {
        case expertReviewRequired = "expert-review-required"
        case sourcesChecked = "sources-checked"
        case expertReviewed = "expert-reviewed"
    }

    let sourcesCheckedOn: String
    let publicationStatus: Status
    let expertReviewedOn: String?
}

struct HoldingGuideSafety: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let text: String
    let sourceIds: [String]
}

struct HoldingGuideSkill: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let description: String
    let sourceIds: [String]
}

struct HoldingGuideSource: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let organization: String
    let title: String
    let url: String
    let checkedOn: String
}

enum HoldingGuideDateFormat {
    static func label(from isoDate: String, locale: Locale = .current,
                      calendar: Calendar = .current) -> String
    {
        let parts = isoDate.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return isoDate }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard let date = gregorian.date(from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: 12
        )) else { return isoDate }
        var style = Date.FormatStyle(locale: locale, calendar: gregorian, timeZone: gregorian.timeZone)
        style = style.day().month(.wide).year()
        return date.formatted(style)
    }
}

extension HoldingGuideSource {
    var checkedOnLabel: String {
        HoldingGuideDateFormat.label(from: checkedOn)
    }
}

struct HoldingGuideSourceNote: Decodable, Equatable, Sendable {
    let sourceId: String
    let supports: String
}

struct HoldingGuideAge: Decodable, Equatable, Sendable {
    let displayFromMonths: Int?
    let label: String
    let skillIds: [String]
}

struct HoldingGuideIllustration: Decodable, Equatable, Sendable {
    let assetName: String
    let file: String
    let altText: String
}

struct HoldingGuidePose: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let age: HoldingGuideAge
    let illustration: HoldingGuideIllustration
    let whenToUse: String
    let steps: [String]
    let safety: [String]
    let sourceNotes: [HoldingGuideSourceNote]
    let debugOnly: Bool

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, age, illustration, whenToUse, steps, safety, sourceNotes, debugOnly
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        subtitle = try values.decode(String.self, forKey: .subtitle)
        age = try values.decode(HoldingGuideAge.self, forKey: .age)
        illustration = try values.decode(HoldingGuideIllustration.self, forKey: .illustration)
        whenToUse = try values.decode(String.self, forKey: .whenToUse)
        steps = try values.decode([String].self, forKey: .steps)
        safety = try values.decode([String].self, forKey: .safety)
        sourceNotes = try values.decode([HoldingGuideSourceNote].self, forKey: .sourceNotes)
        debugOnly = try values.decodeIfPresent(Bool.self, forKey: .debugOnly) ?? false
    }
}

enum HoldingGuideGeneralSafetyID {
    static let airway = "airway"
    static let sleep = "sleep"
}

enum HoldingGuideBuild {
    static var isDebugBuild: Bool {
        #if DEBUG
            true
        #else
            false
        #endif
    }
}

enum HoldingGuideCatalogError: Error, Equatable, Sendable {
    case missingResource
    case unreadable
    case unsupportedSchemaVersion(Int)
    case invalidReferences
    case missingImages([String])

    var message: String {
        switch self {
        case .missingResource:
            String(localized: "Файл справочника не найден в приложении.")
        case .unreadable:
            String(localized: "Не удалось прочитать данные справочника.")
        case let .unsupportedSchemaVersion(version):
            String(localized: "Версия справочника \(version) не поддерживается.")
        case .invalidReferences:
            String(localized: "В справочнике есть некорректные ссылки.")
        case let .missingImages(names):
            String(localized: "Не хватает иллюстраций: \(names.joined(separator: ", ")).")
        }
    }
}

enum HoldingGuideLoadState: Equatable, Sendable {
    case loaded(HoldingGuideCatalog)
    case unavailable(HoldingGuideCatalogError)
}

enum HoldingGuideCatalogLoader {
    static let bundled: HoldingGuideLoadState = loadFromBundle()

    static func loadFromBundle(
        bundle: Bundle = .main,
        imagesExist: (String) -> Bool = { UIImage(named: $0) != nil }
    ) -> HoldingGuideLoadState {
        let url = bundle.url(forResource: "poses", withExtension: "json")
            ?? bundle.url(forResource: "poses", withExtension: "json", subdirectory: "HoldingGuide")
        guard let url else { return .unavailable(.missingResource) }
        guard let data = try? Data(contentsOf: url) else { return .unavailable(.unreadable) }
        return decode(data, imagesExist: imagesExist)
    }

    static func decode(
        _ data: Data,
        imagesExist: (String) -> Bool = { UIImage(named: $0) != nil }
    ) -> HoldingGuideLoadState {
        guard let catalog = try? JSONDecoder().decode(HoldingGuideCatalog.self, from: data) else {
            return .unavailable(.unreadable)
        }
        guard catalog.schemaVersion == 2 else {
            return .unavailable(.unsupportedSchemaVersion(catalog.schemaVersion))
        }
        guard referencesAreValid(catalog) else { return .unavailable(.invalidReferences) }
        let missing = catalog.poses.map(\.illustration.assetName).filter { !imagesExist($0) }
        guard missing.isEmpty else { return .unavailable(.missingImages(missing)) }
        return .loaded(catalog)
    }

    private static func referencesAreValid(_ catalog: HoldingGuideCatalog) -> Bool {
        let sourceIDs = Set(catalog.sources.map(\.id))
        let skillIDs = Set(catalog.skills.map(\.id))
        let safetyIDs = Set(catalog.generalSafety.map(\.id))
        guard sourceIDs.count == catalog.sources.count,
              skillIDs.count == catalog.skills.count,
              safetyIDs.count == catalog.generalSafety.count,
              safetyIDs.isSuperset(of: [HoldingGuideGeneralSafetyID.airway, HoldingGuideGeneralSafetyID.sleep]),
              Set(catalog.poses.map(\.id)).count == catalog.poses.count,
              Set(catalog.poses.map(\.illustration.assetName)).count == catalog.poses.count
        else { return false }
        let safetyReferences = catalog.generalSafety.allSatisfy { rule in
            rule.sourceIds.allSatisfy(sourceIDs.contains)
        }
        let skillReferences = catalog.skills.allSatisfy { skill in
            skill.sourceIds.allSatisfy(sourceIDs.contains)
        }
        let poseReferences = catalog.poses.allSatisfy { pose in
            pose.sourceNotes.allSatisfy { sourceIDs.contains($0.sourceId) }
                && pose.age.skillIds.allSatisfy(skillIDs.contains)
                && (pose.age.displayFromMonths != nil || pose.debugOnly)
        }
        return safetyReferences && skillReferences && poseReferences
    }
}

enum HoldingGuidePresentation {
    static func isEntryVisible(_ state: HoldingGuideLoadState, isDebugBuild: Bool) -> Bool {
        switch state {
        case let .loaded(catalog):
            isDebugBuild || catalog.review.publicationStatus != .expertReviewRequired
        case .unavailable:
            isDebugBuild
        }
    }

    static func availablePoses(in catalog: HoldingGuideCatalog, isDebugBuild: Bool) -> [HoldingGuidePose] {
        guard isDebugBuild || catalog.review.publicationStatus != .expertReviewRequired else { return [] }
        return catalog.poses.filter { isDebugBuild || !$0.debugOnly }
    }

    static func pose(id: String, in catalog: HoldingGuideCatalog, isDebugBuild: Bool) -> HoldingGuidePose? {
        availablePoses(in: catalog, isDebugBuild: isDebugBuild).first { $0.id == id }
    }
}

enum HoldingGuideSectionKind: String, CaseIterable, Sendable {
    case fromBirth
    case byAge
    case upcoming
    case bySkills
    case noAgeGuide

    var title: String {
        switch self {
        case .fromBirth: String(localized: "С рождения")
        case .byAge: String(localized: "По возрастному ориентиру")
        case .upcoming: String(localized: "На будущее")
        case .bySkills: String(localized: "По навыкам")
        case .noAgeGuide: String(localized: "Без возрастного ориентира")
        }
    }

    var explanation: String? {
        switch self {
        case .bySkills:
            String(
                localized: "Без подтверждённой даты рождения ориентируйтесь на навыки ребёнка. Возраст на карточке — ориентир, а не допуск."
            )
        case .noAgeGuide:
            String(localized: "Возрастной ориентир для этой позы ещё не установлен.")
        case .fromBirth, .byAge, .upcoming:
            nil
        }
    }
}

struct HoldingGuideSection: Identifiable, Equatable, Sendable {
    let kind: HoldingGuideSectionKind
    let poses: [HoldingGuidePose]

    var id: String {
        kind.rawValue
    }
}

enum HoldingGuideGrouping {
    static func ageInMonths(baby: Baby?, now: Date = Date(), calendar: Calendar = .current) -> Int? {
        guard let baby, baby.birthDateConfirmed else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = baby.birthTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? calendar.timeZone
        let day = baby.birthDay ?? CivilDay(date: baby.birthDate, timeZone: gregorian.timeZone)
        guard let birthday = startDate(of: day, calendar: gregorian) else { return nil }
        let today = gregorian.startOfDay(for: now)
        guard birthday <= today else { return nil }
        if let birthTime = baby.birthTime,
           let birth = birthTime.date(on: day, calendar: gregorian)
        {
            guard birth <= now else { return nil }
            return gregorian.dateComponents([.month], from: birth, to: now).month
        }
        return gregorian.dateComponents([.month], from: birthday, to: today).month
    }

    static func sections(
        poses: [HoldingGuidePose],
        baby: Baby?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [HoldingGuideSection] {
        let months = ageInMonths(baby: baby, now: now, calendar: calendar)
        var groups: [HoldingGuideSectionKind: [HoldingGuidePose]] = [:]
        for pose in poses {
            let kind: HoldingGuideSectionKind = switch pose.age.displayFromMonths {
            case nil: .noAgeGuide
            case 0: .fromBirth
            case let value?: if let months {
                    value <= months ? .byAge : .upcoming
                } else {
                    .bySkills
                }
            }
            groups[kind, default: []].append(pose)
        }
        let order: [HoldingGuideSectionKind] = months == nil
            ? [.fromBirth, .bySkills, .noAgeGuide]
            : [.fromBirth, .byAge, .upcoming, .noAgeGuide]
        return order.compactMap { kind in
            groups[kind].map { HoldingGuideSection(kind: kind, poses: $0) }
        }
    }

    private static func startDate(of day: CivilDay, calendar: Calendar) -> Date? {
        guard let date = day.date(calendar: calendar) else { return nil }
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard components.year == day.year, components.month == day.month, components.day == day.day else {
            return nil
        }
        return date
    }
}
