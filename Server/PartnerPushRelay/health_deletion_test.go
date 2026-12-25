package main

import (
	"context"
	"encoding/json"
	"errors"
	"reflect"
	"strings"
	"testing"
	"time"
)

// DR/HE-SYNC: the exact Health family can be fenced, retried, rolled back or
// finalized without letting an older operation undo a later one.
func TestHealthDeletionFenceTransitions(t *testing.T) {
	key := strings.Repeat("a", 64)
	intent := healthDeletionIntent{OperationID: "first", Mode: "present", Version: 7, Capability: key}
	original := healthSnapshot{Version: 7, Capability: key}
	initial := healthRosterState{storedRoster: storedRoster{IssuedAt: 42, Participants: map[string]string{"owner": "owner"}}}
	state, head, err := beginHealthDeletion(initial, original, intent)
	if err != nil || state.DeletionRevision != 1 || state.Deletion == nil || head.Version != 8 || head.Capability != "" {
		t.Fatalf("prepare: state=%+v head=%+v err=%v", state, head, err)
	}
	retry, retriedHead, err := beginHealthDeletion(state, head, intent)
	if err != nil || retry.DeletionRevision != 1 || !reflect.DeepEqual(retriedHead, head) {
		t.Fatalf("lost prepare acknowledgement: state=%+v head=%+v err=%v", retry, retriedHead, err)
	}
	encoded, err := json.Marshal(state)
	if err != nil {
		t.Fatal(err)
	}
	var reopened healthRosterState
	if err := json.Unmarshal(encoded, &reopened); err != nil || !reflect.DeepEqual(reopened, state) {
		t.Fatalf("roster persistence lost the fence: state=%+v reopened=%+v err=%v", state, reopened, err)
	}
	other := intent
	other.OperationID = "other"
	if _, _, err = beginHealthDeletion(state, head, other); !errors.Is(err, errHealthConflict) {
		t.Fatalf("another operation must not replace the fence: %v", err)
	}
	if _, _, err = resolveHealthDeletion(state, head, "other", key, false); !errors.Is(err, errHealthConflict) {
		t.Fatalf("another operation must not cancel the fence: %v", err)
	}
	if _, _, err = resolveHealthDeletion(state, head, intent.OperationID, strings.Repeat("b", 64), false); !errors.Is(err, errHealthConflict) {
		t.Fatalf("wrong capability must not cancel the fence: %v", err)
	}
	cancelled, restored, err := resolveHealthDeletion(state, head, intent.OperationID, key, false)
	if err != nil || cancelled.Deletion != nil || cancelled.DeletionRevision != 2 || !reflect.DeepEqual(restored, original) {
		t.Fatalf("cancel: state=%+v head=%+v err=%v", cancelled, restored, err)
	}
	if _, _, err = resolveHealthDeletion(cancelled, restored, intent.OperationID, key, false); err != nil {
		t.Fatalf("lost cancel acknowledgement: %v", err)
	}
	if _, _, err = beginHealthDeletion(cancelled, restored, intent); !errors.Is(err, errHealthConflict) {
		t.Fatalf("old prepare must not recreate a cancelled fence: %v", err)
	}
	second := healthDeletionIntent{OperationID: "second", Mode: "present", Version: 7, Revision: 2, Capability: key}
	state, head, err = beginHealthDeletion(cancelled, restored, second)
	if err != nil {
		t.Fatal(err)
	}
	replayedCancel, replayedHead, err := resolveHealthDeletion(state, head, intent.OperationID, key, false)
	if err != nil || replayedCancel.Deletion.OperationID != second.OperationID || !reflect.DeepEqual(replayedHead, head) {
		t.Fatalf("old cancellation receipt must not remove a newer fence: %v", err)
	}
	state, head, err = resolveHealthDeletion(state, head, second.OperationID, key, false)
	if err != nil {
		t.Fatal(err)
	}
	third := healthDeletionIntent{OperationID: "third", Mode: "present", Version: 7, Revision: 4, Capability: key}
	state, head, err = beginHealthDeletion(state, head, third)
	if err != nil {
		t.Fatal(err)
	}
	status, err := healthDeletionStatus(state, head, intent)
	if err != nil || status != "cancelled" {
		t.Fatalf("older receipt after another cancelled operation: %q, %v", status, err)
	}
	replayedCancel, replayedHead, err = resolveHealthDeletion(state, head, intent.OperationID, key, false)
	if err != nil || replayedCancel.Deletion.OperationID != third.OperationID || !reflect.DeepEqual(replayedHead, head) {
		t.Fatalf("older cancellation must not remove the third fence: %v", err)
	}
	final, finalHead, err := resolveHealthDeletion(state, head, third.OperationID, key, true)
	if err != nil || !final.Deletion.Final || final.Deletion.OriginalCapability != "" || !final.Revoked {
		t.Fatalf("finalize: state=%+v head=%+v err=%v", final, finalHead, err)
	}
	if _, _, err = resolveHealthDeletion(final, finalHead, third.OperationID, key, true); err != nil {
		t.Fatalf("lost final acknowledgement: %v", err)
	}
	if _, _, err = resolveHealthDeletion(final, finalHead, third.OperationID, key, false); !errors.Is(err, errHealthConflict) {
		t.Fatalf("final deletion must not be cancelled: %v", err)
	}

	absent := healthDeletionIntent{OperationID: "absent", Mode: "absent", Version: 0, Capability: key}
	if _, _, err = beginHealthDeletion(initial, original, absent); !errors.Is(err, errHealthConflict) {
		t.Fatalf("a copy created after absent inspection must not be erased: %v", err)
	}
	absentState, absentHead, err := beginHealthDeletion(initial, healthSnapshot{}, absent)
	if err != nil || absentState.Deletion == nil || absentHead.Version != 0 {
		t.Fatalf("prepare absent: state=%+v head=%+v err=%v", absentState, absentHead, err)
	}
	alreadyRevoked := initial
	alreadyRevoked.Revoked = true
	accessOnly := healthDeletionIntent{OperationID: "access-only", Mode: "accessOnly"}
	revokedFence, unchangedHead, err := beginHealthDeletion(alreadyRevoked, original, accessOnly)
	if err != nil || !reflect.DeepEqual(unchangedHead, original) {
		t.Fatalf("access-only changed head: %v", err)
	}
	revokedAfterCancel, unchangedHead, err := resolveHealthDeletion(
		revokedFence, unchangedHead, accessOnly.OperationID, "", false,
	)
	if err != nil || !revokedAfterCancel.Revoked || !reflect.DeepEqual(unchangedHead, original) {
		t.Fatalf("cancellation restored previously revoked rights: %v", err)
	}

	// DR: a changed or unprovable roster is expired atomically with
	// cancellation, without discarding ciphertext, revoking the family or
	// resetting the fencing revision. A late retry cannot expire a newer roster.
	active := initial
	active.ExpiresAt = 900
	pending, pendingHead, err := beginHealthDeletion(active, original, intent)
	if err != nil {
		t.Fatal(err)
	}
	unchanged, unchangedHead, err := resolveHealthDeletion(pending, pendingHead, intent.OperationID, key, false)
	if err != nil || unchanged.ExpiresAt != 0 || !reflect.DeepEqual(unchangedHead, original) {
		t.Fatalf("cancellation re-enabled the pre-fence roster: %+v, %v", unchanged, err)
	}
	newRoster := unchanged
	newRoster.IssuedAt++
	newRoster.ExpiresAt = 1200
	replayed, _, err := resolveHealthDeletion(newRoster, unchangedHead, intent.OperationID, key, false)
	if err != nil || replayed.ExpiresAt != 1200 {
		t.Fatalf("old cancellation expired a newer roster: %+v, %v", replayed, err)
	}
}

// A legacy write and the deletion barrier contend on one transactional
// family state: whichever commits first forces the other to stop.
func TestHealthDeletionFenceRacesLegacyWrite(t *testing.T) {
	key := strings.Repeat("a", 64)
	for attempt := 0; attempt < 100; attempt++ {
		repo := &healthMemoryRepository{
			rows:    map[string]healthSnapshot{"family": {Version: 1, Capability: key}},
			history: make(map[string][]healthSnapshot), rosters: make(map[string]healthRosterState),
		}
		start := make(chan struct{})
		results := make(chan error, 2)
		go func() {
			<-start
			_, err := repo.PrepareDeletion(context.Background(), "family",
				healthDeletionIntent{OperationID: "operation", Mode: "present", Version: 1, Capability: key})
			results <- err
		}()
		go func() {
			<-start
			results <- repo.CAS(context.Background(), "family", 1,
				healthSnapshot{Version: 2, Capability: key, Blob: []byte("new")}, healthAuthorization{})
		}()
		close(start)
		first, second := <-results, <-results
		if (first == nil) == (second == nil) {
			t.Fatalf("exactly one operation must succeed: %v, %v", first, second)
		}
		failure := first
		if failure == nil {
			failure = second
		}
		if !errors.Is(failure, errHealthConflict) && !errors.Is(failure, errUnavailable) {
			t.Fatalf("unexpected failure: %v", failure)
		}
	}
}

// DR: a pre-fence roster on an ordinary read or write must not refresh or
// expand access, while the owner's encrypted data path remains usable.
func TestHealthRosterRevisionFencesIncidentalPublication(t *testing.T) {
	ctx := context.Background()
	key := strings.Repeat("a", 64)
	zero, currentRevision := uint64(0), uint64(2)
	oldRoster := storedRoster{IssuedAt: 10, Participants: map[string]string{"owner": "owner", "old": "readWrite"}}
	liveRoster := storedRoster{IssuedAt: 11, Participants: map[string]string{"owner": "owner", "new": "readOnly"}}
	repo := &healthMemoryRepository{
		rows:    map[string]healthSnapshot{"family": {Version: 1, Capability: key}},
		history: map[string][]healthSnapshot{"family": {{Version: 1, Capability: key, Blob: []byte("one")}}},
		rosters: map[string]healthRosterState{"family": {
			storedRoster: liveRoster, ExpiresAt: 0, DeletionRevision: currentRevision,
		}},
		now: time.Unix(100, 0),
	}
	stale := healthAuthorization{roster: &oldRoster, rosterRevision: &zero}
	if _, err := repo.Load(ctx, "family", healthAuthorization{}); err != nil {
		t.Fatalf("owner read without a roster: %v", err)
	}
	if _, err := repo.Changes(ctx, "family", 0, 1, stale); err != nil {
		t.Fatalf("stale incidental read: %v", err)
	}
	if err := repo.CAS(ctx, "family", 1,
		healthSnapshot{Version: 2, Capability: key, Blob: []byte("two")}, stale); err != nil {
		t.Fatalf("stale incidental write: %v", err)
	}
	if state := repo.rosters["family"]; state.ExpiresAt != 0 || !sameParticipants(state.storedRoster, liveRoster) {
		t.Fatalf("stale read/write refreshed the old roster: %+v", state)
	}
	if _, _, err := repo.UpdateRoster(ctx, "family", key, &oldRoster, nil); !errors.Is(err, errHealthRosterStale) {
		t.Fatalf("legacy explicit publication must not extend access: %v", err)
	}
	if _, _, err := repo.UpdateRoster(ctx, "family", key, &liveRoster, &currentRevision); err != nil {
		t.Fatalf("fresh verified roster: %v", err)
	}
	refreshed := repo.rosters["family"]
	if refreshed.ExpiresAt == 0 || refreshed.DeletionRevision != currentRevision {
		t.Fatalf("fresh roster was not published: %+v", refreshed)
	}
	if _, _, err := repo.UpdateRoster(ctx, "family", key, nil, nil); err != nil {
		t.Fatalf("revocation must not require a roster revision: %v", err)
	}
	if _, _, err := repo.UpdateRoster(ctx, "family", key, &liveRoster, &currentRevision); !errors.Is(err, healthRevoked) {
		t.Fatalf("a final revoke must not be undone: %v", err)
	}
}
