@testable import Malysh
import UserNotifications
import XCTest

@MainActor
final class PartnerEventNotifierTests: XCTestCase {
    private let family = FamilySnapshot(isOwner: false, members: [
        .init(id: "owner", name: "Папа", role: "Папа", status: "В семье", isCurrentUser: false, isOwner: true),
        .init(id: "user-me", name: "Мама", role: "Мама", status: "В семье", isCurrentUser: true),
    ])
    private let babyID = UUID()
    private let start = Date()
    private let origin = DiaryRecord.EventOrigin(creator: "record-owner", zoneOwner: "record-owner")

    func testRemotePartnerTransitionsAndRoutes() throws {
        for kind in EventKind.allCases {
            var event = CareEvent(babyID: babyID, kind: kind, start: start)
            let creation = try XCTUnwrap(change(event))
            XCTAssertEqual(creation.transition, .created)
            XCTAssertEqual(creation.role, .father)
            if kind == .sleep || kind == .breast {
                XCTAssertEqual(creation.route, .init(.activity, babyID: babyID, eventID: event.id))
                let active = event
                event.end = start.addingTimeInterval(4800)
                XCTAssertEqual(change(event, previous: active)?.transition, .ended)
                XCTAssertEqual(change(event)?.transition, .ended)
            } else {
                XCTAssertEqual(creation.route, .init(.today, babyID: babyID))
            }
        }
    }

    func testEditsAndUnverifiedOrOwnEventsDoNotNotify() {
        let active = CareEvent(babyID: babyID, kind: .sleep, start: start)
        var event = active
        event.note = "Поправка"
        XCTAssertNil(change(event, previous: active))
        event.createdBy = .init(id: "user-me")
        XCTAssertNil(change(event))
        event.createdBy = .init(id: "user-unknown")
        XCTAssertNil(change(event))
        XCTAssertNil(PartnerEventChange.detect(
            previous: nil,
            event: active,
            origin: nil,
            family: family,
            profiles: [:]
        ))
        XCTAssertNil(PartnerEventChange.detect(
            previous: nil,
            event: active,
            origin: origin,
            family: nil,
            profiles: [:]
        ))
    }

    func testBootstrapAndLocalCommitAreNotNotificationCandidates() {
        let event = CareEvent(babyID: babyID, kind: .bottle)
        let upserts: [DiaryRecord] = [.event(event)]
        let generation = UUID()
        let bootstrap = DiaryRead(generation: generation, revision: 1, replacesProjection: true, upserts: upserts,
                                  removals: [], importedEventIDs: [event.id])
        let local = DiaryRead(generation: generation, revision: 0, replacesProjection: false, upserts: upserts,
                              removals: [])
        let remote = DiaryRead(generation: generation, revision: 2, replacesProjection: false, upserts: upserts,
                               removals: [], importedEventIDs: [event.id])
        XCTAssertTrue(bootstrap.partnerEventCandidates.isEmpty)
        XCTAssertTrue(local.partnerEventCandidates.isEmpty)
        XCTAssertEqual(remote.partnerEventCandidates, upserts)
    }

    func testAuthorizedBatchCapsDeliveryAndDeduplicatesAcrossServiceInstances() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PartnerEventNotifierTests.\(babyID)"))
        defer { defaults.removePersistentDomain(forName: "PartnerEventNotifierTests.\(babyID)") }
        let scheduler = RecordingScheduler()
        let changes = try (0 ..< 6).map { index in
            try XCTUnwrap(change(CareEvent(babyID: babyID, kind: index < 4 ? .sleep : .bottle,
                                           start: start.addingTimeInterval(Double(index)))))
        }
        let notifier = PartnerEventNotifier(defaults: defaults, scheduler: scheduler)
        notifier.publish(changes + changes)
        await notifier.flush()
        XCTAssertEqual(scheduler.requests.count, 4)
        XCTAssertEqual(scheduler.requests.prefix(3).map(\.identifier), changes.prefix(3).map(\.identifier))
        let summary = try XCTUnwrap(scheduler.requests.last)
        XCTAssertEqual(PartnerEventNotification.route(from: summary), .init(.today, babyID: babyID))
        XCTAssertTrue(summary.content.body.contains(changes[3].text))

        let restarted = PartnerEventNotifier(defaults: defaults, scheduler: scheduler)
        restarted.publish(changes)
        await restarted.flush()
        XCTAssertEqual(scheduler.requests.count, 4)
    }

    private func change(_ event: CareEvent, previous: CareEvent? = nil) -> PartnerEventChange? {
        PartnerEventChange.detect(previous: previous, event: event, origin: origin, family: family,
                                  profiles: ["owner": ParentProfile(name: "Папа", role: .father)])
    }
}

@MainActor
private final class RecordingScheduler: PartnerNotificationScheduling {
    var requests: [UNNotificationRequest] = []

    func authorizationStatus() async -> UNAuthorizationStatus {
        .authorized
    }

    func requestAuthorization(options _: UNAuthorizationOptions) async throws -> Bool {
        true
    }

    func add(_ request: UNNotificationRequest) async throws {
        requests.append(request)
    }
}
