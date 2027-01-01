package main

// NWP-20261211-01: slice 1c (converge_retry.go). The model drives the REAL loop and the REAL verdict (convergeRetake,
// on 1b's convergeMoved) with N writers against one in-memory head; the handset tests run pushProfile on
// converge_test.go's multi-scope phones, each with its own state and blob cache, and every test its own profile.

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

// ---------------------------------------------------------------------------------------------------
// the model
// ---------------------------------------------------------------------------------------------------

func crDigest(s string) string {
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:16])
}

// crManifest is a manifest with one chunk per unit, in name order, and a footer.
func crManifest(units map[string]string) chunkManifest {
	names := make([]string, 0, len(units))
	for u := range units {
		names = append(names, u)
	}
	sort.Strings(names)
	m := chunkManifest{PkgSpan: map[string][][2]int{}, PkgSum: map[string]string{}, PkgIdx: true}
	for _, u := range names {
		m.PkgSpan[u] = [][2]int{{len(m.Chunks), len(m.Chunks) + 1}}
		m.PkgSum[u] = units[u]
		m.Chunks = append(m.Chunks, "c:"+u+":"+units[u])
	}
	m.Chunks = append(m.Chunks, "footer")
	return m
}

// crStore is one head that refuses a PUT against a head that moved.
type crStore struct {
	mu     sync.Mutex
	head   string
	heads  map[string]chunkManifest
	n      int
	landed []int // writer ids, in landing order
}

func (s *crStore) read() (string, chunkManifest, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.head, s.heads[s.head], true
}

func (s *crStore) put(w int, expect string, m chunkManifest) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.head != expect {
		return false
	}
	s.n++
	s.head = fmt.Sprintf("h%d", s.n)
	s.heads[s.head] = m
	s.landed = append(s.landed, w)
	return true
}

type crWriter struct {
	attempts int
	landed   bool
	discard  map[string]bool
}

func crRunWriters(t *testing.T, n int) (*crStore, []crWriter) {
	t.Helper()
	oldSleep := convergeSleep
	convergeSleep = func(d time.Duration) { time.Sleep(d / 250) } // 1-4 ms per attempt k, so the retries overlap
	t.Cleanup(func() { convergeSleep = oldSleep })
	base := map[string]string{"shared": crDigest("base shared")}
	for w := 0; w < n; w++ {
		for _, u := range []string{"u0", "u1"} {
			base[fmt.Sprintf("w%d.%s", w, u)] = crDigest("base")
		}
	}
	st := &crStore{head: "h0", heads: map[string]chunkManifest{"h0": crManifest(base)}}
	out := make([]crWriter, n)
	start := make(chan struct{})
	var wg sync.WaitGroup
	for w := 0; w < n; w++ {
		wg.Add(1)
		go func(w int) {
			defer wg.Done()
			local := map[string]string{}
			for u, d := range base {
				local[u] = d
			}
			for _, u := range []string{fmt.Sprintf("w%d.u0", w), fmt.Sprintf("w%d.u1", w), "shared"} {
				local[u] = crDigest(fmt.Sprintf("writer %d %s", w, u))
			}
			walked := crManifest(local)
			<-start
			out[w].attempts = 1
			if st.put(w, "h0", walked) {
				out[w].landed = true
				return
			}
			var pending convergeRetaken
			res := convergeRetryLoop(convergeRetryOps{
				stop: func() bool { return false },
				read: st.read,
				build: func(h string, m chunkManifest) (string, bool) {
					rt, ok := convergeRetake(base, local, nil, nil, walked, m)
					if !ok {
						return "", false
					}
					pending = rt
					time.Sleep(5 * time.Millisecond) // the walk-free assembly still takes a while: the reads overlap
					return "x", true
				},
				put: func(h, _ string) convergePut {
					if st.put(w, h, pending.m) {
						return cpLanded
					}
					return cpStale
				},
			})
			out[w].attempts += res.attempts
			out[w].landed = res.landed
			out[w].discard = pending.discard
		}(w)
	}
	close(start)
	wg.Wait()
	return st, out
}

// NWriters: N=4 and N=6 writers released by one barrier, each changing its own two units and one shared unit.
func TestConvergeRetryNWriters(t *testing.T) {
	t.Run("N=4", func(t *testing.T) {
		st, ws := crRunWriters(t, 4)
		final := st.heads[st.head]
		for w, r := range ws {
			if !r.landed || r.attempts > 1+convergeRetries {
				t.Fatalf("writer %d: landed=%v after %d attempt(s), want landed within %d", w, r.landed, r.attempts, 1+convergeRetries)
			}
			for _, u := range []string{"u0", "u1"} {
				unit := fmt.Sprintf("w%d.%s", w, u)
				if final.PkgSum[unit] != crDigest(fmt.Sprintf("writer %d %s", w, unit)) {
					t.Fatalf("the final head lost writer %d's %s", w, unit)
				}
			}
		}
		first := st.landed[0]
		if final.PkgSum["shared"] != crDigest(fmt.Sprintf("writer %d shared", first)) {
			t.Fatalf("the shared unit is not the first lander's (writer %d)", first)
		}
		for w, r := range ws {
			if w != first && !r.discard["shared"] {
				t.Fatalf("writer %d lost the shared unit and did not list it as a discard", w)
			}
		}
	})
	t.Run("N=6", func(t *testing.T) {
		st, ws := crRunWriters(t, 6)
		in := map[int]bool{}
		for _, w := range st.landed {
			in[w] = true
		}
		for w, r := range ws {
			if r.landed != in[w] {
				t.Fatalf("writer %d reported landed=%v, the store says %v", w, r.landed, in[w])
			}
			if !r.landed && r.attempts != 1+convergeRetries {
				t.Fatalf("writer %d gave up after %d attempt(s), want %d", w, r.attempts, 1+convergeRetries)
			}
		}
	})
}

// Backoff: attempt k waits in [250k, 1000k) ms, at random; a stop ends the loop before the next attempt.
func TestConvergeRetryBackoff(t *testing.T) {
	seen := map[time.Duration]bool{}
	for k := 1; k <= convergeRetries; k++ {
		for i := 0; i < 64; i++ {
			d := convergeBackoff(k)
			if d < time.Duration(250*k)*time.Millisecond || d >= time.Duration(1000*k)*time.Millisecond {
				t.Fatalf("attempt %d waits %v", k, d)
			}
			seen[d] = true
		}
	}
	if len(seen) < 8 {
		t.Fatalf("the backoff is not randomised: %d distinct waits", len(seen))
	}
	oldRand, oldSleep := convergeRand, convergeSleep
	t.Cleanup(func() { convergeRand, convergeSleep = oldRand, oldSleep })
	convergeRand = func() float64 { return 0 }
	var slept []time.Duration
	convergeSleep = func(d time.Duration) { slept = append(slept, d) }
	stop := false
	res := convergeRetryLoop(convergeRetryOps{
		stop:  func() bool { return stop },
		read:  func() (string, chunkManifest, bool) { return "h", chunkManifest{}, true },
		build: func(string, chunkManifest) (string, bool) { return "v", true },
		put:   func(string, string) convergePut { stop = true; return cpStale },
	})
	if res.attempts != 1 || !res.stopped || res.landed || len(slept) != 1 || slept[0] != 250*time.Millisecond {
		t.Fatalf("a stop after attempt 1: %+v, slept %v", res, slept)
	}
}

// ---------------------------------------------------------------------------------------------------
// the handset model
// ---------------------------------------------------------------------------------------------------

func crNoSleep(t *testing.T) {
	old := convergeSleep
	convergeSleep = func(time.Duration) {}
	t.Cleanup(func() { convergeSleep = old })
}

// crRace: B publishes its vault change, the store is put back to the head A restored, and A changes com.a.x.
type crRace struct {
	a, b        *cvPhone
	st          *cvStore
	key, h0, hb string
}

// set puts v at the vault's head key, as another handset's PUT would.
func (r *crRace) set(v string) {
	r.st.mu.Lock()
	r.st.refs[r.key] = v
	r.st.mu.Unlock()
}

func (r *crRace) get() string {
	r.st.mu.Lock()
	defer r.st.mu.Unlock()
	return r.st.refs[r.key]
}

func crSetup(t *testing.T, name, mode string, shared bool) *crRace {
	t.Helper()
	return crSetupFrom(t, name, mode, shared, cvSeed(t, name))
}

// crSetupFrom is crSetup over a given seeded store, so the bare head can be another shape than cvSeed's vault.
func crSetupFrom(t *testing.T, name, mode string, shared bool, seed *cvStore) *crRace {
	t.Helper()
	crNoSleep(t)
	ps, st := cvWorldFrom(t, name, mode, 2, seed, "com.a.x", "com.b.y")
	r := &crRace{a: ps[0], b: ps[1], st: st}
	r.h0 = r.a.headOf("")
	r.a.do(func() { r.key = strings.TrimPrefix(headKey(r.a.base, r.a.name, r.a.pass), "ref/") })
	if r.get() != r.h0 {
		t.Fatalf("the head key %q does not hold the head %q", r.key, r.h0)
	}
	r.b.change("com.b.y", "B1", "")
	if shared {
		r.b.change("com.a.x", "B1", "")
	}
	if rf, l := r.b.sealIn("r1", ""); rf != "" {
		t.Fatalf("B's vault: %s\n%s", rf, l)
	}
	r.hb = r.b.headOf("")
	r.set(r.h0)
	r.a.change("com.a.x", "A1", "")
	return r
}

// sealLosing seals A's vault with B's head landing between A's verdicts and A's PUT.
func (r *crRace) sealLosing(t *testing.T, round string) (string, string) {
	t.Helper()
	once := false
	convergeAfterPlanHook = func() {
		if !once {
			once = true
			r.set(r.hb)
		}
	}
	defer func() { convergeAfterPlanHook = nil }()
	return r.a.sealIn(round, "")
}

// crPublished reads p's record of the scopes a round published and confirmed (convergeNotePublished).
func crPublished(p *cvPhone, round string) map[string][]string {
	var r convergePublished
	p.do(func() { convergeRead(convergePublishedFile(p.name, p.pass, round), &r) })
	return r.Local
}

func crVault(t *testing.T, r *crRace, head string) *vault {
	t.Helper()
	r.st.mu.Lock()
	b := r.st.blobs[head]
	r.st.mu.Unlock()
	v, ok := parseVault(b)
	if !ok {
		t.Fatalf("head %s is not a vault", short(head))
	}
	return v
}

// Lands: A and B change different packages; A is refused once and its retry lands a head holding both.
func TestConvergeRetryLands(t *testing.T) {
	r := crSetup(t, "crlands", "1", false)
	rf, l := r.sealLosing(t, "r2")
	if rf != "" {
		t.Fatalf("A's retry did not land: %s\n%s", rf, l)
	}
	if !strings.Contains(l, "converge on: retry scope vault attempts=1 landed flipped=1 skewed=0 base advanced") {
		t.Fatalf("no landed retry line:\n%s", l)
	}
	cvWant(t, r.a, "", "com.a.x", "A1 ")
	cvWant(t, r.a, "", "com.b.y", "B1 ")
	if cvDiscards(r.a) != "" {
		t.Fatalf("a retry over a different package listed a discard: %q", cvDiscards(r.a))
	}
}

// Pinned: one shared package. A's retry takes B's copy, pins it and lists it as a discard.
func TestConvergeRetryPinned(t *testing.T) {
	r := crSetup(t, "crpinned", "1", true)
	if rf, l := r.sealLosing(t, "r2"); rf != "" {
		t.Fatalf("A's retry did not land: %s\n%s", rf, l)
	}
	cvWant(t, r.a, "", "com.a.x", "B1 ")
	if d := cvDiscards(r.a); !strings.HasPrefix(d, "com.a.x\tvault\t") {
		t.Fatalf("the lost package is not on A's discard list: %q", d)
	}
	var pins map[string]bool
	r.a.do(func() { pins = convergeLoadPins(r.a.name, r.a.pass) })
	if !pins["com.a.x"] {
		t.Fatalf("the lost package is not pinned: %v", pins)
	}
}

// GivesUp: the head moves before every PUT. Four refusals; the refusal stands and the head is the last mover's.
func TestConvergeRetryGivesUp(t *testing.T) {
	r := crSetup(t, "crgivesup", "1", false)
	last := ""
	convergeRetryPutHook = func() {
		last = r.hb
		if r.get() == r.hb {
			last = r.h0
		}
		r.set(last)
	}
	defer func() { convergeRetryPutHook = nil }()
	rf, l := r.sealLosing(t, "r2")
	if rf == "" {
		t.Fatalf("a retry landed over a head that moved before its PUT:\n%s", l)
	}
	if !strings.Contains(l, "attempts=3 gave-up") {
		t.Fatalf("no gave-up line:\n%s", l)
	}
	if n := strings.Count(l, "PUBLISH REFUSED"); n != 4 {
		t.Fatalf("%d refusals, want 4:\n%s", n, l)
	}
	if got := r.get(); got != last {
		t.Fatalf("the head is %s, want the last mover's %s", short(got), short(last))
	}
}

// NotStale: a fence refusal and a stop are never retried.
func TestConvergeRetryNotStale(t *testing.T) {
	t.Setenv("NOWHERE_CONVERGE", "1")
	c := &convergeRun{plan: &convergePlan{apply: true}, profile: "crnotstale", pass: cvPass, base: newHTTPStore(t)}
	t.Cleanup(func() {
		sealExpectMu.Lock()
		sealStaleHit, sealFenceHit = false, false
		sealExpectMu.Unlock()
		sealStopped.Store(false)
	})
	sealRefused, sealRefusedWhy = false, ""
	sealExpectMu.Lock()
	sealStaleHit, sealFenceHit = true, true
	sealExpectMu.Unlock()
	if c.eligible(true) {
		t.Fatal("a fence refusal is retried")
	}
	sealExpectMu.Lock()
	sealFenceHit = false
	sealExpectMu.Unlock()
	if !c.eligible(true) {
		t.Fatal("a stale refusal alone is not retried (the control)")
	}
	sealStopped.Store(true)
	if c.eligible(true) || c.after(true) != "" {
		t.Fatal("a stopped push is retried")
	}
}

// Off: unset and measure never retry; the refusal stands.
func TestConvergeRetryOff(t *testing.T) {
	for _, mode := range []string{"", "measure"} {
		t.Run("mode="+mode, func(t *testing.T) {
			r := crSetup(t, "croff"+mode, mode, false)
			rf, l := r.sealLosing(t, "r2")
			if rf == "" || strings.Contains(l, "retry scope") {
				t.Fatalf("NOWHERE_CONVERGE=%q retried (refused %q):\n%s", mode, rf, l)
			}
			if r.get() != r.hb {
				t.Fatal("the refused push changed the head")
			}
		})
	}
}

// VaultFields: A's retry over B's landed vault publishes Version = B's + 1 with B's head in its History.
func TestConvergeRetryVaultFields(t *testing.T) {
	r := crSetup(t, "crvault", "1", false)
	if rf, l := r.sealLosing(t, "r2"); rf != "" {
		t.Fatalf("A's retry did not land: %s\n%s", rf, l)
	}
	vb, va := crVault(t, r, r.hb), crVault(t, r, r.get())
	if va.Version != vb.Version+1 {
		t.Fatalf("the retry's vault is v%d, want B's v%d + 1", va.Version, vb.Version)
	}
	found := false
	for _, h := range va.History {
		found = found || h.Manifest == vb.Manifest
	}
	if !found {
		t.Fatal("the retry's vault History does not hold B's head")
	}
}

// RecoveryRef: B's seal published its head at ref/<RecoveryRef>; A's retry merges over B's head and republishes the
// recovery ref beside the merged vault head, so the recovery side names the vault the passphrase side names (backlog
// row "`ref/<RecoveryRef>` is LAST-WRITER-WINS and the compare-and-swap guard cannot see it", NWP-20270104-10).
func TestConvergeRetryRecoveryRef(t *testing.T) {
	r := crSetup(t, "crrecref", "1", false)
	rref := crVault(t, r, r.h0).RecoveryRef
	if rref == "" {
		t.Fatalf("the seeded vault at head %s names no recovery ref", short(r.h0))
	}
	recovery := func() string {
		r.st.mu.Lock()
		defer r.st.mu.Unlock()
		return strings.TrimSpace(r.st.refs[rref])
	}
	if got := r.get(); got != r.h0 {
		t.Fatalf("before A's seal the head key names %s, want A's restored head %s", short(got), short(r.h0))
	}
	if got := recovery(); got != r.hb {
		t.Fatalf("before A's seal the recovery ref names %s, want B's head %s", short(got), short(r.hb))
	}
	if rf, l := r.sealLosing(t, "r2"); rf != "" {
		t.Fatalf("A's retry did not land: %s\n%s", rf, l)
	}
	h := r.get()
	if h == r.h0 || h == r.hb {
		t.Fatalf("after A's retry the head key names %s, want a merged head (not A's restored %s, not B's %s)",
			short(h), short(r.h0), short(r.hb))
	}
	got := recovery()
	if got != h {
		t.Fatalf("after A's retry the recovery ref names %s, want the merged head %s the head key names", short(got), short(h))
	}
	vh := crVault(t, r, h)
	if vh.RecoveryRef != rref {
		t.Fatalf("the merged vault at head %s names recovery ref %s, want %s", short(h), short(vh.RecoveryRef), short(rref))
	}
	if vr := crVault(t, r, got); !reflect.DeepEqual(vr, vh) {
		t.Fatalf("the recovery ref's vault (%s) is not the head key's vault (%s)", short(got), short(h))
	}
}

// ReadBack: a head overwritten after A's PUT leaves A's base where it was, and A's next round still publishes A's
// change; with no overwrite A's base is the head A published.
func TestConvergeRetryReadBack(t *testing.T) {
	baseOf := func(p *cvPhone) (b convergeBase) {
		p.do(func() { b, _ = convergeReadBase(profileRefV2(p.name, p.pass)) })
		return b
	}
	t.Run("overwritten", func(t *testing.T) {
		r := crSetup(t, "crreadback", "1", false)
		convergeReadBackHook = func() { r.set(r.hb) }
		rf, l := r.a.sealIn("r2", "")
		convergeReadBackHook = nil
		if rf != "" {
			t.Fatalf("A's vault: %s\n%s", rf, l)
		}
		if !strings.Contains(l, "base-held") {
			t.Fatalf("no base-held line:\n%s", l)
		}
		if b := baseOf(r.a); b.Head != r.h0 {
			t.Fatalf("A's base moved to %s, want the restored %s", short(b.Head), short(r.h0))
		}
		if rf, l := r.a.sealIn("r3", ""); rf != "" {
			t.Fatalf("A's next round: %s\n%s", rf, l)
		}
		cvWant(t, r.a, "", "com.a.x", "A1 ")
		cvWant(t, r.a, "", "com.b.y", "B1 ")
	})
	t.Run("kept", func(t *testing.T) {
		r := crSetup(t, "crreadkept", "1", false)
		if rf, l := r.a.sealIn("r2", ""); rf != "" {
			t.Fatalf("A's vault: %s\n%s", rf, l)
		}
		b := baseOf(r.a)
		var m chunkManifest
		r.a.do(func() { _, m, _ = convergeRemoteHead(r.a.base, r.a.name, r.a.pass) })
		want, _ := pkgSumOf(m)
		if b.Head != r.get() || fmt.Sprint(b.Sum) != fmt.Sprint(want) {
			t.Fatalf("A's base is %s, want the published head %s and its digests", short(b.Head), short(r.get()))
		}
	})
}

// CapMode: Lands in cap mode on cap_test.go's fixture. The retry bracket leases only the manifest blob, the vault
// blob and the pointers; no blob is leased twice in the push.
func TestConvergeRetryCapMode(t *testing.T) {
	crNoSleep(t)
	objs, mu := capLockEnv(t)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", "1")
	cvWriteOwn(t, cvOwnDefault)
	t.Setenv("NOWHERE_SEQ_GUARD", "0")
	contentCache = nil
	t.Cleanup(resetSealCaches)
	t.Cleanup(clearStaleHit)
	const name = "crcapmode"
	createVault("s3", name, cvPass)
	a, b := newCvPhone(t, "s3", name), newCvPhone(t, "s3", name)
	for _, pkg := range []string{"com.a.x", "com.b.y"} {
		a.change(pkg, "seed "+pkg, cvAllScopes...)
	}
	a.save("seed")
	a.login()
	b.login()
	var key string
	a.do(func() { key = strings.TrimPrefix(headKey(a.base, a.name, a.pass), "ref/") })
	h0 := a.headOf("")
	set := func(v string) {
		mu.Lock()
		objs["ref/"+key] = []byte(v)
		mu.Unlock()
	}
	b.change("com.b.y", "B1", "")
	if rf, l := b.sealIn("r1", ""); rf != "" {
		t.Fatalf("B's vault: %s\n%s", rf, l)
	}
	hb := b.headOf("")
	set(h0)
	a.change("com.a.x", "A1", "")

	var leases [][]string
	capStoreLeaseSeen = func(req leaseReq) {
		var ks []string
		for k := range req.Refs {
			ks = append(ks, k)
		}
		sort.Strings(ks)
		leases = append(leases, ks)
	}
	once := false
	convergeAfterPlanHook = func() {
		if !once {
			once = true
			set(hb)
		}
	}
	rf, l := a.sealIn("r2", "")
	convergeAfterPlanHook, capStoreLeaseSeen = nil, nil
	if rf != "" {
		t.Fatalf("A's retry did not land in cap mode: %s\n%s", rf, l)
	}
	if !strings.Contains(l, "retry scope vault attempts=1 landed") {
		t.Fatalf("no landed retry line:\n%s", l)
	}
	cvWant(t, a, "", "com.a.x", "A1 ")
	cvWant(t, a, "", "com.b.y", "B1 ")
	if len(leases) < 2 {
		t.Fatalf("%d lease(s), want the first flush's and the retry's", len(leases))
	}
	retry := leases[len(leases)-1]
	blobs := 0
	for _, k := range retry {
		if strings.HasPrefix(k, "blob/") {
			blobs++
		}
	}
	if blobs > 2 {
		t.Fatalf("the retry bracket leased %d blobs, want only the manifest and the vault: %v", blobs, retry)
	}
	seen := map[string]bool{}
	for _, ks := range leases {
		for _, k := range ks {
			if strings.HasPrefix(k, "blob/") && seen[k] {
				t.Fatalf("blob %s leased twice in one push: %v", k, leases)
			}
			seen[k] = true
		}
	}
}

// Terminal: after a stale refusal, a retry whose PUT meets any other refusal or failure is the last attempt (item 1).
func TestConvergeRetryTerminal(t *testing.T) {
	crNoSleep(t)
	puts := 0
	res := convergeRetryLoop(convergeRetryOps{
		stop:  func() bool { return false },
		read:  func() (string, chunkManifest, bool) { return "h", chunkManifest{}, true },
		build: func(string, chunkManifest) (string, bool) { return "v", true },
		put:   func(string, string) convergePut { puts++; return cpTerminal },
	})
	if puts != 1 || res.attempts != 1 || res.landed {
		t.Fatalf("a terminal refusal was retried: %d PUT(s), %+v", puts, res)
	}
	// On a handset: the retry's PUT meets a guard refusal while the head moved again. It is not retried.
	r := crSetup(t, "crterminal", "1", false)
	convergeRetryPutHook = func() {
		sealRefusedWhy = "crterminal-guard"
		r.set(r.h0)
	}
	t.Cleanup(func() { convergeRetryPutHook = nil; sealRefused, sealRefusedWhy = false, "" })
	rf, l := r.sealLosing(t, "r2")
	if rf == "" {
		t.Fatalf("a retry landed over a guard refusal:\n%s", l)
	}
	if !strings.Contains(l, "attempts=1 gave-up") {
		t.Fatalf("a guard refusal on a retry was retried again:\n%s", l)
	}
}

// Deleted: another phone deletes the #de head between A's walk and A's PUT. The refusal stands: the retry never
// publishes the walked data over the delete.
func TestConvergeRetryDeleted(t *testing.T) {
	crNoSleep(t)
	const name = "crdeleted"
	ps, st := cvWorldFrom(t, name, "1", 1, cvSeed(t, name), "com.a.x", "com.b.y")
	a := ps[0]
	var key string
	a.do(func() { key = strings.TrimPrefix(headKey(a.base, a.name+"#de", a.pass), "ref/") })
	a.change("com.a.x", "A1", "#de")
	if rf, l := a.sealIn("r1", ""); rf != "" {
		t.Fatalf("A's vault: %s\n%s", rf, l)
	}
	convergeAfterPlanHook = func() {
		st.mu.Lock()
		delete(st.refs, key)
		st.mu.Unlock()
	}
	rf, l := a.sealIn("r1", "#de")
	convergeAfterPlanHook = nil
	if rf == "" {
		t.Fatalf("A's #de was published over the delete:\n%s", l)
	}
	if !strings.Contains(l, "retry scope de attempts=1 gave-up") {
		t.Fatalf("no gave-up line after the delete:\n%s", l)
	}
	st.mu.Lock()
	got, has := st.refs[key]
	st.mu.Unlock()
	if has && got != "" {
		t.Fatalf("the deleted #de head is back: %s", short(got))
	}
}

// Claims: another unit's live claim and its label, published while A sealed, survive A's retry; A's own claim is
// refreshed; a claim A's walk carried from the head it read and the winner dropped does not come back.
func TestConvergeRetryClaims(t *testing.T) {
	now := time.Now().Unix()
	old := chunkManifest{Claims: map[string]appClaim{"com.c.z": {Unit: "unit-b", At: now - 10}}, Labels: map[string]string{"unit-b": "phone b"}}
	walked := chunkManifest{Claims: map[string]appClaim{"com.a.x": {Unit: "unit-a", At: now - 5}, "com.c.z": {Unit: "unit-b", At: now - 10}},
		Labels: map[string]string{"unit-a": "phone a", "unit-b": "phone b"}}
	remote := chunkManifest{Claims: map[string]appClaim{"com.b.y": {Unit: "unit-b", At: now}}, Labels: map[string]string{"unit-b": "phone b2"}}
	m := convergeRetakeShared("", old, walked, remote, "unit-a", "phone a", now)
	if c, ok := m.Claims["com.b.y"]; !ok || c.Unit != "unit-b" {
		t.Fatalf("the winner's live claim is lost: %v", m.Claims)
	}
	if _, ok := m.Claims["com.c.z"]; ok {
		t.Fatalf("a claim the winner released came back: %v", m.Claims)
	}
	if c, ok := m.Claims["com.a.x"]; !ok || c.Unit != "unit-a" || c.At != now {
		t.Fatalf("A's own claim is not refreshed: %v", m.Claims)
	}
	if m.Labels["unit-b"] != "phone b2" || m.Labels["unit-a"] != "phone a" {
		t.Fatalf("the labels are not the winner's plus A's: %v", m.Labels)
	}
	if len(walked.Claims) != 2 {
		t.Fatal("the walked manifest was changed in place")
	}
	// A scoped push publishes no claims and reads none.
	if sc := convergeRetakeShared("#de", old, chunkManifest{}, remote, "unit-a", "phone a", now); sc.Claims != nil || sc.Labels != nil {
		t.Fatalf("a scoped retry published claims: %v %v", sc.Claims, sc.Labels)
	}
	// Gone: three ways against the head the walk read.
	og := chunkManifest{Gone: map[string]int64{"com.k.keep": 1, "com.r.back": 1}}
	wg := chunkManifest{Gone: map[string]int64{"com.k.keep": 1, "com.n.new": 2}}
	rg := chunkManifest{Gone: map[string]int64{"com.k.keep": 1, "com.r.back": 1, "com.w.win": 3}}
	g := convergeRetakeShared("#apps", og, wg, rg, "unit-a", "phone a", now).Gone
	if fmt.Sprint(g) != fmt.Sprint(map[string]int64{"com.k.keep": 1, "com.n.new": 2, "com.w.win": 3}) {
		t.Fatalf("the merged Gone is %v", g)
	}
	// Through the retake: a claim-only competing publish (no unit moved) keeps the winner's claim.
	base := map[string]string{"com.a.x": crDigest("a")}
	wm := crManifest(base)
	wm.Claims = map[string]appClaim{"com.a.x": {Unit: deviceUnitID(), At: now}}
	rm := crManifest(base)
	rm.Claims = map[string]appClaim{"com.b.y": {Unit: "unit-b", At: now}}
	rm.Labels = map[string]string{"unit-b": "phone b"}
	c := &convergeRun{plan: &convergePlan{bsum: base}, local: base, walked: wm, old: crManifest(base)}
	rt, ok := c.retake(rm)
	if !ok || rt.m.Claims["com.b.y"].Unit != "unit-b" || rt.m.Labels["unit-b"] != "phone b" {
		t.Fatalf("the retake dropped the winner's claim: ok=%v %v %v", ok, rt.m.Claims, rt.m.Labels)
	}
}

// crAppsManifest is an #apps manifest: the index region first, then one region per app file, then the footer.
func crAppsManifest(lines map[string]string, files map[string]string) chunkManifest {
	m := chunkManifest{Apps: map[string]string{}, Ess: map[string]essRegion{}, EssIdx: true}
	var idx []string
	for u, l := range lines {
		m.Apps[u] = l
		idx = append(idx, l)
	}
	sort.Strings(idx)
	m.Chunks = append(m.Chunks, "idx:"+crDigest(strings.Join(idx, "\n")))
	m.Ess[appManifestRel] = essRegion{S: 0, E: 1}
	rels := make([]string, 0, len(files))
	for rel := range files {
		rels = append(rels, rel)
	}
	sort.Strings(rels)
	for _, rel := range rels {
		m.Ess[rel] = essRegion{S: len(m.Chunks), E: len(m.Chunks) + 1}
		m.Chunks = append(m.Chunks, "c:"+rel+":"+files[rel])
	}
	m.Chunks = append(m.Chunks, "footer")
	return m
}

// crSealIdx is a model sealIdx: one chunk named for the merged index's bytes, and it records what it sealed.
func crSealIdx(got *[]string) func([]byte, essRegion) ([]string, []int64, bool) {
	return func(file []byte, r essRegion) ([]string, []int64, bool) {
		*got = append(*got, string(file))
		return []string{"idx:" + crDigest(string(file))}, nil, true
	}
}

// AppsMerge: the #apps verdict three ways per app, the files carried by hash, the index re-sealed only when the
// merged lines match neither side.
func TestConvergeRetryAppsMerge(t *testing.T) {
	l1 := map[string]string{"com.a.x": "com.a.x\t1", "com.b.y": "com.b.y\t1"}
	old := crAppsManifest(l1, map[string]string{"com.a.x/base.apk": "x1", "com.b.y/base.apk": "y1"})
	// A changed Y's files (same line); B updated X (line and files).
	walked := crAppsManifest(l1, map[string]string{"com.a.x/base.apk": "x1", "com.b.y/base.apk": "yA"})
	l2 := map[string]string{"com.a.x": "com.a.x\t2", "com.b.y": "com.b.y\t1"}
	remote := crAppsManifest(l2, map[string]string{"com.a.x/base.apk": "xB", "com.b.y/base.apk": "y1"})
	rt, ok := convergeRetakeApps(old, walked, remote, nil)
	if !ok {
		t.Fatal("a remote app update beside a local file change is not merged")
	}
	ss := convergeAppsSums(rt.m)
	if ss["com.a.x"] != convergeAppsSums(remote)["com.a.x"] || ss["com.b.y"] != convergeAppsSums(walked)["com.b.y"] {
		t.Fatalf("the merge does not hold B's X and A's Y: %v", rt.m.Chunks)
	}
	if !rt.flip["com.a.x"] || !rt.pin["com.a.x"] || len(rt.discard) != 0 || rt.flip["com.b.y"] {
		t.Fatalf("flip %v pin %v discard %v", rt.flip, rt.pin, rt.discard)
	}
	r := rt.m.Ess[appManifestRel]
	if rt.m.Chunks[r.S] != remote.Chunks[0] {
		t.Fatal("the merged index is not the re-read head's index region")
	}
	if rt.m.Chunks[len(rt.m.Chunks)-1] != "footer" {
		t.Fatal("the footer is not last")
	}
	known := map[string]bool{}
	for _, c := range append(append([]string{}, walked.Chunks...), remote.Chunks...) {
		known[c] = true
	}
	for _, c := range rt.m.Chunks {
		if !known[c] {
			t.Fatalf("the merge names a chunk neither side holds: %s", c)
		}
	}
	// Both moved X apart: B's copy landed first; A's is a discard.
	walkedX := crAppsManifest(l1, map[string]string{"com.a.x/base.apk": "xA", "com.b.y/base.apk": "y1"})
	rt, ok = convergeRetakeApps(old, walkedX, remote, nil)
	if !ok || !rt.discard["com.a.x"] || convergeAppsSums(rt.m)["com.a.x"] != convergeAppsSums(remote)["com.a.x"] {
		t.Fatalf("a conflicting app: ok=%v discard=%v", ok, rt.discard)
	}
	// Nothing moved remotely: the walked manifest stands.
	same := crAppsManifest(l1, map[string]string{"com.a.x/base.apk": "x1", "com.b.y/base.apk": "y1"})
	same.Chunks[0] = "idx-other-head"
	rt, ok = convergeRetakeApps(old, walked, same, nil)
	if !ok || len(rt.flip) != 0 || fmt.Sprint(rt.m.Chunks) != fmt.Sprint(walked.Chunks) {
		t.Fatalf("an unmoved re-read head: ok=%v flip=%v", ok, rt.flip)
	}
	// Each side changed a different app's line: the merged index (B's X line, A's Y line) is sealed once as a new
	// region; without a sealer the refusal stands.
	lA := map[string]string{"com.a.x": "com.a.x\t1", "com.b.y": "com.b.y\t9"}
	walkedL := crAppsManifest(lA, map[string]string{"com.a.x/base.apk": "x1", "com.b.y/base.apk": "yA"})
	if _, ok := convergeRetakeApps(old, walkedL, remote, nil); ok {
		t.Fatal("an index both sides changed apart was merged without sealing a new index")
	}
	var sealed []string
	rt, ok = convergeRetakeApps(old, walkedL, remote, crSealIdx(&sealed))
	if !ok {
		t.Fatal("independent app updates that each changed their index line were not merged")
	}
	wantIdx := "com.a.x\t2\ncom.b.y\t9\n"
	if len(sealed) != 1 || sealed[0] != wantIdx {
		t.Fatalf("the merged index sealed %q, want one %q", sealed, wantIdx)
	}
	if rt.m.Apps["com.a.x"] != "com.a.x\t2" || rt.m.Apps["com.b.y"] != "com.b.y\t9" {
		t.Fatalf("the merged app index lines: %v", rt.m.Apps)
	}
	r = rt.m.Ess[appManifestRel]
	if r.E != r.S+1 || rt.m.Chunks[r.S] != "idx:"+crDigest(wantIdx) || r.Size != int64(len(wantIdx)) {
		t.Fatalf("the index region is not the sealed merge: %+v %v", r, rt.m.Chunks)
	}
	ss = convergeAppsSums(rt.m)
	if ss["com.a.x"] != convergeAppsSums(remote)["com.a.x"] || ss["com.b.y"] != convergeAppsSums(walkedL)["com.b.y"] {
		t.Fatalf("the merge does not hold B's X and A's Y: %v", rt.m.Chunks)
	}
	if rt.m.Chunks[len(rt.m.Chunks)-1] != "footer" || !rt.flip["com.a.x"] || rt.flip["com.b.y"] || len(rt.discard) != 0 {
		t.Fatalf("flip %v discard %v chunks %v", rt.flip, rt.discard, rt.m.Chunks)
	}
}

// AppsAbsent: an app the re-read head no longer names is a deletion only when that head's Gone names it (§9.1).
func TestConvergeRetryAppsAbsent(t *testing.T) {
	l1 := map[string]string{"com.a.x": "com.a.x\t1", "com.b.y": "com.b.y\t1"}
	files := map[string]string{"com.a.x/base.apk": "x1", "com.b.y/base.apk": "y1"}
	old := crAppsManifest(l1, files)
	walked := crAppsManifest(l1, map[string]string{"com.a.x/base.apk": "x1", "com.b.y/base.apk": "yA"})
	// The re-read head lost X with no deletion record.
	remote := crAppsManifest(map[string]string{"com.b.y": "com.b.y\t1"}, map[string]string{"com.b.y/base.apk": "y1"})
	var sealed []string
	rt, ok := convergeRetakeApps(old, walked, remote, crSealIdx(&sealed))
	if !ok {
		t.Fatal("an absent app with no Gone refused the retry")
	}
	if rt.flip["com.a.x"] || rt.pin["com.a.x"] || rt.discard["com.a.x"] {
		t.Fatalf("absence alone was read as a deletion: flip %v pin %v discard %v", rt.flip, rt.pin, rt.discard)
	}
	if _, has := rt.m.Apps["com.a.x"]; !has {
		t.Fatalf("the absent app's index line was removed: %v", rt.m.Apps)
	}
	if _, has := rt.m.Ess["com.a.x/base.apk"]; !has {
		t.Fatalf("the absent app's files were removed: %v", rt.m.Ess)
	}
	// The same absence with X in Gone: the deletion wins, its line and files leave.
	gone := remote
	gone.Gone = map[string]int64{"com.a.x": 1700000000}
	sealed = nil
	rt, ok = convergeRetakeApps(old, walked, gone, crSealIdx(&sealed))
	if !ok || !rt.flip["com.a.x"] || !rt.pin["com.a.x"] {
		t.Fatalf("a Gone deletion was not taken: ok=%v flip %v pin %v", ok, rt.flip, rt.pin)
	}
	if _, has := rt.m.Apps["com.a.x"]; has {
		t.Fatalf("the deleted app's index line stayed: %v", rt.m.Apps)
	}
	if _, has := rt.m.Ess["com.a.x/base.apk"]; has {
		t.Fatalf("the deleted app's files stayed: %v", rt.m.Ess)
	}
}

// Apps (handset): B publishes an update of X's #apps between A's verdicts and A's PUT; A changed Y's files. A's retry
// lands a head with both, the re-read head's index, and X pinned.
func TestConvergeRetryApps(t *testing.T) { crAppsRace(t, "crapps", false) }

// AppsIndex (handset): as Apps, but A also changed Y's index line, so the merged index matches neither side and the
// retry seals it: the landed head's manifest.tsv holds B's X line and A's Y line.
func TestConvergeRetryAppsIndex(t *testing.T) { crAppsRace(t, "crappsidx", true) }

func crAppsRace(t *testing.T, name string, aLine bool) {
	crNoSleep(t)
	ps, st := cvWorldFrom(t, name, "1", 2, cvSeed(t, name), "com.a.x", "com.b.y")
	a, b := ps[0], ps[1]
	for _, p := range ps {
		p.write("#apps", appManifestRel, "com.a.x\t1\t0\tauto\tbase.apk\ncom.b.y\t1\t0\tauto\tbase.apk\n")
		p.change("com.a.x", "seed", "#apps")
		p.change("com.b.y", "seed", "#apps")
	}
	a.save("x0", "#apps")
	a.login("#apps")
	b.login("#apps")
	var key string
	a.do(func() { key = strings.TrimPrefix(headKey(a.base, a.name+"#apps", a.pass), "ref/") })
	h0 := a.headOf("#apps")
	setApps := func(v string) {
		st.mu.Lock()
		st.refs[key] = v
		st.mu.Unlock()
	}
	b.change("com.a.x", "B", "#apps")
	b.write("#apps", appManifestRel, "com.a.x\t2\t0\tauto\tbase.apk\ncom.b.y\t1\t0\tauto\tbase.apk\n")
	if rf, l := b.sealIn("r1", "#apps"); rf != "" {
		t.Fatalf("B's #apps: %s\n%s", rf, l)
	}
	hb := b.headOf("#apps")
	setApps(h0)
	a.change("com.b.y", "A", "#apps")
	if aLine {
		a.write("#apps", appManifestRel, "com.a.x\t1\t0\tauto\tbase.apk\ncom.b.y\t3\t0\tauto\tbase.apk\n")
	}
	if rf, l := a.sealIn("r2", ""); rf != "" {
		t.Fatalf("A's vault: %s\n%s", rf, l)
	}
	once := false
	convergeAfterPlanHook = func() {
		if !once {
			once = true
			setApps(hb)
		}
	}
	rf, l := a.sealIn("r2", "#apps")
	convergeAfterPlanHook = nil
	if rf != "" {
		t.Fatalf("A's #apps retry did not land: %s\n%s", rf, l)
	}
	if !strings.Contains(l, "retry scope apps attempts=1 landed flipped=1") {
		t.Fatalf("no landed #apps retry line:\n%s", l)
	}
	cvWant(t, a, "#apps", "com.a.x", "B #apps")
	cvWant(t, a, "#apps", "com.b.y", "A #apps")
	if m := a.stored("#apps", appManifestRel); !strings.Contains(m, "com.a.x\t2\t") {
		t.Fatalf("the retried #apps head does not hold B's line: %q", m)
	}
	if m := a.stored("#apps", appManifestRel); aLine && !strings.Contains(m, "com.b.y\t3\t") {
		t.Fatalf("the retried #apps head does not hold A's line: %q", m)
	}
	var pins map[string]bool
	a.do(func() { pins = convergeLoadPins(a.name, a.pass) })
	if !pins["com.a.x"] {
		t.Fatalf("the app taken from the re-read head is not pinned: %v", pins)
	}
	if d := cvDiscards(a); d != "" {
		t.Fatalf("a merge with no conflict listed a discard: %q", d)
	}
}

// UploadsOnlyIndexChunks (RF-007, the moderator's ruling on items 2 and 4): an #apps retry whose merged package index
// matches neither side seals that index as a new region inside the retry bracket. In cap mode the bracket leases the
// manifest blob, the head pointer and the merged index's chunk(s), and no other blob: a data chunk the walk named
// landed in the first flush or is carried from the re-read head, so the retry never uploads or leases it again.
func TestConvergeRetryUploadsOnlyIndexChunks(t *testing.T) {
	crNoSleep(t)
	objs, mu := capLockEnv(t)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_CONVERGE", "1")
	cvWriteOwn(t, cvOwnDefault)
	t.Setenv("NOWHERE_SEQ_GUARD", "0")
	contentCache = nil
	t.Cleanup(resetSealCaches)
	t.Cleanup(clearStaleHit)
	const name = "cridxlease"
	createVault("s3", name, cvPass)
	a, b := newCvPhone(t, "s3", name), newCvPhone(t, "s3", name)
	a.write("#apps", appManifestRel, "com.a.x\t1\t0\tauto\tbase.apk\ncom.b.y\t1\t0\tauto\tbase.apk\n")
	for _, pkg := range []string{"com.a.x", "com.b.y"} {
		a.change(pkg, "seed "+pkg, append(append([]string{}, cvAllScopes...), "#apps")...)
	}
	a.save("seed", append(append([]string{}, cvAllScopes...), "#apps")...)
	a.login(append(append([]string{}, cvAllScopes...), "#apps")...)
	b.login(append(append([]string{}, cvAllScopes...), "#apps")...)
	var key string
	a.do(func() { key = strings.TrimPrefix(headKey(a.base, a.name+"#apps", a.pass), "ref/") })
	h0 := a.headOf("#apps")
	set := func(v string) {
		mu.Lock()
		objs["ref/"+key] = []byte(v)
		mu.Unlock()
	}
	// B updates X (its files and its index line) and publishes; the store is put back to the head A restored.
	b.change("com.a.x", "B", "#apps")
	b.write("#apps", appManifestRel, "com.a.x\t2\t0\tauto\tbase.apk\ncom.b.y\t1\t0\tauto\tbase.apk\n")
	if rf, l := b.sealIn("r1", "#apps"); rf != "" {
		t.Fatalf("B's #apps: %s\n%s", rf, l)
	}
	hb := b.headOf("#apps")
	set(h0)
	// A updates Y (its files and its index line): the merged index matches neither side's.
	a.change("com.b.y", "A", "#apps")
	a.write("#apps", appManifestRel, "com.a.x\t1\t0\tauto\tbase.apk\ncom.b.y\t3\t0\tauto\tbase.apk\n")
	if rf, l := a.sealIn("r2", ""); rf != "" {
		t.Fatalf("A's vault: %s\n%s", rf, l)
	}

	var leases [][]string
	capStoreLeaseSeen = func(req leaseReq) {
		var ks []string
		for k := range req.Refs {
			ks = append(ks, k)
		}
		sort.Strings(ks)
		leases = append(leases, ks)
	}
	once := false
	convergeAfterPlanHook = func() {
		if !once {
			once = true
			set(hb)
		}
	}
	rf, l := a.sealIn("r2", "#apps")
	convergeAfterPlanHook, capStoreLeaseSeen = nil, nil
	if rf != "" {
		t.Fatalf("A's #apps retry did not land in cap mode: %s\n%s", rf, l)
	}
	if !strings.Contains(l, "retry scope apps attempts=1 landed") {
		t.Fatalf("no landed #apps retry line:\n%s", l)
	}
	if m := a.stored("#apps", appManifestRel); !strings.Contains(m, "com.a.x\t2\t") || !strings.Contains(m, "com.b.y\t3\t") {
		t.Fatalf("the landed index is not the merge of B's X line and A's Y line: %q", m)
	}
	if len(leases) < 2 {
		t.Fatalf("%d lease(s), want the first flush's and the retry's", len(leases))
	}
	landed := a.headOf("#apps")
	var lm chunkManifest
	a.do(func() { _, lm, _ = convergeRemoteHead(a.base, a.name+"#apps", a.pass) })
	r := lm.Ess[appManifestRel]
	allowed := map[string]string{"blob/" + landed: "the manifest"}
	for i := r.S; i < r.E && i < len(lm.Chunks); i++ {
		allowed["blob/"+lm.Chunks[i]] = "the merged index"
	}
	if r.E <= r.S {
		t.Fatalf("the landed head has no index region: %+v", r)
	}
	retry := leases[len(leases)-1]
	idx := 0
	for _, k := range retry {
		if !strings.HasPrefix(k, "blob/") {
			continue
		}
		what, ok := allowed[k]
		if !ok {
			t.Fatalf("the retry bracket leased blob %s, neither the manifest nor the merged index: %v", k, retry)
		}
		if what == "the merged index" {
			idx++
		}
	}
	if idx == 0 {
		t.Fatalf("the retry bracket leased no merged index chunk, so it is not the case RF-007 allows: %v", retry)
	}
	seen := map[string]bool{}
	for _, ks := range leases {
		for _, k := range ks {
			if strings.HasPrefix(k, "blob/") && seen[k] {
				t.Fatalf("blob %s leased twice in one push: %v", k, leases)
			}
			seen[k] = true
		}
	}
}

// Skewed: a retry counts a flipped unit as skewed only when an earlier scope of the round published it as local and
// its read-back confirmed that publish. A planned publish, a refused one, a unit no earlier scope holds and the
// retry's own scope never count (RF-008).
func TestConvergeRetrySkewed(t *testing.T) {
	const bare, pass, round = "crskewed", "crskewed-pass", "r1"
	flip := map[string]bool{"com.s.x": true}
	setup := func(t *testing.T) {
		t.Setenv("NOWHERE_STATE", t.TempDir())
		t.Setenv("NOWHERE_CONVERGE", "1")
		cvWriteOwn(t, cvOwnDefault)
		t.Setenv("NOWHERE_ROUND", round)
		if err := convergeWrite(convergeRoundFile(bare, pass, round), convergeRound{V: 1, Round: round}); err != nil {
			t.Fatalf("round record: %v", err)
		}
	}
	held := chunkManifest{PkgSum: map[string]string{"com.s.x": "L1", "com.s.y": "L2"}}
	t.Run("unpublished", func(t *testing.T) {
		setup(t) // the vault planned the round, its publish never confirmed
		if n := convergeRoundAddRemote(bare, pass, "#de", flip); n != 0 {
			t.Fatalf("skewed=%d without a confirmed earlier publish; want 0", n)
		}
	})
	t.Run("absent", func(t *testing.T) {
		setup(t)
		convergeNotePublished(bare, pass, "", map[string]string{"com.s.y": "L2"}, held)
		if n := convergeRoundAddRemote(bare, pass, "#de", flip); n != 0 {
			t.Fatalf("skewed=%d for a unit no earlier scope published; want 0", n)
		}
	})
	t.Run("remote", func(t *testing.T) {
		setup(t) // the vault published the unit, but with the remote digest
		convergeNotePublished(bare, pass, "", map[string]string{"com.s.x": "L0"}, held)
		if n := convergeRoundAddRemote(bare, pass, "#de", flip); n != 0 {
			t.Fatalf("skewed=%d for a unit published with the remote side; want 0", n)
		}
	})
	t.Run("published", func(t *testing.T) {
		setup(t)
		convergeNotePublished(bare, pass, "", map[string]string{"com.s.x": "L1"}, held)
		if n := convergeRoundAddRemote(bare, pass, "#de", flip); n != 1 {
			t.Fatalf("skewed=%d after the vault published the unit as local; want 1", n)
		}
	})
	t.Run("own-scope", func(t *testing.T) {
		setup(t)
		convergeNotePublished(bare, pass, "#de", map[string]string{"com.s.x": "L1"}, held)
		if n := convergeRoundAddRemote(bare, pass, "#de", flip); n != 0 {
			t.Fatalf("skewed=%d from the retry's own scope; want 0", n)
		}
	})
}

// SkewRecord: a scope enters the round's published record only on a read-back that shows the head it wrote; a held
// base records nothing, so a later retry of the round never counts its units as skewed (RF-008).
func TestConvergeRetrySkewRecord(t *testing.T) {
	t.Run("confirmed", func(t *testing.T) {
		r := crSetup(t, "crskewrec", "1", false)
		if rf, l := r.a.sealIn("r2", ""); rf != "" {
			t.Fatalf("A's vault: %s\n%s", rf, l)
		}
		if pub := crPublished(r.a, "r2")[""]; !strings.Contains(fmt.Sprint(pub), "com.a.x") {
			t.Fatalf("a confirmed publish did not record A's local unit: %v", pub)
		}
	})
	t.Run("held", func(t *testing.T) {
		r := crSetup(t, "crskewheld", "1", false)
		convergeReadBackHook = func() { r.set(r.hb) }
		rf, l := r.a.sealIn("r2", "")
		convergeReadBackHook = nil
		if rf != "" || !strings.Contains(l, "base-held") {
			t.Fatalf("A's vault: %q, want a held base\n%s", rf, l)
		}
		if pub, ok := crPublished(r.a, "r2")[""]; ok {
			t.Fatalf("a held base recorded the vault as published: %v", pub)
		}
	})
}

// Winner: a flipped unit's winner (NWP-20261211-02's PkgBy) is the re-read head's, an unflipped unit keeps the
// walked one, and the walked map is never changed in place.
func TestConvergeRetryWinner(t *testing.T) {
	base := map[string]string{"com.a.x": crDigest("base x"), "com.a.y": crDigest("base y")}
	remote := crManifest(map[string]string{"com.a.x": crDigest("other x"), "com.a.y": base["com.a.y"]})
	remote.PkgBy = map[string]string{"com.a.x": "other phone"}
	local := map[string]string{"com.a.x": crDigest("mine x"), "com.a.y": crDigest("mine y")}
	walked := crManifest(local)
	walked.PkgBy = map[string]string{"com.a.x": "this phone", "com.a.y": "this phone"}
	rt, ok := convergeRetake(base, local, nil, nil, walked, remote)
	if !ok || !rt.flip["com.a.x"] || rt.flip["com.a.y"] {
		t.Fatalf("retake: ok=%v flip=%v", ok, rt.flip)
	}
	if w := rt.m.PkgBy["com.a.x"]; w != "other phone" {
		t.Fatalf("the flipped unit's winner is %q, want the re-read head's", w)
	}
	if w := rt.m.PkgBy["com.a.y"]; w != "this phone" {
		t.Fatalf("the unflipped unit's winner is %q, want the walked one", w)
	}
	if walked.PkgBy["com.a.x"] != "this phone" {
		t.Fatal("the retake changed the walked manifest's map in place")
	}
}

// WinnerNoWalkedLabels: the walked manifest has no PkgBy (an older head, or an unchanged walk), and another phone
// published a changed unit with its winner label; the retry carries that unit and its label (RF-010).
func TestConvergeRetryWinnerNoWalkedLabels(t *testing.T) {
	base := map[string]string{"com.a.x": crDigest("base x")}
	remote := crManifest(map[string]string{"com.a.x": crDigest("other x")})
	remote.PkgBy = map[string]string{"com.a.x": "other phone"}
	walked := crManifest(base)
	rt, ok := convergeRetake(base, base, nil, nil, walked, remote)
	if !ok || !rt.flip["com.a.x"] {
		t.Fatalf("retake: ok=%v flip=%v", ok, rt.flip)
	}
	if w := rt.m.PkgBy["com.a.x"]; w != "other phone" {
		t.Fatalf("the flipped unit's winner is %q, want the re-read head's", w)
	}
	if walked.PkgBy != nil {
		t.Fatal("the retake changed the walked manifest in place")
	}
}

// KeepsOwnUnits (NWP-20261228-01): the re-read head moved a unit that is this phone's own. The retake (from the plan's
// set, no second read of the list) keeps the walked span: no flip, no discard, no pin; another moved unit still flips.
func TestConvergeRetryKeepsOwnUnits(t *testing.T) {
	base := map[string]string{"com.o.wn": crDigest("base own"), "com.a.x": crDigest("base x")}
	remote := crManifest(map[string]string{"com.o.wn": crDigest("other own"), "com.a.x": crDigest("other x")})
	local := map[string]string{"com.o.wn": crDigest("mine own"), "com.a.x": base["com.a.x"]}
	walked := crManifest(local)
	c := &convergeRun{plan: &convergePlan{scope: "#de", bsum: base, own: map[string]bool{"": true, "com.o.wn": true}},
		local: local, walked: walked, old: walked}
	rt, ok := c.retake(remote)
	if !ok || rt.flip["com.o.wn"] || rt.discard["com.o.wn"] || rt.pin["com.o.wn"] || !rt.flip["com.a.x"] {
		t.Fatalf("retake: ok=%v flip=%v discard=%v pin=%v", ok, rt.flip, rt.discard, rt.pin)
	}
	if got, want := rt.m.PkgSum["com.o.wn"], local["com.o.wn"]; got != want {
		t.Fatalf("the own unit's digest is %q, want the walked one %q", got, want)
	}
}

// One phone alone: the save landed, the read right after it did not show it. The next edit must be saved.
func TestS18AppsOwnSaveNotSeenBack(t *testing.T) {
	r := s18aRace(t, "s18aheld", s18aX, s18aY)
	r.a.change(s18aX, "A1", "")
	r.s18aBaseHeld(t, "p1", "")
	r.a.change(s18aX, "A2", "")
	r.a.save("p2", "")
	cvWant(t, r.a, "", s18aX, "A2 ")
	s18aNotTold(t, r.a, "one phone alone")
}

// The same with the other phone in between: it saved another app on top of this phone's unseen save.
func TestS18AppsOwnSaveUnderAnotherPhones(t *testing.T) {
	r := s18aRace(t, "s18aheld2", s18aX, s18aY)
	r.a.change(s18aX, "A1", "")
	r.s18aBaseHeld(t, "p1", "")
	r.b.change(s18aY, "B1", "")
	r.b.save("q1", "")
	r.a.change(s18aX, "A2", "")
	r.a.save("p2", "")
	cvWant(t, r.a, "", s18aX, "A2 ")
	cvWant(t, r.a, "", s18aY, "B1 ")
	s18aNotTold(t, r.a, "the other phone saved another app")
}

// One phone alone: the program stopped after the store took the head and before the phone noted it, in each scope a
// round has. The next save of everything must land, and hold the later edit.
func TestS18AppsSaveCutAfterItLanded(t *testing.T) {
	for _, tc := range []struct {
		cut  string
		list bool // the list of this session's older pushes is there: it is bounded, and a write of it may fail
	}{{"", true}, {"#de", true}, {"#keys", true}, {"#apps", true}, {"#sys", true}, {"#sys", false}} {
		cut := tc.cut
		t.Run(fmt.Sprintf("cut%s,list=%v", cut, tc.list), func(t *testing.T) {
			name := fmt.Sprintf("s18acut%s%v", strings.TrimPrefix(cut, "#"), tc.list)
			a := cvAppsWorld(t, name, s18aX, s18aY)[0]
			t.Setenv("NOWHERE_SEQ_GUARD", "0")
			a.dirs["#sys"] = t.TempDir()
			a.write("#sys", "sys.xml", "seed sys")
			all := []string{"", "#de", "#keys", "#apps", "#sys"}
			a.save("l0", all...)
			for _, sc := range all { // the round of the cut: the scopes before the cut land whole
				a.change(s18aX, "A1", "", "#de", "#keys")
				a.write("#apps", appManifestRel, cvAppsLines(map[string]int{s18aX: 2, s18aY: 1}))
				a.change(s18aX, "A1", "#apps")
				a.write("#sys", "sys.xml", "A1 sys")
				if sc == cut {
					a.s18aCut("l1", sc)
					if !tc.list {
						a.do(func() { os.Remove(convergeOwnMarksFile(profileRefV2(a.name+sc, a.pass))) })
					}
					break
				}
				a.save("l1", sc)
			}
			a.change(s18aX, "A2", "", "#de")
			a.write("#sys", "sys.xml", "A2 sys")
			for _, sc := range all {
				if r, l := a.sealIn("l2", sc); r != "" {
					t.Fatalf("one phone alone: the %s part of its next save is refused: %s\n%s", convergeScopeWord(sc), r, l)
				}
			}
			s18aWant(t, a, s18aX, "A2")
			if got := a.stored("#sys", "sys.xml"); got != "A2 sys" {
				t.Fatalf("the accounts in the store: %q", got)
			}
			s18aNotTold(t, a, "one phone alone")
		})
	}
}

// Guard: a save that never reached the store proves nothing. The other phone's equal-looking head must not make this
// phone believe that its edit is stored.
func TestS18AppsSaveThatNeverLanded(t *testing.T) {
	r := s18aRace(t, "s18anever", s18aX, s18aY)
	h0 := r.get()
	r.a.change(s18aX, "same", "")
	r.a.change(s18aY, "A only", "")
	r.a.s18aCut("p1", "")
	r.set(h0) // the store never had it
	r.b.change(s18aX, "same", "")
	r.b.save("q1", "")
	r.a.save("p2", "")
	cvWant(t, r.a, "", s18aX, "same ")
	cvWant(t, r.a, "", s18aY, "A only ")
	s18aNotTold(t, r.a, "the same edit on both phones")
}

// One phone alone. A save runs into its time limit, and the store takes its head only while the next save runs.
// The next save must not take that head for another phone's.
func TestS18CritOwnSaveLandsLate(t *testing.T) {
	r := s18aRace(t, "s18critlate", s18aX, s18aY)
	a, h0 := r.a, r.get()
	a.change(s18aX, "A1", "")
	a.s18aCut("p1", "")
	late := r.get()
	r.set(h0) // not there yet
	a.change(s18aX, "A2", "")
	convergeAfterPlanHook = func() { convergeAfterPlanHook = nil; r.set(late) }
	defer func() { convergeAfterPlanHook = nil }()
	_, l := a.sealIn("p2", "") // refused or not: the next save must hold the last edit
	if convergeAfterPlanHook != nil {
		t.Fatalf("the staging did not hold: the first save's head did not land during the second one\n%s", l)
	}
	a.change(s18aX, "A3", "")
	a.save("p3", "")
	if got := a.stored("", cvRel("", s18aX)); got != "A3 " {
		t.Errorf("one phone alone: the store holds %q after three saves, want %q\n%s", got, "A3 ", cvLine(l, "vault"))
	}
	s18aNotTold(t, a, "one phone alone")
}

// A person puts back, on the other phone, the newest earlier version of the profile. Phone A saved that version itself, so
// its data carry A's own mark. A's next save must not undo it: when A sees it at that save, when A's own last save had
// lost its answer, and when it lands while A is saving. The time of the save tells it from A's own push.
func TestS18PutBackOfAnOwnSaveStays(t *testing.T) {
	for i, c := range []string{"seen at the next save", "after a lost answer", "during a save"} {
		t.Run(c, func(t *testing.T) {
			r := s18aRace(t, fmt.Sprintf("s18back%d", i), s18aX, s18aY)
			a := r.a
			for v := 1; v <= 3; v++ {
				a.change(s18aX, fmt.Sprintf("A%d", v), "")
				a.save(fmt.Sprintf("a%d", v), "")
			}
			a.change(s18aX, "A4", "")
			if i == 1 {
				a.s18aCut("a4", "")
			} else {
				a.save("a4", "")
			}
			mine := r.get()
			r.b.s18PutBack()
			cvWant(t, r.b, "", s18aX, "A3 ")
			a.change(s18aY, "A5", "")
			if i == 2 {
				r.hb = r.get()
				r.set(mine)
				if rf, l := r.sealLosing(t, "a5"); rf != "" || !strings.Contains(l, "landed flipped=1") {
					t.Fatalf("the save that the put-back overtook did not land: %q\n%s", rf, l)
				}
			} else {
				a.save("a5", "")
			}
			cvWant(t, a, "", s18aX, "A3 ")
			cvWant(t, a, "", s18aY, "A5 ")
			a.save("a6", "")
			cvWant(t, a, "", s18aX, "A3 ")
			s18aNotTold(t, a, "a version that a person put back")
		})
	}
}

// One phone alone. The store takes the head of a save whose answer was lost after it took the next save's: the older data
// stand over the newer. The phone's next save must hold the newer edit again, also when the stored vault was edited in
// between (a PIN keeps the time of the save).
func TestS18OwnOlderSaveLandsAfterTheNext(t *testing.T) {
	for _, pin := range []bool{false, true} {
		t.Run(fmt.Sprintf("pin=%v", pin), func(t *testing.T) {
			r := s18aRace(t, fmt.Sprintf("s18older%v", pin), s18aX, s18aY)
			a, h0 := r.a, r.get()
			a.change(s18aX, "A1", "")
			a.s18aCut("p1", "")
			late := r.get()
			r.set(h0) // not there yet
			a.change(s18aX, "A2", "")
			a.save("p2", "")
			r.set(late)
			if pin {
				r.b.do(func() {
					if err := setStoredPIN(r.b.base, r.b.name, r.b.pass, "123456", nil); err != nil {
						t.Fatalf("fixture: the PIN was not set: %v", err)
					}
				})
			}
			a.change(s18aY, "A3", "")
			a.save("p3", "")
			cvWant(t, a, "", s18aX, "A2 ")
			cvWant(t, a, "", s18aY, "A3 ")
			s18aNotTold(t, a, "one phone alone")
		})
	}
}

// The same in a part that the merging leaves whole (`#sys`), while the state disk has no room for the receipt. A save of
// such a part goes over no head that the receipt does not name, so it is refused; the next one must not be.
func TestS18ReceiptThatCannotBeWritten(t *testing.T) {
	for i, older := range []bool{false, true} {
		t.Run(fmt.Sprintf("older=%v", older), func(t *testing.T) {
			r := s18aRace(t, fmt.Sprintf("s18receipt%d", i), s18aX)
			a := r.a
			a.dirs["#sys"] = t.TempDir()
			a.write("#sys", "sys.xml", "seed")
			a.save("p0", "#sys")
			a.login("#sys")
			var receipt string
			a.do(func() {
				receipt = receiptFile(profileRefV2(a.name+"#sys", a.pass))
			})
			r.s18Scope("#sys")
			h0 := r.get()
			a.write("#sys", "sys.xml", "A1")
			a.s18aCut("p1", "#sys")
			if older { // the save after it lands first
				late := r.get()
				r.set(h0)
				a.write("#sys", "sys.xml", "A2")
				a.save("p2", "#sys")
				r.set(late)
			}
			a.write("#sys", "sys.xml", "A3")
			unblock := s18Block(t, receipt)
			if rf, l := a.sealIn("p3", "#sys"); rf == "" {
				t.Fatalf("a save over a head that the receipt does not name landed:\n%s", l)
			}
			unblock()
			a.save("p4", "#sys")
			if got := a.stored("#sys", "sys.xml"); got != "A3" {
				t.Fatalf("the stored part holds %q, want A3", got)
			}
		})
	}
}

// The other phone saves while a cut save of this phone is still on its way, and that late head lands over both during this
// phone's next save. It is this phone's own, so what this save made goes on top of it whole, with the other phone's change.
func TestS18OwnLateHeadKeepsTheOthersChange(t *testing.T) {
	r := s18aRace(t, "s18lateother", s18aX, s18aY)
	a, b, h0 := r.a, r.b, r.get()
	a.change(s18aX, "A1", "")
	a.s18aCut("p1", "")
	r.hb = r.get() // the late head
	r.set(h0)
	b.change(s18aY, "B1", "")
	b.save("q1", "")
	a.change(s18aX, "A2", "")
	if rf, l := r.sealLosing(t, "p2"); rf != "" {
		t.Fatalf("the save over this phone's own late head did not land: %s\n%s", rf, l)
	}
	cvWant(t, a, "", s18aX, "A2 ")
	cvWant(t, a, "", s18aY, "B1 ")
	s18aNotTold(t, a, "a late save of this phone's own")
	a.change(s18aX, "A3", "")
	a.save("p3", "")
	cvWant(t, a, "", s18aX, "A3 ")
	cvWant(t, a, "", s18aY, "B1 ")
	s18aNotTold(t, a, "the save after it")
}

// Both heads land during one save of this phone: the other phone's first, and this phone's own late one over it. The
// first retry took the other phone's change; the second must publish what that retry made, not what the save walked.
func TestS18OwnLateHeadAfterTheOthers(t *testing.T) {
	r := s18aRace(t, "s18lateafter", s18aX, s18aY)
	a, b, h0 := r.a, r.b, r.get()
	a.change(s18aX, "A1", "")
	a.s18aCut("p1", "")
	late := r.get()
	r.set(h0)
	b.change(s18aY, "B1", "")
	b.save("q1", "")
	r.hb = r.get()
	r.set(h0)
	a.change(s18aX, "A2", "")
	puts := 0
	convergeRetryPutHook = func() {
		if puts++; puts == 1 {
			r.set(late)
		}
	}
	defer func() { convergeRetryPutHook = nil }()
	if rf, l := r.sealLosing(t, "p2"); rf != "" || puts != 2 {
		t.Fatalf("refused %q after %d retries, want it to land with the second\n%s", rf, puts, l)
	}
	cvWant(t, a, "", s18aX, "A2 ")
	cvWant(t, a, "", s18aY, "B1 ")
	s18aNotTold(t, a, "the other phone changed another app")
}

// The base file of an indexed scope with no unit holds no digests. What this phone's own lost push stored is still added.
func TestS18OwnWorkOverAnEmptyIndexedBase(t *testing.T) {
	p := cvWorld(t, "s18emptybase", "1", 1, s18aX)[0]
	p.do(func() {
		ref, d := profileRefV2(p.name, p.pass), crDigest("A1")
		if err := os.WriteFile(convergeBaseFile(ref), []byte(`{"v":1,"head":"h0","idx":true}`), 0o600); err != nil {
			t.Fatal(err)
		}
		sent := convergeSent{V: 1, Snd: "mine", Base: convergeBase{V: 1, Head: "h1", Idx: true, Sum: map[string]string{s18aX: d}}}
		if err := convergeWrite(convergeSentFile(ref), sent); err != nil {
			t.Fatal(err)
		}
		convergeOwnWork(ref, "h2", chunkManifest{PkgIdx: true, PkgSum: map[string]string{s18aX: d}, Snd: "another phone's"})
		if b, ok := convergeReadBase(ref); !ok || b.Head != "h0" || b.Sum[s18aX] != d {
			t.Fatalf("the base is %+v (read %v), want the old head with this phone's own digest", b, ok)
		}
	})
}

// The app code. This phone's push landed, its answer was lost, and the other phone saved on top: what this phone sent is in
// that head, so its next push is not taken for an edit of the other phone's copy. Also for a profile whose sign-in saw no
// stored apps (no base, no receipt).
func TestS18AppsCodeSaveCutUnderAnotherPhones(t *testing.T) {
	for _, young := range []bool{false, true} {
		t.Run(fmt.Sprintf("young=%v", young), func(t *testing.T) {
			var a, b *cvPhone
			if young {
				_, a, b = anhWorld(t, "s18codeyoung", "1")
				anhNote(t, a, b)
			} else {
				ps := cvAppsWorld(t, "s18codeold", "com.o.ld")
				a, b = ps[0], ps[1]
				t.Setenv("NOWHERE_SEQ_GUARD", "0")
			}
			stage := func(p *cvPhone, round, who string, vers map[string]int) {
				for pkg := range vers {
					p.change(pkg, who, s18aData...) // the data say whose app it is
				}
				p.save(round, s18aData...)
				if !young {
					vers["com.o.ld"] = 1
				}
				p.stageApps(who, vers)
				if !young {
					p.change("com.o.ld", "seed", "#apps") // the app both phones had before
				}
			}
			stage(b, "r1", "B1", map[string]int{anhY: 1})
			b.s18aCut("r1", "#apps")
			stage(a, "r2", "A", map[string]int{anhX: 1})
			if rf, l := a.sealIn("r2", "#apps"); rf != "" {
				t.Fatalf("fixture: %s\n%s", rf, l)
			}
			stage(b, "r3", "B2", map[string]int{anhY: 2})
			if rf, l := b.sealIn("r3", "#apps"); rf != "" {
				t.Fatalf("this phone's next push did not land: %s\n%s", rf, l)
			}
			m := b.stored("#apps", appManifestRel)
			if !strings.Contains(m, anhX+"\t1\t") || !strings.Contains(m, anhY+"\t2\t") {
				t.Fatalf("the stored app index does not hold the other phone's app and this phone's update: %q", m)
			}
			cvWant(t, b, "#apps", anhX, "A #apps")
			cvWant(t, b, "#apps", anhY, "B2 #apps")
			s18aNotTold(t, b, "an update of this phone's own app")
		})
	}
}

// The store shows this push's head, and the phone cannot write its base. With the record of what the push sent both stay:
// the save counts as stored, and the next one brings the base up. Without that record (measure keeps none) the older base
// goes: it would read this phone's own save as another phone's.
func TestS18BaseThatCannotBeWritten(t *testing.T) {
	for _, mode := range []string{"1", "measure"} {
		t.Run("mode "+mode, func(t *testing.T) {
			a := cvWorld(t, "s18basewrite"+mode, mode, 1, s18aX, s18aY)[0]
			a.change(s18aX, "A1", "")
			a.save("a1", "")
			base := a.s18BaseFile("")
			unblock := s18Block(t, base)
			a.change(s18aX, "A2", "")
			l := a.save("a2", "")
			_, err := os.Stat(base)
			if held := err == nil; held != (mode == "1") {
				t.Fatalf("the base file is there: %v, want %v\n%s", held, mode == "1", l)
			}
			if strings.Contains(l, "base-held") {
				t.Fatalf("a head that the store shows reads as not confirmed:\n%s", l)
			}
			unblock()
			if mode != "1" {
				return
			}
			if got := crPublished(a, "a2"); len(got[""]) == 0 {
				t.Fatalf("the save is not recorded as stored: %v", got)
			}
			a.change(s18aX, "A3", "")
			a.save("a3", "")
			cvWant(t, a, "", s18aX, "A3 ")
			s18aNotTold(t, a, "one phone alone")
		})
	}
}

// The same with the other phone's save on top. While the phone still cannot write the base, its next save is refused; the
// one after it goes on from what the last push sent. A base that the older one's room is enough for is written at once
// (seen in `#de`: the vault's own push tries twice in any case).
func TestS18BaseThatCannotBeWrittenUnderAnotherPhones(t *testing.T) {
	for i, c := range []struct {
		what, scope string
		again       bool // the first save after the other phone's is refused
	}{{"no room at all", "", true}, {"room once the older one is gone", "#de", false}} {
		t.Run(c.what, func(t *testing.T) {
			ps := cvWorld(t, fmt.Sprintf("s18baseunder%d", i), "1", 2, s18aX, s18aY)
			a, b := ps[0], ps[1]
			base := a.s18BaseFile(c.scope)
			a.change(s18aX, "A1", c.scope)
			if c.scope != "" {
				a.save("a1", "") // takes the verdicts of the whole save
			}
			unblock := func() {}
			convergeReadBackHook = func() { // right before the push writes its base
				if c.again {
					unblock = s18Block(t, base)
				} else if os.Remove(base) != nil || os.Mkdir(base, 0o700) != nil { // an empty folder goes as an older base does
					t.Error("fixture: the base")
				}
			}
			defer func() { convergeReadBackHook = nil }()
			l := a.save("a1", c.scope)
			convergeReadBackHook = nil
			if !strings.Contains(l, "the next save brings it up") {
				t.Fatalf("the staging did not hold:\n%s", l)
			}
			b.change(s18aY, "B1", c.scope)
			b.save("b1", s18aData...)
			a.change(s18aX, "A2", c.scope)
			if c.again {
				if rf, l := a.sealIn("a2", c.scope); rf == "" {
					t.Fatalf("a save without a base went over the other phone's:\n%s", l)
				}
				unblock()
			}
			a.save("a3", s18aData...)
			cvWant(t, a, c.scope, s18aX, "A2 "+c.scope)
			cvWant(t, a, c.scope, s18aY, "B1 "+c.scope)
			s18aNotTold(t, a, "two phones, two apps")
		})
	}
}

// A part that was empty at the sign-in has no base. The first save of it was stored, the read right after it failed, and
// the other phone saved on top: the next save goes on from what the first one sent. The same for the app code, and where
// the head of the sign-in had no digests, and the other phone saved so often that the stored vault does not name that
// first save any more. A first save that the store never took is no ground for that: nothing is judged by it.
func TestS18FirstSaveNotSeenBackUnderAnotherPhones(t *testing.T) {
	t.Run("an empty part", func(t *testing.T) {
		r := s18Empty(t, "s18firstde")
		a, b := r.a, r.b
		a.change(s18aX, "seed", "")
		a.save("seed", "")
		a.login()
		a.save("a1", "")
		a.change(s18aX, "A1", "#de")
		r.s18Scope("#de")
		r.s18aBaseHeld(t, "a1", "#de")
		b.login()
		b.change(s18aY, "B1", "#de")
		b.save("b1", s18aData...)
		a.change(s18aX, "A2", "#de")
		a.save("a2", s18aData...)
		cvWant(t, a, "#de", s18aX, "A2 #de")
		cvWant(t, a, "#de", s18aY, "B1 #de")
		s18aNotTold(t, a, "two phones, two apps")
	})
	t.Run("the app code", func(t *testing.T) {
		r := s18Empty(t, "s18firstapps")
		a, b := r.a, r.b
		a.change(s18aU, "seed", s18aData...)
		a.save("seed", s18aData...)
		a.login(s18aData...)
		b.login(s18aData...)
		anhNote(t, a, b)
		stage := func(p *cvPhone, round, who string, vers map[string]int) {
			for pkg := range vers {
				p.change(pkg, who, s18aData...) // the data say whose app it is
			}
			p.save(round, s18aData...)
			p.stageApps(who, vers)
		}
		stage(a, "a1", "A1", map[string]int{anhX: 1})
		r.s18Scope("#apps")
		r.s18aBaseHeld(t, "a1", "#apps")
		stage(b, "b1", "B1", map[string]int{anhY: 1})
		b.save("b1", "#apps")
		stage(a, "a2", "A2", map[string]int{anhX: 2})
		if rf, l := a.sealIn("a2", "#apps"); rf != "" {
			t.Fatalf("this phone's next push did not land: %s\n%s", rf, l)
		}
		if m := a.stored("#apps", appManifestRel); !strings.Contains(m, anhX+"\t2\t") || !strings.Contains(m, anhY+"\t1\t") {
			t.Fatalf("the stored app index does not hold the other phone's app and this phone's update: %q", m)
		}
		cvWant(t, a, "#apps", anhX, "A2 #apps")
		cvWant(t, a, "#apps", anhY, "B1 #apps")
		s18aNotTold(t, a, "two phones, two apps")
	})
	t.Run("a save that never landed", func(t *testing.T) {
		r := s18Empty(t, "s18firstnever")
		a, b := r.a, r.b
		a.change(s18aX, "seed", "")
		a.change(s18aY, "seed", "")
		pkgSumOff = true
		defer func() { pkgSumOff = false }()
		a.save("seed", "")
		pkgSumOff = false
		a.login()
		a.change(s18aX, "A1", "")
		r.s18Scope("")
		h0 := r.get()
		a.s18aCut("a1", "")
		r.set(h0) // the store never had it
		b.login()
		b.change(s18aY, "B1", "")
		b.save("b1", "")
		a.change(s18aX, "A2", "")
		rf, l := a.sealIn("a2", "")
		cvWant(t, a, "", s18aY, "B1 ")
		if x := a.stored("", cvRel("", s18aX)); rf == "" && x != "A2 " {
			t.Fatalf("a save that landed holds %q of the app changed here\n%s", x, l)
		}
		s18aNotTold(t, a, "two phones, two apps")
	})
	t.Run("a head without digests", func(t *testing.T) {
		r := s18Empty(t, "s18firstidx")
		a, b := r.a, r.b
		a.change(s18aX, "seed", "")
		a.change(s18aY, "seed", "")
		pkgSumOff = true
		defer func() { pkgSumOff = false }()
		a.save("seed", "")
		pkgSumOff = false
		a.login()
		a.change(s18aX, "A1", "")
		r.s18Scope("")
		r.s18aBaseHeld(t, "a1", "")
		b.login()
		for _, text := range []string{"B1", "B2", "B3"} {
			b.change(s18aY, text, "")
			b.save(text, "")
		}
		a.change(s18aX, "A2", "")
		a.save("a2", "")
		cvWant(t, a, "", s18aX, "A2 ")
		cvWant(t, a, "", s18aY, "B3 ")
		s18aNotTold(t, a, "two phones, two apps")
	})
}

// The base of a part could not be brought up when a save took its verdicts, and there is room for it again at that part's
// own push. The verdicts say nothing of that part, so the push is refused: it must not put this phone's older data over an
// app that the other phone changed in that part alone, nor take this phone's own last save for the other phone's. The next
// save has both phones' work. Also where the part was empty at the sign-in, so that there is no older base.
func TestS18BaseThatComesBackWithinASave(t *testing.T) {
	for _, first := range []bool{false, true} {
		t.Run(fmt.Sprintf("first=%v", first), func(t *testing.T) {
			var r *crRace
			if first {
				r = s18Empty(t, "s18basebackyoung")
				r.a.change(s18aX, "seed", "")
				r.a.save("seed", "")
				r.a.login()
			} else {
				r = s18aRace(t, "s18baseback", s18aX, s18aY)
			}
			a, b := r.a, r.b
			r.s18Scope("#de")
			a.save("a1", "")
			a.change(s18aY, "A1", "#de")
			r.s18aBaseHeld(t, "a1", "#de")
			if first {
				b.login()
			}
			b.change(s18aX, "B1", "#de")
			b.save("b1", s18aData...)
			a.change(s18aY, "A2", "#de")
			unblock := s18Block(t, a.s18BaseFile("#de"))
			a.save("a2", "")
			unblock()
			if rf, l := a.sealIn("a2", "#de"); rf == "" {
				t.Errorf("a push went on with verdicts that say nothing of its part:\n%s", l)
			}
			a.save("a3", s18aData...)
			cvWant(t, a, "#de", s18aX, "B1 #de")
			cvWant(t, a, "#de", s18aY, "A2 #de")
			s18aNotTold(t, a, "two phones, two apps")
		})
	}
}

// One phone alone. An earlier save of it lands late, during the next one, and the retry cannot write the base that this
// head asks for: it must not take that save for another phone's. The refusal stands, and the next save has the last edit.
func TestS18LateSaveWithNoRoomForTheBase(t *testing.T) {
	r := s18aRace(t, "s18lateroom", s18aX, s18aY)
	a, h0 := r.a, r.get()
	a.change(s18aX, "A1", "")
	a.s18aCut("p1", "")
	late := r.get()
	r.set(h0) // not there yet
	a.change(s18aX, "A2", "")
	var unblock func()
	convergeAfterPlanHook = func() {
		if unblock == nil {
			r.set(late)
			unblock = s18Block(t, a.s18BaseFile(""))
		}
	}
	defer func() { convergeAfterPlanHook = nil }()
	rf, l := a.sealIn("p2", "")
	if unblock == nil || rf == "" || r.get() != late {
		t.Fatalf("refused %q, and the late head is still stored: %v\n%s", rf, r.get() == late, l)
	}
	unblock()
	a.save("p3", "")
	cvWant(t, a, "", s18aX, "A2 ")
	s18aNotTold(t, a, "one phone alone")
}

// The other phone puts an earlier version back while this phone's save runs. That save took along the other phone's newer
// copy of an app that was never fetched here: its retry takes the version that was put back.
func TestS18PutBackDuringASaveStays(t *testing.T) {
	r := s18aRace(t, "s18putbackrace", s18aX, s18aY)
	a, b := r.a, r.b
	f := a.s18SignInWithout(s18aX)
	b.change(s18aX, "B1", "")
	b.save("b1", "")
	h := r.get()
	b.s18PutBack()
	back := r.get()
	r.set(h) // the version goes back only after this phone's save has read the store
	a.change(s18aY, "A1", "")
	once := false
	convergeAfterPlanHook = func() {
		if !once {
			once = true
			r.set(back)
		}
	}
	defer func() { convergeAfterPlanHook = nil }()
	if l := f.save("a1"); !once || !strings.Contains(l, "retry") {
		t.Fatalf("the staging did not hold:\n%s", l)
	}
	cvWant(t, a, "", s18aX, "seed "+s18aX+" ")
	cvWant(t, a, "", s18aY, "A1 ")
	s18aNotTold(t, a, "an app whose data is not on this phone")
}

// A retry reads the stored vault a second time and builds on that copy. When the header of that copy does not open, the
// refusal stands: the older versions and the recovery address would be published as none.
func TestS18UnreadHeaderEndsTheRetry(t *testing.T) {
	r := crSetup(t, "s18retryheader", "1", false)
	ready, asked := vaultHeaderReady, 0
	defer func() { vaultHeaderReady = ready }()
	vaultHeaderReady = func(v *vault, dk []byte) error {
		if r.get() == r.hb {
			if asked++; asked > 1 { // the retry's first look at the other phone's head opens
				return errVaultHeaderUnread
			}
		}
		return ready(v, dk)
	}
	rf, l := r.sealLosing(t, "r2")
	if got := r.get(); rf == "" || got != r.hb || asked < 2 {
		t.Fatalf("refused %q, the stored head is still the other phone's: %v, asked %d times\n%s", rf, got == r.hb, asked, l)
	}
}

// A save is on its way when the other phone saves an app; this phone fetches that app, and then the late save lands over
// the other phone's. The newest copy of the app is the one here: the next save stores it.
func TestS18FetchBeforeALateSaveLands(t *testing.T) {
	r := s18aRace(t, "s18fetchlate", s18aX, s18aY)
	a, b := r.a, r.b
	f := a.s18SignInWithout(s18aX)
	t.Setenv("NOWHERE_UNFETCHED_LIST", filepath.Join(f.dir, odUnfetchedCE))
	a.change(s18aY, "A1", "")
	late := r.s18aInFlight(t, "a1", "")
	cvFetched(t)
	b.change(s18aX, "B1", s18aData...)
	b.save("b1", s18aData...)
	f.tap()
	s18aWantLive(t, a, s18aX, "B1")
	r.set(late)
	a.save("a2", "")
	cvWant(t, a, "", s18aX, "B1 ")
	s18aNotTold(t, a, "a copy that was just fetched")
}

// A save finds an app behind here and cannot write that down. The next save would read the older copy of it on this phone as
// a change made here, and put it over the stored one: so the save is refused, a retry of it too. After a sign-out's save
// there is no next one: that save goes on.
func TestS18BehindListThatCannotBeWritten(t *testing.T) {
	for i, c := range []struct {
		what    string
		signOut bool
	}{{"a save", false}, {"a sign-out", true}} {
		t.Run(c.what, func(t *testing.T) {
			ps := cvWorld(t, fmt.Sprintf("s18pinswrite%d", i), "1", 2, s18aX, s18aY)
			a, b := ps[0], ps[1]
			b.change(s18aX, "B1", "")
			b.save("b1", "")
			head := b.headOf("")
			unblock := s18Block(t, a.s18PinFile())
			a.change(s18aY, "A1", "")
			if c.signOut {
				t.Setenv("NOWHERE_SEAL_KIND", "logoff")
				a.save("a1", "")
			} else {
				rf, l := a.sealIn("a1", "")
				if rf == "" || sealRefusedWhy != "converge-head-moved" || !strings.Contains(l, "SEAL REFUSED -- the list of the apps that are behind here could not be written") {
					t.Fatalf("refused %q, why %q\n%s", rf, sealRefusedWhy, l)
				}
				if got := b.headOf(""); got != head {
					t.Fatal("the refused save moved the stored head")
				}
				unblock()
				a.save("a2", "")
				a.save("a3", "")
			}
			cvWant(t, a, "", s18aX, "B1 ")
			cvWant(t, a, "", s18aY, "A1 ")
			s18aNotTold(t, a, "two phones, two apps")
		})
	}
	t.Run("a retry", func(t *testing.T) {
		r := crSetup(t, "s18pinsretry", "1", false)
		unblock := s18Block(t, r.a.s18PinFile())
		rf, l := r.sealLosing(t, "r2")
		if got := r.get(); rf == "" || got != r.hb {
			t.Fatalf("refused %q, and the stored head is the other phone's: %v\n%s", rf, got == r.hb, l)
		}
		unblock()
		r.a.save("r3", "")
		r.a.save("r4", "")
		cvWant(t, r.a, "", s18aX, "A1 ")
		cvWant(t, r.a, "", s18aY, "B1 ")
	})
}

// In measure and with the switch off a save publishes nothing that the release does not: no mark of its own push.
func TestS18CritMeasureSendsNoMark(t *testing.T) {
	for _, mode := range []string{"1", "measure", ""} {
		a := cvWorld(t, "s18critmark"+mode, mode, 1, s18aX)[0]
		a.change(s18aX, "A1", s18aData...)
		a.save("a1", s18aData...)
		for _, sc := range s18aData {
			a.do(func() {
				_, m, _ := convergeRemoteHead(a.base, a.name+sc, a.pass)
				if len(m.Chunks) == 0 {
					t.Fatalf("fixture: mode %q: no head of scope %q", mode, sc)
				}
				if (m.Snd != "") != (mode == "1") {
					t.Errorf("mode %q, scope %q: the head carries the mark %q", mode, sc, m.Snd)
				}
			})
		}
	}
}
