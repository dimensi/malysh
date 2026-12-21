import Foundation

public enum EventKind: String, Codable, CaseIterable, Sendable {
    case breast, bottle, diaper, sleep
    public var label: String {
        switch self {
        case .breast: String(localized: "Грудь")
        case .bottle: String(localized: "Бутылочка")
        case .diaper: String(localized: "Подгузник")
        case .sleep: String(localized: "Сон")
        }
    }
}

public enum BreastSide: String, Codable, CaseIterable, Sendable {
    case left, right
    public var label: String {
        self == .left ? String(localized: "Левая") : String(localized: "Правая")
    }
}

public enum BottleType: String, Codable, CaseIterable, Sendable {
    case formula, expressed
    public var label: String {
        self == .formula ? String(localized: "Смесь") : String(localized: "Сцеженное молоко")
    }
}

public enum DiaperType: String, Codable, CaseIterable, Sendable {
    case wet, dirty, mixed
    public var label: String {
        switch self {
        case .wet: String(localized: "Мокрый")
        case .dirty: String(localized: "Стул")
        case .mixed: String(localized: "Смешанный")
        }
    }
}

public enum StoolColor: Codable, CaseIterable, Hashable, Sendable {
    case black, darkGreen, green, yellow, mustard, brown, gray, pale, red
    case unknown(String)

    public static let allCases: [Self] = [.black, .darkGreen, .green, .yellow, .mustard, .brown, .gray, .pale, .red]

    public var label: String {
        switch self {
        case .black: String(localized: "Чёрный")
        case .darkGreen: String(localized: "Тёмно-зелёный")
        case .green: String(localized: "Зелёный")
        case .yellow: String(localized: "Жёлтый")
        case .mustard: String(localized: "Горчичный")
        case .brown: String(localized: "Коричневый")
        case .gray: String(localized: "Серый")
        case .pale: String(localized: "Белёсый / очень бледный")
        case .red: String(localized: "Красный")
        case .unknown: String(localized: "Неизвестный")
        }
    }

    var code: String {
        switch self {
        case .black: "black"
        case .darkGreen: "darkGreen"
        case .green: "green"
        case .yellow: "yellow"
        case .mustard: "mustard"
        case .brown: "brown"
        case .gray: "gray"
        case .pale: "pale"
        case .red: "red"
        case let .unknown(code): code
        }
    }

    public init(from decoder: Decoder) throws {
        let code = try decoder.singleValueContainer().decode(String.self)
        self = Self.allCases.first { $0.code == code } ?? .unknown(code)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(code)
    }
}

public enum StoolConsistency: Codable, CaseIterable, Hashable, Sendable {
    case watery, loose, mushy, soft, firm, hardDry
    case unknown(String)

    public static let allCases: [Self] = [.watery, .loose, .mushy, .soft, .firm, .hardDry]

    public var label: String {
        switch self {
        case .watery: String(localized: "Водянистый")
        case .loose: String(localized: "Жидкий")
        case .mushy: String(localized: "Кашицеобразный")
        case .soft: String(localized: "Мягкий")
        case .firm: String(localized: "Плотный")
        case .hardDry: String(localized: "Твёрдый, сухой")
        case .unknown: String(localized: "Неизвестный")
        }
    }

    var code: String {
        switch self {
        case .watery: "watery"
        case .loose: "loose"
        case .mushy: "mushy"
        case .soft: "soft"
        case .firm: "firm"
        case .hardDry: "hardDry"
        case let .unknown(code): code
        }
    }

    public init(from decoder: Decoder) throws {
        let code = try decoder.singleValueContainer().decode(String.self)
        self = Self.allCases.first { $0.code == code } ?? .unknown(code)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(code)
    }
}

public struct StoolDetails: Codable, Sendable, Equatable {
    public var color: StoolColor?
    public var consistency: StoolConsistency?
    public var containsBlood: Bool?
    public var containsMucus: Bool?

    public init(color: StoolColor? = nil, consistency: StoolConsistency? = nil,
                containsBlood: Bool? = nil, containsMucus: Bool? = nil)
    {
        self.color = color
        self.consistency = consistency
        self.containsBlood = containsBlood
        self.containsMucus = containsMucus
    }

    public var isEmpty: Bool {
        color == nil && consistency == nil && containsBlood == nil && containsMucus == nil
    }

    public var recordedLabels: [String] {
        [
            color?.label,
            consistency?.label,
            containsBlood.map { $0 ? String(localized: "Заметна кровь") : String(localized: "Кровь не замечена") },
            containsMucus.map { $0 ? String(localized: "Заметна слизь") : String(localized: "Слизь не замечена") },
        ].compactMap(\.self)
    }
}

public enum ParentRole: String, Codable, CaseIterable, Sendable {
    case father, mother, parent

    public var label: String {
        switch self {
        case .father: String(localized: "Папа")
        case .mother: String(localized: "Мама")
        case .parent: String(localized: "Родитель")
        }
    }

    /// Stable Russian label for downgrade compatibility of the local presentation cache.
    var legacyLabel: String {
        switch self {
        case .father: "Папа"
        case .mother: "Мама"
        case .parent: "Родитель"
        }
    }

    /// Resolves cached presentation labels from any supported language to a stable role.
    public init?(displayLabel: String) {
        switch displayLabel {
        case "Мама", "Mom", "Ана": self = .mother
        case "Папа", "Dad", "Әке": self = .father
        case "Родитель", "Parent", "Ата-ана": self = .parent
        default: return nil
        }
    }
}

public enum ParentProfileError: Error, LocalizedError {
    case emptyName, memberUnavailable

    public var errorDescription: String? {
        switch self {
        case .emptyName: String(localized: "Введите имя родителя.")
        case .memberUnavailable: String(localized: "Участник семьи пока недоступен. Откройте настройки снова.")
        }
    }
}

public struct ParentProfile: Codable, Sendable, Equatable {
    public var name: String
    public var role: ParentRole
    public var updatedAt: Date

    public init(name: String, role: ParentRole = .parent, updatedAt: Date = Date()) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.role = role
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey { case name, role, updatedAt }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        role = try values.decode(ParentRole.self, forKey: .role)
        updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }

    /// Union independent parent edits; equal timestamps resolve identically on every device.
    public static func merging(_ first: [String: Self], _ second: [String: Self]) -> [String: Self] {
        first.merging(second) { existing, incoming in
            if existing.updatedAt != incoming.updatedAt {
                return existing.updatedAt > incoming.updatedAt ? existing : incoming
            }
            let existingKey = existing.role.rawValue + "\0" + existing.name
            let incomingKey = incoming.role.rawValue + "\0" + incoming.name
            return existingKey >= incomingKey ? existing : incoming
        }
    }
}

/// Gregorian civil date survives timezone changes without shifting the chosen birthday.
public struct CivilDay: Codable, Sendable, Equatable {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(date: Date, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        year = parts.year ?? 1970
        month = parts.month ?? 1
        day = parts.day ?? 1
    }

    public func date(calendar: Calendar) -> Date? {
        calendar.date(from: DateComponents(year: year, month: month, day: day))
    }
}

/// Local clock time, independent of the device's current time zone.
public struct CivilTime: Codable, Sendable, Equatable {
    public let hour: Int
    public let minute: Int

    public init(date: Date, calendar: Calendar = .current) {
        hour = calendar.component(.hour, from: date)
        minute = calendar.component(.minute, from: date)
    }

    var isValid: Bool {
        (0 ..< 24).contains(hour) && (0 ..< 60).contains(minute)
    }

    func date(on day: CivilDay, calendar: Calendar, recordedTimeZone: String? = nil) -> Date? {
        var calendar = calendar
        if let timeZone = recordedTimeZone.flatMap(TimeZone.init(identifier:)) {
            calendar.timeZone = timeZone
        }
        let components = DateComponents(
            year: day.year, month: day.month, day: day.day, hour: hour, minute: minute
        )
        guard isValid, let date = calendar.date(from: components),
              calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date) == components
        else { return nil }
        return date
    }
}

public struct Baby: Identifiable, Codable, Sendable, Equatable {
    /// Name of the automatically seeded legacy starter diary. Keep this literal for lookup compatibility.
    static let legacyStarterName = "Малыш"

    public var id: UUID
    public var name: String
    public var birthDate: Date
    public var parentProfiles: [String: ParentProfile]
    public var birthDateConfirmed: Bool
    public var birthDay: CivilDay?
    public var birthTime: CivilTime?
    var birthTimeZoneIdentifier: String?
    public var pinnedPhotoID: UUID?
    /// Absent in legacy profiles, including the old automatically seeded diary.
    var explicitlyCreated: Bool?
    /// Stored separately on BabyRecord so edits to the profile payload cannot reset it.
    public internal(set) var birthMeasurementsCompleted = false

    public init(
        id: UUID = UUID(),
        name: String,
        birthDate: Date = Date(),
        parentProfiles: [String: ParentProfile] = [:],
        birthDateConfirmed: Bool = false,
        pinnedPhotoID: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.birthDate = birthDate
        self.parentProfiles = parentProfiles
        self.birthDateConfirmed = birthDateConfirmed
        self.pinnedPhotoID = pinnedPhotoID
        birthDay = birthDateConfirmed ? CivilDay(date: birthDate) : nil
    }

    private enum CodingKeys: String,
        CodingKey
    { case id, name, birthDate, parentProfiles, birthDateConfirmed, birthDay, birthTime,
           birthTimeZoneIdentifier, pinnedPhotoID, explicitlyCreated
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        birthDate = try values.decode(Date.self, forKey: .birthDate)
        parentProfiles = try values.decodeIfPresent([String: ParentProfile].self, forKey: .parentProfiles) ?? [:]
        birthDateConfirmed = try values.decodeIfPresent(Bool.self, forKey: .birthDateConfirmed) ?? false
        birthDay = try values.decodeIfPresent(CivilDay.self, forKey: .birthDay)
        let decodedBirthTime = try values.decodeIfPresent(CivilTime.self, forKey: .birthTime)
        birthTime = birthDateConfirmed && decodedBirthTime?.isValid == true ? decodedBirthTime : nil
        birthTimeZoneIdentifier = birthTime == nil ? nil : try values.decodeIfPresent(
            String.self, forKey: .birthTimeZoneIdentifier
        )
        pinnedPhotoID = try values.decodeIfPresent(UUID.self, forKey: .pinnedPhotoID)
        explicitlyCreated = try values.decodeIfPresent(Bool.self, forKey: .explicitlyCreated)
    }
}

public enum EventValidationError: Error, LocalizedError, Sendable {
    case futureStart, invalidEnd, invalidDuration, invalidVolume, invalidSideStart
    public var errorDescription: String? {
        switch self {
        case .futureStart: String(localized: "Начало события не может быть в будущем.")
        case .invalidEnd: String(localized: "Окончание должно быть после начала и не в будущем.")
        case .invalidDuration: String(localized: "Длительность должна быть конечной и неотрицательной.")
        case .invalidVolume: String(localized: "Объём должен быть от 1 до 2000 мл.")
        case .invalidSideStart: String(localized: "Время начала кормления не соответствует событию.")
        }
    }
}

public enum ActiveTimerStartAdjustmentError: Error, LocalizedError, Equatable, Sendable {
    case notActiveTimer
    case futureStart
    case afterFirstSideSwitch(Date)
    case unknownBreastHistory
    case invalidDuration

    public var errorDescription: String? {
        switch self {
        case .notActiveTimer:
            String(localized: "Время начала можно изменить только у активного таймера сна или кормления.")
        case .futureStart:
            String(localized: "Начало не может быть в будущем.")
        case let .afterFirstSideSwitch(date):
            String(
                localized: "Начало не может быть позже первого переключения груди — \(date.formatted(date: .omitted, time: .shortened))."
            )
        case .unknownBreastHistory:
            String(
                localized: "Не удалось определить историю переключения груди. Завершите таймер и исправьте запись в истории."
            )
        case .invalidDuration:
            String(localized: "Нельзя изменить начало: продолжительность не может быть отрицательной.")
        }
    }
}

public struct EventAuthor: Codable, Sendable, Equatable {
    public var id: String
    public var nameSnapshot: String?
    public var role: ParentRole?

    public init(id: String, nameSnapshot: String? = nil, role: ParentRole? = nil) {
        self.id = id
        self.nameSnapshot = nameSnapshot
        self.role = role
    }
}

public struct CareEvent: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    public var babyID: UUID
    public var start: Date
    public var end: Date?
    public var createdAt: Date
    public var modifiedAt: Date
    public var createdBy: EventAuthor?
    public var lastEditedBy: EventAuthor?
    public var endedBy: EventAuthor?
    public var kind: EventKind {
        didSet {
            if !allowsStoolDetails {
                stoolDetails = nil
            }
            if !allowsReminderExclusion {
                excludedFromRemindersMarker = nil
            }
        }
    }

    public var side: BreastSide
    public var sideStartedAt: Date?
    public var leftSeconds: TimeInterval
    public var rightSeconds: TimeInterval
    /// Absolute switch timestamps for a running breast feed. The accumulated
    /// per-side seconds stay the projection used by every consumer; this
    /// optional history lets an active start correction extend or shorten the
    /// first interval without moving later switches. Absent in legacy payloads.
    public var breastSwitchTimes: [Date]?
    public var volumeML: Int
    public var bottleType: BottleType
    public var diaperType: DiaperType {
        didSet {
            if !allowsStoolDetails {
                stoolDetails = nil
            }
        }
    }

    public var stoolDetails: StoolDetails? {
        didSet {
            stoolDetails = eligibleStoolDetails(stoolDetails)
        }
    }

    public var note: String
    /// `true` only for a bottle or breast feed excluded from reminders, so the payload carries
    /// the key only while set and older readers ignore it.
    private var excludedFromRemindersMarker: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, babyID, start, end, createdAt, modifiedAt, createdBy, lastEditedBy, endedBy
        case kind, side, sideStartedAt, leftSeconds, rightSeconds, breastSwitchTimes
        case volumeML, bottleType, diaperType, note, stoolDetails
        case excludedFromRemindersMarker = "excludedFromReminders"
    }

    /// A feed that stays in the diary, statistics and reports but does not anchor the
    /// feeding interval or its reminder. Only a bottle or breast feed keeps the flag;
    /// other kinds ignore it. Absent in legacy payloads.
    public var excludedFromReminders: Bool {
        get { excludedFromRemindersMarker == true }
        set { excludedFromRemindersMarker = newValue && allowsReminderExclusion ? true : nil }
    }

    public init(id: UUID = UUID(), babyID: UUID, kind: EventKind, start: Date = Date(),
                end: Date? = nil, createdAt: Date? = nil, modifiedAt: Date? = nil,
                side: BreastSide = .left, sideStartedAt: Date? = nil,
                leftSeconds: TimeInterval = 0, rightSeconds: TimeInterval = 0,
                breastSwitchTimes: [Date]? = nil,
                volumeML: Int = 60, bottleType: BottleType = .formula,
                diaperType: DiaperType = .wet, stoolDetails: StoolDetails? = nil, note: String = "",
                createdBy: EventAuthor? = nil, lastEditedBy: EventAuthor? = nil, endedBy: EventAuthor? = nil,
                excludedFromReminders: Bool = false)
    {
        self.id = id
        self.babyID = babyID
        self.kind = kind
        self.start = start
        self.end = end
        self.createdAt = createdAt ?? Date()
        self.modifiedAt = modifiedAt ?? self.createdAt
        self.createdBy = createdBy
        self.lastEditedBy = lastEditedBy
        self.endedBy = endedBy
        self.side = side
        self.sideStartedAt = sideStartedAt ?? (kind == .breast && end == nil ? start : nil)
        self.leftSeconds = leftSeconds
        self.rightSeconds = rightSeconds
        self.breastSwitchTimes = breastSwitchTimes
        self.volumeML = volumeML
        self.bottleType = bottleType
        self.diaperType = diaperType
        self.note = note
        self.stoolDetails = eligibleStoolDetails(stoolDetails)
        excludedFromRemindersMarker = excludedFromReminders && allowsReminderExclusion ? true : nil
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        babyID = try values.decode(UUID.self, forKey: .babyID)
        start = try values.decode(Date.self, forKey: .start)
        end = try values.decodeIfPresent(Date.self, forKey: .end)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        modifiedAt = try values.decode(Date.self, forKey: .modifiedAt)
        createdBy = try values.decodeIfPresent(EventAuthor.self, forKey: .createdBy)
        lastEditedBy = try values.decodeIfPresent(EventAuthor.self, forKey: .lastEditedBy)
        endedBy = try values.decodeIfPresent(EventAuthor.self, forKey: .endedBy)
        kind = try values.decode(EventKind.self, forKey: .kind)
        side = try values.decode(BreastSide.self, forKey: .side)
        sideStartedAt = try values.decodeIfPresent(Date.self, forKey: .sideStartedAt)
        leftSeconds = try values.decode(TimeInterval.self, forKey: .leftSeconds)
        rightSeconds = try values.decode(TimeInterval.self, forKey: .rightSeconds)
        breastSwitchTimes = try values.decodeIfPresent([Date].self, forKey: .breastSwitchTimes)
        volumeML = try values.decode(Int.self, forKey: .volumeML)
        bottleType = try values.decode(BottleType.self, forKey: .bottleType)
        diaperType = try values.decode(DiaperType.self, forKey: .diaperType)
        note = try values.decode(String.self, forKey: .note)
        if allowsStoolDetails {
            stoolDetails = try eligibleStoolDetails(values.decodeIfPresent(StoolDetails.self, forKey: .stoolDetails))
        }
        // Only a feed keeps `true`: an explicit `false`, another kind and a missing key all read as unflagged.
        let excluded = try values.decodeIfPresent(Bool.self, forKey: .excludedFromRemindersMarker)
        excludedFromRemindersMarker = excluded == true && allowsReminderExclusion ? true : nil
    }

    private var allowsStoolDetails: Bool {
        kind == .diaper && diaperType != .wet
    }

    private var allowsReminderExclusion: Bool {
        kind == .bottle || kind == .breast
    }

    private func eligibleStoolDetails(_ details: StoolDetails?) -> StoolDetails? {
        allowsStoolDetails && details?.isEmpty == false ? details : nil
    }

    var feedingReferenceDate: Date {
        kind == .breast ? end ?? start : start
    }

    func isFeedingAnchor(at date: Date, includesBreastfeeding: Bool) -> Bool {
        (kind == .bottle || (includesBreastfeeding && kind == .breast && end != nil))
            && feedingReferenceDate <= date && !excludedFromReminders
    }

    static func latestFeedingAnchor(in events: [CareEvent], at date: Date,
                                    includesBreastfeeding: Bool) -> CareEvent?
    {
        events.lazy.filter { $0.isFeedingAnchor(at: date, includesBreastfeeding: includesBreastfeeding) }.max {
            let lhs = $0.feedingReferenceDate
            let rhs = $1.feedingReferenceDate
            return lhs == rhs ? $0.id.uuidString < $1.id.uuidString : lhs < rhs
        }
    }

    public func elapsed(now: Date = Date()) -> TimeInterval {
        max(0, min(end ?? now, now).timeIntervalSince(start))
    }

    public func breastDurations(now: Date = Date()) -> (left: TimeInterval, right: TimeInterval) {
        var left = leftSeconds
        var right = rightSeconds
        if kind == .breast, let sideStartedAt {
            let duration = max(0, min(end ?? now, now).timeIntervalSince(max(start, sideStartedAt)))
            if side == .left {
                left += duration
            } else {
                right += duration
            }
        }
        return (left, right)
    }

    public mutating func switchSide(at date: Date = Date()) {
        guard kind == .breast, end == nil, date >= (sideStartedAt ?? start) else { return }
        if breastSwitchTimes == nil, let history = breastSwitchHistoryForStartAdjustment() {
            breastSwitchTimes = history
        }
        let durations = breastDurations(now: date)
        leftSeconds = durations.left
        rightSeconds = durations.right
        side = side == .left ? .right : .left
        sideStartedAt = date
        breastSwitchTimes?.append(date)
        modifiedAt = date
    }

    public mutating func finish(at date: Date = Date()) {
        guard end == nil, date >= start, date >= (sideStartedAt ?? start) else { return }
        if kind == .breast {
            let durations = breastDurations(now: date)
            leftSeconds = durations.left
            rightSeconds = durations.right
            sideStartedAt = nil
        }
        end = date
        modifiedAt = date
    }

    /// Applies what the breast editor saves. An unchanged start and unchanged seconds per side
    /// keep the stored end and side timing, so a legacy feed without per-side seconds does not
    /// collapse onto its start; any change moves the end to the start plus the total duration.
    mutating func applyBreastEditorTiming(openedStart: Date, left: TimeInterval, right: TimeInterval) {
        let timingChanged = start != openedStart || left != leftSeconds || right != rightSeconds
        leftSeconds = left
        rightSeconds = right

        if timingChanged {
            end = start.addingTimeInterval(left + right)
            sideStartedAt = nil
            breastSwitchTimes = nil
        }
    }

    /// Changes the start of a running sleep or breast feed and returns the
    /// updated value without touching its identity or unrelated metadata.
    /// Sleeps use the absolute start directly. For a breast feed the first
    /// interval absorbs the shift; every recorded switch stays at its absolute
    /// time and the current side keeps running. Accumulated per-side seconds
    /// are adjusted instead of being redistributed proportionally.
    public func adjustingActiveStart(to newStart: Date, now: Date = Date()) throws -> CareEvent {
        guard end == nil, kind == .sleep || kind == .breast else {
            throw ActiveTimerStartAdjustmentError.notActiveTimer
        }
        guard newStart.timeIntervalSinceReferenceDate.isFinite, newStart <= now else {
            throw ActiveTimerStartAdjustmentError.futureStart
        }

        var adjusted = self
        switch kind {
        case .sleep:
            adjusted.start = newStart
        case .breast:
            guard let history = breastSwitchHistoryForStartAdjustment() else {
                throw ActiveTimerStartAdjustmentError.unknownBreastHistory
            }
            if let firstSwitch = history.first, newStart > firstSwitch {
                throw ActiveTimerStartAdjustmentError.afterFirstSideSwitch(firstSwitch)
            }
            if history.isEmpty {
                // No switch: the active interval starts where the timer starts.
                adjusted.sideStartedAt = newStart
            } else {
                let firstSide: BreastSide = history.count.isMultiple(of: 2) ? side : opposite(side)
                // Moving the start earlier lengthens the first interval by the
                // same amount; moving it later shortens that interval.
                let delta = start.timeIntervalSince(newStart)
                if firstSide == .left {
                    adjusted.leftSeconds += delta
                } else {
                    adjusted.rightSeconds += delta
                }
                guard adjusted.leftSeconds.isFinite, adjusted.rightSeconds.isFinite,
                      adjusted.leftSeconds >= -0.001, adjusted.rightSeconds >= -0.001
                else {
                    throw ActiveTimerStartAdjustmentError.invalidDuration
                }
                adjusted.leftSeconds = max(0, adjusted.leftSeconds)
                adjusted.rightSeconds = max(0, adjusted.rightSeconds)
                adjusted.breastSwitchTimes = history
            }
            adjusted.start = newStart
        default:
            throw ActiveTimerStartAdjustmentError.notActiveTimer
        }
        adjusted.modifiedAt = now
        return adjusted
    }

    /// Completed and running sleeps of the same child that would intersect
    /// the active sleep after moving its start. Sleep overlap is allowed by
    /// the domain and is only a confirmation warning in the editor.
    public func overlappingSleeps(startingAt newStart: Date, among events: [CareEvent],
                                  now: Date = Date()) -> [CareEvent]
    {
        guard kind == .sleep, newStart < now else { return [] }
        return events.filter { candidate in
            candidate.id != id && candidate.babyID == babyID && candidate.kind == .sleep
                && candidate.start < now && (candidate.end ?? now) > newStart
        }.sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }
    }

    /// Returns recorded switch times, reconstructs the unambiguous one-switch
    /// legacy case, and returns nil when a legacy multi-switch history cannot
    /// be proven without inventing timestamps.
    private func breastSwitchHistoryForStartAdjustment() -> [Date]? {
        if let breastSwitchTimes {
            return breastSwitchTimes
        }
        guard let sideStartedAt, sideStartedAt > start else { return [] }
        let beforeCurrent = sideStartedAt.timeIntervalSince(start)
        let previousSide = opposite(side)
        let previousAccumulated = previousSide == .left ? leftSeconds : rightSeconds
        let currentAccumulated = side == .left ? leftSeconds : rightSeconds
        guard abs(previousAccumulated - beforeCurrent) <= 0.001,
              abs(currentAccumulated) <= 0.001
        else { return nil }
        return [sideStartedAt]
    }

    private func opposite(_ side: BreastSide) -> BreastSide {
        side == .left ? .right : .left
    }

    public func validate(now: Date = Date()) throws {
        guard start <= now else { throw EventValidationError.futureStart }
        if let end, end < start || end > now {
            throw EventValidationError.invalidEnd
        }
        guard leftSeconds.isFinite, rightSeconds.isFinite, leftSeconds >= 0, rightSeconds >= 0,
              leftSeconds + rightSeconds <= elapsed(now: now) + 0.001
        else {
            throw EventValidationError.invalidDuration
        }
        if kind == .bottle, !(1 ... 2000).contains(volumeML) {
            throw EventValidationError.invalidVolume
        }
        if let sideStartedAt, sideStartedAt < start || sideStartedAt > (end ?? now) {
            throw EventValidationError.invalidSideStart
        }
        if let breastSwitchTimes {
            guard kind == .breast else { throw EventValidationError.invalidSideStart }
            var previous = start
            for switchTime in breastSwitchTimes {
                guard switchTime >= previous, switchTime <= (end ?? now) else {
                    throw EventValidationError.invalidSideStart
                }
                previous = switchTime
            }
            if end == nil, let sideStartedAt, let lastSwitch = breastSwitchTimes.last,
               abs(lastSwitch.timeIntervalSince(sideStartedAt)) > 0.001
            {
                throw EventValidationError.invalidSideStart
            }
        }
    }
}

/// Indexed scalar projection of a care event for targeted storage queries.
/// The JSON payload remains the source of truth; these fields only mirror it.
struct CareEventScalars: Equatable, Sendable {
    let kind: String
    let endAt: Date?

    init(_ event: CareEvent) {
        kind = event.kind.rawValue
        // Point events always end at their start — even when a legacy payload
        // carries a different non-nil end — while active breast/sleep keep nil.
        endAt = switch event.kind {
        case .breast, .sleep: event.end
        case .bottle, .diaper: event.start
        }
    }
}

extension CareEvent {
    var scalarFields: CareEventScalars {
        CareEventScalars(self)
    }
}

public struct DailyStatistics: Sendable, Equatable {
    public var feeds = 0
    public var wetDiapers = 0
    public var dirtyDiapers = 0
    public var sleepSeconds: TimeInterval = 0
    public var bottleML = 0
    /// Volume of the last bottle that started today; nil when there was none.
    public var latestBottleML: Int?

    public init(events: [CareEvent], day: Date, calendar: Calendar = .current, now: Date = Date()) {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return }
        var sleeps: [(Date, Date)] = []
        var latestBottle: CareEvent?
        for event in events where event.start <= now {
            if event.kind == .sleep {
                let start = max(event.start, interval.start)
                let end = min(event.end ?? now, now, interval.end)
                if end > start {
                    sleeps.append((start, end))
                }
            }
            guard event.start >= interval.start, event.start < interval.end else { continue }
            tally(event)
            if event.kind == .bottle, latestBottle.map({ Self.earlier($0, event) }) ?? true {
                latestBottle = event
            }
        }
        sleepSeconds = Self.unionDuration(sleeps)
        latestBottleML = latestBottle.map { max(0, $0.volumeML) }
    }

    private mutating func tally(_ event: CareEvent) {
        switch event.kind {
        case .breast: feeds += 1
        case .bottle:
            feeds += 1
            bottleML += max(0, event.volumeML)
        case .diaper:
            if event.diaperType != .dirty {
                wetDiapers += 1
            }
            if event.diaperType != .wet {
                dirtyDiapers += 1
            }
        case .sleep: break
        }
    }

    /// Mirrors `WatchDiary.earlier`: order by start, then UUID.
    private static func earlier(_ lhs: CareEvent, _ rhs: CareEvent) -> Bool {
        if lhs.start != rhs.start {
            return lhs.start < rhs.start
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private static func unionDuration(_ intervals: [(Date, Date)]) -> TimeInterval {
        var duration: TimeInterval = 0
        var merged: (Date, Date)?
        for span in intervals.sorted(by: { $0.0 < $1.0 }) {
            if let current = merged {
                if span.0 <= current.1 {
                    merged = (current.0, max(current.1, span.1))
                } else {
                    duration += current.1.timeIntervalSince(current.0); merged = span
                }
            } else {
                merged = span
            }
        }
        if let merged {
            duration += merged.1.timeIntervalSince(merged.0)
        }
        return duration
    }
}
