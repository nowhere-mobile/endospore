package main

// NWP-20261217-16 -- call relay R7 (docs/call-relay.md 14), the flag half: NOWHERE_CALL_RELAY.
//
// NOWHERE_CALL_RELAY is 0 on every ring until the relay's own acceptance passes (call-relay.md 13; the owner switch below
// may turn the relay on before that on a beta image), and phone A relaying inside the owner's own session also waits
// for convergence slice 8 (call-relay.md 11). While the flag is off, RELAY-PAIR answers ERR-OFF and RELAY-STATUS
// answers OFF, both before the session check, so the refusal says nothing about a profile.
// RELAY-OFF is not gated: a pairing can always be removed. nowhere_login.sh exports the flag (default 0).
//
// NWP-20261230-08 (docs/product-decisions.md 2026-12-13): the owner switch. A ring that bakes
// NOWHERE_CALL_RELAY_OWNER=1 (beta.conf and beta-setup.conf; prod bakes no ring) lets the device owner turn the relay
// on from owner mode, without a new build: SET-RELAY-OWNER writes /data/nowhere/relay-owner (relayOwnerPath), and
// relayFlagOn reads it at each call. Where the ring does not allow it the file is ignored, GET-RELAY-OWNER answers NA
// and SET-RELAY-OWNER answers ERR-NA. Both are owner-mode verbs (ownerModeCmd): only the user-0 gate may ask.
// nowhere_login.sh exports the ring key (default 0).
//
// The rental fleet key call_relay (call-relay.md 9) is a separate, later input: no code reads it yet. When the phone
// stores the fleet settings object, its "call relay allowed" wins over the owner switch, and absent means off.

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"strings"
)

// relayOwnerPath is the owner switch: one device-level flag, published by rename, mode 0600, never roamed.
var relayOwnerPath = "/data/nowhere/relay-owner" // a var so tests point it at a temp file

// relayFlagOn reads NOWHERE_CALL_RELAY at each call, as convergeMode does. Only the exact value "1" turns it on;
// unset, empty, "0", "true" and every other value are off. Where the ring allows it, the owner switch also turns it on.
func relayFlagOn() bool {
	return os.Getenv("NOWHERE_CALL_RELAY") == "1" || (relayOwnerAllowed() && relayOwnerOn())
}

// relayOwnerAllowed reports whether the ring lets the owner switch act: only the exact value "1" of
// NOWHERE_CALL_RELAY_OWNER; unset, empty and every other value do not.
func relayOwnerAllowed() bool {
	return os.Getenv("NOWHERE_CALL_RELAY_OWNER") == "1"
}

// relayOwnerOn reads the owner switch at each call, so a SET is seen by the next read with no restart. On only when the
// file's trimmed content is exactly "1"; absent or unreadable is off.
func relayOwnerOn() bool {
	b, err := os.ReadFile(relayOwnerPath)
	return err == nil && strings.TrimSpace(string(b)) == "1"
}

// handleGetRelayOwner answers "GET-RELAY-OWNER\n": NA where the ring does not allow the switch, else 1 or 0.
func handleGetRelayOwner(conn net.Conn) {
	switch {
	case !relayOwnerAllowed():
		fmt.Fprint(conn, "NA\n")
	case relayOwnerOn():
		fmt.Fprint(conn, "1\n")
	default:
		fmt.Fprint(conn, "0\n")
	}
}

// handleSetRelayOwner answers "SET-RELAY-OWNER\n<0|1>\n". It reads exactly one argument line. ERR-NA where the ring
// does not allow the switch, writing and removing nothing; else 1 publishes the file and 0 removes it, under
// deviceFlagMu, and the reply is OK when that held and ERR when not. Any other argument is ERR and changes nothing.
// One fixed log line per SET: no path, no error text, no profile.
func handleSetRelayOwner(conn net.Conn, r *bufio.Reader) {
	const verb = "relay-owner"
	v, _ := r.ReadString('\n')
	if !relayOwnerAllowed() {
		relayReply(conn, verb, "not-allowed", "ERR-NA\n")
		return
	}
	v = strings.TrimSpace(v)
	if v != "0" && v != "1" {
		relayReply(conn, verb, "not-saved", "ERR\n")
		return
	}
	if err := relayOwnerSet(v == "1"); err != nil {
		relayReply(conn, verb, "not-saved", "ERR\n")
		return
	}
	if v == "1" {
		relayReply(conn, verb, "on", "OK\n")
		return
	}
	relayReply(conn, verb, "off", "OK\n")
}

// relayOwnerSet returns the error when the switch was not saved.
func relayOwnerSet(on bool) error {
	deviceFlagMu.Lock()
	defer deviceFlagMu.Unlock()
	if on {
		return publishDeviceFlag(relayOwnerPath, []byte("1\n"))
	}
	return clearDeviceFlag(relayOwnerPath)
}
