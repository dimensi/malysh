package main

import (
	"context"
	"encoding/json"
	"errors"
	"maps"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

type relay struct {
	store rowStore
	ck    shareVerifier
	// identity resolves a caller's user record name through CloudKit's public
	// database; used to authenticate roster owners and roster members.
	identity    func(context.Context, string, string) (string, error)
	apns        pushSender
	config      map[string]string
	now         func() time.Time
	deliveryLog deliveryWriter
}

type credentials struct {
	hash       string
	source     string
	started    time.Time
	appVersion string
}

const anonymousOperationLimit = 120

func (r *relay) authorize(ctx context.Context, input installationRequest, auth credentials, registering bool) (err error) {
	defer func() { r.observeAuth(ctx, "installation", err) }()
	now := r.now()
	return r.store.transact(ctx, func(tx rows) error {
		var retirement string
		retired, err := tx.load(retiredSecretKey(input, auth.hash), now, &retirement)
		if err != nil {
			return err
		}
		if retired {
			return errUnauthorized
		}
		var install installation
		ok, err := tx.load(input.key(), now, &install)
		if err != nil {
			return err
		}
		if ok && (!install.matches(auth.hash) || install.Revoked ||
			(install.Epoch != nil && !install.Epoch.ExpiresAt.After(now))) {
			return errUnauthorized
		}
		if !ok && !registering {
			return errUnauthorized
		}
		if ok {
			return charge(tx, now, input.key(), 120)
		}
		return chargeAnonymous(tx, now, "new", auth.source)
	})
}

func chargeAnonymous(tx rows, now time.Time, operation, source string) error {
	// A raw invocation can supply its own source IP in the HTTP envelope.
	if err := charge(tx, now, "anonymous/"+operation, anonymousOperationLimit); err != nil {
		return err
	}
	return charge(tx, now, operation+"/"+source, 20)
}

func charge(tx rows, now time.Time, bucket string, limit int) error {
	return chargeUnits(tx, now, bucket, limit, 1)
}

func chargeUnits(tx rows, now time.Time, bucket string, limit, units int) error {
	return chargeWindow(tx, now, bucket, time.Minute, limit, units)
}

func chargeWindow(tx rows, now time.Time, bucket string, window time.Duration, limit, units int) error {
	format := "200601021504"
	if window == time.Second {
		format = "20060102150405"
	}
	start := now.Truncate(window)
	key := "rate/" + digest(bucket, start.Format(format))
	var count int
	if _, err := tx.load(key, now, &count); err != nil {
		return err
	}
	if count+units > limit {
		return errThrottled
	}
	return tx.save(key, start.Add(2*window), count+units)
}

// A short-lived, secret-scoped fence also works before an installation exists.
const revocationFenceTTL = 10 * time.Minute

func revocationKey(install installationRequest, secret, diary string) string {
	return "revoke/" + digest(install.key(), secret, diary)
}

func saveRevocation(tx rows, key string, now time.Time) error {
	var previous time.Time
	found, err := tx.load(key, now, &previous)
	if err != nil {
		return err
	}
	if found && previous.After(now) {
		return nil
	}
	return tx.save(key, now.Add(revocationFenceTTL), now)
}

// storedRoster is the server-side copy of an owner-published participant
// list. Keys are environment-scoped digests of CloudKit record names, so the
// table never keeps plaintext identities. A revoked roster is the owner-only
// tombstone: only the owner stays authorized.
type storedRoster struct {
	IssuedAt      int64             `json:"issuedAt"`
	Participants  map[string]string `json:"participants"` // digest(environment, recordName) -> permission
	Revoked       bool              `json:"revoked,omitempty"`
	FinalDeletion bool              `json:"finalDeletion,omitempty"`
}

// The roster expires with the device rows: owners re-register within 30 days,
// and an owner who stops sharing outside the app leaves at most this window.
const rosterTTL = 30 * 24 * time.Hour

func rosterKey(environment string, d diaryRef) string {
	return "roster/" + environment + "/" + digest(environment, d.OwnerRecordName, d.ZoneName, d.ShareRecordName)
}

// sameParticipants reports whether two rosters carry the same revoked state
// and the same participant set, i.e. an identical re-upload.
func sameParticipants(previous, incoming storedRoster) bool {
	if previous.Revoked != incoming.Revoked || previous.FinalDeletion != incoming.FinalDeletion ||
		len(previous.Participants) != len(incoming.Participants) {
		return false
	}
	for name, permission := range previous.Participants {
		if incoming.Participants[name] != permission {
			return false
		}
	}
	return true
}

func (r *relay) loadRoster(ctx context.Context, environment string, d diaryRef) (storedRoster, bool, error) {
	var stored storedRoster
	found := false
	err := r.store.transact(ctx, func(tx rows) error {
		// Decode into a fresh value per attempt: a retried transaction must
		// not keep participants that a newer row no longer contains.
		var current storedRoster
		ok, err := tx.load(rosterKey(environment, d), r.now(), &current)
		if err != nil {
			return err
		}
		stored = current
		found = ok
		return nil
	})
	return stored, found, err
}

// storeRoster publishes an owner-built roster. The owner is authenticated
// through the public CloudKit identity, so the relay never trusts the roster
// itself: only the diary owner can install or replace it.
func (r *relay) storeRoster(ctx context.Context, req devicesRequest) (storedRoster, error) {
	return r.storeRosterWithMode(ctx, req, false, nil)
}

func (r *relay) storeRosterWithMode(ctx context.Context, req devicesRequest, finalDeletion bool, auth *credentials) (storedRoster, error) {
	incoming, err := r.prepareOwnerRoster(ctx, req, finalDeletion)
	if err != nil {
		return storedRoster{}, err
	}
	var result storedRoster
	err = r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		if auth != nil {
			var retirement string
			retired, err := tx.load(retiredSecretKey(req.installationRequest, auth.hash), now, &retirement)
			if err != nil {
				return err
			}
			if retired {
				return errUnauthorized
			}
			var install installation
			found, err := tx.load(req.key(), now, &install)
			if err != nil {
				return err
			}
			if !found || install.Revoked || !install.matches(auth.hash) {
				return errUnauthorized
			}
			if (install.Epoch == nil && req.EpochID != "") ||
				(install.Epoch != nil && (install.Epoch.ID != req.EpochID || !install.Epoch.ExpiresAt.After(now))) {
				return errConflict
			}
		}
		var save bool
		var err error
		result, save, err = selectRoster(tx, req, incoming, now)
		if err != nil || !save {
			return err
		}
		return saveRoster(tx, req, result, now)
	})
	return result, err
}

func (r *relay) prepareOwnerRoster(ctx context.Context, req devicesRequest, finalDeletion bool) (storedRoster, error) {
	if req.Roster == nil || !*req.Diary.IsOwner || !req.Roster.valid(req.Diary) {
		return storedRoster{}, errInvalid
	}
	if r.identity == nil {
		return storedRoster{}, errUnavailable
	}
	caller, err := r.identity(ctx, req.Environment, req.WebAuthToken)
	if err != nil {
		return storedRoster{}, err
	}
	if caller == "" || caller != req.Diary.OwnerRecordName {
		return storedRoster{}, errForbidden
	}
	incoming := storedRoster{
		IssuedAt:      req.Roster.IssuedAt,
		Revoked:       req.Roster.Revoked,
		FinalDeletion: finalDeletion,
		Participants:  make(map[string]string, len(req.Roster.Participants)),
	}
	for _, participant := range req.Roster.Participants {
		incoming.Participants[digest(req.Environment, participant.RecordName)] = participant.Permission
	}
	if incoming.Participants[digest(req.Environment, req.Diary.OwnerRecordName)] != "owner" {
		return storedRoster{}, errInvalid
	}
	now := r.now()
	// A clock far in the future would fence out every later honest upload.
	if incoming.IssuedAt > now.Add(24*time.Hour).UnixMilli() {
		return storedRoster{}, errInvalid
	}
	return incoming, nil
}

func selectRoster(tx rows, req devicesRequest, incoming storedRoster, now time.Time) (storedRoster, bool, error) {
	var previous storedRoster
	found, err := tx.load(rosterKey(req.Environment, req.Diary), now, &previous)
	if err != nil {
		return storedRoster{}, false, err
	}
	if found && previous.FinalDeletion {
		if incoming.FinalDeletion && previous.IssuedAt == incoming.IssuedAt && sameParticipants(previous, incoming) {
			return previous, false, nil
		}
		return storedRoster{}, false, errConflict
	}
	if found && (previous.IssuedAt > incoming.IssuedAt ||
		(previous.IssuedAt == incoming.IssuedAt && !sameParticipants(previous, incoming))) {
		return previous, false, nil
	}
	return incoming, true, nil
}

func saveRoster(tx rows, req devicesRequest, roster storedRoster, now time.Time) error {
	expiry := now.Add(rosterTTL)
	if roster.FinalDeletion {
		expiry = time.Time{}
	}
	return tx.save(rosterKey(req.Environment, req.Diary), expiry, roster)
}

// The owner explicitly confirms the exact share target after the corresponding
// action. Legacy registration requests cannot distinguish an attempted delete
// from a completed one and therefore cannot install a revoked roster.
func (r *relay) confirmRosterRevocation(ctx context.Context, req rosterRevocationRequest, auth credentials) error {
	if req.Roster == nil || !req.Roster.Revoked {
		return errInvalid
	}
	if err := r.authorize(ctx, req.installationRequest, auth, true); err != nil {
		return err
	}
	stored, err := r.storeRosterWithMode(ctx, req.devicesRequest, req.FinalDeletion, &auth)
	if err != nil {
		return err
	}
	if stored.IssuedAt != req.Roster.IssuedAt || !stored.Revoked || stored.FinalDeletion != req.FinalDeletion {
		return errConflict
	}
	return nil
}

// A final deletion is authorized by the current public identity of the exact
// family owner, not by an installation that may have expired or rotated.
// It never registers a device and never removes any installation's tokens.
func (r *relay) finalizeOwnerRoster(ctx context.Context, req rosterRevocationRequest, auth credentials) error {
	if req.Roster == nil || !req.Roster.Revoked || !req.FinalDeletion {
		return errInvalid
	}
	if err := r.store.transact(ctx, func(tx rows) error {
		return chargeAnonymous(tx, r.now(), "final-roster", auth.source)
	}); err != nil {
		return err
	}
	incoming, err := r.prepareOwnerRoster(ctx, req.devicesRequest, true)
	if err != nil {
		return err
	}
	if err := r.store.transact(ctx, func(tx rows) error {
		return charge(tx, r.now(), "final-roster-owner/"+digest(req.Environment, req.Diary.OwnerRecordName), 20)
	}); err != nil {
		return err
	}
	return r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		current, save, err := selectRoster(tx, req.devicesRequest, incoming, now)
		if err != nil {
			return err
		}
		if current.IssuedAt != incoming.IssuedAt || !sameParticipants(current, incoming) {
			return errConflict
		}
		if !save {
			return nil
		}
		return saveRoster(tx, req.devicesRequest, incoming, now)
	})
}

// access resolves the caller's share access from the stored roster. The
// family digest matches the one the CloudKit share lookup produces for the
// same diary, so both paths address one family. A revoked roster authorizes
// only the owner; everyone else is rejected without a CloudKit fallback.
func (s storedRoster) access(environment, caller string, d diaryRef) (shareAccess, error) {
	return s.accessForParticipant(environment, digest(environment, caller), d)
}

func (s storedRoster) accessForParticipant(environment, current string, d diaryRef) (shareAccess, error) {
	owner := digest(environment, d.OwnerRecordName)
	permission, ok := s.Participants[current]
	if !ok || s.Participants[owner] != "owner" {
		return shareAccess{}, errForbidden
	}
	if s.FinalDeletion || (s.Revoked && current != owner) {
		return shareAccess{}, errForbidden
	}
	accepted := make(map[string]bool, len(s.Participants))
	for name := range s.Participants {
		accepted[name] = true
	}
	return shareAccess{
		Family:   digest(environment, d.OwnerRecordName, d.ZoneName, d.ShareRecordName),
		Current:  current,
		Accepted: accepted,
		CanWrite: permission == "owner" || permission == "readWrite",
	}, nil
}

// membership resolves the caller's access solely from an owner-published
// roster and public identity. Missing evidence is not a grant of access.
func (r *relay) membership(ctx context.Context, req signedRequest) (shareAccess, error) {
	stored, found, err := r.loadRoster(ctx, req.Environment, req.Diary)
	if err != nil {
		return shareAccess{}, err
	}
	if !found {
		return shareAccess{}, errForbidden
	}
	if r.identity == nil {
		return shareAccess{}, errUnavailable
	}
	caller, err := r.identity(ctx, req.Environment, req.WebAuthToken)
	if err != nil {
		return shareAccess{}, err
	}
	return stored.access(req.Environment, caller, req.Diary)
}

func (r *relay) register(ctx context.Context, req devicesRequest, auth credentials) error {
	if err := r.authorize(ctx, req.installationRequest, auth, true); err != nil {
		return err
	}
	if req.Roster != nil && req.Roster.Revoked {
		return errConflict
	}
	var access shareAccess
	var err error
	var incoming *storedRoster
	if req.Roster != nil {
		var prepared storedRoster
		prepared, err = r.prepareOwnerRoster(ctx, req, false)
		if err != nil {
			r.observeAuth(ctx, "membership", err)
			return err
		}
		incoming = &prepared
		// prepareOwnerRoster confirmed the caller is the diary owner.
		access, err = prepared.access(req.Environment, req.Diary.OwnerRecordName, req.Diary)
		r.observeAuth(ctx, "membership", err)
		if err != nil {
			return err
		}
	} else {
		access, err = r.membership(ctx, req.signedRequest)
		r.observeAuth(ctx, "membership", err)
		if err != nil {
			return err
		}
	}
	registered := false
	err = r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		expiry := now.Add(deviceTTL)
		registered = false
		var retirement string
		retired, err := tx.load(retiredSecretKey(req.installationRequest, auth.hash), now, &retirement)
		if err != nil {
			return err
		}
		if retired {
			return errUnauthorized
		}
		// Membership and identity resolution can suspend. Validate the
		// authoritative roster inside the same transaction as the write.
		var roster storedRoster
		var saveIncoming bool
		if incoming != nil {
			roster, saveIncoming, err = selectRoster(tx, req, *incoming, now)
			if err != nil {
				return err
			}
		} else {
			var found bool
			found, err = tx.load(rosterKey(req.Environment, req.Diary), now, &roster)
			if err != nil {
				return err
			}
			if !found {
				return errForbidden
			}
		}
		access, err = roster.accessForParticipant(req.Environment, access.Current, req.Diary)
		if err != nil {
			return err
		}
		var install installation
		ok, err := tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		var revokedAt time.Time
		revoked, err := tx.load(revocationKey(req.installationRequest, auth.hash, ""), now, &revokedAt)
		if err != nil {
			return err
		}
		if revoked {
			return errUnauthorized
		}
		revoked, err = tx.load(revocationKey(req.installationRequest, auth.hash, req.Diary.ID), now, &revokedAt)
		if err != nil {
			return err
		}
		if revoked && !revokedAt.Before(auth.started) {
			return errForbidden
		}
		if ok {
			if !install.matches(auth.hash) || install.Revoked {
				return errUnauthorized
			}
			if install.Participant != access.Current {
				return errForbidden
			}
		} else {
			install = installation{SecretHash: auth.hash, Participant: access.Current, Families: make(map[string]string)}
		}
		if ok && install.Epoch != nil && req.EpochID == "" {
			return errConflict
		}
		if install.FencedFamilies[access.Family] && req.RegistrationID == "" {
			return errConflict
		}
		if install.PendingUnregister[access.Family] != "" {
			return errUnavailable
		}
		if req.EpochID != "" {
			if !ok || install.Epoch == nil || install.Epoch.ID != req.EpochID ||
				!install.Epoch.ExpiresAt.After(now) {
				return errConflict
			}
			fingerprint, err := epochIntentFingerprint(req)
			if err != nil {
				return err
			}
			prior := install.Epoch.Families[access.Family].Current
			priorDiary := install.Families[access.Family]
			applied, err := install.Epoch.apply(now, req.EpochID, access.Family, epochRegistration{
				ID: req.RegistrationID, Revision: req.Revision, Fingerprint: fingerprint,
			})
			if err != nil {
				return err
			}
			if !applied {
				var previous registration
				found, err := tx.load(deviceKey(access.Family, req.InstallationID), now, &previous)
				if err != nil {
					return err
				}
				if !found || previous.Inactive || previous.RegistrationID != req.RegistrationID ||
					previous.Revision != req.Revision || previous.Participant != access.Current {
					return errConflict
				}
				// A duplicate ACK never republishes a roster, restores invalidated
				// tokens, or extends the lifetime of a live device.
				return nil
			}
			if prior != nil && priorDiary != "" {
				previous := unregisterReceipt{
					Family: access.Family, DiaryID: priorDiary,
					RegistrationID: prior.ID, Revision: prior.Revision,
				}
				if err := saveConfirmedGeneration(tx, req.installationRequest, install.Epoch, previous, now); err != nil {
					return err
				}
			}
			history := unregisterReceipt{
				Family: access.Family, DiaryID: req.Diary.ID,
				RegistrationID: req.RegistrationID, Revision: req.Revision,
			}
			if err := saveConfirmedGeneration(tx, req.installationRequest, install.Epoch, history, now); err != nil {
				return err
			}
			if install.Epoch.ExpiresAt.Before(expiry) {
				expiry = install.Epoch.ExpiresAt
			}
		}
		if req.RegistrationID != "" {
			var tombstone bool
			found, err := tx.load(exactRegistrationFence(req.installationRequest, access.Family, req.RegistrationID, auth.hash),
				now, &tombstone)
			if err != nil {
				return err
			}
			if found {
				return errConflict
			}
		}
		if _, exists := install.Families[access.Family]; !exists && len(install.Families) >= maxFamilies {
			return errForbidden
		}

		key := deviceKey(access.Family, req.InstallationID)
		var previous registration
		exists, err := tx.load(key, now, &previous)
		if err != nil {
			return err
		}
		if req.EpochID == "" {
			// A legacy payload cannot prove a new installation or generation.
			// It may refresh only its already verified legacy family.
			if req.RegistrationID != "" || !ok || !exists || previous.RegistrationID != "" ||
				previous.Inactive || previous.Participant != access.Current ||
				previous.DiaryID != req.Diary.ID || install.Families[access.Family] != req.Diary.ID {
				return errConflict
			}
		}
		if exists && req.Revision < previous.Revision {
			// A stale legacy request was not applied; acknowledging it as a
			// success would let the client cache obsolete privacy settings.
			return errConflict
		}
		// A legacy registration cannot replace one fenced by a newer client.
		if exists && previous.RegistrationID != "" && req.RegistrationID == "" {
			return errConflict
		}
		kinds := slices.Clone(req.Kinds)
		slices.Sort(kinds)
		deviceToken := strings.ToLower(req.DeviceToken)
		startToken := strings.ToLower(req.PushToStartToken)
		fingerprint := digest(req.Diary.ID, deviceToken, startToken, strings.Join(kinds, ","),
			strconv.FormatBool(req.RetainDeviceToken))
		if req.RegistrationID != "" {
			fingerprint = digest(fingerprint, req.RegistrationID)
		}
		if req.SuppressActivities {
			fingerprint = digest(fingerprint, "suppressActivities")
		}
		if req.LocalizedAlertsV1 {
			fingerprint = digest(fingerprint, "localizedAlertsV1")
		}
		if req.AlertLanguage != "" {
			fingerprint = digest(fingerprint, req.AlertLanguage)
		}
		if req.RetainDeviceToken {
			deviceToken = previous.DeviceToken
		}
		member := registration{
			Revision: req.Revision, RegistrationID: req.RegistrationID, Fingerprint: fingerprint, Participant: access.Current,
			DiaryID: req.Diary.ID, Kinds: kinds,
			DeviceToken: deviceToken, PushToStartToken: startToken, SuppressActivities: req.SuppressActivities,
			LocalizedAlertsV1: req.LocalizedAlertsV1, AlertLanguage: req.AlertLanguage,
		}
		if exists && req.Revision == previous.Revision {
			if fingerprint != previous.Fingerprint {
				return errInvalid
			}
			// A retry can extend registration lifetime. Preserve APNs invalidations.
			member = previous
		}
		member.Inactive = false
		if r.deliveryLog != nil && auth.appVersion != "" {
			member.AppVersion = auth.appVersion
		}

		members := make(map[string]time.Time)
		if _, err := tx.load(familyKey(access.Family), now, &members); err != nil {
			return err
		}
		maps.DeleteFunc(members, func(_ string, expiry time.Time) bool { return !expiry.After(now) })
		_, memberExists := members[req.InstallationID]
		if !memberExists || !exists || !access.Accepted[previous.Participant] || previous.Inactive {
			active, err := activeFamilyDevices(tx, access.Family, members, access.Accepted, now)
			if err != nil {
				return err
			}
			if active >= maxDevices {
				return errForbidden
			}
		}
		install.Families[access.Family] = req.Diary.ID
		members[req.InstallationID] = expiry
		if err := saveMemberIndex(tx, access.Family, members, now); err != nil {
			return err
		}
		if err := tx.save(key, expiry, member); err != nil {
			return err
		}
		if saveIncoming {
			if err := saveRoster(tx, req, roster, now); err != nil {
				return err
			}
		}
		registered = true
		return tx.save(req.key(), installationStorageExpiry(install, expiry), install)
	})
	if err != nil {
		r.observeResult(ctx, "registered", err)
		return err
	}
	verifyObservation(ctx)
	if b := observation(ctx); b != nil {
		if registered {
			b.requestStage("registered", "ok", "", r.now())
		} else {
			b.requestStage("registered", "ignored", "stale_revision", r.now())
		}
	}
	return r.cleanupFamily(ctx, req.Environment, access, req.InstallationID)
}

type unregisterReceipt struct {
	Family         string
	DiaryID        string
	Revision       uint64
	RegistrationID string
	Completed      bool
}

func confirmedGenerationKey(installation installationRequest, epochID string, target unregisterReceipt) string {
	return "confirmed-generation/" + digest(installation.key(), epochID, target.Family, target.DiaryID,
		target.RegistrationID, strconv.FormatUint(target.Revision, 10))
}

func saveConfirmedGeneration(tx rows, installation installationRequest, epoch *registrationEpoch, target unregisterReceipt, now time.Time) error {
	key := confirmedGenerationKey(installation, epoch.ID, target)
	var previous unregisterReceipt
	found, err := tx.load(key, now, &previous)
	if err != nil {
		return err
	}
	if found {
		if previous != target {
			return errConflict
		}
		return nil
	}
	if epoch.HistoryCount >= maxEpochConfirmedGenerations {
		return errThrottled
	}
	if err := tx.save(key, epochStorageExpiry(epoch), target); err != nil {
		return err
	}
	epoch.HistoryCount++
	return nil
}

// Proves only that this exact registration's permission reached its server
// deadline. It does not claim that previously started cards were closed or
// that an APNs message already in flight was recalled.
func (r *relay) proveExpiredRegistration(ctx context.Context, req exactUnregisterRequest, auth credentials) error {
	family := digest(req.Environment, req.Diary.OwnerRecordName, req.Diary.ZoneName, req.Diary.ShareRecordName)
	target := unregisterReceipt{Family: family, DiaryID: req.Diary.ID, Revision: req.Revision, RegistrationID: req.RegistrationID}
	proof := epochOperationProof{Kind: "expired", Family: family, DiaryID: req.Diary.ID,
		RegistrationID: req.RegistrationID, Revision: req.Revision}
	return r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		var install installation
		found, err := tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		if !found || install.Revoked || !install.matches(auth.hash) {
			return errUnauthorized
		}
		if install.Epoch == nil || install.Epoch.ID != req.EpochID || install.Epoch.ExpiresAt.After(now) {
			return errConflict
		}
		if err := charge(tx, now, "unregister/"+req.key(), 60); err != nil {
			return err
		}
		if previous, ok := install.Epoch.Proofs[req.OperationID]; ok {
			if previous != proof {
				return errConflict
			}
			return nil
		}
		var operation unregisterReceipt
		found, err = tx.load("unregister-receipt/"+digest(req.key(), req.OperationID), now, &operation)
		if err != nil {
			return err
		}
		if found && (operation.Completed || operation != target) {
			return errConflict
		}
		entry := install.Epoch.Families[family]
		isCurrent := entry.Current != nil && entry.Current.ID == req.RegistrationID &&
			entry.Current.Revision == req.Revision && install.Families[family] == req.Diary.ID
		if isCurrent {
			if pending := install.PendingUnregister[family]; pending != "" && pending != req.OperationID {
				return errConflict
			}
		} else {
			var history unregisterReceipt
			found, err := tx.load(confirmedGenerationKey(req.installationRequest, req.EpochID, target), now, &history)
			if err != nil {
				return err
			}
			if !found || history != target {
				return errConflict
			}
		}
		var device registration
		found, err = tx.load(deviceKey(family, req.InstallationID), now, &device)
		if err != nil {
			return err
		}
		if found {
			return errConflict
		}
		if _, err := install.Epoch.bindProof(req.OperationID, proof); err != nil {
			return err
		}
		return tx.save(req.key(), epochStorageExpiry(install.Epoch), install)
	})
}

func exactRegistrationFence(input installationRequest, family, registrationID, secretHash string) string {
	return "exact-unregister/" + digest(input.key(), family, registrationID, secretHash)
}

func retiredSecretKey(input installationRequest, secretHash string) string {
	return "retired-installation/" + digest(input.key(), secretHash)
}

// Fence an unconfirmed attempt only when that exact generation is not the
// current registration. An active match must use exact unregister instead.
// Both paths are idempotent and cannot remove a newer generation.
func (r *relay) fenceUnconfirmedRegistration(ctx context.Context, req exactUnregisterRequest, auth credentials) error {
	family := digest(req.Environment, req.Diary.OwnerRecordName, req.Diary.ZoneName, req.Diary.ShareRecordName)
	return r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		var install installation
		found, err := tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		if !found || install.Revoked || !install.matches(auth.hash) {
			return errUnauthorized
		}
		if install.Epoch == nil || install.Epoch.ID != req.EpochID {
			return errConflict
		}
		if err := charge(tx, now, "unregister/"+req.key(), 60); err != nil {
			return err
		}
		proof := epochOperationProof{Kind: "fenced", Family: family, DiaryID: req.Diary.ID,
			RegistrationID: req.RegistrationID, Revision: req.Revision}
		if previous, ok := install.Epoch.Proofs[req.OperationID]; ok {
			if previous != proof {
				return errConflict
			}
			return nil
		}
		if !install.Epoch.ExpiresAt.After(now) {
			return errConflict
		}
		var unregister unregisterReceipt
		found, err = tx.load("unregister-receipt/"+digest(req.key(), req.OperationID), now, &unregister)
		if err != nil {
			return err
		}
		if found {
			completed := unregister.Completed
			unregister.Completed = false
			if completed && unregister == (unregisterReceipt{
				Family: family, DiaryID: req.Diary.ID, RegistrationID: req.RegistrationID, Revision: req.Revision,
			}) {
				return nil
			}
			return errConflict
		}
		if err := install.Epoch.fenceUnconfirmed(now, req.EpochID, family, req.RegistrationID, req.Revision); err != nil {
			return err
		}
		if _, err := install.Epoch.bindProof(req.OperationID, proof); err != nil {
			return err
		}
		return tx.save(req.key(), epochStorageExpiry(install.Epoch), install)
	})
}

// The request must match the exact previously confirmed registration. A
// receipt makes a retry idempotent even after a newer registration is installed.
func (r *relay) unregisterExact(ctx context.Context, req exactUnregisterRequest, auth credentials) error {
	family := digest(req.Environment, req.Diary.OwnerRecordName, req.Diary.ZoneName, req.Diary.ShareRecordName)
	receipt := unregisterReceipt{
		Family: family, DiaryID: req.Diary.ID, Revision: req.Revision, RegistrationID: req.RegistrationID,
	}
	receiptKey := "unregister-receipt/" + digest(req.key(), req.OperationID)
	needsCleanup := false
	err := r.store.transact(ctx, func(tx rows) error {
		needsCleanup = false
		now := r.now()
		var install installation
		found, err := tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		if !found || install.Revoked || !install.matches(auth.hash) {
			return errUnauthorized
		}
		if (install.Epoch == nil && req.EpochID != "") ||
			(install.Epoch != nil && install.Epoch.ID != req.EpochID) {
			return errConflict
		}
		if err := charge(tx, now, "unregister/"+req.key(), 60); err != nil {
			return err
		}
		if install.Epoch != nil {
			if _, bound := install.Epoch.Proofs[req.OperationID]; bound {
				return errConflict
			}
		}
		var previous unregisterReceipt
		found, err = tx.load(receiptKey, now, &previous)
		if err != nil {
			return err
		}
		if found {
			completed := previous.Completed
			previous.Completed = false
			if previous != receipt {
				return errConflict
			}
			if !completed && install.Epoch != nil && !install.Epoch.ExpiresAt.After(now) {
				return errConflict
			}
			if !completed && install.PendingUnregister[family] != req.OperationID {
				return errConflict
			}
			needsCleanup = !completed
			return nil
		}
		if install.Epoch != nil && !install.Epoch.ExpiresAt.After(now) {
			return errConflict
		}
		if install.Epoch != nil {
			entry := install.Epoch.Families[family]
			if entry.Current == nil || entry.Current.ID != req.RegistrationID || entry.Current.Revision != req.Revision ||
				(entry.Pending != nil && entry.Pending.ExpiresAt.After(now)) {
				return errConflict
			}
		}
		var device registration
		found, err = tx.load(deviceKey(family, req.InstallationID), now, &device)
		if err != nil {
			return err
		}
		if !found || install.Families[family] != req.Diary.ID || device.DiaryID != req.Diary.ID ||
			device.Participant != install.Participant ||
			device.Revision != req.Revision || device.RegistrationID != req.RegistrationID {
			return errConflict
		}
		if install.PendingUnregister[family] != "" {
			return errConflict
		}
		device.Inactive = true
		expiry := now.Add(deviceTTL)
		if install.Epoch != nil && install.Epoch.ExpiresAt.Before(expiry) {
			expiry = install.Epoch.ExpiresAt
		}
		if err := tx.save(deviceKey(family, req.InstallationID), expiry, device); err != nil {
			return err
		}
		if install.PendingUnregister == nil {
			install.PendingUnregister = make(map[string]string)
		}
		install.PendingUnregister[family] = req.OperationID
		if err := tx.save(req.key(), installationStorageExpiry(install, expiry), install); err != nil {
			return err
		}
		if err := tx.save(receiptKey, installationStorageExpiry(install, expiry), receipt); err != nil {
			return err
		}
		needsCleanup = true
		return nil
	})
	if err != nil || !needsCleanup {
		return err
	}
	fence := &exactCleanupFence{
		installation: req.installationRequest, operationID: req.OperationID,
		registrationID: req.RegistrationID, revision: req.Revision,
	}
	if err := r.cleanupDevice(ctx, req.Environment, shareAccess{Family: family}, req.InstallationID, req.Diary.ID, fence); err != nil {
		return err
	}
	return r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		var install installation
		found, err := tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		if !found || install.Revoked || !install.matches(auth.hash) {
			return errUnauthorized
		}
		if (install.Epoch == nil && req.EpochID != "") ||
			(install.Epoch != nil && install.Epoch.ID != req.EpochID) {
			return errConflict
		}
		// Another retry may have completed while this invocation was cleaning
		// up. Acknowledge only the same completed operation; never touch a
		// registration that was installed after that completion.
		var previous unregisterReceipt
		found, err = tx.load(receiptKey, now, &previous)
		if err != nil {
			return err
		}
		if !found {
			return errConflict
		}
		completed := previous.Completed
		previous.Completed = false
		if previous != receipt {
			return errConflict
		}
		if completed {
			return nil
		}
		if install.Epoch != nil && !install.Epoch.ExpiresAt.After(now) {
			return errConflict
		}
		if install.PendingUnregister[family] != req.OperationID {
			return errConflict
		}
		var device registration
		found, err = tx.load(deviceKey(family, req.InstallationID), now, &device)
		if err != nil {
			return err
		}
		if !found || device.RegistrationID != req.RegistrationID || device.Revision != req.Revision {
			return errConflict
		}
		if install.Epoch != nil {
			entry := install.Epoch.Families[family]
			if entry.Current == nil || entry.Current.ID != req.RegistrationID || entry.Current.Revision != req.Revision {
				return errConflict
			}
			if err := install.Epoch.remove(now, req.EpochID, family, *entry.Current); err != nil {
				return err
			}
		}
		if err := tx.remove(deviceKey(family, req.InstallationID)); err != nil {
			return err
		}
		var members map[string]time.Time
		if _, err := tx.load(familyKey(family), now, &members); err != nil {
			return err
		}
		delete(members, req.InstallationID)
		if err := saveMemberIndex(tx, family, members, now); err != nil {
			return err
		}
		delete(install.Families, family)
		delete(install.PendingUnregister, family)
		if install.FencedFamilies == nil {
			install.FencedFamilies = make(map[string]bool)
		}
		install.FencedFamilies[family] = true
		expiry := now.Add(deviceTTL)
		if install.Epoch != nil && install.Epoch.ExpiresAt.Before(expiry) {
			expiry = install.Epoch.ExpiresAt
		}
		if err := tx.save(req.key(), installationStorageExpiry(install, expiry), install); err != nil {
			return err
		}
		// A delayed registration can outlive the normal device TTL. Its exact
		// generation must never replace a newer registration after expiry.
		if install.Epoch == nil {
			if err := tx.save(exactRegistrationFence(req.installationRequest, family, req.RegistrationID, auth.hash), time.Time{}, true); err != nil {
				return err
			}
		}
		completedReceipt := receipt
		completedReceipt.Completed = true
		return tx.save(receiptKey, installationStorageExpiry(install, expiry), completedReceipt)
	})
}

// An installation can be retired only after every exact family registration
// has been removed. A retry cannot retire an installation with newer families.
func (r *relay) retireInstallation(ctx context.Context, req retireInstallationRequest, auth credentials) error {
	return r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		var retirement string
		retired, err := tx.load(retiredSecretKey(req.installationRequest, auth.hash), now, &retirement)
		if err != nil {
			return err
		}
		if retired {
			if retirement == req.OperationID && req.EpochID == "" {
				return nil
			}
			return errConflict
		}
		var install installation
		found, err := tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		if !found {
			return errUnauthorized
		}
		if !install.matches(auth.hash) {
			return errUnauthorized
		}
		if (install.Epoch == nil && req.EpochID != "") ||
			(install.Epoch != nil && install.Epoch.ID != req.EpochID) {
			return errConflict
		}
		if install.Revoked {
			if install.RetireOperationID == req.OperationID {
				return nil
			}
			return errConflict
		}
		expired := install.Epoch != nil && !install.Epoch.ExpiresAt.After(now)
		if expired {
			// A retained, authenticated epoch proves its fixed deadline.
			// Retirement does not assert that old card cleanup completed.
			for family := range install.Epoch.Families {
				var device registration
				found, err := tx.load(deviceKey(family, req.InstallationID), now, &device)
				if err != nil {
					return err
				}
				if found {
					return errConflict
				}
			}
		} else if len(install.Families) != 0 || len(install.PendingUnregister) != 0 || len(install.Cleanup) != 0 {
			return errConflict
		}
		if install.Epoch != nil && !expired {
			for _, family := range install.Epoch.Families {
				if family.Current != nil || (family.Pending != nil && family.Pending.ExpiresAt.After(now)) {
					return errConflict
				}
			}
		}
		install.Revoked = true
		install.Participant = ""
		install.Families = nil
		install.Cleanup = nil
		install.FencedFamilies = nil
		install.PendingUnregister = nil
		install.RetireOperationID = req.OperationID
		// Retirement is an account-switch privacy fence, not an expiring
		// device registration. A delayed legacy request must never revive it.
		expiry := time.Time{}
		if install.Epoch != nil {
			expiry = epochStorageExpiry(install.Epoch)
		}
		return tx.save(req.key(), expiry, install)
	})
}

func (r *relay) unregister(ctx context.Context, req unregisterRequest, auth credentials) error {
	now := r.now()
	var cleanup map[string]string
	err := r.store.transact(ctx, func(tx rows) error {
		cleanup = nil
		var install installation
		ok, err := tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		if ok && !install.matches(auth.hash) {
			return errUnauthorized
		}
		fence := revocationKey(req.installationRequest, auth.hash, req.DiaryID)
		if !ok {
			if err := chargeAnonymous(tx, now, "unregister", auth.source); err != nil {
				return err
			}
			return saveRevocation(tx, fence, now)
		}
		if req.DiaryID != "" {
			if err := charge(tx, now, "unregister/"+req.key(), 60); err != nil {
				return err
			}
		}
		if install.Cleanup == nil {
			install.Cleanup = make(map[string]string)
		}
		for family, diary := range install.Families {
			if req.DiaryID != "" && req.DiaryID != diary {
				continue
			}
			if err := tx.remove(deviceKey(family, req.InstallationID)); err != nil {
				return err
			}
			var members map[string]time.Time
			if _, err := tx.load(familyKey(family), now, &members); err != nil {
				return err
			}
			delete(members, req.InstallationID)
			if err := saveMemberIndex(tx, family, members, now); err != nil {
				return err
			}
			delete(install.Families, family)
			install.Cleanup[family] = diary
		}
		if req.DiaryID == "" {
			install.Revoked = true
			install.Participant = ""
		} else {
			if err := saveRevocation(tx, fence, now); err != nil {
				return err
			}
		}
		cleanup = install.Cleanup
		return tx.save(req.key(), installationStorageExpiry(install, now.Add(deviceTTL)), install)
	})
	if err != nil {
		return err
	}
	var failures error
	for family, diary := range cleanup {
		if req.DiaryID != "" && req.DiaryID != diary {
			continue
		}
		verifyObservation(ctx)
		if err := r.cleanupDevice(ctx, req.Environment, shareAccess{Family: family}, req.InstallationID, diary, nil); err != nil {
			failures = errors.Join(failures, err)
			continue
		}
		err := r.store.transact(ctx, func(tx rows) error {
			var install installation
			now := r.now()
			found, err := tx.load(req.key(), now, &install)
			if err != nil || !found {
				return err
			}
			delete(install.Cleanup, family)
			return tx.save(req.key(), installationStorageExpiry(install, now.Add(deviceTTL)), install)
		})
		failures = errors.Join(failures, err)
	}
	return failures
}

// A revoked installation stays in the family map until its dismissal retries
// finish or its 30-day row expires, but it must not consume the ten active
// device slots.
func activeFamilyDevices(tx rows, family string, members map[string]time.Time,
	accepted map[string]bool, now time.Time) (int, error) {
	active := 0
	for id, expiry := range members {
		if !expiry.After(now) {
			continue
		}
		var device registration
		found, err := tx.load(deviceKey(family, id), now, &device)
		if err != nil {
			return 0, err
		}
		if found && accepted[device.Participant] && !device.Inactive {
			active++
		}
	}
	return active, nil
}

func saveMemberIndex(tx rows, family string, members map[string]time.Time, now time.Time) error {
	var expiry time.Time
	for id, until := range members {
		if !until.After(now) {
			delete(members, id)
			continue
		}
		if until.After(expiry) {
			expiry = until
		}
	}
	if expiry.IsZero() {
		return tx.remove(familyKey(family))
	}
	return tx.save(familyKey(family), expiry, members)
}

func checkRegistration(tx rows, req signedRequest, access shareAccess, auth credentials, now time.Time, requireWrite bool) error {
	var roster storedRoster
	found, err := tx.load(rosterKey(req.Environment, req.Diary), now, &roster)
	if err != nil {
		return err
	}
	if !found {
		return errForbidden
	}
	current, err := roster.accessForParticipant(req.Environment, access.Current, req.Diary)
	if err != nil {
		return err
	}
	if requireWrite && !current.CanWrite {
		return errForbidden
	}
	var install installation
	ok, err := tx.load(req.key(), now, &install)
	if err != nil {
		return err
	}
	if !ok || install.Revoked || !install.matches(auth.hash) {
		return errUnauthorized
	}
	if install.Participant != access.Current || install.Families[access.Family] != req.Diary.ID {
		return errForbidden
	}
	var device registration
	ok, err = tx.load(deviceKey(access.Family, req.InstallationID), now, &device)
	if err != nil {
		return err
	}
	if !ok || device.Participant != access.Current || device.DiaryID != req.Diary.ID || device.Inactive {
		return errForbidden
	}
	return nil
}

func (r *relay) event(ctx context.Context, req eventRequest, auth credentials) error {
	if err := r.authorize(ctx, req.installationRequest, auth, false); err != nil {
		return err
	}
	access, err := r.membership(ctx, req.signedRequest)
	if err == nil && !access.CanWrite {
		err = errForbidden
	}
	r.observeAuth(ctx, "membership", err)
	if err != nil {
		return err
	}
	event := req.eventInput
	now := r.now()
	// Ignore requests already older than the server's state retention window.
	if now.Sub(time.UnixMilli(event.OccurredAt)) > eventTTL {
		if b := observation(ctx); b != nil {
			b.requestStage("skip", "skipped", "expired_event", now)
		}
		return nil
	}
	var members map[string]time.Time
	var registrationErr error
	var registered bool
	err = r.store.transact(ctx, func(tx rows) error {
		registered = false
		now := r.now()
		registrationErr = checkRegistration(tx, req.signedRequest, access, auth, now, true)
		if registrationErr != nil {
			return registrationErr
		}
		registered = true
		if err := applyEvent(tx, access, event, now); err != nil {
			return err
		}
		members = nil
		_, err := tx.load(familyKey(access.Family), now, &members)
		return err
	})
	if registered {
		verifyObservation(ctx)
		r.observeResult(ctx, "registered", nil)
	}
	if err != nil {
		if registrationErr != nil {
			r.observeResult(ctx, "registered", registrationErr)
		} else {
			r.observeResult(ctx, "event", err)
		}
		return err
	}
	var group sync.WaitGroup
	failures := make(chan error, len(members))
	for id, expires := range members {
		if !expires.After(now) {
			r.observeRecipientSkip(ctx, id, "missing_registration")
			continue
		}
		group.Add(1)
		go func() {
			defer group.Done()
			if err := r.deliver(ctx, req.Environment, access, id, event.EventID, &event, false, "", nil); err != nil {
				failures <- err
			}
		}()
	}
	group.Wait()
	close(failures)
	var failed error
	for err := range failures {
		failed = errors.Join(failed, err)
	}
	return errors.Join(failed, r.cleanupFamily(ctx, req.Environment, access, ""))
}

func applyEvent(tx rows, access shareAccess, event eventInput, now time.Time) error {
	key := eventKey(access.Family, event.EventID)
	var state eventState
	exists, err := tx.load(key, now, &state)
	if err != nil {
		return err
	}
	if exists && state.Current.Kind != event.Kind {
		return errInvalid
	}
	body, err := json.Marshal(event)
	if err != nil {
		return err
	}
	fingerprint := digest(access.Current, string(body))
	mutationKey := "m/" + access.Family + "/" + event.MutationID
	var previous string
	seen, err := tx.load(mutationKey, now, &previous)
	if err != nil {
		return err
	}
	if seen {
		if previous != fingerprint {
			return errInvalid
		}
		return nil
	}
	state.apply(event, access.Current, now)
	expires := now.Add(eventTTL)
	if err := tx.save(mutationKey, expires, fingerprint); err != nil {
		return err
	}
	return tx.save(key, expires, state)
}

func (r *relay) activity(ctx context.Context, req activitiesRequest, auth credentials) error {
	if err := r.authorize(ctx, req.installationRequest, auth, false); err != nil {
		return err
	}
	access, err := r.membership(ctx, req.signedRequest)
	r.observeAuth(ctx, "membership", err)
	if err != nil {
		return err
	}
	var deliver, registered bool
	var registrationErr error
	var outcome, reason, transition, kind string
	err = r.store.transact(ctx, func(tx rows) error {
		deliver = false
		registered = false
		outcome, reason, transition = "ignored", "unmatched_start", ""
		kind = ""
		now := r.now()
		registrationErr = checkRegistration(tx, req.signedRequest, access, auth, now, false)
		if registrationErr != nil {
			return registrationErr
		}
		registered = true
		key := queueKey(access.Family, req.EventID, req.InstallationID)
		var q deviceQueue
		if _, err := tx.load(key, now, &q); err != nil {
			return err
		}
		previous, exists := q.Activities[req.ActivityID]
		if (!q.StartAttempted && !exists) || req.StartID != q.StartID {
			return nil
		}
		var state eventState
		found, err := tx.load(eventKey(access.Family, req.EventID), now, &state)
		reason = "missing_event"
		if err != nil || !found {
			return err
		}
		transition = state.Current.Transition
		kind = state.Current.Kind
		if !state.Current.isTimer() {
			reason = "kind"
			return nil
		}
		token := strings.ToLower(req.PushToken)
		fingerprint := digest(token)
		if req.Revision < previous.ReportRevision {
			reason = "stale_revision"
			return nil
		}
		if req.Revision == previous.ReportRevision && fingerprint != previous.Fingerprint {
			return errInvalid
		}
		if previous.Terminal {
			reason = "already_terminal"
			return nil
		}
		// A matching start can report its first token after activity authorization changed.
		// The delivery claim will use it only for redacted dismissal.
		if !exists && len(q.Activities) >= 4 {
			return errForbidden
		}
		if q.Activities == nil {
			q.Activities = make(map[string]activityTarget)
		}
		target := previous
		if fingerprint != previous.Fingerprint {
			target = activityTarget{Token: token, Fingerprint: fingerprint, Terminal: token == "", Revision: q.StartRevision}
		}
		target.ReportRevision = req.Revision
		q.Activities[req.ActivityID] = target
		deliver = target.Token != ""
		outcome, reason = "accepted", ""
		if !deliver {
			outcome = "terminal"
		}
		if err := indexActivity(tx, access.Family, req.InstallationID, req.EventID, q, now); err != nil {
			return err
		}
		return tx.save(key, now.Add(queueTTL), q)
	})
	if registered {
		verifyObservation(ctx)
		if b := observation(ctx); b != nil {
			b.base.transition = transition
			b.base.kind = kind
			r.observeResult(ctx, "registered", nil)
		}
	} else if registrationErr != nil {
		r.observeResult(ctx, "registered", registrationErr)
	}
	if err == nil {
		if b := observation(ctx); b != nil {
			b.requestStage("activity_token", outcome, reason, r.now())
		}
	} else if registered {
		r.observeResult(ctx, "activity_token", err)
	}
	if err != nil || !deliver {
		return err
	}
	return r.deliver(ctx, req.Environment, access, req.InstallationID, req.EventID, nil, false, "", nil)
}
