import CloudKit
import Foundation
import OSLog

@MainActor
final class HealthAccessUpdates {
    private struct Request: Codable {
        let id: UUID
        let diary: PartnerPushDiary
        let revoke: Bool
    }

    private static let log = Logger(subsystem: "dev.dimensi.malysh", category: "HealthAccessUpdates")
    private let configuration: PartnerPushConfiguration
    private let container: CKContainer
    private let directory: URL
    private let loadKey: (String) throws -> Data?
    private let updateAccess: @MainActor (HealthSyncContext, Data, Bool) async throws -> Void
    private var file: URL {
        directory.appending(path: "pending.json")
    }

    private var requests: [String: Request] = [:]
    private var loaded = false
    private var active = false
    private var account: String?
    private var worker: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var needsPass = false
    private static let keySuffixes = ["", ".rotation", ".start"]

    init(
        configuration: PartnerPushConfiguration,
        directory: URL = URL.applicationSupportDirectory.appending(
            path: "HealthAccessUpdates",
            directoryHint: .isDirectory
        ),
        loadKey: @escaping (String) throws -> Data? = HealthSyncKeys.load,
        updateAccess: @escaping @MainActor (HealthSyncContext, Data, Bool) async throws
            -> Void = { context, key, revoke in
                try await HealthSyncTransport(context: context).updateAccess(key: key, revoke: revoke)
            }
    ) {
        self.configuration = configuration
        container = CKContainer(identifier: AppConfiguration.cloudKitContainer)
        self.directory = directory
        self.loadKey = loadKey
        self.updateAccess = updateAccess
    }

    deinit {
        worker?.cancel()
        retry?.cancel()
    }

    func setAccount(_ account: String?) {
        guard self.account != account else { return }
        self.account = account
        worker?.cancel()
        retry?.cancel()
        retry = nil
        if account != nil {
            kick()
        }
    }

    func setActive(_ active: Bool) {
        self.active = active
        if active {
            kick()
        } else {
            retry?.cancel()
            retry = nil
        }
    }

    func enqueue(_ contexts: [HealthSyncContext], revoke: Bool) {
        guard !contexts.isEmpty, load() else { return }
        var changed = false
        for context in contexts {
            let diary = context.membership.diary
            // Capture can outlive account verification; sending still requires that exact account.
            guard diary.isOwner, diary.ownerRecordName == context.membership.account,
                  Self.keySuffixes.contains(where: { (try? loadKey(context.channel + $0)) != nil }),
                  revoke || requests[context.channel]?.revoke != true
            else { continue }
            requests[context.channel] = Request(id: UUID(), diary: diary, revoke: revoke)
            changed = true
        }
        guard changed else { return }
        save()
        kick()
    }

    #if DEBUG
        func waitForIdle() async {
            while let worker {
                await worker.value
            }
        }
    #endif

    private func kick() {
        guard let account else { return }
        retry?.cancel()
        retry = nil
        if worker != nil {
            needsPass = true
            return
        }
        guard load() else {
            scheduleRetry()
            return
        }
        let pending = requests.filter { $0.value.diary.ownerRecordName == account }
        guard !pending.isEmpty else { return }

        worker = Task { [weak self] in
            for (channel, request) in pending {
                guard !Task.isCancelled, let self else { break }
                guard requests[channel]?.id == request.id else { continue }
                let context = HealthSyncContext(
                    membership: PartnerPushMembership(diary: request.diary, account: account, roster: nil),
                    configuration: configuration, container: container
                )
                do {
                    try await send(context, revoke: request.revoke)
                } catch {
                    // A failed roster refresh (including a missing share) is not a full revocation.
                    continue
                }
                guard !Task.isCancelled, requests[channel]?.id == request.id else { continue }
                requests.removeValue(forKey: channel)
                save()
            }
            self?.finishPass(account: account)
        }
    }

    private func send(_ context: HealthSyncContext, revoke: Bool) async throws {
        var rejectedKey = false
        for suffix in Self.keySuffixes {
            try Task.checkCancellation()
            guard let key = try loadKey(context.channel + suffix) else { continue }
            do {
                try await updateAccess(context, key, revoke)
                return
            } catch HealthSyncError.code {
                rejectedKey = true
            }
        }
        if rejectedKey {
            throw HealthSyncError.code
        }
        throw HealthSyncError.storage
    }

    private func finishPass(account: String) {
        worker = nil
        if needsPass {
            needsPass = false
            kick()
        } else if self.account == account, requests.values.contains(where: { $0.diary.ownerRecordName == account }) {
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        guard active, retry == nil else { return }
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.kick()
        }
    }

    private func load() -> Bool {
        guard !loaded else { return true }
        do {
            requests = try JSONDecoder().decode([String: Request].self, from: Data(contentsOf: file))
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain && error.code == CocoaError.fileReadNoSuchFile.rawValue
        {
            requests = [:]
        } catch {
            Self.log.error("Could not read the Health access queue")
            return false
        }
        loaded = true
        return true
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var directory = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            try JSONEncoder().encode(requests).write(
                to: file,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
        } catch {
            Self.log.error("Could not save the Health access queue")
        }
    }
}
