import PhotosUI
import SwiftUI

struct ChildPhotoAvatar: View {
    let store: AppStore
    var body: some View {
        let gallery = store.photoGallery
        let galleryRevision = gallery.revision
        let photos = (try? gallery.photos(babyID: store.baby?.id ?? UUID())) ?? []
        let avatar = BabyPhoto.avatar(in: photos, pinnedID: store.baby?.pinnedPhotoID)
        Group {
            if let avatar, let target = try? gallery.target(for: avatar.babyID),
               let data = gallery.data(for: avatar, target: target, thumbnail: true), let image = UIImage(data: data)
            {
                Image(uiImage: image).resizable().scaledToFill().accessibilityIdentifier("photo.avatar.image")
            } else {
                Image("BrandMark").resizable().scaledToFill().accessibilityIdentifier("photo.avatar.brand")
            }
        }
        .frame(width: AppDesign.Metrics.brandMarkSize, height: AppDesign.Metrics.brandMarkSize)
        .clipShape(RoundedRectangle(cornerRadius: AppDesign.Metrics.brandMarkCornerRadius))
        .id(galleryRevision)
    }

    static func accessibilityValue(for store: AppStore) -> String {
        let gallery = store.photoGallery
        _ = gallery.revision
        guard let baby = store.baby else { return String(localized: "Фотографий пока нет") }
        let photos = (try? gallery.photos(babyID: baby.id)) ?? []
        guard let photo = BabyPhoto.avatar(in: photos, pinnedID: baby.pinnedPhotoID) else {
            return String(localized: "Фотографий пока нет")
        }
        let date = photo.capturedAt.formatted(date: .long, time: .shortened)
        return String(localized: "Главное фото от \(date)")
    }
}

/// The native source dialog belongs to the camera button, including in the home header.
struct PhotoAddButton: View {
    let store: AppStore
    @Binding var isPresenting: Bool
    var onDismiss: () -> Void = {}
    var handlesServiceErrors = false
    var showsTitle = false

    var body: some View {
        PhotoAddPresentation(store: store, isPresenting: $isPresenting, onDismiss: onDismiss,
                             handlesServiceErrors: handlesServiceErrors)
        { actions in
            Button(action: actions.chooseSource) {
                label(isImporting: actions.isImporting)
            }
            .accessibilityLabel("Добавить фотографию")
            .accessibilityIdentifier("photo.add")
            .disabled(actions.isImporting)
            .confirmationDialog("Добавить фотографию", isPresented: actions.sourceDialog, titleVisibility: .visible) {
                Button("Сфотографировать", action: actions.openCamera).accessibilityIdentifier("photo.source.camera")
                Button("Выбрать из Фото", action: actions.openLibrary).accessibilityIdentifier("photo.source.library")
                Button("Отмена", role: .cancel) { isPresenting = false }
            }
        }
    }

    @ViewBuilder private func label(isImporting: Bool) -> some View {
        if showsTitle {
            Group {
                if isImporting {
                    ProgressView("Загружаем фотографии")
                } else {
                    Label("Добавить фотографию", systemImage: "camera.fill")
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch)
            .padding(.vertical, AppDesign.Spacing.related)
            .foregroundStyle(AppDesign.Palette.primaryText)
            .background(AppDesign.Palette.sleep, in: RoundedRectangle(cornerRadius: AppDesign.Radius.card))
            .contentShape(RoundedRectangle(cornerRadius: AppDesign.Radius.card))
        } else if isImporting {
            ProgressView().accessibilityLabel("Загружаем фотографии")
                .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
        } else {
            Image(systemName: "camera.fill")
                .frame(minWidth: AppDesign.Metrics.minimumTouch, minHeight: AppDesign.Metrics.minimumTouch)
        }
    }
}

private struct PhotoAddActions {
    let isImporting: Bool
    let sourceDialog: Binding<Bool>
    let chooseSource: () -> Void
    let openCamera: () -> Void
    let openLibrary: () -> Void
}

private struct PhotoAddPresentation<Content: View>: View {
    let store: AppStore
    @Binding var isPresenting: Bool
    let onDismiss: () -> Void
    var handlesServiceErrors = false
    @ViewBuilder let content: (PhotoAddActions) -> Content
    @State private var sourceDialog = false
    @State private var picker = false
    @State private var camera = false
    @State private var items: [PhotosPickerItem] = []
    @State private var localError: String?
    @State private var presentationTarget: PhotoGalleryStore.Target?
    @State private var captureTarget: PhotoGalleryStore.Target?
    @State private var pendingError: String?
    @State private var cameraCoverActive = false
    @State private var importTarget: PhotoGalleryStore.Target?
    @State private var isImporting = false
    @State private var choosingDate = false
    @State private var chosenImportDate: Date?
    @State private var dateContinuation: CheckedContinuation<Date?, Never>?
    @State private var importSession: UUID?
    @State private var importTask: Task<Void, Never>?

    var body: some View {
        content(actions)
            .photosPicker(isPresented: $picker, selection: $items, maxSelectionCount: 30,
                          matching: .images, preferredItemEncoding: .current)
            .fullScreenCover(isPresented: $camera, onDismiss: {
                cameraCoverActive = false
                isPresenting = false
                if let pendingError {
                    localError = pendingError
                }
                pendingError = nil
                onDismiss()
            }) {
                let capturedTarget = captureTarget
                PhotoCaptureView { data in
                    camera = false
                    guard let target = capturedTarget else { return }
                    Task {
                        await store.photoGallery.capture(data: data, babyID: target.babyID, target: target)
                        reportServiceError()
                    }
                } onError: { message in
                    camera = false
                    pendingError = message
                } onCancel: { camera = false }
                    .ignoresSafeArea()
            }
            .onChange(of: items) { _, selected in
                guard !selected.isEmpty, let target = importTarget else { return }
                let session = beginImport()
                importTask = Task {
                    var transferError: String?
                    for item in selected {
                        guard await isCurrentImport(session, target: target) else { return }
                        do {
                            guard let data = try await item.loadTransferable(type: Data.self) else {
                                transferError = String(
                                    localized: "Не удалось загрузить фотографию. Выберите её снова."
                                )
                                continue
                            }
                            guard await isCurrentImport(session, target: target) else { return }
                            await importResource(
                                data,
                                assetIdentifier: item.itemIdentifier,
                                target: target,
                                session: session
                            )
                        } catch {
                            transferError = String(
                                localized: "Не удалось загрузить фотографию. Выберите её снова."
                            )
                        }
                    }
                    finishImport(session, error: transferError)
                }
            }
            .onChange(of: sourceDialog) { _, visible in
                if !visible, !picker, !camera, !isImporting {
                    isPresenting = false; onDismiss()
                }
            }
            .onChange(of: picker) { _, visible in
                if !visible, items.isEmpty, !isImporting {
                    isPresenting = false; onDismiss()
                }
            }
            .onChange(of: isPresenting) { _, visible in
                if !visible {
                    let wasImporting = importSession != nil
                    let waitsForDateDismissal = choosingDate
                    sourceDialog = false; picker = false; camera = false
                    presentationTarget = nil
                    cancelImport()
                    if wasImporting, !waitsForDateDismissal {
                        onDismiss()
                    }
                }
            }
            .onDisappear {
                let wasImportingWithoutDateSheet = importSession != nil && dateContinuation == nil
                cancelImport()
                if wasImportingWithoutDateSheet {
                    isPresenting = false
                    onDismiss()
                }
            }
            .sheet(isPresented: $choosingDate, onDismiss: {
                finishDateChoice()
                if importSession == nil {
                    onDismiss()
                }
            }) {
                PhotoImportDateView { date in
                    chosenImportDate = date
                    choosingDate = false
                }
            }
            .alert("Не удалось добавить фотографию", isPresented: Binding(
                get: { localError != nil }, set: {
                    if !$0 {
                        localError = nil
                    }
                }
            )) { Button("Понятно", role: .cancel) { localError = nil } }
            message: { Text(localError ?? "") }
    }

    private var actions: PhotoAddActions {
        PhotoAddActions(isImporting: isImporting, sourceDialog: $sourceDialog,
                        chooseSource: chooseSource, openCamera: openCamera, openLibrary: openLibrary)
    }

    private func beginPresentation() -> PhotoGalleryStore.Target? {
        guard !cameraCoverActive, !picker, !isImporting, let babyID = store.baby?.id else { return nil }
        do {
            let target = try presentationTarget ?? store.photoGallery.captureTarget(for: babyID)
            try store.photoGallery.validateTargetWrite(target)
            presentationTarget = target
            isPresenting = true
            return target
        } catch {
            localError = error.localizedDescription
            return nil
        }
    }

    private func chooseSource() {
        guard beginPresentation() != nil else { return }
        sourceDialog = true
    }

    private func openCamera() {
        guard let target = beginPresentation() else { return }
        captureTarget = target
        cameraCoverActive = true
        camera = true
    }

    private func openLibrary() {
        guard let target = beginPresentation() else { return }
        importTarget = target
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing"),
               ProcessInfo.processInfo.arguments.contains("--photo-import-date-fixture")
            {
                importDateFixture()
                return
            }
        #endif
        picker = true
    }

    private func importResource(_ data: Data, assetIdentifier: String?,
                                target: PhotoGalleryStore.Target, session: UUID) async
    {
        guard await isCurrentImport(session, target: target) else { return }
        let metadataDate = await store.photoGallery.importDate(for: data, assetIdentifier: assetIdentifier)
        guard await isCurrentImport(session, target: target) else { return }
        let date: Date? = if let metadataDate {
            metadataDate
        } else {
            await withCheckedContinuation { continuation in
                dateContinuation = continuation
                chosenImportDate = nil
                choosingDate = true
            }
        }
        guard await isCurrentImport(session, target: target), let date else { return }
        await store.photoGallery.importPhoto(
            data: data, assetIdentifier: assetIdentifier, babyID: target.babyID, capturedAt: date, target: target
        )
    }

    private func beginImport() -> UUID {
        cancelImport()
        let session = UUID()
        importSession = session
        isImporting = true
        return session
    }

    private func isCurrentImport(_ session: UUID) -> Bool {
        importSession == session && !Task.isCancelled
    }

    private func isCurrentImport(_ session: UUID, target: PhotoGalleryStore.Target) async -> Bool {
        guard isCurrentImport(session) else { return false }
        do {
            try await store.photoGallery.waitForTargetWrite(target)
        } catch {
            guard isCurrentImport(session) else { return false }
            finishImport(session, error: error.localizedDescription)
            return false
        }
        return isCurrentImport(session)
    }

    private func cancelImport() {
        items = []
        importSession = nil
        importTask?.cancel()
        importTask = nil
        isImporting = false
        chosenImportDate = nil
        choosingDate = false
        finishDateChoice()
    }

    private func finishImport(_ session: UUID, error: String? = nil) {
        guard isCurrentImport(session) else { return }
        importSession = nil
        importTask = nil
        isImporting = false
        if let error {
            localError = error
        }
        reportServiceError()
        items = []
        isPresenting = false
        onDismiss()
    }

    private func finishDateChoice() {
        let continuation = dateContinuation
        let date = chosenImportDate
        dateContinuation = nil
        chosenImportDate = nil
        continuation?.resume(returning: date)
    }

    #if DEBUG
        private func importDateFixture() {
            guard let target = importTarget else { return }
            let session = beginImport()
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 240))
            let data = renderer.pngData { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
            }
            importTask = Task {
                let count = ProcessInfo.processInfo.arguments.contains("--photo-import-date-batch-fixture") ? 2 : 1
                for _ in 0 ..< count {
                    guard isCurrentImport(session) else { return }
                    await importResource(data, assetIdentifier: nil, target: target, session: session)
                }
                finishImport(session)
            }
        }
    #endif

    private func reportServiceError() {
        guard handlesServiceErrors, let error = store.photoGallery.errorMessage else { return }
        if cameraCoverActive {
            pendingError = error
        } else {
            localError = error
        }
        store.photoGallery.errorMessage = nil
    }
}

private struct PhotoImportDateView: View {
    let onChoose: (Date?) -> Void
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Дата съёмки", selection: $date, in: ...Date(), displayedComponents: .date)
                        .accessibilityIdentifier("photo.import.date")
                    Button("Снято сегодня") { onChoose(Date()) }
                        .accessibilityIdentifier("photo.import.today")
                } footer: {
                    Text(
                        "В файле нет даты съёмки. Укажите её, чтобы фотография появилась в нужном дне, а возраст малыша был рассчитан верно."
                    )
                }
            }
            .navigationTitle("Указать дату съёмки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Пропустить") { onChoose(nil) }.accessibilityIdentifier("photo.import.skip")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Использовать дату") { onChoose(date) }.accessibilityIdentifier("photo.import.confirm")
                }
            }
        }
    }
}

struct PhotoGalleryView: View {
    let store: AppStore
    var isPresentedModally = false
    @Binding var isPresenting: Bool
    var onDismiss: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var photos: [BabyPhoto] = []
    @State private var photosTarget: PhotoGalleryStore.Target?
    @State private var loadError: String?
    @State private var selectedID: UUID?
    @State private var topVisiblePhotoID: UUID?
    @State private var selecting = false
    @State private var markedIDs: Set<UUID> = []
    @State private var confirmingDeletion = false
    @State private var showingViewer = false
    @Namespace private var photoTransition
    @State private var gridPosition = ScrollPosition(idType: UUID.self)
    @State private var adding = false
    @State private var recoveryPhoto: BabyPhoto?
    @State private var recoveryTarget: PhotoGalleryStore.Target?
    @State private var recoveryItem: PhotosPickerItem?
    @State private var recoveryPicker = false
    @State private var sharedFiles: PhotoShareFiles?

    var body: some View {
        PhotoAddPresentation(store: store, isPresenting: $adding, onDismiss: presentationDidDismiss) { actions in
            gallery.toolbar {
                if isPresentedModally {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Готово") { dismiss() }.accessibilityIdentifier("photo.gallery.close")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: actions.chooseSource) {
                        if actions.isImporting {
                            ProgressView()
                        } else {
                            Image(systemName: "plus")
                        }
                    }
                    .accessibilityLabel(actions.isImporting ? "Загружаем фотографии" : "Добавить фотографию")
                    .accessibilityIdentifier("photo.gallery.add")
                    .disabled(actions.isImporting || selecting)
                    .confirmationDialog(
                        "Добавить фотографию",
                        isPresented: actions.sourceDialog,
                        titleVisibility: .visible
                    ) {
                        Button("Сфотографировать", action: actions.openCamera)
                            .accessibilityIdentifier("photo.source.camera")
                        Button("Выбрать из Фото", action: actions.openLibrary)
                            .accessibilityIdentifier("photo.source.library")
                        Button("Отмена", role: .cancel) { adding = false }
                    }
                }
            }
        }
    }

    private var gallery: some View {
        GeometryReader { geometry in
            let columnCount = dynamicTypeSize.isAccessibilitySize ? 1 : (geometry.size.width >= 560 ? 5 : 3)
            thumbnails(columnCount: columnCount)
                .safeAreaBar(edge: .top, spacing: 0) {
                    // The system soft scroll edge effect (this safe-area bar
                    // plus scrollEdgeEffectStyle on the grid) provides the
                    // Photos-like backdrop: the moving grid stays visible
                    // under it in both themes, without a custom material.
                    albumHeader
                }
                .onChange(of: columnCount) {
                    if showingViewer, let selectedID {
                        gridPosition.scrollTo(id: selectedID)
                    } else if let topVisiblePhotoID {
                        gridPosition.scrollTo(id: topVisiblePhotoID, anchor: .top)
                    }
                }
        }
        .background(AppDesign.Palette.groupedBackground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .photosPicker(isPresented: $recoveryPicker, selection: $recoveryItem, matching: .images,
                      preferredItemEncoding: .current)
        .onChange(of: recoveryItem) { _, item in
            guard let item, let photo = recoveryPhoto, let target = recoveryTarget else { return }
            guard let identifier = item.itemIdentifier else {
                store.photoGallery.errorMessage = String(
                    localized: "Не удалось определить снимок в Фото. Выберите его снова."
                )
                return
            }
            Task {
                await store.photoGallery.reconcilePending(
                    photo.id, existingAssetIdentifier: identifier, expectedTarget: target
                )
                recoveryPhoto = nil; recoveryItem = nil; recoveryTarget = nil
            }
        }
        .onAppear { reload() }
        .onChange(of: store.photoGallery.revision) { reload() }
        .onChange(of: store.selectedID) {
            endSelection()
            selectedID = nil
            showingViewer = false
            adding = false
            dismiss()
        }
        .onChange(of: adding) { _, presenting in
            if presenting {
                isPresenting = true
            }
        }
        .onChange(of: recoveryPicker) { _, presenting in
            if !presenting {
                presentationDidDismiss()
            }
        }
        .onChange(of: isPresenting) { _, presenting in
            if !presenting {
                recoveryPhoto = nil
                recoveryTarget = nil
                recoveryPicker = false
                adding = false
                sharedFiles = nil
                showingViewer = false
            }
        }
        .sheet(item: $sharedFiles, onDismiss: presentationDidDismiss) { files in
            PhotoShareSheet(urls: files.urls)
        }
        .navigationDestination(isPresented: $showingViewer) {
            PhotoViewer(store: store, photos: photos, target: photosTarget, selection: $selectedID)
                .navigationTransition(.zoom(sourceID: selectedID, in: photoTransition))
                .onChange(of: isPresenting) { _, presenting in
                    if !presenting {
                        showingViewer = false
                    }
                }
                .onDisappear {
                    if !showingViewer {
                        presentationDidDismiss()
                    }
                }
        }
        .alert("Не удалось выполнить действие", isPresented: Binding(
            get: { store.photoGallery.errorMessage != nil },
            set: {
                if !$0 {
                    store.photoGallery.errorMessage = nil
                }
            }
        )) {
            Button("Понятно", role: .cancel) { store.photoGallery.errorMessage = nil }
        } message: { Text(store.photoGallery.errorMessage ?? "") }
    }

    private func thumbnails(columnCount: Int) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(minimum: 0), spacing: 2),
            count: columnCount
        )
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if store.photoGallery.isBusy {
                    ProgressView("Сохраняем фотографии…").accessibilityIdentifier("photo.loading")
                        .padding(AppDesign.Spacing.contentInset)
                }
                if let loadError {
                    ContentUnavailableView {
                        Label("Не удалось открыть фотографии", systemImage: "exclamationmark.triangle")
                    } description: { Text(loadError) } actions: {
                        Button("Попробовать снова") { reload() }.accessibilityIdentifier("photo.retry")
                    }
                    .padding(AppDesign.Spacing.contentInset)
                } else if photos.isEmpty {
                    ContentUnavailableView("Первые фотографии малыша", systemImage: "photo.on.rectangle",
                                           description: Text("Сфотографируйте малыша или выберите снимки из Фото."))
                        .accessibilityIdentifier("photo.empty")
                        .padding(AppDesign.Spacing.contentInset)
                } else {
                    LazyVGrid(columns: columns, spacing: 2) {
                        ForEach(photos) { photo in
                            thumbnail(photo)
                        }
                    }
                    .scrollTargetLayout()
                }
                if store.photoGallery.pendingCount > 0 {
                    VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
                        Text("Не завершено сохранение: \(store.photoGallery.pendingCount)").font(.headline)
                        ForEach(store.photoGallery.pendingPhotos.filter { $0.babyID == store.baby?.id }) { photo in
                            VStack(alignment: .leading, spacing: AppDesign.Spacing.group) {
                                Text(photo.capturedAt, format: .dateTime.day().month().hour().minute())
                                if store.photoGallery.needsReconciliation(photo) {
                                    Text(
                                        "Сохранение в Фото прервалось. Выберите уже сохранённый снимок, чтобы завершить добавление без новой копии."
                                    )
                                    .font(.subheadline).foregroundStyle(.secondary)
                                    Button("Проверить в Фото") {
                                        guard let target = store.photoGallery.reconciliationTarget(for: photo.id)
                                        else { return }
                                        isPresenting = true
                                        recoveryPhoto = photo; recoveryTarget = target; recoveryPicker = true
                                    }.accessibilityIdentifier("photo.pending.reconcile")
                                }
                            }
                        }
                        Button("Повторить сохранение") { Task { await store.photoGallery.retryPending() } }
                            .accessibilityIdentifier("photo.pending.retry")
                    }
                    .padding(AppDesign.Spacing.contentInset)
                }
            }
        }
        .scrollPosition($gridPosition)
        // Photos-style native top: the header above is a safe-area bar, so
        // the system soft scroll edge effect backs the moving grid beneath
        // it; no custom material or gradient tail.
        .scrollEdgeEffectStyle(.soft, for: .top)
        .onChange(of: selectedID) { previous, id in
            if showingViewer, previous != nil, let id {
                gridPosition.scrollTo(id: id)
            }
        }
        .onScrollTargetVisibilityChange(idType: UUID.self, threshold: 0.01) { visibleIDs in
            let visibleIDs = Set(visibleIDs)
            if let firstVisiblePhoto = photos.first(where: { visibleIDs.contains($0.id) }) {
                topVisiblePhotoID = firstVisiblePhoto.id
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                selectionBar
            }
        }
    }

    private var albumHeader: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .center))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                Text("Фото")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("photo.gallery.title")
                if loadError == nil, let photo = photos.first(where: { $0.id == topVisiblePhotoID }) ?? photos.first {
                    Text(photo.capturedAt, format: .dateTime.day().month(.abbreviated).year())
                        .font(.subheadline.bold())
                        .accessibilityIdentifier("photo.date.group")
                }
            }
            .allowsHitTesting(false)
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            }
            if loadError == nil, !photos.isEmpty {
                Button(selecting ? "Отмена" : "Выбрать") {
                    if selecting {
                        endSelection()
                    } else {
                        selecting = true
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .accessibilityIdentifier("photo.gallery.select")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, AppDesign.Spacing.contentInset)
        .padding(.trailing, AppDesign.Spacing.group)
        .padding(.vertical, AppDesign.Spacing.group)
    }

    private var selectionBar: some View {
        HStack {
            Button("Поделиться", systemImage: "square.and.arrow.up") {
                share(photos.filter { markedIDs.contains($0.id) })
            }
            .accessibilityIdentifier("photo.selection.share")
            Spacer()
            Text("Выбрано: \(markedIDs.count)").font(.headline)
            Spacer()
            Button("Удалить", systemImage: "trash", role: .destructive) {
                confirmingDeletion = true
            }
            .accessibilityIdentifier("photo.selection.delete")
            .alert("Удалить из альбома: \(markedIDs.count)?", isPresented: $confirmingDeletion) {
                Button("Удалить", role: .destructive) {
                    let count = markedIDs.count
                    var deleted = 0
                    do {
                        for photo in photos where markedIDs.contains(photo.id) {
                            try store.photoGallery.delete(photo)
                            deleted += 1
                        }
                        endSelection()
                    } catch {
                        store.photoGallery.errorMessage = String(
                            localized: "Удалено \(deleted) из \(count). \(error.localizedDescription)"
                        )
                    }
                }.accessibilityIdentifier("photo.selection.confirmDelete")
                Button("Отмена", role: .cancel) {}.accessibilityIdentifier("photo.selection.cancelDelete")
            } message: {
                Text("Оригиналы в приложении «Фото» останутся.")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .controlSize(.large)
        .disabled(markedIDs.isEmpty)
        .padding(.horizontal, AppDesign.Spacing.contentInset)
        .padding(.vertical, AppDesign.Spacing.group)
        .background(.regularMaterial)
    }

    private func endSelection() {
        selecting = false
        confirmingDeletion = false
        markedIDs.removeAll()
    }

    private func thumbnail(_ photo: BabyPhoto) -> some View {
        let isSelected = markedIDs.contains(photo.id)
        return Button {
            if selecting {
                if !markedIDs.insert(photo.id).inserted {
                    markedIDs.remove(photo.id)
                }
            } else {
                selectedID = photo.id
                isPresenting = true
                showingViewer = true
            }
        } label: {
            AppDesign.Palette.cardBackground
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    PhotoImage(gallery: store.photoGallery, photo: photo, target: photosTarget)
                }
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .overlay(alignment: .bottomTrailing) {
                    if selecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .foregroundStyle(.white, Color.accentColor)
                            .background(.black.opacity(0.3), in: Circle())
                            .padding(AppDesign.Spacing.related)
                    } else if photo.isFavorite {
                        Image(systemName: "heart.fill").padding(6)
                            .background(.regularMaterial, in: Circle()).padding(4)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !selecting {
                thumbnailActions(photo)
            }
        }
        .accessibilityLabel("Фотография, \(photo.capturedAt.formatted(date: .long, time: .shortened))")
        .accessibilityValue(photo.isFavorite ? "В избранном" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("photo.grid.\(photo.id)")
        .matchedTransitionSource(id: Optional(photo.id), in: photoTransition)
    }

    @ViewBuilder private func thumbnailActions(_ photo: BabyPhoto) -> some View {
        Button(
            photo.isFavorite ? "Убрать из избранного" : "В избранное",
            systemImage: "heart"
        ) {
            perform { try store.photoGallery.toggleFavorite(photo) }
        }
        Button("Сделать главным", systemImage: "person.crop.square") {
            perform {
                try store.photoGallery.pin(photo, babyID: photo.babyID)
                store.scheduleRefresh()
            }
        }
        Button("Поделиться", systemImage: "square.and.arrow.up") { share(photo) }
        Button("Сохранить в Фото", systemImage: "square.and.arrow.down") {
            Task { await store.photoGallery.saveToPhotos(photo) }
        }.disabled(store.photoGallery.hasLocalAsset(photo))
        Button("Удалить из галереи", systemImage: "trash", role: .destructive) {
            perform { try store.photoGallery.delete(photo) }
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { store.photoGallery.errorMessage = error.localizedDescription }
    }

    private func presentationDidDismiss() {
        guard !showingViewer, sharedFiles == nil, !recoveryPicker, !adding else { return }
        isPresenting = false
        onDismiss()
    }

    private func share(_ photo: BabyPhoto) {
        share([photo])
    }

    private func share(_ photos: [BabyPhoto]) {
        guard !photos.isEmpty, sharedFiles == nil, let photosTarget else { return }
        do {
            sharedFiles = try PhotoShareFiles(photos: photos, gallery: store.photoGallery, target: photosTarget)
            isPresenting = true
        } catch { store.photoGallery.errorMessage = error.localizedDescription }
    }

    private func reload() {
        guard let id = store.baby?.id else { photos = []; photosTarget = nil; return }
        do {
            let target = try store.photoGallery.captureTarget(for: id)
            photos = try store.photoGallery.photos(babyID: id)
            photosTarget = target
            markedIDs.formIntersection(photos.map(\.id))
            if photos.isEmpty {
                endSelection()
                showingViewer = false
            }
            if let selectedID, !photos.contains(where: { $0.id == selectedID }) {
                self.selectedID = photos.first?.id
            }
            loadError = nil
        } catch {
            photosTarget = nil
            endSelection()
            showingViewer = false
            loadError = String(localized: "Попробуйте открыть галерею снова.")
        }
    }
}

private struct PhotoImage: View {
    let gallery: PhotoGalleryStore
    let photo: BabyPhoto
    let target: PhotoGalleryStore.Target?
    var body: some View {
        if let target, let data = gallery.data(for: photo, target: target, thumbnail: true),
           let image = UIImage(data: data)
        {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            ContentUnavailableView("Снимок недоступен", systemImage: "photo")
        }
    }
}

private struct PhotoViewer: View {
    let store: AppStore
    let photos: [BabyPhoto]
    let target: PhotoGalleryStore.Target?
    @State private var details: BabyPhoto?
    @State private var deletion: BabyPhoto?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: UUID?
    @State private var sharedFiles: PhotoShareFiles?
    @State private var errorMessage: String?
    @State private var controlsVisible = true
    @State private var zoomResetToken = UUID()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let stripThumbnailHeight: CGFloat = 30
    private var stripStride: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? AppDesign.Metrics.minimumTouch : 28
    }

    @State private var isStripScrollingByUser = false
    @State private var isZoomed = false
    @Environment(\.dismiss) private var dismiss

    private var current: BabyPhoto? {
        photos.first { $0.id == selection }
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(photos) { photo in
                        page(photo)
                            .frame(width: viewport.size.width, height: viewport.size.height)
                            .clipped()
                            .id(photo.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(initialAnchor, for: .initialOffset)
            .scrollTargetBehavior(.paging)
            .scrollDisabled(isZoomed)
            .scrollPosition(id: $selection, anchor: .center)
            .frame(width: viewport.size.width, height: viewport.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            if controlsVisible {
                bottomControls.transition(.opacity)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .tabBar)
        .toolbarVisibility(controlsVisible ? .visible : .hidden, for: .navigationBar, .bottomBar, .statusBar)
        .toolbarBackground(.hidden, for: .navigationBar, .bottomBar)
        .toolbar {
            if let photo = current, controlsVisible {
                ToolbarItem(placement: .principal) {
                    caption(photo)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Поделиться", systemImage: "square.and.arrow.up") { share(photo) }
                        .accessibilityIdentifier("photo.share")
                    actionsMenu(photo)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button(photo.isFavorite ? "Убрать из избранного" : "В избранное",
                           systemImage: photo.isFavorite ? "heart.fill" : "heart")
                    {
                        perform { try store.photoGallery.toggleFavorite(photo) }
                    }
                    .accessibilityIdentifier("photo.favorite")
                    Button("Информация", systemImage: "info.circle") { details = photo }
                        .accessibilityIdentifier("photo.info")
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button("Удалить", systemImage: "trash", role: .destructive) { deletion = photo }
                        .accessibilityIdentifier("photo.delete")
                }
            }
        }
        .sheet(item: $details) { photo in
            PhotoDetailsView(photo: photo, baby: store.baby)
        }
        .alert("Удалить фото из альбома?", isPresented: Binding(
            get: { deletion != nil },
            set: {
                if !$0 {
                    deletion = nil
                }
            }
        ), presenting: deletion) { photo in
            Button("Удалить", role: .destructive) {
                perform { try store.photoGallery.delete(photo) }
            }.accessibilityIdentifier("photo.delete.confirm")
            Button("Отмена", role: .cancel) {}
        }
        .onChange(of: selection) { _, _ in
            isZoomed = false
            zoomResetToken = UUID()
        }
        .sheet(item: $sharedFiles) { files in
            PhotoShareSheet(urls: files.urls)
        }
        .alert("Не удалось выполнить действие", isPresented: Binding(
            get: { errorMessage != nil || store.photoGallery.errorMessage != nil },
            set: {
                if !$0 {
                    errorMessage = nil; store.photoGallery.errorMessage = nil
                }
            }
        )) { Button("Понятно", role: .cancel) { errorMessage = nil; store.photoGallery.errorMessage = nil } }
        message: { Text(errorMessage ?? store.photoGallery.errorMessage ?? "") }
    }

    private var initialAnchor: UnitPoint {
        guard photos.count > 1, let index = photos.firstIndex(where: { $0.id == selection }) else { return .leading }
        return UnitPoint(x: CGFloat(index) / CGFloat(photos.count - 1), y: 0.5)
    }

    private func caption(_ photo: BabyPhoto) -> some View {
        let date = photo.capturedAt
        return VStack(spacing: 0) {
            Group {
                if Calendar.current.isDateInToday(date) {
                    Text("Сегодня")
                } else if Calendar.current.isDateInYesterday(date) {
                    Text("Вчера")
                } else {
                    Text(date, format: .dateTime.day().month(.abbreviated).year())
                }
            }
            .font(.subheadline.bold())
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("photo.viewer.date")
            Text(date, format: .dateTime.hour().minute())
                .font(.caption2.weight(.medium))
        }
        .padding(.horizontal, AppDesign.Spacing.row)
        .frame(minWidth: 158, minHeight: AppDesign.Metrics.minimumTouch)
        .glassEffect(.regular, in: .capsule)
    }

    private var bottomControls: some View {
        thumbnailStrip
            .padding(.bottom, AppDesign.Spacing.group)
    }

    private var thumbnailStrip: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(photos) { photo in
                            thumbnailButton(photo)
                                .id(photo.id)
                        }
                    }
                    .padding(.horizontal, max(0, (geometry.size.width - stripStride) / 2))
                }
                .onScrollGeometryChange(for: Int.self) { scrollGeometry in
                    Int(((scrollGeometry.contentOffset.x + scrollGeometry.contentInsets.leading) / stripStride)
                        .rounded())
                } action: { _, index in
                    guard isStripScrollingByUser, photos.indices.contains(index) else { return }
                    selection = photos[index].id
                }
                .onScrollPhaseChange { oldPhase, newPhase in
                    let wasUserScrolling = oldPhase == .tracking || oldPhase == .interacting || oldPhase ==
                        .decelerating
                    let isUserScrolling = newPhase == .tracking || newPhase == .interacting || newPhase == .decelerating
                    isStripScrollingByUser = isUserScrolling
                    if wasUserScrolling, !isUserScrolling {
                        scrollStrip(proxy, animated: true)
                    }
                }
                .onAppear { scrollStrip(proxy, animated: false) }
                .onChange(of: selection) { _, _ in
                    guard !isStripScrollingByUser else { return }
                    scrollStrip(proxy, animated: true)
                }
            }
        }
        .frame(height: AppDesign.Metrics.minimumTouch)
        .clipped()
    }

    private func thumbnailButton(_ photo: BabyPhoto) -> some View {
        let isSelected = photo.id == selection
        let aspect = photo.pixelWidth > 0 && photo.pixelHeight > 0
            ? CGFloat(photo.pixelWidth) / CGFloat(photo.pixelHeight) : 1
        let width = min(max(stripThumbnailHeight * aspect, 19), 24)
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return Button {
            selection = photo.id
        } label: {
            PhotoImage(gallery: store.photoGallery, photo: photo, target: target)
                .frame(width: width, height: stripThumbnailHeight)
                .clipped()
                .clipShape(shape)
                .scaleEffect(isSelected ? 1.2 : 1)
                .frame(width: AppDesign.Metrics.minimumTouch, height: AppDesign.Metrics.minimumTouch)
                .contentShape(Rectangle())
                .frame(width: stripStride)
                .animation(
                    reduceMotion || !AppDesign.Motion.animationsEnabled ? nil : AppDesign.Motion.press,
                    value: isSelected
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Фотография, \(photo.capturedAt.formatted(date: .long, time: .shortened))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("photo.strip.\(photo.id)")
    }

    private func actionsMenu(_ photo: BabyPhoto) -> some View {
        Menu {
            Button("Сделать главным", systemImage: "person.crop.square") {
                if let id = store.baby?.id {
                    perform { try store.photoGallery.pin(photo, babyID: id); store.scheduleRefresh() }
                }
            }.accessibilityIdentifier("photo.pin")
            Button("Сохранить в Фото", systemImage: "square.and.arrow.down") {
                Task { await store.photoGallery.saveToPhotos(photo) }
            }.disabled(store.photoGallery.hasLocalAsset(photo)).accessibilityIdentifier("photo.save")
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("Действия с фотографией")
        .accessibilityIdentifier("photo.actions")
    }

    @ViewBuilder
    private func page(_ photo: BabyPhoto) -> some View {
        if let target, let data = store.photoGallery.data(for: photo, target: target, thumbnail: false),
           let image = UIImage(data: data)
        {
            PhotoZoomView(
                photoID: photo.id,
                image: image,
                accessibilityIdentifier: "photo.full.\(photo.id)",
                accessibilityLabel: String(
                    localized: "Фотография, \(photo.capturedAt.formatted(date: .long, time: .shortened))"
                ),
                resetToken: zoomResetToken,
                onZoomChange: { zoomed in
                    if selection == photo.id {
                        isZoomed = zoomed
                    }
                },
                onTap: toggleControls,
                onSwipeDown: { dismiss() }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Снимок недоступен", systemImage: "photo")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .contentShape(Rectangle())
                .onTapGesture { toggleControls() }
                .accessibilityIdentifier("photo.full.\(photo.id)")
        }
    }

    private func toggleControls() {
        withAnimation(AppDesign.Motion.state) {
            controlsVisible.toggle()
        }
    }

    private func scrollStrip(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let selection, photos.contains(where: { $0.id == selection }) else { return }
        if animated, !reduceMotion, AppDesign.Motion.animationsEnabled {
            withAnimation(AppDesign.Motion.state) {
                proxy.scrollTo(selection, anchor: .center)
            }
        } else {
            proxy.scrollTo(selection, anchor: .center)
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }

    private func share(_ photo: BabyPhoto) {
        guard sharedFiles == nil, let target else { return }
        do {
            sharedFiles = try PhotoShareFiles(photos: [photo], gallery: store.photoGallery, target: target)
        } catch { errorMessage = error.localizedDescription }
    }
}

private final class PhotoShareFiles: Identifiable {
    private let directory: URL
    let urls: [URL]

    @MainActor
    init(photos: [BabyPhoto], gallery: PhotoGalleryStore, target: PhotoGalleryStore.Target) throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("PhotoShares", isDirectory: true)
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)

        do {
            try? fileManager.removeItem(at: root)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            urls = try photos.map { photo in
                guard let data = gallery.data(for: photo, target: target, thumbnail: false) else {
                    throw CocoaError(.fileReadUnknown)
                }
                let suffix = data.starts(with: [0xFF, 0xD8]) ? "jpg" : "heic"
                let name = "\(String(localized: "Фото"))-\(photo.id.uuidString).\(suffix)"
                let url = directory.appendingPathComponent(name)
                try data.write(to: url, options: .atomic)
                return url
            }
            self.directory = directory
        } catch {
            try? fileManager.removeItem(at: directory)
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedDescriptionKey: String(
                    localized: "Не удалось подготовить фотографию. Попробуйте снова."
                ),
            ])
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct PhotoShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context _: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) {}
}
