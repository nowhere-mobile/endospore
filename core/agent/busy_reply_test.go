package main

import (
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
// session-lock line once. BACKUP keeps its own pinned line (NWP-20261225-19) and gets no second one.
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
// (busyReplyScan). The scan does not see a BUSY returned as a string and written by a caller (exportSealState,
// rerunReap's queue check, startQueuedBackup).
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
// plain string). The five constants hold their exact values, every answerBusy call passes one of them by name, and
// every verb is a string literal or the dispatcher's fixed-list name.
func TestBusyReplyClassesClosed(t *testing.T) {
	want := map[string]string{
		"busySessionLock":    "session-lock",
		"busyDeleteInFlight": "delete-in-flight",
		"busyOtaInFlight":    "ota-in-flight",
		"busyRestartPending": "restart-pending",
		"busyWalletBusy":     "wallet-busy",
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
				t.Errorf("%s: answerBusy's class is not one of the five busy* constants", at)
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
			t.Errorf("busy_reply.go declares a sixth class constant %s", k)
		}
	}
	if calls < 6 {
		t.Errorf("found %d answerBusy calls, want at least 6 (the TryLock arm, DELETE, OTA-APPLY, PROMOTE, LOGOUT, the wallet)", calls)
	}
}
