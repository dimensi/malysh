import Foundation
import OSLog

private enum FamilyRosterRowCodingKeys: String, CodingKey {
    case name, role, parentRole, acceptance, status, isCurrentUser, hasCustomName
}

/// A single last-viewed roster. It cannot identify CloudKit participants or grant access.
struct FamilyRosterCache {
    struct Row: Codable, Equatable {
        let name: String
        let parentRole: ParentRole?
        let legacyRole: String
        let acceptance: FamilyMemberAcceptance
        let isCurrentUser: Bool
        let hasCustomName: Bool

        var roleLabel: String {
            parentRole?.label ?? legacyRole
        }

        init(_ member: FamilyMember) {
            name = member.name
            parentRole = member.parentRole
            legacyRole = member.role
            acceptance = member.acceptance ?? .unknown
            isCurrentUser = member.isCurrentUser
            hasCustomName = member.hasCustomName
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: FamilyRosterRowCodingKeys.self)
            name = try values.decode(String.self, forKey: .name)
            let legacyLabel = (try? values.decodeIfPresent(String.self, forKey: .role)) ?? nil
            let typedRoleValue = (try? values.decodeIfPresent(String.self, forKey: .parentRole)) ?? nil
            if let typed = typedRoleValue.flatMap(ParentRole.init(rawValue:)) {
                parentRole = typed
                legacyRole = legacyLabel ?? typed.label
            } else {
                // Older caches stored a visible role label; parse it only for legacy decoding.
                // Unrecognized additive values fall back to the legacy field per row.
                parentRole = legacyLabel.flatMap(ParentRole.init(displayLabel:))
                legacyRole = legacyLabel ?? ""
            }
            isCurrentUser = try values.decode(Bool.self, forKey: .isCurrentUser)
            let storedCustomName = (try? values.decodeIfPresent(Bool.self, forKey: .hasCustomName)) ?? nil
            hasCustomName = storedCustomName ?? FamilyMember.inferredHasCustomName(name)
            let typedAcceptance = ((try? values.decodeIfPresent(String.self, forKey: .acceptance)) ?? nil)
                .flatMap(FamilyMemberAcceptance.init(rawValue:))
            if let typed = typedAcceptance {
                acceptance = typed
            } else if let legacy = (try? values.decodeIfPresent(String.self, forKey: .status)) ?? nil,
                      let mapped = FamilyMemberAcceptance(legacyStatus: legacy)
            {
                // Older caches stored the visible status text; map known labels and keep unknowns.
                acceptance = mapped
            } else {
                acceptance = .unknown
            }
        }

        func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: FamilyRosterRowCodingKeys.self)
            try values.encode(name, forKey: .name)
            try values.encodeIfPresent(parentRole, forKey: .parentRole)
            // Preserve a readable Russian label for an older build reading the same presentation cache.
            try values.encode(parentRole?.legacyLabel ?? legacyRole, forKey: .role)
            try values.encode(acceptance, forKey: .acceptance)
            try values.encode(acceptance.legacyStatus, forKey: .status)
            try values.encode(isCurrentUser, forKey: .isCurrentUser)
            try values.encode(hasCustomName, forKey: .hasCustomName)
        }
    }

    struct Entry: Codable, Equatable {
        let account: String
        let diaryID: UUID
        let sharedStore: Bool
        let rows: [Row]

        var members: [FamilyMember] {
            rows.enumerated().map { index, row in
                FamilyMember(id: "cached-\(index)", name: row.name, role: row.roleLabel,
                             parentRole: row.parentRole, acceptance: row.acceptance,
                             isCurrentUser: row.isCurrentUser, canEdit: false,
                             hasCustomName: row.hasCustomName)
            }
        }
    }

    private static let log = Logger(subsystem: "Malysh", category: "FamilyRosterCache")
    private let directory: URL
    private var file: URL {
        directory.appendingPathComponent("roster.json")
    }

    private(set) var entry: Entry?

    init(directory: URL) {
        self.directory = directory
        entry = try? JSONDecoder().decode(Entry.self, from: Data(contentsOf: file))
    }

    func fallback(account: String?, diaryID: UUID?, live: FamilySnapshot?) -> [FamilyMember]? {
        guard let entry, entry.account == account, entry.diaryID == diaryID else { return nil }
        if let live {
            let cachedAccepted = entry.rows.count { $0.acceptance == .accepted }
            let liveAccepted = live.members.count { $0.acceptance == .accepted }
            // Pending invitations cannot stand in for accepted participants.
            guard (cachedAccepted, entry.rows.count) > (liveAccepted, live.members.count) else { return nil }
        }

        return entry.members
    }

    mutating func discardForAccountChange(to account: String) -> Bool {
        guard let entry, entry.account != account else { return false }
        replace(with: nil)

        return true
    }

    mutating func reconcile(account: String, diaryID: UUID, sharedStore: Bool,
                            read: Result<FamilySnapshot?, Error>, imported: Bool)
    {
        guard imported, case let .success(snapshot) = read else { return }
        if let snapshot {
            replace(with: Entry(account: account, diaryID: diaryID, sharedStore: sharedStore,
                                rows: snapshot.members.map(Row.init)))
        } else if entry?.diaryID == diaryID {
            replace(with: nil)
        }
    }

    mutating func replace(with next: Entry?) {
        guard entry != next else { return }
        entry = next
        do {
            if let next {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                var excludedDirectory = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try excludedDirectory.setResourceValues(values)
                try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtection])
            } else {
                try FileManager.default.removeItem(at: file)
            }
        } catch CocoaError.fileNoSuchFile where next == nil {
            // Already absent.
        } catch {
            Self.log.error("Could not update local family roster: \(error.localizedDescription, privacy: .private)")
        }
    }
}
