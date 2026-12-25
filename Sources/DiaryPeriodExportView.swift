import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Captured once when opening an export. A new readable root with the same
/// UUID must not inherit the old preview, file or replacement confirmation.
struct DiaryExportTarget: Equatable {
    let id: UUID
    let generation: UUID
    let rootURI: URL
}

extension AppStore {
    func canExportDiary(_ id: UUID, generation: UUID) -> Bool {
        exportTarget(for: id)?.generation == generation
    }

    func exportTarget(for id: UUID) -> DiaryExportTarget? {
        guard ready, !cloudSwitchInProgress, !diaryRemovalInProgress, !diaryDeletionBlocks(id),
              visibleBabies.contains(where: { $0.id == id }),
              let rootURI = try? persistence.exportRootURI(id) else { return nil }
        return DiaryExportTarget(id: id, generation: persistence.generation, rootURI: rootURI)
    }

    func diaryExportDisplayName(for id: UUID) -> String {
        guard let baby = visibleBabies.first(where: { $0.id == id }) else {
            return String(localized: "Ранее выбранный дневник")
        }
        let sameName = visibleBabies.filter { $0.name == baby.name }.sorted { $0.id.uuidString < $1.id.uuidString }
        guard sameName.count > 1, let index = sameName.firstIndex(where: { $0.id == id }) else { return baby.name }

        return String(localized: "\(baby.name) — дневник \(index + 1)")
    }
}

struct DiaryExportPeriodSelection: Equatable {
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
@Observable
final class DiaryPeriodExportModel {
    let store: AppStore
    let target: DiaryExportTarget

    var selection: DiaryExportPeriodSelection
    @ObservationIgnored private let proAccess: @MainActor () -> MalyshPro.Access
    @ObservationIgnored private let sessionAccess: @MainActor () async -> MalyshPro.Access

    var now = Date()
    var retry = 0
    var preview: Preview?
    var exportJob: ExportJob?
    var document: DiaryExportDocument?
    var showsExporter = false
    var sharedFile: CompactDiaryFile?
    var shareFailed = false
    var exportError: String?

    enum Delivery {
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

    struct ExportJob: Equatable {
        let id = UUID()
        let request: Request
        let range: DiaryExportRange
        let asOf: Date
        let delivery: Delivery
    }

    init(
        store: AppStore, target: DiaryExportTarget, selection: DiaryExportPeriodSelection,
        proAccess: @escaping @MainActor () -> MalyshPro.Access = { MalyshPro.shared.access },
        sessionAccess: @escaping @MainActor () async -> MalyshPro.Access = { await MalyshPro.shared.sessionAccess() }
    ) {
        self.store = store
        self.target = target
        self.selection = selection
        self.proAccess = proAccess
        self.sessionAccess = sessionAccess
    }

    var hasAccess: Bool {
        store.exportTarget(for: target.id) == target
    }

    var hasProAccess: Bool {
        proAccess().allowsAutomation
    }

    var request: Request? {
        guard hasProAccess, hasAccess, let range = selection.range(at: now) else { return nil }

        return Request(
            diaryID: target.id, generation: target.generation, range: range, retry: retry,
            accessRevision: store.autoExportAccessRevision
        )
    }

    func canDeliver(_ current: Request?) -> Bool {
        current?.allowsDelivery(from: preview, isDelivering: isDelivering) ?? false
    }

    var isDelivering: Bool {
        exportJob != nil || showsExporter || sharedFile != nil
    }

    func clearDelivery() {
        preview = nil
        exportJob = nil
        showsExporter = false
        document = nil
        sharedFile = nil
        shareFailed = false
    }

    func beginExport(_ delivery: Delivery) {
        let asOf = Date.now
        if selection.period.hourCount == nil {
            now = asOf
        }
        guard let request, canDeliver(request), let range = selection.range(at: asOf) else { return }
        exportJob = ExportJob(request: request, range: range, asOf: asOf, delivery: delivery)
    }

    func loadPreview(_ current: Request) async {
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

    func export(_ job: ExportJob) async {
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
                    id: job.request.diaryID, range: job.range, asOf: job.asOf, expectedRecordURI: target.rootURI
                )
            }
            try check(job.request, job: job)
            let file: CompactDiaryFile? = if job.delivery == .share {
                try await CompactDiaryFile.write(result.data)
            } else {
                nil
            }

            try check(job.request, job: job)
            guard await sessionAccess().allowsAutomation else { return }
            try check(job.request, job: job)

            if let file {
                sharedFile = file
            } else {
                document = DiaryExportDocument(data: result.data)
                showsExporter = true
            }
        } catch {
            guard (try? check(job.request, job: job)) != nil else { return }
            exportError = String(localized: "Не удалось подготовить файл. Попробуйте ещё раз.")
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

@MainActor
struct DiaryPeriodExportView: View {
    @Binding var selection: DiaryExportPeriodSelection

    typealias Request = DiaryPeriodExportModel.Request
    typealias Preview = DiaryPeriodExportModel.Preview

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: DiaryPeriodExportModel

    init(store: AppStore, target: DiaryExportTarget, selection: Binding<DiaryExportPeriodSelection>) {
        _selection = selection
        _model = State(initialValue: DiaryPeriodExportModel(
            store: store, target: target, selection: selection.wrappedValue
        ))
    }

    var body: some View {
        @Bindable var model = model
        let current = model.request
        let job = model.exportJob
        Section {
            if !model.hasProAccess || !model.hasAccess {
                Text(model.hasProAccess ? "Дневник недоступен." : "Отчёт доступен с Малыш Pro.")
            } else {
                periodControl
                    .accessibilityIdentifier("diary.periods.period")
                if selection.period == .custom {
                    let limit = ...DiaryExportPeriodSelection.pickerDay(model.now)
                    DatePicker("Начало", selection: $selection.start, in: limit, displayedComponents: .date)
                        .environment(\.calendar, DiaryExportPeriodSelection.pickerCalendar)
                        .environment(\.timeZone, .gmt)
                    DatePicker("Конец", selection: $selection.end, in: limit, displayedComponents: .date)
                        .environment(\.calendar, DiaryExportPeriodSelection.pickerCalendar)
                        .environment(\.timeZone, .gmt)
                }
                summaryRow(current)
                Button("Сохранить в «Файлы»", systemImage: "folder") { model.beginExport(.save) }
                    .disabled(!model.canDeliver(current))
                    .accessibilityIdentifier("diary.periods.save")
                Button("Поделиться отчётом", systemImage: "square.and.arrow.up") { model.beginExport(.share) }
                    .disabled(!model.canDeliver(current))
                    .accessibilityIdentifier("diary.periods.share")
                if model.exportJob != nil {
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
                await model.loadPreview(current)
            }
        }
        .task(id: job) {
            if let job {
                await model.export(job)
            }
        }
        .onChange(of: selection) { _, value in
            model.selection = value
        }
        .onChange(of: current) {
            model.clearDelivery()
        }
        .onChange(of: model.hasProAccess, initial: true) {
            if !model.hasProAccess {
                model.clearDelivery()
                model.exportError = nil
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active, !model.isDelivering {
                model.now = .now
            }
        }
        .task(id: selection.period.hourCount != nil && scenePhase == .active
            && model.hasProAccess && model.hasAccess)
        {
            guard selection.period.hourCount != nil, scenePhase == .active, model.hasProAccess, model.hasAccess
            else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled, !model.isDelivering {
                    model.now = .now
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            model.now = .now
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            model.now = .now
        }
        .fileExporter(
            isPresented: $model.showsExporter, document: model.document, contentTypes: [.json],
            defaultFilename: CompactDiaryFile.filename
        ) { result in
            model.document = nil
            if model.hasProAccess, case .failure = result {
                model.exportError = String(localized: "Не удалось сохранить файл.")
            }
        } onCancellation: {
            model.document = nil
        }
        .sheet(item: $model.sharedFile, onDismiss: {
            if model.shareFailed {
                model.exportError = String(localized: "Не удалось поделиться файлом. Попробуйте ещё раз.")
                model.shareFailed = false
            }
        }) { file in
            CompactDiaryShareSheet(file: file) {
                if current == model.request {
                    model.shareFailed = true
                }
            }
        }
        .alert("Не удалось экспортировать дневник", isPresented: Binding(
            get: { model.exportError != nil }, set: {
                if !$0 {
                    model.exportError = nil
                }
            }
        )) {
            Button("Понятно", role: .cancel) { model.exportError = nil }
        } message: {
            Text(model.exportError ?? "")
        }
    }

    @ViewBuilder private func summaryRow(_ current: Request?) -> some View {
        if let current {
            if let preview = model.preview, preview.request == current {
                if let summary = preview.summary {
                    Text("Записей ухода: \(summary.eventCount). Измерений: \(summary.measurementCount).")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("diary.periods.summary")
                } else {
                    Text("Не удалось прочитать дневник.")
                    Button("Попробовать снова") { model.retry += 1 }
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
            model.now = .now
            selection.period = $0
        })) {
            ForEach(DiaryExportPeriod.allCases) { value in Text(value.label).tag(value) }
        }
    }
}

final class CompactDiaryFile: Identifiable, Sendable {
    static var filename: String {
        String(localized: "Дневник за период.json")
    }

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
