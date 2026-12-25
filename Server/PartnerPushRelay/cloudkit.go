package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"time"
)

type shareAccess struct {
	Family   string
	Current  string
	Accepted map[string]bool
	CanWrite bool
	// Cleanup selected from a revoked roster must stop if access is restored.
	RequireRevoked         bool
	CheckCleanupGeneration bool
	CleanupRegistrationID  string
	CleanupRevision        uint64
	CleanupWasRegistered   bool
}

type shareVerifier interface {
	verify(context.Context, signedRequest) (shareAccess, error)
}

type cloudKit struct {
	client    *http.Client
	apiTokens map[string]string
	// identityClient cannot transparently retry a request, so the single-use
	// web auth token of the public identity call is spent at most once.
	identityClient *http.Client
	healthChecks   bool
}

// cloudKitFailure keeps the sentinel HTTP semantics of errUnavailable and
// errForbidden while marking which relay stage produced the error.
type cloudKitFailure struct {
	stage string
	err   error
}

func (f cloudKitFailure) Error() string { return "cloudkit " + f.stage + ": " + f.err.Error() }

func (f cloudKitFailure) Unwrap() error { return f.err }

type ckZone struct {
	Name  string `json:"zoneName"`
	Owner string `json:"ownerRecordName,omitempty"`
}

type ckParticipant struct {
	Identity struct {
		RecordName string `json:"userRecordName"`
	} `json:"userIdentity"`
	Permission string `json:"permission"`
	Type       string `json:"type"`
	Status     string `json:"acceptanceStatus"`
}

func (p ckParticipant) acceptedPrivate() bool {
	return p.Status == "ACCEPTED" && validString(p.Identity.RecordName, 255) &&
		(p.Permission == "READ_ONLY" || p.Permission == "READ_WRITE") &&
		(p.Type == "OWNER" || p.Type == "ADMINISTRATOR" || p.Type == "USER" || p.Type == "PRIVATE_USER")
}

type ckShare struct {
	Name         string          `json:"recordName"`
	Type         string          `json:"recordType"`
	Zone         *ckZone         `json:"zoneID"`
	Deleted      bool            `json:"deleted"`
	Permission   string          `json:"publicPermission"`
	Owner        ckParticipant   `json:"owner"`
	Current      ckParticipant   `json:"currentUserParticipant"`
	Participants []ckParticipant `json:"participants"`
	ErrorCode    string          `json:"serverErrorCode"`
}

func (ck cloudKit) verify(ctx context.Context, input signedRequest) (shareAccess, error) {
	access, err := ck.lookupShare(ctx, input)
	if failure, ok := err.(cloudKitFailure); ok && !ck.healthChecks {
		return access, failure.err
	}
	return access, err
}

func (ck cloudKit) lookupShare(ctx context.Context, input signedRequest) (shareAccess, error) {
	token := ck.apiTokens[input.Environment]
	if token == "" {
		return shareAccess{}, errUnavailable
	}
	env := environments[input.Environment]
	diary := input.Diary
	database := "shared"
	zone := ckZone{Name: diary.ZoneName, Owner: diary.OwnerRecordName}
	if *diary.IsOwner {
		database = "private"
		// The authenticated owner is the implicit owner in their private database.
		zone.Owner = ""
	}
	payload, err := json.Marshal(map[string]any{
		"zoneID":      zone,
		"desiredKeys": []string{},
		"records":     []map[string]any{{"recordName": diary.ShareRecordName, "desiredKeys": []string{}}},
	})
	if err != nil {
		return shareAccess{}, errUnavailable
	}
	u := url.URL{
		Scheme:   "https",
		Host:     "api.apple-cloudkit.com",
		Path:     "/database/1/" + env.container + "/" + env.cloud + "/" + database + "/records/lookup",
		RawQuery: url.Values{"ckAPIToken": {token}, "ckWebAuthToken": {input.WebAuthToken}}.Encode(),
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, u.String(), bytes.NewReader(payload))
	if err != nil {
		return shareAccess{}, errUnavailable
	}
	// CloudKit web auth tokens are single-use. Avoid replay by the Go
	// transport on a stale connection or resend through automatic redirects.
	req.GetBody = nil
	// Close keeps the transport from reusing the connection for a silent retry.
	req.Close = true
	req.Header.Set("Content-Type", "application/json")
	res, err := ck.client.Do(req)
	if err != nil {
		return shareAccess{}, errUnavailable
	}
	defer res.Body.Close()
	if res.StatusCode == http.StatusUnauthorized || res.StatusCode == http.StatusMisdirectedRequest ||
		res.StatusCode == http.StatusTooManyRequests || res.StatusCode >= 500 {
		return shareAccess{}, errUnavailable
	}
	if res.StatusCode != http.StatusOK {
		if !ck.healthChecks {
			return shareAccess{}, errForbidden
		}
		// The body only classifies the denial; it never changes the HTTP outcome.
		const limit = 8 * 1024
		var failure struct {
			ErrorCode string `json:"serverErrorCode"`
		}
		data, err := io.ReadAll(io.LimitReader(res.Body, limit+1))
		check := "cloud_http"
		if err == nil && len(data) <= limit && json.Unmarshal(data, &failure) == nil {
			check = cloudKitCheck(failure.ErrorCode, check)
		}
		return shareAccess{}, cloudKitFailure{stage: check, err: errForbidden}
	}
	var lookup struct {
		Records   []ckShare `json:"records"`
		ErrorCode string    `json:"serverErrorCode"`
	}
	data, err := io.ReadAll(io.LimitReader(res.Body, 128*1024+1))
	if err != nil || len(data) > 128*1024 || json.Unmarshal(data, &lookup) != nil {
		return shareAccess{}, errUnavailable
	}
	if lookup.ErrorCode != "" {
		return shareAccess{}, cloudKitFailure{stage: cloudKitCheck(lookup.ErrorCode, "cloud_record"), err: cloudKitError(lookup.ErrorCode)}
	}
	if len(lookup.Records) != 1 {
		return shareAccess{}, cloudKitFailure{stage: "share_shape", err: errForbidden}
	}
	share := lookup.Records[0]
	if share.ErrorCode != "" {
		return shareAccess{}, cloudKitFailure{stage: cloudKitCheck(share.ErrorCode, "cloud_record"), err: cloudKitError(share.ErrorCode)}
	}
	return share.access(input)
}

func cloudKitCheck(code, fallback string) string {
	switch code {
	case "ACCESS_DENIED":
		return "cloud_access"
	case "UNKNOWN_ITEM", "ZONE_NOT_FOUND":
		return "cloud_missing"
	case "BAD_REQUEST", "INVALID_ARGUMENTS":
		return "cloud_request"
	default:
		return fallback
	}
}

func cloudKitError(code string) error {
	switch code {
	case "AUTHENTICATION_FAILED", "AUTHENTICATION_REQUIRED", "THROTTLED", "INTERNAL_ERROR", "TRY_AGAIN_LATER":
		return errUnavailable
	default:
		return errForbidden
	}
}

type publicUser struct {
	UserRecordName string `json:"userRecordName"`
	ErrorCode      string `json:"serverErrorCode"`
	Reason         string `json:"reason"`
}

// publicIdentity resolves the caller's user record name through the public
// database. The public database stays reachable for accounts with Advanced
// Data Protection, where private and shared database lookups answer
// ACCESS_DENIED, so it authenticates the owner for roster registration.
func (ck cloudKit) publicIdentity(ctx context.Context, environment, webAuthToken string) (string, error) {
	token := ck.apiTokens[environment]
	if token == "" {
		return "", cloudKitFailure{stage: "public-token", err: errUnavailable}
	}
	env := environments[environment]
	u := url.URL{
		Scheme:   "https",
		Host:     "api.apple-cloudkit.com",
		Path:     "/database/1/" + env.container + "/" + env.cloud + "/public/users/current",
		RawQuery: url.Values{"ckAPIToken": {token}, "ckWebAuthToken": {webAuthToken}}.Encode(),
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return "", cloudKitFailure{stage: "public-request", err: errUnavailable}
	}
	// CloudKit web auth tokens are single-use. Avoid replay by the Go
	// transport on a stale connection or resend through automatic redirects.
	req.GetBody = nil
	// A bodyless GET can be transparently retried on a reused connection;
	// closing forces a fresh one so the token is spent at most once.
	req.Close = true
	client := ck.identityClient
	if client == nil {
		client = ck.client
	}
	res, err := client.Do(req)
	if err != nil {
		return "", cloudKitFailure{stage: "public-request", err: errUnavailable}
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		// Consume a bounded error body; its contents are never echoed back.
		data, _ := io.ReadAll(io.LimitReader(res.Body, 8*1024))
		var failure publicUser
		_ = json.Unmarshal(data, &failure)
		if res.StatusCode == http.StatusUnauthorized || res.StatusCode == http.StatusMisdirectedRequest ||
			res.StatusCode == http.StatusTooManyRequests || res.StatusCode >= 500 {
			return "", cloudKitFailure{stage: "public-http", err: errUnavailable}
		}
		if failure.ErrorCode != "" {
			return "", cloudKitFailure{stage: "public-http", err: cloudKitError(failure.ErrorCode)}
		}
		return "", cloudKitFailure{stage: "public-http", err: errForbidden}
	}
	data, err := io.ReadAll(io.LimitReader(res.Body, 8*1024+1))
	if err != nil || len(data) > 8*1024 {
		return "", cloudKitFailure{stage: "public-body", err: errUnavailable}
	}
	var user publicUser
	if json.Unmarshal(data, &user) != nil {
		return "", cloudKitFailure{stage: "public-body", err: errUnavailable}
	}
	if user.ErrorCode != "" {
		return "", cloudKitFailure{stage: "public-body", err: cloudKitError(user.ErrorCode)}
	}
	if user.UserRecordName == "" {
		return "", cloudKitFailure{stage: "public-body", err: errUnavailable}
	}
	return user.UserRecordName, nil
}

func (s ckShare) access(input signedRequest) (shareAccess, error) {
	diary := input.Diary
	if s.Name != diary.ShareRecordName || s.Type != "cloudKit.share" || s.Deleted ||
		s.Permission != "NONE" {
		return shareAccess{}, cloudKitFailure{stage: "share_shape", err: errForbidden}
	}
	if !s.Owner.acceptedPrivate() || s.Owner.Type != "OWNER" ||
		s.Owner.Identity.RecordName != diary.OwnerRecordName {
		return shareAccess{}, cloudKitFailure{stage: "share_owner", err: errForbidden}
	}
	if !s.Current.acceptedPrivate() ||
		(s.Current.Type == "OWNER") != *diary.IsOwner {
		return shareAccess{}, cloudKitFailure{stage: "share_actor", err: errForbidden}
	}
	// Lookup targets the requested zone. When the response carries a zone
	// echo, require it to agree (private lookups may use the default owner).
	if s.Zone != nil && (s.Zone.Name != diary.ZoneName || (s.Zone.Owner != diary.OwnerRecordName &&
		(!*diary.IsOwner || (s.Zone.Owner != "__defaultOwner__" && s.Zone.Owner != "")))) {
		return shareAccess{}, cloudKitFailure{stage: "share_zone", err: errForbidden}
	}
	actor := s.Current.Identity.RecordName
	if (actor == s.Owner.Identity.RecordName) != *diary.IsOwner {
		return shareAccess{}, cloudKitFailure{stage: "share_actor", err: errForbidden}
	}
	accepted := make(map[string]bool)
	seen := make(map[string]bool)
	for _, participant := range s.Participants {
		name := participant.Identity.RecordName
		if name == "" {
			continue
		}
		if seen[name] {
			return shareAccess{}, cloudKitFailure{stage: "share_roster", err: errForbidden}
		}
		seen[name] = true
		if participant.acceptedPrivate() && (participant.Type == "OWNER") == (name == s.Owner.Identity.RecordName) {
			accepted[digest(input.Environment, name)] = true
		}
		if name == actor && (participant.Type != s.Current.Type || participant.Permission != s.Current.Permission) {
			return shareAccess{}, cloudKitFailure{stage: "share_roster", err: errForbidden}
		}
	}
	current := digest(input.Environment, actor)
	if !accepted[current] || !accepted[digest(input.Environment, s.Owner.Identity.RecordName)] {
		return shareAccess{}, cloudKitFailure{stage: "share_roster", err: errForbidden}
	}
	return shareAccess{
		Family:   digest(input.Environment, s.Owner.Identity.RecordName, diary.ZoneName, s.Name),
		Current:  current,
		Accepted: accepted,
		CanWrite: s.Current.Permission == "READ_WRITE",
	}, nil
}

func externalClient(timeout time.Duration) *http.Client {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.Proxy = nil
	transport.ForceAttemptHTTP2 = true
	return &http.Client{
		Transport:     transport,
		Timeout:       timeout,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
}

// nonReplayableClient disables HTTP/2 and connection reuse, so the Go
// transport cannot transparently resend a request whose single-use web auth
// token has already been spent.
func nonReplayableClient(timeout time.Duration) *http.Client {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.Proxy = nil
	transport.ForceAttemptHTTP2 = false
	// Keep the single-use web auth token from being replayed on a reused
	// connection. Pin ALPN to HTTP/1.1 as well: disabling HTTP/2 alone still
	// advertises h2, and CloudKit then answers with HTTP/2 while the
	// transport parses HTTP/1.x.
	tlsConfig := transport.TLSClientConfig
	if tlsConfig == nil {
		tlsConfig = &tls.Config{}
	} else {
		tlsConfig = tlsConfig.Clone()
	}
	tlsConfig.NextProtos = []string{"http/1.1"}
	transport.TLSClientConfig = tlsConfig
	transport.DisableKeepAlives = true
	return &http.Client{
		Transport:     transport,
		Timeout:       timeout,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
}
