import ImageIO
import PhotosUI
import SwiftUI

@MainActor
struct MilestonePostcardView: View {
    let payload: MilestonePayload
    let viewer: MilestoneViewerID?
    let isPushed: Bool
    let store: AppStore?

    init(payload: MilestonePayload, viewer: MilestoneViewerID? = nil, isPushed: Bool = false, store: AppStore? = nil) {
        self.payload = payload
        self.viewer = viewer
        self.isPushed = isPushed
        self.store = store
    }

    var body: some View {
        let id = payload.id
        let scope = store?.milestoneScope
        if store == nil || (scope?.babyID == id.babyID && scope?.viewer == viewer) {
            let key = viewer
                .map { "milestone.postcard.viewer.\(id.babyID.uuidString).\(id.kind.rawValue).\($0.rawValue)" }
            MilestonePostcardEditor(payload: payload, settingsKey: key, isPushed: isPushed, store: store)
                .id(Session(id: id, viewer: viewer, generation: scope?.generation))
        } else {
            ContentUnavailableView("Достижение недоступно", systemImage: "calendar")
        }
    }

    private struct Session: Hashable {
        let id: MilestoneID
        let viewer: MilestoneViewerID?
        let generation: UUID?
    }
}

@MainActor
private struct MilestonePostcardEditor: View {
    let payload: MilestonePayload
    let settingsKey: String?
    let isPushed: Bool
    let store: AppStore?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var options: MilestonePostcardOptions
    @State private var tool: MilestonePostcardTool = .template
    @State private var fullscreen: FullscreenPresentation?
    @State private var pickerItem: PhotosPickerItem?
    @State private var photo: UIImage?
    @State private var usesDiaryPhoto = false
    @State private var loadedDiaryPhoto: PhotoRequest?
    @State private var illustration: UIImage?
    @State private var illustrationLoaded = false
    @State private var monthPhotos: [Int: UIImage] = [:]
    @State private var monthPhotoIDs: [Int: UUID] = [:]
    @State private var loadedMonths: MonthRequest?
    @State private var selectedMonth = 1
    @State private var choosingMonth: MonthSlot?
    @State private var export: ExportRequest?
    @State private var shareFile: MilestonePostcardFile?
    @State private var feedback: Feedback?
    @State private var confirmReset = false

    init(payload: MilestonePayload, settingsKey: String?, isPushed: Bool, store: AppStore?) {
        self.payload = payload
        self.settingsKey = settingsKey
        self.isPushed = isPushed
        self.store = store
        let saved = settingsKey.flatMap { UserDefaults.standard.data(forKey: $0) }
            .flatMap { try? JSONDecoder().decode(MilestonePostcardOptions.self, from: $0) }
        var options = saved ?? MilestonePostcardOptions()
        if payload.id.kind != .month12, options.template.usesMonths {
            options.template = .fairytale
        }
        _options = State(initialValue: options)
    }

    var body: some View {
        Group {
            if isPushed {
                editor
            } else {
                NavigationStack {
                    editor.toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Закрыть", systemImage: "xmark") { dismiss() }
                                .tint(AppDesign.Palette.primaryText)
                                .accessibilityIdentifier("milestone.postcard.close")
                        }
                    }
                }
            }
        }
        .task(id: payload.id) {
            let image = await MilestoneArt.image(for: payload.id.kind, role: .postcard)
            guard !Task.isCancelled else { return }
            illustration = image.map { UIImage(cgImage: $0) }
            illustrationLoaded = true
        }
        .task(id: pickerItem) {
            if let pickerItem {
                await loadPhoto(pickerItem)
            }
        }
        .task(id: monthRequest) { [request = monthRequest] in
            await loadMonths(request)
        }
        .task(id: usesDiaryPhoto ? photoRequest : nil) { [request = photoRequest] in
            guard usesDiaryPhoto else { return }
            await loadDiaryPhoto(request)
        }
        .task(id: export) { [request = export] in
            if let request {
                await exportPostcard(request)
            }
        }
        .sheet(item: $choosingMonth) { slot in
            if let store {
                let request = photoRequest
                MilestonePostcardMonthPicker(
                    month: slot.id,
                    period: payload.window.monthPeriods[slot.id - 1],
                    provider: MilestonePhotoProvider(store: store, payload: payload),
                    override: options.monthOverrides[slot.id],
                    illustrated: options.illustratedMonths.contains(slot.id)
                ) { override in
                    guard request == photoRequest else { return }
                    replaceMonth(slot.id, with: override)
                }
                .id(request.revision)
            }
        }
        .onChange(of: photoRequest) {
            export = nil
            shareFile = nil
            choosingMonth = nil
            fullscreen = nil
        }
        .fullScreenCover(item: $fullscreen) { presentation in
            if presentation.photos == photoRequest {
                MilestonePostcardFullscreen(artwork: presentation.artwork)
            } else {
                AppDesign.Palette.groupedBackground.ignoresSafeArea()
            }
        }
        .sheet(item: $shareFile) { file in
            MilestonePostcardShareSheet(file: file) {
                feedback = .error("Не удалось поделиться открыткой.")
            }
        }
        .alert(item: $feedback) { feedback in
            switch feedback {
            case let .error(message):
                Alert(title: Text("Не удалось выполнить действие"), message: Text(message))
            case let .notice(message):
                Alert(title: Text(message))
            case .saved:
                Alert(title: Text("Открытка сохранена в «Фото»"))
            }
        }
    }

    private var editor: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let isWide = !dynamicTypeSize.isAccessibilitySize && (
                size.width >= 652 || (size.width >= 560 && size.width > size.height * 1.5)
            )
            if isWide {
                HStack(spacing: AppDesign.Spacing.group) {
                    preview
                    controls(panelHeight: max(0, size.height - 88))
                        .frame(width: min(420, size.width * 0.52))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            } else {
                VStack(spacing: 0) {
                    preview
                    let panelFraction = dynamicTypeSize.isAccessibilitySize && tool == .template ? 0.30 : 0.55
                    controls(panelHeight: size.height * panelFraction)
                }
            }
        }
        .background {
            AppDesign.Palette.groupedBackground
                .overlay {
                    LinearGradient(
                        colors: [AppDesign.Palette.accent.opacity(0.04), AppDesign.Palette.accent.opacity(0.09)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .ignoresSafeArea()
        }
        .navigationTitle("Открытка")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                shareMenu
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }

    private var preview: some View {
        let rendered = artwork()
        return GeometryReader { geometry in
            let size = options.format.size
            let ratio = size.width / size.height
            let width = min(geometry.size.width, geometry.size.height * ratio)
            Button {
                guard canOpenFullscreen else { return }
                fullscreen = FullscreenPresentation(photos: photoRequest, artwork: artwork())
            } label: {
                MilestonePostcardPreview(artwork: rendered, showsLoadingIndicator: true)
                    .id(previewPhotos)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .frame(width: width, height: width / ratio)
                    .clipShape(.rect(cornerRadius: 5))
                    .shadow(color: .black.opacity(0.14), radius: 7, y: 4)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canOpenFullscreen)
            .accessibilityLabel(rendered.accessibilityText)
            .accessibilityHint("Открывает открытку на весь экран")
            .accessibilityIdentifier("milestone.postcard.preview")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(AppDesign.Spacing.group)
    }

    private var canOpenFullscreen: Bool {
        export == nil && shareFile == nil
    }

    private func controls(panelHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            if tool == .template, !dynamicTypeSize.isAccessibilitySize, panelHeight >= 110 {
                templateTools
                    .padding(.vertical, AppDesign.Spacing.related)
            } else {
                ScrollView { toolPanel }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDismissesKeyboard(.interactively)
                    .frame(height: panelHeight)
                    .id(tool)
            }
            toolBar
                .padding(.top, AppDesign.Spacing.row)
                .padding(.horizontal, AppDesign.Spacing.group)
                .padding(.bottom, AppDesign.Spacing.group)
        }
        .disabled(export != nil)
    }

    @ViewBuilder
    private var toolBar: some View {
        if dynamicTypeSize.isAccessibilitySize {
            accessibleToolMenu
        } else {
            compactToolBar
        }
    }

    private var accessibleToolMenu: some View {
        Menu {
            ForEach(MilestonePostcardTool.allCases) { item in
                Button {
                    tool = item
                } label: {
                    Label(item.label, systemImage: tool == item ? "checkmark" : item.icon)
                }
            }
        } label: {
            Label(tool.label, systemImage: "chevron.up.chevron.down")
                .font(AppDesign.Typography.detail)
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                .padding(.horizontal, AppDesign.Spacing.row)
        }
        .accessibilityLabel("Настройки открытки")
        .accessibilityValue(tool.label)
    }

    private var compactToolBar: some View {
        HStack(spacing: AppDesign.Spacing.related) {
            ForEach(MilestonePostcardTool.allCases) { item in
                Button {
                    tool = item
                } label: {
                    VStack(spacing: AppDesign.Spacing.related) {
                        Image(systemName: item.icon)
                            .font(.title3)
                            .accessibilityHidden(true)
                        Text(item.label)
                            .font(AppDesign.Typography.detail)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, AppDesign.Spacing.related)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(tool == item ? AppDesign.Palette.accent : AppDesign.Palette.primaryText)
                    .background(tool == item ? AppDesign.Palette.accent.opacity(0.14) : .clear,
                                in: CardAppearance.buttonShape)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tool == item ? .isSelected : [])
            }
        }
        .padding(6)
        .background(.regularMaterial, in: .rect(cornerRadius: AppDesign.Radius.card))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
    }

    private var toolPanel: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            switch tool {
            case .template:
                templateTools
            case .photo:
                switch options.template {
                case .fairytale:
                    Text("В «Сказке» используется иллюстрация. Для снимка выберите шаблон «Фотография».")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                    Button("Выбрать шаблон «Фотография»") {
                        setting(\.template).wrappedValue = .photo
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                case .photo, .minimal:
                    singlePhotoTools
                case .circle, .album:
                    monthTools
                }
            case .content:
                contentTools
            case .format:
                Picker("Формат", selection: setting(\.format)) {
                    ForEach(MilestonePostcardFormat.allCases, id: \.self) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                .pickerStyle(.menu)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AppDesign.Spacing.row)
    }

    private var templateTools: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: AppDesign.Spacing.group) {
                    templateTiles()
                }
            } else if templates.count > 3 {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: AppDesign.Spacing.group) {
                        templateTiles(width: 96)
                    }
                    .padding(.horizontal, AppDesign.Spacing.actionInset)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                HStack(alignment: .top, spacing: AppDesign.Spacing.group) {
                    templateTiles()
                }
                .padding(.horizontal, AppDesign.Spacing.actionInset)
            }
        }
        .id(previewPhotos)
    }

    private func templateTiles(width: CGFloat? = nil) -> some View {
        ForEach(templates, id: \.self) { template in
            MilestonePostcardTemplateTile(
                template: template,
                artwork: artwork(template: template),
                selected: options.template == template
            ) {
                setting(\.template).wrappedValue = template
            }
            .frame(width: width)
        }
    }

    private var templates: [MilestonePostcardTemplate] {
        MilestonePostcardTemplate.allCases.filter { payload.id.kind == .month12 || !$0.usesMonths }
    }

    private var singlePhotoTools: some View {
        let pickerTitle = visiblePhoto == nil ? "Выбрать фото" : "Заменить фото"
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Label(pickerTitle, systemImage: "photo")
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
            }
            Text("Фото из медиатеки используется только до закрытия редактора. Настройки оформления сохраняются.")
                .font(AppDesign.Typography.detail)
                .foregroundStyle(AppDesign.Palette.secondaryText)
            if store != nil, payload.window.monthPeriods.isEmpty {
                Button("Использовать фото из дневника", systemImage: "photo.on.rectangle") {
                    photo = nil
                    loadedDiaryPhoto = nil
                    usesDiaryPhoto = true
                    setting(\.crop).wrappedValue = MilestonePostcardCrop()
                }
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
                .disabled(pickerItem != nil || usesDiaryPhoto)
            }
            if pickerItem != nil || diaryPhotoPending {
                ProgressView("Загрузка фото…")
            }
            if visiblePhoto != nil {
                MilestonePostcardCropControls(crop: setting(\.crop))
            }
            if visiblePhoto != nil || usesDiaryPhoto {
                Button("Вернуть иллюстрацию") {
                    pickerItem = nil
                    usesDiaryPhoto = false
                    loadedDiaryPhoto = nil
                    photo = nil
                    setting(\.crop).wrappedValue = MilestonePostcardCrop()
                }
                .frame(minHeight: AppDesign.Metrics.minimumTouch)
            }
        }
    }

    private var monthTools: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            Text("12 месяцев").font(AppDesign.Typography.itemTitle)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: AppDesign.Spacing.group) {
                    ForEach(1 ... 12, id: \.self) { month in
                        MilestonePostcardMonthTile(
                            month: month,
                            image: visibleMonthPhotos[month],
                            selected: selectedMonth == month
                        ) {
                            selectedMonth = month
                        }
                    }
                }
                .padding(.vertical, AppDesign.Spacing.related)
            }
            if loadedMonths != monthRequest {
                ProgressView("Подбираем снимки…")
            } else {
                Text("Месяц \(selectedMonth)")
                    .font(AppDesign.Typography.itemTitle)
                if store != nil, payload.window.monthPeriods.indices.contains(selectedMonth - 1) {
                    Button(visibleMonthPhotos[selectedMonth] == nil ? "Выбрать фото" : "Заменить фото",
                           systemImage: "photo.on.rectangle")
                    {
                        choosingMonth = MonthSlot(id: selectedMonth)
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    let illustrated = options.illustratedMonths.contains(selectedMonth)
                    if options.monthOverrides[selectedMonth] != nil || illustrated {
                        Button("Вернуть автовыбор", systemImage: "arrow.uturn.backward") {
                            replaceMonth(selectedMonth, with: nil)
                        }
                        .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    }
                    if !illustrated {
                        Button("Использовать иллюстрацию", systemImage: "sparkles") {
                            illustrateMonth(selectedMonth)
                        }
                        .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    }
                }
                if visibleMonthPhotos[selectedMonth] != nil {
                    MilestonePostcardCropControls(crop: monthCrop(selectedMonth))
                } else if options.illustratedMonths.contains(selectedMonth) {
                    Text("На открытке будет иллюстрация.")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                } else {
                    Text("Пока нет снимка. На открытке будет иллюстрация.")
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(AppDesign.Palette.secondaryText)
                }
            }
        }
    }

    private var contentTools: some View {
        let rendered = artwork()
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            Text("Показывать на открытке").font(AppDesign.Typography.itemTitle)
            ForEach(editableFields, id: \.self) { field in
                if field == .caption || field == .logo || rendered.value(for: field) != nil {
                    Toggle(field == .age ? "Поздравление с возрастом" : field.label, isOn: visibility(of: field))
                        .frame(minHeight: AppDesign.Metrics.minimumTouch)
                }
            }
            if !options.hidden.contains(.caption) {
                TextField("Текст подписи", text: setting(\.caption), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
            }
        }
    }

    private var editableFields: [MilestonePostcardField] {
        if options.template == .fairytale {
            return MilestonePostcardField.allCases
        }
        return [.name, .age, .date, .caption, .logo]
    }

    private var shareMenu: some View {
        Menu {
            Button("Сохранить в «Фото»", systemImage: "square.and.arrow.down") {
                export = ExportRequest(action: .save, photos: photoRequest)
            }
            .disabled(!canExport)
            Button("Поделиться PNG", systemImage: "square.and.arrow.up") {
                export = ExportRequest(action: .share, photos: photoRequest)
            }
            .disabled(!canExport)
            Divider()
            Button("Сбросить настройки", systemImage: "arrow.counterclockwise", role: .destructive) {
                confirmReset = true
            }
        } label: {
            Group {
                if export != nil {
                    ProgressView().tint(AppDesign.Palette.onAccent)
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .font(.body.weight(.semibold))
                }
            }
            .foregroundStyle(AppDesign.Palette.onAccent)
            .frame(width: AppDesign.Metrics.minimumTouch, height: AppDesign.Metrics.minimumTouch)
            .background(AppDesign.Palette.accent, in: Circle())
        }
        .disabled(export != nil)
        .accessibilityLabel(export == nil ? "Поделиться открыткой" : "Подготовка открытки…")
        .accessibilityIdentifier("milestone.postcard.share")
        .alert("Сбросить настройки открытки?", isPresented: $confirmReset) {
            Button("Отмена", role: .cancel) {}
            Button("Сбросить", role: .destructive, action: reset)
        }
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<MilestonePostcardOptions, Value>) -> Binding<Value> {
        Binding {
            options[keyPath: keyPath]
        } set: { value in
            options[keyPath: keyPath] = value
            persistOptions()
        }
    }

    private func visibility(of field: MilestonePostcardField) -> Binding<Bool> {
        let hidden = setting(\.hidden)
        return Binding {
            !hidden.wrappedValue.contains(field)
        } set: { visible in
            if visible {
                hidden.wrappedValue.remove(field)
            } else {
                hidden.wrappedValue.insert(field)
            }
        }
    }

    private func monthCrop(_ month: Int) -> Binding<MilestonePostcardCrop> {
        Binding {
            options.monthCrops[month] ?? MilestonePostcardCrop()
        } set: { crop in
            options.monthCrops[month] = crop
            persistOptions()
        }
    }

    private func replaceMonth(_ month: Int, with override: UUID?) {
        let wasIllustrated = options.illustratedMonths.remove(month) != nil
        guard wasIllustrated || options.monthOverrides[month] != override else { return }
        options.monthOverrides[month] = override
        options.monthCrops[month] = nil
        persistOptions()
    }

    private func illustrateMonth(_ month: Int) {
        options.illustratedMonths.insert(month)
        options.monthOverrides[month] = nil
        options.monthCrops[month] = nil
        persistOptions()
    }

    private func persistOptions() {
        if let settingsKey, let data = try? JSONEncoder().encode(options) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    private func reset() {
        pickerItem = nil
        usesDiaryPhoto = false
        loadedDiaryPhoto = nil
        photo = nil
        selectedMonth = 1
        options = MilestonePostcardOptions()
        if let settingsKey {
            UserDefaults.standard.removeObject(forKey: settingsKey)
        }
    }

    private func artwork(template: MilestonePostcardTemplate? = nil) -> MilestonePostcardArtwork {
        var options = options
        options.template = template ?? options.template
        return MilestonePostcardArtwork(
            payload: payload,
            options: options,
            photo: visiblePhoto,
            illustration: illustration,
            crop: options.crop,
            monthPhotos: visibleMonthPhotos
        )
    }

    private var photoRequest: PhotoRequest {
        PhotoRequest(scope: store?.milestoneScope, window: payload.window, revision: store?.photoGallery.revision)
    }

    private var diaryPhotoPending: Bool {
        usesDiaryPhoto && loadedDiaryPhoto != photoRequest
    }

    private var visiblePhoto: UIImage? {
        diaryPhotoPending ? nil : photo
    }

    private var monthRequest: MonthRequest {
        MonthRequest(photos: photoRequest, overrides: options.monthOverrides,
                     illustrated: options.illustratedMonths)
    }

    private var previewPhotos: PreviewPhotos {
        PreviewPhotos(revision: photoRequest.revision, single: visiblePhoto.map(ObjectIdentifier.init),
                      months: Set(visibleMonthPhotos.keys))
    }

    private var visibleMonthPhotos: [Int: UIImage] {
        guard loadedMonths?.photos == photoRequest else { return [:] }
        return monthPhotos.filter { month, _ in
            !options.illustratedMonths.contains(month)
                && loadedMonths?.overrides[month] == options.monthOverrides[month]
        }
    }

    private func loadMonths(_ request: MonthRequest) async {
        guard !Task.isCancelled, request == monthRequest else { return }
        guard payload.id.kind == .month12, let store else {
            loadedMonths = request
            return
        }
        let provider = MilestonePhotoProvider(store: store, payload: payload)
        do {
            let selection = try await provider.selection(overrides: request.overrides)
            guard !Task.isCancelled, request == monthRequest else { return }
            var images: [Int: UIImage] = [:]
            var ids: [Int: UUID] = [:]
            for (month, photo) in selection.months.sorted(by: { $0.key < $1.key })
                where !request.illustrated.contains(month)
            {
                if loadedMonths?.photos == request.photos, monthPhotoIDs[month] == photo.id,
                   let previous = monthPhotos[month]
                {
                    images[month] = previous
                } else if let image = try await provider.image(for: photo, maxPixelSize: 960) {
                    images[month] = UIImage(cgImage: image)
                }
                ids[month] = photo.id
            }
            guard !Task.isCancelled, request == monthRequest else { return }
            monthPhotos = images
            monthPhotoIDs = ids
            loadedMonths = request
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, request == monthRequest else { return }
            monthPhotos = [:]
            monthPhotoIDs = [:]
            loadedMonths = request
            feedback = .error("Не удалось загрузить снимки из дневника.")
        }
    }

    private func loadDiaryPhoto(_ request: PhotoRequest) async {
        guard !Task.isCancelled, let store, usesDiaryPhoto, request == photoRequest else { return }
        let provider = MilestonePhotoProvider(store: store, payload: payload)
        do {
            let candidate = try await provider.personalPhoto(for: payload.id.kind)
            let image = if let candidate {
                try await provider.image(for: candidate, maxPixelSize: 2048)
            } else {
                nil as CGImage?
            }
            guard !Task.isCancelled, usesDiaryPhoto, request == photoRequest else { return }
            photo = image.map { UIImage(cgImage: $0) }
            loadedDiaryPhoto = request
            if image == nil {
                feedback = .notice("В дневнике нет доступного снимка за этот период.")
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, usesDiaryPhoto, request == photoRequest else { return }
            photo = nil
            loadedDiaryPhoto = request
            feedback = .error("Не удалось загрузить снимок из дневника.")
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        defer {
            if !Task.isCancelled, pickerItem == item {
                pickerItem = nil
            }
        }
        do {
            let data = try await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled, pickerItem == item else { return }
            guard let data, let thumbnail = await Self.decodePhoto(data) else {
                if !Task.isCancelled, pickerItem == item {
                    feedback = .error("Не удалось открыть выбранное фото.")
                }
                return
            }
            guard !Task.isCancelled, pickerItem == item else { return }
            usesDiaryPhoto = false
            loadedDiaryPhoto = nil
            photo = UIImage(cgImage: thumbnail)
            setting(\.crop).wrappedValue = MilestonePostcardCrop()
        } catch {
            guard !Task.isCancelled, pickerItem == item else { return }
            feedback = .error("Фото недоступно. Выберите снимок, сохранённый на устройстве.")
        }
    }

    @concurrent
    private static func decodePhoto(_ data: Data) async -> CGImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 3240,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    private var canExport: Bool {
        illustrationLoaded && pickerItem == nil && !diaryPhotoPending
            && (!options.template.usesMonths || loadedMonths == monthRequest)
    }

    private func exportPostcard(_ request: ExportRequest) async {
        defer {
            if export == request {
                export = nil
            }
        }
        guard isCurrent(request) else { return }
        let data = await artwork().png(colorScheme: colorScheme)
        guard isCurrent(request) else { return }
        guard let data else {
            feedback = .error("Не удалось создать PNG.")
            return
        }

        switch request.action {
        case .save:
            await saveToPhotos(data, request: request)
        case .share:
            do {
                let file = try await MilestonePostcardFile.write(data)
                guard isCurrent(request) else { return }
                shareFile = file
            } catch {
                if isCurrent(request) {
                    feedback = .error("Не удалось подготовить файл для отправки.")
                }
            }
        }
    }

    private func isCurrent(_ request: ExportRequest) -> Bool {
        !Task.isCancelled && export == request && canExport
            && photoRequest == request.photos
    }

    private func saveToPhotos(_ data: Data, request: ExportRequest) async {
        let library = PhotoLibraryService()
        let authorized = await library.authorizeAdding()
        guard isCurrent(request) else { return }
        guard authorized else {
            feedback = .error("Разрешите добавление фото в настройках iOS.")
            return
        }
        do {
            _ = try await library.saveOriginal(data, capturedAt: Date(), requestPermission: false)
            if isCurrent(request) {
                feedback = .saved
            }
        } catch {
            if isCurrent(request) {
                feedback = .error("Не удалось сохранить открытку в «Фото».")
            }
        }
    }

    private struct PhotoRequest: Equatable {
        let scope: MilestoneLifecycle.Scope?
        let window: MilestoneWindow
        let revision: Int?
    }

    private struct FullscreenPresentation: Identifiable {
        let photos: PhotoRequest
        let artwork: MilestonePostcardArtwork
        let id = UUID()
    }

    private struct MonthRequest: Equatable {
        let photos: PhotoRequest
        let overrides: [Int: UUID]
        let illustrated: Set<Int>
    }

    /// The raster views keep their old frame while redrawing; don't retain it when photo eligibility changes.
    private struct PreviewPhotos: Hashable {
        let revision: Int?
        let single: ObjectIdentifier?
        let months: Set<Int>
    }

    private struct MonthSlot: Identifiable {
        let id: Int
    }

    private enum ExportAction { case save, share }

    private struct ExportRequest: Equatable {
        let action: ExportAction
        let photos: PhotoRequest
        private let id = UUID()
    }

    private enum Feedback: Identifiable {
        case error(String), notice(String), saved

        var id: String {
            switch self {
            case let .error(message), let .notice(message): message
            case .saved: "saved"
            }
        }
    }
}
