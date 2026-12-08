package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"sync"
	"time"
)

const metadataTokenURL = "http://169.254.169.254/computeMetadata/v1/instance/service-accounts/default/token"

type metadataCredentials struct {
	client *http.Client
	mu     sync.Mutex
	token  string
	expiry time.Time
}

func (m *metadataCredentials) Token(ctx context.Context) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.token != "" && time.Now().Before(m.expiry.Add(-time.Minute)) {
		return m.token, nil
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, metadataTokenURL, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("Metadata-Flavor", "Google")
	res, err := m.client.Do(req)
	if err != nil {
		return "", err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return "", fmt.Errorf("metadata token status %d", res.StatusCode)
	}
	var body struct {
		AccessToken string `json:"access_token"`
		ExpiresIn   int    `json:"expires_in"`
	}
	if err := json.NewDecoder(res.Body).Decode(&body); err != nil {
		return "", err
	}
	if body.AccessToken == "" {
		return "", fmt.Errorf("metadata token is empty")
	}
	m.token = body.AccessToken
	m.expiry = time.Now().Add(time.Duration(body.ExpiresIn) * time.Second)
	return m.token, nil
}
