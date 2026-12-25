package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"strconv"
	"strings"
	"testing"
	"time"
)

// PR: an epoch can be retried after a lost response but never extended or
// re-created by a delayed bootstrap after its original issuance window.
func TestRegistrationEpochBootstrapIsBoundedAndIdempotent(t *testing.T) {
	f := newExactFixture(t)
	request := epochBootstrapRequest{
		signedRequest: f.owner,
		EpochID:       "30000000-0000-4000-8000-000000000095",
		IssuedAt:      f.now.UnixMilli(),
		Roster:        rosterFixture(f.owner.Diary),
	}
	request.InstallationID = "30000000-0000-4000-8000-000000000096"
	auth := credentials{hash: secretHash(authorization(1)), started: f.now}
	post(t, f.server, "/v2/devices/bootstrap", request, 1, 204)
	store := f.server.store.(*memoryStore)
	var first installation
	if found, err := store.rows.load(request.key(), f.now, &first); err != nil || !found || first.Epoch == nil {
		t.Fatalf("missing confirmed epoch: %v %v", found, err)
	}
	f.now = f.now.Add(6 * time.Minute)
	if err := f.server.bootstrapRegistrationEpoch(context.Background(), request, auth); err != nil {
		t.Fatalf("lost bootstrap response: %v", err)
	}
	var repeated installation
	if _, err := store.rows.load(request.key(), f.now, &repeated); err != nil {
		t.Fatal(err)
	}
	if repeated.Epoch == nil || repeated.Epoch.ID != first.Epoch.ID ||
		!repeated.Epoch.ExpiresAt.Equal(first.Epoch.ExpiresAt) {
		t.Fatal("bootstrap retry changed or extended the epoch")
	}
	changed := request
	changed.EpochID = "30000000-0000-4000-8000-000000000097"
	if err := f.server.bootstrapRegistrationEpoch(context.Background(), changed, auth); !errors.Is(err, errConflict) {
		t.Fatalf("unconfirmed replacement epoch: %v", err)
	}
	f.now = f.now.Add(deviceTTL)
	if err := f.server.bootstrapRegistrationEpoch(context.Background(), request, auth); err == nil {
		t.Fatal("expired bootstrap recreated an epoch")
	}
}

// PR: issuing a lease is not a registration. A lost preparation response may
// be retried, but the same attempt cannot authorize different settings.
func TestRegistrationEpochPrepareIsReadOnlyAndIdempotent(t *testing.T) {
	f := newExactFixture(t)
	boot := epochBootstrapRequest{
		signedRequest: f.owner, EpochID: "30000000-0000-4000-8000-000000000095",
		IssuedAt: f.now.UnixMilli(), Roster: rosterFixture(f.owner.Diary),
	}
	boot.InstallationID = "30000000-0000-4000-8000-000000000096"
	post(t, f.server, "/v2/devices/bootstrap", boot, 1, 204)
	input := devicesRequest{
		signedRequest: boot.signedRequest, EpochID: boot.EpochID, Revision: 400,
		RegistrationID: "30000000-0000-4000-8000-000000000097",
		Roster:         boot.Roster, Kinds: []string{"sleep"}, DeviceToken: strings.Repeat("ab", 32),
	}
	post(t, f.server, "/v2/devices/prepare", input, 1, 204)
	post(t, f.server, "/v2/devices/prepare", input, 1, 204)
	changed := input
	changed.Kinds = []string{"diaper"}
	post(t, f.server, "/v2/devices/prepare", changed, 1, 409)
	family := digest(input.Environment, input.Diary.OwnerRecordName, input.Diary.ZoneName, input.Diary.ShareRecordName)
	var device registration
	found, err := f.server.store.(*memoryStore).rows.load(deviceKey(family, input.InstallationID), f.now, &device)
	if err != nil || found {
		t.Fatalf("preparation created a device: %t %v", found, err)
	}
}

// PR: recovery must not claim closure of unknown or active state. A confirmed
// empty epoch can be closed without admitting a delayed bootstrap.
func TestRegistrationEpochAbandonFencesDelayedBootstrap(t *testing.T) {
	f := newExactFixture(t)
	proposal := epochBootstrapRequest{
		signedRequest: f.owner, EpochID: "30000000-0000-4000-8000-000000000095",
		IssuedAt: f.now.UnixMilli(), Roster: rosterFixture(f.owner.Diary),
	}
	proposal.InstallationID = "30000000-0000-4000-8000-000000000096"
	post(t, f.server, "/v2/devices/abandon", proposal, 1, 401)
	post(t, f.server, "/v2/devices/bootstrap", proposal, 1, 204)
	post(t, f.server, "/v2/devices/abandon", proposal, 1, 204)
	post(t, f.server, "/v2/devices/abandon", proposal, 1, 204)
	post(t, f.server, "/v2/devices/bootstrap", proposal, 1, 401)
	other := proposal
	other.InstallationID = "30000000-0000-4000-8000-000000000097"
	other.EpochID = "30000000-0000-4000-8000-000000000098"
	post(t, f.server, "/v2/devices/bootstrap", other, 1, 204)

	active := epochBootstrapRequest{
		signedRequest: f.guest.signedRequest, EpochID: f.guest.EpochID, IssuedAt: f.now.UnixMilli(),
	}
	post(t, f.server, "/v2/devices/abandon", active, 2, 409)
	post(t, f.server, "/v2/devices", f.guest, 2, 204)
	post(t, f.server, "/v2/devices/unregister", f.exactUnregister(), 2, 204)
	f.setGuestAccess(t, false)
	post(t, f.server, "/v2/devices/abandon", active, 2, 204)
	post(t, f.server, "/v2/devices/abandon", active, 2, 204)

	pending := devicesRequest{
		signedRequest: other.signedRequest, EpochID: other.EpochID, Revision: 1,
		RegistrationID: "30000000-0000-4000-8000-000000000099", Roster: other.Roster,
	}
	post(t, f.server, "/v2/devices/prepare", pending, 1, 204)
	post(t, f.server, "/v2/devices/abandon", other, 1, 204)
	post(t, f.server, "/v2/devices/abandon", other, 1, 204)
	post(t, f.server, "/v2/devices", pending, 1, 401)

	entered, resume := make(chan struct{}), make(chan struct{})
	f.server.identity = func(_ context.Context, _, token string) (string, error) {
		if token == "delayed-owner" {
			close(entered)
			<-resume
			return "_owner", nil
		}
		return testPublicIdentity(context.Background(), "sandbox", token)
	}
	racing := proposal
	racing.InstallationID = "30000000-0000-4000-8000-000000000093"
	racing.EpochID = "30000000-0000-4000-8000-000000000094"
	post(t, f.server, "/v2/devices/bootstrap", racing, 1, 204)
	delayed := racing
	delayed.WebAuthToken = "delayed-owner"
	result := make(chan error, 1)
	auth := credentials{hash: secretHash(authorization(1)), started: f.now}
	go func() { result <- f.server.bootstrapRegistrationEpoch(context.Background(), delayed, auth) }()
	<-entered
	post(t, f.server, "/v2/devices/abandon", racing, 1, 204)
	close(resume)
	if err := <-result; !errors.Is(err, errConflict) {
		t.Fatalf("delayed bootstrap survived confirmed abandon: %v", err)
	}
	f.now = f.now.Add(2 * time.Hour)
	post(t, f.server, "/v2/devices/bootstrap", proposal, 1, 401)
}

// PR: expiry stops delivery at the original deadline but retains bounded
// server proof long enough for the same installation to close and rotate.
func TestRegistrationEpochExpiryRetainsProofForRotation(t *testing.T) {
	f := newExactFixture(t)
	epoch := epochBootstrapRequest{
		signedRequest: f.guest.signedRequest, EpochID: f.guest.EpochID, IssuedAt: f.now.UnixMilli(),
	}
	f.now = f.now.Add(deviceTTL + time.Minute)
	family := digest(f.guest.Environment, f.guest.Diary.OwnerRecordName,
		f.guest.Diary.ZoneName, f.guest.Diary.ShareRecordName)
	store := f.server.store.(*memoryStore)
	var device registration
	if found, err := store.rows.load(deviceKey(family, f.guest.InstallationID), f.now, &device); err != nil || found {
		t.Fatalf("expired epoch kept delivery live: %t %v", found, err)
	}
	var install installation
	if found, err := store.rows.load(f.guest.key(), f.now, &install); err != nil || !found || install.Epoch == nil {
		t.Fatalf("epoch expiry lost its bounded proof: %t %v", found, err)
	}
	// The roster may have expired while the device was offline; closing a
	// confirmed epoch must not require current membership.
	post(t, f.server, "/v2/devices/abandon", epoch, 2, 204)
	post(t, f.server, "/v2/devices/abandon", epoch, 2, 204)
	post(t, f.server, "/v2/devices", f.guest, 2, 401)
	f.now = f.now.Add(deviceTTL)
	post(t, f.server, "/v2/devices/abandon", epoch, 2, 204)
	other := epoch
	other.EpochID = "30000000-0000-4000-8000-000000000099"
	post(t, f.server, "/v2/devices/abandon", other, 2, 401)

	// No early abandon: the client missed the entire installation TTL.
	offline := newExactFixture(t)
	offline.now = offline.now.Add(2*deviceTTL + time.Minute)
	post(t, offline.server, "/v2/devices/abandon", epoch, 1, 401)
	wrong := epoch
	wrong.IssuedAt++
	post(t, offline.server, "/v2/devices/abandon", wrong, 2, 409)
	post(t, offline.server, "/v2/devices/abandon", epoch, 2, 204)
}

// PR / DR: a lost completed unregister ACK remains provable across the epoch
// deadline, but expiry alone never claims that activity cleanup completed.
func TestExpiredEpochAcknowledgesOnlyCompletedExactUnregister(t *testing.T) {
	f := newExactFixture(t)
	target := f.exactUnregister()
	post(t, f.server, "/v2/devices/unregister", target, 2, 204)
	f.now = f.now.Add(deviceTTL + time.Minute)
	wrong := target
	wrong.RegistrationID = "30000000-0000-4000-8000-000000000095"
	post(t, f.server, "/v2/devices/unregister", wrong, 2, 409)
	post(t, f.server, "/v2/devices/unregister", target, 9, 401)
	post(t, f.server, "/v2/devices/unregister", target, 2, 204)
	post(t, f.server, "/v2/devices/unregister", target, 2, 204)
	f.now = f.now.Add(deviceTTL)
	post(t, f.server, "/v2/devices/unregister", target, 2, 401)

	unknown := newExactFixture(t)
	unknown.now = unknown.now.Add(deviceTTL + time.Minute)
	post(t, unknown.server, "/v2/devices/unregister", unknown.exactUnregister(), 2, 409)
}

// PR / DR: expiry is a separate partial outcome tied to the exact operation;
// it never reports an unfinished card cleanup as a completed unregister.
func TestExpiredRegistrationProofIsExactAndDoesNotClaimCleanup(t *testing.T) {
	f := newExactFixture(t)
	target := f.exactUnregister()
	family := digest(target.Environment, target.Diary.OwnerRecordName, target.Diary.ZoneName, target.Diary.ShareRecordName)
	err := f.server.store.transact(context.Background(), func(tx rows) error {
		var install installation
		if _, err := tx.load(target.key(), f.now, &install); err != nil {
			return err
		}
		install.PendingUnregister = map[string]string{family: target.OperationID}
		if err := tx.save(target.key(), epochStorageExpiry(install.Epoch), install); err != nil {
			return err
		}
		receipt := unregisterReceipt{
			Family: family, DiaryID: target.Diary.ID, RegistrationID: target.RegistrationID, Revision: target.Revision,
		}
		return tx.save("unregister-receipt/"+digest(target.key(), target.OperationID),
			epochStorageExpiry(install.Epoch), receipt)
	})
	if err != nil {
		t.Fatal(err)
	}
	f.now = f.now.Add(deviceTTL + time.Minute)
	post(t, f.server, "/v2/devices/unregister", target, 2, 409)
	post(t, f.server, "/v2/devices/expired", target, 9, 401)
	wrong := target
	wrong.Revision++
	post(t, f.server, "/v2/devices/expired", wrong, 2, 409)
	wrong = target
	wrong.OperationID = "30000000-0000-4000-8000-000000000095"
	post(t, f.server, "/v2/devices/expired", wrong, 2, 409)
	post(t, f.server, "/v2/devices/expired", target, 2, 204)
	post(t, f.server, "/v2/devices/expired", target, 2, 204)
	wrong = target
	wrong.Diary.ZoneName = "another-zone"
	post(t, f.server, "/v2/devices/expired", wrong, 2, 409)
	post(t, f.server, "/v2/devices/unregister", target, 2, 409)
	f.now = f.now.Add(deviceTTL)
	post(t, f.server, "/v2/devices/expired", target, 2, 401)
}

func TestFenceReceiptBindsOperationToExactGeneration(t *testing.T) {
	f := newExactFixture(t)
	target := f.exactUnregister()
	target.RegistrationID = "30000000-0000-4000-8000-000000000095"
	target.Revision = 2
	post(t, f.server, "/v2/devices/fence", target, 2, 204)
	post(t, f.server, "/v2/devices/fence", target, 2, 204)
	wrong := target
	wrong.RegistrationID = "30000000-0000-4000-8000-000000000096"
	wrong.Revision++
	post(t, f.server, "/v2/devices/fence", wrong, 2, 409)
	f.now = f.now.Add(deviceTTL + time.Minute)
	post(t, f.server, "/v2/devices/fence", target, 2, 204)
}

func TestEpochProofCapacityPreservesExistingReceipts(t *testing.T) {
	epoch := registrationEpoch{}
	proof := epochOperationProof{Kind: "expired", Family: "family", DiaryID: "diary", RegistrationID: "id", Revision: 1}
	for i := 0; i < maxEpochOperationProofs; i++ {
		if _, err := epoch.bindProof(strconv.Itoa(i), proof); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := epoch.bindProof("overflow", proof); !errors.Is(err, errThrottled) {
		t.Fatalf("unbounded proof allocation: %v", err)
	}
	if replay, err := epoch.bindProof("0", proof); err != nil || !replay {
		t.Fatalf("existing proof lost at capacity: replay=%v err=%v", replay, err)
	}
}

// PR / DR: expiry proof for captured A remains available after B supersedes
// it; it never revokes or completes cleanup for B.
func TestExpiredProofSurvivesSupersedingRegistration(t *testing.T) {
	f := newExactFixture(t)
	a := f.exactUnregister()
	// Model an epoch written by a relay version before generation history.
	family := digest(a.Environment, a.Diary.OwnerRecordName, a.Diary.ZoneName, a.Diary.ShareRecordName)
	old := unregisterReceipt{Family: family, DiaryID: a.Diary.ID, RegistrationID: a.RegistrationID, Revision: a.Revision}
	if err := f.server.store.transact(context.Background(), func(tx rows) error {
		var install installation
		if _, err := tx.load(a.key(), f.now, &install); err != nil {
			return err
		}
		install.Epoch.HistoryCount = 0
		if err := tx.remove(confirmedGenerationKey(a.installationRequest, a.EpochID, old)); err != nil {
			return err
		}
		return tx.save(a.key(), epochStorageExpiry(install.Epoch), install)
	}); err != nil {
		t.Fatal(err)
	}
	b := f.guest
	b.Revision++
	b.ExpectedRegistrationID, b.ExpectedRevision = a.RegistrationID, a.Revision
	b.RegistrationID = "30000000-0000-4000-8000-000000000095"
	post(t, f.server, "/v2/devices/prepare", b, 2, 204)
	post(t, f.server, "/v2/devices", b, 2, 204)
	f.now = f.now.Add(deviceTTL + time.Minute)
	post(t, f.server, "/v2/devices/expired", a, 2, 204)
	post(t, f.server, "/v2/devices/expired", a, 2, 204)
	wrong := a
	wrong.Diary.ZoneName = "another-zone"
	post(t, f.server, "/v2/devices/expired", wrong, 2, 409)
}

// PR: an expired installation may be retired without the former Apple ID,
// but only while the server still holds its exact epoch and secret.
func TestExpiredInstallationRetirementRequiresRetainedEpoch(t *testing.T) {
	f := newExactFixture(t)
	req := retireInstallationRequest{
		installationRequest: f.guest.installationRequest,
		EpochID:             f.guest.EpochID, OperationID: "30000000-0000-4000-8000-000000000095",
	}
	post(t, f.server, "/v2/devices/retire", req, 2, 409)
	f.now = f.now.Add(deviceTTL + time.Minute)
	post(t, f.server, "/v2/devices/retire", req, 9, 401)
	post(t, f.server, "/v2/devices/retire", req, 2, 204)
	post(t, f.server, "/v2/devices/retire", req, 2, 204)
	f.now = f.now.Add(deviceTTL)
	post(t, f.server, "/v2/devices/retire", req, 2, 401)
}

type deadlineRetryStore struct {
	base             *memoryStore
	advance          func()
	readInstallation *bool
}

type installationReadRows struct {
	rows
	seen *bool
}

func (r installationReadRows) load(key string, now time.Time, value any) (bool, error) {
	if strings.HasPrefix(key, "i/") {
		*r.seen = true
	}
	return r.rows.load(key, now, value)
}

func (s deadlineRetryStore) transact(ctx context.Context, callback func(rows) error) error {
	s.base.mutex.Lock()
	defer s.base.mutex.Unlock()
	clone := func() memoryRows {
		copy := make(memoryRows, len(s.base.rows))
		for key, value := range s.base.rows {
			copy[key] = value
		}
		return copy
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	if err := callback(installationReadRows{rows: clone(), seen: s.readInstallation}); err != nil {
		return err
	}
	s.advance()
	committed := clone()
	if err := callback(installationReadRows{rows: committed, seen: s.readInstallation}); err != nil {
		return err
	}
	s.base.rows = committed
	return nil
}

// PR: a YDB retry after the epoch deadline cannot claim using the stale time
// from the aborted callback, even if the event remains fresh.
func TestClaimRechecksDeadlineOnTransactionRetry(t *testing.T) {
	f := newExactFixture(t)
	f.now = f.now.Add(deviceTTL - time.Second)
	family := digest(f.guest.Environment, f.guest.Diary.OwnerRecordName, f.guest.Diary.ZoneName, f.guest.Diary.ShareRecordName)
	event := f.event("sleep", "created", updateID, 0).eventInput
	state := eventState{Current: event, Actor: digest("sandbox", "_owner"), Revision: 1, Timestamp: f.now.Unix()}
	base := f.server.store.(*memoryStore)
	if err := base.transact(context.Background(), func(tx rows) error {
		return tx.save(eventKey(family, event.EventID), f.now.Add(time.Hour), state)
	}); err != nil {
		t.Fatal(err)
	}
	access := shareAccess{Family: family, Current: digest("sandbox", "_owner"),
		Accepted: map[string]bool{digest("sandbox", "_guest"): true, digest("sandbox", "_owner"): true}}
	check := &memoryStore{rows: make(memoryRows)}
	for key, row := range base.rows {
		check.rows[key] = row
	}
	f.server.store = check
	initial, err := f.server.claim(context.Background(), "sandbox", access, f.guest.InstallationID, event.EventID,
		&event, false, map[string]bool{}, nil)
	if err != nil || initial.channel == "" {
		t.Fatalf("fixture has no claim before expiry: %+v, %v", initial, err)
	}
	readInstallation := false
	f.server.store = deadlineRetryStore{base: base, advance: func() { f.now = f.now.Add(2 * time.Second) },
		readInstallation: &readInstallation}
	claim, err := f.server.claim(context.Background(), "sandbox", access, f.guest.InstallationID, event.EventID,
		&event, false, map[string]bool{}, nil)
	if err != nil || claim.channel != "" {
		t.Fatalf("expired registration acquired claim on retried transaction: %+v, %v", claim, err)
	}
	if !readInstallation {
		t.Fatal("claim does not read installation in the expiry proof transaction conflict set")
	}
}

// PR: a soon-expiring installation must not shorten the shared index of
// another installation whose epoch and device are still live.
func TestRegistrationEpochPreservesLaterFamilyIndexExpiry(t *testing.T) {
	f := newExactFixture(t)
	first := f.guest
	f.now = f.now.Add(10 * 24 * time.Hour)
	second := f.guest
	second.InstallationID = "30000000-0000-4000-8000-000000000095"
	second.RegistrationID = "30000000-0000-4000-8000-000000000096"
	prepareEpochFixture(t, f.server, &second, 2)
	post(t, f.server, "/v2/devices", second, 2, 204)
	family := digest(second.Environment, second.Diary.OwnerRecordName, second.Diary.ZoneName, second.Diary.ShareRecordName)
	store := f.server.store.(*memoryStore)
	secondExpiry := store.rows[deviceKey(family, second.InstallationID)].expires

	f.now = f.now.Add(19 * 24 * time.Hour)
	owner := devicesRequest{signedRequest: f.owner, Revision: 1, Roster: rosterFixture(f.owner.Diary)}
	post(t, f.server, "/v1/devices", owner, 1, 204)
	updated := first
	updated.Revision++
	updated.RegistrationID = "30000000-0000-4000-8000-000000000097"
	updated.ExpectedRegistrationID = first.RegistrationID
	updated.ExpectedRevision = first.Revision
	post(t, f.server, "/v2/devices/prepare", updated, 2, 204)
	post(t, f.server, "/v2/devices", updated, 2, 204)
	if got := store.rows[familyKey(family)].expires; got.Before(secondExpiry) {
		t.Fatalf("family index expires at %v, before live second device expiry %v", got, secondExpiry)
	}
	f.now = f.now.Add(2 * 24 * time.Hour)
	var members map[string]time.Time
	if found, err := store.rows.load(familyKey(family), f.now, &members); err != nil || !found ||
		!members[second.InstallationID].After(f.now) {
		t.Fatalf("live second device disappeared from family index: %v %v", members, err)
	}
}

// PR/DR: apply cannot create a device without an exact unexpired lease, and
// an identical lost-ACK retry must not reinstall invalidated delivery tokens.
func TestRegistrationEpochApplyRequiresExactLease(t *testing.T) {
	f := newExactFixture(t)
	boot := epochBootstrapRequest{
		signedRequest: f.owner, EpochID: "30000000-0000-4000-8000-000000000095",
		IssuedAt: f.now.UnixMilli(), Roster: rosterFixture(f.owner.Diary),
	}
	boot.InstallationID = "30000000-0000-4000-8000-000000000096"
	post(t, f.server, "/v2/devices/bootstrap", boot, 1, 204)
	input := devicesRequest{
		signedRequest: boot.signedRequest, EpochID: boot.EpochID, Revision: 400,
		RegistrationID: "30000000-0000-4000-8000-000000000097",
		Roster:         boot.Roster, Kinds: []string{"sleep"}, DeviceToken: strings.Repeat("ab", 32),
	}
	post(t, f.server, "/v2/devices", input, 1, 409)
	post(t, f.server, "/v2/devices/prepare", input, 1, 204)
	changed := input
	changed.Kinds = []string{"diaper"}
	post(t, f.server, "/v2/devices", changed, 1, 409)
	post(t, f.server, "/v2/devices", input, 1, 204)
	family := digest(input.Environment, input.Diary.OwnerRecordName, input.Diary.ZoneName, input.Diary.ShareRecordName)
	store := f.server.store.(*memoryStore)
	key := deviceKey(family, input.InstallationID)
	expiry := store.rows[key].expires
	if err := store.transact(context.Background(), func(tx rows) error {
		var device registration
		if found, err := tx.load(key, f.now, &device); err != nil || !found {
			t.Fatalf("registered device missing: %t %v", found, err)
		}
		device.DeviceToken = "" // APNs invalidation after the original apply.
		return tx.save(key, expiry, device)
	}); err != nil {
		t.Fatal(err)
	}
	f.now = f.now.Add(time.Minute)
	// The worker repeats prepare after a lost apply acknowledgement.
	post(t, f.server, "/v2/devices/prepare", input, 1, 204)
	post(t, f.server, "/v2/devices", input, 1, 204)
	var current registration
	if found, err := store.rows.load(key, f.now, &current); err != nil || !found ||
		current.DeviceToken != "" || !store.rows[key].expires.Equal(expiry) {
		t.Fatalf("lost-ACK retry restored invalidated token or extended TTL: %+v %v", current, err)
	}
	legacy := input
	legacy.EpochID = ""
	post(t, f.server, "/v2/devices", legacy, 1, 409)
}

// PR: a legacy request can refresh a proven legacy installation but cannot
// create a forgotten installation or bypass the epoch protocol as v2.
func TestLegacyRegistrationRequiresContinuity(t *testing.T) {
	f := newExactFixture(t)
	owner := devicesRequest{signedRequest: f.owner, Revision: 1, Roster: rosterFixture(f.owner.Diary)}
	post(t, f.server, "/v1/devices", owner, 1, 204)
	unknown := owner
	unknown.InstallationID = "30000000-0000-4000-8000-000000000095"
	post(t, f.server, "/v1/devices", unknown, 1, 409)
	unknown.RegistrationID = "30000000-0000-4000-8000-000000000096"
	post(t, f.server, "/v2/devices", unknown, 1, 409)
}

// PR/DR: deleting B must not recreate A, even after the device row vanishes.
// A new attempt receives a server revision; retrying an old lease cannot
// allocate a new one or extend the original expiry.
func TestRegistrationEpochFencesSupersededGenerations(t *testing.T) {
	now := time.Unix(1800000000, 0)
	epoch := registrationEpoch{ID: "epoch", ExpiresAt: now.Add(deviceTTL)}
	attemptA := "30000000-0000-4000-8000-000000000091"
	attemptB := "30000000-0000-4000-8000-000000000092"
	idA := "30000000-0000-4000-8000-000000000093"
	idB := "30000000-0000-4000-8000-000000000094"
	leaseA, err := epoch.reserve(now, "epoch", "family", attemptA, idA, "A", 1, nil)
	if err != nil {
		t.Fatal(err)
	}
	retryA, err := epoch.reserve(now.Add(time.Minute), "epoch", "family", attemptA, "", "A", 1, nil)
	if err != nil || retryA != leaseA {
		t.Fatalf("lease retry changed its result: %+v %v", retryA, err)
	}
	if _, err := epoch.reserve(now, "epoch", "family", attemptA, "", "changed", 1, nil); !errors.Is(err, errConflict) {
		t.Fatalf("same attempt changed its fingerprint: %v", err)
	}
	a := epochRegistration{ID: idA, Revision: leaseA.Revision, Fingerprint: "A"}
	if applied, err := epoch.apply(now, "epoch", "family", a); err != nil || !applied {
		t.Fatal(err)
	}
	if applied, err := epoch.apply(now, "epoch", "family", a); err != nil || applied {
		t.Fatalf("identical apply must be a side-effect-free retry: %t %v", applied, err)
	}
	leaseB, err := epoch.reserve(now, "epoch", "family", attemptB, idB, "B", a.Revision+1, &a)
	if err != nil {
		t.Fatal(err)
	}
	if err := epoch.remove(now, "epoch", "family", a); !errors.Is(err, errConflict) {
		t.Fatalf("removal while a replacement is unresolved: %v", err)
	}
	b := epochRegistration{ID: idB, Revision: leaseB.Revision, Fingerprint: "B"}
	if applied, err := epoch.apply(now, "epoch", "family", b); err != nil || !applied {
		t.Fatal(err)
	}
	if _, err := epoch.apply(now.Add(deviceTTL), "epoch", "family", b); !errors.Is(err, errConflict) {
		t.Fatalf("expired epoch accepted current registration: %v", err)
	}
	if err := epoch.remove(now, "epoch", "family", b); err != nil {
		t.Fatal(err)
	}
	if _, err := epoch.apply(now, "epoch", "family", a); !errors.Is(err, errConflict) {
		t.Fatalf("superseded registration accepted: %v", err)
	}
	if _, err := epoch.apply(now.Add(deviceTTL), "epoch", "family", b); !errors.Is(err, errConflict) {
		t.Fatalf("expired epoch accepted registration: %v", err)
	}
	if _, err := epoch.reserve(now, "epoch", "family", attemptA, idA, "A", 1, nil); !errors.Is(err, errConflict) {
		t.Fatalf("old attempt created a new revision: %v", err)
	}
	if epoch.Families["family"].HighWater != b.Revision {
		t.Fatal("removal lost the family watermark")
	}
}

func TestRegistrationEpochBoundsSlotsAndRejectsExpiredLeases(t *testing.T) {
	now := time.Unix(1800000000, 0)
	epoch := registrationEpoch{ID: "epoch", ExpiresAt: now.Add(deviceTTL)}
	for i := 0; i < maxFamilies; i++ {
		id := fmt.Sprintf("30000000-0000-4000-8000-%012d", i)
		if _, err := epoch.reserve(now, "epoch", id, id, id, "payload", 1, nil); err != nil {
			t.Fatal(err)
		}
	}
	id := "30000000-0000-4000-8000-999999999999"
	if _, err := epoch.reserve(now, "epoch", "another", id, id, "payload", 1, nil); !errors.Is(err, errForbidden) {
		t.Fatalf("unbounded family slots: %v", err)
	}
	if err := epoch.fenceUnconfirmed(now, "epoch", "another", id, 1); err != nil {
		t.Fatalf("a full epoch should conclusively reject an unknown family: %v", err)
	}
	if _, err := epoch.reserve(now, "epoch", "another", id, id, "payload", 1, nil); !errors.Is(err, errForbidden) {
		t.Fatalf("fencing an unknown family made a slot available: %v", err)
	}
	first := "30000000-0000-4000-8000-000000000000"
	reg := epochRegistration{ID: first, Revision: 1, Fingerprint: "payload"}
	if _, err := epoch.apply(now.Add(5*time.Minute), "epoch", first, reg); !errors.Is(err, errConflict) {
		t.Fatalf("expired lease accepted: %v", err)
	}
	if _, err := epoch.apply(now, "different", first, reg); !errors.Is(err, errConflict) {
		t.Fatalf("unknown epoch accepted: %v", err)
	}
	if err := epoch.cancel(now, "epoch", first, first, first, 1); err != nil {
		t.Fatal(err)
	}
	if _, err := epoch.apply(now, "epoch", first, reg); !errors.Is(err, errConflict) {
		t.Fatalf("cancelled lease accepted: %v", err)
	}
	if epoch.Families[first].HighWater != 1 {
		t.Fatal("cancel lost the reserved revision")
	}
	replacement, err := epoch.reserve(now, "epoch", first, first, first, "payload", 2, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := epoch.cancel(now, "epoch", first, first, first, 1); !errors.Is(err, errConflict) {
		t.Fatalf("old cancellation removed newer lease: %v", err)
	}
	if err := epoch.cancel(now, "epoch", first, first, first, replacement.Revision); err != nil {
		t.Fatal(err)
	}

	other := registrationEpoch{ID: "epoch", ExpiresAt: now.Add(deviceTTL)}
	initial, err := other.reserve(now, "epoch", "family", first, first, "first", 1, nil)
	if err != nil {
		t.Fatal(err)
	}
	current := epochRegistration{ID: first, Revision: initial.Revision, Fingerprint: "first"}
	if _, err := other.apply(now, "epoch", "family", current); err != nil {
		t.Fatal(err)
	}
	if _, err := other.reserve(now, "epoch", "family", id, id, "second", 2, &current); err != nil {
		t.Fatal(err)
	}
	data, err := json.Marshal(other)
	if err != nil {
		t.Fatal(err)
	}
	var reopened registrationEpoch
	if err := json.Unmarshal(data, &reopened); err != nil {
		t.Fatal(err)
	}
	if err := reopened.remove(now.Add(5*time.Minute), "epoch", "family", current); err != nil {
		t.Fatalf("expired pending lease blocked removal: %v", err)
	}
	if reopened.Families["family"].HighWater != 2 || reopened.Families["family"].Pending != nil {
		t.Fatal("expired lease cleanup lost watermark or retained pending")
	}
	short := registrationEpoch{ID: "short", ExpiresAt: now.Add(time.Minute)}
	pending, err := short.reserve(now, "short", "family", first, first, "payload", 1, nil)
	if err != nil {
		t.Fatal(err)
	}
	if !pending.ExpiresAt.Equal(short.ExpiresAt) {
		t.Fatal("lease outlived its epoch")
	}
	pendingRegistration := epochRegistration{ID: first, Revision: pending.Revision, Fingerprint: "payload"}
	if _, err := short.apply(short.ExpiresAt, "short", "family", pendingRegistration); !errors.Is(err, errConflict) {
		t.Fatalf("pending lease applied at epoch expiry: %v", err)
	}
	overflow := registrationEpoch{
		ID: "epoch", ExpiresAt: now.Add(deviceTTL),
		Families: map[string]registrationFamily{"family": {HighWater: math.MaxUint64}},
	}
	if _, err := overflow.reserve(now, "epoch", "family", first, first, "payload", math.MaxUint64, nil); !errors.Is(err, errConflict) {
		t.Fatalf("revision overflow accepted: %v", err)
	}
	if overflow.Families["family"].HighWater != math.MaxUint64 {
		t.Fatal("revision overflow changed stored state")
	}
}
