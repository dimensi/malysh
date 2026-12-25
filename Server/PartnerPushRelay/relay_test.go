package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"math"
	"net/http"
	"net/http/httptest"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

const (
	ownerID    = "10000000-0000-4000-8000-000000000001"
	guestID    = "20000000-0000-4000-8000-000000000001"
	ownerDiary = "10000000-0000-4000-8000-000000000002"
	guestDiary = "20000000-0000-4000-8000-000000000002"
	eventID    = "30000000-0000-4000-8000-000000000001"
	createID   = "30000000-0000-4000-8000-000000000002"
	updateID   = "30000000-0000-4000-8000-000000000003"
	endID      = "30000000-0000-4000-8000-000000000004"
)

type memoryRow struct {
	data    []byte
	expires time.Time
}

type memoryRows map[string]memoryRow

type memoryStore struct {
	mutex sync.Mutex
	rows  memoryRows
}

func (m *memoryStore) transact(ctx context.Context, f func(rows) error) error {
	m.mutex.Lock()
	defer m.mutex.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	copied := make(memoryRows, len(m.rows))
	for k, v := range m.rows {
		copied[k] = v
	}
	if err := f(copied); err != nil {
		return err
	}
	m.rows = copied
	return nil
}

func (m memoryRows) load(key string, now time.Time, into any) (bool, error) {
	row, ok := m[key]
	if !ok || (!row.expires.IsZero() && !row.expires.After(now)) {
		return false, nil
	}
	return true, json.Unmarshal(row.data, into)
}

func (m memoryRows) save(key string, expires time.Time, value any) error {
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
	m[key] = memoryRow{data: data, expires: expires}
	return nil
}

func (m memoryRows) remove(key string) error {
	delete(m, key)
	return nil
}

type stubVerifier struct{ removed bool }

func (v *stubVerifier) verify(_ context.Context, input signedRequest) (shareAccess, error) {
	roster := map[string]bool{"owner": true, "guest": !v.removed}
	if !roster[input.WebAuthToken] {
		return shareAccess{}, errForbidden
	}
	return shareAccess{
		Family: input.Environment + "/family", Current: input.WebAuthToken, Accepted: roster, CanWrite: true,
	}, nil
}

type stubPush struct {
	mutex    sync.Mutex
	messages []notification
	outcomes []pushOutcome
	onSend   func(notification)
}

func (p *stubPush) send(_ context.Context, _ string, push notification) pushOutcome {
	p.mutex.Lock()
	defer p.mutex.Unlock()
	p.messages = append(p.messages, push)
	if p.onSend != nil {
		p.onSend(push)
	}
	if len(p.outcomes) == 0 {
		return pushAccepted
	}
	outcome := p.outcomes[0]
	p.outcomes = p.outcomes[1:]
	return outcome
}

func requestFor(owner bool) signedRequest {
	req := signedRequest{
		installationRequest: installationRequest{Environment: "sandbox", InstallationID: guestID},
		Diary:               diaryRef{ID: guestDiary, ShareRecordName: "share", ZoneName: "zone", OwnerRecordName: "_owner", IsOwner: &owner},
		WebAuthToken:        "guest",
	}
	if owner {
		req.InstallationID, req.Diary.ID, req.WebAuthToken = ownerID, ownerDiary, "owner"
	}
	return req
}

func authorization(value byte) string {
	return "Bearer " + base64.RawURLEncoding.EncodeToString(bytes.Repeat([]byte{value}, 32))
}

func testPublicIdentity(_ context.Context, _, token string) (string, error) {
	return map[string]string{"owner": "_owner", "guest": "_guest"}[token], nil
}

func installTestRoster(t *testing.T, server *relay, now time.Time) {
	t.Helper()
	owner := requestFor(true)
	roster := rosterFixture(owner.Diary)
	roster.IssuedAt = now.UnixMilli()
	if _, err := server.storeRoster(context.Background(), devicesRequest{signedRequest: owner, Roster: roster}); err != nil {
		t.Fatal(err)
	}
}

func post(t *testing.T, server *relay, path string, body any, secret byte, expected int) {
	t.Helper()
	data, err := json.Marshal(body)
	if err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, path, bytes.NewReader(data))
	req.Header.Set(installationAuthorizationHeader, authorization(secret))
	res := httptest.NewRecorder()
	server.ServeHTTP(res, req)
	if got := res.Code; got != expected {
		t.Fatalf("POST %s status %d, want %d", path, got, expected)
	}
}

// Seed a proven, still-live v1 registration; v1 can refresh but cannot create
// a new installation after the epoch rollout.
func seedLegacyRegistration(t *testing.T, server *relay, request devicesRequest, secret byte) {
	t.Helper()
	participant, err := server.identity(context.Background(), request.Environment, request.WebAuthToken)
	if err != nil || participant == "" {
		t.Fatalf("legacy participant: %q %v", participant, err)
	}
	current := digest(request.Environment, participant)
	family := digest(request.Environment, request.Diary.OwnerRecordName, request.Diary.ZoneName, request.Diary.ShareRecordName)
	kinds := slices.Clone(request.Kinds)
	slices.Sort(kinds)
	fingerprint := digest(request.Diary.ID, strings.ToLower(request.DeviceToken), strings.ToLower(request.PushToStartToken),
		strings.Join(kinds, ","), strconv.FormatBool(request.RetainDeviceToken))
	if request.SuppressActivities {
		fingerprint = digest(fingerprint, "suppressActivities")
	}
	if request.LocalizedAlertsV1 {
		fingerprint = digest(fingerprint, "localizedAlertsV1")
	}
	if request.AlertLanguage != "" {
		fingerprint = digest(fingerprint, request.AlertLanguage)
	}
	expiry := server.now().Add(deviceTTL)
	err = server.store.transact(context.Background(), func(tx rows) error {
		var install installation
		found, err := tx.load(request.key(), server.now(), &install)
		if err != nil {
			return err
		}
		if !found {
			install = installation{SecretHash: secretHash(authorization(secret)), Participant: current,
				Families: make(map[string]string)}
		}
		if !install.matches(secretHash(authorization(secret))) || install.Participant != current {
			return errConflict
		}
		install.Families[family] = request.Diary.ID
		device := registration{
			Revision: request.Revision, Fingerprint: fingerprint, Participant: current, DiaryID: request.Diary.ID,
			Kinds: kinds, DeviceToken: strings.ToLower(request.DeviceToken),
			PushToStartToken: strings.ToLower(request.PushToStartToken), SuppressActivities: request.SuppressActivities,
			LocalizedAlertsV1: request.LocalizedAlertsV1, AlertLanguage: request.AlertLanguage,
		}
		if err := tx.save(request.key(), expiry, install); err != nil {
			return err
		}
		return tx.save(deviceKey(family, request.InstallationID), expiry, device)
	})
	if err != nil {
		t.Fatal(err)
	}
}

// Explicitly establish a new v2 epoch and lease before the tested apply.
func prepareEpochFixture(t *testing.T, server *relay, request *devicesRequest, secret byte) {
	t.Helper()
	request.EpochID = request.InstallationID
	if request.RegistrationID == "" {
		request.RegistrationID = request.InstallationID
	}
	post(t, server, "/v2/devices/bootstrap", epochBootstrapRequest{
		signedRequest: request.signedRequest, EpochID: request.EpochID, IssuedAt: server.now().UnixMilli(),
		Roster: request.Roster,
	}, secret, 204)
	post(t, server, "/v2/devices/prepare", *request, secret, 204)
}

type relayFixture struct {
	server        *relay
	push          *stubPush
	verify        *stubVerifier
	now           time.Time
	guest         devicesRequest
	owner         signedRequest
	rosterVersion int64
}

func newFixture(t *testing.T, suppressActivities bool) *relayFixture {
	t.Helper()
	f := &relayFixture{
		push: &stubPush{}, verify: &stubVerifier{}, now: time.Unix(1800000000, 0).UTC(),
		owner: requestFor(true),
		guest: devicesRequest{
			signedRequest: requestFor(false), Revision: 1, DeviceToken: strings.Repeat("ab", 32),
			PushToStartToken: strings.Repeat("cd", 48), Kinds: []string{"sleep", "breast", "diaper"}, SuppressActivities: suppressActivities,
		},
	}
	f.server = &relay{
		store: &memoryStore{rows: make(memoryRows)}, ck: f.verify, apns: f.push,
		config: map[string]string{"sandbox": "public-token"}, now: func() time.Time { return f.now },
		identity: func(_ context.Context, _, token string) (string, error) {
			return map[string]string{"owner": "_owner", "guest": "_guest"}[token], nil
		},
	}
	roster := rosterFixture(f.owner.Diary)
	f.rosterVersion = roster.IssuedAt
	owner := devicesRequest{signedRequest: f.owner, Revision: 1, Roster: roster}
	seedLegacyRegistration(t, f.server, owner, 1)
	seedLegacyRegistration(t, f.server, f.guest, 2)
	post(t, f.server, "/v1/devices", owner, 1, 204)
	post(t, f.server, "/v1/devices", f.guest, 2, 204)
	return f
}

func (f *relayFixture) setGuestAccess(t *testing.T, allowed bool) {
	t.Helper()
	f.rosterVersion++
	roster := rosterFixture(f.owner.Diary)
	roster.IssuedAt = f.rosterVersion
	if !allowed {
		roster.Participants = []rosterParticipant{{RecordName: "_owner", Permission: "owner"}}
	}
	_, err := f.server.storeRoster(context.Background(), devicesRequest{signedRequest: f.owner, Roster: roster})
	if err != nil {
		t.Fatal(err)
	}
}

func newExactFixture(t *testing.T) *relayFixture {
	t.Helper()
	f := &relayFixture{
		push: &stubPush{}, verify: &stubVerifier{}, now: time.Unix(1800000000, 0).UTC(),
		owner: requestFor(true),
		guest: devicesRequest{
			signedRequest: requestFor(false), Revision: 1, RegistrationID: "30000000-0000-4000-8000-000000000090",
			EpochID:     "30000000-0000-4000-8000-000000000089",
			DeviceToken: strings.Repeat("ab", 32), PushToStartToken: strings.Repeat("cd", 48),
			Kinds: []string{"sleep", "breast", "diaper"},
		},
	}
	f.server = &relay{
		store: &memoryStore{rows: make(memoryRows)}, ck: f.verify, apns: f.push,
		config: map[string]string{"sandbox": "public-token"}, now: func() time.Time { return f.now },
		identity: func(_ context.Context, _, token string) (string, error) {
			return map[string]string{"owner": "_owner", "guest": "_guest"}[token], nil
		},
	}
	roster := rosterFixture(f.owner.Diary)
	f.rosterVersion = roster.IssuedAt
	owner := devicesRequest{signedRequest: f.owner, Revision: 1, Roster: roster}
	seedLegacyRegistration(t, f.server, owner, 1)
	post(t, f.server, "/v1/devices", owner, 1, 204)
	post(t, f.server, "/v2/devices/bootstrap", epochBootstrapRequest{
		signedRequest: f.guest.signedRequest, EpochID: f.guest.EpochID, IssuedAt: f.now.UnixMilli(),
	}, 2, 204)
	post(t, f.server, "/v2/devices/prepare", f.guest, 2, 204)
	post(t, f.server, "/v2/devices", f.guest, 2, 204)
	return f
}

func (f *relayFixture) exactUnregister() exactUnregisterRequest {
	return exactUnregisterRequest{
		installationRequest: f.guest.installationRequest,
		Diary:               f.guest.Diary, EpochID: f.guest.EpochID, Revision: f.guest.Revision, RegistrationID: f.guest.RegistrationID,
		OperationID: "30000000-0000-4000-8000-000000000091",
	}
}

func (f *relayFixture) event(kind, transition, mutation string, ago time.Duration) eventRequest {
	occurred := f.now.Add(-ago).UnixMilli()
	return eventRequest{
		signedRequest: f.owner,
		eventInput: eventInput{
			EventID: eventID, MutationID: mutation, Transition: transition, Kind: kind,
			OccurredAt: occurred, Start: occurred - 1000,
		},
	}
}

func (f *relayFixture) activityReport() activitiesRequest {
	start := f.push.messages[len(f.push.messages)-1].payload["aps"].(map[string]any)
	attributes := start["attributes"].(map[string]any)
	return activitiesRequest{
		Revision: 1, signedRequest: f.guest.signedRequest, EventID: attributes["eventID"].(string),
		ActivityID: "remote-timer", StartID: attributes["relayStartID"].(string),
		PushToken: strings.Repeat("ef", 40),
	}
}

func TestTimerDeliveryOrdersAndCatchup(t *testing.T) {
	f := newFixture(t, false)
	update := f.event("breast", "updated", updateID, 0)
	update.Side = "right"
	post(t, f.server, "/v1/events", update, 1, 204)
	if got := len(f.push.messages); got != 0 {
		t.Fatalf("update without token submitted %d pushes", got)
	}

	created := f.event("breast", "created", createID, time.Second)
	created.Side = "left"
	post(t, f.server, "/v1/events", created, 1, 204)
	post(t, f.server, "/v1/events", created, 1, 204)
	if got := len(f.push.messages); got != 1 {
		t.Fatalf("created/retry submitted %d pushes", got)
	}
	start := f.push.messages[0]
	aps := start.payload["aps"].(map[string]any)
	content := aps["content-state"].(map[string]any)
	attributes := aps["attributes"].(map[string]any)
	if start.pushType != "liveactivity" || start.token != f.guest.PushToStartToken ||
		aps["event"] != "start" || aps["input-push-token"] != 1 || content["side"] != "right" ||
		content["pending"] != true ||
		content["start"] != float64(update.Start)/1000-978307200 || attributes["babyID"] != guestDiary ||
		attributes["partnerPush"] != true || start.collapse != collapseKey(eventID, "start") || aps["alert"].(map[string]string)["sound"] != "" {
		t.Fatalf("start has incorrect latest state or routing: %v", start.payload)
	}
	token := f.activityReport()
	post(t, f.server, "/v1/activities", token, 2, 204)
	if got := len(f.push.messages); got != 1 {
		t.Fatalf("token reported for the initial start revision caused a duplicate state update: %d pushes", got)
	}
	// This second instance reports only after the end to exercise delayed catch-up.
	late := token
	late.ActivityID = "late-token"
	late.PushToken = strings.Repeat("da", 40)

	f.now = f.now.Add(time.Second)
	ended := f.event("breast", "ended", endID, 0)
	ended.Start, ended.Side = update.Start, "right"
	ended.End = &ended.OccurredAt
	post(t, f.server, "/v1/events", ended, 1, 204)
	post(t, f.server, "/v1/events", ended, 1, 204)
	if got := len(f.push.messages); got != 2 {
		t.Fatalf("end/retry submitted %d total pushes", got)
	}
	endedPush := f.push.messages[1]
	aps = endedPush.payload["aps"].(map[string]any)
	if endedPush.pushType != "liveactivity" || endedPush.token != token.PushToken || aps["event"] != "end" {
		t.Fatalf("timer end did not update the live activity: %v", endedPush.payload)
	}
	if got := aps["dismissal-date"]; got != f.now.Add(30*time.Second).Unix() {
		t.Fatalf("on-time end dismissal date: %v", got)
	}
	if state := aps["content-state"].(map[string]any); state["pending"] != nil {
		t.Fatalf("end content-state carries pending: %v", state)
	}

	f.now = f.now.Add(2 * time.Minute) // Delayed token arrives after the alert freshness window.
	log := &recordedDelivery{}
	f.server.deliveryLog = log
	wrong := late
	wrong.StartID = strings.Repeat("0", 32)
	post(t, f.server, "/v1/activities", wrong, 2, 204)
	post(t, f.server, "/v1/activities", late, 2, 204)
	post(t, f.server, "/v1/activities", late, 2, 204)
	if got := len(f.push.messages); got != 3 {
		t.Fatalf("late token/retry submitted %d total pushes", got)
	}
	end := f.push.messages[2]
	aps = end.payload["aps"].(map[string]any)
	if end.token != late.PushToken || aps["event"] != "end" || aps["timestamp"].(int64) <= start.payload["aps"].(map[string]any)["timestamp"].(int64) ||
		aps["content-state"].(map[string]any)["end"] != float64(*ended.End)/1000-978307200 ||
		aps["content-state"].(map[string]any)["pending"] != nil ||
		aps["dismissal-date"].(int64) >= f.now.Unix() {
		t.Fatalf("late token did not receive final state: %v", end.payload)
	}

	f.now = f.now.Add(time.Second)
	newerUpdate := f.event("breast", "updated", "30000000-0000-4000-8000-000000000005", 0)
	post(t, f.server, "/v1/events", newerUpdate, 1, 204)
	late.Revision++
	late.PushToken = strings.Repeat("aa", 40)
	post(t, f.server, "/v1/activities", late, 2, 204)
	final := f.push.messages[len(f.push.messages)-1]
	if final.token != late.PushToken || final.payload["aps"].(map[string]any)["event"] != "end" {
		t.Fatal("post-end update resurrected the timer or rotated token missed catchup")
	}
	state := final.payload["aps"].(map[string]any)["content-state"].(map[string]any)
	claim := log.find("claimed", final.deliveryID)
	if !validUUID(final.deliveryID) || final.deliveryID == end.deliveryID ||
		state["relayDeliveryID"] != final.deliveryID || state["relayTransition"] != "ended" ||
		claim.route != "/v1/activities" || claim.action != "end" || claim.eventHash != digest("sandbox", eventID) ||
		claim.installationHash != digest("sandbox", guestID) || claim.diaryHash != digest("sandbox", guestDiary) ||
		claim.mutationHash != digest("sandbox", endID) || claim.activityHash != digest("sandbox", late.ActivityID) || claim.kind != "breast" {
		t.Fatalf("catch-up not attributed to the final state and recipient: %+v", claim)
	}
}

func TestAuthorizationRosterAndAlertFallback(t *testing.T) {
	f := newFixture(t, true)
	register := f.guest
	register.WebAuthToken = "owner"
	post(t, f.server, "/v1/devices", register, 2, 403)
	post(t, f.server, "/v1/devices", f.guest, 3, 401)

	event := f.event("sleep", "created", createID, 0)
	event.Diary.ID = guestDiary
	post(t, f.server, "/v1/events", event, 1, 403)
	event.Diary.ID = ownerDiary
	post(t, f.server, "/v1/events", event, 1, 204)
	if got := len(f.push.messages); got != 1 {
		t.Fatalf("expected one normal alert, got %d", got)
	}
	push := f.push.messages[0]
	payload := push.payload
	aps := payload["aps"].(map[string]any)
	alert := aps["alert"].(map[string]string)
	if push.pushType != "alert" || alert["body"] != "Сон начался" ||
		aps["mutable-content"] != 1 || aps["content-available"] != nil ||
		payload["partnerDiaryID"] != guestDiary ||
		payload["partnerEventID"] != eventID || payload["partnerEventKind"] != "sleep" || push.expiration != 0 {
		t.Fatalf("timer fallback alert payload: %v", payload)
	}
	event.Start--
	post(t, f.server, "/v1/events", event, 1, 400)
	invalid := f.event("sleep", "created", "30000000-0000-4000-8000-000000000005", 0)
	invalid.ActorRole = "aunt"
	post(t, f.server, "/v1/events", invalid, 1, 400)

	f.setGuestAccess(t, false)
	event = f.event("sleep", "ended", endID, 0)
	event.End = &event.OccurredAt
	post(t, f.server, "/v1/events", event, 1, 204)
	if got := len(f.push.messages); got != 1 {
		t.Fatalf("revoked offline recipient received a new push")
	}
	unregister := unregisterRequest{installationRequest: f.guest.installationRequest}
	post(t, f.server, "/v1/devices/unregister", unregister, 3, 401)
	post(t, f.server, "/v1/devices/unregister", unregister, 2, 409)
	post(t, f.server, "/v1/devices/unregister", unregister, 2, 409)
	f.setGuestAccess(t, true)
	// The old revoked legacy row is no longer a proof of continuity.
	post(t, f.server, "/v1/devices", f.guest, 2, 409)
	rejoined := f.guest
	rejoined.InstallationID = "30000000-0000-4000-8000-000000000088"
	prepareEpochFixture(t, f.server, &rejoined, 2)
	post(t, f.server, "/v2/devices", rejoined, 2, 204)

	exact := newExactFixture(t)
	retire := retireInstallationRequest{
		installationRequest: exact.guest.installationRequest, EpochID: exact.guest.EpochID,
		OperationID: "30000000-0000-4000-8000-000000000092",
	}
	post(t, exact.server, "/v2/devices/retire", retire, 2, 409)
	post(t, exact.server, "/v2/devices/unregister", exact.exactUnregister(), 2, 204)
	if err := exact.server.store.transact(context.Background(), func(tx rows) error {
		var install installation
		if _, err := tx.load(exact.guest.key(), exact.now, &install); err != nil {
			return err
		}
		install.Cleanup = map[string]string{"old-family": guestDiary}
		return tx.save(exact.guest.key(), exact.now.Add(deviceTTL), install)
	}); err != nil {
		t.Fatal(err)
	}
	post(t, exact.server, "/v2/devices/retire", retire, 2, 409)
	if err := exact.server.store.transact(context.Background(), func(tx rows) error {
		var install installation
		if _, err := tx.load(exact.guest.key(), exact.now, &install); err != nil {
			return err
		}
		install.Cleanup = nil
		return tx.save(exact.guest.key(), exact.now.Add(deviceTTL), install)
	}); err != nil {
		t.Fatal(err)
	}
	post(t, exact.server, "/v2/devices/retire", retire, 2, 204)
	if err := exact.server.store.transact(context.Background(), func(tx rows) error {
		var install installation
		found, err := tx.load(exact.guest.key(), exact.now, &install)
		if err != nil {
			return err
		}
		if !found || !install.Revoked || install.Participant != "" || len(install.FencedFamilies) != 0 {
			t.Fatalf("retired installation retains unnecessary family data: %+v", install)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	post(t, exact.server, "/v2/devices/retire", retire, 2, 204)
	post(t, exact.server, "/v2/devices", exact.guest, 2, 401)
	// PR/DR: a late legacy request must not resurrect an old account after
	// the device TTL and create notifications on a switched installation.
	exact.now = exact.now.Add(31 * 24 * time.Hour)
	freshOwner := devicesRequest{signedRequest: exact.owner, Revision: 2, Roster: rosterFixture(exact.owner.Diary)}
	freshOwner.InstallationID = "30000000-0000-4000-8000-000000000086"
	prepareEpochFixture(t, exact.server, &freshOwner, 1)
	post(t, exact.server, "/v2/devices", freshOwner, 1, 204)
	legacy := exact.guest
	legacy.RegistrationID = ""
	legacy.EpochID = ""
	var expired installation
	if found, err := exact.server.store.(*memoryStore).rows.load(exact.guest.key(), exact.now, &expired); err != nil ||
		!found || !expired.Revoked || expired.Epoch == nil || expired.Epoch.ExpiresAt.After(exact.now) {
		t.Fatalf("retired epoch did not retain bounded expired proof: %+v %v", expired, err)
	}
	post(t, exact.server, "/v1/devices", legacy, 2, 401)
	post(t, exact.server, "/v2/devices/retire", retire, 2, 204)
	wrongRetirement := retire
	wrongRetirement.OperationID = "30000000-0000-4000-8000-000000000085"
	post(t, exact.server, "/v2/devices/retire", wrongRetirement, 2, 409)
	wrongRetirement = retire
	wrongRetirement.EpochID = "30000000-0000-4000-8000-000000000085"
	post(t, exact.server, "/v2/devices/retire", wrongRetirement, 2, 409)
}

func TestRevokedDevicesDoNotConsumeFamilySlots(t *testing.T) {
	now := time.Now().UTC()
	store := &memoryStore{rows: make(memoryRows)}
	diary := requestFor(false).Diary
	family := digest("sandbox", diary.OwnerRecordName, diary.ZoneName, diary.ShareRecordName)
	members := make(map[string]time.Time)
	for index := range maxDevices {
		id := "revoked-" + strconv.Itoa(index)
		members[id] = now.Add(time.Hour)
		data, err := json.Marshal(registration{Participant: "revoked", DiaryID: guestDiary})
		if err != nil {
			t.Fatal(err)
		}
		store.rows[deviceKey(family, id)] = memoryRow{data: data, expires: now.Add(time.Hour)}
	}
	data, err := json.Marshal(members)
	if err != nil {
		t.Fatal(err)
	}
	store.rows[familyKey(family)] = memoryRow{data: data, expires: now.Add(time.Hour)}
	server := &relay{
		store: store, ck: &stubVerifier{}, now: func() time.Time { return now },
		identity: testPublicIdentity,
	}
	installTestRoster(t, server, now)
	auth := credentials{hash: secretHash(authorization(2)), started: now}
	request := devicesRequest{signedRequest: requestFor(false), Revision: 1}
	prepareEpochFixture(t, server, &request, 2)
	if err := server.register(context.Background(), request, auth); err != nil {
		t.Fatalf("new device was rejected while revoked rows were still present: %v", err)
	}
	var revoked registration
	if _, err := store.rows.load(deviceKey(family, "revoked-0"), now, &revoked); err != nil {
		t.Fatal(err)
	}
	if !revoked.Inactive || revoked.DeviceToken != "" || revoked.PushToStartToken != "" {
		t.Fatalf("revoked device was not marked inactive: %+v", revoked)
	}
}

func TestAcceptedEndReleasesActivityTokenSlot(t *testing.T) {
	now := time.Now().UTC()
	store := &memoryStore{rows: make(memoryRows)}
	family, installation, event := "sandbox/family", "installation", eventID
	queue := deviceQueue{
		LeaseID: "lease", LeaseUntil: now.Add(time.Second),
		Activities: map[string]activityTarget{
			"activity": {Token: "aa", ReportRevision: 1, Revision: 1},
		},
	}
	data, err := json.Marshal(queue)
	if err != nil {
		t.Fatal(err)
	}
	store.rows[queueKey(family, event, installation)] = memoryRow{data: data, expires: now.Add(time.Hour)}
	data, err = json.Marshal(map[string]time.Time{event: now.Add(time.Hour)})
	if err != nil {
		t.Fatal(err)
	}
	store.rows[activityIndexKey(family, installation)] = memoryRow{data: data, expires: now.Add(time.Hour)}
	server := &relay{store: store, now: func() time.Time { return now }}
	claim := delivery{
		lease: "lease", channel: "activity", activityID: "activity",
		revision: 2, reportRevision: 1, final: true, message: notification{token: "aa"},
	}
	if err := server.finish(context.Background(), family, installation, event, claim, pushAccepted); err != nil {
		t.Fatal(err)
	}
	var after deviceQueue
	if _, err := store.rows.load(queueKey(family, event, installation), now, &after); err != nil {
		t.Fatal(err)
	}
	if target, exists := after.Activities["activity"]; !exists || target.Token != "aa" || !target.Final {
		t.Fatalf("finished activity did not keep its token without an index slot: %+v", target)
	}
	var active map[string]time.Time
	if found, err := store.rows.load(activityIndexKey(family, installation), now, &active); err != nil {
		t.Fatal(err)
	} else if found {
		t.Fatal("finished activity kept its active index slot")
	}
	var final map[string]time.Time
	if found, err := store.rows.load(activityFinalIndexKey(family, installation), now, &final); err != nil {
		t.Fatal(err)
	} else if !found || final[event] == (time.Time{}) {
		t.Fatal("finished activity lost its revocation index entry")
	}
}

func TestRevokedDeviceReactivationStillRespectsCap(t *testing.T) {
	now := time.Now().UTC()
	store := &memoryStore{rows: make(memoryRows)}
	diary := requestFor(false).Diary
	family := digest("sandbox", diary.OwnerRecordName, diary.ZoneName, diary.ShareRecordName)
	guest := digest("sandbox", "_guest")
	members := make(map[string]time.Time)
	for index := range maxDevices {
		id := "active-" + strconv.Itoa(index)
		members[id] = now.Add(time.Hour)
		data, err := json.Marshal(registration{Participant: guest, DiaryID: guestDiary})
		if err != nil {
			t.Fatal(err)
		}
		store.rows[deviceKey(family, id)] = memoryRow{data: data, expires: now.Add(time.Hour)}
	}
	revokedID := "30000000-0000-4000-8000-000000000087"
	members[revokedID] = now.Add(time.Hour)
	data, err := json.Marshal(registration{Participant: guest, DiaryID: guestDiary, Inactive: true})
	if err != nil {
		t.Fatal(err)
	}
	store.rows[deviceKey(family, revokedID)] = memoryRow{data: data, expires: now.Add(time.Hour)}
	data, err = json.Marshal(members)
	if err != nil {
		t.Fatal(err)
	}
	store.rows[familyKey(family)] = memoryRow{data: data, expires: now.Add(time.Hour)}
	server := &relay{store: store, ck: &stubVerifier{}, now: func() time.Time { return now }, identity: testPublicIdentity}
	installTestRoster(t, server, now)
	auth := credentials{hash: secretHash(authorization(2)), started: now}
	request := requestFor(false)
	request.InstallationID = revokedID
	candidate := devicesRequest{signedRequest: request, Revision: 2}
	prepareEpochFixture(t, server, &candidate, 2)
	if err := server.register(context.Background(), candidate, auth); err != errForbidden {
		t.Fatalf("reactivated revoked device got %v, want %v", err, errForbidden)
	}
}

func TestInactiveRegistrationCannotPublish(t *testing.T) {
	now := time.Now().UTC()
	store := &memoryStore{rows: make(memoryRows)}
	diary := requestFor(false).Diary
	family := digest("sandbox", diary.OwnerRecordName, diary.ZoneName, diary.ShareRecordName)
	guest := digest("sandbox", "_guest")
	auth := credentials{hash: secretHash(authorization(2)), started: now}
	install := installation{
		SecretHash: auth.hash, Participant: guest,
		Families: map[string]string{family: guestDiary},
	}
	data, err := json.Marshal(install)
	if err != nil {
		t.Fatal(err)
	}
	request := requestFor(false)
	store.rows[request.key()] = memoryRow{data: data, expires: now.Add(time.Hour)}
	data, err = json.Marshal(registration{
		Participant: guest, DiaryID: guestDiary, Inactive: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	store.rows[deviceKey(family, request.InstallationID)] = memoryRow{data: data, expires: now.Add(time.Hour)}
	server := &relay{store: store, ck: &stubVerifier{}, now: func() time.Time { return now }, identity: testPublicIdentity}
	installTestRoster(t, server, now)
	event := eventRequest{
		signedRequest: request,
		eventInput: eventInput{
			EventID: eventID, MutationID: createID, Transition: "created", Kind: "bottle",
			OccurredAt: now.UnixMilli(), Start: now.UnixMilli(),
		},
	}
	if err := server.event(context.Background(), event, auth); err != errForbidden {
		t.Fatalf("inactive registration published an event: %v", err)
	}
}

func TestEventDetailsValidation(t *testing.T) {
	// Old clients send no detail fields, so absent values stay valid; a
	// provided value must belong to the event's kind and its domain, and
	// non-timer events carry no end.
	now := time.Unix(1800000000, 0).UTC()
	occurred := now.UnixMilli()
	end := occurred
	latest := now.Add(2 * time.Minute).UnixMilli()
	cases := []struct {
		name          string
		kind          string
		end           *int64
		bottleType    string
		volumeML      int
		diaperType    string
		leftSeconds   float64
		rightSeconds  float64
		sideStartedAt int64
		want          bool
	}{
		{"bottle without details", "bottle", nil, "", 0, "", 0, 0, 0, true},
		{"bottle with details", "bottle", nil, "formula", 120, "", 0, 0, 0, true},
		{"bottle type without volume", "bottle", nil, "expressed", 0, "", 0, 0, 0, true},
		{"bottle volume minimum", "bottle", nil, "formula", 1, "", 0, 0, 0, true},
		{"bottle volume maximum", "bottle", nil, "formula", 2000, "", 0, 0, 0, true},
		{"bottle volume above maximum", "bottle", nil, "formula", 2001, "", 0, 0, 0, false},
		{"bottle negative volume", "bottle", nil, "formula", -5, "", 0, 0, 0, false},
		{"bottle invalid type", "bottle", nil, "water", 120, "", 0, 0, 0, false},
		{"bottle with diaper type", "bottle", nil, "", 0, "wet", 0, 0, 0, false},
		{"bottle with end", "bottle", &end, "", 0, "", 0, 0, 0, false},
		{"diaper without details", "diaper", nil, "", 0, "", 0, 0, 0, true},
		{"diaper with mixed type", "diaper", nil, "", 0, "mixed", 0, 0, 0, true},
		{"diaper invalid type", "diaper", nil, "", 0, "soiled", 0, 0, 0, false},
		{"diaper with bottle fields", "diaper", nil, "formula", 120, "", 0, 0, 0, false},
		{"diaper with end", "diaper", &end, "", 0, "", 0, 0, 0, false},
		{"diaper with side start", "diaper", nil, "", 0, "", 0, 0, occurred, false},
		{"sleep without details", "sleep", nil, "", 0, "", 0, 0, 0, true},
		{"sleep with end", "sleep", &end, "", 0, "", 0, 0, 0, true},
		{"sleep with bottle fields", "sleep", nil, "formula", 120, "", 0, 0, 0, false},
		{"sleep with diaper type", "sleep", nil, "", 0, "wet", 0, 0, 0, false},
		{"sleep with durations", "sleep", nil, "", 0, "", 300, 0, 0, false},
		{"sleep with side start", "sleep", nil, "", 0, "", 0, 0, occurred, false},
		{"breast with durations", "breast", nil, "", 0, "", 300.5, 120, 0, true},
		{"breast with end and durations", "breast", &end, "", 0, "", 300, 120, 0, true},
		{"breast with side start", "breast", nil, "", 0, "", 0, 0, occurred, true},
		{"breast with side start at start", "breast", nil, "", 0, "", 0, 0, occurred - 1000, true},
		{"breast with side start before start", "breast", nil, "", 0, "", 0, 0, occurred - 1001, false},
		{"breast with side start after tolerance", "breast", nil, "", 0, "", 0, 0, latest + 1, false},
		{"breast negative duration", "breast", nil, "", 0, "", -1, 0, 0, false},
		{"breast NaN duration", "breast", nil, "", 0, "", math.NaN(), 0, 0, false},
		{"breast infinite duration", "breast", nil, "", 0, "", 0, math.Inf(-1), 0, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			event := eventInput{
				EventID: eventID, MutationID: createID, Transition: "created", Kind: tc.kind,
				OccurredAt: occurred, Start: occurred - 1000, End: tc.end,
				BottleType: tc.bottleType, VolumeML: tc.volumeML, DiaperType: tc.diaperType,
				LeftSeconds: tc.leftSeconds, RightSeconds: tc.rightSeconds, SideStartedAt: tc.sideStartedAt,
			}
			if got := event.valid(now); got != tc.want {
				t.Fatalf("valid() = %v, want %v", got, tc.want)
			}
		})
	}

	// The reminder exclusion belongs to feeds only; old clients never send it.
	for _, tc := range []struct {
		kind string
		want bool
	}{{"bottle", true}, {"breast", true}, {"diaper", false}, {"sleep", false}} {
		event := eventInput{
			EventID: eventID, MutationID: createID, Transition: "created", Kind: tc.kind,
			OccurredAt: occurred, Start: occurred - 1000, ExcludedFromReminders: true,
		}
		if got := event.valid(now); got != tc.want {
			t.Fatalf("excluded %s valid() = %v, want %v", tc.kind, got, tc.want)
		}
	}
}

func TestFinishedCardsDoNotConsumeActiveIndexCapacity(t *testing.T) {
	now := time.Now().UTC()
	store := &memoryStore{rows: make(memoryRows)}
	family, installation := "sandbox/family", "installation"
	final := make(map[string]time.Time)
	for index := range 32 {
		final["finished-"+strconv.Itoa(index)] = now.Add(time.Hour)
	}
	data, err := json.Marshal(final)
	if err != nil {
		t.Fatal(err)
	}
	store.rows[activityFinalIndexKey(family, installation)] = memoryRow{data: data, expires: now.Add(time.Hour)}
	q := deviceQueue{Activities: map[string]activityTarget{
		"active": {Token: "aa"},
	}}
	if err := indexActivity(store.rows, family, installation, eventID, q, now); err != nil {
		t.Fatalf("finished cards blocked a new active token: %v", err)
	}
	var active map[string]time.Time
	if found, err := store.rows.load(activityIndexKey(family, installation), now, &active); err != nil {
		t.Fatal(err)
	} else if !found || len(active) != 1 {
		t.Fatalf("new active token was not indexed: %+v", active)
	}
}

func TestAPNSTokenRotationAndRetries(t *testing.T) {
	f := newFixture(t, false)
	event := f.event("sleep", "created", createID, 0)
	f.push.outcomes = []pushOutcome{pushRetry, pushInvalidToken}
	post(t, f.server, "/v1/events", event, 1, 503)
	f.push.onSend = func(push notification) {
		if push.pushType != "liveactivity" {
			return
		}
		// Simulate rotation while APNs is responding about the previous token.
		rotated := f.guest
		rotated.Revision++
		rotated.PushToStartToken = strings.Repeat("fb", 48)
		post(t, f.server, "/v1/devices", rotated, 2, 204)
	}
	post(t, f.server, "/v1/events", event, 1, 204)
	post(t, f.server, "/v1/events", event, 1, 204)
	if got := len(f.push.messages); got != 3 || f.push.messages[0].token != f.guest.PushToStartToken ||
		f.push.messages[2].token != strings.Repeat("fb", 48) {
		t.Fatalf("expected the retried start without a fallback alert, got %d pushes", got)
	}
	f.push.onSend = nil
	event.EventID = "30000000-0000-4000-8000-000000000006"
	event.MutationID = "30000000-0000-4000-8000-000000000007"
	f.push.outcomes = []pushOutcome{pushUnknown}
	post(t, f.server, "/v1/events", event, 1, 204)
	post(t, f.server, "/v1/events", event, 1, 204)
	if got := len(f.push.messages); got != 4 || f.push.messages[3].token != strings.Repeat("fb", 48) {
		t.Fatalf("invalidated a rotated token or retried an ambiguous start, got %d pushes", got)
	}

	event.EventID = "30000000-0000-4000-8000-000000000008"
	event.MutationID = "30000000-0000-4000-8000-000000000009"
	event.OccurredAt -= (46 * time.Second).Milliseconds()
	post(t, f.server, "/v1/events", event, 1, 204)
	if got := len(f.push.messages); got != 4 {
		t.Fatal("stale event produced visible delivery")
	}

	event.EventID = "30000000-0000-4000-8000-000000000010"
	event.MutationID = "30000000-0000-4000-8000-000000000011"
	event.OccurredAt = f.now.UnixMilli()
	f.push.outcomes = []pushOutcome{pushRetry, pushAccepted}
	post(t, f.server, "/v1/events", event, 1, 503)
	if got := len(f.push.messages); got != 5 || f.push.messages[4].pushType != "liveactivity" {
		t.Fatal("retryable start failure released the created fallback alert")
	}
	post(t, f.server, "/v1/events", event, 1, 204)
	if got := len(f.push.messages); got != 6 || f.push.messages[5].pushType != "liveactivity" {
		t.Fatal("retry should deliver only the pending start")
	}
}

func TestAccessChangesDismissExistingCardsWithoutSendingDiaryData(t *testing.T) {
	for _, change := range []string{"activity authorization", "roster", "unregister"} {
		t.Run(change, func(t *testing.T) {
			f := newFixture(t, false)
			if change == "unregister" {
				f = newExactFixture(t)
			}
			created := f.event("breast", "created", createID, 0)
			created.Side = "right"
			post(t, f.server, "/v1/events", created, 1, 204)
			token := f.activityReport()
			post(t, f.server, "/v1/activities", token, 2, 204)
			before := len(f.push.messages)
			log := &recordedDelivery{}
			f.server.deliveryLog = log
			f.push.outcomes = []pushOutcome{pushRetry, pushAccepted}
			for _, status := range []int{503, 204, 204} {
				switch change {
				case "activity authorization":
					registration := f.guest
					registration.Revision++
					registration.SuppressActivities = true
					post(t, f.server, "/v1/devices", registration, 2, status)
				case "roster":
					f.setGuestAccess(t, false)
					// Sharing can change without another event mutation.
					post(t, f.server, "/v1/devices", devicesRequest{signedRequest: f.owner, Revision: 2}, 1, status)
				case "unregister":
					post(t, f.server, "/v2/devices/unregister", f.exactUnregister(), 2, status)
					if status == 503 {
						newer := f.guest
						newer.Revision++
						newer.RegistrationID = "30000000-0000-4000-8000-000000000093"
						post(t, f.server, "/v2/devices", newer, 2, 503)
					}
				}
			}
			if len(f.push.messages) != before+2 {
				t.Fatalf("expected just two redacted end attempts, got %d", len(f.push.messages)-before)
			}
			firstID := ""
			for _, message := range f.push.messages[before:] {
				aps := message.payload["aps"].(map[string]any)
				state := aps["content-state"].(map[string]any)
				if message.token != token.PushToken || aps["event"] != "end" || aps["alert"] != nil ||
					aps["dismissal-date"].(int64) >= f.now.Unix() || state["start"] != 0 || state["babyName"] != "" ||
					state["side"] != nil || state["end"] != nil || state["modifiedAt"] != nil || state["pending"] != nil ||
					state["removed"] != true {
					t.Fatalf("dismissal disclosed state or targeted the wrong activity: %v", message.payload)
				}
				claim := log.find("claimed", message.deliveryID)
				if !validUUID(message.deliveryID) || message.deliveryID == firstID ||
					claim.route != "cleanup" || claim.mutationHash != "" || claim.kind != "" || claim.transition != "ended" ||
					claim.eventHash != digest("sandbox", eventID) || claim.diaryHash != digest("sandbox", guestDiary) ||
					state["relayDeliveryID"] != message.deliveryID || state["relayTransition"] != "ended" {
					t.Fatalf("cleanup was not attributed to the dismissed card independently of its original event mutation: %+v", claim)
				}
				firstID = message.deliveryID
			}
		})
	}
}

func TestFirstTokenAfterActivityAuthorizationChangeOnlyDismisses(t *testing.T) {
	f := newFixture(t, false)
	post(t, f.server, "/v1/events", f.event("breast", "created", createID, 0), 1, 204)
	token := f.activityReport()
	registration := f.guest
	registration.Revision++
	registration.SuppressActivities = true
	post(t, f.server, "/v1/devices", registration, 2, 204)
	post(t, f.server, "/v1/activities", token, 2, 204)
	post(t, f.server, "/v1/activities", token, 2, 204)
	if got := len(f.push.messages); got != 2 {
		t.Fatalf("expected the late token to receive only one dismissal, got %d pushes", got)
	}
	dismissal := f.push.messages[1]
	aps := dismissal.payload["aps"].(map[string]any)
	if dismissal.token != token.PushToken || aps["event"] != "end" || aps["content-state"].(map[string]any)["removed"] != true {
		t.Fatalf("late token did not receive a redacted dismissal: %v", dismissal.payload)
	}
}

func TestRevocationFencesFirstRegistration(t *testing.T) {
	f := newExactFixture(t)
	entered, resume := make(chan struct{}), make(chan struct{})
	f.server.identity = func(_ context.Context, _, token string) (string, error) {
		if token == "delayed-guest" {
			close(entered)
			<-resume
			return "_guest", nil
		}
		return map[string]string{"owner": "_owner", "guest": "_guest"}[token], nil
	}
	old := f.guest
	old.WebAuthToken = "delayed-guest"
	auth := credentials{hash: secretHash(authorization(2)), started: f.now}
	result := make(chan error, 1)
	go func() { result <- f.server.register(context.Background(), old, auth) }()
	<-entered
	if err := f.server.unregisterExact(context.Background(), f.exactUnregister(), auth); err != nil {
		t.Fatal(err)
	}
	close(resume)
	if err := <-result; err != errConflict {
		t.Fatalf("old registration survived exact unregister: %v", err)
	}
	newer := f.guest
	newer.RegistrationID = "30000000-0000-4000-8000-000000000094"
	newer.Revision++
	if err := f.server.prepareEpochRegistration(context.Background(), newer, auth); err != nil {
		t.Fatal(err)
	}
	if err := f.server.register(context.Background(), newer, auth); err != nil {
		t.Fatalf("fresh registration must remain possible: %v", err)
	}
}

type delayedCleanupKey struct{}

// replayingStore simulates a serializable transaction callback retried after
// its first successful attempt was rolled back by the database.
type replayingStore struct{ base *memoryStore }

func (s replayingStore) transact(ctx context.Context, f func(rows) error) error {
	s.base.mutex.Lock()
	defer s.base.mutex.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	clone := func() memoryRows {
		copied := make(memoryRows, len(s.base.rows))
		for key, value := range s.base.rows {
			copied[key] = value
		}
		return copied
	}
	if err := f(clone()); err != nil {
		return err
	}
	committed := clone()
	if err := f(committed); err != nil {
		return err
	}
	s.base.rows = committed
	return nil
}

// PR: a YDB callback retry after rollback cannot corrupt the captured receipt.
func TestExactUnregisterSurvivesTransactionCallbackReplay(t *testing.T) {
	f := newExactFixture(t)
	f.server.store = replayingStore{base: f.server.store.(*memoryStore)}
	target := f.exactUnregister()
	post(t, f.server, "/v2/devices/unregister", target, 2, 204)
	post(t, f.server, "/v2/devices/unregister", target, 2, 204)
}

type delayedCleanupStore struct {
	rowStore
	entered chan struct{}
	resume  chan struct{}
	once    sync.Once
}

type observingRows struct {
	rows
	readIndex *bool
}

func (r observingRows) load(key string, now time.Time, into any) (bool, error) {
	if strings.HasPrefix(key, "a/") {
		*r.readIndex = true
	}
	return r.rows.load(key, now, into)
}

func (s *delayedCleanupStore) transact(ctx context.Context, f func(rows) error) error {
	readIndex := false
	err := s.rowStore.transact(ctx, func(r rows) error {
		return f(observingRows{rows: r, readIndex: &readIndex})
	})
	if err == nil && readIndex && ctx.Value(delayedCleanupKey{}) != nil {
		s.once.Do(func() {
			close(s.entered)
			<-s.resume
		})
	}
	return err
}

// PR: two retries of the same confirmed unregister must both acknowledge the
// same receipt, even when one finishes while the other is cleaning up.
func TestConcurrentExactUnregisterRetriesAcknowledgeCompletedReceipt(t *testing.T) {
	f := newExactFixture(t)
	post(t, f.server, "/v1/events", f.event("sleep", "created", createID, 0), 1, 204)
	post(t, f.server, "/v1/activities", f.activityReport(), 2, 204)
	store := &delayedCleanupStore{rowStore: f.server.store, entered: make(chan struct{}), resume: make(chan struct{})}
	f.server.store = store
	request := f.exactUnregister()
	auth := credentials{hash: secretHash(authorization(2)), started: f.now}
	first := make(chan error, 1)
	ctx := context.WithValue(context.Background(), delayedCleanupKey{}, true)
	go func() { first <- f.server.unregisterExact(ctx, request, auth) }()
	<-store.entered
	if err := f.server.unregisterExact(context.Background(), request, auth); err != nil {
		close(store.resume)
		t.Fatalf("concurrent retry: %v", err)
	}
	newer := f.guest
	newer.Revision++
	newer.RegistrationID = "30000000-0000-4000-8000-000000000093"
	if err := f.server.prepareEpochRegistration(context.Background(), newer, auth); err != nil {
		close(store.resume)
		t.Fatalf("prepare new registration: %v", err)
	}
	if err := f.server.register(context.Background(), newer, auth); err != nil {
		close(store.resume)
		t.Fatalf("new registration: %v", err)
	}
	family := digest(newer.Environment, newer.Diary.OwnerRecordName, newer.Diary.ZoneName, newer.Diary.ShareRecordName)
	// A new registration can acquire a new activity for the same event after
	// the old cleanup's index snapshot was taken. Model that committed state
	// directly to exercise the delayed cleanup at the storage boundary.
	err := f.server.store.transact(context.Background(), func(tx rows) error {
		q := deviceQueue{Activities: map[string]activityTarget{
			"new-activity": {Token: strings.Repeat("ac", 40), ReportRevision: 1},
		}}
		if err := tx.save(queueKey(family, eventID, newer.InstallationID), f.now.Add(queueTTL), q); err != nil {
			return err
		}
		return indexActivity(tx, family, newer.InstallationID, eventID, q, f.now)
	})
	if err != nil {
		close(store.resume)
		t.Fatal(err)
	}
	before := len(f.push.messages)
	close(store.resume)
	if err := <-first; err != nil {
		t.Fatalf("completed identical unregister was not acknowledged: %v", err)
	}
	if len(f.push.messages) != before {
		t.Error("late cleanup dismissed an activity of the new registration")
	}
	err = f.server.store.transact(context.Background(), func(tx rows) error {
		var current registration
		found, err := tx.load(deviceKey(family, newer.InstallationID), f.now, &current)
		if err != nil {
			return err
		}
		if !found || current.RegistrationID != newer.RegistrationID || current.Inactive {
			t.Errorf("late retry damaged the newer registration: %+v", current)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

// PR / DR: the second unregister can finish just before the deadline while
// the first is suspended in cleanup. The completed receipt remains decisive.
func TestConcurrentUnregisterReceiptSurvivesDeadline(t *testing.T) {
	f := newExactFixture(t)
	f.now = f.now.Add(deviceTTL - time.Second)
	post(t, f.server, "/v1/events", f.event("sleep", "created", createID, 0), 1, 204)
	post(t, f.server, "/v1/activities", f.activityReport(), 2, 204)
	store := &delayedCleanupStore{rowStore: f.server.store, entered: make(chan struct{}), resume: make(chan struct{})}
	f.server.store = store
	target := f.exactUnregister()
	auth := credentials{hash: secretHash(authorization(2)), started: f.now}
	first := make(chan error, 1)
	go func() {
		first <- f.server.unregisterExact(context.WithValue(context.Background(), delayedCleanupKey{}, true), target, auth)
	}()
	<-store.entered
	if err := f.server.unregisterExact(context.Background(), target, auth); err != nil {
		close(store.resume)
		t.Fatal(err)
	}
	f.now = f.now.Add(2 * time.Second)
	close(store.resume)
	if err := <-first; err != nil {
		t.Fatalf("completed operation lost its ACK across deadline: %v", err)
	}
}

func TestUnknownInstallationsCannotBypassLimitsByChangingSource(t *testing.T) {
	request := requestFor(false).installationRequest
	ctx := context.Background()
	for _, operation := range []struct {
		name string
		run  func(*relay, credentials) error
	}{
		{"register", func(server *relay, auth credentials) error {
			return server.authorize(ctx, request, auth, true)
		}},
		{"unregister", func(server *relay, auth credentials) error {
			return server.unregister(ctx, unregisterRequest{installationRequest: request}, auth)
		}},
	} {
		t.Run(operation.name, func(t *testing.T) {
			now := time.Unix(1800000000, 0).UTC()
			server := relay{
				store: &memoryStore{rows: make(memoryRows)},
				now:   func() time.Time { return now },
			}
			for i := 0; i < anonymousOperationLimit; i++ {
				if err := operation.run(&server, credentials{source: strconv.Itoa(i)}); err != nil {
					t.Fatalf("request %d was rejected before the shared limit: %v", i, err)
				}
			}
			if err := operation.run(&server, credentials{source: "different source"}); err != errThrottled {
				t.Fatalf("a new source after the shared limit returned %v, want %v", err, errThrottled)
			}
		})
	}
}

func TestDeletedTimerDismissesWithoutEndedAlert(t *testing.T) {
	f := newFixture(t, false)
	created := f.event("sleep", "created", createID, 0)
	post(t, f.server, "/v1/events", created, 1, 204)
	token := f.activityReport()
	post(t, f.server, "/v1/activities", token, 2, 204)
	f.now = f.now.Add(time.Second)
	deleted := f.event("sleep", "ended", endID, 0)
	deleted.Deleted, deleted.End = true, &deleted.OccurredAt
	oldCount := len(f.push.messages)
	post(t, f.server, "/v1/events", deleted, 1, 204)
	post(t, f.server, "/v1/events", deleted, 1, 204)
	ordinaryEnd := deleted
	ordinaryEnd.MutationID, ordinaryEnd.Deleted = updateID, false
	post(t, f.server, "/v1/events", ordinaryEnd, 1, 204)
	if got := len(f.push.messages); got != oldCount+1 {
		t.Fatalf("deletion and delayed end produced %d pushes, wanted one dismissal", got-oldCount)
	}
	dismiss := f.push.messages[oldCount]
	aps := dismiss.payload["aps"].(map[string]any)
	if dismiss.token != token.PushToken || aps["event"] != "end" || aps["dismissal-date"].(int64) >= f.now.Unix() ||
		aps["content-state"].(map[string]any)["deleted"] != true {
		t.Fatal("timer deletion did not immediately dismiss the existing activity")
	}
}

type delayedRegistrationVerifier struct {
	entered chan struct{}
	resume  chan struct{}
}

func (v delayedRegistrationVerifier) resolve(_ context.Context, _, token string) (string, error) {
	if token == "delayed-guest" {
		close(v.entered)
		<-v.resume
		token = "guest"
	}
	return map[string]string{"owner": "_owner", "guest": "_guest"}[token], nil
}

func TestStaleRegistrationCannotRestorePreferencesOrTokens(t *testing.T) {
	f := newFixture(t, false)
	verifier := delayedRegistrationVerifier{entered: make(chan struct{}), resume: make(chan struct{})}
	f.server.identity = verifier.resolve
	old := f.guest
	old.WebAuthToken = "delayed-guest"
	old.Revision++
	auth := credentials{hash: secretHash(authorization(2)), started: f.now}
	ctx := context.Background()
	result := make(chan error, 1)
	go func() { result <- f.server.register(ctx, old, auth) }()
	<-verifier.entered
	newer := f.guest
	newer.Revision = old.Revision + 1
	newer.SuppressActivities = true
	newer.DeviceToken = strings.Repeat("ac", 32)
	err := f.server.register(ctx, newer, auth)
	close(verifier.resume)
	if err != nil {
		t.Fatal(err)
	}
	if err := <-result; err != errConflict {
		t.Fatalf("stale revision must not be acknowledged as applied: %v", err)
	}
	conflicting := newer
	conflicting.SuppressActivities = false
	post(t, f.server, "/v1/devices", conflicting, 2, 400)

	event := f.event("sleep", "created", createID, 0)
	f.push.outcomes = []pushOutcome{pushInvalidToken}
	post(t, f.server, "/v1/events", event, 1, 204)
	if len(f.push.messages) != 1 {
		t.Fatalf("system ActivityKit disablement should allow exactly one ordinary alert, got %d", len(f.push.messages))
	}
	push := f.push.messages[0]
	body := push.payload["aps"].(map[string]any)["alert"].(map[string]string)["body"]
	if push.token != newer.DeviceToken || body != "Сон начался" {
		t.Fatal("stale registration restored an obsolete token or ActivityKit eligibility")
	}

	post(t, f.server, "/v1/devices", newer, 2, 204)
	event.EventID = "30000000-0000-4000-8000-000000000012"
	event.MutationID = updateID
	post(t, f.server, "/v1/events", event, 1, 204)
	if len(f.push.messages) != 1 {
		t.Fatal("same revision resurrected the token that APNs invalidated")
	}

	rotated := newer
	rotated.Revision++
	rotated.Kinds = []string{"sleep", "diaper"}
	post(t, f.server, "/v1/devices", rotated, 2, 204)
	cold := rotated
	cold.Revision++
	cold.DeviceToken = ""
	cold.RetainDeviceToken = true
	cold.Kinds = []string{"diaper"}
	cold.PushToStartToken = ""
	post(t, f.server, "/v1/devices", cold, 2, 204)
	event.EventID = "30000000-0000-4000-8000-000000000013"
	event.MutationID = "40000000-0000-4000-8000-000000000013"
	post(t, f.server, "/v1/events", event, 1, 204)
	if len(f.push.messages) != 1 {
		t.Fatal("cold registration did not apply a disabled event kind")
	}
	diaper := f.event("diaper", "created", "40000000-0000-4000-8000-000000000014", 0)
	diaper.EventID = "30000000-0000-4000-8000-000000000014"
	post(t, f.server, "/v1/events", diaper, 1, 204)
	if len(f.push.messages) != 2 || f.push.messages[1].token != rotated.DeviceToken {
		t.Fatal("cold registration did not preserve the current APNs token")
	}
}

func TestActivityReportRevisionsFenceRotationAndTerminal(t *testing.T) {
	f := newFixture(t, false)
	created := f.event("sleep", "created", createID, 0)
	post(t, f.server, "/v1/events", created, 1, 204)
	current := f.activityReport()
	current.Revision = 2
	old := current
	old.Revision = 1
	old.PushToken = strings.Repeat("aa", 40)
	old.WebAuthToken = "delayed-guest"
	verifyOutOfOrder := func(older, newer activitiesRequest) {
		t.Helper()
		verifier := delayedRegistrationVerifier{entered: make(chan struct{}), resume: make(chan struct{})}
		f.server.identity = verifier.resolve
		auth := credentials{hash: secretHash(authorization(2)), started: f.now}
		done := make(chan error, 1)
		go func() { done <- f.server.activity(context.Background(), older, auth) }()
		<-verifier.entered
		err := f.server.activity(context.Background(), newer, auth)
		close(verifier.resume)
		if err != nil {
			t.Fatalf("new activity revision failed: %v", err)
		}
		if err := <-done; err != nil {
			t.Fatalf("out-of-order activity report should be an idempotent no-op: %v", err)
		}
	}
	verifyOutOfOrder(old, current)
	f.now = f.now.Add(time.Second)
	update := f.event("sleep", "updated", updateID, 0)
	post(t, f.server, "/v1/events", update, 1, 204)
	if got := f.push.messages[len(f.push.messages)-1].token; got != current.PushToken {
		t.Fatal("older activity report overwrote the current token")
	}
	if state := f.push.messages[len(f.push.messages)-1].payload["aps"].(map[string]any)["content-state"].(map[string]any); state["pending"] != true {
		t.Fatalf("update content-state is not pending: %v", state)
	}
	conflict := current
	conflict.PushToken = old.PushToken
	post(t, f.server, "/v1/activities", conflict, 2, 400)

	old.Revision = 3
	terminal := current
	terminal.Revision, terminal.PushToken = 4, ""
	verifyOutOfOrder(old, terminal)
	// An ActivityKit instance ID cannot restart after its terminal observation.
	current.Revision = 5
	post(t, f.server, "/v1/activities", current, 2, 204)
	before := len(f.push.messages)
	f.now = f.now.Add(time.Second)
	ended := f.event("sleep", "ended", endID, 0)
	ended.End = &ended.OccurredAt
	post(t, f.server, "/v1/events", ended, 1, 204)
	if len(f.push.messages) != before+1 || f.push.messages[before].pushType != "alert" ||
		f.push.messages[before].payload["aps"].(map[string]any)["content-available"] != 1 {
		t.Fatal("terminal activity was resurrected by a late token or lost its background wake")
	}
}
