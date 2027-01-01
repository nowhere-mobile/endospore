package main

import "errors"

// How a reader gets a vault's recovery address (docs/rotating-head-names-design.md §5.5, rule F2; NWP-20270108-01).
// Once a header is sealed, a reader that has not opened it sees an EMPTY RecoveryRef, and "could not read" must never
// pass for "this profile has none": Delete would leave the 12 words working and answer "deleted".

// errVaultHeaderUnread: the vault's header could not be opened or verified, so none of its fields is known.
var errVaultHeaderUnread = errors.New("the vault's header could not be read")

// vaultHeaderReady reports whether v's header fields can be used, given the vault's data key dk (nil when no slot
// opened). Every header on main is clear, so it answers nil. The slice that brings the sealed header gives it its body:
// errVaultHeaderUnread for a sealed header that dk does not open. A var so that a test can answer that today.
var vaultHeaderReady = func(v *vault, dk []byte) error { return nil }

// vaultRecoveryRef is v's recovery address, "" when the vault has none, or an error when the header could not be read.
// Ask it AFTER the key opened. dk may be nil: a clear vault that no slot opens still answers (§5.5, rule F4). The value
// comes from a blob the store served, so fenceRefOK still guards its shape before it names a file.
func vaultRecoveryRef(v *vault, dk []byte) (string, error) {
	if err := vaultHeaderReady(v, dk); err != nil {
		return "", err
	}
	return v.RecoveryRef, nil
}
