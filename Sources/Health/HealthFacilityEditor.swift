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
    @State private var showsMap: Bool
    @State private var camera: MapCameraPosition
    @State private var visibleCenter: CLLocationCoordinate2D?
    @State private var isPlacingPin = false
    @State private var pinClearedAfterAddressEdit = false
    @State private var lookupTask: Task<Void, Never>?
    @State private var lookupFailed = false
    @State private var needsAddress = false
    @State private var duplicateRecord: HealthRecord?
    @State private var saveTask: Task<Void, Never>?
    @State private var saveFailed = false
    @State private var invalidWebsite = false
    @State private var initialFacility: MedicalFacility
    @State private var confirmsClose = false

    private var isSaving: Bool {
        saveTask != nil
    }

    private var isDirty: Bool {
        facility != initialFacility
    }

    private var showsDuplicateAlert: Binding<Bool> {
        Binding {
            duplicateRecord != nil
        } set: { shown in
            if !shown {
                duplicateRecord = nil
            }
        }
    }

    init(
        store: HealthStore, babyID: UUID, record: HealthRecord? = nil, draft: MedicalFacility? = nil,
        onSave: @escaping (HealthRecord) -> Void = { _ in }
    ) {
        self.store = store
        self.babyID = babyID
        self.record = record
        self.onSave = onSave
        _epoch = State(initialValue: store.epoch)

        let initial: MedicalFacility = if let record, case let .facility(saved) = record.body {
            saved
        } else if let draft {
            draft
        } else {
            MedicalFacility(name: "")
        }
        _facility = State(initialValue: initial)
        _initialFacility = State(initialValue: initial)
        _showsMap = State(initialValue: initial.mapCoordinate != nil)
        _camera = State(initialValue: initial.mapCoordinate.map(Self.cameraPosition) ?? .automatic)
    }

    var body: some View {
        Form {
            Section {
                HealthInputField(
                    label: "Название",
                    text: $facility.name,
                    prompt: "Название клиники",
                    accessibilityIdentifier: "health.facility.name"
                )
                HealthInputField(label: "Адрес", text: manualAddress, prompt: "Улица, дом", axis: .vertical)
            }

            mapSection

            Section {
                HealthInputField(
                    label: "Телефон",
                    text: optionalText($facility.phone),
                    prompt: "+7 900 000-00-00",
                    keyboard: .phonePad,
                    autocapitalization: nil
                )
                HealthInputField(
                    label: "Сайт",
                    text: optionalText($facility.website),
                    prompt: "example.ru",
                    keyboard: .URL,
                    autocapitalization: .never,
                    autocorrectionDisabled: true
                )
            }

            Section {
                HealthNotesField(text: $facility.note)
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
        .navigationTitle("Клиника")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isDirty || isSaving)
        .interactiveDismissDisabled(isDirty || isSaving)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if isDirty {
                    Button {
                        confirmsClose = true
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Отмена")
                    .confirmationDialog(
                        "Закрыть без сохранения?",
                        isPresented: $confirmsClose,
                        titleVisibility: .visible
                    ) {
                        Button("Закрыть без сохранения", role: .destructive) {
                            dismiss()
                        }
                        Button("Остаться", role: .cancel) {}
                    }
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
        .alert("Укажите адрес", isPresented: $needsAddress) {
            Button("ОК", role: .cancel) {}
        } message: {
            Text("Введите адрес или город, чтобы открыть карту.")
        }
        .alert("Не удалось найти адрес на карте", isPresented: $lookupFailed) {
            Button("ОК", role: .cancel) {}
        } message: {
            Text("Проверьте адрес. Клинику можно сохранить и без точки на карте.")
        }
        .alert("Клиника уже есть", isPresented: showsDuplicateAlert) {
            Button("Выбрать существующую") {
                if let existing = duplicateRecord {
                    duplicateRecord = nil
                    onSave(existing)
                    dismiss()
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Клиника с таким названием и адресом уже сохранена.")
        }
        .onAppear {
            previousDraftPresented = draftPresented.wrappedValue
            draftPresented.wrappedValue = true
        }
        .onDisappear {
            lookupTask?.cancel()
            saveTask?.cancel()
            if let previousDraftPresented {
                draftPresented.wrappedValue = previousDraftPresented && store.epoch == epoch
            }
            previousDraftPresented = nil
        }
        .onChange(of: store.epoch) { _, _ in
            lookupTask?.cancel()
            saveTask?.cancel()
            dismiss()
        }
    }

    private var mapSection: some View {
        Section {
            if facility.mapCoordinate != nil || showsMap {
                map
            }

            if isPlacingPin {
                Text("Коснитесь карты, чтобы поставить точку.")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
                Button("Отменить выбор точки") {
                    isPlacingPin = false
                }
            } else if facility.mapCoordinate != nil {
                Button("Изменить точку на карте") {
                    isPlacingPin = true
                }
            } else {
                Button {
                    openMap()
                } label: {
                    Label("Указать на карте", systemImage: "mappin.and.ellipse")
                }
            }

            if facility.mapCoordinate != nil {
                Button("Убрать точку", role: .destructive) {
                    facility.latitude = nil
                    facility.longitude = nil
                    isPlacingPin = false
                }
            }

            if pinClearedAfterAddressEdit {
                Text("Адрес изменён, поэтому прежняя точка снята. Можно указать новую точку вручную.")
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                if let coordinate = facility.mapCoordinate {
                    Marker(
                        facility.name.isEmpty ? String(localized: "Клиника") : facility.name,
                        coordinate: coordinate
                    )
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
        .frame(height: 180)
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

    /// Centers the map on the entered address without rewriting the user's own fields.
    private func openMap() {
        let query = [facility.address, facility.name].compactMap { $0?.healthFieldValue }.joined(separator: ", ")
        guard !query.isEmpty else {
            needsAddress = true
            return
        }

        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        let lookup = MKLocalSearch(request: request)
        lookupTask?.cancel()
        lookupTask = Task {
            defer { lookupTask = nil }
            let response = try? await lookup.start()
            guard !Task.isCancelled else { return }
            guard let item = response?.mapItems.first else {
                lookupFailed = true
                return
            }

            camera = Self.cameraPosition(item.location.coordinate)
            showsMap = true
            isPlacingPin = true
        }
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

        if record == nil, let duplicate = HealthFacilityMatching.duplicate(
            ofName: savedFacility.name, address: savedFacility.address, in: store.records, babyID: babyID
        ) {
            duplicateRecord = duplicate
            return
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
