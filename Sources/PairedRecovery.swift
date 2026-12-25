import Foundation

struct PairedRecoveryDiscard {
    let candidate: PairedRecoveryJournalStore.DiscardCandidate
    let generation: UUID
}

extension AppStore {
    func waitForPairedReceiptCleanup(unlessPaired: Bool = false) async throws {
        guard !unlessPaired else { return }
        let generation = persistence.generation
        let accessRevision = autoExportAccessRevision
        while let cleanup = pairedReceiptCleanupTask {
            #if DEBUG
                beforePairedReceiptCleanupWait?()
            #endif
            await cleanup.value
        }
        try Task.checkCancellation()
        guard persistence.generation == generation, autoExportAccessRevision == accessRevision
        else { throw Persistence.Failure.diaryChanged }
    }

    /// Cleanup is best effort and never competes with either kind of import.
    /// A failed journal read is not proof that the journal is absent.
    func cleanupOrphanedPairedReceipt() async {
        if let task = pairedReceiptCleanupTask {
            await task.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            defer { pairedReceiptCleanupTask = nil }
            await performOrphanedPairedReceiptCleanup()
        }
        pairedReceiptCleanupTask = task
        await task.value
    }

    private func performOrphanedPairedReceiptCleanup() async {
        guard !persistence.hasPendingPairedRecovery,
              let lease = try? PairedRecoveryJournalStore.acquireLease() else { return }
        defer { PairedRecoveryJournalStore.releaseLease(lease) }
        guard canImportDiary, persistence.isLoaded, health.isReady else { return }
        let store = PairedRecoveryJournalStore(directory: persistence.pairedRecoveryDirectory)
        do {
            guard try await store.load() == nil else { return }
            try await health.clearOrphanedRecoveryReceipt()
        } catch {
            // Retry on a later normal Health load or diary import.
        }
    }

    /// An ordinary import may proceed while a different recovery is pending,
    /// but cannot replace or reuse that recovery's reserved diary identity.
    func checkIndependentDiaryImport(snapshotID: UUID, replacing target: UUID?, paired: Bool) async throws {
        guard !paired, persistence.hasPendingPairedRecovery else { return }
        guard let owner = persistence.confirmedStoreOwnership else { throw PairedRecoveryError.differentOwner }
        let generation = persistence.generation
        let store = PairedRecoveryJournalStore(directory: persistence.pairedRecoveryDirectory)
        guard let journal = try await store.load() else { throw PairedRecoveryError.incompleteOperation }
        try Task.checkCancellation()
        guard persistence.isLoaded, persistence.generation == generation,
              persistence.confirmedStoreOwnership == owner
        else { throw PairedRecoveryError.differentOwner }
        guard snapshotID != journal.diary.baby.id, target != journal.diary.baby.id else {
            throw PairedRecoveryError.diaryChanged
        }
    }

    func canOfferDiaryReplacement(_ target: UUID) async -> Bool {
        guard persistence.hasPendingPairedRecovery else { return true }
        let generation = persistence.generation
        let store = PairedRecoveryJournalStore(directory: persistence.pairedRecoveryDirectory)
        do {
            guard let journal = try await store.load() else { return false }
            return persistence.isLoaded && persistence.generation == generation && journal.diary.baby.id != target
        } catch {
            return false
        }
    }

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
        try await waitForPairedReceiptCleanup()
        let lease = try PairedRecoveryJournalStore.acquireLease()
        defer { PairedRecoveryJournalStore.releaseLease(lease) }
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
        try await waitForPairedReceiptCleanup()
        let lease = try PairedRecoveryJournalStore.acquireLease()
        defer { PairedRecoveryJournalStore.releaseLease(lease) }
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

    /// Loads the exact pending intent before asking for confirmation. No
    /// backup files, key or Health entitlement are needed to stop it.
    func preparePairedRecoveryDiscard() async throws -> PairedRecoveryDiscard {
        guard canImportDiary, persistence.supportsDurablePairedRecovery,
              let owner = persistence.confirmedStoreOwnership else { throw ActivityActionFailure.unavailable }
        let generation = persistence.generation
        let store = PairedRecoveryJournalStore(directory: persistence.pairedRecoveryDirectory)
        guard let candidate = try await store.discardCandidate() else { throw PairedRecoveryError.incompleteOperation }
        try Task.checkCancellation()
        guard canImportDiary, persistence.isLoaded, persistence.generation == generation,
              persistence.confirmedStoreOwnership == owner, candidate.journal.belongs(to: owner)
        else { throw PairedRecoveryError.differentOwner }
        return PairedRecoveryDiscard(candidate: candidate, generation: generation)
    }

    /// Checks the owner and removes only the previously confirmed file, with
    /// no suspension between the final ownership check and unlink.
    func discardPairedRecovery(_ pending: PairedRecoveryDiscard) async throws {
        let lease = try PairedRecoveryJournalStore.acquireLease()
        defer { PairedRecoveryJournalStore.releaseLease(lease) }
        try Task.checkCancellation()
        guard canImportDiary, persistence.isLoaded, persistence.generation == pending.generation,
              persistence.confirmedStoreOwnership == pending.candidate.journal.ownership
        else { throw PairedRecoveryError.differentOwner }
        try PairedRecoveryJournalStore.discard(
            pending.candidate, directory: persistence.pairedRecoveryDirectory, lease: lease
        )
        finishPairedRecovery()
    }

    private func completePairedRecovery(
        _ initial: PairedRecoveryJournal, records: [HealthRecord], store: PairedRecoveryJournalStore,
        generation: UUID
    ) async throws {
        var journal = initial
        let id = journal.diary.baby.id
        let receipt = try journal.healthReceipt()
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
        if journal.phase == .diaryCommitted {
            try await requirePairedDiary(journal, generation: generation)
            try await restorePairedHealth(records, receipt: receipt, journal: journal, generation: generation)
            #if DEBUG
                try afterPairedHealthWrite?()
            #endif
            try journal.markHealthCommitted()
            try await store.save(journal)
            try checkPairedRecoveryContext(journal.ownership, generation: generation)
        }
        // The completed phase is durable before receipt cleanup. If cleanup
        // fails, retain the journal for a safe retry; it will not reapply Health.
        try await health.clearRecoveryReceipt(receipt)
        try checkPairedRecoveryContext(journal.ownership, generation: generation)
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
        _ records: [HealthRecord], receipt: HealthRecoveryReceipt, journal: PairedRecoveryJournal, generation: UUID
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
        try await health.restorePaired(records, receipt: receipt, epoch: epoch)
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
