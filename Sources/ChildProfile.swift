import Foundation

public extension Baby {
    func ageLabel(now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard birthDateConfirmed else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = birthTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? calendar.timeZone
        let day = birthDay ?? CivilDay(date: birthDate, timeZone: gregorian.timeZone)
        let start: Date
        let end: Date
        let days: Int
        if let birth = birthTime?.date(on: day, calendar: gregorian) {
            start = birth
            end = max(now, birth)
            let minutes = Int(end.timeIntervalSince(start) / 60)
            days = minutes / 1440
            if days == 0 {
                return Duration.seconds(end.timeIntervalSince(start)).formatted(
                    .units(
                        allowed: [.hours, .minutes], width: .narrow,
                        fractionalPart: .hide(rounded: .towardZero)
                    )
                )
            }
        } else {
            guard let birthday = day.date(calendar: gregorian) else { return nil }
            end = gregorian.startOfDay(for: now)
            start = min(birthday, end)
            days = gregorian.dateComponents([.day], from: start, to: end).day ?? 0
        }
        if days < 7 {
            return String(localized: "\(days) дн.")
        }
        let parts = gregorian.dateComponents([.year, .month], from: start, to: end)
        let years = parts.year ?? 0
        let months = parts.month ?? 0
        if years == 0, months == 0 {
            return String(localized: "\(days / 7) нед. \(days % 7) дн.")
        }
        if years == 0 {
            return String(localized: "\(months) мес.")
        }
        return months == 0 ? String(localized: "\(years) г.") : String(localized: "\(years) г. \(months) мес.")
    }

    func displayedBirthDate(calendar: Calendar = .current) -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return birthDay?.date(calendar: gregorian) ?? birthDate
    }
}

public enum MeasurementType: String, Codable, CaseIterable, Sendable {
    case weight, height, headCircumference
    public var label: String {
        switch self {
        case .weight: String(localized: "Вес")
        case .height: String(localized: "Рост")
        case .headCircumference: String(localized: "Окружность головы")
        }
    }

    public var unit: String {
        self == .weight ? String(localized: "г") : String(localized: "см")
    }
}

public enum ChildProfileError: Error, LocalizedError {
    case emptyName, futureBirthday, invalidBirthTime, invalidMeasurement, futureMeasurement, missingConfirmedBirthday,
         conflict
    public var errorDescription: String? {
        switch self {
        case .conflict: String(localized: "Запись изменилась или удалена на другом устройстве. Откройте её снова.")
        case .emptyName: String(localized: "Введите имя ребёнка.")
        case .futureBirthday: String(localized: "Дата и время рождения не могут быть в будущем.")
        case .invalidBirthTime: String(
                localized: "Это время недоступно для выбранной даты. Проверьте дату и время рождения."
            )
        case .invalidMeasurement: String(localized: "Введите положительное конечное значение.")
        case .futureMeasurement: String(localized: "Дата измерения не может быть в будущем.")
        case .missingConfirmedBirthday: String(
                localized: "Укажите дату рождения, чтобы сохранить измерения при рождении."
            )
        }
    }
}

public struct ChildMeasurement: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    public var babyID: UUID
    public var type: MeasurementType
    public var measuredAt: Date
    /// Weight is stored in grams; height and head circumference in centimetres.
    public var value: Double
    public var createdAt: Date
    public var modifiedAt: Date
    public var note: String?

    public init(id: UUID = UUID(), babyID: UUID, type: MeasurementType, measuredAt: Date = Date(),
                value: Double, createdAt: Date = Date(), modifiedAt: Date = Date(), note: String? = nil)
    {
        self.id = id
        self.babyID = babyID
        self.type = type
        self.measuredAt = measuredAt
        self.value = value
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.note = note
    }

    public func validate(now: Date = Date()) throws {
        guard value.isFinite, value > 0 else { throw ChildProfileError.invalidMeasurement }
        guard measuredAt <= now else { throw ChildProfileError.futureMeasurement }
    }

    public static func editorText(value: Double, locale: Locale = .current) -> String {
        value.formatted(.number.locale(locale).grouping(.never).precision(.significantDigits(1 ... 17)))
    }

    public static func editorValue(_ text: String, locale: Locale = .current) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let decimalSeparator = locale.decimalSeparator ?? "."
        let normalized = if decimalSeparator != ".", trimmed.filter({ $0 == "." }).count == 1,
                            !trimmed.contains(decimalSeparator)
        {
            trimmed.replacingOccurrences(of: ".", with: decimalSeparator)
        } else if decimalSeparator == ".", trimmed.filter({ $0 == "," }).count == 1,
                  !trimmed.contains(".")
        {
            trimmed.replacingOccurrences(of: ",", with: ".")
        } else {
            trimmed
        }
        guard hasFullNumberSyntax(normalized, decimalSeparator: decimalSeparator) else { return nil }
        return try? FloatingPointFormatStyle<Double>.number.locale(locale).parseStrategy.parse(normalized)
    }

    private static func hasFullNumberSyntax(_ text: String, decimalSeparator: String) -> Bool {
        guard !decimalSeparator.isEmpty else { return false }
        var mantissa = text[...]
        var exponent: Substring?
        if let index = mantissa.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            exponent = mantissa[mantissa.index(after: index)...]
            mantissa = mantissa[..<index]
        }
        if let exponent {
            var digits = exponent
            if digits.first == "+" || digits.first == "-" {
                digits = digits.dropFirst()
            }
            guard !digits.isEmpty, digits.allSatisfy(isDecimalDigit) else { return false }
        }
        if mantissa.first == "+" || mantissa.first == "-" {
            mantissa = mantissa.dropFirst()
        }
        let components = String(mantissa).components(separatedBy: decimalSeparator)
        guard components.count <= 2,
              components.allSatisfy({ $0.allSatisfy(isDecimalDigit) })
        else { return false }
        return components.contains { !$0.isEmpty }
    }

    /// Unicode decimal digits only; `isWholeNumber` also accepts superscripts that ICU truncates.
    private static func isDecimalDigit(_ character: Character) -> Bool {
        character.unicodeScalars.count == 1
            && character.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains)
    }

    public static func convertedWeightText(
        _ text: String, toKilograms: Bool, locale: Locale = .current
    ) -> String? {
        guard let number = editorValue(text, locale: locale) else { return nil }
        return editorText(value: number * (toKilograms ? 0.001 : 1000), locale: locale)
    }

    public static func newestFirst(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.measuredAt != rhs.measuredAt {
            return lhs.measuredAt > rhs.measuredAt
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
