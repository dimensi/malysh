import SwiftUI

struct StoolDetailsSections: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var colorColumnWidth: CGFloat = 96
    @ScaledMetric(relativeTo: .caption) private var consistencyColumnWidth: CGFloat = 128
    @Binding var event: CareEvent
    let store: AppStore
    let observationContext: StoolObservationContext

    var body: some View {
        let observations = observationContext.observations(for: event, store: store, calendar: calendar)

        Section {
            LazyVGrid(columns: columns(minimum: colorColumnWidth), spacing: AppDesign.Spacing.related) {
                ForEach(colors, id: \.self) { color in
                    choice(
                        color == .pale ? String(localized: "Белёсый") : color.label,
                        accessibilityTitle: color.label,
                        selected: event.stoolDetails?.color == color,
                        id: "stool.color.\(color.isUnknown ? "unknown" : color.code)"
                    ) {
                        toggle(color, at: \.color)
                    } illustration: {
                        StoolSwatch(color: color).frame(width: 44, height: 44)
                    }
                }
            }
            hint(for: .color, in: observations)
        } header: {
            Text("Цвет стула")
        }

        Section("Консистенция") {
            LazyVGrid(columns: columns(minimum: consistencyColumnWidth), spacing: AppDesign.Spacing.related) {
                ForEach(consistencies, id: \.self) { consistency in
                    choice(
                        consistency == .mushy ? String(localized: "Кашице\u{00AD}образный") : consistency.label,
                        accessibilityTitle: consistency.label,
                        selected: event.stoolDetails?.consistency == consistency,
                        id: "stool.consistency.\(consistency.isUnknown ? "unknown" : consistency.code)"
                    ) {
                        toggle(consistency, at: \.consistency)
                    } illustration: {
                        StoolConsistencySample(consistency: consistency).frame(width: 64, height: 32)
                    }
                }
            }
            hint(for: .consistency, in: observations)
        }

        Section {
            observation("Заметна кровь", at: \.containsBlood, id: "stool.blood")
            hint(for: .blood, in: observations)
            observation("Заметна слизь", at: \.containsMucus, id: "stool.mucus")
            hint(for: .mucus, in: observations)
        } header: {
            Text("Наблюдения")
        } footer: {
            Text("Все поля необязательные. Чтобы снять отметку, нажмите на выбранный вариант ещё раз.")
        }
    }

    @ViewBuilder
    private func hint(for field: StoolObservation.Field, in observations: [StoolObservation]) -> some View {
        if let observation = observations.first(where: { $0.field == field }) {
            StoolObservationHint(observation: observation)
        }
    }

    private var colors: [StoolColor] {
        if let color = event.stoolDetails?.color, case .unknown = color {
            return StoolColor.allCases + [color]
        }

        return StoolColor.allCases
    }

    private var consistencies: [StoolConsistency] {
        if let consistency = event.stoolDetails?.consistency, case .unknown = consistency {
            return StoolConsistency.allCases + [consistency]
        }

        return StoolConsistency.allCases
    }

    private func columns(minimum: CGFloat) -> [GridItem] {
        let size: GridItem.Size = dynamicTypeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: minimum)
        return [GridItem(size, spacing: AppDesign.Spacing.related, alignment: .top)]
    }

    private func choice(
        _ title: String,
        accessibilityTitle: String? = nil,
        selected: Bool,
        id: String,
        action: @escaping () -> Void,
        @ViewBuilder illustration: () -> some View
    ) -> some View {
        Button(action: action) {
            let isAccessibilitySize = dynamicTypeSize.isAccessibilitySize
            let layout = isAccessibilitySize
                ? AnyLayout(HStackLayout(spacing: AppDesign.Spacing.group))
                : AnyLayout(VStackLayout(spacing: AppDesign.Spacing.related))
            let outline = RoundedRectangle(cornerRadius: AppDesign.Radius.card)

            layout {
                illustration().accessibilityHidden(true)
                Text(title)
                    .font(AppDesign.Typography.note)
                    .multilineTextAlignment(isAccessibilitySize ? .leading : .center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(
                maxWidth: .infinity,
                minHeight: AppDesign.Metrics.minimumTouch,
                alignment: isAccessibilitySize ? .leading : .center
            )
            .padding(AppDesign.Spacing.group)
            .padding(.trailing, isAccessibilitySize ? 24 : 0)
            .background(selected ? AppDesign.Palette.accent.opacity(0.10) : .clear, in: outline)
            .overlay {
                if selected {
                    outline.strokeBorder(AppDesign.Palette.accent, lineWidth: 1.5)
                }
            }
            .overlay(alignment: isAccessibilitySize ? .trailing : .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(AppDesign.Palette.onAccent, AppDesign.Palette.accent)
                        .padding(AppDesign.Spacing.group)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(accessibilityTitle ?? title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(Text(selected ? "Снять отметку" : "Отметить"))
        .accessibilityIdentifier(id)
    }

    private func observation(_ title: LocalizedStringKey, at key: WritableKeyPath<StoolDetails, Bool?>,
                             id: String) -> some View
    {
        let value = event.stoolDetails?[keyPath: key]

        return Button {
            toggle(true, at: key)
        } label: {
            HStack(spacing: AppDesign.Spacing.row) {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(title)
                    if value == false {
                        Text("Не замечена")
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
                Image(systemName: value == true ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(value == true ? AppDesign.Palette.accent : AppDesign.Palette.secondaryText)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(observationAccessibilityValue(value))
        .accessibilityAddTraits(value == true ? .isSelected : [])
        .accessibilityHint(Text(value == true ? "Снять отметку" : "Отметить"))
        .accessibilityIdentifier(id)
    }

    private func observationAccessibilityValue(_ value: Bool?) -> Text {
        if value == false {
            return Text("Не замечена")
        }
        if value == nil {
            return Text("Не указано")
        }
        return Text(verbatim: "")
    }

    private func toggle<Value: Equatable>(_ value: Value, at key: WritableKeyPath<StoolDetails, Value?>) {
        var details = event.stoolDetails ?? StoolDetails()
        details[keyPath: key] = details[keyPath: key] == value ? nil : value
        event.stoolDetails = details.isEmpty ? nil : details
    }
}

struct StoolSwatch: View {
    let color: StoolColor

    var body: some View {
        Circle()
            .fill(sampleFill)
            .overlay {
                Circle().strokeBorder(AppDesign.Palette.primaryText.opacity(0.24))
            }
    }

    private var sampleFill: Color {
        if color.isUnknown {
            return AppDesign.Palette.secondaryText.opacity(0.18)
        }

        return Color("StoolSample-\(color.code)")
    }
}

private struct StoolConsistencySample: View {
    let consistency: StoolConsistency

    var body: some View {
        if consistency.isUnknown {
            Text("?").foregroundStyle(.secondary)
        } else {
            Image("StoolConsistency-\(consistency.code)")
                .renderingMode(.original)
        }
    }
}

private extension StoolColor {
    var isUnknown: Bool {
        if case .unknown = self {
            return true
        }
        return false
    }
}

private extension StoolConsistency {
    var isUnknown: Bool {
        if case .unknown = self {
            return true
        }
        return false
    }
}
