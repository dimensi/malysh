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

@MainActor
struct DiaryPeriodExportView: View {
    let store: AppStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var generation: UUID
    @State private var diaryID: UUID
    @State private var period: DiaryExportPeriod = .last7Days
    @State private var start: Date
    @State private var end: Date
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

    private struct Request: Equatable {
        let diaryID: UUID
        let range: DiaryExportRange
        let retry: Int
        let accessRevision: UUID
    }

    private struct Preview {
        let request: Request
        let summary: DiaryExportSummary?
    }

    private struct ExportJob: Equatable {
        let id = UUID()
        let request: Request
        let delivery: Delivery
    }

    private static let pickerCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func pickerDay(_ date: Date) -> Date {
        let day = CivilDay(date: date, timeZone: .current)
        return day.date(calendar: pickerCalendar) ?? date
    }

    init(store: AppStore, diaryID: UUID, generation: UUID) {
        self.store = store
        _generation = State(initialValue: generation)
        _diaryID = State(initialValue: diaryID)
        let today = Self.pickerDay(.now)
        _start = State(initialValue: Self.pickerCalendar.date(byAdding: .day, value: -6, to: today) ?? today)
        _end = State(initialValue: today)
    }

    private var hasAccess: Bool {
        store.canExportDiary(diaryID, generation: generation)
    }

    private var hasProAccess: Bool {
        MalyshPro.shared.access.allowsAutomation
    }

    private var request: Request? {
        guard hasProAccess, hasAccess else { return nil }
        if period == .custom, end > Self.pickerDay(now) {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let range = try? period.resolve(
            now: now, calendar: calendar, customStart: CivilDay(date: start, timeZone: .gmt),
            customEnd: CivilDay(date: end, timeZone: .gmt)
        ) else { return nil }

        return Request(diaryID: diaryID, range: range, retry: retry, accessRevision: store.autoExportAccessRevision)
    }

    var body: some View {
        let current = request
        let job = exportJob
        Form {
            Section {
                if store.visibleBabies.count > 1 {
                    Picker("Дневник", selection: $diaryID) {
                        if !store.visibleBabies.contains(where: { $0.id == diaryID }) {
                            Text("Дневник недоступен").tag(diaryID)
                        }
                        ForEach(store.visibleBabies) { baby in
                            Text(store.diaryExportDisplayName(for: baby.id)).tag(baby.id)
                        }
                    }
                    .accessibilityIdentifier("diary.periods.diary")
                } else if hasAccess {
                    Text(store.diaryExportDisplayName(for: diaryID))
                        .accessibilityIdentifier("diary.periods.diary")
                } else {
                    Text("Дневник недоступен")
                }
                periodControl
                    .accessibilityIdentifier("diary.periods.period")
                if period == .custom {
                    DatePicker("Начало", selection: $start, in: ...Self.pickerDay(now), displayedComponents: .date)
                    DatePicker("Конец", selection: $end, in: ...Self.pickerDay(now), displayedComponents: .date)
                }
            }
            .environment(\.calendar, Self.pickerCalendar)
            .environment(\.timeZone, .gmt)

            Section {
                if !hasAccess {
                    Text("Дневник недоступен.")
                } else if let current {
                    if let preview, preview.request == current {
                        if let summary = preview.summary {
                            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                                Text("Записей ухода: \(summary.eventCount). Измерений: \(summary.measurementCount).")
                                    .accessibilityIdentifier("diary.periods.summary")
                                if summary.eventCount == 0, summary.measurementCount == 0 {
                                    Text("Файл будет без записей, но его всё равно можно сохранить.")
                                        .font(AppDesign.Typography.detail)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            Text("Не удалось прочитать дневник.")
                            Button("Попробовать снова") { retry += 1 }
                        }
                    } else {
                        ProgressView("Читаем дневник…")
                    }
                } else {
                    Text("Выберите корректные даты периода. Начало должно быть не позже конца.")
                        .foregroundStyle(AppDesign.Palette.error)
                }
                Button("Сохранить в «Файлы»", systemImage: "folder") { beginExport(.save) }
                    .disabled(!canDeliver(current))
                    .accessibilityIdentifier("diary.periods.save")
                Button("Поделиться отчётом", systemImage: "square.and.arrow.up") { beginExport(.share) }
                    .disabled(!canDeliver(current))
                    .accessibilityIdentifier("diary.periods.share")
                if exportJob != nil {
                    ProgressView("Готовим файл…")
                }
            } header: {
                Text("Отчёт JSON")
            } footer: {
                Text("""
                Это не полный архив: только записи ухода и измерения за выбранные даты, без имён, заметок и фото. \
                В отчёте есть чувствительные данные: делитесь им только с теми, кому доверяете.
                """)
            }
        }
        .navigationTitle("Отчёт за период")
        .navigationBarTitleDisplayMode(.inline)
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
                dismiss()
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                now = .now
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

    @ViewBuilder private var periodControl: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Menu {
                periodPicker
            } label: {
                VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                    Text("Период")
                        .foregroundStyle(.primary)
                    Text(period.label)
                        .lineLimit(nil)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: AppDesign.Metrics.minimumTouch, alignment: .leading)
            }
            .menuIndicator(.visible)
            .accessibilityLabel("Период")
            .accessibilityValue(period.label)
        } else {
            periodPicker
        }
    }

    private var periodPicker: some View {
        Picker("Период", selection: $period) {
            ForEach(DiaryExportPeriod.allCases) { value in Text(value.label).tag(value) }
        }
    }

    private func canDeliver(_ current: Request?) -> Bool {
        current != nil && preview?.request == current && preview?.summary != nil
            && exportJob == nil && !showsExporter && sharedFile == nil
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
        now = .now
        guard let request, canDeliver(request) else { return }
        exportJob = ExportJob(request: request, delivery: delivery)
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
                    id: job.request.diaryID, range: job.request.range, asOf: .now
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
        now = .now
        guard current == request, job == nil || job == exportJob else { throw CancellationError() }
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
