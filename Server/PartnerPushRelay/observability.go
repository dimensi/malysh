package main

import (
	"context"
	"errors"
	"regexp"
	"sync"
	"time"

	"github.com/google/uuid"
)

const (
	appVersionHeader            = "X-Malysh-App-Version"
	deliveryTTL                 = 48 * time.Hour
	deliveryTimeout             = 250 * time.Millisecond
	deliveryBatchMax            = 40
	serverDeliveryPerSecond     = 40
	unverifiedDeliveryPerMinute = 30
)

var versionPattern = regexp.MustCompile(`^[0-9]{1,10}(\.[0-9]{1,10}){0,2}$`)

type deliveryRow struct {
	eventHash, installationHash, rowID, diaryHash, mutationHash, activityHash string
	environment, route, stage, outcome, reason, transition, pushType, action  string
	deliveryID, senderVersion, recipientVersion                               string
	kind                                                                      string
	serverAt, observedAt, latencyMS, status                                   int64
}

type deliveryWriter interface {
	writeDelivery(context.Context, []deliveryRow) error
	insertAcks(context.Context, []deliveryRow) error
}

type deliveryBatch struct {
	mu       sync.Mutex
	rows     []deliveryRow
	base     deliveryRow // only changed before entering delivery fan-out
	verified bool
}

type deliveryBatchKey struct{}

func observation(ctx context.Context) *deliveryBatch {
	batch, _ := ctx.Value(deliveryBatchKey{}).(*deliveryBatch)
	return batch
}

func deliveryHash(env, key string) string {
	if key == "" {
		return ""
	}
	return digest(env, key)
}

func (b *deliveryBatch) add(row deliveryRow, at time.Time) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if len(b.rows) == deliveryBatchMax {
		return
	}
	id, err := uuid.NewRandom()
	if err != nil {
		return
	}
	row.serverAt = at.UnixMilli()
	row.rowID = id.String()
	b.rows = append(b.rows, row)
}

func (b *deliveryBatch) requestStage(stage, outcome, reason string, at time.Time) {
	row := b.base
	row.stage, row.outcome, row.reason = stage, outcome, reason
	b.add(row, at)
}

func (r *relay) observeRequest(ctx context.Context, path string, auth credentials,
	req signedRequest, event, mutation, transition, activity, kind string, run func(context.Context) error) error {
	if r.deliveryLog == nil {
		return run(ctx)
	}
	// Hash the validated claims before authorization so denials are searchable.
	// The authorized/registered outcomes, not these keys, establish identity.
	b := &deliveryBatch{base: deliveryRow{
		environment: req.Environment, route: path,
		installationHash: deliveryHash(req.Environment, req.InstallationID),
		diaryHash:        deliveryHash(req.Environment, req.Diary.ID),
		eventHash:        deliveryHash(req.Environment, event), mutationHash: deliveryHash(req.Environment, mutation),
		activityHash: deliveryHash(req.Environment, activity), transition: transition, senderVersion: auth.appVersion, kind: kind,
	}}
	ctx = context.WithValue(ctx, deliveryBatchKey{}, b)
	b.requestStage("received", "ok", "", auth.started)
	err := run(ctx)
	r.flushDelivery(ctx, b)
	return err
}

func (r *relay) flushDelivery(ctx context.Context, b *deliveryBatch) {
	if len(b.rows) == 0 {
		return
	}
	writeCtx, cancel := context.WithTimeout(ctx, deliveryTimeout)
	defer cancel()
	now := r.now().UTC()
	// Charge shared windows atomically so a skipped batch spends neither quota.
	if err := r.store.transact(writeCtx, func(tx rows) error {
		if !b.verified {
			if err := charge(tx, now, "delivery-observation/unverified", unverifiedDeliveryPerMinute); err != nil {
				return err
			}
		}
		return chargeWindow(tx, now, "delivery-observation/second", time.Second, serverDeliveryPerSecond, len(b.rows))
	}); err != nil {
		return
	}
	if !b.verified {
		minute := now.Format("200601021504")
		for i := range b.rows {
			row := &b.rows[i]
			row.rowID = digest("unverified", minute, row.route, row.diaryHash, row.stage, row.action, row.outcome, row.reason)
		}
	}
	_ = r.deliveryLog.writeDelivery(writeCtx, b.rows)
}

func verifyObservation(ctx context.Context) {
	if b := observation(ctx); b != nil {
		b.verified = true
	}
}

func (r *relay) observeAuth(ctx context.Context, scope string, err error) {
	if b := observation(ctx); b != nil {
		row := b.base
		row.stage, row.action = "authorized", scope
		row.outcome, row.reason = deliveryResult(err)
		b.add(row, r.now())
	}
}

func (r *relay) observeResult(ctx context.Context, stage string, err error) {
	if b := observation(ctx); b != nil {
		outcome, reason := deliveryResult(err)
		b.requestStage(stage, outcome, reason, r.now())
	}
}

func deliveryResult(err error) (outcome, reason string) {
	switch {
	case err == nil:
		return "ok", ""
	case errors.Is(err, errUnauthorized):
		return "denied", "installation"
	case errors.Is(err, errForbidden):
		return "denied", "forbidden"
	case errors.Is(err, errThrottled):
		return "denied", "rate_limit"
	case errors.Is(err, errInvalid):
		return "denied", "invalid"
	default:
		return "failed", "unavailable"
	}
}

func (r *relay) observeRecipientSkip(ctx context.Context, id, reason string) {
	if b := observation(ctx); b != nil {
		row := b.base
		row.installationHash = deliveryHash(row.environment, id)
		row.diaryHash = "" // expired index entry; recipient's local diary is unknown
		row.stage, row.outcome, row.reason = "skip", "skipped", reason
		b.add(row, r.now())
	}
}

func recipientObservation(b *deliveryBatch, env, installID, eventID string, claim delivery) deliveryRow {
	row := b.base
	row.environment = env
	row.installationHash = deliveryHash(env, installID)
	row.eventHash = deliveryHash(env, eventID)
	row.diaryHash = deliveryHash(env, claim.diary)
	row.mutationHash = deliveryHash(env, claim.mutation)
	row.activityHash = deliveryHash(env, claim.activityID)
	row.transition, row.recipientVersion = claim.transition, claim.version
	row.kind = claim.kind
	return row
}

func (r *relay) observeClaim(b *deliveryBatch, env, installID, eventID string, claim delivery, event *eventInput, reason string) {
	row := recipientObservation(b, env, installID, eventID, claim)
	if event != nil && reason != "end_without_activity_token" {
		row.transition, row.mutationHash = event.Transition, deliveryHash(env, event.MutationID)
		row.kind = event.Kind
	}
	row.stage, row.outcome, row.reason = "skip", "skipped", reason
	b.add(row, r.now())
}

func (r *relay) prepareObservedPush(b *deliveryBatch, env, installID, eventID string, claim *delivery, cleanup bool) {
	id, err := uuid.NewRandom()
	if err != nil {
		return
	}
	row := recipientObservation(b, env, installID, eventID, *claim)
	message := &claim.message
	row.deliveryID = id.String()
	row.pushType = message.pushType
	message.deliveryID = row.deliveryID
	if message.pushType == "alert" {
		row.action = "alert"
		message.payload["partnerDeliveryID"] = row.deliveryID
	} else {
		aps := message.payload["aps"].(map[string]any)
		row.action = aps["event"].(string)
		switch row.action {
		case "start":
			row.transition = "created"
		case "update":
			row.transition = "updated"
		case "end":
			row.transition = "ended"
		}
		content := aps["content-state"].(map[string]any)
		content["relayDeliveryID"], content["relayTransition"] = row.deliveryID, row.transition
		if content["removed"] == true {
			row.kind = ""
		}
	}
	if cleanup || claim.channel == "dismiss" {
		row.route, row.mutationHash, row.kind = "cleanup", "", ""
	}
	claimed := row
	claimed.stage, claimed.outcome = "claimed", "ok"
	b.add(claimed, r.now())
	message.observe = func(outcome pushOutcome, status int, reason string, latency time.Duration) {
		result := row
		result.stage, result.reason = "apns", reason
		result.status, result.latencyMS = int64(status), latency.Milliseconds()
		result.outcome = [...]string{"accepted", "invalid_token", "rejected", "retry", "unknown"}[outcome]
		b.add(result, r.now())
	}
}

func safeAPNsReason(reason string, err error) string {
	if err != nil {
		return "invalid"
	}
	switch reason {
	case "BadCollapseId", "BadDeviceToken", "BadExpirationDate", "BadMessageId",
		"BadPriority", "BadTopic", "DeviceTokenNotForTopic", "DuplicateHeaders", "IdleTimeout",
		"InvalidPushType", "MissingDeviceToken", "MissingTopic", "PayloadEmpty", "TopicDisallowed",
		"BadCertificate", "BadCertificateEnvironment", "ExpiredProviderToken", "Forbidden",
		"InvalidProviderToken", "MissingProviderToken", "BadPath", "MethodNotAllowed", "Unregistered",
		"PayloadTooLarge", "TooManyProviderTokenUpdates", "TooManyRequests", "InternalServerError",
		"ServiceUnavailable", "Shutdown", "ExpiredToken", "InvalidProviderTokenSigningKey",
		"UnrelatedKeyIdInToken", "BadEnvironmentKeyIdInToken":
		return reason
	case "":
		return "invalid"
	default:
		return "unknown"
	}
}
