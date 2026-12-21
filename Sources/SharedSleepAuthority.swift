import Foundation

struct SharedSleepSnapshot: Codable, Equatable, Sendable {
    var babyID: UUID
    var generation: Int
    var activeSessionID: UUID?
    var enabled: Bool
    var latestSessionID: UUID?
    var lastChangedSessionID: UUID?
    var latestReceiptID: UUID?
}

struct SharedSleepSession: Codable, Equatable, Sendable {
    var id: UUID
    var revision: UUID
    var events: [CareEvent]
    var previousSessionID: UUID?
}

struct SharedSleepReceipt: Codable, Equatable, Sendable {
    let id: UUID
    let babyID: UUID
    let eventID: UUID
    let sessionID: UUID?
    let expectedRevision: UUID?
    let expectedGeneration: Int?
    let operation: String
    let date: Date?
    let generation: Int
    var previousReceiptID: UUID?

    init(command: SharedSleepCommand, generation: Int) {
        id = command.id
        babyID = command.babyID
        eventID = command.eventID
        sessionID = command.sessionID
        expectedRevision = command.expectedRevision
        expectedGeneration = command.expectedGeneration
        self.generation = generation
        switch command.action {
        case let .start(event): (operation, date) = ("start", event.start)
        case let .pause(value): (operation, date) = ("pause", value)
        case let .resume(value): (operation, date) = ("resume", value)
        case let .finish(value): (operation, date) = ("finish", value)
        case let .adjustStart(value): (operation, date) = ("adjustStart", value)
        case .edit: (operation, date) = ("edit", nil)
        case .remove: (operation, date) = ("remove", nil)
        }
    }

    func matches(_ command: SharedSleepCommand) -> Bool {
        var identity = self
        identity.previousReceiptID = nil
        return identity == SharedSleepReceipt(command: command, generation: generation)
    }
}

enum SharedSleepAction: Codable, Equatable, Sendable {
    case start(CareEvent)
    case pause(Date)
    case resume(Date)
    case finish(Date)
    case adjustStart(Date)
    case edit(CareEvent)
    case remove
}

struct SharedSleepCommand: Codable, Equatable, Sendable {
    let id: UUID
    let babyID: UUID
    let eventID: UUID
    let expectedRevision: UUID?
    let action: SharedSleepAction
    var author: EventAuthor?
    /// For finished child events, this is the address of the canonical session.
    var sessionID: UUID?
    var expectedGeneration: Int?
}

enum SharedSleepError: LocalizedError, Equatable, Sendable {
    case unavailable, invalid, conflict, capacity

    var errorDescription: String? {
        switch self {
        case .unavailable: "Общий сон пока недоступен. Проверьте подключение к iCloud."
        case .invalid: "Это действие недоступно для выбранного сна."
        case .conflict: "Другой участник изменил запись. Проверьте обновлённый дневник."
        case .capacity: "Слишком много изменений в этой записи. Завершите текущий сон."
        }
    }
}

protocol SharedSleepTransport: Sendable {
    func readHead() async throws -> SharedSleepSnapshot?
    func readSession(id: UUID) async throws -> SharedSleepSession?
    func readReceipt(id: UUID) async throws -> SharedSleepReceipt?
    func compareAndSwap(expected: SharedSleepSnapshot?, next: SharedSleepSnapshot,
                        session: SharedSleepSession?, receipt: SharedSleepReceipt?) async throws -> Bool
}

/// The head is the serialization point; every change (even an edit of an old
/// interval) advances its generation atomically with the session and receipt.
/// None of these projections are inserted in a mirrored Core Data store.
struct SharedSleepAuthority: Sendable {
    let transport: any SharedSleepTransport
    // CKRecord transport payload is bounded. Keep room for minute-scale pauses
    // and for finishing to expand compact intervals into ordinary CareEvents.
    private static let sessionByteLimit = 256_000

    func enable(for babyID: UUID) async throws {
        for _ in 0..<4 {
            if let head = try await transport.readHead() {
                guard head.babyID == babyID, head.enabled else { throw SharedSleepError.conflict }
                return
            }
            let initial = SharedSleepSnapshot(babyID: babyID, generation: 0, activeSessionID: nil,
                                              enabled: true, latestSessionID: nil)
            if try await transport.compareAndSwap(expected: nil, next: initial, session: nil, receipt: nil) {
                return
            }
        }
        throw SharedSleepError.unavailable
    }

    func submit(_ command: SharedSleepCommand, now: Date = Date()) async throws -> SharedSleepReceipt {
        for _ in 0..<8 {
            if let committed = try await transport.readReceipt(id: command.id) {
                guard committed.matches(command) else { throw SharedSleepError.conflict }
                return committed
            }
            guard let head = try await transport.readHead(), head.enabled,
                  head.babyID == command.babyID, head.generation >= 0, head.generation < Int.max else {
                throw SharedSleepError.unavailable
            }
            let address = command.sessionID ?? command.eventID
            let existing = try await transport.readSession(id: address)
            let (next, session): (SharedSleepSnapshot, SharedSleepSession)
            do {
                (next, session) = try Self.reduce(command, head: head, existing: existing, now: now)
            } catch let error as SharedSleepError where error == .conflict || error == .invalid {
                // A concurrent commit may have appeared between our receipt,
                // head and session fetches. Do not misreport its replay.
                if try await transport.readHead() != head { continue }
                if let committed = try await transport.readReceipt(id: command.id) {
                    guard committed.matches(command) else { throw SharedSleepError.conflict }
                    return committed
                }
                throw error
            }
            var receipt = SharedSleepReceipt(command: command, generation: next.generation)
            receipt.previousReceiptID = head.latestReceiptID
            if try await transport.compareAndSwap(expected: head, next: next, session: session, receipt: receipt) {
                return receipt
            }
        }
        throw SharedSleepError.unavailable
    }

    /// A head read before and after pageless addressed traversal prevents
    /// projecting a mixture of generations. All parent links are immutable.
    func confirmedDiary(babyID: UUID) async throws -> (SharedSleepSnapshot?, [SharedSleepSession]) {
        for _ in 0..<3 {
            guard let head = try await transport.readHead() else { return (nil, []) }
            guard head.babyID == babyID, head.enabled else { throw SharedSleepError.invalid }
            var id = head.latestSessionID
            var seen = Set<UUID>()
            var sessions: [SharedSleepSession] = []
            while let address = id {
                guard seen.insert(address).inserted, let session = try await transport.readSession(id: address),
                      session.id == address, session.events.allSatisfy({ $0.babyID == babyID && $0.kind == .sleep })
                else { throw SharedSleepError.unavailable }
                sessions.append(session)
                id = session.previousSessionID
            }
            let active = sessions.flatMap(\.events).filter { $0.end == nil }
            if try await transport.readHead() != head { continue }
            guard active.map(\.id) == (head.activeSessionID.map({ [$0] }) ?? []) else { throw SharedSleepError.invalid }
            return (head, sessions)
        }
        throw SharedSleepError.unavailable
    }

    func changes(babyID: UUID, since previous: SharedSleepSnapshot?,
                 sessions: [SharedSleepSession]) async throws -> (SharedSleepSnapshot?, [SharedSleepSession]) {
        guard let latest = try await transport.readHead() else { return (nil, []) }
        guard latest.babyID == babyID, latest.enabled, latest.generation >= 0 else {
            throw SharedSleepError.invalid
        }
        if latest == previous { return (latest, sessions) }
        if let previous, latest.generation > previous.generation {
            var touched = Set<UUID>()
            var cursor = latest.latestReceiptID
            var generation = latest.generation
            while generation > previous.generation {
                guard let id = cursor, let receipt = try await transport.readReceipt(id: id),
                      receipt.babyID == babyID, receipt.generation == generation else {
                    // Older development fixture has no receipt chain.
                    return try await confirmedDiary(babyID: babyID)
                }
                touched.insert(receipt.sessionID ?? receipt.eventID)
                cursor = receipt.previousReceiptID
                generation -= 1
            }
            guard cursor == previous.latestReceiptID else { return try await confirmedDiary(babyID: babyID) }
            var next = sessions.filter { !touched.contains($0.id) }
            for id in touched {
                guard let changed = try await transport.readSession(id: id), changed.id == id,
                      changed.events.allSatisfy({ $0.babyID == babyID && $0.kind == .sleep })
                else { throw SharedSleepError.unavailable }
                next.append(changed)
            }
            if try await transport.readHead() == latest {
                let active = next.flatMap(\.events).filter { $0.end == nil }
                guard active.map(\.id) == (latest.activeSessionID.map { [$0] } ?? []) else {
                    throw SharedSleepError.invalid
                }
                return (latest, next)
            }
        }
        return try await confirmedDiary(babyID: babyID)
    }

    private static func reduce(_ command: SharedSleepCommand, head: SharedSleepSnapshot,
                               existing: SharedSleepSession?, now: Date) throws
        -> (SharedSleepSnapshot, SharedSleepSession)
    {
        var next = head
        next.generation += 1
        let session: SharedSleepSession
        switch command.action {
        case let .start(requested):
            guard head.activeSessionID == nil, existing == nil, command.expectedRevision == nil,
                  command.sessionID == nil, command.expectedGeneration == head.generation,
                  requested.id == command.eventID,
                  requested.babyID == command.babyID, requested.kind == .sleep, requested.end == nil,
                  requested.start <= now else { throw SharedSleepError.conflict }
            var root = requested
            root.sleepPauseLocalOnly = nil
            root.sleepSessionID = nil
            root.sleepSession = ActiveSleepSession(closed: [], currentStart: root.start, currentID: root.id,
                                                   pauseStartedAt: nil, revision: command.id)
            root.createdBy = command.author
            root.lastEditedBy = nil
            root.endedBy = nil
            do { try root.validate(now: now) } catch { throw SharedSleepError.invalid }
            session = .init(id: root.id, revision: command.id, events: [root],
                            previousSessionID: head.latestSessionID)
            next.activeSessionID = root.id
            next.latestSessionID = root.id
        default:
            let address = command.sessionID ?? command.eventID
            guard var current = existing, current.id == address, current.revision == command.expectedRevision,
                  let index = current.events.firstIndex(where: { $0.id == command.eventID })
            else { throw SharedSleepError.conflict }
            var event = current.events[index]
            guard event.babyID == command.babyID, event.kind == .sleep else { throw SharedSleepError.invalid }
            switch command.action {
            case let .pause(date), let .resume(date):
                guard head.activeSessionID == address, date <= now, event.end == nil else {
                    throw SharedSleepError.conflict
                }
                let paused: Bool = if case .pause = command.action { true } else { false }
                guard event.setSleepPaused(paused, at: date, expectedRevision: command.expectedRevision,
                                           newRevision: command.id)
                else { throw SharedSleepError.conflict }
                event.lastEditedBy = command.author
                current.events[index] = event
            case let .finish(date):
                guard head.activeSessionID == address, date <= now, event.end == nil,
                      let intervals = event.finishingSleep(at: date)
                else { throw SharedSleepError.conflict }
                current.events = intervals.map {
                    var child = $0
                    child.endedBy = command.author
                    child.lastEditedBy = command.author
                    return child
                }
                next.activeSessionID = nil
            case let .adjustStart(date):
                guard head.activeSessionID == address, event.end == nil else { throw SharedSleepError.conflict }
                do { event = try event.adjustingActiveStart(to: date, now: now, sleepRevision: command.id) }
                catch { throw SharedSleepError.invalid }
                event.lastEditedBy = command.author
                event.modifiedAt = now
                current.events[index] = event
            case let .edit(edited):
                guard event.end != nil, edited.end != nil, event.id == edited.id, event.babyID == edited.babyID,
                      edited.kind == .sleep, edited.start < (edited.end ?? edited.start) else {
                    throw SharedSleepError.invalid
                }
                var edit = event
                edit.start = edited.start
                edit.end = edited.end
                edit.note = edited.note
                edit.modifiedAt = now
                edit.lastEditedBy = command.author
                do { try edit.validate(now: now) } catch { throw SharedSleepError.invalid }
                // A history edit may change a sleep interval, but may not
                // overlap another interval inside the same grouped session.
                guard !current.events.contains(where: {
                    $0.id != edit.id && $0.start < (edit.end ?? edit.start) && edit.start < ($0.end ?? $0.start)
                }) else { throw SharedSleepError.invalid }
                current.events[index] = edit
                current.events.sort { $0.start < $1.start }
            case .remove:
                if event.end == nil {
                    guard head.activeSessionID == address else { throw SharedSleepError.conflict }
                    next.activeSessionID = nil
                }
                current.events.remove(at: index)
            case .start:
                throw SharedSleepError.invalid
            }
            current.revision = command.id
            session = current
        }
        next.lastChangedSessionID = session.id
        next.latestReceiptID = command.id
        let encoder = JSONEncoder()
        guard try encoder.encode(session).count <= sessionByteLimit else { throw SharedSleepError.capacity }
        // Validate the projected terminal payload in advance. A large active
        // payload must never become impossible to finish solely due to size.
        if let root = session.events.first, root.end == nil {
            let last = max(now, root.start).addingTimeInterval(1)
            guard let preview = root.finishingSleep(at: last) else { throw SharedSleepError.invalid }
            var projected = session
            projected.events = preview.map {
                var child = $0
                child.lastEditedBy = command.author
                child.endedBy = command.author
                return child
            }
            guard try encoder.encode(projected).count <= sessionByteLimit * 3 / 4 else {
                throw SharedSleepError.capacity
            }
        }
        return (next, session)
    }
}
