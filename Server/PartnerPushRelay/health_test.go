package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
)

const (
	stubHealthDiaryID = "10000000-0000-0000-0000-000000000001"
	stubHealthShare   = "health-stub-share"
	stubHealthZone    = "health-stub-zone"
	stubHealthOwner   = "_health_stub_owner"
	stubHealthWriter  = "_health_stub_writer"
	stubHealthReader  = "_health_stub_reader"
)

type healthMemoryRepository struct {
	mu       sync.Mutex
	rows     map[string]healthSnapshot
	history  map[string][]healthSnapshot
	conflict bool
	fail     string
}

func (r *healthMemoryRepository) Load(_ context.Context, family string) (healthSnapshot, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.fail == "load" {
		return healthSnapshot{}, errUnavailable
	}
	return r.rows[family], nil
}

func (r *healthMemoryRepository) Changes(_ context.Context, family string, after, head int64) ([]healthSnapshot, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.fail == "changes" {
		return nil, errUnavailable
	}
	var page []healthSnapshot
	size := 0
	for _, change := range r.history[family] {
		if change.Version <= after || change.Version > head {
			continue
		}
		if len(page) == healthPageRows || (len(page) > 0 && size+len(change.Blob) > healthPageBytes) {
			break
		}
		size += len(change.Blob)
		page = append(page, change)
	}
	return page, nil
}

func (r *healthMemoryRepository) CAS(_ context.Context, family string, expected int64, next healthSnapshot) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.fail == "cas" {
		return errUnavailable
	}
	if r.conflict || r.rows[family].Version != expected {
		return errHealthConflict
	}
	if next.Reset || next.Capability == "" {
		delete(r.history, family)
	}
	if next.Capability != "" {
		r.history[family] = append(r.history[family], next)
	}
	r.rows[family] = healthSnapshot{Version: next.Version, Capability: next.Capability}
	return nil
}

type healthVerifierFunc func(context.Context, signedRequest) (shareAccess, error)

func (f healthVerifierFunc) verify(ctx context.Context, req signedRequest) (shareAccess, error) {
	return f(ctx, req)
}

func verifyHealthStub(_ context.Context, req signedRequest) (shareAccess, error) {
	if req.Environment != "sandbox" || req.Diary.ID != stubHealthDiaryID ||
		req.Diary.ShareRecordName != stubHealthShare || req.Diary.ZoneName != stubHealthZone ||
		req.Diary.OwnerRecordName != stubHealthOwner {
		return shareAccess{}, errForbidden
	}
	account, ok := map[string]string{
		"health-stub-owner-token":  stubHealthOwner,
		"health-stub-writer-token": stubHealthWriter,
		"health-stub-reader-token": stubHealthReader,
	}[req.WebAuthToken]
	if !ok || *req.Diary.IsOwner != (account == stubHealthOwner) {
		return shareAccess{}, errForbidden
	}
	return shareAccess{
		Family:   digest(req.Environment, stubHealthOwner, stubHealthZone, stubHealthShare),
		Current:  digest(req.Environment, account),
		Accepted: map[string]bool{digest(req.Environment, account): true},
		CanWrite: account == stubHealthWriter,
	}, nil
}

func newStubHealthHandler() (healthHandler, *healthMemoryRepository) {
	repo := &healthMemoryRepository{
		rows: make(map[string]healthSnapshot), history: make(map[string][]healthSnapshot),
	}
	return healthHandler{
		environment: "sandbox", apiToken: "health-stub-api-token",
		ck: healthVerifierFunc(verifyHealthStub),
		open: func(context.Context) (healthRepository, func(), error) {
			return repo, func() {}, nil
		},
	}, repo
}

func TestHealthSnapshotLifecycle(t *testing.T) {
	handler, repo := newStubHealthHandler()
	verifications, opens, closes := 0, 0, 0
	handler.ck = healthVerifierFunc(func(ctx context.Context, req signedRequest) (shareAccess, error) {
		verifications++
		if req.WebAuthToken == "unavailable" {
			return shareAccess{}, errUnavailable
		}
		return verifyHealthStub(ctx, req)
	})
	handler.open = func(context.Context) (healthRepository, func(), error) {
		if repo.fail == "open" {
			return nil, nil, errUnavailable
		}
		opens++
		return repo, func() { closes++ }, nil
	}
	capA, capB := strings.Repeat("a", 64), strings.Repeat("b", 64)
	blob := "AAEC"
	check := func(action, account, role, capability string, version int64, content, rotation *string, status int, result, code string) {
		t.Helper()
		owner := role == "owner"
		input := healthRequest{
			Environment: "sandbox", Account: account, WebAuthToken: "health-stub-" + role + "-token",
			Diary:  diaryRef{stubHealthDiaryID, stubHealthShare, stubHealthZone, stubHealthOwner, &owner},
			Action: action, Version: &version, Capability: capability, Blob: content, NewCapability: rotation,
		}
		if role == "offline" {
			input.WebAuthToken = "unavailable"
		}
		data, err := json.Marshal(input)
		if err != nil {
			t.Fatal(err)
		}
		w := httptest.NewRecorder()
		before := verifications
		handler.ServeHTTP(w, httptest.NewRequest(http.MethodPost, "/v1/health", bytes.NewReader(data)))
		if got := w.Header().Get("X-Health-Error"); w.Code != status || strings.TrimSpace(w.Body.String()) != result ||
			got != code || verifications != before+1 || opens != closes {
			t.Fatalf("%s by %s v%d: status %d body %q error code %q (want %q) verify calls %d opens/closes %d/%d",
				action, account, version, w.Code, w.Body.String(), got, code, verifications-before, opens, closes)
		}
	}
	check("pull", stubHealthOwner, "owner", capA, 0, nil, nil, 404, `{"version":0}`, "")
	check("compact", stubHealthOwner, "owner", capA, 0, &blob, nil, 404, `{"version":0}`, "")
	check("push", stubHealthWriter, "writer", capA, 0, &blob, nil, 403, "", "permission")
	check("push", stubHealthOwner, "owner", capA, 0, &blob, nil, 200, `{"version":1}`, "")
	check("pull", stubHealthReader, "reader", capA, 0, nil, nil, 200, `{"version":1,"changes":[{"version":1,"blob":"AAEC","reset":true}],"more":false}`, "")
	check("pull", stubHealthReader, "reader", capA, 1, nil, nil, 200, `{"version":1,"changes":[],"more":false}`, "")
	check("pull", stubHealthReader, "reader", capA, 2, nil, nil, 409, "", "")
	check("pull", stubHealthReader, "reader", capB, 1, nil, nil, 403, "", "code")
	check("push", stubHealthReader, "reader", capA, 1, &blob, nil, 403, "", "permission")
	check("push", stubHealthWriter, "writer", capA, 0, &blob, nil, 409, "", "")
	check("push", stubHealthWriter, "writer", capA, 1, &blob, &capB, 403, "", "permission")
	check("erase", stubHealthWriter, "writer", capA, 1, nil, nil, 403, "", "permission")
	repo.conflict = true
	check("push", stubHealthWriter, "writer", capA, 1, &blob, nil, 409, "", "")
	repo.conflict = false
	check("push", stubHealthWriter, "writer", capA, 1, &blob, nil, 200, `{"version":2}`, "")
	check("pull", stubHealthWriter, "writer", capA, 1, nil, nil, 200, `{"version":2,"changes":[{"version":2,"blob":"AAEC","reset":false}],"more":false}`, "")
	check("push", stubHealthOwner, "owner", capA, 2, &blob, &capB, 200, `{"version":3}`, "")
	check("pull", stubHealthOwner, "owner", capA, 3, nil, nil, 403, "", "code")
	check("pull", stubHealthReader, "reader", capB, 0, nil, nil, 200, `{"version":3,"changes":[{"version":3,"blob":"AAEC","reset":true}],"more":false}`, "")
	check("compact", stubHealthWriter, "writer", capB, 3, &blob, nil, 403, "", "permission")
	check("compact", stubHealthOwner, "owner", capB, 2, &blob, nil, 409, "", "")
	check("compact", stubHealthOwner, "owner", capB, 3, &blob, nil, 200, `{"version":4}`, "")
	check("pull", stubHealthReader, "reader", capB, 0, nil, nil, 200, `{"version":4,"changes":[{"version":4,"blob":"AAEC","reset":true}],"more":false}`, "")
	check("erase", stubHealthOwner, "owner", capB, 4, nil, nil, 200, `{"version":5}`, "")
	check("pull", stubHealthWriter, "writer", capB, 4, nil, nil, 404, `{"version":5}`, "")
	check("push", stubHealthOwner, "owner", capA, 0, &blob, nil, 409, "", "")
	check("push", stubHealthOwner, "owner", capA, 5, &blob, nil, 409, "", "")
	check("compact", stubHealthWriter, "writer", capA, 5, &blob, nil, 403, "", "permission")
	check("compact", stubHealthOwner, "owner", capA, 4, &blob, nil, 409, "", "")
	check("compact", stubHealthOwner, "owner", capA, 5, &blob, nil, 200, `{"version":6}`, "")
	check("pull", stubHealthReader, "reader", capA, 5, nil, nil, 200, `{"version":6,"changes":[{"version":6,"blob":"AAEC","reset":true}],"more":false}`, "")
	before := opens
	check("pull", stubHealthOwner, "writer", capA, 5, nil, nil, 403, "", "membership")
	check("pull", stubHealthReader, "revoked", capA, 5, nil, nil, 403, "", "share_denied")
	check("pull", stubHealthReader, "offline", capA, 5, nil, nil, 503, "", "share_unavailable")
	if opens != before {
		t.Fatal("repository opened without a verified identity")
	}
	for _, operation := range []string{"open", "load", "changes"} {
		repo.fail = operation
		check("pull", stubHealthReader, "reader", capA, 5, nil, nil, 503, "", "storage")
	}
	repo.fail = "cas"
	check("push", stubHealthWriter, "writer", capA, 6, &blob, nil, 503, "", "storage")
}

func TestHealthConcurrentEditsAndPagination(t *testing.T) {
	handler, _ := newStubHealthHandler()
	capability := strings.Repeat("a", 64)
	first := base64.StdEncoding.EncodeToString(make([]byte, healthBlobLimit))
	patch := "AAEC"
	send := func(action string, version int64, blob *string) *httptest.ResponseRecorder {
		owner := true
		data, _ := json.Marshal(healthRequest{
			Environment: "sandbox", Account: stubHealthOwner, WebAuthToken: "health-stub-owner-token",
			Diary:  diaryRef{stubHealthDiaryID, stubHealthShare, stubHealthZone, stubHealthOwner, &owner},
			Action: action, Version: &version, Capability: capability, Blob: blob,
		})
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, httptest.NewRequest(http.MethodPost, "/v1/health", bytes.NewReader(data)))
		return w
	}
	if w := send("push", 0, &first); w.Code != 200 {
		t.Fatalf("creating max-sized checkpoint: HTTP %d", w.Code)
	}
	begin := make(chan struct{})
	status := make(chan int, 2)
	for range 2 {
		go func() {
			<-begin
			status <- send("push", 1, &patch).Code
		}()
	}
	close(begin)
	a, b := <-status, <-status
	if !((a == 200 && b == 409) || (a == 409 && b == 200)) {
		t.Fatalf("concurrent pushes returned %d and %d", a, b)
	}
	for _, tc := range []struct {
		after, next int64
		more, reset bool
		bytes       int
	}{
		{0, 1, true, true, healthBlobLimit},
		{1, 2, false, false, 3},
	} {
		w := send("pull", tc.after, nil)
		var page healthPullResult
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &page) != nil ||
			page.Version != 2 || page.More != tc.more || len(page.Changes) != 1 ||
			page.Changes[0].Version != tc.next || page.Changes[0].Reset != tc.reset ||
			len(page.Changes[0].Blob) != tc.bytes {
			t.Fatalf("unexpected page after %d: HTTP %d, head %d, more %v, changes %d", tc.after, w.Code, page.Version, page.More, len(page.Changes))
		}
	}
}

func TestHealthInvocationIsolation(t *testing.T) {
	t.Setenv("HEALTH_SYNC_ENV", "sandbox")
	t.Setenv("CLOUDKIT_SANDBOX_API_TOKEN", "sandbox-token")
	t.Setenv("CLOUDKIT_PRODUCTION_API_TOKEN", "production-token")
	t.Setenv("APNS_SANDBOX_PRIVATE_KEY", "invalid")
	for _, tc := range []struct {
		method string
		path   string
		body   string
		status int
	}{
		{http.MethodGet, "/v1/config", "", 200},
		{http.MethodPost, "/v1/devices", "", 404},
		{http.MethodGet, "/v1/health", "", 405},
	} {
		res, err := Handler(context.Background(), invocation{
			Method: tc.method, Query: map[string]string{"route": tc.path}, Body: tc.body,
		})
		if err != nil || res.Status != tc.status {
			t.Fatalf("%s %s: %+v, %v", tc.method, tc.path, res, err)
		}
		if tc.path == "/v1/config" && strings.TrimSpace(res.Body) != `{"sandbox":"sandbox-token"}` {
			t.Fatalf("unexpected config: %q", res.Body)
		}
	}
}

func TestHealthRejectsCrossEnvironmentRequestsBeforeAccess(t *testing.T) {
	for _, tc := range []struct{ service, request string }{
		{"sandbox", "production"},
		{"production", "sandbox"},
	} {
		t.Run(tc.request+"_to_"+tc.service, func(t *testing.T) {
			handler := healthHandler{
				environment: tc.service, apiToken: "health-stub-api-token",
				ck: healthVerifierFunc(func(context.Context, signedRequest) (shareAccess, error) {
					t.Fatal("mismatched request reached CloudKit verification")
					return shareAccess{}, nil
				}),
				open: func(context.Context) (healthRepository, func(), error) {
					t.Fatal("mismatched request reached the database opener")
					return nil, nil, nil
				},
			}
			owner, version := true, int64(0)
			data, err := json.Marshal(healthRequest{
				Environment: tc.request, Account: stubHealthOwner, WebAuthToken: "health-stub-owner-token",
				Diary:  diaryRef{stubHealthDiaryID, stubHealthShare, stubHealthZone, stubHealthOwner, &owner},
				Action: "pull", Version: &version, Capability: strings.Repeat("a", 64),
			})
			if err != nil {
				t.Fatal(err)
			}
			w := httptest.NewRecorder()
			handler.ServeHTTP(w, httptest.NewRequest(http.MethodPost, "/v1/health", bytes.NewReader(data)))
			if w.Code != http.StatusBadRequest {
				t.Fatalf("expected 400, got %d", w.Code)
			}
		})
	}
}

func TestServeHealthStub(t *testing.T) {
	if os.Getenv("MALYSH_HEALTH_STUB") != "1" {
		t.Skip("opt-in localhost Swift integration server")
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:18765")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	handler, _ := newStubHealthHandler()
	t.Log("health stub listening on http://127.0.0.1:18765")
	server := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if routes := req.URL.Query()["route"]; len(routes) == 1 {
			req.URL.Path = routes[0]
		} else if len(routes) > 1 {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		handler.ServeHTTP(w, req)
	})}
	if err := server.Serve(listener); err != http.ErrServerClosed {
		t.Fatal(err)
	}
}
