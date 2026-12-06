package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"time"
)

type delivery struct {
	lease          string
	channel        string
	activityID     string
	revision       uint64
	reportRevision uint64
	message        notification
}

func (r *relay) deliver(ctx context.Context, env string, access shareAccess, installID, eventID string, event *eventInput) error {
	// Attempt each channel once per invocation. A transient failure on one
	// channel leaves it pending while the other channels can still deliver.
	attempted := make(map[string]bool)
	var pending error
	for range 6 {
		claim, err := r.claim(ctx, access, installID, eventID, event, attempted)
		if err != nil {
			return err
		}
		if claim.channel == "" {
			break
		}
		attempted[claim.channel+":"+claim.activityID] = true
		outcome := r.apns.send(ctx, env, claim.message)
		if err := r.finish(ctx, access.Family, installID, eventID, claim, outcome); err != nil {
			return err
		}
		if outcome == pushRetry || (outcome == pushUnknown && claim.channel == "activity") {
			pending = errUnavailable
		}
	}
	return pending
}

func (r *relay) claim(ctx context.Context, access shareAccess, installID, eventID string, event *eventInput, attempted map[string]bool) (delivery, error) {
	var claimed delivery
	var random [16]byte
	if _, err := rand.Read(random[:]); err != nil {
		return claimed, err
	}
	lease := hex.EncodeToString(random[:])
	now := r.now()
	err := r.store.transact(ctx, func(tx rows) error {
		claimed = delivery{}
		var device registration
		ok, err := tx.load(deviceKey(access.Family, installID), now, &device)
		if err != nil || !ok {
			return err
		}
		if !access.Accepted[device.Participant] {
			return nil
		}
		var state eventState
		ok, err = tx.load(eventKey(access.Family, eventID), now, &state)
		if err != nil || !ok {
			return err
		}
		if !device.accepts(state.Current.Kind) {
			return nil
		}
		qKey := queueKey(access.Family, eventID, installID)
		var q deviceQueue
		if _, err := tx.load(qKey, now, &q); err != nil {
			return err
		}
		// Check the lease even if the only applicable work is provisionally
		// marked as sent. The claimant may get an explicit retryable response.
		if q.LeaseUntil.After(now) {
			return errUnavailable
		}
		visible := event
		if device.Participant == access.Current {
			visible = nil
		}
		claimed = nextDelivery(device, state, q, access, visible, now, attempted)
		switch claimed.channel {
		case "":
			return nil
		case "start":
			q.StartAttempted = true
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

func nextDelivery(device registration, state eventState, q deviceQueue, access shareAccess, event *eventInput, now time.Time, attempted map[string]bool) delivery {
	if event != nil && event.fresh(now) {
		switch {
		case event.Transition == "created" && state.Current.Transition != "ended":
			if !q.CreatedSent && !attempted["created:"] && device.DeviceToken != "" {
				return delivery{channel: "created", message: alertNotification(device, *event)}
			}
			canStart := !q.StartAttempted && !q.StartFailed && !attempted["start:"] &&
				state.Current.isTimer() && state.Current.End == nil && event.End == nil &&
				device.ShowDetails && device.PushToStartToken != "" && access.Accepted[state.Actor]
			if canStart {
				return delivery{channel: "start", message: activityNotification(device, state, device.PushToStartToken, "start", now)}
			}
		case event.Transition == "ended" && state.Current.Transition == "ended":
			if !event.Deleted && !state.Current.Deleted && !q.EndedSent && !attempted["ended:"] && device.DeviceToken != "" {
				return delivery{channel: "ended", message: alertNotification(device, *event)}
			}
		}
	}
	if !device.ShowDetails || !access.Accepted[state.Actor] {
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
			message: activityNotification(device, state, activity.Token, action, now),
		}
	}
	return delivery{}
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
				q.StartFailed = outcome != pushRetry
			}
		case "created":
			if outcome == pushRetry {
				q.CreatedSent = false
			}
		case "ended":
			if outcome == pushRetry {
				q.EndedSent = false
			}
		case "activity":
			target := q.Activities[claim.activityID]
			if target.Token == claim.message.token && target.ReportRevision == claim.reportRevision {
				switch outcome {
				case pushInvalidToken:
					target.Token = ""
					q.Activities[claim.activityID] = target
				case pushAccepted, pushRejected:
					target.Revision = claim.revision
					q.Activities[claim.activityID] = target
				}
			}
		}
		if outcome == pushInvalidToken && claim.channel != "activity" {
			if err := invalidateDeviceToken(tx, family, id, claim, now); err != nil {
				return err
			}
		}
		return tx.save(key, now.Add(queueTTL), q)
	})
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
