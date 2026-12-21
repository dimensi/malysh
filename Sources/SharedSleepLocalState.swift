import CryptoKit
import Foundation

/// Fallible atomic journal. Never use a journal from another iCloud account,
/// diary or share/zone; the same child UUID can exist in another account.
struct SharedSleepLocalState: Codable, Sendable {
    var scope: SharedSleepScope
    var head: SharedSleepSnapshot?
    var clientLease: UUID?
    var sessions: [SharedSleepSession] = []
    var pending: [SharedSleepCommand] = []

    static func read(scope: SharedSleepScope) throws -> Self {
        let url = try location(scope)
        do {
            let previous = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
            // A permission change does not authorize writes, but still permits
            // the same accepted reader to hydrate confirmed history.
            guard previous.scope.accountRecordName == scope.accountRecordName,
                  previous.scope.containerIdentifier == scope.containerIdentifier,
                  previous.scope.zoneName == scope.zoneName, previous.scope.zoneOwnerName == scope.zoneOwnerName,
                  previous.scope.isOwner == scope.isOwner, previous.scope.babyID == scope.babyID
            else { return Self(scope: scope) }
            var state = previous
            state.scope = scope
            return state
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Self(scope: scope)
        }
    }

    func store() throws {
        let url = try Self.location(scope)
        try JSONEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    fileprivate static func discard(scope: SharedSleepScope) {
        if let url = try? location(scope) { try? FileManager.default.removeItem(at: url) }
    }

    private static func location(_ scope: SharedSleepScope) throws -> URL {
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        var root = support.appending(path: "SharedSleepV1", directoryHint: .isDirectory)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try root.setResourceValues(attributes)
        return root.appending(path: scope.bindingID + ".json")
    }
}

extension SharedSleepScope {
    /// Privacy-preserving address for Watch queues. A different Apple account
    /// in the same CK share cannot replay the previous account's offline taps.
    var bindingID: String {
        let components = [containerIdentifier, accountRecordName, zoneOwnerName,
                          zoneName, babyID.uuidString, isOwner ? "owner" : "guest"]
        let address = components.map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
        return SHA256.hash(data: Data(address.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Serializes sealed writes with access invalidation/deletion. A late write
/// initiated before loss of access cannot overwrite another account's state or
/// recreate a removed checkpoint. The seal is not part of the CloudKit data.
actor SharedSleepJournal {
    static let shared = SharedSleepJournal()
    private var rejected = Set<UUID>()

    func store(_ state: SharedSleepLocalState, seal: UUID) throws {
        guard !rejected.contains(seal) else { throw SharedSleepError.unavailable }
        try state.store()
    }

    func invalidate(seal: UUID, discarding scopes: [SharedSleepScope]) {
        rejected.insert(seal)
        scopes.forEach(SharedSleepLocalState.discard(scope:))
    }
}
