package main

import (
	"context"
	"time"
)

type ackRequest struct {
	installationRequest
	AppVersion string     `json:"appVersion"`
	Acks       []ackInput `json:"acks"`
}

type ackInput struct {
	EventID    string  `json:"eventID"`
	DiaryID    string  `json:"diaryID"`
	Stage      string  `json:"stage"`
	Transition string  `json:"transition"`
	ObservedAt int64   `json:"observedAt"`
	DeliveryID *string `json:"deliveryID,omitempty"`
	ActivityID *string `json:"activityID,omitempty"`
	Reason     *string `json:"reason,omitempty"`
}

// Lifecycle ack close causes reported by the app; the set mirrors the client's
// PartnerPushAckReason allowlist. The codes carry no user data.
var ackReasons = map[string]bool{
	"finished": true, "removed": true, "external": true, "summary_expired": true,
	"diary_hidden": true, "remote_dismissed": true, "dismissed_before": true,
	"tombstone": true, "remote_ended": true, "event_missing": true,
	"ended_without_event": true, "mismatch": true, "duplicate": true,
	"system_ended": true, "cloud_disabled": true, "activities_disabled": true,
	"kind_disabled": true, "account_mismatch": true, "account_changed": true,
	"unspecified": true,
}

func (req ackRequest) valid(now time.Time) bool {
	if !req.installationRequest.valid() || !versionPattern.MatchString(req.AppVersion) || len(req.Acks) < 1 || len(req.Acks) > 16 {
		return false
	}
	const skew = 2 * time.Minute
	for _, a := range req.Acks {
		if !validUUID(a.EventID) || !validUUID(a.DiaryID) || a.DiaryID != req.Acks[0].DiaryID ||
			a.ObservedAt < now.Add(-24*time.Hour-skew).UnixMilli() || a.ObservedAt > now.Add(skew).UnixMilli() ||
			(a.DeliveryID != nil && !validUUID(*a.DeliveryID)) ||
			(a.ActivityID != nil && !validString(*a.ActivityID, 128)) ||
			(a.Reason != nil && (!ackReasons[*a.Reason] ||
				(a.Stage != "activity_ended" && a.Stage != "activity_dismissed"))) {
			return false
		}
		alert := a.Transition == "created" || a.Transition == "ended"
		switch a.Stage {
		case "nse", "app_background", "app_foreground":
			if !alert || a.DeliveryID == nil || a.ActivityID != nil {
				return false
			}
		case "activity_content":
			if !(alert || a.Transition == "updated") || a.DeliveryID == nil || a.ActivityID == nil {
				return false
			}
		case "activity_ended", "activity_dismissed":
			if a.Transition != "ended" || a.DeliveryID != nil || a.ActivityID == nil {
				return false
			}
		case "activity_stale":
			if a.Transition != "updated" || a.DeliveryID != nil || a.ActivityID == nil {
				return false
			}
		case "fallback_delivered":
			if !alert || a.DeliveryID != nil || a.ActivityID != nil {
				return false
			}
		default:
			return false
		}
	}
	return true
}

func (r *relay) ack(ctx context.Context, req ackRequest, auth credentials) error {
	now := r.now()
	diary := req.Acks[0].DiaryID
	err := r.store.transact(ctx, func(tx rows) error {
		var install installation
		found, err := tx.load(req.key(), now, &install)
		if err != nil {
			return err
		}
		if !found || install.Revoked || !install.matches(auth.hash) {
			return errUnauthorized
		}
		for family, id := range install.Families {
			if id != diary {
				continue
			}
			var device registration
			found, err := tx.load(deviceKey(family, req.InstallationID), now, &device)
			if err != nil {
				return err
			}
			if found && !device.Inactive && device.DiaryID == diary && device.Participant == install.Participant {
				units := len(req.Acks)
				if err := chargeUnits(tx, now, "acks/"+req.key(), 60, units); err != nil {
					return err
				}
				return chargeWindow(tx, now, "delivery-ack/second", time.Second, 16, units)
			}
		}
		return errForbidden
	})
	if err != nil {
		return err
	}

	batch := make([]deliveryRow, 0, len(req.Acks))
	seen := make(map[string]bool, len(req.Acks))
	for _, a := range req.Acks {
		row := deliveryRow{
			eventHash: deliveryHash(req.Environment, a.EventID), installationHash: deliveryHash(req.Environment, req.InstallationID),
			diaryHash: deliveryHash(req.Environment, diary), environment: req.Environment, route: "/v1/acks",
			stage: "client_ack", action: a.Stage, transition: a.Transition, outcome: "observed",
			serverAt: now.UnixMilli(), observedAt: a.ObservedAt, recipientVersion: req.AppVersion,
		}
		if a.DeliveryID != nil {
			row.deliveryID = *a.DeliveryID
		}
		if a.ActivityID != nil {
			row.activityHash = deliveryHash(req.Environment, *a.ActivityID)
		}
		if a.Reason != nil {
			row.reason = *a.Reason
		}
		row.rowID = digest(row.diaryHash, row.eventHash, row.action, row.transition, row.deliveryID, row.activityHash)
		if !seen[row.rowID] {
			batch = append(batch, row)
			seen[row.rowID] = true
		}
	}
	writeCtx, cancel := context.WithTimeout(ctx, 500*time.Millisecond)
	defer cancel()
	if err := r.deliveryLog.insertAcks(writeCtx, batch); err != nil {
		return errUnavailable
	}
	return nil
}
