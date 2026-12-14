package main

import (
	"bytes"
	"context"
	"errors"
	"os"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/ydb-platform/ydb-go-sdk/v3"
	"github.com/ydb-platform/ydb-go-sdk/v3/balancers"
	"github.com/ydb-platform/ydb-go-sdk/v3/table"
)

func TestHealthRepositoryYDB(t *testing.T) {
	dsn := os.Getenv("HEALTH_TEST_YDB_CONNECTION_STRING")
	if dsn == "" {
		t.Skip("set HEALTH_TEST_YDB_CONNECTION_STRING to a disposable local YDB database")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	db, err := ydb.Open(ctx, dsn, ydb.WithBalancer(balancers.SingleConn()))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close(context.Background())
	schema, err := os.ReadFile("health_schema.sql")
	if err != nil {
		t.Fatal(err)
	}
	if err := db.Table().Do(ctx, func(ctx context.Context, session table.Session) error {
		return session.ExecuteSchemeQuery(ctx, string(schema))
	}); err != nil {
		t.Fatal(err)
	}

	repo := ydbHealthRepository{db}
	family := uuid.NewString()
	got, err := repo.Load(ctx, family)
	if err != nil || got.Version != 0 || got.Capability != "" || got.Blob != nil {
		t.Fatalf("missing snapshot: version=%d, size=%d, err=%v", got.Version, len(got.Blob), err)
	}

	blob := bytes.Repeat([]byte{0xff, 0x00}, 1_000_000)
	start := make(chan struct{})
	outcomes := make(chan error, 2)
	for _, capability := range []string{"first", "second"} {
		go func() {
			<-start
			outcomes <- repo.CAS(ctx, family, 0, healthSnapshot{Version: 1, Capability: capability, Blob: blob})
		}()
	}
	close(start)
	first, second := <-outcomes, <-outcomes
	if first != nil {
		first, second = second, first
	}
	if first != nil || !errors.Is(second, errHealthConflict) {
		t.Fatalf("expected one successful CAS and one conflict, got %v and %v", first, second)
	}
	got, err = repo.Load(ctx, family)
	if err != nil || got.Version != 1 || (got.Capability != "first" && got.Capability != "second") || got.Blob != nil {
		t.Fatalf("head: version=%d, size=%d, err=%v", got.Version, len(got.Blob), err)
	}
	if err := repo.CAS(ctx, family, 1, healthSnapshot{Version: 2, Capability: got.Capability, Blob: []byte("delta")}); err != nil {
		t.Fatal(err)
	}
	page, err := repo.Changes(ctx, family, 0, 2)
	if err != nil || len(page) != 1 || page[0].Version != 1 || !page[0].Reset || !bytes.Equal(page[0].Blob, blob) {
		t.Fatalf("first page: rows=%d, err=%v", len(page), err)
	}
	page, err = repo.Changes(ctx, family, 1, 2)
	if err != nil || len(page) != 1 || page[0].Version != 2 || page[0].Reset || string(page[0].Blob) != "delta" {
		t.Fatalf("second page: rows=%d, err=%v", len(page), err)
	}

	if err := repo.CAS(ctx, family, 2, healthSnapshot{Version: 3, Capability: "rotated", Blob: []byte("baseline"), Reset: true}); err != nil {
		t.Fatal(err)
	}
	if _, err := repo.Changes(ctx, family, 0, 2); !errors.Is(err, errHealthConflict) {
		t.Fatalf("changes with old head: %v", err)
	}
	page, err = repo.Changes(ctx, family, 0, 3)
	if err != nil || len(page) != 1 || page[0].Version != 3 || !page[0].Reset || string(page[0].Blob) != "baseline" {
		t.Fatalf("rotated page: rows=%d, err=%v", len(page), err)
	}

	if err := repo.CAS(ctx, family, 3, healthSnapshot{Version: 4}); err != nil {
		t.Fatal(err)
	}
	if err := repo.CAS(ctx, family, 3, healthSnapshot{Version: 4, Capability: "stale", Blob: blob}); !errors.Is(err, errHealthConflict) {
		t.Fatalf("stale write after erase: %v", err)
	}
	if err := repo.CAS(ctx, family, 4, healthSnapshot{Version: 5, Capability: "oversized", Blob: make([]byte, len(blob)+1)}); err == nil {
		t.Fatal("accepted an oversized snapshot")
	}
	got, err = repo.Load(ctx, family)
	if err != nil || got.Version != 4 || got.Capability != "" || len(got.Blob) != 0 {
		t.Fatalf("tombstone: version=%d, size=%d, err=%v", got.Version, len(got.Blob), err)
	}
	if page, err := repo.Changes(ctx, family, 0, 4); err != nil || len(page) != 0 {
		t.Fatalf("erased page: rows=%d, err=%v", len(page), err)
	}
}
