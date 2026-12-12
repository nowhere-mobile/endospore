package main

import (
	"bufio"
	"bytes"
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
	"unicode"
)

// NWP-20261214-02 -- call relay R2, the pairing half (docs/call-relay.md 6.2, 6.2a, 6.3, 7, 8.1, section 14 R2).
//
// Two halves, one per side of a pairing:
//
//   - THE PROFILE'S SIDE, sealed in its vault (vault.Relay, wrap(DK, relaySealed)): the profile's own X25519 relay
//     keypair and one entry per SIM it relays, each naming that SIM's tag, the binding's label and phone A's device
//     public key. The profile switch for a SIM is ON exactly when this list holds its tag. It is DK-sealed, so a
//     head names no paired SIM in the clear, and it roams with the profile like Pin and TelPriv.
//   - PHONE A'S SIDE, /data/nowhere/relay-pairs (relayPairsPath): one line per (SIM, profile) holding the profile's
//     PUBLIC relay key, the endpoint phone A rings, and phone A's own device keypair for that pairing, unwrapped,
//     because phone A rings at the gate with no passphrase. Config, not content (6.2): DURABLE-EXEMPT, deleted with
//     the binding (docs/threat-model.md section 2).
//
// A relay also needs the gate switch (R2b, bindings.conf); nothing here reads it. Nothing here logs a profile name,
// ref, ICCID, SIM tag, label or URL: every log line is the verb and a fixed outcome class, or a count.

var relayPairsPath = "/data/nowhere/relay-pairs" // var so tests point it at a temp file

const relayPairsHeader = "v1"

// relayEndpointMax bounds the endpoint (R4's push URL) a pairing stores.
const relayEndpointMax = 1024

// relayPair is one line of relay-pairs. The keys are base64 of raw 32-byte X25519 keys; Endpoint is the decoded URL
// ("" when the pairing has none yet).
type relayPair struct {
	Tag      string // simTag of the paired SIM
	Ref      string // profileRefV2 of the paired profile (64 hex)
	RelayPub string // the profile's PUBLIC relay key
	Endpoint string // where phone A rings that profile's phones; "" or https://...
	DevPub   string // phone A's device public key for this pairing
	DevPriv  string // phone A's device private key for this pairing (unwrapped: phone A rings at the gate)
}

// relaySealed is the plaintext of vault.Relay. Ep (NWP-20261223-06, docs/product-decisions.md 2026-12-01, answer 1)
// is the profile's current ring endpoint, kept so phone A's chooser can re-pair at sign-in after phone B's endpoint
// rotated. A field sealed before it existed opens with Ep "": omitempty keeps such a field byte-identical until a write.
//
// Push and Here (NWP-20261227-11, docs/product-decisions.md 2026-12-07, docs/call-relay.md 6.2): Push is the relay
// app's NowherePush registration, the profile's ONE ring address (relayPushOK: "nr1|<gateway token>|<stream
// secret>|<endpoint>"), kept first-wins by RELAY-PUSH; Ep is its endpoint. It is a stream credential: never logged.
// Here lists the phones set not to ring (relayHereTag), sorted, no repeats. An older field opens with both empty.
type relaySealed struct {
	V    int             `json:"v"`
	Priv string          `json:"priv"` // base64 raw X25519 private key
	Pub  string          `json:"pub"`  // base64 raw X25519 public key
	Sims []relaySimEntry `json:"sims"`
	Ep   string          `json:"ep,omitempty"`   // the profile's current ring endpoint, "" when none is kept
	Push string          `json:"push,omitempty"` // the relay's NowherePush registration, "" when none is kept
	Here []string        `json:"here,omitempty"` // the relayHereTag of every phone set not to ring
}

// relaySimEntry is one SIM the profile relays: the profile switch for that SIM is on.
type relaySimEntry struct {
	Tag   string `json:"tag"`   // simTag of the SIM
	Label string `json:"label"` // the binding's label when the pairing was made
	Dev   string `json:"dev"`   // base64 of phone A's device public key for this pairing
}

var (
	errRelayVault     = errors.New("relay: the sealed relay field does not open")
	errRelayNotOwner  = errors.New("relay: the SIM is not bound to this profile")
	errRelayNoEntry   = errors.New("relay: no entry for that SIM")
	errRelayUntrusted = errors.New("relay: the written record did not read back")
	errRelayEndpoint  = errors.New("relay: the endpoint is not storable")
	// errRelayUnchanged aborts a vault edit that would change nothing: relayEditVault then publishes no head.
	errRelayUnchanged = errors.New("relay: nothing to change")
)

// relayEndpointOK reports whether an endpoint may be stored: empty, or an https:// URL of at most relayEndpointMax
// bytes holding no whitespace, no control character and no '|'.
func relayEndpointOK(ep string) bool {
	if ep == "" {
		return true
	}
	if len(ep) > relayEndpointMax || !strings.HasPrefix(ep, "https://") || len(ep) == len("https://") {
		return false
	}
	for _, c := range ep {
		if c == '|' || unicode.IsSpace(c) || unicode.IsControl(c) || c == unicode.ReplacementChar {
			return false
		}
	}
	return true
}

// relayPushMax bounds a NowherePush registration blob (RELAY-PUSH), in bytes.
const relayPushMax = 1200

// relayPushTokenOK reports whether s is a registration token: 1-64 characters of [A-Za-z0-9_-].
func relayPushTokenOK(s string) bool {
	if len(s) < 1 || len(s) > 64 {
		return false
	}
	for _, c := range s {
		if !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
			return false
		}
	}
	return true
}

// relayPushParse splits a registration blob, "nr1|<gateway token>|<stream secret>|<endpoint>": ok only for at most
// relayPushMax bytes, exactly four fields, two tokens relayPushTokenOK takes and a non-empty endpoint relayEndpointOK
// takes (it refuses '|', white space and control characters, so the blob is one line of four fields).
func relayPushParse(b string) (token, endpoint string, ok bool) {
	if len(b) > relayPushMax {
		return "", "", false
	}
	f := strings.Split(b, "|")
	if len(f) != 4 || f[0] != "nr1" || !relayPushTokenOK(f[1]) || !relayPushTokenOK(f[2]) || f[3] == "" || !relayEndpointOK(f[3]) {
		return "", "", false
	}
	return f[1], f[3], true
}

// relayPushOK reports whether b is a registration blob RELAY-PUSH keeps.
func relayPushOK(b string) bool {
	_, _, ok := relayPushParse(b)
	return ok
}

// relayHereTag is this phone's entry in relaySealed.Here: hex(HMAC-SHA256(the profile's relay private key,
// "nowhere-relay-here-v1|" + unit))[:32], unit being deviceUnitID(). The vault names no phone in the clear, and two
// profiles' tags for one phone do not match. "" when the key does not decode.
func relayHereTag(rs *relaySealed, unit string) string {
	key := key32(rs.Priv)
	if key == nil {
		return ""
	}
	m := hmac.New(sha256.New, key)
	m.Write([]byte("nowhere-relay-here-v1|" + unit))
	return hex.EncodeToString(m.Sum(nil))[:32]
}

// relayHereHas reports whether the Here list holds tag.
func relayHereHas(here []string, tag string) bool {
	for _, h := range here {
		if h == tag {
			return true
		}
	}
	return false
}

// relayHereWith is the Here list with tag added (on=false: do not ring here) or removed (on=true), sorted, no repeats.
func relayHereWith(here []string, tag string, on bool) []string {
	set := map[string]bool{}
	for _, h := range here {
		set[h] = true
	}
	if on {
		delete(set, tag)
	} else {
		set[tag] = true
	}
	out := make([]string, 0, len(set))
	for h := range set {
		out = append(out, h)
	}
	sort.Strings(out)
	if len(out) == 0 {
		return nil
	}
	return out
}

// isRef64 reports whether s has the shape of a profileRefV2: exactly 64 lower-case hex characters.
func isRef64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// key32 decodes a base64 raw X25519 key, nil unless it is exactly 32 bytes.
func key32(s string) []byte {
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil || len(b) != x25519KeyLen {
		return nil
	}
	return b
}

// serializeRelayPair is one record's line, with no newline.
func serializeRelayPair(p relayPair) string {
	return p.Tag + "|" + p.Ref + "|" + p.RelayPub + "|" + base64.StdEncoding.EncodeToString([]byte(p.Endpoint)) + "|" +
		p.DevPub + "|" + p.DevPriv
}

// parseRelayPairStrict parses one line and reports false unless it is a TRUSTED record: no CR, six fields, a simTag,
// a 64-hex ref, three 32-byte keys, a storable endpoint, a device public key that is X25519 of the device private
// key, and a line serializeRelayPair writes back byte for byte.
func parseRelayPairStrict(line string) (relayPair, bool) {
	if strings.ContainsRune(line, '\r') {
		return relayPair{}, false
	}
	f := strings.Split(line, "|")
	if len(f) != 6 {
		return relayPair{}, false
	}
	ep, err := base64.StdEncoding.DecodeString(f[3])
	if err != nil {
		return relayPair{}, false
	}
	p := relayPair{Tag: f[0], Ref: f[1], RelayPub: f[2], Endpoint: string(ep), DevPub: f[4], DevPriv: f[5]}
	if !isSimTag(p.Tag) || !isRef64(p.Ref) || !relayEndpointOK(p.Endpoint) {
		return relayPair{}, false
	}
	pub, dpub, dpriv := key32(p.RelayPub), key32(p.DevPub), key32(p.DevPriv)
	if pub == nil || dpub == nil || dpriv == nil {
		return relayPair{}, false
	}
	if !relayKeyPairMatches(dpriv, dpub) {
		return relayPair{}, false
	}
	// The record as the decoded values write it: a field the lenient base64 decoder accepted in a form the writer
	// never produces (non-zero pad bits, a stray newline) does not read back.
	enc := base64.StdEncoding.EncodeToString
	p.RelayPub, p.DevPub, p.DevPriv = enc(pub), enc(dpub), enc(dpriv)
	if serializeRelayPair(p) != line {
		return relayPair{}, false
	}
	return p, true
}

// relayKeyPairMatches reports whether pub is X25519(priv).
func relayKeyPairMatches(priv, pub []byte) bool {
	k, err := ecdh.X25519().NewPrivateKey(priv)
	if err != nil {
		return false
	}
	return bytes.Equal(k.PublicKey().Bytes(), pub)
}

// newRelayDeviceKey mints phone A's fresh device keypair for one pairing (base64 public, base64 private).
func newRelayDeviceKey() (pub, priv string, err error) {
	k, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		return "", "", err
	}
	return base64.StdEncoding.EncodeToString(k.PublicKey().Bytes()), base64.StdEncoding.EncodeToString(k.Bytes()), nil
}

// readRelayPairs is the trusted records of relay-pairs, in file order, and how many lines were not trusted. An
// absent file is no records. A file that cannot be read is an error. Without the header every line is untrusted.
func readRelayPairs() (ps []relayPair, bad int, err error) {
	data, err := os.ReadFile(relayPairsPath)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, 0, nil
	}
	if err != nil {
		return nil, 0, err
	}
	rows := strings.Split(string(data), "\n")
	header := rows[0] == relayPairsHeader
	if header {
		rows = rows[1:]
	} else if rows[0] != "" {
		bad++
		rows = rows[1:]
	}
	last := len(rows) - 1
	for i, row := range rows {
		if i == last {
			if row != "" { // no final newline: cut short
				bad++
			}
			break
		}
		if row == "" {
			continue
		}
		p, ok := parseRelayPairStrict(row)
		if !ok || !header {
			bad++
			continue
		}
		ps = append(ps, p)
	}
	return ps, bad, nil
}

// relayBacked reports whether a good bindings.conf line binds p's SIM to p's profile.
func relayBacked(p relayPair, lines []simBinding) bool {
	for _, b := range lines {
		if simTag(b.ICCID) != p.Tag {
			continue
		}
		for _, o := range b.Owners {
			if o.ProfileRef == p.Ref {
				return true
			}
		}
	}
	return false
}

// relayPairFor is this phone's record for (tag, ref): only a trusted record that a good bindings.conf line backs.
func relayPairFor(tag, ref string) (relayPair, bool) {
	ps, _, err := readRelayPairs()
	if err != nil {
		return relayPair{}, false
	}
	for _, p := range ps {
		if p.Tag == tag && p.Ref == ref {
			if !relayBacked(p, readBindingsState().lines) {
				return relayPair{}, false
			}
			return p, true
		}
	}
	return relayPair{}, false
}

// relayPairsDirSync syncs the directory that holds relay-pairs, so a rename or a removal reaches the disk. A var so a
// test can count it or make it fail.
var relayPairsDirSync = func(dir string) error {
	d, err := os.Open(dir)
	if err != nil {
		return err
	}
	serr := d.Sync()
	return errors.Join(serr, d.Close())
}

// writeRelayPairsFile publishes ps as writeBindingsMarked publishes bindings.conf: a 0600 temp file beside it, synced,
// renamed over it, and the directory synced. No records removes the file, so an unpaired phone keeps no relay-pairs.
// The removal is an error until the directory sync succeeds (a missing directory holds no record): without the sync a
// power loss can bring back the last record and its unwrapped device private key after RELAY-OFF or an unbind.
func writeRelayPairsFile(ps []relayPair) error {
	dir := filepath.Dir(relayPairsPath)
	if len(ps) == 0 {
		if err := os.Remove(relayPairsPath); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		// Synced when the file is already gone too: a retry after a failed sync must still make the removal durable.
		if err := relayPairsDirSync(dir); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		return nil
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	tmp := filepath.Join(dir, ".relay-pairs.tmp")
	fh, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	var sb strings.Builder
	sb.WriteString(relayPairsHeader + "\n")
	for _, p := range ps {
		sb.WriteString(serializeRelayPair(p) + "\n")
	}
	_, werr := fh.WriteString(sb.String())
	serr := fh.Sync()
	cerr := fh.Close()
	if err := errors.Join(werr, serr, cerr); err != nil {
		os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, relayPairsPath); err != nil { // atomic publish
		os.Remove(tmp)
		return err
	}
	relayPairsDirSync(dir) // as writeBindingsMarked: the rename is already visible, so its sync is best effort
	return nil
}

// relayPairsPublish is the one writer of relay-pairs. A var so a test can make a publish that does not read back.
var relayPairsPublish = writeRelayPairsFile

// publishRelayPairs writes ps and reads the file back: it is an error unless a fresh read returns exactly ps, in order,
// with no untrusted line. Every write of relay-pairs goes through here, a deletion and a rename included.
func publishRelayPairs(ps []relayPair) error {
	if err := relayPairsPublish(ps); err != nil {
		return err
	}
	got, bad, err := readRelayPairs()
	if err != nil {
		return err
	}
	if bad != 0 || !relayPairsEqual(got, ps) {
		return errRelayUntrusted
	}
	return nil
}

// updateRelayPairs rewrites relay-pairs through fn. Caller holds telMu. The result keeps only records that are trusted
// and that a good bindings.conf line backs; every other line is dropped and counted in the log. Nothing is written
// when fn changed nothing and nothing was dropped, so a no-op never mints a file. The write is read back
// (publishRelayPairs): a file that does not read back as the intended records is an error.
func updateRelayPairs(op string, fn func([]relayPair) []relayPair) error {
	ps, bad, err := readRelayPairs()
	if err != nil {
		return err
	}
	before := len(ps)
	in := append([]relayPair(nil), ps...)
	out := fn(in)
	var lines []simBinding
	if len(out) > 0 {
		lines = readBindingsState().lines
	}
	kept := out[:0]
	unbacked := 0
	for _, p := range out {
		if _, ok := parseRelayPairStrict(serializeRelayPair(p)); !ok || !relayBacked(p, lines) {
			unbacked++
			continue
		}
		kept = append(kept, p)
	}
	if bad == 0 && unbacked == 0 && relayPairsEqual(ps, kept) && len(kept) == before {
		return nil
	}
	if bad > 0 || unbacked > 0 {
		fmt.Fprintf(os.Stderr, "[logind] relay-pairs %s: dropped %d untrusted and %d unbacked record(s)\n", op, bad, unbacked)
	}
	return publishRelayPairs(kept)
}

func relayPairsEqual(a, b []relayPair) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// putRelayPair writes p, replacing any record for the same (tag, ref), and reads the file back: a record that is not
// there, trusted and unchanged afterwards is removed again and refused. Caller holds telMu.
func putRelayPair(p relayPair) error {
	err := updateRelayPairs("pair", func(ps []relayPair) []relayPair {
		out := ps[:0]
		for _, q := range ps {
			if q.Tag != p.Tag || q.Ref != p.Ref {
				out = append(out, q)
			}
		}
		return append(out, p)
	})
	if err == nil {
		ps, _, rerr := readRelayPairs()
		err = rerr
		if err == nil {
			err = errRelayUntrusted
			for _, q := range ps {
				if q == p {
					err = nil
					break
				}
			}
		}
	}
	if err != nil {
		if rerr := dropRelayPairs("pair-undo", func(q relayPair) bool { return q.Tag == p.Tag && q.Ref == p.Ref }); rerr != nil {
			fmt.Fprint(os.Stderr, "[logind] relay-pairs pair-undo: the refused record could not be removed\n")
		}
		return err
	}
	return nil
}

// dropRelayPairs removes every record drop matches. Caller holds telMu.
func dropRelayPairs(op string, drop func(relayPair) bool) error {
	return updateRelayPairs(op, func(ps []relayPair) []relayPair {
		out := ps[:0]
		for _, q := range ps {
			if !drop(q) {
				out = append(out, q)
			}
		}
		return out
	})
}

// hasRelayPair reports whether the file holds a trusted record for (tag, ref), backed or not. A file that cannot be
// read is an error, never "no record": the caller cannot then say the record is gone.
func hasRelayPair(tag, ref string) (bool, error) {
	ps, _, err := readRelayPairs()
	if err != nil {
		return false, err
	}
	for _, p := range ps {
		if p.Tag == tag && p.Ref == ref {
			return true, nil
		}
	}
	return false, nil
}

// ---- deletion with the binding (bindings.go calls these after its own write succeeded, under its callers' telMu) ----

// relayPairsLogFail logs a failed record write (a write or its read-back) by its class only and returns err. The
// bindings.go callers ignore the result, so it never fails the unbind: any later write drops the records no bindings
// line backs, and relayPairFor never returns one.
func relayPairsLogFail(op string, err error) error {
	if err != nil {
		fmt.Fprintf(os.Stderr, "[logind] relay-pairs %s: the record write failed; the unbind stands\n", op)
	}
	return err
}

// relayPairsOnUnbind removes the records of the SIM an unbind dropped: every record of its tag for profileRef "",
// else the (tag, profileRef) one.
func relayPairsOnUnbind(iccid, profileRef string) error {
	tag := simTag(iccid)
	return relayPairsLogFail("unbind", dropRelayPairs("unbind", func(q relayPair) bool {
		return q.Tag == tag && (profileRef == "" || q.Ref == profileRef)
	}))
}

// relayPairsOnProfileGone removes every record of a deleted profile.
func relayPairsOnProfileGone(profileRef string) error {
	return relayPairsLogFail("delete", dropRelayPairs("delete", func(q relayPair) bool { return q.Ref == profileRef }))
}

// relayPairsOnRename re-keys oldRef's records to newRef (a passphrase change or a recovery). When newRef already has a
// record for that SIM, oldRef's is dropped.
func relayPairsOnRename(oldRef, newRef string) error {
	return relayPairsLogFail("rename", updateRelayPairs("rename", func(ps []relayPair) []relayPair {
		has := map[string]bool{}
		for _, q := range ps {
			if q.Ref == newRef {
				has[q.Tag] = true
			}
		}
		out := ps[:0]
		for _, q := range ps {
			if q.Ref == oldRef {
				if has[q.Tag] {
					continue
				}
				q.Ref = newRef
			}
			out = append(out, q)
		}
		return out
	}))
}

// ---- the profile's side: vault.Relay ----

// openRelay opens vault.Relay: nil for a profile that relays nothing, an error when the field does not open.
func openRelay(v *vault, dk []byte) (*relaySealed, error) {
	if v == nil || v.Relay == "" {
		return nil, nil
	}
	pt, ok := unwrap(dk, v.Relay)
	if !ok {
		return nil, errRelayVault
	}
	var rs relaySealed
	if err := json.Unmarshal(pt, &rs); err != nil || rs.V != 1 {
		return nil, errRelayVault
	}
	priv, pub := key32(rs.Priv), key32(rs.Pub)
	if priv == nil || pub == nil || !relayKeyPairMatches(priv, pub) {
		return nil, errRelayVault
	}
	return &rs, nil
}

// sealRelay writes rs into vault.Relay; with no SIM entry left the field is dropped entirely, so the profile then
// holds no relay key.
func sealRelay(v *vault, dk []byte, rs *relaySealed) error {
	if rs == nil || len(rs.Sims) == 0 {
		v.Relay = ""
		return nil
	}
	b, err := json.Marshal(rs)
	if err != nil {
		return err
	}
	v.Relay = wrap(dk, b)
	return nil
}

// newRelaySealed mints the profile's relay keypair, separate from its telephony keypair.
func newRelaySealed() (*relaySealed, error) {
	pub, priv, err := newTelephonyKeypair()
	if err != nil {
		return nil, err
	}
	return &relaySealed{V: 1, Priv: base64.StdEncoding.EncodeToString(priv), Pub: pub}, nil
}

func (rs *relaySealed) entry(tag string) int {
	if rs == nil {
		return -1
	}
	for i, s := range rs.Sims {
		if s.Tag == tag {
			return i
		}
	}
	return -1
}

// relayEditVault runs edit on the profile's vault in ONE capWrite bracket, as setStoredPIN does: the vault is re-read
// inside the bracket, edited, re-signed and published. An edit error aborts the bracket and publishes nothing. A var so
// a test can refuse the publish.
var relayEditVault = relayEditVaultStore

func relayEditVaultStore(base, name, pass string, se []byte, edit func(cur *vault, dk []byte) error) error {
	hd, v, isV := readVaultHead(base, name, pass) // to open the DK: the edit itself re-reads inside the bracket
	if hd.val == "" || !isV {
		return errors.New("relay: no vault")
	}
	dk := openVaultDKSE(v, name, pass, se)
	if dk == nil {
		return errors.New("relay: no slot opens")
	}
	var perr error
	if capWrite(name, pass, dk, func() {
		cur, err := capReadVaultForEdit(base, "relay pairing", name, pass, dk, v.Sig != "")
		if err == nil {
			err = edit(cur, dk)
		}
		if err != nil {
			perr = err
			capAbort()
			return
		}
		cur.Version++
		signVault(cur, dk)
		vh := postBlob(base, serializeVault(cur))
		putHead(base, name, pass, vh)
		if cur.RecoveryRef != "" {
			putRef(base, cur.RecoveryRef, vh)
		}
	}).Refused() {
		return errors.New("relay: refused at publish")
	}
	return perr
}

// relayReadVault opens the profile's relay field without writing anything.
var relayReadVault = func(base, name, pass string, se []byte) (*relaySealed, error) {
	hd, v, isV := readVaultHead(base, name, pass)
	if hd.val == "" || !isV {
		return nil, errors.New("relay: no vault")
	}
	dk := openVaultDKSE(v, name, pass, se)
	if dk == nil {
		return nil, errors.New("relay: no slot opens")
	}
	return openRelay(v, dk)
}

// ownedBinding is the good bindings.conf line that binds iccid to ref.
func ownedBinding(iccid, ref string) (simBinding, bool) {
	want := normICCID(iccid)
	if want == "" {
		return simBinding{}, false
	}
	for _, b := range readBindingsState().lines {
		if normICCID(b.ICCID) != want {
			continue
		}
		for _, o := range b.Owners {
			if o.ProfileRef == ref {
				return b, true
			}
		}
	}
	return simBinding{}, false
}

// relayOwnPhone reports whether this phone is phone A for the profile ref: a good bindings.conf line here has ref
// among its owners, whatever the SIM (NWP-20261227-11). The SIM's own phone rings the others and never streams on the
// profile's ring address, so it never writes that address (RELAY-PUSH, RELAY-ENDPOINT answer OK OWN) and is never
// set not to ring (RELAY-HERE answers OK own).
func relayOwnPhone(ref string) bool {
	for _, b := range readBindingsState().lines {
		for _, o := range b.Owners {
			if o.ProfileRef == ref {
				return true
			}
		}
	}
	return false
}

// ---- the session verbs ----

// relaySession is the shared gate of the session verbs (RELAY-PAIR, RELAY-OFF, RELAY-STATUS, RELAY-ENDPOINT,
// RELAY-ENDPOINT-GET): a live session, a caller of the session's own Android user, and a stored profile. It answers the
// refusal itself and returns ok=false.
func relaySession(conn net.Conn, dest, verb string) (nm, ps string, ok bool) {
	nm, ps, uid := readRoamSession(dest)
	if nm == "" || uid == "" {
		fmt.Fprintf(os.Stderr, "[logind] %s: no session\n", verb)
		fmt.Fprint(conn, "ERR-NOSESSION\n")
		return "", "", false
	}
	if !sessionCaller(conn, uid) {
		fmt.Fprintf(os.Stderr, "[logind] %s: denied\n", verb)
		fmt.Fprint(conn, "DENIED\n")
		return "", "", false
	}
	if isLocalSession(dest) || isOfflineSession(dest) {
		fmt.Fprintf(os.Stderr, "[logind] %s: not stored\n", verb)
		fmt.Fprint(conn, "ERR-NOTSTORED\n")
		return "", "", false
	}
	return nm, ps, true
}

// relayArg reads one argument line, refusing one that did not arrive with its LF.
func relayArg(r *bufio.Reader) (string, bool) {
	l, err := r.ReadString('\n')
	if err != nil {
		return "", false
	}
	return strings.TrimSuffix(l, "\n"), true
}

func relayReply(conn net.Conn, verb, class, reply string) {
	fmt.Fprintf(os.Stderr, "[logind] %s: %s\n", verb, class)
	fmt.Fprint(conn, reply)
}

// handleRelayPair answers "RELAY-PAIR\n<iccid>\n<endpoint>\n": the profile switch on for that SIM, and this phone's
// record of the pairing. Replies OK | OK UNCHANGED | ERR-OFF | ERR-NOTOWNER | ERR-NOSESSION | DENIED | ERR-NOTSTORED | ERR.
// ERR-OFF is the flag off (relay_flag.go): it comes after the two argument lines are read and before the session check.
// OK UNCHANGED (NWP-20261223-06) is an unchanged pairing: this phone's record for (SIM, profile) already holds the
// pairing endpoint (below) and the profile's public key, and the vault's entry for the SIM names that record's device
// key. Then no device key is minted and nothing is written, so the chooser's sign-in re-pair
// costs nothing when the profile's ring address did not rotate.
// NWP-20261227-11 (docs/product-decisions.md 2026-12-07): RELAY-PAIR is always phone A (it needs ownedBinding), and the
// SIM's own phone never hands its endpoint in. The pairing endpoint is the vault's kept one (Ep) when it keeps one, the
// argument only when it keeps none; RELAY-PAIR never writes Ep. Only the other phones' relay apps write it
// (RELAY-PUSH, and RELAY-ENDPOINT for an older relay app).
func handleRelayPair(conn net.Conn, r *bufio.Reader, dest, base string) {
	const verb = "relay-pair"
	iccid, ok1 := relayArg(r)
	ep, ok2 := relayArg(r)
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	if !ok1 || !ok2 {
		relayReply(conn, verb, "refused: an argument did not arrive", "ERR\n")
		return
	}
	nm, ps, ok := relaySession(conn, dest, verb)
	if !ok {
		return
	}
	if !relayEndpointOK(ep) {
		relayReply(conn, verb, "refused: endpoint", "ERR\n")
		return
	}
	ref := profileRefV2(nm, ps)
	if _, owned := ownedBinding(iccid, ref); !owned {
		relayReply(conn, verb, "not owner", "ERR-NOTOWNER\n")
		return
	}
	tag := simTag(iccid)
	loadFido2HmacEnv(dest) // 2FA vault opens via the cached key hmac (self-heal a restarted daemon)
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	wrote := false
	err := daemonVaultErr(func() error {
		return relayEditVault(base, nm, ps, seFromSession(dest), func(cur *vault, dk []byte) error {
			rs, err := openRelay(cur, dk)
			if err != nil {
				return err
			}
			if rs == nil {
				if rs, err = newRelaySealed(); err != nil {
					return err
				}
			}
			telMu.Lock()
			defer telMu.Unlock()
			b, owned := ownedBinding(iccid, ref) // re-checked under the lock the bindings writers hold
			if !owned {
				return errRelayNotOwner
			}
			pairEp := ep // the argument only when the vault keeps no endpoint
			if rs.Ep != "" {
				pairEp = rs.Ep
			}
			if rec, ok := relayPairFor(tag, ref); ok && rec.Endpoint == pairEp && rec.RelayPub == rs.Pub {
				if i := rs.entry(tag); i >= 0 && rs.Sims[i].Dev == rec.DevPub {
					return errRelayUnchanged // an unchanged pairing: no device key is minted and nothing is written
				}
			}
			dpub, dpriv, err := newRelayDeviceKey()
			if err != nil {
				return err
			}
			wrote = true
			if err := putRelayPair(relayPair{Tag: tag, Ref: ref, RelayPub: rs.Pub, Endpoint: pairEp, DevPub: dpub, DevPriv: dpriv}); err != nil {
				return err
			}
			e := relaySimEntry{Tag: tag, Label: b.Label, Dev: dpub}
			if i := rs.entry(tag); i >= 0 {
				rs.Sims[i] = e
			} else {
				rs.Sims = append(rs.Sims, e)
			}
			return sealRelay(cur, dk, rs) // Ep untouched: the SIM's own phone never writes the ring address
		})
	})
	if errors.Is(err, errRelayUnchanged) { // nothing was written: no record to clean up
		relayReply(conn, verb, "unchanged", "OK UNCHANGED\n")
		return
	}
	telMu.Lock()
	defer telMu.Unlock()
	if err != nil {
		if wrote { // a refused publish removes the record, a replacement included
			if derr := dropRelayPairs("pair-refused", func(q relayPair) bool { return q.Tag == tag && q.Ref == ref }); derr != nil {
				fmt.Fprintf(os.Stderr, "[logind] %s: the refused record could not be removed\n", verb)
			}
		}
		if errors.Is(err, errRelayNotOwner) {
			relayReply(conn, verb, "not owner", "ERR-NOTOWNER\n")
			return
		}
		relayReply(conn, verb, "failed", "ERR\n")
		return
	}
	// A binding that went away while the head was published leaves no record behind.
	if derr := dropRelayPairs("pair-after", func(relayPair) bool { return false }); derr != nil {
		relayReply(conn, verb, "failed", "ERR\n")
		return
	}
	if _, ok := relayPairFor(tag, ref); !ok {
		relayReply(conn, verb, "failed", "ERR\n")
		return
	}
	relayReply(conn, verb, "ok", "OK\n")
}

// handleRelayOff answers "RELAY-OFF\n<iccid>\n": the profile switch off for that SIM. Its vault entry goes (and the
// whole Relay field with the last one), then this phone's record. Ownership is not required: a pairing is removed
// whatever happened to the binding. Replies OK | OK UNCHANGED | ERR-NOSESSION | DENIED | ERR-NOTSTORED | ERR. It is not
// gated by NOWHERE_CALL_RELAY: a pairing can always be removed.
func handleRelayOff(conn net.Conn, r *bufio.Reader, dest, base string) {
	const verb = "relay-off"
	iccid, ok := relayArg(r)
	if !ok || normICCID(iccid) == "" {
		relayReply(conn, verb, "refused: an argument did not arrive", "ERR\n")
		return
	}
	nm, ps, ok := relaySession(conn, dest, verb)
	if !ok {
		return
	}
	ref := profileRefV2(nm, ps)
	tag := simTag(iccid)
	loadFido2HmacEnv(dest)
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	err := daemonVaultErr(func() error {
		return relayEditVault(base, nm, ps, seFromSession(dest), func(cur *vault, dk []byte) error {
			rs, err := openRelay(cur, dk)
			if err != nil {
				return err
			}
			i := rs.entry(tag)
			if i < 0 {
				return errRelayNoEntry
			}
			rs.Sims = append(rs.Sims[:i], rs.Sims[i+1:]...)
			return sealRelay(cur, dk, rs)
		})
	})
	if err != nil && !errors.Is(err, errRelayNoEntry) {
		relayReply(conn, verb, "failed", "ERR\n") // the record stays: the profile side is still on
		return
	}
	telMu.Lock()
	defer telMu.Unlock()
	had, rerr := hasRelayPair(tag, ref)
	if rerr != nil { // the record cannot be shown gone: never OK
		relayReply(conn, verb, "failed: relay-pairs unreadable", "ERR\n")
		return
	}
	if errors.Is(err, errRelayNoEntry) && !had {
		relayReply(conn, verb, "unchanged", "OK UNCHANGED\n")
		return
	}
	if had {
		if derr := dropRelayPairs("off", func(q relayPair) bool { return q.Tag == tag && q.Ref == ref }); derr != nil {
			relayReply(conn, verb, "failed", "ERR\n")
			return
		}
	}
	relayReply(conn, verb, "ok", "OK\n")
}

// handleRelayStatus answers "RELAY-STATUS\n": OK, then "<iccid> on|off <label_b64>" for every SIM a good bindings line binds to the
// session's profile. On is a vault entry for its tag AND this phone's record. It writes nothing. With the flag off
// (relay_flag.go) it answers the single line OFF, before the session check.
func handleRelayStatus(conn net.Conn, dest, base string) {
	const verb = "relay-status"
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "OFF\n")
		return
	}
	nm, ps, ok := relaySession(conn, dest, verb)
	if !ok {
		return
	}
	ref := profileRefV2(nm, ps)
	loadFido2HmacEnv(dest)
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	var rs *relaySealed
	err := daemonVaultErr(func() error {
		var err error
		rs, err = relayReadVault(base, nm, ps, seFromSession(dest))
		return err
	})
	if err != nil {
		relayReply(conn, verb, "failed", "ERR\n")
		return
	}
	var sb strings.Builder
	sb.WriteString("OK\n")
	n := 0
	for _, b := range readBindingsState().lines {
		owned := false
		for _, o := range b.Owners {
			if o.ProfileRef == ref {
				owned = true
			}
		}
		if !owned {
			continue
		}
		state := "off"
		tag := simTag(b.ICCID)
		if rs.entry(tag) >= 0 {
			if _, ok := relayPairFor(tag, ref); ok {
				state = "on"
			}
		}
		// The third field names the SIM for Profile > Calls (NWP-20261217-11): the binding's label, base64 so a label
		// with a space stays one field, "-" when the owner set none. The chooser shows it, never the ICCID.
		label := "-"
		if b.Label != "" {
			label = base64.StdEncoding.EncodeToString([]byte(b.Label))
		}
		sb.WriteString(b.ICCID + " " + state + " " + label + "\n")
		n++
	}
	fmt.Fprintf(os.Stderr, "[logind] %s: ok (%d SIM(s))\n", verb, n)
	fmt.Fprint(conn, sb.String())
}

// handleRelayEndpoint answers "RELAY-ENDPOINT\n<endpoint>\n" (NWP-20261223-06): the profile's current ring endpoint,
// kept in the vault's relay field (Ep) so phone A's chooser re-pairs with it at sign-in after phone B's endpoint
// rotated (docs/product-decisions.md 2026-12-01, answer 1). Replies OK | OK UNCHANGED | ERR-OFF | ERR-NOSESSION |
// DENIED | ERR-NOTSTORED | ERR. OK UNCHANGED is the vault already keeping that endpoint, or a profile with no relay
// field: the relay was never turned on, so nothing is kept and no keypair is minted. Neither publishes a head. ERR-OFF
// is the flag off, after the argument is read and before the session check. ERR is a cut request, an empty or
// non-storable endpoint (relayEndpointOK), or a vault that does not open or publish. No ownership check: the field is
// the profile's own, and phone B owns no binding. NWP-20261227-11: on the SIM's own phone (relayOwnPhone) it answers
// OK OWN and writes nothing: phone A never hands its endpoint in (docs/product-decisions.md 2026-12-07).
func handleRelayEndpoint(conn net.Conn, r *bufio.Reader, dest, base string) {
	const verb = "relay-endpoint"
	ep, ok := relayArg(r)
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	if !ok {
		relayReply(conn, verb, "refused: an argument did not arrive", "ERR\n")
		return
	}
	nm, ps, ok := relaySession(conn, dest, verb)
	if !ok {
		return
	}
	if ep == "" || !relayEndpointOK(ep) {
		relayReply(conn, verb, "refused: endpoint", "ERR\n")
		return
	}
	if relayOwnPhone(profileRefV2(nm, ps)) {
		relayReply(conn, verb, "own phone", "OK OWN\n")
		return
	}
	loadFido2HmacEnv(dest)
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	err := daemonVaultErr(func() error {
		return relayEditVault(base, nm, ps, seFromSession(dest), func(cur *vault, dk []byte) error {
			rs, err := openRelay(cur, dk)
			if err != nil {
				return err
			}
			if rs == nil { // the relay was never turned on: nothing is kept, no keypair is minted
				return errRelayUnchanged
			}
			if rs.Ep == ep {
				return errRelayUnchanged
			}
			rs.Ep = ep
			return sealRelay(cur, dk, rs)
		})
	})
	if errors.Is(err, errRelayUnchanged) {
		relayReply(conn, verb, "unchanged", "OK UNCHANGED\n")
		return
	}
	if err != nil {
		relayReply(conn, verb, "failed", "ERR\n")
		return
	}
	relayReply(conn, verb, "ok", "OK\n")
}

// handleRelayEndpointGet answers "RELAY-ENDPOINT-GET\n" (NWP-20261223-06): "OK <base64 of the endpoint>" for the
// endpoint the vault's relay field keeps, "OK -" when it keeps none (no relay field, or one sealed before Ep). It
// writes nothing: the RELAY-STATUS read path. Replies also ERR-OFF (the flag off, before the session check) |
// ERR-NOSESSION | DENIED | ERR-NOTSTORED | ERR (the vault does not open).
func handleRelayEndpointGet(conn net.Conn, dest, base string) {
	const verb = "relay-endpoint-get"
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	nm, ps, ok := relaySession(conn, dest, verb)
	if !ok {
		return
	}
	loadFido2HmacEnv(dest)
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	var rs *relaySealed
	err := daemonVaultErr(func() error {
		var err error
		rs, err = relayReadVault(base, nm, ps, seFromSession(dest))
		return err
	})
	if err != nil {
		relayReply(conn, verb, "failed", "ERR\n")
		return
	}
	if rs == nil || rs.Ep == "" {
		relayReply(conn, verb, "ok: none kept", "OK -\n")
		return
	}
	relayReply(conn, verb, "ok", "OK "+base64.StdEncoding.EncodeToString([]byte(rs.Ep))+"\n")
}

// ---- NWP-20261227-11: one ring address per profile, and a per-phone "Don't ring here" (docs/call-relay.md 6.2) ----

// handleRelayPush answers "RELAY-PUSH\n<blob>\n<prior gateway token or ->\n": the relay app's NowherePush registration,
// kept in the vault first-wins, so every phone's relay app streams on the profile's one ring address. Replies
// "OK <base64 of the kept blob>" | OK OWN | ERR-OFF | ERR-NOSESSION | DENIED | ERR-NOTSTORED | ERR.
//   - ERR-OFF is the flag off, after the two lines are read and before the session check; ERR a cut request, a blob
//     relayPushOK refuses, a prior that is neither "-" nor a token, or a vault that does not open or publish.
//   - OK OWN: the SIM's own phone (relayOwnPhone) never writes the ring address; nothing is written.
//   - No relay field (the relay was never turned on): "OK <base64 of the given blob>", nothing written, no keypair.
//   - Else the given blob is kept when none is, or when the kept blob's gateway token is <prior> (a compare-and-swap:
//     the relay app re-minted the registration it was handed); otherwise the kept blob stays and is answered back, so
//     the caller adopts it. Ep becomes the kept blob's endpoint in the same publish. An unchanged field publishes nothing.
//
// The log names a fixed class only, never the blob, a token or the endpoint.
func handleRelayPush(conn net.Conn, r *bufio.Reader, dest, base string) {
	const verb = "relay-push"
	blob, ok1 := relayArg(r)
	prior, ok2 := relayArg(r)
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	if !ok1 || !ok2 {
		relayReply(conn, verb, "refused: an argument did not arrive", "ERR\n")
		return
	}
	nm, ps, ok := relaySession(conn, dest, verb)
	if !ok {
		return
	}
	if !relayPushOK(blob) || (prior != "-" && !relayPushTokenOK(prior)) {
		relayReply(conn, verb, "refused: registration", "ERR\n")
		return
	}
	if relayOwnPhone(profileRefV2(nm, ps)) {
		relayReply(conn, verb, "own phone", "OK OWN\n")
		return
	}
	loadFido2HmacEnv(dest)
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	kept := ""
	err := daemonVaultErr(func() error {
		return relayEditVault(base, nm, ps, seFromSession(dest), func(cur *vault, dk []byte) error {
			rs, err := openRelay(cur, dk)
			if err != nil {
				return err
			}
			if rs == nil { // the relay was never turned on: nothing is kept, no keypair is minted
				kept = blob
				return errRelayUnchanged
			}
			kept = rs.Push
			keptTok, _, keptOK := relayPushParse(rs.Push)
			if !keptOK || (prior != "-" && keptTok == prior) { // none kept, or the caller re-minted the kept one
				kept = blob
			}
			_, ep, _ := relayPushParse(kept)
			if kept == rs.Push && ep == rs.Ep {
				return errRelayUnchanged
			}
			rs.Push, rs.Ep = kept, ep
			return sealRelay(cur, dk, rs)
		})
	})
	if err != nil && !errors.Is(err, errRelayUnchanged) {
		relayReply(conn, verb, "failed", "ERR\n")
		return
	}
	class := "ok"
	switch {
	case err != nil && kept == blob:
		class = "ok: unchanged"
	case err != nil:
		class = "ok: another registration kept"
	}
	relayReply(conn, verb, class, "OK "+base64.StdEncoding.EncodeToString([]byte(kept))+"\n")
}

// handleRelayHere answers "RELAY-HERE\n": whether this phone's relay app streams on the profile's ring address. It
// writes nothing. Replies "OK own" (the SIM's own phone) | "OK none" (no relay field) | "OK off" (this phone is set not
// to ring) | "OK on -" (no registration kept yet) | "OK on <base64 of the kept blob>" | ERR-OFF (the flag off, before
// the session check) | ERR-NOSESSION | DENIED | ERR-NOTSTORED | ERR (the vault does not open).
func handleRelayHere(conn net.Conn, dest, base string) {
	const verb = "relay-here"
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	nm, ps, ok := relaySession(conn, dest, verb)
	if !ok {
		return
	}
	if relayOwnPhone(profileRefV2(nm, ps)) {
		relayReply(conn, verb, "own phone", "OK own\n")
		return
	}
	loadFido2HmacEnv(dest)
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	var rs *relaySealed
	err := daemonVaultErr(func() error {
		var err error
		rs, err = relayReadVault(base, nm, ps, seFromSession(dest))
		return err
	})
	if err != nil {
		relayReply(conn, verb, "failed", "ERR\n")
		return
	}
	if rs == nil {
		relayReply(conn, verb, "none", "OK none\n")
		return
	}
	if relayHereHas(rs.Here, relayHereTag(rs, deviceUnitID())) {
		relayReply(conn, verb, "not here", "OK off\n")
		return
	}
	if !relayPushOK(rs.Push) {
		relayReply(conn, verb, "on: none kept", "OK on -\n")
		return
	}
	relayReply(conn, verb, "on", "OK on "+base64.StdEncoding.EncodeToString([]byte(rs.Push))+"\n")
}

// handleRelayHereSet answers "RELAY-HERE-SET\n<on|off>\n": this phone's "Don't ring here" for the profile, kept in the
// vault's Here list (off adds this phone's relayHereTag, on removes it). Replies OK | OK UNCHANGED (no publish) |
// OK OWN (the SIM's own phone: nothing written) | ERR-OFF (the flag off, after the argument is read and before the
// session check) | ERR-NOSESSION | DENIED | ERR-NOTSTORED | ERR (a cut request, a word other than on or off, no relay
// field, or a vault that does not open or publish).
func handleRelayHereSet(conn net.Conn, r *bufio.Reader, dest, base string) {
	const verb = "relay-here-set"
	word, ok := relayArg(r)
	if !relayFlagOn() {
		relayReply(conn, verb, "off", "ERR-OFF\n")
		return
	}
	if !ok || (word != "on" && word != "off") {
		relayReply(conn, verb, "refused: an argument did not arrive", "ERR\n")
		return
	}
	nm, ps, ok := relaySession(conn, dest, verb)
	if !ok {
		return
	}
	if relayOwnPhone(profileRefV2(nm, ps)) {
		relayReply(conn, verb, "own phone", "OK OWN\n")
		return
	}
	unit := deviceUnitID()
	loadFido2HmacEnv(dest)
	conn.SetDeadline(time.Now().Add(60 * time.Second))
	err := daemonVaultErr(func() error {
		return relayEditVault(base, nm, ps, seFromSession(dest), func(cur *vault, dk []byte) error {
			rs, err := openRelay(cur, dk)
			if err != nil {
				return err
			}
			if rs == nil {
				return errRelayNoEntry
			}
			tag := relayHereTag(rs, unit)
			if tag == "" {
				return errRelayVault
			}
			here := relayHereWith(rs.Here, tag, word == "on")
			if strings.Join(here, ",") == strings.Join(rs.Here, ",") {
				return errRelayUnchanged
			}
			rs.Here = here
			return sealRelay(cur, dk, rs)
		})
	})
	if errors.Is(err, errRelayUnchanged) {
		relayReply(conn, verb, "unchanged", "OK UNCHANGED\n")
		return
	}
	if err != nil {
		relayReply(conn, verb, "failed", "ERR\n")
		return
	}
	relayReply(conn, verb, "ok", "OK\n")
}
