package main

import (
	"context"
	"errors"
	"net/http"
	"time"
)

const healthRosterTTL = 7 * 24 * time.Hour

type healthDenial string

func (e healthDenial) Error() string { return string(e) }

const (
	healthRosterExpired  healthDenial = "roster_expired"
	healthRevoked        healthDenial = "revoked"
	healthPermission     healthDenial = "permission"
	healthWrongCode      healthDenial = "code"
	errHealthRosterStale healthDenial = "roster_stale"
)

type healthAuthorization struct {
	guest         string
	write         bool
	verifiedShare bool
	roster        *storedRoster
}

func (a healthAuthorization) usesRoster() bool { return a.guest != "" || a.roster != nil }

type healthRosterState struct {
	storedRoster
	// Expiration removes access but does not remove the publication fence.
	ExpiresAt        int64                `json:"-"`
	DeletionRevision uint64               `json:"deletionRevision,omitempty"`
	Deletion         *healthDeletionFence `json:"deletion,omitempty"`
	// Receipts live in separate rows in the same table; this transient map holds
	// only the operation being checked within the current transaction.
	DeletionReceipts map[string]healthDeletionReceipt `json:"-"`
}

// All routes use the public identity and owner-published roster protocol.
func healthUsesRoster(_, _ string) bool {
	return true
}

func healthCloudAuthorization(environment, path string, ck cloudKit) healthAuthorize {
	legacyOwner := environment == "production" && path == "/v1/health"
	return healthIdentityAuthorization(ck.publicIdentity, legacyOwner)
}

func (a healthAuthorization) checkGuest(r healthRosterState, now time.Time) error {
	if r.Revoked {
		return healthRevoked
	}
	// A v1 client already proved current membership through CloudKit. An
	// unpublished roster grants it the legacy access, but once a roster is
	// published its participant and revocation fences apply to both routes.
	if a.verifiedShare && r.IssuedAt == 0 {
		return nil
	}
	if !a.verifiedShare && now.UnixMilli() >= r.ExpiresAt {
		return healthRosterExpired
	}
	switch r.Participants[a.guest] {
	case "readWrite":
		return nil
	case "readOnly":
		if a.write {
			return healthPermission
		}
		return nil
	default:
		return healthRevoked
	}
}

func (r healthRosterState) confirm(incoming *storedRoster, now time.Time, erase bool) (healthRosterState, error) {
	if incoming == nil {
		return healthRosterState{storedRoster: storedRoster{IssuedAt: r.IssuedAt, Revoked: true}}, nil
	}
	if r.Revoked {
		return healthRosterState{}, healthRevoked
	}
	same := sameParticipants(r.storedRoster, *incoming)
	if r.IssuedAt > incoming.IssuedAt ||
		(r.IssuedAt == incoming.IssuedAt && !same) {
		return healthRosterState{}, errHealthRosterStale
	}
	next := healthRosterState{storedRoster: *incoming}
	if !erase {
		next.ExpiresAt = now.Add(healthRosterTTL).UnixMilli()
		if same && r.ExpiresAt > now.Add(healthRosterTTL-24*time.Hour).UnixMilli() {
			next.ExpiresAt = r.ExpiresAt
		}
	}
	return next, nil
}

func healthIdentityAuthorization(resolve func(context.Context, string, string) (string, error), legacyOwner bool) healthAuthorize {
	return func(w http.ResponseWriter, ctx context.Context, input healthRequest, _ signedRequest) (string, bool, healthAuthorization) {
		var auth healthAuthorization
		caller, err := resolve(ctx, input.Environment, input.WebAuthToken)
		owner := caller == input.Diary.OwnerRecordName
		switch {
		case errors.Is(err, errForbidden):
			writeHealthError(w, http.StatusForbidden, "identity_denied")
			return "", false, auth
		case err != nil:
			writeHealthError(w, http.StatusServiceUnavailable, "identity_unavailable")
			return "", false, auth
		case caller != input.Account || owner != *input.Diary.IsOwner:
			writeHealthError(w, http.StatusForbidden, "identity_denied")
			return "", false, auth
		}

		if owner {
			if input.Action == "revoke" || input.Action == "cancelDeletion" || input.Action == "commitDeletion" ||
				(input.Action == "prepareDeletion" && input.DeletionMode == "accessOnly") ||
				input.Action == "statusDeletion" {
				if input.Roster != nil {
					w.WriteHeader(http.StatusBadRequest)
					return "", false, auth
				}
			} else if legacyOwner && input.Roster == nil {
				// Existing owners can access their own copy, but cannot grant
				// a guest access without publishing an owner roster.
			} else if input.Roster == nil || input.Roster.Revoked || !input.Roster.valid(input.Diary) {
				w.WriteHeader(http.StatusBadRequest)
				return "", false, auth
			} else {
				auth.roster = &storedRoster{
					IssuedAt:     input.Roster.IssuedAt,
					Participants: make(map[string]string, len(input.Roster.Participants)),
				}
				for _, participant := range input.Roster.Participants {
					auth.roster.Participants[digest(input.Environment, participant.RecordName)] = participant.Permission
				}
			}
		} else {
			if input.Roster != nil {
				writeHealthError(w, http.StatusForbidden, "permission")
				return "", false, auth
			}
			auth.guest = digest(input.Environment, caller)
			auth.write = input.Action == "push"
		}

		d := input.Diary
		// The local diary UUID is not part of the CloudKit share identity.
		return digest(input.Environment, d.OwnerRecordName, d.ZoneName, d.ShareRecordName), owner, auth
	}
}

func healthShareAuthorization(ck shareVerifier) healthAuthorize {
	return func(w http.ResponseWriter, ctx context.Context, input healthRequest, signed signedRequest) (string, bool, healthAuthorization) {
		var auth healthAuthorization
		if input.Roster != nil || input.Action == "roster" || input.Action == "revoke" {
			w.WriteHeader(http.StatusBadRequest)
			return "", false, auth
		}
		access, err := ck.verify(ctx, signed)
		if err != nil {
			if errors.Is(err, errForbidden) {
				writeHealthError(w, http.StatusForbidden, "share_denied")
			} else {
				writeHealthError(w, http.StatusServiceUnavailable, "share_unavailable")
			}
			return "", false, auth
		}
		if access.Family == "" || access.Current != digest(input.Environment, input.Account) || !access.Accepted[access.Current] {
			writeHealthError(w, http.StatusForbidden, "membership")
			return "", false, auth
		}
		owner := *input.Diary.IsOwner && access.Current == digest(input.Environment, input.Diary.OwnerRecordName)
		if input.Action == "push" && !owner && !access.CanWrite {
			writeHealthError(w, http.StatusForbidden, "permission")
			return "", false, auth
		}
		if !owner {
			auth.guest = access.Current
			auth.write = input.Action == "push"
			auth.verifiedShare = true
		}
		return access.Family, owner, auth
	}
}

func writeHealthRepositoryError(w http.ResponseWriter, err error) {
	var denied healthDenial
	switch {
	case errors.Is(err, errHealthConflict):
		w.WriteHeader(http.StatusConflict)
	case errors.Is(err, errHealthRosterStale):
		writeHealthError(w, http.StatusConflict, errHealthRosterStale.Error())
	case errors.As(err, &denied):
		writeHealthError(w, http.StatusForbidden, denied.Error())
	default:
		writeHealthError(w, http.StatusServiceUnavailable, "storage")
	}
}
