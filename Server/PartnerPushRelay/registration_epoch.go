package main

import (
	"context"
	"encoding/json"
	"math"
	"time"
)

// registrationEpoch is bounded by both a fixed server expiry and the number
// of distinct families, including families that no longer have a device row.
// The caller must persist every transition in the installation transaction.
type registrationEpoch struct {
	ID           string                         `json:"id"`
	IssuedAt     int64                          `json:"issuedAt"`
	ExpiresAt    time.Time                      `json:"expiresAt"`
	Families     map[string]registrationFamily  `json:"families"`
	Proofs       map[string]epochOperationProof `json:"proofs,omitempty"`
	HistoryCount int                            `json:"historyCount,omitempty"`
}

const maxEpochOperationProofs = 1024
const maxEpochConfirmedGenerations = 4096

type epochOperationProof struct {
	Kind           string `json:"kind"`
	Family         string `json:"family"`
	DiaryID        string `json:"diaryID"`
	RegistrationID string `json:"registrationID"`
	Revision       uint64 `json:"revision"`
}

func (e *registrationEpoch) bindProof(operationID string, proof epochOperationProof) (bool, error) {
	if previous, ok := e.Proofs[operationID]; ok {
		if previous != proof {
			return false, errConflict
		}
		return true, nil
	}
	if len(e.Proofs) >= maxEpochOperationProofs {
		return false, errThrottled
	}
	if e.Proofs == nil {
		e.Proofs = make(map[string]epochOperationProof)
	}
	e.Proofs[operationID] = proof
	return false, nil
}

type epochBootstrapRequest struct {
	signedRequest
	EpochID  string         `json:"epochID"`
	IssuedAt int64          `json:"issuedAt"`
	Roster   *partnerRoster `json:"roster,omitempty"`
}

func closedEpochKey(input installationRequest, secretHash, epochID string) string {
	return "closed-epoch/" + digest(input.key(), secretHash, epochID)
}

type closedEpochReceipt struct {
	Participant string `json:"participant"`
	IssuedAt    int64  `json:"issuedAt"`
	// Zero means explicitly closed; otherwise the original server deadline.
	Deadline time.Time `json:"deadline"`
}

// Keep bounded proof of a confirmed epoch after its device permissions expire,
// so an offline client can close it without treating a missing row as success.
func epochStorageExpiry(epoch *registrationEpoch) time.Time {
	return epoch.ExpiresAt.Add(deviceTTL)
}

func installationStorageExpiry(install installation, fallback time.Time) time.Time {
	if install.Epoch != nil {
		return epochStorageExpiry(install.Epoch)
	}
	return fallback
}

func (r *relay) epochAccess(ctx context.Context, signed signedRequest, roster *partnerRoster) (shareAccess, *storedRoster, error) {
	if roster == nil {
		access, err := r.membership(ctx, signed)
		return access, nil, err
	}
	prepared, err := r.prepareOwnerRoster(ctx, devicesRequest{signedRequest: signed, Roster: roster}, false)
	if err != nil {
		return shareAccess{}, nil, err
	}
	access, err := prepared.access(signed.Environment, signed.Diary.OwnerRecordName, signed.Diary)
	return access, &prepared, err
}

func recheckEpochAccess(tx rows, now time.Time, signed signedRequest, access shareAccess, incoming *storedRoster) error {
	var roster storedRoster
	var err error
	if incoming != nil {
		roster, _, err = selectRoster(tx, devicesRequest{signedRequest: signed}, *incoming, now)
	} else {
		var found bool
		found, err = tx.load(rosterKey(signed.Environment, signed.Diary), now, &roster)
		if err == nil && !found {
			return errForbidden
		}
	}
	if err != nil {
		return err
	}
	_, err = roster.accessForParticipant(signed.Environment, access.Current, signed.Diary)
	return err
}

// Bootstrap records a bounded epoch only after authenticating the exact
// installation and CloudKit participant. It never creates a device or roster.
// The fixed issuedAt belongs to the persisted client intent, not an HTTP retry.
func (r *relay) bootstrapRegistrationEpoch(ctx context.Context, req epochBootstrapRequest, auth credentials) error {
	if !req.signedRequest.valid() || !validUUID(req.EpochID) || req.IssuedAt <= 0 ||
		(req.Roster != nil && req.Roster.Revoked) {
		return errInvalid
	}
	if err := r.authorize(ctx, req.installationRequest, auth, true); err != nil {
		return err
	}
	access, incoming, err := r.epochAccess(ctx, req.signedRequest, req.Roster)
	if err != nil {
		return err
	}
	return r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		var closed closedEpochReceipt
		fenced, err := tx.load(closedEpochKey(req.installationRequest, auth.hash, req.EpochID), now, &closed)
		if err != nil {
			return err
		}
		if fenced && !closed.Deadline.After(now) {
			return errConflict
		}
		var retirement string
		retired, err := tx.load(retiredSecretKey(req.installationRequest, auth.hash), now, &retirement)
		if err != nil {
			return err
		}
		if retired {
			return errUnauthorized
		}
		if err := recheckEpochAccess(tx, now, req.signedRequest, access, incoming); err != nil {
			return err
		}
		var install installation
		found, err := tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		if found {
			if install.Revoked || !install.matches(auth.hash) || install.Participant != access.Current {
				return errUnauthorized
			}
			if install.Epoch != nil {
				if install.Epoch.ID == req.EpochID && install.Epoch.IssuedAt == req.IssuedAt &&
					install.Epoch.ExpiresAt.After(now) {
					return nil
				}
				return errConflict
			}
			// Legacy installations must first be reconciled exactly; an empty
			// local book is not proof that their old server families are gone.
			if len(install.Families) != 0 || len(install.Cleanup) != 0 || len(install.PendingUnregister) != 0 {
				return errConflict
			}
		} else if fenced {
			return errUnauthorized
		} else {
			install = installation{SecretHash: auth.hash, Participant: access.Current, Families: make(map[string]string)}
		}
		issuedAt := time.UnixMilli(req.IssuedAt)
		if issuedAt.Before(now.Add(-5*time.Minute)) || issuedAt.After(now.Add(time.Minute)) {
			return errConflict
		}
		expires := now.Add(deviceTTL)
		install.Epoch = &registrationEpoch{ID: req.EpochID, IssuedAt: req.IssuedAt, ExpiresAt: expires}
		if err := tx.save(req.key(), epochStorageExpiry(install.Epoch), install); err != nil {
			return err
		}
		// Retain only the authenticated epoch coordinates and expiry, not
		// tokens, delivery permissions or the installation's family index.
		return tx.save(closedEpochKey(req.installationRequest, auth.hash, req.EpochID), time.Time{},
			closedEpochReceipt{Participant: access.Current, IssuedAt: req.IssuedAt, Deadline: expires})
	})
}

// abandonEpoch closes a confirmed exact epoch only if it has no live
// registrations. Its receipt also fences in-flight bootstrap retries.
func (r *relay) abandonEpoch(ctx context.Context, req epochBootstrapRequest, auth credentials) error {
	if !req.signedRequest.valid() || !validUUID(req.EpochID) || req.IssuedAt <= 0 ||
		(req.Roster != nil && req.Roster.Revoked) {
		return errInvalid
	}
	if err := r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		var install installation
		found, err := tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		if found {
			if !install.matches(auth.hash) {
				return errUnauthorized
			}
			return charge(tx, now, "epoch-close/"+req.key(), 60)
		}
		return chargeAnonymous(tx, now, "epoch-close", auth.source)
	}); err != nil {
		return err
	}
	if r.identity == nil {
		return errUnavailable
	}
	caller, err := r.identity(ctx, req.Environment, req.WebAuthToken)
	if err != nil {
		return err
	}
	if caller == "" {
		return errForbidden
	}
	participant := digest(req.Environment, caller)
	return r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		key := closedEpochKey(req.installationRequest, auth.hash, req.EpochID)
		var closed closedEpochReceipt
		found, err := tx.load(key, now, &closed)
		if err != nil {
			return err
		}
		hasProof := found
		if hasProof {
			if closed.Participant != participant || closed.IssuedAt != req.IssuedAt {
				return errConflict
			}
			if closed.Deadline.IsZero() {
				return nil
			}
		}
		var install installation
		found, err = tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		if !found && hasProof && !closed.Deadline.After(now) {
			return nil
		}
		if !found || !install.matches(auth.hash) || install.Participant != participant {
			// Missing installation state is not proof that an old remote
			// registration was absent or that a bootstrap never committed.
			return errUnauthorized
		}
		if install.Epoch == nil || install.Epoch.ID != req.EpochID || install.Epoch.IssuedAt != req.IssuedAt {
			return errConflict
		}
		if install.Epoch.ExpiresAt.After(now) &&
			(len(install.Families) != 0 || len(install.Cleanup) != 0 || len(install.PendingUnregister) != 0) {
			return errConflict
		}
		if install.Epoch.ExpiresAt.After(now) {
			for _, family := range install.Epoch.Families {
				if family.Current != nil {
					return errConflict
				}
			}
		}
		install.Revoked = true
		expires := epochStorageExpiry(install.Epoch)
		if expires.Before(now.Add(time.Hour)) {
			expires = now.Add(time.Hour)
		}
		if err := tx.save(req.key(), expires, install); err != nil {
			return err
		}
		return tx.save(key, time.Time{}, closedEpochReceipt{Participant: participant, IssuedAt: req.IssuedAt})
	})
}

func epochIntentFingerprint(req devicesRequest) (string, error) {
	// Web auth is renewed on retries and is not part of the persisted intent.
	req.WebAuthToken = ""
	data, err := json.Marshal(req)
	if err != nil {
		return "", err
	}
	return digest(string(data)), nil
}

func (r *relay) prepareEpochRegistration(ctx context.Context, req devicesRequest, auth credentials) error {
	if !req.valid() || !validUUID(req.EpochID) || !validUUID(req.RegistrationID) ||
		(req.ExpectedRegistrationID == "") != (req.ExpectedRevision == 0) ||
		(req.ExpectedRegistrationID != "" && !validUUID(req.ExpectedRegistrationID)) ||
		(req.Roster != nil && req.Roster.Revoked) {
		return errInvalid
	}
	if err := r.authorize(ctx, req.installationRequest, auth, false); err != nil {
		return err
	}
	access, incoming, err := r.epochAccess(ctx, req.signedRequest, req.Roster)
	if err != nil {
		return err
	}
	fingerprint, err := epochIntentFingerprint(req)
	if err != nil {
		return err
	}
	return r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		if err := recheckEpochAccess(tx, now, req.signedRequest, access, incoming); err != nil {
			return err
		}
		var install installation
		found, err := tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		if !found || install.Revoked || !install.matches(auth.hash) || install.Participant != access.Current {
			return errUnauthorized
		}
		if install.Epoch == nil || install.Epoch.ID != req.EpochID || !install.Epoch.ExpiresAt.After(now) ||
			install.PendingUnregister[access.Family] != "" {
			return errConflict
		}
		entry := install.Epoch.Families[access.Family]
		if entry.Current != nil && entry.Current.ID == req.RegistrationID &&
			entry.Current.Revision == req.Revision && entry.Current.Fingerprint == fingerprint {
			var device registration
			found, err := tx.load(deviceKey(access.Family, req.InstallationID), now, &device)
			if err != nil {
				return err
			}
			if !found || device.Inactive || device.RegistrationID != req.RegistrationID ||
				device.Revision != req.Revision || device.Participant != access.Current {
				return errConflict
			}
			return nil
		}
		var expected *epochRegistration
		if req.ExpectedRegistrationID != "" {
			expected = &epochRegistration{ID: req.ExpectedRegistrationID, Revision: req.ExpectedRevision}
		}
		if _, err := install.Epoch.reserve(now, req.EpochID, access.Family, req.RegistrationID, req.RegistrationID,
			fingerprint, req.Revision, expected); err != nil {
			return err
		}
		return tx.save(req.key(), epochStorageExpiry(install.Epoch), install)
	})
}

type registrationFamily struct {
	HighWater uint64             `json:"highWater"`
	Current   *epochRegistration `json:"current,omitempty"`
	Pending   *registrationLease `json:"pending,omitempty"`
}

type epochRegistration struct {
	ID          string `json:"id"`
	Revision    uint64 `json:"revision"`
	Fingerprint string `json:"fingerprint"`
}

type registrationLease struct {
	AttemptID        string    `json:"attemptID"`
	ID               string    `json:"id"`
	Revision         uint64    `json:"revision"`
	Fingerprint      string    `json:"fingerprint"`
	ExpectedID       string    `json:"expectedID,omitempty"`
	ExpectedRevision uint64    `json:"expectedRevision,omitempty"`
	ExpiresAt        time.Time `json:"expiresAt"`
}

// reserve confirms at most one time-limited permission for a strictly newer
// proposed revision. Retrying an identical attempt never extends its lifetime.
func (e *registrationEpoch) reserve(now time.Time, epochID, family, attemptID, leaseID, fingerprint string,
	revision uint64, expectedCurrent *epochRegistration) (registrationLease, error) {
	if e.ID == "" || epochID != e.ID || !e.ExpiresAt.After(now) {
		return registrationLease{}, errConflict
	}
	if family == "" || !validUUID(attemptID) || fingerprint == "" {
		return registrationLease{}, errInvalid
	}
	entry, exists := e.Families[family]
	if !exists && len(e.Families) >= maxFamilies {
		return registrationLease{}, errForbidden
	}
	sameCurrent := (entry.Current == nil && expectedCurrent == nil) ||
		(entry.Current != nil && expectedCurrent != nil && entry.Current.ID == expectedCurrent.ID &&
			entry.Current.Revision == expectedCurrent.Revision)
	if entry.Pending != nil && entry.Pending.AttemptID == attemptID {
		if entry.Pending.Fingerprint != fingerprint ||
			entry.HighWater != entry.Pending.Revision || !sameCurrent ||
			revision != entry.Pending.Revision ||
			!entry.Pending.ExpiresAt.After(now) {
			return registrationLease{}, errConflict
		}
		return *entry.Pending, nil
	}
	if !validUUID(leaseID) {
		return registrationLease{}, errInvalid
	}
	if revision <= entry.HighWater || !sameCurrent || entry.HighWater == math.MaxUint64 {
		return registrationLease{}, errConflict
	}
	if entry.Pending != nil && entry.Pending.ExpiresAt.After(now) {
		return registrationLease{}, errConflict
	}
	expiry := now.Add(5 * time.Minute)
	if e.ExpiresAt.Before(expiry) {
		expiry = e.ExpiresAt
	}
	entry.HighWater = revision
	lease := registrationLease{
		AttemptID: attemptID, ID: leaseID, Revision: entry.HighWater,
		Fingerprint: fingerprint, ExpiresAt: expiry,
	}
	if expectedCurrent != nil {
		lease.ExpectedID = expectedCurrent.ID
		lease.ExpectedRevision = expectedCurrent.Revision
	}
	entry.Pending = &lease
	if e.Families == nil {
		e.Families = make(map[string]registrationFamily)
	}
	e.Families[family] = entry
	return lease, nil
}

// apply consumes only the exact lease. A previously consumed lease is an
// idempotent retry only while that same registration is still current.
// The caller must also verify the live device row in the same transaction
// before acknowledging a retry, and must not refresh it on that path.
func (e *registrationEpoch) apply(now time.Time, epochID, family string, registration epochRegistration) (bool, error) {
	if e.ID == "" || epochID != e.ID || !e.ExpiresAt.After(now) {
		return false, errConflict
	}
	entry, ok := e.Families[family]
	if !ok {
		return false, errConflict
	}
	if entry.Current != nil && *entry.Current == registration {
		return false, nil
	}
	pending := entry.Pending
	if pending == nil || !pending.ExpiresAt.After(now) || pending.ID != registration.ID ||
		pending.Revision != registration.Revision || entry.HighWater != registration.Revision ||
		pending.Fingerprint != registration.Fingerprint {
		return false, errConflict
	}
	if (entry.Current == nil && pending.ExpectedID != "") ||
		(entry.Current != nil && (entry.Current.ID != pending.ExpectedID ||
			entry.Current.Revision != pending.ExpectedRevision)) {
		return false, errConflict
	}
	entry.Current = &registration
	entry.Pending = nil
	e.Families[family] = entry
	return true, nil
}

// cancel resolves only the recorded permission; it never clears a newer one.
func (e *registrationEpoch) cancel(now time.Time, epochID, family, attemptID, leaseID string, revision uint64) error {
	if e.ID == "" || epochID != e.ID || !e.ExpiresAt.After(now) {
		return errConflict
	}
	entry, ok := e.Families[family]
	if !ok || entry.Pending == nil || entry.Pending.AttemptID != attemptID || entry.Pending.ID != leaseID ||
		entry.Pending.Revision != revision {
		return errConflict
	}
	entry.Pending = nil
	e.Families[family] = entry
	return nil
}

// fenceUnconfirmed prevents a delayed first prepare even when it has not yet
// reached the server. Its watermark is bounded by the confirmed epoch and its
// family-slot limit; unknown installations cannot create persistent fences.
func (e *registrationEpoch) fenceUnconfirmed(now time.Time, epochID, family, registrationID string, revision uint64) error {
	if e.ID == "" || epochID != e.ID || !e.ExpiresAt.After(now) {
		return errConflict
	}
	if family == "" || !validUUID(registrationID) || revision == 0 {
		return errInvalid
	}
	entry, exists := e.Families[family]
	if !exists && len(e.Families) >= maxFamilies {
		// Slots never disappear during this epoch. The unknown family cannot
		// acquire a lease now or later, so no additional row is necessary.
		return nil
	}
	if entry.Current != nil && entry.Current.ID == registrationID {
		return errConflict
	}
	if entry.Pending != nil && entry.Pending.ID == registrationID {
		if entry.Pending.Revision != revision {
			return errConflict
		}
		entry.Pending = nil
	} else if revision > entry.HighWater {
		if entry.Pending != nil && entry.Pending.ExpiresAt.After(now) {
			return errConflict
		}
		entry.Pending = nil
		entry.HighWater = revision
	}
	if e.Families == nil {
		e.Families = make(map[string]registrationFamily)
	}
	e.Families[family] = entry
	return nil
}

func (e *registrationEpoch) remove(now time.Time, epochID, family string, registration epochRegistration) error {
	if e.ID == "" || epochID != e.ID || !e.ExpiresAt.After(now) {
		return errConflict
	}
	entry, ok := e.Families[family]
	if !ok || entry.Current == nil || *entry.Current != registration ||
		(entry.Pending != nil && entry.Pending.ExpiresAt.After(now)) {
		return errConflict
	}
	entry.Current = nil
	entry.Pending = nil
	e.Families[family] = entry
	return nil
}
