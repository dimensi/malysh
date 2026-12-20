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
    let label: String
    @Binding var text: String
    var prompt = ""
    var axis: Axis = .horizontal
    var keyboard: UIKeyboardType = .default
    var autocapitalization: TextInputAutocapitalization? = .sentences
    var autocorrectionDisabled = false
    var accessibilityIdentifier: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
            Text(label)
                .font(AppDesign.Typography.note)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField(
                label,
                text: $text,
                prompt: prompt.isEmpty ? nil : Text(prompt).foregroundStyle(.secondary),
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
    let label: String
    let value: String
    var placeholder = ""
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

/// Russian civil-date labels built from `CivilDay` fields; independent of the device time zone and locale.
enum HealthDateFormatting {
    private static let months = ["января", "февраля", "марта", "апреля", "мая", "июня",
                                 "июля", "августа", "сентября", "октября", "ноября", "декабря"]

    /// "6 декабря 2026 г."
    static func day(_ day: CivilDay) -> String {
        "\(day.day) \(months[day.month - 1]) \(day.year) г."
    }

    /// "6–10 декабря 2026 г.", "28 февраля – 15 марта 2026 г.", "28 декабря 2026 г. – 15 января 2027 г."
    static func range(_ start: CivilDay, _ end: CivilDay?) -> String {
        guard let end, end != start else { return day(start) }
        if start.year == end.year {
            if start.month == end.month {
                return "\(start.day)–\(end.day) \(months[start.month - 1]) \(start.year) г."
            }

            return "\(start.day) \(months[start.month - 1]) – \(day(end))"
        }

        return "\(day(start)) – \(day(end))"
    }
}

/// Unified medical-form note: add button when empty, persistent labeled field once a note exists.
struct HealthNotesField: View {
    var title = "Заметка"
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

/// Searchable plan picker pushed inside the form stack; selection persists when returning to the form.
struct HealthPlanLinkPicker: View {
    let title: String
    let choices: [HealthPlanItem]
    let selected: [HealthPlanItem]
    let key: (HealthPlanItem) -> String
    /// True when mixed kinds are offered (visits); false for vaccine-only pickers grouped by age stage.
    let showsKindGroups: Bool
    let onToggle: (HealthPlanItem, Bool) -> Void

    @State private var query = ""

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
        let selectedKeys = Set(selected.map(key))
        let visible = trimmedQuery.isEmpty ? choices : choices.filter { matches($0, query: trimmedQuery) }
        let listedKeys = Set(visible.map(key))
        let extraSelected = selected.filter { !listedKeys.contains(key($0)) }

        List {
            if !extraSelected.isEmpty {
                Section("Выбрано") {
                    ForEach(rows(extraSelected)) { row($0, selectedKeys: selectedKeys, showsAge: true) }
                }
            }

            ForEach(groups(visible)) { group in
                Section(group.title) {
                    ForEach(group.rows) { row($0, selectedKeys: selectedKeys, showsAge: !showsKindGroups) }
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
        .onDisappear {
            healthDismissKeyboard()
        }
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

        let grouped = Dictionary(grouping: items) { item in item.age ?? "Другие прививки" }

        return grouped.map { name, category in
            Group(id: name, title: name, rows: rows(category.sorted { stageDate($0) < stageDate($1) }))
        }
        .sorted { left, right in
            let leftDate = left.rows.map { stageDate($0.item) }.min() ?? .distantFuture
            let rightDate = right.rows.map { stageDate($0.item) }.min() ?? .distantFuture
            if leftDate != rightDate {
                return leftDate < rightDate
            }

            return left.title < right.title
        }
    }

    private func stageDate(_ item: HealthPlanItem) -> Date {
        item.recommended?.healthDate ?? .distantFuture
    }

    private func kindTitle(_ kind: HealthKind) -> String {
        switch kind {
        case .doctor: "Врачи"
        case .exam: "Обследования"
        case .vaccine: "Прививки"
        }
    }

    private func matches(_ item: HealthPlanItem, query: String) -> Bool {
        [item.title, item.infections.joined(separator: ", "), item.age, item.dose, item.condition]
            .compactMap(\.self)
            .contains { $0.localizedStandardContains(query) }
    }

    private func row(_ row: Row, selectedKeys: Set<String>, showsAge: Bool) -> some View {
        let item = row.item
        let isSelected = selectedKeys.contains(row.id)

        return Button {
            onToggle(item, !isSelected)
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
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func primaryTitle(_ item: HealthPlanItem) -> String {
        if item.kind == .vaccine, item.source != nil, !item.infections.isEmpty {
            return item.infections.joined(separator: ", ")
        }

        return item.title
    }

    private func secondaryDetails(_ item: HealthPlanItem, showsAge: Bool) -> String? {
        let timing = showsAge || item.hasOnlyNewbornAge ? nil : item.age

        return [timing, item.dose, item.condition]
            .compactMap(\.self)
            .joined(separator: " · ")
            .healthFieldValue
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
