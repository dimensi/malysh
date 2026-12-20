import SwiftUI

/// A local suggestion with optional detail (e.g. manufacturer); identity is the normalized value.
struct HealthValueItem: Identifiable, Equatable, Sendable {
    let value: String
    var detail: String?

    init(value: String, detail: String? = nil) {
        self.value = value
        self.detail = detail
    }

    var id: String {
        Self.identifier(for: value)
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

    func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }

        return value.localizedStandardContains(text) || (detail?.localizedStandardContains(text) ?? false)
    }
}

/// Native searchable picker with recent and known suggestions plus free input;
/// works fully offline and returns to the form after choosing.
struct HealthValuePicker: View {
    let title: String
    var searchPrompt = "Поиск"
    let knownTitle: String
    var recentTitle = "Ранее использованные"
    let known: [HealthValueItem]
    let recent: [HealthValueItem]
    var allowsFreeInput = true
    var freeInputTitle: (String) -> String = { "Использовать «\($0)»" }
    @Binding var selection: String?
    var accessibilityPrefix: String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dismissSearch) private var dismissSearch
    @State private var query = ""
    @State private var isSearching = false

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let searching = !trimmedQuery.isEmpty
        let knownMatches = HealthValueItem.deduplicated(known.filter { $0.matches(query) })
        let recentMatches = HealthValueItem.deduplicated(recent.filter { $0.matches(query) })
            .filter { item in !knownMatches.contains { $0.id == item.id } }

        List {
            if searching {
                if !knownMatches.isEmpty {
                    Section(knownTitle) {
                        rows(knownMatches)
                    }
                }

                if !recentMatches.isEmpty {
                    Section(recentTitle) {
                        rows(recentMatches)
                    }
                }

                if knownMatches.isEmpty, recentMatches.isEmpty {
                    ContentUnavailableView.search(text: query)
                }

                if allowsFreeInput {
                    Section {
                        Button {
                            choose(trimmedQuery)
                        } label: {
                            Label(freeInputTitle(trimmedQuery), systemImage: "plus.circle")
                        }
                    }
                }
            } else {
                if selection != nil {
                    Section {
                        Button("Очистить выбор") {
                            choose(nil)
                        }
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
                        Text(item.value)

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
