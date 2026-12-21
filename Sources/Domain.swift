import Foundation

public enum EventKind: String, Codable, CaseIterable, Sendable {
    case breast, bottle, diaper, sleep
    public var label: String {
        switch self {
        case .breast: "Грудь"
        case .bottle: "Бутылочка"
        case .diaper: "Подгузник"
        case .sleep: "Сон"
        }
    }
}

public enum BreastSide: String, Codable, CaseIterable, Sendable {
    case left, right
    public var label: String {
        self == .left ? "Левая" : "Правая"
    }
}

public enum BottleType: String, Codable, CaseIterable, Sendable {
    case formula, expressed
    public var label: String {
        self == .formula ? "Смесь" : "Сцеженное молоко"
    }
}

public enum DiaperType: String, Codable, CaseIterable, Sendable {
    case wet, dirty, mixed
    public var label: String {
        switch self {
        case .wet: "Мокрый"
        case .dirty: "Стул"
        case .mixed: "Смешанный"
        }
    }
}

public enum StoolColor: Codable, CaseIterable, Hashable, Sendable {
    case black, darkGreen, green, yellow, mustard, brown, gray, pale, red
    case unknown(String)

    public static let allCases: [Self] = [.black, .darkGreen, .green, .yellow, .mustard, .brown, .gray, .pale, .red]

    public var label: String {
        switch self {
        case .black: "Чёрный"
        case .darkGreen: "Тёмно-зелёный"
        case .green: "Зелёный"
        case .yellow: "Жёлтый"
        case .mustard: "Горчичный"
        case .brown: "Коричневый"
        case .gray: "Серый"
        case .pale: "Белёсый / очень бледный"
        case .red: "Красный"
        case .unknown: "Неизвестный"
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
        case .watery: "Водянистый"
        case .loose: "Жидкий"
        case .mushy: "Кашицеобразный"
        case .soft: "Мягкий"
        case .firm: "Плотный"
        case .hardDry: "Твёрдый, сухой"
        case .unknown: "Неизвестный"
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
            containsBlood.map { $0 ? "Заметна кровь" : "Кровь не замечена" },
            containsMucus.map { $0 ? "Заметна слизь" : "Слизь не замечена" },
        ].compactMap(\.self)
    }
}

public enum ParentRole: String, Codable, CaseIterable, Sendable {
    case father, mother, parent

    public var label: String {
        switch self {
        case .father: "Папа"
        case .mother: "Мама"
        case .parent: "Родитель"
        }
    }
}

public enum ParentProfileError: Error, LocalizedError {
    case emptyName, memberUnavailable

    public var errorDescription: String? {
        switch self {
        case .emptyName: "Введите имя родителя."
        case .memberUnavailable: "Участник семьи пока недоступен. Откройте настройки снова."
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
    case futureStart, invalidEnd, invalidDuration, invalidVolume, invalidSideStart, invalidSleepSession
    public var errorDescription: String? {
        switch self {
        case .futureStart: "Начало события не может быть в будущем."
        case .invalidEnd: "Окончание должно быть после начала и не в будущем."
        case .invalidDuration: "Длительность должна быть конечной и неотрицательной."
        case .invalidVolume: "Объём должен быть от 1 до 2000 мл."
        case .invalidSideStart: "Время начала кормления не соответствует событию."
        case .invalidSleepSession: "Интервалы сна и пауз не согласованы."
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
            "Время начала можно изменить только у активного таймера сна или кормления."
        case .futureStart:
            "Начало не может быть в будущем."
        case let .afterFirstSideSwitch(date):
            "Начало не может быть позже первого переключения груди — \(date.formatted(date: .omitted, time: .shortened))."
        case .unknownBreastHistory:
            "Не удалось определить историю переключения груди. Завершите таймер и исправьте запись в истории."
        case .invalidDuration:
            "Нельзя изменить начало: продолжительность не может быть отрицательной."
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

public struct SleepSessionInterval: Codable, Sendable, Equatable {
    public var id: UUID
    public var start: Date
    public var end: Date

    public init(id: UUID, start: Date, end: Date) {
        self.id = id
        self.start = start
        self.end = end
    }
}

/// Persisted on the addressed active event, never projected as another diary event.
/// Allocating the next interval ID on resume makes a retried finish use identical IDs.
public struct ActiveSleepSession: Codable, Sendable, Equatable {
    public var closed: [SleepSessionInterval]
    public var currentStart: Date?
    public var currentID: UUID?
    public var pauseStartedAt: Date?
    public var revision: UUID

    public init(closed: [SleepSessionInterval], currentStart: Date?, currentID: UUID?,
                pauseStartedAt: Date?, revision: UUID)
    {
        self.closed = closed
        self.currentStart = currentStart
        self.currentID = currentID
        self.pauseStartedAt = pauseStartedAt
        self.revision = revision
    }

    public var closedSleepSeconds: TimeInterval {
        closed.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
    }

    public var completedPauseCount: Int {
        max(0, closed.count - (pauseStartedAt == nil ? 0 : 1))
    }

    fileprivate func isValid(rootID: UUID, rootStart: Date, now: Date) -> Bool {
        if closed.isEmpty {
            return pauseStartedAt == nil && currentStart == rootStart && currentID == rootID
                && rootStart <= now && rootStart.timeIntervalSinceReferenceDate.isFinite
        }
        guard let first = closed.first, first.id == rootID, first.start == rootStart else { return false }
        var previousEnd: Date?
        var ids = Set<UUID>()
        for interval in closed {
            guard interval.start < interval.end, interval.end <= now,
                  interval.start.timeIntervalSinceReferenceDate.isFinite,
                  interval.end.timeIntervalSinceReferenceDate.isFinite,
                  previousEnd.map({ $0 <= interval.start }) ?? true,
                  ids.insert(interval.id).inserted else { return false }
            previousEnd = interval.end
        }
        if let pauseStartedAt {
            return pauseStartedAt == previousEnd && currentStart == nil && currentID == nil
        }
        guard let currentStart, let currentID, let previousEnd else { return false }
        return previousEnd <= currentStart && currentStart <= now && !ids.contains(currentID)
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
    /// Group link for ordinary finished intervals. Absent on pre-pause records.
    public var sleepSessionID: UUID?
    /// The only active pause state; cleared when durable finish creates the actual intervals.
    public var sleepSession: ActiveSleepSession?
    /// Set only for a new local-only timer. Mirroring cannot start while such a root is active.
    public var sleepPauseLocalOnly: Bool?
    public var kind: EventKind {
        didSet {
            if !allowsStoolDetails {
                stoolDetails = nil
            }
            if !allowsReminderExclusion {
                excludedFromRemindersMarker = nil
            }
            if kind != .sleep {
                sleepSessionID = nil
                sleepSession = nil
                sleepPauseLocalOnly = nil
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
        case volumeML, bottleType, diaperType, note, stoolDetails, sleepSessionID, sleepSession, sleepPauseLocalOnly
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
                excludedFromReminders: Bool = false, sleepSessionID: UUID? = nil,
                sleepSession: ActiveSleepSession? = nil)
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
        self.sleepSessionID = kind == .sleep ? sleepSessionID : nil
        self.sleepSession = kind == .sleep ? sleepSession : nil
        sleepPauseLocalOnly = nil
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
        sleepSessionID = kind == .sleep ? try values.decodeIfPresent(UUID.self, forKey: .sleepSessionID) : nil
        sleepSession = kind == .sleep ? try values.decodeIfPresent(ActiveSleepSession.self, forKey: .sleepSession) : nil
        let localPause = try values.decodeIfPresent(Bool.self, forKey: .sleepPauseLocalOnly)
        sleepPauseLocalOnly = kind == .sleep && end == nil && localPause == true ? true : nil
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
        if kind == .sleep, sleepSession != nil { return sleepElapsed(at: now) }
        return max(0, min(end ?? now, now).timeIntervalSince(start))
    }

    public var isSleepPaused: Bool {
        kind == .sleep && end == nil && sleepSession?.pauseStartedAt != nil
    }

    /// A system text timer can tick from this synthetic origin without per-second state updates.
    public var sleepTimerOrigin: Date? {
        guard kind == .sleep, end == nil else { return nil }
        guard let session = sleepSession else { return start }
        return session.currentStart?.addingTimeInterval(-session.closedSleepSeconds)
    }

    public func sleepIntervals(asOf date: Date) -> [Range<Date>] {
        guard kind == .sleep else { return [] }
        func interval(from start: Date, until end: Date) -> Range<Date>? {
            let upper = min(end, date)
            return start < upper ? start ..< upper : nil
        }
        guard let session = sleepSession, end == nil else {
            return interval(from: start, until: end ?? date).map { [$0] } ?? []
        }
        var intervals = session.closed.compactMap { interval(from: $0.start, until: $0.end) }
        if let currentStart = session.currentStart, let current = interval(from: currentStart, until: date) {
            intervals.append(current)
        }
        return intervals
    }

    public func sleepElapsed(at date: Date) -> TimeInterval {
        sleepIntervals(asOf: date).reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) }
    }

    /// The revision is the caller's rendered state. Repeated and stale commands are no-ops.
    @discardableResult
    public mutating func setSleepPaused(
        _ paused: Bool, at date: Date, expectedRevision: UUID?, newRevision: UUID
    ) -> Bool {
        guard kind == .sleep, end == nil, expectedRevision == sleepSession?.revision,
              paused != isSleepPaused, date.timeIntervalSinceReferenceDate.isFinite else { return false }
        if let existing = sleepSession, !existing.isValid(rootID: id, rootStart: start, now: date) { return false }
        var session = sleepSession ?? .init(closed: [], currentStart: start, currentID: id,
                                           pauseStartedAt: nil, revision: newRevision)
        if paused {
            guard let currentStart = session.currentStart, let currentID = session.currentID,
                  currentStart < date else { return false }
            session.closed.append(.init(id: currentID, start: currentStart, end: date))
            session.currentStart = nil
            session.currentID = nil
            session.pauseStartedAt = date
        } else {
            guard let pausedAt = session.pauseStartedAt, date > pausedAt,
                  !session.closed.contains(where: { $0.id == newRevision }) else { return false }
            session.currentStart = date
            session.currentID = newRevision
            session.pauseStartedAt = nil
        }
        session.revision = newRevision
        sleepSession = session
        modifiedAt = date
        return true
    }

    public func finishingSleep(at date: Date) -> [CareEvent]? {
        guard kind == .sleep, end == nil, let session = sleepSession,
              session.isValid(rootID: id, rootStart: start, now: date) else { return nil }
        var intervals = session.closed
        if let currentStart = session.currentStart, let currentID = session.currentID, currentStart < date {
            intervals.append(.init(id: currentID, start: currentStart, end: date))
        }
        return intervals.map { interval in
            var result = self
            result.id = interval.id
            result.start = interval.start
            result.end = interval.end
            result.sleepSession = nil
            result.sleepPauseLocalOnly = nil
            result.sleepSessionID = id
            result.modifiedAt = date
            // A note stored on the active timer belongs to its root, not every interval.
            if interval.id != id { result.note = "" }
            return result
        }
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
        sleepPauseLocalOnly = nil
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
    public func adjustingActiveStart(to newStart: Date, now: Date = Date(),
                                     sleepRevision: UUID = UUID()) throws -> CareEvent
    {
        guard end == nil, kind == .sleep || kind == .breast else {
            throw ActiveTimerStartAdjustmentError.notActiveTimer
        }
        guard newStart.timeIntervalSinceReferenceDate.isFinite, newStart <= now else {
            throw ActiveTimerStartAdjustmentError.futureStart
        }

        var adjusted = self
        switch kind {
        case .sleep:
            if adjusted.sleepSession != nil {
                if let first = adjusted.sleepSession?.closed.first {
                    guard newStart < first.end else { throw ActiveTimerStartAdjustmentError.invalidDuration }
                    adjusted.sleepSession?.closed[0].start = newStart
                } else {
                    adjusted.sleepSession?.currentStart = newStart
                }
                adjusted.sleepSession?.revision = sleepRevision
            }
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
        if let sleepSession {
            guard kind == .sleep, end == nil, sleepSessionID == nil,
                  sleepSession.isValid(rootID: id, rootStart: start, now: now)
            else { throw EventValidationError.invalidSleepSession }
        }
        if sleepSessionID != nil, kind != .sleep || end == nil {
            throw EventValidationError.invalidSleepSession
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
    public var sleepSessionCount = 0
    public var averageSleepSessionSeconds: TimeInterval = 0
    public var longestContinuousSleepSeconds: TimeInterval = 0
    public var daytimeSleepSeconds: TimeInterval = 0
    public var nighttimeSleepSeconds: TimeInterval = 0
    public var sleepInterruptionCount = 0
    public var sleepInterruptionSeconds: TimeInterval = 0
    public var awakeWindowSeconds: [TimeInterval] = []
    public var bottleML = 0
    /// Volume of the last bottle that started today; nil when there was none.
    public var latestBottleML: Int?

    public init(events: [CareEvent], day: Date, calendar: Calendar = .current, now: Date = Date()) {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return }
        var sleeps: [SleepGroup: [Range<Date>]] = [:]
        var latestBottle: CareEvent?
        for event in events where event.start <= now {
            if event.kind == .sleep {
                let spans = event.sleepIntervals(asOf: now)
                if !spans.isEmpty {
                    let group = SleepGroup(babyID: event.babyID, sessionID: event.sleepSessionID ?? event.id)
                    sleeps[group, default: []].append(contentsOf: spans)
                }
            }
            guard event.start >= interval.start, event.start < interval.end else { continue }
            tally(event)
            if event.kind == .bottle, latestBottle.map({ Self.earlier($0, event) }) ?? true {
                latestBottle = event
            }
        }
        tallySleep(sleeps, day: interval, calendar: calendar)
        latestBottleML = latestBottle.map { max(0, $0.volumeML) }
    }

    private struct SleepGroup: Hashable {
        let babyID: UUID
        let sessionID: UUID
    }

    private mutating func tallySleep(
        _ groups: [SleepGroup: [Range<Date>]], day: DateInterval, calendar: Calendar
    ) {
        func clip(_ span: Range<Date>) -> Range<Date>? {
            let start = max(span.lowerBound, day.start)
            let end = min(span.upperBound, day.end)
            return start < end ? start ..< end : nil
        }
        let asleep = Self.union(groups.values.flatMap { $0.compactMap(clip) })
        sleepSeconds = Self.duration(asleep)
        longestContinuousSleepSeconds = asleep.map { $0.upperBound.timeIntervalSince($0.lowerBound) }.max() ?? 0

        // Civil 07:00–19:00 is a display convention, not an assessment of sleep.
        if let start = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: day.start),
           let end = calendar.date(bySettingHour: 19, minute: 0, second: 0, of: day.start)
        {
            daytimeSleepSeconds = asleep.reduce(0) { sum, span in
                sum + max(0, min(end, span.upperBound).timeIntervalSince(max(start, span.lowerBound)))
            }
        }
        nighttimeSleepSeconds = max(0, sleepSeconds - daytimeSleepSeconds)

        var sessionDurations: TimeInterval = 0
        var sessionSpans: [Range<Date>] = []
        for spans in groups.values {
            let intervals = Self.union(spans)
            guard let first = intervals.first, let last = intervals.last else { continue }
            let duration = Self.duration(intervals.compactMap(clip))
            if duration > 0 {
                sleepSessionCount += 1
                sessionDurations += duration
            }
            // Count the waking once, on its start day, but apportion its duration by day.
            for (left, right) in zip(intervals, intervals.dropFirst()) {
                let onset = left.upperBound
                if day.start <= onset, onset < day.end { sleepInterruptionCount += 1 }
                if let gap = clip(onset ..< right.lowerBound) {
                    sleepInterruptionSeconds += gap.upperBound.timeIntervalSince(gap.lowerBound)
                }
            }
            // A session may span the day without any sleep inside it. Its internal
            // pause still isn't an awake window between distinct sleep sessions.
            if let span = clip(first.lowerBound ..< last.upperBound) { sessionSpans.append(span) }
        }
        if sleepSessionCount > 0 {
            averageSleepSessionSeconds = sessionDurations / Double(sleepSessionCount)
        }
        let sessions = Self.union(sessionSpans)
        awakeWindowSeconds = zip(sessions, sessions.dropFirst()).map { left, right in
            right.lowerBound.timeIntervalSince(left.upperBound)
        }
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

    private static func duration(_ intervals: [Range<Date>]) -> TimeInterval {
        intervals.reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) }
    }

    private static func union(_ intervals: [Range<Date>]) -> [Range<Date>] {
        var merged: [Range<Date>] = []
        for span in intervals.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, span.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound ..< max(last.upperBound, span.upperBound)
            } else {
                merged.append(span)
            }
        }
        return merged
    }
}
