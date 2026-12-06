package main

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/ydb-platform/ydb-go-sdk/v3"
	"github.com/ydb-platform/ydb-go-sdk/v3/table"
	"github.com/ydb-platform/ydb-go-sdk/v3/table/types"
)

type rowStore interface {
	transact(context.Context, func(rows) error) error
}

type rows interface {
	load(key string, now time.Time, into any) (bool, error)
	save(key string, expires time.Time, value any) error
	remove(key string) error
}

type ydbStore struct{ db *ydb.Driver }

func (s ydbStore) transact(ctx context.Context, f func(rows) error) error {
	return s.db.Table().DoTx(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		return f(ydbRows{ctx, tx})
	}, table.WithTxSettings(table.TxSettings(table.WithSerializableReadWrite())))
}

type ydbRows struct {
	ctx context.Context
	tx  table.TransactionActor
}

func (r ydbRows) load(key string, now time.Time, into any) (bool, error) {
	result, err := r.tx.Execute(r.ctx, `
		DECLARE $key AS Utf8;
		DECLARE $now AS Timestamp;
		SELECT v FROM partner_push_relay WHERE k = $key AND expires > $now;
	`, table.NewQueryParameters(
		table.ValueParam("$key", types.UTF8Value(key)),
		table.ValueParam("$now", types.TimestampValueFromTime(now)),
	))
	if err != nil {
		return false, err
	}
	defer result.Close()
	if !result.NextResultSet(r.ctx) || !result.NextRow() {
		return false, result.Err()
	}
	var data string
	if err := result.ScanWithDefaults(&data); err != nil {
		return false, err
	}
	if err := json.Unmarshal([]byte(data), into); err != nil {
		return false, errors.New("invalid relay row")
	}
	return true, result.Err()
}

func (r ydbRows) save(key string, expires time.Time, value any) error {
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
	result, err := r.tx.Execute(r.ctx, `
		DECLARE $key AS Utf8;
		DECLARE $value AS Utf8;
		DECLARE $expires AS Timestamp;
		UPSERT INTO partner_push_relay (k, v, expires) VALUES ($key, $value, $expires);
	`, table.NewQueryParameters(
		table.ValueParam("$key", types.UTF8Value(key)),
		table.ValueParam("$value", types.UTF8Value(string(data))),
		table.ValueParam("$expires", types.TimestampValueFromTime(expires)),
	))
	if err != nil {
		return err
	}
	return result.Close()
}

func (r ydbRows) remove(key string) error {
	result, err := r.tx.Execute(r.ctx, `
		DECLARE $key AS Utf8;
		DELETE FROM partner_push_relay WHERE k = $key;
	`, table.NewQueryParameters(table.ValueParam("$key", types.UTF8Value(key))))
	if err != nil {
		return err
	}
	return result.Close()
}
