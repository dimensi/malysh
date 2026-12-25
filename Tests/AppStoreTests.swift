import CloudKit
import CoreData
@testable import Malysh
import XCTest

@MainActor
final class AppStoreTests: XCTestCase {
    func testUnwrittenCloudIntentDoesNotSurviveRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        original.storeAccountProvider = { "account-A" }
        try await original.load()
        let baby = Baby(name: "Сохранённый дневник")
        try original.saveBaby(baby)
        try await original.switchCloud(to: false)
        try await original.closeStoresForTesting()
        let proofURL = directory.appendingPathComponent(DiaryStoreOwnership.filename)
        let proof = try JSONDecoder().decode(DiaryStoreOwnership.self, from: Data(contentsOf: proofURL))
        try proof.withCloudRequested(nil).write(in: directory)

        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        XCTAssertTrue(store.ready)
        XCTAssertNil(persistence.durableCloudRequest)
        try FileManager.default.removeItem(at: proofURL)
        try FileManager.default.createDirectory(at: proofURL, withIntermediateDirectories: false)
        store.requestCloud(true)
        XCTAssertNotNil(store.cloudSwitchFailure)
        let completed = expectation(description: "retry with an unwritable ownership proof")
        var done = false
        store.watchSnapshotDidChange = {
            if !done, !store.cloudSwitchInProgress, store.cloudSwitchFailure != nil {
                done = true
                completed.fulfill()
            }
        }
        await store.retryRestoration()
        await fulfillment(of: [completed], timeout: 10)
        XCTAssertFalse(store.cloudRequested)
        XCTAssertFalse(persistence.cloudEnabled)
        XCTAssertNil(persistence.durableCloudRequest)
        XCTAssertEqual(try persistence.babies(), [baby])
        store.watchSnapshotDidChange = nil
        try await persistence.closeStoresForTesting()
    }

    func testDeferredInvitationDoesNotBlockExistingOfflineDiary() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Доступный дневник")
        try persistence.saveBaby(baby)
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        store.pendingInvitationForTesting = true
        XCTAssertFalse(store.cloudRequested)
        XCTAssertEqual(store.launchState, .diary)
        XCTAssertEqual(store.babies.map(\.id), [baby.id])
    }

    func testConfirmedAccountDenialSuspendsBoundStoresButNotLocal() async throws {
        for cloudEnabled in [true, false] {
            for status in [CKAccountStatus.noAccount, .restricted] {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: directory) }
                let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
                persistence.storeAccountProvider = { "account-A" }
                try await persistence.load()
                let baby = Baby(name: "Подтверждённый дневник")
                try persistence.saveBaby(baby)
                try await persistence.switchCloud(to: true)
                if !cloudEnabled {
                    try await persistence.switchCloud(to: false)
                }
                let store = AppStore(persistence: persistence)
                await store.load(checkCloudAccount: false)
                var invalidations = 0
                persistence.cloudAccountDidChange = { _ in
                    invalidations += 1
                    store.handleCloudAccountChange()
                }
                let container = persistence.container
                await store.applyAccountStatusForTesting(.failure(
                    NSError(domain: CKErrorDomain, code: CKError.networkUnavailable.rawValue)
                ))
                XCTAssertTrue(persistence.isLoaded, "A transient error must not be treated as sign-out")
                XCTAssertTrue(store.ready)
                await store.applyAccountStatusForTesting(.success(status))
                XCTAssertFalse(persistence.isLoaded)
                XCTAssertFalse(store.ready)
                XCTAssertEqual(invalidations, 1)
                await persistence.waitForAccountInvalidation()
                XCTAssertTrue(container.persistentStoreCoordinator.persistentStores.isEmpty)
            }
        }

        let local = Persistence(inMemory: true)
        let localStore = AppStore(persistence: local)
        await localStore.load(checkCloudAccount: false)
        await localStore.applyAccountStatusForTesting(.success(.noAccount))
        XCTAssertTrue(local.isLoaded)
        XCTAssertTrue(localStore.ready)
    }

    func testConfirmedDenialDuringStoreReopenInvalidatesOnlyOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        try await persistence.switchCloud(to: true)
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        var invalidations = 0
        persistence.cloudAccountDidChange = { _ in
            invalidations += 1
            store.handleCloudAccountChange()
        }
        let entered = expectation(description: "store reopen is suspended before attach")
        var continuation: CheckedContinuation<Void, Never>?
        persistence.beforeStoreOpen = { enabled in
            guard !enabled else { return }
            await withCheckedContinuation {
                continuation = $0
                entered.fulfill()
            }
        }
        let switching = Task { try await persistence.switchCloud(to: false) }
        await fulfillment(of: [entered], timeout: 5)
        await store.applyAccountStatusForTesting(.failure(
            NSError(domain: CKErrorDomain, code: CKError.networkUnavailable.rawValue)
        ))
        XCTAssertFalse(persistence.isStoreAuthorizationUnavailable)
        await store.applyAccountStatusForTesting(.success(.restricted))
        await store.applyAccountStatusForTesting(.success(.restricted))
        XCTAssertTrue(persistence.isStoreAuthorizationUnavailable)
        XCTAssertEqual(invalidations, 1)
        try XCTUnwrap(continuation).resume()
        do {
            try await switching.value
            XCTFail("The previous account generation must not reopen")
        } catch {}
        await persistence.waitForAccountInvalidation()
        XCTAssertFalse(persistence.isLoaded)
        XCTAssertFalse(store.ready)
    }

    func testCloudSwitchDistinguishesSignOutFromUnconfirmedAccount() async throws {
        for noAccount in [true, false] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let persistence = Persistence(directory: directory)
            persistence.storeAccountProvider = {
                if noAccount {
                    throw Persistence.Failure.noAccount
                }
                throw CocoaError(.fileReadUnknown)
            }
            let store = AppStore(persistence: persistence)
            await store.load(checkCloudAccount: false)
            let completed = expectation(description: "cloud failure resolved")
            var done = false
            store.watchSnapshotDidChange = {
                if !done, !store.cloudSwitchInProgress, store.cloudSwitchFailure != nil {
                    done = true
                    completed.fulfill()
                }
            }
            store.requestCloud(true)
            await fulfillment(of: [completed], timeout: 10)
            XCTAssertEqual(
                store.cloudSwitchFailure,
                noAccount ? "Войдите в iCloud в настройках iPhone." : "Не удалось включить iCloud. Повторите попытку."
            )
            XCTAssertTrue(store.ready)
            XCTAssertFalse(persistence.cloudEnabled)
            store.watchSnapshotDidChange = nil
            try await persistence.closeStoresForTesting()
        }
    }

    // DA/K: a crash after ownership commit must not lose the pending cloud request.
    func testCommittedCloudRequestIsRestoredAtColdStartup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        original.storeAccountProvider = { "account-A" }
        try await original.load()
        let baby = Baby(name: "Данные после включения")
        try original.saveBaby(baby)
        try await original.switchCloud(to: true)
        try await original.closeStoresForTesting()

        // The preference has not yet been saved by AppStore.
        let resumed = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        resumed.storeAccountProvider = { "account-A" }
        let store = AppStore(persistence: resumed)
        XCTAssertFalse(store.cloudRequested)
        await store.load(checkCloudAccount: false)
        XCTAssertTrue(store.ready)
        XCTAssertTrue(store.cloudRequested)
        XCTAssertTrue(resumed.cloudEnabled)
        XCTAssertEqual(store.babies.map(\.id), [baby.id])
        try await resumed.closeStoresForTesting()

        // An explicit off switch before load must not open mirroring first.
        let cancelling = Persistence(directory: directory, cloudEnabled: true) { description in
            guard description.cloudKitContainerOptions != nil else { return }
            description.cloudKitContainerOptions = nil
            if description.url?.lastPathComponent == "Malysh-shared.sqlite" {
                description.url = directory
            }
        }
        cancelling.storeAccountProvider = { "account-A" }
        try await cancelling.switchCloud(to: false)
        XCTAssertFalse(cancelling.hasDurableCloudRequest)
        try await cancelling.closeStoresForTesting()
        // Even a stale preference of true cannot override the durable off.
        let disabled = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        disabled.storeAccountProvider = { "account-A" }
        let disabledStore = AppStore(persistence: disabled)
        await disabledStore.load(checkCloudAccount: false)
        XCTAssertTrue(disabledStore.ready)
        XCTAssertFalse(disabledStore.cloudRequested)
        XCTAssertFalse(disabled.cloudEnabled)
        XCTAssertEqual(try disabled.babies(), [baby])
        try await disabled.closeStoresForTesting()
    }

    func testNewLocalRequestCancelsUncommittedCloudSwitch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        let baby = Baby(name: "Локальный дневник")
        try persistence.saveBaby(baby)
        try await store.refresh()
        let completed = expectation(description: "newer local request applied")
        var done = false
        store.watchSnapshotDidChange = {
            if !done, !store.cloudSwitchInProgress, !store.cloudRequested {
                done = true
                completed.fulfill()
            }
        }
        persistence.beforeCloudPairCommit = { _ in store.requestCloud(false) }
        store.requestCloud(true)
        await fulfillment(of: [completed], timeout: 10)
        XCTAssertFalse(store.cloudRequested)
        XCTAssertFalse(persistence.cloudEnabled)
        XCTAssertEqual(persistence.confirmedStoreOwnership?.scope, .local)
        XCTAssertEqual(try persistence.babies(), [baby])
        try await persistence.closeStoresForTesting()
    }

    func testNewLocalRequestAfterCommitTurnsOffMirroring() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        let baby = Baby(name: "Дневник после фиксации")
        try persistence.saveBaby(baby)
        try await store.refresh()
        let completed = expectation(description: "newer local request finishes after commit")
        var done = false
        store.watchSnapshotDidChange = {
            if !done, !store.cloudSwitchInProgress, !store.cloudRequested, !persistence.cloudEnabled {
                done = true
                completed.fulfill()
            }
        }
        var requested = false
        persistence.afterQuarantinedFileRemoved = {
            guard !requested else { return }
            requested = true
            store.requestCloud(false)
        }
        store.requestCloud(true)
        await fulfillment(of: [completed], timeout: 10)
        XCTAssertTrue(requested)
        XCTAssertEqual(persistence.confirmedStoreOwnership?.scope, .cloud)
        XCTAssertEqual(persistence.durableCloudRequest, false)
        XCTAssertEqual(try persistence.babies(), [baby])
        try await persistence.closeStoresForTesting()
    }

    func testRuntimeCloudRequestWinsOverStaleDurableOffAtStartup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        original.storeAccountProvider = { "account-A" }
        try await original.load()
        let baby = Baby(name: "Существующий дневник")
        try original.saveBaby(baby)
        try await original.switchCloud(to: true)
        try await original.switchCloud(to: false)
        try await original.closeStoresForTesting()

        let resumed = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        resumed.storeAccountProvider = { "account-A" }
        let store = AppStore(persistence: resumed)
        let completed = expectation(description: "runtime request switches cloud on")
        var done = false
        store.watchSnapshotDidChange = {
            if !done, !store.cloudSwitchInProgress, store.cloudRequested, resumed.cloudEnabled {
                done = true
                completed.fulfill()
            }
        }
        store.requestCloud(true)
        await store.load(checkCloudAccount: false)
        await fulfillment(of: [completed], timeout: 10)
        XCTAssertTrue(store.cloudRequested)
        XCTAssertEqual(resumed.durableCloudRequest, true)
        XCTAssertEqual(try resumed.babies(), [baby])
        try await resumed.closeStoresForTesting()
    }

    func testRuntimeOffRequestPreventsMirroringDuringColdStartup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        original.storeAccountProvider = { "account-A" }
        try await original.load()
        let baby = Baby(name: "Локальная работа")
        try original.saveBaby(baby)
        try await original.switchCloud(to: true)
        try await original.closeStoresForTesting()

        let resumed = Persistence(directory: directory, cloudEnabled: true) { description in
            guard description.cloudKitContainerOptions != nil else { return }
            description.cloudKitContainerOptions = nil
            if description.url?.lastPathComponent == "Malysh-shared.sqlite" {
                description.url = directory
            }
        }
        resumed.storeAccountProvider = { "account-A" }
        let store = AppStore(persistence: resumed)
        store.requestCloud(false)
        await store.load(checkCloudAccount: false)
        XCTAssertTrue(store.ready)
        XCTAssertFalse(store.cloudRequested)
        XCTAssertFalse(resumed.cloudEnabled)
        XCTAssertEqual(resumed.durableCloudRequest, false)
        XCTAssertEqual(try resumed.babies(), [baby])
        try await resumed.closeStoresForTesting()
    }

    func testColdRequestFromOtherAccountCannotChangeOwnerIntent() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        original.storeAccountProvider = { "account-A" }
        try await original.load()
        let baby = Baby(name: "Данные A")
        try original.saveBaby(baby)
        try await original.switchCloud(to: true)
        try await original.switchCloud(to: false)
        try await original.closeStoresForTesting()
        let proofURL = directory.appendingPathComponent(DiaryStoreOwnership.filename)
        let proof = try Data(contentsOf: proofURL)

        let resumed = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        resumed.storeAccountProvider = { "account-B" }
        let cache = WidgetSnapshotStore(directory: directory.appendingPathComponent("Widget"))
        _ = try cache.write(WidgetSnapshot(baby: baby, events: []))
        XCTAssertEqual(try cache.read()?.babyID, baby.id)
        let store = AppStore(persistence: resumed, widgetSnapshotStore: cache)
        store.requestCloud(true)
        await store.load(checkCloudAccount: false)
        XCTAssertFalse(store.ready)
        XCTAssertFalse(store.cloudRequested)
        let cleared = try XCTUnwrap(cache.read())
        XCTAssertNil(cleared.babyID)
        XCTAssertNil(cleared.babyName)
        XCTAssertEqual(try Data(contentsOf: proofURL), proof)
        resumed.handleAccountChanged()
        resumed.storeAccountProvider = { "account-A" }
        await resumed.waitForAccountInvalidation()
        await store.load(checkCloudAccount: false)
        XCTAssertTrue(store.ready)
        XCTAssertFalse(store.cloudRequested)
        XCTAssertFalse(resumed.cloudEnabled)
        XCTAssertEqual(try resumed.babies(), [baby])
        try await resumed.closeStoresForTesting()
    }

    func testColdRequestDoesNotSurviveAccountSignalBeforeProofRead() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        original.storeAccountProvider = { "account-A" }
        try await original.load()
        let baby = Baby(name: "Данные A")
        try original.saveBaby(baby)
        try await original.switchCloud(to: true)
        try await original.switchCloud(to: false)
        try await original.closeStoresForTesting()
        let proofURL = directory.appendingPathComponent(DiaryStoreOwnership.filename)
        let proof = try Data(contentsOf: proofURL)

        let resumed = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        resumed.storeAccountProvider = { "account-A" }
        let store = AppStore(persistence: resumed)
        resumed.cloudAccountDidChange = { _ in store.handleCloudAccountChange() }
        store.requestCloud(true)
        resumed.handleAccountChanged()
        await store.load(checkCloudAccount: false)
        XCTAssertTrue(store.ready)
        XCTAssertFalse(store.cloudRequested)
        XCTAssertFalse(resumed.cloudEnabled)
        XCTAssertEqual(try Data(contentsOf: proofURL), proof)
        XCTAssertEqual(try resumed.babies(), [baby])
        try await resumed.closeStoresForTesting()
    }

    func testNewCloudRequestWinsDuringOldDisable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var duringLocalOpen: (() -> Void)?
        let persistence = Persistence(directory: directory) { description in
            if description.cloudKitContainerOptions != nil {
                description.cloudKitContainerOptions = nil
            } else {
                duringLocalOpen?()
            }
        }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        let baby = Baby(name: "Включение после отключения")
        try persistence.saveBaby(baby)
        try await persistence.switchCloud(to: true)
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        let completed = expectation(description: "newer cloud request finishes")
        var requested = false
        var done = false
        store.watchSnapshotDidChange = {
            if requested, !done, !store.cloudSwitchInProgress, store.cloudRequested, persistence.cloudEnabled {
                done = true
                completed.fulfill()
            }
        }
        duringLocalOpen = {
            guard !requested else { return }
            requested = true
            store.requestCloud(true)
        }
        store.requestCloud(false)
        await fulfillment(of: [completed], timeout: 10)
        XCTAssertTrue(requested)
        XCTAssertEqual(persistence.durableCloudRequest, true)
        XCTAssertEqual(try persistence.babies(), [baby])
        try await persistence.closeStoresForTesting()
    }

    func testAccountChangeHidesProjectionUntilOwnershipIsReconfirmed() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        let baby = Baby(name: "Записи A")
        try persistence.saveBaby(baby)
        try await store.refresh()
        try await persistence.switchCloud(to: true)
        try await store.refresh()
        XCTAssertEqual(store.babies.map(\.id), [baby.id])
        await store.checkAccount()
        XCTAssertTrue(persistence.isLoaded)
        XCTAssertEqual(persistence.currentUserRecordName, "account-A")
        persistence.cloudAccountDidChange = { _ in store.handleCloudAccountChange() }

        persistence.handleAccountChanged()
        XCTAssertFalse(store.ready)
        XCTAssertEqual(store.launchState, .loadFailed)
        XCTAssertTrue(store.babies.isEmpty)
        XCTAssertTrue(store.visibleBabies.isEmpty)
        XCTAssertTrue(store.eventsByID.isEmpty)
        await persistence.waitForAccountInvalidation()
    }

    func testAccountChangeDuringBootstrapCannotPublishOldProjection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        try persistence.saveBaby(Baby(name: "Дневник A"))
        let store = AppStore(persistence: persistence)
        persistence.cloudAccountDidChange = { _ in store.handleCloudAccountChange() }
        store.beforeInitialHealthWait = {
            XCTAssertFalse(persistence.rememberCurrentUserRecordName("account-B"))
        }

        await store.load(checkCloudAccount: false)
        XCTAssertFalse(store.ready)
        XCTAssertTrue(store.loadFailed)
        XCTAssertTrue(store.babies.isEmpty)
        XCTAssertTrue(store.eventsByID.isEmpty)
        await persistence.waitForAccountInvalidation()
    }

    // DA/H: a suspended overlay read must not finish bootstrapping outputs
    // after the account change has already redacted the old projection.
    func testAccountChangeDuringInitialOverlayDoesNotResumeBootstrapOutputs() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory, cloudEnabled: true) { $0.cloudKitContainerOptions = nil }
        persistence.storeAccountProvider = { "account-A" }
        try await persistence.load()
        try persistence.saveBaby(Baby(name: "Дневник A"))
        let store = AppStore(persistence: persistence)
        persistence.cloudAccountDidChange = { _ in store.handleCloudAccountChange() }
        var outputCount = 0
        var redactedCount: Int?
        store.watchSnapshotDidChange = { outputCount += 1 }
        store.pendingPartnerEventsLoader = {
            persistence.handleAccountChanged()
            redactedCount = outputCount
            return []
        }

        await store.load(checkCloudAccount: false)
        XCTAssertFalse(store.ready)
        XCTAssertTrue(store.babies.isEmpty)
        XCTAssertNotNil(redactedCount)
        XCTAssertEqual(outputCount, redactedCount)
        await persistence.waitForAccountInvalidation()
    }

    func testUnresolvedSharedAccessDoesNotExposeProjectionOrLoseItOnRecovery() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let local = Baby(name: "Личный")
        try persistence.saveBaby(local)
        let shared = Baby(name: "Семейный")
        try insertSharedBaby(shared, persistence: persistence)
        var access: DiaryAccessDecision = .readWrite
        persistence.sharedAccessOverride = { _ in access }
        let event = CareEvent(babyID: shared.id, kind: .diaper)
        try persistence.saveEvent(event)
        let store = AppStore(persistence: persistence)
        await store.load(checkCloudAccount: false)
        XCTAssertEqual(Set(store.babies.map(\.id)), [local.id, shared.id])
        XCTAssertNotNil(store.eventsByID[event.id])

        access = .resolving
        try store.refreshAccess()
        XCTAssertEqual(store.babies.map(\.id), [local.id])
        XCTAssertFalse(store.visibleBabies.contains { $0.id == shared.id })
        XCTAssertNil(store.eventsByID[event.id])
        XCTAssertThrowsError(try persistence.events(babyID: shared.id))

        access = .readWrite
        try await store.refresh()
        XCTAssertEqual(Set(store.babies.map(\.id)), [local.id, shared.id])
        XCTAssertEqual(store.eventsByID[event.id], event)
        XCTAssertEqual(try persistence.events(babyID: shared.id), [event])

        // DA: a UUID shared by two physical roots is ambiguous even if each
        // would be writable by itself. Never borrow one root's authorization.
        try insertSharedBaby(Baby(id: local.id, name: "Другой корень"), persistence: persistence)
        try await store.refresh()
        XCTAssertEqual(store.visibleBabies.map(\.id), [shared.id])
        try store.refreshAccess()
        XCTAssertEqual(store.visibleBabies.map(\.id), [shared.id])
        XCTAssertEqual(try persistence.diaryAccess(babyID: local.id), .resolving)
        XCTAssertThrowsError(try persistence.baby(id: local.id))
        XCTAssertThrowsError(try persistence.localDeletionTarget(id: local.id))
        XCTAssertThrowsError(try persistence.saveEvent(CareEvent(babyID: local.id, kind: .diaper)))
        XCTAssertEqual(try persistence.events(babyID: shared.id), [event])
    }

    #if DEBUG
        // HE-SYNC: a delayed roster ACK cannot erase a revoke queued after CloudKit succeeds.
        func testHealthAccessRevocationRetriesAfterRelaunchOnlyForOwner() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let configuration = try PartnerPushConfiguration(
                endpoint: XCTUnwrap(URL(string: "https://example.invalid")), environment: "sandbox"
            )
            let owner = "owner"
            let diary = PartnerPushDiary(id: UUID().uuidString, shareRecordName: "share", zoneName: "zone",
                                         ownerRecordName: owner, isOwner: true)
            let context = HealthSyncContext(
                membership: PartnerPushMembership(diary: diary, account: owner, roster: nil),
                configuration: configuration, container: CKContainer(identifier: AppConfiguration.cloudKitContainer)
            )
            let key = Data(repeating: 42, count: 32)
            let staleKey = Data(repeating: 41, count: 32)
            let loadKey: (String) throws -> Data? = { $0 == context.channel + ".start" ? key : nil }
            let rosterStarted = AsyncStream<Void>.makeStream()
            let rosterAck = AsyncStream<Void>.makeStream()
            var attempts: [Bool] = []
            var queue: HealthAccessUpdates? = HealthAccessUpdates(
                configuration: configuration, directory: directory, loadKey: loadKey
            ) { _, _, revoke in
                attempts.append(revoke)
                if revoke {
                    throw HealthSyncError.network
                }
                rosterStarted.continuation.finish()
                for await _ in rosterAck.stream {}
            }
            queue?.enqueue([context], revoke: false)
            await queue?.waitForIdle()
            XCTAssertTrue(attempts.isEmpty)

            queue?.setAccount(owner)
            for await _ in rosterStarted.stream {}
            queue?.enqueue([context], revoke: true)
            queue?.enqueue([context], revoke: false)
            rosterAck.continuation.finish()
            await queue?.waitForIdle()
            XCTAssertEqual(attempts, [false, true])
            queue = nil

            // A key can disappear after the request was durably enqueued.
            // That is not a successful revocation and must not drop the queue.
            let missingKey = HealthAccessUpdates(
                configuration: configuration, directory: directory, loadKey: { _ in nil }
            ) { _, _, _ in
                XCTFail("A request without a key cannot reach the relay")
            }
            missingKey.setAccount(owner)
            await missingKey.waitForIdle()

            var triedKeys: [Data] = []
            let relaunched = HealthAccessUpdates(configuration: configuration, directory: directory) { channel in
                switch channel {
                case context.channel: staleKey
                case context.channel + ".rotation": key
                default: nil
                }
            } updateAccess: { context, loadedKey, revoke in
                XCTAssertEqual(context.membership.account, owner)
                triedKeys.append(loadedKey)
                if loadedKey == staleKey {
                    throw HealthSyncError.code
                }
                attempts.append(revoke)
            }
            relaunched.setAccount(owner)
            relaunched.setAccount("different-owner")
            await relaunched.waitForIdle()
            XCTAssertEqual(attempts, [false, true])
            relaunched.setAccount(owner)
            await relaunched.waitForIdle()
            XCTAssertEqual(attempts, [false, true, true])
            XCTAssertEqual(triedKeys, [staleKey, key])
            relaunched.setActive(true)
            await relaunched.waitForIdle()
            XCTAssertEqual(attempts, [false, true, true])
        }
    #endif

    // H: a cold bootstrap can read the share before its participants are available.
    func testSameAccountVerificationRefreshesFamilyAfterBootstrap() async throws {
        let persistence = Persistence(inMemory: true)
        try await persistence.load()
        let baby = Baby(name: "Семейный малыш")
        try persistence.saveBaby(baby)
        let account = "dad"
        persistence.rememberCurrentUserRecordName(account)
        let store = AppStore(persistence: persistence)
        let owner = FamilyMember(id: "owner", name: "Алексей", role: "Папа",
                                 acceptance: .accepted, isCurrentUser: true, isOwner: true)
        let ownerOnly = FamilySnapshot(isOwner: true, members: [owner])
        store.testingFamily = ownerOnly
        await store.load(checkCloudAccount: false)
        XCTAssertTrue(store.ready)
        XCTAssertEqual(store.selectedID, baby.id)
        XCTAssertEqual(store.family, ownerOnly)

        let participant = FamilyMember(id: "participant-1", name: "Анна", role: "Мама",
                                       acceptance: .accepted, isCurrentUser: false)
        let completeFamily = FamilySnapshot(isOwner: true, members: [owner, participant])
        store.testingFamily = completeFamily
        var publishedFamily: FamilySnapshot?
        store.watchSnapshotDidChange = { [weak store] in publishedFamily = store?.family }

        store.applyVerifiedPartnerAccount(account, previous: account)

        XCTAssertEqual(store.family, completeFamily)
        XCTAssertEqual(publishedFamily, completeFamily)

        store.testingFamily = ownerOnly
        publishedFamily = nil
        store.applyVerifiedPartnerAccount(account, previous: account)

        XCTAssertEqual(store.family, ownerOnly)
        XCTAssertEqual(publishedFamily, ownerOnly)
    }

    // H: a persisted presentation must survive incomplete reads but not a confirmed loss of access.
    func testSettingsFamilyRosterAcrossRelaunchAndRevalidation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let diary = UUID()
        let owner = FamilyMember(id: "owner", name: "Алексей", role: "Папа", acceptance: .accepted, isCurrentUser: true)
        let partner = FamilyMember(id: "record-name-not-for-disk", name: "Анна", role: "Мама",
                                   acceptance: .accepted, isCurrentUser: false)
        let full = FamilySnapshot(isOwner: true, members: [owner, partner])
        let partial = FamilySnapshot(isOwner: true, members: [owner])
        var cache = FamilyRosterCache(directory: directory)
        cache.reconcile(account: "dad", diaryID: diary, sharedStore: false, read: .success(full), imported: true)
        let json = try String(contentsOf: directory.appendingPathComponent("roster.json"), encoding: .utf8)
        XCTAssertFalse(json.contains(partner.id))
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        cache = FamilyRosterCache(directory: directory)
        XCTAssertNil(cache.fallback(account: nil, diaryID: diary, live: nil))
        XCTAssertNil(cache.fallback(account: "other-account", diaryID: diary, live: nil))
        XCTAssertNil(cache.fallback(account: "dad", diaryID: UUID(), live: nil))
        cache.reconcile(account: "dad", diaryID: diary, sharedStore: false, read: .success(partial), imported: false)
        cache.reconcile(account: "dad", diaryID: diary, sharedStore: false,
                        read: .failure(CocoaError(.fileReadUnknown)), imported: true)
        let saved = try XCTUnwrap(cache.fallback(account: "dad", diaryID: diary, live: partial))
        XCTAssertEqual(saved.map(\.name), ["Алексей", "Анна"])
        XCTAssertFalse(saved.contains(where: \.canEdit))

        let renamedOwner = FamilyMember(id: owner.id, name: "Саша", role: owner.role,
                                        acceptance: owner.acceptance, isCurrentUser: true)
        let renamed = FamilySnapshot(isOwner: true, members: [renamedOwner, partner])
        let pendingPartner = FamilyMember(id: "pending-1", name: "", role: "Родитель",
                                          acceptance: .pending, isCurrentUser: false)
        let pending = FamilySnapshot(isOwner: true, members: [owner, pendingPartner])
        XCTAssertNil(cache.fallback(account: "dad", diaryID: diary, live: renamed))
        XCTAssertEqual(cache.fallback(account: "dad", diaryID: diary, live: pending)?.last?.name, "Анна")
        cache.reconcile(account: "dad", diaryID: diary, sharedStore: false, read: .success(pending), imported: true)
        XCTAssertNil(cache.fallback(account: "dad", diaryID: diary, live: full))

        cache.reconcile(account: "dad", diaryID: diary, sharedStore: false, read: .success(partial), imported: true)
        XCTAssertNil(cache.fallback(account: "dad", diaryID: diary, live: partial))
        XCTAssertNil(cache.fallback(account: "dad", diaryID: diary, live: full))
        XCTAssertEqual(cache.entry?.rows.map(\.name), ["Алексей"])
        cache.reconcile(account: "dad", diaryID: diary, sharedStore: false, read: .success(nil), imported: true)
        XCTAssertNil(FamilyRosterCache(directory: directory).entry)

        cache.reconcile(account: "dad", diaryID: diary, sharedStore: false, read: .success(full), imported: true)
        XCTAssertTrue(cache.discardForAccountChange(to: "other-account"))
        XCTAssertNil(FamilyRosterCache(directory: directory).entry)
    }

    // SO: an open editor must not overwrite imported stool details or recreate a deleted diaper.
    // FR: the same guard keeps the reminder exclusion of a stored feed.
    func testStoredEditRejectsImportedChangesAndDeletion() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        let partner = EventAuthor(id: "user-other")
        let event = try XCTUnwrap(store.diaper(.dirty))
        var original = try XCTUnwrap(store.selectedEvent(id: event.id))
        let canonicalCreator = original.createdBy
        original.createdBy = partner // Simulate the creator recovered for display from CloudKit metadata.
        var draft = original
        draft.note = "Заметка"
        try store.save(draft, replacing: original)

        original = try XCTUnwrap(store.selectedEvent(id: event.id))
        XCTAssertEqual(original.note, draft.note)
        XCTAssertEqual(original.createdBy, canonicalCreator)

        var imported = original
        imported.stoolDetails = StoolDetails(containsBlood: true)
        imported.lastEditedBy = partner
        try persistence.saveEvent(imported)
        try await store.refresh()
        draft = original
        draft.note = "Устаревшая правка"
        XCTAssertThrowsError(try persistence.saveEvent(draft, replacing: original)) {
            XCTAssertEqual($0 as? ChildProfileError, .conflict)
        }
        XCTAssertThrowsError(try store.save(draft, replacing: original)) {
            XCTAssertEqual($0 as? ChildProfileError, .conflict)
        }
        XCTAssertEqual(try persistence.event(id: event.id, babyID: baby.id), imported)

        original = try XCTUnwrap(store.selectedEvent(id: event.id))
        XCTAssertEqual(original.stoolDetails?.containsBlood, true)
        draft = original
        draft.note = "Правка удалённой записи"
        try persistence.deleteEvent(id: event.id)
        try await store.refresh()
        XCTAssertNil(store.selectedEvent(id: event.id))
        XCTAssertThrowsError(try persistence.saveEvent(draft, replacing: original)) {
            XCTAssertEqual($0 as? ChildProfileError, .conflict)
        }
        XCTAssertThrowsError(try store.save(draft, replacing: original)) {
            XCTAssertEqual($0 as? ChildProfileError, .conflict)
        }
        XCTAssertNil(try persistence.event(id: event.id, babyID: baby.id))

        // FR: an imported exclusion moves the interval off the feed, a stale editor cannot undo it
        // or resurrect the deleted feed, and a fresh edit clears the flag again.
        let snack = CareEvent(babyID: baby.id, kind: .bottle, start: Date().addingTimeInterval(-60), volumeML: 30)
        try store.save(snack)
        let opened = try XCTUnwrap(store.selectedEvent(id: snack.id))
        var importedSnack = opened
        importedSnack.excludedFromReminders = true
        importedSnack.lastEditedBy = partner
        try persistence.saveEvent(importedSnack)
        try await store.refresh()
        XCTAssertEqual(store.feedingReminders.target(babyID: baby.id, events: store.events), .inactive(.noFeeding))
        var staleDraft = opened
        staleDraft.note = "Устаревшая правка"
        XCTAssertThrowsError(try store.save(staleDraft, replacing: opened)) {
            XCTAssertEqual($0 as? ChildProfileError, .conflict)
        }
        XCTAssertEqual(try persistence.event(id: snack.id, babyID: baby.id), importedSnack)

        let fresh = try XCTUnwrap(store.selectedEvent(id: snack.id))
        XCTAssertTrue(fresh.excludedFromReminders)
        var cleared = fresh
        cleared.excludedFromReminders = false
        try store.save(cleared, replacing: fresh)
        let savedSnack = try XCTUnwrap(store.selectedEvent(id: snack.id))
        XCTAssertEqual(store.feedingReminders.target(babyID: baby.id, events: store.events), .feeding(
            .init(babyID: baby.id, eventID: savedSnack.id, kind: .bottle,
                  completedAt: savedSnack.feedingReferenceDate, modifiedAt: savedSnack.modifiedAt)
        ))

        let removed = try XCTUnwrap(store.selectedEvent(id: snack.id))
        var deletedDraft = removed
        deletedDraft.note = "Правка удалённой записи"
        try persistence.deleteEvent(id: snack.id)
        try await store.refresh()
        XCTAssertNil(store.selectedEvent(id: snack.id))
        XCTAssertThrowsError(try store.save(deletedDraft, replacing: removed)) {
            XCTAssertEqual($0 as? ChildProfileError, .conflict)
        }
        XCTAssertNil(try persistence.event(id: snack.id, babyID: baby.id))
    }

    // SO/UI: a start correction of a just-created diaper is a local edit of the row the
    // editor copy still matches; it must not report a cross-device conflict.
    func testEditingJustCreatedDiaperAllowsStartCorrection() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        try store.saveFamilyProfile(babyID: baby.id, memberID: "owner", name: "Никита", role: .father)
        let created = try XCTUnwrap(store.diaper(.dirty))
        XCTAssertEqual(try persistence.event(id: created.id, babyID: baby.id)?.createdBy?.id, "owner")

        // Between create and edit the app runs outputs and a history drain; the editor
        // opens from the refreshed projection, exactly like the Today side pane.
        try await store.refresh()
        let original = try XCTUnwrap(store.selectedEvent(id: created.id))
        XCTAssertEqual(original.createdBy?.nameSnapshot, "Никита")
        var draft = original
        draft.start = original.start.addingTimeInterval(-1200)
        draft.end = draft.start
        try store.save(draft, replacing: original)

        let saved = try XCTUnwrap(try persistence.event(id: created.id, babyID: baby.id))
        XCTAssertEqual(saved.start, draft.start)
        XCTAssertGreaterThan(saved.modifiedAt, original.modifiedAt)
        XCTAssertEqual(saved.createdAt, original.createdAt)
        XCTAssertEqual(saved.createdBy?.id, "owner")
        XCTAssertEqual(saved.lastEditedBy?.id, "owner")

        // A background pass rewriting the stored row (mirroring touch, scalar repair)
        // must not turn the next edit into a cross-device conflict when the payload
        // the editor copy was opened from is still the stored one.
        let touched = try XCTUnwrap(try persistence.event(id: created.id, babyID: baby.id))
        let context = persistence.container.newBackgroundContext()
        try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
            request.predicate = NSPredicate(format: "id == %@", created.id as NSUUID)
            let row = try XCTUnwrap(try context.fetch(request).first)
            row.setValue(touched.modifiedAt.addingTimeInterval(1), forKey: "modifiedAt")
            try context.save()
        }
        try await store.refresh()
        let reopened = try XCTUnwrap(store.selectedEvent(id: created.id))
        var correction = reopened
        correction.start = reopened.start.addingTimeInterval(-600)
        correction.end = correction.start
        try store.save(correction, replacing: reopened)
        XCTAssertEqual(try persistence.event(id: created.id, babyID: baby.id)?.start, correction.start)
    }

    func testTimerCompletionAuthorSurvivesLaterEdit() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let baby = try XCTUnwrap(store.baby)
        try store.saveFamilyProfile(babyID: baby.id, memberID: "owner", name: "Никита", role: .father)
        let owner = EventAuthor(id: "owner", nameSnapshot: "Никита", role: .father)
        let partner = EventAuthor(id: "user-other")
        var timer = CareEvent(babyID: baby.id, kind: .sleep, start: Date().addingTimeInterval(-120), createdBy: partner)
        try persistence.saveEvent(timer)
        timer.finish(at: timer.start.addingTimeInterval(60))
        try store.save(timer)
        XCTAssertEqual(try persistence.event(id: timer.id, babyID: baby.id)?.endedBy, owner)

        timer.endedBy = partner
        try persistence.saveEvent(timer)
        timer.endedBy = nil
        timer.note = "Поправка"
        try store.save(timer)
        let edited = try XCTUnwrap(persistence.event(id: timer.id, babyID: baby.id))
        XCTAssertEqual(edited.lastEditedBy, owner)
        XCTAssertEqual(edited.endedBy, partner)
    }

    private func insertSharedBaby(_ baby: Baby, persistence: Persistence) throws {
        let context = persistence.container.viewContext
        let object = NSEntityDescription.insertNewObject(forEntityName: "BabyRecord", into: context)
        try context.assign(object, to: XCTUnwrap(persistence.sharedStore))
        object.setValue(baby.id, forKey: "id")
        object.setValue(baby.name, forKey: "name")
        object.setValue(baby.birthDate, forKey: "birthDate")
        try object.setValue(JSONEncoder().encode(baby), forKey: "payload")
        try context.save()
    }

    func testFirstDiaryCreationIsExplicitAndKeepsItsIdentityAcrossRelaunch() async throws {
        let today = Date()
        for birthday in [nil, today] {
            let persistence = Persistence(inMemory: true)
            let store = AppStore(persistence: persistence)
            XCTAssertEqual(store.launchState, .loading)
            await store.load()
            try await store.refresh()
            XCTAssertEqual(store.launchState, .welcome)
            XCTAssertTrue(try persistence.babies().isEmpty)
            XCTAssertThrowsError(try store.createFirstDiary(name: "", birthDate: today.addingTimeInterval(172_800)))

            try store.createFirstDiary(name: "  Малыш  ", birthDate: birthday)
            let created = try XCTUnwrap(store.baby)
            XCTAssertEqual(store.launchState, .diary)
            XCTAssertEqual(created.name, "Малыш")
            XCTAssertEqual(created.birthDateConfirmed, birthday != nil)
            XCTAssertEqual(created.birthDay, birthday.map { CivilDay(date: $0) })
            XCTAssertEqual(store.inviteSuggestionID, created.id)
            XCTAssertTrue(store.measurements.isEmpty)

            try store.createFirstDiary(name: "Повторное нажатие", birthDate: nil)
            persistence.sharedAccessOverride = { _ in .readWrite }
            try insertSharedBaby(Baby(name: "Другой дневник"), persistence: persistence)
            let reopened = AppStore(persistence: persistence)
            await reopened.load()
            XCTAssertEqual(reopened.launchState, .diary)
            XCTAssertEqual(reopened.baby?.id, created.id)
            XCTAssertTrue(reopened.visibleBabies.contains { $0.id == created.id })
            XCTAssertTrue(reopened.redundantBabies.isEmpty)
            XCTAssertEqual(try persistence.babies().count, 2)
        }
    }

    func testDelayedSharedDiaryArrivalAndRelaunchDoNotSeedPrivateStore() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try await store.refresh()
        XCTAssertNil(store.baby)
        XCTAssertThrowsError(try store.recordWidgetAction(.wetDiaper, babyID: UUID(), commandID: UUID()))
        XCTAssertTrue(try persistence.babies().isEmpty)

        // Simulate delayed rows in the shared Core Data store; no CloudKit call.
        let shared = Baby(name: "Семейный малыш")
        persistence.sharedAccessOverride = { _ in .readWrite }
        try insertSharedBaby(shared, persistence: persistence)
        try await store.refresh()
        XCTAssertEqual(store.launchState, .diary)
        XCTAssertTrue(store.isSharedDiary)
        XCTAssertEqual(store.baby?.id, shared.id)
        XCTAssertEqual(try persistence.babies(), [shared])

        let relaunched = AppStore(persistence: persistence)
        await relaunched.load()
        XCTAssertEqual(relaunched.launchState, .diary)
        XCTAssertEqual(relaunched.baby?.id, shared.id)
        XCTAssertEqual(try persistence.babies(), [shared])
    }

    func testDiaryDeletionAndResetRemoveContentsWithoutReseeding() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        try await persistence.load()
        try persistence.saveBaby(Baby(name: "Малыш"))
        await store.load()
        let starter = try XCTUnwrap(store.baby)
        let named = Baby(name: "Тестовый")
        try persistence.saveBaby(named)
        let event = CareEvent(babyID: starter.id, kind: .diaper, end: Date(), diaperType: .wet)
        try persistence.saveEvent(event)
        let photo = BabyPhoto(babyID: named.id, capturedAt: Date(), addedBy: "owner", pixelWidth: 20, pixelHeight: 30)
        try persistence.savePhoto(photo, imageData: Data([1]), thumbnailData: Data([2]))
        let measurement = ChildMeasurement(babyID: named.id, type: .weight, measuredAt: Date(), value: 4)
        try persistence.saveMeasurement(measurement)
        try await store.refresh()
        store.select(named.id)
        // U: detail and editor lookups must not resolve an event from another diary.
        XCTAssertNil(store.selectedEvent(id: event.id))

        try await store.removeDiaries(.one(named.id, invited: false))
        XCTAssertEqual(store.selectedID, starter.id)
        XCTAssertEqual(store.events.map(\.id), [event.id])
        XCTAssertEqual(store.selectedEvent(id: event.id), store.events.first)
        XCTAssertNil(try persistence.photoData(id: photo.id))
        XCTAssertTrue(try persistence.measurements(babyID: named.id).isEmpty)

        try await store.removeDiaries(.all)
        XCTAssertNil(store.baby)
        XCTAssertTrue(try persistence.babies().isEmpty)
        let relaunched = AppStore(persistence: persistence)
        await relaunched.load()
        XCTAssertEqual(relaunched.launchState, .welcome)
        XCTAssertTrue(try persistence.babies().isEmpty)
        XCTAssertTrue(try persistence.events(babyID: starter.id).isEmpty)
        XCTAssertTrue(store.events.isEmpty)

        try store.createFirstDiary(name: "Новый дневник", birthDate: nil)
        let replacement = try XCTUnwrap(store.baby)
        // L/W: a failed diary switch must not show the old diary under a different child.
        store.diaper(.wet)
        let eventsBeforeFailure = store.events
        let preferenceBeforeFailure = UserDefaults.standard.string(forKey: "selectedBaby")
        for persistentStore in persistence.container.persistentStoreCoordinator.persistentStores {
            try persistence.container.persistentStoreCoordinator.remove(persistentStore)
        }
        XCTAssertThrowsError(try store.selectAndReload(UUID()))
        XCTAssertEqual(store.selectedID, replacement.id)
        XCTAssertEqual(store.baby?.id, replacement.id)
        XCTAssertEqual(store.events, eventsBeforeFailure)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "selectedBaby"), preferenceBeforeFailure)
    }

    // DR: a process interruption after the exact local root was deleted must
    // resume Health cleanup without deleting an unrelated diary.
    func testLocalDiaryDeletionResumesAfterInterruptedCommit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(inMemory: true)
        let health = HealthStore(inMemory: true)
        let store = AppStore(persistence: persistence, healthStore: health, diaryDeletionDirectory: directory)
        await store.load()
        let first = Baby(name: "Первый")
        let second = Baby(name: "Второй")
        try persistence.saveBaby(first)
        try persistence.saveBaby(second)
        try await store.refresh()
        let firstRecord = HealthRecord(
            babyID: first.id, body: .plan(HealthPlanItem(key: "first", title: "First", kind: .exam))
        )
        let secondRecord = HealthRecord(
            babyID: second.id, body: .plan(HealthPlanItem(key: "second", title: "Second", kind: .exam))
        )
        try await health.seedNavigationFixture([firstRecord], babyID: first.id)
        try await health.seedNavigationFixture([secondRecord], babyID: second.id)
        let before = try await health.occupiedDiaries([first.id, second.id])
        XCTAssertEqual(before, [first.id, second.id])
        store.afterLocalDiaryDeletion = { throw Persistence.Failure.diaryChanged }
        do {
            try await store.removeDiaries(.one(first.id, invited: false))
            XCTFail("Simulated interruption must stop before journal confirmation")
        } catch Persistence.Failure.diaryChanged {}
        let interrupted = try XCTUnwrap(DiaryDeletionJournalStore(directory: directory).load())
        XCTAssertEqual(interrupted.targets.first?.phase, .inFlight)
        XCTAssertNil(try persistence.babyObject(id: first.id))
        XCTAssertNotNil(try persistence.babyObject(id: second.id))
        XCTAssertFalse(store.canChangeCloudMode)
        do {
            try await store.removeDiaries(.all)
            XCTFail("A pending exact operation must not be bypassed by a reset")
        } catch Persistence.Failure.diaryChanged {}
        XCTAssertNotNil(try persistence.babyObject(id: second.id))

        let reopened = AppStore(persistence: persistence, healthStore: health, diaryDeletionDirectory: directory)
        await reopened.load()
        XCTAssertTrue(reopened.ready)
        XCTAssertTrue(reopened.canChangeCloudMode)
        XCTAssertNil(try DiaryDeletionJournalStore(directory: directory).load())
        XCTAssertEqual(try Set(persistence.babies().map(\.id)), [second.id])
        let after = try await health.occupiedDiaries([first.id, second.id])
        XCTAssertEqual(after, [second.id])

        reopened.afterLocalDiaryDeletion = { throw Persistence.Failure.diaryChanged }
        do {
            try await reopened.removeDiaries(.one(second.id, invited: false))
            XCTFail("Simulated interruption must leave a pending operation")
        } catch Persistence.Failure.diaryChanged {}
        try await reopened.refresh()
        guard case .restoreFailed = reopened.launchState else {
            return XCTFail("A pending deletion is not an empty, ready-to-create diary")
        }
        try reopened.createFirstDiary(name: "Новый", birthDate: nil)
        XCTAssertTrue(try persistence.babies().isEmpty)
        await reopened.retryRestoration()
        XCTAssertFalse(reopened.hasPendingDiaryDeletion)
        XCTAssertEqual(reopened.launchState, .welcome)

        let resetFirst = Baby(name: "Сброс первый")
        let resetSecond = Baby(name: "Сброс второй")
        try persistence.saveBaby(resetFirst)
        try persistence.saveBaby(resetSecond)
        try await reopened.refresh()
        do {
            try await reopened.removeDiaries(.all)
            XCTFail("An interrupted reset must leave its exact targets in the journal")
        } catch Persistence.Failure.diaryChanged {}
        let resetJournal = try XCTUnwrap(DiaryDeletionJournalStore(directory: directory).load())
        XCTAssertTrue(resetJournal.fullReset)
        XCTAssertEqual(Set(resetJournal.targets.compactMap(\.diaryID)), [resetFirst.id, resetSecond.id])
        let resetRecovery = AppStore(persistence: persistence, healthStore: health, diaryDeletionDirectory: directory)
        await resetRecovery.load()
        XCTAssertNil(try DiaryDeletionJournalStore(directory: directory).load())
        XCTAssertTrue(try persistence.babies().isEmpty)

        let preserved = Baby(name: "Дневник с сохранённым Health")
        try persistence.saveBaby(preserved)
        try await resetRecovery.refresh()
        let preservedRecord = HealthRecord(
            babyID: preserved.id, body: .plan(HealthPlanItem(key: "preserved", title: "Preserved", kind: .exam))
        )
        try await health.seedNavigationFixture([preservedRecord], babyID: preserved.id)
        try await health.preserveAmbiguousDiary(preserved.id)
        do {
            try await resetRecovery.removeDiaries(.all)
            XCTFail("A full reset must report the retained ambiguous Health data")
        } catch Persistence.Failure.diaryDeletionPartial {}
        XCTAssertNil(try DiaryDeletionJournalStore(directory: directory).load())
        XCTAssertTrue(try persistence.babies().isEmpty)
        let retainedHealth = try await health.occupiedDiaries([preserved.id])
        XCTAssertEqual(retainedHealth, [preserved.id])

        // DR/HE-S: replacing the physical root before the deletion preview
        // must not authorize reading or erasing the former root's Health.
        let old = Baby(name: "До замены")
        try persistence.saveBaby(old)
        try await resetRecovery.refresh()
        try resetRecovery.selectAndReload(old.id)
        await health.waitForLoad()
        XCTAssertTrue(health.isReady)
        try await health.create([HealthRecord(babyID: old.id, body: .calendar("RU"))], epoch: health.epoch)
        let root = try XCTUnwrap(persistence.babyObject(id: old.id))
        let context = persistence.container.viewContext
        context.delete(root)
        try context.save()
        try persistence.saveBaby(old)
        XCTAssertNotEqual(try persistence.babyObject(id: old.id)?.objectID, root.objectID)
        let replaced = AppStore(persistence: persistence, healthStore: health, diaryDeletionDirectory: directory)
        await replaced.load()
        try replaced.selectAndReload(old.id)
        await health.waitForLoad()
        XCTAssertTrue(health.records.isEmpty)
        do {
            try await replaced.removeDiaries(.one(old.id, invited: false))
            XCTFail("The replacement cannot authorize a complete purge")
        } catch Persistence.Failure.diaryDeletionPartial {}
        let originalHealth = try await health.occupiedDiaries([old.id])
        XCTAssertEqual(originalHealth, [old.id])
    }

    #if DEBUG
        // DR: a two-zone reset with a lost response must not revoke the second
        // family while its original purge remains uncertain.
        func testCloudDeletionJournalResumesPartialResetWithoutRevokingUntouchedFamily() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let persistence = Persistence(inMemory: true)
            let store = AppStore(persistence: persistence, diaryDeletionDirectory: directory)
            await store.load()
            let identity = DiaryDeletionJournal.Identity(account: "_owner", container: "container", environment: "dev")
            let owner = AppStore.CloudDiaryRemovalIdentity(
                identity: identity, generation: persistence.generation,
                accountToken: persistence.authorBackfillAccountToken
            )
            let endpoint = try XCTUnwrap(URL(string: "https://example.invalid"))
            let installation = UUID()
            func target(_ zone: String, id: UUID = UUID()) -> DiaryDeletionJournal.Target {
                let diary = PartnerPushDiary(id: id.uuidString, shareRecordName: "share-\(zone)", zoneName: zone,
                                             ownerRecordName: identity.account, isOwner: true)
                let registration = DiaryDeletionJournal.RelayRegistration(
                    installationID: installation, registrationID: UUID(), revision: 1,
                    operationID: UUID(), endpoint: endpoint
                )
                return DiaryDeletionJournal.Target(
                    diaryID: id, scope: .privateCloud, zoneName: zone, zoneOwner: "_owner",
                    shareRecordName: diary.shareRecordName, shareChangeTag: "tag", externalDiary: diary,
                    relayRegistration: registration, rosterIssuedAt: 1, rosterEndpoint: endpoint,
                    healthChannel: "channel-\(zone)", healthEndpoint: endpoint, healthVersion: 0,
                    healthMode: .accessOnly, healthRevision: 0, healthKeyMissing: true, healthRiskAccepted: true,
                    relay: .pending, roster: .pending, health: .pending, healthFinal: .pending
                )
            }
            let first = target("zone-A")
            let second = target("zone-B")
            let journal = try DiaryDeletionJournal(identity: identity, fullReset: true, targets: [first, second])
            let probe = CloudDiaryDeletionProbe(first: first.id, second: second.id, account: identity.account)
            probe.expiredRegistration = first.id
            store.cloudDeletionTestHooks = probe.hooks
            let preview = try AppStore.CloudDiaryRemovalPreview(
                owner: owner, fullReset: false, items: [
                    .init(
                        target: first,
                        membership: PartnerPushMembership(diary: XCTUnwrap(first.externalDiary),
                                                          account: identity.account, roster: nil),
                        relayRegistration: first.relayRegistration, health: .missingKey
                    ),
                ]
            )
            do {
                try await store.performCloudDiaryRemoval(preview, healthRiskAccepted: false)
                XCTFail("Missing-key consent is required before any changes")
            } catch Persistence.Failure.diaryChanged {}
            XCTAssertNil(try DiaryDeletionJournalStore(directory: directory).load())
            XCTAssertTrue(probe.purges.isEmpty)
            XCTAssertTrue(probe.fenced.isEmpty)
            do {
                try await store.runCloudDiaryDeletionForTesting(journal, owner: owner, create: true)
                XCTFail("The second purge must lose its response")
            } catch HealthSyncError.network {}

            var saved = try XCTUnwrap(DiaryDeletionJournalStore(directory: directory).load())
            XCTAssertEqual(saved.targets[0].phase, .confirmed)
            XCTAssertEqual(saved.targets[0].relay, .expired)
            XCTAssertEqual(saved.targets[0].registrationOutcome, .expired)
            XCTAssertTrue(saved.targets[0].isComplete)
            XCTAssertEqual(saved.targets[1].phase, .inFlight)
            XCTAssertEqual(probe.rosters, [first.id])
            XCTAssertEqual(probe.relays, [first.id])
            XCTAssertEqual(probe.committedHealth, [first.id])

            let restarted = AppStore(persistence: persistence, diaryDeletionDirectory: directory)
            restarted.cloudDeletionTestHooks = probe.hooks
            do {
                try await restarted.runCloudDiaryDeletionForTesting(saved, owner: owner, create: false)
                XCTFail("A visible original zone does not prove the purge stopped")
            } catch Persistence.Failure.diaryChanged {}
            XCTAssertEqual(probe.purges, [first.id, second.id])
            XCTAssertEqual(probe.rosters, [first.id])

            probe.account = "_other"
            saved = try XCTUnwrap(DiaryDeletionJournalStore(directory: directory).load())
            do {
                try await restarted.runCloudDiaryDeletionForTesting(saved, owner: owner, create: false)
                XCTFail("Another account must not finish the original operation")
            } catch Persistence.Failure.diaryChanged {}
            XCTAssertEqual(probe.relays, [first.id])
            probe.account = identity.account
            probe.absent.insert(second.id)
            try await restarted.runCloudDiaryDeletionForTesting(saved, owner: owner, create: false)
            XCTAssertEqual(
                restarted.errorMessage,
                Persistence.Failure.diaryDeletionCardsUnconfirmed.localizedDescription
            )
            XCTAssertNil(try DiaryDeletionJournalStore(directory: directory).load())
            XCTAssertEqual(probe.purges, [first.id, second.id])
            XCTAssertEqual(probe.rosters, [first.id, second.id])
            XCTAssertEqual(probe.relays, [first.id, second.id])
            XCTAssertEqual(probe.committedHealth, [first.id, second.id])

            // DR: an unavailable version check after a lost prepare ACK is
            // not proof that the Health barrier was never installed.
            let uncertain = target("zone-version")
            let versionProbe = CloudDiaryDeletionProbe(first: uncertain.id, second: UUID(), account: identity.account)
            versionProbe.fenced.insert(uncertain.id)
            versionProbe.failHealthProtocol = true
            restarted.cloudDeletionTestHooks = versionProbe.hooks
            var versionJournal = try DiaryDeletionJournal(identity: identity, targets: [uncertain])
            try versionJournal.beginHealth(uncertain.id, actor: identity)
            do {
                try await restarted.runCloudDiaryDeletionForTesting(versionJournal, owner: owner, create: true)
                XCTFail("A failed version check must remain retryable")
            } catch HealthSyncError.network {}
            let versionPending = try XCTUnwrap(DiaryDeletionJournalStore(directory: directory).load())
            XCTAssertEqual(versionPending.targets[0].phase, .prepared)
            XCTAssertEqual(versionPending.targets[0].health, .inFlight)
            XCTAssertTrue(versionProbe.purges.isEmpty)
            XCTAssertTrue(versionProbe.cancelledHealth.isEmpty)
            versionProbe.failHealthProtocol = false
            restarted.errorMessage = nil
            versionProbe.checkPreflight = {
                let disk = try XCTUnwrap(DiaryDeletionJournalStore(directory: directory).load())
                XCTAssertEqual(disk.targets.first?.phase, .prepared)
                XCTAssertEqual(disk.targets.first?.health, .completed)
            }
            try await restarted.runCloudDiaryDeletionForTesting(versionPending, owner: owner, create: false)
            XCTAssertNil(versionProbe.checkPreflight)
            XCTAssertNil(try DiaryDeletionJournalStore(directory: directory).load())
            XCTAssertEqual(versionProbe.committedHealth, [uncertain.id])
            XCTAssertEqual(
                restarted.errorMessage,
                Persistence.Failure.diaryDeletionCardsUnconfirmed.localizedDescription
            )

            // DR: a delayed prepare can race the status read. Do not advance
            // the journal until the exact abandonment receipt is durable.
            let retired = target("zone-retired")
            let retirement = CloudDiaryDeletionProbe(first: retired.id, second: UUID(), account: identity.account)
            retirement.loseAbandonAck = true
            restarted.cloudDeletionTestHooks = retirement.hooks
            var retirementJournal = try DiaryDeletionJournal(identity: identity, targets: [retired])
            try retirementJournal.beginHealth(retired.id, actor: identity)
            do {
                try await restarted.runCloudDiaryDeletionForTesting(retirementJournal, owner: owner, create: true)
                XCTFail("A missing abandonment ACK is not a local cancellation")
            } catch HealthSyncError.network {}
            let unresolved = try XCTUnwrap(DiaryDeletionJournalStore(directory: directory).load())
            XCTAssertEqual(unresolved.targets[0].health, .inFlight)
            try await restarted.runCloudDiaryDeletionForTesting(unresolved, owner: owner, create: false)
            XCTAssertEqual(retirement.abandoned, [retired.id])
            XCTAssertTrue(retirement.fenced.isEmpty && retirement.purges.isEmpty && retirement.rosters.isEmpty)
            XCTAssertNil(try DiaryDeletionJournalStore(directory: directory).load())
            XCTAssertEqual(restarted.errorMessage, Persistence.Failure.diaryDeletionPartial.localizedDescription)

            // A rejected preflight never sent a CloudKit purge. Restore only
            // its own fence; unlike a timeout, it must not remain in flight.
            let rejected = target("zone-C")
            let rejection = CloudDiaryDeletionProbe(first: rejected.id, second: UUID(), account: identity.account)
            rejection.notSent.insert(rejected.id)
            rejection.failObservationAfterNotSent = true
            restarted.cloudDeletionTestHooks = rejection.hooks
            let rejectedJournal = try DiaryDeletionJournal(identity: identity, targets: [rejected])
            do {
                try await restarted.runCloudDiaryDeletionForTesting(rejectedJournal, owner: owner, create: true)
                XCTFail("An unsent purge must report its preflight error")
            } catch HealthSyncError.network {}
            let afterRejection = try XCTUnwrap(DiaryDeletionJournalStore(directory: directory).load())
            XCTAssertEqual(afterRejection.targets[0].phase, .rejected)
            XCTAssertEqual(rejection.purges, [rejected.id])
            try await restarted.runCloudDiaryDeletionForTesting(afterRejection, owner: owner, create: false)
            XCTAssertEqual(restarted.errorMessage, "Удаление завершено частично. Проверьте оставшиеся данные.")
            XCTAssertTrue(rejection.fenced.isEmpty)
            XCTAssertEqual(rejection.cancelledHealth, [rejected.id])
            XCTAssertTrue(rejection.rosters.isEmpty)
            XCTAssertTrue(rejection.relays.isEmpty)
            XCTAssertEqual(rejection.purges, [rejected.id], "A rejected request must never be resent")
            XCTAssertNil(try DiaryDeletionJournalStore(directory: directory).load())

            // A diary arriving after the preview is not added to the journal
            // and prevents the reset from claiming a complete empty catalogue.
            let last = target("zone-D")
            let changedCatalogue = CloudDiaryDeletionProbe(first: last.id, second: UUID(), account: identity.account)
            changedCatalogue.resetIsComplete = false
            restarted.cloudDeletionTestHooks = changedCatalogue.hooks
            let partial = try DiaryDeletionJournal(identity: identity, fullReset: true, targets: [last])
            try await restarted.runCloudDiaryDeletionForTesting(partial, owner: owner, create: true)
            XCTAssertEqual(changedCatalogue.purges, [last.id])
            XCTAssertEqual(restarted.errorMessage, "Удаление завершено частично. Проверьте оставшиеся данные.")
            XCTAssertNil(try DiaryDeletionJournalStore(directory: directory).load())

            // A lost cancellation acknowledgement is resolved from its
            // operation receipt, even if the share then disappears.
            let lostAck = target("zone-E")
            let receiptProbe = CloudDiaryDeletionProbe(first: lostAck.id, second: UUID(), account: identity.account)
            receiptProbe.notSent.insert(lostAck.id)
            receiptProbe.loseCancellationAck = true
            restarted.cloudDeletionTestHooks = receiptProbe.hooks
            let receiptJournal = try DiaryDeletionJournal(identity: identity, targets: [lostAck])
            do {
                try await restarted.runCloudDiaryDeletionForTesting(receiptJournal, owner: owner, create: true)
                XCTFail("The cancellation acknowledgement must be lost")
            } catch HealthSyncError.network {}
            let waiting = try XCTUnwrap(DiaryDeletionJournalStore(directory: directory).load())
            XCTAssertEqual(waiting.targets[0].phase, .cancelling)
            receiptProbe.absent.insert(lostAck.id)
            try await restarted.runCloudDiaryDeletionForTesting(waiting, owner: owner, create: false)
            XCTAssertNil(try DiaryDeletionJournalStore(directory: directory).load())
            XCTAssertEqual(receiptProbe.cancelledHealth, [lostAck.id])

            // A confirmed external revocation during another target's
            // unresolved operation must wait, not disappear with the journal.
            let revoked = target("zone-revoked")
            let pending = target("zone-pending")
            var deferred = try DiaryDeletionJournal(identity: identity, targets: [revoked, pending])
            try deferred.beginHealth(revoked.id, actor: identity)
            try deferred.resolveHealth(revoked.id, observation: .installed, actor: identity)
            try deferred.beginCancellation(revoked.id, observation: .sameTargetPresent, actor: identity)
            try deferred.completeCancellation(revoked.id, actor: identity)
            try deferred.beginHealth(pending.id, actor: identity)
            try deferred.resolveHealth(pending.id, observation: .installed, actor: identity)
            try deferred.begin(pending.id, actor: identity)
            try DiaryDeletionJournalStore(directory: directory).create(deferred)
            let revokedID = try XCTUnwrap(revoked.diaryID)
            try await store.health.seedNavigationFixture([
                HealthRecord(babyID: revokedID, body: .calendar("RU")),
            ], babyID: revokedID)
            store.queueHealthDeletionForTesting(revokedID, shared: false)
            await store.waitForHealthDeletionForTesting()
            XCTAssertTrue(store.healthDeletionPendingForTesting(revokedID))
            let beforeRevocation = try await store.health.occupiedDiaries([revokedID])
            XCTAssertEqual(beforeRevocation, [revokedID])
            let deferredProbe = CloudDiaryDeletionProbe(first: pending.id, second: UUID(), account: identity.account)
            deferredProbe.absent.insert(pending.id)
            deferredProbe.fenced.insert(pending.id)
            store.cloudDeletionTestHooks = deferredProbe.hooks
            do {
                try await store.runCloudDiaryDeletionForTesting(deferred, owner: owner, create: false)
                XCTFail("The cancelled target must produce a partial result")
            } catch Persistence.Failure.diaryDeletionPartial {}
            await store.waitForHealthDeletionForTesting()
            XCTAssertFalse(store.healthDeletionPendingForTesting(revokedID))
            let afterRevocation = try await store.health.occupiedDiaries([revokedID])
            XCTAssertTrue(afterRevocation.isEmpty)

            // A cold bootstrap with a durable cloud operation must never
            // rebind Health to the same UUID, even in local fallback mode.
            let coldDirectory = directory.appendingPathComponent("cold-binding")
            let coldPersistence = Persistence(inMemory: true)
            let coldHealth = HealthStore(inMemory: true)
            let active = AppStore(
                persistence: coldPersistence, healthStore: coldHealth, diaryDeletionDirectory: coldDirectory
            )
            await active.load()
            try active.createFirstDiary(name: "До удаления", birthDate: nil)
            active.setHealthProAccess(.purchased)
            await coldHealth.waitForLoad()
            let coldID = try XCTUnwrap(active.baby?.id)
            XCTAssertEqual(coldHealth.babyID, coldID)
            let oldEpoch = coldHealth.epoch
            let coldTarget = target("cold-binding", id: coldID)
            try DiaryDeletionJournalStore(directory: coldDirectory).create(
                DiaryDeletionJournal(identity: identity, targets: [coldTarget])
            )
            let cold = AppStore(
                persistence: coldPersistence, healthStore: coldHealth, diaryDeletionDirectory: coldDirectory
            )
            await cold.load(checkCloudAccount: false)
            XCTAssertTrue(cold.ready)
            XCTAssertTrue(cold.diaryDeletionBlocks(coldID))
            cold.select(coldID)
            cold.setHealthProAccess(.purchased)
            await coldHealth.waitForLoad()
            XCTAssertNil(coldHealth.babyID)
            XCTAssertNotEqual(coldHealth.epoch, oldEpoch)
            do {
                try await coldHealth.save([], epoch: oldEpoch)
                XCTFail("An editor bound before the journal must stay invalidated")
            } catch HealthStorageError.contextChanged {}
        }

        // DR: local Core Data deletion is not an iCloud deletion receipt.
        // A retry checks the same exported record and never touches a neighbour.
        func testCloudPrivateRootWaitsForExactRemoteAbsenceAfterRelaunch() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let persistence = Persistence(directory: directory) { $0.cloudKitContainerOptions = nil }
            persistence.storeAccountProvider = { "_owner" }
            try await persistence.load()
            let first = Baby(name: "Первый")
            let other = Baby(name: "Другой")
            try persistence.saveBaby(first)
            try persistence.saveBaby(other)
            try await persistence.switchCloud(to: true)
            let ownership = try XCTUnwrap(persistence.confirmedStoreOwnership)
            let identity = try DiaryDeletionJournal.Identity(
                account: XCTUnwrap(ownership.account), container: XCTUnwrap(ownership.container),
                environment: XCTUnwrap(ownership.environment)
            )
            let zone = CKRecordZone.ID(
                zoneName: "com.apple.coredata.cloudkit.zone", ownerName: CKCurrentUserDefaultName
            )
            let recordID = CKRecord.ID(recordName: first.id.uuidString, zoneID: zone)
            let originalURI = try XCTUnwrap(persistence.babyObject(id: first.id)).objectID.uriRepresentation()
            let replacementID = CKRecord.ID(recordName: "replacement", zoneID: zone)
            persistence.cloudDeletionRecordIDOverride = {
                $0.uriRepresentation() == originalURI ? recordID : replacementID
            }
            var remotePresent = true
            var remoteError = false
            persistence.cloudDeletionRecordExistsOverride = { actual in
                XCTAssertEqual(actual, recordID)
                if remoteError {
                    throw HealthSyncError.network
                }
                return remotePresent
            }
            let (resolvedTarget, _) = try await persistence.cloudDeletionTarget(id: first.id, invited: false)
            let target = DiaryDeletionJournal.Target(
                id: resolvedTarget.id, diaryID: first.id, scope: .privateCloudRoot,
                zoneName: resolvedTarget.zoneName, zoneOwner: resolvedTarget.zoneOwner, rootURI: resolvedTarget.rootURI,
                rootRecordName: resolvedTarget.rootRecordName,
                localHealthScopes: ["account:\(identity.account)", "offline:account:\(identity.account)"],
                cleanUnboundLocalHealth: true, localHealthCleanup: .pending
            )
            let journal = try DiaryDeletionJournal(identity: identity, targets: [target])
            let owner = AppStore.CloudDiaryRemovalIdentity(
                identity: identity, generation: persistence.generation,
                accountToken: persistence.authorBackfillAccountToken
            )
            let probe = CloudDiaryDeletionProbe(first: target.id, second: UUID(), account: identity.account)
            let journalDirectory = directory.appendingPathComponent("deletion")
            let health = HealthStore(inMemory: true)
            let firstHealth = HealthRecord(
                babyID: first.id, body: .plan(HealthPlanItem(key: "first", title: "First", kind: .exam))
            )
            let otherHealth = HealthRecord(
                babyID: other.id, body: .plan(HealthPlanItem(key: "other", title: "Other", kind: .exam))
            )
            try await health.seedNavigationFixture([firstHealth], babyID: first.id)
            try await health.seedNavigationFixture([otherHealth], babyID: other.id)
            let store = AppStore(
                persistence: persistence,
                healthStore: health,
                diaryDeletionDirectory: journalDirectory
            )
            store.cloudDeletionTestHooks = probe.hooks
            do {
                try await store.runCloudDiaryDeletionForTesting(journal, owner: owner, create: true)
                XCTFail("An existing cloud record must not be reported deleted")
            } catch Persistence.Failure.diarySyncPending {}
            var saved = try XCTUnwrap(DiaryDeletionJournalStore(directory: journalDirectory).load())
            XCTAssertEqual(saved.targets[0].phase, .inFlight)
            XCTAssertNil(try persistence.baby(id: first.id))
            XCTAssertEqual(try persistence.baby(id: other.id)?.name, other.name)
            let cold = AppStore(persistence: persistence, healthStore: health, diaryDeletionDirectory: journalDirectory)
            cold.cloudDeletionTestHooks = probe.hooks
            await cold.load(checkCloudAccount: false)
            XCTAssertTrue(cold.ready, "An unrelated diary remains accessible while this exact target is unresolved")
            XCTAssertTrue(cold.diaryDeletionBlocks(first.id))
            XCTAssertFalse(cold.diaryDeletionBlocks(other.id))
            XCTAssertTrue(cold.visibleBabies.contains { $0.id == other.id })
            let restarted = AppStore(
                persistence: persistence, healthStore: health, diaryDeletionDirectory: journalDirectory
            )
            restarted.cloudDeletionTestHooks = probe.hooks
            remoteError = true
            do {
                try await restarted.runCloudDiaryDeletionForTesting(saved, owner: owner, create: false)
                XCTFail("A transport failure is not proof of absence")
            } catch HealthSyncError.network {}
            saved = try XCTUnwrap(DiaryDeletionJournalStore(directory: journalDirectory).load())
            XCTAssertEqual(saved.targets[0].phase, .inFlight)
            remoteError = false
            var replacement = first
            replacement.name = "Новый"
            remotePresent = false
            let waitingForPurge = expectation(description: "Health cleanup has reached its serial queue")
            var releasePurge: CheckedContinuation<Void, Never>?
            health.beforePurgeValidation = {
                waitingForPurge.fulfill()
                await withCheckedContinuation { releasePurge = $0 }
            }
            let resume = Task {
                try await restarted.runCloudDiaryDeletionForTesting(saved, owner: owner, create: false)
            }
            await fulfillment(of: [waitingForPurge], timeout: 10)
            try persistence.saveBaby(replacement)
            XCTAssertTrue(restarted.diaryDeletionBlocks(first.id))
            health.beforePurgeValidation = nil
            releasePurge?.resume()
            try await resume.value
            XCTAssertNil(try DiaryDeletionJournalStore(directory: journalDirectory).load())
            XCTAssertFalse(restarted.diaryDeletionBlocks(first.id))
            XCTAssertFalse(restarted.diaryDeletionBlocks(other.id))
            XCTAssertEqual(restarted.errorMessage, "Удаление завершено частично. Проверьте оставшиеся данные.")
            XCTAssertEqual(try persistence.baby(id: first.id)?.name, replacement.name)
            XCTAssertEqual(try persistence.baby(id: other.id)?.name, other.name)
            health.bind(babyID: first.id, scope: "account:\(identity.account)", promoteLocal: true)
            await health.waitForLoad()
            XCTAssertFalse(health.isReady, "The replacement must not inherit ambiguous Health records")
            XCTAssertTrue(health.records.isEmpty)

            // A normal distinct root has no replacement: its captured Health
            // scopes are cleaned and the journal closes without a partial state.
            let otherURI = try XCTUnwrap(persistence.babyObject(id: other.id)).objectID.uriRepresentation()
            let otherRecordID = CKRecord.ID(recordName: other.id.uuidString, zoneID: zone)
            persistence.cloudDeletionRecordIDOverride = { $0.uriRepresentation() == otherURI ? otherRecordID : nil }
            persistence.cloudDeletionRecordExistsOverride = { actual in
                XCTAssertEqual(actual, otherRecordID)
                return remotePresent
            }
            remotePresent = true
            let (otherTarget, _) = try await persistence.cloudDeletionTarget(id: other.id, invited: false)
            let exactOther = DiaryDeletionJournal.Target(
                id: otherTarget.id, diaryID: other.id, scope: .privateCloudRoot,
                zoneName: otherTarget.zoneName, zoneOwner: otherTarget.zoneOwner, rootURI: otherTarget.rootURI,
                rootRecordName: otherTarget.rootRecordName,
                localHealthScopes: ["account:\(identity.account)", "offline:account:\(identity.account)"],
                cleanUnboundLocalHealth: true, localHealthCleanup: .pending
            )
            let otherJournal = try DiaryDeletionJournal(identity: identity, targets: [exactOther])
            let otherDirectory = directory.appendingPathComponent("other-deletion")
            let otherStore = AppStore(
                persistence: persistence,
                healthStore: health,
                diaryDeletionDirectory: otherDirectory
            )
            otherStore.cloudDeletionTestHooks = CloudDiaryDeletionProbe(
                first: exactOther.id, second: UUID(), account: identity.account
            ).hooks
            do {
                try await otherStore.runCloudDiaryDeletionForTesting(otherJournal, owner: owner, create: true)
                XCTFail("The server still has the original root")
            } catch Persistence.Failure.diarySyncPending {}
            let otherPending = try XCTUnwrap(DiaryDeletionJournalStore(directory: otherDirectory).load())
            remotePresent = false
            try await otherStore.runCloudDiaryDeletionForTesting(otherPending, owner: owner, create: false)
            XCTAssertNil(try DiaryDeletionJournalStore(directory: otherDirectory).load())
            XCTAssertNil(otherStore.errorMessage)
            let occupied = try await health.occupiedDiaries([first.id, other.id])
            XCTAssertEqual(occupied, [first.id])
            try await persistence.closeStoresForTesting()
        }
    #endif

    func testObservationPreferencesSurviveReloadAndStayWithTheirDiary() async throws {
        let suite = "CareObservationTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence, careObservationDefaults: defaults)
        await store.load()
        try store.createFirstDiary(name: "Первый дневник", birthDate: nil)
        let first = try XCTUnwrap(store.baby)
        let second = Baby(name: "Второй дневник")
        try persistence.saveBaby(second)

        store.setCareObservationsEnabled(true)
        store.setCareObservationCoverage(.all, for: .breast)
        let calendar = store.careObservationCalendar
        let today = calendar.startOfDay(for: Date())
        var yesterdayEvent: CareEvent?
        for offset in 1 ... 16 {
            let day = try XCTUnwrap(calendar.date(byAdding: .day, value: -offset, to: today))
            let lastHour = offset <= 2 ? 12 : (offset == 3 ? 11 : 10)
            for hour in 7 ... lastHour {
                let start = try XCTUnwrap(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day))
                let event = CareEvent(babyID: first.id, kind: .breast, start: start, end: start.addingTimeInterval(300))
                try persistence.saveEvent(event)
                if offset == 1 {
                    yesterdayEvent = event
                }
            }
        }
        // The import path picks up changes made directly in Core Data.
        try await store.refresh()
        let observation = try XCTUnwrap(store.careObservationSnapshot.active.first)
        let yesterday = CivilDay(date: observation.lastDay, timeZone: calendar.timeZone)
        store.setCareObservationMissing(true, day: yesterday, category: .breast)
        XCTAssertTrue(store.careObservationSnapshot.active.isEmpty)
        try store.selectAndReload(second.id)
        XCTAssertFalse(store.careObservationPreferences.isEnabled)
        XCTAssertTrue(store.careObservationSnapshot.active.isEmpty)

        let reopened = AppStore(persistence: persistence, careObservationDefaults: defaults)
        await reopened.load()
        try reopened.selectAndReload(first.id)
        XCTAssertTrue(reopened.careObservationPreferences.isEnabled)
        XCTAssertTrue(reopened.careObservationPreferences.isMissing(yesterday, category: .breast))
        XCTAssertTrue(reopened.careObservationSnapshot.active.isEmpty)
        reopened.setCareObservationMissing(false, day: yesterday, category: .breast)
        XCTAssertEqual(reopened.careObservationSnapshot.active.first?.id, observation.id)
        try reopened.delete(XCTUnwrap(yesterdayEvent))
        XCTAssertTrue(reopened.careObservationSnapshot.active.isEmpty)

        try reopened.save(XCTUnwrap(yesterdayEvent))
        try reopened.hideCareObservation(XCTUnwrap(reopened.careObservationSnapshot.active.first))
        let backfill = try XCTUnwrap(calendar.date(byAdding: .day, value: -3, to: today)).addingTimeInterval(7200)
        try reopened.save(CareEvent(
            babyID: first.id,
            kind: .breast,
            start: backfill,
            end: backfill.addingTimeInterval(300)
        ))
        let backfilled = CareObservationDetector.evaluate(events: reopened.events, babyID: first.id, now: Date(),
                                                          calendar: calendar)
        XCTAssertNotEqual(try XCTUnwrap(backfilled.observations.first).id, observation.id)
        XCTAssertTrue(reopened.careObservationSnapshot.active.isEmpty)

        try await reopened.removeDiaries(.one(first.id, invited: false))
        try persistence.saveBaby(first)
        // Selection projects only the cached catalog, so pick up the re-saved diary first.
        try await reopened.refresh()
        try reopened.selectAndReload(first.id)
        XCTAssertFalse(reopened.careObservationPreferences.isEnabled)
    }

    func testOfflineResetAndRemovalPreserveInvitedDiaryAndOwnedData() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        let owned = Baby(name: "Личный")
        try persistence.saveBaby(owned)
        let invited = Baby(name: "Семейный")
        try insertSharedBaby(invited, persistence: persistence)
        let event = CareEvent(babyID: invited.id, kind: .diaper, end: Date(), diaperType: .wet)
        persistence.sharedAccessOverride = { _ in .readWrite }
        try persistence.saveEvent(event)
        try await store.refresh()

        for removal in [AppStore.DiaryRemoval.one(invited.id, invited: false), .one(invited.id, invited: true), .all] {
            do {
                try await store.removeDiaries(removal)
                XCTFail("Удаление чужого дневника без iCloud должно быть заблокировано")
            } catch is Persistence.Failure {}
        }
        XCTAssertEqual(Set(store.babies.map(\.id)), [owned.id, invited.id])
        XCTAssertEqual(try persistence.events(babyID: invited.id).map(\.id), [event.id])
    }

    func testSharedDiaryHidesRedundantDefaultWithoutDeletingRecordsUntilConfirmedAndRestoresAfterLeaving() async throws {
        let previous = UserDefaults.standard.object(forKey: "selectedBaby")
        defer { UserDefaults.standard.set(previous, forKey: "selectedBaby") }
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        try await persistence.load()
        try persistence.saveBaby(Baby(name: "Малыш"))
        await store.load()
        let local = try XCTUnwrap(store.baby)
        store.diaper(.mixed)
        let originalEvents = try persistence.events(babyID: local.id)
        XCTAssertEqual(originalEvents.count, 1)
        let emptyLegacy = Baby(name: "Малыш")
        try persistence.saveBaby(emptyLegacy)
        let namedLocal = Baby(name: "Личный малыш")
        try persistence.saveBaby(namedLocal)
        let shared = Baby(name: "Семейный малыш")
        persistence.sharedAccessOverride = { _ in .readWrite }
        try insertSharedBaby(shared, persistence: persistence)
        try await store.refresh()
        XCTAssertEqual(Set(store.visibleBabies.map(\.id)), [namedLocal.id, shared.id])
        XCTAssertEqual(Set(store.redundantBabies.map(\.id)), [local.id, emptyLegacy.id])
        XCTAssertEqual(try persistence.events(babyID: local.id), originalEvents)
        XCTAssertEqual(store.selectedID, shared.id)
        XCTAssertTrue(store.isSharedDiary)
        XCTAssertEqual(try persistence.events(babyID: local.id), originalEvents)
        XCTAssertEqual(try Set(persistence.babies().map(\.id)), [local.id, emptyLegacy.id, namedLocal.id, shared.id])

        let relaunched = AppStore(persistence: persistence)
        await relaunched.load()
        XCTAssertEqual(relaunched.selectedID, shared.id)
        XCTAssertEqual(Set(relaunched.redundantBabies.map(\.id)), [local.id, emptyLegacy.id])
        XCTAssertEqual(relaunched.visibleBabies.count, 2)
        relaunched.select(namedLocal.id)
        XCTAssertEqual(relaunched.selectedID, namedLocal.id)

        let object = try XCTUnwrap(persistence.babyObject(id: shared.id))
        persistence.container.viewContext.delete(object)
        try persistence.container.viewContext.save()
        try await relaunched.refresh()
        XCTAssertTrue(relaunched.redundantBabies.isEmpty)
        XCTAssertEqual(Set(relaunched.visibleBabies.map(\.id)), [local.id, emptyLegacy.id, namedLocal.id])
        XCTAssertEqual(try persistence.events(babyID: local.id), originalEvents)
        XCTAssertEqual(try Set(persistence.babies().map(\.id)), [local.id, emptyLegacy.id, namedLocal.id])
    }

    func testConfirmedRedundantDiaryRemovalDeletesOnlyPrivateStarterAndItsEvents() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        try await persistence.load()
        try persistence.saveBaby(Baby(name: "Малыш"))
        await store.load()
        let redundant = try XCTUnwrap(store.baby)
        store.diaper(.mixed)
        let named = Baby(name: "Личный малыш")
        try persistence.saveBaby(named)
        let namedEvent = CareEvent(babyID: named.id, kind: .bottle, volumeML: 90)
        try persistence.saveEvent(namedEvent)
        let shared = Baby(name: "Андрей")
        try insertSharedBaby(shared, persistence: persistence)
        let sharedEvent = CareEvent(babyID: shared.id, kind: .diaper)
        persistence.sharedAccessOverride = { _ in .readWrite }
        try persistence.saveEvent(sharedEvent)
        try await store.refresh()
        XCTAssertEqual(store.redundantBabies, [redundant])
        XCTAssertEqual(store.redundantEventCount, 1)
        XCTAssertEqual(try persistence.events(babyID: redundant.id).count, 1)

        try await store.removeRedundantDiaries()

        XCTAssertTrue(store.redundantBabies.isEmpty)
        XCTAssertEqual(store.redundantEventCount, 0)
        XCTAssertNil(try persistence.babyObject(id: redundant.id))
        XCTAssertTrue(try persistence.events(babyID: redundant.id).isEmpty)
        XCTAssertEqual(try persistence.events(babyID: shared.id), [sharedEvent])
        XCTAssertEqual(try persistence.events(babyID: named.id), [namedEvent])
        XCTAssertEqual(try Set(persistence.babies().map(\.id)), [shared.id, named.id])
        try await store.removeRedundantDiaries()
        XCTAssertEqual(try persistence.events(babyID: shared.id), [sharedEvent])
    }

    func testSharedImportKeepsCustomizedStarter() async throws {
        enum Customization: CaseIterable { case birthday, measurement, parentProfile }
        for customization in Customization.allCases {
            let persistence = Persistence(inMemory: true)
            let store = AppStore(persistence: persistence)
            try await persistence.load()
            try persistence.saveBaby(Baby(name: "Малыш"))
            await store.load()
            var starter = try XCTUnwrap(store.baby)
            switch customization {
            case .birthday:
                starter.birthDateConfirmed = true
                try persistence.saveBaby(starter)
            case .measurement:
                try persistence.saveMeasurement(ChildMeasurement(babyID: starter.id, type: .height, value: 50))
            case .parentProfile:
                try store.saveFamilyProfile(babyID: starter.id, memberID: "owner", name: "Никита", role: .father)
            }
            try insertSharedBaby(Baby(name: "Общий"), persistence: persistence)
            try await store.refresh()
            XCTAssertNotNil(try persistence.babyObject(id: starter.id))
            XCTAssertTrue(store.visibleBabies.contains { $0.id == starter.id })
            XCTAssertTrue(store.redundantBabies.isEmpty)
        }
    }

    func testBirthMeasurementsSaveAnyKnownSubsetAndRejectStaleReplay() async throws {
        let inputs: [[MeasurementType: Double]] = [
            [.weight: 3500],
            [.weight: 3500, .height: 52.5],
            [.weight: 3500, .height: 52.5, .headCircumference: 35],
        ]
        for values in inputs {
            let persistence = Persistence(inMemory: true)
            let store = AppStore(persistence: persistence)
            await store.load()
            try store.createFirstDiary(name: "Малыш", birthDate: nil)
            let original = try XCTUnwrap(store.baby)
            let birthDate = Date(timeIntervalSinceNow: -86400)
            let calendar = Calendar.current
            let morning = try XCTUnwrap(calendar.date(bySettingHour: 7, minute: 23, second: 0, of: birthDate))
            let birthTime = values.count > 1 ? CivilTime(date: morning) : nil
            try store.updateChildProfile(
                babyID: original.id, name: original.name, birthDate: birthDate,
                birthDateConfirmed: true, birthTime: birthTime, replacing: original, birthMeasurements: values
            )
            let saved = try XCTUnwrap(store.baby)
            XCTAssertTrue(saved.birthMeasurementsCompleted)
            XCTAssertEqual(saved.birthTime, birthTime)
            let measurements = store.measurements
            XCTAssertEqual(measurements.count, values.count)
            for measurement in measurements {
                XCTAssertEqual(measurement.value, values[measurement.type])
                XCTAssertEqual(measurement.measuredAt, birthTime == nil ? calendar.startOfDay(for: birthDate) : morning)
            }

            XCTAssertThrowsError(try store.updateChildProfile(
                babyID: saved.id, name: saved.name, birthDate: birthDate,
                birthDateConfirmed: true, birthTime: birthTime, replacing: saved, birthMeasurements: values
            )) { XCTAssertEqual($0 as? ChildProfileError, .conflict) }
            try store.updateChildProfile(
                babyID: saved.id, name: "Новое имя", birthDate: birthDate.addingTimeInterval(-86400),
                birthDateConfirmed: true, replacing: saved
            )
            XCTAssertTrue(try XCTUnwrap(store.baby).birthMeasurementsCompleted)
            XCTAssertNil(store.baby?.birthTime)
            XCTAssertEqual(store.measurements, measurements)
        }
    }

    func testBirthMeasurementsNeedConfirmationAndCanBeSkippedWithoutBirthDate() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let original = try XCTUnwrap(store.baby)
        XCTAssertThrowsError(try store.updateChildProfile(
            babyID: original.id, name: "Новое имя", birthDate: original.birthDate,
            birthDateConfirmed: false, replacing: original, birthMeasurements: [.weight: 3500]
        )) { XCTAssertEqual($0 as? ChildProfileError, .missingConfirmedBirthday) }
        XCTAssertEqual(try persistence.babies(), [original])

        try store.updateChildProfile(
            babyID: original.id, name: "Новое имя", birthDate: original.birthDate,
            birthDateConfirmed: false, replacing: original
        )
        let saved = try XCTUnwrap(store.baby)
        XCTAssertEqual(saved.name, "Новое имя")
        XCTAssertFalse(saved.birthMeasurementsCompleted)
        XCTAssertTrue(store.measurements.isEmpty)

        try store.updateChildProfile(
            babyID: saved.id, name: saved.name, birthDate: saved.birthDate,
            birthDateConfirmed: false, replacing: saved, skipBirthMeasurements: true
        )
        let relaunched = AppStore(persistence: persistence)
        await relaunched.load()
        XCTAssertTrue(try XCTUnwrap(relaunched.baby).birthMeasurementsCompleted)
        XCTAssertFalse(try XCTUnwrap(relaunched.baby).birthDateConfirmed)
        XCTAssertTrue(relaunched.measurements.isEmpty)
    }

    func testDuplicateTimerIsRejectedAndFinishedTimersPersist() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let sleep = CareEvent(babyID: babyID, kind: .sleep)
        // Simulate a commit whose notification is still in the debounce window.
        try persistence.saveEvent(sleep)
        await store.start(.sleep)
        XCTAssertEqual(store.events.count, 1)
        XCTAssertNotNil(store.errorMessage)
        store.finish(sleep)
        XCTAssertTrue(store.active.isEmpty)
        XCTAssertNotNil(store.events.first?.end)

        await store.start(.breast)
        let breast = try XCTUnwrap(store.active.first)
        XCTAssertEqual(breast.side, .left)
        store.switchSide(breast)
        let switched = try XCTUnwrap(store.active.first)
        XCTAssertEqual(switched.id, breast.id)
        XCTAssertEqual(switched.side, .right)
        store.finish(switched)
        XCTAssertTrue(store.active.isEmpty)
        try await store.refresh()
        XCTAssertEqual(store.events.count, 2)
        XCTAssertTrue(store.events.allSatisfy { $0.end != nil })

        // H: A corrupt row in another diary must not prevent starting this diary's timer.
        let other = Baby(name: "Другой дневник")
        try persistence.saveBaby(other)
        let unrelated = CareEvent(babyID: other.id, kind: .sleep)
        try persistence.saveEvent(unrelated)
        let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        request.predicate = NSPredicate(format: "id == %@", unrelated.id as NSUUID)
        let context = persistence.container.viewContext
        let row = try XCTUnwrap(context.fetch(request).first)
        row.setValue(Data("not JSON".utf8), forKey: "payload")
        try context.save()

        store.errorMessage = nil
        await store.start(.sleep)
        XCTAssertNotNil(store.readFailure)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(try persistence.events(babyID: babyID).filter { $0.end == nil }.map(\.kind), [.sleep])
    }

    // F: a mixed-version active timer hidden by a stale scalar must not start a second one.
    func testStartRejectsActiveTimerHiddenByStaleScalar() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let date = Date().addingTimeInterval(-120)
        var breast = CareEvent(babyID: babyID, kind: .breast, start: date)
        try persistence.saveEvent(breast)
        breast.finish(at: date.addingTimeInterval(60))
        try persistence.saveEvent(breast)

        // An old client rewrites only the payload: the row is active again, but
        // its stale scalar still hides it from the SQL index.
        var activeAgain = breast
        activeAgain.end = nil
        let context = persistence.container.viewContext
        let request = NSFetchRequest<NSManagedObject>(entityName: "EventRecord")
        request.predicate = NSPredicate(format: "id == %@", breast.id as NSUUID)
        let row = try XCTUnwrap(context.fetch(request).first)
        try row.setValue(JSONEncoder().encode(activeAgain), forKey: "payload")
        try context.save()

        try await store.refresh()
        await store.start(.breast)
        XCTAssertEqual(store.errorMessage, "Этот таймер уже запущен. Завершите его на карточке выше.")
        XCTAssertEqual(
            try persistence.events(babyID: babyID).filter { $0.kind == .breast && $0.end == nil }.map(\.id),
            [breast.id]
        )
    }

    // PR: a partner event pushed before its import overlays the projection without
    // a mirrored row, and the import collapses the overlay into one row.
    func testPendingPartnerEventOverlaysUntilImport() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)

        let pending = CareEvent(babyID: babyID, kind: .sleep, start: Date().addingTimeInterval(-300))
        store.pendingPartnerEventsLoader = { [pending] }
        await store.refreshPendingPartnerEvents()
        XCTAssertTrue(store.isPendingPartnerEvent(pending.id))
        XCTAssertEqual(store.eventsByID[pending.id], pending)
        XCTAssertEqual(store.active.map(\.id), [pending.id])
        XCTAssertEqual(store.events.map(\.id), [pending.id])
        XCTAssertTrue(try persistence.events(babyID: babyID).isEmpty)

        // The CloudKit import writes the same id: one effective row replaces the overlay.
        try persistence.saveEvent(pending)
        try await store.refresh()
        XCTAssertEqual(store.events.filter { $0.id == pending.id }.count, 1)
        XCTAssertEqual(store.activeEvents[pending.id], pending)
        XCTAssertFalse(store.isPendingPartnerEvent(pending.id))
        XCTAssertEqual(try persistence.events(babyID: babyID).map(\.id), [pending.id])
    }

    // PR: a cold-launch Stop commits the remote end before the pending cache
    // was read; the overlay still accepts the ended state without a loaded row.
    func testPendingPartnerEndOverlaysWithoutLoadedPendingRow() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        store.pendingPartnerEventsLoader = { [] }
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)

        var ended = CareEvent(babyID: babyID, kind: .sleep, start: Date().addingTimeInterval(-600))
        ended.finish(at: Date())
        store.applyPendingPartnerEnd(ended)

        XCTAssertTrue(store.isPendingPartnerEvent(ended.id))
        XCTAssertEqual(store.eventsByID[ended.id], ended)
        XCTAssertTrue(store.active.isEmpty)
        XCTAssertTrue(try persistence.events(babyID: babyID).isEmpty)
    }

    // PR: a pending-overlay read that started before a committed remote end is
    // discarded, and a later stale snapshot cannot roll the end back either.
    func testStalePendingOverlayReadKeepsCommittedEnd() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        store.pendingPartnerEventsLoader = { [] }
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)

        let start = Date().addingTimeInterval(-300)
        let pending = CareEvent(babyID: babyID, kind: .sleep, start: start, createdAt: start, modifiedAt: start)
        var ended = pending
        ended.finish(at: start.addingTimeInterval(120))

        // The gated read parks inside the loader while the test commits the end.
        let readStarted = AsyncStream<Void>.makeStream()
        let readRelease = AsyncStream<Void>.makeStream()
        store.pendingPartnerEventsLoader = { [pending] in
            readStarted.continuation.yield()
            var release = readRelease.stream.makeAsyncIterator()
            _ = await release.next()
            return [pending]
        }

        let refresh = Task { await store.refreshPendingPartnerEvents() }
        var started = readStarted.stream.makeAsyncIterator()
        _ = await started.next()
        store.applyPendingPartnerEnd(ended)
        readRelease.continuation.yield()
        await refresh.value

        XCTAssertEqual(store.eventsByID[ended.id], ended)
        XCTAssertTrue(store.isPendingPartnerEvent(ended.id))
        XCTAssertTrue(store.active.isEmpty)

        // The next read carries the stale active start again: the revision
        // merge keeps the committed end.
        store.pendingPartnerEventsLoader = { [pending] }
        await store.refreshPendingPartnerEvents()
        XCTAssertEqual(store.eventsByID[ended.id], ended)
        XCTAssertTrue(store.isPendingPartnerEvent(ended.id))
        XCTAssertTrue(store.active.isEmpty)
    }

    // PR: a pending partner timer rejects a local start of the same kind without
    // persisting an event.
    func testPendingPartnerTimerRejectsLocalStart() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)

        let pending = CareEvent(babyID: babyID, kind: .sleep, start: Date().addingTimeInterval(-120))
        store.pendingPartnerEventsLoader = { [pending] }
        await store.start(.sleep)
        XCTAssertEqual(store.errorMessage, "Этот таймер уже запущен. Завершите его на карточке выше.")
        XCTAssertEqual(store.active.map(\.id), [pending.id])
        XCTAssertTrue(store.hasPendingPartnerTimer(babyID: babyID, kind: .sleep))
        XCTAssertFalse(store.hasPendingPartnerTimer(babyID: babyID, kind: .breast))
        XCTAssertFalse(store.hasPendingPartnerTimer(babyID: babyID, kind: .sleep,
                                                    now: pending.start.addingTimeInterval(24 * 60 * 60 + 1)))
        XCTAssertTrue(try persistence.events(babyID: babyID).isEmpty)
    }

    // PR: a history identity replacement (delete plus save of the same id in one
    // delta) must not tombstone the pending cache: a later ending push is still
    // accepted instead of being treated as a canonical deletion.
    func testIdentityReplacementKeepsPendingPartnerCache() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let start = Date().addingTimeInterval(-300)
        let event = CareEvent(babyID: babyID, kind: .sleep, start: start)
        try persistence.saveEvent(event)
        try await store.refresh()

        try persistence.deleteEvent(id: event.id)
        try persistence.saveEvent(event)
        try await store.refresh()
        XCTAssertNotNil(store.eventsByID[event.id])

        var ended = event
        ended.finish(at: start.addingTimeInterval(60))
        XCTAssertTrue(PartnerPendingEventStore.upsert(PartnerPendingEvent.from(ended)))
        PartnerPendingEventStore.remove(eventID: event.id)
    }

    // PR: a canonical deletion drops the in-memory pending overlay too, so the
    // same apply's reconciliation cannot reinstall the deleted row; the durable
    // tombstone still rejects a replayed push.
    func testCanonicalDeletionDropsPendingOverlay() async throws {
        let persistence = Persistence(inMemory: true)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let start = Date().addingTimeInterval(-300)
        let event = CareEvent(babyID: babyID, kind: .sleep, start: start)
        try persistence.saveEvent(event)
        try await store.refresh()

        var ended = event
        ended.finish(at: start.addingTimeInterval(60))
        store.applyPendingPartnerEnd(ended)
        XCTAssertTrue(store.isPendingPartnerEvent(event.id))
        XCTAssertEqual(store.eventsByID[event.id], ended)

        try persistence.deleteEvent(id: event.id)
        try await store.refresh()
        XCTAssertNil(store.eventsByID[event.id])
        XCTAssertFalse(store.isPendingPartnerEvent(event.id))
        XCTAssertFalse(store.events.contains { $0.id == event.id })
        XCTAssertFalse(PartnerPendingEventStore.upsert(PartnerPendingEvent.from(ended)))
    }

    // H: Large deltas preserve sorted indexes; a subsequent small date edit
    // deletes the old section and moves the event without replacing the projection.
    func testBulkEventsAndIncrementalDayMove() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = Persistence(directory: directory)
        let store = AppStore(persistence: persistence)
        await store.load()
        try store.createFirstDiary(name: "Малыш", birthDate: nil)
        let babyID = try XCTUnwrap(store.selectedID)
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: .now)
        let previousDay = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: day))
        let inserted = (0 ..< 120).map { index in
            CareEvent(babyID: babyID, kind: .diaper, start: day.addingTimeInterval(Double(index / 2)))
        }
        let moved = CareEvent(babyID: babyID, kind: .sleep, start: previousDay)
        for event in inserted + [moved] {
            try persistence.saveEvent(event)
        }
        try await store.refresh()
        let ordered = inserted.sorted {
            $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start > $1.start
        }
        XCTAssertEqual(store.events, ordered + [moved])
        XCTAssertEqual(store.daySections[previousDay], [moved])
        var updated = moved
        updated.start = day.addingTimeInterval(120)
        try persistence.saveEvent(updated)
        try await store.refresh()
        XCTAssertNil(store.daySections[previousDay])
        XCTAssertEqual(store.daySections[day], [updated] + ordered)
        XCTAssertEqual(store.activeEvents[updated.id], updated)
    }

    #if DEBUG
        // HE-T: changing the Today visit in a large history must not reload the care diary,
        // and starting another timer must preserve its existing active timer and history.
        // HE-V/PL: revocation must close an open editor without removing its saved visit.
        func testHealthVisitEditAndTimerStartDoNotRereadLargeDiary() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let persistence = Persistence(directory: directory)
            let store = AppStore(persistence: persistence)
            await store.load(checkCloudAccount: false)
            try store.createFirstDiary(name: "Малыш", birthDate: nil)
            let baby = try XCTUnwrap(store.baby)
            XCTAssertEqual(store.healthProAccess, .free)
            XCTAssertEqual(store.health.babyID, baby.id)
            let now = Date()
            let context = persistence.container.viewContext
            let babyRow = try XCTUnwrap(persistence.babyObject(id: baby.id))
            let privateStore = try XCTUnwrap(persistence.privateStore)
            let encoder = JSONEncoder()
            let historyCount = 10000
            for index in 0 ..< historyCount {
                let start = now.addingTimeInterval(Double(-60 * (index + 1)))
                let event = CareEvent(babyID: baby.id, kind: .diaper, start: start, end: start)
                let row = NSEntityDescription.insertNewObject(forEntityName: "EventRecord", into: context)
                context.assign(row, to: privateStore)
                row.setValue(1, forKey: "schemaVersion")
                row.setValue(event.id, forKey: "id")
                row.setValue(event.babyID, forKey: "babyID")
                row.setValue(event.start, forKey: "start")
                row.setValue(event.modifiedAt, forKey: "modifiedAt")
                row.setValue(event.scalarFields.kind, forKey: "kind")
                row.setValue(event.scalarFields.endAt, forKey: "endAt")
                try row.setValue(encoder.encode(event), forKey: "payload")
                row.setValue(babyRow, forKey: "baby")
            }
            try context.save()
            try await store.refresh()
            let sleep = CareEvent(babyID: baby.id, kind: .sleep, start: now)
            try store.save(sleep)
            try await store.refresh()

            let health = store.health
            await health.waitForLoad()
            let pastVisits = (1 ... 1000).map { index in
                let start = now.addingTimeInterval(Double(-3600 * index))
                return HealthRecord(babyID: baby.id, body: .visit(MedicalVisit(
                    title: "Прошлый визит", start: start, status: .completed
                )))
            }
            var visit = MedicalVisit(title: "Запланированный визит", start: now.addingTimeInterval(3600))
            let planned = HealthRecord(babyID: baby.id, body: .visit(visit))
            try await health.create(pastVisits + [planned], epoch: health.epoch)
            var edited = try XCTUnwrap(health.records.first { $0.id == planned.id })
            func today() -> HealthProjection.Attention? {
                HealthProjection(baby: baby, records: health.records, now: now, schedule: nil).today
            }

            XCTAssertEqual(today(), .imminent(edited))
            let originalEvents = store.events
            XCTAssertEqual(originalEvents.count, historyCount + 1)
            let reader = try XCTUnwrap(persistence.diaryReader)
            let before = await reader.decodedRows()
            visit.status = .cancelled
            edited.body = .visit(visit)
            try await health.save([edited])

            XCTAssertNil(today())
            XCTAssertEqual(health.records.count, pastVisits.count + 1)
            XCTAssertEqual(store.active.map(\.id), [sleep.id])
            XCTAssertEqual(store.events, originalEvents)
            let afterEdit = await reader.decodedRows()
            XCTAssertEqual(afterEdit, before)

            await store.start(.breast)
            XCTAssertNil(store.errorMessage)
            XCTAssertNil(store.readFailure)
            let breast = try XCTUnwrap(store.active.first { $0.kind == .breast })
            try await store.refresh()
            let afterStart = await reader.decodedRows()
            // A history drain and in-flight write reconciliation can both decode
            // addressed rows. Keep a fixed budget independent of the diary size.
            XCTAssertLessThanOrEqual(afterStart - afterEdit, 32)
            XCTAssertEqual(Set(store.active.map(\.id)), [sleep.id, breast.id])
            XCTAssertEqual(store.events.filter { $0.id != breast.id }, originalEvents)
            XCTAssertEqual(health.records.count, pastVisits.count + 1)
            XCTAssertNil(today())

            let savedVisit = try XCTUnwrap(health.records.first { $0.id == planned.id })
            store.setHealthProAccess(.purchased)
            let editorEpoch = health.epoch
            store.setHealthProAccess(.revoked)
            XCTAssertNil(health.babyID)
            XCTAssertFalse(health.isReady)
            XCTAssertTrue(health.records.isEmpty)
            XCTAssertNotEqual(health.epoch, editorEpoch)

            store.setHealthProAccess(.purchased)
            await health.waitForLoad()
            XCTAssertEqual(health.babyID, baby.id)
            XCTAssertEqual(health.records.count, pastVisits.count + 1)
            XCTAssertEqual(health.records.first { $0.id == planned.id }, savedVisit)
            do {
                try await health.save([savedVisit], epoch: editorEpoch)
                XCTFail("An editor opened before revocation must not write after access returns.")
            } catch HealthStorageError.contextChanged {}
        }

        // H: The read already captured a remote edit when a newer local edit
        // commits; applying that result must not undo the local write.
        func testLocalWriteSurvivesInFlightRefresh() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let persistence = Persistence(directory: directory)
            let store = AppStore(persistence: persistence)
            await store.load()
            try store.createFirstDiary(name: "Малыш", birthDate: nil)
            var event = try CareEvent(babyID: XCTUnwrap(store.selectedID), kind: .sleep)
            try store.save(event)
            try await store.refresh()
            event.note = "Удалённое изменение"
            try persistence.saveEvent(event)
            event.note = "Локальная запись"
            store.didReadDiary = { [weak store] succeeded in
                guard succeeded else { return }
                do { try store?.save(event) } catch { XCTFail("Local save failed: \(error)") }
            }
            defer { store.didReadDiary = nil }
            try await store.refresh()
            XCTAssertEqual(store.events.first?.note, event.note)
            XCTAssertEqual(store.events.count, 1)
        }
    #endif
}

#if DEBUG
    @MainActor
    private final class CloudDiaryDeletionProbe {
        let first: UUID
        let second: UUID
        var account: String
        var absent: Set<UUID> = []
        var fenced: Set<UUID> = []
        var purges: [UUID] = []
        var rosters: [UUID] = []
        var relays: [UUID] = []
        var expiredRegistration: UUID?
        var committedHealth: [UUID] = []
        var cancelledHealth: [UUID] = []
        var notSent: Set<UUID> = []
        var failObservationAfterNotSent = false
        var checkPreflight: (() throws -> Void)?
        var failNextObservation = false
        var resetIsComplete = true
        var loseCancellationAck = false
        var failHealthProtocol = false
        var loseAbandonAck = false
        var abandoned: [UUID] = []

        init(first: UUID, second: UUID, account: String) {
            self.first = first
            self.second = second
            self.account = account
        }

        var hooks: AppStore.CloudDeletionTestHooks {
            .init(
                validate: { owner in
                    guard owner.identity.account == self.account else { throw Persistence.Failure.diaryChanged }
                },
                observe: { target in
                    try self.checkPreflight?()
                    self.checkPreflight = nil
                    if self.failNextObservation {
                        self.failNextObservation = false
                        throw HealthSyncError.network
                    }
                    return self.absent.contains(target.id) ? .targetAbsent : .sameTargetPresent
                },
                cancellation: { target in
                    if self.failNextObservation {
                        self.failNextObservation = false
                        throw HealthSyncError.network
                    }
                    return self.absent.contains(target.id) ? .targetAbsent : .sameTargetPresent
                },
                purge: { target in
                    self.purges.append(target.id)
                    if self.notSent.contains(target.id) {
                        self.failNextObservation = self.failObservationAfterNotSent
                        throw Persistence.CloudDeletionNotSent(underlying: Persistence.Failure.diaryChanged)
                    }
                    if target.id == self.second {
                        throw HealthSyncError.network
                    }
                    self.absent.insert(target.id)
                },
                healthStatus: { target in
                    if self.abandoned.contains(target.id) {
                        return .abandoned
                    }
                    return self.fenced.contains(target.id) ? .pending : .notApplied
                },
                healthAbandon: { target in
                    self.abandoned.append(target.id)
                    if self.loseAbandonAck {
                        throw HealthSyncError.network
                    }
                },
                cancellationCompleted: { target in self.cancelledHealth.contains(target.id) },
                healthProtocol: { _ in
                    if self.failHealthProtocol {
                        throw HealthSyncError.network
                    }
                },
                healthPrepare: { target in self.fenced.insert(target.id) },
                healthResolve: { target, commit in
                    if !commit, self.cancelledHealth.contains(target.id) {
                        XCTFail("An acknowledged cancellation must not be sent again")
                        return
                    }
                    guard self.fenced.contains(target.id) else { throw Persistence.Failure.diaryChanged }
                    if commit {
                        self.committedHealth.append(target.id)
                    } else {
                        self.cancelledHealth.append(target.id)
                        self.fenced.remove(target.id)
                        if self.loseCancellationAck {
                            self.loseCancellationAck = false
                            throw HealthSyncError.network
                        }
                    }
                },
                roster: { target in self.rosters.append(target.id) },
                relay: { target in
                    self.relays.append(target.id)
                    return target.id == self.expiredRegistration ? .expired : .completed
                },
                resetComplete: { self.resetIsComplete }
            )
        }
    }
#endif
