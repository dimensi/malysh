package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/ydb-platform/ydb-go-sdk/v3"
	"github.com/ydb-platform/ydb-go-sdk/v3/table"
)

func main() {
	switch {
	case len(os.Args) == 3 && os.Args[1] == "--metadata":
		if err := applySchema(os.Args[2], metadataToken); err != nil {
			fmt.Println(`{"statusCode":500,"body":"schema failed"}`)
			return
		}
		fmt.Println(`{"statusCode":200,"body":"schema applied"}`)
	case len(os.Args) == 2:
		if err := applySchema(os.Args[1], stdinToken); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	default:
		fmt.Fprintln(os.Stderr, "usage: health-schema [--metadata] path/to/health_schema.sql")
		os.Exit(1)
	}
}

func stdinToken(_ context.Context) (string, error) {
	input, err := io.ReadAll(os.Stdin)
	if err != nil {
		return "", fmt.Errorf("read IAM token: %w", err)
	}
	token := strings.TrimSpace(string(input))
	if token == "" {
		return "", errors.New("missing IAM token on stdin")
	}

	return token, nil
}

func metadataToken(ctx context.Context) (string, error) {
	const endpoint = "http://169.254.169.254/computeMetadata/v1/instance/service-accounts/default/token"
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("Metadata-Flavor", "Google")
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.Proxy = nil
	defer transport.CloseIdleConnections()
	client := http.Client{
		Transport:     transport,
		Timeout:       3 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	res, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return "", fmt.Errorf("metadata token status %d", res.StatusCode)
	}
	var body struct {
		AccessToken string `json:"access_token"`
	}
	if err := json.NewDecoder(res.Body).Decode(&body); err != nil {
		return "", err
	}
	if body.AccessToken == "" {
		return "", errors.New("metadata token is empty")
	}

	return body.AccessToken, nil
}

func applySchema(filename string, readToken func(context.Context) (string, error)) error {
	dsn := os.Getenv("YDB_CONNECTION_STRING")
	if !strings.HasPrefix(dsn, "grpcs://") {
		return errors.New("YDB_CONNECTION_STRING must use grpcs")
	}

	schema, err := os.ReadFile(filename)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	token, err := readToken(ctx)
	if err != nil {
		return err
	}

	db, err := ydb.Open(ctx, dsn, ydb.WithAccessTokenCredentials(token))
	if err != nil {
		return fmt.Errorf("open sandbox YDB: %w", err)
	}
	defer func() {
		closeCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = db.Close(closeCtx)
	}()

	// This file contains only semicolon-delimited CREATE TABLE IF NOT EXISTS
	// statements. Apply one at a time so a partial run can be retried.
	for i, statement := range strings.Split(string(schema), ";") {
		statement = strings.TrimSpace(statement)
		if statement == "" {
			continue
		}
		if err := db.Table().Do(ctx, func(ctx context.Context, session table.Session) error {
			return session.ExecuteSchemeQuery(ctx, statement)
		}, table.WithIdempotent()); err != nil {
			return fmt.Errorf("apply sandbox schema statement %d: %w", i+1, err)
		}
	}

	return nil
}
