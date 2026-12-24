import MapKit
import SwiftUI

struct HealthFacilitiesView: View {
    let store: HealthStore

    private var facilities: [HealthRecord] {
        store.facilityDirectory
    }

    var body: some View {
        List {
            Section {
                ForEach(facilities.filter { $0.directoryFacility?.archived == false }) { record in
                    facilityLink(record)
                }

                if let babyID = store.babyID {
                    NavigationLink {
                        HealthFacilityEditor(store: store, babyID: babyID)
                    } label: {
                        Label("Добавить клинику", systemImage: "plus")
                    }
                }
            }

            let archived = facilities.filter { $0.directoryFacility?.archived == true }
            if !archived.isEmpty {
                Section("Архив") {
                    ForEach(archived) { record in
                        facilityLink(record)
                    }
                }
            }
        }
        .navigationTitle("Клиники")
    }

    private func facilityLink(_ record: HealthRecord) -> some View {
        NavigationLink {
            HealthFacilityEditor(store: store, babyID: record.babyID, record: record)
        } label: {
            HealthFacilityLabel(facility: record.directoryFacility)
        }
    }
}

/// Shared obvious-duplicate rules so the picker and the editor agree on existing facilities.
enum HealthFacilityMatching {
    /// Trimmed, whitespace-collapsed, case- and diacritic-folded text for comparisons.
    static func normalized(_ value: String?) -> String {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let collapsed = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)

        return collapsed.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "ru_RU")
        )
    }

    /// Same normalized name with equal or single-sided address.
    static func duplicate(ofName name: String, address: String?, in records: [HealthRecord],
                          babyID: UUID) -> HealthRecord?
    {
        let name = normalized(name)
        let address = normalized(address)
        guard !name.isEmpty else { return nil }

        return records.first { record in
            guard record.babyID == babyID, case let .facility(facility) = record.body, !facility.archived,
                  normalized(facility.name) == name else { return false }
            let saved = normalized(facility.address)

            return saved.isEmpty || address.isEmpty || saved == address
        }
    }

    /// Like the rule above, or an existing saved point within ~120 m of the new one.
    static func duplicate(
        ofName name: String, address: String?, coordinate: CLLocationCoordinate2D?,
        in records: [HealthRecord], babyID: UUID
    ) -> HealthRecord? {
        if let byDetails = duplicate(ofName: name, address: address, in: records, babyID: babyID) {
            return byDetails
        }

        guard let coordinate else { return nil }
        let name = normalized(name)
        guard !name.isEmpty else { return nil }
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)

        return records.first { record in
            guard record.babyID == babyID, case let .facility(facility) = record.body, !facility.archived,
                  normalized(facility.name) == name, let saved = facility.mapCoordinate else { return false }

            return location.distance(from: CLLocation(latitude: saved.latitude, longitude: saved.longitude)) <= 120
        }
    }
}

struct HealthMapPlace {
    let name: String
    let address: String?
    let coordinate: CLLocationCoordinate2D?
    let phone: String?
    let website: String?
}

/// Apple Maps autocomplete for the typed facility query; no baby or medical data is sent to Maps.
@MainActor
@Observable
final class HealthMapSearchModel: NSObject, MKLocalSearchCompleterDelegate {
    private(set) var completions: [MKLocalSearchCompletion] = []
    private(set) var loading = false
    var message: String?

    private let completer = MKLocalSearchCompleter()
    private var debounceTask: Task<Void, Never>?
    private var requestedFragment = ""

    override init() {
        super.init()
        completer.resultTypes = [.pointOfInterest, .address]
        completer.delegate = self
    }

    func search(query text: String) {
        let fragment = text.trimmingCharacters(in: .whitespacesAndNewlines)
        debounceTask?.cancel()
        guard !fragment.isEmpty else {
            clear()
            return
        }

        loading = true
        message = nil
        completions = []
        requestedFragment = ""
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            requestedFragment = fragment
            if completer.queryFragment == fragment {
                completer.queryFragment = ""
            }
            completer.queryFragment = fragment
        }
    }

    func cancelAll() {
        debounceTask?.cancel()
        debounceTask = nil
        clear()
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> HealthMapPlace? {
        let search = MKLocalSearch(request: MKLocalSearch.Request(completion: completion))
        guard let response = try? await search.start(), let item = response.mapItems.first else { return nil }
        let subtitle = completion.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)

        return HealthMapPlace(
            name: (item.name ?? completion.title).trimmingCharacters(in: .whitespacesAndNewlines),
            address: item.address?.fullAddress ?? (subtitle.isEmpty ? nil : subtitle),
            coordinate: item.location.coordinate,
            phone: item.phoneNumber,
            website: item.url?.absoluteString
        )
    }

    private func clear() {
        completions = []
        loading = false
        message = nil
        requestedFragment = ""
        completer.queryFragment = ""
    }

    nonisolated func completerDidUpdateResults(_: MKLocalSearchCompleter) {
        MainActor.assumeIsolated {
            guard completer.queryFragment == requestedFragment else { return }
            completions = Array(completer.results.prefix(8))
            loading = false
            message = nil
        }
    }

    nonisolated func completer(_: MKLocalSearchCompleter, didFailWithError _: any Error) {
        MainActor.assumeIsolated {
            guard completer.queryFragment == requestedFragment else { return }
            completions = []
            loading = false
            message = String(localized: "Поиск в Apple Картах недоступен. Можно добавить клинику вручную.")
        }
    }
}

/// Pushed inside the health form stack; picks a saved facility or adds one manually or from Apple Maps.
struct HealthFacilityPicker: View {
    let store: HealthStore
    @Binding var selection: HealthRecord?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dismissSearch) private var dismissSearch
    @State private var query = ""
    @State private var isSearching = false
    @State private var mapSearch = HealthMapSearchModel()
    @State private var editingRoute: FacilityDraftRoute?
    @State private var pendingCreatedRecord: HealthRecord?
    @State private var resolving: MKLocalSearchCompletion?
    @State private var resolveTask: Task<Void, Never>?

    private struct FacilityDraftRoute: Identifiable, Hashable {
        let id = UUID()
        let babyID: UUID
        let draft: MedicalFacility

        static func == (lhs: FacilityDraftRoute, rhs: FacilityDraftRoute) -> Bool {
            lhs.id == rhs.id
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var available: [HealthRecord] {
        store.facilityDirectory.filter { $0.directoryFacility?.archived == false }
    }

    private func recent(from available: [HealthRecord]) -> [HealthRecord] {
        let byID = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0) })
        let uses = store.records.compactMap { record -> (UUID, Date)? in
            guard record.babyID == store.babyID else { return nil }
            switch record.body {
            case let .visit(visit):
                guard let facility = visit.facility, visit.status != .cancelled else { return nil }

                return (facility.id, visit.actualDay?.healthDate ?? record.createdAt)
            case let .fact(fact):
                guard let facility = fact.facility else { return nil }

                return (facility.id, fact.day.healthDate ?? record.createdAt)
            default:
                return nil
            }
        }
        var seen = Set<UUID>()

        return Array(uses.sorted { $0.1 > $1.1 }.compactMap { id, _ in
            seen.insert(id).inserted ? byID[id] : nil
        }.prefix(3))
    }

    var body: some View {
        let facilities = available
        let recent = recent(from: facilities)
        let remaining = facilities.filter { record in !recent.contains { $0.id == record.id } }
        let queryEmpty = trimmedQuery.isEmpty
        let matches = queryEmpty ? [] : facilities.filter { matchesQuery($0) }

        List {
            if queryEmpty {
                Section {
                    Button {
                        choose(nil)
                    } label: {
                        HStack {
                            Text("Без клиники")
                            Spacer()

                            if selection == nil {
                                Image(systemName: "checkmark")
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .accessibilityAddTraits(selection == nil ? .isSelected : [])

                    if recent.isEmpty, facilities.isEmpty {
                        Text("Сохранённых клиник пока нет.")
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                    }
                }

                if !recent.isEmpty {
                    Section("Недавние") {
                        ForEach(recent) { record in
                            facilityButton(record)
                        }
                    }
                }

                if !remaining.isEmpty {
                    Section("Мои клиники") {
                        ForEach(remaining) { record in
                            facilityButton(record)
                        }
                    }
                }

                if let babyID = store.babyID {
                    Section {
                        Button {
                            closeSearch()
                            editingRoute = FacilityDraftRoute(babyID: babyID, draft: MedicalFacility(name: ""))
                        } label: {
                            Label("Добавить вручную", systemImage: "plus")
                        }
                    }
                }
            } else {
                if !matches.isEmpty {
                    Section("Мои клиники") {
                        ForEach(matches) { record in
                            facilityButton(record)
                        }
                    }
                }

                mapSection

                if let babyID = store.babyID {
                    Section {
                        Button {
                            closeSearch()
                            editingRoute = FacilityDraftRoute(
                                babyID: babyID,
                                draft: MedicalFacility(name: trimmedQuery)
                            )
                        } label: {
                            Label("Добавить «\(trimmedQuery)» вручную", systemImage: "plus")
                        }
                    }
                }
            }
        }
        .searchable(
            text: $query,
            isPresented: $isSearching,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Название или адрес"
        )
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Клиника")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $editingRoute) { route in
            HealthFacilityEditor(
                store: store,
                babyID: route.babyID,
                record: nil,
                draft: route.draft
            ) { saved in
                selection = saved
                pendingCreatedRecord = saved
            }
        }
        .onAppear {
            // The editor has saved and popped itself; finish returning to the host form.
            if pendingCreatedRecord != nil {
                pendingCreatedRecord = nil
                dismiss()
                return
            }

            // Pushing the editor cleared the Apple Maps results; restore them for the kept query.
            if !trimmedQuery.isEmpty {
                mapSearch.search(query: trimmedQuery)
            }
        }
        .onDisappear {
            resolveTask?.cancel()
            resolveTask = nil
            mapSearch.cancelAll()
            healthDismissKeyboard()
        }
        .onChange(of: query) { _, newValue in
            mapSearch.search(query: newValue)
        }
    }

    private var mapSection: some View {
        Section("В Apple Картах") {
            if mapSearch.loading || resolving != nil {
                ProgressView(resolving == nil ? String(localized: "Поиск…") : String(localized: "Загрузка…"))
            }

            if let message = mapSearch.message {
                Text(message)
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }

            ForEach(mapSearch.completions, id: \.self) { completion in
                Button {
                    select(completion)
                } label: {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                        Text(completion.title)

                        if !completion.subtitle.isEmpty {
                            Text(completion.subtitle)
                                .font(AppDesign.Typography.detail)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func facilityButton(_ record: HealthRecord) -> some View {
        Button {
            choose(record)
        } label: {
            HStack {
                HealthFacilityLabel(facility: record.directoryFacility)
                Spacer()

                if record.id == selection?.id {
                    Image(systemName: "checkmark")
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityAddTraits(record.id == selection?.id ? .isSelected : [])
    }

    private func matchesQuery(_ record: HealthRecord) -> Bool {
        let facility = record.directoryFacility
        let haystack = [facility?.name, facility?.address].compactMap(\.self).joined(separator: " ")

        return haystack.localizedStandardContains(trimmedQuery)
    }

    private func select(_ completion: MKLocalSearchCompletion) {
        guard resolving == nil, let babyID = store.babyID else { return }
        closeSearch()
        resolving = completion
        resolveTask = Task {
            let place = await mapSearch.resolve(completion)
            resolving = nil
            resolveTask = nil
            guard !Task.isCancelled else { return }
            guard let place else {
                mapSearch.message = String(localized: "Не удалось получить данные клиники. Можно добавить её вручную.")
                return
            }

            openDraft(place, babyID: babyID)
        }
    }

    private func openDraft(_ place: HealthMapPlace, babyID: UUID) {
        if let existing = HealthFacilityMatching.duplicate(
            ofName: place.name, address: place.address, coordinate: place.coordinate,
            in: store.records, babyID: babyID
        ) {
            choose(existing)
            return
        }

        var draft = MedicalFacility(name: place.name)
        draft.address = place.address
        draft.phone = place.phone
        draft.website = place.website
        draft.latitude = place.coordinate?.latitude
        draft.longitude = place.coordinate?.longitude
        editingRoute = FacilityDraftRoute(babyID: babyID, draft: draft)
    }

    /// Ends the search presentation and keyboard before leaving the screen
    /// so the floating search bar cannot linger over the host form.
    private func closeSearch() {
        isSearching = false
        dismissSearch()
        healthDismissKeyboard()
    }

    private func choose(_ record: HealthRecord?) {
        closeSearch()
        selection = record
        dismiss()
    }
}

private struct HealthFacilityLabel: View {
    let facility: MedicalFacility?

    var body: some View {
        if let facility {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(facility.name)
                    .foregroundStyle(.primary)

                if let address = facility.address {
                    Text(address)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private extension HealthStore {
    var facilityDirectory: [HealthRecord] {
        guard let babyID else { return [] }

        return records.filter { $0.babyID == babyID && $0.directoryFacility != nil }.sorted {
            let left = $0.directoryFacility?.name ?? ""
            let right = $1.directoryFacility?.name ?? ""

            return left.localizedStandardCompare(right) == .orderedAscending
        }
    }
}

private extension HealthRecord {
    var directoryFacility: MedicalFacility? {
        guard case let .facility(facility) = body else { return nil }

        return facility
    }
}
