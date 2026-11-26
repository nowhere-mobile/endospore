package main

import (
	"bufio"
	"go/ast"
	"go/parser"
	"go/token"
	"io"
	"io/fs"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"
	"time"
)

// NWP-20261217-20: SET-SWEEP-HOLD and GET-SWEEP-HOLD (sweep_hold_verb.go), the daemon's RAM copy of an Auto sweep's
// Pause or Stop (docs/product-decisions.md 2026-11-09, harvest 62 #5). Every test drives the verbs through
// handleLogin, so the arms, the framing and the lock-free dispatch are the real ones.

// sweepHoldTest resets the hold and the peer hook for one test and restores both after it.
func sweepHoldTest(t *testing.T) {
	t.Helper()
	oldPeer := sessionPeerUID
	resetOdWindow()
	t.Cleanup(func() {
		sessionPeerUID = oldPeer
		resetOdWindow()
	})
}

// sweepHoldAs makes the socket peer an app of Android user u.
func sweepHoldAs(u int) { sessionPeerUID = func(net.Conn) int { return u*100000 + 10123 } }

// sweepHoldSession makes a state dir with a complete session marker for user 10, profile name profile.
func sweepHoldSession(t *testing.T, profile string) string {
	t.Helper()
	dest := t.TempDir()
	if err := writeRoamSession(dest, profile, "pw", "10", "", true); err != nil {
		t.Fatal(err)
	}
	return dest
}

// sweepHoldDrive sends req through handleLogin and returns the reply.
func sweepHoldDrive(t *testing.T, dest, req string) string {
	t.Helper()
	cli, srv := net.Pipe()
	go handleLogin(srv, dest)
	reply := make(chan string, 1)
	go func() {
		cli.Write([]byte(req))
		b, _ := io.ReadAll(cli)
		reply <- string(b)
	}()
	select {
	case got := <-reply:
		cli.Close()
		return got
	case <-time.After(20 * time.Second):
		cli.Close()
		t.Fatalf("no reply to %q", req)
		return ""
	}
}

func sweepHoldSet(t *testing.T, dest, word, card string) string {
	t.Helper()
	return sweepHoldDrive(t, dest, "SET-SWEEP-HOLD\n"+word+"\n"+card+"\n")
}

func sweepHoldGet(t *testing.T, dest string) string {
	t.Helper()
	return sweepHoldDrive(t, dest, "GET-SWEEP-HOLD\n")
}

func TestSweepHoldParse(t *testing.T) {
	cases := []struct {
		word, card, state string
		id                int64
		ok                bool
	}{
		{"paused", "7", "paused", 7, true},
		{"stopped", "0", "stopped", 0, true},
		{"none", "12", "", 0, true},
		{"paused", "9223372036854775807", "paused", 9223372036854775807, true},
		{"paused", "9223372036854775808", "", 0, false},
		{"paused", "-1", "", 0, false},
		{"paused", "+1", "", 0, false},
		{"paused", "x", "", 0, false},
		{"paused", "", "", 0, false},
		{"paused", " 1", "", 0, false},
		{"paused", "1\r", "", 0, false},
		{"none", "x", "", 0, false},
		{"resume", "1", "", 0, false},
		{"PAUSED", "1", "", 0, false},
		{"", "1", "", 0, false},
		{"paused\r", "1", "", 0, false},
	}
	for _, c := range cases {
		state, id, ok := parseSweepHold(c.word, c.card)
		if state != c.state || id != c.id || ok != c.ok {
			t.Errorf("parseSweepHold(%q, %q) = (%q, %d, %v), want (%q, %d, %v)",
				c.word, c.card, state, id, ok, c.state, c.id, c.ok)
		}
	}
}

func TestSweepHoldSetGet(t *testing.T) {
	sweepHoldTest(t)
	dest := sweepHoldSession(t, "swh-setget")
	sweepHoldAs(10)
	if got := sweepHoldGet(t, dest); got != "NONE\n" {
		t.Errorf("before any SET: GET = %q, want NONE", got)
	}
	if got := sweepHoldSet(t, dest, "paused", "7"); got != "OK\n" {
		t.Fatalf("SET paused 7 = %q, want OK", got)
	}
	if got := sweepHoldGet(t, dest); got != "HOLD paused 7\n" {
		t.Errorf("after SET paused 7: GET = %q, want HOLD paused 7", got)
	}
	if got := sweepHoldSet(t, dest, "none", "0"); got != "OK\n" {
		t.Fatalf("SET none 0 = %q, want OK", got)
	}
	if got := sweepHoldGet(t, dest); got != "NONE\n" {
		t.Errorf("after SET none: GET = %q, want NONE", got)
	}
	pendingReapMu.Lock()
	state, card := sweepHoldState, sweepHoldCard
	pendingReapMu.Unlock()
	if state != "" || card != 0 {
		t.Errorf("after SET none: kept (%q, %d), want (\"\", 0)", state, card)
	}
}

// TestSweepHoldSurvivesColdLock: a kept Stop is still there after a cold lock and its resume.
//
// WHY A SOURCE SCAN. handleColdLock and handleResume really run a teardown: a worker op, a user switch and stop, the
// keyguard relay, goroutines that outlive the call. A test cannot run them off the device without stubbing most of
// what they do, and a stubbed run proves only the stubs. What the hold needs is narrower: that nothing those two
// handlers can reach clears it. The only code that clears it is resetOdWindow (sweep_hold_verb.go's LIFETIME note), so
// the scan builds the package's reference graph -- every package-level function and every package-level func
// variable, with the identifiers each one names, closures and goSafe bodies included -- and requires that
// resetOdWindow is not reachable from either handler. That is an over-approximation (a name counts whether or not the
// branch runs), so a pass means no path exists at all.
//
// THE ONE CUT. A failed cold-lock arm hands off to coldLockSignOut, which runs handleLogout: a real sign-out, which
// ends the session and must clear the hold. The scan stops at coldLockSignOut, and the test also requires that the
// handoff is the ONLY way handleColdLock reaches resetOdWindow (with the cut removed it is reachable, through it).
//
// INSPECTED PATHS (2026-11-23, the base of this slice): handleColdLock -> coldLockTeardown -> coldLockSignOut ->
// handleLogout -> resetOdWindow is the one path; handleResume reaches no path at all.
func TestSweepHoldSurvivesColdLock(t *testing.T) {
	sweepHoldTest(t)
	dest := sweepHoldSession(t, "swh-coldlock")
	sweepHoldAs(10)
	if got := sweepHoldSet(t, dest, "stopped", "0"); got != "OK\n" {
		t.Fatalf("SET stopped 0 = %q, want OK", got)
	}

	g := sweepHoldGraph(t)
	cut := map[string]bool{"coldLockSignOut": true}
	for _, root := range []string{"handleColdLock", "handleResume"} {
		if path := g.path(root, "resetOdWindow", cut); path != "" {
			t.Errorf("%s reaches resetOdWindow (%s): a cold lock or its resume would clear the sweep hold", root, path)
		}
	}
	if path := g.path("handleColdLock", "resetOdWindow", nil); !strings.Contains(path, "coldLockSignOut") {
		t.Errorf("without the cut, handleColdLock reaches resetOdWindow by %q, want only through coldLockSignOut", path)
	}
	// Controls: the scan sees the session ends that DO clear the hold.
	for _, root := range []string{"handleLogout", "handleClaimColdLock", "handleRoamIn", "handleDelete", "resetSessionSignals"} {
		if g.path(root, "resetOdWindow", nil) == "" {
			t.Errorf("control: %s does not reach resetOdWindow in the scan's graph: the scan is blind", root)
		}
	}

	// The interval itself: the session is the same, nothing reset it, and the resumed chooser asks while a
	// materialise holds sessionMu.
	sessionMu.Lock()
	got := sweepHoldGet(t, dest)
	sessionMu.Unlock()
	if got != "HOLD stopped 0\n" {
		t.Errorf("after the cold-lock interval: GET = %q, want HOLD stopped 0", got)
	}
}

// sweepHoldRefs maps each package-level function and func-valued variable to the package-level names it references.
type sweepHoldRefs map[string]map[string]bool

func sweepHoldGraph(t *testing.T) sweepHoldRefs {
	t.Helper()
	files, err := filepath.Glob(filepath.Join(agentDir(), "*.go"))
	if err != nil || len(files) == 0 {
		t.Fatalf("no Go sources in %s: %v", agentDir(), err)
	}
	fset := token.NewFileSet()
	type body struct {
		name string
		node ast.Node
	}
	var bodies []body
	top := map[string]bool{}
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		af, err := parser.ParseFile(fset, f, nil, 0)
		if err != nil {
			t.Fatalf("parse %s: %v", f, err)
		}
		for _, d := range af.Decls {
			switch d := d.(type) {
			case *ast.FuncDecl:
				if d.Recv == nil && d.Body != nil {
					top[d.Name.Name] = true
					bodies = append(bodies, body{d.Name.Name, d.Body})
				}
			case *ast.GenDecl:
				for _, s := range d.Specs {
					vs, ok := s.(*ast.ValueSpec)
					if !ok {
						continue
					}
					for i, n := range vs.Names {
						if i < len(vs.Values) {
							top[n.Name] = true
							bodies = append(bodies, body{n.Name, vs.Values[i]})
						}
					}
				}
			}
		}
	}
	g := sweepHoldRefs{}
	for _, b := range bodies {
		m := g[b.name]
		if m == nil {
			m = map[string]bool{}
			g[b.name] = m
		}
		ast.Inspect(b.node, func(n ast.Node) bool {
			if id, ok := n.(*ast.Ident); ok && top[id.Name] {
				m[id.Name] = true
			}
			return true
		})
	}
	for _, need := range []string{"handleColdLock", "handleResume", "coldLockSignOut", "resetOdWindow"} {
		if g[need] == nil {
			t.Fatalf("%s is not a package-level function or variable any more: re-inspect the cold-lock paths", need)
		}
	}
	return g
}

// path is one reference chain from root to target that does not pass through a cut name, "" when there is none.
func (g sweepHoldRefs) path(root, target string, cut map[string]bool) string {
	prev := map[string]string{root: ""}
	queue := []string{root}
	for len(queue) > 0 {
		cur := queue[0]
		queue = queue[1:]
		if cur == target {
			chain := []string{cur}
			for p := prev[cur]; p != ""; p = prev[p] {
				chain = append([]string{p}, chain...)
			}
			return strings.Join(chain, " -> ")
		}
		if cut[cur] {
			continue
		}
		next := make([]string, 0, len(g[cur]))
		for n := range g[cur] {
			next = append(next, n)
		}
		sort.Strings(next)
		for _, n := range next {
			if _, seen := prev[n]; !seen {
				prev[n] = cur
				queue = append(queue, n)
			}
		}
	}
	return ""
}

func TestSweepHoldReset(t *testing.T) {
	sweepHoldTest(t)
	dest := sweepHoldSession(t, "swh-reset")
	sweepHoldAs(10)
	if got := sweepHoldSet(t, dest, "paused", "4"); got != "OK\n" {
		t.Fatalf("SET paused 4 = %q, want OK", got)
	}
	resetOdWindow()
	if got := sweepHoldGet(t, dest); got != "NONE\n" {
		t.Errorf("after resetOdWindow: GET = %q, want NONE (a session boundary must clear the hold)", got)
	}
	// The epoch binding already hides an old hold from GET; the RAM must not keep it past the session either.
	pendingReapMu.Lock()
	state, card, uid := sweepHoldState, sweepHoldCard, sweepHoldUID
	pendingReapMu.Unlock()
	if state != "" || card != 0 || uid != "" {
		t.Errorf("after resetOdWindow: kept (%q, %d, %q) in RAM, want (\"\", 0, \"\")", state, card, uid)
	}
}

func TestSweepHoldRefusesBadInput(t *testing.T) {
	sweepHoldTest(t)
	dest := sweepHoldSession(t, "swh-bad")
	sweepHoldAs(10)
	if got := sweepHoldSet(t, dest, "paused", "7"); got != "OK\n" {
		t.Fatalf("SET paused 7 = %q, want OK", got)
	}
	for _, req := range []string{
		"SET-SWEEP-HOLD\nresume\n1\n",
		"SET-SWEEP-HOLD\nPAUSED\n1\n",
		"SET-SWEEP-HOLD\nstopped\n-1\n",
		"SET-SWEEP-HOLD\nstopped\nx\n",
		"SET-SWEEP-HOLD\nstopped\n\n",
		"SET-SWEEP-HOLD\nstopped\n9223372036854775808\n",
		"SET-SWEEP-HOLD\nnone\nx\n",
	} {
		if got := sweepHoldDrive(t, dest, req); got != "ERR\n" {
			t.Errorf("request %q = %q, want ERR", req, got)
		}
		if got := sweepHoldGet(t, dest); got != "HOLD paused 7\n" {
			t.Errorf("after refused %q: GET = %q, want the old HOLD paused 7", req, got)
		}
	}
}

func TestSweepHoldOtherCaller(t *testing.T) {
	sweepHoldTest(t)
	dest := sweepHoldSession(t, "swh-caller")
	sweepHoldAs(10)
	if got := sweepHoldSet(t, dest, "paused", "7"); got != "OK\n" {
		t.Fatalf("SET paused 7 = %q, want OK", got)
	}
	sweepHoldAs(11)
	if got := sweepHoldSet(t, dest, "stopped", "1"); got != "ERR\n" {
		t.Errorf("SET from user 11 = %q, want ERR", got)
	}
	if got := sweepHoldGet(t, dest); got != "NONE\n" {
		t.Errorf("GET from user 11 = %q, want NONE", got)
	}
	sweepHoldAs(10)
	if got := sweepHoldGet(t, dest); got != "HOLD paused 7\n" {
		t.Errorf("own user after user 11's SET: GET = %q, want the old HOLD paused 7", got)
	}
	sessionPeerUID = func(net.Conn) int { return -1 } // an unidentifiable peer
	if got := sweepHoldSet(t, dest, "stopped", "1"); got != "ERR\n" {
		t.Errorf("SET from an unidentified peer = %q, want ERR", got)
	}

	none := t.TempDir() // no session marker
	sweepHoldAs(10)
	if got := sweepHoldSet(t, none, "stopped", "1"); got != "ERR\n" {
		t.Errorf("SET with no session = %q, want ERR", got)
	}
	if got := sweepHoldGet(t, none); got != "NONE\n" {
		t.Errorf("GET with no session = %q, want NONE", got)
	}
}

func TestSweepHoldLocalOnly(t *testing.T) {
	for _, kind := range []string{"throwaway", "offline"} {
		t.Run(kind, func(t *testing.T) {
			sweepHoldTest(t)
			dest := sweepHoldSession(t, "swh-local-"+kind)
			if kind == "throwaway" {
				markLocalSession(dest)
			} else {
				markOfflineSession(dest)
			}
			sweepHoldAs(10)
			if got := sweepHoldSet(t, dest, "paused", "3"); got != "OK\n" {
				t.Fatalf("SET paused 3 = %q, want OK", got)
			}
			if got := sweepHoldGet(t, dest); got != "NONE\n" {
				t.Errorf("%s session: GET = %q, want NONE", kind, got)
			}
		})
	}
}

// sweepHoldTree lists every entry under dir with its mode and, for a file, its content.
func sweepHoldTree(t *testing.T, dir string) string {
	t.Helper()
	var out []string
	err := filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(dir, p)
		info, err := d.Info()
		if err != nil {
			return err
		}
		line := rel + " " + info.Mode().String()
		if d.Type().IsRegular() {
			b, err := os.ReadFile(p)
			if err != nil {
				return err
			}
			line += " " + string(b)
		}
		out = append(out, line)
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return strings.Join(out, "\n")
}

func TestSweepHoldWritesNothing(t *testing.T) {
	sweepHoldTest(t)
	dest := sweepHoldSession(t, "swh-disk")
	before := sweepHoldTree(t, dest)
	sweepHoldAs(10)
	for _, req := range []string{
		"SET-SWEEP-HOLD\npaused\n7\n", "GET-SWEEP-HOLD\n", "SET-SWEEP-HOLD\nstopped\n0\n", "GET-SWEEP-HOLD\n",
		"SET-SWEEP-HOLD\nbogus\n1\n", "SET-SWEEP-HOLD\nnone\n0\n", "GET-SWEEP-HOLD\n",
	} {
		sweepHoldDrive(t, dest, req)
	}
	if after := sweepHoldTree(t, dest); after != before {
		t.Errorf("the state dir changed:\nbefore:\n%s\nafter:\n%s", before, after)
	}
}

func TestSweepHoldLog(t *testing.T) {
	sweepHoldTest(t)
	dest := sweepHoldSession(t, "swh-log")
	sweepHoldAs(10)
	got := captureStderr(t, func() { sweepHoldSet(t, dest, "paused", "987654") })
	if got != "[logind] sweep hold: paused\n" {
		t.Errorf("SET paused logged %q, want the word only", got)
	}
	got = captureStderr(t, func() { sweepHoldSet(t, dest, "x"+"y", "987654") })
	if got != "[logind] sweep hold: refused\n" {
		t.Errorf("a refused SET logged %q, want one fixed line", got)
	}
	if got = captureStderr(t, func() { sweepHoldGet(t, dest) }); got != "" {
		t.Errorf("GET logged %q, want nothing", got)
	}
}

func TestSweepHoldLockFree(t *testing.T) {
	sweepHoldTest(t)
	dest := sweepHoldSession(t, "swh-lockfree")
	sweepHoldAs(10)
	for _, v := range []string{"SET-SWEEP-HOLD", "GET-SWEEP-HOLD"} {
		if !concurrentSafeCmd(v) {
			t.Errorf("%s is not in concurrentSafeCmd: a materialise holding sessionMu would delay it", v)
		}
	}
	sessionMu.Lock()
	defer sessionMu.Unlock()
	if got := sweepHoldSet(t, dest, "paused", "2"); got != "OK\n" {
		t.Errorf("SET while sessionMu is held = %q, want OK", got)
	}
	if got := sweepHoldGet(t, dest); got != "HOLD paused 2\n" {
		t.Errorf("GET while sessionMu is held = %q, want HOLD paused 2", got)
	}
}

func TestSweepHoldHasLoginArms(t *testing.T) {
	arms := parseLoginArms(t)
	for _, v := range []string{"SET-SWEEP-HOLD", "GET-SWEEP-HOLD"} {
		if !arms.has(v) {
			t.Errorf("handleLogin has no %s arm: the verb falls through to the legacy login", v)
		}
	}
}

// TestSweepHoldLine pins the strict-line rule: a line counts only with its LF. (A request cut short cannot be driven
// through net.Pipe, which has no half-close: the handler would wait for the rest until its deadline.)
func TestSweepHoldLine(t *testing.T) {
	r := bufio.NewReader(strings.NewReader("paused\n7"))
	if l, ok := sweepHoldLine(r); l != "paused" || !ok {
		t.Errorf("first line = (%q, %v), want (paused, true)", l, ok)
	}
	if l, ok := sweepHoldLine(r); ok {
		t.Errorf("a line without its LF = (%q, %v), want refused", l, ok)
	}
}

// sweepHoldGap makes the socket peer an app of Android user u and runs gap once, inside the first caller check. That
// check runs after the request has read the epoch and the marker and before it takes pendingReapMu: the window where
// a session end and a new sign-in can land.
func sweepHoldGap(u int, gap func()) {
	once := false
	sessionPeerUID = func(net.Conn) int {
		if !once {
			once = true
			gap()
		}
		return u*100000 + 10123
	}
}

// sweepHoldReplace ends the session of user 10 and starts one of user 11 in dest, as a sign-out and a sign-in do.
func sweepHoldReplace(t *testing.T, dest, profile string) {
	t.Helper()
	resetOdWindow()
	if err := writeRoamSession(dest, profile, "pw", "11", "", true); err != nil {
		t.Fatal(err)
	}
}

// TestSweepHoldSessionBoundary: a hold never crosses a session boundary that lands during a request (RF-001).
func TestSweepHoldSessionBoundary(t *testing.T) {
	t.Run("set-across-reset", func(t *testing.T) {
		sweepHoldTest(t)
		dest := sweepHoldSession(t, "swh-gap-set")
		sweepHoldGap(10, func() { sweepHoldReplace(t, dest, "swh-gap-set-next") })
		if got := sweepHoldSet(t, dest, "stopped", "7"); got != "ERR\n" {
			t.Errorf("the departed session's SET across a reset = %q, want ERR", got)
		}
		sweepHoldAs(11)
		if got := sweepHoldGet(t, dest); got != "NONE\n" {
			t.Errorf("the new session's GET = %q, want NONE (the departed session's hold leaked)", got)
		}
	})
	t.Run("set-across-reset-same-user", func(t *testing.T) {
		// A new session of the SAME Android user lands in the gap: the marker re-check sees the same uid, so only
		// the epoch refuses the departed session's SET.
		sweepHoldTest(t)
		dest := sweepHoldSession(t, "swh-gap-same")
		sweepHoldGap(10, func() {
			resetOdWindow()
			if err := writeRoamSession(dest, "swh-gap-same-next", "pw", "10", "", true); err != nil {
				t.Fatal(err)
			}
		})
		if got := sweepHoldSet(t, dest, "stopped", "7"); got != "ERR\n" {
			t.Errorf("the departed session's SET across a same-user reset = %q, want ERR", got)
		}
		sweepHoldAs(10)
		if got := sweepHoldGet(t, dest); got != "NONE\n" {
			t.Errorf("the new same-user session's GET = %q, want NONE", got)
		}
	})
	t.Run("set-before-new-marker", func(t *testing.T) {
		// A sign-in resets before it writes its marker: a SET in between reads the new epoch and the old marker.
		sweepHoldTest(t)
		dest := sweepHoldSession(t, "swh-gap-marker")
		resetOdWindow()
		sweepHoldAs(10)
		if got := sweepHoldSet(t, dest, "stopped", "7"); got != "OK\n" {
			t.Fatalf("SET against the old marker = %q, want OK", got)
		}
		if err := writeRoamSession(dest, "swh-gap-marker-next", "pw", "11", "", true); err != nil {
			t.Fatal(err)
		}
		sweepHoldAs(11)
		if got := sweepHoldGet(t, dest); got != "NONE\n" {
			t.Errorf("the new session's GET = %q, want NONE (the old user's hold is not the new session's)", got)
		}
	})
	t.Run("old-set-after-new-set", func(t *testing.T) {
		// RF-001: a sign-in resets, then writes its marker, then its session sets Pause. A SET of the departed
		// session that read the new epoch and the old marker before all that, and finishes after it, must not
		// replace the new session's acknowledged hold.
		sweepHoldTest(t)
		dest := sweepHoldSession(t, "swh-gap-late")
		resetOdWindow()
		sweepHoldGap(10, func() {
			if err := writeRoamSession(dest, "swh-gap-late-next", "pw", "11", "", true); err != nil {
				t.Fatal(err)
			}
			gap := sessionPeerUID
			sweepHoldAs(11)
			if got := sweepHoldSet(t, dest, "paused", "9"); got != "OK\n" {
				t.Errorf("the new session's SET paused 9 = %q, want OK", got)
			}
			sessionPeerUID = gap
		})
		if got := sweepHoldSet(t, dest, "stopped", "7"); got != "ERR\n" {
			t.Errorf("the departed session's late SET = %q, want ERR", got)
		}
		sweepHoldAs(11)
		if got := sweepHoldGet(t, dest); got != "HOLD paused 9\n" {
			t.Errorf("the new session's GET after a late old SET = %q, want HOLD paused 9", got)
		}
	})
	t.Run("get-across-reset", func(t *testing.T) {
		sweepHoldTest(t)
		dest := sweepHoldSession(t, "swh-gap-get")
		sweepHoldAs(10)
		if got := sweepHoldSet(t, dest, "paused", "3"); got != "OK\n" {
			t.Fatalf("SET paused 3 = %q, want OK", got)
		}
		sweepHoldGap(10, func() {
			sweepHoldReplace(t, dest, "swh-gap-get-next")
			gap := sessionPeerUID // the new session keeps its own hold, through the verb
			sweepHoldAs(11)
			if got := sweepHoldSet(t, dest, "stopped", "9"); got != "OK\n" {
				t.Errorf("the new session's SET stopped 9 = %q, want OK", got)
			}
			sessionPeerUID = gap
		})
		if got := sweepHoldGet(t, dest); got != "NONE\n" {
			t.Errorf("the departed session's GET across a reset = %q, want NONE", got)
		}
		sweepHoldAs(11)
		if got := sweepHoldGet(t, dest); got != "HOLD stopped 9\n" {
			t.Errorf("control: the new session's GET = %q, want its own HOLD stopped 9", got)
		}
	})
}
