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
    @State private var cropEditor: CropPresentation?
    @State private var textEditor: TextPresentation?
    @State private var pausedCustomGreeting: String?
    @State private var showsPhotoLibrary = false
    @State private var photoImport: SinglePhotoImport?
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
    @State private var monthPickerIsOpen = false
    @State private var pendingMonthCrop: Int?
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
        if options.template == .photo || (payload.id.kind != .month12 && options.template.usesMonths) {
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
        .sheet(item: $choosingMonth, onDismiss: {
            monthPickerIsOpen = false
            openPendingMonthCrop()
        }) { slot in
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
                    pendingMonthCrop = slot.id
                    replaceMonth(slot.id, with: override)
                }
                .id(request.revision)
            }
        }
        .onChange(of: photoRequest) {
            export = nil
            shareFile = nil
            choosingMonth = nil
            pendingMonthCrop = nil
            fullscreen = nil
            if let cropEditor, !isCurrent(cropEditor) {
                self.cropEditor = nil
            }
            textEditor = nil
            showsPhotoLibrary = false
            pickerItem = nil
            photoImport = nil
        }
        .onChange(of: loadedMonths) {
            openPendingMonthCrop()
        }
        .onChange(of: artwork()) {
            if let cropEditor, !isCurrent(cropEditor) {
                self.cropEditor = nil
            }
        }
        .photosPicker(isPresented: $showsPhotoLibrary, selection: $pickerItem, matching: .images)
        .sheet(item: $textEditor) { presentation in
            textPresentation(presentation)
        }
        .fullScreenCover(item: $cropEditor) { presentation in
            if isCurrent(presentation) {
                MilestonePostcardCropEditor(artwork: presentation.artwork, month: presentation.month) { crop in
                    guard isCurrent(presentation) else { return }
                    if let month = presentation.month {
                        options.monthCrops[month] = crop
                    } else {
                        options.crop = crop
                    }
                    persistOptions()
                    cropEditor = nil
                }
            } else {
                AppDesign.Palette.groupedBackground.ignoresSafeArea()
            }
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
            .sharedBackgroundVisibility(.hidden)
        }
    }

    private func preview(width: CGFloat) -> some View {
        let rendered = artwork()
        let format = rendered.options.format.size
        let size = CGSize(width: max(0, width), height: max(0, width) * format.height / format.width)
        return ZStack(alignment: .topLeading) {
            Button {
                guard canOpenFullscreen else { return }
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
            .disabled(!canOpenFullscreen || pickerItem != nil || diaryPhotoPending)
            .accessibilityLabel(rendered.accessibilityText)
            .accessibilityHint("Открывает открытку на весь экран")
            .accessibilityIdentifier("milestone.postcard.preview")

            MilestonePostcardPreviewActions(artwork: rendered, size: size, openPhoto: openPreviewPhoto,
                                            openText: openText)
                .disabled(!canOpenFullscreen || pickerItem != nil || diaryPhotoPending)
        }
        .frame(width: size.width, height: size.height)
    }

    private var canOpenFullscreen: Bool {
        export == nil && shareFile == nil && cropEditor == nil
    }

    private var controls: some View {
        VStack(spacing: AppDesign.Spacing.group) {
            switch tool {
            case .template:
                templateTools
            case .photo:
                if options.template.usesMonths {
                    monthTools
                } else {
                    singlePhotoTools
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
            }
            if pickerItem != nil || diaryPhotoPending {
                ProgressView("Загрузка фото…")
            }
            toolBar
        }
        .disabled(!canOpenFullscreen || pickerItem != nil || diaryPhotoPending)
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
            if item == .photo, !options.template.usesMonths,
               !options.template.supportsSinglePhoto || visiblePhoto == nil
            {
                photoSourceMenu(template: options.template == .minimal ? .minimal : .photo) {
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
            Button("Выбрать из «Фото»", systemImage: "photo") {
                photoImport = SinglePhotoImport(template: template, photos: photoRequest, source: .library)
                showsPhotoLibrary = true
            }
            .accessibilityIdentifier("milestone.postcard.photo.library")
            if store != nil, payload.window.monthPeriods.isEmpty {
                Button("Использовать фото из дневника", systemImage: "photo.on.rectangle") {
                    photoImport = SinglePhotoImport(template: template, photos: photoRequest, source: .diary)
                    pickerItem = nil
                    loadedDiaryPhoto = nil
                    usesDiaryPhoto = true
                }
                .disabled(usesDiaryPhoto)
            }
        } label: {
            label()
        }
        .disabled(pickerItem != nil || diaryPhotoPending)
    }

    private var singlePhotoTools: some View {
        VStack(spacing: AppDesign.Spacing.related) {
            if visiblePhoto != nil {
                cropButton(month: nil)
            }
            photoSourceMenu(template: options.template) {
                Label(visiblePhoto == nil ? "Выбрать фото" : "Заменить фото", systemImage: "photo.on.rectangle")
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
            }
            if visiblePhoto != nil {
                Button("Вернуть иллюстрацию", systemImage: "sparkles", action: removePhoto)
                    .frame(minHeight: AppDesign.Metrics.minimumTouch)
            }
        }
    }

    private func openPreviewPhoto(_ month: Int?) {
        if let month {
            selectedMonth = month
            tool = .photo
            if visibleMonthPhotos[month] == nil {
                chooseMonth(month)
                return
            }
        }
        openCrop(month: month)
    }

    private func cropButton(month: Int?) -> some View {
        Button("Кадрировать", systemImage: "crop") { openCrop(month: month) }
            .frame(minHeight: AppDesign.Metrics.minimumTouch)
            .accessibilityIdentifier("milestone.postcard.photo.crop")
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
                if visibleMonthPhotos[selectedMonth] != nil {
                    cropButton(month: selectedMonth)
                }
            }
        }
    }

    private func openText(_ field: MilestonePostcardField?) {
        guard canOpenFullscreen else { return }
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
                            guard presentation.photos == photoRequest else { return }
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
        monthPickerIsOpen = true
        choosingMonth = MonthSlot(id: month)
    }

    private func openPendingMonthCrop() {
        guard !monthPickerIsOpen, let month = pendingMonthCrop, loadedMonths == monthRequest else { return }
        pendingMonthCrop = nil
        openCrop(month: month)
    }

    private func openCrop(month: Int?) {
        let rendered = artwork()
        let image = if let month {
            rendered.monthPhotos[month]
        } else {
            rendered.photo
        }
        guard canOpenFullscreen, rendered.photoFrame(in: rendered.options.format.size, month: month) != nil,
              image != nil else { return }
        cropEditor = CropPresentation(photos: photoRequest, artwork: rendered, month: month,
                                      isDiaryBacked: month != nil || usesDiaryPhoto)
    }

    private func isCurrent(_ presentation: CropPresentation) -> Bool {
        let current = photoRequest
        // Diary eligibility depends on the gallery revision; a session-only library photo does not.
        guard presentation.photos.scope == current.scope, presentation.photos.window == current.window,
              !presentation.isDiaryBacked || presentation.photos.revision == current.revision,
              presentation.artwork.options.template == options.template,
              presentation.artwork.options.format == options.format else { return false }
        if let month = presentation.month {
            return visibleMonthPhotos[month] != nil && visibleMonthPhotos[month] === presentation.artwork
                .monthPhotos[month]
        }
        return visiblePhoto != nil && visiblePhoto === presentation.artwork.photo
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
        .disabled(!canOpenFullscreen || textEditor != nil || pendingMonthCrop != nil || showsPhotoLibrary)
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
        pausedCustomGreeting = nil
        pickerItem = nil
        photoImport = nil
        usesDiaryPhoto = false
        loadedDiaryPhoto = nil
        photo = nil
        selectedMonth = 1
        tool = .template
        options = MilestonePostcardOptions()
        if let settingsKey {
            UserDefaults.standard.removeObject(forKey: settingsKey)
        }
    }

    private func removePhoto() {
        pickerItem = nil
        photoImport = nil
        usesDiaryPhoto = false
        loadedDiaryPhoto = nil
        photo = nil
        options.crop = MilestonePostcardCrop()
        if options.template == .photo {
            options.template = .fairytale
        }
        tool = .template
        persistOptions()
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
            if let image {
                loadedDiaryPhoto = request
                photo = UIImage(cgImage: image)
                if let photoImport, photoImport.source == .diary {
                    finishPhotoImport(photoImport)
                }
            } else {
                failDiaryPhoto(.notice("В дневнике нет доступного снимка за этот период."))
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, usesDiaryPhoto, request == photoRequest else { return }
            failDiaryPhoto(.error("Не удалось загрузить снимок из дневника."))
        }
    }

    private func failDiaryPhoto(_ message: Feedback) {
        if loadedDiaryPhoto != nil {
            photo = nil
        }
        loadedDiaryPhoto = nil
        usesDiaryPhoto = false
        photoImport = nil
        if options.template == .photo, photo == nil {
            removePhoto()
        }
        feedback = message
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        guard let request = photoImport, request.source == .library, request.photos == photoRequest else { return }
        defer {
            if !Task.isCancelled, pickerItem == item {
                pickerItem = nil
                photoImport = nil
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
            guard !Task.isCancelled, pickerItem == item, request.photos == photoRequest else { return }
            usesDiaryPhoto = false
            loadedDiaryPhoto = nil
            photo = UIImage(cgImage: thumbnail)
            finishPhotoImport(request)
        } catch {
            guard !Task.isCancelled, pickerItem == item else { return }
            feedback = .error("Фото недоступно. Выберите снимок, сохранённый на устройстве.")
        }
    }

    private func finishPhotoImport(_ request: SinglePhotoImport) {
        guard request.photos == photoRequest else { return }
        options.template = request.template
        options.crop = MilestonePostcardCrop()
        photoImport = nil
        tool = .photo
        persistOptions()
        openCrop(month: nil)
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
        illustrationLoaded && pickerItem == nil && !diaryPhotoPending && cropEditor == nil
            && pendingMonthCrop == nil && !showsPhotoLibrary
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

    private struct CropPresentation: Identifiable {
        let photos: PhotoRequest
        let artwork: MilestonePostcardArtwork
        let month: Int?
        let isDiaryBacked: Bool
        let id = UUID()
    }

    private struct TextPresentation: Identifiable {
        let photos: PhotoRequest
        let field: MilestonePostcardField?
        let id = UUID()
    }

    private enum SinglePhotoSource { case library, diary }

    private struct SinglePhotoImport {
        let template: MilestonePostcardTemplate
        let photos: PhotoRequest
        let source: SinglePhotoSource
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
