package main

import (
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// NWP-20270107-37: GET-USAGE and GET-ENTITLEMENT read the store outside sessionMu, so "Back up" and "Log off" start
// while one is still reading; a read that a sign-out, a deletion or a passphrase change overtakes gives no number and
// leaves no key behind (usage_walk.go). Each test has its own profile names. The names start with TestStorageCount so
// that test-storage-count.sh finds them.

const scvPass = "horse battery staple correct"

const scvOvertakenLine = "[logind] GET-USAGE -> NONE: a sign-out, a deletion or a passphrase change overtook the count (NWP-20270107-37)\n"

// scvVerbs is each verb with the start of its answer for the stub's 12 bytes, and its answer when overtaken.
var scvVerbs = []struct{ verb, id, number, overtaken string }{
	{"GET-USAGE", "u", "OK bytes=12", "NONE"},
	{"GET-ENTITLEMENT", "e", "OK used=12 ", "UNKNOWN"},
}

// scvRig blocks every walk in the footprintOf seam until release, then runs late (nil: the walk gives 12 bytes).
type scvRig struct {
	entered chan string // the profile name of each walk that began
	open    chan struct{}
	once    sync.Once
	asks    sync.WaitGroup
}

func (r *scvRig) release() { r.once.Do(func() { close(r.open) }) }

// scvBlock installs the rig. Its cleanup releases every blocked walk and waits for the asks before it puts the seam
// back, so a broken copy fails and does not hang. Make every temp dir before this call: cleanups run last-in first-out.
func scvBlock(t *testing.T, late func(name, pass string)) *scvRig {
	t.Helper()
	r := &scvRig{entered: make(chan string, 16), open: make(chan struct{})}
	old := footprintOf
	footprintOf = func(base, name, pass string, se []byte) (map[string]int64, bool) {
		r.entered <- name
		<-r.open
		if late != nil {
			late(name, pass)
		}
		return map[string]int64{"blob/a": 5, "blob/b": 7}, true
	}
	t.Cleanup(func() {
		r.release()
		ended := make(chan struct{})
		go func() { r.asks.Wait(); close(ended) }()
		select {
		case <-ended:
		case <-time.After(30 * time.Second):
			t.Error("an ask did not end within 30 s of the release")
		}
		footprintOf = old
	})
	return r
}

// ask sends one request through handleLogin.
func (r *scvRig) ask(t *testing.T, dest, verb string) chan string {
	t.Helper()
	c := make(chan string, 1)
	r.asks.Add(1)
	go func() {
		defer r.asks.Done()
		c <- driveLogin(t, dest, verb+"\n")
	}()
	return c
}

func scvWait[T any](t *testing.T, c <-chan T, d time.Duration, what string) T {
	t.Helper()
	select {
	case v := <-c:
		return v
	case <-time.After(d):
		t.Fatalf("%s: nothing within %v", what, d)
	}
	panic("unreachable")
}

// scvSession records a live session for name and points the gateway and the wallet at test ones.
func scvSession(t *testing.T, name string) string {
	t.Helper()
	t.Setenv("GATEWAY_URL", newRentGateway(t).srv.URL)
	t.Setenv("NOWHERE_WALLET", filepath.Join(t.TempDir(), "wallet.json"))
	dest := t.TempDir()
	if err := markRoamSession(dest, name, scvPass, "11", ""); err != nil {
		t.Fatal(err)
	}
	deriveKeyForget()
	t.Cleanup(deriveKeyForget)
	bjSessionFree(t)
	return dest
}

func scvEndSession(t *testing.T, dest string) {
	t.Helper()
	if err := os.Remove(filepath.Join(dest, roamSessionFile)); err != nil {
		t.Fatal(err)
	}
	forgetSessionKeys("storage-count-verbs test")
}

// scvHeld says which of the scopes still have a cached key or a write proof. heads are the head keys, taken by the
// caller while the session was live: asking for one here would put its key back.
func scvHeld(pass string, heads map[string]string) (held []string) {
	for scope, head := range heads {
		if kdfForgetHas(scope + "\x00" + pass) {
			held = append(held, "key of "+scope)
		}
		if writeAuthFor(head) != "" {
			held = append(held, "write proof of "+scope)
		}
	}
	return held
}

func scvHeads(pass string, scopes ...string) map[string]string {
	m := map[string]string{}
	for _, s := range scopes {
		m[s] = profileRefV2(s, pass)
	}
	return m
}

// Lock: a BACKUP and a LOGOUT answer while the verb is still reading, and the verb then gives its number.
func TestStorageCountVerbsLeaveTheSessionLockFree(t *testing.T) {
	for _, v := range scvVerbs {
		t.Run(v.verb, func(t *testing.T) {
			dest := scvSession(t, "scvlock"+v.id)
			other := t.TempDir()
			r := scvBlock(t, nil)
			reply := r.ask(t, dest, v.verb)
			scvWait(t, r.entered, 10*time.Second, "the walk")
			for _, q := range []struct{ verb, want string }{{"BACKUP", "NONE"}, {"LOGOUT", "OK"}} {
				if got := scvWait(t, r.ask(t, other, q.verb), 5*time.Second, q.verb+" during "+v.verb); got != q.want {
					t.Errorf("%s while %s reads the store: %q, want %q", q.verb, v.verb, got, q.want)
				}
			}
			r.release()
			if got := scvWait(t, reply, 10*time.Second, v.verb); !strings.HasPrefix(got+" ", v.number) {
				t.Errorf("%s answered %q, want %q", v.verb, got, v.number)
			}
		})
	}
}

// scvEvict empties the 16-entry key cache the way another profile's sign-in does: 15 strangers and then one real miss
// for rival. It returns rival's head key.
func scvEvict(rival string) string {
	deriveKeyMu.Lock()
	for i := 0; len(deriveKeyCache) < 16; i++ {
		deriveKeyCache[fmt.Sprintf("scvstranger%d\x00x", i)] = make([]byte, 32)
	}
	deriveKeyMu.Unlock()
	return profileRefV2(rival, scvPass)
}

// Ended: the session ends while the walk runs, and the walk derives one more key afterwards. No number, no key, no
// write proof -- also when the walk then fails, and when another profile's sign-in empties the key cache first, which
// leaves the proofs without the keys that named them (RF-001).
func TestStorageCountVerbsOvertakenByASignOut(t *testing.T) {
	for _, v := range scvVerbs {
		for _, c := range []struct{ fails, evicted bool }{{false, false}, {true, false}, {false, true}, {true, true}} {
			fails, evicted := c.fails, c.evicted
			title, id := v.verb, v.id
			if fails {
				title, id = title+", the walk fails", id+"f"
			}
			if evicted {
				title, id = title+", the key cache is emptied", id+"c"
			}
			t.Run(title, func(t *testing.T) {
				name := "scvended" + id
				dest := scvSession(t, name)
				heads := scvHeads(scvPass, name, name+"#de")
				log := captureStderrLive(t)
				put := make(chan []string, 1)
				kept := make(chan []string, 1)
				rival := make(chan string, 1)
				r := scvBlock(t, func(n, p string) {
					profileRefV2(n, p)
					profileRefV2(n+"#de", p)
					put <- scvHeld(scvPass, heads)
					if evicted {
						rival <- scvEvict("scvrival" + id)
						kept <- scvHeld(scvPass, heads)
					}
					if fails {
						panic(storeReadErr{errors.New("the store went away")})
					}
				})
				reply := r.ask(t, dest, v.verb)
				scvWait(t, r.entered, 10*time.Second, "the walk")
				scvEndSession(t, dest)
				if held := scvHeld(scvPass, heads); len(held) != 0 {
					t.Fatalf("the sign-out itself left %v", held)
				}
				r.release()
				want := v.overtaken
				if fails {
					want = ""
				}
				if got := scvWait(t, reply, 10*time.Second, v.verb); got != want {
					t.Errorf("%s overtaken by a sign-out answered %q, want %q", v.verb, got, want)
				}
				if back := scvWait(t, put, time.Second, "the late keys"); len(back) != 4 {
					t.Fatalf("control: the late walk put back %v, want two keys and two write proofs", back)
				}
				if evicted {
					if left := scvWait(t, kept, time.Second, "the emptied cache"); len(left) != 2 || strings.HasPrefix(left[0]+left[1], "key") {
						t.Fatalf("control: the emptied cache left %v, want the two write proofs alone", left)
					}
					if writeAuthFor(scvWait(t, rival, time.Second, "the other profile")) == "" {
						t.Error("the other profile lost its write proof")
					}
				}
				if held := scvHeld(scvPass, heads); len(held) != 0 {
					t.Errorf("after %s ended the daemon still holds the %v of a signed-out session", v.verb, held)
				}
				wantLines := 0
				if v.verb == "GET-USAGE" && !fails {
					wantLines = 1
					for end := time.Now().Add(5 * time.Second); !strings.Contains(log.String(), scvOvertakenLine) && time.Now().Before(end); {
						time.Sleep(5 * time.Millisecond)
					}
				}
				if n := strings.Count(log.String(), scvOvertakenLine); n != wantLines {
					t.Errorf("the overtaken line was logged %d time(s), want %d; stderr %q", n, wantLines, log.String())
				}
				readProofsMu.Lock()
				if n := len(readProofsLive); n != 0 {
					t.Errorf("%d read record(s) left: each holds a passphrase past its read", n)
				}
				readProofsMu.Unlock()
				if strings.Contains(log.String(), name) {
					t.Errorf("a log line names the profile: %q", log.String())
				}
			})
		}
	}
}

// Changed: a deletion or passphrase change is still running, or has just rewritten the marker. No number; the keys
// were not forgotten, so they stay for the session's own end.
func TestStorageCountVerbsOvertakenByAPassphraseChange(t *testing.T) {
	changes := []struct {
		what, id string
		change   func(t *testing.T, dest, name string)
	}{
		{"still running", "r", func(t *testing.T, _, _ string) {
			pendingReapMu.Lock()
			rotateInFlight = true
			pendingReapMu.Unlock()
			t.Cleanup(endRotate)
		}},
		{"marker rewritten", "m", func(t *testing.T, dest, name string) {
			if err := markRoamSession(dest, name, scvPass+" new", "11", ""); err != nil {
				t.Fatal(err)
			}
		}},
	}
	for _, v := range scvVerbs {
		for _, c := range changes {
			t.Run(v.verb+", "+c.what, func(t *testing.T) {
				name := "scvchanged" + v.id + c.id
				dest := scvSession(t, name)
				heads := scvHeads(scvPass, name, name+"#de")
				r := scvBlock(t, nil)
				reply := r.ask(t, dest, v.verb)
				scvWait(t, r.entered, 10*time.Second, "the walk")
				c.change(t, dest, name)
				r.release()
				if got := scvWait(t, reply, 10*time.Second, v.verb); got != v.overtaken {
					t.Errorf("%s overtaken by a passphrase change answered %q, want %q", v.verb, got, v.overtaken)
				}
				if held := scvHeld(scvPass, heads); len(held) != 4 {
					t.Errorf("the keys were not forgotten, yet only %v is left of two keys and two write proofs", held)
				}
			})
		}
	}
}

// Next: another profile is signed in by the time the walk ends. Its name starts with the old one and its passphrase is
// the same, so only an exact match keeps its keys.
func TestStorageCountVerbsKeepTheNextSessionsKeys(t *testing.T) {
	for _, v := range scvVerbs {
		t.Run(v.verb, func(t *testing.T) {
			name := "scvnext" + v.id
			next := name + "2"
			dest := scvSession(t, name)
			old := scvHeads(scvPass, name, name+"#de")
			r := scvBlock(t, func(n, p string) {
				profileRefV2(n, p)
				profileRefV2(n+"#de", p)
			})
			reply := r.ask(t, dest, v.verb)
			scvWait(t, r.entered, 10*time.Second, "the walk")
			scvEndSession(t, dest)
			if err := markRoamSession(dest, next, scvPass, "12", ""); err != nil {
				t.Fatal(err)
			}
			mine := scvHeads(scvPass, next, next+"#de")
			r.release()
			if got := scvWait(t, reply, 10*time.Second, v.verb); got != v.overtaken {
				t.Errorf("%s answered %q with another profile signed in, want %q", v.verb, got, v.overtaken)
			}
			if held := scvHeld(scvPass, old); len(held) != 0 {
				t.Errorf("the daemon still holds the %v of the session before", held)
			}
			if held := scvHeld(scvPass, mine); len(held) != 4 {
				t.Errorf("the signed-in profile kept only %v of two keys and two write proofs", held)
			}
		})
	}
}

// scvShare is one sharedFootprint call's outcome.
type scvShare struct {
	refs     map[string]int64
	measured bool
	failure  any
}

func (r *scvRig) share(name, pass, se string) chan scvShare {
	c := make(chan scvShare, 1)
	r.asks.Add(1)
	go func() {
		defer r.asks.Done()
		var s scvShare
		s.failure = panicOf(func() { s.refs, s.measured = sharedFootprint("s3", name, pass, []byte(se)) })
		c <- s
	}()
	return c
}

// Shared: two asks of one session make one walk; a failed walk fails both with the same value; the next ask walks
// again; another session's ask runs its own.
func TestStorageCountVerbsShareOneWalk(t *testing.T) {
	joined := make(chan string, 16)
	usageWalkJoinedHook = func() { joined <- "" }
	t.Cleanup(func() { usageWalkJoinedHook = nil })
	// second waits until the second ask has joined the first walk, or fails when it starts its own.
	second := func(t *testing.T, r *scvRig) {
		t.Helper()
		select {
		case <-joined:
		case <-r.entered:
			t.Fatal("a second ask of the same session started a second walk")
		case <-time.After(10 * time.Second):
			t.Fatal("the second ask neither joined nor walked")
		}
	}
	empty := func(t *testing.T) {
		t.Helper()
		usageWalkMu.Lock()
		defer usageWalkMu.Unlock()
		if n := len(usageWalks); n != 0 {
			t.Errorf("%d walk(s) left in the table: it holds a passphrase past its walk", n)
		}
	}

	t.Run("one walk, one result", func(t *testing.T) {
		r := scvBlock(t, nil)
		a := r.share("scvshare1", scvPass, "se")
		scvWait(t, r.entered, 10*time.Second, "the first walk")
		b := r.share("scvshare1", scvPass, "se")
		second(t, r)
		var others []chan scvShare
		for _, o := range [][3]string{{"scvshare1x", scvPass, "se"}, {"scvshare1", scvPass + "x", "se"}, {"scvshare1", scvPass, "other"}} {
			c := r.share(o[0], o[1], o[2])
			if got := scvWait(t, r.entered, 10*time.Second, "another session's own walk"); got != o[0] {
				t.Errorf("the walk began for %q, want %q", got, o[0])
			}
			others = append(others, c)
		}
		r.release()
		for _, c := range []chan scvShare{a, b} {
			if s := scvWait(t, c, 10*time.Second, "a shared result"); s.failure != nil || !s.measured || s.refs["blob/a"] != 5 || s.refs["blob/b"] != 7 {
				t.Errorf("a shared ask got %+v", s)
			}
		}
		for _, c := range others {
			if s := scvWait(t, c, 10*time.Second, "another session's result"); s.failure != nil || !s.measured {
				t.Errorf("another session's ask got %+v", s)
			}
		}
		empty(t)
	})

	t.Run("a failed walk ends both", func(t *testing.T) {
		boom := &storeReadErr{errors.New("the store went away")}
		r := scvBlock(t, func(string, string) { panic(boom) })
		a := r.share("scvshare2", scvPass, "")
		scvWait(t, r.entered, 10*time.Second, "the first walk")
		b := r.share("scvshare2", scvPass, "")
		second(t, r)
		r.release()
		for _, c := range []chan scvShare{a, b} {
			if s := scvWait(t, c, 10*time.Second, "a failed ask"); s.failure != any(boom) {
				t.Errorf("a shared ask of a failed walk raised %v, want the walk's own value", s.failure)
			}
		}
		empty(t)
		again := r.share("scvshare2", scvPass, "")
		scvWait(t, r.entered, 10*time.Second, "the next ask's own walk")
		if s := scvWait(t, again, 10*time.Second, "the next ask"); s.failure != any(boom) {
			t.Errorf("the next ask raised %v", s.failure)
		}
	})
}

// Late: a walk longer than the connection's deadline still delivers its number.
func TestStorageCountVerbsAnswerAfterALongWalk(t *testing.T) {
	old := loginConnDeadline
	loginConnDeadline = time.Second
	t.Cleanup(func() { loginConnDeadline = old })
	for _, v := range scvVerbs {
		t.Run(v.verb, func(t *testing.T) {
			dest := scvSession(t, "scvlate"+v.id)
			r := scvBlock(t, nil)
			reply := r.ask(t, dest, v.verb)
			scvWait(t, r.entered, 10*time.Second, "the walk")
			time.Sleep(2 * loginConnDeadline)
			r.release()
			if got := scvWait(t, reply, 10*time.Second, v.verb); !strings.HasPrefix(got+" ", v.number) {
				t.Errorf("%s after a walk of twice the deadline answered %q, want %q", v.verb, got, v.number)
			}
		})
	}
}

// NWP-20270108-28: the storage count (storageCountRunDefault) under the same rules. Its walk is the roam worker's, on
// the read-only lane, and the store is read after it. Each test drives GET-STORAGE-BREAKDOWN with a stand-in worker.

const sclWorkerJSON = `{"apps":[],"total_bytes":7}`

// sclRig is one count in flight: the worker answers sclWorkerJSON (when answer closes, nil: at once), then the store
// read blocks until release, puts back the keys of the profile and of its #de scope, and runs late.
type sclRig struct {
	dest    string
	heads   map[string]string // the profile's own head keys, taken while the session was live
	worker  *abInit
	entered chan struct{} // the store read began
	open    chan struct{}
	put     chan []string // what the profile held right after the late read
	reads   atomic.Int32
	once    sync.Once
	reply   chan string
}

func (r *sclRig) release() { r.once.Do(func() { close(r.open) }) }

// sclStart signs in name and asks for GET-STORAGE-BREAKDOWN. The cleanup lets a blocked count end before it puts the
// seams back, so a broken copy fails and does not hang.
func sclStart(t *testing.T, name string, answer chan struct{}, late func()) *sclRig {
	t.Helper()
	r := &sclRig{dest: scvSession(t, name), entered: make(chan struct{}, 4), open: make(chan struct{}),
		put: make(chan []string, 4), reply: make(chan string, 1)}
	r.heads = scvHeads(scvPass, name, name+"#de")
	r.worker = abFakeInit(t, []abPlan{{lane: laneRO, text: sclWorkerJSON, release: answer}})
	r.worker.dest = r.dest
	oldP, oldF := storePkgBytesOf, storeFolderBytesOf
	storePkgBytesOf = func(_, n, p string, _ []byte) (map[string]int64, map[string]bool, bool, bool) {
		r.reads.Add(1)
		r.entered <- struct{}{}
		<-r.open
		profileRefV2(n, p)
		profileRefV2(n+"#de", p)
		r.put <- scvHeld(scvPass, r.heads)
		if late != nil {
			late()
		}
		return nil, nil, false, false
	}
	storeFolderBytesOf = func(string, string, string, []byte) (map[string]int64, bool) { return nil, false }
	resetStorageCount()
	ended := make(chan struct{})
	t.Cleanup(func() {
		r.release()
		select {
		case <-ended:
		case <-time.After(30 * time.Second):
			t.Error("the count did not end within 30 s of the release")
		}
		storePkgBytesOf, storeFolderBytesOf = oldP, oldF
		resetStorageCount()
	})
	go func() {
		defer close(ended)
		cli, srv := net.Pipe()
		defer cli.Close()
		go handleLogin(srv, r.dest) // closes srv itself
		if _, err := cli.Write([]byte("GET-STORAGE-BREAKDOWN\n")); err != nil {
			t.Error(err)
		}
		b, _ := io.ReadAll(cli)
		r.reply <- string(b) // every byte, untrimmed
	}()
	return r
}

// reading waits until the count reads the store.
func (r *sclRig) reading(t *testing.T) {
	t.Helper()
	scvWait(t, r.entered, 10*time.Second, "the store read")
	if s := r.worker.snapshot(); len(s) != 1 || s[0].ignored || s[0].reqOp != "storagebreakdown" {
		t.Fatalf("the worker's starts: %+v, want one storagebreakdown", s)
	}
}

// end lets the store read go on and checks the reply, the control (the read put two keys and two write proofs back) and
// that no read record is left.
func (r *sclRig) end(t *testing.T, want string) {
	t.Helper()
	r.release()
	if got := scvWait(t, r.reply, 10*time.Second, "GET-STORAGE-BREAKDOWN"); got != want {
		t.Errorf("GET-STORAGE-BREAKDOWN answered %q, want %q", got, want)
	}
	if back := scvWait(t, r.put, time.Second, "the late keys"); len(back) != 4 {
		t.Fatalf("control: after the late read the profile held %v, want two keys and two write proofs", back)
	}
	sclNoRecord(t)
}

func sclNoRecord(t *testing.T) {
	t.Helper()
	readProofsMu.Lock()
	defer readProofsMu.Unlock()
	if n := len(readProofsLive); n != 0 {
		t.Errorf("%d read record(s) left: each holds a passphrase past its read", n)
	}
}

// holds checks how many of the profile's two keys and two write proofs are left.
func (r *sclRig) holds(t *testing.T, want int) {
	t.Helper()
	if held := scvHeld(scvPass, r.heads); len(held) != want {
		t.Errorf("after the count the daemon holds %v of the profile, want %d of two keys and two write proofs", held, want)
	}
}

// signOut ends the session and checks that the sign-out itself forgot every key.
func (r *sclRig) signOut(t *testing.T) {
	t.Helper()
	scvEndSession(t, r.dest)
	if held := scvHeld(scvPass, r.heads); len(held) != 0 {
		t.Fatalf("the sign-out itself left %v", held)
	}
}

// Keys: a sign-out during the store read. The late read puts four entries back; the count's end drops them.
func TestStorageCountLateKeysGoWithTheCount(t *testing.T) {
	r := sclStart(t, "sclkeys", nil, nil)
	r.reading(t)
	r.signOut(t)
	r.end(t, "NONE\n")
	r.holds(t, 0)
}

// Fails: the same when the store read panics.
func TestStorageCountLateKeysGoWhenTheReadFails(t *testing.T) {
	r := sclStart(t, "sclfails", nil, func() { panic(storeReadErr{errors.New("the store went away")}) })
	r.reading(t)
	r.signOut(t)
	r.end(t, "ERR-WORKER\n")
	r.holds(t, 0)
}

// Emptied: another profile's sign-in empties the key cache after the late read, which leaves the two write proofs
// without the keys that named them. They go too, and the other profile keeps its own.
func TestStorageCountLateProofsGoWhenTheKeyCacheWasEmptied(t *testing.T) {
	var r *sclRig
	left := make(chan []string, 1)
	rival := make(chan string, 1)
	r = sclStart(t, "sclemptied", nil, func() {
		rival <- scvEvict("sclrival")
		left <- scvHeld(scvPass, r.heads)
	})
	r.reading(t)
	r.signOut(t)
	r.end(t, "NONE\n")
	if l := scvWait(t, left, time.Second, "the emptied cache"); len(l) != 2 || strings.HasPrefix(l[0], "key") || strings.HasPrefix(l[1], "key") {
		t.Fatalf("control: the emptied cache left %v, want the two write proofs alone", l)
	}
	r.holds(t, 0)
	if writeAuthFor(scvWait(t, rival, time.Second, "the other profile")) == "" {
		t.Error("the other profile lost its write proof")
	}
}

// Next: another profile signed in meanwhile, its name starting with the old one and its passphrase the same.
func TestStorageCountLateKeepsTheNextSessionsKeys(t *testing.T) {
	const name, next = "sclnext", "sclnext2"
	r := sclStart(t, name, nil, nil)
	r.reading(t)
	r.signOut(t)
	if err := markRoamSession(r.dest, next, scvPass, "12", ""); err != nil {
		t.Fatal(err)
	}
	mine := scvHeads(scvPass, next, next+"#de")
	r.end(t, "NONE\n")
	r.holds(t, 0)
	if held := scvHeld(scvPass, mine); len(held) != 4 {
		t.Errorf("the signed-in profile kept only %v of two keys and two write proofs", held)
	}
}

// Figure: the overtaken count gives its waiter no figure, and the next session none either.
func TestStorageCountLateGivesNoFigure(t *testing.T) {
	r := sclStart(t, "sclfigure", nil, nil)
	r.reading(t)
	r.signOut(t)
	if err := markRoamSession(r.dest, "sclafter", scvPass, "12", ""); err != nil {
		t.Fatal(err)
	}
	r.end(t, "NONE\n")
	if got := scSend(t, r.dest, handleGetStorageBreakdownCached); got != "PENDING 0 none\n" {
		t.Errorf("the next session's GET-STORAGE-BREAKDOWN-CACHED = %q, want PENDING 0 none", got)
	}
}

// Early: the session ends during the worker's walk. The store is never read.
func TestStorageCountLateWalkReadsNoStore(t *testing.T) {
	answer := make(chan struct{})
	r := sclStart(t, "sclearly", answer, nil)
	r.release() // a broken copy reads the store and goes on, and the count below sees it
	for end := time.Now().Add(10 * time.Second); len(r.worker.snapshot()) == 0; time.Sleep(time.Millisecond) {
		if time.Now().After(end) {
			t.Fatal("the worker was not started within 10 s")
		}
	}
	r.signOut(t)
	close(answer)
	if got := scvWait(t, r.reply, 10*time.Second, "GET-STORAGE-BREAKDOWN"); got != "NONE\n" {
		t.Errorf("GET-STORAGE-BREAKDOWN answered %q, want NONE", got)
	}
	if n := r.reads.Load(); n != 0 {
		t.Errorf("the store was read %d time(s) for a session that ended during the worker's walk", n)
	}
	r.holds(t, 0)
	sclNoRecord(t)
}

// Change: a passphrase change is still running. No figure and the kept one stays; the keys were not forgotten, so they
// stay for the session's own end.
func TestStorageCountLateDuringAPassphraseChange(t *testing.T) {
	const kept = `{"apps":[],"total_bytes":42}`
	r := sclStart(t, "sclchange", nil, nil)
	r.reading(t)
	storageCount.mu.Lock()
	storageCount.json, storageCount.countedAt = kept, time.Unix(1700000000, 0)
	storageCount.mu.Unlock()
	forgets := keyForgets.Load()
	pendingReapMu.Lock()
	rotateInFlight = true
	pendingReapMu.Unlock()
	t.Cleanup(endRotate)
	r.end(t, "NONE\n")
	if keyForgets.Load() != forgets {
		t.Fatal("control: the keys were forgotten during the test")
	}
	r.holds(t, 4)
	want := fmt.Sprintf("OK %d 1700000000 0 NONE\n%s", len(kept), kept)
	if got := scSend(t, r.dest, handleGetStorageBreakdownCached); got != want {
		t.Errorf("GET-STORAGE-BREAKDOWN-CACHED = %q, want the kept figure %q", got, want)
	}
}

// Normal: nothing overtakes the count. The reply is the worker's JSON byte for byte, and the keys stay.
func TestStorageCountLateNothingOvertakesIt(t *testing.T) {
	r := sclStart(t, "sclnormal", nil, nil)
	r.reading(t)
	r.end(t, fmt.Sprintf("OK %d\n%s", len(sclWorkerJSON), sclWorkerJSON))
	r.holds(t, 4)
}

// Order: a sign-out between the marker read and a later counter read would go unseen, and its late keys would stay. No
// run can stop between the two, so this is read from the source.
func TestStorageCountLateReadsTheCounterBeforeTheMarker(t *testing.T) {
	src, err := os.ReadFile("storage_count.go")
	if err != nil {
		t.Fatal(err)
	}
	body := strings.Join(stripComments(funcBody(t, string(src), "storageCountRunDefault")), "\n")
	counter, marker := strings.Index(body, "keyForgets.Load()"), strings.Index(body, "readRoamSession(dest)")
	if counter < 0 || marker < 0 {
		t.Fatalf("storageCountRunDefault: keyForgets.Load() at %d, readRoamSession(dest) at %d, want both", counter, marker)
	}
	if counter > marker {
		t.Error("storageCountRunDefault reads the marker before keyForgets: a sign-out between the two goes unseen")
	}
}
