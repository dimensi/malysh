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
    enum Field: String, Hashable, Sendable {
        case color, consistency, blood, mucus
    }

    enum Level: Int, Sendable {
        case information, contact, urgent
    }

    enum Rule: String, Sendable {
        case blood, pale, black, possibleMeconium, recurrentMucus
        case mucusWithLooseStool, mucus, looseStool, firmStool
        case wateryStool, repeatedWateryStoolUnderOneMonth
    }

    let field: Field
    let rule: Rule
    let level: Level
    let message: String
    let explanation: String
    let sources: [StoolSource]
    let isHistorical: Bool

    fileprivate init(
        _ field: Field, _ rule: Rule, _ level: Level, _ message: String,
        explanation: String, sources: [StoolSource], historical: Bool
    ) {
        self.field = field
        self.rule = rule
        self.level = level
        self.message = message
        self.explanation = explanation
        self.sources = sources
        isHistorical = historical
    }
}

enum StoolObservationEngine {
    private static var colors: StoolSource {
        StoolSource(
            String(localized: "AAP: цвета стула"),
            "https://www.healthychildren.org/English/ages-stages/baby/Pages/The-Many-Colors-of-Poop.aspx"
        )
    }

    private static var newborn: StoolSource {
        StoolSource(
            String(localized: "AAP: стул в первые дни"),
            "https://www.healthychildren.org/English/ages-stages/baby/Pages/babys-first-days-bowel-movements-and-urination.aspx"
        )
    }

    private static var paleStool: StoolSource {
        StoolSource(
            String(localized: "AAP: бледный стул у младенцев"),
            "https://doi.org/10.1542/peds.2024-070077"
        )
    }

    private static var nappies: StoolSource {
        StoolSource(
            String(localized: "NHS: смена подгузника"),
            "https://www.nhs.uk/baby/caring-for-a-newborn/how-to-change-your-babys-nappy/"
        )
    }

    private static var diarrhea: StoolSource {
        StoolSource(
            String(localized: "AAP: диарея у младенцев"),
            "https://www.healthychildren.org/english/ages-stages/baby/diapers-clothing/pages/diarrhea-in-babies.aspx"
        )
    }

    private static var diarrheaSigns: StoolSource {
        StoolSource(
            String(localized: "Seattle Children’s: диарея до года"),
            "https://www.seattlechildrens.org/conditions/a-z/diarrhea-0-12-months/"
        )
    }

    private static var bleeding: StoolSource {
        StoolSource(
            String(localized: "Seattle Children’s: кровь в стуле"),
            "https://www.seattlechildrens.org/conditions/a-z/stools---blood-in/"
        )
    }

    private static var fever: StoolSource {
        StoolSource(
            String(localized: "NHS: температура у детей"),
            "https://www.nhs.uk/symptoms/fever-in-children/"
        )
    }

    private static var urgentHelp: StoolSource {
        StoolSource(
            String(localized: "NHS: когда нужна срочная помощь"),
            "https://www.nhs.uk/baby/health/when-to-get-urgent-medical-help-for-babies-and-children-under-5/"
        )
    }

    private static var rectalBleeding: StoolSource {
        StoolSource(
            String(localized: "NHS: кровотечение из прямой кишки"),
            "https://www.nhs.uk/symptoms/bleeding-from-the-bottom-rectal-bleeding/"
        )
    }

    private static var jaundice: StoolSource {
        StoolSource(
            String(localized: "NHS: желтуха у младенцев"),
            "https://www.nhs.uk/conditions/jaundice-in-babies/"
        )
    }

    static var safetyMessage: String {
        String(localized: """
        Вызовите экстренную помощь, если ребёнка трудно или невозможно разбудить либо кровотечение сильное или не прекращается.

        Срочно обратитесь за медицинской помощью при выраженной вялости, отказе от кормлений, признаках обезвоживания \
        (например, заметно меньше мокрых подгузников) или температуре от 38 °C у ребёнка младше 3 месяцев.
        """)
    }

    static var safetySources: [StoolSource] {
        [urgentHelp, rectalBleeding, fever, bleeding, diarrheaSigns]
    }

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
    ) -> [StoolObservation] {
        guard let details = event.stoolDetails else { return [] }
        let historical = event.start < calendar.startOfDay(for: now)
        let age = age(at: event, baby: baby, calendar: calendar)
        let blood = details.containsBlood == true && details.color != .red
            ? bleedingObservation(field: .blood, historical: historical) : nil
        let color = colorObservation(details, age: age?.days, history: history, historical: historical)
        let mucus = mucusObservation(details, history: history, historical: historical)
        let consistency = consistencyObservation(
            details.consistency,
            repeatedUnderOneMonth: history.hasRecentWateryStool && age?.underOneMonth == true,
            hasOtherConcern: blood != nil || mucus != nil || (color != nil && color?.rule != .possibleMeconium),
            historical: historical
        )

        // Stable sort preserves precedence for equal levels.
        return [blood, color, mucus, consistency].compactMap(\.self).sorted {
            $0.level.rawValue > $1.level.rawValue
        }
    }

    private static func bleedingObservation(field: StoolObservation.Field, historical: Bool) -> StoolObservation {
        let red = field == .color
        let message = if red {
            if historical {
                String(
                    localized: "Если недавний эпизод красного стула врач ещё не оценивал, обратитесь срочно, не дожидаясь повтора."
                )
            } else {
                String(localized: "Из-за красного стула срочно обратитесь к врачу.")
            }
        } else if historical {
            String(
                localized: "Если недавний эпизод крови в стуле врач ещё не оценивал, обратитесь срочно, не дожидаясь повтора."
            )
        } else {
            String(localized: "Из-за крови в стуле срочно обратитесь к врачу.")
        }

        return StoolObservation(
            field, .blood, .urgent, message,
            explanation: red
                ? String(
                    localized: "Пища и лекарства иногда окрашивают стул в красный, но по одному оттенку нельзя надёжно исключить кровь."
                )
                : String(
                    localized: "Даже небольшие прожилки крови стоит описать врачу: важно, были ли они на поверхности или смешаны со стулом."
                ),
            sources: red ? [bleeding, colors] : [bleeding, rectalBleeding], historical: historical
        )
    }

    private static func colorObservation(_ details: StoolDetails, age: Int?, history: StoolHistory,
                                         historical: Bool) -> StoolObservation?
    {
        switch details.color {
        case .red:
            return bleedingObservation(field: .color, historical: historical)
        case .pale, .gray:
            let message = historical
                ? String(
                    localized: "Если белёсый или серый стул врач ещё не оценивал, свяжитесь с ним как можно скорее."
                )
                : String(
                    localized: "При белёсом или сером стуле свяжитесь с врачом сразу, чтобы ребёнка осмотрели сегодня."
                )
            return StoolObservation(
                .color, .pale, .contact, message,
                explanation: String(
                    localized: "Такой оттенок может означать, что в стул поступает мало жёлчи. Даже в первые дни жизни не ждите повтора или желтухи."
                ),
                sources: [paleStool, jaundice, colors], historical: historical
            )
        case .black:
            if age.map({ (0 ..< 3).contains($0) }) == true, !history.hasColorTransition,
               !history.hasPriorClearlyDifferentColor
            {
                let advice = historical
                    ? String(
                        localized: "Если цвет уже менялся или вы сомневаетесь, обратитесь к врачу срочно, не дожидаясь повтора."
                    )
                    : String(localized: "Если цвет уже менялся или вы сомневаетесь, срочно обратитесь к врачу.")
                return StoolObservation(
                    .color, .possibleMeconium, .information,
                    String(
                        localized: "В первые дни чёрный стул может быть меконием — первым стулом малыша. \(advice)"
                    ),
                    explanation: String(
                        localized: "Меконий обычно густой и липкий. В первые дни его сменяет более светлый стул."
                    ),
                    sources: [newborn, colors, bleeding], historical: historical
                )
            }
            let message: String
            if age == nil {
                let advice = historical
                    ?
                    String(
                        localized: "Если врач ещё не оценивал недавний эпизод, обратитесь срочно, не дожидаясь повтора."
                    )
                    : String(localized: "Если меконий уже отошёл или вы не уверены, срочно обратитесь к врачу.")
                message = String(localized: "В первые дни чёрный стул может быть меконием. \(advice)")
            } else if historical {
                message = String(
                    localized: "Если недавний эпизод чёрного стула врач ещё не оценивал, обратитесь срочно, не дожидаясь повтора."
                )
            } else if let age, age < 3 {
                message = history.hasColorTransition
                    ? String(localized: "Стул снова стал чёрным после смены цвета. Срочно обратитесь к врачу.")
                    : String(localized: "Стул стал чёрным после смены цвета. Срочно обратитесь к врачу.")
            } else {
                message = String(
                    localized: "Срочно обратитесь к врачу. После первых дней жизни чёрный стул может быть признаком кровотечения."
                )
            }
            return StoolObservation(
                .color, .black, .urgent, message,
                explanation: String(
                    localized: "Расскажите врачу, был ли стул липким и похожим на дёготь и какой цвет был до этого."
                ),
                sources: [bleeding, colors, newborn], historical: historical
            )
        default:
            return nil
        }
    }

    private static func consistencyObservation(
        _ consistency: StoolConsistency?, repeatedUnderOneMonth: Bool, hasOtherConcern: Bool, historical: Bool
    ) -> StoolObservation? {
        let changeAdvice = String(
            localized: "Если стул резко участился или стал более водянистым, свяжитесь с врачом. Если ребёнку 3 месяца или меньше — сразу."
        )
        switch consistency {
        case .watery where repeatedUnderOneMonth:
            return StoolObservation(
                .consistency, .repeatedWateryStoolUnderOneMonth, .contact,
                String(
                    localized: """
                    За сутки до этой записи вы уже отмечали водянистый стул. Если стул стал чаще или водянистее \
                    обычного, сразу обратитесь к врачу.
                    """
                ),
                explanation: String(
                    localized: """
                    У малышей младше месяца важно следить, не стало ли меньше мокрых подгузников: это может быть \
                    признаком обезвоживания.
                    """
                ),
                sources: [diarrhea, diarrheaSigns], historical: historical
            )
        case .watery:
            return StoolObservation(
                .consistency, .wateryStool, .information,
                String(
                    localized: "Если необычно водянистый стул повторяется у ребёнка младше месяца, обратитесь срочно. \(changeAdvice)"
                ),
                explanation: String(
                    localized: "При водянистом стуле полезно отмечать, как часто он бывает и не стало ли меньше мокрых подгузников."
                ),
                sources: [diarrhea, diarrheaSigns], historical: historical
            )
        case .loose where hasOtherConcern:
            return StoolObservation(
                .consistency, .looseStool, .information, changeAdvice,
                explanation: String(
                    localized: "Одна запись о жидком стуле не показывает, изменилась ли его частота или консистенция по сравнению с привычной."
                ),
                sources: [diarrhea, diarrheaSigns],
                historical: historical
            )
        case .firm, .hardDry:
            return StoolObservation(
                .consistency, .firmStool, .information,
                String(localized: "Плотный или сухой стул может быть признаком запора."),
                explanation: String(
                    localized: "Редкий стул сам по себе не означает запора. Важно, остаётся ли стул мягким и легко ли он отходит."
                ),
                sources: [newborn, nappies], historical: historical
            )
        default:
            return nil
        }
    }

    private static func mucusObservation(
        _ details: StoolDetails, history: StoolHistory, historical: Bool
    ) -> StoolObservation? {
        guard details.containsMucus == true else { return nil }
        let advice = String(localized: "Если слизи много или она появилась на фоне диареи, обратитесь срочно.")
        if details.consistency == .watery || details.consistency == .loose {
            let message = details.consistency == .watery
                ? String(localized: "Слизь и водянистый стул стоит обсудить с педиатром. \(advice)")
                : String(localized: "Слизь и жидкий стул стоит обсудить с педиатром. \(advice)")
            return StoolObservation(
                .mucus, .mucusWithLooseStool, .contact, message,
                explanation: String(
                    localized: "Врачу полезно знать, сколько было слизи и изменились ли частота стула и его консистенция."
                ),
                sources: [newborn, diarrheaSigns], historical: historical
            )
        }
        if history.hasRecentMucus {
            return StoolObservation(
                .mucus, .recurrentMucus, .contact,
                String(localized: "Повторное появление слизи стоит обсудить с педиатром. \(advice)"),
                explanation: String(localized: "Слизь была отмечена и в другой записи за 24 часа до этого эпизода."),
                sources: [newborn, diarrheaSigns], historical: historical
            )
        }

        return StoolObservation(
            .mucus, .mucus, .information,
            String(localized: "Если слизь уже появлялась раньше или сохраняется, свяжитесь с педиатром. \(advice)"),
            explanation: String(localized: "Отметка в дневнике показывает наличие слизи, но не её объём и не причину."),
            sources: [newborn, diarrheaSigns], historical: historical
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
