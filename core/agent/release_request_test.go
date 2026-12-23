package main

import (
	"os"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// NWP-20270102-20: the remote release request index (docs/product-decisions.md 2026-09-12, slice 2). Each test pins
// one rule of releaseReqsToPublish, the out file or the parse, so a mutant that breaks a rule fails a named test.
// unitA, unitB and t0 come from app_claim_test.go, unitC from claim_labels_test.go.

// (a) A lapsed request is dropped, whoever made it: exactly claimTTL old is lapsed, as for a claim.
func TestReleaseReq_ALapsedRequestIsDroppedWhoeverMadeIt(t *testing.T) {
	claims := map[string]appClaim{"com.x": {Unit: unitB, At: t0}, "com.y": {Unit: unitA, At: t0}}
	old := map[string]releaseReq{
		"com.x": {Unit: unitA, At: t0 - claimTTL}, // ours, lapsed
		"com.y": {Unit: unitB, At: t0 - claimTTL}, // another unit's, lapsed
	}
	if got := releaseReqsToPublish(old, unitA, nil, claims, t0); got != nil {
		t.Fatalf("lapsed requests survived: %v", got)
	}
	old["com.y"] = releaseReq{Unit: unitB, At: t0 - claimTTL + 1} // one second short of the TTL: still live
	if got := releaseReqsToPublish(old, unitA, nil, claims, t0); len(got) != 1 || got["com.y"].Unit != unitB {
		t.Fatalf("a live request one second short of claimTTL was dropped: %v", got)
	}
}

// (b) Another unit's live request survives this unit's seal verbatim, even when this seal's claims no longer show
// the package (only the holder's own seal can judge its claims; ours carries the entry untouched).
func TestReleaseReq_AnotherUnitsLiveRequestIsCarriedVerbatim(t *testing.T) {
	old := map[string]releaseReq{"com.y": {Unit: unitB, At: t0 - 100}, "com.z": {Unit: unitC, At: t0 - 7}}
	got := releaseReqsToPublish(old, unitA, nil, nil, t0)
	if !reflect.DeepEqual(got, old) {
		t.Fatalf("got %v, want the other units' entries verbatim %v", got, old)
	}
}

// (c) An ask for a package another unit holds live is published with the ASK's own time, and the next seal keeps
// that time: no seal refreshes it.
func TestReleaseReq_AnAskIsPublishedWithItsOwnTimeAndKeepsIt(t *testing.T) {
	claims := map[string]appClaim{"com.x": {Unit: unitB, At: t0}}
	asks := map[string]int64{"com.x": t0 - 600}
	first := releaseReqsToPublish(nil, unitA, asks, claims, t0)
	if want := (releaseReq{Unit: unitA, At: t0 - 600}); first["com.x"] != want || len(first) != 1 {
		t.Fatalf("first seal: got %v, want com.x -> %v", first, want)
	}
	second := releaseReqsToPublish(first, unitA, asks, claims, t0+900)
	if want := (releaseReq{Unit: unitA, At: t0 - 600}); second["com.x"] != want || len(second) != 1 {
		t.Fatalf("second seal: got %v, want the ask time kept %v", second, want)
	}
}

// (d) An ask older than claimTTL is not published, though the chooser still lists it.
func TestReleaseReq_AnAskOlderThanTheTTLIsNotPublished(t *testing.T) {
	claims := map[string]appClaim{"com.x": {Unit: unitB, At: t0}}
	if got := releaseReqsToPublish(nil, unitA, map[string]int64{"com.x": t0 - claimTTL}, claims, t0); got != nil {
		t.Fatalf("an ask exactly claimTTL old was published: %v", got)
	}
	// Published while live, then lapsed by arithmetic although the list still names it.
	asks := map[string]int64{"com.x": t0}
	m := releaseReqsToPublish(nil, unitA, asks, claims, t0)
	claims["com.x"] = appClaim{Unit: unitB, At: t0 + claimTTL} // the holder keeps refreshing its claim
	if got := releaseReqsToPublish(m, unitA, asks, claims, t0+claimTTL); got != nil {
		t.Fatalf("an ask one claimTTL after it was made fired: %v", got)
	}
}

// (e) An ask for a package nobody holds, this unit holds, or whose claim has lapsed, publishes nothing.
func TestReleaseReq_AnAskNeedsALiveClaimByAnotherUnit(t *testing.T) {
	claims := map[string]appClaim{
		"com.mine":   {Unit: unitA, At: t0},
		"com.lapsed": {Unit: unitB, At: t0 - claimTTL},
	}
	asks := map[string]int64{"com.nobody": t0, "com.mine": t0, "com.lapsed": t0}
	if got := releaseReqsToPublish(nil, unitA, asks, claims, t0); got != nil {
		t.Fatalf("asks with no other live holder were published: %v", got)
	}
}

// (f) A second unit asking for an already-asked package keeps the first entry (first asker wins).
func TestReleaseReq_FirstAskerWins(t *testing.T) {
	claims := map[string]appClaim{"com.x": {Unit: unitB, At: t0}}
	old := map[string]releaseReq{"com.x": {Unit: unitC, At: t0 - 60}}
	got := releaseReqsToPublish(old, unitA, map[string]int64{"com.x": t0 - 5}, claims, t0)
	if want := (releaseReq{Unit: unitC, At: t0 - 60}); got["com.x"] != want || len(got) != 1 {
		t.Fatalf("got %v, want the first asker's entry %v", got, want)
	}
}

// (g) nil when empty, so omitempty leaves a manifest byte-identical to one from before.
func TestReleaseReq_NothingToRecordIsNil(t *testing.T) {
	if got := releaseReqsToPublish(map[string]releaseReq{}, unitA, map[string]int64{}, nil, t0); got != nil {
		t.Fatalf("got %#v, want nil", got)
	}
	if got := releaseReqsToPublish(map[string]releaseReq{"com.x": {Unit: unitA, At: t0}}, unitA, nil, nil, t0); got != nil {
		t.Fatalf("our own request with no ask left: got %#v, want nil", got)
	}
}

func relreqLines(t *testing.T, p string) (string, []string) {
	t.Helper()
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatalf("no request file: %v", err)
	}
	var lines []string
	head := ""
	for i, ln := range strings.Split(string(b), "\n") {
		if i == 0 {
			head = ln
			continue
		}
		if ln != "" {
			lines = append(lines, ln)
		}
	}
	return head, lines
}

// (h) The out file lists exactly the live asks of other units for this unit's live claims, sorted; it is written
// empty (a header only) and it is given to the directory's owner before the rename.
func TestReleaseReq_OutFileListsOnlyOtherUnitsAsksForOurClaims(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "nowhere-relreq-in")
	t.Setenv("NOWHERE_RELREQ_OUT", p)
	claims := map[string]appClaim{
		"com.zzz":    {Unit: unitA, At: t0},
		"com.aaa":    {Unit: unitA, At: t0},
		"com.lapsed": {Unit: unitA, At: t0 - claimTTL},
		"com.theirs": {Unit: unitB, At: t0},
		"com.old":    {Unit: unitA, At: t0},
	}
	m := map[string]releaseReq{
		"com.zzz":    {Unit: unitB, At: t0},
		"com.aaa":    {Unit: unitC, At: t0 - 10},
		"com.lapsed": {Unit: unitB, At: t0},            // our claim lapsed: nothing to let go of
		"com.theirs": {Unit: unitA, At: t0},            // our own ask, for another holder
		"com.old":    {Unit: unitB, At: t0 - claimTTL}, // the request lapsed
		"com.none":   {Unit: unitB, At: t0},            // nobody holds it
	}
	var chowned []string
	orig := chownFile
	t.Cleanup(func() { chownFile = orig })
	chownFile = func(name string, uid, gid int) error {
		chowned = append(chowned, name)
		st, err := os.Stat(dir)
		if err != nil {
			t.Fatal(err)
		}
		if sys, ok := st.Sys().(*syscall.Stat_t); ok && (uid != int(sys.Uid) || gid != int(sys.Gid)) {
			t.Errorf("chowned to %d:%d, want the directory's owner %d:%d", uid, gid, sys.Uid, sys.Gid)
		}
		return nil
	}
	writeReleaseAsksOut(m, claims, unitA, t0)
	head, lines := relreqLines(t, p)
	if !strings.HasPrefix(head, "#") {
		t.Fatalf("no header line: %q", head)
	}
	if want := []string{"com.aaa\t" + unitC, "com.zzz\t" + unitB}; !reflect.DeepEqual(lines, want) {
		t.Fatalf("got %q, want %q", lines, want)
	}
	if want := []string{p + ".tmp"}; !reflect.DeepEqual(chowned, want) {
		t.Fatalf("chowned %q, want only the tmp path %q, before the rename", chowned, want)
	}
	// Nothing stands any more: the file is rewritten as a header only, never left stale.
	writeReleaseAsksOut(nil, claims, unitA, t0)
	if head2, lines2 := relreqLines(t, p); head2 != head || len(lines2) != 0 {
		t.Fatalf("an empty request set left %q (header %q), want the header only", lines2, head2)
	}
	if len(chowned) != 2 || chowned[1] != p+".tmp" {
		t.Fatalf("the empty write was not given to the directory owner before the rename: %q", chowned)
	}
}

// (i) fileReleaseAsks skips paths, comments, spaces, bad and future times, and keeps the earliest duplicate.
func TestReleaseReq_FileAsksParseDefensively(t *testing.T) {
	now := time.Now().Unix()
	n := func(d int64) string { return strconv.FormatInt(now+d, 10) }
	p := filepath.Join(t.TempDir(), "nowhere-relreq.list")
	body := strings.Join([]string{
		"# pkg\tunix-seconds",
		"",
		"com.ok\t" + n(-100),
		"com.dup\t" + n(-50),
		"com.dup\t" + n(-500),
		"com.dup\t" + n(-20),
		"com.near.future\t" + n(200),
		"com.far.future\t" + n(10000),
		"com/evil\t" + n(-1),
		"com\\evil\t" + n(-1),
		"com evil\t" + n(-1),
		"com.notime",
		"com.empty\t",
		"com.letters\t12ab",
		"com.neg\t-5",
		"com.long\t1234567890123",
		"\t" + n(-1),
	}, "\n") + "\n"
	if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("NOWHERE_RELREQ_LIST", p)
	got := fileReleaseAsks()
	want := map[string]int64{"com.ok": now - 100, "com.dup": now - 500, "com.near.future": now + 200}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
	t.Setenv("NOWHERE_RELREQ_LIST", p+".absent")
	if got := fileReleaseAsks(); got != nil {
		t.Fatalf("an absent list gave %v", got)
	}
	t.Setenv("NOWHERE_RELREQ_LIST", "")
	if got := fileReleaseAsks(); got != nil {
		t.Fatalf("an unset list gave %v", got)
	}
	t.Setenv("NOWHERE_RELREQ_LIST", filepath.Dir(p)) // a directory: unreadable as a file
	if got := fileReleaseAsks(); got != nil {
		t.Fatalf("an unreadable list gave %v", got)
	}
}

// The count line names no package and counts what the out file would list.
func TestReleaseReq_LogLineCountsOnly(t *testing.T) {
	claims := map[string]appClaim{"com.mine": {Unit: unitA, At: t0}, "com.theirs": {Unit: unitB, At: t0}}
	idx := map[string]releaseReq{"com.theirs": {Unit: unitA, At: t0}, "com.mine": {Unit: unitB, At: t0}}
	got := asksLogLine("p", idx, claims, unitA, t0)
	if want := "push: profile " + logProfile("p") + " asks: 1 by this device, 1 for this device"; got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
	if strings.Contains(got, "com.") {
		t.Fatalf("the line names a package: %q", got)
	}
	if z := asksLogLine("p", nil, nil, unitA, t0); !strings.HasSuffix(z, " asks: 0 by this device, 0 for this device") {
		t.Fatalf("the empty line is %q", z)
	}
}

// A converge retry keeps the winner's request and this unit's ask, with its ask time.
func TestReleaseReq_ConvergeRetryKeepsBothHalves(t *testing.T) {
	now := time.Now().Unix()
	claims := map[string]appClaim{"com.b.held": {Unit: "unit-b", At: now}, "com.a.mine": {Unit: "unit-a", At: now - 5}}
	remote := chunkManifest{Asks: map[string]releaseReq{"com.a.mine": {Unit: "unit-c", At: now - 1}}}
	got := convergeRetakeAsks("", remote, claims, "unit-a", map[string]int64{"com.b.held": now - 30}, now)
	want := map[string]releaseReq{
		"com.b.held": {Unit: "unit-a", At: now - 30},
		"com.a.mine": {Unit: "unit-c", At: now - 1},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
	if sc := convergeRetakeAsks("#de", remote, claims, "unit-a", map[string]int64{"com.b.held": now - 30}, now); sc != nil {
		t.Fatalf("a scoped retry published asks: %v", sc)
	}
}

// RF-004: the first attempt lost the package to another unit's earlier request (first asker wins). That unit withdrew
// and published before this seal finished, so the retry over the newer head must publish this unit's ask, with its
// own ask time, rebuilt from the local list and not from the first attempt's filtered manifest.
func TestReleaseReq_RetryAfterFirstAskerWithdraws(t *testing.T) {
	origUnit := unitIDPath
	defer func() { unitIDPath = origUnit }()
	unitIDPath = filepath.Join(t.TempDir(), "unit-id")
	me := deviceUnitID()
	now := time.Now().Unix()
	local := map[string]int64{"com.h.held": now - 40}
	held := map[string]appClaim{"com.h.held": {Unit: "unit-holder", At: now - 10}}

	// The first attempt: another unit's live request already names the package, so this unit's ask is not written.
	first := releaseReqsToPublish(map[string]releaseReq{"com.h.held": {Unit: "unit-first", At: now - 50}}, me, local, held, now)
	if first["com.h.held"].Unit != "unit-first" {
		t.Fatalf("the first attempt did not keep the first asker: %v", first)
	}

	// The retake over the newer head: the first asker's request is gone, the holder's claim still stands.
	base := map[string]string{"com.a.x": crDigest("a")}
	wm := crManifest(base)
	wm.Claims = held
	wm.Asks = first
	rm := crManifest(base)
	rm.Claims = held
	c := &convergeRun{plan: &convergePlan{bsum: base}, local: base, walked: wm, old: crManifest(base), asks: local}
	rt, ok := c.retake(rm)
	if !ok {
		t.Fatal("the retake refused")
	}
	want := map[string]releaseReq{"com.h.held": {Unit: me, At: now - 40}}
	if !reflect.DeepEqual(rt.m.Asks, want) {
		t.Fatalf("the retry published %v, want %v", rt.m.Asks, want)
	}
}

// (j) End to end through real pushes: the bare vault publishes the ask and writes the holder's file; a scoped push
// publishes no asks and leaves the file alone (the TestClaims_AScopedSeal shape).
func TestReleaseReq_AScopedSealPublishesNoAsksAndLeavesTheFileAlone(t *testing.T) {
	fenceTestEnv(t)
	t.Setenv("NOWHERE_SEAL_FORCE", "1")
	origUnit := unitIDPath
	defer func() { unitIDPath = origUnit }()

	name, pass := "relreq-scoped", "relreq scoped passphrase"
	base := newHookStore(t, nil)
	createVault(base, name, pass)

	dir := t.TempDir()
	held := dir + "/held"
	claimsOut := dir + "/claims"
	list := dir + "/relreq.list"
	out := dir + "/relreq-in"
	t.Setenv("NOWHERE_HELD_LIST", held)
	t.Setenv("NOWHERE_CLAIMS_OUT", claimsOut)
	t.Setenv("NOWHERE_RELREQ_LIST", list)
	t.Setenv("NOWHERE_RELREQ_OUT", out)
	write := func(p, body string) {
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}

	// UNIT ONE holds com.theirs.
	unitIDPath = dir + "/unit-one"
	one := deviceUnitID()
	write(held, "com.theirs\n")
	sealDone()
	pushProfile(base, name, pass, seedDir(t, 2))

	// UNIT TWO asks unit one to let go of it.
	unitIDPath = dir + "/unit-two"
	two := deviceUnitID()
	if one == two {
		t.Fatal("the two units share an id")
	}
	askAt := time.Now().Unix() - 30
	write(held, "")
	write(list, "com.theirs\t"+strconv.FormatInt(askAt, 10)+"\n")
	sealDone()
	pushProfile(base, name, pass, seedDir(t, 3))
	m := headManifestOf(t, base, name, pass)
	if want := (releaseReq{Unit: two, At: askAt}); m.Asks["com.theirs"] != want || len(m.Asks) != 1 {
		t.Fatalf("the bare head's asks are %v, want com.theirs -> %v", m.Asks, want)
	}

	// UNIT ONE seals again: its file names the asking unit.
	unitIDPath = dir + "/unit-one"
	write(held, "com.theirs\n")
	write(list, "")
	sealDone()
	pushProfile(base, name, pass, seedDir(t, 4))
	_, lines := relreqLines(t, out)
	if want := []string{"com.theirs\t" + two}; !reflect.DeepEqual(lines, want) {
		t.Fatalf("the holder's request file lists %q, want %q", lines, want)
	}
	first, _ := os.ReadFile(out)

	// A SCOPED seal: no asks in its head, and the holder's file untouched.
	sealDone()
	pushProfile(base, name+"#de", pass, seedDir(t, 2))
	if dm := headManifestOf(t, base, name+"#de", pass); len(dm.Asks) != 0 {
		t.Errorf("a #de seal published %d ask(s): the index must have ONE home", len(dm.Asks))
	}
	after, err := os.ReadFile(out)
	if err != nil {
		t.Fatalf("the request file vanished after a scoped seal: %v", err)
	}
	if string(after) != string(first) {
		t.Fatalf("a #de seal rewrote the request file.\nbefore: %q\nafter:  %q", first, after)
	}
	if bm := headManifestOf(t, base, name, pass); len(bm.Asks) != 1 {
		t.Errorf("the bare head lost its asks after a scoped seal: %v", bm.Asks)
	}
}

// RF-001: the fields are checked as written, never trimmed. A malformed line is skipped, so an expired time with a
// trailing tab cannot win the earliest-time rule over a valid ask for the same package.
func TestReleaseReq_FileAsksRejectsPaddedFields(t *testing.T) {
	now := time.Now().Unix()
	n := func(d int64) string { return strconv.FormatInt(now+d, 10) }
	p := filepath.Join(t.TempDir(), "nowhere-relreq.list")
	body := strings.Join([]string{
		"com.dup\t" + n(-2*claimTTL) + "\t", // expired, with a trailing tab: malformed
		"com.dup\t" + n(-10),                // the valid ask
		" com.lead\t" + n(-1),               // a leading space in the name
		"com.trail\t" + n(-1) + " ",         // a trailing space after the time
		"com.tab\t\t" + n(-1),               // an empty field before the time
		"com.crlf\t" + n(-3) + "\r",         // a CRLF line end is the one end forgiven
	}, "\n") + "\n"
	if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("NOWHERE_RELREQ_LIST", p)
	want := map[string]int64{"com.dup": now - 10, "com.crlf": now - 3}
	if got := fileReleaseAsks(); !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}

// RF-002: a request withdrawn while this phone seals is not left in its file. A holds com.a.x and reads B's live
// request; B withdraws it and publishes first; A's converge retry lands over B's head. The head that landed, the
// holder's file and the one counts line must all agree that no request stands.
func TestReleaseReq_AWithdrawalThroughALandedRetryLeavesNoRequest(t *testing.T) {
	name := "relreq-withdrawn"
	ps, st := cvWorldFrom(t, name, "1", 2, cvSeed(t, name), "com.a.x", "com.b.y")
	r := &crRace{a: ps[0], b: ps[1], st: st}
	r.a.do(func() { r.key = strings.TrimPrefix(headKey(r.a.base, r.a.name, r.a.pass), "ref/") })
	dir := t.TempDir()
	write := func(p, body string) {
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	type files struct{ held, list, out, claims string }
	fa := files{dir + "/a.held", dir + "/a.list", dir + "/a.out", dir + "/a.claims"}
	fb := files{dir + "/b.held", dir + "/b.list", dir + "/b.out", dir + "/b.claims"}
	use := func(f files) {
		t.Setenv("NOWHERE_HELD_LIST", f.held)
		t.Setenv("NOWHERE_RELREQ_LIST", f.list)
		t.Setenv("NOWHERE_RELREQ_OUT", f.out)
		t.Setenv("NOWHERE_CLAIMS_OUT", f.claims)
	}
	write(fa.held, "com.a.x\n")
	write(fb.held, "")

	// A claims com.a.x.
	use(fa)
	r.a.change("com.a.x", "A0", "")
	if rf, l := r.a.sealIn("r1", ""); rf != "" {
		t.Fatalf("A's claim seal: %s\n%s", rf, l)
	}
	// B asks A to let go of it: h0 carries A's claim and B's request.
	use(fb)
	write(fb.list, "com.a.x\t"+strconv.FormatInt(time.Now().Unix()-30, 10)+"\n")
	r.b.login("")
	r.b.change("com.b.y", "B1", "")
	if rf, l := r.b.sealIn("r2", ""); rf != "" {
		t.Fatalf("B's ask seal: %s\n%s", rf, l)
	}
	h0 := r.b.headOf("")
	if m := headManifestOf(t, r.b.base, name, cvPass); len(m.Asks) != 1 {
		t.Fatalf("h0 holds asks %v, want B's request", m.Asks)
	}
	// A restores h0, so A's walk reads B's live request.
	use(fa)
	r.a.login("")
	// B withdraws its request and publishes first: hb carries no request.
	use(fb)
	write(fb.list, "")
	r.b.change("com.b.y", "B2", "")
	if rf, l := r.b.sealIn("r3", ""); rf != "" {
		t.Fatalf("B's withdrawal seal: %s\n%s", rf, l)
	}
	r.hb = r.b.headOf("")
	if m := headManifestOf(t, r.b.base, name, cvPass); len(m.Asks) != 0 {
		t.Fatalf("hb holds asks %v, want none", m.Asks)
	}
	r.set(h0)
	// A seals against h0; hb lands between A's plan and A's PUT, so A's retry rebuilds over hb.
	use(fa)
	r.a.change("com.a.x", "A1", "")
	rf, l := r.sealLosing(t, "r4")
	if rf != "" {
		t.Fatalf("A's retry did not land: %s\n%s", rf, l)
	}
	if !strings.Contains(l, "retry scope vault attempts=1 landed") {
		t.Fatalf("no landed retry:\n%s", l)
	}
	if m := headManifestOf(t, r.a.base, name, cvPass); len(m.Asks) != 0 {
		t.Fatalf("the landed head holds asks %v, want none", m.Asks)
	}
	hdr, lines := relreqLines(t, fa.out)
	if hdr == "" || len(lines) != 0 {
		t.Fatalf("A's request file lists %q after the withdrawal landed, want only the header", lines)
	}
	if c := strings.Count(l, " asks: "); c != 1 {
		t.Fatalf("%d asks line(s), want one:\n%s", c, l)
	}
	if !strings.Contains(l, " asks: 0 by this device, 0 for this device") {
		t.Fatalf("the asks line does not count the landed head:\n%s", l)
	}
}

// RF-003: a request that lapses while the seal publishes is not reported. The report reads the clock after
// publication, so the file and the count line agree with the request's real age, not with the age at seal start.
// The claims file's chown (writeClaimsOutNamed, which runs before the deferred report) moves the clock past expiry.
func TestReleaseReq_ARequestThatLapsesDuringTheSealIsNotReported(t *testing.T) {
	fenceTestEnv(t)
	t.Setenv("NOWHERE_SEAL_FORCE", "1")
	origUnit, origClock, origChown := unitIDPath, releaseClock, chownFile
	t.Cleanup(func() { unitIDPath, releaseClock, chownFile = origUnit, origClock, origChown })

	name, pass := "relreq-lapse", "relreq lapse passphrase"
	base := newHookStore(t, nil)
	createVault(base, name, pass)

	dir := t.TempDir()
	held, claimsOut, list, out := dir+"/held", dir+"/claims", dir+"/relreq.list", dir+"/relreq-in"
	t.Setenv("NOWHERE_HELD_LIST", held)
	t.Setenv("NOWHERE_CLAIMS_OUT", claimsOut)
	t.Setenv("NOWHERE_RELREQ_LIST", list)
	t.Setenv("NOWHERE_RELREQ_OUT", out)
	write := func(p, body string) {
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}

	// UNIT ONE holds com.theirs.
	unitIDPath = dir + "/unit-one"
	one := deviceUnitID()
	write(held, "com.theirs\n")
	sealDone()
	pushProfile(base, name, pass, seedDir(t, 2))

	// UNIT TWO asks for it, 6 s before the ask lapses.
	unitIDPath = dir + "/unit-two"
	two := deviceUnitID()
	if one == two {
		t.Fatal("the two units share an id")
	}
	now := time.Now().Unix()
	askAt := now - claimTTL + 6
	write(held, "")
	write(list, "com.theirs\t"+strconv.FormatInt(askAt, 10)+"\n")
	sealDone()
	pushProfile(base, name, pass, seedDir(t, 3))
	if m := headManifestOf(t, base, name, pass); m.Asks["com.theirs"] != (releaseReq{Unit: two, At: askAt}) {
		t.Fatalf("the ask was not published: %v", m.Asks)
	}

	// UNIT ONE seals while the request is still live; the clock crosses its expiry before the report.
	unitIDPath = dir + "/unit-one"
	write(held, "com.theirs\n")
	write(list, "")
	clock := now
	releaseClock = func() int64 { return clock }
	chownFile = func(n string, uid, gid int) error {
		if strings.HasPrefix(filepath.Base(n), filepath.Base(claimsOut)) {
			clock = askAt + claimTTL + 1
		}
		return nil
	}
	sealDone()
	pushProfile(base, name, pass, seedDir(t, 4))
	if clock != askAt+claimTTL+1 {
		t.Fatal("the claims file was never chowned: the clock did not move, so this test proves nothing")
	}
	if _, lines := relreqLines(t, out); len(lines) != 0 {
		t.Fatalf("the holder's request file lists %q: the request was %d s old at the report, past the %d s limit",
			lines, clock-askAt, claimTTL)
	}
}

// RF-004, end to end through a landed converge retry: C holds com.c.z, B asked for it first, and A asks too. A's
// first attempt reads B's request and keeps it (first asker wins). B withdraws and publishes before A's PUT, so A's
// retry rebuilds over B's head: it publishes A's own request with the ask time from A's list, and A's request file
// stays empty (A holds nothing).
func TestReleaseReq_ARetryPublishesAnAskTheFirstAttemptLost(t *testing.T) {
	crNoSleep(t)
	name := "relreq-retry-ask"
	ps, st := cvWorldFrom(t, name, "1", 3, cvSeed(t, name), "com.a.x", "com.b.y", "com.c.z")
	r := &crRace{a: ps[0], b: ps[1], st: st}
	holder := ps[2]
	r.a.do(func() { r.key = strings.TrimPrefix(headKey(r.a.base, r.a.name, r.a.pass), "ref/") })
	dir := t.TempDir()
	write := func(p, body string) {
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	type files struct{ held, list, out, claims string }
	mk := func(p string) files {
		return files{dir + "/" + p + ".held", dir + "/" + p + ".list", dir + "/" + p + ".out", dir + "/" + p + ".claims"}
	}
	fa, fb, fc := mk("a"), mk("b"), mk("c")
	use := func(f files) {
		t.Setenv("NOWHERE_HELD_LIST", f.held)
		t.Setenv("NOWHERE_RELREQ_LIST", f.list)
		t.Setenv("NOWHERE_RELREQ_OUT", f.out)
		t.Setenv("NOWHERE_CLAIMS_OUT", f.claims)
	}
	write(fa.held, "")
	write(fb.held, "")
	write(fc.held, "com.c.z\n")

	// C claims com.c.z.
	use(fc)
	holder.change("com.c.z", "C0", "")
	if rf, l := holder.sealIn("r1", ""); rf != "" {
		t.Fatalf("C's claim seal: %s\n%s", rf, l)
	}
	// B asks C to let go of it: h0 carries C's claim and B's request.
	use(fb)
	write(fb.list, "com.c.z\t"+strconv.FormatInt(time.Now().Unix()-50, 10)+"\n")
	r.b.login("")
	r.b.change("com.b.y", "B1", "")
	if rf, l := r.b.sealIn("r2", ""); rf != "" {
		t.Fatalf("B's ask seal: %s\n%s", rf, l)
	}
	h0 := r.b.headOf("")
	// A restores h0, so A's walk reads B's live request.
	use(fa)
	r.a.login("")
	// B withdraws its request and publishes first: hb carries C's claim and no request.
	use(fb)
	write(fb.list, "")
	r.b.change("com.b.y", "B2", "")
	if rf, l := r.b.sealIn("r3", ""); rf != "" {
		t.Fatalf("B's withdrawal seal: %s\n%s", rf, l)
	}
	r.hb = r.b.headOf("")
	if m := headManifestOf(t, r.b.base, name, cvPass); len(m.Asks) != 0 || m.Claims["com.c.z"].Unit == "" {
		t.Fatalf("hb holds asks %v and claims %v, want C's claim and no request", m.Asks, m.Claims)
	}
	r.set(h0)
	// A asks too, and seals against h0; hb lands between A's plan and A's PUT, so A's retry rebuilds over hb.
	use(fa)
	askAt := time.Now().Unix() - 40
	write(fa.list, "com.c.z\t"+strconv.FormatInt(askAt, 10)+"\n")
	r.a.change("com.a.x", "A1", "")
	rf, l := r.sealLosing(t, "r4")
	if rf != "" {
		t.Fatalf("A's retry did not land: %s\n%s", rf, l)
	}
	if !strings.Contains(l, "retry scope vault attempts=1 landed") {
		t.Fatalf("no landed retry:\n%s", l)
	}
	var unitA string
	r.a.do(func() { unitA = deviceUnitID() })
	m := headManifestOf(t, r.a.base, name, cvPass)
	if got, want := m.Asks, (map[string]releaseReq{"com.c.z": {Unit: unitA, At: askAt}}); !reflect.DeepEqual(got, want) {
		t.Fatalf("the landed head holds asks %v, want %v\n%s", got, want, l)
	}
	if !strings.Contains(l, " asks: 1 by this device, 0 for this device") {
		t.Fatalf("the asks line does not count A's request in the landed head:\n%s", l)
	}
}
