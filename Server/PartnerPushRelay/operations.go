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
	store  rowStore
	ck     shareVerifier
	apns   pushSender
	config map[string]string
	now    func() time.Time
}

type credentials struct {
	hash    string
	source  string
	started time.Time
}

const anonymousOperationLimit = 120

func (r *relay) authorize(ctx context.Context, input installationRequest, auth credentials, registering bool) error {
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
	key := "rate/" + digest(bucket, now.Format("200601021504"))
	var count int
	if _, err := tx.load(key, now, &count); err != nil {
		return err
	}
	if count >= limit {
		return errThrottled
	}
	return tx.save(key, now.Truncate(time.Minute).Add(2*time.Minute), count+1)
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

func (r *relay) register(ctx context.Context, req devicesRequest, auth credentials) error {
	if err := r.authorize(ctx, req.installationRequest, auth, true); err != nil {
		return err
	}
	access, err := r.ck.verify(ctx, req.signedRequest)
	if err != nil {
		return err
	}
	now := r.now()
	expiry := now.Add(deviceTTL)
	err = r.store.transact(ctx, func(tx rows) error {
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
			strconv.FormatBool(req.ShowDetails), strconv.FormatBool(req.RetainDeviceToken))
		if req.SuppressActivities {
			fingerprint = digest(fingerprint, "suppressActivities")
		}
		if req.RetainDeviceToken {
			deviceToken = previous.DeviceToken
		}
		member := registration{
			Revision: req.Revision, Fingerprint: fingerprint, Participant: access.Current,
			DiaryID: req.Diary.ID, Kinds: kinds, ShowDetails: req.ShowDetails,
			DeviceToken: deviceToken, PushToStartToken: startToken, SuppressActivities: req.SuppressActivities,
		}
		if exists && req.Revision == previous.Revision {
			if fingerprint != previous.Fingerprint {
				return errInvalid
			}
			// A retry can extend registration lifetime. Preserve APNs invalidations.
			member = previous
		}
		member.Inactive = false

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
		return tx.save(req.key(), expiry, install)
	})
	if err != nil {
		return err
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
		if err := r.cleanupDevice(ctx, req.Environment, shareAccess{Family: family}, req.InstallationID); err != nil {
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
	access, err := r.ck.verify(ctx, req.signedRequest)
	if err != nil {
		return err
	}
	if !access.CanWrite {
		return errForbidden
	}
	event := req.eventInput
	now := r.now()
	// Ignore requests already older than the server's state retention window.
	if now.Sub(time.UnixMilli(event.OccurredAt)) > eventTTL {
		return nil
	}
	var members map[string]time.Time
	err = r.store.transact(ctx, func(tx rows) error {
		if err := checkRegistration(tx, req.signedRequest, access, auth, now); err != nil {
			return err
		}
		if err := applyEvent(tx, access, event, now); err != nil {
			return err
		}
		members = nil
		_, err := tx.load(familyKey(access.Family), now, &members)
		return err
	})
	if err != nil {
		return err
	}
	var group sync.WaitGroup
	failures := make(chan error, len(members))
	for id, expires := range members {
		if !expires.After(now) {
			continue
		}
		group.Add(1)
		go func() {
			defer group.Done()
			if err := r.deliver(ctx, req.Environment, access, id, event.EventID, &event, false); err != nil {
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
	access, err := r.ck.verify(ctx, req.signedRequest)
	if err != nil {
		return err
	}
	now := r.now()
	var deliver bool
	err = r.store.transact(ctx, func(tx rows) error {
		deliver = false
		if err := checkRegistration(tx, req.signedRequest, access, auth, now); err != nil {
			return err
		}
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
		if err != nil || !found {
			return err
		}
		if !state.Current.isTimer() {
			return nil
		}
		token := strings.ToLower(req.PushToken)
		fingerprint := digest(token)
		if req.Revision < previous.ReportRevision {
			return nil
		}
		if req.Revision == previous.ReportRevision && fingerprint != previous.Fingerprint {
			return errInvalid
		}
		if previous.Terminal {
			return nil
		}
		// A matching start can report its first token after privacy changed.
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
		if err := indexActivity(tx, access.Family, req.InstallationID, req.EventID, q, now); err != nil {
			return err
		}
		return tx.save(key, now.Add(queueTTL), q)
	})
	if err != nil || !deliver {
		return err
	}
	return r.deliver(ctx, req.Environment, access, req.InstallationID, req.EventID, nil, false)
}
