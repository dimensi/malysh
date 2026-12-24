import SwiftUI

/// A local suggestion with optional detail (e.g. manufacturer); identity is the normalized value.
struct HealthValueItem: Identifiable, Equatable, Sendable {
    let value: String
    var detail: String?
    var searchTerms: [String]
    /// Presentation-only translation of a canonical catalog value; `value` stays canonical.
    var displayValue: String?

    init(value: String, detail: String? = nil, searchTerms: [String] = [], displayValue: String? = nil) {
        self.value = value
        self.detail = detail
        self.searchTerms = searchTerms
        self.displayValue = displayValue
    }

    var id: String {
        Self.identifier(for: value)
    }

    var displayText: String {
        displayValue ?? value
    }

    /// Trimmed, whitespace-collapsed and lowercased id used for duplicate removal.
    static func identifier(for value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .lowercased(with: Locale(identifier: "ru_RU"))
    }

    /// Keeps the first occurrence of every normalized value.
    static func deduplicated(_ items: [HealthValueItem]) -> [HealthValueItem] {
        var seen = Set<String>()

        return items.filter { seen.insert($0.id).inserted }
    }

    /// Punctuation-, diacritic- and case-insensitive key used to detect exact free-input duplicates.
    static func inputKey(for value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "ru_RU"))
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init).joined()
    }

    func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }

        return value.localizedStandardContains(text)
            || (detail?.localizedStandardContains(text) ?? false)
            || (displayValue?.localizedStandardContains(text) ?? false)
            || searchTerms.contains { $0.localizedStandardContains(text) }
    }
}

/// Native searchable picker with recent and known suggestions plus free input;
/// works fully offline and returns to the form after choosing.
struct HealthValuePicker: View {
    let title: LocalizedStringKey
    var searchPrompt: LocalizedStringKey = "Поиск"
    var manualSearchHint: LocalizedStringKey?
    let knownTitle: LocalizedStringKey
    var matchingTitle: LocalizedStringKey?
    var matching: [HealthValueItem] = []
    var recentTitle: LocalizedStringKey = "Ранее использованные"
    let known: [HealthValueItem]
    let recent: [HealthValueItem]
    var allowsFreeInput = true
    var freeInputTitle: (String) -> String = { String(localized: "Использовать «\($0)»") }
    @Binding var selection: String?
    var accessibilityPrefix: String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dismissSearch) private var dismissSearch
    @State private var query = ""
    @State private var isSearching = false

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct MatchGroups {
        let matching: [HealthValueItem]
        let recent: [HealthValueItem]
        let known: [HealthValueItem]
    }

    private func orderedMatches() -> MatchGroups {
        var used = Set<String>()
        func take(_ items: [HealthValueItem]) -> [HealthValueItem] {
            HealthValueItem.deduplicated(items.filter { $0.matches(query) })
                .filter { used.insert($0.id).inserted }
        }
        let matchingMatches = matchingTitle == nil ? [] : take(matching)

        return MatchGroups(matching: matchingMatches, recent: take(recent), known: take(known))
    }

    var body: some View {
        let searching = !trimmedQuery.isEmpty
        let ordered = orderedMatches()
        let matchingMatches = ordered.matching
        let recentMatches = ordered.recent
        let knownMatches = ordered.known
        let allOptions = matching + recent + known
        let queryKey = HealthValueItem.inputKey(for: trimmedQuery)
        let hasExactOption = !queryKey.isEmpty
            && allOptions.contains { item in
                // searchTerms carry the catalog aliases; an exact alias hit is the same product,
                // so free input must not offer a duplicate row for it.
                HealthValueItem.inputKey(for: item.value) == queryKey
                    || item.searchTerms.contains { HealthValueItem.inputKey(for: $0) == queryKey }
                    || item.displayValue.map { HealthValueItem.inputKey(for: $0) == queryKey } == true
            }
        let hasAnyMatch = !matchingMatches.isEmpty || !recentMatches.isEmpty || !knownMatches.isEmpty

        List {
            if searching {
                if !matchingMatches.isEmpty, let matchingTitle {
                    Section(matchingTitle) {
                        rows(matchingMatches)
                    }
                }
                if !recentMatches.isEmpty {
                    Section(recentTitle) {
                        rows(recentMatches)
                    }
                }
                if !knownMatches.isEmpty {
                    Section(knownTitle) {
                        rows(knownMatches)
                    }
                }

                if !hasAnyMatch, manualSearchHint == nil || !allowsFreeInput || hasExactOption {
                    ContentUnavailableView.search(text: query)
                }

                if allowsFreeInput, !hasExactOption {
                    Section {
                        Button {
                            choose(trimmedQuery)
                        } label: {
                            Label(freeInputTitle(trimmedQuery), systemImage: "plus.circle")
                        }
                    }
                }
            } else {
                if !hasAnyMatch, let manualSearchHint {
                    ContentUnavailableView(
                        "Врачей пока нет",
                        systemImage: "person.crop.circle",
                        description: Text(manualSearchHint)
                    )
                }
                if selection != nil {
                    Section {
                        Button("Очистить выбор") {
                            choose(nil)
                        }
                    }
                }
                if hasAnyMatch, let manualSearchHint {
                    Section {
                        Text(manualSearchHint)
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                    }
                }

                if !matchingMatches.isEmpty, let matchingTitle {
                    Section(matchingTitle) {
                        rows(matchingMatches)
                    }
                }
                if !recentMatches.isEmpty {
                    Section(recentTitle) {
                        rows(recentMatches)
                    }
                }
                if !knownMatches.isEmpty {
                    Section(knownTitle) {
                        rows(knownMatches)
                    }
                }
            }
        }
        .searchable(
            text: $query,
            isPresented: $isSearching,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text(searchPrompt)
        )
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            healthDismissKeyboard()
        }
    }

    private func rows(_ items: [HealthValueItem]) -> some View {
        ForEach(items) { item in
            Button {
                choose(item.value)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text(item.displayText)

                        if let detail = item.detail {
                            Text(detail)
                                .font(AppDesign.Typography.detail)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    if selection == item.value {
                        Image(systemName: "checkmark")
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityAddTraits(selection == item.value ? .isSelected : [])
        }
    }

    private func choose(_ value: String?) {
        isSearching = false
        dismissSearch()
        healthDismissKeyboard()
        selection = value
        dismiss()
    }
}
