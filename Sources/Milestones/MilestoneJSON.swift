import Foundation

enum MilestoneJSON {
    static func encodePayload(_ payload: MilestonePayload) throws -> Data {
        try encoder().encode(payload)
    }

    static func decodePayload(_ data: Data) throws -> MilestonePayload {
        let payload = try decoder().decode(MilestonePayload.self, from: data)
        try checkVersion(payload.schemaVersion)

        return payload
    }

    static func encode(_ snapshot: MilestoneSnapshot) throws -> Data {
        try encoder().encode(snapshot)
    }

    static func decode(_ data: Data) throws -> MilestoneSnapshot {
        let snapshot = try decoder().decode(MilestoneSnapshot.self, from: data)
        try checkVersion(snapshot.payload.schemaVersion)

        return snapshot
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys

        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        return decoder
    }

    private static func checkVersion(_ version: Int) throws {
        guard version == 1 else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [],
                debugDescription: "Unsupported milestone schema version: \(version)"
            ))
        }
    }
}
