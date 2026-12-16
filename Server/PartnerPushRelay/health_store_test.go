package main

import (
	"bytes"
	"context"
	"errors"
	"os"
	"strings"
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
	for _, statement := range strings.Split(string(schema), ";") {
		statement = strings.TrimSpace(statement)
		if statement == "" {
			continue
		}
		if err := db.Table().Do(ctx, func(ctx context.Context, session table.Session) error {
			return session.ExecuteSchemeQuery(ctx, statement)
		}, table.WithIdempotent()); err != nil {
			t.Fatal(err)
		}
	}

	repo := ydbHealthRepository{db}
	family := uuid.NewString()
	legacy := healthAuthorization{}
	got, err := repo.Load(ctx, family, legacy)
	if err != nil || got.Version != 0 || got.Capability != "" || got.Blob != nil {
		t.Fatalf("missing snapshot: version=%d, size=%d, err=%v", got.Version, len(got.Blob), err)
	}

	blob := bytes.Repeat([]byte{0xff, 0x00}, 1_000_000)
	start := make(chan struct{})
	outcomes := make(chan error, 2)
	for _, capability := range []string{"first", "second"} {
		go func() {
			<-start
			outcomes <- repo.CAS(ctx, family, 0, healthSnapshot{Version: 1, Capability: capability, Blob: blob}, legacy)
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
	got, err = repo.Load(ctx, family, legacy)
	if err != nil || got.Version != 1 || (got.Capability != "first" && got.Capability != "second") || got.Blob != nil {
		t.Fatalf("head: version=%d, size=%d, err=%v", got.Version, len(got.Blob), err)
	}
	if err := repo.CAS(ctx, family, 1, healthSnapshot{Version: 2, Capability: got.Capability, Blob: []byte("delta")}, legacy); err != nil {
		t.Fatal(err)
	}
	page, err := repo.Changes(ctx, family, 0, 2, legacy)
	if err != nil || len(page) != 1 || page[0].Version != 1 || !page[0].Reset || !bytes.Equal(page[0].Blob, blob) {
		t.Fatalf("first page: rows=%d, err=%v", len(page), err)
	}
	page, err = repo.Changes(ctx, family, 1, 2, legacy)
	if err != nil || len(page) != 1 || page[0].Version != 2 || page[0].Reset || string(page[0].Blob) != "delta" {
		t.Fatalf("second page: rows=%d, err=%v", len(page), err)
	}

	if err := repo.CAS(ctx, family, 2, healthSnapshot{Version: 3, Capability: "rotated", Blob: []byte("baseline"), Reset: true}, legacy); err != nil {
		t.Fatal(err)
	}
	if _, err := repo.Changes(ctx, family, 0, 2, legacy); !errors.Is(err, errHealthConflict) {
		t.Fatalf("changes with old head: %v", err)
	}
	page, err = repo.Changes(ctx, family, 0, 3, legacy)
	if err != nil || len(page) != 1 || page[0].Version != 3 || !page[0].Reset || string(page[0].Blob) != "baseline" {
		t.Fatalf("rotated page: rows=%d, err=%v", len(page), err)
	}

	if err := repo.CAS(ctx, family, 3, healthSnapshot{Version: 4}, legacy); err != nil {
		t.Fatal(err)
	}
	if err := repo.CAS(ctx, family, 3, healthSnapshot{Version: 4, Capability: "stale", Blob: blob}, legacy); !errors.Is(err, errHealthConflict) {
		t.Fatalf("stale write after erase: %v", err)
	}
	if err := repo.CAS(ctx, family, 4, healthSnapshot{Version: 5, Capability: "oversized", Blob: make([]byte, len(blob)+1)}, legacy); err == nil {
		t.Fatal("accepted an oversized snapshot")
	}
	got, err = repo.Load(ctx, family, legacy)
	if err != nil || got.Version != 4 || got.Capability != "" || len(got.Blob) != 0 {
		t.Fatalf("tombstone: version=%d, size=%d, err=%v", got.Version, len(got.Blob), err)
	}
	if page, err := repo.Changes(ctx, family, 0, 4, legacy); err != nil || len(page) != 0 {
		t.Fatalf("erased page: rows=%d, err=%v", len(page), err)
	}

	t.Run("roster fence and revocation between load and transaction", func(t *testing.T) {
		family := uuid.NewString()
		ownerHash, guestHash := digest("sandbox", stubHealthOwner), digest("sandbox", stubHealthWriter)
		full := &storedRoster{IssuedAt: 1, Participants: map[string]string{ownerHash: "owner", guestHash: "readWrite"}}
		reduced := &storedRoster{IssuedAt: 2, Participants: map[string]string{ownerHash: "owner"}}
		owner := healthAuthorization{roster: full}
		guest := healthAuthorization{guest: guestHash}
		if _, err := repo.Load(ctx, family, guest); !errors.Is(err, healthRosterExpired) {
			t.Fatalf("guest without roster: %v", err)
		}
		if err := repo.CAS(ctx, family, 0, healthSnapshot{Version: 1, Capability: "cap", Blob: []byte("copy")}, owner); err != nil {
			t.Fatal(err)
		}
		head, err := repo.Load(ctx, family, guest)
		if err != nil || head.Version != 1 {
			t.Fatalf("guest before revocation: version %d, %v", head.Version, err)
		}
		update := func(roster *storedRoster, expected error) {
			t.Helper()
			version, found, err := repo.UpdateRoster(ctx, family, "cap", roster)
			if !errors.Is(err, expected) || !found || version != head.Version {
				t.Fatalf("update roster: version %d, found %t, %v; want %v", version, found, err, expected)
			}
		}
		same := *full
		same.IssuedAt++
		update(&same, nil)
		update(full, errHealthRosterStale)
		reduced.IssuedAt = same.IssuedAt + 1
		update(reduced, nil)
		if _, err := repo.Changes(ctx, family, 0, head.Version, guest); !errors.Is(err, healthRevoked) {
			t.Fatalf("guest changes after intervening revocation: %v", err)
		}
		guest.write = true
		next := healthSnapshot{Version: head.Version + 1, Capability: "cap", Blob: []byte("patch")}
		if err := repo.CAS(ctx, family, head.Version, next, guest); !errors.Is(err, healthRevoked) {
			t.Fatalf("guest CAS after intervening revocation: %v", err)
		}
		update(full, errHealthRosterStale)
		equal := *full
		equal.IssuedAt = reduced.IssuedAt
		update(&equal, errHealthRosterStale)
		update(nil, nil)
		update(nil, nil)
		equal.IssuedAt++
		update(&equal, healthRevoked)
		if _, err := repo.Changes(ctx, family, head.Version, head.Version, healthAuthorization{roster: &equal}); err != nil {
			t.Fatalf("owner poll after full revocation: %v", err)
		}
		if _, err := repo.Load(ctx, family, guest); !errors.Is(err, healthRevoked) {
			t.Fatalf("owner poll revived tombstone: %v", err)
		}
		page, err := repo.Changes(ctx, family, 0, head.Version, legacy)
		if err != nil || len(page) != 1 || string(page[0].Blob) != "copy" {
			t.Fatalf("revocation modified copy: %v, %v", page, err)
		}
	})
}
