package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"math/big"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestAPNSOutcomeClassification(t *testing.T) {
	cases := []struct {
		status int
		reason string
		want   pushOutcome
	}{
		{http.StatusOK, "", pushAccepted},
		{http.StatusGone, "", pushInvalidToken},
		{http.StatusGone, "ExpiredToken", pushInvalidToken},
		{http.StatusAccepted, "", pushRejected},
		{http.StatusBadRequest, "BadDeviceToken", pushInvalidToken},
		{http.StatusBadRequest, "Unregistered", pushInvalidToken},
		{http.StatusBadRequest, "BadTopic", pushRejected},
		{http.StatusForbidden, "", pushRetry},
		{http.StatusTooManyRequests, "", pushRetry},
		{http.StatusServiceUnavailable, "", pushRetry},
	}
	for _, tc := range cases {
		if got := apnsOutcome(tc.status, tc.reason); got != tc.want {
			t.Errorf("APNs %d %q = %d, want %d", tc.status, tc.reason, got, tc.want)
		}
	}
}

func TestAPNSProviderOverHTTP2(t *testing.T) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	der, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	provider, err := newProvider("TESTTEAM", "TESTKEY", string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})))
	if err != nil {
		t.Fatal(err)
	}
	type capture struct {
		authorization string
		topic         string
		pushType      string
		collapse      string
		expiration    string
		deliveryID    string
		payload       map[string]any
		http2         bool
	}
	seen := make(chan capture, 1)
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		var payload map[string]any
		_ = json.NewDecoder(req.Body).Decode(&payload)
		seen <- capture{
			authorization: req.Header.Get("Authorization"),
			topic:         req.Header.Get("apns-topic"),
			pushType:      req.Header.Get("apns-push-type"),
			collapse:      req.Header.Get("apns-collapse-id"),
			expiration:    req.Header.Get("apns-expiration"),
			deliveryID:    req.Header.Get("apns-id"),
			payload:       payload,
			http2:         req.ProtoMajor == 2,
		}
		w.WriteHeader(http.StatusGone)
		_, _ = w.Write([]byte(`{"reason":"ExpiredToken"}`))
	}))
	server.EnableHTTP2 = true
	server.StartTLS()
	defer server.Close()
	client := server.Client()
	client.Transport = rewriteTransport(t, server.URL, client.Transport, func(req *http.Request) {
		if req.URL.Host != "api.sandbox.push.apple.com" || req.URL.Path != "/3/device/"+strings.Repeat("ab", 32) {
			t.Errorf("wrong APNs destination: %s", req.URL.Host)
		}
	})
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	sender := apns{client: client, providers: map[string]*providerToken{"sandbox": provider}}
	push := notification{
		token: strings.Repeat("ab", 32), pushType: "liveactivity", collapse: "partner.test.created",
		payload: map[string]any{"aps": map[string]any{"event": "start", "content-state": map[string]any{}}},
	}
	batch := &deliveryBatch{}
	claim := delivery{message: push, channel: "start", diary: guestDiary, version: "1.2"}
	r := relay{now: time.Now}
	r.prepareObservedPush(batch, "sandbox", guestID, eventID, &claim, false)
	if result := sender.send(context.Background(), "sandbox", claim.message); result != pushInvalidToken {
		t.Fatalf("HTTP 410 should invalidate the attempted token, got %d", result)
	}
	request := <-seen
	if !request.http2 || request.topic != "dev.dimensi.malysh.dev.push-type.liveactivity" ||
		request.pushType != "liveactivity" || request.collapse != push.collapse || request.expiration != "0" {
		t.Fatalf("APNs headers or protocol do not match the sandbox Live Activity")
	}
	content := request.payload["aps"].(map[string]any)["content-state"].(map[string]any)
	if !validUUID(request.deliveryID) || content["relayDeliveryID"] != request.deliveryID || content["relayTransition"] != "created" {
		t.Fatal("APNs correlator missing from HTTP/2 header or content-state")
	}
	if len(batch.rows) != 2 {
		t.Fatalf("recorded %d rows, want claim and APNs result", len(batch.rows))
	}
	if result := batch.rows[1]; result.stage != "apns" || result.pushType != "liveactivity" || result.action != "start" ||
		result.reason != "ExpiredToken" || result.outcome != "invalid_token" || result.status != 410 ||
		result.deliveryID != request.deliveryID || result.recipientVersion != "1.2" {
		t.Fatalf("wrong APNs result: %+v", result)
	}
	if got := safeAPNsReason("raw secret injected by response", nil); got != "unknown" {
		t.Fatalf("unknown APNs reason escaped allowlist: %q", got)
	}
	if result := (apns{}).send(context.Background(), "sandbox", claim.message); result != pushRetry {
		t.Fatalf("missing provider must still retry, got %d", result)
	}
	if got := batch.rows[2]; got.stage != "apns" || got.status != 0 || got.outcome != "retry" || got.reason != "provider_unavailable" {
		t.Fatalf("missing provider was not recorded: %+v", got)
	}
	jwt, ok := strings.CutPrefix(request.authorization, "bearer ")
	parts := strings.Split(jwt, ".")
	if !ok || len(parts) != 3 {
		t.Fatal("missing JWT bearer")
	}
	decoder := base64.RawURLEncoding
	header, err := decoder.DecodeString(parts[0])
	var values map[string]string
	if err != nil || json.Unmarshal(header, &values) != nil || values["alg"] != "ES256" || values["kid"] != "TESTKEY" {
		t.Fatal("invalid JWT header")
	}
	signature, err := decoder.DecodeString(parts[2])
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if err != nil || len(signature) != 64 || !ecdsa.Verify(&key.PublicKey, digest[:],
		new(big.Int).SetBytes(signature[:32]), new(big.Int).SetBytes(signature[32:])) {
		t.Fatal("invalid ES256 provider signature")
	}
}
