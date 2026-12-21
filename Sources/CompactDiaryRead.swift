@preconcurrency import CoreData
import os

extension Persistence {
    func previewCompactDiary(id: UUID, range: DiaryExportRange, asOf: Date) async throws -> DiaryExportSummary {
        try await withCompactDiary(id: id, range: range, asOf: asOf, includeBody: false) { $0.summary }
    }

    func exportCompactDiary(id: UUID, range: DiaryExportRange, asOf: Date,
                            expectedRecordURI: URL? = nil) async throws -> CompactDiaryExport
    {
        try await withCompactDiary(
            id: id, range: range, asOf: asOf, expectedRecordURI: expectedRecordURI, includeBody: true
        ) { read in
            try CompactDiaryBody(range: range, asOf: asOf, events: read.events, measurements: read.measurements)
                .encoded()
        }
    }

    private func withCompactDiary<Result: Sendable>(
        id: UUID, range: DiaryExportRange, asOf: Date, expectedRecordURI: URL? = nil, includeBody: Bool,
        transform: @escaping @Sendable (CompactDiaryRead) throws -> Result
    ) async throws -> Result {
        guard isLoaded else { throw Failure.notLoaded }
        try Task.checkCancellation()
        let generation = generation
        let sharedSleepAccessRevision = sharedSleepAccessRevision
        let sharedSleep = confirmedSharedSleepEvents(babyID: id).filter { $0.babyID == id && $0.kind == .sleep }
        let context = container.newBackgroundContext()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let result = try await withTaskCancellationHandler {
            try await context.perform {
                defer { context.reset() }
                let read = try CompactDiaryRead(
                    id: id, range: range, asOf: asOf, expectedRecordURI: expectedRecordURI,
                    context: context, cancelled: cancelled, includeBody: includeBody, sharedSleep: sharedSleep
                )
                return try transform(read)
            }
        } onCancel: {
            // The Core Data queue is not executing in the submitting Swift task.
            cancelled.withLock { $0 = true }
        }
        try Task.checkCancellation()
        guard isLoaded, self.generation == generation, self.sharedSleepAccessRevision == sharedSleepAccessRevision
        else { throw Failure.diaryChanged }

        return result
    }
}

private struct CompactDiaryRead: Sendable {
    let summary: DiaryExportSummary
    let events: [CompactDiaryBody.Event]
    let measurements: [CompactDiaryBody.Measurement]

    init(id: UUID, range: DiaryExportRange, asOf: Date, expectedRecordURI: URL?, context: NSManagedObjectContext,
         cancelled: OSAllocatedUnfairLock<Bool>, includeBody: Bool, sharedSleep: [CareEvent]) throws
    {
        func checkCancellation() throws {
            if cancelled.withLock({ $0 }) {
                throw CancellationError()
            }
        }
        try checkCancellation()
        try context.setQueryGenerationFrom(.current)
        let roots = NSFetchRequest<NSManagedObjectID>(entityName: "BabyRecord")
        roots.predicate = NSPredicate(format: "id == %@", id as NSUUID)
        roots.resultType = .managedObjectIDResultType
        roots.fetchLimit = 2
        let matches = try context.fetch(roots)
        guard !matches.isEmpty else { throw Persistence.Failure.missingBaby }
        guard matches.count == 1, let root = matches.first, let store = root.persistentStore else {
            throw Persistence.Failure.diaryChanged
        }
        if let expectedRecordURI, root.uriRepresentation() != expectedRecordURI {
            throw Persistence.Failure.diaryChanged
        }

        var eventCount = 0
        var measurementCount = 0
        var events: [CompactDiaryBody.Event] = []
        var measurements: [CompactDiaryBody.Measurement] = []
        if asOf >= range.start {
            // Older clients update `start` with the payload, but not V6 `kind` / `endAt`.
            // A historical start may still overlap, so the payload decides the lower bound.
            let eventPredicate = NSPredicate(
                format: "babyID == %@ AND (start == nil OR (start < %@ AND start <= %@))",
                id as NSUUID, range.endExclusive as NSDate, asOf as NSDate
            )
            let decoder = JSONDecoder()
            let eventRequest = Self.request("EventRecord", store: store, predicate: eventPredicate, dateKey: "start")
            let overriddenIDs = Set(sharedSleep.map(\.id))
            func project(_ event: CareEvent) {
                let exported = CompactDiaryBody.Event.projection(event, range: range, asOf: asOf)
                eventCount += exported.count
                if includeBody {
                    events.append(contentsOf: exported)
                }
            }

            try Self.readPages(context, request: eventRequest, checkCancellation: checkCancellation) { payload in
                let event = try decoder.decode(CareEvent.self, from: payload)
                guard event.babyID == id else { throw CocoaError(.coderReadCorrupt) }
                guard !overriddenIDs.contains(event.id) else { return }
                project(event)
            }
            for event in sharedSleep {
                try checkCancellation()
                project(event)
            }

            let measurementPredicate = NSPredicate(
                format: "babyID == %@ AND (measuredAt == nil OR (measuredAt >= %@ AND measuredAt < %@ AND measuredAt <= %@))",
                id as NSUUID, range.start as NSDate, range.endExclusive as NSDate, asOf as NSDate
            )
            let measurementRequest = Self.request(
                "MeasurementRecord", store: store, predicate: measurementPredicate, dateKey: "measuredAt"
            )
            try Self.readPages(context, request: measurementRequest, checkCancellation: checkCancellation) { payload in
                let measurement = try decoder.decode(ChildMeasurement.self, from: payload)
                guard measurement.babyID == id else { throw CocoaError(.coderReadCorrupt) }
                guard range.contains(measurement.measuredAt, asOf: asOf) else { return }
                measurementCount += 1
                if includeBody {
                    measurements.append(CompactDiaryBody.Measurement(measurement))
                }
            }
        }
        try checkCancellation()
        summary = DiaryExportSummary(eventCount: eventCount, measurementCount: measurementCount)
        // A later interval of an active sleep can follow another event in the same page.
        self.events = events.enumerated().sorted { left, right in
            left.element.start == right.element.start ? left.offset < right.offset
                : left.element.start < right.element.start
        }.map(\.element)
        self.measurements = measurements
    }

    private static func request(_ entity: String, store: NSPersistentStore, predicate: NSPredicate,
                                dateKey: String) -> NSFetchRequest<NSDictionary>
    {
        let request = NSFetchRequest<NSDictionary>(entityName: entity)
        request.affectedStores = [store]
        request.predicate = predicate
        request.sortDescriptors = [
            NSSortDescriptor(key: dateKey, ascending: true),
            NSSortDescriptor(key: "id", ascending: true),
        ]
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["payload"]
        request.fetchLimit = 128
        return request
    }

    private static func readPages(
        _ context: NSManagedObjectContext, request: NSFetchRequest<NSDictionary>,
        checkCancellation: () throws -> Void, process: (Data) throws -> Void
    ) throws {
        while true {
            try checkCancellation()
            let count = try autoreleasepool {
                let page = try context.fetch(request)
                for row in page {
                    try checkCancellation()
                    guard let payload = row["payload"] as? Data else { throw CocoaError(.coderReadCorrupt) }
                    try process(payload)
                }
                return page.count
            }
            if count < request.fetchLimit {
                return
            }
            request.fetchOffset += count
        }
    }
}
