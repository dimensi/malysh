import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension AppStore {
    func canExportDiary(_ id: UUID, generation: UUID) -> Bool {
        ready && !cloudSwitchInProgress && !diaryRemovalInProgress && persistence.isLoaded
            && persistence.generation == generation && visibleBabies.contains { $0.id == id }
    }

    func diaryExportDisplayName(for id: UUID) -> String {
        guard let baby = visibleBabies.first(where: { $0.id == id }) else { return "Ранее выбранный дневник" }
        let sameName = visibleBabies.filter { $0.name == baby.name }.sorted { $0.id.uuidString < $1.id.uuidString }
        guard sameName.count > 1, let index = sameName.firstIndex(where: { $0.id == id }) else { return baby.name }

        return "\(baby.name) — дневник \(index + 1)"
    }
}

struct DiaryExportPeriodSelection {
    var period: DiaryExportPeriod = .last7Days
    var start: Date
    var end: Date

    static let pickerCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func pickerDay(_ date: Date) -> Date {
        let day = CivilDay(date: date, timeZone: .current)
        return day.date(calendar: pickerCalendar) ?? date
    }

    init() {
        let today = Self.pickerDay(.now)
        start = Self.pickerCalendar.date(byAdding: .day, value: -6, to: today) ?? today
        end = today
    }

    func range(at now: Date) -> DiaryExportRange? {
        if period == .custom, end > Self.pickerDay(now) {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return try? period.resolve(
            now: now, calendar: calendar, customStart: CivilDay(date: start, timeZone: .gmt),
            customEnd: CivilDay(date: end, timeZone: .gmt)
        )
    }
}

@MainActor
struct DiaryPeriodExportView: View {
    let store: AppStore
    let diaryID: UUID
    let generation: UUID
    @Binding var selection: DiaryExportPeriodSelection

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var now = Date()
    @State private var retry = 0
    @State private var preview: Preview?
    @State private var exportJob: ExportJob?
    @State private var document: DiaryExportDocument?
    @State private var showsExporter = false
    @State private var sharedFile: CompactDiaryFile?
    @State private var shareFailed = false
    @State private var exportError: String?

    private enum Delivery {
        case save, share
    }

    struct Request: Equatable {
        let diaryID: UUID
        let generation: UUID
        let range: DiaryExportRange
        let retry: Int
        let accessRevision: UUID

        func allowsDelivery(from preview: Preview?, isDelivering: Bool) -> Bool {
            preview?.request == self && preview?.summary != nil && !isDelivering
        }

        func isCurrent(_ current: Request?) -> Bool {
            current == self
        }
    }

    struct Preview {
        let request: Request
        let summary: DiaryExportSummary?
    }

    private struct ExportJob: Equatable {
        let id = UUID()
        let request: Request
        let range: DiaryExportRange
        let asOf: Date
        let delivery: Delivery
    }

    init(store: AppStore, diaryID: UUID, generation: UUID, selection: Binding<DiaryExportPeriodSelection>) {
        self.store = store
        self.diaryID = diaryID
        self.generation = generation
        _selection = selection
    }

    private var hasAccess: Bool {
        store.canExportDiary(diaryID, generation: generation)
    }

    private var hasProAccess: Bool {
        MalyshPro.shared.access.allowsAutomation
    }

    private var request: Request? {
        guard hasProAccess, hasAccess, let range = selection.range(at: now) else { return nil }

        return Request(
            diaryID: diaryID, generation: generation, range: range, retry: retry,
            accessRevision: store.autoExportAccessRevision
        )
    }

    var body: some View {
        let current = request
        let job = exportJob
        Section {
            if !hasProAccess || !hasAccess {
                Text(hasProAccess ? "Дневник недоступен." : "Отчёт доступен с Малыш Pro.")
            } else {
                periodControl
                    .accessibilityIdentifier("diary.periods.period")
                if selection.period == .custom {
                    let limit = ...DiaryExportPeriodSelection.pickerDay(now)
                    DatePicker("Начало", selection: $selection.start, in: limit, displayedComponents: .date)
                        .environment(\.calendar, DiaryExportPeriodSelection.pickerCalendar)
                        .environment(\.timeZone, .gmt)
                    DatePicker("Конец", selection: $selection.end, in: limit, displayedComponents: .date)
                        .environment(\.calendar, DiaryExportPeriodSelection.pickerCalendar)
                        .environment(\.timeZone, .gmt)
                }
                summaryRow(current)
                Button("Сохранить в «Файлы»", systemImage: "folder") { beginExport(.save) }
                    .disabled(!canDeliver(current))
                    .accessibilityIdentifier("diary.periods.save")
                Button("Поделиться отчётом", systemImage: "square.and.arrow.up") { beginExport(.share) }
                    .disabled(!canDeliver(current))
                    .accessibilityIdentifier("diary.periods.share")
                if exportJob != nil {
                    ProgressView("Готовим файл…")
                }
            }
        } header: {
            Text("Отчёт за период")
        } footer: {
            Text("В файл JSON входят записи ухода и замеры с заметками, без фото.")
        }
        .task(id: current) {
            if let current {
                await loadPreview(current)
            }
        }
        .task(id: job) {
            if let job {
                await export(job)
            }
        }
        .onChange(of: current) {
            clearDelivery()
        }
        .onChange(of: hasProAccess, initial: true) {
            if !hasProAccess {
                clearDelivery()
                exportError = nil
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active, !isDelivering {
                now = .now
            }
        }
        .task(id: selection.period.hourCount != nil && scenePhase == .active && hasProAccess && hasAccess) {
            guard selection.period.hourCount != nil, scenePhase == .active, hasProAccess, hasAccess else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled, !isDelivering {
                    now = .now
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            now = .now
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            now = .now
        }
        .fileExporter(
            isPresented: $showsExporter, document: document, contentTypes: [.json],
            defaultFilename: CompactDiaryFile.filename
        ) { result in
            document = nil
            if hasProAccess, case .failure = result {
                exportError = "Не удалось сохранить файл."
            }
        } onCancellation: {
            document = nil
        }
        .sheet(item: $sharedFile, onDismiss: {
            if shareFailed {
                exportError = "Не удалось поделиться файлом. Попробуйте ещё раз."
                shareFailed = false
            }
        }) { file in
            CompactDiaryShareSheet(file: file) {
                if current == request {
                    shareFailed = true
                }
            }
        }
        .alert("Не удалось экспортировать дневник", isPresented: Binding(
            get: { exportError != nil }, set: {
                if !$0 {
                    exportError = nil
                }
            }
        )) {
            Button("Понятно", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
    }

    @ViewBuilder private func summaryRow(_ current: Request?) -> some View {
        if let current {
            if let preview, preview.request == current {
                if let summary = preview.summary {
                    Text("Записей ухода: \(summary.eventCount). Измерений: \(summary.measurementCount).")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("diary.periods.summary")
                } else {
                    Text("Не удалось прочитать дневник.")
                    Button("Попробовать снова") { retry += 1 }
                }
            } else {
                ProgressView("Читаем дневник…")
            }
        } else {
            Text("Начало должно быть не позже конца.")
                .foregroundStyle(AppDesign.Palette.error)
        }
    }

    @ViewBuilder private var periodControl: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Menu {
                periodPicker
            } label: {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text("Период")
                        .foregroundStyle(.primary)
                    Text(selection.period.label)
                        .lineLimit(nil)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            }
            .menuIndicator(.visible)
            .accessibilityLabel("Период")
            .accessibilityValue(selection.period.label)
        } else {
            periodPicker
                .pickerStyle(.menu)
        }
    }

    private var periodPicker: some View {
        Picker("Период", selection: Binding(get: { selection.period }, set: {
            now = .now
            selection.period = $0
        })) {
            ForEach(DiaryExportPeriod.allCases) { value in Text(value.label).tag(value) }
        }
    }

    private func canDeliver(_ current: Request?) -> Bool {
        current?.allowsDelivery(from: preview, isDelivering: isDelivering) ?? false
    }

    private var isDelivering: Bool {
        exportJob != nil || showsExporter || sharedFile != nil
    }

    private func clearDelivery() {
        preview = nil
        exportJob = nil
        showsExporter = false
        document = nil
        sharedFile = nil
        shareFailed = false
    }

    private func beginExport(_ delivery: Delivery) {
        let asOf = Date.now
        if selection.period.hourCount == nil {
            now = asOf
        }
        guard let request, canDeliver(request), let range = selection.range(at: asOf) else { return }
        exportJob = ExportJob(request: request, range: range, asOf: asOf, delivery: delivery)
    }

    private func loadPreview(_ current: Request) async {
        do {
            try check(current)
            let summary = try await store.photoGallery.withExclusiveAccess {
                try check(current)
                return try await store.persistence.previewCompactDiary(
                    id: current.diaryID,
                    range: current.range,
                    asOf: .now
                )
            }
            try check(current)
            preview = Preview(request: current, summary: summary)
        } catch {
            guard (try? check(current)) != nil else { return }
            preview = Preview(request: current, summary: nil)
        }
    }

    private func export(_ job: ExportJob) async {
        defer {
            if exportJob == job {
                exportJob = nil
            }
        }
        do {
            try check(job.request, job: job)
            let result = try await store.photoGallery.withExclusiveAccess {
                try check(job.request, job: job)
                return try await store.persistence.exportCompactDiary(
                    id: job.request.diaryID, range: job.range, asOf: job.asOf
                )
            }
            try check(job.request, job: job)
            let file: CompactDiaryFile? = if job.delivery == .share {
                try await CompactDiaryFile.write(result.data)
            } else {
                nil
            }

            try check(job.request, job: job)
            guard await MalyshPro.shared.sessionAccess().allowsAutomation else { return }
            try check(job.request, job: job)

            if let file {
                sharedFile = file
            } else {
                document = DiaryExportDocument(data: result.data)
                showsExporter = true
            }
        } catch {
            guard (try? check(job.request, job: job)) != nil else { return }
            exportError = "Не удалось подготовить файл. Попробуйте ещё раз."
        }
    }

    private func check(_ current: Request, job: ExportJob? = nil) throws {
        try Task.checkCancellation()
        if selection.period.hourCount == nil {
            now = .now
        }
        guard current.isCurrent(request), job == nil || job == exportJob else { throw CancellationError() }
    }
}

private final class CompactDiaryFile: Identifiable, Sendable {
    static let filename = "Дневник за период.json"

    let url: URL
    private let directory: URL

    private init() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent(Self.filename)
    }

    static func write(_ data: Data) async throws -> CompactDiaryFile {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let file = CompactDiaryFile()
            try FileManager.default.createDirectory(
                at: file.directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
            try data.write(to: file.url, options: [.atomic, .completeFileProtection])
            try Task.checkCancellation()
            return file
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct CompactDiaryShareSheet: UIViewControllerRepresentable {
    let file: CompactDiaryFile
    let onError: () -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> CompactDiaryFile {
        file
    }

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { [file, dismiss, onError] _, _, _, error in
            withExtendedLifetime(file) {
                if let error {
                    let failure = error as NSError
                    if failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError {
                        onError()
                    }
                }
                dismiss()
            }
        }
        return controller
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) {}

    static func dismantleUIViewController(_ controller: UIActivityViewController, coordinator _: CompactDiaryFile) {
        controller.completionWithItemsHandler = nil
    }
}
