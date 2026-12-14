import Foundation

enum HealthSyncMerge {
    private enum Key: Hashable {
        case record(UUID)
        case plan(String)
        case calendar

        init(_ record: HealthRecord) {
            switch record.body {
            case let .plan(item): self = .plan(item.key)
            case .calendar: self = .calendar
            default: self = .record(record.id)
            }
        }
    }

    /// A decision chooses a side only for records changed differently on both sides.
    static func records(
        base: [HealthRecord], local: [HealthRecord], remote: [HealthRecord], useLocal: Bool? = nil,
        pending: HealthSyncPending? = nil
    ) throws -> [HealthRecord]? {
        let base = try index(base)
        let local = try index(local)
        let remote = try index(remote)
        let sent = try pending.map { try index($0.records) }
        let expected = try pending.map { try index($0.expected) }
        var merged: [HealthRecord] = []

        var keys = Set(base.keys).union(local.keys).union(remote.keys)
        if let expected {
            keys.formUnion(expected.keys)
        }
        for key in keys {
            let here = local[key]
            let there = remote[key]
            let original = base[key]
            // A still-matching published value (including a deletion) can be
            // rebased against the local state at send time. Do not use it to
            // resolve keys that another device has since changed.
            let before: HealthRecord? = if let sent, let expected, sent[key] == there {
                expected[key]
            } else {
                original
            }
            let record: HealthRecord?
            if let sent, let expected, here != expected[key], sent[key] != original,
               there != sent[key], there != original, there != here
            {
                // A later local edit can return to the old baseline (e.g. deleting
                // a newly sent record). It still competes with the remote edit.
                guard let useLocal else { return nil }
                record = useLocal ? here : there
            } else if here == there || there == before {
                record = here
            } else if here == before {
                record = there
            } else if let useLocal {
                record = useLocal ? here : there
            } else {
                return nil
            }
            if let record {
                merged.append(record)
            }
        }

        return ordered(merged)
    }

    static func ordered(_ records: [HealthRecord]) -> [HealthRecord] {
        records.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    private static func index(_ records: [HealthRecord]) throws -> [Key: HealthRecord] {
        var result: [Key: HealthRecord] = [:]
        for record in records {
            guard result.updateValue(record, forKey: Key(record)) == nil else {
                throw HealthSyncError.damaged
            }
        }
        return result
    }
}
