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
                .map { MilestonePostcardDraft.settingsKey(for: id, viewer: $0) }
            MilestonePostcardEditor(payload: payload, settingsKey: key, isPushed: isPushed, store: store, scope: scope)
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
    let scope: MilestoneLifecycle.Scope?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var options: MilestonePostcardOptions
    @State private var tool: MilestonePostcardTool = .template
    @State private var fullscreen: FullscreenPresentation?
    @State private var textEditor: TextPresentation?
    @State private var pausedCustomGreeting: String?
    @State private var showsPhotoLibrary = false
    @State private var photoImport: SinglePhotoImport?
    @State private var pickerItem: PhotosPickerItem?
    @State private var photo: UIImage?
    @State private var singlePhoto: MilestonePostcardDraft.Photo?
    @State private var loadedSinglePhoto: SinglePhotoRequest?
    @State private var savedSettings: Data?
    @State private var removalGeneration: UUID?
    @State private var hasAchievementPhoto = false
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

    init(payload: MilestonePayload, settingsKey: String?, isPushed: Bool, store: AppStore?,
         scope: MilestoneLifecycle.Scope?)
    {
        self.payload = payload
        self.settingsKey = settingsKey
        self.isPushed = isPushed
        self.store = store
        self.scope = scope
        let data = settingsKey.flatMap { UserDefaults.standard.data(forKey: $0) }
        let saved = data.flatMap { try? JSONDecoder().decode(MilestonePostcardDraft.self, from: $0) }
        var options = saved?.options ?? MilestonePostcardOptions()
        if payload.id.kind != .month12, options.template.usesMonths {
            options.template = .fairytale
        }
        _options = State(initialValue: options)
        _singlePhoto = State(initialValue: saved?.singlePhoto)
        _savedSettings = State(initialValue: data)
        _removalGeneration = State(initialValue: MilestonePostcardDraft.removalGeneration(
            for: payload.id.babyID, settingsKey: settingsKey
        ))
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
            if let viewer = scope?.viewer {
                let override = await MilestonePhotoOverrideStore.override(for: payload.id, viewer: viewer)
                guard !Task.isCancelled else { return }
                hasAchievementPhoto = override != nil
            }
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
        .task(id: singlePhotoRequest) { [request = singlePhotoRequest] in
            if let request {
                await restorePhoto(request)
            }
        }
        .task(id: diaryImport) { [request = diaryImport] in
            if let request {
                await importDiaryPhoto(request)
            }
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
        .onChange(of: photoRequest) { previous, current in
            export = nil
            shareFile = nil
            choosingMonth = nil
            fullscreen = nil
            textEditor = nil
            let sameWindow = previous.hasSameWindow(as: current)
            if !sameWindow || photoImport?.source != .library {
                showsPhotoLibrary = false
                pickerItem = nil
                photoImport = nil
            }
        }
        .photosPicker(isPresented: $showsPhotoLibrary, selection: $pickerItem, matching: .images)
        .sheet(item: $textEditor) { presentation in
            textPresentation(presentation)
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
            let inset = AppDesign.Spacing.row
            let isWide = !dynamicTypeSize.isAccessibilitySize && (
                size.width >= 652 || (size.width >= 560 && size.width > size.height * 1.5)
            )
            let ratio = options.format.size.width / options.format.size.height
            if isWide {
                let inspector = min(300, size.width * 0.44)
                let gap = AppDesign.Spacing.section
                let width = max(0, min(size.width - inspector - gap - 2 * inset, (size.height - 2 * inset) * ratio))
                HStack(spacing: gap) {
                    preview(width: width)
                    ScrollView { controls }
                        .scrollBounceBehavior(.basedOnSize)
                        .defaultScrollAnchor(.center, for: .alignment)
                        .frame(width: inspector)
                }
                .padding(.vertical, inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if dynamicTypeSize.isAccessibilitySize || size.height < 400 {
                ScrollView {
                    VStack(spacing: inset) {
                        preview(width: max(0, min(size.width - 2 * inset, size.height * 0.55 * ratio)))
                        controls
                    }
                    .frame(maxWidth: .infinity)
                    .padding(inset)
                }
                .defaultScrollAnchor(.center, for: .alignment)
            } else {
                VStack(spacing: inset) {
                    GeometryReader { canvas in
                        preview(width: min(canvas.size.width, canvas.size.height * ratio))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    controls.frame(maxWidth: 350)
                }
                .padding(inset)
            }
        }
        .background(AppDesign.Palette.groupedBackground.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                shareMenu
            }
        }
    }

    private func preview(width: CGFloat) -> some View {
        let rendered = artwork()
        let format = rendered.options.format.size
        let size = CGSize(width: max(0, width), height: max(0, width) * format.height / format.width)
        let month = options.template.usesMonths ? selectedMonth : nil
        let canCrop = options.template.usesMonths || options.template.supportsSinglePhoto
        let request = photoRequest
        let isDiaryBacked = month != nil || singlePhotoRequest?.diary != nil
        return ZStack(alignment: .topLeading) {
            Button {
                guard canEditPhoto else { return }
                fullscreen = FullscreenPresentation(photos: photoRequest, artwork: rendered)
            } label: {
                MilestonePostcardPreview(artwork: rendered, showsLoadingIndicator: true)
                    .id(previewPhotos)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .frame(width: size.width, height: size.height)
                    .clipShape(.rect(cornerRadius: 5))
                    .shadow(color: .black.opacity(0.14), radius: 7, y: 4)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canEditPhoto)
            .accessibilityLabel(rendered.accessibilityText)
            .accessibilityHint("Открывает открытку на весь экран")
            .accessibilityIdentifier("milestone.postcard.preview")

            if canCrop, let image = rendered.photo(forMonth: month) {
                MilestonePostcardCropEditor(artwork: rendered, size: size, month: month) { crop in
                    let current = photoRequest
                    guard request.hasSameWindow(as: current),
                          !isDiaryBacked || request.revision == current.revision,
                          options.template == rendered.options.template,
                          options.format == rendered.options.format, month == nil || month == selectedMonth,
                          artwork().photo(forMonth: month) === image,
                          canEditPhoto else { return }
                    saveCrop(crop, month: month)
                }
                .id(CropIdentity(
                    image: ObjectIdentifier(image),
                    revision: isDiaryBacked ? request.revision : nil,
                    template: options.template,
                    format: options.format,
                    month: month
                ))
                .clipShape(.rect(cornerRadius: 5))
                .allowsHitTesting(canEditPhoto)
                .accessibilityHidden(!canEditPhoto)
            }

            MilestonePostcardPreviewActions(
                artwork: rendered,
                size: size,
                selectedMonth: month,
                openPhoto: openPreviewPhoto,
                openText: openText
            )
            .disabled(!canEditPhoto)
        }
        .frame(width: size.width, height: size.height)
    }

    private var canOpenFullscreen: Bool {
        editorIsCurrent && export == nil && shareFile == nil
    }

    private var canEditPhoto: Bool {
        canOpenFullscreen && !singlePhotoPending
    }

    private var controls: some View {
        VStack(spacing: AppDesign.Spacing.group) {
            switch tool {
            case .template:
                templateTools
            case .photo:
                if options.template.usesMonths {
                    monthTools
                }
            case .content:
                EmptyView()
            case .format:
                Picker("Формат", selection: setting(\.format)) {
                    ForEach(MilestonePostcardFormat.allCases, id: \.self) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("milestone.postcard.format")
            }
            if singlePhotoPending {
                ProgressView("Загрузка фото…")
            }
            toolBar
        }
        .disabled(!canEditPhoto)
    }

    @ViewBuilder
    private var toolBar: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: AppDesign.Spacing.related) {
                ForEach(MilestonePostcardTool.allCases) { item in
                    toolButton(item)
                }
            }
        } else {
            compactToolBar
        }
    }

    private var compactToolBar: some View {
        HStack(spacing: AppDesign.Spacing.related) {
            ForEach(MilestonePostcardTool.allCases) { item in
                toolButton(item)
            }
        }
        .padding(AppDesign.Spacing.related)
        .glassEffect(.regular, in: .capsule)
    }

    private func toolButton(_ item: MilestonePostcardTool) -> some View {
        Group {
            if item == .photo, !options.template.usesMonths {
                let template = options.template.supportsSinglePhoto ? options.template : .photo
                photoSourceMenu(template: template) {
                    toolLabel(item)
                }
            } else {
                Button {
                    if item == .content {
                        openText(nil)
                    } else {
                        tool = item
                    }
                } label: {
                    toolLabel(item)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.label)
        .accessibilityIdentifier("milestone.postcard.tool.\(item.rawValue)")
        .accessibilityAddTraits(tool == item ? .isSelected : [])
    }

    private func toolLabel(_ item: MilestonePostcardTool) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                Label(item.label, systemImage: item.icon)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AppDesign.Spacing.row)
            } else {
                VStack(spacing: AppDesign.Spacing.related) {
                    Image(systemName: item.icon)
                        .font(.title3)
                    Text(item.label)
                        .font(AppDesign.Typography.note)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, AppDesign.Spacing.related)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(minHeight: AppDesign.Metrics.minimumTouch)
        .foregroundStyle(tool == item ? AppDesign.Palette.accent : AppDesign.Palette.primaryText)
        .background(tool == item ? AppDesign.Palette.accent.opacity(0.14) : .clear, in: .capsule)
        .contentShape(.rect)
    }

    private var templateTools: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: AppDesign.Spacing.group) {
                    templateTiles()
                }
            } else {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: AppDesign.Spacing.related) {
                        templateTiles(width: 87)
                    }
                    .padding(.vertical, AppDesign.Spacing.related)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .defaultScrollAnchor(.center, for: .alignment)
            }
        }
        .id(previewPhotos)
    }

    private func templateTiles(width: CGFloat? = nil) -> some View {
        ForEach(templates, id: \.self) { template in
            let tile = MilestonePostcardTemplateTile(template: template, artwork: artwork(template: template),
                                                     selected: options.template == template)
            Group {
                if template == .photo, visiblePhoto == nil {
                    photoSourceMenu(template: .photo) { tile }
                } else {
                    Button {
                        setting(\.template).wrappedValue = template
                    } label: {
                        tile
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(template.label)
            .accessibilityIdentifier("milestone.postcard.template.\(template.rawValue)")
            .accessibilityAddTraits(options.template == template ? .isSelected : [])
            .frame(width: width)
        }
    }

    private var templates: [MilestonePostcardTemplate] {
        MilestonePostcardTemplate.allCases.filter { payload.id.kind == .month12 || !$0.usesMonths }
    }

    private func photoSourceMenu(template: MilestonePostcardTemplate,
                                 @ViewBuilder label: () -> some View) -> some View
    {
        Menu {
            Button(visiblePhoto != nil ? "Заменить из «Фото»" : "Выбрать из «Фото»", systemImage: "photo") {
                photoImport = SinglePhotoImport(template: template, photos: photoRequest, source: .library)
                showsPhotoLibrary = true
            }
            .accessibilityIdentifier("milestone.postcard.photo.library")
            if store != nil, payload.window.monthPeriods.isEmpty {
                Button("Использовать фото из дневника", systemImage: "photo.on.rectangle") {
                    photoImport = SinglePhotoImport(template: template, photos: photoRequest, source: .diary)
                }
            }
            if store != nil, hasAchievementPhoto {
                Button("Использовать фото достижения", systemImage: "photo.badge.checkmark") {
                    photoImport = SinglePhotoImport(template: template, photos: photoRequest, source: .achievement)
                }
                .accessibilityIdentifier("milestone.postcard.photo.achievement")
            }
            if singlePhoto != nil || photo != nil || options.template == .photo {
                Divider()
                if visiblePhoto != nil {
                    resetCropButton(month: nil)
                }
                Button("Вернуть иллюстрацию", systemImage: "sparkles", action: removePhoto)
                    .accessibilityIdentifier("milestone.postcard.photo.restore")
            }
        } label: {
            label()
        }
        .disabled(singlePhotoPending)
    }

    private func openPreviewPhoto(_ month: Int) {
        guard canEditPhoto else { return }
        selectedMonth = month
        tool = .photo
        if visibleMonthPhotos[month] == nil {
            chooseMonth(month)
        }
    }

    private func resetCropButton(month: Int?) -> some View {
        let crop = month.map { options.monthCrops[$0] ?? .init() } ?? options.crop
        return Button("Сбросить кадрирование", systemImage: "arrow.counterclockwise") {
            saveCrop(.init(), month: month)
        }
        .disabled(crop == .init())
        .accessibilityIdentifier("milestone.postcard.crop.reset")
    }

    private func saveCrop(_ crop: MilestonePostcardCrop, month: Int?) {
        guard canEditPhoto else { return }
        if let month {
            guard crop != (options.monthCrops[month] ?? .init()) else { return }
            options.monthCrops[month] = crop == .init() ? nil : crop
        } else {
            guard crop != options.crop else { return }
            options.crop = crop
        }
        persistOptions()
    }

    private var monthTools: some View {
        VStack(spacing: AppDesign.Spacing.related) {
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
                        chooseMonth(selectedMonth)
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                    Menu("Настройки месяца", systemImage: "ellipsis.circle") {
                        let illustrated = options.illustratedMonths.contains(selectedMonth)
                        if visibleMonthPhotos[selectedMonth] != nil {
                            resetCropButton(month: selectedMonth)
                        }
                        if options.monthOverrides[selectedMonth] != nil || illustrated {
                            Button("Вернуть автовыбор", systemImage: "arrow.uturn.backward") {
                                replaceMonth(selectedMonth, with: nil)
                            }
                        }
                        if !illustrated {
                            Button("Использовать иллюстрацию", systemImage: "sparkles") {
                                illustrateMonth(selectedMonth)
                            }
                        }
                    }
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
                }
            }
        }
    }

    private func openText(_ field: MilestonePostcardField?) {
        guard canEditPhoto else { return }
        textEditor = TextPresentation(photos: photoRequest, field: field)
    }

    private func textPresentation(_ presentation: TextPresentation) -> some View {
        let rendered = artwork()
        let format = rendered.options.format.size
        let ratio = format.width / format.height
        let inset = AppDesign.Spacing.row
        return NavigationStack {
            GeometryReader { geometry in
                let size = geometry.size
                let isWide = size.width >= 520 && !dynamicTypeSize.isAccessibilitySize
                let layout = isWide ? AnyLayout(HStackLayout(spacing: inset)) : AnyLayout(VStackLayout(spacing: inset))
                let canvasWidth = isWide ? size.width * 0.42 : size.width - 2 * inset
                let canvasHeight = isWide ? size.height - 2 * inset : size.height * 0.44
                let width = max(0, min(canvasWidth, canvasHeight * ratio))
                layout {
                    MilestonePostcardPreview(artwork: rendered, showsLoadingIndicator: true)
                        .id(previewPhotos)
                        .frame(width: width, height: width / ratio)
                        .clipShape(.rect(cornerRadius: 5))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(rendered.accessibilityText)
                        .accessibilityAddTraits(.isImage)
                    ScrollView {
                        MilestonePostcardTextPanel(artwork: rendered, options: Binding {
                            options
                        } set: {
                            guard canEditPhoto, presentation.photos == photoRequest else { return }
                            options = $0
                            persistOptions()
                        }, focus: presentation.field, pausedCustomGreeting: $pausedCustomGreeting)
                            .padding(inset)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(AppDesign.Palette.groupedBackground)
            .navigationTitle("Текст")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { textEditor = nil }
                }
            }
        }
    }

    private func chooseMonth(_ month: Int) {
        guard store != nil, payload.window.monthPeriods.indices.contains(month - 1),
              loadedMonths == monthRequest else { return }
        choosingMonth = MonthSlot(id: month)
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
            if options.template.usesMonths, singlePhoto != nil || photo != nil {
                Button("Удалить фото открытки", systemImage: "photo", role: .destructive, action: removePhoto)
                    .accessibilityIdentifier("milestone.postcard.photo.restore")
            }
            Button("Сбросить настройки", systemImage: "arrow.counterclockwise", role: .destructive) {
                confirmReset = true
            }
        } label: {
            if export != nil {
                ProgressView()
            } else {
                Label("Поделиться открыткой", systemImage: "square.and.arrow.up")
                    .labelStyle(.iconOnly)
            }
        }
        .tint(AppDesign.Palette.primaryText)
        .disabled(!canOpenFullscreen || textEditor != nil || choosingMonth != nil || showsPhotoLibrary)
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
            guard canEditPhoto else { return }
            options[keyPath: keyPath] = value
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
        guard editorIsCurrent, let settingsKey,
              let data = try? JSONEncoder().encode(MilestonePostcardDraft(options: options, singlePhoto: singlePhoto))
        else { return }
        UserDefaults.standard.set(data, forKey: settingsKey)
        savedSettings = data
    }

    private var editorIsCurrent: Bool {
        guard store?.milestoneScope == scope else { return false }
        guard let settingsKey else { return true }
        return removalGeneration == MilestonePostcardDraft.removalGeneration(for: payload.id.babyID,
                                                                             settingsKey: settingsKey)
            && UserDefaults.standard.data(forKey: settingsKey) == savedSettings
    }

    private func reset() {
        guard editorIsCurrent else { return }
        pausedCustomGreeting = nil
        let previous = clearPhoto()
        selectedMonth = 1
        tool = .template
        options = MilestonePostcardOptions()
        if let settingsKey {
            UserDefaults.standard.removeObject(forKey: settingsKey)
            savedSettings = nil
        }
        MilestonePostcardDraft.discard(previous)
    }

    private func removePhoto() {
        guard editorIsCurrent else { return }
        let previous = clearPhoto()
        options.crop = MilestonePostcardCrop()
        if options.template == .photo {
            options.template = .fairytale
        }
        tool = .template
        persistOptions()
        MilestonePostcardDraft.discard(previous)
    }

    private func clearPhoto() -> MilestonePostcardDraft.Photo? {
        let previous = singlePhoto
        showsPhotoLibrary = false
        pickerItem = nil
        photoImport = nil
        singlePhoto = nil
        loadedSinglePhoto = nil
        photo = nil
        return previous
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

    private var diaryImport: SinglePhotoImport? {
        guard let photoImport, photoImport.source != .library, photoImport.photos == photoRequest else { return nil }
        return photoImport
    }

    private var singlePhotoRequest: SinglePhotoRequest? {
        guard let singlePhoto else { return nil }
        switch singlePhoto {
        case .library: return SinglePhotoRequest(reference: singlePhoto, diary: nil)
        case .diary: return SinglePhotoRequest(reference: singlePhoto, diary: photoRequest)
        }
    }

    private var singlePhotoPending: Bool {
        pickerItem != nil || diaryImport != nil || loadedSinglePhoto != singlePhotoRequest
    }

    private var visiblePhoto: UIImage? {
        editorIsCurrent && loadedSinglePhoto == singlePhotoRequest ? photo : nil
    }

    private var monthRequest: MonthRequest {
        MonthRequest(photos: photoRequest, overrides: options.monthOverrides,
                     illustrated: options.illustratedMonths)
    }

    private var previewPhotos: PreviewPhotos {
        PreviewPhotos(revision: photoRequest.revision, single: visiblePhoto.map(ObjectIdentifier.init),
                      months: visibleMonthPhotos.mapValues(ObjectIdentifier.init))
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
        do {
            let result = try await loadMonthPhotos(request, store: store)
            guard !Task.isCancelled, request == monthRequest else { return }
            monthPhotos = result.images
            monthPhotoIDs = result.ids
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

    private func loadMonthPhotos(
        _ request: MonthRequest, store: AppStore
    ) async throws -> (images: [Int: UIImage], ids: [Int: UUID]) {
        let provider = MilestonePhotoProvider(store: store, payload: payload)
        let overrides = await MilestonePhotoOverrideStore.overrides(
            for: payload.id.babyID, viewer: scope?.viewer
        )
        try Task.checkCancellation()
        guard request == monthRequest else { throw CancellationError() }
        // A postcard pin wins only while it still points to a photo of its month;
        // otherwise the achievement override and then the automatic pick apply.
        var sources = MilestonePostcardMonthResolver.sources(
            pins: request.overrides, illustrated: request.illustrated, achievement: overrides
        )
        var selection = try await provider.selection(overrides: sources.diary)
        guard request == monthRequest else { throw CancellationError() }
        let adjusted = MilestonePostcardMonthResolver.corrected(
            sources, pins: request.overrides, illustrated: request.illustrated,
            achievement: overrides, selectedIDs: selection.months.mapValues(\.id)
        )
        if adjusted.needsReselection {
            sources = adjusted.sources
            selection = try await provider.selection(overrides: sources.diary)
            guard request == monthRequest else { throw CancellationError() }
        } else {
            sources = adjusted.sources
        }
        try Task.checkCancellation()
        let diary = try await loadDiaryMonthImages(
            selection: selection, request: request, libraryMonths: sources.library, provider: provider
        )
        var images = diary.images
        try await loadLibraryMonthImages(sources.library, request: request, images: &images)
        return (images, diary.ids)
    }

    private func loadDiaryMonthImages(
        selection: MilestonePhotoSelection, request: MonthRequest, libraryMonths: [Int: Data],
        provider: MilestonePhotoProvider
    ) async throws -> (images: [Int: UIImage], ids: [Int: UUID]) {
        var images: [Int: UIImage] = [:]
        var ids: [Int: UUID] = [:]
        for (month, photo) in selection.months.sorted(by: { $0.key < $1.key }) {
            guard !request.illustrated.contains(month), libraryMonths[month] == nil else { continue }
            try Task.checkCancellation()
            if loadedMonths?.photos == request.photos, monthPhotoIDs[month] == photo.id,
               let previous = monthPhotos[month]
            {
                images[month] = previous
            } else if let image = try await provider.image(for: photo, maxPixelSize: 960) {
                images[month] = UIImage(cgImage: image)
            }
            ids[month] = photo.id
        }
        return (images, ids)
    }

    private func loadLibraryMonthImages(
        _ libraryMonths: [Int: Data], request: MonthRequest, images: inout [Int: UIImage]
    ) async throws {
        for (month, data) in libraryMonths.sorted(by: { $0.key < $1.key }) {
            guard !request.illustrated.contains(month) else { continue }
            try Task.checkCancellation()
            do {
                let image = try await MilestonePhotoOverrideStore.decodeLibraryPhoto(data, maxPixelSize: 960)
                images[month] = UIImage(cgImage: image)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
        }
    }

    private func restorePhoto(_ request: SinglePhotoRequest) async {
        guard isCurrent(request), loadedSinglePhoto != request else { return }
        do {
            let image: CGImage? = switch request.reference {
            case let .library(id):
                try await MilestonePostcardDraft.libraryPhoto(id)
            case let .diary(id):
                try await diaryPhoto(id: id)?.image
            }
            guard isCurrent(request) else { return }
            photo = image.map { UIImage(cgImage: $0) }
            loadedSinglePhoto = request
            if image == nil {
                feedback = .notice("Выбранный снимок из дневника недоступен.")
            }
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent(request) else { return }
            photo = nil
            loadedSinglePhoto = request
            feedback = .error("Не удалось открыть сохранённое фото.")
        }
    }

    private func importDiaryPhoto(_ request: SinglePhotoImport) async {
        guard isCurrent(request) else { return }
        defer {
            if isCurrent(request) {
                photoImport = nil
            }
        }
        do {
            try await performDiaryImport(request)
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent(request) else { return }
            feedback = .error("Не удалось загрузить снимок из дневника.")
        }
    }

    private func performDiaryImport(_ request: SinglePhotoImport) async throws {
        switch request.source {
        case .diary:
            let result = try await diaryPhoto(id: nil)
            guard isCurrent(request) else { return }
            if let result {
                finishPhotoImport(request, image: result.image, reference: .diary(result.id))
            } else {
                feedback = .notice("В дневнике нет доступного снимка за этот период.")
            }
        case .achievement:
            let result = try await achievementPhoto()
            guard isCurrent(request) else {
                if case let .library(id) = result?.reference {
                    MilestonePostcardDraft.discard(.library(id))
                }
                return
            }
            if let result {
                finishPhotoImport(request, image: result.image, reference: result.reference)
            } else {
                feedback = .notice("Фото достижения пока недоступно.")
            }
        case .library:
            return
        }
    }

    private func achievementPhoto() async throws -> (image: CGImage, reference: MilestonePostcardDraft.Photo?)? {
        guard let viewer = scope?.viewer,
              let override = await MilestonePhotoOverrideStore.override(for: payload.id, viewer: viewer)
        else { return nil }
        try Task.checkCancellation()
        switch override {
        case let .diary(id):
            guard let store else { return nil }
            let provider = MilestonePhotoProvider(store: store, payload: payload)
            guard let period = provider.period(for: payload.id.kind),
                  let resolved = try await provider.photoImage(id: id, in: period, maxPixelSize: 2048)
            else { return nil }
            return (resolved.image, .diary(id))
        case let .library(data):
            let image = try await MilestonePhotoOverrideStore.decodeLibraryPhoto(data, maxPixelSize: 2048)
            try Task.checkCancellation()
            let fileID = settingsKey == nil ? nil : UUID()
            let reference = fileID.map(MilestonePostcardDraft.Photo.library)
            if let fileID {
                try await MilestonePostcardDraft.writeLibraryPhoto(data, id: fileID)
            }
            return (image, reference)
        }
    }

    private func diaryPhoto(id: UUID?) async throws -> (id: UUID, image: CGImage)? {
        guard let store else { return nil }
        let provider = MilestonePhotoProvider(store: store, payload: payload)
        let candidate: BabyPhoto? = if let id {
            try await provider.photos(in: payload.window.period).first { $0.id == id }
        } else {
            try await provider.personalPhoto(for: payload.id.kind)
        }
        guard let candidate, let image = try await provider.image(for: candidate, maxPixelSize: 2048)
        else { return nil }
        return (candidate.id, image)
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        guard let request = photoImport, request.source == .library, isCurrent(request) else { return }
        defer {
            if pickerItem == item, isCurrent(request) {
                pickerItem = nil
                photoImport = nil
            }
        }
        do {
            let data = try await item.loadTransferable(type: Data.self)
            guard pickerItem == item, isCurrent(request) else { return }
            guard let data else {
                feedback = .error("Не удалось открыть выбранное фото.")
                return
            }
            await importLibraryPhoto(data, item: item, request: request)
        } catch {
            guard pickerItem == item, isCurrent(request) else { return }
            feedback = .error("Фото недоступно. Выберите снимок, сохранённый на устройстве.")
        }
    }

    private func importLibraryPhoto(_ data: Data, item: PhotosPickerItem, request: SinglePhotoImport) async {
        let fileID = settingsKey == nil ? nil : UUID()
        let reference = fileID.map(MilestonePostcardDraft.Photo.library)
        do {
            let prepared = try await MilestonePostcardDraft.prepareLibraryPhoto(data, persist: fileID != nil)
            guard pickerItem == item, isCurrent(request) else { return }
            if let fileID, let encoded = prepared.encoded {
                try await MilestonePostcardDraft.writeLibraryPhoto(encoded, id: fileID)
            }
            guard pickerItem == item, isCurrent(request) else {
                MilestonePostcardDraft.discard(reference)
                return
            }
            finishPhotoImport(request, image: prepared.image, reference: reference)
        } catch {
            MilestonePostcardDraft.discard(reference)
            guard pickerItem == item, isCurrent(request) else { return }
            feedback = .error("Не удалось сохранить выбранное фото в черновике.")
        }
    }

    private func finishPhotoImport(_ request: SinglePhotoImport, image: CGImage,
                                   reference: MilestonePostcardDraft.Photo?)
    {
        let previous = singlePhoto
        singlePhoto = reference
        loadedSinglePhoto = singlePhotoRequest
        photo = UIImage(cgImage: image)
        options.template = request.template
        options.crop = MilestonePostcardCrop()
        if request.source == .library {
            pickerItem = nil
        }
        photoImport = nil
        persistOptions()
        MilestonePostcardDraft.discard(previous)
    }

    private func isCurrent(_ request: SinglePhotoImport) -> Bool {
        let current = photoRequest
        guard !Task.isCancelled, editorIsCurrent, photoImport == request else { return false }
        return request.source == .library ? request.photos.hasSameWindow(as: current) : request.photos == current
    }

    private func isCurrent(_ request: SinglePhotoRequest) -> Bool {
        !Task.isCancelled && editorIsCurrent && request == singlePhotoRequest
    }

    private var canExport: Bool {
        editorIsCurrent && illustrationLoaded && !singlePhotoPending && choosingMonth == nil && !showsPhotoLibrary
            && (options.template != .photo || visiblePhoto != nil)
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

        func hasSameWindow(as other: Self) -> Bool {
            scope == other.scope && window == other.window
        }
    }

    private struct FullscreenPresentation: Identifiable {
        let photos: PhotoRequest
        let artwork: MilestonePostcardArtwork
        let id = UUID()
    }

    private struct CropIdentity: Hashable {
        let image: ObjectIdentifier
        let revision: Int?
        let template: MilestonePostcardTemplate
        let format: MilestonePostcardFormat
        let month: Int?
    }

    private struct TextPresentation: Identifiable {
        let photos: PhotoRequest
        let field: MilestonePostcardField?
        let id = UUID()
    }

    private enum SinglePhotoSource { case library, diary, achievement }

    private struct SinglePhotoImport: Equatable {
        let template: MilestonePostcardTemplate
        let photos: PhotoRequest
        let source: SinglePhotoSource
        private let id = UUID()
    }

    private struct SinglePhotoRequest: Equatable {
        let reference: MilestonePostcardDraft.Photo
        let diary: PhotoRequest?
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
        let months: [Int: ObjectIdentifier]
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
