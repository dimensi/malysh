package main

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"
)

// Timer events are visible through the Live Activity alone: the start push
// carries the required alert and the created/ended alerts only back up devices
// that cannot receive a card. Non-timer kinds keep their plain alert
// notifications, and a known actorRole names the acting parent in the text.

func TestTimerStartSendsSingleLiveActivityPush(t *testing.T) {
	f := newFixture(t, false)
	created := f.event("breast", "created", createID, 0)
	created.SideStartedAt = created.Start
	post(t, f.server, "/v1/events", created, 1, 204)
	if got := len(f.push.messages); got != 1 {
		t.Fatalf("timer start submitted %d pushes, want one activity start", got)
	}
	start := f.push.messages[0]
	aps := start.payload["aps"].(map[string]any)
	alert := aps["alert"].(map[string]string)
	if start.pushType != "liveactivity" || start.token != f.guest.PushToStartToken ||
		aps["event"] != "start" || alert["body"] != "Кормление грудью началось" || alert["sound"] != "" {
		t.Fatalf("timer start was not the single visible live activity: %v", start.payload)
	}
	// The card carries the current side's start so the mirrored pending row
	// keeps running durations before the CloudKit import.
	state := aps["content-state"].(map[string]any)
	if got, want := state["sideStartedAt"], float64(created.Start)/1000-978307200; got != want {
		t.Fatalf("timer start content-state sideStartedAt = %v, want %v", got, want)
	}
}

func TestTimerStartAlertFallback(t *testing.T) {
	cases := []struct {
		name     string
		prepare  func(*relayFixture)
		outcomes []pushOutcome
		pushes   int
	}{
		{"activities disabled", func(f *relayFixture) {
			register := f.guest
			register.Revision++
			register.SuppressActivities = true
			post(t, f.server, "/v1/devices", register, 2, 204)
		}, nil, 1},
		{"no push-to-start token", func(f *relayFixture) {
			register := f.guest
			register.Revision++
			register.PushToStartToken = ""
			post(t, f.server, "/v1/devices", register, 2, 204)
		}, nil, 1},
		{"start rejected", nil, []pushOutcome{pushRejected}, 2},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newFixture(t, false)
			if tc.prepare != nil {
				tc.prepare(f)
			}
			f.push.outcomes = tc.outcomes
			post(t, f.server, "/v1/events", f.event("sleep", "created", createID, 0), 1, 204)
			if got := len(f.push.messages); got != tc.pushes {
				t.Fatalf("timer start submitted %d pushes, want %d", got, tc.pushes)
			}
			if tc.pushes == 2 && f.push.messages[0].pushType != "liveactivity" {
				t.Fatal("rejected start did not precede the fallback alert")
			}
			alert := f.push.messages[len(f.push.messages)-1]
			aps := alert.payload["aps"].(map[string]any)
			if alert.pushType != "alert" || alert.payload["partnerTransition"] != "created" ||
				aps["alert"].(map[string]string)["body"] != "Сон начался" {
				t.Fatalf("timer start did not fall back to a created alert: %v", alert.payload)
			}
		})
	}
}

func TestTimerEndUpdatesLiveActivityOnly(t *testing.T) {
	f := newFixture(t, false)
	post(t, f.server, "/v1/events", f.event("breast", "created", createID, 0), 1, 204)
	token := f.activityReport()
	post(t, f.server, "/v1/activities", token, 2, 204)
	f.now = f.now.Add(time.Second)
	ended := f.event("breast", "ended", endID, 0)
	ended.End = &ended.OccurredAt
	ended.LeftSeconds, ended.RightSeconds = 60.5, 120
	post(t, f.server, "/v1/events", ended, 1, 204)
	post(t, f.server, "/v1/events", ended, 1, 204)
	if got := len(f.push.messages); got != 2 {
		t.Fatalf("timer end submitted %d pushes, want the activity end only", got)
	}
	end := f.push.messages[1]
	aps := end.payload["aps"].(map[string]any)
	if end.pushType != "liveactivity" || end.token != token.PushToken ||
		aps["event"] != "end" || aps["alert"] != nil {
		t.Fatalf("timer end did not update the live activity: %v", end.payload)
	}
	// The finished card carries the accumulated durations, a finished timer
	// has no current side start.
	state := aps["content-state"].(map[string]any)
	if state["leftSeconds"] != 60.5 || state["rightSeconds"] != 120.0 || state["sideStartedAt"] != nil {
		t.Fatalf("timer end content-state lost the breast durations: %v", state)
	}
}

func TestTimerEndAlertFallback(t *testing.T) {
	cases := []struct {
		name   string
		report bool
		// dismiss runs after a reported token to close the live card.
		dismiss func(*relayFixture)
	}{
		{"activity never reported", false, nil},
		{"activity dismissed", true, func(f *relayFixture) {
			register := f.guest
			register.Revision++
			register.SuppressActivities = true
			post(t, f.server, "/v1/devices", register, 2, 204)
		}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newFixture(t, false)
			post(t, f.server, "/v1/events", f.event("breast", "created", createID, 0), 1, 204)
			if tc.report {
				token := f.activityReport()
				post(t, f.server, "/v1/activities", token, 2, 204)
			}
			if tc.dismiss != nil {
				tc.dismiss(f)
			}
			f.now = f.now.Add(time.Second)
			ended := f.event("breast", "ended", endID, 0)
			ended.End = &ended.OccurredAt
			post(t, f.server, "/v1/events", ended, 1, 204)
			alert := f.push.messages[len(f.push.messages)-1]
			aps := alert.payload["aps"].(map[string]any)
			if alert.pushType != "alert" || alert.payload["partnerTransition"] != "ended" ||
				aps["alert"].(map[string]string)["body"] != "Кормление грудью завершено" {
				t.Fatalf("timer end did not fall back to an ended alert: %v", alert.payload)
			}
		})
	}
}

func TestActorRoleAlertText(t *testing.T) {
	cases := []struct {
		role   string
		start  string
		ending string
	}{
		{"mother", "Мама начала сон", "Мама завершила сон"},
		{"father", "Папа начал сон", "Папа завершил сон"},
		{"parent", "Партнёр начал сон", "Партнёр завершил сон"},
		{"", "Сон начался", "Сон завершён"},
	}
	for _, tc := range cases {
		name := tc.role
		if name == "" {
			name = "empty"
		}
		t.Run(name, func(t *testing.T) {
			f := newFixture(t, false)
			created := f.event("sleep", "created", createID, 0)
			created.ActorRole = tc.role
			post(t, f.server, "/v1/events", created, 1, 204)
			if got := len(f.push.messages); got != 1 {
				t.Fatalf("role %q submitted %d pushes, want one activity start", tc.role, got)
			}
			startAlert := f.push.messages[0].payload["aps"].(map[string]any)["alert"].(map[string]string)
			if startAlert["body"] != tc.start || startAlert["sound"] != "" {
				t.Fatalf("role %q start alert: %v", tc.role, startAlert)
			}

			// Without a reported card the ended fallback alert names the same actor.
			f.now = f.now.Add(time.Second)
			ended := f.event("sleep", "ended", endID, 0)
			ended.End = &ended.OccurredAt
			ended.ActorRole = tc.role
			post(t, f.server, "/v1/events", ended, 1, 204)
			if got := len(f.push.messages); got != 2 {
				t.Fatalf("role %q submitted %d pushes after the end, want one alert", tc.role, got)
			}
			endedAlert := f.push.messages[1]
			if body := endedAlert.payload["aps"].(map[string]any)["alert"].(map[string]string)["body"]; body != tc.ending {
				t.Fatalf("role %q ended alert body: %q", tc.role, body)
			}
		})
	}

	// The created fallback alert carries the same actor text.
	f := newFixture(t, false)
	suppressed := f.guest
	suppressed.Revision++
	suppressed.SuppressActivities = true
	post(t, f.server, "/v1/devices", suppressed, 2, 204)
	created := f.event("breast", "created", createID, 0)
	created.ActorRole = "mother"
	post(t, f.server, "/v1/events", created, 1, 204)
	if got := len(f.push.messages); got != 1 || f.push.messages[0].pushType != "alert" {
		t.Fatalf("role fallback submitted %d pushes, want one created alert", got)
	}
	if body := f.push.messages[0].payload["aps"].(map[string]any)["alert"].(map[string]string)["body"]; body != "Мама начала кормление грудью" {
		t.Fatalf("role fallback alert body: %q", body)
	}

}

func TestNonTimerKindsKeepCreatedAlert(t *testing.T) {
	cases := []struct {
		kind string
		role string
		want string
	}{
		{"bottle", "father", "Папа записал бутылочку"},
		{"bottle", "", "Добавлена запись о кормлении из бутылочки"},
		{"diaper", "mother", "Мама сменила подгузник"},
		{"diaper", "", "Добавлена запись о смене подгузника"},
	}
	for _, tc := range cases {
		t.Run(tc.kind+"/"+tc.role, func(t *testing.T) {
			f := newFixture(t, false)
			register := f.guest
			register.Revision++
			register.Kinds = []string{"sleep", "breast", "bottle", "diaper"}
			post(t, f.server, "/v1/devices", register, 2, 204)
			created := f.event(tc.kind, "created", createID, 0)
			created.ActorRole = tc.role
			post(t, f.server, "/v1/events", created, 1, 204)
			if got := len(f.push.messages); got != 1 {
				t.Fatalf("kind %s submitted %d pushes, want one alert", tc.kind, got)
			}
			push := f.push.messages[0]
			alert := push.payload["aps"].(map[string]any)["alert"].(map[string]string)
			if push.pushType != "alert" || push.token != f.guest.DeviceToken || alert["body"] != tc.want {
				t.Fatalf("kind %s did not keep its alert notification: %v", tc.kind, push.payload)
			}
		})
	}
}

// The alert push carries the event itself, so the recipient can insert the
// record before CloudKit imports it. Comparing the marshaled object keeps
// the exact wire shape, including the omission of absent keys.
func TestAlertPayloadCarriesPartnerEvent(t *testing.T) {
	f := newFixture(t, false)
	register := f.guest
	register.Revision++
	register.Kinds = []string{"sleep", "breast", "bottle", "diaper"}
	post(t, f.server, "/v1/devices", register, 2, 204)

	bottle := f.event("bottle", "created", createID, 0)
	bottle.EventID = "30000000-0000-4000-8000-000000000021"
	bottle.ActorRole, bottle.BottleType, bottle.VolumeML = "mother", "expressed", 90
	post(t, f.server, "/v1/events", bottle, 1, 204)
	if got := len(f.push.messages); got != 1 {
		t.Fatalf("bottle submitted %d pushes, want one alert", got)
	}
	assertPartnerEvent(t, f.push.messages[0], map[string]any{
		"eventID": bottle.EventID, "diaryID": guestDiary, "kind": "bottle",
		"start": bottle.Start, "occurredAt": bottle.OccurredAt,
		"actorRole": "mother", "bottleType": "expressed", "volumeML": 90,
	})

	diaper := f.event("diaper", "created", updateID, 0)
	diaper.EventID = "30000000-0000-4000-8000-000000000022"
	diaper.DiaperType = "dirty"
	post(t, f.server, "/v1/events", diaper, 1, 204)
	if got := len(f.push.messages); got != 2 {
		t.Fatalf("diaper submitted %d pushes, want one more alert", got)
	}
	assertPartnerEvent(t, f.push.messages[1], map[string]any{
		"eventID": diaper.EventID, "diaryID": guestDiary, "kind": "diaper",
		"start": diaper.Start, "occurredAt": diaper.OccurredAt, "diaperType": "dirty",
	})

	// A timer start keeps its fields when no Live Activity is available.
	suppressed := register
	suppressed.Revision++
	suppressed.SuppressActivities = true
	post(t, f.server, "/v1/devices", suppressed, 2, 204)
	sleep := f.event("sleep", "created", endID, 0)
	sleep.EventID = "30000000-0000-4000-8000-000000000023"
	post(t, f.server, "/v1/events", sleep, 1, 204)
	if got := len(f.push.messages); got != 3 {
		t.Fatalf("sleep start submitted %d pushes, want one fallback alert", got)
	}
	assertPartnerEvent(t, f.push.messages[2], map[string]any{
		"eventID": sleep.EventID, "diaryID": guestDiary, "kind": "sleep",
		"start": sleep.Start, "occurredAt": sleep.OccurredAt,
	})

	f.now = f.now.Add(time.Second)
	ended := f.event("sleep", "ended", "30000000-0000-4000-8000-000000000024", 0)
	ended.EventID = sleep.EventID
	ended.End = &ended.OccurredAt
	post(t, f.server, "/v1/events", ended, 1, 204)
	if got := len(f.push.messages); got != 4 {
		t.Fatalf("sleep end submitted %d pushes, want one ended alert", got)
	}
	assertPartnerEvent(t, f.push.messages[3], map[string]any{
		"eventID": ended.EventID, "diaryID": guestDiary, "kind": "sleep",
		"start": ended.Start, "end": *ended.End, "occurredAt": ended.OccurredAt,
	})

	// A finished breast carries its accumulated per-side durations so the
	// recipient's pending row shows them before the CloudKit import.
	f.now = f.now.Add(time.Second)
	fed := f.event("breast", "ended", "30000000-0000-4000-8000-000000000025", 0)
	fed.EventID = "30000000-0000-4000-8000-000000000026"
	fed.End = &fed.OccurredAt
	fed.LeftSeconds, fed.RightSeconds = 420.5, 90
	post(t, f.server, "/v1/events", fed, 1, 204)
	if got := len(f.push.messages); got != 5 {
		t.Fatalf("breast end submitted %d pushes, want one ended alert", got)
	}
	assertPartnerEvent(t, f.push.messages[4], map[string]any{
		"eventID": fed.EventID, "diaryID": guestDiary, "kind": "breast",
		"start": fed.Start, "end": *fed.End, "occurredAt": fed.OccurredAt,
		"leftSeconds": 420.5, "rightSeconds": 90,
	})

	// A feed excluded from reminders carries its flag, so the recipient's interval
	// keeps its previous anchor until the CloudKit import.
	f.now = f.now.Add(time.Second)
	snack := f.event("bottle", "created", "30000000-0000-4000-8000-000000000027", 0)
	snack.EventID = "30000000-0000-4000-8000-000000000028"
	snack.BottleType, snack.VolumeML, snack.ExcludedFromReminders = "formula", 30, true
	post(t, f.server, "/v1/events", snack, 1, 204)
	if got := len(f.push.messages); got != 6 {
		t.Fatalf("excluded bottle submitted %d pushes, want one more alert", got)
	}
	assertPartnerEvent(t, f.push.messages[5], map[string]any{
		"eventID": snack.EventID, "diaryID": guestDiary, "kind": "bottle",
		"start": snack.Start, "occurredAt": snack.OccurredAt,
		"bottleType": "formula", "volumeML": 30, "excludedFromReminders": true,
	})
}

func assertPartnerEvent(t *testing.T, push notification, want map[string]any) {
	t.Helper()
	encoded, err := json.Marshal(push.payload["partnerEvent"])
	if err != nil {
		t.Fatal(err)
	}
	expected, err := json.Marshal(want)
	if err != nil {
		t.Fatal(err)
	}
	if string(encoded) != string(expected) {
		t.Fatalf("partnerEvent = %s, want %s", encoded, expected)
	}
}

func TestLocalizedAlertCapabilityUsesKeysAndKeepsOldFingerprint(t *testing.T) {
	f := newFixture(t, false)
	register := f.guest
	register.Revision++
	register.Kinds = []string{"sleep", "breast", "bottle", "diaper"}
	register.LocalizedAlertsV1 = true
	post(t, f.server, "/v1/devices", register, 2, 204)
	// A retry with the same revision and flag stays idempotent.
	post(t, f.server, "/v1/devices", register, 2, 204)
	// Changing only the flag at the same revision changes the fingerprint.
	withoutFlag := register
	withoutFlag.LocalizedAlertsV1 = false
	post(t, f.server, "/v1/devices", withoutFlag, 2, 400)

	bottle := f.event("bottle", "created", createID, 0)
	bottle.EventID = "30000000-0000-4000-8000-000000000041"
	bottle.ActorRole = "mother"
	bottle.VolumeML = 120
	post(t, f.server, "/v1/events", bottle, 1, 204)
	if got := len(f.push.messages); got != 1 || f.push.messages[0].pushType != "alert" {
		t.Fatalf("localized bottle submitted %d pushes, want one alert", got)
	}
	alert, ok := f.push.messages[0].payload["aps"].(map[string]any)["alert"].(map[string]any)
	if !ok {
		t.Fatalf("localized alert is not a dictionary: %v", f.push.messages[0].payload)
	}
	if alert["title-loc-key"] != "notification.partner.title" ||
		alert["loc-key"] != "notification.partner.mother.bottle.recorded" {
		t.Fatalf("localized alert keys: %v", alert)
	}
	if _, exists := alert["loc-args"]; exists {
		t.Fatalf("remote preview must not expose volume: %v", alert)
	}
	if partnerEvent, ok := f.push.messages[0].payload["partnerEvent"].(map[string]any); !ok ||
		partnerEvent["volumeML"] != 120 {
		t.Fatalf("partnerEvent must still carry volume: %v", f.push.messages[0].payload)
	}
	if _, exists := alert["title"]; exists {
		t.Fatalf("localized alert kept plain title: %v", alert)
	}
	if _, exists := alert["body"]; exists {
		t.Fatalf("localized alert kept plain body: %v", alert)
	}

	// ActivityKit has its own nested alert.title/alert.body localization structure.
	sleep := f.event("sleep", "created", updateID, 0)
	sleep.EventID = "30000000-0000-4000-8000-000000000042"
	sleep.ActorRole = "father"
	post(t, f.server, "/v1/events", sleep, 1, 204)
	if got := len(f.push.messages); got != 2 || f.push.messages[1].pushType != "liveactivity" {
		t.Fatalf("localized start submitted %d pushes, want one activity start", got)
	}
	activityAlert, ok := f.push.messages[1].payload["aps"].(map[string]any)["alert"].(map[string]any)
	if !ok {
		t.Fatalf("localized activity alert is not a dictionary: %v", f.push.messages[1].payload)
	}
	title, titleOK := activityAlert["title"].(map[string]any)
	body, bodyOK := activityAlert["body"].(map[string]any)
	if !titleOK || !bodyOK || title["loc-key"] != "notification.partner.title" ||
		body["loc-key"] != "notification.partner.father.sleep.started" {
		t.Fatalf("localized activity alert: %v", activityAlert)
	}

	// When an update arrives before the create, the start alert still names the creator,
	// while the content-state keeps the latest event state.
	orderedEventID := "30000000-0000-4000-8000-000000000044"
	updatedFirst := f.event("breast", "updated", "30000000-0000-4000-8000-000000000045", 0)
	updatedFirst.EventID = orderedEventID
	updatedFirst.Side = "right"
	updatedFirst.ActorRole = "father"
	post(t, f.server, "/v1/events", updatedFirst, 1, 204)
	createdAfter := f.event("breast", "created", "30000000-0000-4000-8000-000000000046", time.Second)
	createdAfter.EventID = orderedEventID
	createdAfter.Side = "left"
	createdAfter.ActorRole = "mother"
	before := len(f.push.messages)
	post(t, f.server, "/v1/events", createdAfter, 1, 204)
	if got := len(f.push.messages) - before; got != 1 || f.push.messages[before].pushType != "liveactivity" {
		t.Fatalf("created after update submitted %d pushes, want one activity start", got)
	}
	orderedAlert, ok := f.push.messages[before].payload["aps"].(map[string]any)["alert"].(map[string]any)
	if !ok {
		t.Fatalf("ordered localized activity alert is not a dictionary: %v", f.push.messages[before].payload)
	}
	if body, ok := orderedAlert["body"].(map[string]any); !ok ||
		body["loc-key"] != "notification.partner.mother.breast.started" {
		t.Fatalf("ordered localized activity alert names the wrong actor: %v", orderedAlert)
	}

	// An older client can re-register with a newer revision and receives the old text again.
	rollback := register
	rollback.Revision++
	rollback.LocalizedAlertsV1 = false
	post(t, f.server, "/v1/devices", rollback, 2, 204)
	diaper := f.event("diaper", "created", endID, 0)
	diaper.EventID = "30000000-0000-4000-8000-000000000043"
	post(t, f.server, "/v1/events", diaper, 1, 204)
	oldAlert := f.push.messages[len(f.push.messages)-1].payload["aps"].(map[string]any)["alert"].(map[string]string)
	if oldAlert["title"] != "Малыш" || oldAlert["body"] != "Добавлена запись о смене подгузника" {
		t.Fatalf("rolled back client alert = %v", oldAlert)
	}
}

// LOC: the server renders the recipient's app language for both APNs alert types.
func TestRegisteredAppLanguageOverridesDeviceLocalization(t *testing.T) {
	for _, example := range []struct{ language, title, bottle, sleep string }{
		{"ru", "Малыш", "Мама записала бутылочку", "Папа начал сон"},
		{"kk-Cyrl", "Malysh", "Ана бөтелке жазбасын қосты", "Әке ұйқыны бастады"},
		{"en-US", "Malysh", "Mom logged a bottle", "Dad started sleep"},
	} {
		t.Run(example.language, func(t *testing.T) {
			f := newFixture(t, false)
			register := f.guest
			register.Revision++
			register.Kinds = []string{"sleep", "bottle"}
			register.LocalizedAlertsV1 = true
			register.AlertLanguage = example.language
			post(t, f.server, "/v1/devices", register, 2, 204)
			post(t, f.server, "/v1/devices", register, 2, 204)
			invalid := register
			invalid.AlertLanguage = "unsupported"
			post(t, f.server, "/v1/devices", invalid, 2, 400)
			changed := register
			changed.AlertLanguage = "ru"
			if register.AlertLanguage == "ru" {
				changed.AlertLanguage = "en-US"
			}
			post(t, f.server, "/v1/devices", changed, 2, 400)
			bottle := f.event("bottle", "created", createID, 0)
			bottle.ActorRole, bottle.VolumeML = "mother", 120
			post(t, f.server, "/v1/events", bottle, 1, 204)
			if len(f.push.messages) != 1 {
				t.Fatalf("expected bottle alert, got %d", len(f.push.messages))
			}
			alert := f.push.messages[0].payload["aps"].(map[string]any)["alert"].(map[string]string)
			if alert["title"] != example.title || alert["body"] != example.bottle {
				t.Fatalf("bottle alert: %v", alert)
			}
			sleep := f.event("sleep", "created", updateID, 0)
			sleep.ActorRole = "father"
			sleep.EventID = "30000000-0000-4000-8000-000000000047"
			post(t, f.server, "/v1/events", sleep, 1, 204)
			if len(f.push.messages) != 2 || f.push.messages[1].pushType != "liveactivity" {
				t.Fatal("expected Live Activity start alert")
			}
			alert = f.push.messages[1].payload["aps"].(map[string]any)["alert"].(map[string]string)
			if alert["title"] != example.title || alert["body"] != example.sleep {
				t.Fatalf("activity alert: %v", alert)
			}
			changed.Revision++
			post(t, f.server, "/v1/devices", changed, 2, 204)
			bottle.EventID = "30000000-0000-4000-8000-000000000048"
			bottle.MutationID = "30000000-0000-4000-8000-000000000049"
			post(t, f.server, "/v1/events", bottle, 1, 204)
			if len(f.push.messages) != 3 {
				t.Fatal("expected another alert after language change")
			}
			alert = f.push.messages[2].payload["aps"].(map[string]any)["alert"].(map[string]string)
			if alert["body"] != partnerAlertStrings[changed.AlertLanguage][localizedBodyKey(bottle.eventInput)] {
				t.Fatalf("alert after language change: %v", alert)
			}
		})
	}
}

// LOC: keep the deployable server translations identical to the app catalog.
func TestPartnerAlertTranslationsMatchStringCatalog(t *testing.T) {
	data, err := os.ReadFile("../../Resources/Localizable.xcstrings")
	if err != nil {
		t.Fatal(err)
	}
	var catalog struct {
		Strings map[string]struct {
			Localizations map[string]struct{ StringUnit struct{ Value string } }
		}
	}
	if err := json.Unmarshal(data, &catalog); err != nil {
		t.Fatal(err)
	}
	for _, language := range []string{"ru", "kk-Cyrl", "en-US"} {
		count := 0
		for key, entry := range catalog.Strings {
			parts := strings.Split(key, ".")
			if key != "notification.partner.title" && !(len(parts) == 5 && parts[0] == "notification" && parts[1] == "partner" &&
				(parts[2] == "mother" || parts[2] == "father" || parts[2] == "parent" || parts[2] == "generic")) {
				continue
			}
			count++
			if got, want := partnerAlertStrings[language][key], entry.Localizations[language].StringUnit.Value; got != want || got == "" {
				t.Errorf("%s %s missing or stale", language, key)
			}
		}
		if count != len(partnerAlertStrings[language]) {
			t.Errorf("%s alert count mismatch", language)
		}
	}
}
