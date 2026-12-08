package main

import (
	"encoding/hex"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"
)

// NWP-20261218-12: a bare-shaped #media head records the chunks its seal stopped naming, and the next due bare-vault
// seal releases them less what the current #media head and the media export's pinned manifest name, both read at
// release time (the pin strictly), with the compare bounded by sealPruneMediaMaxKeys. test-seal-prune-release.sh
// re-runs these tests against copies of seal_prune_release.go (and main.go) with each guard broken in turn. Every
// test uses its OWN profile name and its own blob cache dir (sprelSetup). Each safety case first requires that the
// #media seals recorded something, so it fails on a tree where #media is not recorded.

// sprmsCase is one profile with bare-shaped #media seals recorded and not yet released.
type sprmsCase struct {
	r      *sprel
	media  string
	key    []byte   // the #media scope key
	heads  []string // the #media head after each seal, oldest first
	tag    string
	before map[string]bool // the #media records before the bare seal
	logs   string          // the bare seal's log
}

// sprmsFixture seals the bare-shaped #media head n times, calling hook (if any) after seal i. It requires records.
func sprmsFixture(t *testing.T, name string, n int, hook func(c *sprmsCase, i int)) *sprmsCase {
	t.Helper()
	r := sprelSetup(t, name, "bare shaped media scope release "+name, 4096)
	sprscOn(t)
	c := &sprmsCase{r: r, media: r.name + "#media"}
	c.key = deriveKey(c.media, r.pass)
	c.tag = sprsdTag(r, c.media)
	for i := 0; i < n; i++ {
		sprscSeal(t, r, c.media, true)
		h := readHead(r.base, c.media, r.pass)
		if h == "" {
			t.Fatal("fixture: the #media seal published no head")
		}
		if _, isV := parseVault(getHeadBlob(r.base, h)); isV {
			t.Fatal("fixture: the #media head is a vault")
		}
		c.heads = append(c.heads, h)
		if hook != nil {
			hook(c, i)
		}
	}
	recs, _, _ := sprsdRecords(t, r.cache)
	c.before = recs[c.tag]
	if len(c.before) == 0 {
		t.Fatalf("precondition: %d churned bare-shaped #media seals recorded nothing", n)
	}
	return c
}

// pin publishes the re-keyed export pointer -> value in a cap bracket, as the media export does.
func (c *sprmsCase) pin(t *testing.T, value string) {
	t.Helper()
	dk := resolveDK(c.r.base, c.r.name, c.r.pass, nil)
	if dk == nil {
		t.Fatal("fixture: the bare vault does not open")
	}
	ref := exportMediaRef(deriveKey(c.r.name, c.r.pass)).name()
	capWrite(c.r.name, c.r.pass, dk, func() { putRef(c.r.base, ref, value) })
	if got := getRef(c.r.base, ref); got != value {
		t.Fatalf("fixture: the pointer reads %q", got)
	}
}

// current is every blob the current #media head names.
func (c *sprmsCase) current(t *testing.T) map[string]bool {
	t.Helper()
	return sprscBlobs(t, c.r, c.key, readHead(c.r.base, c.media, c.r.pass))
}

// bare runs the bare seal that releases the records.
func (c *sprmsCase) bare(t *testing.T) map[string]string {
	t.Helper()
	c.logs = c.r.seal(t, true)
	return c.r.sent(t)
}

// mediaSent is the released keys that were #media records.
func (c *sprmsCase) mediaSent(got map[string]string) map[string]bool {
	out := map[string]bool{}
	for k := range got {
		if c.before[k] {
			out[k] = true
		}
	}
	return out
}

func (c *sprmsCase) remaining(t *testing.T) int {
	t.Helper()
	recs, _, _ := sprsdRecords(t, c.r.cache)
	return len(recs[c.tag])
}

// (a) a freed #media chunk no head, History or pin names is released, proven under the #media key.
func TestSealPruneReleaseMediaScopeFrees(t *testing.T) {
	c := sprmsFixture(t, "sprms-frees", 3, nil)
	want := sprsdMinus(c.before, c.current(t))
	if len(want) == 0 {
		t.Fatal("fixture: every #media record is named by the current head")
	}
	got := c.bare(t)
	if n := c.r.releases(); n != 1 {
		t.Fatalf("%d /release request(s) from the bare seal, want 1\n%s", n, c.logs)
	}
	for k := range want {
		if p, ok := got[k]; !ok {
			t.Errorf("%s: no head, History or pin names it, but it was not released\n%s", short(k), c.logs)
		} else if p != hex.EncodeToString(blobReleaseProof(c.key, k)) {
			t.Errorf("%s: the preimage is not blobReleaseProof(#media key, key)", short(k))
		}
	}
	for k := range c.current(t) {
		if _, ok := got[k]; ok {
			t.Errorf("%s was released, but the current #media head names it", short(k))
		}
	}
	if n := c.remaining(t); n != 0 {
		t.Errorf("%d #media record(s) left after the release", n)
	}
	if !strings.Contains(c.logs, "("+strconv.Itoa(len(want))+" from scope heads)") {
		t.Errorf("the release line does not count %d object(s) from scope heads\n%s", len(want), c.logs)
	}
}

// sprmsPinCheck: no blob the pinned manifest names is released, and every other freed record is.
func sprmsPinCheck(t *testing.T, c *sprmsCase, pinned string, got map[string]string) {
	t.Helper()
	pin := sprscBlobs(t, c.r, c.key, pinned)
	want := sprsdMinus(sprsdMinus(c.before, c.current(t)), pin)
	inter := 0
	for k := range c.before {
		if pin[k] {
			inter++
		}
	}
	if inter == 0 || len(want) == 0 {
		t.Fatalf("fixture: %d pinned record(s), %d other(s)", inter, len(want))
	}
	for k := range pin {
		if _, ok := got[k]; ok {
			t.Errorf("%s was released, but the media export pins a manifest that names it\n%s", short(k), c.logs)
		}
	}
	for k := range want {
		if _, ok := got[k]; !ok {
			t.Errorf("%s was not released\n%s", short(k), c.logs)
		}
	}
}

// (b) a chunk the export pin names is kept: the pin is published right after the first seal, before its chunks are
// recorded.
func TestSealPruneReleaseMediaScopePinKept(t *testing.T) {
	c := sprmsFixture(t, "sprms-pin", 3, func(c *sprmsCase, i int) {
		if i == 0 {
			c.pin(t, c.heads[0])
		}
	})
	sprmsPinCheck(t, c, c.heads[0], c.bare(t))
}

// (f2) a pin written after the record and before the release keeps its chunks: the pin is read at release time.
func TestSealPruneReleaseMediaScopeLatePinKept(t *testing.T) {
	c := sprmsFixture(t, "sprms-late", 3, nil)
	c.pin(t, c.heads[0])
	sprmsPinCheck(t, c, c.heads[0], c.bare(t))
}

// (c) a chunk a kept History manifest names is kept. The #media seals A, B, A again record A less B and B less A; the
// head (A again) then becomes a vault and one vault seal moves it into History, so a kept History manifest names the
// records from A. None of the #media records is released (the head is a vault now); another scope's records are.
func TestSealPruneReleaseMediaScopeHistoryKept(t *testing.T) {
	r := sprelSetup(t, "sprms-hist", "bare shaped media scope release history", 4096)
	sprscOn(t)
	media := r.name + "#media"
	key := deriveKey(media, r.pass)
	sprsdSealAt(t, r, media, 0)
	sprsdSealAt(t, r, media, 1)
	sprsdSealAt(t, r, media, 0)
	tag := sprsdTag(r, media)
	recs, _, _ := sprsdRecords(t, r.cache)
	recorded := recs[tag]
	if len(recorded) == 0 {
		t.Fatal("precondition: three churned bare-shaped #media seals recorded nothing")
	}
	h := readHead(r.base, media, r.pass)
	n := capBegin()
	capSetSession(media, r.pass, key)
	publishRepointVault(r.base, media, r.pass, buildScopeVault(key, media, r.pass, h))
	capFlush(n)
	sprscSeal(t, r, media, true)
	v, _ := snapDelHead(t, r.base, media, r.pass)
	if len(v.History) == 0 {
		t.Fatal("fixture: the #media vault keeps no History")
	}
	hist := sprscBlobs(t, r, key, histManifests(v.History)...)
	named := 0
	for k := range recorded {
		if hist[k] {
			named++
		}
	}
	if named == 0 {
		t.Fatal("fixture: no #media record is named by a kept History manifest")
	}
	de := r.name + "#de"
	sprscSeal(t, r, de, true)
	sprscSeal(t, r, de, true)
	logs := r.seal(t, true)
	got := r.sent(t)
	for k := range got {
		if recorded[k] {
			t.Errorf("%s of the #media records was released, but #media is a vault now (named by History: %v)", short(k), hist[k])
		}
	}
	if want := "from " + logProfile(media) + " -- the scope head is a vault now"; !strings.Contains(logs, want) {
		t.Errorf("the bare seal did not say the #media head is a vault now\n%s", logs)
	}
	if len(got) == 0 {
		t.Errorf("control: the #de records were not released\n%s", logs)
	}
}

// (d) an unreadable pin releases none of the #media records; another scope's records still are. Two shapes: a
// pointer naming a blob that is not there, and a pointer that is not a content hash.
func TestSealPruneReleaseMediaScopePinUnreadable(t *testing.T) {
	for _, tc := range []struct{ name, value string }{
		{"sprms-unread", strings.Repeat("ab", 32)},
		{"sprms-unhash", "not a content hash"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := sprmsFixture(t, tc.name, 3, nil)
			de := c.r.name + "#de"
			sprscSeal(t, c.r, de, true)
			sprscSeal(t, c.r, de, true)
			c.pin(t, tc.value)
			if len(sprsdMinus(c.before, c.current(t))) == 0 {
				t.Fatal("fixture: nothing to release")
			}
			got := c.bare(t)
			for k := range c.mediaSent(got) {
				t.Errorf("%s was released while the export's pinned manifest could not be read", short(k))
			}
			if want := "from " + logProfile(c.media) + " -- the export's pinned version could not be read (" +
				strconv.Itoa(len(c.before)) + " kept)"; !strings.Contains(c.logs, want) {
				t.Errorf("no count line for an unreadable export pin\n%s", c.logs)
			}
			if len(got) == 0 {
				t.Errorf("control: the #de records were not released\n%s", c.logs)
			}
		})
	}
}

// (e) above sealPruneMediaMaxKeys (the records plus the keep set) nothing of #media is released; at the bound it is.
func TestSealPruneReleaseMediaScopeTooLarge(t *testing.T) {
	old := sealPruneMediaMaxKeys
	t.Cleanup(func() { sealPruneMediaMaxKeys = old })
	for _, tc := range []struct {
		name  string
		extra int // sealPruneMediaMaxKeys - (records + keep)
	}{{"sprms-over", -1}, {"sprms-at", 0}} {
		t.Run(tc.name, func(t *testing.T) {
			sealPruneMediaMaxKeys = old
			c := sprmsFixture(t, tc.name, 3, nil)
			n := len(c.before) + len(c.current(t))
			sealPruneMediaMaxKeys = n + tc.extra
			got := c.mediaSent(c.bare(t))
			line := "too many objects to compare (" + strconv.Itoa(n) + " over " + strconv.Itoa(n+tc.extra) + ")"
			if tc.extra < 0 {
				if len(got) != 0 {
					t.Errorf("%d #media record(s) released above the bound\n%s", len(got), c.logs)
				}
				if !strings.Contains(c.logs, "from "+logProfile(c.media)+" -- "+line) {
					t.Errorf("no count line for a #media compare above the bound\n%s", c.logs)
				}
				return
			}
			if len(got) == 0 {
				t.Errorf("nothing of #media released at the bound\n%s", c.logs)
			}
			if strings.Contains(c.logs, "too many objects to compare") {
				t.Errorf("a compare at the bound was refused\n%s", c.logs)
			}
		})
	}
}

// (f) inside scopeDropMinGap nothing is released and the #media records stay.
func TestSealPruneReleaseMediaScopeGapHolds(t *testing.T) {
	r := sprelSetup(t, "sprms-gap", "bare shaped media scope release gap", 4096)
	sprscOn(t)
	if err := os.WriteFile(r.cache+".scopedrop", []byte("last "+strconv.FormatInt(time.Now().Unix(), 10)+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	media := r.name + "#media"
	for i := 0; i < 3; i++ {
		sprscSeal(t, r, media, true)
	}
	tag := sprsdTag(r, media)
	recs, _, _ := sprsdRecords(t, r.cache)
	n0 := len(recs[tag])
	if n0 == 0 {
		t.Fatal("precondition: three churned #media seals recorded nothing")
	}
	logs := r.seal(t, true)
	if n := r.releases(); n != 0 {
		t.Errorf("%d /release request(s) inside the gap\n%s", n, logs)
	}
	if after, _, _ := sprsdRecords(t, r.cache); len(after[tag]) != n0 {
		t.Errorf("%d #media record(s) after a bare seal inside the gap, want %d", len(after[tag]), n0)
	}
}

// (f3) the #media records never pass scopeDropMaxKeys; what does not fit is counted in one line.
func TestSealPruneReleaseMediaScopeRecordBound(t *testing.T) {
	old := scopeDropMaxKeys
	scopeDropMaxKeys = 2
	t.Cleanup(func() { scopeDropMaxKeys = old })
	r := sprelSetup(t, "sprms-recbound", "bare shaped media scope record bound", 4096)
	sprscOn(t)
	media := r.name + "#media"
	logs := ""
	for i := 0; i < 3; i++ {
		logs += sprscSeal(t, r, media, true)
	}
	recs, _, _ := sprsdRecords(t, r.cache)
	if n := len(recs[sprsdTag(r, media)]); n != scopeDropMaxKeys {
		t.Errorf("%d #media record(s), want the bound %d", n, scopeDropMaxKeys)
	}
	if !strings.Contains(logs, "freed object(s) recorded -- the record bound is reached") {
		t.Errorf("no count line for the records over the bound\n%s", logs)
	}
}

// (f3) a set of exactly scopeDropMaxKeys keys is recorded whole, with no count line; a set one key above it is
// truncated to its first scopeDropMaxKeys keys in sorted order, the last key stays unrecorded, and one count line
// says so.
func TestSealPruneReleaseMediaScopeRecordCapWhole(t *testing.T) {
	old := scopeDropMaxKeys
	scopeDropMaxKeys = 3
	t.Cleanup(func() { scopeDropMaxKeys = old })
	cache := t.TempDir() + "/cache"
	keys := func(n int) (map[string]bool, []string) {
		m := map[string]bool{}
		var s []string
		for i := 0; i < n; i++ {
			k := "blob/" + strings.Repeat(strconv.Itoa(i), 64)
			m[k] = true
			s = append(s, k)
		}
		return m, s
	}
	atCap, _ := keys(3)
	logs := captureStdout(t, func() {
		if err := scopeDropRecord(cache, "sprms-cap-at", atCap); err != nil {
			t.Error(err)
		}
	})
	recs, _, _ := sprsdRecords(t, cache)
	if got := recs[relGenTag("sprms-cap-at")]; len(got) != 3 {
		t.Errorf("%d record(s) of a set at the bound, want all 3", len(got))
	}
	if strings.Contains(logs, "the record bound is reached") {
		t.Errorf("a count line for a set at the bound\n%s", logs)
	}
	above, sorted := keys(4)
	logs = captureStdout(t, func() {
		if err := scopeDropRecord(cache, "sprms-cap-above", above); err != nil {
			t.Error(err)
		}
	})
	recs, _, _ = sprsdRecords(t, cache)
	got := recs[relGenTag("sprms-cap-above")]
	if len(got) != scopeDropMaxKeys {
		t.Errorf("%d record(s) of a set above the bound, want exactly %d", len(got), scopeDropMaxKeys)
	}
	for _, k := range sorted[:3] {
		if !got[k] {
			t.Errorf("%s is one of the first %d keys, but it was not recorded", short(k), scopeDropMaxKeys)
		}
	}
	if got[sorted[3]] {
		t.Errorf("%s is past the bound, but it was recorded", short(sorted[3]))
	}
	if !strings.Contains(logs, "push: 3 of 4 freed object(s) recorded -- the record bound is reached") {
		t.Errorf("no count line for the set above the bound\n%s", logs)
	}
}

// (g) a non-#media bare scope is unchanged by the #media arm: with a #media pin present the #de records release
// exactly as before, under the #de key, and the record file holds only `<tag> blob/<hex>` and `last` lines.
func TestSealPruneReleaseMediaScopeOtherScopeUnchanged(t *testing.T) {
	c := sprmsFixture(t, "sprms-other", 2, nil)
	c.pin(t, c.heads[0])
	de := c.r.name + "#de"
	deKey := deriveKey(de, c.r.pass)
	sprscSeal(t, c.r, de, true)
	sprscSeal(t, c.r, de, true)
	recs, _, _ := sprsdRecords(t, c.r.cache)
	deRec := recs[sprsdTag(c.r, de)]
	want := sprsdMinus(deRec, sprscBlobs(t, c.r, deKey, readHead(c.r.base, de, c.r.pass)))
	if len(want) == 0 {
		t.Fatal("fixture: nothing of #de to release")
	}
	got := c.bare(t)
	for k := range want {
		if p, ok := got[k]; !ok {
			t.Errorf("%s of the #de records was not released\n%s", short(k), c.logs)
		} else if p != hex.EncodeToString(blobReleaseProof(deKey, k)) {
			t.Errorf("%s: the preimage is not blobReleaseProof(#de key, key)", short(k))
		}
	}
	for k := range got {
		if !want[k] && !c.before[k] {
			t.Errorf("%s was released, but it was no record", short(k))
		}
	}
	if after, _, _ := sprsdRecords(t, c.r.cache); len(after[sprsdTag(c.r, de)]) != 0 {
		t.Error("#de records left after the release")
	}
}

// Diagnostics: the bare seal's lines name no record, no pin and no passphrase.
func TestSealPruneReleaseMediaScopeLogsCountsOnly(t *testing.T) {
	c := sprmsFixture(t, "sprms-logs", 3, nil)
	c.pin(t, strings.Repeat("cd", 32))
	c.bare(t)
	if !strings.Contains(c.logs, "the export's pinned version could not be read") {
		t.Fatalf("fixture: no pin skip line\n%s", c.logs)
	}
	for k := range c.before {
		if strings.Contains(c.logs, strings.TrimPrefix(k, "blob/")) {
			t.Errorf("the log names the record %s", short(k))
		}
	}
	for _, bad := range []string{c.r.pass, strings.Repeat("cd", 32)} {
		if strings.Contains(c.logs, bad) {
			t.Errorf("the log holds %q", bad)
		}
	}
}

// NWP-20261220-02: the head this session restored. The after-gate carry reads loginRosterHead(profileRefV2(<name>#media,
// pass)) and then that head's manifest at every seal, so a release that frees it makes every later #media carry load=3.

// sprmsRoster records head as the #media login roster, as a sign-in does.
func (c *sprmsCase) roster(head string) {
	writeLoginRoster(profileRefV2(c.media, c.r.pass), head)
}

// sprmsCollect deletes every released key from the mock store, as the GC does, and drops this process's caches, so
// the next read sees the store.
func sprmsCollect(r *sprel, got map[string]string) {
	r.mu.Lock()
	for k := range got {
		delete(r.objs, k)
	}
	r.mu.Unlock()
	capReadCache = map[string]capEntry{}
	blobCache = nil
}

// sprmsRestoredFreed is the records that are blobs of heads[0] and that the current head does not name; the test is
// meaningless without one.
func sprmsRestoredFreed(t *testing.T, c *sprmsCase) (restored, freed map[string]bool) {
	t.Helper()
	restored = sprscBlobs(t, c.r, c.key, c.heads[0])
	freed = map[string]bool{}
	for k := range sprsdMinus(c.before, c.current(t)) {
		if restored[k] {
			freed[k] = true
		}
	}
	if len(freed) == 0 {
		t.Fatal("precondition: no #media record is a blob of the restored head that the current head does not name")
	}
	return restored, freed
}

// (h) the head this session restored is kept: no blob of it is released, every other freed record is, and after the
// GC the carry's read of that head's manifest is mlOK. The fixture's seals do not reach the carry's roster arm (no
// "carry" line), so the test reads the manifest the way that arm does: classifyManifestLoad of rosterManifest.
func TestSealPruneReleaseMediaScopeRestoredHeadKept(t *testing.T) {
	c := sprmsFixture(t, "sprms-restored", 3, func(c *sprmsCase, i int) {
		if i == 0 {
			c.roster(c.heads[0])
		}
	})
	restored, _ := sprmsRestoredFreed(t, c)
	want := sprsdMinus(sprsdMinus(c.before, c.current(t)), restored)
	if len(want) == 0 {
		t.Fatal("fixture: every freed #media record is a blob of the restored head")
	}
	got := c.bare(t)
	for k := range restored {
		if _, ok := got[k]; ok {
			t.Errorf("%s was released, but the head this session restored names it\n%s", short(k), c.logs)
		}
	}
	for k := range want {
		if _, ok := got[k]; !ok {
			t.Errorf("control: %s was not released\n%s", short(k), c.logs)
		}
	}
	sprmsCollect(c.r, got)
	if _, ml := classifyManifestLoad(c.r.base, c.key, rosterManifest(c.r.base, c.heads[0])); ml != mlOK {
		t.Errorf("after the release, the carry's read of the head this session restored is load=%d, want %d", int(ml), int(mlOK))
	}
}

// (i) a session that ended no longer protects its head: with the roster removed (the next sign-in's commit parks the
// restore-receipts) or recorded as none, the restored head's freed records are released.
func TestSealPruneReleaseMediaScopeRestoredHeadEnded(t *testing.T) {
	for _, tc := range []struct {
		name string
		end  func(c *sprmsCase)
	}{
		{"roster removed", func(c *sprmsCase) {
			if err := os.Remove(loginRosterFile(profileRefV2(c.media, c.r.pass))); err != nil {
				t.Fatal(err)
			}
		}},
		{"roster none", func(c *sprmsCase) { writeLoginRosterNone(profileRefV2(c.media, c.r.pass)) }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := sprmsFixture(t, "sprms-ended-"+strings.ReplaceAll(tc.name, " ", "-"), 3, func(c *sprmsCase, i int) {
				if i == 0 {
					c.roster(c.heads[0])
				}
			})
			_, freed := sprmsRestoredFreed(t, c)
			tc.end(c)
			got := c.bare(t)
			for k := range freed {
				if _, ok := got[k]; !ok {
					t.Errorf("%s was not released, but no live session restored its head\n%s", short(k), c.logs)
				}
			}
		})
	}
}

// (j) a roster naming a head that cannot be read releases none of the #media records, says so with a count, and a #de
// record of the same bare seal is still released.
func TestSealPruneReleaseMediaScopeRestoredHeadUnreadable(t *testing.T) {
	c := sprmsFixture(t, "sprms-restored-unread", 3, nil)
	de := c.r.name + "#de"
	sprscSeal(t, c.r, de, true)
	sprscSeal(t, c.r, de, true)
	c.roster(strings.Repeat("ef", 32))
	if len(sprsdMinus(c.before, c.current(t))) == 0 {
		t.Fatal("fixture: nothing to release")
	}
	got := c.bare(t)
	for k := range c.mediaSent(got) {
		t.Errorf("%s was released while the head this session restored could not be read", short(k))
	}
	if want := "from " + logProfile(c.media) + " -- the head this session restored could not be read (" +
		strconv.Itoa(len(c.before)) + " kept)"; !strings.Contains(c.logs, want) {
		t.Errorf("no count line for an unreadable restored head\n%s", c.logs)
	}
	if strings.Contains(c.logs, strings.Repeat("ef", 32)) {
		t.Errorf("the log names the restored head\n%s", c.logs)
	}
	if len(got) == 0 {
		t.Errorf("control: the #de records were not released\n%s", c.logs)
	}
}
