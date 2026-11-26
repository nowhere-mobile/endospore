package main

// NWP-20261217-16 -- call relay R7 (docs/call-relay.md 14), the flag half: NOWHERE_CALL_RELAY.
//
// The relay is off on every ring until its own acceptance passes (call-relay.md 13), and phone A relaying inside the
// owner's own session also waits for convergence slice 8 (call-relay.md 11). While the flag is off, RELAY-PAIR answers
// ERR-OFF and RELAY-STATUS answers OFF, both before the session check, so the refusal says nothing about a profile.
// RELAY-OFF is not gated: a pairing can always be removed. nowhere_login.sh exports the flag (default 0).
//
// The rental fleet key call_relay (call-relay.md 9) is a separate, later input: no code reads it yet.

import "os"

// relayFlagOn reads NOWHERE_CALL_RELAY at each call, as convergeMode does. Only the exact value "1" turns it on;
// unset, empty, "0", "true" and every other value are off.
func relayFlagOn() bool {
	return os.Getenv("NOWHERE_CALL_RELAY") == "1"
}
