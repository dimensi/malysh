import ImageIO
import PhotosUI
import SwiftUI

@MainActor
struct MilestonePostcardView: View {
    let payload: MilestonePayload
    let viewer: MilestoneViewerID?
    let isPushed: Bool

    init(payload: MilestonePayload, viewer: MilestoneViewerID? = nil, isPushed: Bool = false) {
        self.payload = payload
        self.viewer = viewer
        self.isPushed = isPushed
    }

    var body: some View {
        let id = payload.id
        let key = viewer.map { "milestone.postcard.viewer.\(id.babyID.uuidString).\(id.kind.rawValue).\($0.rawValue)" }
        MilestonePostcardEditor(payload: payload, settingsKey: key, isPushed: isPushed)
            .id(Scope(id: id, viewer: viewer))
    }

    private struct Scope: Hashable {
        let id: MilestoneID
        let viewer: MilestoneViewerID?
    }
}

@MainActor
private struct MilestonePostcardEditor: View {
    let payload: MilestonePayload
    let settingsKey: String?
    let isPushed: Bool
    @State private var options = MilestonePostcardOptions()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @State private var pickerItem: PhotosPickerItem?
    @State private var photo: UIImage?
    @State private var illustration: UIImage?
    @State private var illustrationLoaded = false
    @State private var crop = MilestonePostcardCrop()
    @State private var previousPhoto: PhotoSelection?
    @GestureState private var pan: CGSize = .zero
    @GestureState private var magnification: CGFloat = 1
    @State private var export: ExportRequest?
    @State private var shareFile: MilestonePostcardFile?
    @State private var feedback: Feedback?

    var body: some View {
        Group {
            if isPushed {
                titledEditor
            } else {
                NavigationStack {
                    titledEditor
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Закрыть") {
                                    stopEditing()
                                    dismiss()
                                }
                            }
                        }
                }
            }
        }
        .onDisappear(perform: stopEditing)
    }

    private var titledEditor: some View {
        editor
            .navigationTitle("Открытка")
            .navigationBarTitleDisplayMode(.inline)
    }

    private var editor: some View {
        Form {
            Section("Предпросмотр") {
                preview
                Picker("Формат", selection: setting(\.format)) {
                    ForEach(MilestonePostcardFormat.allCases, id: \.self) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section("Изображение") {
                let pickerTitle = photo == nil ? "Выбрать фото" : "Заменить фото"
                PhotosPicker(selection: photoSelection, matching: .images) {
                    Label(pickerTitle, systemImage: "photo")
                }
                .disabled(previousPhoto != nil)
                if pickerItem != nil {
                    ProgressView("Загрузка фото…")
                }
                if photo != nil {
                    cropControls
                    if previousPhoto != nil {
                        Button("Применить кадрирование") { previousPhoto = nil }
                        Button("Отменить кадрирование", role: .cancel) { cancelCrop() }
                    } else {
                        Button("Вернуть иллюстрацию") {
                            export = nil
                            pickerItem = nil
                            photo = nil
                            crop = MilestonePostcardCrop()
                        }
                    }
                }
            }
            Section("Показывать на открытке") {
                ForEach(MilestonePostcardField.allCases, id: \.self) { field in
                    if field == .caption || field == .logo || artwork().value(for: field) != nil {
                        Toggle(field.label, isOn: visibility(of: field))
                    }
                }
                if !options.hidden.contains(.caption) {
                    TextField("Текст подписи", text: setting(\.caption), axis: .vertical)
                }
            }
            Section {
                Button("Сохранить в «Фото»", systemImage: "square.and.arrow.down") {
                    export = ExportRequest(action: .save)
                }
                Button("Поделиться PNG", systemImage: "square.and.arrow.up") { export = ExportRequest(action: .share) }
                if export != nil {
                    ProgressView("Подготовка открытки…")
                }
            }
            .disabled(!illustrationLoaded || export != nil || pickerItem != nil || previousPhoto != nil)
        }
        .onAppear {
            if let settingsKey, let data = UserDefaults.standard.data(forKey: settingsKey),
               let saved = try? JSONDecoder().decode(MilestonePostcardOptions.self, from: data)
            {
                options = saved
            }
        }
        .task(id: payload.id) {
            let image = await MilestoneArt.image(for: payload.id.kind, role: .postcard)
            guard !Task.isCancelled else { return }
            illustration = image.map { UIImage(cgImage: $0) }
            illustrationLoaded = true
        }
        .task(id: pickerItem) { [pickerItem] in
            if let pickerItem {
                await loadPhoto(pickerItem)
            }
        }
        .task(id: export) { [export] in
            if let export {
                await exportPostcard(export)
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
            case .saved:
                Alert(title: Text("Открытка сохранена в «Фото»"))
            }
        }
    }

    private var photoSelection: Binding<PhotosPickerItem?> {
        Binding {
            pickerItem
        } set: { item in
            guard pickerItem != item else { return }
            export = nil
            pickerItem = item
        }
    }

    private func stopEditing() {
        export = nil
        pickerItem = nil
        shareFile = nil
        cancelCrop()
    }

    private func cancelCrop() {
        guard let previousPhoto else { return }
        photo = previousPhoto.image
        crop = previousPhoto.crop
        self.previousPhoto = nil
    }

    private var preview: some View {
        let size = options.format.size
        return GeometryReader { geometry in
            let frame = CGSize(
                width: geometry.size.width,
                height: geometry.size.height * MilestonePostcardCrop.imageFraction
            )
            let rendered = artwork(crop: adjustedCrop(for: photo, in: frame, pan: pan, magnification: magnification))
            MilestonePostcardPreview(artwork: rendered)
                .overlay(alignment: .top) {
                    if let photo {
                        Color.clear
                            .frame(height: frame.height)
                            .contentShape(Rectangle())
                            .gesture(cropGesture(for: photo, in: frame))
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(rendered.accessibilityText)
        }
        .aspectRatio(size.width / size.height, contentMode: .fit)
        .clipShape(.rect(cornerRadius: AppDesign.Radius.card))
        .listRowInsets(EdgeInsets())
    }

    private var cropControls: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.row) {
            Text("Масштаб")
            Slider(value: $crop.zoom, in: 1 ... 3, step: 0.05) { Text("Масштаб") }
            Text("Сдвиг по горизонтали")
            Slider(value: $crop.x, in: -1 ... 1, step: 0.05) { Text("Сдвиг по горизонтали") }
            Text("Сдвиг по вертикали")
            Slider(value: $crop.y, in: -1 ... 1, step: 0.05) { Text("Сдвиг по вертикали") }
            Button("Сбросить кадрирование") { crop = MilestonePostcardCrop() }
        }
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<MilestonePostcardOptions, Value>) -> Binding<Value> {
        Binding {
            options[keyPath: keyPath]
        } set: { value in
            options[keyPath: keyPath] = value
            if let settingsKey, let data = try? JSONEncoder().encode(options) {
                UserDefaults.standard.set(data, forKey: settingsKey)
            }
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

    private func artwork(crop: MilestonePostcardCrop? = nil) -> MilestonePostcardArtwork {
        MilestonePostcardArtwork(
            payload: payload,
            options: options,
            photo: photo,
            illustration: illustration,
            crop: crop ?? self.crop
        )
    }

    private func cropGesture(for photo: UIImage, in frame: CGSize) -> some Gesture {
        DragGesture()
            .updating($pan) { value, state, _ in state = value.translation }
            .onEnded { crop = adjustedCrop(for: photo, in: frame, pan: $0.translation, magnification: 1) }
            .simultaneously(with: MagnifyGesture()
                .updating($magnification) { value, state, _ in state = value.magnification }
                .onEnded { crop.zoom = min(3, max(1, crop.zoom * $0.magnification)) })
    }

    private func adjustedCrop(
        for photo: UIImage?,
        in frame: CGSize,
        pan: CGSize,
        magnification: CGFloat
    ) -> MilestonePostcardCrop {
        guard let photo else { return crop }
        var result = crop
        result.zoom = min(3, max(1, crop.zoom * magnification))
        let travel = result.travel(for: photo, in: frame)
        if travel.width > 0 {
            result.x = min(1, max(-1, crop.x + pan.width / travel.width))
        }
        if travel.height > 0 {
            result.y = min(1, max(-1, crop.y + pan.height / travel.height))
        }

        return result
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        defer {
            if !Task.isCancelled, pickerItem == item {
                pickerItem = nil
            }
        }
        do {
            guard !Task.isCancelled, pickerItem == item else { return }
            let data = try await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled, pickerItem == item else { return }
            let thumbnail = if let data {
                await Self.decodePhoto(data)
            } else {
                nil as CGImage?
            }
            guard !Task.isCancelled, pickerItem == item else { return }
            guard let thumbnail else {
                feedback = .error("Не удалось открыть выбранное фото.")
                return
            }
            previousPhoto = PhotoSelection(image: photo, crop: crop)
            photo = UIImage(cgImage: thumbnail)
            crop = MilestonePostcardCrop()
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
        !Task.isCancelled && export == request && pickerItem == nil && previousPhoto == nil
    }

    private struct PhotoSelection {
        let image: UIImage?
        let crop: MilestonePostcardCrop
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

    private enum ExportAction { case save, share }

    private struct ExportRequest: Equatable {
        let action: ExportAction
        private let id = UUID()
    }

    private enum Feedback: Identifiable {
        case error(String), saved

        var id: String {
            switch self {
            case let .error(message): message
            case .saved: "saved"
            }
        }
    }
}
