package main

// NWP-20261214-02 -- call relay R2, the pairing half (relay_pair.go). P1..P6 are the section 14 R2 row's tests; each
// test has its own profile name, a temp bindings.conf and a temp relay-pairs. test-relay-pair.sh mutates the code
// these pin and requires each mutant to be convicted here.

import (
	"bufio"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const (
	rpICCID1    = "89440000000000000731"
	rpICCID2    = "89440000000000000742"
	rpICCID3    = "89440000000000000753"
	rpEndpoint  = "https://relay.example.test/push/rp-endpoint-sentinel"
	rpEndpoint2 = "https://relay.example.test/push/rp-endpoint-rotated"
	rpLabel     = "rp-label-sentinel"
	rpOtherRef  = "0000000000000000000000000000000000000000000000000000000000000abc"
	rpOtherRef2 = "0000000000000000000000000000000000000000000000000000000000000def"
)

type rpFix struct {
	base, dest, name, pass, ref string
}

// rpSetup makes a stored profile name with a live session of Android user 10, a caller of that user, a temp
// bindings.conf binding rpICCID1 and rpICCID2 to it, and a temp relay-pairs. It turns NOWHERE_CALL_RELAY on.
func rpSetup(t *testing.T, name string) *rpFix {
	t.Helper()
	os.Unsetenv("NOWHERE_FIDO2_HMAC")
	t.Setenv("NOWHERE_CALL_RELAY", "1") // the verbs as built; relay_flag_test.go pins them with the flag off
	f := &rpFix{base: newHTTPStore(t), dest: t.TempDir(), name: name, pass: "pw " + name + " correct horse"}
	createVault(f.base, f.name, f.pass)
	f.ref = profileRefV2(f.name, f.pass)
	useTempBindings(t)
	oldPairs, oldPeer, oldEdit, oldPub := relayPairsPath, sessionPeerUID, relayEditVault, relayPairsPublish
	oldDirSync := relayPairsDirSync
	relayPairsPath = filepath.Join(t.TempDir(), "relay-pairs")
	t.Cleanup(func() {
		relayPairsPath, sessionPeerUID, relayEditVault, relayPairsPublish = oldPairs, oldPeer, oldEdit, oldPub
		relayPairsDirSync = oldDirSync
	})
	sessionPeerUID = func(net.Conn) int { return 10*100000 + 10123 }
	if err := markRoamSession(f.dest, f.name, f.pass, "10", ""); err != nil {
		t.Fatal(err)
	}
	for _, iccid := range []string{rpICCID1, rpICCID2} {
		if err := setBindingOwner(-1, iccid, rpLabel, "open", f.ref, rpPub(t)); err != nil {
			t.Fatal(err)
		}
	}
	return f
}

func rpPub(t *testing.T) string {
	t.Helper()
	pub, _, err := newTelephonyKeypair()
	if err != nil {
		t.Fatal(err)
	}
	return pub
}

// rpCall drives one verb handler over a pipe and returns its whole reply.
func rpCall(t *testing.T, f *rpFix, req string) string {
	t.Helper()
	cli, srv := net.Pipe()
	lines := strings.SplitN(req, "\n", 2)
	go cli.Write([]byte(lines[1]))
	reply := make(chan string, 1)
	go func() {
		b, _ := io.ReadAll(cli)
		reply <- string(b)
	}()
	srv.SetReadDeadline(time.Now().Add(3 * time.Second)) // a cut request reads to this deadline, as to loginConnDeadline
	r := bufio.NewReader(srv)
	switch lines[0] {
	case "RELAY-PAIR":
		handleRelayPair(srv, r, f.dest, f.base)
	case "RELAY-OFF":
		handleRelayOff(srv, r, f.dest, f.base)
	case "RELAY-STATUS":
		handleRelayStatus(srv, f.dest, f.base)
	case "RELAY-ENDPOINT":
		handleRelayEndpoint(srv, r, f.dest, f.base)
	case "RELAY-ENDPOINT-GET":
		handleRelayEndpointGet(srv, f.dest, f.base)
	default:
		t.Fatalf("unknown verb %q", lines[0])
	}
	srv.Close()
	select {
	case got := <-reply:
		cli.Close()
		return got
	case <-time.After(10 * time.Second):
		t.Fatal("no reply")
	}
	return ""
}

func rpPair(t *testing.T, f *rpFix, iccid string) string {
	t.Helper()
	return strings.TrimSpace(rpCall(t, f, "RELAY-PAIR\n"+iccid+"\n"+rpEndpoint+"\n"))
}

// rpVault opens the profile's relay field from the store.
func rpVault(t *testing.T, f *rpFix) (*vault, *relaySealed) {
	t.Helper()
	_, v, ok := readVaultHead(f.base, f.name, f.pass)
	if !ok {
		t.Fatal("no vault head")
	}
	dk := openVaultDKSE(v, f.name, f.pass, nil)
	if dk == nil {
		t.Fatal("the DK does not open")
	}
	rs, err := openRelay(v, dk)
	if err != nil {
		t.Fatalf("openRelay: %v", err)
	}
	return v, rs
}

// rpFileRecord is the trusted record for (tag, ref) on a fresh read of the file, binding or not.
func rpFileRecord(t *testing.T, tag, ref string) (relayPair, bool) {
	t.Helper()
	ps, _, err := readRelayPairs()
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range ps {
		if p.Tag == tag && p.Ref == ref {
			return p, true
		}
	}
	return relayPair{}, false
}

// rpRecord is a well-formed record for (tag, ref) with fresh keys.
func rpRecord(t *testing.T, tag, ref string) relayPair {
	t.Helper()
	dpub, dpriv, err := newRelayDeviceKey()
	if err != nil {
		t.Fatal(err)
	}
	return relayPair{Tag: tag, Ref: ref, RelayPub: rpPub(t), Endpoint: rpEndpoint, DevPub: dpub, DevPriv: dpriv}
}

func rpPut(t *testing.T, p relayPair) {
	t.Helper()
	telMu.Lock()
	defer telMu.Unlock()
	if err := putRelayPair(p); err != nil {
		t.Fatalf("putRelayPair: %v", err)
	}
}

// rpLabelB64 is RELAY-STATUS's third field for a binding labelled label (NWP-20261217-11).
func rpLabelB64(label string) string {
	return base64.StdEncoding.EncodeToString([]byte(label))
}

// P7 (NWP-20261217-11): RELAY-STATUS names each SIM by its binding's label, base64 so a label with a space or a
// non-ASCII letter stays one field, and "-" for a SIM bound with no label. The ICCID stays the first field.
func TestRelayPairStatusLabels(t *testing.T) {
	f := rpSetup(t, "rp-statuslabels")
	const named = "Work SIM \u00e9t\u00e9 \u2713"
	if err := setBindingOwner(-1, rpICCID1, named, "open", f.ref, rpPub(t)); err != nil {
		t.Fatal(err)
	}
	if err := setBindingOwner(-1, rpICCID2, "", "open", f.ref, rpPub(t)); err != nil {
		t.Fatal(err)
	}
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("RELAY-PAIR = %q, want OK", got)
	}
	want := "OK\n" + rpICCID1 + " on " + rpLabelB64(named) + "\n" + rpICCID2 + " off -\n"
	if got := rpCall(t, f, "RELAY-STATUS\n"); got != want {
		t.Fatalf("P7: RELAY-STATUS label field = %q, want %q", got, want)
	}
}

// P1: a pairing round trip.
func TestRelayPairRoundTrip(t *testing.T) {
	f := rpSetup(t, "rp-roundtrip")
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("RELAY-PAIR = %q, want OK", got)
	}
	tag := simTag(rpICCID1)
	rec, ok := rpFileRecord(t, tag, f.ref) // a fresh read of the file: the reboot stand-in
	if !ok {
		t.Fatal("P1: no trusted record after a fresh read of relay-pairs")
	}
	if _, ok := relayPairFor(tag, f.ref); !ok {
		t.Fatal("P1: relayPairFor does not find the record")
	}
	if rec.Endpoint != rpEndpoint {
		t.Fatalf("P1: endpoint %q", rec.Endpoint)
	}
	v, rs := rpVault(t, f)
	if rs == nil || v.Relay == "" {
		t.Fatal("P1: the vault holds no relay field")
	}
	if rec.RelayPub != rs.Pub {
		t.Fatal("P1: the record's relay pub is not the vault's")
	}
	if rs.Pub == v.TelPub {
		t.Fatal("P1: the relay key is the telephony key")
	}
	i := rs.entry(tag)
	if i < 0 || rs.Sims[i].Dev != rec.DevPub || rs.Sims[i].Label != rpLabel {
		t.Fatalf("P1: the vault does not list the SIM with this device pub: %+v", rs.Sims)
	}
	if strings.Contains(v.Relay, tag) {
		t.Fatal("P1: the head names the paired SIM in the clear")
	}
	if got, lb := rpCall(t, f, "RELAY-STATUS\n"), rpLabelB64(rpLabel); got != "OK\n"+rpICCID1+" on "+lb+"\n"+rpICCID2+" off "+lb+"\n" {
		t.Fatalf("P1: RELAY-STATUS = %q", got)
	}
	st, err := os.Stat(relayPairsPath)
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != 0o600 {
		t.Fatalf("P1: relay-pairs mode %o, want 600", st.Mode().Perm())
	}
	// A second pairing of the same SIM with a new endpoint replaces the record with a fresh device key and keeps the
	// profile's key. (The same endpoint again is an unchanged pairing: TestRelayPair_UnchangedNoMint.)
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-PAIR\n"+rpICCID1+"\n"+rpEndpoint2+"\n")); got != "OK" {
		t.Fatalf("re-pair = %q", got)
	}
	rec2, _ := rpFileRecord(t, tag, f.ref)
	ps, _, _ := readRelayPairs()
	if len(ps) != 1 || rec2.DevPub == rec.DevPub || rec2.RelayPub != rec.RelayPub {
		t.Fatalf("P1: a re-pair did not replace the record with a fresh device key (%d records)", len(ps))
	}
}

// P2: the records go with the binding.
func TestRelayPairDeletedWithBinding(t *testing.T) {
	t.Run("unassign", func(t *testing.T) {
		f := rpSetup(t, "rp-unassign")
		useTempInbox(t)
		useTempIngest(t)
		t1, t2 := simTag(rpICCID1), simTag(rpICCID2)
		rpPut(t, rpRecord(t, t1, f.ref))
		rpPut(t, rpRecord(t, t2, f.ref))
		cli, srv := net.Pipe()
		go io.ReadAll(cli)
		handleDeleteBinding(srv, rpICCID1, "")
		srv.Close()
		cli.Close()
		if _, ok := rpFileRecord(t, t1, f.ref); ok {
			t.Fatal("P2: Unbind all left the SIM's relay record")
		}
		if _, ok := rpFileRecord(t, t2, f.ref); !ok {
			t.Fatal("P2: Unbind all of one SIM removed another SIM's relay record")
		}
	})
	t.Run("one owner", func(t *testing.T) {
		f := rpSetup(t, "rp-unassign-one")
		t1 := simTag(rpICCID1)
		if err := setBindingOwner(-1, rpICCID1, rpLabel, "open", rpOtherRef, rpPub(t)); err != nil {
			t.Fatal(err)
		}
		rpPut(t, rpRecord(t, t1, f.ref))
		rpPut(t, rpRecord(t, t1, rpOtherRef))
		telMu.Lock()
		_, err := removeBindingOwner(rpICCID1, f.ref)
		telMu.Unlock()
		if err != nil {
			t.Fatal(err)
		}
		if _, ok := rpFileRecord(t, t1, f.ref); ok {
			t.Fatal("P2: an owner's unbind left its relay record")
		}
		if _, ok := rpFileRecord(t, t1, rpOtherRef); !ok {
			t.Fatal("P2: an owner's unbind removed the co-owner's relay record")
		}
	})
	t.Run("profile delete", func(t *testing.T) {
		f := rpSetup(t, "rp-delete")
		t1, t2 := simTag(rpICCID1), simTag(rpICCID2)
		if err := setBindingOwner(-1, rpICCID1, rpLabel, "open", rpOtherRef, rpPub(t)); err != nil {
			t.Fatal(err)
		}
		rpPut(t, rpRecord(t, t1, f.ref))
		rpPut(t, rpRecord(t, t2, f.ref))
		rpPut(t, rpRecord(t, t1, rpOtherRef))
		telMu.Lock()
		_, err := removeBindingOwnerEverywhere(f.ref)
		telMu.Unlock()
		if err != nil {
			t.Fatal(err)
		}
		if _, ok := rpFileRecord(t, t1, f.ref); ok {
			t.Fatal("P2: a deleted profile's relay record survived")
		}
		if _, ok := rpFileRecord(t, t2, f.ref); ok {
			t.Fatal("P2: a deleted profile's relay record survived")
		}
		if _, ok := rpFileRecord(t, t1, rpOtherRef); !ok {
			t.Fatal("P2: a profile delete removed another profile's relay record")
		}
	})
	t.Run("rename", func(t *testing.T) {
		f := rpSetup(t, "rp-rename")
		t1, t2 := simTag(rpICCID1), simTag(rpICCID2)
		// rpOtherRef2 already owns SIM 2 with a record of its own: the old ref's record there is dropped.
		if err := setBindingOwner(-1, rpICCID2, rpLabel, "open", rpOtherRef2, rpPub(t)); err != nil {
			t.Fatal(err)
		}
		r1 := rpRecord(t, t1, f.ref)
		rpPut(t, r1)
		rpPut(t, rpRecord(t, t2, f.ref))
		r2new := rpRecord(t, t2, rpOtherRef2)
		rpPut(t, r2new)
		if _, err := renameBindingOwnerEverywhere(f.ref, rpOtherRef2); err != nil {
			t.Fatal(err)
		}
		got, ok := rpFileRecord(t, t1, rpOtherRef2)
		if !ok {
			t.Fatal("P2: a rename did not re-key the relay record to the new ref")
		}
		if got.DevPub != r1.DevPub || got.DevPriv != r1.DevPriv || got.RelayPub != r1.RelayPub {
			t.Fatal("P2: a rename changed the record's keys")
		}
		if got, _ := rpFileRecord(t, t2, rpOtherRef2); got != r2new {
			t.Fatal("P2: a rename overwrote the new ref's own record")
		}
		ps, _, _ := readRelayPairs()
		for _, p := range ps {
			if p.Ref == f.ref {
				t.Fatal("P2: a rename left a record under the old ref")
			}
		}
	})
}

// P3: a record that fails to read back is refused.
func TestRelayPairUntrustedRecordRefused(t *testing.T) {
	f := rpSetup(t, "rp-untrusted")
	tag := simTag(rpICCID1)
	good := rpRecord(t, tag, f.ref)
	line := serializeRelayPair(good)
	f6 := strings.Split(line, "|")
	other := rpRecord(t, tag, f.ref)
	// A non-canonical base64 of the same 32 bytes: decodes to the same key, but does not re-serialize.
	pub := f6[2]
	const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	noncanon := pub[:len(pub)-2] + string(alphabet[strings.IndexByte(alphabet, pub[len(pub)-2])^1]) + "="
	if k := key32(noncanon); k == nil || noncanon == pub {
		t.Fatal("test bug: the non-canonical key does not decode")
	}
	bad := map[string]string{
		"a CR":                  line + "\r",
		"a 7th field":           line + "|x",
		"a bad tag":             "ZZ" + line[2:],
		"a short key":           strings.Join([]string{f6[0], f6[1], base64.StdEncoding.EncodeToString(make([]byte, 31)), f6[3], f6[4], f6[5]}, "|"),
		"a mismatched dev pub":  strings.Join([]string{f6[0], f6[1], f6[2], f6[3], other.DevPub, f6[5]}, "|"),
		"a non-canonical field": strings.Join([]string{f6[0], f6[1], noncanon, f6[3], f6[4], f6[5]}, "|"),
		"a short ref":           strings.Join([]string{f6[0], f6[1][:63], f6[2], f6[3], f6[4], f6[5]}, "|"),
		"a bad endpoint":        strings.Join([]string{f6[0], f6[1], f6[2], base64.StdEncoding.EncodeToString([]byte("http://x")), f6[4], f6[5]}, "|"),
	}
	if _, ok := parseRelayPairStrict(line); !ok {
		t.Fatal("test bug: the good line is not trusted")
	}
	for what, l := range bad {
		if err := os.WriteFile(relayPairsPath, []byte("v1\n"+l+"\n"), 0o600); err != nil {
			t.Fatal(err)
		}
		if ps, n, _ := readRelayPairs(); len(ps) != 0 || n != 1 {
			t.Errorf("P3 %s: read as %d trusted, %d untrusted; want 0, 1", what, len(ps), n)
		}
		if _, ok := relayPairFor(tag, f.ref); ok {
			t.Errorf("P3 %s: relayPairFor trusted it", what)
		}
		// Dropped at the next write.
		rpPut(t, rpRecord(t, simTag(rpICCID2), f.ref))
		b, _ := os.ReadFile(relayPairsPath)
		if strings.Contains(string(b), l) {
			t.Errorf("P3 %s: the next write kept the untrusted line", what)
		}
	}
	// RELAY-STATUS says off for a paired SIM whose record went bad.
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("RELAY-PAIR = %q", got)
	}
	rec, _ := rpFileRecord(t, tag, f.ref)
	mis := strings.Split(serializeRelayPair(rec), "|")
	mis[4] = other.DevPub
	if err := os.WriteFile(relayPairsPath, []byte("v1\n"+strings.Join(mis, "|")+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := rpCall(t, f, "RELAY-STATUS\n"); !strings.Contains(got, rpICCID1+" off "+rpLabelB64(rpLabel)+"\n") {
		t.Fatalf("P3: RELAY-STATUS for a mismatched record = %q, want off", got)
	}
	// A binding gone: the record stays trusted in the file, but relayPairFor refuses it and STATUS no longer lists it.
	rpPut(t, rec)
	if _, ok := relayPairFor(tag, f.ref); !ok {
		t.Fatal("test bug: the restored record is not found")
	}
	st := readBindingsState()
	var keep []simBinding
	for _, b := range st.lines {
		if normICCID(b.ICCID) != normICCID(rpICCID1) {
			keep = append(keep, b)
		}
	}
	if err := writeBindings(keep, nil); err != nil { // the binding goes without the hook
		t.Fatal(err)
	}
	if _, ok := relayPairFor(tag, f.ref); ok {
		t.Fatal("P3: relayPairFor trusted a record no bindings line backs")
	}
	if got := rpCall(t, f, "RELAY-STATUS\n"); strings.Contains(got, rpICCID1) {
		t.Fatalf("P3: RELAY-STATUS lists an unbound SIM: %q", got)
	}
	rpPut(t, rpRecord(t, simTag(rpICCID2), f.ref))
	if _, ok := rpFileRecord(t, tag, f.ref); ok {
		t.Fatal("P3: the next write kept a record no bindings line backs")
	}
	// A written record that is not trusted is refused and not left behind.
	telMu.Lock()
	err := putRelayPair(relayPair{Tag: simTag(rpICCID2), Ref: "short", RelayPub: rec.RelayPub, DevPub: rec.DevPub, DevPriv: rec.DevPriv})
	telMu.Unlock()
	if err == nil {
		t.Fatal("P3: a record that cannot read back was accepted")
	}
	ps, _, _ := readRelayPairs()
	for _, p := range ps {
		if p.Ref == "short" {
			t.Fatal("P3: the refused record was left in the file")
		}
	}
}

// rpBadPublish makes every relay-pairs write land, then adds a line that does not read back: the publish itself
// succeeds, only the read-back can catch it.
func rpBadPublish() {
	relayPairsPublish = func(ps []relayPair) error {
		if err := writeRelayPairsFile(ps); err != nil {
			return err
		}
		fh, err := os.OpenFile(relayPairsPath, os.O_WRONLY|os.O_APPEND|os.O_CREATE, 0o600)
		if err != nil {
			return err
		}
		defer fh.Close()
		_, err = fh.WriteString("not-a-record\n")
		return err
	}
}

// P3: every write is read back, a rename and a deletion included: one that does not read back is an error (logged by
// the bindings hooks, never failing the unbind), and RELAY-OFF answers ERR.
func TestRelayPairReadBackOnEveryWrite(t *testing.T) {
	t.Run("rename", func(t *testing.T) {
		f := rpSetup(t, "rp-rb-rename")
		rpPut(t, rpRecord(t, simTag(rpICCID1), f.ref))
		rpBadPublish()
		telMu.Lock()
		err := relayPairsOnRename(f.ref, rpOtherRef2)
		telMu.Unlock()
		if err == nil {
			t.Fatal("P3: a rename that did not read back was accepted")
		}
		if _, err := renameBindingOwnerEverywhere(f.ref, rpOtherRef); err != nil {
			t.Fatalf("P3: a relay-pairs read-back failure failed the rename: %v", err)
		}
	})
	t.Run("unbind", func(t *testing.T) {
		f := rpSetup(t, "rp-rb-unbind")
		rpPut(t, rpRecord(t, simTag(rpICCID1), f.ref))
		rpPut(t, rpRecord(t, simTag(rpICCID2), f.ref))
		rpBadPublish()
		telMu.Lock()
		err := relayPairsOnUnbind(rpICCID1, "")
		telMu.Unlock()
		if err == nil {
			t.Fatal("P3: an unbind deletion that did not read back was accepted")
		}
		telMu.Lock()
		_, err = removeBindingOwner(rpICCID2, "")
		telMu.Unlock()
		if err != nil {
			t.Fatalf("P3: a relay-pairs read-back failure failed the unbind: %v", err)
		}
		if _, ok := ownedBinding(rpICCID2, f.ref); ok {
			t.Fatal("P3: the unbind did not stand")
		}
	})
	t.Run("profile delete", func(t *testing.T) {
		f := rpSetup(t, "rp-rb-delete")
		rpPut(t, rpRecord(t, simTag(rpICCID1), f.ref))
		rpBadPublish()
		telMu.Lock()
		err := relayPairsOnProfileGone(f.ref)
		telMu.Unlock()
		if err == nil {
			t.Fatal("P3: a profile-delete deletion that did not read back was accepted")
		}
	})
	t.Run("relay-off", func(t *testing.T) {
		f := rpSetup(t, "rp-rb-off")
		for _, iccid := range []string{rpICCID1, rpICCID2} {
			if got := rpPair(t, f, iccid); got != "OK" {
				t.Fatalf("RELAY-PAIR = %q", got)
			}
		}
		rpBadPublish()
		if got := strings.TrimSpace(rpCall(t, f, "RELAY-OFF\n"+rpICCID1+"\n")); got != "ERR" {
			t.Fatalf("P3: RELAY-OFF whose deletion did not read back = %q, want ERR", got)
		}
	})
}

// P4: RELAY-OFF over a relay-pairs it cannot read answers ERR, never OK or OK UNCHANGED: it cannot show the record
// gone. Both vault states: the entry removed by this call, and no entry at all.
func TestRelayPairOffUnreadable(t *testing.T) {
	f := rpSetup(t, "rp-off-unreadable")
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("RELAY-PAIR = %q", got)
	}
	relayPairsPath = t.TempDir() // a directory: every read fails
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-OFF\n"+rpICCID1+"\n")); got != "ERR" {
		t.Errorf("P4: RELAY-OFF over an unreadable relay-pairs, vault entry removed = %q, want ERR", got)
	}
	if _, rs := rpVault(t, f); rs.entry(simTag(rpICCID1)) >= 0 {
		t.Fatal("test bug: the vault entry was not removed")
	}
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-OFF\n"+rpICCID1+"\n")); got != "ERR" {
		t.Errorf("P4: RELAY-OFF over an unreadable relay-pairs, no vault entry = %q, want ERR", got)
	}
}

// P4: the profile switch off removes the profile's side.
func TestRelayPairOffRemovesProfileSide(t *testing.T) {
	f := rpSetup(t, "rp-off")
	t1, t2 := simTag(rpICCID1), simTag(rpICCID2)
	for _, iccid := range []string{rpICCID1, rpICCID2} {
		if got := rpPair(t, f, iccid); got != "OK" {
			t.Fatalf("RELAY-PAIR = %q", got)
		}
	}
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-OFF\n"+rpICCID1+"\n")); got != "OK" {
		t.Fatalf("RELAY-OFF = %q, want OK", got)
	}
	v, rs := rpVault(t, f)
	if rs.entry(t1) >= 0 {
		t.Fatal("P4: RELAY-OFF kept the SIM's vault entry")
	}
	if rs.entry(t2) < 0 || v.Relay == "" {
		t.Fatal("P4: RELAY-OFF of one SIM dropped another SIM's entry")
	}
	if _, ok := rpFileRecord(t, t1, f.ref); ok {
		t.Fatal("P4: RELAY-OFF kept this phone's record")
	}
	if _, ok := rpFileRecord(t, t2, f.ref); !ok {
		t.Fatal("P4: RELAY-OFF of one SIM removed another SIM's record")
	}
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-OFF\n"+rpICCID2+"\n")); got != "OK" {
		t.Fatalf("RELAY-OFF = %q, want OK", got)
	}
	v, _ = rpVault(t, f)
	if v.Relay != "" {
		t.Fatal("P4: the last RELAY-OFF kept the relay field: the profile still holds a relay key")
	}
	if _, err := os.Stat(relayPairsPath); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("P4: relay-pairs is left with no pairing in it (%v)", err)
	}
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-OFF\n"+rpICCID2+"\n")); got != "OK UNCHANGED" {
		t.Fatalf("P4: a repeated RELAY-OFF = %q, want OK UNCHANGED", got)
	}
	// A record with no vault entry is still removed.
	rpPut(t, rpRecord(t, t1, f.ref))
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-OFF\n"+rpICCID1+"\n")); got != "OK" {
		t.Fatalf("P4: RELAY-OFF of an orphan record = %q, want OK", got)
	}
	if _, ok := rpFileRecord(t, t1, f.ref); ok {
		t.Fatal("P4: RELAY-OFF kept an orphan record")
	}
}

// P4: removing the last record syncs the directory after the removal, and a failed sync is never success
// (RF-003): without the sync a power loss can bring back the record and its unwrapped device private key.
func TestRelayPairLastRemovalSyncsDir(t *testing.T) {
	f := rpSetup(t, "rp-last-sync")
	t1 := simTag(rpICCID1)
	dir := filepath.Dir(relayPairsPath)
	synced := 0 // directory syncs seen while relay-pairs was already gone
	real := relayPairsDirSync
	relayPairsDirSync = func(d string) error {
		if _, err := os.Stat(relayPairsPath); d == dir && errors.Is(err, os.ErrNotExist) {
			synced++
		}
		return real(d)
	}
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("RELAY-PAIR = %q", got)
	}
	synced = 0
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-OFF\n"+rpICCID1+"\n")); got != "OK" {
		t.Fatalf("RELAY-OFF = %q, want OK", got)
	}
	if synced == 0 {
		t.Fatal("P4: RELAY-OFF removed the last record and did not sync the directory")
	}
	// Deletion with the binding: Unbind all of the SIM that holds the last record.
	useTempInbox(t)
	useTempIngest(t)
	rpPut(t, rpRecord(t, t1, f.ref))
	synced = 0
	cli, srv := net.Pipe()
	go io.ReadAll(cli)
	handleDeleteBinding(srv, rpICCID1, "")
	srv.Close()
	cli.Close()
	if _, ok := rpFileRecord(t, t1, f.ref); ok {
		t.Fatal("P2: Unbind all left the SIM's relay record")
	}
	if synced == 0 {
		t.Fatal("P4: Unbind all removed the last record and did not sync the directory")
	}
	// A directory sync that fails makes the removal an error, never OK.
	if err := setBindingOwner(-1, rpICCID1, rpLabel, "open", f.ref, rpPub(t)); err != nil {
		t.Fatal(err)
	}
	rpPut(t, rpRecord(t, t1, f.ref))
	relayPairsDirSync = func(string) error { return errors.New("injected directory sync failure") }
	telMu.Lock()
	err := dropRelayPairs("off", func(relayPair) bool { return true })
	telMu.Unlock()
	if err == nil {
		t.Fatal("P4: the last record's removal reported success although the directory sync failed")
	}
	relayPairsDirSync = real
}

// P5: the refusals.
func TestRelayPairRefusals(t *testing.T) {
	t.Run("another user's caller", func(t *testing.T) {
		f := rpSetup(t, "rp-deny")
		sessionPeerUID = func(net.Conn) int { return 11*100000 + 10123 }
		for _, req := range []string{"RELAY-PAIR\n" + rpICCID1 + "\n\n", "RELAY-OFF\n" + rpICCID1 + "\n", "RELAY-STATUS\n"} {
			if got := strings.TrimSpace(rpCall(t, f, req)); got != "DENIED" {
				t.Errorf("P5: %q from another user = %q, want DENIED", strings.SplitN(req, "\n", 2)[0], got)
			}
		}
		if _, err := os.Stat(relayPairsPath); err == nil {
			t.Fatal("P5: a denied caller wrote relay-pairs")
		}
	})
	t.Run("not owner", func(t *testing.T) {
		f := rpSetup(t, "rp-notowner")
		if err := setBindingOwner(-1, rpICCID3, rpLabel, "open", rpOtherRef, rpPub(t)); err != nil {
			t.Fatal(err)
		}
		for _, iccid := range []string{rpICCID3, "89440000000000000999"} {
			if got := rpPair(t, f, iccid); got != "ERR-NOTOWNER" {
				t.Errorf("P5: RELAY-PAIR of a SIM this profile does not own = %q, want ERR-NOTOWNER", got)
			}
		}
		if _, err := os.Stat(relayPairsPath); err == nil {
			t.Fatal("P5: ERR-NOTOWNER wrote relay-pairs")
		}
		if v, _ := rpVault(t, f); v.Relay != "" {
			t.Fatal("P5: ERR-NOTOWNER wrote the vault")
		}
	})
	t.Run("refused publish", func(t *testing.T) {
		f := rpSetup(t, "rp-refused")
		relayEditVault = func(base, name, pass string, se []byte, edit func(cur *vault, dk []byte) error) error {
			dk := make([]byte, 32)
			rand.Read(dk)
			if err := edit(&vault{}, dk); err != nil {
				return err
			}
			return errors.New("refused at publish")
		}
		if got := rpPair(t, f, rpICCID1); got != "ERR" {
			t.Fatalf("P5: RELAY-PAIR with a refused publish = %q, want ERR", got)
		}
		if _, ok := rpFileRecord(t, simTag(rpICCID1), f.ref); ok {
			t.Fatal("P5: a refused publish left the record")
		}
	})
	t.Run("bad endpoint", func(t *testing.T) {
		f := rpSetup(t, "rp-endpoint")
		for _, ep := range []string{"http://x.test/p", "https://a b", "https://a|b", "https://a\tb", "https://", "https://" + strings.Repeat("a", relayEndpointMax)} {
			if got := strings.TrimSpace(rpCall(t, f, "RELAY-PAIR\n"+rpICCID1+"\n"+ep+"\n")); got != "ERR" {
				t.Errorf("P5: endpoint %q = %q, want ERR", ep, got)
			}
		}
		if _, err := os.Stat(relayPairsPath); err == nil {
			t.Fatal("P5: a bad endpoint wrote relay-pairs")
		}
		if got := strings.TrimSpace(rpCall(t, f, "RELAY-PAIR\n"+rpICCID1+"\n\n")); got != "OK" {
			t.Fatalf("P5: an empty endpoint = %q, want OK", got)
		}
		if got := strings.TrimSpace(rpCall(t, f, "RELAY-PAIR\n"+rpICCID1+"\n")); got != "ERR" {
			t.Fatalf("P5: a cut request = %q, want ERR", got)
		}
	})
	t.Run("no session and not stored", func(t *testing.T) {
		f := rpSetup(t, "rp-nosession")
		markLocalSession(f.dest)
		if got := strings.TrimSpace(rpCall(t, f, "RELAY-STATUS\n")); got != "ERR-NOTSTORED" {
			t.Errorf("P5: a local session = %q, want ERR-NOTSTORED", got)
		}
		os.Remove(filepath.Join(f.dest, roamSessionFile))
		if got := strings.TrimSpace(rpCall(t, f, "RELAY-STATUS\n")); got != "ERR-NOSESSION" {
			t.Errorf("P5: no session = %q, want ERR-NOSESSION", got)
		}
	})
}

// P6: carryForward keeps Relay; no log line names the profile, its ref, the ICCID, the tag, the label or the URL.
func TestRelayPairCarryAndLogs(t *testing.T) {
	nv := &vault{}
	carryForward(&vault{Relay: "relay-sentinel"}, nv)
	if nv.Relay != "relay-sentinel" {
		t.Fatal("P6: carryForward dropped Relay: a recovery would lose the profile's relay key and switches")
	}
	f := rpSetup(t, "rp-logsentinel")
	out := captureStderr(t, func() {
		rpPair(t, f, rpICCID1)
		rpCall(t, f, "RELAY-STATUS\n")
		rpCall(t, f, "RELAY-OFF\n"+rpICCID1+"\n")
		rpCall(t, f, "RELAY-OFF\n"+rpICCID1+"\n")
		rpCall(t, f, "RELAY-PAIR\n"+rpICCID3+"\n"+rpEndpoint+"\n")
		os.WriteFile(relayPairsPath, []byte("v1\nbad\n"), 0o600)
		rpPair(t, f, rpICCID2)
		telMu.Lock()
		removeBindingOwnerEverywhere(f.ref)
		telMu.Unlock()
	})
	if !strings.Contains(out, "relay-pair") {
		t.Fatalf("test bug: no log captured: %q", out)
	}
	for _, s := range []string{f.name, f.ref, rpICCID1, rpICCID2, rpICCID3, simTag(rpICCID1), simTag(rpICCID2), rpLabel, rpEndpoint, "relay.example.test"} {
		if strings.Contains(out, s) {
			t.Errorf("P6: a log line holds %q:\n%s", s, out)
		}
	}
}

// ---- NWP-20261223-06: the profile's kept ring endpoint (vault Ep), RELAY-ENDPOINT / RELAY-ENDPOINT-GET, and an
// unchanged RELAY-PAIR that mints no key and writes nothing (docs/product-decisions.md 2026-12-01, answer 1). ----

// rpHead is the profile's head pointer and the vault it names: a publish changes the pointer.
func rpHead(t *testing.T, f *rpFix) (string, *vault) {
	t.Helper()
	h, v, ok := readVaultHead(f.base, f.name, f.pass)
	if !ok {
		t.Fatal("no vault head")
	}
	return h.val, v
}

// rpPairsBytes is relay-pairs as it is on disk.
func rpPairsBytes(t *testing.T) string {
	t.Helper()
	b, err := os.ReadFile(relayPairsPath)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// rpEditRelay edits the profile's relay field in the store, as a test stand-in for an older pairing.
func rpEditRelay(t *testing.T, f *rpFix, fn func(rs *relaySealed)) {
	t.Helper()
	err := relayEditVaultStore(f.base, f.name, f.pass, nil, func(cur *vault, dk []byte) error {
		rs, err := openRelay(cur, dk)
		if err != nil || rs == nil {
			return errors.New("test bug: no relay field to edit")
		}
		fn(rs)
		return sealRelay(cur, dk, rs)
	})
	if err != nil {
		t.Fatal(err)
	}
}

func rpEndpointGet(t *testing.T, f *rpFix) string {
	t.Helper()
	return strings.TrimSpace(rpCall(t, f, "RELAY-ENDPOINT-GET\n"))
}

// E1: RELAY-ENDPOINT keeps the endpoint in the vault's relay field, one publish; RELAY-ENDPOINT-GET reads it back
// without a publish; no log line names the endpoint.
func TestRelayEndpoint_StoresAndReads(t *testing.T) {
	f := rpSetup(t, "re-stores")
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("RELAY-PAIR = %q", got)
	}
	h0, v0 := rpHead(t, f)
	var got string
	out := captureStderr(t, func() {
		got = strings.TrimSpace(rpCall(t, f, "RELAY-ENDPOINT\n"+rpEndpoint2+"\n"))
	})
	if got != "OK" {
		t.Fatalf("E1: RELAY-ENDPOINT = %q, want OK", got)
	}
	h1, v1 := rpHead(t, f)
	if h1 == h0 || v1.Version != v0.Version+1 {
		t.Fatalf("E1: RELAY-ENDPOINT did not publish the head once (version %d -> %d)", v0.Version, v1.Version)
	}
	if _, rs := rpVault(t, f); rs == nil || rs.Ep != rpEndpoint2 {
		t.Fatal("E1: the vault's relay field does not keep the endpoint")
	}
	want := "OK " + base64.StdEncoding.EncodeToString([]byte(rpEndpoint2))
	out += captureStderr(t, func() {
		got = rpEndpointGet(t, f)
	})
	if got != want {
		t.Fatalf("E1: RELAY-ENDPOINT-GET = %q, want %q", got, want)
	}
	if h2, _ := rpHead(t, f); h2 != h1 {
		t.Fatal("E1: RELAY-ENDPOINT-GET published a head")
	}
	if !strings.Contains(out, "relay-endpoint") {
		t.Fatalf("test bug: no log captured: %q", out)
	}
	for _, s := range []string{f.name, f.ref, rpEndpoint2, "relay.example.test", base64.StdEncoding.EncodeToString([]byte(rpEndpoint2))} {
		if strings.Contains(out, s) {
			t.Errorf("E1: a log line holds %q:\n%s", s, out)
		}
	}
}

// E2: the endpoint the vault already keeps answers OK UNCHANGED and publishes nothing.
func TestRelayEndpoint_Unchanged(t *testing.T) {
	f := rpSetup(t, "re-unchanged")
	if got := rpPair(t, f, rpICCID1); got != "OK" { // pairing keeps rpEndpoint as Ep
		t.Fatalf("RELAY-PAIR = %q", got)
	}
	h0, v0 := rpHead(t, f)
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-ENDPOINT\n"+rpEndpoint+"\n")); got != "OK UNCHANGED" {
		t.Fatalf("E2: RELAY-ENDPOINT of the kept endpoint = %q, want OK UNCHANGED", got)
	}
	if h1, v1 := rpHead(t, f); h1 != h0 || string(serializeVault(v1)) != string(serializeVault(v0)) {
		t.Fatal("E2: RELAY-ENDPOINT of the kept endpoint published a head")
	}
}

// E3: a profile with no relay field (it never paired): OK UNCHANGED, no publish, no relay field, no keypair minted.
func TestRelayEndpoint_NoRelayField(t *testing.T) {
	f := rpSetup(t, "re-norelay")
	h0, v0 := rpHead(t, f)
	if v0.Relay != "" {
		t.Fatal("test bug: a fresh profile holds a relay field")
	}
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-ENDPOINT\n"+rpEndpoint+"\n")); got != "OK UNCHANGED" {
		t.Fatalf("E3: RELAY-ENDPOINT with no relay field = %q, want OK UNCHANGED", got)
	}
	h1, v1 := rpHead(t, f)
	if v1.Relay != "" {
		t.Fatal("E3: RELAY-ENDPOINT created a relay field")
	}
	if h1 != h0 || string(serializeVault(v1)) != string(serializeVault(v0)) {
		t.Fatal("E3: RELAY-ENDPOINT with no relay field published a head")
	}
	if got := rpEndpointGet(t, f); got != "OK -" {
		t.Fatalf("E3: RELAY-ENDPOINT-GET with no relay field = %q, want OK -", got)
	}
}

// E4: the refusals. The flag off answers ERR-OFF and writes nothing; an empty, a non-https or a cut endpoint is ERR;
// the session refusals are relaySession's; a vault that does not open is ERR on the read.
func TestRelayEndpoint_Refusals(t *testing.T) {
	t.Run("flag off", func(t *testing.T) {
		f := rpSetup(t, "re-off")
		if got := rpPair(t, f, rpICCID1); got != "OK" {
			t.Fatalf("RELAY-PAIR = %q", got)
		}
		h0, _ := rpHead(t, f)
		t.Setenv("NOWHERE_CALL_RELAY", "0")
		if got := strings.TrimSpace(rpCall(t, f, "RELAY-ENDPOINT\n"+rpEndpoint2+"\n")); got != "ERR-OFF" {
			t.Errorf("E4: RELAY-ENDPOINT with the flag off = %q, want ERR-OFF", got)
		}
		if got := rpEndpointGet(t, f); got != "ERR-OFF" {
			t.Errorf("E4: RELAY-ENDPOINT-GET with the flag off = %q, want ERR-OFF", got)
		}
		os.Remove(filepath.Join(f.dest, roamSessionFile))
		if got := rpEndpointGet(t, f); got != "ERR-OFF" {
			t.Errorf("E4: RELAY-ENDPOINT-GET with the flag off and no session = %q, want ERR-OFF", got)
		}
		if h1, _ := rpHead(t, f); h1 != h0 {
			t.Error("E4: RELAY-ENDPOINT with the flag off published a head")
		}
		if _, rs := rpVault(t, f); rs == nil || rs.Ep != rpEndpoint {
			t.Error("E4: RELAY-ENDPOINT with the flag off changed the kept endpoint")
		}
	})
	t.Run("bad endpoint", func(t *testing.T) {
		f := rpSetup(t, "re-badep")
		if got := rpPair(t, f, rpICCID1); got != "OK" {
			t.Fatalf("RELAY-PAIR = %q", got)
		}
		h0, _ := rpHead(t, f)
		for _, req := range []string{"RELAY-ENDPOINT\n\n", "RELAY-ENDPOINT\nhttp://relay.example.test/p\n", "RELAY-ENDPOINT\nhttps://a|b\n", "RELAY-ENDPOINT\n" + rpEndpoint2} {
			if got := strings.TrimSpace(rpCall(t, f, req)); got != "ERR" {
				t.Errorf("E4: %q = %q, want ERR", req, got)
			}
		}
		if h1, _ := rpHead(t, f); h1 != h0 {
			t.Error("E4: a refused RELAY-ENDPOINT published a head")
		}
	})
	t.Run("session", func(t *testing.T) {
		f := rpSetup(t, "re-session")
		sessionPeerUID = func(net.Conn) int { return 11*100000 + 10123 }
		for _, req := range []string{"RELAY-ENDPOINT\n" + rpEndpoint + "\n", "RELAY-ENDPOINT-GET\n"} {
			if got := strings.TrimSpace(rpCall(t, f, req)); got != "DENIED" {
				t.Errorf("E4: %q from another user = %q, want DENIED", req, got)
			}
		}
		sessionPeerUID = func(net.Conn) int { return 10*100000 + 10123 }
		markLocalSession(f.dest)
		for _, req := range []string{"RELAY-ENDPOINT\n" + rpEndpoint + "\n", "RELAY-ENDPOINT-GET\n"} {
			if got := strings.TrimSpace(rpCall(t, f, req)); got != "ERR-NOTSTORED" {
				t.Errorf("E4: %q in a local session = %q, want ERR-NOTSTORED", req, got)
			}
		}
		os.Remove(filepath.Join(f.dest, roamSessionFile))
		for _, req := range []string{"RELAY-ENDPOINT\n" + rpEndpoint + "\n", "RELAY-ENDPOINT-GET\n"} {
			if got := strings.TrimSpace(rpCall(t, f, req)); got != "ERR-NOSESSION" {
				t.Errorf("E4: %q with no session = %q, want ERR-NOSESSION", req, got)
			}
		}
	})
	t.Run("vault read fails", func(t *testing.T) {
		f := rpSetup(t, "re-readfail")
		old := relayReadVault
		t.Cleanup(func() { relayReadVault = old })
		relayReadVault = func(string, string, string, []byte) (*relaySealed, error) { return nil, errRelayVault }
		if got := rpEndpointGet(t, f); got != "ERR" {
			t.Errorf("E4: RELAY-ENDPOINT-GET over a vault that does not open = %q, want ERR", got)
		}
	})
}

// E5: a relay field sealed before Ep existed opens with Ep "" and RELAY-ENDPOINT-GET answers OK -.
func TestRelayEndpoint_OldVault(t *testing.T) {
	pub, priv, err := newTelephonyKeypair()
	if err != nil {
		t.Fatal(err)
	}
	dk := make([]byte, 32)
	rand.Read(dk)
	dpub, _, _ := newRelayDeviceKey()
	old := `{"v":1,"priv":"` + base64.StdEncoding.EncodeToString(priv) + `","pub":"` + pub + `","sims":[{"tag":"` +
		simTag(rpICCID1) + `","label":"x","dev":"` + dpub + `"}]}`
	rs, err := openRelay(&vault{Relay: wrap(dk, []byte(old))}, dk)
	if err != nil || rs == nil {
		t.Fatalf("E5: a relay field sealed without ep does not open: %v", err)
	}
	if rs.Ep != "" || rs.entry(simTag(rpICCID1)) < 0 {
		t.Fatalf("E5: a relay field sealed without ep opens as %+v", rs)
	}
	// Re-sealed without an endpoint, it stays byte-identical in its plaintext: no "ep" key appears.
	var v vault
	if err := sealRelay(&v, dk, rs); err != nil {
		t.Fatal(err)
	}
	if pt, ok := unwrap(dk, v.Relay); !ok || string(pt) != old {
		t.Fatalf("E5: an old relay field re-sealed with no endpoint changed: %q", pt)
	}
	// Through the verb: a profile whose field holds no ep answers OK -.
	f := rpSetup(t, "re-oldvault")
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-PAIR\n"+rpICCID1+"\n\n")); got != "OK" {
		t.Fatalf("RELAY-PAIR = %q", got)
	}
	if got := rpEndpointGet(t, f); got != "OK -" {
		t.Fatalf("E5: RELAY-ENDPOINT-GET of a field with no endpoint = %q, want OK -", got)
	}
}

// E6: the same pairing again is OK UNCHANGED: no device key minted, relay-pairs and the head byte-identical. An
// unrelated untrusted line in relay-pairs stays: any record write would drop it. Each part of the test that makes a
// pairing unchanged, when it does not hold, makes the next RELAY-PAIR a real re-pair.
func TestRelayPair_UnchangedNoMint(t *testing.T) {
	f := rpSetup(t, "re-pair-unchanged")
	tag := simTag(rpICCID1)
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("RELAY-PAIR = %q", got)
	}
	rec0, _ := rpFileRecord(t, tag, f.ref)
	fh, err := os.OpenFile(relayPairsPath, os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	fh.WriteString("rp-untrusted-line\n")
	fh.Close()
	pairs0 := rpPairsBytes(t)
	h0, v0 := rpHead(t, f)
	if got := rpPair(t, f, rpICCID1); got != "OK UNCHANGED" {
		t.Fatalf("E6: an unchanged RELAY-PAIR = %q, want OK UNCHANGED", got)
	}
	if rpPairsBytes(t) != pairs0 {
		t.Fatal("E6: an unchanged RELAY-PAIR rewrote relay-pairs")
	}
	if h1, v1 := rpHead(t, f); h1 != h0 || string(serializeVault(v1)) != string(serializeVault(v0)) {
		t.Fatal("E6: an unchanged RELAY-PAIR published a head")
	}
	if rec, _ := rpFileRecord(t, tag, f.ref); rec != rec0 {
		t.Fatal("E6: an unchanged RELAY-PAIR minted a new device key")
	}
	// The vault's entry names another device key: not unchanged, a real re-pair.
	other, _, _ := newRelayDeviceKey()
	rpEditRelay(t, f, func(rs *relaySealed) { rs.Sims[rs.entry(tag)].Dev = other })
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("E6: RELAY-PAIR with the vault naming another device key = %q, want OK", got)
	}
	rec1, _ := rpFileRecord(t, tag, f.ref)
	if _, rs := rpVault(t, f); rec1.DevPub == rec0.DevPub || rs.Sims[rs.entry(tag)].Dev != rec1.DevPub {
		t.Fatal("E6: RELAY-PAIR with the vault naming another device key did not re-pair")
	}
	// The record holds another relay public key: a real re-pair.
	bad := rec1
	bad.RelayPub = rpPub(t)
	rpPut(t, bad)
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("E6: RELAY-PAIR with a record of another relay key = %q, want OK", got)
	}
	rec2, _ := rpFileRecord(t, tag, f.ref)
	if _, rs := rpVault(t, f); rec2.RelayPub != rs.Pub || rec2.DevPub == rec1.DevPub {
		t.Fatal("E6: RELAY-PAIR with a record of another relay key did not re-pair")
	}
	// The vault holds no entry for the SIM (another SIM keeps the field): a real re-pair.
	if got := rpPair(t, f, rpICCID2); got != "OK" {
		t.Fatalf("RELAY-PAIR = %q", got)
	}
	rpEditRelay(t, f, func(rs *relaySealed) {
		i := rs.entry(tag)
		rs.Sims = append(rs.Sims[:i], rs.Sims[i+1:]...)
	})
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("E6: RELAY-PAIR with no vault entry for the SIM = %q, want OK", got)
	}
	if _, rs := rpVault(t, f); rs.entry(tag) < 0 {
		t.Fatal("E6: RELAY-PAIR with no vault entry for the SIM did not re-pair")
	}
	// The vault keeps another endpoint: a real re-pair that keeps this one.
	rpEditRelay(t, f, func(rs *relaySealed) { rs.Ep = rpEndpoint2 })
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("E6: RELAY-PAIR with the vault keeping another endpoint = %q, want OK", got)
	}
	if _, rs := rpVault(t, f); rs.Ep != rpEndpoint {
		t.Fatal("E6: RELAY-PAIR with the vault keeping another endpoint did not keep this one")
	}
	if got := rpPair(t, f, rpICCID1); got != "OK UNCHANGED" {
		t.Fatalf("E6: RELAY-PAIR after the re-pairs = %q, want OK UNCHANGED", got)
	}
}

// E7: a different endpoint re-pairs: a new device key, and the record and the vault's Ep hold the new endpoint.
func TestRelayPair_ChangedEndpointRepairs(t *testing.T) {
	f := rpSetup(t, "re-pair-changed")
	tag := simTag(rpICCID1)
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("RELAY-PAIR = %q", got)
	}
	rec0, _ := rpFileRecord(t, tag, f.ref)
	if _, rs := rpVault(t, f); rs.Ep != rpEndpoint {
		t.Fatalf("E7: RELAY-PAIR did not keep its endpoint in the vault: %q", rs.Ep)
	}
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-PAIR\n"+rpICCID1+"\n"+rpEndpoint2+"\n")); got != "OK" {
		t.Fatalf("E7: RELAY-PAIR with a rotated endpoint = %q, want OK", got)
	}
	rec1, _ := rpFileRecord(t, tag, f.ref)
	if rec1.DevPub == rec0.DevPub || rec1.Endpoint != rpEndpoint2 {
		t.Fatal("E7: RELAY-PAIR with a rotated endpoint did not re-pair with it")
	}
	if _, rs := rpVault(t, f); rs.Ep != rpEndpoint2 || rs.Sims[rs.entry(tag)].Dev != rec1.DevPub {
		t.Fatalf("E7: RELAY-PAIR with a rotated endpoint left the vault's Ep %q", rs.Ep)
	}
	want := "OK " + base64.StdEncoding.EncodeToString([]byte(rpEndpoint2))
	if got := rpEndpointGet(t, f); got != want {
		t.Fatalf("E7: RELAY-ENDPOINT-GET = %q, want %q", got, want)
	}
}

// E8: an empty endpoint never clears the kept one, through RELAY-PAIR.
func TestRelayPair_EmptyKeepsEp(t *testing.T) {
	f := rpSetup(t, "re-pair-emptyep")
	if got := rpPair(t, f, rpICCID1); got != "OK" {
		t.Fatalf("RELAY-PAIR = %q", got)
	}
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-PAIR\n"+rpICCID2+"\n\n")); got != "OK" {
		t.Fatalf("RELAY-PAIR with an empty endpoint = %q, want OK", got)
	}
	if _, rs := rpVault(t, f); rs.Ep != rpEndpoint {
		t.Fatalf("E8: an empty endpoint cleared the kept endpoint: %q", rs.Ep)
	}
	if got := strings.TrimSpace(rpCall(t, f, "RELAY-PAIR\n"+rpICCID2+"\n\n")); got != "OK UNCHANGED" {
		t.Fatalf("E8: the same empty-endpoint pairing again = %q, want OK UNCHANGED", got)
	}
}

// E9: handleLogin dispatches both verbs (the flag off answers ERR-OFF there, never the legacy login), and neither
// runs free of sessionMu.
func TestRelayEndpoint_Dispatch(t *testing.T) {
	for _, v := range []string{"RELAY-ENDPOINT", "RELAY-ENDPOINT-GET"} {
		if concurrentSafeCmd(v) {
			t.Errorf("E9: %s is concurrent-safe: a vault round trip would run beside a seal", v)
		}
	}
	t.Setenv("NOWHERE_CALL_RELAY", "0")
	dest := dsSetup(t, "re-dispatch", "10", 10*100000+10123)
	if got := dsVerb(t, dest, "RELAY-ENDPOINT", rpEndpoint); got != "ERR-OFF\n" {
		t.Errorf("E9: RELAY-ENDPOINT through handleLogin = %q, want ERR-OFF", got)
	}
	if got := dsVerb(t, dest, "RELAY-ENDPOINT-GET", ""); got != "ERR-OFF\n" {
		t.Errorf("E9: RELAY-ENDPOINT-GET through handleLogin = %q, want ERR-OFF", got)
	}
}
