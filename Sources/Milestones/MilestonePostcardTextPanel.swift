import SwiftUI

struct MilestonePostcardTextPanel: View {
    let artwork: MilestonePostcardArtwork
    @Binding var options: MilestonePostcardOptions
    let focus: MilestonePostcardField?
    @Binding var pausedCustomGreeting: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var isEditingGreeting: Bool

    private static let metricFields: [MilestonePostcardField] = [
        .weightGain, .heightGain, .weight, .height, .feedings, .diapers, .sleep,
    ]

    private var defaultGreeting: String {
        options.template.usesMonths ? String(localized: "Мой первый год") : artwork.value(for: .age) ?? ""
    }

    private var showsCustomGreeting: Bool {
        !options.hidden.contains(.caption) && !options.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var showsGreeting: Bool {
        showsCustomGreeting || !options.hidden.contains(.age)
    }

    private var editableGreeting: String {
        if options.hidden.contains(.caption), pausedCustomGreeting != options.caption {
            return ""
        }
        return options.caption
    }

    private var greetingText: Binding<String> {
        Binding {
            editableGreeting
        } set: { text in
            var updated = options
            updated.caption = text
            guard updated.caption != editableGreeting else { return }
            if !updated.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                updated.hidden.remove(.caption)
                updated.hidden.remove(.age)
            } else if showsGreeting {
                updated.hidden.remove(.age)
            }
            pausedCustomGreeting = nil
            options = updated
        }
    }

    private var date: String? {
        guard options.template.usesMonths,
              let layer = artwork.layout?.layers.first(where: { $0.role == "date" || $0.role == "dates" })
        else { return artwork.value(for: .date) }
        // Ask the renderer for the date range even when its visibility chip is off.
        var visibleOptions = options
        visibleOptions.hidden.remove(.date)
        let visibleArtwork = MilestonePostcardArtwork(
            payload: artwork.payload, options: visibleOptions, photo: artwork.photo,
            illustration: artwork.illustration, crop: artwork.crop
        )
        return visibleArtwork.text(for: layer)
    }

    private var metrics: [(field: MilestonePostcardField, value: String)] {
        guard options.template.supportsStatistics else { return [] }
        let totals = artwork.payload.yearlyStatistics ?? artwork.payload.totals
        return Self.metricFields.compactMap { field in
            switch field {
            case .weight where (totals.growth.weight.last?.value ?? 0) <= 0,
                 .height where (totals.growth.height.last?.value ?? 0) <= 0,
                 .sleep where totals.sleep.totalSeconds <= 0:
                nil
            default:
                artwork.value(for: field).map { (field, $0) }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            Text("На открытке")
                .font(AppDesign.Typography.itemTitle)
                .accessibilityAddTraits(.isHeader)
            chipGroup {
                if let name = artwork.value(for: .name), !name.isEmpty {
                    chip(.name, value: name)
                }
                if let date {
                    chip(.date, value: date)
                }
                chip(.age, title: String(localized: "Поздравление"))
                chip(.logo, value: String(localized: "app.name"))
            }
            greetingEditor
            if !metrics.isEmpty {
                Text("Показатели")
                    .font(AppDesign.Typography.itemTitle)
                    .accessibilityAddTraits(.isHeader)
                chipGroup {
                    ForEach(metrics, id: \.field) { metric in
                        chip(metric.field, value: metric.value)
                    }
                }
            }
        }
        .onChange(of: focus, initial: true) { _, field in
            isEditingGreeting = field == .age || field == .caption
        }
    }

    private var greetingEditor: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            HStack(alignment: .firstTextBaseline) {
                Text("Своё поздравление")
                    .font(AppDesign.Typography.detail.weight(.semibold))
                    .accessibilityHidden(true)
                Spacer()
                if isEditingGreeting {
                    Text("\(editableGreeting.count)/80")
                        .font(AppDesign.Typography.note)
                        .monospacedDigit()
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                        .accessibilityLabel("Символов: \(editableGreeting.count) из 80")
                }
            }
            TextField("Своё поздравление", text: greetingText, prompt: Text(defaultGreeting))
                .focused($isEditingGreeting)
                .submitLabel(.done)
                .onSubmit { isEditingGreeting = false }
                .padding(.horizontal, AppDesign.Spacing.row)
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                .background(AppDesign.Palette.cardBackground, in: .rect(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(isEditingGreeting ? AppDesign.Palette.accent : Color.secondary.opacity(0.25))
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("milestone.postcard.caption")
        }
    }

    private func toggleGreeting() {
        var updated = options
        if showsGreeting {
            // Only restore custom text this panel explicitly hid, not a previously private draft.
            pausedCustomGreeting = showsCustomGreeting ? options.caption : nil
            updated.hidden.formUnion([.age, .caption])
        } else {
            updated.hidden.remove(.age)
            if pausedCustomGreeting == options.caption {
                updated.hidden.remove(.caption)
            }
            pausedCustomGreeting = nil
        }
        options = updated
    }

    private func chipGroup(@ViewBuilder content: () -> some View) -> some View {
        PostcardChipFlow(singleColumn: dynamicTypeSize.isAccessibilitySize) { content() }
    }

    private func chip(_ field: MilestonePostcardField, title: String? = nil, value: String? = nil) -> some View {
        let title = title ?? field.label
        let isVisible = field == .age ? showsGreeting : !options.hidden.contains(field)
        let isFocused = focus == field || (field == .age && focus == .caption)
        let accessibilityTitle = value.map { String(localized: "\(title), \($0)") } ?? title
        let shape = RoundedRectangle(cornerRadius: 14)
        return Button {
            if field == .age {
                toggleGreeting()
            } else if isVisible {
                options.hidden.insert(field)
            } else {
                options.hidden.remove(field)
            }
        } label: {
            HStack(spacing: AppDesign.Spacing.group) {
                Image(systemName: isVisible ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isVisible ? AppDesign.Palette.accent : AppDesign.Palette.secondaryText)
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(title).font(AppDesign.Typography.note.weight(.semibold))
                    if let value {
                        Text(value).font(AppDesign.Typography.detail)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, AppDesign.Spacing.row)
            .padding(.vertical, AppDesign.Spacing.related)
            .frame(
                minWidth: AppDesign.Metrics.minimumTouch,
                maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil,
                minHeight: AppDesign.Metrics.minimumTouch,
                alignment: .leading
            )
            .foregroundStyle(AppDesign.Palette.primaryText)
            .background(
                isVisible ? AppDesign.Palette.accent.opacity(0.14) : AppDesign.Palette.cardBackground,
                in: shape
            )
            .overlay {
                shape.strokeBorder(
                    isFocused ? AppDesign.Palette.accent : Color.secondary.opacity(0.25),
                    lineWidth: isFocused ? 2 : 1
                )
                .allowsHitTesting(false)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: accessibilityTitle))
        .accessibilityValue(isVisible ? String(localized: "Показано") : String(localized: "Скрыто"))
        .accessibilityHint(isVisible
            ? String(localized: "Скрывает на открытке")
            : String(localized: "Показывает на открытке"))
        .accessibilityIdentifier("milestone.postcard.visibility.\(field.rawValue)")
    }
}

private struct PostcardChipFlow: Layout {
    let singleColumn: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let frames = arrangement(width: bounds.width, subviews: subviews).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrangement(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let spacing = AppDesign.Spacing.group
        let limit = width ?? .infinity
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let idealWidth = subview.sizeThatFits(.unspecified).width
            let chipWidth = singleColumn ? width ?? idealWidth : min(idealWidth, limit)
            let size = subview.sizeThatFits(ProposedViewSize(width: chipWidth, height: nil))
            if x > 0, singleColumn || x + size.width > limit {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: width ?? usedWidth, height: y + rowHeight), frames)
    }
}
