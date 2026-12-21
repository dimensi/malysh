package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

type pushOutcome int

const (
	pushAccepted pushOutcome = iota
	pushInvalidToken
	pushRejected
	pushRetry
	pushUnknown
)

type notification struct {
	token      string
	pushType   string
	collapse   string
	expiration int64
	payload    map[string]any
	deliveryID string
	observe    func(outcome pushOutcome, status int, reason string, latency time.Duration)
}

type pushSender interface {
	send(context.Context, string, notification) pushOutcome
}

type apns struct {
	client    *http.Client
	providers map[string]*providerToken
}

type providerToken struct {
	private *ecdsa.PrivateKey
	teamID  string
	keyID   string
	mutex   sync.Mutex
	token   string
	issued  time.Time
}

func newProvider(team, keyID, pemValue string) (*providerToken, error) {
	block, rest := pem.Decode([]byte(pemValue))
	if team == "" || keyID == "" || block == nil || block.Type != "PRIVATE KEY" || len(bytes.TrimSpace(rest)) != 0 {
		return nil, errors.New("invalid APNs provider configuration")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	key, ok := parsed.(*ecdsa.PrivateKey)
	if err != nil || !ok || key.Curve != elliptic.P256() {
		return nil, errors.New("invalid APNs provider key")
	}
	return &providerToken{private: key, teamID: team, keyID: keyID}, nil
}

func (p *providerToken) jwt(now time.Time) (string, error) {
	p.mutex.Lock()
	defer p.mutex.Unlock()
	if p.token != "" && now.Sub(p.issued) < 45*time.Minute && !now.Before(p.issued) {
		return p.token, nil
	}
	base64url := base64.RawURLEncoding
	header, _ := json.Marshal(map[string]string{"alg": "ES256", "kid": p.keyID})
	claims, _ := json.Marshal(map[string]any{"iss": p.teamID, "iat": now.Unix()})
	message := base64url.EncodeToString(header) + "." + base64url.EncodeToString(claims)
	hash := sha256.Sum256([]byte(message))
	r, s, err := ecdsa.Sign(rand.Reader, p.private, hash[:])
	if err != nil {
		return "", err
	}
	var signature [64]byte
	r.FillBytes(signature[:32])
	s.FillBytes(signature[32:])
	p.token = message + "." + base64url.EncodeToString(signature[:])
	p.issued = now
	return p.token, nil
}

func (a apns) send(ctx context.Context, envName string, push notification) pushOutcome {
	var start time.Time
	if push.observe != nil {
		start = time.Now()
	}
	record := func(outcome pushOutcome, status int, reason string) pushOutcome {
		if push.observe != nil {
			push.observe(outcome, status, reason, time.Since(start))
		}
		return outcome
	}
	env := environments[envName]
	provider := a.providers[envName]
	if provider == nil {
		return record(pushRetry, 0, "provider_unavailable")
	}
	jwt, err := provider.jwt(time.Now())
	if err != nil {
		return record(pushRetry, 0, "provider_jwt")
	}
	payload, err := json.Marshal(push.payload)
	if err != nil {
		return record(pushRejected, 0, "invalid_payload")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, env.apns+"/3/device/"+push.token, bytes.NewReader(payload))
	if err != nil {
		return record(pushRejected, 0, "invalid_request")
	}
	req.GetBody = nil
	topic := env.topic
	if push.pushType == "liveactivity" {
		topic += ".push-type.liveactivity"
	}
	req.Header.Set("Authorization", "bearer "+jwt)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("apns-topic", topic)
	req.Header.Set("apns-push-type", push.pushType)
	req.Header.Set("apns-priority", "10")
	req.Header.Set("apns-expiration", strconv.FormatInt(push.expiration, 10))
	if push.collapse != "" {
		req.Header.Set("apns-collapse-id", push.collapse)
	}
	if push.deliveryID != "" {
		req.Header.Set("apns-id", push.deliveryID)
	}
	res, err := a.client.Do(req)
	if err != nil {
		return record(pushUnknown, 0, "unknown")
	}
	defer res.Body.Close()
	if res.ProtoMajor != 2 {
		return record(pushUnknown, res.StatusCode, "invalid")
	}
	var rejection struct{ Reason string }
	decodeErr := json.NewDecoder(io.LimitReader(res.Body, 4096)).Decode(&rejection)
	outcome := apnsOutcome(res.StatusCode, rejection.Reason)
	if push.observe != nil && outcome != pushAccepted {
		return record(outcome, res.StatusCode, safeAPNsReason(rejection.Reason, decodeErr))
	}
	return record(outcome, res.StatusCode, "")
}

func apnsOutcome(status int, reason string) pushOutcome {
	switch {
	case status == http.StatusOK:
		return pushAccepted
	case status == http.StatusGone || reason == "BadDeviceToken" || reason == "Unregistered":
		return pushInvalidToken
	case status == http.StatusTooManyRequests || status >= 500 || status == http.StatusForbidden:
		return pushRetry
	default:
		return pushRejected
	}
}

func collapseKey(eventID, transition string) string {
	return "partner." + strings.ToUpper(eventID) + "." + transition
}

func alertNotification(d registration, e eventInput) notification {
	var alert any
	if d.LocalizedAlertsV1 {
		alert = localizedAlert(e, false)
	} else {
		body := detailedBody(e, e.ActorRole)
		alert = map[string]string{"title": "Малыш", "body": body}
	}
	aps := map[string]any{
		"alert":           alert,
		"sound":           "default",
		"mutable-content": 1,
	}
	// A recipient without an activity token cannot end its card remotely; the
	// background wake lets the app apply the pushed end and close the card.
	if e.Transition == "ended" {
		aps["content-available"] = 1
	}
	return notification{
		token:    d.DeviceToken,
		pushType: "alert",
		collapse: collapseKey(e.EventID, e.Transition),
		payload: map[string]any{
			"partnerEventKind":  e.Kind,
			"partnerEventID":    e.EventID,
			"partnerDiaryID":    d.DiaryID,
			"partnerTransition": e.Transition,
			"partnerEvent":      partnerEventPayload(d, e),
			"aps":               aps,
		},
	}
}

// partnerEventPayload carries the event fields the recipient needs to insert
// the record before CloudKit imports it. Keys without a value stay omitted,
// so the JSON shape is stable across old and new clients.
func partnerEventPayload(d registration, e eventInput) map[string]any {
	event := map[string]any{
		"eventID":    e.EventID,
		"diaryID":    d.DiaryID,
		"kind":       e.Kind,
		"start":      e.Start,
		"occurredAt": e.OccurredAt,
	}
	if e.End != nil {
		event["end"] = *e.End
	}
	if e.Side != "" {
		event["side"] = e.Side
	}
	if e.BottleType != "" {
		event["bottleType"] = e.BottleType
	}
	if e.VolumeML != 0 {
		event["volumeML"] = e.VolumeML
	}
	if e.DiaperType != "" {
		event["diaperType"] = e.DiaperType
	}
	if e.LeftSeconds != 0 {
		event["leftSeconds"] = e.LeftSeconds
	}
	if e.RightSeconds != 0 {
		event["rightSeconds"] = e.RightSeconds
	}
	if e.SideStartedAt != 0 {
		event["sideStartedAt"] = e.SideStartedAt
	}
	// A feed excluded from reminders must not anchor the recipient's interval
	// before its CloudKit import; every other event omits the key.
	if e.ExcludedFromReminders {
		event["excludedFromReminders"] = true
	}
	if e.ActorRole != "" {
		event["actorRole"] = e.ActorRole
	}
	if e.Deleted {
		event["deleted"] = true
	}
	return event
}

// localizedAlert builds the standard Localizable.strings lookup payload.
// Regular alerts use title-loc-key/loc-key at the alert dictionary level;
// ActivityKit uses its own alert.title/alert.body objects with loc-key.
func localizedAlert(e eventInput, activityKit bool) any {
	key, args := localizedBody(e)
	if activityKit {
		body := map[string]any{"loc-key": key}
		if len(args) > 0 {
			body["loc-args"] = args
		}
		return map[string]any{
			"title": map[string]any{"loc-key": "notification.partner.title"},
			"body":  body,
		}
	}
	alert := map[string]any{
		"title-loc-key": "notification.partner.title",
		"loc-key":       key,
	}
	if len(args) > 0 {
		alert["loc-args"] = args
	}
	return alert
}

// localizedBody selects the system-localized body key and its arguments. A bottle volume
// is language-independent, so it travels as loc-args. Timer duration is intentionally not
// sent: formatting it server-side would need the recipient's locale; local fallbacks format it.
func localizedBody(e eventInput) (string, []string) {
	if role := alertActorRole(e); role != "" {
		if e.Kind == "bottle" && e.VolumeML > 0 {
			return "notification.partner.local." + role + ".bottle.recordedWithVolume", []string{strconv.Itoa(e.VolumeML)}
		}
		return "notification.partner." + role + "." + kindKey(e.Kind) + "." + actionKey(e, false), nil
	}
	return "notification.partner.generic." + kindKey(e.Kind) + "." + actionKey(e, true), nil
}

func alertActorRole(e eventInput) string {
	switch e.ActorRole {
	case "mother", "father", "parent":
		return e.ActorRole
	default:
		return ""
	}
}

func kindKey(kind string) string {
	switch kind {
	case "sleep", "breast", "bottle", "diaper":
		return kind
	default:
		return "diaper"
	}
}

// actionKey classifies the event action. Actor-scoped alerts treat any end timestamp as
// ended; the generic fallback keeps its historical distinction for legacy clients.
func actionKey(e eventInput, generic bool) string {
	switch e.Kind {
	case "sleep", "breast":
		if e.Transition == "ended" || (!generic && e.End != nil) {
			return "ended"
		}
		if generic && e.End != nil {
			return "recorded"
		}
		return "started"
	case "bottle":
		return "recorded"
	default:
		return "changed"
	}
}

// detailedBody renders the visible alert text. A known actorRole matches the
// local notification copy in PartnerEventNotifier; an empty or unknown role
// keeps the generic, actor-less texts.
func detailedBody(e eventInput, actorRole string) string {
	name, feminine := "", false
	switch actorRole {
	case "mother":
		name, feminine = "Мама", true
	case "father":
		name = "Папа"
	case "parent":
		name = "Партнёр"
	default:
		return genericBody(e)
	}
	started, finished, recorded, changed := "начал", "завершил", "записал", "сменил"
	if feminine {
		started, finished, recorded, changed = "начала", "завершила", "записала", "сменила"
	}
	ended := e.Transition == "ended" || e.End != nil
	switch e.Kind {
	case "sleep":
		if ended {
			return name + " " + finished + " сон"
		}
		return name + " " + started + " сон"
	case "breast":
		if ended {
			return name + " " + finished + " кормление грудью"
		}
		return name + " " + started + " кормление грудью"
	case "bottle":
		return name + " " + recorded + " бутылочку"
	default:
		return name + " " + changed + " подгузник"
	}
}

func genericBody(e eventInput) string {
	switch e.Kind {
	case "sleep":
		if e.Transition == "ended" {
			return "Сон завершён"
		}
		if e.End != nil {
			return "Добавлена запись о сне"
		}
		return "Сон начался"
	case "breast":
		if e.Transition == "ended" {
			return "Кормление грудью завершено"
		}
		if e.End != nil {
			return "Добавлена запись о кормлении грудью"
		}
		return "Кормление грудью началось"
	case "bottle":
		return "Добавлена запись о кормлении из бутылочки"
	default:
		return "Добавлена запись о смене подгузника"
	}
}

func activityNotification(d registration, state eventState, token, action string, now time.Time, startID, actorRole string) notification {
	e := state.Current
	const dateEpoch = 978307200
	content := map[string]any{
		"kind":       e.Kind,
		"start":      float64(e.Start)/1000 - dateEpoch,
		"babyName":   "Общий дневник",
		"modifiedAt": float64(e.OccurredAt)/1000 - dateEpoch,
	}
	if e.End != nil {
		content["end"] = float64(*e.End)/1000 - dateEpoch
	}
	if e.Side != "" {
		content["side"] = e.Side
	}
	// The card mirrors the accumulated breast durations into the pending cache
	// until the CloudKit import replaces them with the canonical row.
	if e.Kind == "breast" {
		if e.LeftSeconds != 0 {
			content["leftSeconds"] = e.LeftSeconds
		}
		if e.RightSeconds != 0 {
			content["rightSeconds"] = e.RightSeconds
		}
		if e.SideStartedAt != 0 {
			content["sideStartedAt"] = float64(e.SideStartedAt)/1000 - dateEpoch
		}
	}
	aps := map[string]any{"event": action, "timestamp": state.Timestamp, "content-state": content}
	if action == "end" {
		if e.Deleted {
			return dismissalNotification(state, token, now, true)
		}
		aps["dismissal-date"] = max(now.Unix()-1, time.UnixMilli(*e.End).Add(30*time.Second).Unix())
	} else {
		// The card exists before the canonical CloudKit import reaches the partner
		// device; pending keeps the switch-side control disabled until then.
		content["pending"] = true
		aps["stale-date"] = now.Add(5 * time.Minute).Unix()
	}
	n := notification{
		token: token, pushType: "liveactivity",
		payload:    map[string]any{"aps": aps},
		expiration: now.Add(30 * time.Second).Unix(),
	}
	if action == "start" {
		aps["input-push-token"] = 1
		aps["attributes-type"] = "CareActivityAttributes"
		aps["attributes"] = map[string]any{"eventID": e.EventID, "babyID": d.DiaryID, "partnerPush": true, "relayStartID": startID}
		if d.LocalizedAlertsV1 {
			// The alert names the parent who created the timer; state.Current may already be
			// a later update by the other parent.
			alertEvent := e
			alertEvent.ActorRole = actorRole
			aps["alert"] = localizedAlert(alertEvent, true)
		} else {
			aps["alert"] = map[string]string{"title": "Малыш", "body": detailedBody(e, actorRole)}
		}
		n.collapse = collapseKey(e.EventID, "start")
		n.expiration = 0
	}
	return n
}

func dismissalNotification(state eventState, token string, now time.Time, deleted bool) notification {
	content := map[string]any{"kind": "sleep", "start": 0, "babyName": "", "removed": true}
	if deleted {
		content["deleted"] = true
	}
	return notification{
		token: token, pushType: "liveactivity", expiration: now.Add(5 * time.Minute).Unix(),
		payload: map[string]any{"aps": map[string]any{
			"event": "end", "timestamp": max(now.Unix(), state.Timestamp+1), "dismissal-date": now.Unix() - 1,
			"content-state": content,
		}},
	}
}
