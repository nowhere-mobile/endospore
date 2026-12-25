package main

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// NWP-20261122-09 (backlog: An issue report's logs sections keep only the last 299 lines of each log, ...): the `in`
// op's restores and od_parked_report write $STATE/signin-summary.<uid>, and an in-session issue report carries it as
// signin_* status keys, digits only, for its own uid only, never at the gate.

var signinSummaryDigits = regexp.MustCompile(`^[0-9]+$`)

// signinSummaryCounters sets the restore's cache counters for one test, and the store counters to values no other
// field of a fixture holds (signinSummaryTrace), and the restore split's counters to 0, and puts them back after it.
func signinSummaryCounters(t *testing.T, hits, miss int64) {
	t.Helper()
	h0, m0 := atomic.LoadInt64(&chunkHits), atomic.LoadInt64(&chunkMiss)
	g0, c0 := atomic.LoadInt64(&traceGetN), atomic.LoadInt64(&traceCapN)
	atomic.StoreInt64(&chunkHits, hits)
	atomic.StoreInt64(&chunkMiss, miss)
	atomic.StoreInt64(&traceGetN, 21)
	atomic.StoreInt64(&traceCapN, 2)
	signinSplitCounters(t)
	signinMSReset(t)
	t.Cleanup(func() {
		atomic.StoreInt64(&chunkHits, h0)
		atomic.StoreInt64(&chunkMiss, m0)
		atomic.StoreInt64(&traceGetN, g0)
		atomic.StoreInt64(&traceCapN, c0)
	})
}

// signinSplitAll is the restore split's six counters (restore_split.go), in the scope line's order.
var signinSplitAll = []*int64{&restoreFetchedBytes, &restoreWaitNs, &restoreWriteNs,
	&restoreUnfetchedPkgs, &restoreUnfetchedBytes, &restoreUnfetchedChunks}

// signinSplitCounters sets the six restore split counters to 0 for one test and puts them back after it.
func signinSplitCounters(t *testing.T) {
	t.Helper()
	saved := make([]int64, len(signinSplitAll))
	for i, c := range signinSplitAll {
		saved[i] = atomic.LoadInt64(c)
		atomic.StoreInt64(c, 0)
	}
	t.Cleanup(func() {
		for i, c := range signinSplitAll {
			atomic.StoreInt64(c, saved[i])
		}
	})
}

// signinSplitReset is signinSplitCounters plus cdcRestoreProg's two seams and no chunk cache, all put back after it.
func signinSplitReset(t *testing.T) {
	t.Helper()
	signinSplitCounters(t)
	fetchFn, untarFn, cache := cdcFetchChunk, cdcUntar, chunkCacheDir
	chunkCacheDir = ""
	t.Cleanup(func() {
		cdcFetchChunk, cdcUntar, chunkCacheDir = fetchFn, untarFn, cache
	})
}

// signinSplitZero adds the six restore split keys of each scope, at 0, to want.
func signinSplitZero(want map[string]string, scopes ...string) map[string]string {
	for _, s := range scopes {
		for _, k := range []string{"fetched_bytes", "wait_ms", "write_ms", "unfetched_pkgs", "unfetched_bytes", "unfetched_chunks"} {
			want["signin_"+s+"_"+k] = "0"
		}
	}
	return want
}

// signinSummarySplit0 is the restore split's fields of a line written with its six counters at 0.
const signinSummarySplit0 = " fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0"

// signinSummaryTrace is the store and split fields of a line signinSummaryAppend writes under signinSummaryCounters.
const signinSummaryTrace = " store_reads=21 cap_calls=2" + signinSummarySplit0

func signinSummaryRead(t *testing.T, p string) string {
	t.Helper()
	b, err := os.ReadFile(p)
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	return string(b)
}

func signinSummaryPlant(t *testing.T, dir, name, body string) string {
	t.Helper()
	p := filepath.Join(dir, name)
	if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestSigninSummaryAppendEachPhase(t *testing.T) {
	signinSummaryCounters(t, 3, 4)
	m := chunkManifest{Chunks: []string{"a", "b", "c", "d", "e", "f", "g"}}
	for phase, scope := range map[string]string{"apps": "vault", "secure": "de", "appcode": "apps", "accounts": "sys"} {
		p := filepath.Join(t.TempDir(), "signin-summary.10")
		t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
		t.Setenv("NOWHERE_PHASE", phase)
		signinSummaryAppend(m, 1234, 0)
		want := "v=1 scope=" + scope + " ms=1234 chunks=7 cached=3 fetched=4 heal_ms=0" + signinSummaryTrace + "\n"
		if got := signinSummaryRead(t, p); got != want {
			t.Errorf("phase %s: %q, want %q", phase, got, want)
		}
		if fi, err := os.Stat(p); err != nil || fi.Mode().Perm() != 0o600 {
			t.Errorf("phase %s: mode %v (%v), want 0600", phase, fi, err)
		}
	}
	// A non-media phase never carries the share extras, even for a head with an index.
	p := filepath.Join(t.TempDir(), "signin-summary.10")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
	t.Setenv("NOWHERE_PHASE", "apps")
	signinSummaryAppend(chunkManifest{Chunks: []string{"a"}, Ess: map[string]essRegion{"DCIM/a": {S: 0, E: 1, Size: 5}}}, 1, 0)
	if got := signinSummaryRead(t, p); got != "v=1 scope=vault ms=1 chunks=1 cached=3 fetched=4 heal_ms=0"+signinSummaryTrace+"\n" {
		t.Errorf("vault with an index: %q, want no extras", got)
	}
}

func TestSigninSummaryAppendMedia(t *testing.T) {
	signinSummaryCounters(t, 1, 2)
	t.Setenv("NOWHERE_PHASE", "media")
	m := chunkManifest{
		Chunks: []string{"c0", "c1", "c2"},
		Ess: map[string]essRegion{
			"DCIM/Camera/a.jpg":     {S: 0, E: 1, Size: 1000},
			"Download/f.pdf":        {S: 1, E: 2, Size: 200},
			"Android/data/com.x/db": {S: 2, E: 3, Size: 30},
		},
	}
	p := filepath.Join(t.TempDir(), "signin-summary.10")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
	signinSummaryAppend(m, 88000, 0)
	uf, ub, of, ob, _ := mediaUserShare(m)
	if uf != 2 || ub != 1200 || of != 1 || ob != 30 {
		t.Fatalf("mediaUserShare = %d %d %d %d, want 2 1200 1 30", uf, ub, of, ob)
	}
	want := "v=1 scope=media ms=88000 chunks=3 cached=1 fetched=2 heal_ms=0" + signinSummaryTrace + " user_files=2 user_bytes=1200 other_files=1 other_bytes=30\n"
	if got := signinSummaryRead(t, p); got != want {
		t.Errorf("media: %q, want %q", got, want)
	}

	p = filepath.Join(t.TempDir(), "signin-summary.10")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
	signinSummaryAppend(chunkManifest{Chunks: []string{"c0"}}, 5, 0)
	if got := signinSummaryRead(t, p); got != "v=1 scope=media ms=5 chunks=1 cached=1 fetched=2 heal_ms=0"+signinSummaryTrace+" indexed=0\n" {
		t.Errorf("media without an index: %q, want indexed=0", got)
	}
}

func TestSigninSummaryAppendWritesNothing(t *testing.T) {
	signinSummaryCounters(t, 0, 0)
	m := chunkManifest{Chunks: []string{"a"}}
	for _, phase := range []string{"", "vault", "restore", "de", "sys", "APPS", "apps "} {
		d := t.TempDir()
		t.Setenv("NOWHERE_SIGNIN_SUMMARY", filepath.Join(d, "signin-summary.10"))
		t.Setenv("NOWHERE_PHASE", phase)
		signinSummaryAppend(m, 1, 0)
		if ents, _ := os.ReadDir(d); len(ents) != 0 {
			t.Errorf("phase %q wrote %d file(s), want none", phase, len(ents))
		}
	}
	t.Setenv("NOWHERE_PHASE", "apps")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", "")
	signinSummaryAppend(m, 1, 0) // nothing to check but that it does not panic or write into the cwd
	d := t.TempDir()
	t.Chdir(d)
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", "signin-summary.10")
	signinSummaryAppend(m, 1, 0)
	if ents, _ := os.ReadDir(d); len(ents) != 0 {
		t.Errorf("a relative path wrote %d file(s), want none", len(ents))
	}
}

func TestSigninSummaryAppendTwoLines(t *testing.T) {
	signinSummaryCounters(t, 0, 9)
	p := filepath.Join(t.TempDir(), "signin-summary.10")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
	t.Setenv("NOWHERE_PHASE", "apps")
	signinSummaryAppend(chunkManifest{Chunks: []string{"a"}}, 10, 0)
	t.Setenv("NOWHERE_PHASE", "secure")
	signinSummaryAppend(chunkManifest{Chunks: []string{"a", "b"}}, 20, 0)
	want := "v=1 scope=vault ms=10 chunks=1 cached=0 fetched=9 heal_ms=0" + signinSummaryTrace + "\nv=1 scope=de ms=20 chunks=2 cached=0 fetched=9 heal_ms=0" + signinSummaryTrace + "\n"
	if got := signinSummaryRead(t, p); got != want {
		t.Errorf("two appends: %q, want %q", got, want)
	}
	// And the reader takes what the writer wrote.
	got := signinSummaryStatus(p)
	if got["signin_vault_ms"] != "10" || got["signin_de_chunks"] != "2" || got["signin_summary"] != "" {
		t.Errorf("read back: %v", got)
	}
}

const signinSummaryFull = "v=1 scope=vault ms=61000 chunks=900 cached=12 fetched=888 heal_ms=7000 store_reads=901 cap_calls=4 fetched_bytes=3100000000 wait_ms=250000 write_ms=61001 unfetched_pkgs=2 unfetched_bytes=7000 unfetched_chunks=90\n" +
	"v=1 scope=de ms=4000 chunks=40 cached=1 fetched=39 heal_ms=500 store_reads=41 cap_calls=3 fetched_bytes=41000000 wait_ms=1200 write_ms=2100 unfetched_pkgs=1 unfetched_bytes=300 unfetched_chunks=4\n" +
	"v=1 scope=media ms=88000 chunks=1700 cached=0 fetched=1700 heal_ms=0 store_reads=1702 cap_calls=6 fetched_bytes=1800000000 wait_ms=70000 write_ms=9000 unfetched_pkgs=3 unfetched_bytes=800 unfetched_chunks=5 user_files=310 user_bytes=1700000000 other_files=55 other_bytes=90000000\n" +
	"v=1 scope=apps ms=9000 chunks=120 cached=100 fetched=20 heal_ms=0 store_reads=22 cap_calls=5 fetched_bytes=150000000 wait_ms=5000 write_ms=3000 unfetched_pkgs=6 unfetched_bytes=410000000 unfetched_chunks=55\n" +
	"v=1 scope=sys ms=700 chunks=3 cached=0 fetched=3 heal_ms=0 store_reads=8 cap_calls=1 fetched_bytes=90000 wait_ms=30 write_ms=20 unfetched_pkgs=7 unfetched_bytes=900 unfetched_chunks=8\n" +
	"v=1 parked apps=14 ce_kib=812000 de_kib=4100\n" +
	"v=1 phase=reap ms=25000\n" +
	"v=1 phase=reown ms=30000\n" +
	"v=1 phase=reown ms=2000\n" +
	"v=1 phase=acct ms=1500\n" +
	"v=1 phase=reown ms=45000\n" +
	"v=1 phase=reap ms=60000\n" +
	"v=1 phase=in ms=320000\n"

// signinSummaryFullKeys is every key signinSummaryFull gives.
var signinSummaryFullKeys = map[string]string{
	"signin_vault_ms": "61000", "signin_vault_chunks": "900", "signin_vault_cached": "12", "signin_vault_fetched": "888",
	"signin_vault_store_reads": "901", "signin_vault_cap_calls": "4",
	"signin_de_ms": "4000", "signin_de_chunks": "40", "signin_de_cached": "1", "signin_de_fetched": "39",
	"signin_de_store_reads": "41", "signin_de_cap_calls": "3",
	"signin_media_ms": "88000", "signin_media_chunks": "1700", "signin_media_cached": "0", "signin_media_fetched": "1700",
	"signin_media_store_reads": "1702", "signin_media_cap_calls": "6",
	"signin_media_user_files": "310", "signin_media_user_bytes": "1700000000",
	"signin_media_other_files": "55", "signin_media_other_bytes": "90000000", "signin_media_indexed": "1",
	"signin_apps_ms": "9000", "signin_apps_chunks": "120", "signin_apps_cached": "100", "signin_apps_fetched": "20",
	"signin_apps_store_reads": "22", "signin_apps_cap_calls": "5",
	"signin_sys_ms": "700", "signin_sys_chunks": "3", "signin_sys_cached": "0", "signin_sys_fetched": "3",
	"signin_sys_store_reads": "8", "signin_sys_cap_calls": "1",
	"signin_vault_fetched_bytes": "3100000000", "signin_vault_wait_ms": "250000", "signin_vault_write_ms": "61001",
	"signin_vault_unfetched_pkgs": "2", "signin_vault_unfetched_bytes": "7000", "signin_vault_unfetched_chunks": "90",
	"signin_de_fetched_bytes": "41000000", "signin_de_wait_ms": "1200", "signin_de_write_ms": "2100",
	"signin_de_unfetched_pkgs": "1", "signin_de_unfetched_bytes": "300", "signin_de_unfetched_chunks": "4",
	"signin_media_fetched_bytes": "1800000000", "signin_media_wait_ms": "70000", "signin_media_write_ms": "9000",
	"signin_media_unfetched_pkgs": "3", "signin_media_unfetched_bytes": "800", "signin_media_unfetched_chunks": "5",
	"signin_apps_fetched_bytes": "150000000", "signin_apps_wait_ms": "5000", "signin_apps_write_ms": "3000",
	"signin_apps_unfetched_pkgs": "6", "signin_apps_unfetched_bytes": "410000000", "signin_apps_unfetched_chunks": "55",
	"signin_sys_fetched_bytes": "90000", "signin_sys_wait_ms": "30", "signin_sys_write_ms": "20",
	"signin_sys_unfetched_pkgs": "7", "signin_sys_unfetched_bytes": "900", "signin_sys_unfetched_chunks": "8",
	"signin_parked_apps": "14", "signin_parked_ce_kib": "812000", "signin_parked_de_kib": "4100",
	"signin_heal_ms": "7500", // vault plus #de
	"signin_in_ms":   "320000",
	"signin_reap_ms": "85000", "signin_reown_ms": "77000", "signin_acct_ms": "1500",
}

func TestSigninSummaryStatusFull(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "signin-summary.10", signinSummaryFull))
	want := signinSummaryFullKeys
	if len(got) != len(want) {
		t.Errorf("%d keys %v, want %d", len(got), got, len(want))
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	for k, v := range got {
		if !strings.HasPrefix(k, "signin_") || !signinSummaryDigits.MatchString(v) {
			t.Errorf("%s = %q: every key is signin_* and every value digits only", k, v)
		}
	}
	// Without a trailing newline too.
	if g := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", strings.TrimSuffix(signinSummaryFull, "\n"))); len(g) != len(want) {
		t.Errorf("no trailing newline: %d keys, want %d", len(g), len(want))
	}
}

// NWP-20261130-08: ms holds the restore less its heal, and heal_ms the heal, whole and exact.
func TestSigninSummaryAppendHeal(t *testing.T) {
	signinSummaryCounters(t, 3, 4)
	m := chunkManifest{Chunks: []string{"a"}}
	t.Setenv("NOWHERE_PHASE", "apps")
	for _, c := range []struct {
		rest, heal int64
		want       string
	}{
		{100, 30, "v=1 scope=vault ms=70 chunks=1 cached=3 fetched=4 heal_ms=30" + signinSummaryTrace + "\n"},
		{100, 100, "v=1 scope=vault ms=0 chunks=1 cached=3 fetched=4 heal_ms=100" + signinSummaryTrace + "\n"},
		{100, 130, "v=1 scope=vault ms=0 chunks=1 cached=3 fetched=4 heal_ms=130" + signinSummaryTrace + "\n"},
	} {
		p := filepath.Join(t.TempDir(), "signin-summary.10")
		t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
		signinSummaryAppend(m, c.rest, c.heal)
		if got := signinSummaryRead(t, p); got != c.want {
			t.Errorf("rest %d heal %d: %q, want %q", c.rest, c.heal, got, c.want)
		}
		if got := signinSummaryStatus(p); got["signin_summary"] != "" {
			t.Errorf("rest %d heal %d: the reader refused the writer's line: %v", c.rest, c.heal, got)
		}
	}
}

// The header's sum adds each scope's ms and signin_heal_ms: from what the writer wrote, the heal counts once.
func TestSigninSummaryHealCountsOnce(t *testing.T) {
	signinSummaryCounters(t, 0, 0)
	p := filepath.Join(t.TempDir(), "signin-summary.10")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
	m := chunkManifest{Chunks: []string{"a"}}
	t.Setenv("NOWHERE_PHASE", "apps")
	signinSummaryAppend(m, 1000, 300)
	t.Setenv("NOWHERE_PHASE", "secure")
	signinSummaryAppend(m, 200, 50)
	got := signinSummaryStatus(p)
	if got["signin_vault_ms"] != "700" || got["signin_de_ms"] != "150" || got["signin_heal_ms"] != "350" {
		t.Errorf("vault %q de %q heal %q, want 700, 150, 350 (700 + 150 + 350 = the restores' 1200)",
			got["signin_vault_ms"], got["signin_de_ms"], got["signin_heal_ms"])
	}
}

func TestSigninSummaryStatusHeal(t *testing.T) {
	// A later line of a scope replaces the earlier line's heal, as it does every other key of that scope.
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 scope=vault ms=1 chunks=1 cached=1 fetched=0 heal_ms=5 store_reads=1 cap_calls=1 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"+
			"v=1 scope=de ms=1 chunks=1 cached=1 fetched=0 heal_ms=7 store_reads=1 cap_calls=1 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"+
			"v=1 scope=vault ms=1 chunks=1 cached=1 fetched=0 heal_ms=9 store_reads=3 cap_calls=2 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"))
	if got["signin_heal_ms"] != "16" {
		t.Errorf("signin_heal_ms = %q, want 16 (the vault's last 9 plus #de's 7)", got["signin_heal_ms"])
	}
	if got["signin_vault_store_reads"] != "3" || got["signin_vault_cap_calls"] != "2" {
		t.Errorf("vault reads %q caps %q, want the later line's 3 and 2", got["signin_vault_store_reads"], got["signin_vault_cap_calls"])
	}
	// A scope line with no heal still says 0.
	got = signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 scope=sys ms=1 chunks=1 cached=1 fetched=0 heal_ms=0 store_reads=1 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"))
	if v, ok := got["signin_heal_ms"]; !ok || v != "0" {
		t.Errorf("a scope line with no heal: signin_heal_ms = %q (%v), want 0", v, ok)
	}
	// No scope line at all gives no heal key; a phase line gives only its own key.
	got = signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 parked apps=3 size=unknown\nv=1 phase=acct ms=4\n"))
	want := map[string]string{"signin_parked_apps": "3", "signin_acct_ms": "4"}
	if len(got) != len(want) || got["signin_parked_apps"] != "3" || got["signin_acct_ms"] != "4" {
		t.Errorf("no scope line: %v, want %v", got, want)
	}
}

// restoreHeal times its heal, a scope that still defers reports no time, and a fixture restore's line carries it: the
// scope's ms and the heal add to the restore's whole time, and the store fields are the process's counters.
func TestSigninSummaryRestoreHealTime(t *testing.T) {
	state := healTestEnv(t)
	base := newHTTPStore(t)
	name, pass := "signin-summary-heal", "signin summary heal horse battery"
	createVault(base, name, pass)
	rel := "app.maps/files/maps/region.mwm"
	m := preGateHead(t, base, name, pass, rel, bytes.Repeat([]byte("SIGNIN-HEAL-TIME"), 5000), 0o644, time.Unix(1700000000, 0))
	dk := resolveDK(base, name, pass, nil)

	const delay = 80 * time.Millisecond
	orig := healFetchChunk
	healFetchChunk = func(b string, key []byte, version int, h string) ([]byte, error) {
		time.Sleep(delay)
		return orig(b, key, version, h)
	}
	t.Cleanup(func() { healFetchChunk = orig })

	cStart := time.Now()
	hr := restoreHeal(base, dk, m, t.TempDir(), name, pass, state)
	restMs := time.Since(cStart).Milliseconds()
	if hr.fetched != 1 || hr.ms < delay.Milliseconds() {
		t.Fatalf("vault: fetched %d in %d ms, want 1 file in at least %d ms", hr.fetched, hr.ms, delay.Milliseconds())
	}
	if hm := restoreHeal(base, dk, m, t.TempDir(), name+"#media", pass, state); hm.ms != 0 {
		t.Errorf("#media still defers: heal time %d, want 0", hm.ms)
	}

	p := filepath.Join(t.TempDir(), "signin-summary.10")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
	t.Setenv("NOWHERE_PHASE", "apps")
	signinSummaryAppend(m, restMs, hr.ms)
	got := signinSummaryStatus(p)
	if got["signin_heal_ms"] != strconv.FormatInt(hr.ms, 10) || got["signin_vault_ms"] != strconv.FormatInt(restMs-hr.ms, 10) {
		t.Errorf("heal %q vault %q, want %d and %d", got["signin_heal_ms"], got["signin_vault_ms"], hr.ms, restMs-hr.ms)
	}
	if got["signin_vault_store_reads"] != strconv.FormatInt(atomic.LoadInt64(&traceGetN), 10) ||
		got["signin_vault_cap_calls"] != strconv.FormatInt(atomic.LoadInt64(&traceCapN), 10) {
		t.Errorf("reads %q caps %q, want the process's %d and %d", got["signin_vault_store_reads"], got["signin_vault_cap_calls"],
			atomic.LoadInt64(&traceGetN), atomic.LoadInt64(&traceCapN))
	}
}

// A batch /caps POST is a cap call: the normal restore's caps come through prefetchReadCapsOK since NWP-20261128-21.
func TestSigninSummaryPrefetchCountsCapCalls(t *testing.T) {
	resetCapReadCache(t)
	capReadGateway(t)
	c0 := atomic.LoadInt64(&traceCapN)
	prefetchReadCaps([]string{"k1", "k2"})
	if n := atomic.LoadInt64(&traceCapN) - c0; n != 1 {
		t.Errorf("one batch: %d cap call(s), want 1", n)
	}
	keys := make([]string, 513) // the prefetch's batch is 512
	for i := range keys {
		keys[i] = "b" + strconv.Itoa(i)
	}
	c0 = atomic.LoadInt64(&traceCapN)
	prefetchReadCaps(keys)
	if n := atomic.LoadInt64(&traceCapN) - c0; n != 2 {
		t.Errorf("513 keys: %d cap call(s), want 2", n)
	}
}

// The 39 lines a sign-in writes, every field at its widest, fit the reader's bound and read back. NWP-20261228-13: with
// the eight tail_<step> lines the widest file is over the old bound of 4096, so this test fails under it.
func TestSigninSummaryWidestFits(t *testing.T) {
	n := "999999999999"
	b15 := "999999999999999"
	wide := "ms=" + n + " chunks=" + n + " cached=" + n + " fetched=" + n + " heal_ms=" + n + " store_reads=" + n + " cap_calls=" + n +
		" fetched_bytes=" + b15 + " wait_ms=" + n + " write_ms=" + n + " unfetched_pkgs=" + n + " unfetched_bytes=" + b15 + " unfetched_chunks=" + n
	var b strings.Builder
	for _, s := range []string{"vault", "de", "apps", "sys"} {
		b.WriteString("v=1 scope=" + s + " " + wide + "\n")
	}
	b.WriteString("v=1 scope=media " + wide + " user_files=" + n + " user_bytes=999999999999999 other_files=" + n + " other_bytes=999999999999999" +
		" split=1 bg_files=" + n + " bg_bytes=" + b15 + " pre_other_files=" + n + " pre_other_bytes=" + b15 + "\n") // NWP-20261217-03
	b.WriteString("v=1 parked apps=999999999 ce_kib=" + n + " de_kib=" + n + "\n")
	// NWP-20261211-16: the gate's three. NWP-20261226-10: the restore's three sub-steps, in_vault, in_lanes and in_tail.
	// NWP-20261228-13: the landing tail's eight steps.
	for _, w := range append([]string{"in", "reap", "reap", "reown", "reown", "reown", "acct", "home", "create", "switch", "in_vault", "in_lanes", "in_tail"},
		signinSummaryTailWords...) {
		b.WriteString("v=1 phase=" + w + " ms=" + n + " procs=" + n + "\n") // NWP-20261224-10: procs on every phase line
	}
	n9 := "999999999" // NWP-20261208-01: the #apps index count and the last #apps seal's record
	b.WriteString("v=1 appsindex pkgs=" + n9 + "\n")
	b.WriteString("v=1 appsseal stored=" + n9 + " dormant=" + n9 + " adopted=" + n9 + " carried=" + n9 + " dropped=" + n9 +
		" published=" + n9 + " lost=" + n9 + " vanished=" + n9 + " guard=refused\n")
	b.WriteString("v=1 recbase kind=call rows=" + n9 + " dup=" + n9 + " field_bytes=" + n + " table_bytes=" + n + "\n") // NWP-20261217-05
	// NWP-20261224-02: the sms and mms base tables' lines.
	b.WriteString("v=1 recbase kind=sms rows=" + n9 + " dup=" + n9 + " field_bytes=" + n + " table_bytes=" + n + "\n")
	b.WriteString("v=1 recbase kind=mms rows=" + n9 + " dup=" + n9 + " field_bytes=" + n + " media=" + n + " table_bytes=" + n +
		" media_msgs=" + n9 + " part_files=" + n9 + " part_bytes=lt256k part_max=lt256m\n") // NWP-20270103-01: the widest tail
	// NWP-20261225-06: the contacts base table's line.
	b.WriteString("v=1 recbase kind=contact rows=" + n9 + " unminted=" + n9 + " multi=" + n9 + " deleted=" + n9 + " dup=" + n9 +
		" synced=" + n9 + " field_bytes=" + n + " table_bytes=" + n + "\n")
	b.WriteString("v=1 recbase kind=event rows=" + n9 + " nouid=" + n9 + " deleted=" + n9 + " dup=" + n9 + " synced=" + n9 +
		" field_bytes=" + n + " table_bytes=" + n + "\n") // NWP-20261225-08: the calendar's base table
	// NWP-20261218-11: the three mem phases and the daemon's hwm.
	for _, p := range []string{"gate", "start", "home"} {
		b.WriteString("v=1 mem phase=" + p + " avail_kib=" + n + " swap_used_kib=" + n + "\n")
	}
	b.WriteString("v=1 mem daemon_hwm_kib=" + n + "\n")
	b.WriteString("v=1 est lo=" + n + " hi=" + n + " n=999\n") // NWP-20270102-17: the sign-in estimate at its widest
	// NWP-20270106-06: the five kept sign-ins, 230 bytes each.
	hist := "ver=9999.9999.9999 home=" + n
	for _, w := range signinHistPhases {
		hist += " " + w + "=" + n
	}
	for i := 0; i < signinSamplesPerUnit; i++ {
		l := fmt.Sprintf("v=1 hist i=%d %s\n", i, hist)
		if len(l) != 230 {
			t.Fatalf("a widest hist line is %d bytes, want 230", len(l))
		}
		b.WriteString(l)
	}
	if b.Len() > signinSummaryMaxBytes {
		t.Fatalf("the widest file is %d bytes, over the reader's %d", b.Len(), signinSummaryMaxBytes)
	}
	if b.Len() <= 4096 || strings.Count(b.String(), "\n") != 44 { // NWP-20261228-13: the old bound no longer holds it
		t.Fatalf("the widest file is %d bytes in %d lines, want over 4096 in 44", b.Len(), strings.Count(b.String(), "\n"))
	}
	if got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "e", b.String())); got["signin_est_lo_ms"] != n ||
		got["signin_est_hi_ms"] != n || got["signin_est_n"] != "999" {
		t.Errorf("the widest file: est lo %q hi %q n %q", got["signin_est_lo_ms"], got["signin_est_hi_ms"], got["signin_est_n"])
	}
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", b.String()))
	if got["signin_summary"] != "" || got["signin_reown_ms"] != "2999999999997" || got["signin_heal_ms"] != "4999999999995" {
		t.Errorf("the widest file: unreadable %q reown %q heal %q", got["signin_summary"], got["signin_reown_ms"], got["signin_heal_ms"])
	}
	if got["signin_media_unfetched_bytes"] != b15 || got["signin_vault_fetched_bytes"] != b15 || got["signin_sys_write_ms"] != n {
		t.Errorf("the widest file: media unfetched_bytes %q vault fetched_bytes %q sys write_ms %q", got["signin_media_unfetched_bytes"],
			got["signin_vault_fetched_bytes"], got["signin_sys_write_ms"])
	}
	if got["signin_media_split"] != "1" || got["signin_media_bg_bytes"] != b15 || got["signin_media_pre_other_files"] != n {
		t.Errorf("the widest file: media split %q bg_bytes %q pre_other_files %q", got["signin_media_split"],
			got["signin_media_bg_bytes"], got["signin_media_pre_other_files"])
	}
	t.Logf("the widest file: %d bytes of %d", b.Len(), signinSummaryMaxBytes)
	if got["signin_home_ms"] != n || got["signin_create_ms"] != n || got["signin_switch_ms"] != n {
		t.Errorf("the widest file: home %q create %q switch %q", got["signin_home_ms"], got["signin_create_ms"], got["signin_switch_ms"])
	}
	if got["signin_apps_index_pkgs"] != n9 || got["lastseal_apps_vanished"] != n9 || got["lastseal_apps_guard"] != "refused" {
		t.Errorf("the widest file: apps index %q lastseal vanished %q guard %q", got["signin_apps_index_pkgs"],
			got["lastseal_apps_vanished"], got["lastseal_apps_guard"])
	}
	if got["signin_recbase_call_dup"] != n9 || got["signin_recbase_call_table_bytes"] != n {
		t.Errorf("the widest file: recbase dup %q table_bytes %q", got["signin_recbase_call_dup"], got["signin_recbase_call_table_bytes"])
	}
	if got["signin_recbase_sms_dup"] != n9 || got["signin_recbase_sms_table_bytes"] != n || got["signin_recbase_mms_media"] != n ||
		got["signin_recbase_mms_table_bytes"] != n {
		t.Errorf("the widest file: recbase sms dup %q table_bytes %q, mms media %q table_bytes %q", got["signin_recbase_sms_dup"],
			got["signin_recbase_sms_table_bytes"], got["signin_recbase_mms_media"], got["signin_recbase_mms_table_bytes"])
	}
	if got["signin_recbase_mms_media_msgs"] != n9 || got["signin_recbase_mms_part_files"] != n9 ||
		got["signin_recbase_mms_part_bytes"] != "lt256k" || got["signin_recbase_mms_part_max"] != "lt256m" {
		t.Errorf("the widest file: recbase mms media_msgs %q part_files %q part_bytes %q part_max %q", got["signin_recbase_mms_media_msgs"],
			got["signin_recbase_mms_part_files"], got["signin_recbase_mms_part_bytes"], got["signin_recbase_mms_part_max"])
	}
	if got["signin_recbase_contact_synced"] != n9 || got["signin_recbase_contact_table_bytes"] != n {
		t.Errorf("the widest file: recbase contact synced %q table_bytes %q", got["signin_recbase_contact_synced"],
			got["signin_recbase_contact_table_bytes"])
	}
	if got["signin_recbase_event_synced"] != n9 || got["signin_recbase_event_table_bytes"] != n {
		t.Errorf("the widest file: recbase event synced %q table_bytes %q", got["signin_recbase_event_synced"],
			got["signin_recbase_event_table_bytes"])
	}
	t.Logf("the widest file: %d keys", len(got))
	for i := 0; i < signinSamplesPerUnit; i++ {
		if k := fmt.Sprintf("signin_hist_%d", i); got[k] != hist {
			t.Errorf("the widest file: %s = %q, want %q", k, got[k], hist)
		}
	}
	if got["signin_mem_start_swap_used_kib"] != n || got["signin_mem_daemon_hwm_kib"] != n {
		t.Errorf("the widest file: mem start swap_used %q hwm %q", got["signin_mem_start_swap_used_kib"], got["signin_mem_daemon_hwm_kib"])
	}
	if got["signin_reown_procs"] != "2999999999997" || got["signin_in_procs"] != n || got["signin_switch_procs"] != n {
		t.Errorf("the widest file: reown procs %q in procs %q switch procs %q", got["signin_reown_procs"], got["signin_in_procs"],
			got["signin_switch_procs"])
	}
	for _, w := range append([]string{"in_vault", "in_lanes", "in_tail"}, signinSummaryTailWords...) { // NWP-20261226-10, NWP-20261228-13
		if got["signin_"+w+"_ms"] != n || got["signin_"+w+"_procs"] != n {
			t.Errorf("the widest file: %s ms %q procs %q", w, got["signin_"+w+"_ms"], got["signin_"+w+"_procs"])
		}
	}
	kv := 0 // mergeSigninSummary's comment states this: the key and value text the report carries
	for k, v := range got {
		kv += len(k) + len(v)
	}
	t.Logf("the widest file: %d bytes of key and value text", kv)
}

// signinSummaryTailWords are roamd's eight landing-tail steps (NWP-20261228-13).
var signinSummaryTailWords = []string{"tail_mediad", "tail_surface", "tail_ks", "tail_hold", "tail_claims", "tail_reap", "tail_bt", "tail_btwait"}

// NWP-20261228-13 (backlog §B "A nearly empty profile takes about 85 s from submit to home; target under 60 s", cause
// 15): each step of roamd's landing tail writes `v=1 phase=tail_<step> ms=<n> procs=<n>`. Each word gives
// signin_tail_<step>_ms and signin_tail_<step>_procs; two lines of one word ADD (none is a once-phase); a tail word roamd
// does not write keeps the file unreadable, as any unknown phase word does.
func TestSigninSummaryTailSteps(t *testing.T) {
	var body strings.Builder
	want := map[string]string{}
	for i, w := range signinSummaryTailWords {
		ms, pr := 1000*(i+1), 10*(i+1)
		fmt.Fprintf(&body, "v=1 phase=%s ms=%d procs=%d\n", w, ms, pr)
		fmt.Fprintf(&body, "v=1 phase=%s ms=7 procs=2\n", w)
		want["signin_"+w+"_ms"] = strconv.Itoa(ms + 7)
		want["signin_"+w+"_procs"] = strconv.Itoa(pr + 2)
	}
	body.WriteString("v=1 phase=in_tail ms=25000 procs=600\n")
	want["signin_in_tail_ms"], want["signin_in_tail_procs"] = "25000", "600"
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", body.String()))
	if len(got) != len(want) {
		t.Errorf("%d keys %v, want %d: %v", len(got), got, len(want), want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	for _, w := range signinSummaryTailWords {
		if signinSummaryOnce[w] {
			t.Errorf("%s is a once-phase; its lines must add", w)
		}
		got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase="+w+" ms=12\n"))
		if len(got) != 1 || got["signin_"+w+"_ms"] != "12" {
			t.Errorf("a %s line without procs: %v, want only signin_%s_ms=12", w, got, w)
		}
	}
	for _, bad := range []string{"tail_x", "tail_", "tail", "tail_btwait2", "tail_bt_wait"} {
		got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase=tail_ks ms=1 procs=1\nv=1 phase="+bad+" ms=1 procs=1\n"))
		if len(got) != 1 || got["signin_summary"] != "unreadable" {
			t.Errorf("a %s line: %v, want exactly signin_summary=unreadable", bad, got)
		}
	}
}

// NWP-20261226-10 (backlog: A sign-in starts a process for nearly every step, ..., step 2a): roamd splits the `in`
// arm's restore into in_vault, in_lanes and in_tail. Each word gives signin_<word>_ms and signin_<word>_procs; its
// lines ADD (both in-vault paths write in_vault, and none is a once-phase); a line without procs gives the ms key only;
// any other in_* word stays outside the file's shapes.
func TestSigninSummaryInSubsteps(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 phase=in_vault ms=41000 procs=310\n"+
			"v=1 phase=in_lanes ms=52000 procs=1490\n"+
			"v=1 phase=in_tail ms=7000 procs=120\n"+
			"v=1 phase=in_vault ms=500 procs=4\n"+
			"v=1 phase=in_lanes ms=8\n"+
			"v=1 phase=in_tail ms=3 procs=2\n"+
			"v=1 phase=in ms=110000 procs=2000\n"))
	want := map[string]string{
		"signin_in_vault_ms": "41500", "signin_in_vault_procs": "314",
		"signin_in_lanes_ms": "52008", "signin_in_lanes_procs": "1490", // the second line has no count: the first one's stays
		"signin_in_tail_ms": "7003", "signin_in_tail_procs": "122",
		"signin_in_ms": "110000", "signin_in_procs": "2000",
	}
	if len(got) != len(want) {
		t.Errorf("%d keys %v, want %v", len(got), got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	for _, w := range []string{"in_vault", "in_lanes", "in_tail"} {
		got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase="+w+" ms=12\n"))
		if len(got) != 1 || got["signin_"+w+"_ms"] != "12" {
			t.Errorf("a %s line without procs: %v, want only signin_%s_ms=12", w, got, w)
		}
	}
	// An in_* word roamd does not write gives no key of its own: the line is of no accepted shape, so the file is
	// unreadable, as for any other unknown phase word.
	got = signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase=in_vault ms=1 procs=1\nv=1 phase=in_other ms=1 procs=1\n"))
	if len(got) != 1 || got["signin_summary"] != "unreadable" || got["signin_in_other_ms"] != "" {
		t.Errorf("an in_other line: %v, want exactly signin_summary=unreadable", got)
	}
}

// NWP-20261224-10 (backlog: A sign-in starts a process for nearly every step, ...): a phase line's procs=<n> gives
// signin_<phase>_procs. The reap and reown lines add it as they add their ms; a once-phase's later line replaces it; a
// phase none of whose lines carries it gives no procs key.
func TestSigninSummaryPhaseProcs(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 phase=reap ms=25000 procs=40\n"+
			"v=1 phase=reown ms=30000 procs=1200\n"+
			"v=1 phase=reown ms=2000 procs=35\n"+
			"v=1 phase=acct ms=1500\n"+
			"v=1 phase=reap ms=60000\n"+
			"v=1 phase=in ms=320000 procs=9000\n"+
			"v=1 phase=home ms=5 procs=7\n"+
			"v=1 phase=create ms=6 procs=8\n"+
			"v=1 phase=home ms=9 procs=11\n"+
			"v=1 phase=create ms=10\n"))
	want := map[string]string{
		"signin_reap_ms": "85000", "signin_reap_procs": "40", // the second reap line has no count: the first one's stays
		"signin_reown_ms": "32000", "signin_reown_procs": "1235", // both reown lines: ms and procs each summed
		"signin_acct_ms": "1500", // no count, no key
		"signin_in_ms":   "320000", "signin_in_procs": "9000",
		"signin_home_ms": "9", "signin_home_procs": "11", // a once-phase: the later line replaces
		"signin_create_ms": "10", // the later create line has no count: the earlier count is dropped with its ms
	}
	if len(got) != len(want) {
		t.Errorf("%d keys %v, want %v", len(got), got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	// A line without procs stays valid and gives no procs key (TestSigninSummaryStatusFull pins the whole old shape).
	got = signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase=reown ms=3\n"))
	if len(got) != 1 || got["signin_reown_ms"] != "3" {
		t.Errorf("a line without procs: %v, want only signin_reown_ms=3", got)
	}
	for _, c := range []struct{ label, body string }{
		{"letters in procs", "v=1 phase=reown ms=3 procs=12a\n"},
		{"13 digits in procs", "v=1 phase=reown ms=3 procs=1234567890123\n"},
		{"a negative procs", "v=1 phase=reown ms=3 procs=-1\n"},
		{"an empty procs", "v=1 phase=reown ms=3 procs=\n"},
		{"procs before ms", "v=1 phase=reown procs=3 ms=3\n"},
		{"two procs fields", "v=1 phase=reown ms=3 procs=1 procs=2\n"},
	} {
		got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase=in ms=1 procs=1\n"+c.body))
		if len(got) != 1 || got["signin_summary"] != "unreadable" {
			t.Errorf("%s: %v, want exactly signin_summary=unreadable", c.label, got)
		}
	}
}

func TestSigninSummaryStatusSizeUnknownAndIndexed0(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 parked apps=3 size=unknown\nv=1 scope=media ms=5 chunks=1 cached=0 fetched=1 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0 indexed=0\n"))
	want := signinSplitZero(map[string]string{
		"signin_parked_apps": "3",
		"signin_media_ms":    "5", "signin_media_chunks": "1", "signin_media_cached": "0", "signin_media_fetched": "1",
		"signin_media_store_reads": "0", "signin_media_cap_calls": "0", "signin_heal_ms": "0",
		"signin_media_indexed": "0",
	}, "media")
	if len(got) != len(want) {
		t.Errorf("%d keys %v, want %v", len(got), got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
}

func TestSigninSummaryStatusMissingAndEmpty(t *testing.T) {
	if got := signinSummaryStatus(filepath.Join(t.TempDir(), "signin-summary.10")); len(got) != 0 {
		t.Errorf("no file: %v, want no keys", got)
	}
	if got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "")); len(got) != 0 {
		t.Errorf("an empty file: %v, want no keys", got)
	}
}

func TestSigninSummaryStatusUnreadable(t *testing.T) {
	good := "v=1 scope=vault ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"
	big := strings.Repeat(good, signinSummaryMaxBytes/len(good)+1)
	for _, c := range []struct{ label, body string }{
		{"oversized", big},
		{"a letter in a number", good + "v=1 scope=de ms=12a chunks=1 cached=0 fetched=1 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"},
		{"an extra field", "v=1 scope=de ms=1 chunks=1 cached=0 fetched=1 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0 x=1\n"},
		{"extras on a non-media scope", "v=1 scope=vault ms=1 chunks=1 cached=0 fetched=1 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0 user_files=1 user_bytes=1 other_files=1 other_bytes=1\n"},
		{"a media line with neither the share nor indexed=0", "v=1 scope=media ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"},
		{"a truncated media line after a whole one", "v=1 scope=media ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0 user_files=1 user_bytes=9 other_files=1 other_bytes=9\n" +
			"v=1 scope=media ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"},
		{"indexed=0 on a non-media scope", "v=1 scope=de ms=1 chunks=1 cached=0 fetched=1 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0 indexed=0\n"},
		{"a profile-name-shaped scope", "v=1 scope=alice ms=1 chunks=1 cached=0 fetched=1 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"},
		{"a profile-name-shaped token", good + "v=1 parked apps=2 size=unknown gt1424-alice\n"},
		{"a path", good + "/data/user/10/com.ex.app\n"},
		{"a path in a value", "v=1 parked apps=/data/user/10 size=unknown\n"},
		{"v=2", "v=2 scope=vault ms=1 chunks=2 cached=0 fetched=2\n"},
		{"fields out of order", "v=1 scope=vault chunks=2 ms=1 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"},
		{"a blank line inside", good + "\n" + good},
		{"a negative value", "v=1 parked apps=-1 size=unknown\n"},
		{"half the sizes", "v=1 parked apps=1 ce_kib=5\n"},
		{"a CR line end", "v=1 parked apps=1 size=unknown\r\n"},
		{"a scope line without the store fields", "v=1 scope=vault ms=1 chunks=2 cached=0 fetched=2\n"},
		{"a scope line without cap_calls", "v=1 scope=vault ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0\n"},
		{"the store fields out of order", "v=1 scope=vault ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 cap_calls=0 store_reads=0\n"},
		{"an old-shape line, without the restore split", "v=1 scope=vault ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0\n"},
		{"a media line without the restore split", "v=1 scope=media ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 indexed=0\n"},
		{"a scope line without unfetched_chunks", "v=1 scope=vault ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0\n"},
		{"a letter in wait_ms", "v=1 scope=vault ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=1x write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"},
		{"split fields out of order", "v=1 scope=vault ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 write_ms=0 wait_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"},
		{"a 16-digit fetched_bytes", "v=1 scope=vault ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=1234567890123456 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"},
		{"a letter in heal_ms", "v=1 scope=vault ms=1 chunks=2 cached=0 fetched=2 heal_ms=1x store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"},
		{"a phase word outside the list", good + "v=1 phase=keystore ms=1\n"},
		{"a profile-name-shaped phase word", "v=1 phase=alice ms=1\n"},
		{"a letter in a phase value", "v=1 phase=in ms=1a\n"},
		{"an extra field on a phase line", "v=1 phase=in ms=1 x=1\n"},
		{"a phase line with no value", "v=1 phase=in\n"},
	} {
		got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", c.body))
		if len(got) != 1 || got["signin_summary"] != "unreadable" {
			t.Errorf("%s: %v, want exactly signin_summary=unreadable", c.label, got)
		}
	}
	d := filepath.Join(t.TempDir(), "signin-summary.10")
	if err := os.Mkdir(d, 0o700); err != nil {
		t.Fatal(err)
	}
	if got := signinSummaryStatus(d); len(got) != 1 || got["signin_summary"] != "unreadable" {
		t.Errorf("a directory: %v, want exactly signin_summary=unreadable", got)
	}
}

func TestSigninSummaryStatusLastWins(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 scope=vault ms=1 chunks=1 cached=1 fetched=0 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"+
			"v=1 scope=media ms=2 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0 user_files=1 user_bytes=9 other_files=1 other_bytes=9\n"+
			"v=1 parked apps=4 ce_kib=10 de_kib=20\n"+
			"v=1 scope=vault ms=7 chunks=8 cached=0 fetched=8 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"+
			"v=1 scope=media ms=3 chunks=3 cached=3 fetched=0 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0 indexed=0\n"+
			"v=1 parked apps=5 size=unknown\n"))
	want := map[string]string{
		"signin_vault_ms": "7", "signin_vault_chunks": "8", "signin_vault_cached": "0", "signin_vault_fetched": "8",
		"signin_vault_store_reads": "0", "signin_vault_cap_calls": "0",
		"signin_media_ms": "3", "signin_media_chunks": "3", "signin_media_cached": "3", "signin_media_fetched": "0",
		"signin_media_store_reads": "0", "signin_media_cap_calls": "0", "signin_heal_ms": "0",
		"signin_media_indexed": "0",
		"signin_parked_apps":   "5",
	}
	signinSplitZero(want, "vault", "media")
	if len(got) != len(want) {
		t.Errorf("%d keys %v, want %v (an earlier line's extras or sizes must not survive)", len(got), got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	for k, v := range got {
		if !signinSummaryDigits.MatchString(v) {
			t.Errorf("%s = %q, want digits only", k, v)
		}
	}
}

func TestSigninSummaryMerge(t *testing.T) {
	st := t.TempDir()
	t.Setenv("NOWHERE_STATE", st)
	signinSummaryPlant(t, st, "signin-summary.10", "v=1 scope=media ms=42 chunks=1 cached=0 fetched=1 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0 indexed=0\n")
	signinSummaryPlant(t, st, "signin-summary.11", "v=1 scope=vault ms=99 chunks=9 cached=9 fetched=0 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n")
	signinSummaryPlant(t, st, "signin-summary", "v=1 scope=apps ms=77 chunks=7 cached=7 fetched=0 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n")
	signinSummaryPlant(t, st, "signin-summary.", "v=1 scope=apps ms=78 chunks=7 cached=7 fetched=0 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n")

	// Device scope: nothing is added and nothing is removed.
	s := map[string]string{"x": "1", "signin_media_ms": "abc"}
	mergeSigninSummary(s, "10", true)
	if len(s) != 2 || s["signin_media_ms"] != "abc" {
		t.Errorf("device scope changed the status: %v", s)
	}
	// A uid that is empty or not all digits adds nothing.
	for _, uid := range []string{"", "1a", "../10", "10/", " 10", "-1"} {
		s := map[string]string{"x": "1"}
		mergeSigninSummary(s, uid, false)
		if len(s) != 1 {
			t.Errorf("uid %q: %v, want nothing added", uid, s)
		}
	}
	mergeSigninSummary(nil, "10", false) // must not panic

	// Session scope: the caller's signin_* keys are dropped, this uid's file is read, the other uid's is not.
	s = map[string]string{"x": "1", "signin_media_ms": "abc", "signin_bogus": "x", "last_signin_failure": "keep"}
	mergeSigninSummary(s, "10", false)
	want := map[string]string{
		"x": "1", "last_signin_failure": "keep",
		"signin_media_ms": "42", "signin_media_chunks": "1", "signin_media_cached": "0", "signin_media_fetched": "1",
		"signin_media_store_reads": "0", "signin_media_cap_calls": "0", "signin_heal_ms": "0",
		"signin_media_indexed": "0",
	}
	signinSplitZero(want, "media")
	if len(s) != len(want) {
		t.Errorf("session scope: %v, want %v", s, want)
	}
	for k, v := range want {
		if s[k] != v {
			t.Errorf("session scope: %s = %q, want %q", k, s[k], v)
		}
	}
	for _, k := range []string{"signin_vault_ms", "signin_apps_ms", "signin_bogus"} {
		if _, ok := s[k]; ok {
			t.Errorf("session scope for uid 10 carries %s = %q (another uid's or a shared file, or a caller's key)", k, s[k])
		}
	}

	// A uid with no file of its own gets no keys, and still loses the caller's.
	s = map[string]string{"signin_vault_ms": "5"}
	mergeSigninSummary(s, "12", false)
	if len(s) != 0 {
		t.Errorf("uid 12, no file: %v, want no keys", s)
	}
}

// The report side: every key of the full fixture reaches a session report whatever the caller sent, none a gate report.
func TestSigninSummaryMergeCarriesEveryKey(t *testing.T) {
	st := t.TempDir()
	t.Setenv("NOWHERE_STATE", st)
	signinSummaryPlant(t, st, "signin-summary.10", signinSummaryFull)

	s := map[string]string{"x": "1", "signin_in_ms": "abc", "signin_heal_ms": "abc", "signin_reap_ms": "abc"}
	mergeSigninSummary(s, "10", false)
	if len(s) != len(signinSummaryFullKeys)+1 || s["x"] != "1" {
		t.Errorf("session scope: %d keys %v, want the %d of the fixture plus x", len(s), s, len(signinSummaryFullKeys))
	}
	for k, v := range signinSummaryFullKeys {
		if s[k] != v {
			t.Errorf("session scope: %s = %q, want %q", k, s[k], v)
		}
	}

	s = map[string]string{"x": "1"}
	mergeSigninSummary(s, "10", true)
	if len(s) != 1 {
		t.Errorf("device scope: %v, want nothing added", s)
	}

	// A caller's key never survives: a uid with a phase-only file gives that key and removes the caller's others.
	signinSummaryPlant(t, st, "signin-summary.11", "v=1 phase=reap ms=5\n")
	s = map[string]string{"signin_in_ms": "9", "signin_acct_ms": "9"}
	mergeSigninSummary(s, "11", false)
	if len(s) != 1 || s["signin_reap_ms"] != "5" {
		t.Errorf("uid 11: %v, want only signin_reap_ms=5", s)
	}
}

// The call sites: main.go appends once, in the restore verb's CDC branch after the restore line; the report
// handler merges once, right after mergeSigninFail.
func TestSigninSummarySourcePins(t *testing.T) {
	b, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	src := string(b)
	if n := strings.Count(src, "signinSummaryAppend("); n != 1 {
		t.Fatalf("main.go calls signinSummaryAppend %d times, want 1", n)
	}
	head := "if bytes.HasPrefix(pt, cdcMagic) {\n\t\t\tvar m chunkManifest"
	tail := "skipped = untarFrom(dest, bytes.NewReader(pt))"
	i := strings.Index(src, head)
	if i < 0 {
		t.Fatal("main.go: the restore verb's CDC branch head not found")
	}
	j := strings.Index(src[i:], tail)
	if j < 0 {
		t.Fatal("main.go: the restore verb's legacy branch not found after its CDC branch")
	}
	branch := src[i : i+j]
	k := strings.Index(branch, "signinSummaryAppend(m, restMs, hr.ms)")
	r := strings.Index(branch, `fmt.Printf("restore: profile %s (%d chunks: %d cached`)
	if k < 0 || r < 0 || k < r {
		t.Errorf("main.go: signinSummaryAppend(m, restMs, hr.ms) must sit in the CDC branch after the restore line (at %d, restore line at %d)", k, r)
	}
	if !strings.Contains(branch, "hr := restoreHeal(base, key, m, dest, profile, pass,") {
		t.Error("main.go: the restore verb must keep restoreHeal's result for the summary")
	}

	b, err = os.ReadFile("report_issue.go")
	if err != nil {
		t.Fatal(err)
	}
	src = string(b)
	call := "mergeSigninSummary(rep.Status, uid, deviceScope)"
	if n := strings.Count(src, call); n != 1 {
		t.Fatalf("report_issue.go holds %q %d times, want 1", call, n)
	}
	f := strings.Index(src, "mergeSigninFail(rep.Status, dest, deviceScope, time.Now())")
	if f < 0 {
		t.Fatal("report_issue.go: the mergeSigninFail call not found")
	}
	nl := strings.Index(src[f:], "\n")
	next := strings.TrimSpace(strings.SplitN(src[f+nl+1:], "\n", 2)[0])
	if !strings.HasPrefix(next, call) {
		t.Errorf("report_issue.go: the line after mergeSigninFail is %q, want %s", next, call)
	}
}

// NWP-20261203-09: the six restore split counters reach their keys exactly, ns floored to ms.
func TestSigninSummarySplitKeys(t *testing.T) {
	signinSplitReset(t)
	atomic.StoreInt64(&restoreFetchedBytes, 123456789012345)
	atomic.StoreInt64(&restoreWaitNs, 7_999_999)
	atomic.StoreInt64(&restoreWriteNs, 3_000_001)
	atomic.StoreInt64(&restoreUnfetchedPkgs, 4)
	atomic.StoreInt64(&restoreUnfetchedBytes, 5)
	atomic.StoreInt64(&restoreUnfetchedChunks, 6)
	p := filepath.Join(t.TempDir(), "signin-summary.10")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
	t.Setenv("NOWHERE_PHASE", "apps")
	signinSummaryAppend(chunkManifest{Chunks: []string{"a"}}, 10, 0)
	got := signinSummaryStatus(p)
	for k, v := range map[string]string{
		"signin_vault_fetched_bytes": "123456789012345", "signin_vault_wait_ms": "7", "signin_vault_write_ms": "3",
		"signin_vault_unfetched_pkgs": "4", "signin_vault_unfetched_bytes": "5", "signin_vault_unfetched_chunks": "6",
	} {
		if got[k] != v {
			t.Errorf("%s = %q, want %q (file %q)", k, got[k], v, signinSummaryRead(t, p))
		}
	}
}

// signinSplitSlowReader sleeps before every Read: the untar consuming slowly.
type signinSplitSlowReader struct {
	r     io.Reader
	delay time.Duration
}

func (s signinSplitSlowReader) Read(p []byte) (int, error) {
	time.Sleep(s.delay)
	return s.r.Read(p)
}

// NWP-20261203-09: a fixture CDC restore puts a slow store into wait_ms and a slow untar into write_ms, and counts the
// sealed bytes it fetched. Lower bounds only: the other counter may hold anything.
func TestSigninSummaryRestoreSplit(t *testing.T) {
	signinSplitReset(t)
	t.Setenv("NOWHERE_DOWNLOAD_WORKERS", "1")
	const scope = "signin-split-restore"
	base, m, _ := psSeal(t, scope, ufFiles())
	if len(m.Chunks) < 3 || len(m.Sizes) != len(m.Chunks) {
		t.Fatalf("fixture: %d chunks and %d sizes, want at least 3 chunks, each with a size", len(m.Chunks), len(m.Sizes))
	}
	key, _, ok := resolveKey(base, scope, unfPass)
	if !ok {
		t.Fatalf("no %s head", scope)
	}
	const delay = 40 * time.Millisecond

	// Run A: a slow store.
	for _, c := range signinSplitAll {
		atomic.StoreInt64(c, 0)
	}
	fetch := cdcFetchChunk
	cdcFetchChunk = func(b, h string) []byte {
		time.Sleep(delay)
		return fetch(b, h)
	}
	captureStdout(t, func() { cdcRestore(base, key, m, t.TempDir()) })
	if w := time.Duration(atomic.LoadInt64(&restoreWaitNs)); w < delay {
		t.Errorf("a store %v late per chunk: the writer waited %v, want at least %v", delay, w, delay)
	}
	if got, want := atomic.LoadInt64(&restoreFetchedBytes), sumSizes(m); got != want {
		t.Errorf("fetched %d sealed bytes, want the head's %d (no cache, no retry)", got, want)
	}

	// Run B: a slow untar.
	for _, c := range signinSplitAll {
		atomic.StoreInt64(c, 0)
	}
	cdcFetchChunk = fetch
	untar := cdcUntar
	cdcUntar = func(dir string, r io.Reader) int { return untar(dir, signinSplitSlowReader{r, delay}) }
	captureStdout(t, func() { cdcRestore(base, key, m, t.TempDir()) })
	if w := time.Duration(atomic.LoadInt64(&restoreWriteNs)); w < delay {
		t.Errorf("an untar %v slow per read: the writer spent %v in the pipe, want at least %v", delay, w, delay)
	}
}

var signinSplitUnfetchedRe = regexp.MustCompile(`unfetched: ([0-9]+) package\(s\) skipped, ([0-9]+) B not fetched, ([0-9]+) chunk\(s\)`)

// NWP-20261203-09: the parked skip's counts are the numbers of its own `unfetched:` line, and 0 when the skip is off.
func TestSigninSummaryUnfetchedCounts(t *testing.T) {
	signinSplitReset(t)
	_, _, out := ufSkipRestore(t, "signin-split-uf", ufFiles())
	g := signinSplitUnfetchedRe.FindStringSubmatch(out)
	if g == nil {
		t.Fatalf("no unfetched: line in\n%s", out)
	}
	if g[1] == "0" {
		t.Fatalf("fixture: the skip skipped no package\n%s", out)
	}
	for i, c := range []*int64{&restoreUnfetchedPkgs, &restoreUnfetchedBytes, &restoreUnfetchedChunks} {
		if got := strconv.FormatInt(atomic.LoadInt64(c), 10); got != g[i+1] {
			t.Errorf("counter %d = %s, want the line's %s (%q)", i, got, g[i+1], g[0])
		}
	}

	// The skip off: nothing is stored.
	for _, c := range signinSplitAll {
		atomic.StoreInt64(c, 0)
	}
	const scope = "signin-split-ufoff"
	base, m, _ := psSeal(t, scope, ufFiles())
	dir := t.TempDir()
	for _, f := range []string{odUnfetchedCE, odUnfetchedDE, "shipped"} {
		if err := os.WriteFile(filepath.Join(dir, f), nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("NOWHERE_PARK_KEEP", "")
	t.Setenv("NOWHERE_PARK_SHIPPED", filepath.Join(dir, "shipped"))
	t.Setenv("NOWHERE_UNFETCHED_LIST", filepath.Join(dir, odUnfetchedCE))
	key, _, ok := resolveKey(base, scope, unfPass)
	if !ok {
		t.Fatalf("no %s head", scope)
	}
	captureStdout(t, func() { restoreSkippingParked(base, key, scope, m, t.TempDir()) })
	for i, c := range []*int64{&restoreUnfetchedPkgs, &restoreUnfetchedBytes, &restoreUnfetchedChunks} {
		if n := atomic.LoadInt64(c); n != 0 {
			t.Errorf("the skip off: counter %d = %d, want 0", i, n)
		}
	}
}

// NWP-20261217-03 (backlog: All of shared storage restores after the gate, ...): the #media line carries the split
// mediaRestorePlan made: split, the background files and bytes, and the "other" files and bytes still before the gate.

// signinMSReset clears the plan's record for one test and after it, so no other test's plan reaches its line.
func signinMSReset(t *testing.T) {
	t.Helper()
	mediaSplitTake()
	t.Cleanup(func() { mediaSplitTake() })
}

// signinMSPkg and signinMSFile are a package and a file name the fixture's rels hold; no key or value may hold either.
const (
	signinMSPkg  = "com.example.secretpkg"
	signinMSFile = "holiday-secret-name"
)

// signinMSHead is an indexed #media head: user media that splits, user media that never does (a .db and a
// .nomedia), an Android/data file, and a .db under Android/data. Each file is one exclusive chunk, each size distinct.
func signinMSHead() chunkManifest {
	return chunkManifest{
		Chunks: []string{"c0", "c1", "c2", "c3", "c4", "c5"},
		EssIdx: true,
		Ess: map[string]essRegion{
			"DCIM/Camera/" + signinMSFile + ".jpg": {S: 0, E: 1, Size: 1000},
			"Download/" + signinMSFile + ".pdf":    {S: 1, E: 2, Size: 200},
			"Pictures/k.db":                        {S: 2, E: 3, Size: 40000},
			"DCIM/.nomedia":                        {S: 3, E: 4, Size: 7},
			"Android/data/" + signinMSPkg + "/files/" + signinMSFile + ".bin": {S: 4, E: 5, Size: 300},
			"Android/data/" + signinMSPkg + "/databases/x.db":                 {S: 5, E: 6, Size: 50},
		},
	}
}

// signinMSRun runs mediaRestorePlan for profile and then the #media summary line, and returns the line and its keys.
func signinMSRun(t *testing.T, profile string, m chunkManifest) (string, map[string]string) {
	t.Helper()
	p := filepath.Join(t.TempDir(), "signin-summary.10")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
	t.Setenv("NOWHERE_PHASE", "media")
	captureStdout(t, func() { mediaRestorePlan(profile, "correct horse battery staple", "head0", m) })
	signinSummaryAppend(m, 10, 0)
	line := signinSummaryRead(t, p)
	return line, signinSummaryStatus(p)
}

// signinMSWant checks the five split keys against want (nil: none of them).
func signinMSWant(t *testing.T, label string, got map[string]string, want []string) {
	t.Helper()
	for i, k := range []string{"split", "bg_files", "bg_bytes", "pre_other_files", "pre_other_bytes"} { // its own list: m41
		v, ok := got["signin_media_"+k]
		switch {
		case want == nil && ok:
			t.Errorf("%s: signin_media_%s = %q, want no key", label, k, v)
		case want != nil && v != want[i]:
			t.Errorf("%s: signin_media_%s = %q, want %q", label, k, v, want[i])
		}
	}
}

// (a) A split head: split=1 and the exact counts, computed from the bg list bgSplit returns (MGa may widen it); the
// user-media .db and .nomedia stay before the gate and never count as "other".
func TestSigninSummaryMediaSplitCounts(t *testing.T) {
	signinSummaryCounters(t, 0, 0)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_MEDIA_AFTER_GATE", "1")
	m := signinMSHead()
	bg, _ := bgSplit(m)
	in := map[string]bool{}
	var bgBytes, preBytes int64
	preFiles := 0
	for _, rel := range bg {
		in[rel] = true
		bgBytes += m.Ess[rel].Size
	}
	for _, rel := range []string{"Pictures/k.db", "DCIM/.nomedia", "Android/data/" + signinMSPkg + "/databases/x.db"} {
		if in[rel] {
			t.Fatalf("the fixture's %s is in bg: the rule changed, this test proves less", rel)
		}
	}
	if !in["DCIM/Camera/"+signinMSFile+".jpg"] || !in["Download/"+signinMSFile+".pdf"] {
		t.Fatalf("the fixture's user media is not in bg %v", bg)
	}
	for rel, e := range m.Ess {
		if !in[rel] && !isUserMediaRel(rel) {
			preFiles++
			preBytes += e.Size
		}
	}
	// The Android/data .db stays before the gate under any rule; the .bin goes either way.
	if preFiles < 1 || preBytes < 50 {
		t.Fatalf("pre-gate other: %d files %d bytes, want at least the .db", preFiles, preBytes)
	}
	want := []string{"1", strconv.Itoa(len(bg)), strconv.FormatInt(bgBytes, 10), strconv.Itoa(preFiles), strconv.FormatInt(preBytes, 10)}
	line, got := signinMSRun(t, "signinmssplit#media", m)
	suffix := " split=1 bg_files=" + want[1] + " bg_bytes=" + want[2] + " pre_other_files=" + want[3] + " pre_other_bytes=" + want[4] + "\n"
	if !strings.HasSuffix(line, " other_files=2 other_bytes=350"+suffix) {
		t.Errorf("the split line %q, want it to end %q", line, " other_files=2 other_bytes=350"+suffix)
	}
	signinMSWant(t, "split", got, want)
	if got["signin_summary"] != "" || got["signin_media_other_files"] != "2" {
		t.Errorf("the split line read back: %v", got)
	}

	// (d) No key or value holds the fixture's package or file name; the control: the fixture's rels do.
	var rels strings.Builder
	for rel := range m.Ess {
		rels.WriteString(rel + "\n")
	}
	for _, n := range []string{signinMSPkg, signinMSFile} {
		if !strings.Contains(rels.String(), n) {
			t.Fatalf("control: the fixture's rels do not hold %q", n)
		}
		if strings.Contains(line, n) {
			t.Errorf("the summary line holds %q: %q", n, line)
		}
		for k, v := range got {
			if strings.Contains(k, n) || strings.Contains(v, n) {
				t.Errorf("the key %s=%q holds %q", k, v, n)
			}
		}
	}
	for k, v := range got {
		if !signinSummaryDigits.MatchString(v) {
			t.Errorf("%s = %q, want digits only", k, v)
		}
	}
}

// (b) Every arm that does not split records split=0, nothing in the background, and the share's "other" counts.
func TestSigninSummaryMediaNoSplit(t *testing.T) {
	signinSummaryCounters(t, 0, 0)
	head := signinMSHead()
	noIdx := signinMSHead()
	noIdx.EssIdx = false
	onlyOther := chunkManifest{Chunks: []string{"c0", "c1"}, EssIdx: true, Ess: map[string]essRegion{
		"Android/data/" + signinMSPkg + "/a.db": {S: 0, E: 1, Size: 11},
		"Documents/" + signinMSFile + ".db":     {S: 1, E: 2, Size: 22},
	}}
	stateFile := filepath.Join(t.TempDir(), "state-is-a-file")
	if err := os.WriteFile(stateFile, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		label, flag, profile, state string
		m                           chunkManifest
	}{
		{"flag off", "", "signinmsoff#media", t.TempDir(), head},
		{"flag 0", "0", "signinmszero#media", t.TempDir(), head},
		{"not #media", "1", "signinmsvault", t.TempDir(), head},
		{"no EssIdx", "1", "signinmsnoidx#media", t.TempDir(), noIdx},
		{"empty bg", "1", "signinmsempty#media", t.TempDir(), onlyOther},
		{"receipts off", "1", "signinmsnorcpt#media", "", head},
		{"the marker cannot be written", "1", "signinmsnomark#media", stateFile, head},
	} {
		t.Setenv("NOWHERE_MEDIA_AFTER_GATE", c.flag)
		t.Setenv("NOWHERE_STATE", c.state)
		_, _, of, ob, _ := mediaUserShare(c.m)
		line, got := signinMSRun(t, c.profile, c.m)
		want := []string{"0", "0", "0", strconv.Itoa(of), strconv.FormatInt(ob, 10)}
		if !strings.Contains(line, " split=0 bg_files=0 bg_bytes=0 ") {
			t.Errorf("%s: %q, want split=0 and nothing in the background", c.label, line)
		}
		signinMSWant(t, c.label, got, want)
		if got["signin_media_pre_other_files"] != got["signin_media_other_files"] ||
			got["signin_media_pre_other_bytes"] != got["signin_media_other_bytes"] {
			t.Errorf("%s: pre_other %s/%s, want other_files/other_bytes %s/%s", c.label, got["signin_media_pre_other_files"],
				got["signin_media_pre_other_bytes"], got["signin_media_other_files"], got["signin_media_other_bytes"])
		}
	}

	// A head with no index at all writes indexed=0 and no split group, though its plan made a record.
	t.Setenv("NOWHERE_MEDIA_AFTER_GATE", "1")
	t.Setenv("NOWHERE_STATE", t.TempDir())
	line, got := signinMSRun(t, "signinmsbare#media", chunkManifest{Chunks: []string{"c0"}})
	if !strings.HasSuffix(line, " indexed=0\n") || got["signin_summary"] != "" {
		t.Errorf("no index: %q (%v), want an indexed=0 line with no split group", line, got)
	}
	signinMSWant(t, "no index", got, nil)

	// The record is taken once: a second line with no plan before it has no split group.
	p := filepath.Join(t.TempDir(), "signin-summary.10")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
	captureStdout(t, func() { mediaRestorePlan("signinmsonce#media", "x", "head0", head) })
	signinSummaryAppend(head, 1, 0)
	signinSummaryAppend(head, 2, 0)
	lines := strings.Split(strings.TrimSuffix(signinSummaryRead(t, p), "\n"), "\n")
	if len(lines) != 2 || !strings.Contains(lines[0], " split=1 ") || strings.Contains(lines[1], " split=") {
		t.Errorf("one plan, two lines: %q, want the split group on the first line only", lines)
	}
	// And with no plan at all, the writer omits the group.
	mediaSplitTake()
	p = filepath.Join(t.TempDir(), "signin-summary.10")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", p)
	signinSummaryAppend(head, 3, 0)
	if l := signinSummaryRead(t, p); strings.Contains(l, " split=") || !strings.Contains(l, " other_bytes=350\n") {
		t.Errorf("no plan: %q, want the share extras and no split group", l)
	}
}

// (c) The reader: the group is optional on the indexed line, refused anywhere else, and a later media line replaces
// an earlier one whole.
func TestSigninSummaryMediaSplitReader(t *testing.T) {
	const base = "v=1 scope=media ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0"
	const share = " user_files=1 user_bytes=9 other_files=6 other_bytes=600"
	const group = " split=1 bg_files=4 bg_bytes=4000 pre_other_files=2 pre_other_bytes=250"
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", base+share+group+"\n"))
	signinMSWant(t, "the group", got, []string{"1", "4", "4000", "2", "250"})
	if got["signin_media_other_files"] != "6" || got["signin_media_indexed"] != "1" {
		t.Errorf("the group: share keys %v", got)
	}

	got = signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", base+share+"\n"))
	if got["signin_summary"] != "" || got["signin_media_other_files"] != "6" || got["signin_media_indexed"] != "1" {
		t.Errorf("an indexed line without the group: %v, want it read", got)
	}
	signinMSWant(t, "no group", got, nil)

	// A later media line without the group clears the earlier group's five keys.
	got = signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", base+share+group+"\n"+base+share+"\n"))
	if got["signin_summary"] != "" {
		t.Errorf("two media lines: %v", got)
	}
	signinMSWant(t, "a later line without the group", got, nil)
	got = signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", base+share+group+"\n"+base+" indexed=0\n"))
	signinMSWant(t, "a later indexed=0 line", got, nil)

	const vault = "v=1 scope=vault ms=1 chunks=2 cached=0 fetched=2 heal_ms=0 store_reads=0 cap_calls=0 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0"
	for _, c := range []struct{ label, body string }{
		{"the group on indexed=0", base + " indexed=0" + group},
		{"the group on a vault line", vault + group},
		{"the group without the share", base + group},
		{"split=2", base + share + " split=2 bg_files=4 bg_bytes=4000 pre_other_files=2 pre_other_bytes=250"},
		{"a partial group", base + share + " split=1 bg_files=4 bg_bytes=4000"},
		{"the group out of order", base + share + " split=1 bg_bytes=4000 bg_files=4 pre_other_files=2 pre_other_bytes=250"},
		{"a letter in bg_files", base + share + " split=1 bg_files=4x bg_bytes=4000 pre_other_files=2 pre_other_bytes=250"},
		{"a negative pre_other_bytes", base + share + " split=1 bg_files=4 bg_bytes=4000 pre_other_files=2 pre_other_bytes=-250"},
		{"a 16-digit bg_bytes", base + share + " split=1 bg_files=4 bg_bytes=1234567890123456 pre_other_files=2 pre_other_bytes=250"},
		{"a 13-digit pre_other_files", base + share + " split=1 bg_files=4 bg_bytes=4000 pre_other_files=1234567890123 pre_other_bytes=250"},
		{"the group twice", base + share + group + group},
	} {
		got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", c.body+"\n"))
		if len(got) != 1 || got["signin_summary"] != "unreadable" {
			t.Errorf("%s: %v, want exactly signin_summary=unreadable", c.label, got)
		}
	}
}

// NWP-20261224-02: rec_sms.go's two lines reach their keys beside the call line's, and a malformed one makes the file
// unreadable, as any other line does.
func TestSigninSummaryRecSms(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 recbase kind=call rows=7 dup=0 field_bytes=203 table_bytes=519\n"+
			"v=1 recbase kind=sms rows=40 dup=2 field_bytes=4100 table_bytes=2900\n"+
			"v=1 recbase kind=mms rows=5 dup=1 field_bytes=600 media=3 table_bytes=400\n"))
	want := map[string]string{
		"signin_recbase_call_rows": "7", "signin_recbase_call_dup": "0", "signin_recbase_call_field_bytes": "203",
		"signin_recbase_call_table_bytes": "519",
		"signin_recbase_sms_rows":         "40", "signin_recbase_sms_dup": "2", "signin_recbase_sms_field_bytes": "4100",
		"signin_recbase_sms_table_bytes": "2900",
		"signin_recbase_mms_rows":        "5", "signin_recbase_mms_dup": "1", "signin_recbase_mms_field_bytes": "600",
		"signin_recbase_mms_media": "3", "signin_recbase_mms_table_bytes": "400",
	}
	if len(got) != len(want) {
		t.Errorf("%d keys %v, want %v", len(got), got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	for _, bad := range []string{
		"v=1 recbase kind=sms rows=1 dup=0 field_bytes=2",
		"v=1 recbase kind=sms rows=1 dup=0 field_bytes=2 media=1 table_bytes=3",
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 table_bytes=3 media=1",
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 media=x table_bytes=3",
		// NWP-20270103-01: the part-bytes tail, each value by its own closed pattern, and all four or none
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 media=1 table_bytes=3 media_msgs=1 part_files=1 part_bytes=lt2k part_max=lt16k",
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 media=1 table_bytes=3 media_msgs=1 part_files=1 part_bytes=lt16k part_max=16k",
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 media=1 table_bytes=3 media_msgs=1234567890 part_files=1 part_bytes=lt16k part_max=lt16k",
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 media=1 table_bytes=3 media_msgs=1 part_files=1234567890 part_bytes=lt16k part_max=lt16k",
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 media=1 table_bytes=3 media_msgs=? part_files=1 part_bytes=lt16k part_max=lt16k",
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 media=1 table_bytes=3 media_msgs=1 part_files=x part_bytes=lt16k part_max=lt16k",
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 media=1 table_bytes=3 media_msgs=1 part_files=1 part_bytes=lt16k",
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 media=1 table_bytes=3 media_msgs=1",
		"v=1 recbase kind=mms rows=1 dup=0 field_bytes=2 media=1 table_bytes=3 media_msgs=1 part_files=1 part_bytes=lt16k part_max=lt16k extra=1",
		"v=1 recbase kind=sms rows=1234567890 dup=0 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=sms rows=1 dup=0 field_bytes=2 table_bytes=3 extra=1",
	} {
		if g := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase=in ms=5\n"+bad+"\n")); g["signin_summary"] != "unreadable" || len(g) != 1 {
			t.Errorf("malformed %q: %v, want unreadable alone", bad, g)
		}
	}
}

// NWP-20270103-01: the mms line's part-bytes tail. With the tail the line gives its five keys and the four tail keys;
// without it, exactly the five keys it gave before; `?` in the three part fields (roamd's unread) is a value.
func TestSigninSummaryRecMmsParts(t *testing.T) {
	five := map[string]string{
		"signin_recbase_mms_rows": "5", "signin_recbase_mms_dup": "1", "signin_recbase_mms_field_bytes": "600",
		"signin_recbase_mms_media": "3", "signin_recbase_mms_table_bytes": "400",
	}
	base := "v=1 recbase kind=mms rows=5 dup=1 field_bytes=600 media=3 table_bytes=400"
	for _, c := range []struct {
		tail string
		keys map[string]string
	}{
		{"", nil},
		{" media_msgs=2 part_files=3 part_bytes=lt256k part_max=lt64k", map[string]string{"media_msgs": "2", "part_files": "3",
			"part_bytes": "lt256k", "part_max": "lt64k"}},
		{" media_msgs=0 part_files=0 part_bytes=0 part_max=0", map[string]string{"media_msgs": "0", "part_files": "0",
			"part_bytes": "0", "part_max": "0"}},
		{" media_msgs=999999999 part_files=? part_bytes=? part_max=?", map[string]string{"media_msgs": "999999999", "part_files": "?",
			"part_bytes": "?", "part_max": "?"}},
		{" media_msgs=1 part_files=999999999 part_bytes=ge1g part_max=lt1g", map[string]string{"media_msgs": "1",
			"part_files": "999999999", "part_bytes": "ge1g", "part_max": "lt1g"}},
	} {
		got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", base+c.tail+"\n"))
		want := map[string]string{}
		for k, v := range five {
			want[k] = v
		}
		for k, v := range c.keys {
			want["signin_recbase_mms_"+k] = v
		}
		if len(got) != len(want) {
			t.Errorf("tail %q: %d keys %v, want %v", c.tail, len(got), got, want)
		}
		for k, v := range want {
			if got[k] != v {
				t.Errorf("tail %q: %s = %q, want %q", c.tail, k, got[k], v)
			}
		}
	}
	for _, w := range []string{"0", "lt16k", "lt64k", "lt256k", "lt1m", "lt4m", "lt16m", "lt64m", "lt256m", "lt1g", "ge1g", "?"} {
		got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", base+" media_msgs=1 part_files=1 part_bytes="+w+" part_max="+w+"\n"))
		if got["signin_recbase_mms_part_bytes"] != w || got["signin_recbase_mms_part_max"] != w {
			t.Errorf("ladder word %q: part_bytes %q part_max %q", w, got["signin_recbase_mms_part_bytes"], got["signin_recbase_mms_part_max"])
		}
	}
}

// NWP-20261225-06: rec_contact.go's line reaches its eight keys beside the sms ones, and a malformed one makes the file
// unreadable, as any other line does.
func TestSigninSummaryRecContact(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 recbase kind=sms rows=40 dup=2 field_bytes=4100 table_bytes=2900\n"+
			"v=1 recbase kind=contact rows=12 unminted=3 multi=1 deleted=2 dup=1 synced=30 field_bytes=4321 table_bytes=321\n"))
	want := map[string]string{
		"signin_recbase_sms_rows": "40", "signin_recbase_sms_dup": "2", "signin_recbase_sms_field_bytes": "4100",
		"signin_recbase_sms_table_bytes": "2900",
		"signin_recbase_contact_rows":    "12", "signin_recbase_contact_unminted": "3", "signin_recbase_contact_multi": "1",
		"signin_recbase_contact_deleted": "2", "signin_recbase_contact_dup": "1", "signin_recbase_contact_synced": "30",
		"signin_recbase_contact_field_bytes": "4321", "signin_recbase_contact_table_bytes": "321",
	}
	if len(got) != len(want) {
		t.Errorf("%d keys %v, want %v", len(got), got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	for _, bad := range []string{
		"v=1 recbase kind=contact rows=1 unminted=0 multi=0 deleted=0 dup=0 synced=0 field_bytes=2",
		"v=1 recbase kind=contact rows=1 multi=0 unminted=0 deleted=0 dup=0 synced=0 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=contact rows=1 unminted=0 multi=0 deleted=0 dup=0 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=contact rows=1 unminted=x multi=0 deleted=0 dup=0 synced=0 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=contact rows=1234567890 unminted=0 multi=0 deleted=0 dup=0 synced=0 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=contact rows=1 unminted=0 multi=0 deleted=0 dup=0 synced=0 field_bytes=2 table_bytes=3 extra=1",
		"v=1 recbase kind=contacts rows=1 unminted=0 multi=0 deleted=0 dup=0 synced=0 field_bytes=2 table_bytes=3",
	} {
		if g := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase=in ms=5\n"+bad+"\n")); g["signin_summary"] != "unreadable" || len(g) != 1 {
			t.Errorf("malformed %q: %v, want unreadable alone", bad, g)
		}
	}
}

// NWP-20261225-08: rec_event.go's line reaches its seven keys beside the sms and mms lines' keys, which read as before,
// and a malformed one makes the file unreadable, as any other line does.
func TestSigninSummaryRecEvent(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 recbase kind=sms rows=40 dup=2 field_bytes=4100 table_bytes=2900\n"+
			"v=1 recbase kind=mms rows=5 dup=1 field_bytes=600 media=3 table_bytes=400\n"+
			"v=1 recbase kind=event rows=12 nouid=3 deleted=2 dup=1 synced=57 field_bytes=2048 table_bytes=1100\n"))
	want := map[string]string{
		"signin_recbase_sms_rows": "40", "signin_recbase_sms_dup": "2", "signin_recbase_sms_field_bytes": "4100",
		"signin_recbase_sms_table_bytes": "2900",
		"signin_recbase_mms_rows":        "5", "signin_recbase_mms_dup": "1", "signin_recbase_mms_field_bytes": "600",
		"signin_recbase_mms_media": "3", "signin_recbase_mms_table_bytes": "400",
		"signin_recbase_event_rows": "12", "signin_recbase_event_nouid": "3", "signin_recbase_event_deleted": "2",
		"signin_recbase_event_dup": "1", "signin_recbase_event_synced": "57", "signin_recbase_event_field_bytes": "2048",
		"signin_recbase_event_table_bytes": "1100",
	}
	if len(got) != len(want) {
		t.Errorf("%d keys %v, want %v", len(got), got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	for _, bad := range []string{
		"v=1 recbase kind=event rows=1 nouid=0 deleted=0 dup=0 synced=0 field_bytes=2",
		"v=1 recbase kind=event rows=1 dup=0 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=event rows=1 nouid=0 deleted=0 dup=0 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=event rows=1 nouid=0 deleted=0 dup=0 synced=x field_bytes=2 table_bytes=3",
		"v=1 recbase kind=event rows=1 deleted=0 nouid=0 dup=0 synced=0 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=event rows=1234567890 nouid=0 deleted=0 dup=0 synced=0 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=event rows=1 nouid=0 deleted=0 dup=0 synced=0 field_bytes=2 table_bytes=3 extra=1",
	} {
		if g := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase=in ms=5\n"+bad+"\n")); g["signin_summary"] != "unreadable" || len(g) != 1 {
			t.Errorf("malformed %q: %v, want unreadable alone", bad, g)
		}
	}
}
