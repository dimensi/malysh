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
	path := call.Query["route"]
	if len(call.MultiQuery["route"]) > 1 || !knownRoute(path) {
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
	for name, values := range call.MultiHeaders {
		if strings.EqualFold(name, installationAuthorizationHeader) {
			for _, value := range values {
				req.Header.Add(installationAuthorizationHeader, value)
			}
		}
	}
	if len(req.Header.Values(installationAuthorizationHeader)) == 0 {
		for name, value := range call.Headers {
			if strings.EqualFold(name, installationAuthorizationHeader) {
				req.Header.Add(installationAuthorizationHeader, value)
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
	return singleton.relay, nil
}

func knownRoute(path string) bool {
	switch path {
	case "/health", "/v1/config", "/v1/devices", "/v1/devices/unregister", "/v1/events", "/v1/activities":
		return true
	default:
		return false
	}
}

func (r *relay) ServeHTTP(w http.ResponseWriter, req *http.Request) {
	path := req.URL.Path
	if !knownRoute(path) {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	ctx := req.Context()
	if path == "/health" || path == "/v1/config" {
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
		_ = json.NewEncoder(w).Encode(r.config)
		return
	}
	if req.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	headers := req.Header.Values(installationAuthorizationHeader)
	if len(headers) != 1 || secretHash(headers[0]) == "" {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	auth := credentials{hash: secretHash(headers[0]), source: sourceBucket(req.RemoteAddr), started: r.now()}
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
	case "/v1/devices":
		var input devicesRequest
		if !singleJSON(decoder, &input) || !input.valid() {
			return errInvalid
		}
		return r.register(ctx, input, auth)
	case "/v1/devices/unregister":
		var input unregisterRequest
		if !singleJSON(decoder, &input) || !input.installationRequest.valid() ||
			(input.DiaryID != "" && !validUUID(input.DiaryID)) {
			return errInvalid
		}
		return r.unregister(ctx, input, auth)
	case "/v1/events":
		var input eventRequest
		if !singleJSON(decoder, &input) || !input.signedRequest.valid() || !input.eventInput.valid(auth.started) {
			return errInvalid
		}
		return r.event(ctx, input, auth)
	case "/v1/activities":
		var input activitiesRequest
		if !singleJSON(decoder, &input) || !input.valid() {
			return errInvalid
		}
		return r.activity(ctx, input, auth)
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
