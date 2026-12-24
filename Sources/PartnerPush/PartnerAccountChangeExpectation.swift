/// Verified outcome of an `AppStore.checkAccount` run that may resolve a
/// pending partner-card account decision. A temporary failure or an
/// unverifiable identity notifies nothing and keeps the decision open.
enum PartnerAccountCheckOutcome: Equatable {
    /// `.noAccount` or `.restricted`: a confirmed sign-out.
    case signedOut
    /// `.available` with a freshly verified CloudKit user record name.
    case verified(account: String)
}

/// Cards armed by a raw `CKAccountChanged` signal, with the account each card
/// was provably bound to at signal time. Closing waits for a verified check:
/// a confirmed sign-out closes every armed card, a verified account closes
/// only the cards bound elsewhere.
struct PartnerAccountChangeExpectation: Equatable {
    /// Every card visible at signal time, including cards without a provable
    /// account.
    let activityIDs: Set<String>
    /// Card ID → proven account binding. A card without an entry has no
    /// provable account, and a verified check alone is not evidence against
    /// it.
    let activityAccounts: [String: String]

    /// A repeated signal re-arms with the cards visible then. The ID set
    /// grows, and the binding of an already-armed card stays the one captured
    /// at its first signal: later evidence cannot retroactively confirm the
    /// scope it was armed with.
    func merging(_ fresh: PartnerAccountChangeExpectation) -> PartnerAccountChangeExpectation {
        let newIDs = fresh.activityIDs.subtracting(activityIDs)
        return PartnerAccountChangeExpectation(
            activityIDs: activityIDs.union(fresh.activityIDs),
            activityAccounts: activityAccounts.merging(
                fresh.activityAccounts.filter { newIDs.contains($0.key) }
            ) { _, original in original }
        )
    }

    /// Armed cards the completed check closes with `account_changed`.
    func cardsToClose(after outcome: PartnerAccountCheckOutcome) -> Set<String> {
        switch outcome {
        case .signedOut:
            activityIDs
        case let .verified(account):
            Set(activityAccounts.filter { $0.value != account }.keys)
        }
    }
}
