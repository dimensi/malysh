import SwiftUI
import UIKit

/// Stack of one modal health form task, kept for destination-based pushes.
/// View-destination NavigationLinks are popped with the system dismiss action,
/// never by mutating `path`.
@MainActor
@Observable
final class HealthFormRouter {
    var path = NavigationPath()

    func popToRoot() {
        path = NavigationPath()
    }
}

/// Owns the stack of a single health form task and exposes its router to pushed helper screens.
struct HealthFormStack<Content: View>: View {
    @State private var router = HealthFormRouter()
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack(path: $router.path) {
            content()
        }
        .environment(\.healthFormRouter, router)
    }
}

/// Closes the helper screen with the system dismiss action, returning to its host form at any depth.
/// The router parameter is kept for caller compatibility and deliberately ignored:
/// mutating the stack path cannot pop view-destination NavigationLinks.
@MainActor
func healthPopToForm(dismiss: DismissAction, router _: HealthFormRouter?) {
    dismiss()
}

/// Persistent label above the input so the field meaning stays visible after the value is entered.
struct HealthInputField: View {
    let label: LocalizedStringKey
    @Binding var text: String
    var prompt: LocalizedStringKey?
    var axis: Axis = .horizontal
    var keyboard: UIKeyboardType = .default
    var autocapitalization: TextInputAutocapitalization? = .sentences
    var autocorrectionDisabled = false
    var accessibilityIdentifier: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(label)
                .font(AppDesign.Typography.detail)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField(
                label,
                text: $text,
                prompt: prompt.map { Text($0).foregroundStyle(.secondary) },
                axis: axis
            )
            .keyboardType(keyboard)
            .textInputAutocapitalization(autocapitalization)
            .autocorrectionDisabled(autocorrectionDisabled)
            .accessibilityLabel(label)
            .healthAccessibilityIdentifier(accessibilityIdentifier)
        }
    }
}

/// Form row that pushes a helper screen; shows a persistent label and the current value or placeholder.
struct HealthSelectionRow<Destination: View>: View {
    let label: LocalizedStringKey
    let value: String
    var placeholder: LocalizedStringKey = ""
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink {
            destination()
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                Spacer(minLength: AppDesign.Spacing.row)

                if value.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                } else {
                    Text(value)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
    }
}

/// Civil-date labels built from `CivilDay` fields with the user's locale, using the fixed Health calendar.
enum HealthDateFormatting {
    private static var style: Date.FormatStyle {
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.locale = .current
        style.calendar = CivilDay.healthCalendar
        style.timeZone = CivilDay.healthCalendar.timeZone
        return style
    }

    static func day(_ day: CivilDay) -> String {
        guard let date = day.healthDate else { return "\(day.day).\(day.month).\(day.year)" }
        return date.formatted(style)
    }

    static func range(_ start: CivilDay, _ end: CivilDay?) -> String {
        guard let end, end != start else { return day(start) }
        guard let startDate = start.healthDate, let endDate = end.healthDate, startDate <= endDate else {
            return "\(day(start)) – \(day(end))"
        }
        let style = Date.IntervalFormatStyle(
            locale: .current, calendar: CivilDay.healthCalendar,
            timeZone: CivilDay.healthCalendar.timeZone
        ).year().month(.wide).day()
        return style.format(startDate ..< endDate.addingTimeInterval(1))
    }
}

/// Unified medical-form note: add button when empty, persistent labeled field once a note exists.
struct HealthNotesField: View {
    var title: LocalizedStringKey = "Заметка"
    @Binding var text: String?
    var accessibilityIdentifier: String?
    var alwaysShowsField = false

    @FocusState private var isFieldFocused: Bool
    @State private var showsField = false

    private var hasText: Bool {
        !(text ?? "").isEmpty
    }

    var body: some View {
        if alwaysShowsField || showsField || isFieldFocused || hasText {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(title)
                    .font(AppDesign.Typography.note)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                TextField(title, text: noteBinding, axis: .vertical)
                    .lineLimit(3 ... 12)
                    .focused($isFieldFocused)
                    .accessibilityLabel(title)
                    .healthAccessibilityIdentifier(accessibilityIdentifier)
            }
            .onAppear {
                guard alwaysShowsField || showsField else { return }
                isFieldFocused = true
            }
            .onChange(of: isFieldFocused) { _, focused in
                // Collapse back to the add button only when the user leaves an empty note.
                if !focused, !hasText, !alwaysShowsField {
                    showsField = false
                }
            }
        } else {
            Button {
                showsField = true
            } label: {
                Label("Добавить заметку", systemImage: "plus")
                    .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            }
        }
    }

    private var noteBinding: Binding<String> {
        Binding {
            text ?? ""
        } set: { value in
            text = value.isEmpty ? nil : value
        }
    }
}

/// Persistent label with a native multiline prompt. Nothing is prefilled or focused automatically.
struct HealthInlineNotesField: View {
    var title: LocalizedStringKey = "Заметка"
    @Binding var text: String?
    var accessibilityIdentifier: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(title)
                .font(AppDesign.Typography.detail)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(title, text: noteBinding, prompt: Text("Необязательно"), axis: .vertical)
                .lineLimit(3 ... 12)
                .accessibilityLabel(Text(title))
                .healthAccessibilityIdentifier(accessibilityIdentifier)
        }
    }

    private var noteBinding: Binding<String> {
        Binding {
            text ?? ""
        } set: { value in
            text = value.isEmpty ? nil : value
        }
    }
}

/// Searchable plan picker pushed inside the form stack. It edits a local draft and applies the
/// selection only when the parent confirms; going back leaves the original selection untouched.
struct HealthPlanLinkPicker: View {
    let title: LocalizedStringKey
    let choices: [HealthPlanItem]
    let initialSelection: [HealthPlanItem]
    let key: (HealthPlanItem) -> String
    /// True when mixed kinds are offered (visits); false for vaccine-only pickers grouped by age stage.
    let showsKindGroups: Bool
    var contextTitle: String?
    var suggestedKeys: Set<String> = []
    /// True (fact editor) keeps one structured dose as the only plan link. False (visit editor)
    /// lets a structured dose coexist with other assigned plan items of the visit.
    var isolatesStructuredDose = true
    let onConfirm: ([HealthPlanItem]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: [HealthPlanItem]
    @State private var query = ""

    init(
        title: LocalizedStringKey, choices: [HealthPlanItem], initialSelection: [HealthPlanItem],
        key: @escaping (HealthPlanItem) -> String, showsKindGroups: Bool,
        contextTitle: String? = nil, suggestedKeys: Set<String> = [],
        isolatesStructuredDose: Bool = true,
        onConfirm: @escaping ([HealthPlanItem]) -> Void
    ) {
        self.title = title
        self.choices = choices
        self.initialSelection = initialSelection
        self.key = key
        self.showsKindGroups = showsKindGroups
        self.contextTitle = contextTitle
        self.suggestedKeys = suggestedKeys
        self.isolatesStructuredDose = isolatesStructuredDose
        self.onConfirm = onConfirm
        var seen = Set<String>()
        _draft = State(initialValue: initialSelection.filter { seen.insert(key($0)).inserted })
    }

    private struct Row: Identifiable {
        let id: String
        let item: HealthPlanItem
    }

    private struct Group: Identifiable {
        let id: String
        let title: String
        let rows: [Row]
    }

    var body: some View {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedKeys = Set(draft.map(key))
        let visible = trimmedQuery.isEmpty ? choices : choices.filter { matches($0, query: trimmedQuery) }
        let listedKeys = Set(visible.map(key))
        let extraSelected = draft.filter { !listedKeys.contains(key($0)) }
        let suggested = visible.filter { suggestedKeys.contains(key($0)) }
        let remaining = visible.filter { !suggestedKeys.contains(key($0)) }
        let hasStructuredDose = draft.contains { $0.vaccineDose != nil }

        List {
            if !extraSelected.isEmpty {
                Section("Выбрано") {
                    ForEach(rows(extraSelected)) { row in
                        planRow(row, selectedKeys: selectedKeys, showsAge: true, hasStructuredDose: hasStructuredDose)
                    }
                }
            }

            if !suggested.isEmpty {
                Section("Подходящие") {
                    ForEach(rows(suggested)) { row in
                        planRow(row, selectedKeys: selectedKeys, showsAge: true, hasStructuredDose: hasStructuredDose)
                    }
                }
            }

            ForEach(groups(remaining)) { group in
                Section(group.title) {
                    ForEach(group.rows) { row in
                        planRow(
                            row, selectedKeys: selectedKeys, showsAge: showsKindGroups || suggested.isEmpty,
                            hasStructuredDose: hasStructuredDose
                        )
                    }
                }
            }

            if !trimmedQuery.isEmpty, visible.isEmpty, extraSelected.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Поиск")
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            confirmBar
        }
        .onDisappear {
            healthDismissKeyboard()
        }
    }

    private var confirmBar: some View {
        let count = draft.count
        let buttonTitle = if count > 0 {
            String(localized: "Связать \(HealthPlanCount.label(count))")
        } else if initialSelection.isEmpty {
            String(localized: "Связать с планом")
        } else {
            String(localized: "Убрать связь")
        }
        let disabled = count == 0 && initialSelection.isEmpty

        return VStack(spacing: AppDesign.Spacing.group) {
            if let contextTitle = contextTitle?.healthFieldValue {
                Text("\(contextTitle) · выбрано \(count)")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Выбрано: \(count)")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
            Button {
                onConfirm(draft)
                healthDismissKeyboard()
                dismiss()
            } label: {
                Text(buttonTitle)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
            }
            .buttonStyle(.borderedProminent)
            .tint(AppDesign.Palette.accent)
            .foregroundStyle(AppDesign.Palette.onAccent)
            .disabled(disabled)
            .accessibilityIdentifier("health.planLink.confirm")
        }
        .padding(.horizontal, AppDesign.Spacing.actionInset)
        .padding(.vertical, AppDesign.Spacing.group)
        .background(.bar)
    }

    private func rows(_ items: [HealthPlanItem]) -> [Row] {
        items.map { Row(id: key($0), item: $0) }
    }

    private func groups(_ items: [HealthPlanItem]) -> [Group] {
        if showsKindGroups {
            return [HealthKind.doctor, .exam, .vaccine].compactMap { kind in
                let category = items.filter { $0.kind == kind }
                guard !category.isEmpty else { return nil }

                return Group(id: kind.rawValue, title: kindTitle(kind), rows: rows(category))
            }
        }

        let grouped = Dictionary(grouping: items) { item in
            item.age ?? (item.key.hasPrefix("optional-vaccine:") ? "Дополнительные курсы" : "Другие прививки")
        }

        return grouped.map { name, category in
            let title = switch name {
            case "Дополнительные курсы":
                String(localized: "Дополнительные курсы")
            case "Другие прививки":
                String(localized: "Другие прививки")
            default:
                category.compactMap(\.displayAge).first ?? name
            }
            return Group(id: name, title: title, rows: rows(category.sorted { stageDate($0) < stageDate($1) }))
        }
        .sorted { left, right in
            let leftDate = left.rows.map { stageDate($0.item) }.min() ?? .distantFuture
            let rightDate = right.rows.map { stageDate($0.item) }.min() ?? .distantFuture
            if leftDate != rightDate {
                return leftDate < rightDate
            }

            return left.id < right.id
        }
    }

    private func stageDate(_ item: HealthPlanItem) -> Date {
        item.recommended?.healthDate ?? .distantFuture
    }

    private func kindTitle(_ kind: HealthKind) -> String {
        switch kind {
        case .doctor: String(localized: "Врачи")
        case .exam: String(localized: "Обследования")
        case .vaccine: String(localized: "Прививки")
        }
    }

    private func matches(_ item: HealthPlanItem, query: String) -> Bool {
        [item.title, item.infections.joined(separator: ", "), item.age, item.dose, item.condition,
         item.displayTitle, HealthLocalization.joinedInfections(item.displayInfections), item.displayAge,
         item.displayDose,
         item.displayCondition]
            .compactMap(\.self)
            .contains { $0.localizedStandardContains(query) }
    }

    private func planRow(
        _ row: Row, selectedKeys: Set<String>, showsAge: Bool, hasStructuredDose: Bool
    ) -> some View {
        let item = row.item
        let isSelected = selectedKeys.contains(row.id)
        let isBlocked = isolatesStructuredDose && hasStructuredDose && !isSelected && item.vaccineDose == nil

        return Button {
            toggle(item)
        } label: {
            HStack(spacing: AppDesign.Spacing.row) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(primaryTitle(item))

                    if let details = secondaryDetails(item, showsAge: showsAge) {
                        Text(details)
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .disabled(isBlocked)
        .opacity(isBlocked ? 0.45 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(isSelected ? "Выбрано" : "Не выбрано")
        .accessibilityIdentifier("health.planLink.row.\(row.id)")
    }

    private func toggle(_ item: HealthPlanItem) {
        let id = key(item)
        if draft.contains(where: { key($0) == id }) {
            draft.removeAll { key($0) == id }
            return
        }
        if isolatesStructuredDose {
            if item.vaccineDose != nil {
                draft = [item]
                return
            }
            guard !draft.contains(where: { $0.vaccineDose != nil }) else { return }
        }
        draft.append(item)
    }

    private func primaryTitle(_ item: HealthPlanItem) -> String {
        if item.kind == .vaccine, item.vaccineDose != nil {
            return item.displayTitle
        }
        if item.kind == .vaccine, item.source != nil, !item.infections.isEmpty {
            return HealthLocalization.joinedInfections(item.displayInfections)
        }

        return item.displayTitle
    }

    private func secondaryDetails(_ item: HealthPlanItem, showsAge: Bool) -> String? {
        let values = [showsAge ? item.displayAge : nil, item.displayDose, item.displayCondition]
            .compactMap(\.self)
            .filter { !$0.isEmpty }

        return values.isEmpty ? nil : values.joined(separator: " · ")
    }
}

extension View {
    /// Applies an accessibility identifier only when one is provided.
    @ViewBuilder
    func healthAccessibilityIdentifier(_ identifier: String?) -> some View {
        if let identifier {
            accessibilityIdentifier(identifier)
        } else {
            self
        }
    }
}
