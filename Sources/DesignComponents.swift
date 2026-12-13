import SwiftUI

struct ActionTile: View {
    let title: String
    let subtitle: String
    let symbol: String
    let color: Color
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.cardContent) {
                Image(systemName: symbol).font(.title2).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(title).font(AppDesign.Typography.itemTitle)
                    Text(subtitle).font(AppDesign.Typography.note).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.actionMinimumHeight, alignment: .leading)
            .foregroundStyle(AppDesign.Palette.primaryText)
            .diaryCard(color: color, inset: AppDesign.Spacing.actionInset)
            .contentShape(RoundedRectangle(cornerRadius: AppDesign.Radius.card))
        }.buttonStyle(CardPressStyle()).accessibilityIdentifier(id)
    }
}

struct EventRow: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    let event: CareEvent
    let authorLabel: String?
    let referenceDate: Date?
    let action: () -> Void

    init(event: CareEvent, authorLabel: String? = nil, referenceDate: Date? = nil, action: @escaping () -> Void) {
        self.event = event
        self.authorLabel = authorLabel
        self.referenceDate = referenceDate
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                        Label(event.kind.label, systemImage: event.kind.symbol).font(AppDesign.Typography.itemTitle)
                        eventDetails
                        eventTiming
                    }.frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(alignment: .center, spacing: AppDesign.Spacing.row) {
                        Image(systemName: event.kind.symbol).font(.title3)
                            .frame(width: AppDesign.Metrics.minimumTouch, height: AppDesign.Metrics.minimumTouch)
                            .background(event.kind.tint, in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                            Text(event.kind.label).font(AppDesign.Typography.itemTitle)
                            eventDetails
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .trailing, spacing: AppDesign.Spacing.related) {
                            eventTiming
                        }
                        .multilineTextAlignment(.trailing)
                    }.frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                }
            }.foregroundStyle(AppDesign.Palette.primaryText).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("event.\(event.id.uuidString)")
        .accessibilityElement(children: .combine).accessibilityHint("Открыть запись")
    }

    @ViewBuilder
    private var eventDetails: some View {
        Text(event.detail).font(AppDesign.Typography.detail).foregroundStyle(.secondary)
        if let details = event.stoolDetails {
            HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.related) {
                if let color = details.color {
                    StoolSwatch(color: color)
                        .frame(width: 16, height: 10)
                        .accessibilityHidden(true)
                }
                Text(details.recordedLabels.joined(separator: " · "))
            }
            .font(AppDesign.Typography.note)
            .foregroundStyle(.secondary)

            if StoolObservationEngine.needsAttention(details) {
                Label("Обратите внимание", systemImage: "exclamationmark.triangle")
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(.secondary)
            }
        }
        if !event.note.isEmpty {
            Text(event.note).font(AppDesign.Typography.note).foregroundStyle(.secondary)
        }
        if let authorLabel, !authorLabel.isEmpty {
            Text(authorLabel).font(AppDesign.Typography.note).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var eventTiming: some View {
        let timing = timingLabel
        Text(timing.visible)
            .font(AppDesign.Typography.detail).monospacedDigit()
            .accessibilityLabel(Text(timing.spoken))
        if let recency {
            Text(recency).font(AppDesign.Typography.detail).foregroundStyle(.secondary)
        }
    }

    private var intervalEnd: Date? {
        guard let end = event.end else { return nil }
        return end > event.start || event.kind == .sleep || event.kind == .breast ? end : nil
    }

    private var timingLabel: (visible: String, spoken: String) {
        let crossesMidnight = intervalEnd.map { !calendar.isDate(event.start, inSameDayAs: $0) } ?? false
        let includesDay = crossesMidnight ||
            (referenceDate.map { !calendar.isDate(event.start, inSameDayAs: $0) } ?? false)
        let format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone).hour().minute()
        let start = event.start.formatted(includesDay ? format.day().month(.abbreviated) : format)
            .replacingOccurrences(of: " ", with: "\u{00A0}")

        if let end = intervalEnd {
            let endTime = end.formatted(crossesMidnight ? format.day().month(.abbreviated) : format)
                .replacingOccurrences(of: " ", with: "\u{00A0}")
            return ("\(start)\u{00A0}– \(endTime)", "Начало \(start), окончание \(endTime)")
        }
        if event.isActive {
            return ("С \(start)", "Начало \(start)")
        }
        return (start, "Время события \(start)")
    }

    private var recency: String? {
        guard let referenceDate, !event.isActive else { return nil }
        let date = intervalEnd ?? event.start
        let elapsed = referenceDate.timeIntervalSince(date)
        guard elapsed >= 0 else { return nil }

        let ago: String
        if elapsed < 60 {
            ago = "только что"
        } else if elapsed < 24 * 60 * 60 {
            ago = "\(durationText(elapsed)) назад"
        } else {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            ago = formatter.localizedString(for: date, relativeTo: referenceDate)
        }

        let age = ago.replacingOccurrences(of: " ", with: "\u{00A0}")
        return age.prefix(1).uppercased() + age.dropFirst()
    }
}
