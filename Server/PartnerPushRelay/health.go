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
	Version          int64
	Capability       string
	Blob             []byte
	Reset            bool
	DeletionRevision uint64
}

type healthRepository interface {
	// A missing row is a zero snapshot. An erased row keeps its version.
	Load(ctx context.Context, family string, auth healthAuthorization) (healthSnapshot, error)
	// Changes returns an ascending page within (after, head], bounded by
	// 1,900,000 decoded bytes, with at least the first change if present.
	Changes(ctx context.Context, family string, after int64, head int64, auth healthAuthorization) ([]healthSnapshot, error)
	CAS(ctx context.Context, family string, expected int64, next healthSnapshot, auth healthAuthorization) error
	UpdateRoster(ctx context.Context, family, capability string, roster *storedRoster, revision *uint64) (version int64, found bool, err error)
	PrepareDeletion(ctx context.Context, family string, intent healthDeletionIntent) (healthSnapshot, error)
	ResolveDeletion(ctx context.Context, family, operationID, capability string, commit bool) (healthSnapshot, error)
	ReconcileDeletion(ctx context.Context, family string, intent healthDeletionIntent, abandon bool) (string, healthSnapshot, error)
}

type healthAuthorize func(http.ResponseWriter, context.Context, healthRequest) (string, bool, healthAuthorization)

type healthHandler struct {
	environment string
	apiToken    string
	authorize   healthAuthorize
	open        func(context.Context) (healthRepository, func(), error)
}

type healthRequest struct {
	Environment      string         `json:"environment"`
	Account          string         `json:"account"`
	Diary            diaryRef       `json:"diary"`
	WebAuthToken     string         `json:"webAuthToken"`
	Action           string         `json:"action"`
	Version          *int64         `json:"version"`
	Capability       string         `json:"capability"`
	Blob             *string        `json:"blob"`
	NewCapability    *string        `json:"newCapability"`
	Roster           *partnerRoster `json:"roster"`
	OperationID      string         `json:"operationID,omitempty"`
	DeletionMode     string         `json:"deletionMode,omitempty"`
	DeletionRevision *uint64        `json:"deletionRevision,omitempty"`

	RosterRevision *uint64 `json:"rosterRevision,omitempty"`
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
	ck := cloudKit{client: healthCloudClient, apiTokens: map[string]string{env: token}}
	handler := healthHandler{
		environment: env, apiToken: token, authorize: healthCloudAuthorization(env, path, ck),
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
	return path == "/health" || path == "/v1/config" || path == "/v1/health" || path == "/v2/health"
}

func (h healthHandler) ServeHTTP(w http.ResponseWriter, req *http.Request) {
	path := req.URL.Path
	if !knownHealthRoute(path) {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	method := http.MethodGet
	if path == "/v1/health" || path == "/v2/health" {
		method = http.MethodPost
	}
	if req.Method != method {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	if h.apiToken == "" {
		if path == "/v1/health" || path == "/v2/health" {
			writeHealthError(w, http.StatusServiceUnavailable, "identity_unavailable")
		} else {
			w.WriteHeader(http.StatusServiceUnavailable)
		}
		return
	}
	ctx := req.Context()
	switch path {
	case "/v1/config":
		writeHealthJSON(w, http.StatusOK, map[string]string{h.environment: h.apiToken, "healthDeletionProtocol": "3"})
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
		if _, err := repo.Load(ctx, "", healthAuthorization{}); err != nil {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusOK)
	case "/v1/health", "/v2/health":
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
	deletionAction := input.Action == "prepareDeletion" || input.Action == "cancelDeletion" ||
		input.Action == "commitDeletion" || input.Action == "statusDeletion" || input.Action == "abandonDeletion"
	accessOnly := deletionAction && input.DeletionMode == "accessOnly"
	if input.Environment != h.environment || !validString(input.Account, 255) ||
		!signed.validCloudKitCredentials() || input.Version == nil || *input.Version < 0 ||
		(accessOnly && input.Capability != "") || (!accessOnly && !healthCapability.MatchString(input.Capability)) {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	var blob []byte
	if !deletionAction && (input.OperationID != "" || input.DeletionMode != "" || input.DeletionRevision != nil) {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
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
	case "roster", "revoke", "inspect":
		if *input.Version != 0 || input.Blob != nil || input.NewCapability != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
	case "prepareDeletion", "statusDeletion", "abandonDeletion":
		if !validUUID(input.OperationID) || input.DeletionRevision == nil ||
			(input.DeletionMode != "present" && input.DeletionMode != "absent" && !accessOnly) ||
			(accessOnly && *input.Version != 0) ||
			input.Blob != nil || input.NewCapability != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
	case "cancelDeletion", "commitDeletion":
		if !validUUID(input.OperationID) || input.DeletionRevision != nil || (input.DeletionMode != "" && !accessOnly) ||
			*input.Version != 0 || input.Blob != nil || input.NewCapability != nil {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
	default:
		w.WriteHeader(http.StatusBadRequest)
		return
	}

	ctx := req.Context()
	family, owner, auth := h.authorize(w, ctx, input)
	if family == "" {
		return
	}
	if !owner && (input.Action == "erase" || input.Action == "compact" || input.NewCapability != nil ||
		input.Action == "roster" || input.Action == "revoke" || input.Action == "inspect" || deletionAction) {
		writeHealthError(w, http.StatusForbidden, "permission")
		return
	}
	repo, closeRepo, err := h.open(ctx)
	if err != nil {
		writeHealthError(w, http.StatusServiceUnavailable, "storage")
		return
	}
	defer closeRepo()
	if deletionAction {
		var result healthSnapshot
		var err error
		if input.Action != "commitDeletion" && input.Action != "cancelDeletion" {
			intent := healthDeletionIntent{
				OperationID: input.OperationID, Mode: input.DeletionMode, Version: *input.Version,
				Revision: *input.DeletionRevision, Capability: input.Capability,
			}
			if input.Action != "prepareDeletion" {
				status, snapshot, statusErr := repo.ReconcileDeletion(ctx, family, intent, input.Action == "abandonDeletion")
				if statusErr != nil {
					writeHealthRepositoryError(w, statusErr)
					return
				}
				writeHealthJSON(w, http.StatusOK, healthResult{
					Version: snapshot.Version, DeletionRevision: &snapshot.DeletionRevision, DeletionStatus: status,
				})
				return
			}
			result, err = repo.PrepareDeletion(ctx, family, intent)
		} else {
			result, err = repo.ResolveDeletion(ctx, family, input.OperationID, input.Capability,
				input.Action == "commitDeletion")
		}
		if err != nil {
			writeHealthRepositoryError(w, err)
			return
		}
		writeHealthJSON(w, http.StatusOK, healthResult{
			Version: result.Version, DeletionRevision: &result.DeletionRevision,
		})
		return
	}
	if input.Action == "roster" || input.Action == "revoke" {
		version, found, err := repo.UpdateRoster(ctx, family, input.Capability, auth.roster, auth.rosterRevision)
		if err != nil {
			writeHealthRepositoryError(w, err)
			return
		}
		status := http.StatusOK
		if !found {
			status = http.StatusNotFound
		}
		writeHealthJSON(w, status, healthResult{Version: version})
		return
	}
	current, err := repo.Load(ctx, family, auth)
	if err != nil {
		writeHealthRepositoryError(w, err)
		return
	}

	// Inspection is used before the user commits to removing a diary. Unlike
	// pull it must not refresh or replace a roster, nor return Health records.
	if input.Action == "inspect" {
		if current.Capability == "" {
			writeHealthJSON(w, http.StatusNotFound, healthResult{
				Version: current.Version, DeletionRevision: &current.DeletionRevision,
			})
			return
		}
		if !matchesHealthCapability(input.Capability, current.Capability) {
			writeHealthError(w, http.StatusForbidden, "code")
			return
		}
		writeHealthJSON(w, http.StatusOK, healthResult{
			Version: current.Version, DeletionRevision: &current.DeletionRevision,
		})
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
	} else if !matchesHealthCapability(input.Capability, current.Capability) {
		writeHealthError(w, http.StatusForbidden, "code")
		return
	}
	if input.Action == "pull" {
		if version > current.Version {
			w.WriteHeader(http.StatusConflict)
			return
		}
		result := healthPullResult{Version: current.Version, Changes: []healthChange{}}
		if version < current.Version || auth.usesRoster() {
			changes, err := repo.Changes(ctx, family, version, current.Version, auth)
			if err != nil {
				writeHealthRepositoryError(w, err)
				return
			}
			if version < current.Version && len(changes) == 0 {
				// A concurrent reset or erase may have cleared the observed history.
				w.WriteHeader(http.StatusConflict)
				return
			}
			for _, change := range changes {
				result.Changes = append(result.Changes, healthChange{
					Version: change.Version, Blob: change.Blob, Reset: change.Reset,
				})
			}
			result.More = len(changes) > 0 && changes[len(changes)-1].Version < current.Version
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
	if err := repo.CAS(ctx, family, version, next, auth); err != nil {
		writeHealthRepositoryError(w, err)
		return
	}
	writeHealthJSON(w, http.StatusOK, healthResult{Version: next.Version})
}

func matchesHealthCapability(candidate, current string) bool {
	return subtle.ConstantTimeCompare([]byte(candidate), []byte(current)) == 1
}

type healthResult struct {
	Version          int64   `json:"version"`
	DeletionRevision *uint64 `json:"deletionRevision,omitempty"`
	DeletionStatus   string  `json:"deletionStatus,omitempty"`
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
