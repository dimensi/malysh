import Foundation

enum HealthSyncMerge {
    private enum Key: Hashable {
        case record(UUID)
        case plan(String)
        case calendar
        case vaccinationCourse(HealthVaccineDirection)

        init(_ record: HealthRecord) {
            switch record.body {
            case let .plan(item): self = .plan(item.key)
            case .calendar: self = .calendar
            case let .vaccinationCourse(course): self = .vaccinationCourse(course.direction)
            default: self = .record(record.id)
            }
        }
    }

    enum Pending {
        case accepted(HealthSyncPending)
        case rejected
        case unobserved(HealthSyncPending)

        var draft: HealthSyncPending? {
            switch self {
            case let .accepted(draft), let .unobserved(draft): draft
            case .rejected: nil
            }
        }
    }

    /// A decision chooses a side only for conflicts or ambiguous pending writes.
    static func records(
        base: [HealthRecord], local: [HealthRecord], remote: [HealthRecord], useLocal: Bool? = nil,
        pending: Pending = .rejected, resetRecords: [HealthRecord]? = nil
    ) throws -> [HealthRecord]? {
        let base = try index(base)
        let local = try index(local)
        let remote = try index(remote)
        let sent = try pending.draft.map { try index($0.records) } ?? [:]
        let expected = try pending.draft.map { try index($0.expected) } ?? [:]
        let reset = try resetRecords.map(index)
        var merged: [HealthRecord] = []

        for key in Set(local.keys).union(remote.keys) {
            let here = local[key]
            let there = remote[key]
            let result: RecordMerge
            if let reset, base[key] != nil, here != nil, there == nil, reset[key] == nil {
                // History skipped by a reset cannot distinguish a deletion
                // from a replacement cloud copy that never contained this record.
                result = .conflict
            } else {
                switch pending {
                case .rejected:
                    result = merge(local: here, localBase: base[key], remote: there, remoteBase: base[key])
                case .accepted:
                    result = merge(local: here, localBase: expected[key], remote: there, remoteBase: sent[key])
                case .unobserved:
                    // A later reset omitted the pending revision. Apply only outcomes
                    // that are safe whether the write was published or not.
                    let accepted = merge(local: here, localBase: expected[key], remote: there, remoteBase: sent[key])
                    let rejected = merge(local: here, localBase: base[key], remote: there, remoteBase: base[key])
                    result = accepted == rejected ? accepted : .conflict
                }
            }
            let record: HealthRecord?
            switch result {
            case let .value(value): record = value
            case .conflict:
                guard let useLocal else { return nil }
                record = useLocal ? here : there
            }
            if let record {
                merged.append(record)
            }
        }

        return ordered(merged)
    }

    private enum RecordMerge: Equatable {
        case value(HealthRecord?)
        case conflict
    }

    private static func merge(
        local: HealthRecord?, localBase: HealthRecord?, remote: HealthRecord?, remoteBase: HealthRecord?
    ) -> RecordMerge {
        if local == remote || remote == remoteBase && local != localBase {
            return .value(local)
        }
        if local == localBase {
            return .value(remote)
        }
        return .conflict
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
