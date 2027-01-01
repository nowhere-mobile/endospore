package main

import (
	"bufio"
	"go/ast"
	"go/parser"
	"go/token"
	"io"
	"net"
	"os"
	"sort"
	"strconv"
	"strings"
	"testing"
	"time"
)

// NWP-20261226-07: every BUSY the login daemon writes to a caller leaves one login.log line, the verb and a fixed
// reason class, and never a profile name or a uid.

// busyReplyLine is the line answerBusy writes for verb and class.
func busyReplyLine(verb, class string) string {
	return "[logind] " + verb + " answered BUSY: " + class + " (NWP-20261226-07)\n"
}

// busyReplyHeldAt is replyWhileHeld with the caller's dest, so a test can stage a session there first. The caller
// holds sessionMu. A reply that does not come within d fails the test, after the stuck handler is let finish.
func busyReplyHeldAt(t *testing.T, d time.Duration, dest, req string) string {
	t.Helper()
	c := driveLoginAsync(t, dest, req)
	select {
	case got := <-c:
		return got
	case <-time.After(d):
		sessionMu.Unlock()
		late := <-c
		sessionMu.Lock() // the caller's deferred Unlock still has a lock to release
		t.Fatalf("%q: no reply within %v while sessionMu was held (it waited for the lock, then replied %q)", req, d, late)
	}
	return ""
}

// TestBusyReplyTryLockLogged: a verb refused at the dispatcher's #197 TryLock replies exactly BUSY and logs its
// session-lock line once. BACKUP keeps its own pinned line (NWP-20261225-19) and gets no second one. The requests go
// to a dest with no session, so BACKUP takes its bare-BUSY arm; a live roaming session queues the tap instead
// (NWP-20261230-25, TestBackupQueueAtSessionLock*).
func TestBusyReplyTryLockLogged(t *testing.T) {
	const backupLine = "[logind] manual backup refused BUSY: session-lock\n"
	send := func(verb string) (string, string) {
		t.Helper()
		var got string
		logged := captureStderr(t, func() {
			sessionMu.Lock()
			defer sessionMu.Unlock()
			got = replyWhileHeld(t, 5*time.Second, verb+"\n", verb)
		})
		return got, logged
	}
	for _, verb := range []string{"RELAY-STATUS", "SET-PIN", "DELETE"} {
		got, logged := send(verb)
		if got != "BUSY" {
			t.Errorf("%s while sessionMu is held replied %q, want exactly BUSY", verb, got)
			continue
		}
		want := busyReplyLine(verb, busySessionLock)
		if n := strings.Count(logged, want); n != 1 {
			t.Errorf("%s refused at the session lock logged %q %d time(s), want once; stderr was %q", verb, want, n, logged)
		}
		if n := strings.Count(logged, "answered BUSY"); n != 1 {
			t.Errorf("%s refused at the session lock logged %d answered-BUSY lines, want one; stderr was %q", verb, n, logged)
		}
	}
	got, logged := send("BACKUP")
	if got != "BUSY" {
		t.Fatalf("BACKUP while sessionMu is held replied %q, want exactly BUSY", got)
	}
	if n := strings.Count(logged, backupLine); n != 1 {
		t.Errorf("BACKUP refused at the session lock logged %q %d time(s), want once; stderr was %q", backupLine, n, logged)
	}
	if strings.Contains(logged, "answered BUSY") {
		t.Errorf("BACKUP refused at the session lock logged a second line beside its own; stderr was %q", logged)
	}
}

// TestBusyReplyLineIsFixed: the line names neither the session's profile nor its uid, and answerBusy's wire bytes are
// the bare BUSY the sites wrote before.
func TestBusyReplyLineIsFixed(t *testing.T) {
	const profile, uid = "busyreplyzqfixture", "4271"
	dest := t.TempDir()
	if err := markRoamSession(dest, profile, "busyreply-pass-zq", uid, ""); err != nil {
		t.Fatal(err)
	}
	if n, _, u := readRoamSession(dest); n != profile || u != uid {
		t.Fatalf("the staged session reads back as %q/%q, want %q/%q", n, u, profile, uid)
	}
	var got string
	logged := captureStderr(t, func() {
		sessionMu.Lock()
		defer sessionMu.Unlock()
		got = busyReplyHeldAt(t, 5*time.Second, dest, "RELAY-STATUS\n")
	})
	if got != "BUSY" {
		t.Fatalf("RELAY-STATUS while sessionMu is held replied %q, want exactly BUSY", got)
	}
	want := busyReplyLine("RELAY-STATUS", busySessionLock)
	if !strings.Contains(logged, want) {
		t.Fatalf("RELAY-STATUS refused at the session lock did not log %q; stderr was %q", want, logged)
	}
	if strings.Contains(logged, profile) {
		t.Errorf("the BUSY line named the session's profile; stderr was %q", logged)
	}
	if strings.Contains(logged, uid) {
		t.Errorf("the BUSY line named the session's uid; stderr was %q", logged)
	}

	t.Run("wire bytes", func(t *testing.T) {
		a, b := net.Pipe()
		defer b.Close()
		var wire []byte
		done := make(chan struct{})
		go func() {
			wire, _ = io.ReadAll(b)
			close(done)
		}()
		logged := captureStderr(t, func() {
			answerBusy(a, "OTA-APPLY", busyOtaInFlight)
			a.Close()
		})
		<-done
		if string(wire) != "BUSY\n" {
			t.Errorf("answerBusy wrote %q to the caller, want exactly %q", wire, "BUSY\n")
		}
		if want := busyReplyLine("OTA-APPLY", busyOtaInFlight); logged != want {
			t.Errorf("answerBusy logged %q, want exactly %q", logged, want)
		}
	})
}

// busyReplyFiles parses every non-test Go file of the package.
func busyReplyFiles(t *testing.T) (*token.FileSet, map[string]*ast.File) {
	t.Helper()
	fset := token.NewFileSet()
	files := map[string]*ast.File{}
	ents, err := os.ReadDir(".")
	if err != nil {
		t.Fatal(err)
	}
	for _, e := range ents {
		n := e.Name()
		if e.IsDir() || !strings.HasSuffix(n, ".go") || strings.HasSuffix(n, "_test.go") {
			continue
		}
		f, err := parser.ParseFile(fset, n, nil, 0)
		if err != nil {
			t.Fatalf("parse %s: %v", n, err)
		}
		files[n] = f
	}
	return fset, files
}

// busyReplyFmtTo reports whether call is fmt.<fn>(<to>, ...) for an fn that starts with Fprint.
func busyReplyFmtTo(call *ast.CallExpr, to func(ast.Expr) bool) bool {
	sel, ok := call.Fun.(*ast.SelectorExpr)
	if !ok || !strings.HasPrefix(sel.Sel.Name, "Fprint") || len(call.Args) == 0 {
		return false
	}
	if pkg, ok := sel.X.(*ast.Ident); !ok || pkg.Name != "fmt" {
		return false
	}
	return to(call.Args[0])
}

func busyReplyIsConn(e ast.Expr) bool {
	id, ok := e.(*ast.Ident)
	return ok && id.Name == "conn"
}

func busyReplyIsStderr(e ast.Expr) bool {
	sel, ok := e.(*ast.SelectorExpr)
	if !ok || sel.Sel.Name != "Stderr" {
		return false
	}
	pkg, ok := sel.X.(*ast.Ident)
	return ok && pkg.Name == "os"
}

// busyReplyAlwaysLogs reports whether st writes to os.Stderr on EVERY path through it: an unconditional stderr
// write, a block holding one, or an if/else whose every branch logs. A log under an if with no else, a switch case or
// a loop does not count: it does not run on every path, so an unconditional BUSY beside it can still be silent
// (RF-001: BACKUP's conditional line must not cover RELAY-STATUS's bare reply).
func busyReplyAlwaysLogs(st ast.Stmt) bool {
	switch s := st.(type) {
	case *ast.ExprStmt:
		c, ok := s.X.(*ast.CallExpr)
		return ok && busyReplyFmtTo(c, busyReplyIsStderr)
	case *ast.BlockStmt:
		for _, x := range s.List {
			if busyReplyAlwaysLogs(x) {
				return true
			}
		}
	case *ast.IfStmt:
		return s.Else != nil && busyReplyAlwaysLogs(s.Body) && busyReplyAlwaysLogs(s.Else)
	case *ast.LabeledStmt:
		return busyReplyAlwaysLogs(s.Stmt)
	}
	return false
}

// busyReplyScan returns how many statements in files write a reply starting with BUSY straight to a conn, and the
// ones that are silent: outside answerBusy, with no stderr write on the reply's own path within the 8 lines before
// it or the 2 lines after it. The path is the innermost block (or case body) that holds the reply; a statement in
// it counts only when it logs on every path through it (busyReplyAlwaysLogs) and one of its lines is in the window. A log in a sibling branch, another
// case, or under a condition that the reply does not share does not count, even inside the line window.
func busyReplyScan(fset *token.FileSet, files map[string]*ast.File) (int, []string) {
	names := make([]string, 0, len(files))
	for n := range files {
		names = append(names, n)
	}
	sort.Strings(names)
	total := 0
	var silent []string
	for _, fn := range names {
		for _, decl := range files[fn].Decls {
			fd, ok := decl.(*ast.FuncDecl)
			if !ok || fd.Body == nil {
				continue
			}
			var stack []ast.Node
			ast.Inspect(fd.Body, func(n ast.Node) bool {
				if n == nil {
					stack = stack[:len(stack)-1]
					return true
				}
				stack = append(stack, n)
				call, ok := n.(*ast.CallExpr)
				if !ok || !busyReplyFmtTo(call, busyReplyIsConn) || len(call.Args) < 2 {
					return true
				}
				lit, ok := call.Args[1].(*ast.BasicLit)
				if !ok || lit.Kind != token.STRING {
					return true
				}
				s, err := strconv.Unquote(lit.Value)
				if err != nil || !strings.HasPrefix(s, "BUSY") {
					return true
				}
				total++
				if fd.Name.Name == "answerBusy" {
					return true
				}
				// The reply's own branch: the innermost block or case body on the path to it.
				var body []ast.Stmt
				for i := len(stack) - 2; i >= 0 && body == nil; i-- {
					switch b := stack[i].(type) {
					case *ast.BlockStmt:
						body = b.List
					case *ast.CaseClause:
						body = b.Body
					case *ast.CommClause:
						body = b.Body
					}
				}
				line := fset.Position(call.Pos()).Line
				logged := false
				for _, st := range body {
					// The statement must overlap the window: an if/else that logs in both branches (handleBackup's
					// joined/refused pair) counts when any of its lines falls in it.
					from, to := fset.Position(st.Pos()).Line, fset.Position(st.End()).Line
					if to >= line-8 && from <= line+2 && busyReplyAlwaysLogs(st) {
						logged = true
						break
					}
				}
				if !logged {
					silent = append(silent, fset.Position(call.Pos()).String()+" ("+fd.Name.Name+" writes "+strconv.Quote(s)+")")
				}
				return true
			})
		}
	}
	return total, silent
}

// TestBusyReplyEverySiteLogs: every statement that writes a reply starting with BUSY straight to a conn is inside
// answerBusy, or has an os.Stderr write on its own path within the 8 lines before it or the 2 lines after it
// (busyReplyScan). The scan does not see a BUSY returned as a string and written by a caller; those functions are
// classified by TestBusyReplyDecidersClassified (NWP-20261228-10).
func TestBusyReplyEverySiteLogs(t *testing.T) {
	fset, files := busyReplyFiles(t)
	total, silent := busyReplyScan(fset, files)
	if total < 10 {
		t.Fatalf("the scan found %d BUSY writes to a conn, want at least 10: the scan is not matching the replies", total)
	}
	for _, s := range silent {
		t.Errorf("a silent BUSY: %s has no os.Stderr line on its own path within 8 lines before or 2 after; use answerBusy or log beside it", s)
	}
}

// TestBusyReplyScanNeedsTheLogOnThePath (RF-001): the scan's own regression check, on fixed sources. A log under a
// condition the reply does not share (the TryLock arm as it stood on main 96fed34d2: BACKUP's line, then a bare BUSY
// for every verb), a log in a sibling branch and a log under a switch case are all silent. An unconditional log, a
// log after the reply, and an if/else that logs in both branches (handleBackup's shape) are not.
func TestBusyReplyScanNeedsTheLogOnThePath(t *testing.T) {
	const head = "package main\n\nimport (\n\t\"fmt\"\n\t\"net\"\n\t\"os\"\n)\n\n"
	cases := []struct {
		name, src string
		silent    bool
	}{
		{"the old TryLock arm: a conditional log, then an unconditional BUSY", `func f(conn net.Conn, name string, held bool) {
	if held {
		if name == "BACKUP" {
			fmt.Fprint(os.Stderr, "x\n")
		}
		fmt.Fprint(conn, "BUSY\n")
		return
	}
}`, true},
		{"a log in the sibling branch", `func f(conn net.Conn, held bool) {
	if held {
		fmt.Fprint(os.Stderr, "x\n")
	} else {
		fmt.Fprint(conn, "BUSY\n")
	}
}`, true},
		{"a log under a switch case", `func f(conn net.Conn, n int) {
	switch n {
	case 1:
		fmt.Fprint(os.Stderr, "x\n")
	}
	fmt.Fprint(conn, "BUSY\n")
}`, true},
		{"a log in a loop body", `func f(conn net.Conn, xs []int) {
	for range xs {
		fmt.Fprint(os.Stderr, "x\n")
	}
	fmt.Fprint(conn, "BUSY\n")
}`, true},
		{"an if/else that logs in one branch only", `func f(conn net.Conn, a bool) {
	if a {
		fmt.Fprint(os.Stderr, "x\n")
	} else {
		_ = a
	}
	fmt.Fprint(conn, "BUSY\n")
}`, true},
		{"a log outside the line window", `func f(conn net.Conn) {
	fmt.Fprint(os.Stderr, "x\n")
	_ = 1
	_ = 2
	_ = 3
	_ = 4
	_ = 5
	_ = 6
	_ = 7
	_ = 8
	fmt.Fprint(conn, "BUSY\n")
}`, true},
		{"an unconditional log before the reply", `func f(conn net.Conn) {
	fmt.Fprint(os.Stderr, "x\n")
	fmt.Fprint(conn, "BUSY\n")
}`, false},
		{"an unconditional log just after the reply", `func f(conn net.Conn) {
	fmt.Fprint(conn, "BUSY COLDLOCK\n")
	fmt.Fprint(os.Stderr, "x\n")
}`, false},
		{"an if/else that logs in both branches", `func f(conn net.Conn, a bool) {
	if a {
		fmt.Fprint(os.Stderr, "x\n")
	} else {
		fmt.Fprint(os.Stderr, "y\n")
	}
	fmt.Fprint(conn, "BUSY\n")
}`, false},
	}
	for _, c := range cases {
		fset := token.NewFileSet()
		f, err := parser.ParseFile(fset, "fixture.go", head+c.src+"\n", 0)
		if err != nil {
			t.Fatalf("%s: parse: %v", c.name, err)
		}
		total, silent := busyReplyScan(fset, map[string]*ast.File{"fixture.go": f})
		if total != 1 {
			t.Errorf("%s: the scan found %d BUSY writes, want 1", c.name, total)
			continue
		}
		if got := len(silent) == 1; got != c.silent {
			t.Errorf("%s: the scan called the reply silent=%v, want %v", c.name, got, c.silent)
		}
	}
}

// TestBusyReplyClassesClosed: answerBusy's class is closed by this test, not by the type system (the parameter is a
// plain string). The seven constants hold their exact values, every answerBusy call passes one of them by name, and
// every verb is a string literal or the dispatcher's fixed-list name.
func TestBusyReplyClassesClosed(t *testing.T) {
	want := map[string]string{
		"busySessionLock":    "session-lock",
		"busyDeleteInFlight": "delete-in-flight",
		"busyOtaInFlight":    "ota-in-flight",
		"busyRestartPending": "restart-pending",
		"busyWalletBusy":     "wallet-busy",
		"busySealInFlight":   "seal-in-flight",
		"busyTeardownQueued": "teardown-queued",
	}
	fset, files := busyReplyFiles(t)
	got := map[string]string{}
	helper := false
	calls := 0
	for fn, f := range files {
		for _, decl := range f.Decls {
			if fd, ok := decl.(*ast.FuncDecl); ok && fd.Name.Name == "answerBusy" && fn == "busy_reply.go" {
				helper = true
			}
			gd, ok := decl.(*ast.GenDecl)
			if !ok || gd.Tok != token.CONST {
				continue
			}
			for _, sp := range gd.Specs {
				vs := sp.(*ast.ValueSpec)
				for i, id := range vs.Names {
					if !strings.HasPrefix(id.Name, "busy") || i >= len(vs.Values) {
						continue
					}
					if _, named := want[id.Name]; !named && fn != "busy_reply.go" {
						continue
					}
					lit, ok := vs.Values[i].(*ast.BasicLit)
					if !ok {
						t.Errorf("%s: %s is not a string literal", fset.Position(id.Pos()), id.Name)
						continue
					}
					v, _ := strconv.Unquote(lit.Value)
					got[id.Name] = v
				}
			}
		}
		ast.Inspect(f, func(n ast.Node) bool {
			call, ok := n.(*ast.CallExpr)
			if !ok {
				return true
			}
			if id, ok := call.Fun.(*ast.Ident); !ok || id.Name != "answerBusy" {
				return true
			}
			calls++
			at := fset.Position(call.Pos())
			if len(call.Args) != 3 {
				t.Errorf("%s: answerBusy called with %d arguments", at, len(call.Args))
				return true
			}
			if id, ok := call.Args[2].(*ast.Ident); !ok || want[id.Name] == "" {
				t.Errorf("%s: answerBusy's class is not one of the seven busy* constants", at)
			}
			switch v := call.Args[1].(type) {
			case *ast.BasicLit:
			case *ast.Ident:
				if v.Name != "name" || fn != "main.go" {
					t.Errorf("%s: answerBusy's verb %s is neither a literal nor the dispatcher's matched name", at, v.Name)
				}
			default:
				t.Errorf("%s: answerBusy's verb is neither a literal nor the dispatcher's matched name", at)
			}
			return true
		})
	}
	if !helper {
		t.Fatal("busy_reply.go declares no answerBusy")
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("const %s = %q, want %q", k, got[k], v)
		}
	}
	for k := range got {
		if _, ok := want[k]; !ok {
			t.Errorf("busy_reply.go declares an unlisted class constant %s", k)
		}
	}
	if calls < 6 {
		t.Errorf("found %d answerBusy calls, want at least 6 (the TryLock arm, DELETE, OTA-APPLY, PROMOTE, LOGOUT, the wallet)", calls)
	}
}

// NWP-20261228-10: a BUSY decided as a returned string and written by a caller.

// busyDeciders is every non-test function that returns a BUSY literal, and how its BUSY is logged. It is closed:
// TestBusyReplyDecidersClassified fails a function that is not listed, and a listed one that no longer returns BUSY.
var busyDeciders = map[string]string{
	"claimLeftover":     "handleClaimLeftover answers through answerBusy (seal-in-flight)",
	"exportSealState":   "handleGetExportManifest answers through answerBusy (seal-in-flight)",
	"rerunReap":         "handleRerunReap answers through answerBusy (teardown-queued)",
	"startQueuedBackup": "never written to a caller: runQueuedSave asks again",
}

// busyDeciderHandlers is the handler that writes a decider's BUSY to the caller, with its answerBusy verb and class.
var busyDeciderHandlers = map[string]struct{ handler, verb, class string }{
	"claimLeftover":   {"handleClaimLeftover", "CLAIM-LEFTOVER", "busySealInFlight"},
	"exportSealState": {"handleGetExportManifest", "GET-EXPORT-MANIFEST", "busySealInFlight"},
	"rerunReap":       {"handleRerunReap", "RERUN-REAP", "busyTeardownQueued"},
}

// busyReplyBusyLit reports whether e is a string literal that starts with BUSY, or a + chain whose leftmost operand is
// one ("BUSY " + why).
func busyReplyBusyLit(e ast.Expr) bool {
	for {
		switch v := e.(type) {
		case *ast.BinaryExpr:
			if v.Op != token.ADD {
				return false
			}
			e = v.X
		case *ast.ParenExpr:
			e = v.X
		case *ast.BasicLit:
			s, err := strconv.Unquote(v.Value)
			return v.Kind == token.STRING && err == nil && strings.HasPrefix(s, "BUSY")
		default:
			return false
		}
	}
}

// busyReplyFuncs maps every non-test FuncDecl with a body by name. Methods are keyed Recv.Name.
func busyReplyFuncs(files map[string]*ast.File) map[string]*ast.FuncDecl {
	out := map[string]*ast.FuncDecl{}
	for _, f := range files {
		for _, decl := range f.Decls {
			fd, ok := decl.(*ast.FuncDecl)
			if !ok || fd.Body == nil {
				continue
			}
			key := fd.Name.Name
			if fd.Recv != nil && len(fd.Recv.List) == 1 {
				t := fd.Recv.List[0].Type
				if st, ok := t.(*ast.StarExpr); ok {
					t = st.X
				}
				if id, ok := t.(*ast.Ident); ok {
					key = id.Name + "." + key
				}
			}
			out[key] = fd
		}
	}
	return out
}

// TestBusyReplyDecidersClassified: every non-test function whose body returns a BUSY literal is in busyDeciders. For
// a decider a handler writes, that handler calls it, answers through answerBusy with its fixed verb and class, and
// writes no literal BUSY to conn itself. startQueuedBackup's only reference is the queuedSaveStart hook, so no handler
// writes its result.
func TestBusyReplyDecidersClassified(t *testing.T) {
	fset, files := busyReplyFiles(t)
	funcs := busyReplyFuncs(files)
	found := map[string]bool{}
	for name, fd := range funcs {
		ast.Inspect(fd.Body, func(n ast.Node) bool {
			if r, ok := n.(*ast.ReturnStmt); ok {
				for _, e := range r.Results {
					if busyReplyBusyLit(e) {
						found[name] = true
						if _, listed := busyDeciders[name]; !listed {
							t.Errorf("%s: %s returns a BUSY literal and is not in busyDeciders; say how its BUSY is logged (answerBusy in the handler that writes it)", fset.Position(r.Pos()), name)
						}
					}
				}
			}
			return true
		})
	}
	if len(found) < 3 {
		t.Errorf("the scan found %d functions that return a BUSY literal, want at least 3: the scan is not matching them", len(found))
	}
	for name := range busyDeciders {
		if !found[name] {
			t.Errorf("busyDeciders lists %s, which returns no BUSY literal: a stale row", name)
		}
	}
	for decider := range busyDeciders {
		if decider == "startQueuedBackup" {
			continue
		}
		h, ok := busyDeciderHandlers[decider]
		if !ok {
			t.Errorf("busyDeciders lists %s with no handler pin", decider)
			continue
		}
		fd := funcs[h.handler]
		if fd == nil {
			t.Errorf("%s's handler %s is not declared", decider, h.handler)
			continue
		}
		calls, answered := false, false
		ast.Inspect(fd.Body, func(n ast.Node) bool {
			call, ok := n.(*ast.CallExpr)
			if !ok {
				return true
			}
			if id, ok := call.Fun.(*ast.Ident); ok {
				switch {
				case id.Name == decider:
					calls = true
				case id.Name == "answerBusy" && len(call.Args) == 3:
					lit, lok := call.Args[1].(*ast.BasicLit)
					cls, cok := call.Args[2].(*ast.Ident)
					if lok && cok && lit.Value == strconv.Quote(h.verb) && cls.Name == h.class {
						answered = true
					}
				}
			}
			if busyReplyFmtTo(call, busyReplyIsConn) {
				for _, a := range call.Args[1:] {
					if busyReplyBusyLit(a) {
						t.Errorf("%s: %s writes a literal BUSY to conn; answer through answerBusy", fset.Position(call.Pos()), h.handler)
					}
				}
			}
			return true
		})
		if !calls {
			t.Errorf("%s does not call %s", h.handler, decider)
		}
		if !answered {
			t.Errorf("%s holds no answerBusy(conn, %q, %s): %s's BUSY is written with no answered-BUSY line", h.handler, h.verb, h.class, decider)
		}
	}
	// startQueuedBackup: the queuedSaveStart assignment is its one reference, outside its own declaration.
	refs, hook := 0, false
	for _, f := range files {
		ast.Inspect(f, func(n ast.Node) bool {
			if fd, ok := n.(*ast.FuncDecl); ok && fd.Recv == nil && fd.Name.Name == "startQueuedBackup" {
				return false // its own declaration, body included
			}
			if as, ok := n.(*ast.AssignStmt); ok && len(as.Lhs) == 1 && len(as.Rhs) == 1 {
				l, lok := as.Lhs[0].(*ast.Ident)
				r, rok := as.Rhs[0].(*ast.Ident)
				if lok && rok && l.Name == "queuedSaveStart" && r.Name == "startQueuedBackup" {
					hook = true
				}
			}
			if id, ok := n.(*ast.Ident); ok && id.Name == "startQueuedBackup" {
				refs++
			}
			return true
		})
	}
	if !hook || refs != 1 {
		t.Errorf("startQueuedBackup has %d non-test reference(s) (the queuedSaveStart hook found: %v), want only the hook: a handler that writes its BUSY needs answerBusy", refs, hook)
	}
}

// busyReplyWire runs h on one end of a pipe and returns the bytes it wrote and what it logged.
func busyReplyWire(t *testing.T, h func(net.Conn)) (wire, logged string) {
	t.Helper()
	cli, srv := net.Pipe()
	defer cli.Close()
	got := make(chan []byte, 1)
	go func() {
		b, _ := io.ReadAll(cli)
		got <- b
	}()
	logged = captureStderr(t, func() {
		h(srv)
		srv.Close()
	})
	return string(<-got), logged
}

// TestBusyReplyExportManifestSealInFlight: GET-EXPORT-MANIFEST while a seal is in flight answers a bare BUSY and logs
// the seal-in-flight line, nothing else. A failed seal's refusal is written as before, with no answered-BUSY line.
func TestBusyReplyExportManifestSealInFlight(t *testing.T) {
	dest := t.TempDir()
	if err := markRoamSession(dest, "busyreplyexportzq", "busyreply-export-pass", "4273", ""); err != nil {
		t.Fatal(err)
	}
	pendingReapMu.Lock()
	oldI, oldK, oldF, oldW := sealInFlight, sealRunKind, sealFail, sealFailWhy
	sealInFlight, sealRunKind, sealFail, sealFailWhy = true, "", false, ""
	pendingReapMu.Unlock()
	t.Cleanup(func() {
		pendingReapMu.Lock()
		sealInFlight, sealRunKind, sealFail, sealFailWhy = oldI, oldK, oldF, oldW
		pendingReapMu.Unlock()
	})
	wire, logged := busyReplyWire(t, func(c net.Conn) { handleGetExportManifest(c, dest) })
	if wire != "BUSY\n" {
		t.Errorf("GET-EXPORT-MANIFEST with a seal in flight wrote %q, want exactly %q", wire, "BUSY\n")
	}
	if want := busyReplyLine("GET-EXPORT-MANIFEST", busySealInFlight); logged != want {
		t.Errorf("GET-EXPORT-MANIFEST with a seal in flight logged %q, want exactly %q", logged, want)
	}

	pendingReapMu.Lock()
	sealInFlight, sealFail = false, true
	pendingReapMu.Unlock()
	wire, logged = busyReplyWire(t, func(c net.Conn) { handleGetExportManifest(c, dest) })
	if wire != "ERR-SEAL-FAILED\n" {
		t.Errorf("GET-EXPORT-MANIFEST after a failed seal wrote %q, want exactly %q", wire, "ERR-SEAL-FAILED\n")
	}
	if strings.Contains(logged, "answered BUSY") {
		t.Errorf("GET-EXPORT-MANIFEST after a failed seal logged an answered-BUSY line; stderr was %q", logged)
	}
}

// TestBusyReplyRerunReapTeardownQueued: RERUN-REAP while another uid's REAP is queued answers a bare BUSY, keeps its
// rerun-reap line, and logs the teardown-queued line, which names no uid.
func TestBusyReplyRerunReapTeardownQueued(t *testing.T) {
	const uid, other = "4274", "4279"
	rrReset(t)
	rrUsers(t, uid)
	rrQueue(t, "", other, "")
	dest := t.TempDir()
	wire, logged := busyReplyWire(t, func(c net.Conn) {
		handleRerunReap(c, bufio.NewReader(strings.NewReader(uid+"\n")), dest)
	})
	if wire != "BUSY\n" {
		t.Errorf("RERUN-REAP %s with REAP %s queued wrote %q, want exactly %q", uid, other, wire, "BUSY\n")
	}
	if want := "[logind] rerun-reap uid=" + uid + ": BUSY (h45 #2, h53 #4)\n"; strings.Count(logged, want) != 1 {
		t.Errorf("RERUN-REAP did not log its rerun-reap line %q once; stderr was %q", want, logged)
	}
	want := busyReplyLine("RERUN-REAP", busyTeardownQueued)
	if strings.Count(logged, want) != 1 {
		t.Errorf("RERUN-REAP did not log %q once; stderr was %q", want, logged)
	}
	for _, l := range strings.SplitAfter(logged, "\n") {
		if strings.Contains(l, "answered BUSY") && (strings.Contains(l, uid) || strings.Contains(l, other)) {
			t.Errorf("the answered-BUSY line names a uid: %q", l)
		}
	}
	if n := strings.Count(logged, "answered BUSY"); n != 1 {
		t.Errorf("RERUN-REAP logged %d answered-BUSY lines, want one; stderr was %q", n, logged)
	}
}
