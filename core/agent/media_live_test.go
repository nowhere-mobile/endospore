package main

import (
	"bytes"
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"testing"
	"time"
)

// NWP-20261223-08: another handset's live session keeps the #media head it restored (media_live.go). Two handsets
// share one store and one profile; each has its OWN NOWHERE_STATE and blob cache (mediaLiveUse switches between them,
// as twowriter_test.go does). Every test uses its OWN profile name. test-seal-prune-media.sh runs the vault cases and
// test-seal-prune-release.sh the bare-shaped ones, each with mutants G1-G7 of media_live.go and seal_prune_release.go.

// mediaLiveUse makes dir the running handset's state and blob cache, with this process's caches dropped.
func mediaLiveUse(t *testing.T, dir string) {
	t.Helper()
	t.Setenv("NOWHERE_STATE", dir)
	t.Setenv("NOWHERE_BLOBCACHE", dir)
	blobCache = nil
	capReadCache = map[string]capEntry{}
}

// L1: the transition table.
func TestMediaLiveNext(t *testing.T) {
	const today = 20000
	h := func(c byte) string { return strings.Repeat(string(c), 64) }
	s := func(c byte) string { return strings.Repeat(string(c), 16) }
	a := mediaLive{H: h('a'), S: s('1'), D: today - 3}
	b := mediaLive{H: h('b'), S: s('2'), D: today}
	own := mediaLive{H: h('c'), S: s('5'), D: today}
	cases := []struct {
		what            string
		old             []mediaLive
		own             mediaLive
		signal, signOut bool
		want            []mediaLive
	}{
		{"carry, no signal, no entry: nothing added", []mediaLive{a, b}, own, false, false, []mediaLive{a, b}},
		{"nothing at all is nil", nil, own, false, false, nil},
		{"signal adds own", []mediaLive{a}, own, true, false, []mediaLive{a, own}},
		{"kept at 7 days", []mediaLive{{H: h('a'), S: s('1'), D: today - 7}}, own, false, false, []mediaLive{{H: h('a'), S: s('1'), D: today - 7}}},
		{"dropped at 8 days", []mediaLive{{H: h('a'), S: s('1'), D: today - 8}, b}, own, false, false, []mediaLive{b}},
		{"own kept the same day", []mediaLive{{H: h('c'), S: s('5'), D: today}}, own, false, false, []mediaLive{own}},
		{"own a later day kept, not today", []mediaLive{{H: h('c'), S: s('5'), D: today + 2}}, own, false, false, []mediaLive{{H: h('c'), S: s('5'), D: today + 2}}},
		{"own refreshed when a day old", []mediaLive{{H: h('c'), S: s('5'), D: today - 1}}, own, false, false, []mediaLive{own}},
		{"own expired is refreshed", []mediaLive{{H: h('c'), S: s('5'), D: today - 9}}, own, false, false, []mediaLive{own}},
		{"signOut drops own, keeps others", []mediaLive{b, {H: h('c'), S: s('5'), D: today}, a}, own, true, true, []mediaLive{a, b}},
		{"signOut with no entry adds nothing", []mediaLive{a}, own, true, true, []mediaLive{a}},
		{"sorted by S", []mediaLive{b, a}, own, false, false, []mediaLive{a, b}},
		{"a malformed entry is not carried", []mediaLive{{H: "x", S: s('3'), D: today}, {H: h('d'), S: "zz", D: today}, a}, own, false, false, []mediaLive{a}},
		{"no tag: own adds nothing, others carried", []mediaLive{a}, mediaLive{H: h('c')}, true, false, []mediaLive{a}},
	}
	for _, c := range cases {
		old := append([]mediaLive(nil), c.old...)
		got := mediaLiveNext(c.old, c.own, c.signal, c.signOut, today)
		if !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: got %+v, want %+v", c.what, got, c.want)
		}
		if !reflect.DeepEqual(old, c.old) {
			t.Errorf("%s: old was changed", c.what)
		}
	}
}

// The session tag: made once, 0600, stable, one per ref, nothing left behind; a bad file is an error and stays.
func TestMediaLiveTag(t *testing.T) {
	t.Setenv("NOWHERE_STATE", "")
	if _, err := mediaLiveTag("aa"); err == nil {
		t.Error("a tag with no state dir")
	}
	dir := t.TempDir()
	t.Setenv("NOWHERE_STATE", dir)
	if _, err := mediaLiveTag("aa"); err == nil {
		t.Error("a tag with no restore-receipts dir (no login roster)")
	}
	writeLoginRoster("aa", strings.Repeat("ab", 32))
	s1, err := mediaLiveTag("aa")
	if err != nil || len(s1) != 16 || !isLowerHex(s1) {
		t.Fatalf("tag %q, %v", s1, err)
	}
	s2, _ := mediaLiveTag("aa")
	if s2 != s1 || mediaLiveTagRead("aa") != s1 {
		t.Errorf("the tag is not stable: %q then %q", s1, s2)
	}
	fi, err := os.Stat(mediaLiveTagFile("aa"))
	if err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("tag file mode %v, %v", fi, err)
	}
	if filepath.Dir(mediaLiveTagFile("aa")) != filepath.Dir(loginRosterFile("aa")) {
		t.Error("the tag is not beside the login roster")
	}
	writeLoginRoster("bb", strings.Repeat("ab", 32))
	if o, _ := mediaLiveTag("bb"); o == s1 || o == "" {
		t.Errorf("a second ref got tag %q", o)
	}
	if err := os.WriteFile(mediaLiveTagFile("aa"), []byte("not a tag\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if s, err := mediaLiveTag("aa"); err == nil || s != "" {
		t.Errorf("a bad tag file read as %q", s)
	}
	if b, _ := os.ReadFile(mediaLiveTagFile("aa")); string(b) != "not a tag\n" {
		t.Error("a bad tag file was replaced")
	}
	ents, _ := os.ReadDir(filepath.Dir(mediaLiveTagFile("aa")))
	for _, e := range ents {
		if strings.HasPrefix(e.Name(), ".live-") {
			t.Errorf("a temp file was left: %s", e.Name())
		}
	}
}

// A tag that cannot be read: one fixed line, the others' unexpired entries carried, own neither added nor refreshed.
func TestMediaLiveTagFailure(t *testing.T) {
	t.Setenv("NOWHERE_STATE", t.TempDir())
	today := mediaLiveDay(time.Now())
	rh := strings.Repeat("ab", 32)
	writeLoginRoster("cc", rh)
	writeRestoreReceipt("cc", strings.Repeat("cd", 32))
	if err := os.WriteFile(mediaLiveTagFile("cc"), []byte("bad\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	other := mediaLive{H: strings.Repeat("ef", 32), S: strings.Repeat("1", 16), D: today}
	gone := mediaLive{H: strings.Repeat("ef", 32), S: strings.Repeat("2", 16), D: today - 8}
	var got []mediaLive
	out := captureStdout(t, func() { got = mediaLivePush("cc", strings.Repeat("99", 32), []mediaLive{gone, other}, false) })
	if !reflect.DeepEqual(got, []mediaLive{other}) {
		t.Errorf("got %+v, want only the unexpired other entry", got)
	}
	if out != mediaLiveTagLine {
		t.Errorf("log %q, want %q", out, mediaLiveTagLine)
	}
}

// mediaLiveCase is one two-handset run: A and B are the two handsets' state dirs; H0 the #media head B restored.
type mediaLiveCase struct {
	r          *sprel
	media      string
	key        []byte
	a, b       string
	h0, tagB   string
	before     map[string]bool // bare-shaped: A's #media records before its bare seal
	logs       string          // A's releasing seal
	got        map[string]string
	restoredH0 map[string]bool // every blob of H0
}

// mediaLiveB makes the running handset B, signed in having restored H0 (or roster, when not "").
func (c *mediaLiveCase) signInB(t *testing.T, roster string) {
	t.Helper()
	mediaLiveUse(t, c.b)
	ref := profileRefV2(c.media, c.r.pass)
	if roster == "" {
		roster = c.h0
	}
	writeLoginRoster(ref, roster)
	writeRestoreReceipt(ref, c.h0)
	mediaLiveUse(t, c.a)
}

// sealB seals #media on B. list false is the control: B's receipt is set to the current head first, so B sees no
// other handset and lists nothing. ago is how many days ago B's seal believes it is.
func (c *mediaLiveCase) sealB(t *testing.T, list bool, ago int) string {
	t.Helper()
	mediaLiveUse(t, c.b)
	defer mediaLiveUse(t, c.a)
	ref := profileRefV2(c.media, c.r.pass)
	if !list {
		writeRestoreReceipt(ref, readHead(c.r.base, c.media, c.r.pass))
	}
	if ago != 0 {
		old := mediaLiveNow
		mediaLiveNow = func() time.Time { return time.Now().Add(-time.Duration(ago) * 24 * time.Hour) }
		defer func() { mediaLiveNow = old }()
	}
	logs := sprscSeal(t, c.r, c.media, true)
	if sealRefused {
		t.Fatalf("fixture: B's seal was refused\n%s", logs)
	}
	c.tagB = mediaLiveTagRead(ref)
	return logs
}

// signOutB is B's sign-out seal on the full path.
func (c *mediaLiveCase) signOutB(t *testing.T) {
	t.Helper()
	t.Setenv("NOWHERE_SEAL_KIND", "logoff")
	t.Setenv("NOWHERE_SEAL_FORCE", "1")
	c.sealB(t, true, 0)
	t.Setenv("NOWHERE_SEAL_KIND", "")
	t.Setenv("NOWHERE_SEAL_FORCE", "")
}

// headLive is the Live list of the current #media head.
func (c *mediaLiveCase) headLive(t *testing.T) []mediaLive {
	t.Helper()
	h := readHead(c.r.base, c.media, c.r.pass)
	m := rosterManifest(c.r.base, h)
	live, err := mediaLiveOf(c.r.base, c.key, m)
	if err != nil {
		t.Fatalf("fixture: the #media head's manifest: %v", err)
	}
	return live
}

// listed: the current head lists H0 under B's tag, or (want false) lists nothing.
func (c *mediaLiveCase) listed(t *testing.T, want bool) {
	t.Helper()
	live := c.headLive(t)
	if !want {
		if len(live) != 0 {
			t.Fatalf("fixture: the control head lists %+v", live)
		}
		return
	}
	if len(live) != 1 || live[0].H != c.h0 || live[0].S != c.tagB || c.tagB == "" {
		t.Fatalf("the #media head lists %+v, want H0 under B's tag", live)
	}
}

// collect deletes every released key from the store, as the GC does, and reports the carry's read of H0's manifest.
func (c *mediaLiveCase) loadH0(t *testing.T) manifestLoad {
	t.Helper()
	sprmsCollect(c.r, c.got)
	_, ml := classifyManifestLoad(c.r.base, c.key, rosterManifest(c.r.base, c.h0))
	return ml
}

// releasedH0 is how many blobs of H0 A's release sent.
func (c *mediaLiveCase) releasedH0() int {
	n := 0
	for k := range c.got {
		if c.restoredH0[k] {
			n++
		}
	}
	return n
}

// mediaLiveVault is the #media VAULT run: A seals H0, B signs in having restored it, A seals twice, B seals (lists H0
// when list), then A's pruning seal releases what its retention dropped, H0's manifest among it. bRoster, when not
// "", is the head B's roster names instead of H0. mid runs on B before A's pruning seal.
func mediaLiveVault(t *testing.T, name string, list bool, ago int, bRoster string, mid func(c *mediaLiveCase)) *mediaLiveCase {
	t.Helper()
	r := sprelSetup(t, name, "media live sessions "+name, 4096)
	sprscOn(t)
	c := &mediaLiveCase{r: r, media: name + "#media", a: os.Getenv("NOWHERE_STATE"), b: t.TempDir()}
	c.key = sprscVault(t, r, c.media)
	sprscSeal(t, r, c.media, true)
	c.h0 = readHead(r.base, c.media, r.pass)
	mh0 := rosterManifest(r.base, c.h0)
	if mh0 == c.h0 {
		t.Fatal("fixture: H0 is not a vault")
	}
	c.restoredH0 = sprscBlobs(t, r, c.key, mh0)
	c.restoredH0["blob/"+c.h0] = true
	c.signInB(t, bRoster)
	sprscSeal(t, r, c.media, true)
	sprscSeal(t, r, c.media, true)
	c.sealB(t, list, ago)
	if mid != nil {
		mid(c)
	}
	sprelPrune(t)
	c.logs = sprscSeal(t, r, c.media, false)
	if sealRefused {
		t.Fatalf("fixture: A's pruning seal was refused\n%s", c.logs)
	}
	after, _ := snapDelHead(t, r.base, c.media, r.pass)
	for _, s := range append([]string{after.Manifest}, histManifests(after.History)...) {
		if s == mh0 {
			t.Fatal("fixture: A's pruning seal kept H0's manifest")
		}
	}
	c.got = r.sent(t)
	return c
}

// mediaLiveBare is the bare-shaped #media run: A seals H0, B signs in having restored it, A seals twice (recording
// what it stopped naming), B seals (lists H0 when list), A seals once more (carrying the list), mid runs, and A's
// bare-vault seal releases the records.
func mediaLiveBare(t *testing.T, name string, list bool, ago int, bRoster string, mid func(c *mediaLiveCase)) *mediaLiveCase {
	t.Helper()
	r := sprelSetup(t, name, "media live sessions "+name, 4096)
	sprscOn(t)
	c := &mediaLiveCase{r: r, media: name + "#media", a: os.Getenv("NOWHERE_STATE"), b: t.TempDir()}
	c.key = deriveKey(c.media, r.pass)
	sprscSeal(t, r, c.media, true)
	c.h0 = readHead(r.base, c.media, r.pass)
	if _, isV := parseVault(getHeadBlob(r.base, c.h0)); isV {
		t.Fatal("fixture: H0 is a vault")
	}
	c.restoredH0 = sprscBlobs(t, r, c.key, c.h0)
	c.signInB(t, bRoster)
	sprscSeal(t, r, c.media, true)
	sprscSeal(t, r, c.media, true)
	c.sealB(t, list, ago)
	sprscSeal(t, r, c.media, true)
	if sealRefused {
		t.Fatal("fixture: A's #media seal was refused")
	}
	if mid != nil {
		mid(c)
	}
	recs, _, _ := sprsdRecords(t, r.cache)
	c.before = recs[sprsdTag(r, c.media)]
	n := 0
	for k := range c.before {
		if c.restoredH0[k] && !sprscBlobs(t, r, c.key, readHead(r.base, c.media, r.pass))[k] {
			n++
		}
	}
	if n == 0 {
		t.Fatal("fixture: no #media record is a blob of H0 that the current head does not name")
	}
	c.logs = r.seal(t, true)
	c.got = r.sent(t)
	return c
}

// L3: B lists H0; A's release keeps H0's head, manifest and chunks, and B's next carry reads it mlOK. The control
// (B lists nothing) releases them and reads load=3.
func mediaLiveTwoHandsets(t *testing.T, run func(t *testing.T, name string, list bool, ago int, bRoster string, mid func(c *mediaLiveCase)) *mediaLiveCase, name string) {
	t.Run("listed", func(t *testing.T) {
		c := run(t, name, true, 0, "", func(c *mediaLiveCase) { c.listed(t, true) })
		if len(c.got) == 0 {
			t.Errorf("control: A released nothing\n%s", c.logs)
		}
		if n := c.releasedH0(); n != 0 {
			t.Errorf("%d blob(s) of the head B's live session restored were released\n%s", n, c.logs)
		}
		if ml := c.loadH0(t); ml != mlOK {
			t.Errorf("after A's release, B's carry reads H0 as load=%d, want %d", int(ml), int(mlOK))
		}
	})
	t.Run("control", func(t *testing.T) {
		c := run(t, name+"-ctl", false, 0, "", func(c *mediaLiveCase) { c.listed(t, false) })
		if c.releasedH0() == 0 {
			t.Fatalf("control: no blob of H0 was released with no entry\n%s", c.logs)
		}
		if ml := c.loadH0(t); ml != mlUnreadable {
			t.Errorf("control: B's carry reads H0 as load=%d, want %d", int(ml), int(mlUnreadable))
		}
	})
}

func TestMediaLiveTwoHandsetsVault(t *testing.T) {
	mediaLiveTwoHandsets(t, mediaLiveVault, "mlv-two")
}

func TestMediaLiveTwoHandsetsBare(t *testing.T) {
	mediaLiveTwoHandsets(t, mediaLiveBare, "mlb-two")
}

// L4: a listed head that cannot be read releases none of the #media records and says why with a count, never the head.
func TestMediaLiveUnreadableVault(t *testing.T) {
	bad := strings.Repeat("ef", 32)
	c := mediaLiveVault(t, "mlv-unread", true, 0, bad, nil)
	if n := c.r.releases(); n != 0 {
		t.Errorf("%d /release request(s) while a listed head could not be read\n%s", n, c.logs)
	}
	if !strings.Contains(c.logs, "nothing released early -- another session's head could not be read (") {
		t.Errorf("no skip line for an unreadable listed head\n%s", c.logs)
	}
	if strings.Contains(c.logs, bad) {
		t.Errorf("the log names the listed head\n%s", c.logs)
	}
}

func TestMediaLiveUnreadableBare(t *testing.T) {
	bad := strings.Repeat("ef", 32)
	c := mediaLiveBare(t, "mlb-unread", true, 0, bad, nil)
	for k := range c.got {
		if c.before[k] {
			t.Errorf("%s was released while a listed head could not be read", short(k))
		}
	}
	want := "from " + logProfile(c.media) + " -- another session's head could not be read (" + strconv.Itoa(len(c.before)) + " kept)"
	if !strings.Contains(c.logs, want) {
		t.Errorf("no count line for an unreadable listed head\n%s", c.logs)
	}
	if strings.Contains(c.logs, bad) {
		t.Errorf("the log names the listed head\n%s", c.logs)
	}
}

// L5: an entry B last refreshed 8 days ago keeps nothing.
func mediaLiveExpired(t *testing.T, run func(t *testing.T, name string, list bool, ago int, bRoster string, mid func(c *mediaLiveCase)) *mediaLiveCase, name string) {
	c := run(t, name, true, 8, "", nil)
	if c.releasedH0() == 0 {
		t.Errorf("an entry refreshed 8 days ago still kept H0\n%s", c.logs)
	}
}

func TestMediaLiveExpiredVault(t *testing.T) { mediaLiveExpired(t, mediaLiveVault, "mlv-expired") }
func TestMediaLiveExpiredBare(t *testing.T)  { mediaLiveExpired(t, mediaLiveBare, "mlb-expired") }

// L6: B's sign-out seal removes B's entry, and A's later release frees H0.
func TestMediaLiveSignOutFull(t *testing.T) {
	c := mediaLiveVault(t, "mlv-signout", true, 0, "", func(c *mediaLiveCase) {
		c.listed(t, true)
		c.signOutB(t)
		if live := c.headLive(t); len(live) != 0 {
			t.Errorf("B's sign-out seal published %+v, want no entry", live)
		}
	})
	if c.releasedH0() == 0 {
		t.Errorf("after B signed out, A's release kept H0\n%s", c.logs)
	}
}

// pushB is one #media push on B over the tree as it stands: no file changed, no forced seal.
func (c *mediaLiveCase) pushB(t *testing.T) string {
	t.Helper()
	mediaLiveUse(t, c.b)
	defer mediaLiveUse(t, c.a)
	logs := captureStdout(t, func() { pushProfile(c.r.base, c.media, c.r.pass, c.r.src) })
	if sealRefused {
		t.Fatalf("fixture: B's push was refused\n%s", logs)
	}
	return logs
}

// L6, the no-change exit: B lists H0, B's next unchanged push ends after its walk (the fixture's proof that the exit is
// open), and B's sign-out push, with no file changed and no forced seal, refuses that exit with "live-list" and
// publishes no entry; A's later release frees H0.
func TestMediaLiveSignOutNoChange(t *testing.T) {
	c := mediaLiveVault(t, "mlv-signout-nc", true, 0, "", func(c *mediaLiveCase) {
		c.listed(t, true)
		if out := c.pushB(t); !strings.Contains(out, "(#media) no change since gen ") {
			t.Fatalf("fixture: B's unchanged push took the full path, so the no-change exit is not under test\n%s", out)
		}
		c.listed(t, true)
		t.Setenv("NOWHERE_SEAL_KIND", "logoff")
		out := c.pushB(t)
		t.Setenv("NOWHERE_SEAL_KIND", "")
		if !strings.Contains(out, "(#media) full path: live-list ") {
			t.Errorf("B's unchanged sign-out push did not refuse the no-change exit with live-list\n%s", out)
		}
		if live := c.headLive(t); len(live) != 0 {
			t.Errorf("B's unchanged sign-out push left %+v, want no entry", live)
		}
	})
	if c.releasedH0() == 0 {
		t.Errorf("after B signed out with no change, A's release kept H0\n%s", c.logs)
	}
}

// L1/L2, the daily refresh on the no-change exit: an entry less than a day old keeps the exit open; a day later the
// list changes, so the push refuses the exit with "live-list" and refreshes the entry to today.
func TestMediaLiveRefreshNoChange(t *testing.T) {
	mediaLiveVault(t, "mlv-refresh-nc", true, 0, "", func(c *mediaLiveCase) {
		c.listed(t, true)
		if out := c.pushB(t); !strings.Contains(out, "(#media) no change since gen ") {
			t.Fatalf("fixture: B's unchanged push took the full path\n%s", out)
		}
		d0 := c.headLive(t)[0].D
		old := mediaLiveNow
		mediaLiveNow = func() time.Time { return time.Now().Add(24 * time.Hour) }
		out := c.pushB(t)
		mediaLiveNow = old
		if !strings.Contains(out, "(#media) full path: live-list ") {
			t.Errorf("a day-old entry did not refuse the no-change exit with live-list\n%s", out)
		}
		if live := c.headLive(t); len(live) != 1 || live[0].D != d0+1 {
			t.Errorf("after a day the head lists %+v, want B's entry refreshed to day %d", live, d0+1)
		}
	})
}

// L7: one count line, never the head or the tag.
func mediaLiveLog(t *testing.T, run func(t *testing.T, name string, list bool, ago int, bRoster string, mid func(c *mediaLiveCase)) *mediaLiveCase, name string) {
	c := run(t, name, true, 0, "", nil)
	if !strings.Contains(c.logs, "push: #media release kept 1 other session head(s)\n") {
		t.Errorf("no count line\n%s", c.logs)
	}
	for _, bad := range []string{c.h0, c.tagB, c.r.pass} {
		if bad == "" || strings.Contains(c.logs, bad) {
			t.Errorf("the log holds %q\n%s", bad, c.logs)
		}
	}
}

func TestMediaLiveLogVault(t *testing.T) { mediaLiveLog(t, mediaLiveVault, "mlv-log") }
func TestMediaLiveLogBare(t *testing.T)  { mediaLiveLog(t, mediaLiveBare, "mlb-log") }

// L2: a single phone's idle #media seal, twice on the full path, writes byte-identical manifests with no Live.
func TestMediaLiveIdleFull(t *testing.T) {
	r := sprelSetup(t, "ml-idle", "media live idle single phone", 4096)
	sprscOn(t)
	media := "ml-idle#media"
	key := sprscVault(t, r, media)
	sprscSeal(t, r, media, true)
	h0 := readHead(r.base, media, r.pass)
	writeLoginRoster(profileRefV2(media, r.pass), h0)
	t.Setenv("NOWHERE_SEAL_FORCE", "1")
	var pts [][]byte
	for i := 0; i < 2; i++ {
		logs := captureStdout(t, func() { pushProfile(r.base, media, r.pass, r.src) })
		if sealRefused {
			t.Fatalf("fixture: idle seal %d refused\n%s", i, logs)
		}
		pts = append(pts, unseal(key, getBlob(r.base, rosterManifest(r.base, readHead(r.base, media, r.pass)))))
	}
	if readHead(r.base, media, r.pass) == h0 {
		t.Fatal("fixture: the idle seals published nothing")
	}
	if !bytes.Equal(pts[0], pts[1]) {
		t.Errorf("two idle seals wrote different manifests:\n%s\n%s", pts[0], pts[1])
	}
	if bytes.Contains(pts[1], []byte(`"live"`)) {
		t.Errorf("an idle single phone's manifest lists a session: %s", pts[1])
	}
}
