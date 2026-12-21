# Shared Sleep V1: CloudKit Development gate

This is a design for **three new app-owned types** in the same deployed container, not a generated CloudKit schema export and not a production schema migration. Do not edit the locked `CD_*` schema snapshot to simulate deployment.

| Record type | Scope | Custom field | Access path |
| --- | --- | --- | --- |
| `SleepDiaryHeadV1` | Established family zone-wide share | `payload`: Bytes, single value | Direct stable record ID; update with CAS |
| `SleepSessionV1` | Same zone | `payload`: Bytes, single value | Direct stable record ID; mutable body, immutable history link |
| `SleepCommandReceiptV1` | Same zone | `payload`: Bytes, single value | Direct stable operation ID; create-only through the app |

Do not create any public-database records, public grants or query indexes for these types. A private-database owner uses the existing zone ID from the stored share; an accepted private participant uses the matching existing share zone ID from the shared database. Read-only participants may read but cannot write. Data is in the diary's iCloud zone and never sent to the notification relay. CloudKit's server permissions, not record-name secrecy, are the boundary.

Fetching metadata is read-only and does not create a `CKShare`. The adapter verifies the live specific zone and current account. It requires zone-wide sharing and atomic capability and refuses root-hierarchy shares. The server must honor one same-zone `.ifServerRecordUnchanged` atomic batch of head, session and operation receipt. A network error or missing per-record result is not a successful or refused command. Re-read the exact operation receipt after unknown outcomes and retry against the original observed revision. A receipt from a different operation/request never authorizes replay.

Records use one bounded, versioned envelope per session. The adapter rejects oversized payloads without writing partial results; app logic must still permit ending an already accepted session. A deleted session leaves an empty tombstone containing the link to its previous session. Removing that record directly or otherwise breaking the linked history is not supported. No historical result should silently become empty after a network or decode failure.

## Required Apple-platform run before enabling a production rollout

Use a Development container and disposable Apple IDs with a fresh synthetic family diary. Do not use an existing personal diary. Confirm these tests and export the actual Development schema only after the record types legitimately exist there through the app workflow.

1. Create/share a normal Core Data diary from owner A. Accept as writeable B. Fetch the same live zone-wide share in A private and B shared DB scopes; verify both report atomic capability. Create the app-owned head from A. Verify B can fetch by known name, commit to the same session, and unrelated Core Data import/export ignores these types without error.
2. Start a timer from each phone concurrently. Exactly one head CAS wins. Exercise running to paused on B, reconnect A, resume, and have both finish the same revision simultaneously. Read the two databases again. Verify one terminal session with only positive asleep intervals and one committed receipt per operation.
3. Hold a finish response, then resend the operation after restart. Verify the previously committed receipt and unchanged final segments. Reject an old pause/resume after a newer revision instead of changing it. Compare duration, history/edit/delete, backups, Live Activity and paired Watch against the canonical result.
4. Give a disposable third participant read-only access; verify canonical history reads and failed mutations. Revoke access, queue an offline command before account switch, and verify it does not run against another account or diary. Purge the test share and verify no app-owned data remains in that zone.
5. Enable silent head-only subscriptions for owner/private and guest/shared. Verify another device reconciles after the APNs hint, with no diary content in the push and no external relay. Suppress/coalesce APNs and confirm foreground refresh still sees the current canonical generation. Force-quit delivery is not guaranteed.
6. Inspect overlapping legacy activity with a pre-V1 build; make sure app-owned records are not imported as legacy sleep rows and verify separately that existing legacy data is never silently merged or destroyed. Test release enablement for a missing schema: existing diary must keep working, but no V1 command should pretend to succeed.

Apple references: [zone-wide sharing](https://developer.apple.com/documentation/cloudkit/ckrecordzone/share), [atomic capability](https://developer.apple.com/documentation/cloudkit/ckrecordzone/capabilities-swift.struct/atomic), [per-record results and save policy](https://developer.apple.com/documentation/cloudkit/ckdatabase/modifyrecords(saving:deleting:savepolicy:atomically:)), [Core Data sharing workflow](https://developer.apple.com/videos/play/wwdc2021/10015/).
