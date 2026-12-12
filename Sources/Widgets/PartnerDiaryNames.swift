import Foundation

struct PartnerDiaryCatalogue: Codable {
    var account: String?
    var restrictedIDs: Set<UUID> = []

    mutating func verify(_ account: String, existingIDs: Set<UUID>) {
        if self.account != account {
            restrictedIDs = existingIDs
            self.account = account
        }
    }

    func permitted(_ visibleIDs: Set<UUID>) -> Set<UUID> {
        visibleIDs.subtracting(restrictedIDs)
    }
}

/// Small App Group projection of names for diaries this device may receive partner cards for.
/// The relay always neutralizes `babyName`, so a card may only show the name of its own diary.
struct PartnerDiaryNames: Codable, Equatable, Sendable {
    static let currentVersion = 1
    static let nameLimit = 120
    static let empty = PartnerDiaryNames(names: [:])

    let version: Int
    var names: [String: String]

    init(names: [String: String], version: Int = PartnerDiaryNames.currentVersion) {
        self.version = version
        self.names = names
    }

    func name(for babyID: UUID) -> String? {
        names[babyID.uuidString]
    }

    /// Local cards show the committed diary name; an empty name stays hidden.
    static func localCardName(_ storedName: String) -> String? {
        let stored = display(storedName)
        return stored.isEmpty ? nil : stored
    }

    /// Partner cards show only the projected name of the same diary. A missing entry means the
    /// access is unknown or revoked, so the relay placeholder stays hidden and a name carried
    /// by an older card state is not trusted again.
    func partnerCardName(babyID: UUID) -> String? {
        name(for: babyID)
    }

    /// Bounds a diary name the same way the Live Activity state is bounded.
    static func display(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(String.UnicodeScalarView(trimmed.unicodeScalars.prefix(nameLimit)))
    }
}

struct PartnerDiaryNameStore: Sendable {
    static let fileName = "partner-diary-names-v1.json"
    private let directory: URL?

    private var fileURL: URL? {
        directory?.appendingPathComponent(Self.fileName)
    }

    init(directory: URL? = WidgetSnapshotStore.defaultDirectory) {
        self.directory = directory
    }

    func read() -> PartnerDiaryNames? {
        guard let fileURL, let data = try? Data(contentsOf: fileURL), data.count <= 256_000,
              let names = try? JSONDecoder().decode(PartnerDiaryNames.self, from: data),
              names.version == PartnerDiaryNames.currentVersion else { return nil }
        return names
    }

    @discardableResult
    func write(_ names: PartnerDiaryNames) -> Bool {
        guard let directory, let fileURL,
              let data = try? JSONEncoder().encode(names) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Available to the widget after first unlock; protected during boot.
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            return false
        }
        var excluded = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
        return true
    }
}

/// Replaces the projection with the currently permitted diaries, so a revocation, rename or
/// account change never leaves a stale name behind. Encoding stays off the main actor.
actor PartnerDiaryNameWriter {
    private let store: PartnerDiaryNameStore
    private var lastPublished: [UUID: String]?

    init(store: PartnerDiaryNameStore) {
        self.store = store
    }

    @discardableResult
    func publish(_ names: [UUID: String]) -> PartnerDiaryNames? {
        let bounded = names.compactMapValues { name -> String? in
            let display = PartnerDiaryNames.display(name)
            return display.isEmpty ? nil : display
        }
        guard bounded != lastPublished else { return nil }
        let projection = PartnerDiaryNames(names: Dictionary(uniqueKeysWithValues: bounded.map {
            ($0.key.uuidString, $0.value)
        }))
        guard store.write(projection) else { return nil }
        lastPublished = bounded
        return projection
    }
}
