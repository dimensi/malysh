import Foundation

/// Local device knowledge of the current user's CloudKit record name.
/// The record name is an internal CloudKit identifier: never log it, never
/// display it and never include it in a diary payload. This file is never
/// synchronized and stays on this device.
@MainActor
final class CurrentUserIdentityCache {
    private let url: URL?
    private var loaded = false
    private var stored: String?

    init(directory: URL, inMemory: Bool) {
        url = inMemory ? nil : directory.appendingPathComponent("CurrentUserIdentity.json")
    }

    func recordName() throws -> String? {
        try loadIfNeeded()
        return stored
    }

    func remember(_ recordName: String) throws {
        try loadIfNeeded()
        // CloudKit hides the current user behind CKCurrentUserDefaultName; that
        // placeholder and empty values must never become a persisted identity.
        guard FamilyMember.stableRecordName(recordName) != nil, stored != recordName else { return }
        stored = recordName
        try write(recordName)
    }

    func clear() throws {
        // Invalidate memory even if a disk write fails; never reuse a previous account.
        stored = nil
        try write(nil)
    }

    private func loadIfNeeded() throws {
        guard !loaded else { return }
        loaded = true
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        let value = try JSONDecoder().decode(String.self, from: Data(contentsOf: url))
        stored = FamilyMember.stableRecordName(value)
    }

    private func write(_ value: String?) throws {
        guard let url else { return }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(value ?? "")
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
