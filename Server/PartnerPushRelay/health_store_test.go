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

func disposableYDB(t *testing.T, schemaFile string) (context.Context, *ydb.Driver) {
	t.Helper()
	dsn := os.Getenv("HEALTH_TEST_YDB_CONNECTION_STRING")
	if dsn == "" {
		t.Skip("set HEALTH_TEST_YDB_CONNECTION_STRING to a disposable local YDB database")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	t.Cleanup(cancel)
	db, err := ydb.Open(ctx, dsn, ydb.WithBalancer(balancers.SingleConn()))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close(context.Background()) })
	schema, err := os.ReadFile(schemaFile)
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

	return ctx, db
}

func TestHealthRepositoryYDB(t *testing.T) {
	ctx, db := disposableYDB(t, "health_schema.sql")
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

	t.Run("deletion fence rollback and finalization", func(t *testing.T) {
		family := uuid.NewString()
		capability := strings.Repeat("a", 64)
		if err := repo.CAS(ctx, family, 0,
			healthSnapshot{Version: 1, Capability: capability, Blob: []byte("encrypted")}, legacy); err != nil {
			t.Fatal(err)
		}
		intent := healthDeletionIntent{OperationID: uuid.NewString(), Mode: "present", Version: 1, Capability: capability}
		firstIntent := intent
		if _, err := repo.PrepareDeletion(ctx, family, intent); err != nil {
			t.Fatal(err)
		}
		if _, err := repo.Load(ctx, family, legacy); !errors.Is(err, errUnavailable) {
			t.Fatalf("pending read must not expose or report the copy missing: %v", err)
		}
		if err := repo.CAS(ctx, family, 1, healthSnapshot{Version: 2, Capability: capability, Blob: []byte("raced")}, legacy); !errors.Is(err, errUnavailable) {
			t.Fatalf("pending write was not fenced: %v", err)
		}
		if _, err := repo.ResolveDeletion(ctx, family, intent.OperationID, capability, false); err != nil {
			t.Fatal(err)
		}
		restored, err := repo.Load(ctx, family, legacy)
		if err != nil || restored.Version != 1 || restored.Capability != capability || restored.DeletionRevision != 2 {
			t.Fatalf("rollback: %+v, %v", restored, err)
		}
		// A delayed publication from before the fence cannot re-enable a guest.
		// The same cancellation receipt must not expire a subsequent publication.
		roster := &storedRoster{IssuedAt: 42, Participants: map[string]string{"guest": "readOnly"}}
		if _, _, err := repo.UpdateRoster(ctx, family, capability, roster, &intent.Revision); !errors.Is(err, errHealthRosterStale) {
			t.Fatalf("stale roster after cancellation: %v", err)
		}
		if _, _, err := repo.UpdateRoster(ctx, family, capability, roster, &restored.DeletionRevision); err != nil {
			t.Fatal(err)
		}
		status, _, err := repo.ReconcileDeletion(ctx, family, intent, false)
		if err != nil || status != "cancelled" {
			t.Fatalf("cancellation status: %q, %v", status, err)
		}
		if _, err := repo.ResolveDeletion(ctx, family, intent.OperationID, capability, false); err != nil {
			t.Fatalf("replayed cancellation: %v", err)
		}
		if _, err := repo.Load(ctx, family, healthAuthorization{guest: "guest"}); err != nil {
			t.Fatalf("replayed cancellation suspended the new guest: %v", err)
		}
		page, err := repo.Changes(ctx, family, 0, 1, legacy)
		if err != nil || len(page) != 1 || string(page[0].Blob) != "encrypted" {
			t.Fatalf("rollback lost encrypted patches: %v", err)
		}
		intent.OperationID, intent.Revision = uuid.NewString(), 2
		if status, _, err := repo.ReconcileDeletion(ctx, family, intent, true); err != nil || status != "abandoned" {
			t.Fatalf("abandon intent: %q, %v", status, err)
		}
		if _, err := repo.PrepareDeletion(ctx, family, intent); !errors.Is(err, errHealthConflict) {
			t.Fatalf("late prepare installed a fence after abandonment: %v", err)
		}
		intent.OperationID = uuid.NewString()
		if _, err := repo.PrepareDeletion(ctx, family, intent); err != nil {
			t.Fatal(err)
		}
		if _, err := repo.ResolveDeletion(ctx, family, intent.OperationID, capability, false); err != nil {
			t.Fatal(err)
		}
		intent.OperationID, intent.Revision = uuid.NewString(), 4
		if _, err := repo.PrepareDeletion(ctx, family, intent); err != nil {
			t.Fatal(err)
		}
		status, _, err = repo.ReconcileDeletion(ctx, family, firstIntent, false)
		if err != nil || status != "cancelled" {
			t.Fatalf("older cancellation receipt was lost: %q, %v", status, err)
		}
		if _, err := repo.ResolveDeletion(ctx, family, firstIntent.OperationID, capability, false); err != nil {
			t.Fatal(err)
		}
		if _, err := repo.Load(ctx, family, legacy); !errors.Is(err, errUnavailable) {
			t.Fatalf("old cancellation changed the newer fence: %v", err)
		}
		if _, err := repo.ResolveDeletion(ctx, family, intent.OperationID, capability, true); err != nil {
			t.Fatal(err)
		}
		if _, err := repo.ResolveDeletion(ctx, family, intent.OperationID, capability, false); !errors.Is(err, errHealthConflict) {
			t.Fatalf("final deletion was cancelled: %v", err)
		}
	})

	t.Run("access-only fence preserves encrypted data", func(t *testing.T) {
		family := uuid.NewString()
		capability := strings.Repeat("a", 64)
		if err := repo.CAS(ctx, family, 0,
			healthSnapshot{Version: 1, Capability: capability, Blob: []byte("encrypted")}, legacy); err != nil {
			t.Fatal(err)
		}
		intent := healthDeletionIntent{OperationID: uuid.NewString(), Mode: "accessOnly"}
		if _, err := repo.PrepareDeletion(ctx, family, intent); err != nil {
			t.Fatal(err)
		}
		if _, err := repo.Load(ctx, family, legacy); !errors.Is(err, errUnavailable) {
			t.Fatalf("pending read was not blocked: %v", err)
		}
		if _, err := repo.ResolveDeletion(ctx, family, intent.OperationID, "", false); err != nil {
			t.Fatal(err)
		}
		intent.OperationID, intent.Revision = uuid.NewString(), 2
		if _, err := repo.PrepareDeletion(ctx, family, intent); err != nil {
			t.Fatal(err)
		}
		if _, err := repo.ResolveDeletion(ctx, family, intent.OperationID, "", true); err != nil {
			t.Fatal(err)
		}
		if err := repo.transact(ctx, func(ctx context.Context, tx table.TransactionActor) error {
			head, err := readHealthHead(ctx, tx, family)
			if err != nil {
				return err
			}
			page, err := readHealthPage(ctx, tx, family, 0, 1)
			if err != nil {
				return err
			}
			if head.Version != 1 || head.Capability != capability || len(page) != 1 || string(page[0].Blob) != "encrypted" {
				t.Fatalf("access-only finalization changed data: head=%+v patches=%d", head, len(page))
			}
			return nil
		}); err != nil {
			t.Fatal(err)
		}
	})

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
			version, found, err := repo.UpdateRoster(ctx, family, "cap", roster, nil)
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
