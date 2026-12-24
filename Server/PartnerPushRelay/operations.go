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
		var install installation
		ok, err := tx.load(input.key(), now, &install)
		if err != nil {
			return err
		}
		if ok && (!install.matches(auth.hash) || install.Revoked) {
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
	IssuedAt     int64             `json:"issuedAt"`
	Participants map[string]string `json:"participants"` // digest(environment, recordName) -> permission
	Revoked      bool              `json:"revoked,omitempty"`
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
	if previous.Revoked != incoming.Revoked || len(previous.Participants) != len(incoming.Participants) {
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
		IssuedAt:     req.Roster.IssuedAt,
		Revoked:      req.Roster.Revoked,
		Participants: make(map[string]string, len(req.Roster.Participants)),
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
	// The incoming roster stays immutable across attempts: a retried
	// transaction must save the request's value, never one captured by an
	// earlier attempt. Each attempt assigns the result before returning.
	var result storedRoster
	err = r.store.transact(ctx, func(tx rows) error {
		var previous storedRoster
		found, err := tx.load(rosterKey(req.Environment, req.Diary), now, &previous)
		if err != nil {
			return err
		}
		// An older upload never rolls the stored roster back or refreshes its
		// TTL. An equal timestamp may only re-upload identical content; a
		// different participant set at the same timestamp is fenced out, so
		// a conflicting roster cannot silently replace the stored one.
		if found && (previous.IssuedAt > incoming.IssuedAt ||
			(previous.IssuedAt == incoming.IssuedAt && !sameParticipants(previous, incoming))) {
			result = previous
			return nil
		}
		result = incoming
		return tx.save(rosterKey(req.Environment, req.Diary), now.Add(rosterTTL), incoming)
	})
	if err != nil {
		return storedRoster{}, err
	}
	return result, nil
}

// access resolves the caller's share access from the stored roster. The
// family digest matches the one the CloudKit share lookup produces for the
// same diary, so both paths address one family. A revoked roster authorizes
// only the owner; everyone else is rejected without a CloudKit fallback.
func (s storedRoster) access(environment, caller string, d diaryRef) (shareAccess, error) {
	current := digest(environment, caller)
	permission, ok := s.Participants[current]
	if !ok || s.Participants[digest(environment, d.OwnerRecordName)] != "owner" {
		return shareAccess{}, errForbidden
	}
	if s.Revoked && caller != d.OwnerRecordName {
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

// membership resolves the caller's access to a diary. A stored owner roster
// is authoritative when present; otherwise the relay falls back to the
// private/shared CloudKit share lookup, which serves older clients and
// accounts without Advanced Data Protection.
func (r *relay) membership(ctx context.Context, req signedRequest) (shareAccess, error) {
	stored, found, err := r.loadRoster(ctx, req.Environment, req.Diary)
	if err != nil {
		return shareAccess{}, err
	}
	if !found {
		return r.ck.verify(ctx, req)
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
	var access shareAccess
	var err error
	if req.Roster != nil {
		var stored storedRoster
		stored, err = r.storeRoster(ctx, req)
		if err != nil {
			r.observeAuth(ctx, "membership", err)
			return err
		}
		// storeRoster confirmed the caller is the diary owner.
		access, err = stored.access(req.Environment, req.Diary.OwnerRecordName, req.Diary)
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
	now := r.now()
	expiry := now.Add(deviceTTL)
	registered := false
	err = r.store.transact(ctx, func(tx rows) error {
		registered = false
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
		if _, exists := install.Families[access.Family]; !exists && len(install.Families) >= maxFamilies {
			return errForbidden
		}

		key := deviceKey(access.Family, req.InstallationID)
		var previous registration
		exists, err := tx.load(key, now, &previous)
		if err != nil {
			return err
		}
		if exists && req.Revision < previous.Revision {
			return nil
		}
		kinds := slices.Clone(req.Kinds)
		slices.Sort(kinds)
		deviceToken := strings.ToLower(req.DeviceToken)
		startToken := strings.ToLower(req.PushToStartToken)
		fingerprint := digest(req.Diary.ID, deviceToken, startToken, strings.Join(kinds, ","),
			strconv.FormatBool(req.RetainDeviceToken))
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
			Revision: req.Revision, Fingerprint: fingerprint, Participant: access.Current,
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
		if err := tx.save(familyKey(access.Family), expiry, members); err != nil {
			return err
		}
		if err := tx.save(key, expiry, member); err != nil {
			return err
		}
		registered = true
		return tx.save(req.key(), expiry, install)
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
		return tx.save(req.key(), now.Add(deviceTTL), install)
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
		if err := r.cleanupDevice(ctx, req.Environment, shareAccess{Family: family}, req.InstallationID, diary); err != nil {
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
			return tx.save(req.key(), now.Add(deviceTTL), install)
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

func checkRegistration(tx rows, req signedRequest, access shareAccess, auth credentials, now time.Time) error {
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
		registrationErr = checkRegistration(tx, req.signedRequest, access, auth, now)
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
			if err := r.deliver(ctx, req.Environment, access, id, event.EventID, &event, false, ""); err != nil {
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
	now := r.now()
	var deliver, registered bool
	var registrationErr error
	var outcome, reason, transition, kind string
	err = r.store.transact(ctx, func(tx rows) error {
		deliver = false
		registered = false
		outcome, reason, transition = "ignored", "unmatched_start", ""
		kind = ""
		registrationErr = checkRegistration(tx, req.signedRequest, access, auth, now)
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
	return r.deliver(ctx, req.Environment, access, req.InstallationID, req.EventID, nil, false, "")
}
