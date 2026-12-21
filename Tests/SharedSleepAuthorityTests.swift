import XCTest

@testable import Malysh

private actor SharedSleepTestCAS: SharedSleepTransport {
    var head: SharedSleepSnapshot?
    var sessions = [UUID: SharedSleepSession]()
    var receipts = [UUID: SharedSleepReceipt]()
    var dropNextAcknowledgement = false

    enum SimulatedFailure: Error { case lostAcknowledgement }

    func readHead() async throws -> SharedSleepSnapshot? { head }
    func readSession(id: UUID) async throws -> SharedSleepSession? { sessions[id] }
    func readReceipt(id: UUID) async throws -> SharedSleepReceipt? { receipts[id] }
    func setLostAcknowledgement() { dropNextAcknowledgement = true }

    func compareAndSwap(expected: SharedSleepSnapshot?, next: SharedSleepSnapshot,
                        session: SharedSleepSession?, receipt: SharedSleepReceipt?) async throws -> Bool {
        guard head == expected else { return false }
        if let receipt, receipts[receipt.id] != nil { return false }
        head = next
        if let session { sessions[session.id] = session }
        if let receipt { receipts[receipt.id] = receipt }
        if dropNextAcknowledgement {
            dropNextAcknowledgement = false
            throw SimulatedFailure.lostAcknowledgement
        }
        return true
    }
}

private func attempt(_ authority: SharedSleepAuthority, _ cmd: SharedSleepCommand, now: Date) async throws -> Bool {
    do { _ = try await authority.submit(cmd, now: now); return true }
    catch SharedSleepError.conflict { return false }
}
final class SharedSleepAuthorityTests: XCTestCase, @unchecked Sendable {
    func testParentsRaceAndReconcileAfterLostReceipts() async throws {
        let backend = SharedSleepTestCAS()
        let parentA = SharedSleepAuthority(transport: backend), parentB = SharedSleepAuthority(transport: backend)
        let child = UUID(), time = Date(timeIntervalSinceReferenceDate: 813_000_000)
        func at(_ minutes: Int) -> Date { time.addingTimeInterval(Double(minutes * 60)) }
        let now = at(200)
        try await parentA.enable(for: child)
        let root1 = CareEvent(babyID: child,kind: .sleep, start: time, createdAt: time)
        let root2 = CareEvent(babyID: child,kind: .sleep, start: time, createdAt: time)
        func command(_ action: SharedSleepAction, event: UUID, rev: UUID? = nil, session: UUID? = nil,
                     generation: Int? = nil) -> SharedSleepCommand {
            var c = SharedSleepCommand(id:UUID(), babyID: child, eventID: event, expectedRevision: rev, action: action, sessionID: session)
            c.expectedGeneration = generation
            return c
        }
        let start1 = command(.start(root1), event: root1.id, generation: 0)
        let start2 = command(.start(root2), event: root2.id, generation: 0)
        async let startedA = attempt(parentA, start1, now: now)
        async let startedB = attempt(parentB, start2, now: now)
        let (okA, okB) = try await (startedA, startedB)
        XCTAssertTrue(okA != okB,"only one start from same idle generation")
        let winningStart = okA ? start1 : start2
        let event = winningStart.eventID
        let pause = command(.pause(at(60)), event: event, rev: winningStart.id)
        await backend.setLostAcknowledgement()
        do { _ = try await parentB.submit(pause, now: now); XCTFail("expected lost acknowledgement") }
        catch SharedSleepTestCAS.SimulatedFailure.lostAcknowledgement {}
        let pauseReceipt = try await parentB.submit(pause, now: now)
        XCTAssertTrue(pauseReceipt.id == pause.id && pauseReceipt.generation == 2,"replay same accepted command")
        let pausedCheckpoint = try await parentA.confirmedDiary(babyID: child)
        let paused = try XCTUnwrap(pausedCheckpoint.1.first?.events.first)
        XCTAssertTrue(paused.isSleepPaused && paused.sleepElapsed(at:at(72)) == 3600,"partner sees canonical paused state")
        let resume = command(.resume(at(72)), event: event, rev: pause.id)
        _ = try await parentA.submit(resume, now: now)
        let pauseTwo = command(.pause(at(126)), event: event, rev: resume.id)
        _ = try await parentB.submit(pauseTwo, now: now)
        let resumeTwo = command(.resume(at(135)), event: event, rev: pauseTwo.id)
        _ = try await parentA.submit(resumeTwo, now: now)
        let finishA = command(.finish(at(160)), event: event, rev: resumeTwo.id)
        let finishB = command(.finish(at(161)), event: event, rev: resumeTwo.id)
        async let finishedA = attempt(parentA, finishA, now: now)
        async let finishedB = attempt(parentB, finishB, now: now)
        let (closedA, closedB) = try await (finishedA, finishedB)
        XCTAssertTrue(closedA != closedB,"only one finalization from same revision")
        let winningFinish = closedA ? finishA : finishB
        let finalState = try await parentB.confirmedDiary(babyID:child)
        let intervals = try XCTUnwrap(finalState.1.first?.events)
        let caughtUp = try await parentA.changes(babyID: child, since: pausedCheckpoint.0, sessions: pausedCheckpoint.1)
        XCTAssertEqual(caughtUp.0, finalState.0)
        XCTAssertEqual(caughtUp.1, finalState.1)
        XCTAssertTrue(finalState.0?.activeSessionID == nil,"active lane cleared only when receipt committed")
        XCTAssertTrue(intervals.count == 3 && Set(intervals.map(\.id)).count == 3,"one terminal set and no duplicate interval")
        XCTAssertTrue(intervals.allSatisfy { $0.sleepSessionID == event },"three intervals belong to one session")
        XCTAssertTrue(Set(intervals.map(\.id)) == Set([event,resume.id,resumeTwo.id]),"interval projection has persistent command-derived identity")
        XCTAssertTrue(intervals.reduce(0) { $0 + $1.elapsed(now:now) } == Double((closedA ? 139 : 140) * 60),"correct total without 21 minutes of pauses")
        let replayed = try await parentA.submit(winningFinish, now: now)
        XCTAssertTrue(replayed.generation == finalState.0?.generation,"replayed finalization does not advance head or write more rows")
        let late = try await attempt(parentA,okA ? start2 : start1, now: now)
        XCTAssertTrue(!late,"delayed competing start cannot resurrect after old idle generation")
        var modified = intervals[1]
        modified.note = "local test note"
        let edit = command(.edit(modified), event: modified.id, rev: winningFinish.id, session: event)
        _ = try await parentB.submit(edit, now: now)
        let afterEdit = try await parentA.confirmedDiary(babyID: child).1.first?.events ?? []
        XCTAssertTrue(afterEdit.count == 3 && afterEdit[1].note == modified.note,"ordinary interval edit uses stable projected identity")
        let staleRemove = command(.remove, event: modified.id, rev: winningFinish.id, session: event)
        let removedStale = try await attempt(parentA,staleRemove, now: now)
        XCTAssertTrue(!removedStale,"stale interval delete does not overwrite current note")
        let delete = command(.remove, event: modified.id, rev: edit.id, session: event)
        _ = try await parentB.submit(delete, now: now)
        let afterDelete = try await parentA.confirmedDiary(babyID: child).1.first?.events ?? []
        XCTAssertTrue(afterDelete.count == 2 && !afterDelete.contains { $0.id == modified.id },"individual interval deletion persisted to both projections")
    }
    func testQueuedResumeCannotTargetNewSleepAndReceiptCannotCrossDiary() async throws {
        let authority = SharedSleepAuthority(transport: SharedSleepTestCAS())
        let child = UUID()
        let start = Date(timeIntervalSinceReferenceDate: 813_100_000)
        let now = start.addingTimeInterval(100)
        try await authority.enable(for: child)
        let first = CareEvent(babyID: child, kind: .sleep, start: start, createdAt: start)
        let initial = SharedSleepCommand(id: first.id, babyID: child, eventID: first.id, expectedRevision: nil,
                                         action: .start(first), expectedGeneration: 0)
        _ = try await authority.submit(initial, now: now)
        let pause = SharedSleepCommand(id: UUID(), babyID: child, eventID: first.id, expectedRevision: initial.id,
                                       action: .pause(start.addingTimeInterval(20)))
        _ = try await authority.submit(pause, now: now)
        let queued = SharedSleepCommand(id: UUID(), babyID: child, eventID: first.id, expectedRevision: pause.id,
                                        action: .resume(start.addingTimeInterval(40)))
        let finish = SharedSleepCommand(id: UUID(), babyID: child, eventID: first.id, expectedRevision: pause.id,
                                         action: .finish(start.addingTimeInterval(50)))
        _ = try await authority.submit(finish, now: now)
        let second = CareEvent(babyID: child, kind: .sleep, start: start.addingTimeInterval(70), createdAt: start)
        _ = try await authority.submit(.init(id: second.id, babyID: child, eventID: second.id,
                                             expectedRevision: nil, action: .start(second),
                                             expectedGeneration: 3), now: now)
        let accepted = try await attempt(authority, queued, now: now)
        XCTAssertFalse(accepted)
        let wrongDiary = SharedSleepCommand(id: initial.id, babyID: UUID(), eventID: first.id, expectedRevision: nil,
                                             action: .start(first), expectedGeneration: 0)
        let wrongReceipt = try await attempt(authority, wrongDiary, now: now)
        XCTAssertFalse(wrongReceipt)
        let (head, history) = try await authority.confirmedDiary(babyID: child)
        XCTAssertEqual(head?.activeSessionID, second.id)
        XCTAssertEqual(history.flatMap(\.events).filter { $0.end != nil }.count, 1)
    }

}
