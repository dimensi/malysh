import CloudKit
import Foundation

enum DiaryAccessDecision {
    case unavailable, resolving, readOnly, readWrite

    var canRead: Bool {
        self == .readOnly || self == .readWrite
    }

    var canWrite: Bool {
        self == .readWrite
    }

    static func participant(
        status: CKShare.ParticipantAcceptanceStatus?,
        permission: CKShare.ParticipantPermission?
    ) -> Self? {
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
}

/// Local proof for the pair of diary stores. It is not a person identifier:
/// a local store belongs to this installation, while a cloud store is bound
/// to the verified CloudKit identity and environment that opened it.
struct DiaryStoreOwnership: Codable, Equatable {
    enum Scope: String, Codable {
        case local, cloud
    }

    let scope: Scope
    let account: String?
    let container: String?
    let environment: String?
    let pairID: UUID?
    let initializing: Bool
    /// Fingerprints of the detached local source at the commit boundary.
    /// Missing in older proofs; a pathname alone never authorizes cleanup.
    let sourceDigests: [String: String]?
    let sourceQuarantined: Bool?
    let cloudRequested: Bool?

    static let local = Self(scope: .local, account: nil, container: nil, environment: nil,
                            pairID: nil, initializing: false, sourceDigests: nil,
                            sourceQuarantined: nil, cloudRequested: nil)

    static func cloud(account: String, pairID: UUID? = nil) -> Self {
        Self(scope: .cloud, account: account, container: AppConfiguration.cloudKitContainer,
             environment: AppConfiguration.cloudKitEnvironment, pairID: pairID, initializing: false,
             sourceDigests: nil, sourceQuarantined: nil, cloudRequested: nil)
    }

    static let filename = "DiaryStoreAccess.json"
    static let candidatesDirectory = "DiaryCloudPairs"
    static let databaseNames = ["Malysh-private.sqlite", "Malysh-shared.sqlite"]

    func storeDirectory(in directory: URL) -> URL {
        guard let pairID else { return directory }
        return directory.appendingPathComponent(Self.candidatesDirectory, isDirectory: true)
            .appendingPathComponent(pairID.uuidString, isDirectory: true)
    }

    func withInitializing(_ value: Bool) -> Self {
        Self(scope: scope, account: account, container: container, environment: environment,
             pairID: pairID, initializing: value, sourceDigests: sourceDigests,
             sourceQuarantined: sourceQuarantined, cloudRequested: cloudRequested)
    }

    func withSourceDigests(_ value: [String: String]?) -> Self {
        Self(scope: scope, account: account, container: container, environment: environment,
             pairID: pairID, initializing: initializing, sourceDigests: value,
             sourceQuarantined: nil, cloudRequested: cloudRequested)
    }

    func withSourceQuarantined() -> Self {
        Self(scope: scope, account: account, container: container, environment: environment,
             pairID: pairID, initializing: initializing, sourceDigests: sourceDigests,
             sourceQuarantined: true, cloudRequested: cloudRequested)
    }

    func withCloudRequested(_ value: Bool?) -> Self {
        Self(scope: scope, account: account, container: container, environment: environment,
             pairID: pairID, initializing: initializing, sourceDigests: sourceDigests,
             sourceQuarantined: sourceQuarantined, cloudRequested: value)
    }

    func matchesCloud(account: String) -> Bool {
        scope == .cloud && self.account == account && container == AppConfiguration.cloudKitContainer
            && environment == AppConfiguration.cloudKitEnvironment
    }

    private var isValid: Bool {
        switch scope {
        case .local:
            account == nil && container == nil && environment == nil && pairID == nil
        case .cloud:
            account.flatMap(FamilyMember.stableRecordName) != nil
                && container?.isEmpty == false && environment?.isEmpty == false
                && (!initializing || pairID == nil)
        }
    }

    /// An absent proof is not evidence that existing SQLite files are local.
    static func readOrCreate(in directory: URL, initial: Self) throws -> Self {
        let url = directory.appendingPathComponent(filename)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        if names.contains(filename) {
            let owner = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
            guard owner.isValid else { throw Persistence.Failure.unknownOwnership }
            if !owner.initializing {
                let storeNames = try FileManager.default
                    .contentsOfDirectory(atPath: owner.storeDirectory(in: directory).path)
                guard databaseNames.allSatisfy(storeNames.contains) else { throw Persistence.Failure.unknownOwnership }
            }
            return owner
        }
        guard !names.contains(candidatesDirectory), !names.contains(PairedRecoveryJournalStore.directoryName),
              !names.contains(where: { name in
                  databaseNames.contains { name == $0 || name.hasPrefix($0 + "-") }
              })
        else {
            throw Persistence.Failure.unknownOwnership
        }
        let creating = initial.withInitializing(true)
        try creating.write(in: directory)
        return creating
    }

    func write(in directory: URL) throws {
        let data = try JSONEncoder().encode(self)
        try data.write(to: directory.appendingPathComponent(Self.filename),
                       options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
