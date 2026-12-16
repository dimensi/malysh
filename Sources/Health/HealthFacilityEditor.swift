import MapKit
import SwiftUI

struct HealthFacilityEditor: View {
    let store: HealthStore
    let babyID: UUID
    let record: HealthRecord?
    let onSave: (HealthRecord) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.healthDraftPresented) private var draftPresented
    @State private var epoch: UUID
    @State private var previousDraftPresented: Bool?
    @State private var facility: MedicalFacility
    @State private var showsLocation = false
    @State private var showsContacts = false
    @State private var camera: MapCameraPosition
    @State private var visibleCenter: CLLocationCoordinate2D?
    @State private var isPlacingPin = false
    @State private var pinClearedAfterAddressEdit = false
    @State private var query = ""
    @State private var results: [MKMapItem] = []
    @State private var search: MKLocalSearch?
    @State private var searchTask: Task<Void, Never>?
    @State private var searchMessage: String?
    @State private var saveTask: Task<Void, Never>?
    @State private var saveFailed = false
    @State private var invalidWebsite = false

    private var isSaving: Bool {
        saveTask != nil
    }

    init(
        store: HealthStore, babyID: UUID, record: HealthRecord? = nil,
        onSave: @escaping (HealthRecord) -> Void = { _ in }
    ) {
        self.store = store
        self.babyID = babyID
        self.record = record
        self.onSave = onSave
        _epoch = State(initialValue: store.epoch)

        let initial: MedicalFacility = if let record, case let .facility(saved) = record.body {
            saved
        } else {
            MedicalFacility(name: "")
        }
        _facility = State(initialValue: initial)
        _camera = State(initialValue: initial.mapCoordinate.map(Self.cameraPosition) ?? .automatic)
    }

    var body: some View {
        Form {
            Section("Клиника") {
                TextField("Название", text: $facility.name)
                    .accessibilityIdentifier("health.facility.name")
            }

            Section {
                DisclosureGroup("Адрес и карта", isExpanded: $showsLocation) {
                    TextField("Адрес", text: manualAddress, axis: .vertical)
                    locationFields
                }
                .onChange(of: showsLocation) { _, expanded in
                    if !expanded {
                        cancelSearch()
                        isPlacingPin = false
                    }
                }

                DisclosureGroup("Контакты и заметка", isExpanded: $showsContacts) {
                    TextField("Телефон", text: optionalText($facility.phone))
                        .keyboardType(.phonePad)
                    TextField("Сайт", text: optionalText($facility.website))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Заметка", text: optionalText($facility.note), axis: .vertical)
                }
            }

            if let record, case let .facility(saved) = record.body {
                Section {
                    HealthFacilityRouteButton(facility: facility)

                    if let phone = saved.phone,
                       let url = URL(string: "tel:\(phone.filter { $0 == "+" || $0.isASCII && $0.isNumber })")
                    {
                        Link(destination: url) {
                            Label("Позвонить", systemImage: "phone")
                        }
                    }

                    if let url = HealthFacilityWebsite.url(for: saved.website) {
                        Link(destination: url) {
                            Label("Открыть сайт", systemImage: "safari")
                        }
                    }

                    Toggle("В архиве", isOn: $facility.archived)
                } footer: {
                    Text("Архивная клиника не предлагается при выборе. Сведения в прошлых записях сохраняются.")
                }
            }
        }
        .disabled(isSaving || store.epoch != epoch)
        .navigationTitle(record == nil ? "Новая клиника" : "Клиника")
        .navigationBarBackButtonHidden(isSaving)
        .interactiveDismissDisabled(isSaving)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if record == nil {
                    Button("Отмена") { dismiss() }
                        .disabled(isSaving)
                }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить", action: save)
                    .disabled(isSaving || store.epoch != epoch
                        || facility.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .alert("Не удалось сохранить клинику", isPresented: $saveFailed) {
            Button("ОК", role: .cancel) {}
        }
        .alert("Некорректный адрес сайта", isPresented: $invalidWebsite) {
            Button("ОК", role: .cancel) {}
        } message: {
            Text("Введите адрес сайта HTTP или HTTPS, например clinic:8443, или оставьте поле пустым.")
        }
        .onAppear {
            previousDraftPresented = draftPresented.wrappedValue
            draftPresented.wrappedValue = true
        }
        .onDisappear {
            cancelSearch()
            saveTask?.cancel()
            if let previousDraftPresented {
                draftPresented.wrappedValue = previousDraftPresented && store.epoch == epoch
            }
            previousDraftPresented = nil
        }
        .onChange(of: store.epoch) { _, _ in
            cancelSearch()
            dismiss()
        }
    }

    @ViewBuilder
    private var locationFields: some View {
        TextField("Название или адрес", text: $query)
            .onSubmit(startSearch)
            .submitLabel(.search)

        if search != nil {
            ProgressView("Поиск…")
            Button("Отменить поиск", action: cancelSearch)
        } else {
            Button("Найти на карте", action: startSearch)
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        if let searchMessage {
            Text(searchMessage)
                .foregroundStyle(.secondary)
        }

        ForEach(results.indices, id: \.self) { index in
            let item = results[index]
            Button {
                selectResult(item)
            } label: {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(item.name ?? "Клиника")
                    if let address = item.address?.fullAddress {
                        Text(address)
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        map

        if pinClearedAfterAddressEdit {
            Text("Адрес изменён, поэтому прежняя точка снята. Можно указать новую точку вручную.")
                .foregroundStyle(.secondary)
        }

        Button(isPlacingPin ? "Отменить выбор точки" : "Указать точку вручную") {
            isPlacingPin.toggle()
        }

        if isPlacingPin {
            Text("Коснитесь нужного места на карте или поставьте точку в её центре.")
                .foregroundStyle(.secondary)
            Button("Поставить точку в центре карты") {
                if let coordinate = visibleCenter ?? camera.region?.center {
                    setPin(coordinate)
                }
            }
            .disabled(visibleCenter == nil && camera.region == nil)
        }

        if facility.mapCoordinate != nil {
            Button("Убрать точку", role: .destructive) {
                facility.latitude = nil
                facility.longitude = nil
            }
        }
    }

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                if let coordinate = facility.mapCoordinate {
                    Marker(facility.name.isEmpty ? "Клиника" : facility.name, coordinate: coordinate)
                }
            }
            .onMapCameraChange { context in
                visibleCenter = context.region.center
            }
            .onTapGesture { point in
                guard isPlacingPin, let coordinate = proxy.convert(point, from: .local) else { return }
                setPin(coordinate)
            }
        }
        .frame(height: 210)
    }

    private func optionalText(_ value: Binding<String?>) -> Binding<String> {
        Binding {
            value.wrappedValue ?? ""
        } set: { text in
            value.wrappedValue = text.isEmpty ? nil : text
        }
    }

    private var manualAddress: Binding<String> {
        Binding {
            facility.address ?? ""
        } set: { text in
            let address = text.isEmpty ? nil : text
            guard address != facility.address else { return }
            facility.address = address

            if facility.mapCoordinate != nil {
                facility.latitude = nil
                facility.longitude = nil
                pinClearedAfterAddressEdit = true
            }
        }
    }

    private static func cameraPosition(_ coordinate: CLLocationCoordinate2D) -> MapCameraPosition {
        .region(MKCoordinateRegion(
            center: coordinate,
            latitudinalMeters: 1500, longitudinalMeters: 1500
        ))
    }

    private func setPin(_ coordinate: CLLocationCoordinate2D) {
        facility.latitude = coordinate.latitude
        facility.longitude = coordinate.longitude
        pinClearedAfterAddressEdit = false
        isPlacingPin = false
    }

    private func selectResult(_ item: MKMapItem) {
        facility.name = item.name ?? facility.name
        facility.address = item.address?.fullAddress
        facility.phone = item.phoneNumber ?? facility.phone
        facility.website = item.url?.absoluteString ?? facility.website
        let coordinate = item.location.coordinate
        setPin(coordinate)
        camera = Self.cameraPosition(coordinate)
        results = []
    }

    private func startSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard search == nil, !text.isEmpty else { return }

        results = []
        searchMessage = nil

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text

        let lookup = MKLocalSearch(request: request)
        search = lookup
        searchTask = Task {
            do {
                let response = try await lookup.start()
                guard !Task.isCancelled else { return }
                results = response.mapItems
                if results.isEmpty {
                    searchMessage = "Ничего не найдено. Уточните запрос или введите данные вручную."
                }
            } catch {
                guard !Task.isCancelled else { return }
                searchMessage = "Поиск недоступен. Данные клиники можно ввести вручную."
            }

            search = nil
            searchTask = nil
        }
    }

    private func cancelSearch() {
        searchTask?.cancel()
        search?.cancel()
        searchTask = nil
        search = nil
    }

    private func save() {
        let name = facility.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard store.epoch == epoch, !isSaving, !name.isEmpty else { return }

        var savedFacility = facility
        savedFacility.name = name
        let previousWebsite: String? = if case let .facility(previous)? = record?.body {
            previous.website
        } else {
            nil
        }
        // An unchanged legacy address may stay as text when other clinic details are edited.
        if facility.website != previousWebsite {
            let website = facility.website?.trimmingCharacters(in: .whitespacesAndNewlines)
            let entered = website.flatMap { $0.isEmpty ? nil : $0 }
            guard entered == nil || HealthFacilityWebsite.url(for: entered) != nil else {
                invalidWebsite = true
                return
            }
            savedFacility.website = entered
        }
        var updated = record ?? HealthRecord(babyID: babyID, body: .facility(savedFacility))
        updated.body = .facility(savedFacility)

        saveTask = Task {
            defer { saveTask = nil }
            do {
                if record == nil {
                    try await store.create([updated], epoch: epoch)
                } else {
                    try await store.save([updated], epoch: epoch)
                }
                guard !Task.isCancelled, store.epoch == epoch else { return }
                if let saved = store.records.first(where: { $0.id == updated.id }) {
                    onSave(saved)
                }
                dismiss()
            } catch {
                guard !Task.isCancelled, store.epoch == epoch else { return }
                saveFailed = true
            }
        }
    }
}
