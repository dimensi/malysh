package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
	"time"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }

func rewriteTransport(t *testing.T, local string, rt http.RoundTripper, inspect func(*http.Request)) http.RoundTripper {
	t.Helper()
	target, err := url.Parse(local)
	if err != nil {
		t.Fatal(err)
	}
	return roundTripFunc(func(req *http.Request) (*http.Response, error) {
		inspect(req)
		req = req.Clone(req.Context())
		req.URL.Scheme, req.URL.Host = target.Scheme, target.Host
		return rt.RoundTrip(req)
	})
}

func participant(name, role, permission, status string) ckParticipant {
	p := ckParticipant{Type: role, Permission: permission, Status: status}
	p.Identity.RecordName = name
	return p
}

func TestCloudKitOneLookupAndPrivateRoster(t *testing.T) {
	owner := participant("_owner", "OWNER", "READ_WRITE", "ACCEPTED")
	guest := participant("_guest", "PRIVATE_USER", "READ_WRITE", "ACCEPTED")
	removed := participant("_removed", "USER", "READ_ONLY", "REMOVED")
	public := participant("_public", "PUBLIC_USER", "READ_ONLY", "ACCEPTED")
	record := ckShare{
		Name: "share", Type: "cloudKit.share", Permission: "NONE",
		Owner: owner, Current: guest, Zone: &ckZone{Name: "zone", Owner: "_owner"},
		Participants: []ckParticipant{owner, guest, removed, public},
	}
	calls := make(chan struct{}, 16)
	lookups := make(chan map[string]json.RawMessage, 16)
	next := make(chan ckShare, 16)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		calls <- struct{}{}
		body := map[string]json.RawMessage{}
		_ = json.NewDecoder(req.Body).Decode(&body)
		lookups <- body
		switch req.URL.Query().Get("ckWebAuthToken") {
		case "redirect":
			http.Redirect(w, req, "/unexpected", http.StatusTemporaryRedirect)
			return
		case "unauthorized":
			w.WriteHeader(http.StatusUnauthorized)
			return
		case "misdirected":
			w.WriteHeader(http.StatusMisdirectedRequest)
			return
		case "access-denied":
			w.WriteHeader(http.StatusForbidden)
			return
		}
		select {
		case record := <-next:
			_ = json.NewEncoder(w).Encode(map[string]any{"records": []ckShare{record}})
		default:
			http.Error(w, "unexpected lookup", http.StatusBadRequest)
		}
	}))
	defer server.Close()
	client := externalClient(time.Second)
	client.Transport = rewriteTransport(t, server.URL, client.Transport, func(req *http.Request) {
		if req.URL.Host != "api.apple-cloudkit.com" || req.Method != http.MethodPost ||
			req.URL.Path != "/database/1/iCloud.dev.dimensi.malysh.dev/development/shared/records/lookup" ||
			req.URL.Query().Get("ckAPIToken") != "public-token" {
			t.Errorf("unexpected CloudKit request: %s %s", req.Method, req.URL.Path)
		}
	})
	ck := cloudKit{client: client, apiTokens: map[string]string{"sandbox": "public-token"}}
	input := requestFor(false)
	next <- record
	access, err := ck.verify(context.Background(), input)
	if err != nil {
		t.Fatal(err)
	}
	if access.Current != digest("sandbox", "_guest") || !access.Accepted[digest("sandbox", "_owner")] ||
		access.Accepted[digest("sandbox", "_removed")] || access.Accepted[digest("sandbox", "_public")] {
		t.Fatal("roster includes unaccepted or public users, or omits the verified users")
	}
	request := <-lookups
	if string(request["desiredKeys"]) != "[]" || string(request["zoneID"]) != `{"zoneName":"zone","ownerRecordName":"_owner"}` {
		t.Fatal("CloudKit request included unneeded fields or targeted the wrong zone")
	}
	for name, modify := range map[string]func(*ckShare){
		"public share":              func(s *ckShare) { s.Permission = "READ_ONLY" },
		"missing participant proof": func(s *ckShare) { s.Current = ckParticipant{} },
		"invalid roster":            func(s *ckShare) { s.Participants = nil },
		"wrong owner":               func(s *ckShare) { s.Owner = guest },
		"wrong share":               func(s *ckShare) { s.Name = "another-share" },
	} {
		t.Run(name, func(t *testing.T) {
			changed := record
			modify(&changed)
			next <- changed
			if _, err := ck.verify(context.Background(), input); err != errForbidden {
				t.Fatalf("wanted access denied, got %v", err)
			}
		})
	}
	count := len(calls)
	input.WebAuthToken = "redirect"
	if _, err := ck.verify(context.Background(), input); err != errForbidden || len(calls) != count+1 {
		t.Fatal("one-use CloudKit auth request was redirected or accepted")
	}
	for token, expected := range map[string]error{"unauthorized": errUnavailable, "misdirected": errUnavailable, "access-denied": errForbidden} {
		input.WebAuthToken = token
		if _, err := ck.verify(context.Background(), input); err != expected {
			t.Fatalf("unexpected CloudKit verification status for %s: %v", token, err)
		}
	}
}

func TestCloudKitAuthenticationCodesCanRetry(t *testing.T) {
	for _, code := range []string{"AUTHENTICATION_FAILED", "AUTHENTICATION_REQUIRED"} {
		if cloudKitError(code) != errUnavailable {
			t.Fatalf("expired Apple web token %s should allow a fresh token", code)
		}
	}
	if cloudKitError("ACCESS_DENIED") != errForbidden {
		t.Fatal("Apple permission denial must stay terminal")
	}
}
