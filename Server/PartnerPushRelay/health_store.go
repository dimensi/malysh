package main

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"strings"
	"time"

	"github.com/ydb-platform/ydb-go-sdk/v3"
	"github.com/ydb-platform/ydb-go-sdk/v3/table"
	"github.com/ydb-platform/ydb-go-sdk/v3/table/types"
)

const (
	healthPageBytes = 1_900_000
	healthPageRows  = 100
)

type ydbHealthRepository struct{ db *ydb.Driver }

func openHealthRepository(ctx context.Context) (healthRepository, func(), error) {
	connection := os.Getenv("YDB_CONNECTION_STRING")
	if !strings.HasPrefix(connection, "grpcs://") {
		return nil, nil, errUnavailable
	}

	connectCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	db, err := ydb.Open(connectCtx, connection,
		ydb.WithCredentials(&metadataCredentials{client: externalClient(3 * time.Second)}))
	if err != nil {
		return nil, nil, errUnavailable
	}

	return ydbHealthRepository{db}, func() {
		closeCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = db.Close(closeCtx)
	}, nil
}

func (r ydbHealthRepository) transact(ctx context.Context, op table.TxOperation) error {
	return r.db.Table().DoTx(ctx, op, table.WithTxSettings(table.TxSettings(table.WithSerializableReadWrite())))
}

func readHealthHead(ctx context.Context, tx table.TransactionActor, family string) (healthSnapshot, error) {
	result, err := tx.Execute(ctx, `
		DECLARE $family AS Utf8;
		SELECT version, capability FROM health_heads WHERE family = $family;
	`, table.NewQueryParameters(table.ValueParam("$family", types.UTF8Value(family))))
	if err != nil {
		return healthSnapshot{}, err
	}
	defer result.Close()

	var head healthSnapshot
	if result.NextResultSet(ctx) && result.NextRow() {
		if err := result.ScanWithDefaults(&head.Version, &head.Capability); err != nil {
			return healthSnapshot{}, err
		}
	}

	return head, result.Err()
}

func (r ydbHealthRepository) Load(ctx context.Context, family string, auth healthAuthorization) (healthSnapshot, error) {
	var head healthSnapshot
	err := r.transact(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		state, err := checkHealthAccess(ctx, tx, family, auth)
		if err != nil {
			return err
		}
		head, err = readHealthHead(ctx, tx, family)
		head.DeletionRevision = state.DeletionRevision
		return err
	})
	if err != nil {
		return healthSnapshot{}, err
	}

	return head, nil
}

func (r ydbHealthRepository) CAS(ctx context.Context, family string, expected int64, next healthSnapshot, auth healthAuthorization) error {
	if len(next.Blob) > healthBlobLimit {
		return errors.New("health patch too large")
	}

	return r.transact(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		if _, err := checkHealthAccess(ctx, tx, family, auth); err != nil {
			return err
		}
		head, err := readHealthHead(ctx, tx, family)
		if err != nil {
			return err
		}
		if head.Version != expected {
			return errHealthConflict
		}

		reset := next.Reset || head.Capability != next.Capability
		erase := next.Capability == ""
		if auth.roster != nil {
			if err := confirmHealthRoster(ctx, tx, family, auth.roster, auth.rosterRevision, erase, false); err != nil {
				return err
			}
		}
		familyParam := table.ValueParam("$family", types.UTF8Value(family))
		if reset || erase {
			if err := executeHealthWrite(ctx, tx, `
				DECLARE $family AS Utf8;
				DELETE FROM health_patches WHERE family = $family;
			`, table.NewQueryParameters(familyParam)); err != nil {
				return err
			}
		}
		versionParam := table.ValueParam("$version", types.Int64Value(next.Version))
		if !erase {
			if err := executeHealthWrite(ctx, tx, `
				DECLARE $family AS Utf8;
				DECLARE $version AS Int64;
				DECLARE $reset AS Bool;
				DECLARE $blob AS String;
				UPSERT INTO health_patches (family, version, reset, blob)
				VALUES ($family, $version, $reset, $blob);
			`, table.NewQueryParameters(familyParam, versionParam,
				table.ValueParam("$reset", types.BoolValue(reset)),
				table.ValueParam("$blob", types.BytesValue(next.Blob)),
			)); err != nil {
				return err
			}
		}

		return executeHealthWrite(ctx, tx, `
			DECLARE $family AS Utf8;
			DECLARE $version AS Int64;
			DECLARE $capability AS Utf8;
			UPSERT INTO health_heads (family, version, capability) VALUES ($family, $version, $capability);
		`, table.NewQueryParameters(familyParam, versionParam,
			table.ValueParam("$capability", types.UTF8Value(next.Capability)),
		))
	})
}

func executeHealthWrite(ctx context.Context, tx table.TransactionActor, query string, params *table.QueryParameters) error {
	result, err := tx.Execute(ctx, query, params)
	if err != nil {
		return err
	}

	return result.Close()
}

func (r ydbHealthRepository) Changes(ctx context.Context, family string, after, head int64, auth healthAuthorization) ([]healthSnapshot, error) {
	var patches []healthSnapshot
	err := r.transact(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		patches = nil
		if _, err := checkHealthAccess(ctx, tx, family, auth); err != nil {
			return err
		}
		current, err := readHealthHead(ctx, tx, family)
		if err != nil {
			return err
		}
		if current.Version != head {
			return errHealthConflict
		}
		if current.Capability == "" {
			return nil
		}
		if after < head {
			patches, err = readHealthPage(ctx, tx, family, after, head)
			if err != nil || len(patches) == 0 {
				return err
			}
		}
		if auth.roster != nil {
			return confirmHealthRoster(ctx, tx, family, auth.roster, auth.rosterRevision, false, false)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}

	return patches, nil
}

func readHealthPage(ctx context.Context, tx table.TransactionActor, family string, after, head int64) ([]healthSnapshot, error) {
	last, err := healthPageEnd(ctx, tx, family, after, head)
	if err != nil || last == after {
		return nil, err
	}
	result, err := tx.Execute(ctx, `
			DECLARE $family AS Utf8;
			DECLARE $after AS Int64;
			DECLARE $last AS Int64;
			SELECT version, reset, blob FROM health_patches
			WHERE family = $family AND version > $after AND version <= $last
			ORDER BY version;
	`, table.NewQueryParameters(
		table.ValueParam("$family", types.UTF8Value(family)),
		table.ValueParam("$after", types.Int64Value(after)),
		table.ValueParam("$last", types.Int64Value(last)),
	))
	if err != nil {
		return nil, err
	}
	defer result.Close()

	var patches []healthSnapshot
	if result.NextResultSet(ctx) {
		for result.NextRow() {
			var patch healthSnapshot
			if err := result.ScanWithDefaults(&patch.Version, &patch.Reset, &patch.Blob); err != nil {
				return nil, err
			}
			patches = append(patches, patch)
		}
	}
	return patches, result.Err()
}

func (r ydbHealthRepository) UpdateRoster(ctx context.Context, family, capability string, roster *storedRoster, revision *uint64) (int64, bool, error) {
	var head healthSnapshot
	err := r.transact(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		if _, err := checkHealthAccess(ctx, tx, family, healthAuthorization{}); err != nil {
			return err
		}
		var err error
		head, err = readHealthHead(ctx, tx, family)
		if err != nil || head.Capability == "" {
			return err
		}
		if !matchesHealthCapability(capability, head.Capability) {
			return healthWrongCode
		}
		return confirmHealthRoster(ctx, tx, family, roster, revision, false, true)
	})
	return head.Version, head.Capability != "", err
}

func writeHealthHead(ctx context.Context, tx table.TransactionActor, family string, head healthSnapshot) error {
	return executeHealthWrite(ctx, tx, `
		DECLARE $family AS Utf8;
		DECLARE $version AS Int64;
		DECLARE $capability AS Utf8;
		UPSERT INTO health_heads (family, version, capability) VALUES ($family, $version, $capability);
	`, table.NewQueryParameters(
		table.ValueParam("$family", types.UTF8Value(family)),
		table.ValueParam("$version", types.Int64Value(head.Version)),
		table.ValueParam("$capability", types.UTF8Value(head.Capability)),
	))
}

func (r ydbHealthRepository) PrepareDeletion(ctx context.Context, family string, intent healthDeletionIntent) (healthSnapshot, error) {
	var result healthSnapshot
	err := r.transact(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		state, err := readHealthRoster(ctx, tx, family)
		if err != nil {
			return err
		}
		head, err := readHealthHead(ctx, tx, family)
		if err != nil {
			return err
		}
		if err := loadHealthDeletionReceipt(ctx, tx, family, intent.OperationID, &state); err != nil {
			return err
		}
		next, resultHead, err := beginHealthDeletion(state, head, intent)
		if err != nil {
			return err
		}
		if resultHead.Version != head.Version || resultHead.Capability != head.Capability {
			if err := writeHealthHead(ctx, tx, family, resultHead); err != nil {
				return err
			}
		}
		if err := writeHealthRoster(ctx, tx, family, next); err != nil {
			return err
		}
		result = resultHead
		result.DeletionRevision = next.DeletionRevision
		return nil
	})
	return result, err
}

func (r ydbHealthRepository) ResolveDeletion(ctx context.Context, family, operationID, capability string, commit bool) (healthSnapshot, error) {
	var result healthSnapshot
	err := r.transact(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		state, err := readHealthRoster(ctx, tx, family)
		if err != nil {
			return err
		}
		head, err := readHealthHead(ctx, tx, family)
		if err != nil {
			return err
		}
		if err := loadHealthDeletionReceipt(ctx, tx, family, operationID, &state); err != nil {
			return err
		}
		next, resultHead, err := resolveHealthDeletion(state, head, operationID, capability, commit)
		if err != nil {
			return err
		}
		if commit && state.Deletion != nil && state.Deletion.Mode == "present" {
			if err := executeHealthWrite(ctx, tx, `
				DECLARE $family AS Utf8;
				DELETE FROM health_patches WHERE family = $family;
			`, table.NewQueryParameters(table.ValueParam("$family", types.UTF8Value(family)))); err != nil {
				return err
			}
		}
		if resultHead.Version != head.Version || resultHead.Capability != head.Capability {
			if err := writeHealthHead(ctx, tx, family, resultHead); err != nil {
				return err
			}
		}
		if receipt, exists := next.DeletionReceipts[operationID]; exists {
			if err := writeHealthDeletionReceipt(ctx, tx, family, receipt); err != nil {
				return err
			}
		}
		if err := writeHealthRoster(ctx, tx, family, next); err != nil {
			return err
		}
		result = resultHead
		result.DeletionRevision = next.DeletionRevision
		return nil
	})
	return result, err
}

func (r ydbHealthRepository) ReconcileDeletion(ctx context.Context, family string, intent healthDeletionIntent, abandon bool) (string, healthSnapshot, error) {
	var status string
	var result healthSnapshot
	err := r.transact(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		state, err := readHealthRoster(ctx, tx, family)
		if err != nil {
			return err
		}
		head, err := readHealthHead(ctx, tx, family)
		if err != nil {
			return err
		}
		if err := loadHealthDeletionReceipt(ctx, tx, family, intent.OperationID, &state); err != nil {
			return err
		}
		var receipt *healthDeletionReceipt
		status, receipt, err = reconcileHealthDeletion(state, head, intent, abandon)
		if err != nil {
			return err
		}
		result = head
		result.DeletionRevision = state.DeletionRevision
		if receipt != nil {
			return writeHealthDeletionReceipt(ctx, tx, family, *receipt)
		}
		return nil
	})
	return status, result, err
}

func healthDeletionReceiptKey(family, operationID string) string {
	return "deletion-receipt/" + digest(family, operationID)
}

func loadHealthDeletionReceipt(ctx context.Context, tx table.TransactionActor, family, operationID string, state *healthRosterState) error {
	result, err := tx.Execute(ctx, `
		DECLARE $family AS Utf8;
		SELECT roster FROM health_rosters WHERE family = $family;
	`, table.NewQueryParameters(table.ValueParam("$family", types.UTF8Value(healthDeletionReceiptKey(family, operationID)))))
	if err != nil {
		return err
	}
	defer result.Close()
	if result.NextResultSet(ctx) && result.NextRow() {
		var body []byte
		var receipt healthDeletionReceipt
		if err := result.ScanWithDefaults(&body); err != nil {
			return err
		}
		if err := json.Unmarshal(body, &receipt); err != nil || receipt.OperationID != operationID {
			return errUnavailable
		}
		state.DeletionReceipts = map[string]healthDeletionReceipt{operationID: receipt}
	}
	return result.Err()
}

func writeHealthDeletionReceipt(ctx context.Context, tx table.TransactionActor, family string, receipt healthDeletionReceipt) error {
	body, err := json.Marshal(receipt)
	if err != nil {
		return err
	}
	return executeHealthWrite(ctx, tx, `
		DECLARE $family AS Utf8;
		DECLARE $expires AS Int64;
		DECLARE $roster AS String;
		UPSERT INTO health_rosters (family, expires_at, roster) VALUES ($family, $expires, $roster);
	`, table.NewQueryParameters(
		table.ValueParam("$family", types.UTF8Value(healthDeletionReceiptKey(family, receipt.OperationID))),
		table.ValueParam("$expires", types.Int64Value(0)),
		table.ValueParam("$roster", types.BytesValue(body)),
	))
}

func readHealthRoster(ctx context.Context, tx table.TransactionActor, family string) (healthRosterState, error) {
	result, err := tx.Execute(ctx, `
		DECLARE $family AS Utf8;
		SELECT expires_at, roster FROM health_rosters WHERE family = $family;
	`, table.NewQueryParameters(table.ValueParam("$family", types.UTF8Value(family))))
	if err != nil {
		return healthRosterState{}, err
	}
	defer result.Close()

	var state healthRosterState
	if result.NextResultSet(ctx) && result.NextRow() {
		var body []byte
		if err := result.ScanWithDefaults(&state.ExpiresAt, &body); err != nil {
			return healthRosterState{}, err
		}
		if err := json.Unmarshal(body, &state); err != nil {
			return healthRosterState{}, err
		}
	}
	return state, result.Err()
}

func checkHealthAccess(ctx context.Context, tx table.TransactionActor, family string, auth healthAuthorization) (healthRosterState, error) {
	state, err := readHealthRoster(ctx, tx, family)
	if err != nil {
		return state, err
	}
	// Pending deletion must look like a temporary failure to every existing
	// client. A missing-copy reply would make clients discard their keys.
	if state.Deletion != nil {
		return state, errUnavailable
	}
	if auth.guest != "" {
		return state, auth.checkGuest(state, time.Now())
	}
	return state, nil
}

func confirmHealthRoster(ctx context.Context, tx table.TransactionActor, family string, incoming *storedRoster, revision *uint64, erase, explicit bool) error {
	current, err := readHealthRoster(ctx, tx, family)
	if err != nil {
		return err
	}
	next, err := current.confirm(incoming, revision, time.Now(), erase, explicit)
	if err != nil {
		return err
	}
	if current.IssuedAt == next.IssuedAt && current.ExpiresAt == next.ExpiresAt &&
		sameParticipants(current.storedRoster, next.storedRoster) {
		return nil
	}
	return writeHealthRoster(ctx, tx, family, next)
}

func writeHealthRoster(ctx context.Context, tx table.TransactionActor, family string, state healthRosterState) error {
	body, err := json.Marshal(state)
	if err != nil {
		return err
	}
	return executeHealthWrite(ctx, tx, `
		DECLARE $family AS Utf8;
		DECLARE $expires AS Int64;
		DECLARE $roster AS String;
		UPSERT INTO health_rosters (family, expires_at, roster) VALUES ($family, $expires, $roster);
	`, table.NewQueryParameters(
		table.ValueParam("$family", types.UTF8Value(family)),
		table.ValueParam("$expires", types.Int64Value(state.ExpiresAt)),
		table.ValueParam("$roster", types.BytesValue(body)),
	))
}

func healthPageEnd(ctx context.Context, tx table.TransactionActor, family string, after, head int64) (int64, error) {
	// Find the page boundary without fetching blobs that will not be returned.
	result, err := tx.Execute(ctx, `
		DECLARE $family AS Utf8;
		DECLARE $after AS Int64;
		DECLARE $head AS Int64;
		DECLARE $rows AS Uint64;
		SELECT version, LENGTH(blob) AS size FROM health_patches
		WHERE family = $family AND version > $after AND version <= $head
		ORDER BY version LIMIT $rows;
	`, table.NewQueryParameters(
		table.ValueParam("$family", types.UTF8Value(family)),
		table.ValueParam("$after", types.Int64Value(after)),
		table.ValueParam("$head", types.Int64Value(head)),
		table.ValueParam("$rows", types.Uint64Value(healthPageRows)),
	))
	if err != nil {
		return after, err
	}
	defer result.Close()

	last := after
	var total uint32
	if result.NextResultSet(ctx) {
		for result.NextRow() {
			var version int64
			var size uint32
			if err := result.ScanWithDefaults(&version, &size); err != nil {
				return after, err
			}
			if last != after && total+size > healthPageBytes {
				break
			}
			last = version
			total += size
		}
	}

	return last, result.Err()
}
