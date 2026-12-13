import Foundation

struct StoolSource: Hashable, Sendable {
    let title: String
    let url: URL

    fileprivate init(_ title: String, _ url: String) {
        self.title = title
        self.url = URL(string: url)!
    }
}

struct StoolHistory: Equatable, Sendable {
    fileprivate(set) var hasRecentMucus = false
    fileprivate(set) var hasRecentWateryStool = false
    fileprivate(set) var hasColorTransition = false
    fileprivate(set) var hasPriorClearlyDifferentColor = false
}

struct StoolObservation: Equatable, Sendable {
    enum Level: Int, Sendable {
        case information, contact, urgent
    }

    enum Rule: String, Sendable {
        case blood, pale, black, possibleMeconium, recurrentMucus
        case mucusWithLooseStool, mucus, looseStool, firmStool, usualColor
        case wateryStool, repeatedWateryStoolUnderOneMonth
    }

    let level: Level
    let rule: Rule
    let message: String
    let sources: [StoolSource]
    let isHistorical: Bool
}

enum StoolObservationEngine {
    private struct Finding {
        let rule: StoolObservation.Rule
        let level: StoolObservation.Level
        let message: String
        let sources: [StoolSource]

        init(
            _ rule: StoolObservation.Rule,
            _ level: StoolObservation.Level,
            _ message: String,
            _ sources: [StoolSource]
        ) {
            self.rule = rule
            self.level = level
            self.message = message
            self.sources = sources
        }
    }

    private static let colors = StoolSource(
        "AAP: цвета стула",
        "https://www.healthychildren.org/English/ages-stages/baby/Pages/The-Many-Colors-of-Poop.aspx"
    )
    private static let newborn = StoolSource(
        "AAP: стул в первые дни",
        "https://www.healthychildren.org/English/ages-stages/baby/Pages/babys-first-days-bowel-movements-and-urination.aspx"
    )
    private static let paleStool = StoolSource(
        "AAP: бледный стул у младенцев",
        "https://doi.org/10.1542/peds.2024-070077"
    )
    private static let nappies = StoolSource(
        "NHS: смена подгузника",
        "https://www.nhs.uk/baby/caring-for-a-newborn/how-to-change-your-babys-nappy/"
    )
    private static let diarrhea = StoolSource(
        "AAP: диарея у младенцев",
        "https://www.healthychildren.org/english/ages-stages/baby/diapers-clothing/pages/diarrhea-in-babies.aspx"
    )
    private static let diarrheaSigns = StoolSource(
        "Seattle Children’s: диарея до года", "https://www.seattlechildrens.org/conditions/a-z/diarrhea-0-12-months/"
    )
    private static let bleeding = StoolSource(
        "Seattle Children’s: кровь в стуле", "https://www.seattlechildrens.org/conditions/a-z/stools---blood-in/"
    )
    private static let fever = StoolSource(
        "NICE: температура у детей до пяти лет",
        "https://www.nice.org.uk/guidance/ng143/chapter/Recommendations"
    )
    private static let urgentHelp = StoolSource(
        "NHS: когда нужна срочная помощь",
        "https://www.nhs.uk/baby/health/when-to-get-urgent-medical-help-for-babies-and-children-under-5/"
    )

    private static let rectalBleeding = StoolSource(
        "NHS: кровотечение из прямой кишки", "https://www.nhs.uk/symptoms/bleeding-from-the-bottom-rectal-bleeding/"
    )
    private static let jaundice = StoolSource(
        "NHS: желтуха у младенцев", "https://www.nhs.uk/conditions/jaundice-in-babies/"
    )

    static let safetyMessage = """
    Вызовите экстренную помощь, если ребёнка трудно или невозможно разбудить либо кровотечение сильное или не прекращается.

    Срочно обратитесь за медицинской помощью при выраженной вялости, отказе от кормлений, признаках обезвоживания \
    (например, заметно меньше мокрых подгузников) или температуре от 38 °C у ребёнка младше 3 месяцев.
    """
    static let safetySources = [urgentHelp, rectalBleeding, fever, bleeding, diarrheaSigns]

    static func needsAttention(_ details: StoolDetails) -> Bool {
        details.color == .red || details.color == .pale || details.color == .gray || details.color == .black ||
            details.containsBlood == true || details.containsMucus == true ||
            details.consistency == .watery ||
            details.consistency == .firm || details.consistency == .hardDry
    }

    static func needsHistory(for event: CareEvent, baby: Baby?, calendar: Calendar) -> Bool {
        guard let details = event.stoolDetails else { return false }
        if needsColorHistory(for: event, baby: baby, calendar: calendar) {
            return true
        }
        switch details.consistency {
        case .watery:
            return age(at: event, baby: baby, calendar: calendar)?.underOneMonth == true
        case .loose:
            return false
        default:
            return details.containsMucus == true
        }
    }

    static func needsColorHistory(for event: CareEvent, baby: Baby?, calendar: Calendar) -> Bool {
        guard event.stoolDetails?.color == .black,
              let age = age(at: event, baby: baby, calendar: calendar) else { return false }
        return (0 ..< 3).contains(age.days)
    }

    static func history(for event: CareEvent, events: [CareEvent]) -> StoolHistory {
        var history = StoolHistory()
        var earliestBlack: Date?
        var latestOther: Date?

        for (index, previous) in events.enumerated() {
            if index.isMultiple(of: 256), Task.isCancelled {
                return StoolHistory()
            }
            guard previous.id != event.id, previous.babyID == event.babyID, previous.start < event.start,
                  let details = previous.stoolDetails else { continue }

            // A rolling day links nearby observations without inferring a pattern across gaps.
            if event.start.timeIntervalSince(previous.start) <= 86400 {
                history.hasRecentMucus = history.hasRecentMucus || details.containsMucus == true
                history.hasRecentWateryStool = history.hasRecentWateryStool || details.consistency == .watery
            }
            switch details.color {
            case .black:
                earliestBlack = min(earliestBlack ?? previous.start, previous.start)
            case .yellow, .mustard, .brown, .green:
                history.hasPriorClearlyDifferentColor = true
                latestOther = max(latestOther ?? previous.start, previous.start)
            case .darkGreen:
                latestOther = max(latestOther ?? previous.start, previous.start)
            case .none, .unknown, .gray, .pale, .red:
                break
            }
        }

        if let earliestBlack, let latestOther {
            history.hasColorTransition = earliestBlack < latestOther
        }

        return history
    }

    static func evaluate(
        event: CareEvent, baby: Baby?, history: StoolHistory = .init(), now: Date = Date(),
        calendar: Calendar = .current
    ) -> StoolObservation? {
        guard let details = event.stoolDetails else { return nil }
        let historical = event.start < calendar.startOfDay(for: now)
        let age = age(at: event, baby: baby, calendar: calendar)
        var findings = colorFindings(details, age: age?.days, history: history, historical: historical)
        if let mucus = mucusFinding(details, history: history) {
            findings.append(mucus)
        }
        let repeatedUnderOneMonth = history.hasRecentWateryStool && age?.underOneMonth == true
        if details.consistency != .loose || findings.isEmpty,
           let consistency = consistencyFinding(details.consistency, repeatedUnderOneMonth: repeatedUnderOneMonth)
        {
            findings.append(consistency)
        }

        if findings.isEmpty {
            switch details.color {
            case .darkGreen, .green, .yellow, .mustard, .brown:
                findings.append(Finding(
                    .usualColor, .information,
                    "Жёлтые, горчичные, коричневые и зелёные оттенки стула обычны и зависят от питания.",
                    [colors, nappies]
                ))
            default:
                return nil
            }
        }

        // Order by urgency, retaining the first rule for ties and all observed findings.
        let ordered = findings.enumerated().sorted {
            if $0.element.level == $1.element.level {
                return $0.offset < $1.offset
            }
            return $0.element.level.rawValue > $1.element.level.rawValue
        }.map(\.element)
        guard let primary = ordered.first else { return nil }
        var messages = ordered.map(\.message)
        var sources = ordered.flatMap(\.sources)
        if details.consistency == .watery || details.consistency == .loose {
            messages
                .append(
                    "При внезапном учащении или усилении водянистости стула свяжитесь с врачом, а если ребёнку 3 месяца или меньше — сразу."
                )
            sources.append(diarrhea)
        }
        var seenSources = Set<StoolSource>()

        return StoolObservation(
            level: primary.level, rule: primary.rule,
            message: messages.joined(separator: "\n\n"),
            sources: sources.filter { seenSources.insert($0).inserted }, isHistorical: historical
        )
    }

    private static func colorFindings(_ details: StoolDetails, age: Int?, history: StoolHistory,
                                      historical: Bool) -> [Finding]
    {
        var findings: [Finding] = []
        if details.containsBlood == true || details.color == .red {
            let message = historical
                ? "Если недавний эпизод крови или красного цвета стула ещё не оценивал врач, срочно обратитесь к нему, не дожидаясь повтора."
                : "Кровь или красный цвет стула — повод срочно обратиться к врачу."
            findings.append(Finding(.blood, .urgent, message, [bleeding, rectalBleeding, colors]))
        }
        switch details.color {
        case .pale, .gray:
            let message = historical
                ? "Если белёсый или серый стул ещё не оценивал врач, свяжитесь с ним как можно скорее, не ждите повторения или желтухи."
                : "При белёсом или сером стуле свяжитесь с врачом сразу, чтобы ребёнка осмотрели сегодня. " +
                "Не ждите повтора или желтухи, даже в первые дни жизни."
            findings.append(Finding(.pale, .contact, message, [paleStool, jaundice, colors]))
        case .black:
            if age.map({ (0 ..< 3).contains($0) }) == true, !history.hasColorTransition,
               !history.hasPriorClearlyDifferentColor
            {
                let message = historical
                    ?
                    "В первые дни чёрный стул может быть меконием. Если эпизод недавний, при сомнении или почернении после смены цвета " +
                    "срочно обратитесь к врачу, не дожидаясь повтора."
                    : "В первые дни чёрный стул может быть меконием. " +
                    "При сомнении или если стул снова почернел после смены цвета, срочно обратитесь к врачу."
                findings.append(Finding(.possibleMeconium, .information, message, [newborn, colors]))
            } else {
                let message = historical
                    ? "Если недавний эпизод чёрного стула ещё не оценивал врач, срочно обратитесь к нему, не дожидаясь повтора."
                    : "Из-за чёрного стула, особенно дегтеобразного, срочно обратитесь к врачу."
                findings.append(Finding(.black, .urgent, message, [colors, newborn]))
            }
        default:
            break
        }

        return findings
    }

    private static func consistencyFinding(_ consistency: StoolConsistency?, repeatedUnderOneMonth: Bool) -> Finding? {
        switch consistency {
        case .watery where repeatedUnderOneMonth:
            Finding(
                .repeatedWateryStoolUnderOneMonth, .contact,
                "В дневнике за предыдущие сутки уже есть запись о водянистом стуле. " +
                    "Если это необычная перемена для ребёнка младше месяца, обратитесь срочно.",
                [diarrhea, diarrheaSigns]
            )
        case .watery:
            Finding(
                .wateryStool, .information,
                "Если ребёнку меньше месяца и необычно водянистый стул повторяется, обратитесь срочно.",
                [diarrhea, diarrheaSigns]
            )
        case .loose:
            Finding(
                .looseStool, .information,
                "При грудном вскармливании привычный жидкий стул может быть обычным.", [
                    newborn,
                    diarrhea,
                    diarrheaSigns,
                ]
            )
        case .firm, .hardDry:
            Finding(
                .firmStool, .information,
                "Плотный или сухой стул может быть признаком запора. Одна лишь частота стула не определяет запор.", [
                    newborn,
                    nappies,
                ]
            )
        default:
            nil
        }
    }

    private static func mucusFinding(_ details: StoolDetails, history: StoolHistory) -> Finding? {
        guard details.containsMucus == true else { return nil }
        let advice = "Если слизи много или она появилась на фоне диареи, обратитесь срочно."
        if details.consistency == .watery || details.consistency == .loose {
            let stool = details.consistency == .watery ? "водянистый" : "жидкий"
            return Finding(
                .mucusWithLooseStool, .contact, "Слизь и \(stool) стул стоит обсудить с педиатром. \(advice)", [
                    newborn,
                    diarrheaSigns,
                ]
            )
        }
        if history.hasRecentMucus {
            return Finding(
                .recurrentMucus,
                .contact,
                "Повторное появление слизи стоит обсудить с педиатром. \(advice)",
                [newborn, diarrheaSigns]
            )
        }

        return Finding(
            .mucus, .information,
            "Если слизь уже появлялась раньше или сохраняется, свяжитесь с педиатром. \(advice)", [
                newborn,
                diarrheaSigns,
            ]
        )
    }

    private static func age(at event: CareEvent, baby: Baby?, calendar: Calendar) -> (days: Int, underOneMonth: Bool)? {
        guard let baby, baby.id == event.babyID, baby.birthDateConfirmed, let day = baby.birthDay else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard let birthday = day.date(calendar: gregorian),
              CivilDay(date: birthday, timeZone: gregorian.timeZone) == day
        else { return nil }

        let eventDay = gregorian.startOfDay(for: event.start)
        guard eventDay >= birthday,
              let days = gregorian.dateComponents([.day], from: birthday, to: eventDay).day,
              let month = gregorian.date(byAdding: .month, value: 1, to: birthday)
        else { return nil }

        return (days, eventDay < month)
    }
}
