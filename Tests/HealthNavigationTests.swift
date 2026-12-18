import Foundation
@testable import Malysh
import XCTest

@MainActor
final class HealthNavigationTests: XCTestCase {
    private let babyID = UUID()
    private let otherBabyID = UUID()
    private let visitID = UUID()
    private let vaccinationID = UUID()
    private let doctorFactID = UUID()
    private let missingID = UUID()
    private let day = CivilDay(date: Date(timeIntervalSince1970: 1_800_000_000))

    // HE-N: a HealthLink opens a visit only when its diary and record both match.
    func testVisitLinkRequiresMatchingRecordInSelectedDiary() {
        let visit = visitRecord(id: visitID)
        let foreignVisit = visitRecord(id: visitID, diary: otherBabyID)
        let context = makeContext(records: [visit])

        XCTAssertEqual(resolve(visitLink(visitID), in: context), .open(.visit(visitID)))
        XCTAssertEqual(resolve(visitLink(missingID), in: context), .unavailable)
        XCTAssertEqual(resolve(visitLink(visitID), in: makeContext(records: [foreignVisit])), .unavailable)
        XCTAssertEqual(
            resolve(visitLink(visitID, diary: otherBabyID), in: makeContext(records: [foreignVisit])), .unavailable
        )

        let vaccination = HealthRecord(
            id: vaccinationID, babyID: babyID,
            body: .fact(HealthFact(title: "Прививка", kind: .vaccine, day: day))
        )
        let vaccinationContext = makeContext(records: [vaccination])
        XCTAssertEqual(resolve(visitLink(vaccinationID), in: vaccinationContext), .unavailable)
        XCTAssertEqual(
            resolve(vaccinationLink(vaccinationID), in: vaccinationContext), .open(.fact(vaccinationID))
        )

        let doctorFact = HealthRecord(
            id: doctorFactID, babyID: babyID,
            body: .fact(HealthFact(title: "Осмотр", kind: .doctor, day: day))
        )
        XCTAssertEqual(
            resolve(vaccinationLink(doctorFactID), in: makeContext(records: [doctorFact])), .unavailable
        )
    }

    // HE-N: URLs outside the Health visit/vaccination shape never reach the pending link.
    func testInvalidHealthLinkURLsAreIgnored() throws {
        let scheme = AppConfiguration.widgetURLScheme
        let id = visitID.uuidString
        let baby = babyID.uuidString
        let invalid = [
            "\(scheme)://health/visits/\(id)",
            "\(scheme)://health/visits/\(id)?baby=\(baby)&extra=1",
            "\(scheme)://health/visits/not-a-uuid?baby=\(baby)",
            "\(scheme)://health/visits/\(id)/extra?baby=\(baby)",
            "\(scheme)://health/invalid/\(id)?baby=\(baby)",
            "\(scheme)://widget/visits/\(id)?baby=\(baby)",
            "https://health/visits/\(id)?baby=\(baby)",
        ]
        for value in invalid {
            let url = try XCTUnwrap(URL(string: value))
            XCTAssertNil(HealthLink(url: url), value)
            let inbox = WidgetRouteInbox()
            inbox.receive(url)
            XCTAssertNil(inbox.pendingHealth, value)
        }
    }

    // PL/HE-N: access state decides paywall, wait, or open; a paywall keeps the link pending.
    func testAccessStatesGatePendingHealthLink() {
        let records = [visitRecord(id: visitID)]
        let inbox = WidgetRouteInbox()
        inbox.receive(HealthLink.visitURL(babyID: babyID, visitID: visitID))

        XCTAssertEqual(resolve(access: .checking, records: records), .wait)
        XCTAssertEqual(resolve(access: .locked, records: records), .paywall)
        XCTAssertEqual(resolve(access: .revoked, records: records), .paywall)
        XCTAssertEqual(resolve(access: .free, records: records), .open(.visit(visitID)))
        XCTAssertEqual(resolve(access: .purchased, records: records), .open(.visit(visitID)))
        XCTAssertEqual(
            HealthLinkResolver.consume(inbox, in: makeContext(access: .locked, records: records)), .paywall
        )
        XCTAssertNotNil(inbox.pendingHealth)

        XCTAssertEqual(
            HealthLinkResolver.consume(inbox, in: makeContext(access: .purchased, records: records)),
            .open(.visit(visitID))
        )
        XCTAssertNil(inbox.pendingHealth)
    }

    // HE-N: a pending link waits for presentation, access and both stores without being dropped.
    func testPendingLinkWaitsForReadinessAndIsConsumedOnOpen() {
        let inbox = WidgetRouteInbox()
        inbox.receive(HealthLink.visitURL(babyID: babyID, visitID: visitID))
        let records = [visitRecord(id: visitID)]
        var value = makeContext(records: records)

        value.storeReady = false
        XCTAssertEqual(HealthLinkResolver.consume(inbox, in: value), .wait)
        XCTAssertNotNil(inbox.pendingHealth)

        value.storeReady = true
        value.hasBlockingPresentation = true
        XCTAssertEqual(HealthLinkResolver.consume(inbox, in: value), .wait)
        XCTAssertNotNil(inbox.pendingHealth)

        value.hasBlockingPresentation = false
        value.access = .checking
        XCTAssertEqual(HealthLinkResolver.consume(inbox, in: value), .wait)
        XCTAssertNotNil(inbox.pendingHealth)

        value.access = .free
        value.healthAccessPending = true
        XCTAssertEqual(HealthLinkResolver.consume(inbox, in: value), .wait)
        XCTAssertNotNil(inbox.pendingHealth)

        value.healthAccessPending = false
        value.healthReady = false
        XCTAssertEqual(HealthLinkResolver.consume(inbox, in: value), .wait)
        XCTAssertNotNil(inbox.pendingHealth)
        value.healthHasError = true
        XCTAssertEqual(HealthLinkResolver.resolve(inbox.pendingHealth, in: value), .unavailable)

        value.healthHasError = false
        value.healthReady = true
        XCTAssertEqual(HealthLinkResolver.consume(inbox, in: value), .open(.visit(visitID)))
        XCTAssertNil(inbox.pendingHealth)
    }

    // HE-N: a rejected link is consumed and cannot fire later without the user opening it again.
    func testRejectedLinkIsNotReplayedAfterContextChanges() {
        let inbox = WidgetRouteInbox()
        let url = HealthLink.visitURL(babyID: babyID, visitID: missingID)
        inbox.receive(url)
        XCTAssertEqual(HealthLinkResolver.consume(inbox, in: makeContext(records: [])), .unavailable)
        XCTAssertNil(inbox.pendingHealth)

        let laterContext = makeContext(records: [visitRecord(id: missingID)])
        XCTAssertEqual(HealthLinkResolver.consume(inbox, in: laterContext), .wait)
        XCTAssertNil(inbox.pendingHealth)

        inbox.receive(url)
        XCTAssertEqual(HealthLinkResolver.consume(inbox, in: laterContext), .open(.visit(missingID)))
        XCTAssertNil(inbox.pendingHealth)
    }

    private func makeContext(
        access: MalyshPro.Access = .free,
        storeReady: Bool = true,
        hasBlockingPresentation: Bool = false,
        healthAccessPending: Bool = false,
        healthReady: Bool = true,
        healthHasError: Bool = false,
        records: [HealthRecord] = []
    ) -> HealthLinkContext {
        HealthLinkContext(
            access: access,
            storeReady: storeReady,
            hasBlockingPresentation: hasBlockingPresentation,
            healthAccessPending: healthAccessPending,
            selectedBabyID: babyID,
            healthBabyID: babyID,
            healthReady: healthReady,
            healthHasError: healthHasError,
            records: records
        )
    }

    private func resolve(_ link: HealthLink?, in context: HealthLinkContext) -> HealthLinkResolution {
        HealthLinkResolver.resolve(link, in: context)
    }

    private func resolve(access: MalyshPro.Access, records: [HealthRecord]) -> HealthLinkResolution {
        HealthLinkResolver.resolve(
            visitLink(visitID), in: makeContext(access: access, records: records)
        )
    }

    private func visitLink(_ id: UUID, diary: UUID? = nil) -> HealthLink? {
        HealthLink(url: HealthLink.visitURL(babyID: diary ?? babyID, visitID: id))
    }

    private func vaccinationLink(_ id: UUID, diary: UUID? = nil) -> HealthLink? {
        let scheme = AppConfiguration.widgetURLScheme
        let url = URL(
            string: "\(scheme)://health/vaccinations/\(id.uuidString)?baby=\((diary ?? babyID).uuidString)"
        )!
        return HealthLink(url: url)
    }

    private func visitRecord(id: UUID = UUID(), diary: UUID? = nil) -> HealthRecord {
        HealthRecord(
            id: id, babyID: diary ?? babyID,
            body: .visit(MedicalVisit(title: "Визит", start: Date(timeIntervalSince1970: 1_800_000_000)))
        )
    }
}
