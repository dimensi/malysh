import Foundation

struct WatchLocalState: Codable, Equatable, Sendable {
    private enum RejectionSource: Codable, Equatable, Sendable {
        case snapshot(UUID)
        case receipt
    }

    private(set) var snapshot: WatchSnapshot?
    private var retiredStreams: Set<UUID> = []
    private(set) var pending: [WatchOperation] = []
    private(set) var preferredDiaryID: UUID?
    private(set) var rejection: WatchRejection?
    private var rejectionSource: RejectionSource?
    private(set) var lastBottleVolume: LastBottleVolume?

    static var fileURL: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "MalyshAppGroup") as? String else {
            return nil
        }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("WatchDiary.json")
    }

    var selectedID: UUID? {
        guard let snapshot else { return nil }
        let candidates = [preferredDiaryID, snapshot.selectedID, snapshot.diaries.first?.id]
        return candidates.compactMap(\.self).first { id in
            snapshot.resolvingDiaryIDs?.contains(id) == true || snapshot.diaries.contains { $0.id == id }
        }
    }

    var isResolvingSelectedDiary: Bool {
        guard let selectedID else { return false }
        return snapshot?.resolvingDiaryIDs?.contains(selectedID) == true
    }

    var selectedDiary: WatchDiary? {
        diaries.first { $0.id == selectedID }
    }

    var diaries: [WatchDiary] {
        guard let snapshot else { return [] }
        return snapshot.diaries.map { confirmed in
            var diary = confirmed
            guard diary.canWrite else { return diary }
            let now = Date()
            for operation in pending where operation.babyID == diary.id {
                if operation.requiresCloudConfirmation == true { continue }
                if operation.action.createsEvent,
                   diary.events.contains(where: { $0.id == operation.eventID })
                   || diary.statisticsWindow?.entries.contains(where: { $0.id == operation.eventID }) == true
                {
                    continue
                }
                if case .stoolDetails = operation.action, diary.isPendingPartnerEvent(operation.eventID) {
                    continue
                }
                if let updated = try? operation.applyingEvents(to: diary.events, now: max(now, operation.date)) {
                    let replaced = Set(updated.map(\.id)).union([operation.eventID])
                    diary.events.removeAll { replaced.contains($0.id) }
                    diary.events.append(contentsOf: updated)
                }
            }
            return diary
        }
    }

    static func read(from url: URL) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Self()
        }
    }

    func write(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    mutating func select(_ id: UUID) {
        guard snapshot?.diaries.contains(where: { $0.id == id }) == true else { return }
        preferredDiaryID = id
    }

    func isAwaitingSleepConfirmation(babyID: UUID, eventID: UUID? = nil) -> Bool {
        pending.contains {
            $0.babyID == babyID && $0.requiresCloudConfirmation == true
                && (eventID == nil || $0.eventID == eventID)
        }
    }

    mutating func enqueue(_ operation: WatchOperation) throws {
        var operation = operation
        guard let diary = diaries.first(where: { $0.id == operation.babyID }), diary.canWrite else {
            throw WatchRejection.diaryUnavailable
        }
        if operation.sleepRequiresConfirmation(in: diary) {
            guard !isAwaitingSleepConfirmation(babyID: diary.id) else { throw WatchRejection.timerChanged }
            guard let binding = diary.sharedSleepBinding else { throw WatchRejection.invalidOperation }
            operation.requiresCloudConfirmation = true
            operation.sharedSleepBinding = binding
            if operation.action == .startSleep {
                guard let generation = diary.sharedSleepGeneration else { throw WatchRejection.invalidOperation }
                operation.sharedSleepGeneration = generation
            }
        }
        if case .stoolDetails = operation.action {
            guard diary.supportsStoolDetails == true else { throw WatchRejection.invalidOperation }
            guard !diary.isPendingPartnerEvent(operation.eventID) else { throw WatchRejection.diaperChanged }
            if let event = diary.events.first(where: { $0.id == operation.eventID }) {
                _ = try operation.applying(to: [event])
            } else if let entry = diary.statisticsWindow?.entries.first(where: { $0.id == operation.eventID }) {
                _ = try operation.applying(to: [entry.event(babyID: diary.id)])
            } else {
                // The Watch snapshot is not a complete diary. Only the phone can
                // distinguish an omitted row from a deleted one.
                try operation.validateStoolDetailsCommand()
            }
        } else {
            if case .setSleepPaused = operation.action {
                guard diary.supportsSleepPauses == true,
                      operation.requiresCloudConfirmation == true || !diary.isPendingPartnerEvent(operation.eventID)
                else { throw WatchRejection.invalidOperation }
            }
            _ = try operation.applyingEvents(to: diary.events)
        }
        pending.append(operation)
        acknowledgeRejection()
    }

    mutating func acknowledgeRejection() {
        rejection = nil
        rejectionSource = nil
    }

    /// Returns the remembered choice so a queued Watch command can carry the same stamp.
    @discardableResult
    mutating func rememberBottleVolume(_ volumeML: Int, now: Date = Date()) -> LastBottleVolume {
        let choice = LastBottleVolume.local(volumeML: volumeML, now: now, replacing: lastBottleVolume)
        lastBottleVolume = choice

        return choice
    }

    mutating func receive(_ snapshot: WatchSnapshot) {
        guard !retiredStreams.contains(snapshot.streamID) else { return }
        if let current = self.snapshot {
            if current.streamID == snapshot.streamID {
                guard snapshot.revision > current.revision else { return }
            } else {
                retiredStreams.insert(current.streamID)
            }
        }
        clearRecoveredAccessNotice(with: snapshot)
        if let diaryID = preferredDiaryID ?? selectedID,
           snapshot.resolvingDiaryIDs?.contains(diaryID) != true,
           !snapshot.diaries.contains(where: { $0.id == diaryID })
        {
            preferredDiaryID = nil
            if rejectionSource != .receipt {
                rejection = .diaryUnavailable
                rejectionSource = .snapshot(diaryID)
            }
        }
        if let volume = snapshot.lastBottleVolume {
            // Saves on both devices after a clock correction can share a stamp; the phone's
            // choice wins that tie so both converge on one volume.
            lastBottleVolume = volume.updatedAt == lastBottleVolume?.updatedAt
                ? volume : .newest(volume, lastBottleVolume)
        }
        self.snapshot = snapshot
    }

    private mutating func clearRecoveredAccessNotice(with snapshot: WatchSnapshot) {
        guard rejection == .diaryUnavailable else { return }
        let recoveryID: UUID? = switch rejectionSource {
        case let .snapshot(id): id
        case .receipt: nil
        case nil:
            // Older state files have no source. A pending operation identifies the
            // missing diary whose access can be restored.
            pending.first.map(\.babyID).flatMap { id in
                self.snapshot?.diaries.contains(where: { $0.id == id }) == false ? id : nil
            }
        }
        if let recoveryID, snapshot.diaries.contains(where: { $0.id == recoveryID && $0.canWrite }) {
            acknowledgeRejection()
        }
    }

    mutating func receive(_ receipt: WatchReceipt) {
        // Only a context or a fresh snapshot reply can establish a replacement phone stream.
        guard snapshot?.streamID == receipt.snapshot.streamID else { return }
        receive(receipt.snapshot)
        guard pending.first?.id == receipt.operationID else { return }
        pending.removeFirst()
        if let rejection = receipt.rejection {
            self.rejection = rejection
            rejectionSource = .receipt
        }
    }
}
