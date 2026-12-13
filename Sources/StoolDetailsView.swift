import SwiftUI

struct StoolDetailsSections: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var colorColumnWidth: CGFloat = 90
    @ScaledMetric(relativeTo: .caption) private var consistencyColumnWidth: CGFloat = 128
    @State private var lastEditedGroup: EditedGroup?
    @Binding var event: CareEvent
    let store: AppStore
    @Binding var historyResult: StoolObservationHint.HistoryResult?

    private enum EditedGroup {
        case color, consistency, observations
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                hint(after: nil)

                LazyVGrid(columns: columns(minimum: colorColumnWidth), spacing: AppDesign.Spacing.related) {
                    ForEach(colors, id: \.self) { color in
                        choice(
                            color == .pale ? "Белёсый" : color.label,
                            accessibilityTitle: color.label,
                            selected: event.stoolDetails?.color == color,
                            id: "stool.color.\(color.isUnknown ? "unknown" : color.code)"
                        ) {
                            toggle(color, at: \.color, in: .color)
                        } illustration: {
                            StoolSwatch(color: color).frame(width: 44, height: 44)
                        }
                    }
                }

                hint(after: .color)
            }
        } header: {
            Text("Цвет стула")
        } footer: {
            Text("«Белёсый» — очень бледный. Цвет зависит от освещения и экрана; образцы не калиброваны.")
                .foregroundStyle(AppDesign.Palette.primaryText)
        }

        Section("Консистенция") {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                LazyVGrid(columns: columns(minimum: consistencyColumnWidth), spacing: AppDesign.Spacing.related) {
                    ForEach(consistencies, id: \.self) { consistency in
                        choice(
                            consistency.label,
                            selected: event.stoolDetails?.consistency == consistency,
                            id: "stool.consistency.\(consistency.isUnknown ? "unknown" : consistency.code)"
                        ) {
                            toggle(consistency, at: \.consistency, in: .consistency)
                        } illustration: {
                            StoolConsistencySample(consistency: consistency).frame(width: 64, height: 32)
                        }
                    }
                }
                hint(after: .consistency)
            }
        }

        Section {
            observation("Заметна кровь", at: \.containsBlood, id: "stool.blood")
            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                observation("Заметна слизь", at: \.containsMucus, id: "stool.mucus")
                hint(after: .observations)
            }
        } header: {
            Text("Наблюдения")
        } footer: {
            Text("Все поля необязательные. Чтобы снять отметку, нажмите на выбранный вариант ещё раз.")
        }
    }

    @ViewBuilder
    private func hint(after group: EditedGroup?) -> some View {
        if lastEditedGroup == group {
            StoolObservationHint(event: event, store: store, historyResult: $historyResult)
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
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(HStackLayout(spacing: AppDesign.Spacing.group))
                : AnyLayout(VStackLayout(spacing: AppDesign.Spacing.related))

            layout {
                illustration().accessibilityHidden(true)
                Text(title)
                    .font(AppDesign.Typography.note)
                    .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(
                maxWidth: .infinity,
                minHeight: AppDesign.Metrics.minimumTouch,
                alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .center
            )
            .padding(.vertical, AppDesign.Spacing.related)
            .padding(.trailing, dynamicTypeSize.isAccessibilitySize ? 24 : 0)
            .overlay(alignment: dynamicTypeSize.isAccessibilitySize ? .trailing : .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(AppDesign.Palette.accent)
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

    private func observation(_ title: String, at key: WritableKeyPath<StoolDetails, Bool?>, id: String) -> some View {
        let value = event.stoolDetails?[keyPath: key]

        return Button {
            toggle(true, at: key, in: .observations)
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
        .accessibilityValue(Text(value == false ? "Не замечена" : value == nil ? "Не указано" : ""))
        .accessibilityAddTraits(value == true ? .isSelected : [])
        .accessibilityHint(Text(value == true ? "Снять отметку" : "Отметить"))
        .accessibilityIdentifier(id)
    }

    private func toggle<Value: Equatable>(
        _ value: Value, at key: WritableKeyPath<StoolDetails, Value?>, in group: EditedGroup
    ) {
        var details = event.stoolDetails ?? StoolDetails()
        details[keyPath: key] = details[keyPath: key] == value ? nil : value
        event.stoolDetails = details.isEmpty ? nil : details
        lastEditedGroup = group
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
        Canvas { context, size in
            // These ellipses use a 64 × 32 drawing space, independent of the surrounding label.
            func oval(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, opacity: Double = 1) {
                let rect = CGRect(
                    x: x * size.width / 64, y: y * size.height / 32,
                    width: width * size.width / 64, height: height * size.height / 32
                )
                context.fill(Path(ellipseIn: rect), with: .color(.brown.opacity(opacity)))
            }

            switch consistency {
            case .watery:
                oval(4, 17, 56, 10, opacity: 0.35)
                oval(12, 12, 8, 4, opacity: 0.55)
                oval(46, 9, 6, 4, opacity: 0.55)
            case .loose:
                oval(6, 16, 52, 12, opacity: 0.65)
                oval(13, 11, 31, 13, opacity: 0.65)
                oval(47, 9, 7, 5)
            case .mushy:
                oval(8, 17, 48, 11, opacity: 0.65)
                oval(13, 12, 17, 14, opacity: 0.8)
                oval(23, 6, 20, 21, opacity: 0.8)
                oval(36, 12, 15, 14, opacity: 0.8)
            case .soft:
                oval(10, 13, 43, 15)
                oval(19, 6, 35, 17)
            case .firm:
                let capsule = Capsule().path(in: CGRect(
                    x: size.width * 0.14, y: size.height * 0.24,
                    width: size.width * 0.72, height: size.height * 0.52
                ))
                context.fill(capsule, with: .color(.brown))
            case .hardDry:
                oval(8, 15, 13, 13)
                oval(25, 4, 14, 14)
                oval(28, 21, 9, 9)
                oval(43, 11, 13, 13)
            case .unknown:
                context.draw(Text("?").foregroundColor(.secondary), at: CGPoint(x: size.width / 2, y: size.height / 2))
            }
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
