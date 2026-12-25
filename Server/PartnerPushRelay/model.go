package main

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"math"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	deviceTTL   = 30 * 24 * time.Hour
	eventTTL    = 48 * time.Hour
	queueTTL    = 24 * time.Hour
	freshFor    = 45 * time.Second
	maxDevices  = 10
	maxFamilies = 20
)

var (
	errInvalid      = errors.New("invalid input")
	errUnauthorized = errors.New("invalid installation")
	errForbidden    = errors.New("access denied")
	errConflict     = errors.New("stale or ambiguous request")
	errThrottled    = errors.New("request limit")
	errUnavailable  = errors.New("relay unavailable")
	uuidPattern     = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)
)

type environment struct {
	container string
	cloud     string
	topic     string
	apns      string
}

var environments = map[string]environment{
	"sandbox":    {"iCloud.dev.dimensi.malysh.dev", "development", "dev.dimensi.malysh.dev", "https://api.sandbox.push.apple.com"},
	"production": {"iCloud.dev.dimensi.malysh", "production", "dev.dimensi.malysh", "https://api.push.apple.com"},
}

type installationRequest struct {
	Environment    string `json:"environment"`
	InstallationID string `json:"installationID"`
}

func (i installationRequest) valid() bool {
	_, ok := environments[i.Environment]
	return ok && validUUID(i.InstallationID)
}

func (i installationRequest) key() string { return "i/" + i.Environment + "/" + i.InstallationID }

type diaryRef struct {
	ID              string `json:"id"`
	ShareRecordName string `json:"shareRecordName"`
	ZoneName        string `json:"zoneName"`
	OwnerRecordName string `json:"ownerRecordName"`
	IsOwner         *bool  `json:"isOwner"`
}

type signedRequest struct {
	installationRequest
	Diary        diaryRef `json:"diary"`
	WebAuthToken string   `json:"webAuthToken"`
}

func (s signedRequest) valid() bool {
	return s.installationRequest.valid() && s.validCloudKitCredentials()
}

func (s signedRequest) validCloudKitCredentials() bool {
	return validDiaryRef(s.Diary) && validString(s.WebAuthToken, 4096)
}

func validDiaryRef(d diaryRef) bool {
	return validUUID(d.ID) && d.IsOwner != nil &&
		validString(d.ShareRecordName, 255) && validString(d.ZoneName, 255) &&
		validString(d.OwnerRecordName, 255) && d.OwnerRecordName != "__defaultOwner__"
}

type rosterParticipant struct {
	RecordName string `json:"recordName"`
	Permission string `json:"permission"` // owner, readWrite or readOnly
}

// partnerRoster is the owner-built participant list that replaces the
// private/shared database share lookup for accounts whose Apple ID has
// Advanced Data Protection: CloudKit answers ACCESS_DENIED for those
// databases while the public identity endpoint keeps working. A revoked
// roster is the owner-only tombstone published when sharing stops.
type partnerRoster struct {
	Version         int                 `json:"version"`
	DiaryID         string              `json:"diaryID"`
	OwnerRecordName string              `json:"ownerRecordName"`
	IssuedAt        int64               `json:"issuedAt"`
	Participants    []rosterParticipant `json:"participants"`
	Revoked         bool                `json:"revoked,omitempty"`
}

func (r partnerRoster) valid(d diaryRef) bool {
	if r.Version != 1 || !validUUID(r.DiaryID) || r.DiaryID != d.ID ||
		r.OwnerRecordName != d.OwnerRecordName || r.IssuedAt <= 0 ||
		len(r.Participants) == 0 || len(r.Participants) > 32 {
		return false
	}
	seen := make(map[string]bool, len(r.Participants))
	owner := ""
	owners := 0
	for _, participant := range r.Participants {
		if !validString(participant.RecordName, 255) || !validPermission(participant.Permission) ||
			seen[participant.RecordName] {
			return false
		}
		seen[participant.RecordName] = true
		if participant.Permission == "owner" {
			owner = participant.RecordName
			owners++
		}
	}
	if owners != 1 || owner != d.OwnerRecordName {
		return false
	}
	// The revoked roster carries no participants besides the diary owner.
	return !r.Revoked || len(r.Participants) == 1
}

func validPermission(permission string) bool {
	return permission == "owner" || permission == "readWrite" || permission == "readOnly"
}

type devicesRequest struct {
	signedRequest
	EpochID                string         `json:"epochID,omitempty"`
	ExpectedRegistrationID string         `json:"expectedRegistrationID,omitempty"`
	ExpectedRevision       uint64         `json:"expectedRevision,omitempty"`
	Revision               uint64         `json:"revision"`
	RegistrationID         string         `json:"registrationID,omitempty"`
	DeviceToken            string         `json:"deviceToken"`
	RetainDeviceToken      bool           `json:"retainDeviceToken"`
	PushToStartToken       string         `json:"pushToStartToken"`
	Kinds                  []string       `json:"kinds"`
	SuppressActivities     bool           `json:"suppressActivities,omitempty"`
	LocalizedAlertsV1      bool           `json:"localizedAlertsV1,omitempty"`
	AlertLanguage          string         `json:"alertLanguage,omitempty"`
	Roster                 *partnerRoster `json:"roster,omitempty"`
}

type rosterRevocationRequest struct {
	devicesRequest
	FinalDeletion bool `json:"finalDeletion"`
}

func (d devicesRequest) valid() bool {
	if !d.signedRequest.valid() || d.Revision == 0 || !validToken(d.DeviceToken) || !validToken(d.PushToStartToken) || len(d.Kinds) > 4 {
		return false
	}
	if d.RegistrationID != "" && !validUUID(d.RegistrationID) {
		return false
	}
	if d.AlertLanguage != "" && (!d.LocalizedAlertsV1 || partnerAlertStrings[d.AlertLanguage] == nil) {
		return false
	}
	if d.RetainDeviceToken && (d.DeviceToken != "" || len(d.Kinds) == 0) {
		return false
	}
	seen := make(map[string]bool)
	for _, kind := range d.Kinds {
		if !validKind(kind) || seen[kind] {
			return false
		}
		seen[kind] = true
	}
	// Only the diary owner may publish a roster; guests rely on the stored one.
	return d.Roster == nil || (d.Roster.valid(d.Diary) && *d.Diary.IsOwner)
}

type unregisterRequest struct {
	installationRequest
	DiaryID string `json:"diaryID"`
}

type exactUnregisterRequest struct {
	installationRequest
	Diary          diaryRef `json:"diary"`
	EpochID        string   `json:"epochID,omitempty"`
	Revision       uint64   `json:"revision"`
	RegistrationID string   `json:"registrationID"`
	OperationID    string   `json:"operationID"`
}

type retireInstallationRequest struct {
	installationRequest
	EpochID     string `json:"epochID,omitempty"`
	OperationID string `json:"operationID"`
}

type eventRequest struct {
	signedRequest
	eventInput
}

type eventInput struct {
	EventID       string  `json:"eventID"`
	MutationID    string  `json:"mutationID"`
	Transition    string  `json:"transition"`
	Kind          string  `json:"kind"`
	OccurredAt    int64   `json:"occurredAt"`
	Start         int64   `json:"start"`
	End           *int64  `json:"end,omitempty"`
	Side          string  `json:"side,omitempty"`
	ActorRole     string  `json:"actorRole,omitempty"`
	Deleted       bool    `json:"deleted,omitempty"`
	BottleType    string  `json:"bottleType,omitempty"`
	VolumeML      int     `json:"volumeML,omitempty"`
	DiaperType    string  `json:"diaperType,omitempty"`
	LeftSeconds   float64 `json:"leftSeconds,omitempty"`
	RightSeconds  float64 `json:"rightSeconds,omitempty"`
	SideStartedAt int64   `json:"sideStartedAt,omitempty"`
	// ExcludedFromReminders marks a bottle or breast feed that must not anchor the
	// recipient's feeding interval. Omitted when false, so older event rows and
	// fingerprints stay byte-identical.
	ExcludedFromReminders bool `json:"excludedFromReminders,omitempty"`
}

func (e eventInput) valid(now time.Time) bool {
	latest := now.Add(2 * time.Minute).UnixMilli()
	if !validUUID(e.EventID) || !validUUID(e.MutationID) || !validKind(e.Kind) ||
		e.Start <= 0 || e.Start > latest || e.OccurredAt <= 0 || e.OccurredAt > latest ||
		(e.End != nil && (*e.End < e.Start || *e.End > latest)) {
		return false
	}
	switch e.ActorRole {
	case "", "mother", "father", "parent":
	default:
		return false
	}
	if e.Side != "" && (e.Kind != "breast" || (e.Side != "left" && e.Side != "right")) {
		return false
	}
	if !e.detailsValid() {
		return false
	}
	if !e.durationsValid(latest) {
		return false
	}
	if e.Deleted && e.Transition != "ended" {
		return false
	}
	switch e.Transition {
	case "created":
		return true
	case "updated":
		return e.isTimer() && e.End == nil
	case "ended":
		return e.isTimer() && e.End != nil
	default:
		return false
	}
}

func (e eventInput) isTimer() bool { return e.Kind == "sleep" || e.Kind == "breast" }

// detailsValid checks the optional bottle and diaper fields. Old clients
// send none of them, so an absent value stays valid; a provided value must
// belong to the event's kind and its domain, and a value on the wrong kind
// is rejected. Bottle and diaper events carry no end. Only a bottle or breast
// feed may be excluded from reminders.
func (e eventInput) detailsValid() bool {
	if !e.isTimer() && e.End != nil {
		return false
	}
	if e.BottleType != "" && (e.Kind != "bottle" || !validBottleType(e.BottleType)) {
		return false
	}
	if e.VolumeML != 0 && (e.Kind != "bottle" || e.VolumeML < 1 || e.VolumeML > 2000) {
		return false
	}
	if e.ExcludedFromReminders && e.Kind != "bottle" && e.Kind != "breast" {
		return false
	}
	return e.DiaperType == "" || (e.Kind == "diaper" && validDiaperType(e.DiaperType))
}

// durationsValid checks the optional breast-feeding fields. Old clients send
// none of them, so zero values stay valid on every kind; nonzero values must
// belong to a breast event, the seconds must be finite and non-negative, and
// a nonzero sideStartedAt must lie within the start and the same clock-skew
// tolerance as the other timestamps.
func (e eventInput) durationsValid(latest int64) bool {
	if e.LeftSeconds != 0 || e.RightSeconds != 0 || e.SideStartedAt != 0 {
		if e.Kind != "breast" {
			return false
		}
		if e.SideStartedAt != 0 && (e.SideStartedAt < e.Start || e.SideStartedAt > latest) {
			return false
		}
	}
	return finiteNonNegative(e.LeftSeconds) && finiteNonNegative(e.RightSeconds)
}

func finiteNonNegative(value float64) bool {
	return !math.IsNaN(value) && !math.IsInf(value, 0) && value >= 0
}

func (e eventInput) fresh(now time.Time) bool {
	return now.Sub(time.UnixMilli(e.OccurredAt)) <= freshFor
}

type activitiesRequest struct {
	signedRequest
	Revision   uint64 `json:"revision"`
	EventID    string `json:"eventID"`
	ActivityID string `json:"activityID"`
	StartID    string `json:"startID,omitempty"`
	PushToken  string `json:"pushToken"`
}

func (a activitiesRequest) valid() bool {
	return a.signedRequest.valid() && a.Revision > 0 && validUUID(a.EventID) &&
		validString(a.ActivityID, 128) && validToken(a.PushToken) &&
		(a.StartID == "" || startIDPattern.MatchString(a.StartID))
}

var startIDPattern = regexp.MustCompile(`^[0-9a-f]{32}$`)

func validUUID(value string) bool {
	return uuidPattern.MatchString(value) && value != "00000000-0000-0000-0000-000000000000"
}

func validString(value string, limit int) bool {
	return len(value) > 0 && len(value) <= limit && utf8.ValidString(value) &&
		strings.IndexFunc(value, unicode.IsControl) == -1
}

func validToken(value string) bool {
	if value == "" {
		return true
	}
	if len(value) < 32 || len(value) > 1024 {
		return false
	}
	_, err := hex.DecodeString(value)
	return err == nil
}

func validKind(kind string) bool {
	return kind == "sleep" || kind == "breast" || kind == "bottle" || kind == "diaper"
}

func validBottleType(value string) bool {
	return value == "formula" || value == "expressed"
}

func validDiaperType(value string) bool {
	return value == "wet" || value == "dirty" || value == "mixed"
}

func digest(parts ...string) string {
	encoded, _ := json.Marshal(parts)
	sum := sha256.Sum256(encoded)
	return hex.EncodeToString(sum[:])
}

func secretHash(header string) string {
	secret, ok := strings.CutPrefix(header, "Bearer ")
	if !ok || len(secret) != 43 {
		return ""
	}
	bytes, err := base64.RawURLEncoding.Strict().DecodeString(secret)
	if err != nil || len(bytes) != 32 {
		return ""
	}
	sum := sha256.Sum256(bytes)
	return hex.EncodeToString(sum[:])
}

type installation struct {
	SecretHash        string
	Participant       string
	Epoch             *registrationEpoch `json:",omitempty"`
	Families          map[string]string  // verified family -> local diary UUID
	Cleanup           map[string]string  // revoked family -> local diary UUID, until dismissal is attempted
	FencedFamilies    map[string]bool
	PendingUnregister map[string]string // family -> operation ID while old activities are dismissed
	RetireOperationID string
	Revoked           bool
}

func (i installation) matches(hash string) bool {
	return subtle.ConstantTimeCompare([]byte(i.SecretHash), []byte(hash)) == 1
}

type registration struct {
	Revision           uint64
	RegistrationID     string
	Fingerprint        string
	Participant        string
	DiaryID            string
	DeviceToken        string
	PushToStartToken   string
	Kinds              []string
	SuppressActivities bool
	LocalizedAlertsV1  bool   `json:",omitempty"`
	AlertLanguage      string `json:",omitempty"`
	Inactive           bool
	AppVersion         string `json:",omitempty"`
}

func (d registration) accepts(kind string) bool { return slices.Contains(d.Kinds, kind) }

func (d registration) acceptsActivity(kind string) bool {
	return !d.SuppressActivities && d.accepts(kind)
}

func deviceKey(family, id string) string             { return "d/" + family + "/" + id }
func familyKey(family string) string                 { return "f/" + family }
func eventKey(family, event string) string           { return "e/" + family + "/" + event }
func queueKey(family, event, id string) string       { return "q/" + family + "/" + event + "/" + id }
func activityIndexKey(family, id string) string      { return "a/" + family + "/" + id }
func activityFinalIndexKey(family, id string) string { return "af/" + family + "/" + id }

type eventState struct {
	Current   eventInput
	Actor     string
	Revision  uint64
	Timestamp int64
}

func (state *eventState) apply(event eventInput, actor string, now time.Time) {
	switch {
	case state.Revision == 0:
	case state.Current.Transition == "ended" && (state.Current.Deleted || !event.Deleted):
		return
	case state.Current.Transition != "created" && event.Transition == "created":
		return
	case event.Transition != "ended" && event.OccurredAt < state.Current.OccurredAt:
		return
	case event.Transition == state.Current.Transition && event.Transition != "ended" &&
		event.OccurredAt == state.Current.OccurredAt && event.MutationID <= state.Current.MutationID:
		return
	}
	state.Current = event
	state.Actor = actor
	state.Revision++
	// ActivityKit requires whole Unix seconds and uses them to order updates.
	state.Timestamp = max(now.Unix(), state.Timestamp+1)
}

type deviceQueue struct {
	CreatedSent    bool
	StartAttempted bool
	StartFailed    bool
	StartID        string
	StartRevision  uint64
	Suppressed     bool
	EndedSent      bool
	Activities     map[string]activityTarget
	LeaseID        string
	LeaseUntil     time.Time
}

type activityTarget struct {
	Token          string
	ReportRevision uint64
	Fingerprint    string
	Terminal       bool
	Final          bool
	Revision       uint64 // last attempted delivery of an event revision
}
