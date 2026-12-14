package main

import (
	"context"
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

func (r ydbHealthRepository) Load(ctx context.Context, family string) (healthSnapshot, error) {
	var head healthSnapshot
	err := r.transact(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		var err error
		head, err = readHealthHead(ctx, tx, family)
		return err
	})
	if err != nil {
		return healthSnapshot{}, err
	}

	return head, nil
}

func (r ydbHealthRepository) CAS(ctx context.Context, family string, expected int64, next healthSnapshot) error {
	if len(next.Blob) > healthBlobLimit {
		return errors.New("health patch too large")
	}

	return r.transact(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		head, err := readHealthHead(ctx, tx, family)
		if err != nil {
			return err
		}
		if head.Version != expected {
			return errHealthConflict
		}

		reset := next.Reset || head.Capability != next.Capability
		erase := next.Capability == ""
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

func (r ydbHealthRepository) Changes(ctx context.Context, family string, after, head int64) ([]healthSnapshot, error) {
	var patches []healthSnapshot
	err := r.transact(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		patches = nil
		current, err := readHealthHead(ctx, tx, family)
		if err != nil {
			return err
		}
		if current.Version != head {
			return errHealthConflict
		}
		if current.Capability == "" || after >= head {
			return nil
		}

		last, err := healthPageEnd(ctx, tx, family, after, head)
		if err != nil || last == after {
			return err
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
			return err
		}
		defer result.Close()
		if result.NextResultSet(ctx) {
			for result.NextRow() {
				var patch healthSnapshot
				if err := result.ScanWithDefaults(&patch.Version, &patch.Reset, &patch.Blob); err != nil {
					return err
				}
				patches = append(patches, patch)
			}
		}

		return result.Err()
	})
	if err != nil {
		return nil, err
	}

	return patches, nil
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
