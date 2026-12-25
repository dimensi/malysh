package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func rosterFixture(d diaryRef) *partnerRoster {
	return &partnerRoster{
		Version: 1, DiaryID: d.ID, OwnerRecordName: d.OwnerRecordName,
		IssuedAt: time.Unix(1800000000, 0).UnixMilli(),
		Participants: []rosterParticipant{
			{RecordName: d.OwnerRecordName, Permission: "owner"},
			{RecordName: "_guest", Permission: "readWrite"},
			{RecordName: "_reader", Permission: "readOnly"},
		},
	}
}

func TestPartnerRosterValid(t *testing.T) {
	diary := requestFor(true).Diary
	if !rosterFixture(diary).valid(diary) {
		t.Fatal("valid owner roster rejected")
	}
	for name, modify := range map[string]func(*partnerRoster){
		"missing owner":         func(r *partnerRoster) { r.Participants = r.Participants[1:] },
		"owner under own name":  func(r *partnerRoster) { r.Participants[0].RecordName = "_other" },
		"two owners":            func(r *partnerRoster) { r.Participants[1].Permission = "owner" },
		"duplicate participant": func(r *partnerRoster) { r.Participants[2].RecordName = "_guest" },
		"invalid permission":    func(r *partnerRoster) { r.Participants[2].Permission = "READ_WRITE" },
		"empty record name":     func(r *partnerRoster) { r.Participants[2].RecordName = "" },
		"wrong diary":           func(r *partnerRoster) { r.DiaryID = guestDiary },
		"wrong owner":           func(r *partnerRoster) { r.OwnerRecordName = "_guest" },
		"future version":        func(r *partnerRoster) { r.Version = 2 },
		"missing issuedAt":      func(r *partnerRoster) { r.IssuedAt = 0 },
		"empty participants":    func(r *partnerRoster) { r.Participants = nil },
		"too many participants": func(r *partnerRoster) { r.Participants = append(r.Participants, make([]rosterParticipant, 32)...) },
		"revoked with guests":   func(r *partnerRoster) { r.Revoked = true },
	} {
		t.Run(name, func(t *testing.T) {
			roster := rosterFixture(diary)
			modify(roster)
			if roster.valid(diary) {
				t.Fatal("invalid roster accepted")
			}
		})
	}
	revoked := partnerRoster{
		Version: 1, DiaryID: diary.ID, OwnerRecordName: diary.OwnerRecordName,
		IssuedAt: 1, Revoked: true,
		Participants: []rosterParticipant{{RecordName: diary.OwnerRecordName, Permission: "owner"}},
	}
	if !revoked.valid(diary) {
		t.Fatal("owner-only revoked roster rejected")
	}
}

func TestStoredRosterAccess(t *testing.T) {
	diary := requestFor(false).Diary
	stored := storedRoster{
		IssuedAt: time.Unix(1800000000, 0).UnixMilli(),
		Participants: map[string]string{
			digest("sandbox", "_owner"):  "owner",
			digest("sandbox", "_guest"):  "readWrite",
			digest("sandbox", "_reader"): "readOnly",
		},
	}
	owner, err := stored.access("sandbox", "_owner", diary)
	if err != nil {
		t.Fatal(err)
	}
	if !owner.CanWrite || owner.Current != digest("sandbox", "_owner") ||
		owner.Family != digest("sandbox", diary.OwnerRecordName, diary.ZoneName, diary.ShareRecordName) ||
		!owner.Accepted[digest("sandbox", "_guest")] {
		t.Fatalf("owner access: %+v", owner)
	}
	guest, err := stored.access("sandbox", "_guest", diary)
	if err != nil || !guest.CanWrite {
		t.Fatalf("readWrite participant must be allowed to write: %+v err %v", guest, err)
	}
	reader, err := stored.access("sandbox", "_reader", diary)
	if err != nil || reader.CanWrite {
		t.Fatalf("readOnly participant must not write: %+v err %v", reader, err)
	}
	if _, err := stored.access("sandbox", "_removed", diary); !errors.Is(err, errForbidden) {
		t.Fatalf("removed participant got %v, want access denied", err)
	}
	delete(stored.Participants, digest("sandbox", "_owner"))
	if _, err := stored.access("sandbox", "_guest", diary); !errors.Is(err, errForbidden) {
		t.Fatalf("roster without an owner still authorized a participant: %v", err)
	}

	// The revoked tombstone authorizes only the owner.
	revoked := storedRoster{
		IssuedAt: 3, Revoked: true,
		Participants: map[string]string{digest("sandbox", "_owner"): "owner"},
	}
	if _, err := revoked.access("sandbox", "_guest", diary); !errors.Is(err, errForbidden) {
		t.Fatalf("guest accepted by a revoked roster: %v", err)
	}
	owner, err = revoked.access("sandbox", "_owner", diary)
	if err != nil || !owner.CanWrite || !owner.Accepted[digest("sandbox", "_owner")] ||
		owner.Accepted[digest("sandbox", "_guest")] {
		t.Fatalf("owner lost access to a revoked roster: %+v err %v", owner, err)
	}
}

func TestMissingRosterNeverUsesPrivateCloudKit(t *testing.T) {
	now := time.Unix(1800000000, 0).UTC()
	verifier := &countingVerifier{inner: &stubVerifier{}}
	server := &relay{
		store: &memoryStore{rows: make(memoryRows)}, ck: verifier, now: func() time.Time { return now },
	}
	post(t, server, "/v1/devices", devicesRequest{signedRequest: requestFor(false), Revision: 1}, 2, 403)
	if verifier.calls != 0 {
		t.Fatal("missing roster must not trigger a private/shared CloudKit lookup")
	}
}

// PR: membership resolved before an identity request must not survive a roster
// change while that request is suspended.
func TestRegistrationRechecksRosterAfterIdentityResolution(t *testing.T) {
	f := newExactFixture(t)
	entered, resume := make(chan struct{}), make(chan struct{})
	f.server.identity = func(_ context.Context, _, token string) (string, error) {
		if token == "delayed-guest" {
			close(entered)
			<-resume
			return "_guest", nil
		}
		return map[string]string{"owner": "_owner", "guest": "_guest"}[token], nil
	}
	request := f.guest
	request.WebAuthToken = "delayed-guest"
	request.Revision++
	auth := credentials{hash: secretHash(authorization(2)), started: f.now}
	result := make(chan error, 1)
	go func() { result <- f.server.register(context.Background(), request, auth) }()
	<-entered
	f.setGuestAccess(t, false)
	close(resume)
	if err := <-result; !errors.Is(err, errForbidden) {
		t.Fatalf("registration after roster revocation: got %v, want access denied", err)
	}
}

type countingVerifier struct {
	inner *stubVerifier
	calls int
}

func (v *countingVerifier) verify(ctx context.Context, req signedRequest) (shareAccess, error) {
	v.calls++
	return v.inner.verify(ctx, req)
}

// An owner-published roster replaces the private-database CloudKit lookup for
// the whole family, which Advanced Data Protection accounts cannot serve.
func TestOwnerRosterAuthorizesFamilyWithoutPrivateLookup(t *testing.T) {
	now := time.Unix(1800000000, 0).UTC()
	store := &memoryStore{rows: make(memoryRows)}
	verifier := &countingVerifier{inner: &stubVerifier{}}
	push := &stubPush{}
	server := &relay{
		store: store, ck: verifier, apns: push, config: map[string]string{"sandbox": "public-token"},
		identity: func(_ context.Context, _, token string) (string, error) {
			return map[string]string{
				"owner": "_owner", "guest": "_guest", "removed": "_removed",
			}[token], nil
		},
		now: func() time.Time { return now },
	}

	owner := requestFor(true)
	roster := rosterFixture(owner.Diary)
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 1, Roster: roster}, 1, 204)

	key := rosterKey("sandbox", owner.Diary)
	var stored storedRoster
	if found, err := store.rows.load(key, now, &stored); err != nil || !found {
		t.Fatalf("roster row missing: found=%v err=%v", found, err)
	}
	if stored.IssuedAt != roster.IssuedAt || len(stored.Participants) != 3 ||
		stored.Participants[digest("sandbox", "_guest")] != "readWrite" {
		t.Fatalf("unexpected stored roster: %+v", stored)
	}
	if data := string(store.rows[key].data); strings.Contains(data, "_owner") || strings.Contains(data, "_guest") {
		t.Fatal("stored roster leaked plaintext record names")
	}
	if verifier.calls != 0 {
		t.Fatal("owner registration used the private CloudKit lookup")
	}

	// Guests send no roster; the relay resolves them against the stored one.
	guest := devicesRequest{
		signedRequest: requestFor(false), Revision: 1,
		DeviceToken: strings.Repeat("ab", 32), Kinds: []string{"sleep"},
	}
	post(t, server, "/v1/devices", guest, 2, 204)
	if verifier.calls != 0 {
		t.Fatal("guest registration used the private CloudKit lookup")
	}

	// Events flow through the stored roster to the registered guest.
	event := eventRequest{
		signedRequest: owner,
		eventInput: eventInput{
			EventID: eventID, MutationID: createID, Transition: "created", Kind: "sleep",
			OccurredAt: now.UnixMilli(), Start: now.UnixMilli() - 1000,
		},
	}
	post(t, server, "/v1/events", event, 1, 204)
	if len(push.messages) != 1 || push.messages[0].token != guest.DeviceToken {
		t.Fatalf("roster family did not deliver the owner event: %+v", push.messages)
	}

	// A removed participant is rejected even though CloudKit knows them.
	removed := requestFor(false)
	removed.InstallationID = "30000000-0000-4000-8000-000000000010"
	removed.WebAuthToken = "removed"
	post(t, server, "/v1/devices", devicesRequest{signedRequest: removed, Revision: 1}, 3, 403)

	// Only the diary owner may install a roster; a guest token is not enough.
	impostor := requestFor(true)
	impostor.InstallationID = "30000000-0000-4000-8000-000000000011"
	impostor.WebAuthToken = "guest"
	post(t, server, "/v1/devices", devicesRequest{
		signedRequest: impostor, Revision: 1, Roster: rosterFixture(impostor.Diary),
	}, 4, 403)

	// An older roster upload must not roll back the stored one.
	stale := rosterFixture(owner.Diary)
	stale.IssuedAt--
	stale.Participants = stale.Participants[:1]
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 2, Roster: stale}, 1, 204)
	if found, _ := store.rows.load(key, now, &stored); !found || len(stored.Participants) != 3 ||
		stored.IssuedAt != roster.IssuedAt {
		t.Fatalf("stale roster replaced the stored one: %+v", stored)
	}
}

// When sharing stops or the diary is deleted, the owner publishes a revoked
// owner-only roster: the relay keeps the family but rejects every guest.
// The revoked roster is a fence only a strictly newer upload can clear.
func TestOwnerOnlyRosterRevokesFamilyAccess(t *testing.T) {
	now := time.Unix(1800000000, 0).UTC()
	store := &memoryStore{rows: make(memoryRows)}
	verifier := &countingVerifier{inner: &stubVerifier{}}
	server := &relay{
		store: store, ck: verifier, apns: &stubPush{}, config: map[string]string{"sandbox": "public-token"},
		identity: func(_ context.Context, _, token string) (string, error) {
			return map[string]string{
				"owner": "_owner", "guest": "_guest", "added": "_added",
			}[token], nil
		},
		now: func() time.Time { return now },
	}

	owner := requestFor(true)
	post(t, server, "/v1/devices", devicesRequest{
		signedRequest: owner, Revision: 1, Roster: rosterFixture(owner.Diary),
	}, 1, 204)
	guest := devicesRequest{
		signedRequest: requestFor(false), Revision: 1,
		DeviceToken: strings.Repeat("ab", 32), Kinds: []string{"sleep"},
	}
	post(t, server, "/v1/devices", guest, 2, 204)

	tombstone := partnerRoster{
		Version: 1, DiaryID: owner.Diary.ID, OwnerRecordName: owner.Diary.OwnerRecordName,
		IssuedAt: rosterFixture(owner.Diary).IssuedAt + 1, Revoked: true,
		Participants: []rosterParticipant{{RecordName: owner.Diary.OwnerRecordName, Permission: "owner"}},
	}
	post(t, server, "/v2/rosters/revoke", rosterRevocationRequest{
		devicesRequest: devicesRequest{signedRequest: owner, Revision: 2, Roster: &tombstone},
	}, 1, 204)

	post(t, server, "/v1/devices", guest, 2, 403)
	event := eventRequest{
		signedRequest: requestFor(false),
		eventInput: eventInput{
			EventID: eventID, MutationID: createID, Transition: "created", Kind: "sleep",
			OccurredAt: now.UnixMilli(), Start: now.UnixMilli() - 1000,
		},
	}
	post(t, server, "/v1/events", event, 2, 403)

	// The owner stays authorized through the stored owner-only roster.
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 3}, 1, 204)

	// A full roster at or below the tombstone's issuedAt cannot clear it.
	stale := rosterFixture(owner.Diary)
	stale.IssuedAt = tombstone.IssuedAt
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 4, Roster: stale}, 1, 204)
	post(t, server, "/v1/devices", guest, 2, 403)

	// Only a strictly newer full roster restores the guests.
	fresh := rosterFixture(owner.Diary)
	fresh.IssuedAt = tombstone.IssuedAt + 1
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 5, Roster: fresh}, 1, 204)
	post(t, server, "/v1/devices", guest, 2, 204)

	// Legacy revocation cannot distinguish an attempted deletion from a confirmed one.
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 6, Roster: &tombstone}, 1, 409)
	post(t, server, "/v1/devices", guest, 2, 204)

	// An equal-timestamp roster with different participants cannot replace
	// the stored one: the added participant stays rejected.
	conflicting := rosterFixture(owner.Diary)
	conflicting.IssuedAt = fresh.IssuedAt
	conflicting.Participants = append(conflicting.Participants,
		rosterParticipant{RecordName: "_added", Permission: "readWrite"})
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 6, Roster: conflicting}, 1, 204)
	added := requestFor(false)
	added.InstallationID = "30000000-0000-4000-8000-000000000012"
	added.WebAuthToken = "added"
	post(t, server, "/v1/devices", devicesRequest{signedRequest: added, Revision: 1}, 5, 403)

	// A roster timestamped far in the future is rejected outright.
	future := rosterFixture(owner.Diary)
	future.IssuedAt = now.Add(25 * time.Hour).UnixMilli()
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 7, Roster: future}, 1, 400)
	if verifier.calls != 0 {
		t.Fatal("roster revocation used the private CloudKit lookup")
	}
}

// DR / PR: a deletion acknowledgement must name its exact family and report
// an ignored old roster rather than unregistering the same diary in another zone.
func TestConfirmedDeletionFencesExactRosterAndLegacyRequests(t *testing.T) {
	now := time.Unix(1800000000, 0).UTC()
	store := &memoryStore{rows: make(memoryRows)}
	server := &relay{
		store: store, ck: &countingVerifier{inner: &stubVerifier{}}, apns: &stubPush{},
		config: map[string]string{"sandbox": "public-token"},
		identity: func(_ context.Context, _, token string) (string, error) {
			return map[string]string{"owner": "_owner", "guest": "_guest"}[token], nil
		},
		now: func() time.Time { return now },
	}
	owner := requestFor(true)
	first := rosterFixture(owner.Diary)
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 1, Roster: first}, 1, 204)
	otherOwner := owner
	otherOwner.Diary.ZoneName = "another-zone"
	otherOwner.Diary.ShareRecordName = "another-share"
	other := rosterFixture(otherOwner.Diary)
	post(t, server, "/v1/devices", devicesRequest{signedRequest: otherOwner, Revision: 2, Roster: other}, 1, 204)
	guest := devicesRequest{signedRequest: requestFor(false), Revision: 1}
	otherGuest := guest
	otherGuest.Diary = otherOwner.Diary
	otherGuest.Diary.IsOwner = guest.Diary.IsOwner
	post(t, server, "/v1/devices", guest, 2, 204)
	post(t, server, "/v1/devices", otherGuest, 2, 204)
	tombstone := partnerRoster{
		Version: 1, DiaryID: owner.Diary.ID, OwnerRecordName: owner.Diary.OwnerRecordName,
		IssuedAt: first.IssuedAt - 1, Revoked: true,
		Participants: []rosterParticipant{{RecordName: owner.Diary.OwnerRecordName, Permission: "owner"}},
	}
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 3, Roster: &tombstone}, 1, 409)
	request := struct {
		devicesRequest
		FinalDeletion bool `json:"finalDeletion"`
	}{devicesRequest{signedRequest: owner, Revision: 1, Roster: &tombstone}, true}
	post(t, server, "/v2/rosters/revoke", request, 1, 409)
	post(t, server, "/v1/devices", guest, 2, 204)
	tombstone.IssuedAt = first.IssuedAt + 1
	post(t, server, "/v2/rosters/revoke", request, 1, 204)
	post(t, server, "/v2/rosters/revoke", request, 1, 204)
	post(t, server, "/v1/devices", guest, 2, 403)
	post(t, server, "/v1/devices", otherGuest, 2, 204)
	later := rosterFixture(owner.Diary)
	later.IssuedAt = tombstone.IssuedAt + 1
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 4, Roster: later}, 1, 409)
	post(t, server, "/v1/devices", guest, 2, 403)
	now = now.Add(31 * 24 * time.Hour)
	post(t, server, "/v1/devices", devicesRequest{signedRequest: owner, Revision: 5, Roster: later}, 1, 409)
}

// PR / DR: a delayed legacy UUID-only unregister cannot remove a new family
// registration, while an exact operation can be retried without doing so.
func TestExactUnregisterDoesNotRemoveNewRegistration(t *testing.T) {
	now := time.Unix(1800000000, 0).UTC()
	store := &memoryStore{rows: make(memoryRows)}
	server := &relay{
		store: store, ck: &countingVerifier{inner: &stubVerifier{}}, apns: &stubPush{},
		config: map[string]string{"sandbox": "public-token"},
		identity: func(_ context.Context, _, token string) (string, error) {
			return map[string]string{"owner": "_owner", "guest": "_guest"}[token], nil
		},
		now: func() time.Time { return now },
	}
	owner := requestFor(true)
	post(t, server, "/v1/devices", devicesRequest{
		signedRequest: owner, Revision: 1, Roster: rosterFixture(owner.Diary),
	}, 1, 204)
	guest := devicesRequest{signedRequest: requestFor(false), Revision: 1}
	guest.Diary.ID = owner.Diary.ID
	guest.RegistrationID = "30000000-0000-4000-8000-000000000097"
	post(t, server, "/v2/devices", guest, 2, 204)
	post(t, server, "/v1/devices/unregister", unregisterRequest{
		installationRequest: guest.installationRequest, DiaryID: guest.Diary.ID,
	}, 2, 409)
	target := struct {
		installationRequest
		Diary          diaryRef `json:"diary"`
		Revision       uint64   `json:"revision"`
		RegistrationID string   `json:"registrationID"`
		OperationID    string   `json:"operationID"`
	}{guest.installationRequest, guest.Diary, 1, guest.RegistrationID, "30000000-0000-4000-8000-000000000099"}
	post(t, server, "/v2/devices/unregister", target, 2, 204)
	// The client may recreate its local revision counter; the fresh generation
	// still makes the new registration distinct from the old one.
	guest.Revision = 1
	guest.RegistrationID = "30000000-0000-4000-8000-000000000096"
	post(t, server, "/v2/devices", guest, 2, 204)
	post(t, server, "/v2/devices/unregister", target, 2, 204)
	post(t, server, "/v2/devices", guest, 2, 204)
	target.OperationID = "30000000-0000-4000-8000-000000000098"
	post(t, server, "/v2/devices/unregister", target, 2, 409)
	post(t, server, "/v2/devices", guest, 2, 204)
}

// PR/DR: an old generation cannot become valid again merely because the
// normal device TTL passed while the replacement stayed active.
func TestExactUnregisterFencesDelayedRegistrationPastDeviceTTL(t *testing.T) {
	now := time.Unix(1800000000, 0).UTC()
	store := &memoryStore{rows: make(memoryRows)}
	server := &relay{
		store: store, ck: &countingVerifier{inner: &stubVerifier{}}, apns: &stubPush{},
		config: map[string]string{"sandbox": "public-token"},
		identity: func(_ context.Context, _, token string) (string, error) {
			return map[string]string{"owner": "_owner", "guest": "_guest"}[token], nil
		},
		now: func() time.Time { return now },
	}
	owner := requestFor(true)
	ownerRegistration := devicesRequest{signedRequest: owner, Revision: 1, Roster: rosterFixture(owner.Diary)}
	post(t, server, "/v1/devices", ownerRegistration, 1, 204)
	old := devicesRequest{signedRequest: requestFor(false), Revision: 100,
		RegistrationID: "30000000-0000-4000-8000-000000000097"}
	old.Diary.ID = owner.Diary.ID
	post(t, server, "/v2/devices", old, 2, 204)
	target := exactUnregisterRequest{installationRequest: old.installationRequest, Diary: old.Diary,
		Revision: old.Revision, RegistrationID: old.RegistrationID,
		OperationID: "30000000-0000-4000-8000-000000000099"}
	post(t, server, "/v2/devices/unregister", target, 2, 204)
	newer := old
	newer.Revision, newer.RegistrationID = 1, "30000000-0000-4000-8000-000000000096"
	post(t, server, "/v2/devices", newer, 2, 204)
	now = now.Add(29 * 24 * time.Hour)
	post(t, server, "/v1/devices", ownerRegistration, 1, 204)
	post(t, server, "/v2/devices", newer, 2, 204)
	now = now.Add(2 * 24 * time.Hour)
	post(t, server, "/v2/devices", old, 2, 409)
	post(t, server, "/v2/devices", newer, 2, 204)
}

// PR/DR: a registration whose ACK was lost can be fenced even if it never
// reached the relay; doing so must not remove the active newer generation.
func TestFenceUnconfirmedRegistrationPreservesCurrentGeneration(t *testing.T) {
	f := newExactFixture(t)
	pending := f.guest
	pending.Revision = 2
	pending.RegistrationID = "30000000-0000-4000-8000-000000000098"
	target := exactUnregisterRequest{
		installationRequest: pending.installationRequest, Diary: pending.Diary, Revision: pending.Revision,
		RegistrationID: pending.RegistrationID, OperationID: "30000000-0000-4000-8000-000000000099",
	}
	post(t, f.server, "/v2/devices/fence", target, 2, 204)
	post(t, f.server, "/v2/devices/fence", target, 2, 204)
	post(t, f.server, "/v2/devices", pending, 2, 409)
	post(t, f.server, "/v2/devices", f.guest, 2, 204)

	ownerTarget := exactUnregisterRequest{
		installationRequest: f.owner.installationRequest, Diary: f.owner.Diary, Revision: 2,
		RegistrationID: "40000000-0000-4000-8000-000000000098",
		OperationID:    "40000000-0000-4000-8000-000000000099",
	}
	post(t, f.server, "/v2/devices/fence", ownerTarget, 1, 204)
	newRoster := rosterFixture(f.owner.Diary)
	newRoster.IssuedAt++
	newRoster.Participants = []rosterParticipant{{RecordName: "_owner", Permission: "owner"}}
	post(t, f.server, "/v2/devices", devicesRequest{
		signedRequest: f.owner, Revision: 2, RegistrationID: ownerTarget.RegistrationID, Roster: newRoster,
	}, 1, 409)
	post(t, f.server, "/v2/devices", f.guest, 2, 204) // cancelled owner attempt did not change roster

	active := f.exactUnregister()
	post(t, f.server, "/v2/devices/fence", active, 2, 409)
	post(t, f.server, "/v2/devices/unregister", active, 2, 204)
	post(t, f.server, "/v2/devices/fence", active, 2, 204)
	post(t, f.server, "/v2/devices", f.guest, 2, 409)
}

// PR/DR: a request that never reached the relay must still be fenced without
// letting another secret claim or block this installation.
func TestFenceUnconfirmedFirstRegistration(t *testing.T) {
	f := newExactFixture(t)
	pending := f.guest
	pending.InstallationID = "30000000-0000-4000-8000-000000000095"
	pending.RegistrationID = "30000000-0000-4000-8000-000000000096"
	target := exactUnregisterRequest{
		installationRequest: pending.installationRequest, Diary: pending.Diary, Revision: pending.Revision,
		RegistrationID: pending.RegistrationID, OperationID: "30000000-0000-4000-8000-000000000099",
	}
	post(t, f.server, "/v2/devices/fence", target, 2, 204)
	post(t, f.server, "/v2/devices/fence", target, 2, 204)
	post(t, f.server, "/v2/devices", pending, 2, 409)
	retire := retireInstallationRequest{
		installationRequest: pending.installationRequest, OperationID: "30000000-0000-4000-8000-000000000094",
	}
	post(t, f.server, "/v2/devices/retire", retire, 2, 204)
	post(t, f.server, "/v2/devices/retire", retire, 2, 204)
	late := pending
	late.RegistrationID = "30000000-0000-4000-8000-000000000093"
	post(t, f.server, "/v2/devices", late, 2, 401)
	// An unrelated secret cannot inherit the first secret's fence.
	post(t, f.server, "/v2/devices", pending, 3, 204)
}

// PR/DR: a rejected owner registration must not publish its roster first.
func TestRejectedRegistrationCannotChangeRoster(t *testing.T) {
	f := newExactFixture(t)
	owner := devicesRequest{
		signedRequest: f.owner, Revision: 3, RegistrationID: "40000000-0000-4000-8000-000000000097",
		Roster: rosterFixture(f.owner.Diary),
	}
	post(t, f.server, "/v2/devices", owner, 1, 204)
	rejected := owner
	rejected.Revision = 2
	rejected.RegistrationID = "40000000-0000-4000-8000-000000000098"
	changed := rosterFixture(f.owner.Diary)
	changed.IssuedAt++
	changed.Participants = []rosterParticipant{{RecordName: "_owner", Permission: "owner"}}
	rejected.Roster = changed
	post(t, f.server, "/v2/devices", rejected, 1, 409)
	post(t, f.server, "/v2/devices", f.guest, 2, 204)

	entered, resume := make(chan struct{}), make(chan struct{})
	f.server.identity = func(_ context.Context, _, token string) (string, error) {
		if token == "delayed-owner" {
			close(entered)
			<-resume
			return "_owner", nil
		}
		return map[string]string{"owner": "_owner", "guest": "_guest"}[token], nil
	}
	pending := rejected
	pending.Revision = 4
	pending.WebAuthToken = "delayed-owner"
	auth := credentials{hash: secretHash(authorization(1)), started: f.now}
	result := make(chan error, 1)
	go func() { result <- f.server.register(context.Background(), pending, auth) }()
	<-entered
	target := exactUnregisterRequest{
		installationRequest: pending.installationRequest, Diary: pending.Diary, Revision: pending.Revision,
		RegistrationID: pending.RegistrationID, OperationID: "40000000-0000-4000-8000-000000000099",
	}
	post(t, f.server, "/v2/devices/fence", target, 1, 204)
	close(resume)
	if err := <-result; !errors.Is(err, errConflict) {
		t.Fatalf("fenced registration: got %v, want conflict", err)
	}
	post(t, f.server, "/v2/devices", f.guest, 2, 204)
}

// retryingStore simulates a retryable transaction commit: the callback runs
// against the old row, the row changes, and the callback re-executes.
type retryingStore struct {
	inner   *memoryStore
	key     string
	replace any
}

func (s *retryingStore) transact(ctx context.Context, f func(rows) error) error {
	// First attempt observes the old row, then the transaction hits a
	// retryable commit failure and re-executes against the changed row.
	_ = s.inner.transact(ctx, f)
	if err := s.inner.transact(ctx, func(tx rows) error {
		return tx.save(s.key, time.Unix(1900000000, 0), s.replace)
	}); err != nil {
		return err
	}
	return s.inner.transact(ctx, f)
}

// A retried loadRoster must reflect only the final attempt: decoding into a
// reused destination would keep participants the new row no longer lists.
func TestLoadRosterRetryUsesOnlyTheFinalAttempt(t *testing.T) {
	now := time.Unix(1800000000, 0).UTC()
	diary := requestFor(true).Diary
	key := rosterKey("sandbox", diary)
	full := storedRoster{IssuedAt: 1, Participants: map[string]string{
		digest("sandbox", "_owner"): "owner",
		digest("sandbox", "_guest"): "readWrite",
	}}
	ownerOnly := storedRoster{IssuedAt: 2, Participants: map[string]string{
		digest("sandbox", "_owner"): "owner",
	}}
	inner := &memoryStore{rows: make(memoryRows)}
	if err := inner.transact(context.Background(), func(tx rows) error {
		return tx.save(key, now.Add(time.Hour), full)
	}); err != nil {
		t.Fatal(err)
	}
	store := &retryingStore{inner: inner, key: key, replace: ownerOnly}
	server := &relay{store: store, now: func() time.Time { return now }}

	stored, found, err := server.loadRoster(context.Background(), "sandbox", diary)
	if err != nil || !found {
		t.Fatalf("loadRoster: found=%v err=%v", found, err)
	}
	if len(stored.Participants) != 1 || stored.Participants[digest("sandbox", "_guest")] != "" ||
		stored.IssuedAt != ownerOnly.IssuedAt {
		t.Fatalf("retried load leaked the first attempt's roster: %+v", stored)
	}
}

// The public identity call authenticates the caller through the public
// database and keeps the relay's unavailable/forbidden HTTP semantics.
func TestCloudKitPublicIdentity(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.Method != http.MethodGet ||
			req.URL.Path != "/database/1/iCloud.dev.dimensi.malysh.dev/development/public/users/current" ||
			req.URL.Query().Get("ckAPIToken") != "public-token" {
			t.Errorf("unexpected public identity request: %s %s", req.Method, req.URL.Path)
		}
		switch req.URL.Query().Get("ckWebAuthToken") {
		case "owner":
			_ = json.NewEncoder(w).Encode(map[string]any{"userRecordName": "_owner"})
		case "unauthorized":
			w.WriteHeader(http.StatusUnauthorized)
		case "denied":
			w.WriteHeader(http.StatusForbidden)
		case "unavailable":
			w.WriteHeader(http.StatusServiceUnavailable)
		case "code":
			_ = json.NewEncoder(w).Encode(map[string]any{"serverErrorCode": "ACCESS_DENIED"})
		case "empty":
			_ = json.NewEncoder(w).Encode(map[string]any{})
		}
	}))
	defer server.Close()
	client := externalClient(time.Second)
	client.Transport = rewriteTransport(t, server.URL, client.Transport, func(req *http.Request) {
		if req.URL.Host != "api.apple-cloudkit.com" {
			t.Errorf("unexpected CloudKit host: %s", req.URL.Host)
		}
	})
	ck := cloudKit{client: client, apiTokens: map[string]string{"sandbox": "public-token"}}
	name, err := ck.publicIdentity(context.Background(), "sandbox", "owner")
	if err != nil || name != "_owner" {
		t.Fatalf("public identity returned %q, %v", name, err)
	}
	for token, expected := range map[string]error{
		"unauthorized": errUnavailable,
		"denied":       errForbidden,
		"unavailable":  errUnavailable,
		"code":         errForbidden,
		"empty":        errUnavailable,
	} {
		if _, err := ck.publicIdentity(context.Background(), "sandbox", token); !errors.Is(err, expected) {
			t.Fatalf("public identity %s: got %v, want %v", token, err, expected)
		}
	}
}
