package main

import (
	"bytes"
	"context"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"net/http/httptest"
	"os"
	"regexp"
	"strings"
	"time"
)

const (
	healthBlobLimit = 2_000_000
	healthBodyLimit = (healthBlobLimit+2)/3*4 + 32*1024
)

var (
	errHealthConflict = errors.New("health version conflict")
	healthCapability  = regexp.MustCompile(`^[0-9a-f]{64}$`)
	healthCloudClient = nonReplayableClient(5 * time.Second)
)

type healthSnapshot struct {
	Version    int64
	Capability string
	Blob       []byte
	Reset      bool
}

type healthRepository interface {
	// A missing row is a zero snapshot. An erased row keeps its version.
	Load(ctx context.Context, family string) (healthSnapshot, error)
	// Changes returns an ascending page within (after, head], bounded by
	// 1,900,000 decoded bytes, with at least the first change if present.
	Changes(ctx context.Context, family string, after int64, head int64) ([]healthSnapshot, error)
	CAS(ctx context.Context, family string, expected int64, next healthSnapshot) error
}

type healthHandler struct {
	environment string
	apiToken    string
	ck          shareVerifier
	open        func(context.Context) (healthRepository, func(), error)
}

type healthRequest struct {
	Environment   string   `json:"environment"`
	Account       string   `json:"account"`
	Diary         diaryRef `json:"diary"`
	WebAuthToken  string   `json:"webAuthToken"`
	Action        string   `json:"action"`
	Version       *int64   `json:"version"`
	Capability    string   `json:"capability"`
	Blob          *string  `json:"blob"`
	NewCapability *string  `json:"newCapability"`
}

func healthInvocation(ctx context.Context, call invocation, env string) response {
	path := call.Query["route"]
	if len(call.MultiQuery["route"]) > 1 || !knownHealthRoute(path) {
		return response{Status: http.StatusNotFound}
	}
	if call.Method == "" || len(call.Body) > base64.StdEncoding.EncodedLen(healthBodyLimit) {
		return response{Status: http.StatusBadRequest}
	}
	body := []byte(call.Body)
	if call.Base64 {
		var err error
		body, err = base64.StdEncoding.Strict().DecodeString(call.Body)
		if err != nil {
			return response{Status: http.StatusBadRequest}
		}
	}
	if len(body) > healthBodyLimit {
		return response{Status: http.StatusBadRequest}
	}
	req, err := http.NewRequestWithContext(ctx, call.Method, path, bytes.NewReader(body))
	if err != nil {
		return response{Status: http.StatusBadRequest}
	}
	token := os.Getenv("CLOUDKIT_" + strings.ToUpper(env) + "_API_TOKEN")
	handler := healthHandler{
		environment: env, apiToken: token,
		ck:   cloudKit{client: healthCloudClient, apiTokens: map[string]string{env: token}},
		open: openHealthRepository,
	}
	w := httptest.NewRecorder()
	handler.ServeHTTP(w, req)
	headers := make(map[string]string)
	for key := range w.Header() {
		headers[key] = w.Header().Get(key)
	}
	return response{Status: w.Code, Headers: headers, Body: w.Body.String()}
}

func knownHealthRoute(path string) bool {
	return path == "/health" || path == "/v1/config" || path == "/v1/health"
}

func (h healthHandler) ServeHTTP(w http.ResponseWriter, req *http.Request) {
	path := req.URL.Path
	if !knownHealthRoute(path) {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	method := http.MethodGet
	if path == "/v1/health" {
		method = http.MethodPost
	}
	if req.Method != method {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	if h.apiToken == "" {
		if path == "/v1/health" {
			writeHealthError(w, http.StatusServiceUnavailable, "share_unavailable")
		} else {
			w.WriteHeader(http.StatusServiceUnavailable)
		}
		return
	}
	ctx := req.Context()
	switch path {
	case "/v1/config":
		writeHealthJSON(w, http.StatusOK, map[string]string{h.environment: h.apiToken})
	case "/health":
		ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
		defer cancel()
		repo, closeRepo, err := h.open(ctx)
		if err != nil {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		defer closeRepo()
		// Family keys are nonempty CloudKit digests; this probes the health table without reading a family's data.
		if _, err := repo.Load(ctx, ""); err != nil {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusOK)
	case "/v1/health":
		h.sync(w, req)
	}
}

func (h healthHandler) sync(w http.ResponseWriter, req *http.Request) {
	req.Body = http.MaxBytesReader(w, req.Body, healthBodyLimit)
	defer req.Body.Close()
	decoder := json.NewDecoder(req.Body)
	decoder.DisallowUnknownFields()
	var input healthRequest
	if !singleJSON(decoder, &input) {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	signed := signedRequest{
		installationRequest: installationRequest{Environment: input.Environment},
		Diary:               input.Diary, WebAuthToken: input.WebAuthToken,
	}
	if input.Environment != h.environment || !validString(input.Account, 255) ||
		!signed.validCloudKitCredentials() || input.Version == nil || *input.Version < 0 ||
		!healthCapability.MatchString(input.Capability) {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	var blob []byte
	switch input.Action {
	case "push", "compact":
		if input.Blob == nil || (input.NewCapability != nil &&
			(input.Action != "push" || !healthCapability.MatchString(*input.NewCapability))) {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		var err error
		blob, err = base64.StdEncoding.Strict().DecodeString(*input.Blob)
		if err != nil || len(blob) == 0 || len(blob) > healthBlobLimit {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
	case "pull", "erase":
		if input.Blob != nil || input.NewCapability != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
	default:
		w.WriteHeader(http.StatusBadRequest)
		return
	}

	ctx := req.Context()
	access, err := h.ck.verify(ctx, signed)
	if err != nil {
		if errors.Is(err, errForbidden) {
			writeHealthError(w, http.StatusForbidden, "share_denied")
		} else {
			writeHealthError(w, http.StatusServiceUnavailable, "share_unavailable")
		}
		return
	}
	if access.Family == "" || access.Current != digest(input.Environment, input.Account) || !access.Accepted[access.Current] {
		writeHealthError(w, http.StatusForbidden, "membership")
		return
	}
	owner := *input.Diary.IsOwner && access.Current == digest(input.Environment, input.Diary.OwnerRecordName)
	if (!owner && (input.Action == "erase" || input.Action == "compact" || input.NewCapability != nil)) ||
		(input.Action == "push" && !owner && !access.CanWrite) {
		writeHealthError(w, http.StatusForbidden, "permission")
		return
	}
	repo, closeRepo, err := h.open(ctx)
	if err != nil {
		writeHealthError(w, http.StatusServiceUnavailable, "storage")
		return
	}
	defer closeRepo()
	// CloudKit authenticates the share, not the caller-supplied Diary.ID.
	// Keying by that UUID would let a share owner create unbounded histories.
	current, err := repo.Load(ctx, access.Family)
	if err != nil {
		writeHealthError(w, http.StatusServiceUnavailable, "storage")
		return
	}

	version := *input.Version
	if current.Capability == "" {
		switch input.Action {
		case "pull":
			if version > current.Version {
				w.WriteHeader(http.StatusConflict)
				return
			}
			writeHealthJSON(w, http.StatusNotFound, healthResult{Version: current.Version})
			return
		case "push":
			if !owner {
				writeHealthError(w, http.StatusForbidden, "permission")
				return
			}
			if current.Version != 0 {
				w.WriteHeader(http.StatusConflict)
				return
			}
		case "compact":
			if current.Version == 0 && version == 0 {
				writeHealthJSON(w, http.StatusNotFound, healthResult{Version: current.Version})
				return
			}
		case "erase":
			if version == current.Version {
				writeHealthJSON(w, http.StatusNotFound, healthResult{Version: current.Version})
				return
			}
		}
	} else if subtle.ConstantTimeCompare([]byte(input.Capability), []byte(current.Capability)) != 1 {
		writeHealthError(w, http.StatusForbidden, "code")
		return
	}
	if input.Action == "pull" {
		if version > current.Version {
			w.WriteHeader(http.StatusConflict)
			return
		}
		result := healthPullResult{Version: current.Version, Changes: []healthChange{}}
		if version < current.Version {
			changes, err := repo.Changes(ctx, access.Family, version, current.Version)
			if errors.Is(err, errHealthConflict) {
				w.WriteHeader(http.StatusConflict)
				return
			}
			if err != nil {
				writeHealthError(w, http.StatusServiceUnavailable, "storage")
				return
			}
			if len(changes) == 0 {
				// A concurrent reset or erase may have cleared the observed history.
				w.WriteHeader(http.StatusConflict)
				return
			}
			for _, change := range changes {
				result.Changes = append(result.Changes, healthChange{
					Version: change.Version, Blob: change.Blob, Reset: change.Reset,
				})
			}
			result.More = changes[len(changes)-1].Version < current.Version
		}
		writeHealthJSON(w, http.StatusOK, result)
		return
	}
	if version != current.Version || version == math.MaxInt64 {
		w.WriteHeader(http.StatusConflict)
		return
	}

	next := healthSnapshot{Version: version + 1}
	if input.Action == "push" || input.Action == "compact" {
		next.Capability, next.Blob = input.Capability, blob
		next.Reset = current.Capability == "" || input.Action == "compact" || input.NewCapability != nil
		if input.NewCapability != nil {
			next.Capability = *input.NewCapability
		}
	}
	switch err := repo.CAS(ctx, access.Family, version, next); {
	case errors.Is(err, errHealthConflict):
		w.WriteHeader(http.StatusConflict)
	case err != nil:
		writeHealthError(w, http.StatusServiceUnavailable, "storage")
	default:
		writeHealthJSON(w, http.StatusOK, healthResult{Version: next.Version})
	}
}

type healthResult struct {
	Version int64 `json:"version"`
}

type healthChange struct {
	Version int64  `json:"version"`
	Blob    []byte `json:"blob"`
	Reset   bool   `json:"reset"`
}

type healthPullResult struct {
	Version int64          `json:"version"`
	Changes []healthChange `json:"changes"`
	More    bool           `json:"more"`
}

func writeHealthError(w http.ResponseWriter, status int, code string) {
	w.Header().Set("X-Health-Error", code)
	w.WriteHeader(status)
}

func writeHealthJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}
