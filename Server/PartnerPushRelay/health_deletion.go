package main

import (
	"maps"
	"math"
	"strconv"
)

// This fence is specific to deletion of one Health family. While pending,
// existing encrypted patches are quarantined, not returned to any client.
// They are retained only so a proven CloudKit failure can be rolled back;
// finalization removes them. No new record or table is required.
type healthDeletionFence struct {
	OperationID        string `json:"operationID"`
	Fingerprint        string `json:"fingerprint"`
	CapabilityHash     string `json:"capabilityHash"`
	OriginalVersion    int64  `json:"originalVersion"`
	OriginalCapability string `json:"originalCapability,omitempty"`
	Mode               string `json:"mode"`
	Final              bool   `json:"final,omitempty"`
}

type healthDeletionReceipt struct {
	OperationID    string `json:"operationID"`
	Outcome        string `json:"outcome"`
	CapabilityHash string `json:"capabilityHash"`
	Fingerprint    string `json:"fingerprint"`
}

type healthDeletionIntent struct {
	OperationID string
	Mode        string
	Version     int64
	Revision    uint64
	Capability  string
}

func (i healthDeletionIntent) fingerprint() string {
	return digest(i.OperationID, i.Mode, strconv.FormatInt(i.Version, 10),
		strconv.FormatUint(i.Revision, 10), i.Capability)
}

func (f *healthDeletionFence) matchesHead(head healthSnapshot) bool {
	if f.Mode == "present" {
		return head.Version == f.OriginalVersion+1 && head.Capability == ""
	}
	if f.Mode == "accessOnly" {
		return head.Version == f.OriginalVersion && head.Capability == f.OriginalCapability
	}
	return f.Mode == "absent" && head.Version == f.OriginalVersion && head.Capability == ""
}

// beginHealthDeletion is called inside the same transaction as the head and
// roster writes. A changed head is not permission to erase a newer copy.
func beginHealthDeletion(state healthRosterState, head healthSnapshot, intent healthDeletionIntent) (healthRosterState, healthSnapshot, error) {
	if state.Deletion != nil {
		if state.Deletion.OperationID == intent.OperationID &&
			matchesHealthCapability(state.Deletion.Fingerprint, intent.fingerprint()) && !state.Deletion.Final &&
			state.Deletion.matchesHead(head) {
			return state, head, nil
		}
		return state, head, errHealthConflict
	}
	if state.DeletionRevision != intent.Revision || state.DeletionRevision == math.MaxUint64 ||
		(intent.Mode != "accessOnly" && head.Version != intent.Version) {
		return state, head, errHealthConflict
	}
	if _, exists := state.DeletionReceipts[intent.OperationID]; exists {
		return state, head, errHealthConflict
	}
	switch intent.Mode {
	case "present":
		if head.Version <= 0 || head.Version == math.MaxInt64 || head.Capability == "" ||
			!matchesHealthCapability(intent.Capability, head.Capability) {
			return state, head, errHealthConflict
		}
	case "absent":
		if head.Capability != "" {
			return state, head, errHealthConflict
		}
	case "accessOnly":
		if intent.Capability != "" || intent.Version != 0 {
			return state, head, errInvalid
		}
	default:
		return state, head, errInvalid
	}
	state.Deletion = &healthDeletionFence{
		OperationID: intent.OperationID, Fingerprint: intent.fingerprint(),
		CapabilityHash: digest(intent.Capability), OriginalVersion: head.Version,
		OriginalCapability: head.Capability, Mode: intent.Mode,
	}
	state.DeletionRevision++
	if intent.Mode == "present" {
		head.Version++
		head.Capability = ""
	}
	return state, head, nil
}

// A caller may cancel only after proving the original CloudKit target still
// exists; the server cannot independently read the private CloudKit zone.
func resolveHealthDeletion(state healthRosterState, head healthSnapshot, operationID, capability string, commit bool) (healthRosterState, healthSnapshot, error) {
	// A lost cancellation acknowledgement remains a success even if another
	// operation has since installed its own fence. Never mutate that fence.
	if receipt, exists := state.DeletionReceipts[operationID]; !commit && exists &&
		receipt.Outcome == "cancelled" && matchesHealthCapability(receipt.CapabilityHash, digest(capability)) {
		return state, head, nil
	}
	fence := state.Deletion
	if fence == nil {
		return state, head, errHealthConflict
	}
	if fence.OperationID != operationID || !matchesHealthCapability(fence.CapabilityHash, digest(capability)) ||
		!fence.matchesHead(head) {
		return state, head, errHealthConflict
	}
	if fence.Final {
		if commit {
			return state, head, nil
		}
		return state, head, errHealthConflict
	}
	if state.DeletionRevision == math.MaxUint64 {
		return state, head, errHealthConflict
	}
	state.DeletionRevision++
	if commit {
		copy := *fence
		copy.Final = true
		if fence.Mode != "accessOnly" {
			copy.OriginalCapability = ""
		}
		state.Deletion = &copy
		state.Revoked = true
		state.DeletionReceipts = maps.Clone(state.DeletionReceipts)
		if state.DeletionReceipts == nil {
			state.DeletionReceipts = make(map[string]healthDeletionReceipt)
		}
		state.DeletionReceipts[operationID] = healthDeletionReceipt{
			OperationID: operationID, Outcome: "committed", CapabilityHash: fence.CapabilityHash,
			Fingerprint: fence.Fingerprint,
		}
		return state, head, nil
	}
	head.Version = fence.OriginalVersion
	head.Capability = fence.OriginalCapability
	// CKShare can change between the last native check and this transaction.
	// Restore ciphertext, never the previous guest grant. Only a native
	// roster published against the post-cancellation revision may renew it.
	state.ExpiresAt = 0
	state.Deletion = nil
	state.DeletionReceipts = maps.Clone(state.DeletionReceipts)
	if state.DeletionReceipts == nil {
		state.DeletionReceipts = make(map[string]healthDeletionReceipt)
	}
	state.DeletionReceipts[operationID] = healthDeletionReceipt{
		OperationID: operationID, Outcome: "cancelled", CapabilityHash: fence.CapabilityHash,
		Fingerprint: fence.Fingerprint,
	}
	return state, head, nil
}

// A read of "notApplied" cannot exclude a delayed prepare. Persist the
// operation receipt in the same transaction as the check, without changing
// the family revision, membership or encrypted head. Prepare reads this row.
func reconcileHealthDeletion(state healthRosterState, head healthSnapshot, intent healthDeletionIntent, abandon bool) (string, *healthDeletionReceipt, error) {
	status, err := healthDeletionStatus(state, head, intent)
	if err != nil || !abandon || status == "abandoned" {
		return status, nil, err
	}
	if status != "notApplied" {
		return "", nil, errHealthConflict
	}
	return "abandoned", &healthDeletionReceipt{
		OperationID: intent.OperationID, Outcome: "abandoned",
		CapabilityHash: digest(intent.Capability), Fingerprint: intent.fingerprint(),
	}, nil
}

// Status never creates or removes a fence. If history cannot prove this
// operation's outcome, report unknown instead of interpreting it as absent.
func healthDeletionStatus(state healthRosterState, head healthSnapshot, intent healthDeletionIntent) (string, error) {
	fingerprint := intent.fingerprint()
	if fence := state.Deletion; fence != nil && fence.OperationID == intent.OperationID {
		if !matchesHealthCapability(fence.Fingerprint, fingerprint) || !fence.matchesHead(head) {
			return "", errHealthConflict
		}
		if fence.Final {
			return "committed", nil
		}
		return "pending", nil
	}
	if receipt, exists := state.DeletionReceipts[intent.OperationID]; exists {
		if !matchesHealthCapability(receipt.Fingerprint, fingerprint) {
			return "", errHealthConflict
		}
		return receipt.Outcome, nil
	}
	// Only the verified owner can query or retire an intent. A rotation can
	// change the head capability without installing any deletion fence. Do
	// not bind the original intent to the new key: this result authorizes
	// neither access to the new head nor preparation of its deletion.
	if state.Deletion == nil && state.DeletionRevision == intent.Revision {
		return "notApplied", nil
	}
	if state.Deletion != nil && !matchesHealthCapability(state.Deletion.CapabilityHash, digest(intent.Capability)) {
		return "", healthWrongCode
	}
	if state.Deletion == nil && intent.Mode != "accessOnly" && head.Capability != "" &&
		!matchesHealthCapability(head.Capability, intent.Capability) {
		return "", healthWrongCode
	}
	return "unknown", nil
}
