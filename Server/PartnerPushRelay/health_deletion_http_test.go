package main

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
)

// DR/HE-SYNC: a pending deletion blocks old and new clients only for its
// exact family; lost responses, abort and final revoke must not cross targets.
func TestHealthDeletionFenceHTTP(t *testing.T) {
	handler, repo := newStubHealthHandler()
	handler.authorize = healthIdentityAuthorization(func(_ context.Context, _, token string) (string, error) {
		return token, nil
	}, false)
	owner, guest := true, false
	zero, one := int64(0), int64(1)
	rev0, rev2 := uint64(0), uint64(2)
	key, wrongKey := strings.Repeat("a", 64), strings.Repeat("b", 64)
	blob := "AAEC"
	roster := &partnerRoster{
		Version: 1, DiaryID: stubHealthDiaryID, OwnerRecordName: stubHealthOwner, IssuedAt: 1000,
		Participants: []rosterParticipant{{stubHealthOwner, "owner"}, {stubHealthWriter, "readWrite"}},
	}
	ownerReq := healthRequest{
		Environment: "sandbox", Account: stubHealthOwner, WebAuthToken: stubHealthOwner,
		Diary:   diaryRef{stubHealthDiaryID, stubHealthShare, stubHealthZone, stubHealthOwner, &owner},
		Version: &zero, Capability: key, Roster: roster, RosterRevision: &rev0,
	}
	sendTo := func(path string, input healthRequest, want int) {
		t.Helper()
		data, err := json.Marshal(input)
		if err != nil {
			t.Fatal(err)
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, httptest.NewRequest(http.MethodPost, path, bytes.NewReader(data)))
		if w.Code != want {
			t.Fatalf("%s: status %d body %q, want %d", input.Action, w.Code, w.Body.String(), want)
		}
	}
	send := func(input healthRequest, want int) { sendTo("/v1/health", input, want) }
	status := func(input healthRequest, want string) healthResult {
		t.Helper()
		input.Action, input.Roster = "statusDeletion", nil
		data, err := json.Marshal(input)
		if err != nil {
			t.Fatal(err)
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, httptest.NewRequest(http.MethodPost, "/v1/health", bytes.NewReader(data)))
		var result healthResult
		if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil || w.Code != 200 || result.DeletionStatus != want {
			t.Fatalf("status: HTTP %d body %q, want %q; %v", w.Code, w.Body.String(), want, err)
		}
		return result
	}
	push := ownerReq
	push.Action, push.Blob = "push", &blob
	send(push, 200)
	ownerWithoutRoster := ownerReq
	ownerWithoutRoster.Action, ownerWithoutRoster.Roster = "pull", nil
	send(ownerWithoutRoster, 200)
	sendTo("/v2/health", ownerWithoutRoster, 200)

	other := ownerReq
	other.Diary.ID = "20000000-0000-0000-0000-000000000002"
	other.Diary.ZoneName = "independent-zone"
	otherRoster := *roster
	otherRoster.DiaryID = other.Diary.ID
	other.Roster = &otherRoster
	other.Action, other.Blob = "push", &blob
	send(other, 200)

	prepare := ownerReq
	prepare.Action, prepare.Version = "prepareDeletion", &one
	prepare.OperationID = "11111111-1111-4111-8111-111111111111"
	prepare.DeletionMode, prepare.DeletionRevision = "present", &rev0
	status(prepare, "notApplied")
	// A status read is not a fence against a delayed prepare. Close only
	// the stale intent, without interrupting the guest or a newer operation.
	late := prepare
	late.OperationID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
	abandon := late
	abandon.Action, abandon.Roster = "abandonDeletion", nil
	send(abandon, 200)
	send(abandon, 200)
	status(late, "abandoned")
	send(late, 409)
	changed := prepare
	changed.Version = &zero
	send(changed, 409)
	changed.DeletionMode = "absent"
	send(changed, 409) // an absent observation must not erase a newly created copy
	// DR/HE-SYNC: without the correct Health capability the existing API
	// cannot install a barrier, and both guest routes still read the copy.
	// A client must not confuse this with an absent remote copy.
	missingKey := prepare
	missingKey.Capability = wrongKey
	send(missingKey, 409)
	guestBeforeFence := ownerReq
	guestBeforeFence.Action = "pull"
	guestBeforeFence.Diary.IsOwner, guestBeforeFence.Roster = &guest, nil
	guestBeforeFence.Account, guestBeforeFence.WebAuthToken = stubHealthWriter, stubHealthWriter
	send(guestBeforeFence, 200)
	sendTo("/v2/health", guestBeforeFence, 200)
	send(prepare, 200)
	status(prepare, "pending")
	abandon.OperationID = prepare.OperationID
	send(abandon, 409)
	send(prepare, 200) // lost acknowledgement
	pull := ownerReq
	pull.Action = "pull"
	send(pull, 503)
	guestPull := pull
	guestPull.Diary.IsOwner, guestPull.Roster = &guest, nil
	guestPull.Account, guestPull.WebAuthToken = stubHealthWriter, stubHealthWriter
	send(guestPull, 503)
	sendTo("/v2/health", guestPull, 503)
	compact := ownerReq
	compact.Action, compact.Blob, compact.Version = "compact", &blob, &one
	send(compact, 503)
	sendTo("/v2/health", compact, 503)
	other.Action, other.Blob = "pull", nil
	send(other, 200)
	// Another owner device can rotate the key while a prepare is in
	// transit. Retiring that old intent must not require or change the new key.
	stale := other
	stale.Action, stale.Version = "prepareDeletion", &one
	stale.OperationID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
	stale.DeletionMode, stale.DeletionRevision = "present", &rev0
	status(stale, "notApplied")
	rotate := other
	rotate.Action, rotate.Version, rotate.Blob, rotate.NewCapability = "push", &one, &blob, &wrongKey
	send(rotate, 200)
	status(stale, "notApplied")
	retire := stale
	retire.Action, retire.Roster = "abandonDeletion", nil
	send(retire, 200)
	status(stale, "abandoned")
	send(stale, 409)
	send(other, 403)
	other.Capability = wrongKey
	send(other, 200)

	cancel := ownerReq
	cancel.Action, cancel.OperationID, cancel.Roster = "cancelDeletion", prepare.OperationID, nil
	cancel.Capability = wrongKey
	send(cancel, 409)
	cancel.Capability = key
	send(cancel, 200)
	send(cancel, 200) // lost cancellation acknowledgement
	status(prepare, "cancelled")
	send(pull, 200)
	// A participant may have been removed after the last native read.
	// Cancellation alone must never grant the pre-fence rights again.
	send(guestPull, 403)
	sendTo("/v2/health", guestPull, 403)
	delayed := ownerReq
	delayed.Action = "roster"
	send(delayed, 409) // a pre-cancellation roster must not resurrect the old guest
	refreshed := *roster
	publish := ownerReq
	publish.Action, publish.Roster, publish.RosterRevision = "roster", &refreshed, &rev2
	send(publish, 200)
	status(prepare, "cancelled")
	send(cancel, 200) // an old replay cannot expire the freshly published roster
	send(guestPull, 200)
	send(prepare, 409) // cancelled operation cannot be resurrected

	prepare.OperationID = "22222222-2222-4222-8222-222222222222"
	prepare.DeletionRevision = &rev2
	send(prepare, 200)
	oldStatus := prepare
	oldStatus.OperationID, oldStatus.DeletionRevision = cancel.OperationID, &rev0
	status(oldStatus, "cancelled")
	send(cancel, 200) // replay the receipt without undoing the newer fence
	send(pull, 503)
	finish := ownerReq
	finish.Action, finish.OperationID, finish.Roster = "commitDeletion", prepare.OperationID, nil
	invalidFinish := finish
	invalidFinish.DeletionRevision = &rev0
	send(invalidFinish, 400)
	send(finish, 200)
	status(prepare, "committed")
	send(finish, 200) // lost final acknowledgement
	cancel.OperationID = prepare.OperationID
	send(cancel, 409)
	send(pull, 503)
	send(other, 200)
	family := digest("sandbox", stubHealthOwner, stubHealthZone, stubHealthShare)
	if repo.rows[family].Capability != "" || len(repo.history[family]) != 0 || !repo.rosters[family].Revoked {
		t.Fatal("final deletion must erase the original Health copy and revoke the roster")
	}
}

// DR/HE-SYNC: a missing key permits owner-only access revocation, not erase.
// A rejected CloudKit deletion can cancel only its own barrier; old clients,
// later operations and the encrypted copy remain isolated.
func TestHealthAccessOnlyDeletionFenceHTTP(t *testing.T) {
	handler, repo := newStubHealthHandler()
	handler.authorize = healthIdentityAuthorization(func(_ context.Context, _, token string) (string, error) {
		return token, nil
	}, false)
	owner, guest := true, false
	zero := int64(0)
	rev0, rev2 := uint64(0), uint64(2)
	key := strings.Repeat("a", 64)
	blob := "AAEC"
	roster := &partnerRoster{
		Version: 1, DiaryID: stubHealthDiaryID, OwnerRecordName: stubHealthOwner, IssuedAt: 1000,
		Participants: []rosterParticipant{{stubHealthOwner, "owner"}, {stubHealthWriter, "readWrite"}},
	}
	base := healthRequest{
		Environment: "sandbox", Account: stubHealthOwner, WebAuthToken: stubHealthOwner,
		Diary:   diaryRef{stubHealthDiaryID, stubHealthShare, stubHealthZone, stubHealthOwner, &owner},
		Version: &zero, Capability: key, Roster: roster,
	}
	send := func(path string, input healthRequest, want int) healthResult {
		t.Helper()
		data, err := json.Marshal(input)
		if err != nil {
			t.Fatal(err)
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, httptest.NewRequest(http.MethodPost, path, bytes.NewReader(data)))
		if w.Code != want {
			t.Fatalf("%s %s: status %d body %q, want %d", path, input.Action, w.Code, w.Body.String(), want)
		}
		var result healthResult
		if want == 200 {
			if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
				t.Fatal(err)
			}
		}
		return result
	}
	push := base
	push.Action, push.Blob = "push", &blob
	send("/v1/health", push, 200)
	family := digest("sandbox", stubHealthOwner, stubHealthZone, stubHealthShare)
	original, originalHistory := repo.rows[family], append([]healthSnapshot(nil), repo.history[family]...)

	prepare := base
	prepare.Action, prepare.Roster, prepare.Capability = "prepareDeletion", nil, ""
	prepare.OperationID = "11111111-1111-4111-8111-111111111111"
	prepare.DeletionMode, prepare.DeletionRevision = "accessOnly", &rev0
	unauthorized := prepare
	unauthorized.Account, unauthorized.WebAuthToken = stubHealthWriter, stubHealthWriter
	send("/v2/health", unauthorized, 403)
	status := prepare
	status.Action = "statusDeletion"
	if got := send("/v2/health", status, 200).DeletionStatus; got != "notApplied" {
		t.Fatalf("initial status: %s", got)
	}
	late := prepare
	late.OperationID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
	abandon := late
	abandon.Action = "abandonDeletion"
	if got := send("/v2/health", abandon, 200).DeletionStatus; got != "abandoned" {
		t.Fatalf("abandon status: %s", got)
	}
	send("/v2/health", late, 409)
	send("/v2/health", prepare, 200)
	send("/v2/health", prepare, 200)
	if got := send("/v2/health", status, 200).DeletionStatus; got != "pending" {
		t.Fatalf("prepared status: %s", got)
	}
	pull := base
	pull.Action, pull.Roster = "pull", nil
	pull.Diary.IsOwner, pull.Account, pull.WebAuthToken = &guest, stubHealthWriter, stubHealthWriter
	send("/v1/health", pull, 503)
	send("/v2/health", pull, 503)
	cancel := prepare
	cancel.Action, cancel.DeletionRevision = "cancelDeletion", nil
	wrongFamily := cancel
	wrongFamily.Diary.ZoneName = "other-zone"
	send("/v2/health", wrongFamily, 409)
	send("/v2/health", pull, 503)
	send("/v2/health", cancel, 200)
	send("/v2/health", cancel, 200)
	if got := send("/v2/health", status, 200).DeletionStatus; got != "cancelled" {
		t.Fatalf("cancelled status: %s", got)
	}
	send("/v1/health", pull, 403)
	delayed := base
	delayed.Action = "roster"
	send("/v2/health", delayed, 409)
	refreshed := base
	refreshed.Action, refreshed.RosterRevision = "roster", &rev2
	send("/v2/health", refreshed, 200)
	send("/v2/health", status, 200)
	send("/v2/health", cancel, 200)
	send("/v1/health", pull, 200)
	if !reflect.DeepEqual(repo.rows[family], original) || !reflect.DeepEqual(repo.history[family], originalHistory) {
		t.Fatal("cancelling access-only fence changed the encrypted copy")
	}

	prepare.OperationID = "22222222-2222-4222-8222-222222222222"
	prepare.DeletionRevision = &rev2
	send("/v1/health", prepare, 200)
	send("/v2/health", cancel, 200)
	send("/v2/health", pull, 503)
	commit := prepare
	commit.Action, commit.DeletionRevision = "commitDeletion", nil
	send("/v2/health", commit, 200)
	send("/v2/health", commit, 200)
	status = prepare
	status.Action = "statusDeletion"
	if got := send("/v2/health", status, 200).DeletionStatus; got != "committed" {
		t.Fatalf("committed status: %s", got)
	}
	send("/v2/health", cancel, 200)
	send("/v2/health", pull, 503)
	send("/v1/health", pull, 503)
	if !reflect.DeepEqual(repo.rows[family], original) || !reflect.DeepEqual(repo.history[family], originalHistory) ||
		!repo.rosters[family].Revoked {
		t.Fatal("committing access-only fence must revoke access while retaining the exact encrypted copy")
	}
}
