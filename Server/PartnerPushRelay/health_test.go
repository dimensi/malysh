package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"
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
	rosters  map[string]healthRosterState
	now      time.Time
}

func (r *healthMemoryRepository) Load(_ context.Context, family string, auth healthAuthorization) (healthSnapshot, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.fail == "load" {
		return healthSnapshot{}, errUnavailable
	}
	if r.rosters[family].Deletion != nil {
		return healthSnapshot{}, errUnavailable
	}
	if auth.guest != "" {
		if err := auth.checkGuest(r.rosters[family], r.now); err != nil {
			return healthSnapshot{}, err
		}
	}
	head := r.rows[family]
	head.DeletionRevision = r.rosters[family].DeletionRevision
	return head, nil
}

func (r *healthMemoryRepository) Changes(_ context.Context, family string, after, head int64, auth healthAuthorization) ([]healthSnapshot, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.fail == "changes" {
		return nil, errUnavailable
	}
	if r.rosters[family].Deletion != nil {
		return nil, errUnavailable
	}
	if auth.guest != "" {
		if err := auth.checkGuest(r.rosters[family], r.now); err != nil {
			return nil, err
		}
	}
	if r.rows[family].Version != head {
		return nil, errHealthConflict
	}
	if auth.roster != nil && r.rows[family].Capability != "" {
		if err := r.confirm(family, auth.roster, auth.rosterRevision, false, false); err != nil {
			return nil, err
		}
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

func (r *healthMemoryRepository) CAS(_ context.Context, family string, expected int64, next healthSnapshot, auth healthAuthorization) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.fail == "cas" {
		return errUnavailable
	}
	if r.rosters[family].Deletion != nil {
		return errUnavailable
	}
	if auth.guest != "" {
		if err := auth.checkGuest(r.rosters[family], r.now); err != nil {
			return err
		}
	}
	if r.conflict || r.rows[family].Version != expected {
		return errHealthConflict
	}
	if auth.roster != nil {
		if err := r.confirm(family, auth.roster, auth.rosterRevision, next.Capability == "", false); err != nil {
			return err
		}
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

func (r *healthMemoryRepository) UpdateRoster(_ context.Context, family, capability string, roster *storedRoster, revision *uint64) (int64, bool, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.rosters[family].Deletion != nil {
		return 0, false, errUnavailable
	}
	head := r.rows[family]
	if head.Capability == "" {
		return head.Version, false, nil
	}
	if head.Capability != capability {
		return 0, false, healthWrongCode
	}
	return head.Version, true, r.confirm(family, roster, revision, false, true)
}

func (r *healthMemoryRepository) PrepareDeletion(_ context.Context, family string, intent healthDeletionIntent) (healthSnapshot, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	state, head, err := beginHealthDeletion(r.rosters[family], r.rows[family], intent)
	if err != nil {
		return healthSnapshot{}, err
	}
	r.rosters[family], r.rows[family] = state, head
	head.DeletionRevision = state.DeletionRevision
	return head, nil
}

func (r *healthMemoryRepository) ResolveDeletion(_ context.Context, family, operationID, capability string, commit bool) (healthSnapshot, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	previous := r.rosters[family]
	state, head, err := resolveHealthDeletion(previous, r.rows[family], operationID, capability, commit)
	if err != nil {
		return healthSnapshot{}, err
	}
	if commit && previous.Deletion != nil && previous.Deletion.Mode == "present" {
		delete(r.history, family)
	}
	r.rosters[family], r.rows[family] = state, head
	head.DeletionRevision = state.DeletionRevision
	return head, nil
}

func (r *healthMemoryRepository) ReconcileDeletion(_ context.Context, family string, intent healthDeletionIntent, abandon bool) (string, healthSnapshot, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	state, head := r.rosters[family], r.rows[family]
	status, receipt, err := reconcileHealthDeletion(state, head, intent, abandon)
	if receipt != nil {
		if state.DeletionReceipts == nil {
			state.DeletionReceipts = make(map[string]healthDeletionReceipt)
		}
		state.DeletionReceipts[intent.OperationID] = *receipt
		r.rosters[family] = state
	}
	head.DeletionRevision = state.DeletionRevision
	return status, head, err
}

func (r *healthMemoryRepository) confirm(family string, roster *storedRoster, revision *uint64, erase, explicit bool) error {
	next, err := r.rosters[family].confirm(roster, revision, r.now, erase, explicit)
	if err != nil {
		return err
	}
	r.rosters[family] = next
	return nil
}

func stubHealthIdentity(_ context.Context, environment, token string) (string, error) {
	account, ok := map[string]string{
		"health-stub-owner-token":  stubHealthOwner,
		"health-stub-writer-token": stubHealthWriter,
		"health-stub-reader-token": stubHealthReader,
	}[token]
	if !ok || environment != "sandbox" {
		return "", errForbidden
	}
	return account, nil
}

func stubHealthRoster() *partnerRoster {
	return &partnerRoster{
		Version: 1, DiaryID: stubHealthDiaryID, OwnerRecordName: stubHealthOwner, IssuedAt: 1000,
		Participants: []rosterParticipant{{stubHealthOwner, "owner"}, {stubHealthWriter, "readWrite"}, {stubHealthReader, "readOnly"}},
	}
}

func newStubHealthHandler() (healthHandler, *healthMemoryRepository) {
	repo := &healthMemoryRepository{
		rows: make(map[string]healthSnapshot), history: make(map[string][]healthSnapshot),
		rosters: make(map[string]healthRosterState), now: time.Now(),
	}
	return healthHandler{
		environment: "sandbox", apiToken: "health-stub-api-token",
		authorize: healthIdentityAuthorization(stubHealthIdentity, false),
		open: func(context.Context) (healthRepository, func(), error) {
			return repo, func() {}, nil
		},
	}, repo
}

// HE-SYNC: the roster protocol spends one token on public identity and never tries a private lookup.
func TestHealthCloudAuthorization(t *testing.T) {
	for _, tc := range []struct {
		name, env, path  string
		upstream, status int
		body, code       string
	}{
		{"identity denied", "sandbox", "/v1/health", 403, 403, `{"serverErrorCode":"ACCESS_DENIED"}`, "identity_denied"},
		{"identity unavailable", "sandbox", "/v1/health", 429, 503, "", "identity_unavailable"},
		{"different caller", "sandbox", "/v1/health", 200, 403, `{"userRecordName":"_other"}`, "identity_denied"},
		{"legacy production", "production", "/v1/health", 403, 403, `{"serverErrorCode":"ACCESS_DENIED"}`, "identity_denied"},
		{"production identity denied", "production", "/v2/health", 403, 403, `{"serverErrorCode":"ACCESS_DENIED"}`, "identity_denied"},
		{"production identity unavailable", "production", "/v2/health", 429, 503, "", "identity_unavailable"},
		{"production different caller", "production", "/v2/health", 200, 403, `{"userRecordName":"_other"}`, "identity_denied"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			calls := 0
			client := &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
				calls++
				if req.Method != http.MethodGet ||
					!strings.HasSuffix(req.URL.Path, "/public/users/current") || !req.Close ||
					req.URL.Query().Get("ckWebAuthToken") != "health-stub-reader-token" {
					t.Fatalf("invalid public identity upstream request: %s %s", req.Method, req.URL.Path)
				}
				return &http.Response{StatusCode: tc.upstream, Body: io.NopCloser(strings.NewReader(tc.body))}, nil
			})}
			ck := cloudKit{client: client, apiTokens: map[string]string{tc.env: "api-token"}}
			handler := healthHandler{
				environment: tc.env, apiToken: "api-token",
				authorize: healthCloudAuthorization(tc.env, tc.path, ck),
				open: func(context.Context) (healthRepository, func(), error) {
					t.Fatal("repository opened after CloudKit denial")
					return nil, nil, nil
				},
			}
			isOwner, version := false, int64(0)
			body, err := json.Marshal(healthRequest{
				Environment: tc.env, Account: stubHealthReader, WebAuthToken: "health-stub-reader-token",
				Diary:  diaryRef{stubHealthDiaryID, stubHealthShare, stubHealthZone, stubHealthOwner, &isOwner},
				Action: "pull", Version: &version, Capability: strings.Repeat("a", 64),
			})
			if err != nil {
				t.Fatal(err)
			}
			w := httptest.NewRecorder()
			handler.ServeHTTP(w, httptest.NewRequest(http.MethodPost, tc.path, bytes.NewReader(body)))
			if w.Code != tc.status || w.Body.Len() != 0 || w.Header().Get("X-Health-Error") != tc.code || calls != 1 {
				t.Fatalf("unexpected denial: HTTP %d, headers %v, body %q", w.Code, w.Header(), w.Body)
			}
		})
	}
}

// HE-SYNC: public identity binds the owner, and roster/capability independently
// gate the guest; revoking a share or erasing a backup must not restore access.
func TestHealthRosterLifecycle(t *testing.T) {
	for _, target := range []struct{ environment, path string }{
		{"sandbox", "/v1/health"},
		{"production", "/v2/health"},
	} {
		t.Run(target.environment, func(t *testing.T) {
			testHealthRosterLifecycle(t, target.environment, target.path)
		})
	}
	t.Run("existing production copy", testHealthProductionLegacyCopy)
}

// HE-SYNC: legacy wire requests keep their existing data when an owner has
// published proof; without a roster, the guest is denied rather than trusted.
func testHealthProductionLegacyCopy(t *testing.T) {
	handler, _ := newStubHealthHandler()
	handler.environment = "production"
	ck := cloudKit{apiTokens: map[string]string{"production": "api-token"}, client: &http.Client{
		Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
			var value any
			switch {
			case strings.HasSuffix(req.URL.Path, "/public/users/current"):
				value = publicUser{UserRecordName: req.URL.Query().Get("ckWebAuthToken")}
			default:
				t.Fatalf("unexpected CloudKit lookup: %s", req.URL.Path)
			}
			body, err := json.Marshal(value)
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(bytes.NewReader(body))}, err
		}),
	}}
	isOwner, isGuest, version := true, false, int64(0)
	blob := "AAEC"
	input := healthRequest{Environment: "production", Account: stubHealthOwner, WebAuthToken: stubHealthOwner,
		Diary:  diaryRef{stubHealthDiaryID, stubHealthShare, stubHealthZone, stubHealthOwner, &isOwner},
		Action: "push", Version: &version, Capability: strings.Repeat("a", 64), Blob: &blob}
	send := func(path string) *httptest.ResponseRecorder {
		t.Helper()
		handler.authorize = healthCloudAuthorization("production", path, ck)
		data, err := json.Marshal(input)
		if err != nil {
			t.Fatal(err)
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, httptest.NewRequest(http.MethodPost, path, bytes.NewReader(data)))
		return w
	}
	if w := send("/v1/health"); w.Code != 200 || strings.TrimSpace(w.Body.String()) != `{"version":1}` {
		t.Fatalf("legacy upload: HTTP %d, %s", w.Code, w.Body.String())
	}
	input.Action, input.Blob = "pull", nil
	want := `{"version":1,"changes":[{"version":1,"blob":"AAEC","reset":true}],"more":false}`
	input.Diary.IsOwner, input.Account, input.WebAuthToken = &isGuest, stubHealthReader, stubHealthReader
	if w := send("/v1/health"); w.Code != 403 || w.Header().Get("X-Health-Error") != "roster_expired" {
		t.Fatalf("legacy guest without proof: HTTP %d, %s", w.Code, w.Body.String())
	}
	input.Diary.IsOwner, input.Account, input.WebAuthToken = &isOwner, stubHealthOwner, stubHealthOwner
	input.Roster = &partnerRoster{Version: 1, DiaryID: stubHealthDiaryID, OwnerRecordName: stubHealthOwner,
		IssuedAt: time.Now().UnixMilli(), Participants: []rosterParticipant{
			{stubHealthOwner, "owner"}, {stubHealthReader, "readOnly"}, {stubHealthWriter, "readWrite"},
		}}
	if w := send("/v2/health"); w.Code != 200 || strings.TrimSpace(w.Body.String()) != want {
		t.Fatalf("upgraded owner: HTTP %d, %s", w.Code, w.Body.String())
	}
	input.Roster = nil
	if w := send("/v1/health"); w.Code != 200 || strings.TrimSpace(w.Body.String()) != want {
		t.Fatalf("legacy owner: HTTP %d, %s", w.Code, w.Body.String())
	}
	input.Diary.IsOwner, input.Account, input.WebAuthToken = &isGuest, stubHealthReader, stubHealthReader
	if w := send("/v2/health"); w.Code != 200 || strings.TrimSpace(w.Body.String()) != want {
		t.Fatalf("upgraded guest: HTTP %d, %s", w.Code, w.Body.String())
	}
	if w := send("/v1/health"); w.Code != 200 || strings.TrimSpace(w.Body.String()) != want {
		t.Fatalf("legacy guest after roster: HTTP %d, %s", w.Code, w.Body.String())
	}
	version = 1
	input.Action, input.Blob = "push", &blob
	if w := send("/v1/health"); w.Code != 403 || w.Header().Get("X-Health-Error") != "permission" {
		t.Fatalf("legacy read-only write: HTTP %d, %s", w.Code, w.Body.String())
	}
	input.Account, input.WebAuthToken = stubHealthWriter, stubHealthWriter
	if w := send("/v1/health"); w.Code != 200 || strings.TrimSpace(w.Body.String()) != `{"version":2}` {
		t.Fatalf("legacy writer after roster: HTTP %d, %s", w.Code, w.Body.String())
	}
	version = 0
	input.Action, input.Blob = "pull", nil
	input.Account, input.WebAuthToken = stubHealthReader, stubHealthReader
	if w := send("/v1/health"); w.Code != 200 {
		t.Fatalf("legacy reader after write: HTTP %d, %s", w.Code, w.Body.String())
	}
	input.Diary.IsOwner, input.Account, input.WebAuthToken = &isOwner, stubHealthOwner, stubHealthOwner
	input.Action = "revoke"
	if w := send("/v2/health"); w.Code != 200 {
		t.Fatalf("upgraded owner revoke: HTTP %d, %s", w.Code, w.Body.String())
	}
	input.Diary.IsOwner, input.Account, input.WebAuthToken = &isGuest, stubHealthReader, stubHealthReader
	input.Action = "pull"
	for _, path := range []string{"/v1/health", "/v2/health"} {
		if w := send(path); w.Code != 403 || w.Header().Get("X-Health-Error") != "revoked" {
			t.Fatalf("guest after revoke through %s: HTTP %d, %s", path, w.Code, w.Body.String())
		}
	}
}

func testHealthRosterLifecycle(t *testing.T, environment, path string) {
	handler, repo := newStubHealthHandler()
	handler.environment = environment
	client := &http.Client{Transport: roundTripFunc(func(req *http.Request) (*http.Response, error) {
		if req.Method != http.MethodGet || !strings.HasSuffix(req.URL.Path, "/public/users/current") {
			t.Fatalf("unexpected CloudKit lookup: %s %s", req.Method, req.URL.Path)
		}
		body, err := json.Marshal(publicUser{UserRecordName: req.URL.Query().Get("ckWebAuthToken")})
		if err != nil {
			return nil, err
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(bytes.NewReader(body))}, nil
	})}
	handler.authorize = healthCloudAuthorization(environment, path, cloudKit{
		client: client, apiTokens: map[string]string{environment: "api-token"},
	})
	owner, guest := true, false
	version := int64(0)
	capability, wrongCode := strings.Repeat("a", 64), strings.Repeat("b", 64)
	blob := "AAEC"
	roster := stubHealthRoster()
	roster.IssuedAt = repo.now.UnixMilli()
	ownerReq := healthRequest{
		Environment: environment, Account: stubHealthOwner, WebAuthToken: stubHealthOwner,
		Diary:  diaryRef{stubHealthDiaryID, stubHealthShare, stubHealthZone, stubHealthOwner, &owner},
		Action: "pull", Version: &version, Capability: capability, Roster: roster,
	}
	guestReq := ownerReq
	guestReq.Diary.IsOwner, guestReq.Roster = &guest, nil
	guestReq.Account, guestReq.WebAuthToken = stubHealthWriter, stubHealthWriter
	send := func(input healthRequest, status int, code string) {
		t.Helper()
		data, err := json.Marshal(input)
		if err != nil {
			t.Fatal(err)
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, httptest.NewRequest(http.MethodPost, path, bytes.NewReader(data)))
		if w.Code != status || w.Header().Get("X-Health-Error") != code {
			t.Fatalf("%s for %s: HTTP %d (%q), want %d (%q)", input.Action, input.Account, w.Code, w.Header().Get("X-Health-Error"), status, code)
		}
	}

	input := ownerReq
	input.Roster = nil
	send(input, 404, "") // the owner's missing copy is readable without publishing a roster
	input = ownerReq
	input.Diary.IsOwner = &guest
	send(input, 403, "identity_denied")
	input = ownerReq
	input.WebAuthToken = stubHealthWriter
	send(input, 403, "identity_denied")
	input = guestReq
	input.Roster = roster
	send(input, 403, "permission")
	send(ownerReq, 404, "")
	input = ownerReq
	input.Action = "inspect"
	send(input, 404, "")
	// An absent inspection is only a point-in-time observation. An owner on
	// another device can still create a copy before a share is removed.
	input = ownerReq
	input.Action = "roster"
	send(input, 404, "")
	send(guestReq, 403, "roster_expired")

	input.Action, input.Blob = "push", &blob
	send(input, 200, "")
	send(guestReq, 200, "")
	family := digest(environment, stubHealthOwner, stubHealthZone, stubHealthShare)
	beforeInspect := repo.rosters[family]
	inspectRoster := *roster
	inspectRoster.IssuedAt++
	inspectRoster.Participants = []rosterParticipant{{stubHealthOwner, "owner"}}
	input = ownerReq
	input.Action, input.Roster = "inspect", &inspectRoster
	send(input, 200, "")
	if !reflect.DeepEqual(repo.rosters[family], beforeInspect) {
		t.Fatal("read-only inspection changed the saved roster")
	}
	input.Capability = wrongCode
	send(input, 403, "code")
	input = guestReq
	input.Action = "inspect"
	send(input, 403, "permission")
	send(guestReq, 200, "")
	input = guestReq
	input.Account, input.WebAuthToken = stubHealthReader, stubHealthReader
	input.Action, input.Blob = "push", &blob
	send(input, 403, "permission")

	expires := repo.rosters[family].ExpiresAt
	repo.now = repo.now.Add(time.Minute)
	send(ownerReq, 200, "")
	if repo.rosters[family].ExpiresAt != expires {
		t.Fatal("poll renewed a roster with more than six days remaining")
	}
	repo.now = time.UnixMilli(expires)
	send(guestReq, 403, "roster_expired")
	input = ownerReq
	input.Capability = wrongCode
	send(input, 403, "code")
	send(guestReq, 403, "roster_expired")
	send(ownerReq, 200, "")
	send(guestReq, 200, "")

	reduced := *roster
	reduced.IssuedAt++
	reduced.Participants = []rosterParticipant{{stubHealthOwner, "owner"}}
	input = ownerReq
	input.Action, input.Roster = "roster", &reduced
	send(input, 200, "")
	send(guestReq, 403, "revoked")
	send(ownerReq, 409, "roster_stale")
	input.Action, input.Roster = "revoke", nil
	input.Capability = wrongCode
	send(input, 403, "code")
	input.Capability = capability
	send(input, 200, "")
	send(input, 200, "")
	reduced.IssuedAt++
	input.Action, input.Roster = "roster", &reduced
	send(input, 403, "revoked")
	send(ownerReq, 200, "")
	send(guestReq, 403, "revoked")

	version = 1
	input.Action = "erase"
	send(input, 200, "")
	send(guestReq, 403, "revoked")
	// Erase alone does not fence a subsequent owner start using compact.
	version = 2
	input.Action, input.Blob = "compact", &blob
	send(input, 200, "")
}

func TestHealthSnapshotLifecycle(t *testing.T) {
	handler, repo := newStubHealthHandler()
	verifications, opens, closes := 0, 0, 0
	handler.authorize = healthIdentityAuthorization(func(ctx context.Context, environment, token string) (string, error) {
		verifications++
		if token == "unavailable" {
			return "", errUnavailable
		}
		return stubHealthIdentity(ctx, environment, token)
	}, false)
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
		if owner {
			input.Roster = stubHealthRoster()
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
			got != code || w.Header().Get("X-Health-Check") != "" || verifications != before+1 || opens != closes {
			t.Fatalf("%s by %s v%d: status %d body %q error code %q (want %q) verify calls %d opens/closes %d/%d",
				action, account, version, w.Code, w.Body.String(), got, code, verifications-before, opens, closes)
		}
	}
	// HE-SYNC: the loopback Swift fixture must enforce the same roster gate as the deployed handler.
	check("pull", stubHealthReader, "reader", capA, 0, nil, nil, 403, "", "roster_expired")
	check("pull", stubHealthOwner, "owner", capA, 0, nil, nil, 404, `{"version":0}`, "")
	check("compact", stubHealthOwner, "owner", capA, 0, &blob, nil, 404, `{"version":0}`, "")
	check("push", stubHealthWriter, "writer", capA, 0, &blob, nil, 403, "", "roster_expired")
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
	check("pull", stubHealthWriter, "writer", capB, 4, nil, nil, 403, "", "roster_expired")
	check("pull", stubHealthOwner, "owner", capB, 4, nil, nil, 404, `{"version":5}`, "")
	check("push", stubHealthOwner, "owner", capA, 0, &blob, nil, 409, "", "")
	check("push", stubHealthOwner, "owner", capA, 5, &blob, nil, 409, "", "")
	check("compact", stubHealthWriter, "writer", capA, 5, &blob, nil, 403, "", "permission")
	check("compact", stubHealthOwner, "owner", capA, 4, &blob, nil, 409, "", "")
	check("compact", stubHealthOwner, "owner", capA, 5, &blob, nil, 200, `{"version":6}`, "")
	check("pull", stubHealthReader, "reader", capA, 5, nil, nil, 200, `{"version":6,"changes":[{"version":6,"blob":"AAEC","reset":true}],"more":false}`, "")
	before := opens
	check("pull", stubHealthOwner, "writer", capA, 5, nil, nil, 403, "", "identity_denied")
	check("pull", stubHealthReader, "revoked", capA, 5, nil, nil, 403, "", "identity_denied")
	check("pull", stubHealthReader, "offline", capA, 5, nil, nil, 503, "", "identity_unavailable")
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
			Action: action, Version: &version, Capability: capability, Blob: blob, Roster: stubHealthRoster(),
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
		{http.MethodGet, "/v2/health", "", 405},
	} {
		res, err := Handler(context.Background(), invocation{
			Method: tc.method, Query: map[string]string{"route": tc.path}, Body: tc.body,
		})
		if err != nil || res.Status != tc.status {
			t.Fatalf("%s %s: %+v, %v", tc.method, tc.path, res, err)
		}
		if tc.path == "/v1/config" {
			var config map[string]string
			if err := json.Unmarshal([]byte(res.Body), &config); err != nil ||
				config["sandbox"] != "sandbox-token" || config["healthDeletionProtocol"] != "3" {
				t.Fatalf("unexpected config: %q, %v", res.Body, err)
			}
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
				authorize: func(http.ResponseWriter, context.Context, healthRequest) (string, bool, healthAuthorization) {
					t.Fatal("mismatched request reached CloudKit verification")
					return "", false, healthAuthorization{}
				},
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
