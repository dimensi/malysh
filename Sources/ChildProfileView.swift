import SwiftUI

struct ChildProfileView: View {
    enum Destination: Hashable {
        case edit, history(MeasurementType), photos, report(UUID, generation: UUID), holdingGuide,
             holdingGuideSafety, holdingGuidePose(String), milestones(UUID), milestone(MilestoneID)
    }

    @Bindable var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var measurementIconHeight = 20.0
    @State private var choosesMeasurement = false
    @State private var measurementGridFitsThreeColumns = true
    @Binding var editingMeasurement: MeasurementPresentation?
    @Binding var photoAddPresentationBusy: Bool
    @Binding var albumPresentationBusy: Bool
    let onAlbumDismiss: () -> Void
    let showsHealth: Bool
    let openHealth: () -> Void

    var body: some View {
        overview
            .navigationTitle("Малыш")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(for: Destination.self, destination: destination)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if store.baby != nil {
                        NavigationLink(value: Destination.edit) {
                            Label("Редактировать профиль", systemImage: "pencil")
                        }
                        .accessibilityIdentifier("child.profile.edit")
                    }
                }
            }
    }

    @ViewBuilder
    private func destination(_ route: Destination) -> some View {
        switch route {
        case .edit:
            if let baby = store.baby {
                ChildProfileEditor(store: store, baby: baby)
            }
        case let .history(type):
            MeasurementHistoryView(store: store, type: type, editing: $editingMeasurement)
        case .photos:
            PhotoGalleryView(store: store, isPresenting: $albumPresentationBusy, onDismiss: onAlbumDismiss)
        case let .report(id, generation):
            DiaryPDFReportView(store: store, diaryID: id, generation: generation)
        case .holdingGuide:
            holdingGuideDestination
        case .holdingGuideSafety:
            holdingGuideSafetyDestination
        case let .holdingGuidePose(id):
            holdingGuidePoseDestination(id: id)
        case let .milestones(babyID):
            milestoneDestination {
                MilestoneCollectionView(store: store, babyID: babyID)
            }
        case let .milestone(id):
            milestoneDestination {
                MilestoneDetailView(store: store, id: id)
            }
        }
    }

    @ViewBuilder
    private func milestoneDestination(@ViewBuilder _ content: () -> some View) -> some View {
        if store.milestonesEnabled {
            content()
        }
    }

    private var isHoldingGuideEntryVisible: Bool {
        HoldingGuidePresentation.isEntryVisible(
            HoldingGuideCatalogLoader.bundled,
            isDebugBuild: HoldingGuideBuild.isDebugBuild
        )
    }

    @ViewBuilder
    private var holdingGuideDestination: some View {
        if isHoldingGuideEntryVisible, let baby = store.baby {
            HoldingGuideCatalogView(baby: baby)
        } else {
            HoldingGuideRouteUnavailableView()
        }
    }

    @ViewBuilder
    private var holdingGuideSafetyDestination: some View {
        if isHoldingGuideEntryVisible {
            switch HoldingGuideCatalogLoader.bundled {
            case let .loaded(catalog):
                HoldingGuideSafetyView(catalog: catalog)
            case let .unavailable(error):
                HoldingGuideUnavailableView(error: error)
            }
        } else {
            HoldingGuideRouteUnavailableView()
        }
    }

    @ViewBuilder
    private func holdingGuidePoseDestination(id: String) -> some View {
        if case let .loaded(catalog) = HoldingGuideCatalogLoader.bundled,
           let pose = HoldingGuidePresentation.pose(
               id: id,
               in: catalog,
               isDebugBuild: HoldingGuideBuild.isDebugBuild
           )
        {
            HoldingGuideDetailView(catalog: catalog, pose: pose)
        } else {
            HoldingGuideRouteUnavailableView()
        }
    }

    private var overview: some View {
        DiaryAdaptiveLayout(paneInset: AppDesign.Spacing.contentInset) { isExpanded in
            let layout = isExpanded
                ? AnyLayout(HStackLayout(alignment: .top, spacing: AppDesign.Spacing.section))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: AppDesign.Spacing.section))
            DiaryRootScroll {
                if let baby = store.baby {
                    header(baby)
                    if showsHealth, store.healthProAccess != .checking {
                        Button(action: openHealth) {
                            profileCardLabel(
                                "Здоровье",
                                subtitle: "Прививки, осмотры и визиты",
                                symbol: "cross.case",
                                showsChevron: false,
                                showsProBadge: !store.healthProAccess.allowsHealth
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("health.profile")
                    } else {
                        Divider()
                    }
                    // Change the arrangement without remounting the photo import button.
                    layout {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                            measurements(babyID: baby.id)
                            if isExpanded {
                                reportLink(babyID: baby.id)
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilitySortPriority(1)
                        if !isExpanded {
                            Divider()
                        }
                        album(babyID: baby.id)
                            .accessibilityElement(children: .contain)
                    }
                    if !isExpanded {
                        Divider()
                        reportLink(babyID: baby.id)
                    }
                    if baby.birthDateConfirmed, store.canOpenMilestones(for: baby.id) {
                        milestoneLink(babyID: baby.id)
                    }
                    holdingGuideSection()
                }
            }
        }
    }

    private func milestoneLink(babyID: UUID) -> some View {
        let count = store.milestones.count(where: { $0.id.babyID == babyID })
        return NavigationLink(value: Destination.milestones(babyID)) {
            profileCardLabel(
                "Достижения",
                subtitle: "Первый год · \(count) из \(MilestoneKind.allCases.count)",
                symbol: "sparkles"
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("child.profile.milestones")
    }

    private func reportLink(babyID: UUID) -> some View {
        NavigationLink(value: Destination.report(babyID, generation: store.persistence.generation)) {
            profileCardLabel(
                "Отчёт для педиатра",
                subtitle: "Кормления, подгузники, сон и измерения в PDF",
                symbol: "doc.text"
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("child.profile.report")
        .disabled(store.cloudSwitchInProgress || store.diaryRemovalInProgress)
    }

    private func profileCardLabel(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        symbol: String,
        showsChevron: Bool = true,
        showsProBadge: Bool = false
    ) -> some View {
        HStack(spacing: AppDesign.Spacing.row) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(title).font(AppDesign.Typography.itemTitle)
                Text(subtitle)
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(.secondary)
            }
            if showsProBadge {
                Spacer(minLength: AppDesign.Spacing.related)
                Text("Про")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppDesign.Palette.accent)
                    .padding(.horizontal, AppDesign.Spacing.group)
                    .padding(.vertical, AppDesign.Spacing.related)
                    .background(AppDesign.Palette.accent.opacity(0.12), in: Capsule())
            } else if showsChevron {
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: AppDesign.Metrics.minimumTouch)
        .foregroundStyle(AppDesign.Palette.primaryText)
        .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.row)
        .contentShape(RoundedRectangle(cornerRadius: AppDesign.Radius.card))
    }

    @ViewBuilder
    private func holdingGuideSection() -> some View {
        if isHoldingGuideEntryVisible {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                Text("Справочник")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                NavigationLink(value: Destination.holdingGuide) {
                    profileCardLabel("Как держать малыша", subtitle: "Позы ношения на руках", symbol: "book.closed")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("child.profile.holdingGuide")
            }
        }
    }

    private func header(_ baby: Baby) -> some View {
        ChildHeader(diaryIsShared: store.isSharedDiary) {
            NavigationLink(value: Destination.photos) {
                ChildPhotoAvatar(store: store)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Фотографии малыша")
            .accessibilityIdentifier("child.profile.avatar")
            .accessibilityValue(ChildPhotoAvatar.accessibilityValue(for: store))
        } name: {
            Text(baby.name)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("child.profile.name")
        } details: {
            TimelineView(.everyMinute) { context in
                if let age = baby.ageLabel(now: context.date) {
                    Text(age)
                        .accessibilityIdentifier("child.profile.age")
                } else {
                    Text("Дата рождения не указана")
                }
            }
        } trailing: {
            EmptyView()
        }
    }

    private func measurements(babyID: UUID) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: AppDesign.Spacing.group, alignment: .top),
            count: dynamicTypeSize >= .xxLarge || !measurementGridFitsThreeColumns ? 1 : 3
        )
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            Text("Измерения").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: AppDesign.Spacing.group) {
                ForEach(MeasurementType.allCases, id: \.self) { type in
                    measurementCard(type)
                }
            }
            Button {
                choosesMeasurement = true
            } label: {
                Label("Добавить измерение", systemImage: "plus")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
                    .padding(.vertical, AppDesign.Spacing.related)
                    .foregroundStyle(AppDesign.Palette.primaryText)
                    .background(AppDesign.Palette.sleep, in: RoundedRectangle(cornerRadius: AppDesign.Radius.card))
                    .contentShape(RoundedRectangle(cornerRadius: AppDesign.Radius.card))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("child.measurement.add")
            .confirmationDialog("Что измерили?", isPresented: $choosesMeasurement, titleVisibility: .visible) {
                ForEach(MeasurementType.allCases, id: \.self) { type in
                    Button(type.label) {
                        editingMeasurement = MeasurementPresentation(
                            measurement: ChildMeasurement(babyID: babyID, type: type, value: 0),
                            isNew: true
                        )
                    }
                }
                Button("Отмена", role: .cancel) {}
            }
        }
        .onGeometryChange(for: Bool.self) { geometry in
            geometry.size.width >= 3 * 96 + 2 * AppDesign.Spacing.group
        } action: { fits in
            measurementGridFitsThreeColumns = fits
        }
    }

    private func measurementCard(_ type: MeasurementType) -> some View {
        let symbol = switch type {
        case .weight: "scalemass"
        case .height: "ruler"
        case .headCircumference: "circle.dashed"
        }
        let latest = store.measurements.filter { $0.type == type }.min(by: ChildMeasurement.newestFirst)
        let value = latest.map(measurementValue) ?? String(localized: "Нет данных")
        return NavigationLink(value: Destination.history(type)) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Image(systemName: symbol)
                    .font(AppDesign.Typography.detail)
                    .frame(height: measurementIconHeight)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(
                    type == .headCircumference && dynamicTypeSize < .xxLarge
                        ? String(localized: "Голова") : type.label
                )
                .font(AppDesign.Typography.itemTitle)
                Text(value)
                    .font(AppDesign.Typography.detail)
                    .foregroundStyle(latest == nil ? AppDesign.Palette.secondaryText : AppDesign.Palette.primaryText)
            }
            .frame(minHeight: AppDesign.Metrics.minimumTouch, alignment: .topLeading)
            .foregroundStyle(AppDesign.Palette.primaryText)
            .diaryCard(color: AppDesign.Palette.cardBackground, inset: AppDesign.Spacing.row)
            .contentShape(RoundedRectangle(cornerRadius: AppDesign.Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(type.label), \(value)")
        .accessibilityIdentifier("measurement.history.\(type)")
        .accessibilityHint("Открывает график и историю")
    }

    private func album(babyID: UUID) -> some View {
        let gallery = store.photoGallery
        _ = gallery.revision
        let target = try? gallery.target(for: babyID)
        let photos = try? gallery.photos(babyID: babyID)
        let latest = Array((photos ?? []).sorted(by: BabyPhoto.newestFirst).prefix(3))
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            NavigationLink(value: Destination.photos) {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                    HStack {
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                            Text("Фотоальбом").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                            if let photos {
                                Text(photos.isEmpty ? "Пока нет фотографий" : "Количество фото: \(photos.count)")
                                    .font(AppDesign.Typography.detail).foregroundStyle(.secondary)
                                    .accessibilityIdentifier("child.profile.photos.count")
                            } else {
                                Text("Фото пока недоступны").font(AppDesign.Typography.detail)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    HStack(spacing: AppDesign.Spacing.group) {
                        ForEach(0 ..< 3) { index in
                            let data = target.flatMap { target in
                                latest.indices.contains(index)
                                    ? gallery.data(for: latest[index], target: target, thumbnail: true) : nil
                            }
                            AppDesign.Palette.cardBackground
                                .aspectRatio(1, contentMode: .fit)
                                .overlay {
                                    if let data, let image = UIImage(data: data) {
                                        Image(uiImage: image).resizable().scaledToFill()
                                    } else {
                                        Image(systemName: "photo").foregroundStyle(.secondary)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: AppDesign.Metrics.brandMarkCornerRadius))
                        }
                    }
                    .accessibilityHidden(true)
                }
                .foregroundStyle(AppDesign.Palette.primaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("child.profile.photos")
            PhotoAddButton(
                store: store,
                isPresenting: $photoAddPresentationBusy,
                onDismiss: onAlbumDismiss,
                handlesServiceErrors: true,
                showsTitle: true
            )
        }
    }
}

private struct ChildProfileEditor: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var original: Baby
    @State private var name: String
    @State private var birthDate: Date
    @State private var hasBirthDate: Bool
    @State private var birthTimeSelection: Date?
    @State private var birthInputs: [MeasurementType: String] = [:]
    @State private var errorMessage: String?

    init(store: AppStore, baby: Baby) {
        self.store = store
        _original = State(initialValue: baby)
        _name = State(initialValue: baby.name)
        _birthDate = State(initialValue: baby.birthDateConfirmed ? baby.displayedBirthDate() : .now)
        _hasBirthDate = State(initialValue: baby.birthDateConfirmed)
        _birthTimeSelection = State(initialValue: baby.birthTime.map(Self.pickerDate(for:)))
    }

    private static var timePickerCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    /// DatePicker needs a Date. A fixed UTC day keeps its clock independent of DST.
    private static func pickerDate(for time: CivilTime) -> Date {
        Date(timeIntervalSince1970: TimeInterval(time.hour * 3600 + time.minute * 60))
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            Section("Имя") {
                TextField("Имя ребёнка", text: $name).textContentType(.givenName)
                    .accessibilityIdentifier("child.editor.name")
            }
            Section("Дата рождения") {
                if hasBirthDate {
                    DatePicker("Дата рождения", selection: $birthDate, in: ...Date(), displayedComponents: .date)
                        .accessibilityIdentifier("child.editor.birthDate")
                    if let birthTimeSelection {
                        DatePicker("Время рождения", selection: Binding(
                            get: { self.birthTimeSelection ?? birthTimeSelection },
                            set: { self.birthTimeSelection = $0 }
                        ), displayedComponents: .hourAndMinute)
                            .environment(\.calendar, Self.timePickerCalendar)
                            .environment(\.timeZone, .gmt)
                            .accessibilityIdentifier("child.editor.birthTime")
                        Button("Убрать время рождения") { self.birthTimeSelection = nil }
                            .frame(minHeight: AppDesign.Metrics.minimumTouch)
                            .accessibilityIdentifier("child.editor.removeBirthTime")
                    } else {
                        Button("Указать время рождения") {
                            birthTimeSelection = Self.pickerDate(for: CivilTime(date: .now))
                        }
                        .frame(minHeight: AppDesign.Metrics.minimumTouch)
                        .accessibilityIdentifier("child.editor.setBirthTime")
                    }
                    Button("Убрать дату рождения") {
                        hasBirthDate = false
                        birthTimeSelection = nil
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                } else {
                    Button("Указать дату рождения") { hasBirthDate = true }
                        .frame(minHeight: AppDesign.Metrics.minimumTouch)
                        .accessibilityIdentifier("child.editor.setBirthDate")
                }
            }
            if !original.birthMeasurementsCompleted {
                Section {
                    ForEach(MeasurementType.allCases, id: \.self) { type in
                        let label = String(localized: "\(type.label), \(type.unit)")
                        VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                            Text(label).font(AppDesign.Typography.detail)
                                .accessibilityHidden(true)
                            TextField("Необязательно", text: Binding(
                                get: { birthInputs[type, default: ""] },
                                set: { birthInputs[type] = $0 }
                            ))
                            .keyboardType(.decimalPad)
                            .accessibilityLabel(label)
                            .accessibilityIdentifier("child.editor.birth.\(type)")
                        }
                    }
                    Button("Пропустить измерения при рождении") { save(skipBirthMeasurements: true) }
                        .frame(minHeight: AppDesign.Metrics.minimumTouch)
                        .disabled(!canSave || birthInputs.values.contains { !$0.isEmpty })
                        .accessibilityIdentifier("child.editor.skipBirthMeasurements")
                } header: {
                    Text("При рождении")
                } footer: {
                    Text("Эти значения автоматически добавятся в историю измерений.")
                }
            }
        }
        .navigationTitle("Изменить профиль").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Сохранить") { save() }
                    .disabled(!canSave)
                    .accessibilityIdentifier("child.editor.save")
            }
        }
        .alert("Не удалось изменить профиль", isPresented: Binding(
            get: { errorMessage != nil },
            set: {
                if !$0 {
                    errorMessage = nil
                }
            }
        )) {
            Button("Понятно", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func save(skipBirthMeasurements: Bool = false) {
        var values: [MeasurementType: Double] = [:]
        for (type, input) in birthInputs {
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard let value = ChildMeasurement.editorValue(text), value.isFinite, value > 0 else {
                errorMessage = String(
                    localized: "Проверьте введённые значения. Измерение должно быть больше нуля."
                )
                return
            }
            values[type] = value
        }
        do {
            try store.updateChildProfile(
                babyID: original.id,
                name: name,
                birthDate: birthDate,
                birthDateConfirmed: hasBirthDate,
                birthTime: birthTimeSelection.map { CivilTime(date: $0, calendar: Self.timePickerCalendar) },
                replacing: original,
                birthMeasurements: values,
                skipBirthMeasurements: skipBirthMeasurements
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private func measurementValue(_ measurement: ChildMeasurement) -> String {
    let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0 ... 2))
    return switch measurement.type {
    case .weight:
        Measurement(value: measurement.value, unit: UnitMass.grams)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: number))
    case .height, .headCircumference:
        Measurement(value: measurement.value, unit: UnitLength.centimeters)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: number))
    }
}

struct MeasurementPresentation: Identifiable {
    let measurement: ChildMeasurement
    let isNew: Bool
    var id: UUID {
        measurement.id
    }
}

private struct MeasurementHistoryView: View {
    @Bindable var store: AppStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var editing: MeasurementPresentation?
    @State private var type: MeasurementType
    @State private var selectedIDs: [MeasurementType: UUID] = [:]

    init(store: AppStore, type: MeasurementType, editing: Binding<MeasurementPresentation?>) {
        self.store = store
        _editing = editing
        _type = State(initialValue: type)
    }

    private var records: [ChildMeasurement] {
        store.measurements.filter { $0.type == type }.sorted(by: ChildMeasurement.newestFirst)
    }

    var body: some View {
        let records = records
        DiaryAdaptiveLayout(paneInset: AppDesign.Spacing.contentInset) { isExpanded in
            let showsChart = isExpanded && !records.isEmpty
            let selected = records.first { $0.id == selectedIDs[type] } ?? records.first
            ScrollViewReader { scrollProxy in
                DiaryPanes(isExpanded: showsChart) {
                    history(records, selectedID: selected?.id, isExpanded: isExpanded)
                        .padding(.trailing, showsChart ? AppDesign.Spacing.contentInset : 0)
                        .id(type)
                } detail: {
                    details(records, selected: selected) { id in
                        selectedIDs[type] = id
                        scrollProxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            typeSelector
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppDesign.Spacing.contentInset)
                .padding(.vertical, AppDesign.Spacing.group)
                .background(AppDesign.Palette.groupedBackground)
        }
        .navigationTitle(type.label)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: addMeasurement) { Image(systemName: "plus") }
                    .accessibilityLabel("Добавить измерение")
                    .accessibilityIdentifier("measurement.add")
            }
        }
        .onChange(of: records.map(\.id)) { _, ids in
            if let selectedID = selectedIDs[type], !ids.contains(selectedID) {
                selectedIDs[type] = nil
            }
        }
    }

    @ViewBuilder private var typeSelector: some View {
        if dynamicTypeSize >= .xxLarge {
            typePicker(shortLabels: false).pickerStyle(.menu)
        } else {
            ViewThatFits(in: .horizontal) {
                typePicker(shortLabels: true)
                    .pickerStyle(.segmented)
                    .fixedSize(horizontal: true, vertical: false)
                typePicker(shortLabels: false).pickerStyle(.menu)
            }
        }
    }

    private func typePicker(shortLabels: Bool) -> some View {
        Picker("Показатель", selection: $type) {
            ForEach(MeasurementType.allCases, id: \.self) { option in
                Text(
                    shortLabels && option == .headCircumference
                        ? String(localized: "Голова") : option.label
                )
                .tag(option)
                .accessibilityLabel(option.label)
            }
        }
        .accessibilityIdentifier("measurement.type")
    }

    private func history(_ records: [ChildMeasurement], selectedID: UUID?, isExpanded: Bool) -> some View {
        List {
            if records.isEmpty {
                ContentUnavailableView(
                    "Пока нет измерений",
                    systemImage: "ruler",
                    description: Text("Добавьте первое измерение. Оно сохранится в дневнике ребёнка.")
                )
            } else {
                if !isExpanded {
                    Section {
                        MeasurementChart(type: type, records: records, selectedID: selectedID)
                            .frame(height: dynamicTypeSize.isAccessibilitySize ? 280 : 200)
                            .padding(.vertical, AppDesign.Spacing.row)
                    } header: { Text("\(type.label), \(type.unit)") }
                }
                Section("История измерений") {
                    ForEach(records) { record in
                        measurementRow(record, isSelected: record.id == selectedID, isExpanded: isExpanded)
                            .id(record.id)
                    }
                }
            }
        }
    }

    private func measurementRow(_ record: ChildMeasurement, isSelected: Bool, isExpanded: Bool) -> some View {
        Button {
            selectedIDs[type] = record.id
            if !isExpanded {
                edit(record)
            }
        } label: {
            HStack(spacing: AppDesign.Spacing.row) {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text(measurementValue(record)).font(.headline)
                    Text(record.measuredAt.formatted(date: .abbreviated, time: .shortened))
                        .font(AppDesign.Typography.detail).foregroundStyle(.secondary)
                    if let note = record.note, !note.isEmpty {
                        Text(note).font(AppDesign.Typography.detail)
                    }
                }
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(AppDesign.Palette.accent)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(AppDesign.Palette.primaryText)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("measurement.row.\(record.id)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .swipeActions {
            Button("Удалить", role: .destructive) {
                store.perform { try store.deleteMeasurement(id: record.id) }
            }
        }
    }

    private func details(_ records: [ChildMeasurement], selected: ChildMeasurement?, select: @escaping (UUID) -> Void)
        -> some View
    {
        ScrollView {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.section) {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                    Text("График измерений").font(.headline).accessibilityAddTraits(.isHeader)
                    MeasurementChart(type: type, records: records, selectedID: selected?.id, select: select)
                        .frame(height: 240)
                }
                .diaryCard(color: AppDesign.Palette.cardBackground)
                if let selected {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                        Text(measurementValue(selected)).font(.title2.bold())
                        Text(selected.measuredAt, format: .dateTime.day().month(.wide).year().hour().minute())
                            .font(AppDesign.Typography.detail)
                            .foregroundStyle(AppDesign.Palette.secondaryText)
                        Button {
                            edit(selected)
                        } label: {
                            Label("Изменить", systemImage: "pencil")
                                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                        }
                        .accessibilityIdentifier("measurement.selection.edit")
                    }
                    .diaryCard(color: AppDesign.Palette.cardBackground)
                    .accessibilityIdentifier("measurement.selection")
                }
            }
            .padding(AppDesign.Spacing.contentInset)
        }
        .background(AppDesign.Palette.groupedBackground)
    }

    private func addMeasurement() {
        guard let baby = store.baby else { return }
        editing = MeasurementPresentation(
            measurement: ChildMeasurement(babyID: baby.id, type: type, value: 0),
            isNew: true
        )
    }

    private func edit(_ record: ChildMeasurement) {
        editing = MeasurementPresentation(measurement: record, isNew: false)
    }
}

struct MeasurementEditor: View {
    let store: AppStore
    let measurement: ChildMeasurement
    let isNew: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var value: String
    @State private var measuredAt: Date
    @State private var note: String
    @State private var kilograms = false
    @State private var errorMessage: String?

    init(store: AppStore, measurement: ChildMeasurement, isNew: Bool) {
        self.store = store
        self.measurement = measurement
        self.isNew = isNew
        _value = State(initialValue: isNew ? "" : ChildMeasurement.editorText(value: measurement.value))
        _measuredAt = State(initialValue: measurement.measuredAt)
        _note = State(initialValue: measurement.note ?? "")
    }

    private var numericValue: Double? {
        ChildMeasurement.editorValue(value)
    }

    private var valid: Bool {
        numericValue.map { $0.isFinite && $0 > 0 } ?? false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(measurement.type.label) {
                    TextField("Значение", text: $value).keyboardType(.decimalPad)
                        .accessibilityIdentifier("measurement.editor.value")
                    if measurement.type == .weight {
                        Picker("Единица измерения", selection: $kilograms) {
                            Text("г").tag(false)
                            Text("кг").tag(true)
                        }.accessibilityIdentifier("measurement.editor.unit")
                            .onChange(of: kilograms) { old, new in
                                if let converted = ChildMeasurement.convertedWeightText(
                                    value,
                                    toKilograms: new && !old
                                ) {
                                    value = converted
                                }
                            }
                    } else {
                        LabeledContent("Единица измерения", value: measurement.type.unit)
                    }
                    DatePicker(
                        "Дата измерения",
                        selection: $measuredAt,
                        in: ...Date(),
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .accessibilityIdentifier("measurement.editor.date")
                }
                Section("Заметка") {
                    TextField("Необязательно", text: $note, axis: .vertical)
                        .accessibilityIdentifier("measurement.editor.note")
                }
                if !isNew {
                    Section {
                        Button("Удалить запись", role: .destructive) {
                            do {
                                try store.deleteMeasurement(id: measurement.id)
                                dismiss()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }.accessibilityIdentifier("measurement.editor.delete")
                    }
                }
            }
            .navigationTitle(isNew ? "Новое измерение" : "Изменить измерение")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        guard let number = numericValue else { return }
                        let record = ChildMeasurement(id: measurement.id, babyID: measurement.babyID,
                                                      type: measurement.type, measuredAt: measuredAt,
                                                      value: number * (kilograms ? 1000 : 1),
                                                      createdAt: measurement.createdAt,
                                                      modifiedAt: Date(),
                                                      note: note.trimmingCharacters(in: .whitespacesAndNewlines)
                                                          .isEmpty ? nil : note)
                        do {
                            try store.saveMeasurement(record, replacing: isNew ? nil : measurement)
                            dismiss()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }.disabled(!valid).accessibilityIdentifier("measurement.editor.save")
                }
            }
        }
        .alert("Не удалось изменить измерение", isPresented: Binding(
            get: { errorMessage != nil },
            set: {
                if !$0 {
                    errorMessage = nil
                }
            }
        )) {
            Button("Понятно", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }
}
