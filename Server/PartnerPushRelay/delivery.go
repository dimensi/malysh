package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"maps"
	"sync"
	"time"
)

type delivery struct {
	lease                                      string
	channel                                    string
	activityID                                 string
	revision                                   uint64
	reportRevision                             uint64
	final                                      bool
	message                                    notification
	diary, transition, mutation, version, skip string
	kind                                       string
	endWithoutToken                            bool
}

type exactCleanupFence struct {
	installation   installationRequest
	operationID    string
	registrationID string
	revision       uint64
}

func (r *relay) deliver(ctx context.Context, env string, access shareAccess, installID, eventID string, event *eventInput, cleanupOnly bool, cleanupDiary string, fence *exactCleanupFence) error {
	// Attempt each channel once per invocation. A transient failure on one
	// channel leaves it pending while the other channels can still deliver.
	attempted := make(map[string]bool)
	var pending error
	batch := observation(ctx)
	for range 6 {
		claim, err := r.claim(ctx, env, access, installID, eventID, event, cleanupOnly, attempted, fence)
		if batch != nil && claim.diary == "" {
			claim.diary = cleanupDiary
		}
		if err != nil {
			if batch != nil && !cleanupOnly {
				reason := "unavailable"
				if errors.Is(err, errUnavailable) {
					reason = "in_flight"
				}
				r.observeClaim(batch, env, installID, eventID, claim, event, reason)
			}
			return err
		}
		if claim.channel == "" {
			if batch != nil && !cleanupOnly && len(attempted) == 0 {
				r.observeClaim(batch, env, installID, eventID, claim, event, claim.skip)
			}
			break
		}
		if batch != nil {
			if claim.endWithoutToken && len(attempted) == 0 {
				r.observeClaim(batch, env, installID, eventID, claim, nil, "end_without_activity_token")
			}
			if claim.skip != "" && claim.channel == "dismiss" && !cleanupOnly {
				r.observeClaim(batch, env, installID, eventID, claim, event, claim.skip)
			}
			r.prepareObservedPush(batch, env, installID, eventID, &claim, cleanupOnly)
		}
		attempted[claim.channel+":"+claim.activityID] = true
		outcome := r.apns.send(ctx, env, claim.message)
		if err := r.finish(ctx, access.Family, installID, eventID, claim, outcome); err != nil {
			return err
		}
		if outcome == pushRetry || (outcome == pushUnknown && (claim.channel == "activity" || claim.channel == "dismiss")) {
			pending = errUnavailable
		}
	}
	return pending
}

func (r *relay) claim(ctx context.Context, env string, access shareAccess, installID, eventID string, event *eventInput, cleanupOnly bool, attempted map[string]bool, fence *exactCleanupFence) (delivery, error) {
	var claimed delivery
	var random [16]byte
	if _, err := rand.Read(random[:]); err != nil {
		return claimed, err
	}
	lease := hex.EncodeToString(random[:])
	observed := observation(ctx) != nil
	incoming := event
	err := r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		event := incoming
		currentAccess := access
		claimed = delivery{}
		if !cleanupOnly || (cleanupOnly && fence == nil && access.Current != "") {
			var roster storedRoster
			found, err := tx.load("roster/"+env+"/"+access.Family, now, &roster)
			if err != nil {
				return err
			}
			if !found {
				return nil
			}
			if !cleanupOnly {
				// Expiry proof updates the same installation row. Reading it in
				// this transaction makes a concurrent pre-deadline claim retry
				// rather than commit after that proof has been acknowledged.
				var install installation
				found, err := tx.load((installationRequest{Environment: env, InstallationID: installID}).key(), now, &install)
				if err != nil {
					return err
				}
				if !found || install.Revoked || (install.Epoch != nil && !install.Epoch.ExpiresAt.After(now)) {
					return nil
				}
				permission, member := roster.Participants[access.Current]
				if roster.FinalDeletion || !member || (roster.Revoked && permission != "owner") {
					return nil
				}
			}
			currentAccess.Accepted = make(map[string]bool, len(roster.Participants))
			if !roster.FinalDeletion {
				for participant := range roster.Participants {
					currentAccess.Accepted[participant] = true
				}
			}
		}
		var device registration
		registered, err := tx.load(deviceKey(access.Family, installID), now, &device)
		if err != nil {
			return err
		}
		if cleanupOnly && currentAccess.CheckCleanupGeneration &&
			(registered != currentAccess.CleanupWasRegistered ||
				(registered && (device.RegistrationID != currentAccess.CleanupRegistrationID ||
					device.Revision != currentAccess.CleanupRevision))) {
			return nil
		}
		if fence != nil {
			// A concurrent retry can finish and permit a newer registration
			// after cleanup read its index. Fence the claim, not just the
			// final delete, so it cannot dismiss the new registration's card.
			var install installation
			found, err := tx.load(fence.installation.key(), now, &install)
			if err != nil {
				return err
			}
			if !found || install.PendingUnregister[access.Family] != fence.operationID ||
				!registered || !device.Inactive || device.RegistrationID != fence.registrationID ||
				device.Revision != fence.revision {
				return nil
			}
		}
		var state eventState
		ok, err := tx.load(eventKey(access.Family, eventID), now, &state)
		if err != nil || !ok {
			if observed {
				claimed.diary, claimed.skip = device.DiaryID, "missing_event"
			}
			return err
		}
		qKey := queueKey(access.Family, eventID, installID)
		var q deviceQueue
		if _, err := tx.load(qKey, now, &q); err != nil {
			return err
		}
		accepted := registered && !device.Inactive && currentAccess.Accepted[device.Participant]
		if cleanupOnly && currentAccess.RequireRevoked && registered && currentAccess.Accepted[device.Participant] {
			return nil
		}
		if observed {
			defer func() {
				actual := state.Current
				if claimed.channel == "created" || claimed.channel == "ended" {
					actual = *event
				}
				claimed.diary, claimed.version = device.DiaryID, device.AppVersion
				claimed.transition, claimed.mutation = actual.Transition, actual.MutationID
				claimed.kind = actual.Kind
				claimed.endWithoutToken = accepted && device.accepts(actual.Kind) && !cleanupOnly &&
					claimed.channel != "dismiss" && actual.isTimer() && actual.Transition == "ended" &&
					(incoming == nil || incoming.Transition == "ended") && !q.hasLiveActivity() &&
					(device.Participant != access.Current || q.StartID != "" || len(q.Activities) != 0)
				switch {
				case !registered:
					claimed.skip = "missing_registration"
				case !accepted:
					claimed.skip = "revoked"
				case !device.accepts(actual.Kind):
					claimed.skip = "kind"
				case claimed.channel != "":
				case claimed.endWithoutToken:
					claimed.skip = "end_without_activity_token"
				case incoming != nil && !incoming.fresh(now):
					claimed.skip = "stale_event"
				case device.Participant == access.Current && incoming != nil && q.StartID == "":
					claimed.skip = "sender"
				case !q.hasLiveActivity() && (incoming == nil || incoming.Transition == "updated"):
					claimed.skip = "missing_activity_token"
				case q.Suppressed || !device.acceptsActivity(actual.Kind) && incoming != nil && incoming.Transition == "updated":
					claimed.skip = "activity_disabled"
				case incoming != nil && incoming.Transition == "created" && !q.CreatedSent && device.DeviceToken == "" &&
					(!actual.isTimer() || !device.acceptsActivity(actual.Kind) || device.PushToStartToken == "" || q.StartFailed):
					claimed.skip = "missing_token"
				default:
					claimed.skip = "duplicate_or_superseded"
				}
			}()
		}
		if !accepted || !device.acceptsActivity(state.Current.Kind) || q.Suppressed {
			for id, target := range q.Activities {
				if target.Token != "" && !attempted["dismiss:"+id] {
					claimed = delivery{channel: "dismiss", activityID: id, reportRevision: target.ReportRevision,
						message: dismissalNotification(state, target.Token, now, false)}
					break
				}
			}
		}
		if claimed.channel == "" {
			if cleanupOnly || !accepted || !device.accepts(state.Current.Kind) {
				return nil
			}
			// Provisional delivery flags belong to the in-flight claimant.
			if q.LeaseUntil.After(now) {
				return errUnavailable
			}
			if device.Participant == access.Current {
				event = nil
			}
			claimed = nextDelivery(device, state, q, currentAccess, event, now, attempted, lease)
		}
		if q.LeaseUntil.After(now) {
			return errUnavailable
		}
		switch claimed.channel {
		case "":
			return nil
		case "start":
			q.StartAttempted = true
			q.StartID, q.StartRevision = lease, state.Revision
		case "dismiss":
			q.Suppressed = true
		case "created":
			q.CreatedSent = true
		case "ended":
			q.EndedSent = true
		}
		q.LeaseID, q.LeaseUntil = lease, now.Add(10*time.Second)
		claimed.lease = lease
		return tx.save(qKey, now.Add(queueTTL), q)
	})
	return claimed, err
}

func nextDelivery(device registration, state eventState, q deviceQueue, access shareAccess, event *eventInput, now time.Time, attempted map[string]bool, startID string) delivery {
	if event != nil && event.fresh(now) {
		switch {
		case event.Transition == "created" && state.Current.Transition != "ended":
			canStart := !q.StartAttempted && !q.StartFailed && !q.Suppressed && !attempted["start:"] &&
				state.Current.isTimer() && state.Current.End == nil && event.End == nil &&
				device.acceptsActivity(state.Current.Kind) && device.PushToStartToken != "" && access.Accepted[state.Actor]
			if canStart {
				return delivery{channel: "start", message: activityNotification(device, state, device.PushToStartToken, "start", now, startID, event.ActorRole)}
			}
			// For a timer start the Live Activity start push is the only
			// visible surface: its alert already carries the notification.
			// The created alert backs up devices that cannot receive a card:
			// activities disabled, no push-to-start token, a complete record
			// or a rejected start. While a start is still pending (claimed in
			// this invocation or awaiting retry) the alert stays held back so
			// a later delivery does not duplicate the notification.
			activityFallback := !state.Current.isTimer() || state.Current.End != nil || event.End != nil ||
				!device.acceptsActivity(state.Current.Kind) || device.PushToStartToken == "" || q.StartFailed
			if !q.CreatedSent && !attempted["created:"] && device.DeviceToken != "" && activityFallback {
				return delivery{channel: "created", message: alertNotification(device, *event)}
			}
		case event.Transition == "ended" && state.Current.Transition == "ended":
			// A live activity card ends the timer on its own; the ended alert
			// only covers devices without one: never started, invalidated,
			// dismissed or suppressed.
			if !event.Deleted && !state.Current.Deleted && !q.EndedSent && !attempted["ended:"] &&
				device.DeviceToken != "" && !q.hasLiveActivity() {
				return delivery{channel: "ended", message: alertNotification(device, *event)}
			}
		}
	}
	if q.Suppressed || !device.acceptsActivity(state.Current.Kind) {
		return delivery{}
	}
	for id, activity := range q.Activities {
		if attempted["activity:"+id] || activity.Token == "" || activity.Revision >= state.Revision {
			continue
		}
		action := "update"
		if state.Current.End != nil {
			action = "end"
		}
		return delivery{
			channel: "activity", activityID: id, revision: state.Revision, reportRevision: activity.ReportRevision,
			final:   state.Current.End != nil,
			message: activityNotification(device, state, activity.Token, action, now, "", ""),
		}
	}
	return delivery{}
}

// hasLiveActivity reports whether a Live Activity card still represents the
// event on the device: one that is running, or whose end update the relay
// already delivered. Dismissed and invalidated cards no longer count, so the
// ended alert falls back to them.
func (q deviceQueue) hasLiveActivity() bool {
	for _, target := range q.Activities {
		if target.Token != "" && !target.Terminal {
			return true
		}
	}
	return false
}

func (r *relay) finish(ctx context.Context, family, id, event string, claim delivery, outcome pushOutcome) error {
	now := r.now()
	return r.store.transact(ctx, func(tx rows) error {
		key := queueKey(family, event, id)
		var q deviceQueue
		ok, err := tx.load(key, now, &q)
		if err != nil || !ok || q.LeaseID != claim.lease {
			return err
		}
		q.LeaseID, q.LeaseUntil = "", time.Time{}
		switch claim.channel {
		case "start":
			if outcome != pushAccepted && outcome != pushUnknown {
				q.StartAttempted = false
				q.StartFailed = outcome == pushRejected
			}
		case "created":
			if outcome == pushRetry {
				q.CreatedSent = false
			}
		case "ended":
			if outcome == pushRetry {
				q.EndedSent = false
			}
		case "activity", "dismiss":
			target := q.Activities[claim.activityID]
			if target.Token == claim.message.token && target.ReportRevision == claim.reportRevision {
				switch outcome {
				case pushInvalidToken:
					target.Token = ""
					q.Activities[claim.activityID] = target
				case pushAccepted, pushRejected:
					if claim.channel == "dismiss" {
						target.Token, target.Terminal = "", true
					} else {
						target.Revision = claim.revision
						// A terminal end no longer needs a 24-hour index slot,
						// but the token is kept for a rotated-token catch-up.
						target.Final = claim.final
					}
					q.Activities[claim.activityID] = target
				}
			}
			if err := indexActivity(tx, family, id, event, q, now); err != nil {
				return err
			}
		}
		if outcome == pushInvalidToken && (claim.channel == "start" || claim.channel == "created" || claim.channel == "ended") {
			if err := invalidateDeviceToken(tx, family, id, claim, now); err != nil {
				return err
			}
		}
		return tx.save(key, now.Add(queueTTL), q)
	})
}

func indexActivity(tx rows, family, installID, eventID string, q deviceQueue, now time.Time) error {
	activeKey, finalKey := activityIndexKey(family, installID), activityFinalIndexKey(family, installID)
	active := make(map[string]time.Time)
	final := make(map[string]time.Time)
	if _, err := tx.load(activeKey, now, &active); err != nil {
		return err
	}
	if _, err := tx.load(finalKey, now, &final); err != nil {
		return err
	}
	for _, index := range []map[string]time.Time{active, final} {
		maps.DeleteFunc(index, func(_ string, expiry time.Time) bool { return !expiry.After(now) })
		delete(index, eventID)
	}
	hasActive, hasFinal := false, false
	for _, target := range q.Activities {
		if target.Token != "" {
			if target.Final {
				hasFinal = true
			} else {
				hasActive = true
			}
		}
	}
	if hasActive {
		// Finished cards keep a separate index for revocation cleanup, but
		// only pending cards consume the 32-slot active limit.
		if len(active) >= 32 {
			return errForbidden
		}
		active[eventID] = now.Add(queueTTL)
	}
	if hasFinal {
		final[eventID] = now.Add(queueTTL)
	}
	if err := saveActivityIndex(tx, activeKey, active, now); err != nil {
		return err
	}
	return saveActivityIndex(tx, finalKey, final, now)
}

func saveActivityIndex(tx rows, key string, index map[string]time.Time, now time.Time) error {
	if len(index) == 0 {
		return tx.remove(key)
	}
	return tx.save(key, now.Add(queueTTL), index)
}

// Every authorized event and registration checks the current roster. A revoked
// installation receives only an immediate, redacted end on its known tokens.
func (r *relay) cleanupFamily(ctx context.Context, env string, access shareAccess, registeringID string) error {
	type candidate struct {
		id         string
		registered bool
		generation string
		revision   uint64
	}
	var ids []candidate
	err := r.store.transact(ctx, func(tx rows) error {
		now := r.now()
		ids = nil
		var roster storedRoster
		found, err := tx.load("roster/"+env+"/"+access.Family, now, &roster)
		if err != nil || !found {
			return err
		}
		accepted := make(map[string]bool, len(roster.Participants))
		if !roster.FinalDeletion {
			for participant := range roster.Participants {
				accepted[participant] = true
			}
		}
		var members map[string]time.Time
		if _, err := tx.load(familyKey(access.Family), now, &members); err != nil {
			return err
		}
		for id, expiry := range members {
			if !expiry.After(now) {
				continue
			}
			var device registration
			found, err := tx.load(deviceKey(access.Family, id), now, &device)
			if err != nil {
				return err
			}
			if !found || !accepted[device.Participant] || id == registeringID {
				ids = append(ids, candidate{id: id, registered: found, generation: device.RegistrationID, revision: device.Revision})
			}
			if found && !accepted[device.Participant] &&
				(!device.Inactive || device.DeviceToken != "" || device.PushToStartToken != "") {
				device.DeviceToken, device.PushToStartToken = "", ""
				device.Inactive = true
				if err := tx.save(deviceKey(access.Family, id), expiry, device); err != nil {
					return err
				}
			}
		}
		return nil
	})
	if err != nil {
		return err
	}
	var group sync.WaitGroup
	failures := make(chan error, len(ids))
	for _, target := range ids {
		group.Add(1)
		go func() {
			defer group.Done()
			cleanupAccess := access
			cleanupAccess.RequireRevoked = target.id != registeringID
			cleanupAccess.CheckCleanupGeneration = true
			cleanupAccess.CleanupWasRegistered = target.registered
			cleanupAccess.CleanupRegistrationID = target.generation
			cleanupAccess.CleanupRevision = target.revision
			failures <- r.cleanupDevice(ctx, env, cleanupAccess, target.id, "", nil)
		}()
	}
	group.Wait()
	close(failures)
	for err := range failures {
		if err != nil {
			return err
		}
	}
	return nil
}

func (r *relay) cleanupDevice(ctx context.Context, env string, access shareAccess, id, diary string, fence *exactCleanupFence) error {
	now := r.now()
	index := make(map[string]time.Time)
	err := r.store.transact(ctx, func(tx rows) error {
		for _, key := range []string{activityIndexKey(access.Family, id), activityFinalIndexKey(access.Family, id)} {
			part := make(map[string]time.Time)
			if _, err := tx.load(key, now, &part); err != nil {
				return err
			}
			maps.Copy(index, part)
		}
		return nil
	})
	if err != nil {
		return err
	}
	var pending error
	for eventID, expiry := range index {
		if expiry.After(now) {
			pending = errors.Join(pending, r.deliver(ctx, env, access, id, eventID, nil, true, diary, fence))
		}
	}
	return pending
}

func invalidateDeviceToken(tx rows, family, id string, claim delivery, now time.Time) error {
	var members map[string]time.Time
	if _, err := tx.load(familyKey(family), now, &members); err != nil {
		return err
	}
	expires := members[id]
	if !expires.After(now) {
		return nil
	}
	key := deviceKey(family, id)
	var device registration
	ok, err := tx.load(key, now, &device)
	if err != nil || !ok {
		return err
	}
	if claim.channel == "start" && device.PushToStartToken == claim.message.token {
		device.PushToStartToken = ""
	} else if claim.channel != "start" && device.DeviceToken == claim.message.token {
		device.DeviceToken = ""
	} else {
		return nil
	}
	return tx.save(key, expires, device)
}
