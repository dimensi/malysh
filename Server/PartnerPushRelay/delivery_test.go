package main

import (
	"testing"
	"time"
)

// Timer events are visible through the Live Activity alone: the start push is
// silent and the created/ended alerts only back up devices that cannot
// receive a card. Non-timer kinds keep their plain alert notifications.

func TestTimerStartPrefersSilentLiveActivity(t *testing.T) {
	f := newFixture(t, true)
	post(t, f.server, "/v1/events", f.event("sleep", "created", createID, 0), 1, 204)
	if got := len(f.push.messages); got != 1 {
		t.Fatalf("timer start submitted %d pushes, want one activity start", got)
	}
	start := f.push.messages[0]
	aps := start.payload["aps"].(map[string]any)
	if start.pushType != "liveactivity" || start.token != f.guest.PushToStartToken ||
		aps["event"] != "start" || aps["alert"] != nil {
		t.Fatalf("timer start was not a silent live activity push: %v", start.payload)
	}
}

func TestTimerStartAlertFallback(t *testing.T) {
	cases := []struct {
		name     string
		prepare  func(*relayFixture)
		outcomes []pushOutcome
	}{
		{"activities disabled", func(f *relayFixture) {
			register := f.guest
			register.Revision++
			register.SuppressActivities = true
			post(t, f.server, "/v1/devices", register, 2, 204)
		}, nil},
		{"no push-to-start token", func(f *relayFixture) {
			register := f.guest
			register.Revision++
			register.PushToStartToken = ""
			post(t, f.server, "/v1/devices", register, 2, 204)
		}, nil},
		{"start rejected", nil, []pushOutcome{pushRejected}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newFixture(t, true)
			if tc.prepare != nil {
				tc.prepare(f)
			}
			f.push.outcomes = tc.outcomes
			post(t, f.server, "/v1/events", f.event("sleep", "created", createID, 0), 1, 204)
			alert := f.push.messages[len(f.push.messages)-1]
			aps := alert.payload["aps"].(map[string]any)
			if len(f.push.messages) > 2 || alert.pushType != "alert" ||
				alert.payload["partnerTransition"] != "created" ||
				aps["alert"].(map[string]string)["body"] != "Сон начался" {
				t.Fatalf("timer start did not fall back to a created alert: %v", alert.payload)
			}
		})
	}
}

func TestTimerEndPrefersLiveActivityOverAlert(t *testing.T) {
	f := newFixture(t, true)
	post(t, f.server, "/v1/events", f.event("breast", "created", createID, 0), 1, 204)
	token := f.activityReport()
	post(t, f.server, "/v1/activities", token, 2, 204)
	f.now = f.now.Add(time.Second)
	ended := f.event("breast", "ended", endID, 0)
	ended.End = &ended.OccurredAt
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
			f := newFixture(t, true)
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

func TestNonTimerKindsKeepCreatedAlert(t *testing.T) {
	f := newFixture(t, true)
	register := f.guest
	register.Revision++
	register.Kinds = []string{"sleep", "breast", "bottle", "diaper"}
	post(t, f.server, "/v1/devices", register, 2, 204)
	bottle := f.event("bottle", "created", createID, 0)
	bottle.EventID = "40000000-0000-4000-8000-000000000001"
	post(t, f.server, "/v1/events", bottle, 1, 204)
	diaper := f.event("diaper", "created", updateID, 0)
	diaper.EventID = "40000000-0000-4000-8000-000000000002"
	post(t, f.server, "/v1/events", diaper, 1, 204)
	if got := len(f.push.messages); got != 2 {
		t.Fatalf("bottle and diaper submitted %d pushes, want one alert each", got)
	}
	for index, want := range []string{
		"Добавлена запись о кормлении из бутылочки",
		"Добавлена запись о смене подгузника",
	} {
		push := f.push.messages[index]
		alert := push.payload["aps"].(map[string]any)["alert"].(map[string]string)
		if push.pushType != "alert" || push.token != f.guest.DeviceToken || alert["body"] != want {
			t.Fatalf("kind %d did not keep its alert notification: %v", index, push.payload)
		}
	}
}
