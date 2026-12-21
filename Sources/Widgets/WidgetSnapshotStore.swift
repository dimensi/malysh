import Foundation

struct WidgetSnapshotStore: Sendable {
    static let appGroupIdentifier = AppConfiguration.appGroup
    private static let maximumBytes = 2_000_000
    private let directory: URL?
    private var fileURL: URL? {
        directory?.appendingPathComponent("diary-widget-v1.json")
    }

    static var defaultDirectory: URL? {
        let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
        #if DEBUG
            if UserDefaults(suiteName: appGroupIdentifier)?.bool(forKey: "debug.widgetTestingSession") == true {
                return group?.appendingPathComponent("UITesting", isDirectory: true)
            }
        #endif
        return group
    }

    init(directory: URL? = WidgetSnapshotStore.defaultDirectory) {
        self.directory = directory
    }

    func read() throws -> WidgetSnapshot? {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        // This is a bounded cache, never a general-purpose diary import.
        guard data.count <= Self.maximumBytes else { return nil }
        let snapshot = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
        guard snapshot.version == WidgetSnapshot.currentVersion,
              snapshot.events.count <= WidgetSnapshot.historyLimit else { return nil }
        return snapshot
    }

    @discardableResult
    func write(_ snapshot: WidgetSnapshot) throws -> Bool {
        guard let directory, let fileURL else { return false }
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= Self.maximumBytes else { return false }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Available to Lock Screen widgets after first unlock; protected during boot.
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var excluded = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        // The atomic replacement has already committed even if the backup flag fails.
        try? excluded.setResourceValues(values)
        return true
    }
}

struct WidgetAvatarKey: Equatable, Sendable {
    let generation: UUID
    let revision: Int
    let babyID: UUID
    let photoID: UUID
}

struct WidgetAvatarInput: Sendable {
    let key: WidgetAvatarKey
    let jpeg: Data?
    let awaitsLoad: Bool
}

/// Publication result with the WidgetKit contract: only `published` and
/// `verifiedUnchanged` permit a timeline re-request — `unchanged` skips one,
/// and `failed` must never request one because the shared file may be stale.
enum WidgetSnapshotPublication: Sendable, Equatable {
    /// Content changed and the file was written (including a housekeeping
    /// restore of a stale file).
    case published
    /// Content unchanged; the throttled verification found the file correct.
    /// No rewrite, but the timeline re-request is still the recovery for a
    /// dropped WidgetKit reload.
    case verifiedUnchanged
    /// Content unchanged; the file was not verified (outside the window).
    case unchanged
    /// The write (or restore) failed; the caller must neither reload the
    /// timeline nor consume the throttle window.
    case failed

    var needsTimelineReload: Bool {
        self == .published || self == .verifiedUnchanged
    }
}

actor WidgetSnapshotWriter {
    private let store: WidgetSnapshotStore
    private var lastPublished: WidgetSnapshot?
    private var lastAvatarKey: WidgetAvatarKey?
    private var didReadBaseline = false

    init(store: WidgetSnapshotStore) {
        self.store = store
    }

    func publish(baby: Baby?, events: [CareEvent], feeding: (dueAt: Date?, includesBreastfeeding: Bool),
                 avatar: WidgetAvatarInput?, pendingPartnerEventIDs: Set<UUID>,
                 verifyCachedFile: Bool = false, sharedSleepGeneration: Int? = nil,
                 sharedSleepBinding: String? = nil) -> WidgetSnapshotPublication
    {
        let coldStart = !didReadBaseline
        if coldStart {
            didReadBaseline = true
            if avatar?.awaitsLoad == true {
                lastPublished = try? store.read()
            }
        }
        // The prior process can carry forward pixels only after verifying the selected photo ID.
        // Within this process an invalidated generation/revision must complete a fresh read.
        let carryAvatar = avatar?.awaitsLoad == true && (coldStart || lastAvatarKey == avatar?.key) &&
            lastPublished?.babyID == avatar?.key.babyID && lastPublished?.avatarPhotoID == avatar?.key.photoID
        let candidate = WidgetSnapshot(baby: baby, events: events, makeActionToken: false,
                                       nextFeedingAt: feeding.dueAt,
                                       avatarJPEG: carryAvatar ? lastPublished?.avatarJPEG : avatar?.jpeg,
                                       avatarPhotoID: avatar?.key.photoID,
                                       pendingPartnerEventIDs: pendingPartnerEventIDs,
                                       includesBreastfeeding: feeding.includesBreastfeeding,
                                       sharedSleepGeneration: sharedSleepGeneration, sharedSleepBinding: sharedSleepBinding)
        if lastPublished?.hasSameContent(as: candidate) == true {
            lastAvatarKey = avatar?.key
            // The in-memory projection is unchanged, but the shared file can still
            // be missing or stale: a dropped write, a system purge, a previous
            // process. A throttled verification restores it without churning the
            // action token; unchanged content never rewrites the file.
            if verifyCachedFile {
                let cached = try? store.read()
                if cached?.hasSameContent(as: candidate, includingAvatar: false) != true {
                    let snapshot = candidate.forPublication(keepingCommandsFrom: lastPublished)
                    guard (try? store.write(snapshot)) == true else { return .failed }
                    lastPublished = snapshot
                    return .published
                }
                return .verifiedUnchanged
            }
            return .unchanged
        }
        let snapshot = candidate.forPublication(keepingCommandsFrom: lastPublished)
        // A failed cache write must never fail a successful diary save.
        guard (try? store.write(snapshot)) == true else { return .failed }
        lastPublished = snapshot
        lastAvatarKey = avatar?.key
        return .published
    }
}
