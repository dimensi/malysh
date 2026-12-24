import Foundation
@testable import Malysh
import XCTest

@MainActor
final class CareActivityCoordinatorTests: XCTestCase {
    private final class Backend: CareActivityBackend {
        let enabled = true
        let dismissedEventIDs = Set<UUID>()
        var activities: [CareActivityInstance] = []
        var requests = 0
        var endings: [String] = []
        var finishes: [(id: String, dismissalDate: Date)] = []
        var closeReasons: [PartnerPushAckReason] = []
        var requestGate: (() async -> Void)?
        var finishGate: (() async -> Void)?
        var delayFinalContent = false
        var delayFinalStatus = false
        var finalContents: [String: CareActivityAttributes.ContentState] = [:]
        var seenRemoteEvents = Set<UUID>()
        var seenRemoteEnds = Set<UUID>()
        var pendingDirectory: URL?
        var pendingMirrorGenerations = 0

        func hasSeenRemoteEvent(_ eventID: UUID) -> Bool {
            seenRemoteEvents.contains(eventID)
        }

        func rememberRemoteEvent(_ eventID: UUID) {
            seenRemoteEvents.insert(eventID)
        }

        func hasSeenRemoteEnd(_ eventID: UUID) -> Bool {
            seenRemoteEnds.contains(eventID)
        }

        func rememberRemoteEnd(_ eventID: UUID) {
            seenRemoteEnds.insert(eventID)
        }

        func hasConfirmedDeletion(_ eventID: UUID) -> Bool {
            PartnerPendingEventStore.isTombstoned(eventID, in: pendingDirectory)
        }

        func instances() -> [CareActivityInstance] {
            activities
        }

        func request(attributes: CareActivityAttributes, content: CareActivityAttributes.ContentState) async throws {
            requests += 1
            if let requestGate {
                await requestGate()
            }
            activities.append(.init(id: UUID().uuidString, attributes: attributes, content: content, status: .active))
        }

        func update(id: String, content: CareActivityAttributes.ContentState) async {
            activities = activities.map {
                $0.id == id ? .init(id: id, attributes: $0.attributes, content: content,
                                    status: content.pending == true ? $0.status : .active) : $0
            }
        }

        func updatePartnerName(id: String, name: String) async {
            activities = activities.map {
                guard $0.id == id else { return $0 }
                var content = $0.content.withoutRelayDelivery
                content.babyName = name
                return .init(id: id, attributes: $0.attributes, content: content, status: $0.status)
            }
        }

        func end(id: String) async {
            endings.append(id)
            activities.removeAll { $0.id == id }
        }

        func end(id: String, reason: PartnerPushAckReason) async {
            closeReasons.append(reason)
            await end(id: id)
        }

        func finish(id: String, content: CareActivityAttributes.ContentState, dismissalDate: Date) async {
            finishes.append((id, dismissalDate))
            finalContents[id] = content
            if let finishGate {
                await finishGate()
            }
            activities = activities.map {
                $0.id == id ? .init(id: id, attributes: $0.attributes,
                                    content: delayFinalContent ? $0.content : content,
                                    status: delayFinalStatus ? .active : .ended) : $0
            }
        }

        func insert(_ event: CareEvent, baby: Baby, id: String) {
            activities.append(.init(id: id, attributes: .init(eventID: event.id, babyID: baby.id),
                                    content: .init(kind: event.kind, start: event.start,
                                                   side: event.kind == .breast ? event.side : nil,
                                                   babyName: baby.name), status: .active))
        }
    }

    func testRemoteCardSurvivesPreImportAndThenFollowsCommittedRecord() async throws {
        let backend = Backend()
        let baby = Baby(name: "Личное имя")
        let decoy = Baby(name: "Другой ребёнок")
        var event = CareEvent(babyID: baby.id, kind: .breast)
        let remoteEdit = event.modifiedAt.addingTimeInterval(5)
        let attributes = CareActivityAttributes(eventID: event.id, babyID: baby.id, partnerPush: true)
        let remote = CareActivityInstance(id: "remote", attributes: attributes,
                                          content: .init(kind: .breast, start: event.start, side: .right,
                                                         babyName: "Общий дневник", modifiedAt: remoteEdit,
                                                         pending: true),
                                          status: .active)
        backend.activities = [remote]
        let coordinator = CareActivityCoordinator(backend: backend)

        coordinator.reconcile(events: [], babies: [decoy, baby], allowStart: false)
        await coordinator.flush()
        coordinator.refreshPartnerDiaryNames(.init(names: [
            baby.id.uuidString: baby.name,
            decoy.id.uuidString: decoy.name,
        ]))
        await coordinator.flush()
        XCTAssertEqual(backend.activities.map(\.id), ["remote"])
        XCTAssertEqual(backend.activities.first?.content.pending, true)
        var expected = remote.content
        expected.babyName = baby.name
        XCTAssertEqual(backend.activities.first?.content, expected)

        backend.insert(event, baby: baby, id: "local")
        coordinator.reconcile(events: [event], babies: [decoy, baby], allowStart: true)
        await coordinator.flush()
        XCTAssertEqual(backend.activities.map(\.id), ["remote"])
        XCTAssertEqual(backend.activities.first?.content, expected)

        // Rename while the relay's timer is still ahead of Core Data.
        let newName = "Новое имя"
        coordinator.refreshPartnerDiaryNames(.init(names: [baby.id.uuidString: newName]))
        await coordinator.flush()
        expected.babyName = newName
        XCTAssertEqual(backend.activities.first?.content, expected)

        backend.activities[0] = .init(id: remote.id, attributes: remote.attributes,
                                      content: remote.content, status: .stale)
        event.side = .left
        event.leftSeconds = 15
        event.rightSeconds = 40
        event.sideStartedAt = event.start.addingTimeInterval(55)
        coordinator.reconcile(events: [event], babies: [decoy, baby], allowStart: true)
        await coordinator.flush()
        let kept = try XCTUnwrap(backend.activities.first)
        XCTAssertEqual(backend.activities.map(\.id), ["remote"])
        XCTAssertEqual(kept.status, .active)
        XCTAssertEqual(kept.content.side, .left)
        XCTAssertEqual(kept.content.leftSeconds, event.leftSeconds)
        XCTAssertEqual(kept.content.rightSeconds, event.rightSeconds)
        XCTAssertEqual(kept.content.sideStartedAt, event.sideStartedAt)
        XCTAssertEqual(kept.content.pending, false)
        // The card shows the name of the diary with the same ID, never the relay placeholder
        // or another diary's name.
        XCTAssertEqual(kept.content.babyName, newName)
        XCTAssertNotEqual(kept.content.babyName, "Общий дневник")
        XCTAssertEqual(backend.requests, 0)

        // A later relay push can carry identical display values with a new
        // attempt ID. Reconcile must not replace that content with a local update.
        var delivered = kept.content
        delivered.relayDeliveryID = UUID().uuidString.lowercased()
        delivered.relayTransition = "updated"
        backend.activities = [.init(id: kept.id, attributes: kept.attributes, content: delivered, status: .active)]
        coordinator.reconcile(events: [event], babies: [decoy, baby], allowStart: true)
        await coordinator.flush()
        XCTAssertEqual(backend.activities.first?.content, delivered)

        coordinator.refreshPartnerDiaryNames(.init(names: [decoy.id.uuidString: decoy.name]))
        await coordinator.flush()
        var cleared = kept.content
        cleared.babyName = ""
        XCTAssertEqual(backend.activities.first?.content, cleared)

        let restarted = CareActivityCoordinator(backend: backend)
        restarted.reconcile(events: [], babies: [baby], allowStart: false)
        await restarted.flush()
        XCTAssertTrue(backend.activities.isEmpty)
    }

    func testRemoteEndBeforeImportPreventsLocalRestart() async {
        let backend = Backend()
        let baby = Baby(name: "Личное имя")
        let event = CareEvent(babyID: baby.id, kind: .sleep)
        let attributes = CareActivityAttributes(eventID: event.id, babyID: baby.id, partnerPush: true)
        backend.activities = [.init(id: "ended", attributes: attributes,
                                    content: .init(kind: .sleep, start: event.start, babyName: "Общий дневник",
                                                   end: Date()), status: .ended)]
        let coordinator = CareActivityCoordinator(backend: backend)
        coordinator.reconcile(events: [], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(backend.activities.map(\.id), ["ended"])

        backend.activities.removeAll()
        let restarted = CareActivityCoordinator(backend: backend)
        restarted.reconcile(events: [event], babies: [baby], allowStart: true)
        await restarted.flush()
        XCTAssertEqual(backend.requests, 0)
    }

    // PR: a pending overlay drives the remote card without starting a local one,
    // keeps the card pending until the canonical import and finishes a
    // just-confirmed stop for its usual 30 seconds.
    func testPendingOverlayFinishesKnownRemoteCardWithoutLocalStart() async throws {
        let backend = Backend()
        let baby = Baby(name: "Личное имя")
        // The end fetched from CloudKit can be older than the stop that confirmed it.
        var event = CareEvent(babyID: baby.id, kind: .sleep, start: Date().addingTimeInterval(-600))
        let attributes = CareActivityAttributes(eventID: event.id, babyID: baby.id, partnerPush: true)
        backend.activities = [.init(id: "remote", attributes: attributes,
                                    content: .init(kind: .sleep, start: event.start, babyName: "Общий дневник",
                                                   modifiedAt: event.modifiedAt, pending: true),
                                    status: .active)]
        let coordinator = CareActivityCoordinator(backend: backend)

        // The pending overlay keeps the card pending: the switch-side control
        // waits for the canonical row.
        coordinator.refreshPartnerDiaryNames(.init(names: [baby.id.uuidString: baby.name]))
        coordinator.setPendingPartnerEvents([event.id])
        coordinator.reconcile(events: [event], babies: [baby], allowStart: true)
        await coordinator.flush()
        XCTAssertEqual(backend.requests, 0)
        XCTAssertEqual(backend.activities.map(\.id), ["remote"])
        XCTAssertEqual(backend.activities.first?.content.pending, true)
        XCTAssertEqual(backend.activities.first?.content.babyName, baby.name)

        // The canonical import supersedes the overlay and clears the pending flag.
        coordinator.setPendingPartnerEvents([])
        coordinator.reconcile(events: [event], babies: [baby], allowStart: true)
        await coordinator.flush()
        XCTAssertEqual(backend.requests, 0)
        XCTAssertEqual(backend.activities.map(\.id), ["remote"])
        XCTAssertEqual(backend.activities.first?.content.pending, false)
        XCTAssertEqual(backend.activities.first?.content.babyName, baby.name)

        // Before its relay card appears, the second UUID must not start locally.
        let pending = CareEvent(babyID: baby.id, kind: .breast, start: Date())
        coordinator.setPendingPartnerEvents([pending.id])
        coordinator.reconcile(events: [event, pending], babies: [baby], allowStart: true)
        await coordinator.flush()
        XCTAssertEqual(backend.requests, 0)
        XCTAssertEqual(backend.activities.map(\.id), ["remote"])

        // Absence alone must not persist a deletion even before the card appears.
        coordinator.setPendingPartnerEvents([])
        coordinator.reconcile(events: [event], babies: [baby], allowStart: true)
        await coordinator.flush()
        XCTAssertFalse(backend.hasSeenRemoteEvent(pending.id))

        let running = CareActivityInstance(
            id: "running", attributes: .init(eventID: pending.id, babyID: baby.id, partnerPush: true),
            content: .init(kind: pending.kind, start: pending.start, babyName: baby.name,
                           modifiedAt: pending.modifiedAt, pending: true),
            status: .active
        )
        backend.activities.append(running)
        coordinator.setPendingPartnerEvents([pending.id])
        coordinator.reconcile(events: [event, pending], babies: [baby], allowStart: true)
        await coordinator.flush()
        XCTAssertFalse(backend.hasSeenRemoteEvent(pending.id))

        // The end arrives as a pending overlay: the card is finished for the
        // usual 30 seconds from the confirmed stop instead of being dismissed
        // immediately by its already-old end date. The other active card must
        // survive its temporary absence from the same snapshot.
        event.finish(at: Date().addingTimeInterval(-90))
        coordinator.setPendingPartnerEvents([event.id])
        coordinator.reconcile(events: [event], babies: [baby], allowStart: true)
        await coordinator.flush()
        XCTAssertEqual(backend.requests, 0)
        XCTAssertEqual(backend.endings, [])
        XCTAssertEqual(backend.finishes.map(\.id), ["remote"])
        let dismissalDate = try XCTUnwrap(backend.finishes.first?.dismissalDate)
        XCTAssertGreaterThan(dismissalDate, Date().addingTimeInterval(29))
        XCTAssertLessThanOrEqual(dismissalDate, Date().addingTimeInterval(31))
        XCTAssertEqual(backend.activities.first?.content.end, event.end)
        XCTAssertEqual(backend.activities.first?.content.pending, true)
        XCTAssertEqual(backend.activities.first?.content.babyName, baby.name)

        // The summary survives later reconciliations while the import is pending.
        coordinator.reconcile(events: [event], babies: [baby], allowStart: true)
        await coordinator.flush()
        XCTAssertEqual(backend.endings, [])
        XCTAssertEqual(backend.finishes.count, 1)
        XCTAssertEqual(backend.activities.map(\.id), ["remote", "running"])

        // Reopen the diary with a fresh coordinator while ActivityKit reports
        // the existing card as stale. Publish while the initial overlay read is parked.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        do {
            let setup = Persistence(directory: directory)
            try await setup.load()
            try setup.saveBaby(baby)
        }
        backend.activities = [.init(id: running.id, attributes: running.attributes,
                                    content: running.content, status: .stale)]
        let restarted = CareActivityCoordinator(backend: backend)
        let persistence = Persistence(directory: directory)
        let runtime = CareActivityRuntime(persistence: persistence, coordinator: restarted,
                                          isApplicationActive: { true })
        let store = runtime.store
        let pendingDirectory = directory.appendingPathComponent("PartnerPendingEvents")
        XCTAssertTrue(PartnerPendingEventStore.upsert(.from(pending), directory: pendingDirectory))
        let readStarted = AsyncStream<Void>.makeStream()
        let readRelease = AsyncStream<Void>.makeStream()
        store.pendingPartnerEventsLoader = {
            readStarted.continuation.finish()
            for await _ in readRelease.stream {}
            return PartnerPendingEventStore.all(directory: pendingDirectory).compactMap { $0.careEvent() }
        }
        let load = Task {
            await runtime.ensureReady(checkCloudAccount: false)
            readStarted.continuation.finish()
        }
        for await _ in readStarted.stream {}
        store.publishOutputsNow()
        await restarted.flush()
        XCTAssertEqual(backend.activities.first?.status, .stale)
        readRelease.continuation.finish()
        await load.value
        await restarted.flush()
        XCTAssertTrue(store.isPendingPartnerEvent(pending.id))
        XCTAssertEqual(backend.activities.first?.status, .stale)
        XCTAssertEqual(backend.activities.first?.content.pending, true)
        XCTAssertFalse(backend.hasSeenRemoteEvent(pending.id))

        try persistence.saveEvent(pending)
        try await store.refresh()
        store.publishOutputsNow()
        await restarted.flush()
        XCTAssertEqual(backend.activities.first?.content.pending, false)
        XCTAssertTrue(backend.hasSeenRemoteEvent(pending.id))

        store.pendingPartnerEventsLoader = { [] }
        try persistence.deleteEvent(id: pending.id)
        try await store.refresh()
        store.publishOutputsNow()
        await restarted.flush()
        XCTAssertEqual(backend.endings, ["running"])
        await store.flushEventScalarBackfill()

        // A deleted push needs no canonical row (or even a fresh overlay read)
        // to retire its card. Without any overlay, stale cards still expire.
        let unimported = Backend()
        let unimportedCoordinator = CareActivityCoordinator(backend: unimported)
        unimported.activities = [running]
        unimported.pendingDirectory = pendingDirectory
        PartnerPendingEventStore.confirmDeleted(eventID: pending.id, directory: unimported.pendingDirectory)
        unimportedCoordinator.setPendingPartnerEvents([pending.id])
        unimportedCoordinator.reconcile(events: [pending], babies: [baby], allowStart: true)
        await unimportedCoordinator.flush()
        XCTAssertEqual(unimported.endings, ["running"])
        XCTAssertEqual(unimported.requests, 0)

        let stale = CareActivityInstance(id: "stale", attributes: attributes, content: running.content, status: .stale)
        unimported.activities = [stale]
        unimportedCoordinator.setPendingPartnerEvents([])
        unimportedCoordinator.reconcile(events: [], babies: [baby], allowStart: true)
        await unimportedCoordinator.flush()
        // stale-date marks freshness, not removal: without an overlay the
        // preliminary stale card stays until an explicit tombstone closes it.
        XCTAssertEqual(unimported.endings, ["running"])
        XCTAssertEqual(unimported.closeReasons, [.tombstone])
        XCTAssertEqual(unimported.activities.map(\.id), ["stale"])
        PartnerPendingEventStore.confirmDeleted(eventID: event.id, directory: unimported.pendingDirectory)
        unimportedCoordinator.reconcile(events: [], babies: [baby], allowStart: true)
        await unimportedCoordinator.flush()
        XCTAssertEqual(unimported.endings, ["running", "stale"])
        XCTAssertEqual(unimported.closeReasons, [.tombstone, .tombstone])
    }

    // L/PR: a card transition mirrored into the pending cache notifies the owner
    // once per transition so the same publication cycle refreshes the overlay;
    // an unchanged card never re-notifies. The first enumeration of a card this
    // process has not mirrored yet counts as a transition too.
    func testPendingMirrorChangeNotifiesOncePerTransition() async {
        let backend = Backend()
        let baby = Baby(name: "Общий дневник")
        let event = CareEvent(babyID: baby.id, kind: .sleep, start: Date().addingTimeInterval(-600))
        backend.activities = [.init(id: "remote",
                                    attributes: .init(eventID: event.id, babyID: baby.id, partnerPush: true),
                                    content: .init(kind: .sleep, start: event.start, babyName: "Общий дневник"),
                                    status: .active)]
        let coordinator = CareActivityCoordinator(backend: backend)

        var notifications = 0
        coordinator.pendingMirrorsDidChange = { notifications += 1 }

        // The backend mirrored a card it observed for the first time (a launch
        // with an existing relay card, or a card started while suspended).
        backend.pendingMirrorGenerations += 1
        coordinator.reconcile(events: [], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(notifications, 1)

        // An unchanged card must not re-notify on later reconciliations.
        coordinator.reconcile(events: [], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(notifications, 1)

        // The next mirrored state change (an end) notifies exactly once again.
        backend.pendingMirrorGenerations += 1
        coordinator.reconcile(events: [], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(notifications, 2)
    }

    func testRestoresRunningEventsAcrossAllDiariesAndIgnoresPointEvents() async {
        let backend = Backend()
        let coordinator = CareActivityCoordinator(backend: backend)
        let babies = [Baby(name: "Первый"), Baby(name: "Второй")]
        let events = [CareEvent(babyID: babies[0].id, kind: .sleep),
                      CareEvent(babyID: babies[1].id, kind: .breast),
                      CareEvent(babyID: babies[0].id, kind: .diaper),
                      CareEvent(babyID: babies[1].id, kind: .bottle)]
        coordinator.reconcile(events: events, babies: babies, allowStart: true)
        await coordinator.flush()
        XCTAssertEqual(backend.requests, 2)
        XCTAssertEqual(Set(backend.activities.map(\.attributes.babyID)), Set(babies.map(\.id)))
    }

    // L/AT: a corrected start updates the existing Live Activity in place with the
    // same event identity, side totals and switch time instead of creating a duplicate.
    func testAdjustingStartUpdatesExistingLiveActivityInPlace() async throws {
        let backend = Backend()
        let coordinator = CareActivityCoordinator(backend: backend)
        let baby = Baby(name: "Малыш")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var event = CareEvent(babyID: baby.id, kind: .breast, start: now.addingTimeInterval(-1200))
        event.switchSide(at: now.addingTimeInterval(-600))
        var adjusted = try event.adjustingActiveStart(to: now.addingTimeInterval(-1500), now: now)
        adjusted.modifiedAt = event.modifiedAt.addingTimeInterval(1)

        coordinator.reconcile(events: [event], babies: [baby], allowStart: true)
        await coordinator.flush()
        let originalID = try XCTUnwrap(backend.activities.first?.id)
        XCTAssertEqual(backend.requests, 1)
        XCTAssertEqual(backend.activities.first?.content.start, event.start)

        coordinator.reconcile(events: [adjusted], babies: [baby], allowStart: true)
        await coordinator.flush()
        XCTAssertEqual(backend.requests, 1)
        XCTAssertEqual(backend.activities.count, 1)
        XCTAssertEqual(backend.activities.first?.id, originalID)
        let content = try XCTUnwrap(backend.activities.first?.content)
        XCTAssertEqual(content.start, adjusted.start)
        XCTAssertEqual(content.leftSeconds, 900)
        XCTAssertEqual(content.rightSeconds, 0)
        XCTAssertEqual(content.sideStartedAt, adjusted.sideStartedAt)
        XCTAssertEqual(content.side, .right)
    }

    func testRestorationKeepsOneExistingInstanceAndEndsDuplicates() async throws {
        let backend = Backend()
        let baby = Baby(name: "Малыш")
        let event = CareEvent(babyID: baby.id, kind: .sleep)
        backend.insert(event, baby: baby, id: "a")
        backend.insert(event, baby: baby, id: "b")
        let coordinator = CareActivityCoordinator(backend: backend)
        coordinator.reconcile(events: [event], babies: [baby], allowStart: true)
        await coordinator.flush()
        XCTAssertEqual(backend.activities.map(\.id), ["a"])
        XCTAssertEqual(backend.endings, ["b"])
        XCTAssertEqual(backend.requests, 0)

        // An ActivityKit timeout has no committed end and must not stop the event.
        let existing = try XCTUnwrap(backend.activities.first)
        backend.activities = [.init(id: existing.id, attributes: existing.attributes,
                                    content: existing.content, status: .ended)]
        coordinator.reconcile(events: [event], babies: [baby], allowStart: true)
        await coordinator.flush()
        XCTAssertEqual(backend.requests, 1)
        XCTAssertEqual(backend.activities.first?.status, .active)

        // Existing ActivityKit payloads did not have an end field.
        let oldContent = existing.content
        let encoded = try JSONEncoder().encode(oldContent)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json.removeValue(forKey: "end")
        let legacyData = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(CareActivityAttributes.ContentState.self, from: legacyData)
        XCTAssertEqual(decoded, oldContent)
        XCTAssertNil(decoded.end)
    }

    func testFinishingDeletingAndLosingDiaryAccessEndActivities() async throws {
        let backend = Backend()
        let baby = Baby(name: "Малыш")
        let end = Date()
        let start = end.addingTimeInterval(-90)
        let events = (0 ..< 3).map { _ in CareEvent(babyID: baby.id, kind: .sleep, start: start) }
        for (index, event) in events.enumerated() {
            backend.insert(event, baby: baby, id: "\(index)")
        }
        var finished = events[0]
        finished.finish(at: end)
        let coordinator = CareActivityCoordinator(backend: backend)
        // One finished, one deleted, one still running.
        coordinator.reconcile(events: [finished, events[2]], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(backend.activities.map(\.id).sorted(), ["0", "2"])
        XCTAssertEqual(backend.finishes.map(\.id), ["0"])
        let finalContent = try XCTUnwrap(backend.activities.first { $0.id == "0" }?.content)
        XCTAssertEqual(finalContent.start, start)
        XCTAssertEqual(finalContent.end, end)
        XCTAssertEqual(try XCTUnwrap(finalContent.end).timeIntervalSince(finalContent.start), 90)
        XCTAssertEqual(backend.finishes.first?.dismissalDate, end.addingTimeInterval(30))
        let finalData = try JSONEncoder().encode(finalContent)
        XCTAssertEqual(
            try JSONDecoder().decode(CareActivityAttributes.ContentState.self, from: finalData),
            finalContent
        )

        // Duplicate and already-expired cards are not kept as misleading summaries.
        let final = try XCTUnwrap(backend.activities.first { $0.id == "0" })
        backend.activities.append(.init(id: "duplicate", attributes: final.attributes,
                                        content: final.content, status: .ended))
        coordinator.reconcile(events: [finished, events[2]], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(backend.activities.filter { $0.attributes.eventID == finished.id }.count, 1)

        var renamedBaby = baby
        renamedBaby.name = "Другое имя"
        coordinator.reconcile(events: [finished, events[2]], babies: [renamedBaby], allowStart: false)
        await coordinator.flush()
        XCTAssertFalse(backend.activities.contains { $0.attributes.eventID == finished.id })
        backend.activities.append(final)
        var editedFinished = finished
        editedFinished.start = finished.start.addingTimeInterval(-60)
        coordinator.reconcile(events: [editedFinished, events[2]], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertFalse(backend.activities.contains { $0.attributes.eventID == finished.id })

        var oldFinished = finished
        oldFinished.end = end.addingTimeInterval(-31)
        oldFinished.start = try XCTUnwrap(oldFinished.end).addingTimeInterval(-120)
        var oldContent = final.content
        oldContent.start = oldFinished.start
        oldContent.end = oldFinished.end
        backend.activities.append(.init(id: final.id, attributes: final.attributes,
                                        content: oldContent, status: .ended))
        // A finish delivered late from another device also skips the summary.
        backend.insert(events[0], baby: baby, id: "late")
        coordinator.reconcile(events: [oldFinished, events[2]], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(backend.activities.map(\.id), ["2"])
        XCTAssertEqual(backend.finishes.map(\.id), ["0"])

        coordinator.reconcile(events: [events[2]], babies: [], allowStart: true)
        await coordinator.flush()
        XCTAssertTrue(backend.activities.isEmpty)
        XCTAssertEqual(Set(backend.endings), Set(["0", "1", "2", "duplicate", "late"]))
    }

    func testSnapshotArrivingDuringRequestRemovesObsoleteActivityBeforeFlushReturns() async throws {
        let backend = Backend()
        let baby = Baby(name: "Малыш")
        let event = CareEvent(babyID: baby.id, kind: .sleep)
        let coordinator = CareActivityCoordinator(backend: backend)
        var resume: CheckedContinuation<Void, Never>?
        backend.requestGate = {
            await withCheckedContinuation { resume = $0 }
        }
        coordinator.reconcile(events: [event], babies: [baby], allowStart: true)
        while resume == nil {
            await Task.yield()
        }
        coordinator.reconcile(events: [], babies: [baby], allowStart: true)
        resume?.resume()
        await coordinator.flush()
        XCTAssertEqual(backend.requests, 1)
        XCTAssertEqual(backend.endings.count, 1)
        XCTAssertTrue(backend.activities.isEmpty)

        // A deletion arriving while the final state is being published must remove that card.
        backend.requestGate = nil
        backend.insert(event, baby: baby, id: "finishing")
        var finished = event
        finished.finish()
        var resumeFinish: CheckedContinuation<Void, Never>?
        backend.finishGate = { await withCheckedContinuation { resumeFinish = $0 } }
        coordinator.reconcile(events: [finished], babies: [baby], allowStart: false)
        while resumeFinish == nil {
            await Task.yield()
        }
        coordinator.reconcile(events: [], babies: [baby], allowStart: false)
        resumeFinish?.resume()
        await coordinator.flush()
        XCTAssertTrue(backend.activities.isEmpty)

        // ActivityKit may report .ended before its final content becomes observable.
        backend.finishGate = nil
        backend.delayFinalContent = true
        backend.insert(event, baby: baby, id: "delayed")
        coordinator.reconcile(events: [finished], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(backend.activities.map(\.id), ["delayed"])
        XCTAssertEqual(backend.activities.first?.status, .ended)
        coordinator.reconcile(events: [finished], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(backend.activities.map(\.id), ["delayed"])
        XCTAssertEqual(backend.finishes.filter { $0.id == "delayed" }.count, 1)
        var edited = finished
        edited.start = finished.start.addingTimeInterval(-60)
        coordinator.reconcile(events: [edited], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertTrue(backend.activities.isEmpty)

        // A delayed status must not cause a second finish on a later reconciliation.
        backend.delayFinalStatus = true
        backend.insert(event, baby: baby, id: "pending")
        coordinator.reconcile(events: [finished], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(backend.activities.first?.status, .active)
        coordinator.reconcile(events: [finished], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(backend.finishes.filter { $0.id == "pending" }.count, 1)
        let pending = try XCTUnwrap(backend.activities.first)
        let publishedContent = try XCTUnwrap(backend.finalContents["pending"])
        backend.activities = [.init(id: pending.id, attributes: pending.attributes,
                                    content: publishedContent, status: .ended)]
        coordinator.reconcile(events: [finished], babies: [baby], allowStart: false)
        await coordinator.flush()
        XCTAssertEqual(backend.activities.first?.status, .ended)
        XCTAssertEqual(backend.finishes.filter { $0.id == "pending" }.count, 1)
    }
}
