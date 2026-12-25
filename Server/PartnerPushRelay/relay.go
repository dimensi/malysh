package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/ydb-platform/ydb-go-sdk/v3"
)

const (
	bodyLimit                       = 12 * 1024
	installationAuthorizationHeader = "X-Malysh-Authorization"
)

type invocation struct {
	Method       string              `json:"httpMethod"`
	Headers      map[string]string   `json:"headers"`
	MultiHeaders map[string][]string `json:"multiValueHeaders"`
	Query        map[string]string   `json:"queryStringParameters"`
	MultiQuery   map[string][]string `json:"multiValueQueryStringParameters"`
	Body         string              `json:"body"`
	Base64       bool                `json:"isBase64Encoded"`
	Context      struct {
		Identity struct {
			SourceIP string `json:"sourceIp"`
		} `json:"identity"`
	} `json:"requestContext"`
}

type response struct {
	Status  int               `json:"statusCode"`
	Headers map[string]string `json:"headers,omitempty"`
	Body    string            `json:"body"`
}

var singleton struct {
	sync.Mutex
	relay *relay
}

// Handler accepts the direct Yandex Cloud Functions HTTP invocation envelope.
func Handler(ctx context.Context, call invocation) (response, error) {
	if env := os.Getenv("HEALTH_SYNC_ENV"); env == "sandbox" || env == "production" {
		return healthInvocation(ctx, call, env), nil
	}
	path := call.Query["route"]
	if len(call.MultiQuery["route"]) > 1 || !knownRoute(path) {
		return response{Status: http.StatusNotFound}, nil
	}
	if path == "/v1/acks" && os.Getenv("PUSH_DELIVERY_OBSERVABILITY") != "1" {
		return response{Status: http.StatusNotFound}, nil
	}
	if len(call.Body) > base64.StdEncoding.EncodedLen(bodyLimit) {
		return response{Status: http.StatusBadRequest}, nil
	}
	body := []byte(call.Body)
	if call.Base64 {
		decoded, err := base64.StdEncoding.Strict().DecodeString(call.Body)
		if err != nil {
			return response{Status: http.StatusBadRequest}, nil
		}
		body = decoded
	}
	if len(body) > bodyLimit {
		return response{Status: http.StatusBadRequest}, nil
	}
	req, err := http.NewRequestWithContext(ctx, call.Method, path, bytes.NewReader(body))
	if err != nil || call.Method == "" {
		return response{Status: http.StatusBadRequest}, nil
	}
	for _, header := range []string{installationAuthorizationHeader, appVersionHeader} {
		for name, values := range call.MultiHeaders {
			if strings.EqualFold(name, header) {
				for _, value := range values {
					req.Header.Add(header, value)
				}
			}
		}
		if len(req.Header.Values(header)) == 0 {
			for name, value := range call.Headers {
				if strings.EqualFold(name, header) {
					req.Header.Add(header, value)
				}
			}
		}
	}
	req.RemoteAddr = call.Context.Identity.SourceIP
	server, err := configuredRelay(ctx)
	if err != nil {
		return response{Status: http.StatusServiceUnavailable}, nil
	}
	w := httptest.NewRecorder()
	server.ServeHTTP(w, req)
	headers := make(map[string]string)
	for key := range w.Header() {
		headers[key] = w.Header().Get(key)
	}
	return response{Status: w.Code, Headers: headers, Body: w.Body.String()}, nil
}

func configuredRelay(ctx context.Context) (*relay, error) {
	singleton.Lock()
	defer singleton.Unlock()
	if singleton.relay != nil {
		return singleton.relay, nil
	}
	connection := os.Getenv("YDB_CONNECTION_STRING")
	if !strings.HasPrefix(connection, "grpcs://") {
		return nil, errUnavailable
	}
	config := make(map[string]string)
	providers := make(map[string]*providerToken)
	for env := range environments {
		suffix := strings.ToUpper(env)
		apiToken := os.Getenv("CLOUDKIT_" + suffix + "_API_TOKEN")
		keyID := os.Getenv("APNS_" + suffix + "_KEY_ID")
		private := os.Getenv("APNS_" + suffix + "_PRIVATE_KEY")
		if keyID != "" || private != "" {
			provider, err := newProvider(os.Getenv("APNS_TEAM_ID"), keyID, private)
			if err != nil {
				return nil, err
			}
			if apiToken != "" {
				config[env] = apiToken
				providers[env] = provider
			}
		}
	}
	connectCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	db, err := ydb.Open(connectCtx, connection,
		ydb.WithCredentials(&metadataCredentials{client: externalClient(3 * time.Second)}))
	if err != nil {
		return nil, errUnavailable
	}
	cloud := cloudKit{
		client:         externalClient(5 * time.Second),
		identityClient: nonReplayableClient(5 * time.Second),
		apiTokens:      config,
	}
	singleton.relay = &relay{
		store: ydbStore{db}, config: config,
		ck:       cloud,
		identity: cloud.publicIdentity,
		apns:     apns{client: externalClient(3 * time.Second), providers: providers},
		now:      func() time.Time { return time.Now().UTC() },
	}
	if os.Getenv("PUSH_DELIVERY_OBSERVABILITY") == "1" {
		singleton.relay.deliveryLog = ydbStore{db}
	}
	return singleton.relay, nil
}

func knownRoute(path string) bool {
	switch path {
	case "/health", "/v1/config", "/v2/config", "/v1/devices", "/v1/devices/unregister", "/v1/events", "/v1/activities", "/v1/acks", "/v2/rosters/revoke", "/v2/rosters/finalize", "/v2/devices", "/v2/devices/status", "/v2/devices/bootstrap", "/v2/devices/abandon", "/v2/devices/prepare", "/v2/devices/unregister", "/v2/devices/expired", "/v2/devices/fence", "/v2/devices/retire":
		return true
	default:
		return false
	}
}

func (r *relay) ServeHTTP(w http.ResponseWriter, req *http.Request) {
	path := req.URL.Path
	if !knownRoute(path) || (path == "/v1/acks" && r.deliveryLog == nil) {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	ctx := req.Context()
	if path == "/health" || path == "/v1/config" || path == "/v2/config" {
		if req.Method != http.MethodGet {
			w.WriteHeader(http.StatusMethodNotAllowed)
			return
		}
		if path == "/health" {
			ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
			defer cancel()
			err := r.store.transact(ctx, func(tx rows) error {
				var unused string
				_, err := tx.load("health", r.now(), &unused)
				return err
			})
			if err != nil {
				w.WriteHeader(http.StatusServiceUnavailable)
			} else {
				w.WriteHeader(http.StatusOK)
			}
			return
		}
		w.Header().Set("Content-Type", "application/json")
		if path == "/v2/config" {
			config := map[string]string{"deletionProtocol": "2", "finalOwnerRevoke": "1", "expiredExactRegistration": "1"}
			for _, environment := range []string{"sandbox", "production"} {
				if r.config[environment] != "" {
					config[environment] = "available"
				}
			}
			_ = json.NewEncoder(w).Encode(config)
			return
		}
		_ = json.NewEncoder(w).Encode(r.config)
		return
	}
	if req.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	headers := req.Header.Values(installationAuthorizationHeader)
	auth := credentials{source: sourceBucket(req.RemoteAddr), started: r.now()}
	if len(headers) == 1 {
		auth.hash = secretHash(headers[0])
	}
	if auth.hash == "" {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	if versions := req.Header.Values(appVersionHeader); r.deliveryLog != nil && len(versions) == 1 && versionPattern.MatchString(versions[0]) {
		auth.appVersion = versions[0]
	}
	req.Body = http.MaxBytesReader(w, req.Body, bodyLimit)
	defer req.Body.Close()
	err := r.process(req, path, auth)
	switch {
	case err == nil:
		w.WriteHeader(http.StatusNoContent)
	case errors.Is(err, errInvalid):
		w.WriteHeader(http.StatusBadRequest)
	case errors.Is(err, errUnauthorized):
		w.WriteHeader(http.StatusUnauthorized)
	case errors.Is(err, errForbidden):
		w.WriteHeader(http.StatusForbidden)
	case errors.Is(err, errConflict):
		w.WriteHeader(http.StatusConflict)
	case errors.Is(err, errThrottled):
		w.Header().Set("Retry-After", "60")
		w.WriteHeader(http.StatusTooManyRequests)
	default:
		w.WriteHeader(http.StatusServiceUnavailable)
	}
}

func (r *relay) process(req *http.Request, path string, auth credentials) error {
	ctx := req.Context()
	decoder := json.NewDecoder(req.Body)
	decoder.DisallowUnknownFields()
	switch path {
	case "/v2/devices/status":
		var input installationRequest
		if !singleJSON(decoder, &input) || !input.valid() {
			return errInvalid
		}
		return r.authorize(ctx, input, auth, false)
	case "/v2/devices/abandon":
		var input epochBootstrapRequest
		if !singleJSON(decoder, &input) {
			return errInvalid
		}
		return r.abandonEpoch(ctx, input, auth)
	case "/v2/devices/prepare":
		var input devicesRequest
		if !singleJSON(decoder, &input) {
			return errInvalid
		}
		return r.prepareEpochRegistration(ctx, input, auth)
	case "/v2/devices/bootstrap":
		var input epochBootstrapRequest
		if !singleJSON(decoder, &input) {
			return errInvalid
		}
		return r.bootstrapRegistrationEpoch(ctx, input, auth)
	case "/v2/devices/fence":
		var input exactUnregisterRequest
		if !singleJSON(decoder, &input) || !input.installationRequest.valid() || !validDiaryRef(input.Diary) ||
			input.Revision == 0 || !validUUID(input.RegistrationID) || !validUUID(input.OperationID) {
			return errInvalid
		}
		return r.fenceUnconfirmedRegistration(ctx, input, auth)
	case "/v2/devices/retire":
		var input retireInstallationRequest
		if !singleJSON(decoder, &input) || !input.installationRequest.valid() || !validUUID(input.OperationID) {
			return errInvalid
		}
		return r.retireInstallation(ctx, input, auth)
	case "/v2/devices/unregister":
		var input exactUnregisterRequest
		if !singleJSON(decoder, &input) || !input.installationRequest.valid() || !validDiaryRef(input.Diary) ||
			input.Revision == 0 || !validUUID(input.RegistrationID) || !validUUID(input.OperationID) {
			return errInvalid
		}
		if r.deliveryLog != nil {
			b := &deliveryBatch{base: deliveryRow{senderVersion: auth.appVersion}}
			err := r.unregisterExact(context.WithValue(ctx, deliveryBatchKey{}, b), input, auth)
			r.flushDelivery(ctx, b)
			return err
		}
		return r.unregisterExact(ctx, input, auth)
	case "/v2/devices/expired":
		var input exactUnregisterRequest
		if !singleJSON(decoder, &input) || !input.installationRequest.valid() || !validDiaryRef(input.Diary) ||
			input.Revision == 0 || !validUUID(input.RegistrationID) || !validUUID(input.OperationID) ||
			!validUUID(input.EpochID) {
			return errInvalid
		}
		return r.proveExpiredRegistration(ctx, input, auth)
	case "/v2/devices":
		var input devicesRequest
		if !singleJSON(decoder, &input) || !input.valid() || !validUUID(input.RegistrationID) {
			return errInvalid
		}
		return r.register(ctx, input, auth)
	case "/v2/rosters/revoke":
		var input rosterRevocationRequest
		if !singleJSON(decoder, &input) || !input.devicesRequest.valid() {
			return errInvalid
		}
		return r.confirmRosterRevocation(ctx, input, auth)
	case "/v2/rosters/finalize":
		var input rosterRevocationRequest
		if !singleJSON(decoder, &input) || !input.devicesRequest.valid() || !input.FinalDeletion {
			return errInvalid
		}
		return r.finalizeOwnerRoster(ctx, input, auth)
	case "/v1/devices":
		var input devicesRequest
		if !singleJSON(decoder, &input) || !input.valid() || input.RegistrationID != "" {
			return errInvalid
		}
		return r.observeRequest(ctx, path, auth, input.signedRequest, "", "", "", "", "", func(ctx context.Context) error {
			return r.register(ctx, input, auth)
		})
	case "/v1/devices/unregister":
		var input unregisterRequest
		if !singleJSON(decoder, &input) || !input.installationRequest.valid() ||
			(input.DiaryID != "" && !validUUID(input.DiaryID)) {
			return errInvalid
		}
		// The legacy request lacks both family and registration generation.
		if err := r.authorize(ctx, input.installationRequest, auth, false); err != nil {
			return err
		}
		return errConflict
	case "/v1/events":
		var input eventRequest
		if !singleJSON(decoder, &input) || !input.signedRequest.valid() || !input.eventInput.valid(auth.started) {
			return errInvalid
		}
		return r.observeRequest(ctx, path, auth, input.signedRequest, input.EventID, input.MutationID, input.Transition, "", input.Kind, func(ctx context.Context) error {
			return r.event(ctx, input, auth)
		})
	case "/v1/activities":
		var input activitiesRequest
		if !singleJSON(decoder, &input) || !input.valid() {
			return errInvalid
		}
		return r.observeRequest(ctx, path, auth, input.signedRequest, input.EventID, "", "", input.ActivityID, "", func(ctx context.Context) error {
			return r.activity(ctx, input, auth)
		})
	case "/v1/acks":
		var input ackRequest
		if !singleJSON(decoder, &input) || !input.valid(auth.started) {
			return errInvalid
		}
		return r.ack(ctx, input, auth)
	default:
		return errInvalid
	}
}

func singleJSON(decoder *json.Decoder, input any) bool {
	return decoder.Decode(input) == nil && decoder.Decode(new(json.RawMessage)) == io.EOF
}

func sourceBucket(remote string) string {
	if host, _, err := net.SplitHostPort(remote); err == nil {
		remote = host
	}
	ip := net.ParseIP(remote)
	if ip == nil {
		return "unknown"
	}
	if ip.To4() == nil {
		ip = ip.Mask(net.CIDRMask(64, 128))
	}
	return ip.String()
}
