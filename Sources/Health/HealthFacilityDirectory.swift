import SwiftUI

struct HealthFacilitiesView: View {
    let store: HealthStore

    private var facilities: [HealthRecord] {
        store.facilityDirectory
    }

    var body: some View {
        List {
            Section {
                ForEach(facilities.filter { $0.directoryFacility?.archived == false }) { record in
                    facilityLink(record)
                }

                if let babyID = store.babyID {
                    NavigationLink {
                        HealthFacilityEditor(store: store, babyID: babyID)
                    } label: {
                        Label("Добавить клинику", systemImage: "plus")
                    }
                }
            }

            let archived = facilities.filter { $0.directoryFacility?.archived == true }
            if !archived.isEmpty {
                Section("Архив") {
                    ForEach(archived) { record in
                        facilityLink(record)
                    }
                }
            }
        }
        .navigationTitle("Клиники")
    }

    private func facilityLink(_ record: HealthRecord) -> some View {
        NavigationLink {
            HealthFacilityEditor(store: store, babyID: record.babyID, record: record)
        } label: {
            HealthFacilityLabel(facility: record.directoryFacility)
        }
    }
}

struct HealthFacilityPicker: View {
    let store: HealthStore
    @Binding var selection: HealthRecord?
    @Environment(\.dismiss) private var dismiss
    @State private var isAdding = false
    @State private var addedFacility: (record: HealthRecord, epoch: UUID)?

    private var available: [HealthRecord] {
        store.facilityDirectory.filter { $0.directoryFacility?.archived == false }
    }

    private func recent(from available: [HealthRecord]) -> [HealthRecord] {
        let byID = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0) })
        let uses = store.records.compactMap { record -> (UUID, Date)? in
            guard record.babyID == store.babyID else { return nil }
            switch record.body {
            case let .visit(visit):
                guard let facility = visit.facility, visit.status != .cancelled else { return nil }

                return (facility.id, visit.actualDay?.healthDate ?? record.createdAt)
            case let .fact(fact):
                guard let facility = fact.facility else { return nil }

                return (facility.id, fact.day.healthDate ?? record.createdAt)
            default:
                return nil
            }
        }
        var seen = Set<UUID>()

        return Array(uses.sorted { $0.1 > $1.1 }.compactMap { id, _ in
            seen.insert(id).inserted ? byID[id] : nil
        }.prefix(3))
    }

    var body: some View {
        let facilities = available
        let recent = recent(from: facilities)
        let remaining = facilities.filter { record in !recent.contains { $0.id == record.id } }

        List {
            Section {
                Button("Без клиники") {
                    choose(nil)
                }
            }

            if !recent.isEmpty {
                Section("Недавние") {
                    ForEach(recent) { record in
                        facilityButton(record)
                    }
                }
            }

            if let babyID = store.babyID {
                Section {
                    Button {
                        isAdding = true
                    } label: {
                        Label("Добавить клинику", systemImage: "plus")
                    }
                    .sheet(isPresented: $isAdding, onDismiss: selectAddedFacility) {
                        NavigationStack {
                            HealthFacilityEditor(store: store, babyID: babyID) { record in
                                addedFacility = (record, store.epoch)
                            }
                        }
                    }
                }
            }

            if !remaining.isEmpty {
                Section(recent.isEmpty ? "Клиники" : "Другие клиники") {
                    ForEach(remaining) { record in
                        facilityButton(record)
                    }
                }
            }
        }
        .navigationTitle("Выбрать клинику")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Отмена") { dismiss() }
            }
        }
    }

    private func facilityButton(_ record: HealthRecord) -> some View {
        Button {
            choose(record)
        } label: {
            HStack {
                HealthFacilityLabel(facility: record.directoryFacility)
                Spacer()
                if record.id == selection?.id {
                    Image(systemName: "checkmark")
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityAddTraits(record.id == selection?.id ? .isSelected : [])
    }

    private func selectAddedFacility() {
        guard let added = addedFacility else { return }
        addedFacility = nil
        guard added.epoch == store.epoch else { return }
        choose(added.record)
    }

    private func choose(_ record: HealthRecord?) {
        selection = record
        dismiss()
    }
}

private struct HealthFacilityLabel: View {
    let facility: MedicalFacility?

    var body: some View {
        if let facility {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.related) {
                Text(facility.name)
                    .foregroundStyle(.primary)

                if let address = facility.address {
                    Text(address)
                        .font(AppDesign.Typography.detail)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private extension HealthStore {
    var facilityDirectory: [HealthRecord] {
        guard let babyID else { return [] }

        return records.filter { $0.babyID == babyID && $0.directoryFacility != nil }.sorted {
            let left = $0.directoryFacility?.name ?? ""
            let right = $1.directoryFacility?.name ?? ""

            return left.localizedStandardCompare(right) == .orderedAscending
        }
    }
}

private extension HealthRecord {
    var directoryFacility: MedicalFacility? {
        guard case let .facility(facility) = body else { return nil }

        return facility
    }
}
