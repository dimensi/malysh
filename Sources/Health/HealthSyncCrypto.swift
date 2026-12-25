import CryptoKit
import Foundation
import Security

struct HealthSyncPatch: Codable {
    let upserts: [HealthRecord]
    let deletes: [UUID]

    init(records: [HealthRecord], base: [HealthRecord], reset: Bool) {
        let previous = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let ids = Set(records.map(\.id))
        upserts = reset ? records : records.filter { previous[$0.id] != $0 }
        deletes = reset ? [] : base.map(\.id).filter { !ids.contains($0) }
    }
}

enum HealthSyncCrypto {
    static let maxBlobBytes = 2_000_000

    static func channel(for context: HealthSyncContext) -> String {
        digest(frame(["malysh.health.channel.v1", context.membership.account] + coordinates(for: context)))
    }

    static func capability(for key: Data) throws -> String {
        guard key.count == 32 else { throw HealthSyncError.damaged }
        return digest(Data("malysh.health.capability.v1\0".utf8) + key)
    }

    /// A journal may bind an operation to a random Health key without storing
    /// the key or the relay capability itself.
    static func deletionKeyFingerprint(_ key: Data) throws -> String {
        guard key.count == 32 else { throw HealthSyncError.damaged }
        return digest(Data("malysh.health.deletion-key.v1\0".utf8) + key)
    }

    static func seal(
        _ patch: HealthSyncPatch, key: Data, context: HealthSyncContext, version: Int64, reset: Bool
    ) throws -> Data {
        try validate(patch, context: context, reset: reset)
        let plaintext = try JSONEncoder().encode(patch)
        let box = try AES.GCM.seal(plaintext, using: encryptionKey(key), authenticating: aad(context, version, reset))
        guard let blob = box.combined else { throw HealthSyncError.damaged }
        guard blob.count <= maxBlobBytes else { throw HealthSyncError.tooLarge }

        return blob
    }

    static func open(
        _ blob: Data, key: Data, context: HealthSyncContext, version: Int64, reset: Bool
    ) throws -> HealthSyncPatch {
        guard blob.count <= maxBlobBytes else { throw HealthSyncError.tooLarge }
        let key = try encryptionKey(key)
        guard let box = try? AES.GCM.SealedBox(combined: blob),
              let plaintext = try? AES.GCM.open(box, using: key, authenticating: aad(context, version, reset)),
              let patch = try? JSONDecoder().decode(HealthSyncPatch.self, from: plaintext)
        else { throw HealthSyncError.damaged }
        try validate(patch, context: context, reset: reset)

        return patch
    }

    private static func validate(_ patch: HealthSyncPatch, context: HealthSyncContext, reset: Bool) throws {
        guard let babyID = UUID(uuidString: context.membership.diary.id), !reset || patch.deletes.isEmpty
        else { throw HealthSyncError.damaged }
        var ids = Set<UUID>()
        for record in patch.upserts {
            guard record.babyID == babyID, ids.insert(record.id).inserted, HealthBackupValidation.isValid(record)
            else { throw HealthSyncError.damaged }
        }
        guard patch.deletes.allSatisfy({ ids.insert($0).inserted }) else { throw HealthSyncError.damaged }
    }

    private static func encryptionKey(_ key: Data) throws -> SymmetricKey {
        guard key.count == 32 else { throw HealthSyncError.damaged }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key),
                                      info: Data("malysh.health.aes-gcm.v1".utf8), outputByteCount: 32)
    }

    private static func aad(_ context: HealthSyncContext, _ version: Int64, _ reset: Bool) -> Data {
        frame(["malysh.health.aad.v2"] + coordinates(for: context) + [String(version), reset ? "1" : "0"])
    }

    private static func coordinates(for context: HealthSyncContext) -> [String] {
        let diary = context.membership.diary
        return [
            context.configuration.environment,
            diary.ownerRecordName,
            diary.zoneName,
            diary.shareRecordName,
            diary.id,
        ]
    }

    private static func frame(_ fields: [String]) -> Data {
        // UTF-8 byte lengths distinguish boundaries even when fields contain separators.
        Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum HealthSyncKeys {
    static func load(_ channel: String) throws -> Data? {
        var query = query(for: channel)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else { throw HealthSyncError.unavailable }
        guard let key = result as? Data, key.count == 32 else { throw HealthSyncError.damaged }

        return key
    }

    static func save(_ key: Data, channel: String) throws {
        guard key.count == 32 else { throw HealthSyncError.damaged }
        let query = query(for: channel)
        let attributes: [String: Any] = [
            kSecValueData as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess
            else { throw HealthSyncError.unavailable }
        } else if status != errSecSuccess {
            throw HealthSyncError.unavailable
        }
    }

    static func remove(_ channel: String) throws {
        let status = SecItemDelete(query(for: channel) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw HealthSyncError.unavailable }
    }

    static func generate() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    private static func query(for channel: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.dimensi.malysh.health-sync.v1",
            kSecAttrAccount as String: channel,
            kSecAttrSynchronizable as String: false,
        ]
    }
}
