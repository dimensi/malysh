import Foundation
import OSLog

/// A single last-viewed roster. It cannot identify CloudKit participants or grant access.
struct FamilyRosterCache {
    struct Row: Codable, Equatable {
        let name: String
        let role: String
        let status: String
        let isCurrentUser: Bool

        init(_ member: FamilyMember) {
            name = member.name
            role = member.role
            status = member.status
            isCurrentUser = member.isCurrentUser
        }
    }

    struct Entry: Codable, Equatable {
        let account: String
        let diaryID: UUID
        let sharedStore: Bool
        let rows: [Row]

        var members: [FamilyMember] {
            rows.enumerated().map { index, row in
                FamilyMember(id: "cached-\(index)", name: row.name, role: row.role, status: row.status,
                             isCurrentUser: row.isCurrentUser, canEdit: false)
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
            let cachedAccepted = entry.rows.count { $0.status == FamilyMember.acceptedStatus }
            let liveAccepted = live.members.count { $0.status == FamilyMember.acceptedStatus }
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
