package main

import (
	"fmt"
	"os"
)

// Portable Keystore keys: the envelope record of a security key enrolled or removed later (NWP-20261229-12).
//
// Design of record: docs/portable-keys.md §7.1 "Security keys enrolled later or removed". Decision:
// docs/product-decisions.md 2026-12-02, answer 16 (a) with (i): "the agent adds an envelope record for the new
// credential in a session that has the key-root, and a record whose login slot is gone stays, listed for removal".
//
// enrollFido2 and removeFido2KeyOpen (fido2.go) call portEnrolRecordAdd and portEnrolRecordsRemove inside their
// publishKeyslotVault edit, on the head read in the bracket, so the record change and the slot change share one
// signed head. A record needs the plaintext key-root, and portEnrolRoot opens it WITHOUT asserting a key: during an
// enrolment the single USB-C port holds the NEW key, so an assertion of an enrolled record could only fail or ask
// for a key swap. No key-root is not an error: the enrolment or the removal goes ahead with no record change.

// portEnrolRoot opens cur's key-root with no assertion, or returns nil. A DK-only envelope opens with dk. Otherwise
// each record is tried with a login built from ITS OWN CredID and Salt and each hmac in hs, so portRootOpen always
// takes its no-assertion path -- NEVER a nil login here: portRootOpen would then assert each record over USB (the
// pattern of portable_stage.go). An hmac of the wrong length is skipped. hs is borrowed and not cleared; the caller
// clears the root it gets.
func portEnrolRoot(cur *vault, dk []byte, hs [][]byte) []byte {
	if cur == nil || cur.PortRoot == nil {
		return nil
	}
	if len(cur.PortRoot.Keys) == 0 {
		root, _, err := portRootOpen(cur, dk, nil) // no record: the DK-only envelope, which never asserts
		if err != nil {
			return nil
		}
		return root
	}
	for _, h := range hs {
		if len(h) != fido2HMACLen {
			continue
		}
		for _, k := range cur.PortRoot.Keys {
			root, _, err := portRootOpen(cur, dk, &portRootLogin{CredID: k.CredID, Salt: k.Salt, HMAC: h})
			if err == nil {
				return root
			}
		}
	}
	return nil
}

// portEnrolRecordAdd gives the slot just appended to cur its envelope record when cur holds a key-root that
// portEnrolRoot opens with dk or hs; h is that key's hmac-secret output. The first record removes the DK-only
// envelope (portRootAddKey). A record for that credential already there is kept. A failed add leaves the field as
// it was: the slot still lands. One log line, the outcome class only: no credential id, salt, hmac or profile.
func portEnrolRecordAdd(cur *vault, dk []byte, hs [][]byte, s keyslot, h []byte) {
	if cur == nil || cur.PortRoot == nil {
		return
	}
	for _, k := range cur.PortRoot.Keys {
		if k.CredID == s.CredID {
			portEnrolLog("enrol record kept")
			return
		}
	}
	root := portEnrolRoot(cur, dk, hs)
	if root == nil {
		portEnrolLog("enrol record no-root")
		return
	}
	defer clear(root)
	in := portRootKeyIn{Info: fido2SlotInfo{CredID: s.CredID, Salt: s.Salt, UV: s.UV, Added: s.Added,
		Label: s.Label, Transport: s.Transport}, HMAC: h}
	if err := portRootAddKey(cur, dk, root, in); err != nil {
		portEnrolLog("enrol record kept (the add failed)")
		return
	}
	portEnrolLog("enrol record added")
}

// portEnrolRecordsRemove removes the envelope record of each credential in gone when cur holds a key-root that
// portEnrolRoot opens with dk or hs. Removing the last record writes the DK-only envelope again (portRootRemoveKey,
// §7.1). With no key-root every such record STAYS, listed for removal (answer 16 (i)). A record whose removal fails
// stays too. One log line, as counts: no credential id, salt, hmac or profile.
func portEnrolRecordsRemove(cur *vault, dk []byte, hs [][]byte, gone []string) {
	if cur == nil || cur.PortRoot == nil {
		return
	}
	var match []string
	for _, c := range gone {
		for _, k := range cur.PortRoot.Keys {
			if k.CredID == c {
				match = append(match, c)
				break
			}
		}
	}
	removed, kept := 0, len(match)
	if len(match) > 0 {
		if root := portEnrolRoot(cur, dk, hs); root != nil {
			for _, c := range match {
				if err := portRootRemoveKey(cur, dk, root, c); err == nil {
					removed++
					kept--
				}
			}
			clear(root)
		}
	}
	portEnrolLog(fmt.Sprintf("removal record removed=%d kept=%d", removed, kept))
}

func portEnrolLog(class string) {
	fmt.Fprintf(os.Stderr, "[logind] portable keys: %s\n", class)
}
