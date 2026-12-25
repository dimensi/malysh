import Foundation

extension AppStore {
    /// Validates the two selected archives without writing either store.
    func preparePairedRecovery(
        diaryData: Data, healthData: Data, key: String
    ) async throws -> PairedRecoveryJournal {
        guard canChangeCloudMode, healthProAccess.allowsHealth, persistence.supportsDurablePairedRecovery,
              let ownership = persistence.confirmedStoreOwnership else { throw ActivityActionFailure.unavailable }
        let generation = persistence.generation
        let backup = HealthBackup()
        let proposal = try await backup.preparePairedJournal(
            diaryData: diaryData, healthData: healthData, key: key, ownership: ownership
        )
        try checkPairedRecoveryContext(ownership, generation: generation)
        return proposal
    }

    /// Rechecks a pending intent without changing the diary, Health or journal.
    func preparePendingPairedRecovery(
        diaryData: Data, healthData: Data, key: String
    ) async throws -> PairedRecoveryJournal {
        guard ready, healthProAccess.allowsHealth, persistence.supportsDurablePairedRecovery,
              let owner = persistence.confirmedStoreOwnership else { throw ActivityActionFailure.unavailable }
        let generation = persistence.generation
        let store = PairedRecoveryJournalStore(directory: persistence.pairedRecoveryDirectory)
        guard let journal = try await store.load() else { throw PairedRecoveryError.incompleteOperation }
        guard journal.belongs(to: owner) else { throw PairedRecoveryError.differentOwner }
        _ = try await HealthBackup().recoveryRecords(
            journal: journal, diaryData: diaryData, healthData: healthData, key: key
        )
        try checkPairedRecoveryContext(owner, generation: generation)
        return journal
    }

    /// The UI calls this only after the user has confirmed the destination.
    func startPairedRecovery(
        _ proposal: PairedRecoveryJournal, diaryData: Data, healthData: Data, key: String
    ) async throws {
        try beginPairedRecovery()
        defer { finishPairedRecovery() }
        guard proposal.phase == .prepared else { throw PairedRecoveryError.invalidTransition }
        let generation = persistence.generation
        try checkPairedRecoveryContext(proposal.ownership, generation: generation)
        let backup = HealthBackup()
        let records = try await backup.recoveryRecords(
            journal: proposal, diaryData: diaryData, healthData: healthData, key: key
        )
        try checkPairedRecoveryContext(proposal.ownership, generation: generation)
        let store = PairedRecoveryJournalStore(directory: persistence.pairedRecoveryDirectory)
        try await store.create(proposal)
        try checkPairedRecoveryContext(proposal.ownership, generation: generation)
        try await completePairedRecovery(proposal, records: records, store: store, generation: generation)
    }

    /// A restart requires the same two files and the Health key again.
    func resumePairedRecovery(diaryData: Data, healthData: Data, key: String) async throws {
        try beginPairedRecovery()
        defer { finishPairedRecovery() }
        let generation = persistence.generation
        let store = PairedRecoveryJournalStore(directory: persistence.pairedRecoveryDirectory)
        guard let journal = try await store.load() else { throw PairedRecoveryError.incompleteOperation }
        try checkPairedRecoveryContext(journal.ownership, generation: generation)
        let backup = HealthBackup()
        let records = try await backup.recoveryRecords(
            journal: journal, diaryData: diaryData, healthData: healthData, key: key
        )
        try checkPairedRecoveryContext(journal.ownership, generation: generation)
        try await completePairedRecovery(journal, records: records, store: store, generation: generation)
    }

    private func completePairedRecovery(
        _ initial: PairedRecoveryJournal, records: [HealthRecord], store: PairedRecoveryJournalStore,
        generation: UUID
    ) async throws {
        var journal = initial
        let id = journal.diary.baby.id
        try Task.checkCancellation()
        if journal.phase == .prepared {
            if try persistence.baby(id: id) == nil {
                try await importPairedDiary(journal.diary)
                try checkPairedRecoveryContext(journal.ownership, generation: generation)
                #if DEBUG
                    try afterPairedDiaryWrite?()
                #endif
            }
            try await requirePairedDiary(journal, generation: generation)
            try journal.markDiaryCommitted()
            try await store.save(journal)
            try checkPairedRecoveryContext(journal.ownership, generation: generation)
        }
        try await requirePairedDiary(journal, generation: generation)
        if journal.phase == .diaryCommitted {
            try await restorePairedHealth(records, journal: journal, generation: generation)
            #if DEBUG
                try afterPairedHealthWrite?()
            #endif
            try journal.markHealthCommitted()
            try await store.save(journal)
            try checkPairedRecoveryContext(journal.ownership, generation: generation)
        }
        try await store.removeCompleted(journal)
    }

    private func requirePairedDiary(_ journal: PairedRecoveryJournal, generation: UUID) async throws {
        let id = journal.diary.baby.id
        guard let root = try persistence.babyObject(id: id), root.objectID.persistentStore == persistence.privateStore,
              try persistence.diaryAccess(babyID: id).canWrite else { throw PairedRecoveryError.diaryChanged }
        let matches = try await persistence.matchesDiarySnapshot(journal.diary)
        try checkPairedRecoveryContext(journal.ownership, generation: generation)
        guard matches else { throw PairedRecoveryError.diaryChanged }
    }

    private func restorePairedHealth(
        _ records: [HealthRecord], journal: PairedRecoveryJournal, generation: UUID
    ) async throws {
        let id = journal.diary.baby.id
        if !visibleBabies.contains(where: { $0.id == id }) {
            try await refresh()
            try checkPairedRecoveryContext(journal.ownership, generation: generation)
        }
        if selectedID != id {
            try selectAndReload(id)
        }
        await health.waitForLoad()
        try checkPairedRecoveryContext(journal.ownership, generation: generation)
        let epoch = health.epoch
        guard selectedID == id, health.isReady, health.babyID == id,
              health.canAccessEditor(babyID: id, epoch: epoch) else { throw PairedRecoveryError.healthUnavailable }
        let existing = health.records
        let preview = try await HealthBackup().previewRecoveryCopy(records, babyID: id, existing: existing)
        try checkPairedRecoveryContext(journal.ownership, generation: generation)
        guard selectedID == id, health.canAccessEditor(babyID: id, epoch: epoch)
        else { throw PairedRecoveryError.healthUnavailable }
        try await health.restore(preview.additions, epoch: epoch)
        try checkPairedRecoveryContext(journal.ownership, generation: generation)
        guard selectedID == id, health.canAccessEditor(babyID: id, epoch: epoch)
        else { throw PairedRecoveryError.healthUnavailable }
    }

    private func checkPairedRecoveryContext(_ owner: DiaryStoreOwnership, generation: UUID) throws {
        try Task.checkCancellation()
        guard healthProAccess.allowsHealth else { throw PairedRecoveryError.healthUnavailable }
        guard persistence.isLoaded, persistence.generation == generation,
              persistence.confirmedStoreOwnership == owner else { throw PairedRecoveryError.differentOwner }
    }
}
