package main

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// #58 P1: the vault History field must (a) stay invisible to pre-#58 heads so their signatures still verify
// (omitempty), (b) be covered by the signature when present, and (c) be tamper-evident.
func TestVaultHistorySignatureCompat(t *testing.T) {
	dk := bytes.Repeat([]byte{7}, 32)
	slots := []keyslot{{Kind: "pass", Wrapped: "x"}}

	// pre-#58 head: no History -> signs + verifies, and "history" must be OMITTED from the serialized bytes
	// (so a head signed before #58 is byte-identical and its signature still verifies).
	v := &vault{V: 1, Slots: slots, Manifest: "m0", Version: 1}
	signVault(v, dk)
	if !verifyVault(v, dk) {
		t.Fatal("a head with no History must verify")
	}
	if bytes.Contains(serializeVault(&vault{V: 1, Slots: slots, Manifest: "m0", Version: 1}), []byte("history")) {
		t.Fatal("empty History must be omitted from the serialized header")
	}

	// history-bearing head: signs + verifies, and History IS part of the signed bytes
	v.History = []headSnap{{Version: 1, Manifest: "m0", Time: 100}}
	signVault(v, dk)
	if !verifyVault(v, dk) {
		t.Fatal("a History-bearing head must verify")
	}
	if !bytes.Contains(serializeVault(v), []byte("history")) {
		t.Fatal("non-empty History must be present in the signed header")
	}

	// tamper: altering a retained snapshot must break the signature (rollback targets are protected)
	v.History[0].Manifest = "evil"
	if verifyVault(v, dk) {
		t.Fatal("altering a History entry must invalidate the signature")
	}
}

// pushSnapshot records the OUTGOING head only when the data actually changed, tagged with its kind.
func TestPushSnapshotRecordsOnChange(t *testing.T) {
	v := &vault{Manifest: ""}
	pushSnapshot(v, "m1", "") // empty prior head -> nothing to snapshot
	if len(v.History) != 0 {
		t.Fatalf("an empty prior head must not snapshot: got %d", len(v.History))
	}
	v.Version, v.Manifest = 1, "m1"
	pushSnapshot(v, "m1", "") // no-change re-seal -> nothing
	if len(v.History) != 0 {
		t.Fatalf("a no-change re-seal must not snapshot: got %d", len(v.History))
	}
	pushSnapshot(v, "m2", "manual") // real change -> records the outgoing head m1 with its kind
	if len(v.History) != 1 || v.History[0].Manifest != "m1" || v.History[0].Kind != "manual" {
		t.Fatalf("a real change must snapshot the outgoing head m1/manual: got %+v", v.History)
	}
}

// #58 two-class retention: MANUAL saves are pinned (newest snapManualMax), AUTOMATIC saves are time-spaced
// (recent + hourly + daily, a slot reserved per tier, capped), merged newest-first by version.
func TestPruneSnapshotsTwoClass(t *testing.T) {
	t.Setenv("NOWHERE_SNAP_MANUAL", "2")      // keep the newest 2 manual (pinned)
	t.Setenv("NOWHERE_SNAP_AUTO", "3")        // up to 3 auto
	t.Setenv("NOWHERE_SNAP_AUTO_RECENT", "1") // 1 recent auto, then 1 hourly, then daily
	t.Setenv("NOWHERE_SNAP_AUTO_HOURLY", "1") // 1 hourly auto: the OLDEST inside the hourly window
	t.Setenv("NOWHERE_SNAP_AUTO_HOURS", "6")
	t.Setenv("NOWHERE_SNAP_AUTO_DAYS", "10")
	const hour, day = int64(3600), int64(86400)
	now := int64(1000) * day

	hist := []headSnap{ // newest-first by Version
		{Version: 30, Time: now - 60, Kind: ""},          // auto, ~now      -> recent auto (kept)
		{Version: 29, Time: now - 2*hour, Kind: ""},      // auto, 2h ago    -> DROPPED (hourly keeps the OLDEST in 6h)
		{Version: 28, Time: now - 3*hour, Kind: ""},      // auto, 3h ago    -> DROPPED (hourly keeps the OLDEST in 6h)
		{Version: 27, Time: now - 4*hour, Kind: ""},      // auto, 4h ago    -> hourly (kept; daily slot empty: no auto > 6h)
		{Version: 26, Time: now - 1*day, Kind: "manual"}, // manual          -> pinned (kept)
		{Version: 25, Time: now - 2*day, Kind: "manual"}, // manual          -> pinned (kept -> manual cap 2 hit)
		{Version: 24, Time: now - 3*day, Kind: "manual"}, // manual          -> DROPPED (manual cap)
	}
	got := pruneSnapshots(hist, now)

	var keep []uint64
	for _, s := range got {
		keep = append(keep, s.Version)
	}
	want := []uint64{30, 27, 26, 25} // 2 auto + 2 manual, merged newest-first
	if fmt.Sprint(keep) != fmt.Sprint(want) {
		t.Fatalf("two-class retention wrong:\n got  %v\n want %v", keep, want)
	}
	// a burst of AUTO churn must never evict a pinned MANUAL save
	churn := []headSnap{}
	for i := 0; i < 50; i++ {
		churn = append([]headSnap{{Version: uint64(100 + i), Time: now + int64(i), Kind: ""}}, churn...)
	}
	churn = append(churn, headSnap{Version: 5, Time: now - 4*day, Kind: "manual"})
	out := pruneSnapshots(churn, now)
	found := false
	for _, s := range out {
		if s.Version == 5 && s.Kind == "manual" {
			found = true
		}
	}
	if !found {
		t.Fatal("a pinned manual save must survive a burst of automatic churn")
	}
}

// rollbackHead repoints the head to a retained snapshot as a FORWARD write, and restoring it yields the
// earlier data -- the end-to-end #58 recovery path.
func TestRollbackHeadRestoresEarlierData(t *testing.T) {
	t.Setenv("NOWHERE_SNAP_AUTO_RECENT", "5") // keep all the (auto) test seals so v1 is retained
	base := newHTTPStore(t)
	name, pass := "snap", "correct horse battery staple"
	createVault(base, name, pass)

	src := t.TempDir()
	write := func(s string) {
		if err := os.WriteFile(filepath.Join(src, "note.txt"), []byte(s), 0644); err != nil {
			t.Fatal(err)
		}
	}

	write("VERSION ONE")
	pushProfile(base, name, pass, src) // -> head carrying manifest M1
	v1, _ := parseVault(getBlob(base, getRef(base, headKey(base, name, pass))))
	m1, ver1 := v1.Manifest, v1.Version

	write("VERSION TWO IS DIFFERENT")
	pushProfile(base, name, pass, src) // -> head carrying manifest M2; M1 retained in History
	v2, _ := parseVault(getBlob(base, getRef(base, headKey(base, name, pass))))
	if v2.Manifest == m1 {
		t.Fatal("v2 manifest must differ from v1")
	}
	retained := false
	for _, s := range v2.History {
		if s.Manifest == m1 && s.Version == ver1 {
			retained = true
		}
	}
	if !retained {
		t.Fatalf("v1 (v%d) must be retained in History, got %+v", ver1, v2.History)
	}

	// roll back to v1's snapshot -> a FORWARD write (version bumps, not regresses)
	nv, err := rollbackHead(base, name, pass, ver1, nil)
	if err != nil {
		t.Fatal(err)
	}
	if nv != v2.Version+1 {
		t.Fatalf("rollback must be a forward write: got v%d, want v%d", nv, v2.Version+1)
	}
	v3, _ := parseVault(getBlob(base, getRef(base, headKey(base, name, pass))))
	if v3.Manifest != m1 {
		t.Fatalf("rolled-back head must carry v1's manifest %s, got %s", short(m1), short(v3.Manifest))
	}

	// and restoring the rolled-back head yields v1's data
	_, dst := restoreManifest(t, base, name, pass)
	got, err := os.ReadFile(filepath.Join(dst, "note.txt"))
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != "VERSION ONE" {
		t.Fatalf("restore after rollback must yield v1 data, got %q", got)
	}
}

// NWP-20270108-08: the list of earlier versions opens and verifies the vault before it reads the history.
// test-delete-release.sh re-runs the TestSnapshotList* tests against broken copies of main.go.

// snapListReply is the whole GET-SNAPSHOTS reply for dest's session, and what the handler printed on stderr.
func snapListReply(t *testing.T, dest, base string) (reply, printed string) {
	t.Helper()
	printed = snapRelStderr(t, func() {
		server, client := net.Pipe()
		defer client.Close()
		go func() { handleGetSnapshots(server, dest, base); server.Close() }()
		client.SetDeadline(time.Now().Add(30 * time.Second))
		b, err := io.ReadAll(client)
		if err != nil {
			t.Errorf("reading the reply: %v", err)
		}
		reply = string(b)
	})
	return reply, printed
}

// snapListStore publishes v as the profile's head exactly as it is: it does not sign.
func snapListStore(base, name, pass string, v *vault) {
	putRef(base, headKey(base, name, pass), postBlob(base, serializeVault(v)))
}

// snapListVault is the profile's stored vault, parsed.
func snapListVault(t *testing.T, base, name, pass string) *vault {
	t.Helper()
	_, v, ok := readVaultHead(base, name, pass)
	if !ok || v == nil {
		t.Fatal("setup: the profile has no vault head")
	}
	return v
}

// snapListLines is the reply that lists h, built from the documented grammar.
func snapListLines(h []headSnap) string {
	var b strings.Builder
	for _, s := range h {
		kind := s.Kind
		if kind == "" {
			kind = "auto"
		}
		fmt.Fprintf(&b, "SNAP %d %d %s\n", s.Version, s.Time, kind)
	}
	return b.String() + "END\n"
}

// snapListWantERR stores the altered v without signing it again and wants ERR alone, with one line that names no profile.
func snapListWantERR(t *testing.T, label, dest, base, name, pass string, v *vault) {
	t.Helper()
	snapListStore(base, name, pass, v)
	got, printed := snapListReply(t, dest, base)
	if got != "ERR\n" {
		t.Errorf("%s: answered %q, want ERR", label, got)
	}
	if strings.Count(printed, "\n") != 1 || !strings.Contains(printed, "does not verify") {
		t.Errorf("%s: printed %q, want one line that gives the reason", label, printed)
	}
	if strings.Contains(printed, name) || strings.Contains(printed, pass) {
		t.Errorf("%s: the line names the profile: %q", label, printed)
	}
}

func TestSnapshotListAltered(t *testing.T) {
	t.Setenv("NOWHERE_SE_SECRET", "")
	t.Setenv("NOWHERE_FIDO2_HMAC", "")
	base := newHTTPStore(t)
	const name, pass = "snaplist-altered", "an altered list is no list"
	snapDelSeals(t, base, name, pass, 4)
	dest := sessionFor(t, name, pass)
	v := snapListVault(t, base, name, pass)
	if v.Sig == "" || len(v.History) < 3 {
		t.Fatalf("setup: signed %v with %d versions, want a signed vault with 3", v.Sig != "", len(v.History))
	}
	if got, _ := snapListReply(t, dest, base); got != snapListLines(v.History) {
		t.Errorf("unaltered head answered %q, want %q", got, snapListLines(v.History))
	}
	whole := v.History
	v.History = append([]headSnap{}, whole...)
	v.History[1].Time++
	snapListWantERR(t, "a changed entry", dest, base, name, pass, v)
	v.History = whole[1:]
	snapListWantERR(t, "a removed entry", dest, base, name, pass, v)
	v.History = nil
	snapListWantERR(t, "an emptied history", dest, base, name, pass, v)
}

// The vault of a tied profile opens only with the session's own secret, and that of a profile whose one login slot is
// a security key only with the key's cached response. Without them the list would come back unverified.
func TestSnapshotListTied(t *testing.T) {
	t.Setenv("NOWHERE_SE_SECRET", "")
	t.Setenv("NOWHERE_FIDO2_HMAC", "")
	base := newHTTPStore(t)
	secret := bytes.Repeat([]byte{0x5a}, 32)

	const name, pass = "snaplist-tied", "tied to one phone"
	snapDelSeals(t, base, name, pass, 3)
	if err := enrollSE(base, name, pass, secret); err != nil {
		t.Fatal(err)
	}
	dest := t.TempDir()
	if err := markRoamSession(dest, name, pass, "12", hex.EncodeToString(secret)); err != nil {
		t.Fatal(err)
	}
	v := snapListVault(t, base, name, pass)
	if openVaultDKSE(v, name, pass, nil) != nil {
		t.Fatal("setup: the tied vault opens without its secret")
	}
	if got, _ := snapListReply(t, dest, base); got != snapListLines(v.History) {
		t.Errorf("tied, unaltered: answered %q, want %q", got, snapListLines(v.History))
	}
	v.History = v.History[1:]
	snapListWantERR(t, "tied, altered", dest, base, name, pass, v)

	const kname, kpass = "snaplist-key", "only a security key"
	snapDelSeals(t, base, kname, kpass, 3)
	kv, dk := snapDelHead(t, base, kname, kpass)
	hmacOut := bytes.Repeat([]byte{0x3c}, fido2HMACLen)
	kv.Slots = []keyslot{{Kind: "fido2", Wrapped: wrap(kekFido2(deriveKey(kname, kpass), hmacOut), dk)}}
	signVault(kv, dk)
	snapListStore(base, kname, kpass, kv)
	kdest := sessionFor(t, kname, kpass)
	if err := os.WriteFile(filepath.Join(kdest, ".fido2hmac"), []byte(hex.EncodeToString(hmacOut)), 0o600); err != nil {
		t.Fatal(err)
	}
	if got, _ := snapListReply(t, kdest, base); got != snapListLines(kv.History) {
		t.Errorf("security key, unaltered: answered %q, want %q", got, snapListLines(kv.History))
	}
	kv.History = kv.History[1:]
	snapListWantERR(t, "security key, altered", kdest, base, kname, kpass, kv)
}

// What the list answered before it verified anything, for every head that has no bad signature to find.
func TestSnapshotListAsToday(t *testing.T) {
	t.Setenv("NOWHERE_SE_SECRET", "")
	t.Setenv("NOWHERE_FIDO2_HMAC", "")
	base := newHTTPStore(t)
	const pass = "the same answer as before"
	want := func(label, name, reply string) {
		t.Helper()
		if got, printed := snapListReply(t, sessionFor(t, name, pass), base); got != reply || printed != "" {
			t.Errorf("%s: answered %q and printed %q, want %q and nothing", label, got, printed, reply)
		}
	}
	want("no head", "snaplist-nohead", "EMPTY\n")

	const legacy = "snaplist-legacy"
	putRef(base, headKey(base, legacy, pass), postBlob(base, []byte("not a vault")))
	want("a head that is no vault", legacy, "EMPTY\n")

	const once = "snaplist-once"
	createVault(base, once, pass) // the first save: createVault publishes version 1
	want("saved once", once, "EMPTY\n")

	const old = "snaplist-unsigned"
	snapDelSeals(t, base, old, pass, 3)
	v := snapListVault(t, base, old, pass)
	v.Sig = ""
	snapListStore(base, old, pass, v)
	want("an unsigned old vault", old, snapListLines(v.History))

	const shut = "snaplist-shut"
	snapDelSeals(t, base, shut, pass, 3)
	v, dk := snapDelHead(t, base, shut, pass)
	v.Slots = []keyslot{{Kind: "se", Wrapped: wrap(kekSE(shut, pass, bytes.Repeat([]byte{9}, 32)), dk)}}
	signVault(v, dk)
	snapListStore(base, shut, pass, v)
	want("a clear vault no slot opens", shut, snapListLines(v.History))
}
