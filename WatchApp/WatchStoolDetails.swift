import SwiftUI

struct WatchStoolTarget: Hashable {
    let diaryID: UUID
    let eventID: UUID
    let type: DiaperType
    let start: Date

    func canEdit(in diary: WatchDiary?) -> Bool {
        guard let diary else { return false }
        return diary.id == diaryID && diary.canWrite && diary.supportsStoolDetails == true
    }
}

struct WatchStoolDetails: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var details = StoolDetails()
    @State private var didSave = false
    let store: WatchStore
    let target: WatchStoolTarget

    var body: some View {
        ScrollView {
            fields
                .padding(.horizontal, AppDesign.Spacing.group)
                .padding(.bottom, AppDesign.Spacing.group)
                .opacity(isLuminanceReduced ? 0 : 1)
                .disabled(isLuminanceReduced)
                .accessibilityHidden(isLuminanceReduced)
        }
        .navigationTitle("Подробности")
    }

    private var fields: some View {
        let observations = observations()

        return VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
            heading(String(localized: "Цвет стула"))
            LazyVGrid(columns: columns(3), spacing: AppDesign.Spacing.related) {
                ForEach(StoolColor.allCases, id: \.self) { color in
                    sample(color.label, selected: details.color == color, id: "watch.stool.color.\(color.code)") {
                        details.color = details.color == color ? nil : color
                    } artwork: {
                        Circle()
                            .fill(Color("StoolSample-\(color.code)"))
                            .overlay { Circle().strokeBorder(Color.primary.opacity(0.24)) }
                            .frame(width: 24, height: 24)
                    }
                }
            }
            selectionLabel(details.color?.label)
            hint(for: .color, in: observations)

            heading(String(localized: "Консистенция"))
            LazyVGrid(columns: columns(2), spacing: AppDesign.Spacing.related) {
                ForEach(StoolConsistency.allCases, id: \.self) { consistency in
                    sample(
                        consistency.label, selected: details.consistency == consistency,
                        id: "watch.stool.consistency.\(consistency.code)"
                    ) {
                        details.consistency = details.consistency == consistency ? nil : consistency
                    } artwork: {
                        Image("StoolConsistency-\(consistency.code)")
                            .renderingMode(.original)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 46, height: 28)
                    }
                }
            }
            selectionLabel(details.consistency == .mushy
                ? String(localized: "Кашице\u{00AD}образный") : details.consistency?.label)
            hint(for: .consistency, in: observations)

            observation(String(localized: "Заметна кровь"), at: \.containsBlood, id: "watch.stool.blood")
            hint(for: .blood, in: observations)
            observation(String(localized: "Заметна слизь"), at: \.containsMucus, id: "watch.stool.mucus")
            hint(for: .mucus, in: observations)

            if !observations.isEmpty {
                Text("Подробнее — на iPhone")
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(.secondary)
            }

            Button(action: save) {
                Text("Сохранить")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
            }
            .buttonStyle(.borderedProminent)
            .tint(AppDesign.Palette.accent)
            .foregroundStyle(AppDesign.Palette.onAccent)
            .disabled(details.isEmpty || didSave)
            .accessibilityIdentifier("watch.stool.save")
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(AppDesign.Typography.itemTitle)
            .accessibilityAddTraits(.isHeader)
    }

    private func columns(_ count: Int) -> [GridItem] {
        Array(
            repeating: GridItem(.flexible(minimum: AppDesign.Metrics.minimumTouch), spacing: AppDesign.Spacing.related),
            count: count
        )
    }

    @ViewBuilder
    private func selectionLabel(_ title: String?) -> some View {
        if let title {
            Text(title)
                .font(AppDesign.Typography.detail)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
    }

    private func sample(
        _ title: String, selected: Bool, id: String, action: @escaping () -> Void,
        @ViewBuilder artwork: () -> some View
    ) -> some View {
        Button(action: action) {
            artwork()
                .accessibilityHidden(true)
                .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppDesign.Palette.onAccent, AppDesign.Palette.accent)
                            .padding(AppDesign.Spacing.related)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
                .background { selectionSurface(selected) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func observation(_ title: String, at key: WritableKeyPath<StoolDetails, Bool?>, id: String) -> some View {
        let selected = details[keyPath: key] == true

        return Button {
            details[keyPath: key] = selected ? nil : true
        } label: {
            HStack(spacing: AppDesign.Spacing.group) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? AppDesign.Palette.accent : AppDesign.Palette.secondaryText)
                    .accessibilityHidden(true)
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, AppDesign.Spacing.group)
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
            .contentShape(Rectangle())
            .background { selectionSurface(selected) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func selectionSurface(_ selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppDesign.Spacing.group)

        return shape
            .fill(selected ? AppDesign.Palette.accent.opacity(0.16) : Color.primary.opacity(0.09))
            .overlay {
                if selected {
                    shape.strokeBorder(AppDesign.Palette.accent, lineWidth: 2)
                }
            }
    }

    private func observations() -> [StoolObservation] {
        let event = CareEvent(
            id: target.eventID, babyID: target.diaryID, kind: .diaper, start: target.start,
            diaperType: target.type, stoolDetails: details
        )

        return StoolObservationEngine.evaluate(event: event, baby: nil)
    }

    @ViewBuilder
    private func hint(for field: StoolObservation.Field, in observations: [StoolObservation]) -> some View {
        if let observation = observations.first(where: { $0.field == field }) {
            Label {
                Text(watchMessage(for: observation))
                    .foregroundStyle(.primary)
            } icon: {
                Image(systemName: observation.level == .information ? "info.circle" : "exclamationmark.circle")
                    .foregroundStyle(observation.rule == .black || observation.level != .urgent
                        ? AppDesign.Palette.accent : AppDesign.Palette.error)
            }
            .font(AppDesign.Typography.note)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func watchMessage(for observation: StoolObservation) -> String {
        switch observation.rule {
        case .black where !observation.isHistorical:
            String(
                localized: "В первые дни это может быть меконий. Если он уже отошёл или вы сомневаетесь, срочно обратитесь к врачу."
            )
        case .wateryStool:
            String(
                localized: """
                Стул резко участился или стал водянистее? Свяжитесь с врачом; до 3 месяцев включительно — сразу. \
                Если необычно водянистый стул повторяется до 1 месяца — срочно.
                """
            )
        case .looseStool:
            String(
                localized: "Стул резко участился или стал водянистее? Свяжитесь с врачом; до 3 месяцев включительно — сразу."
            )
        case .mucusWithLooseStool:
            String(localized: "Обсудите слизь с педиатром. При диарее или обильной слизи — срочно.")
        case .mucus:
            String(
                localized: "Если слизь повторяется или сохраняется, свяжитесь с педиатром. При диарее или обильной слизи — срочно."
            )
        default:
            observation.message
        }
    }

    private func save() {
        guard !didSave, !isLuminanceReduced, !details.isEmpty, target.canEdit(in: store.selectedDiary) else { return }
        didSave = store.record(
            .stoolDetails(details, expectedType: target.type, start: target.start), eventID: target.eventID
        )
        if didSave {
            dismiss()
        }
    }
}
