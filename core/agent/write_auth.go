package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"sync"
)

// The write authority W (NWP-20261215-02; docs/store-write-authorization.md §11, accepted 2026-11-21).
//
// W = HMAC-SHA256(K, "nowhere-write-v1"), sent as 64 lowercase hex, where K = deriveKey(name, pass) is the
// profile's root key, the same K the head key P = profileRefV2(name, pass) is an HMAC of under its own label
// (§11.2). So W is a key of the passphrase that is independent of P: whoever saw a head read knows P, but
// learns nothing of W, and no read ever sends W. The gateway (C1) tags a profile's rows with a hash of W and
// moves a row only for its W, or for an old W named in `prior` (§11.4).
//
// ⚠ W IS A CREDENTIAL. It rides only in a JSON request body (§11.3): never a URL, a header, argv, a log line or
// a file of its own. The one place it persists is the !wauth record, inside the DK-sealed scope index.
//
// This is slice A1 (§11.9): the derivation, write_auth on every write request that names a profile, and the
// !wauth record at every bare seal (NWP-20261215-02); and the !wauth-prev / -retag / -mid twins beside their
// !bill records (NWP-20261218-08), so a plan carry, a re-tag and a recovery retried in a LATER session name the
// prior key's W too, not P alone. The twins are the end of this file.

// writeAuthLabel is §11.2's label, distinct from every other label under K (nowhere-ref-v2,
// nowhere-bootstrap-ref-v2). nowhere-cloud C2 pins the same known-answer rows (write_auth_test.go).
const writeAuthLabel = "nowhere-write-v1"

// writeAuthOfKey is W for the root key k.
func writeAuthOfKey(k []byte) string {
	mac := hmac.New(sha256.New, k)
	mac.Write([]byte(writeAuthLabel))
	return hex.EncodeToString(mac.Sum(nil))
}

// writeAuth is W for (name, pass). deriveKey is memoized, so this adds an HMAC and no Argon2 to a session that
// has already derived the profile's key.
func writeAuth(name, pass string) string { return writeAuthOfKey(deriveKey(name, pass)) }

// The registry maps a profile's head key P to its W, in RAM only. profileRefV2 fills it (it holds K at that
// moment), so every sender that names a profile by P can name its W too without a passphrase in hand. It is
// NOT tied to deriveKey's 16-entry cache: profileFootprint derives more than 16 keys between a session's
// profileRefV2 and its lease, and that cache's reset must not take the W of the profile being leased. It is
// cleared only where the session's keys are forgotten (deriveKeyForget: every session end and a cold lock),
// and reset past writeAuthRegMax entries so a long-lived daemon stays bounded.
var writeAuthMu sync.Mutex
var writeAuthReg = map[string]string{}

const writeAuthRegMax = 1024

// noteWriteAuth records w as the write authority of the head key p. Both must be 64 lowercase hex: a throwaway
// (p "") and a damaged record record nothing. A recovery calls it with the old W it read from !wauth.
func noteWriteAuth(p, w string) {
	if !isContentHash(p) || !isContentHash(w) {
		return
	}
	writeAuthMu.Lock()
	if _, have := writeAuthReg[p]; !have && len(writeAuthReg) >= writeAuthRegMax {
		writeAuthReg = map[string]string{}
	}
	writeAuthReg[p] = w
	writeAuthMu.Unlock()
}

// writeAuthFor returns the W recorded for the head key p, or "" when nothing in this session derived it. ""
// means "send no write_auth", which is today's request byte for byte.
func writeAuthFor(p string) string {
	if p == "" {
		return ""
	}
	writeAuthMu.Lock()
	defer writeAuthMu.Unlock()
	return writeAuthReg[p]
}

// writeAuthForget drops every recorded W. deriveKeyForget calls it. Like that function it drops live
// references only: Go does not zero freed memory.
func writeAuthForget() {
	writeAuthMu.Lock()
	writeAuthReg = map[string]string{}
	writeAuthMu.Unlock()
}

// wauthRec renders the !wauth entry for (name, pass): Ref is the bare billRefPrefix and W is in Wrapped.
//
// ⚠ W IS NOT IN Ref. An older walker (0.5.60 and before) does not know this key, takes it for a scope and asks
// the store for Ref before it reads anything else (observeScopes, repointScopes). "p2:" alone resolves to
// nothing, so it skips the entry; "p2:<W>" would put W into a store read URL. Wrapped is read only by a walker
// that has already resolved Ref, so W stays inside the DK seal.
func wauthRec(name, pass string) scopeRec {
	return scopeRec{Ref: billRefPrefix, Wrapped: writeAuth(name, pass)}
}

// wauthOf returns the W the index records for the current credential, or "" when the index predates this
// slice or holds anything but wauthRec's shape. "" means "name the old key by P only" (§11.5, arm (e)).
func wauthOf(idx map[string]scopeRec) string {
	rec, ok := idx[scopeWauthKey]
	if !ok || rec.Ref != billRefPrefix || !isContentHash(rec.Wrapped) {
		return ""
	}
	return rec.Wrapped
}

// The !wauth-prev / -retag / -mid twins (NWP-20261218-08, §11.5, §11.9): each records the W of the keys its !bill
// twin names, so a retry in a later session, which holds no old passphrase, can still present the old W.
//
// ⚠ THE SHAPE IS wauthRec's. Ref is the bare billRefPrefix and the W values are in Wrapped, comma-joined, one SLOT
// per key of the !bill twin, in the same order. A 0.5.60/0.5.61 walker takes a twin for a scope and asks the store
// for "p2:" alone, which resolves to nothing; no W ever reaches a store URL.
//
// ⚠ SLOTS ARE POSITIONAL, AND AN EMPTY SLOT IS "W NOT KNOWN". W cannot be derived from P, so a reader never guesses:
// a twin whose slot count differs from its !bill twin's key count pairs nothing, and a slot that is not 64 lowercase
// hex pairs nothing for that one key. A twin with no known slot is not written at all. With no twin the readers
// pair nothing and every request is today's.

// wauthTwinOf maps each !bill twin key to its W twin key.
var wauthTwinOf = map[string]string{
	scopeBillPrevKey:  scopeWauthPrevKey,
	scopeBillRetagKey: scopeWauthRetagKey,
	scopeBillMidKey:   scopeWauthMidKey,
}

// billKeysRawOf returns every comma-separated entry of the !bill record at key, unfiltered, so a slot index of its
// W twin names the same entry. nil when the record is absent or not in the billRefPrefix shape.
func billKeysRawOf(idx map[string]scopeRec, key string) []string {
	raw := billRefOf(idx, key)
	if raw == "" {
		return nil
	}
	return strings.Split(raw, ",")
}

// pairWauthTwin records, in the RAM registry, the W the twin of billKey names for each key the !bill record
// names. It is called by billPrevOf, billRetagOf and billMidOf, so every caller of those (the carry retry, the
// re-tag lease, payRent, a rotation or a recovery) has the old W in hand for cleanPrior and /rebind.
func pairWauthTwin(idx map[string]scopeRec, billKey string) {
	rec, ok := idx[wauthTwinOf[billKey]]
	if !ok || rec.Ref != billRefPrefix {
		return
	}
	keys := billKeysRawOf(idx, billKey)
	ws := strings.Split(rec.Wrapped, ",")
	if len(keys) == 0 || len(ws) != len(keys) {
		return
	}
	for i, p := range keys {
		noteWriteAuth(p, ws[i])
	}
}

// setWauthTwin rewrites the W twin of billKey for the keys its !bill record names now: one slot per key, the W
// this session knows for it (writeAuthFor) or "". No known slot removes the twin. Call it after every change to
// the !bill record, and after the pre-change record was read, so the registry holds the pairs the old twin named.
func setWauthTwin(idx map[string]scopeRec, billKey string) {
	twin := wauthTwinOf[billKey]
	keys := billKeysRawOf(idx, billKey)
	ws := make([]string, len(keys))
	known := false
	for i, p := range keys {
		if ws[i] = writeAuthFor(p); ws[i] != "" {
			known = true
		}
	}
	if !known {
		delete(idx, twin)
		return
	}
	idx[twin] = scopeRec{Ref: billRefPrefix, Wrapped: strings.Join(ws, ",")}
}
