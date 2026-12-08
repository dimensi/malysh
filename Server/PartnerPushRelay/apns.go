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
	env := environments[envName]
	provider := a.providers[envName]
	if provider == nil {
		return pushRetry
	}
	jwt, err := provider.jwt(time.Now())
	if err != nil {
		return pushRetry
	}
	payload, err := json.Marshal(push.payload)
	if err != nil {
		return pushRejected
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, env.apns+"/3/device/"+push.token, bytes.NewReader(payload))
	if err != nil {
		return pushRejected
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
	res, err := a.client.Do(req)
	if err != nil {
		return pushUnknown
	}
	defer res.Body.Close()
	if res.ProtoMajor != 2 {
		return pushUnknown
	}
	var rejection struct{ Reason string }
	_ = json.NewDecoder(io.LimitReader(res.Body, 4096)).Decode(&rejection)
	return apnsOutcome(res.StatusCode, rejection.Reason)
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
	body := "Новая запись в общем дневнике"
	if d.ShowDetails {
		body = detailedBody(e)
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
			"aps": map[string]any{
				"alert":           map[string]string{"title": "Малыш", "body": body},
				"sound":           "default",
				"mutable-content": 1,
			},
		},
	}
}

func detailedBody(e eventInput) string {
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

func activityNotification(d registration, state eventState, token, action string, now time.Time, startID string) notification {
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
	aps := map[string]any{"event": action, "timestamp": state.Timestamp, "content-state": content}
	if action == "end" {
		if e.Deleted {
			return dismissalNotification(state, token, now, true)
		}
		aps["dismissal-date"] = max(now.Unix()-1, time.UnixMilli(*e.End).Add(30*time.Second).Unix())
	} else {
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
		// The Live Activity itself is the timer's visible surface; the start
		// stays silent and the created alert covers only fallback devices.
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
