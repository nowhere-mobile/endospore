package main

import (
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"strings"
	"testing"
	"time"
)

// NWP-20261227-22: the `[matapp] stage cost:` and `[matapp] install stage:` lines (matapp_cost.go) and their wiring
// in app_code.go. test-walk-cost.sh runs these plain and with --mutate.

// mcSnap points the stubs at the given readings and takes one walkCostNow snapshot: user and sys are the agent CPU,
// cpuSome/cpuFull/memSome/ioSome the PSI totals in microseconds. Each file also carries a distinct full line, so a
// line that read full instead of some would differ.
func mcSnap(t *testing.T, user, sys time.Duration, cpuSome, cpuFull, memSome, ioSome int64) walkCostSnap {
	t.Helper()
	wcStubRusage(t, user, sys, true)
	wcPSI(t, t.TempDir(), map[string]string{
		"cpu":    wcPSIFile(cpuSome, cpuFull),
		"memory": wcPSIFile(memSome, memSome*7+1),
		"io":     wcPSIFile(ioSome, ioSome*5+3),
	})
	return walkCostNow()
}

// mcReset empties the install map for the test and puts the old map back when it ends.
func mcReset(t *testing.T) {
	t.Helper()
	matappInstall.Lock()
	old, oldSeq := matappInstall.m, matappInstall.seq
	matappInstall.m, matappInstall.seq = map[string]matappInstallEntry{}, 0
	matappInstall.Unlock()
	t.Cleanup(func() {
		matappInstall.Lock()
		matappInstall.m, matappInstall.seq = old, oldSeq
		matappInstall.Unlock()
	})
}

func TestMatappCost_Line(t *testing.T) {
	t0 := mcSnap(t, 100*time.Millisecond, 50*time.Millisecond, 1_000_000, 2_000_000, 0, 0)
	t1 := mcSnap(t, 400*time.Millisecond, 120*time.Millisecond, 1_250_000, 2_900_000, 0, 0)
	t2 := mcSnap(t, 401*time.Millisecond, 121*time.Millisecond, 1_330_000, 3_500_000, 0, 0)
	got := matappStageLine(t0, t1, t2, 4200*time.Millisecond, 1500*time.Millisecond)
	want := "[matapp] stage cost: fetch 4.2s agent cpu 370ms stall cpu 250ms; place 1.5s stall cpu 80ms (NWP-20261227-22)"
	if got != want {
		t.Fatalf("stage line\n got %q\nwant %q", got, want)
	}
}

func TestMatappCost_Unknown(t *testing.T) {
	t0 := mcSnap(t, 100*time.Millisecond, 50*time.Millisecond, 1_000_000, 2_000_000, 0, 0)
	wcStubRusage(t, 0, 0, false)
	wcPSI(t, t.TempDir(), map[string]string{}) // no PSI files: every stall is unknown
	t1 := walkCostNow()
	t2 := walkCostNow()
	got := matappStageLine(t0, t1, t2, time.Second, 2*time.Second)
	want := "[matapp] stage cost: fetch 1s agent cpu n/a stall cpu n/a; place 2s stall cpu n/a (NWP-20261227-22)"
	if got != want {
		t.Fatalf("stage line with unknowns\n got %q\nwant %q", got, want)
	}
	if strings.Contains(got, " 0s") {
		t.Fatalf("an unknown printed as 0s: %q", got)
	}
}

func TestMatappCost_InstallOnce(t *testing.T) {
	mcReset(t)
	at := time.Date(2026, 12, 8, 10, 0, 0, 0, time.UTC)
	matappInstallMark("pkg.once", mcSnap(t, 0, 0, 1_000_000, 9_000_000, 500_000, 2_000_000), at)
	s := mcSnap(t, 0, 0, 1_600_000, 9_900_000, 520_000, 2_750_000)
	l, ok := matappInstallTake("pkg.once", s, at.Add(95*time.Second))
	want := "[matapp] install stage: 1m35s stall cpu 600ms memory 20ms io 750ms (install and dexopt, system-wide) (NWP-20261227-22)"
	if !ok || l != want {
		t.Fatalf("take = %q, %v\nwant %q, true", l, ok, want)
	}
	if l, ok := matappInstallTake("pkg.once", s, at.Add(96*time.Second)); ok {
		t.Fatalf("a second take returned a line: %q", l)
	}
}

func TestMatappCost_Expiry(t *testing.T) {
	mcReset(t)
	at := time.Date(2026, 12, 8, 10, 0, 0, 0, time.UTC)
	s := mcSnap(t, 0, 0, 1, 1, 1, 1)
	if l, ok := matappInstallTake("pkg.never", s, at); ok {
		t.Fatalf("take of an unmarked package returned %q", l)
	}
	matappInstallMark("pkg.late", s, at)
	if l, ok := matappInstallTake("pkg.late", s, at.Add(31*time.Minute)); ok {
		t.Fatalf("take 31 minutes after the mark returned %q", l)
	}
	matappInstallMark("pkg.edge", s, at)
	if _, ok := matappInstallTake("pkg.edge", s, at.Add(30*time.Minute)); !ok {
		t.Fatal("take exactly 30 minutes after the mark returned false")
	}
}

func TestMatappCost_Cap(t *testing.T) {
	mcReset(t)
	at := time.Date(2026, 12, 8, 10, 0, 0, 0, time.UTC)
	s := mcSnap(t, 0, 0, 1, 1, 1, 1)
	for i := 0; i < 65; i++ {
		matappInstallMark("pkg.cap"+string(rune('A'+i)), s, at.Add(time.Duration(i)*time.Second))
	}
	matappInstall.Lock()
	n := len(matappInstall.m)
	matappInstall.Unlock()
	if n != 64 {
		t.Fatalf("%d entries after 65 marks, want 64", n)
	}
	end := at.Add(time.Minute)
	if _, ok := matappInstallTake("pkg.capA", s, end); ok {
		t.Fatal("the oldest mark survived the 65th")
	}
	for _, i := range []int{1, 64} {
		if _, ok := matappInstallTake("pkg.cap"+string(rune('A'+i)), s, end); !ok {
			t.Fatalf("mark %d was dropped", i)
		}
	}
}

func TestMatappCost_NoPackageName(t *testing.T) {
	mcReset(t)
	const pkg = "com.example.heatprobezq"
	at := time.Date(2026, 12, 8, 10, 0, 0, 0, time.UTC)
	s := mcSnap(t, time.Second, time.Second, 1, 1, 1, 1)
	stage := matappStageLine(s, s, s, time.Second, time.Second)
	matappInstallMark(pkg, s, at)
	l, ok := matappInstallTake(pkg, s, at.Add(time.Second))
	if !ok {
		t.Fatal("take returned false")
	}
	for _, line := range []string{stage, l} {
		if strings.Contains(line, "heatprobezq") {
			t.Fatalf("a line prints the package name: %q", line)
		}
	}
}

// mcSource reads app_code.go, or the file MATAPP_COST_SRC_APP_CODE names (test-walk-cost.sh's mutant copy: an
// overlay changes what compiles, not what os.ReadFile reads).
func mcSource(t *testing.T) (*token.FileSet, *ast.File) {
	t.Helper()
	p := os.Getenv("MATAPP_COST_SRC_APP_CODE")
	if p == "" {
		p = "app_code.go"
	}
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	fs := token.NewFileSet()
	f, err := parser.ParseFile(fs, p, b, 0) // no comments: a comment cannot satisfy the scan
	if err != nil {
		t.Fatal(err)
	}
	return fs, f
}

func mcFunc(t *testing.T, f *ast.File, name string) *ast.FuncDecl {
	t.Helper()
	for _, d := range f.Decls {
		if fd, ok := d.(*ast.FuncDecl); ok && fd.Name.Name == name && fd.Recv == nil {
			return fd
		}
	}
	t.Fatalf("%s not found", name)
	return nil
}

// mcCallName is the called function's name: f(...) -> f, x.f(...) -> f.
func mcCallName(c *ast.CallExpr) string {
	switch fn := c.Fun.(type) {
	case *ast.Ident:
		return fn.Name
	case *ast.SelectorExpr:
		return fn.Sel.Name
	}
	return ""
}

// mcCalls lists the positions of the calls named name under n, in source order.
func mcCalls(n ast.Node, name string) []token.Pos {
	var ps []token.Pos
	ast.Inspect(n, func(x ast.Node) bool {
		if c, ok := x.(*ast.CallExpr); ok && mcCallName(c) == name {
			ps = append(ps, c.Pos())
		}
		return true
	})
	return ps
}

func TestMatappCost_Wiring(t *testing.T) {
	_, f := mcSource(t)
	h := mcFunc(t, f, "handleMaterializeApp")
	one := func(name string) token.Pos {
		ps := mcCalls(h.Body, name)
		if len(ps) != 1 {
			t.Fatalf("handleMaterializeApp calls %s %d time(s), want 1", name, len(ps))
		}
		return ps[0]
	}
	set, pre, wk, line := one("materializeAppSet"), one("prefetchOdData"), one("materializeWorker"), one("matappStageLine")
	mark := one("matappInstallMark")
	now := mcCalls(h.Body, "walkCostNow")
	if len(now) != 4 {
		t.Fatalf("handleMaterializeApp calls walkCostNow %d time(s), want 4 (t0, t1, t2 and the install mark)", len(now))
	}
	if !(now[0] < set && pre < now[1] && now[1] < wk && wk < now[2] && now[2] < line) {
		t.Fatal("handleMaterializeApp: want t0 before materializeAppSet, t1 after prefetchOdData and before materializeWorker, t2 after it, then the stage line")
	}
	// The mark is in the OK arm of the outcome switch, and that switch follows the reply write.
	var write token.Pos
	var okArm *ast.CaseClause
	ast.Inspect(h.Body, func(x ast.Node) bool {
		switch n := x.(type) {
		case *ast.AssignStmt:
			if len(n.Lhs) == 2 && len(n.Rhs) == 1 {
				if id, ok := n.Lhs[1].(*ast.Ident); ok && id.Name == "werr" {
					write = n.Pos()
				}
			}
		case *ast.CaseClause:
			for _, e := range n.List {
				if c, ok := e.(*ast.CallExpr); ok && mcCallName(c) == "HasPrefix" {
					okArm = n
				}
			}
		}
		return true
	})
	if write == token.NoPos || okArm == nil {
		t.Fatal("handleMaterializeApp: the reply write or the OK arm of the outcome switch is gone")
	}
	if !(okArm.Pos() <= mark && mark < okArm.End()) || mark < write {
		t.Fatal("handleMaterializeApp: matappInstallMark must be in the OK arm, after the reply write")
	}
	// restoreOdOne's first statement takes the mark and prints its line.
	r := mcFunc(t, f, "restoreOdOne")
	if len(r.Body.List) == 0 {
		t.Fatal("restoreOdOne is empty")
	}
	first, ok := r.Body.List[0].(*ast.IfStmt)
	if !ok || first.Init == nil || len(mcCalls(first.Init, "matappInstallTake")) != 1 || len(mcCalls(first.Body, "Fprintln")) != 1 {
		t.Fatal("restoreOdOne: the first statement must be `if l, ok := matappInstallTake(...); ok { fmt.Fprintln(os.Stderr, l) }`")
	}
	if n := len(mcCalls(r.Body, "matappInstallTake")); n != 1 {
		t.Fatalf("restoreOdOne calls matappInstallTake %d time(s), want 1", n)
	}
}
