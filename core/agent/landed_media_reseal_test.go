package main

// NWP-20261217-25: the first #media seal after a reboot, over the files the after-gate lander landed. The backlog row
// "The first `#media` seal after an agent or OS change re-uploads the photos the after-gate lander landed, about the
// whole library, instead of recognising them" measured a seal right after a flash that sent the whole library again.
//
// The test plays a fresh boot: a new state dir and a new blob-cache dir, the in-memory blob and content caches
// emptied, the #media restore split by mediaRestorePlan and streamed by cdcRestore, then every background file landed
// by landBackground with NOWHERE_BLOBCACHE UNSET (mediad's script exports none). The lander gets the seal's cache dir
// only as landerInput.cacheDir, as startBgLander passes mediad's state dir. Before the seal the in-memory caches are emptied again, so the seal reads what is on disk in
// the blob-cache dir and nothing the lander left in this process's maps.

import (
	"fmt"
	"math/rand"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// lmrPuts records what the cap store was asked to write, in order: every blob key and its size, and the bytes of every
// PUT (blobs and pointers).
type lmrPuts struct {
	mu    sync.Mutex
	keys  []string
	size  map[string]int
	bytes int
}

// lmrWrites is one seal's writes as the store saw them.
type lmrWrites struct {
	keys  []string       // blob keys, in order
	size  map[string]int // blob key -> body bytes
	bytes int            // every PUT body, pointers included
}

func (p *lmrPuts) take() lmrWrites {
	p.mu.Lock()
	defer p.mu.Unlock()
	out := lmrWrites{keys: p.keys, size: p.size, bytes: p.bytes}
	p.keys, p.size, p.bytes = nil, map[string]int{}, 0
	return out
}

// lmrNoise is n pseudo-random bytes from seed: the content-defined chunker cuts it into several chunks.
func lmrNoise(seed int64, n int) string {
	b := make([]byte, n)
	rand.New(rand.NewSource(seed)).Read(b)
	return string(b)
}

// lmrResetCaches empties the process's blob and content caches, as a new agent process starts them.
func lmrResetCaches() {
	blobCacheMu.Lock()
	blobCache = nil
	blobCacheMu.Unlock()
	contentCacheMu.Lock()
	contentCache = nil
	contentCacheLoadedTag = ""
	contentCacheMu.Unlock()
}

// lmrSetup seals a #media tree whose photos are background files under the after-gate split, on device a. It returns
// the store, the head and its manifest, and a counter of the blob writes from now on.
func lmrSetup(t *testing.T, name string) (*ncStore, *ncDevice, string, chunkManifest, *lmrPuts) {
	t.Helper()
	ncEnv(t)
	t.Cleanup(lmrResetCaches)
	lmrResetCaches()
	s := newNCStore(t)
	puts := &lmrPuts{size: map[string]int{}}
	capStorePutHook = func(k string, body []byte) error {
		puts.mu.Lock()
		defer puts.mu.Unlock()
		puts.bytes += len(body)
		if h, ok := strings.CutPrefix(k, "blob/"); ok {
			puts.keys = append(puts.keys, h)
			puts.size[h] = len(body)
		}
		return nil
	}
	t.Cleanup(func() { capStorePutHook = nil })
	pass := "landed reseal pass " + name
	createVault(s.base, name, pass)
	a := ncNewDevice(t, s, name, pass)
	for i := 0; i < 6; i++ {
		// Each photo is incompressible and spans several chunks, under mediaUserMinBytes (1 MiB) so it stays essential.
		a.putAt(fmt.Sprintf("DCIM/Camera/IMG_%04d.jpg", i), lmrNoise(int64(i), 600<<10), ncMtime.Add(time.Duration(i)*time.Hour))
	}
	a.putAt("Pictures/Screenshots/shot.png", lmrNoise(99, 300<<10), ncMtime)
	for f := 0; f < 20; f++ {
		a.putAt(fmt.Sprintf("Documents/n%02d.txt", f), strings.Repeat(fmt.Sprintf("note %d. ", f), 40+f), ncMtime)
	}
	// Every directory gets a fixed old mtime, as the files have: a landing's write then moves a parent's mtime away from
	// the head's in every run, not only when the landing falls in another second than the setup.
	if err := filepath.WalkDir(a.work, func(p string, d os.DirEntry, err error) error {
		if err == nil && d.IsDir() && p != a.work {
			err = os.Chtimes(p, ncMtime, ncMtime)
		}
		return err
	}); err != nil {
		t.Fatal(err)
	}
	if _, msg := a.push(t); msg != "" {
		t.Fatalf("setup seal: %s", msg)
	}
	head := a.head("#media")
	if head == "" {
		t.Fatal("setup seal published no head")
	}
	m := headManifestOf(t, s.base, name+"#media", pass)
	if bg, _ := bgSplit(m); !m.EssIdx || len(bg) != 7 {
		t.Fatalf("the fixture does not split: EssIdx=%v, %d background file(s), want 7", m.EssIdx, len(bg))
	}
	puts.take()
	return s, a, head, m, puts
}

// lmrBoot is a fresh boot of a new device b: its own state dir and blob-cache dir, both empty, the caches emptied,
// and the #media restore as a sign-in does it. split true sets NOWHERE_MEDIA_AFTER_GATE, so the restore streams only
// the pre-gate chunks; false restores every file inline. It returns b and the scope key.
func lmrBoot(t *testing.T, s *ncStore, a *ncDevice, head string, m chunkManifest, split bool) (*ncDevice, []byte) {
	t.Helper()
	if split {
		t.Setenv("NOWHERE_MEDIA_AFTER_GATE", "1")
	} else {
		t.Setenv("NOWHERE_MEDIA_AFTER_GATE", "")
	}
	b := ncNewDevice(t, s, a.name, a.pass)
	if err := os.RemoveAll(b.work); err != nil {
		t.Fatal(err)
	}
	lmrResetCaches()
	t.Setenv("NOWHERE_BLOBCACHE", b.bc)
	t.Setenv("NOWHERE_STATE", b.state)
	profile := a.name + "#media"
	key := resolveDK(s.base, profile, a.pass, nil)
	captureStdout(t, func() {
		plan := mediaRestorePlan(profile, a.pass, head, m)
		if split != (len(plan.Chunks) < len(m.Chunks)) {
			t.Errorf("the restore streams %d of %d chunks; split=%v", len(plan.Chunks), len(m.Chunks), split)
		}
		cdcRestore(s.base, key, plan, b.work)
	})
	b.login(head)
	return b, key
}

// lmrLand runs landBackground over every background file of m, as mediad does: NOWHERE_BLOBCACHE unset, the state
// dir and the head's manifest blob given explicitly, as startBgLander gives them. Each opt edits the input before the
// run (NWP-20261220-19: a stop seam, or the empty cacheDir and manifest of a binary before NWP-20261217-25).
func lmrLand(t *testing.T, s *ncStore, b *ncDevice, key []byte, head string, m chunkManifest,
	fetch func(string, []byte, chunkManifest, essRegion) ([]byte, error), opts ...func(*landerInput)) landerCounts {
	t.Helper()
	prevBC := os.Getenv("NOWHERE_BLOBCACHE")
	os.Unsetenv("NOWHERE_BLOBCACHE")
	defer os.Setenv("NOWHERE_BLOBCACHE", prevBC)
	in := landerInput{base: s.base, key: key, dk: key, ref: profileRefV2(b.name+"#media", b.pass), dest: b.work,
		sleep: func(time.Duration) bool { return false }, fetch: fetch, cacheDir: b.bc, manifest: head}
	for _, opt := range opts {
		opt(&in)
	}
	var c landerCounts
	captureStdout(t, func() { c = landBackground(in, m) })
	return c
}

// lmrSealStats is one seal as the store and the agent counted it.
type lmrSealStats struct {
	w        lmrWrites
	netSkip  int64 // chunks the seal did not send because the blob cache knew them (the seal line's net-skipped)
	crypto   int64 // chunks reused in sealed form (the seal line's crypto-skipped)
	flushKiB int64 // what the seal line's `upload .../<KiB>` reports for this seal
	out      string
}

// lmrSeal seals b's #media tree with the caches emptied first, so the seal reads only the blob-cache dir, as a new
// agent process does. It returns what the store saw written and the agent's own counts for this seal.
func lmrSeal(t *testing.T, b *ncDevice, puts *lmrPuts) lmrSealStats {
	t.Helper()
	lmrResetCaches()
	puts.take()
	net0, crypto0 := atomic.LoadInt64(&blobCacheHits), atomic.LoadInt64(&contentCacheHits)
	flush0 := atomic.LoadInt64(&capFlushBytes)
	out, msg := b.push(t)
	if msg != "" {
		t.Fatalf("seal refused: %s", msg)
	}
	return lmrSealStats{w: puts.take(), netSkip: atomic.LoadInt64(&blobCacheHits) - net0,
		crypto: atomic.LoadInt64(&contentCacheHits) - crypto0, flushKiB: (atomic.LoadInt64(&capFlushBytes) - flush0) >> 10, out: out}
}

// lmrBgChunks is the set of chunk hashes in the spans of m's background files.
func lmrBgChunks(m chunkManifest) map[string]bool {
	bg, _ := bgSplit(m)
	out := map[string]bool{}
	for _, rel := range bg {
		r := m.Ess[rel]
		for _, h := range m.Chunks[r.S:r.E] {
			out[h] = true
		}
	}
	return out
}

// lmrCountIn is how many of keys are in set.
func lmrCountIn(keys []string, set map[string]bool) int {
	n := 0
	for _, k := range keys {
		if set[k] {
			n++
		}
	}
	return n
}

// lmrFileChunks is the set of chunk hashes inside any file's span of m: file content, as opposed to the manifest and
// the chunks of directory entries.
func lmrFileChunks(m chunkManifest) (set map[string]bool, spans int) {
	set = map[string]bool{}
	for _, r := range m.Ess {
		spans += r.E - r.S
		for _, h := range m.Chunks[r.S:r.E] {
			set[h] = true
		}
	}
	return set, spans
}

// lmrFirstSeal boots a new device on a fresh fixture under name, lands the background files when split, and seals
// with an empty scan cache. It checks that the seal wrote no chunk of file content (so none of a landed file), reused
// every chunk of every file in sealed form (crypto-skipped) and net-skipped every one of them. It returns b, the
// seal's counts and the head the boot restored.
func lmrFirstSeal(t *testing.T, name string, split bool) (*ncDevice, *lmrPuts, lmrSealStats, chunkManifest, string) {
	t.Helper()
	s, a, head, m, puts := lmrSetup(t, name)
	b, key := lmrBoot(t, s, a, head, m, split)
	if split {
		c := lmrLand(t, s, b, key, head, m, nil)
		if c.landed != 7 || c.pending != 0 || c.damaged != 0 {
			t.Fatalf("the lander landed %d, %d pending, %d damaged; want 7, 0, 0", c.landed, c.pending, c.damaged)
		}
	}
	bg := lmrBgChunks(m)
	if len(bg) <= 7 { // more chunks than files: some file spans several
		t.Fatalf("the background spans hold %d chunk(s): the fixture is too small to prove anything", len(bg))
	}
	first := lmrSeal(t, b, puts)
	if n := lmrCountIn(first.w.keys, bg); n != 0 {
		t.Errorf("the first seal after the boot wrote %d of the %d background chunk(s) again; want 0\n%s", n, len(bg), first.out)
	}
	m2 := headManifestOf(t, s.base, name+"#media", a.pass)
	files, spans := lmrFileChunks(m2)
	if n := lmrCountIn(first.w.keys, files); n != 0 {
		t.Errorf("the first seal after the boot wrote %d chunk(s) of file content; want 0\n%s", n, first.out)
	}
	if first.crypto < int64(spans) {
		t.Errorf("the first seal after the boot reused %d chunk(s) in sealed form; the files' spans hold %d\n%s",
			first.crypto, spans, first.out)
	}
	if first.netSkip < int64(spans) {
		t.Errorf("the first seal after the boot net-skipped %d chunk(s); the files' spans hold %d\n%s",
			first.netSkip, spans, first.out)
	}
	return b, puts, first, m2, head
}

// TestLandedMediaReseal_FirstSealAfterABootSendsNoLandedChunk is the row's case: a fresh boot, every background file
// landed by the lander, then a seal with an empty scan cache, measured against an unchanged warm seal of the same
// device right after it (the state dir kept, nothing changed). Asserted:
//   - the first seal writes no chunk of file content, and crypto-skips and net-skips every file chunk;
//   - it publishes the head it restored: the landing left every directory mtime as the head records it;
//   - it net-skips every chunk the head names;
//   - its upload, every PUT body counted (blobs, the manifest and the pointers), is no larger than the warm seal's.
//
// The inline subtest is the restore's own path (no lander): it seeds both caches for every chunk it decrypts, so its
// first seal must pass the file-chunk checks. It is not held to the byte bound: no lander runs to record the head's
// manifest, so that seal re-posts the unchanged manifest blob (the test logs its bytes).
func TestLandedMediaReseal_FirstSealAfterABootSendsNoLandedChunk(t *testing.T) {
	t.Run("inline", func(t *testing.T) {
		_, _, first, _, _ := lmrFirstSeal(t, "lmreseal03", false)
		t.Logf("first seal after an inline restore: %d byte(s) in %d blob(s) and the pointers", first.w.bytes, len(first.w.keys))
	})
	t.Run("landed", func(t *testing.T) {
		b, puts, first, m2, restored := lmrFirstSeal(t, "lmreseal01", true)
		if got := b.head("#media"); got != restored {
			t.Errorf("the first seal after the boot published a new head; want the restored one: the landing changed the tree\n%s", first.out)
		}
		// The warm seal must build: the no-change record of the first seal would skip it whole, which is no upload
		// at all. The row's warm seal built (it reported net-skipped chunks).
		if err := os.Remove(b.recordPath()); err != nil && !os.IsNotExist(err) {
			t.Fatal(err)
		}
		warm := lmrSeal(t, b, puts)
		if strings.Contains(warm.out, ncNoChangeMark) {
			t.Fatalf("the warm seal took the no-change path: it is not a seal to compare with\n%s", warm.out)
		}
		t.Logf("first seal after the boot: %d byte(s) in %d blob(s) and the pointers, %d KiB flushed, %d net-skipped, %d crypto-skipped",
			first.w.bytes, len(first.w.keys), first.flushKiB, first.netSkip, first.crypto)
		t.Logf("unchanged warm seal: %d byte(s) in %d blob(s) and the pointers, %d KiB flushed, %d net-skipped, %d crypto-skipped",
			warm.w.bytes, len(warm.w.keys), warm.flushKiB, warm.netSkip, warm.crypto)
		// The counter is compared with the chunks the head names, not with the warm seal's count: a chunk the warm
		// seal reuses through the scan cache is counted twice (cachedChunk, then postBlob's blobCacheKnown).
		if first.netSkip < int64(len(m2.Chunks)) {
			t.Errorf("the first seal net-skipped %d chunk(s); the head names %d; want every one net-skipped\n%s",
				first.netSkip, len(m2.Chunks), first.out)
		}
		if first.w.bytes > warm.w.bytes {
			t.Errorf("the first seal after the boot sent %d byte(s) in %d blob(s) and the pointers; the unchanged warm seal sent %d; want no more",
				first.w.bytes, len(first.w.keys), warm.w.bytes)
		}
	})
}

// lmrCacheFiles is the text of the content-cache and blob-cache files in b's cache dir.
func lmrCacheFiles(t *testing.T, b *ncDevice, key []byte) (content, blobs string) {
	t.Helper()
	c, err := os.ReadFile(filepath.Join(b.bc, "contentcache."+contentCacheTagFor(key)))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	bl, err := os.ReadFile(blobCachePathIn(b.bc))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	return string(c), string(bl)
}

// TestLandedMediaReseal_ASpanThatFailsItsCheckRecordsNothing: the index of one background rel names another rel's
// span, so every chunk of it decrypts and the span fails the name check. The lander counts it damaged, writes no file,
// and records none of that span's chunks in either cache: a mapping is written only for a span that passed.
func TestLandedMediaReseal_ASpanThatFailsItsCheckRecordsNothing(t *testing.T) {
	s, a, head, m, _ := lmrSetup(t, "lmreseal02")
	b, key := lmrBoot(t, s, a, head, m, true)
	const bad, other = "DCIM/Camera/IMG_0003.jpg", "DCIM/Camera/IMG_0004.jpg"
	mixed := m
	mixed.Ess = make(map[string]essRegion, len(m.Ess))
	for rel, r := range m.Ess {
		mixed.Ess[rel] = r
	}
	mixed.Ess[bad] = m.Ess[other] // the index points at another file's span
	delete(mixed.Ess, other)      // and nothing else fetches that span
	c := lmrLand(t, s, b, key, head, mixed, nil)
	if c.landed != 5 || c.damaged != 1 {
		t.Fatalf("the lander landed %d and counted %d damaged; want 5 and 1", c.landed, c.damaged)
	}
	if _, err := os.Lstat(filepath.Join(b.work, filepath.FromSlash(bad))); !os.IsNotExist(err) {
		t.Fatalf("the damaged rel was written (lstat err=%v)", err)
	}
	content, blobs := lmrCacheFiles(t, b, key)
	if !strings.Contains(content, m.Chunks[m.Ess["DCIM/Camera/IMG_0000.jpg"].S]) {
		t.Fatal("a landed file's chunk is not in the content cache: this test proves nothing")
	}
	r := m.Ess[other]
	for _, h := range m.Chunks[r.S:r.E] {
		if strings.Contains(content, h) {
			t.Errorf("a chunk of the span that failed its check is in the content cache")
		}
		if strings.Contains(blobs, h) {
			t.Errorf("a chunk of the span that failed its check is in the blob cache")
		}
	}
}

// lmrWantCounts fails t unless c is the run's want: landed, skipped, pending, and no damaged rel.
func lmrWantCounts(t *testing.T, run string, c landerCounts, landed, skipped, pending int) {
	t.Helper()
	if c.landed != landed || c.skipped != skipped || c.pending != pending || c.damaged != 0 {
		t.Fatalf("%s: the lander landed %d, skipped %d, %d pending, %d damaged; want %d, %d, %d, 0",
			run, c.landed, c.skipped, c.pending, c.damaged, landed, skipped, pending)
	}
}

// lmrStopAfter is a landerInput.stop seam that answers true once n rels have settled (onSettled), as mediad stops
// between files when the agent process ends.
func lmrStopAfter(n int) func(*landerInput) {
	return func(in *landerInput) {
		settled := 0
		in.onSettled = func(string, bool) { settled++ }
		in.stop = func() bool { return settled >= n }
	}
}

// lmrNoRecord is the lander of every binary before NWP-20261217-25: it writes the landed roster but no cache line and
// no manifest record.
func lmrNoRecord(in *landerInput) { in.cacheDir, in.manifest = "", "" }

// lmrSealPair seals b twice, as the landed subtest does: the first seal over the landed files, then an unchanged warm
// seal with the first seal's no-change record removed, so the warm seal builds. It logs both.
func lmrSealPair(t *testing.T, b *ncDevice, puts *lmrPuts) (first, warm lmrSealStats) {
	t.Helper()
	first = lmrSeal(t, b, puts)
	if err := os.Remove(b.recordPath()); err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	warm = lmrSeal(t, b, puts)
	if strings.Contains(warm.out, ncNoChangeMark) {
		t.Fatalf("the warm seal took the no-change path: it is not a seal to compare with\n%s", warm.out)
	}
	t.Logf("first seal after the new agent: %d byte(s) in %d blob(s) and the pointers, %d KiB flushed, %d net-skipped, %d crypto-skipped",
		first.w.bytes, len(first.w.keys), first.flushKiB, first.netSkip, first.crypto)
	t.Logf("unchanged warm seal: %d byte(s) in %d blob(s) and the pointers, %d KiB flushed, %d net-skipped, %d crypto-skipped",
		warm.w.bytes, len(warm.w.keys), warm.flushKiB, warm.netSkip, warm.crypto)
	return first, warm
}

// lmrAssertAsWarm is the landed subtest's assertions over a first seal and its warm seal: no chunk of file content
// written, every file chunk crypto-skipped and net-skipped, every chunk the head names net-skipped, the restored head
// published unchanged, and no more bytes than the warm seal.
func lmrAssertAsWarm(t *testing.T, s *ncStore, a, b *ncDevice, restored string, first, warm lmrSealStats) {
	t.Helper()
	m2 := headManifestOf(t, s.base, a.name+"#media", a.pass)
	files, spans := lmrFileChunks(m2)
	if n := lmrCountIn(first.w.keys, files); n != 0 {
		t.Errorf("the first seal after the new agent wrote %d chunk(s) of file content; want 0\n%s", n, first.out)
	}
	if first.crypto < int64(spans) {
		t.Errorf("the first seal after the new agent reused %d chunk(s) in sealed form; the files' spans hold %d\n%s",
			first.crypto, spans, first.out)
	}
	if first.netSkip < int64(len(m2.Chunks)) {
		t.Errorf("the first seal after the new agent net-skipped %d chunk(s); the head names %d; want every one net-skipped\n%s",
			first.netSkip, len(m2.Chunks), first.out)
	}
	if got := b.head("#media"); got != restored {
		t.Errorf("the first seal after the new agent published a new head; want the restored one\n%s", first.out)
	}
	if first.w.bytes > warm.w.bytes {
		t.Errorf("the first seal after the new agent sent %d byte(s) in %d blob(s) and the pointers; the unchanged warm seal sent %d; want no more",
			first.w.bytes, len(first.w.keys), warm.w.bytes)
	}
}

// TestLandedMediaReseal_FirstSealAfterANewAgentWithNoReboot is the row "The first `#media` seal after a new agent
// binary with no reboot is not shown to recognise the photos the after-gate lander landed" (NWP-20261220-19): a new
// agent process with the state dir kept. lmrResetCaches empties the in-memory caches, as a new process starts them;
// NOWHERE_STATE (the landed roster under restore-receipts) and the blob-cache dir (b.bc) stay. A second lander run then
// finds the roster's rels and does not visit them, and a seal follows.
//   - restarted after the landing: the second run lands, skips and leaves pending 0; the seal is held to the landed
//     subtest's assertions.
//   - restarted mid-landing: the first run stops after 3 files with 4 pending; the second lands the 4 and skips 0; the
//     same assertions.
//   - the old binary recorded nothing: the first run records no cache line (every binary before NWP-20261217-25). This
//     is MEASURED ONLY: it happens once per device, and every fielded device already runs a recording binary.
func TestLandedMediaReseal_FirstSealAfterANewAgentWithNoReboot(t *testing.T) {
	t.Run("restarted after the landing", func(t *testing.T) {
		s, a, head, m, puts := lmrSetup(t, "lmreseal04")
		b, key := lmrBoot(t, s, a, head, m, true)
		lmrWantCounts(t, "the first run", lmrLand(t, s, b, key, head, m, nil), 7, 0, 0)
		lmrResetCaches() // the new agent binary: a new process, the state dir and b.bc kept
		lmrWantCounts(t, "the run of the new agent", lmrLand(t, s, b, key, head, m, nil), 0, 0, 0)
		first, warm := lmrSealPair(t, b, puts)
		lmrAssertAsWarm(t, s, a, b, head, first, warm)
	})
	t.Run("restarted mid-landing", func(t *testing.T) {
		s, a, head, m, puts := lmrSetup(t, "lmreseal05")
		b, key := lmrBoot(t, s, a, head, m, true)
		lmrWantCounts(t, "the stopped run", lmrLand(t, s, b, key, head, m, nil, lmrStopAfter(3)), 3, 0, 4)
		lmrResetCaches()
		lmrWantCounts(t, "the run of the new agent", lmrLand(t, s, b, key, head, m, nil), 4, 0, 0)
		first, warm := lmrSealPair(t, b, puts)
		lmrAssertAsWarm(t, s, a, b, head, first, warm)
	})
	t.Run("the old binary recorded nothing", func(t *testing.T) {
		s, a, head, m, puts := lmrSetup(t, "lmreseal06")
		b, key := lmrBoot(t, s, a, head, m, true)
		lmrWantCounts(t, "the old binary's run", lmrLand(t, s, b, key, head, m, nil, lmrNoRecord), 7, 0, 0)
		if content, _ := lmrCacheFiles(t, b, key); strings.Contains(content, m.Chunks[m.Ess["DCIM/Camera/IMG_0000.jpg"].S]) {
			t.Fatal("the old binary's run wrote a content-cache line for a landed file: this is not the old binary")
		}
		lmrResetCaches()
		lmrWantCounts(t, "the run of the new agent", lmrLand(t, s, b, key, head, m, nil), 0, 0, 0)
		first, warm := lmrSealPair(t, b, puts)
		t.Logf("MEASURED, not asserted: the one-time first seal after a binary that recorded nothing sent %d byte(s) (%d net-skipped) against a warm %d byte(s)",
			first.w.bytes, first.netSkip, warm.w.bytes)
	})
}
