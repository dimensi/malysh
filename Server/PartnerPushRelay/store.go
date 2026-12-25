package main

import (
	"context"
	"encoding/json"
	"errors"
	"path"
	"time"

	"github.com/ydb-platform/ydb-go-sdk/v3"
	"github.com/ydb-platform/ydb-go-sdk/v3/retry"
	"github.com/ydb-platform/ydb-go-sdk/v3/retry/budget"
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

func deliveryValues(batch []deliveryRow) types.Value {
	values := make([]types.Value, 0, len(batch))
	for _, row := range batch {
		field := types.StructFieldValue
		text, number := types.UTF8Value, types.Int64Value
		values = append(values, types.StructValue(
			field("event_hash", text(row.eventHash)), field("installation_hash", text(row.installationHash)),
			field("row_id", text(row.rowID)), field("diary_hash", text(row.diaryHash)),
			field("mutation_hash", text(row.mutationHash)), field("activity_hash", text(row.activityHash)),
			field("environment", text(row.environment)), field("route", text(row.route)),
			field("stage", text(row.stage)), field("kind", text(row.kind)), field("outcome", text(row.outcome)), field("reason", text(row.reason)),
			field("transition", text(row.transition)), field("push_type", text(row.pushType)), field("action", text(row.action)),
			field("delivery_id", text(row.deliveryID)), field("sender_version", text(row.senderVersion)),
			field("recipient_version", text(row.recipientVersion)), field("server_at", number(row.serverAt)),
			field("observed_at", number(row.observedAt)), field("latency_ms", number(row.latencyMS)), field("status", number(row.status)),
			field("expires", types.TimestampValueFromTime(time.UnixMilli(row.serverAt).Add(deliveryTTL))),
		))
	}
	return types.ListValue(values...)
}

var deliveryNoRetry = table.WithRetryOptions([]retry.Option{retry.WithBudget(budget.Percent(0))})

func (s ydbStore) writeDelivery(ctx context.Context, batch []deliveryRow) error {
	return s.db.Table().BulkUpsert(ctx, path.Join(s.db.Name(), "partner_push_delivery"),
		table.BulkUpsertDataRows(deliveryValues(batch)), deliveryNoRetry)
}

func (s ydbStore) insertAcks(ctx context.Context, batch []deliveryRow) error {
	// An anti-join on the complete primary key in a serializable transaction
	// preserves both original timestamps, including across concurrent retries.
	params := table.NewQueryParameters(table.ValueParam("$batch", deliveryValues(batch)))
	return s.db.Table().DoTx(ctx, func(ctx context.Context, tx table.TransactionActor) error {
		result, err := tx.Execute(ctx, `
			DECLARE $batch AS List<Struct<
				event_hash:Utf8, installation_hash:Utf8, row_id:Utf8, diary_hash:Utf8,
				mutation_hash:Utf8, activity_hash:Utf8, environment:Utf8, route:Utf8, stage:Utf8, kind:Utf8,
				outcome:Utf8, reason:Utf8, transition:Utf8, push_type:Utf8, action:Utf8,
				delivery_id:Utf8, sender_version:Utf8, recipient_version:Utf8, server_at:Int64,
				observed_at:Int64, latency_ms:Int64, status:Int64, expires:Timestamp
			>>;
			UPSERT INTO partner_push_delivery
			SELECT incoming.* FROM AS_TABLE($batch) AS incoming
			LEFT ONLY JOIN partner_push_delivery AS existing
			ON incoming.event_hash = existing.event_hash
			AND incoming.installation_hash = existing.installation_hash
			AND incoming.row_id = existing.row_id;
		`, params)
		if err != nil {
			return err
		}
		return result.Close()
	}, table.WithTxSettings(table.TxSettings(table.WithSerializableReadWrite())))
}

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
		SELECT v FROM partner_push_relay WHERE k = $key AND (expires IS NULL OR expires > $now);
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
	var expiry *time.Time
	if !expires.IsZero() {
		expiry = &expires
	}
	result, err := r.tx.Execute(r.ctx, `
		DECLARE $key AS Utf8;
		DECLARE $value AS Utf8;
		DECLARE $expires AS Timestamp?;
		UPSERT INTO partner_push_relay (k, v, expires) VALUES ($key, $value, $expires);
	`, table.NewQueryParameters(
		table.ValueParam("$key", types.UTF8Value(key)),
		table.ValueParam("$value", types.UTF8Value(string(data))),
		table.ValueParam("$expires", types.NullableTimestampValueFromTime(expiry)),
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
