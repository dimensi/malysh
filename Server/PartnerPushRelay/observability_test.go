package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/ydb-platform/ydb-go-sdk/v3/retry"
	"github.com/ydb-platform/ydb-go-sdk/v3/retry/budget"
	"github.com/ydb-platform/ydb-go-sdk/v3/table"
)

type recordedDelivery struct {
	rows   []deliveryRow
	acks   map[string]deliveryRow
	writes int
	fail   bool
}

func (d *recordedDelivery) writeDelivery(ctx context.Context, batch []deliveryRow) error {
	d.writes++
	d.rows = append(d.rows, batch...)
	if d.fail {
		<-ctx.Done()
		return ctx.Err()
	}
	return nil
}

func (d *recordedDelivery) insertAcks(_ context.Context, batch []deliveryRow) error {
	if d.fail {
		return errors.New("synthetic storage failure")
	}
	if d.acks == nil {
		d.acks = make(map[string]deliveryRow)
	}
	for _, row := range batch {
		key := digest(row.eventHash, row.installationHash, row.rowID)
		if _, exists := d.acks[key]; !exists {
			d.acks[key] = row
		}
	}
	return nil
}

func (d *recordedDelivery) find(stage, deliveryID string) deliveryRow {
	for _, row := range d.rows {
		if row.stage == stage && row.deliveryID == deliveryID {
			return row
		}
	}
	return deliveryRow{}
}

func TestDeliveryObservationPrivacyAndFailOpen(t *testing.T) {
	f := newFixture(t, false)
	post(t, f.server, "/v1/acks", struct{}{}, 2, http.StatusNotFound)
	data, err := json.Marshal(f.guest)
	if err != nil {
		t.Fatal(err)
	}
	request := httptest.NewRequest(http.MethodPost, "/v1/devices", bytes.NewReader(data))
	request.Header.Set(installationAuthorizationHeader, authorization(2))
	request.Header.Set(appVersionHeader, "9.9")
	res := httptest.NewRecorder()
	f.server.ServeHTTP(res, request)
	if res.Code != http.StatusNoContent {
		t.Fatalf("registration with flag off: %d", res.Code)
	}
	if err := f.server.store.transact(context.Background(), func(tx rows) error {
		var device registration
		family := digest("sandbox", f.guest.Diary.OwnerRecordName, f.guest.Diary.ZoneName, f.guest.Diary.ShareRecordName)
		found, err := tx.load(deviceKey(family, guestID), f.now, &device)
		if !found || device.AppVersion != "" {
			t.Fatal("flag off did not preserve an unversioned registration")
		}
		return err
	}); err != nil {
		t.Fatal(err)
	}
	end := f.event("sleep", "ended", endID, 0)
	end.End = &end.OccurredAt

	log := &recordedDelivery{}
	f.server.deliveryLog = log
	unknown := end
	unknown.InstallationID = updateID
	post(t, f.server, "/v1/events", unknown, 9, http.StatusUnauthorized)
	if len(log.rows) != 2 || log.rows[1].action != "installation" || log.rows[1].reason != "installation" {
		t.Fatalf("installation rejection was not observed: %+v", log.rows)
	}
	bad := end
	bad.WebAuthToken = "private-CloudKit-token"
	post(t, f.server, "/v1/events", bad, 1, http.StatusForbidden)
	if len(log.rows) != 5 || log.rows[4].action != "membership" || log.rows[4].reason != "forbidden" {
		t.Fatalf("membership rejection was not observed: %+v", log.rows)
	}
	unregistered := end
	unregistered.signedRequest = requestFor(false)
	unregistered.Diary.ID = ownerDiary
	post(t, f.server, "/v1/events", unregistered, 2, http.StatusForbidden)
	if len(log.rows) != 9 || log.rows[8].stage != "registered" || log.rows[8].outcome != "denied" ||
		log.rows[8].reason != "forbidden" {
		t.Fatalf("registration denial was not observed: %+v", log.rows)
	}
	for i, row := range log.rows {
		claimedID := ownerID
		if i < 2 {
			claimedID = unknown.InstallationID
		} else if i >= 5 {
			claimedID = guestID
		}
		if row.installationHash != digest("sandbox", claimedID) || row.eventHash != digest("sandbox", eventID) ||
			row.diaryHash != digest("sandbox", ownerDiary) || row.mutationHash != digest("sandbox", endID) || row.kind != "sleep" {
			t.Fatalf("could not query denial by claimed IDs: %+v", row)
		}
	}

	t.Setenv("PUSH_DELIVERY_OBSERVABILITY", "1")
	singleton.Lock()
	previous := singleton.relay
	singleton.relay = f.server
	singleton.Unlock()
	t.Cleanup(func() {
		singleton.Lock()
		singleton.relay = previous
		singleton.Unlock()
	})
	invoke := func(path string, body any, secret byte, version string) {
		t.Helper()
		data, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		res, err := Handler(context.Background(), invocation{
			Method: http.MethodPost, Query: map[string]string{"route": path}, Body: string(data),
			Headers:      map[string]string{"x-malysh-authorization": authorization(secret)},
			MultiHeaders: map[string][]string{"x-malysh-app-version": {version}},
		})
		if err != nil || res.Status != http.StatusNoContent {
			t.Fatalf("Handler = %+v, %v", res, err)
		}
	}
	invoke("/v1/devices", f.guest, 2, "1.2.3")
	invoke("/v1/devices", f.guest, 2, "v-private-client-value")
	log.fail = true
	invoke("/v1/events", end, 1, "4.5")
	if log.writes != 6 || len(f.push.messages) != 1 {
		t.Fatalf("diagnostics changed the business path: %d batches and %d pushes", log.writes, len(f.push.messages))
	}
	push := f.push.messages[0]
	claim := log.find("claimed", push.deliveryID)
	if !validUUID(push.deliveryID) || push.payload["partnerDeliveryID"] != push.deliveryID ||
		claim.recipientVersion != "1.2.3" || claim.senderVersion != "4.5" || claim.action != "alert" ||
		claim.eventHash != digest("sandbox", eventID) || claim.diaryHash != digest("sandbox", guestDiary) || claim.kind != "sleep" {
		t.Fatalf("incorrect alert claim: %+v", claim)
	}
	foundSkip := false
	for _, row := range log.rows {
		if row.reason == "end_without_activity_token" && row.installationHash == digest("sandbox", ownerID) {
			t.Fatal("author with no remote card was counted as missing an end token")
		}
		foundSkip = foundSkip || (row.stage == "skip" && row.reason == "end_without_activity_token" &&
			row.installationHash == digest("sandbox", guestID))
	}
	if !foundSkip {
		t.Fatal("alert fallback hid missing activity end token")
	}
	rows := fmt.Sprintf("%+v", log.rows)
	for _, secret := range []string{ownerID, guestID, guestDiary, eventID, endID, f.guest.DeviceToken,
		f.guest.PushToStartToken, authorization(1), "private-CloudKit-token", "v-private-client-value", "partnerEvent"} {
		if strings.Contains(rows, secret) {
			t.Fatalf("diagnostic rows leaked a raw request field")
		}
	}
}

func TestUnverifiedDeliveryBudgetSurvivesFreshRelay(t *testing.T) {
	f := newFixture(t, true)
	log := &recordedDelivery{}
	event := f.event("sleep", "created", createID, 0)
	request := func() {
		t.Helper()
		// The bash entrypoint would create a fresh relay but share YDB.
		r := &relay{store: f.server.store, now: f.server.now, deliveryLog: log}
		post(t, r, "/v1/events", event, 9, http.StatusUnauthorized)
	}
	for i := 0; i < serverDeliveryPerSecond/2+1; i++ {
		request()
	}
	if log.writes != serverDeliveryPerSecond/2 {
		t.Fatalf("server budget allowed %d two-row batches in one second", log.writes)
	}
	f.now = f.now.Add(time.Second)
	for i := log.writes; i <= unverifiedDeliveryPerMinute; i++ {
		request()
	}
	if log.writes != unverifiedDeliveryPerMinute {
		t.Fatalf("unverified writes across invocations = %d", log.writes)
	}
	if len(log.rows) != 2*unverifiedDeliveryPerMinute {
		t.Fatalf("unexpected number of attempted denial upserts: %d", len(log.rows))
	}
	for i, row := range log.rows {
		if row.rowID != log.rows[i%2].rowID {
			t.Fatal("repeat denial did not use the same key within the minute")
		}
	}
	f.now = f.now.Truncate(time.Minute).Add(time.Minute)
	request()
	if log.writes != unverifiedDeliveryPerMinute+1 {
		t.Fatal("unverified budget did not reset in the next minute")
	}
}

func TestDeliveryBulkUpsertRetryBudget(t *testing.T) {
	options := table.Options{RetryOptions: []retry.Option{retry.WithBudget(budget.Percent(100))}}
	deliveryNoRetry.ApplyTableOption(&options)
	attempts := 0
	failure := retry.RetryableError(errors.New("synthetic retryable failure"), retry.WithBackoff(retry.TypeNoBackoff))
	err := retry.Retry(context.Background(), func(context.Context) error {
		attempts++
		if attempts == 1 {
			return failure
		}
		return nil
	}, append(options.RetryOptions, retry.WithIdempotent(true))...)
	if attempts != 1 || !errors.Is(err, budget.ErrNoQuota) {
		t.Fatalf("BulkUpsert retry options allowed %d attempts: %v", attempts, err)
	}
}

func TestAckLifecycleReason(t *testing.T) {
	f := newFixture(t, true)
	log := &recordedDelivery{}
	f.server.deliveryLog = log
	// No CloudKit and no stored APNs attempt: only the observation matters here.
	f.server.ck = nil
	card := "opaque ActivityKit ID"
	req := ackRequest{
		installationRequest: f.guest.installationRequest,
		AppVersion:          "1.2.3",
		Acks: []ackInput{{
			EventID: eventID, DiaryID: guestDiary, Stage: "activity_dismissed", Transition: "ended",
			ActivityID: &card, ObservedAt: f.now.UnixMilli(),
		}},
	}
	external := "external"
	req.Acks[0].Reason = &external
	post(t, f.server, "/v1/acks", req, 2, http.StatusNoContent)
	if len(log.acks) != 1 {
		t.Fatalf("stored %d ack rows", len(log.acks))
	}
	for _, row := range log.acks {
		if row.reason != "external" {
			t.Fatalf("lifecycle ack lost its reason: %+v", row)
		}
	}

	// A confirmed account change is a terminal close cause on the same allowlist.
	confirmed := "30000000-0000-4000-8000-000000000005"
	account := "account_changed"
	base := req.Acks[0]
	req.Acks[0] = ackInput{
		EventID: confirmed, DiaryID: guestDiary, Stage: "activity_ended", Transition: "ended",
		ActivityID: &card, ObservedAt: f.now.UnixMilli(), Reason: &account,
	}
	post(t, f.server, "/v1/acks", req, 2, http.StatusNoContent)
	if len(log.acks) != 2 {
		t.Fatalf("stored %d ack rows after the confirmed account change", len(log.acks))
	}
	stored := false
	for _, row := range log.acks {
		if row.eventHash == digest("sandbox", confirmed) && row.reason == "account_changed" {
			stored = true
		}
	}
	if !stored {
		t.Fatal("account_changed ack was not stored with its reason")
	}
	req.Acks[0] = base

	invalid := []func(*ackInput){
		func(a *ackInput) { unknown := "partner_quit"; a.Reason = &unknown },
		func(a *ackInput) {
			stale := "external"
			a.Stage, a.Transition = "activity_stale", "updated"
			a.Reason = &stale
		},
		func(a *ackInput) {
			attempt, content := createID, "external"
			a.Stage, a.DeliveryID, a.Reason = "activity_content", &attempt, &content
		},
	}
	for _, mutate := range invalid {
		req.Acks[0] = base
		mutate(&req.Acks[0])
		post(t, f.server, "/v1/acks", req, 2, http.StatusBadRequest)
	}
	if len(log.acks) != 2 {
		t.Fatalf("rejected ack was stored: %d rows", len(log.acks))
	}
}

func TestAckAuthorizationAndRetry(t *testing.T) {
	f := newExactFixture(t)
	log := &recordedDelivery{}
	f.server.deliveryLog = log
	// No CloudKit and no stored APNs attempt: the observation can arrive first.
	f.server.ck = nil
	attempt, card := createID, "opaque ActivityKit ID"
	req := ackRequest{
		installationRequest: f.guest.installationRequest,
		AppVersion:          "1.2.3",
		Acks: []ackInput{
			{EventID: eventID, DiaryID: guestDiary, Stage: "activity_content", Transition: "ended", DeliveryID: &attempt,
				ActivityID: &card, ObservedAt: f.now.UnixMilli()},
		},
	}
	post(t, f.server, "/v1/acks", req, 1, http.StatusUnauthorized)
	req.Acks[0].DiaryID = ownerDiary
	post(t, f.server, "/v1/acks", req, 2, http.StatusForbidden)
	req.Acks[0].DiaryID = guestDiary

	invalid := []func(*ackInput){
		func(a *ackInput) { a.DeliveryID = nil },
		func(a *ackInput) { a.ActivityID = nil },
		func(a *ackInput) { a.Transition = "unknown" },
		func(a *ackInput) { a.ObservedAt -= (25 * time.Hour).Milliseconds() },
		func(a *ackInput) { a.ObservedAt += (3 * time.Minute).Milliseconds() },
		func(a *ackInput) { a.Stage = "activity_ended" }, // local lifecycle cannot claim deliveryID
		func(a *ackInput) { upper := "ABC00000-0000-4000-8000-000000000000"; a.DeliveryID = &upper },
	}
	a := req.Acks[0]
	for _, mutate := range invalid {
		req.Acks[0] = a
		mutate(&req.Acks[0])
		post(t, f.server, "/v1/acks", req, 2, http.StatusBadRequest)
	}
	req.Acks[0] = a
	other := a
	other.DiaryID = ownerDiary
	req.Acks = append(req.Acks, other)
	post(t, f.server, "/v1/acks", req, 2, http.StatusBadRequest)
	req.Acks = req.Acks[:1]
	if len(log.acks) != 0 {
		t.Fatal("rejected ack was stored")
	}

	log.fail = true
	post(t, f.server, "/v1/acks", req, 2, http.StatusServiceUnavailable)
	log.fail = false
	post(t, f.server, "/v1/acks", req, 2, http.StatusNoContent)
	firstServerAt := f.now.UnixMilli()
	f.now = f.now.Add(time.Second)
	req.Acks[0].ObservedAt++
	post(t, f.server, "/v1/acks", req, 2, http.StatusNoContent)
	if len(log.acks) != 1 {
		t.Fatalf("stored %d ack rows after retry", len(log.acks))
	}
	for _, row := range log.acks {
		if row.observedAt != a.ObservedAt || row.serverAt != firstServerAt || row.deliveryID != attempt ||
			row.activityHash != digest("sandbox", card) || row.stage != "client_ack" || row.action != a.Stage {
			t.Fatalf("incorrect ack row: %+v", row)
		}
	}

	f.now = f.now.Truncate(time.Minute).Add(time.Minute)
	freshRelay := func() *relay {
		return &relay{store: f.server.store, now: f.server.now, deliveryLog: log}
	}
	expectThrottled := func(body ackRequest, secret byte) {
		t.Helper()
		data, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		request := httptest.NewRequest(http.MethodPost, "/v1/acks", bytes.NewReader(data))
		request.Header.Set(installationAuthorizationHeader, authorization(secret))
		res := httptest.NewRecorder()
		freshRelay().ServeHTTP(res, request)
		if res.Code != http.StatusTooManyRequests || res.Header().Get("Retry-After") != "60" {
			t.Fatalf("over-quota ack: status %d, Retry-After %q", res.Code, res.Header().Get("Retry-After"))
		}
	}
	req.Acks = make([]ackInput, 16)
	for batch := 0; batch < 4; batch++ {
		for i := range req.Acks {
			req.Acks[i] = a
			req.Acks[i].EventID = fmt.Sprintf("40000000-0000-4000-8000-%012d", 16*batch+i)
		}
		if batch < 3 {
			post(t, freshRelay(), "/v1/acks", req, 2, http.StatusNoContent)
			if batch == 0 {
				// Another installation shares the second window. A rejected
				// retry on this installation must not spend its minute quota.
				another := req
				another.installationRequest = f.owner.installationRequest
				ownerAck := a
				ownerAck.DiaryID = ownerDiary
				another.Acks = []ackInput{ownerAck}
				expectThrottled(another, 1)
				expectThrottled(req, 2)
			}
			f.now = f.now.Add(time.Second)
		}
	}
	expectThrottled(req, 2)
	if len(log.acks) != 1+3*16 {
		t.Fatalf("over-quota batch was partially stored: %d rows", len(log.acks))
	}
	f.now = f.now.Add(time.Minute)
	post(t, freshRelay(), "/v1/acks", req, 2, http.StatusNoContent)
	if len(log.acks) != 1+4*16 {
		t.Fatalf("quota did not reset next minute: %d rows", len(log.acks))
	}

	post(t, f.server, "/v2/devices/unregister", f.exactUnregister(), 2, http.StatusNoContent)
	post(t, f.server, "/v1/acks", req, 2, http.StatusForbidden)
}
