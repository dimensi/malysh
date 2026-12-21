import CloudKit
import CoreData
import Foundation

/// Keeps WatchConnectivity independent of the diary transaction and its recovery path.
@MainActor
final class WatchPhoneSync {
    private struct Outcome: Codable {
        let rejection: WatchRejection?
    }

    private struct Stream: Codable {
        var id = UUID()
        var revision: UInt64 = 0
    }

    let store: AppStore
    private let directory: URL
    private var lastSnapshot: WatchSnapshot?
    private var sharedCommands: [UUID: Task<WatchReceipt, Error>] = [:]
    private let sharedAccess: (NSManagedObjectID, Persistence) -> DiaryAccess
    private let activePartnerTimer: (UUID, EventKind) -> Bool

    init(store: AppStore, directory: URL? = nil,
         sharedAccess: ((NSManagedObjectID, Persistence) -> DiaryAccess)? = nil,
         activePartnerTimer: @escaping (UUID, EventKind) -> Bool = { _, _ in false })
    {
        self.sharedAccess = sharedAccess ?? Self.checkSharedAccess
        self.store = store
        self.directory = directory ?? URL.applicationSupportDirectory.appending(
            path: "WatchSync",
            directoryHint: .isDirectory
        )
        self.activePartnerTimer = activePartnerTimer
    }

    func snapshot(refresh: Bool = false) throws -> WatchSnapshot {
        try snapshot(refresh: refresh, rejectedDiary: nil)
    }

    private func snapshot(refresh: Bool = false, rejectedDiary: (id: UUID, events: [CareEvent]?)?) throws
        -> WatchSnapshot
    {
        try checkReady()
        let now = Date()
        let dayStart = Calendar.current.startOfDay(for: now)
        // The entire snapshot, including all diaries, travels in one WatchConnectivity message.
        // Never report truncated totals for a diary that exceeds the remaining budget.
        var statisticsBudget = 192
        var resolving: [UUID] = []
        let diaries = try store.visibleBabies.compactMap { baby -> WatchDiary? in
            let access = try access(babyID: baby.id)
            switch access {
            case .resolving:
                resolving.append(baby.id)
                return nil
            case .unavailable:
                return nil
            case .readOnly, .readWrite:
                break
            }
            let canWrite = access == .readWrite
            let freshEvents: [CareEvent]? = if let rejectedDiary, rejectedDiary.id == baby.id {
                if let events = rejectedDiary.events {
                    mergedWithPendingPartnerEvents(events, babyID: baby.id)
                } else if let persisted = try? store.persistence.events(babyID: baby.id) {
                    mergedWithPendingPartnerEvents(persisted, babyID: baby.id)
                } else {
                    nil
                }
            } else {
                nil
            }
            let events = freshEvents ?? store.projectedEvents(babyID: baby.id)
            var diary = WatchDiary(id: baby.id, name: baby.name, canWrite: canWrite, events: events,
                                   supportsStoolDetails: true, birthDay: baby.watchBirthDay,
                                   includesBreastfeeding: store.feedingReminders.includesBreastfeeding)
            diary.usesSharedSleep = store.usesSharedSleep(in: baby.id) ? true : nil
            diary.sharedSleepGeneration = store.sharedSleepGeneration(babyID: baby.id)
            diary.sharedSleepBinding = canWrite ? store.sharedSleepBinding(babyID: baby.id) : nil
            // A new Watch start can wait for its phone snapshot before arming
            // pause. Never advertise this against an unproven existing root.
            diary.supportsSleepPauses = if canWrite, let sleep = diary.active(.sleep), store.canPauseSleep(sleep) {
                true
            } else {
                nil
            }
            let completedFeed = diary.latestCompletedFeeding(at: now)
            if store.feedingReminders.showsInterval {
                diary.feedingInterval = .init(
                    minutes: store.feedingReminders.intervalMinutes,
                    confirmedFeedID: completedFeed?.id,
                    confirmedDueAt: completedFeed.flatMap { store.feedingReminders.displayDueAt(for: $0) }
                )
            }
            var included = Set<UUID>()
            diary.events = [
                diary.latestFeeding,
                diary.lastFeeding(at: now),
                completedFeed,
                diary.active(.breast),
                diary.active(.sleep),
                diary.latestCompletedSleep,
                diary.latestDiaper,
            ]
            .compactMap(\.self)
            .filter { included.insert($0.id).inserted }
            .map { event in
                var event = event
                event.createdBy = nil
                event.lastEditedBy = nil
                event.endedBy = nil
                event.note = ""
                event.stoolDetails = nil
                return event
            }
            let pendingIDs = Set(diary.events.filter { store.isPendingPartnerEvent($0.id) }.map(\.id))
            diary.pendingEventIDs = pendingIDs.isEmpty ? nil : pendingIDs

            let entries = events.lazy.filter {
                !included.contains($0.id)
                    && ($0.start >= dayStart || ($0.kind == .sleep && ($0.end ?? now) > dayStart))
            }.prefix(statisticsBudget + 1).map(WatchDiary.StatisticsEntry.init)
            if entries.count <= statisticsBudget {
                diary.statisticsWindow = .init(start: dayStart, entries: Array(entries))
                statisticsBudget -= entries.count
            }
            return diary
        }
        let resolvingDiaryIDs = resolving.isEmpty ? nil : Set(resolving)
        let selectedID = if let id = store.selectedID,
                            resolvingDiaryIDs?.contains(id) == true || diaries.contains(where: { $0.id == id })
        {
            id
        } else {
            diaries.first?.id
        }
        if let lastSnapshot, !refresh, lastSnapshot.staleAt > .now,
           lastSnapshot.diaries == diaries, lastSnapshot.selectedID == selectedID,
           lastSnapshot.resolvingDiaryIDs == resolvingDiaryIDs,
           lastSnapshot.lastBottleVolume == store.lastBottleVolume
        {
            return lastSnapshot
        }

        // The stream is installation-local; restoring an earlier backup starts a new epoch.
        var streamDirectory = directory.appending(path: "Stream", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: streamDirectory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try streamDirectory.setResourceValues(values)
        let streamURL = streamDirectory.appending(path: "checkpoint")
        var stream = try read(Stream.self, from: streamURL) ?? Stream()
        stream.revision += 1
        let snapshot = WatchSnapshot(
            streamID: stream.id,
            revision: stream.revision,
            generatedAt: now,
            selectedID: selectedID,
            diaries: diaries,
            resolvingDiaryIDs: resolvingDiaryIDs,
            lastBottleVolume: store.lastBottleVolume
        )
        try write(stream, to: streamURL)
        lastSnapshot = snapshot
        return snapshot
    }

    /// A conflict receipt is authoritative about persisted rows, but the timer
    /// it rejects may be a pending partner event: the projected overlay event
    /// replaces a stale persisted row with the same id and appends ids without
    /// a row, so the receipt carries the ended overlay instead of restoring a
    /// running timer on the Watch.
    private func mergedWithPendingPartnerEvents(_ events: [CareEvent], babyID: UUID) -> [CareEvent] {
        let pending = store.pendingPartnerEventIDs
        guard !pending.isEmpty else { return events }
        var merged = events
        for event in store.projectedEvents(babyID: babyID) where pending.contains(event.id) {
            if let index = merged.firstIndex(where: { $0.id == event.id }) {
                merged[index] = event
            } else {
                merged.append(event)
            }
        }

        return merged
    }

    /// nil means legacy/local; an unavailable authority throws so the Watch
    /// retains the same durable command rather than writing a successful receipt.
    func receiveSharedSleep(_ operation: WatchOperation) async throws -> WatchReceipt? {
        try checkReady()
        let targetsSharedPlan = store.isSharedSleepEvent(operation.eventID, babyID: operation.babyID)
        let isSharedStart: Bool
        if operation.action == .startSleep, operation.requiresCloudConfirmation != true {
            isSharedStart = try await store.verifySharedSleepStartMode(babyID: operation.babyID)
        } else {
            isSharedStart = operation.action == .startSleep
        }
        let expectedRevision: UUID?
        let action: SharedSleepAction
        switch operation.action {
        case .startSleep where isSharedStart:
            expectedRevision = nil
            guard operation.sharedSleepGeneration != nil, operation.eventID == operation.id else {
                return try WatchReceipt(operationID: operation.id, rejection: .invalidOperation, snapshot: snapshot())
            }
            action = .start(CareEvent(id: operation.eventID, babyID: operation.babyID, kind: .sleep,
                                      start: operation.date, createdAt: operation.date))
        case let .setSleepPaused(paused, expected) where targetsSharedPlan
            || operation.requiresCloudConfirmation == true:
            expectedRevision = expected.sleepRevision
            action = paused ? .pause(operation.date) : .resume(operation.date)
        case let .finish(expected) where targetsSharedPlan || operation.requiresCloudConfirmation == true:
            expectedRevision = expected.sleepRevision
            action = .finish(operation.date)
        case let .adjustStart(date, expected) where targetsSharedPlan || operation.requiresCloudConfirmation == true:
            expectedRevision = expected.sleepRevision
            action = .adjustStart(date)
        default:
            return nil
        }
        if let inFlight = sharedCommands[operation.id] { return try await inFlight.value }
        let command = SharedSleepCommand(id: operation.id, babyID: operation.babyID, eventID: operation.eventID,
                                         expectedRevision: expectedRevision, action: action,
                                         expectedGeneration: operation.sharedSleepGeneration)
        let task = Task { @MainActor in try await self.commitSharedSleep(command, operation: operation) }
        sharedCommands[operation.id] = task
        defer { sharedCommands.removeValue(forKey: operation.id) }
        return try await task.value
    }

    private func commitSharedSleep(_ command: SharedSleepCommand, operation: WatchOperation) async throws -> WatchReceipt {
        guard let binding = operation.sharedSleepBinding else {
            return try WatchReceipt(operationID: operation.id, rejection: .invalidOperation, snapshot: snapshot())
        }
        if store.sharedSleepBinding(babyID: operation.babyID) == nil {
            try await store.refreshSharedSleep(for: operation.babyID)
        }
        guard binding == store.sharedSleepBinding(babyID: operation.babyID) else {
            return try WatchReceipt(operationID: operation.id, rejection: .diaryUnavailable, snapshot: snapshot())
        }
        let url = directory.appending(path: operation.id.uuidString)
        if let saved = try read(Outcome.self, from: url) {
            return try WatchReceipt(operationID: operation.id, rejection: saved.rejection, snapshot: snapshot())
        }
        let rejection: WatchRejection?
        switch try access(babyID: operation.babyID) {
        case .readOnly, .unavailable:
            rejection = .diaryUnavailable
        case .resolving:
            throw Retry.storeUnavailable
        case .readWrite:
            do {
                if operation.date > Date(), operation.date.timeIntervalSinceNow < 60 { throw Retry.clockSkew }
                try await store.submitSharedSleep(command)
                rejection = nil
            } catch SharedSleepError.conflict {
                rejection = .timerChanged
            } catch let error as SharedSleepError where error == .invalid || error == .capacity {
                rejection = .invalidOperation
            }
        }
        try write(Outcome(rejection: rejection), to: url)
        return try WatchReceipt(operationID: operation.id, rejection: rejection, snapshot: snapshot())
    }

    func receive(_ operation: WatchOperation) throws -> WatchReceipt {
        try checkReady()
        let url = directory.appending(path: operation.id.uuidString)
        let outcome: Outcome
        var rejectedEvents: [CareEvent]?
        if let saved = try read(Outcome.self, from: url) {
            outcome = saved
        } else {
            let author = "Malysh.watch.\(operation.id.uuidString)"
            do {
                if try !hasCommitted(author: author) {
                    rejectedEvents = try apply(operation, author: author)
                }
                outcome = Outcome(rejection: rejectedEvents == nil ? nil : .timerChanged)
            } catch let rejection as WatchRejection {
                outcome = Outcome(rejection: rejection)
            }
            // A crash before this write is recovered by the Core Data transaction author.
            // A saved outcome survives deletion, store purges and later timer transitions.
            try write(outcome, to: url)
        }
        let rejectedDiary = outcome.rejection == .timerChanged ? (operation.babyID, rejectedEvents) : nil
        return try WatchReceipt(operationID: operation.id, rejection: outcome.rejection,
                                snapshot: snapshot(rejectedDiary: rejectedDiary))
    }

    /// Returns the authoritative events only when the timer no longer matches the command.
    private func apply(_ operation: WatchOperation, author: String) throws -> [CareEvent]? {
        guard store.visibleBabies.contains(where: { $0.id == operation.babyID }) else {
            throw WatchRejection.diaryUnavailable
        }
        switch try access(babyID: operation.babyID) {
        case .readWrite:
            break
        case .readOnly, .unavailable:
            throw WatchRejection.diaryUnavailable
        case .resolving:
            throw Retry.storeUnavailable
        }
        if case .stoolDetails = operation.action {
            try applyStoolDetails(operation, author: author)
            return nil
        }
        // A partner timer may run before its CloudKit import writes a local row.
        if let kind = operation.action.startedTimerKind, activePartnerTimer(operation.babyID, kind) {
            throw WatchRejection.timerChanged
        }
        // Only the active timers and the command's target are needed here; decoding
        // the whole diary would fail the command on an unrelated corrupt payload.
        var events = try store.persistence.activeEvents(babyID: operation.babyID)
        if let target = try store.persistence.event(id: operation.eventID, babyID: operation.babyID),
           !events.contains(where: { $0.id == target.id })
        {
            events.append(target)
        }
        if operation.action.createsEvent, events.contains(where: { $0.id == operation.id }) {
            return nil
        }
        // Small clock discrepancies resolve on retry without rewriting recorded times.
        if operation.date > Date(), operation.date.timeIntervalSinceNow < 60 {
            throw Retry.clockSkew
        }
        do {
            let updates = try operation.applyingEvents(to: events)
            switch operation.action {
            case let .setSleepPaused(paused, expected):
                guard let original = events.first(where: { $0.id == operation.eventID }),
                      store.canPauseSleep(original)
                else { throw WatchRejection.timerChanged }
                try store.setSleepPaused(eventID: operation.eventID, babyID: operation.babyID,
                                         paused: paused, expectedRevision: expected.sleepRevision,
                                         at: operation.date, transactionAuthor: author, commandID: operation.id)
            case .finish where events.contains(where: { $0.id == operation.eventID && $0.sleepSession != nil }):
                try store.finish(eventID: operation.eventID, babyID: operation.babyID,
                                 at: operation.date, transactionAuthor: author)
            default:
                guard let event = updates.first else { throw WatchRejection.invalidOperation }
                try store.save(event, transactionAuthor: author, chosenAt: operation.volumeChosenAt ?? operation.date)
            }
        } catch WatchRejection.timerChanged {
            // The rejected receipt still carries fresh full events for the Watch snapshot.
            return try store.persistence.events(babyID: operation.babyID)
        }
        return nil
    }

    private func applyStoolDetails(_ operation: WatchOperation, author: String) throws {
        guard !store.isPendingPartnerEvent(operation.eventID),
              let original = try store.persistence.event(id: operation.eventID, babyID: operation.babyID)
        else { throw WatchRejection.diaperChanged }

        let edited = try operation.applying(to: [original])
        do {
            try store.save(edited, transactionAuthor: author, replacing: original)
        } catch ChildProfileError.conflict {
            throw WatchRejection.diaperChanged
        }
    }

    private func hasCommitted(author: String) throws -> Bool {
        let context = store.persistence.container.viewContext
        guard let entity = NSPersistentHistoryTransaction.entityDescription(with: context) else {
            throw Retry.storeUnavailable
        }
        let fetch = NSFetchRequest<NSFetchRequestResult>()
        fetch.entity = entity
        fetch.predicate = NSPredicate(format: "author == %@ OR author BEGINSWITH %@", author, author + ".partnerPush.")
        fetch.fetchLimit = 1
        let request = NSPersistentHistoryChangeRequest.fetchHistory(withFetch: fetch)
        request.resultType = .transactionsOnly
        let result = try context.execute(request) as? NSPersistentHistoryResult
        guard let transactions = result?.result as? [NSPersistentHistoryTransaction] else {
            throw Retry.storeUnavailable
        }
        return !transactions.isEmpty
    }

    enum DiaryAccess {
        case unavailable, resolving, readOnly, readWrite
    }

    private func access(babyID: UUID) throws -> DiaryAccess {
        let persistence = store.persistence
        guard let record = try persistence.babyObject(id: babyID),
              let persistentStore = record.objectID.persistentStore else { return .unavailable }
        if persistentStore == persistence.privateStore {
            return .readWrite
        }
        guard persistentStore == persistence.sharedStore else { return .unavailable }
        return sharedAccess(record.objectID, persistence)
    }

    static func checkSharedAccess(_ objectID: NSManagedObjectID, persistence: Persistence) -> DiaryAccess {
        // The cached shared SQLite can also be open without CloudKit mirroring.
        guard persistence.cloudEnabled else {
            return persistence.cloudStartupError == nil ? .unavailable : .resolving
        }
        let container = persistence.container
        let participant = (try? container.fetchShares(matching: [objectID]))?[objectID]?.currentUserParticipant
        if let access = participantAccess(status: participant?.acceptanceStatus, permission: participant?.permission) {
            return access
        }
        // The per-record API can verify a write even if CKShare lacks the current participant.
        // For a local-only or temporary record, Core Data's result can't establish CloudKit permission.
        guard !objectID.isTemporaryID, let storeURL = objectID.persistentStore?.url,
              container.persistentStoreDescriptions.contains(where: {
                  $0.url == storeURL && $0.cloudKitContainerOptions?.databaseScope == .shared
              }),
              container.canUpdateRecord(forManagedObjectWith: objectID)
        else { return .resolving }
        return .readWrite
    }

    static func participantAccess(
        status: CKShare.ParticipantAcceptanceStatus?,
        permission: CKShare.ParticipantPermission?
    ) -> DiaryAccess? {
        if status == .removed || permission == CKShare.ParticipantPermission.none {
            return .unavailable
        }
        guard status == .accepted else { return nil }
        switch permission {
        case .readOnly: return .readOnly
        case .readWrite: return .readWrite
        default: return nil
        }
    }

    private func checkReady() throws {
        guard store.ready, store.persistence.isLoaded, !store.diaryRemovalInProgress,
              !store.cloudSwitchInProgress
        else {
            throw Retry.storeUnavailable
        }
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T? {
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(
            to: url,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    private enum Retry: Error { case storeUnavailable, clockSkew }
}

private extension Baby {
    var watchBirthDay: CivilDay? {
        guard birthDateConfirmed else { return nil }
        let timeZone = birthTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? .current

        return birthDay ?? CivilDay(date: birthDate, timeZone: timeZone)
    }
}
