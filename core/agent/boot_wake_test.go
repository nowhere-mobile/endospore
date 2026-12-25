package main

// NWP-20261114-05: the daemon's calls of roamd's bootwake op (boot_wake.go). No test here reaches a real worker: each
// one replaces bootWakeOp and seedHomeOp, and restores them and clears bootWakeGate in t.Cleanup, so no later test
// that drives handleRestoreOdData finds the gate armed.

import (
	"bufio"
	"io"
	"net"
	"os"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"
)

type bootWakeCall struct{ op, dest, uid, pkg string }

// bootWakeFakes replaces the three worker hooks (NWP-20270105-03: recBaseOp too, recorded as {"recbase", dest, uid,
// ""}, answering OK) with recorders and sets grantTailDelay to 0. It returns a reader of the calls made so far.
func bootWakeFakes(t *testing.T) func() []bootWakeCall {
	t.Helper()
	var mu sync.Mutex
	var calls []bootWakeCall
	oldBoot, oldSeed, oldRec, oldDelay := bootWakeOp, seedHomeOp, recBaseOp, grantTailDelay
	bootWakeGate.clear()
	t.Cleanup(func() {
		bootWakeOp, seedHomeOp, recBaseOp, grantTailDelay = oldBoot, oldSeed, oldRec, oldDelay
		bootWakeGate.clear()
	})
	bootWakeOp = func(dest, uid, pkg string) string {
		mu.Lock()
		defer mu.Unlock()
		calls = append(calls, bootWakeCall{"bootwake", dest, uid, pkg})
		return "BOOTWAKE 2 3\n"
	}
	seedHomeOp = func(dest, uid string) string {
		mu.Lock()
		defer mu.Unlock()
		calls = append(calls, bootWakeCall{"seed-home", dest, uid, ""})
		return "OK\n"
	}
	recBaseOp = func(dest, name, pass, uid, se string) string {
		mu.Lock()
		defer mu.Unlock()
		calls = append(calls, bootWakeCall{"recbase", dest, uid, ""})
		return "OK\n"
	}
	grantTailDelay = 0
	convergeSettleFakes(t) // NWP-20261230-02: no wake here reaches a real convsettle op
	return func() []bootWakeCall {
		mu.Lock()
		defer mu.Unlock()
		return append([]bootWakeCall(nil), calls...)
	}
}

func TestGrantTail_SeedHomeThenBootWake(t *testing.T) {
	got := bootWakeFakes(t)
	grantTail("D", "10")
	want := []bootWakeCall{{"seed-home", "D", "10", ""}, {"bootwake", "D", "10", ""}}
	if c := got(); !reflect.DeepEqual(c, want) {
		t.Fatalf("grantTail made %v, want seed-home then bootwake for every package, once each: %v", c, want)
	}
}

// NWP-20270105-03: the recbase op after the bootwake, with the signed-in session's name, pass and SE secret.
func TestGrantTail_RecBaseAfterBootWake(t *testing.T) {
	got := bootWakeFakes(t)
	dest := settleSession(t, "recbase-tail", "10")
	var args []settleCall
	fake := recBaseOp
	recBaseOp = func(dest, name, pass, uid, se string) string {
		args = append(args, settleCall{dest, name, pass, uid, se})
		return fake(dest, name, pass, uid, se)
	}
	out := captureStderr(t, func() {
		grantTail(dest, "10")
		convergeSettleIdle(t)
	})
	want := []bootWakeCall{{"seed-home", dest, "10", ""}, {"bootwake", dest, "10", ""}, {"recbase", dest, "10", ""}}
	if c := got(); !reflect.DeepEqual(c, want) {
		t.Fatalf("grantTail made %v, want seed-home, bootwake, then recbase: %v", c, want)
	}
	wantArgs := []settleCall{{dest, "recbase-tail", "pw-recbase-tail", "10", "se-recbase-tail"}}
	if !reflect.DeepEqual(args, wantArgs) {
		t.Errorf("recbase ran with %v, want the session's name, pass and SE secret: %v", args, wantArgs)
	}
	if !strings.Contains(out, "[logind] recbase user 10 -> OK (NWP-20270105-03)") {
		t.Errorf("the log %q lacks `[logind] recbase user 10 -> OK`", out)
	}
	if strings.Contains(out, "recbase-tail") {
		t.Errorf("the log %q names the profile", out)
	}
}

// NWP-20270105-03: no recbase op while another user, or nobody, is signed in; the fixed line instead.
func TestGrantTail_RecBaseOnlyForTheSignedInUser(t *testing.T) {
	got := bootWakeFakes(t)
	other := settleSession(t, "recbase-other", "11")
	none := t.TempDir()
	out := captureStderr(t, func() {
		grantTail(other, "10")
		convergeSettleIdle(t)
		grantTail(none, "10")
		convergeSettleIdle(t)
	})
	for _, c := range got() {
		if c.op == "recbase" {
			t.Fatalf("a grant tail of user 10 ran the recbase op while user 11 (or nobody) is signed in: %v", got())
		}
	}
	if n := strings.Count(out, "[logind] recbase: the signed-in session is not user 10 -- not run (NWP-20270105-03)"); n != 2 {
		t.Errorf("want the fixed not-run line twice, got %d in %q", n, out)
	}
	if strings.Contains(out, "recbase-other") {
		t.Errorf("the log %q names the profile", out)
	}
}

func TestBootWakeGate_ArmedOnlyAfterGrantUntilTheNextLogin(t *testing.T) {
	bootWakeFakes(t)
	if bootWakeGate.armed("10") {
		t.Fatal("a fresh gate is armed")
	}
	bootWakeGate.arm("10")
	if !bootWakeGate.armed("10") {
		t.Error("the gate is not armed for the uid GRANT-PERMS armed it for")
	}
	if bootWakeGate.armed("11") {
		t.Error("the gate is armed for a different uid")
	}
	if bootWakeGate.armed("") {
		t.Error("the gate is armed for an empty uid")
	}
	bootWakeGate.clear()
	if bootWakeGate.armed("10") {
		t.Error("the gate stays armed after ROAM-IN cleared it")
	}
	bootWakeGate.arm("11")
	if bootWakeGate.armed("10") {
		t.Error("the gate is armed for the previous login's uid after a new login armed it for another")
	}
}

func TestRestoreOdData_BootWakeOnlyForARestoredPackageAfterGrant(t *testing.T) {
	bootWakeFakes(t)
	if bootWakeAfterRestore("OK org.x", "org.x", "10") {
		t.Error("a restore before GRANT-PERMS (gate unarmed) sends the boot broadcasts")
	}
	bootWakeGate.arm("10")
	for _, c := range []struct {
		reply, pkg, uid string
		want            bool
	}{
		{"OK org.x", "org.x", "10", true},
		{"OK NOSRC", "org.x", "10", false},
		{"OK LOCAL", "org.x", "10", false},
		{"ERR-NOTREADY", "org.x", "10", false},
		{"OK org.y", "org.x", "10", false},
		{"OK org.x", "org.x", "11", false},
		{"OK org.x extra", "org.x", "10", false},
	} {
		if got := bootWakeAfterRestore(c.reply, c.pkg, c.uid); got != c.want {
			t.Errorf("bootWakeAfterRestore(%q, %q, %q) = %v, want %v", c.reply, c.pkg, c.uid, got, c.want)
		}
	}
}

func TestRestoreOdData_BootWakePackageSendsThatPackage(t *testing.T) {
	got := bootWakeFakes(t)
	bootWakePackage("D", "10", "org.x")
	want := []bootWakeCall{{"bootwake", "D", "10", "org.x"}}
	if c := got(); !reflect.DeepEqual(c, want) {
		t.Fatalf("bootWakePackage made %v, want %v", c, want)
	}
}

// bootWakeFuncBody returns the source of func <name> in file: from its header to the next top-level func.
func bootWakeFuncBody(t *testing.T, file, name string) string {
	t.Helper()
	b, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	s := string(b)
	i := strings.Index(s, "\nfunc "+name+"(")
	if i < 0 {
		t.Fatalf("func %s not found in %s", name, file)
	}
	s = s[i+1:]
	if j := strings.Index(s, "\nfunc "); j >= 0 {
		s = s[:j]
	}
	return s
}

// bootWakeInOrder reports whether every piece occurs in src, each after the one before it.
func bootWakeInOrder(src string, pieces ...string) bool {
	at := 0
	for _, p := range pieces {
		i := strings.Index(src[at:], p)
		if i < 0 {
			return false
		}
		at += i + len(p)
	}
	return true
}

func TestBootWakeGate_SourcePins(t *testing.T) {
	bootWakeFakes(t)
	grant := bootWakeFuncBody(t, "main.go", "handleGrantPerms")
	if !bootWakeInOrder(grant, "bootWakeGate.arm(uid)", `goSafe("seed-home", func() { grantTail(dest, uid) })`) {
		t.Error("handleGrantPerms does not arm the gate and then run grantTail under goSafe")
	}
	if strings.Contains(grant, `triggerRoamWorker(dest, "seed-home"`) || strings.Contains(grant, "time.Sleep(") {
		t.Error("handleGrantPerms still runs its own seed-home op or sleep beside grantTail")
	}
	roamIn := bootWakeFuncBody(t, "main.go", "handleRoamIn")
	if !bootWakeInOrder(roamIn, "bootWakeGate.clear()", `armLoginWindow("roam-in", uid, false)`, "triggerRoamWorkerKind(") {
		t.Error("handleRoamIn does not clear the gate beside armLoginWindow, before its roam-in op")
	}
	restore := bootWakeFuncBody(t, "app_code.go", "restoreOdOne")
	if !bootWakeInOrder(restore, `fmt.Fprintf(conn, "%s\n", reply)`, "if bootWakeAfterRestore(reply, pkg, uid) {",
		`goSafe("bootwake-pkg", func() { bootWakePackage(dest, uid, pkg) })`) {
		t.Error("restoreOdOne does not write its reply and then start the gated one-package bootwake")
	}
}

// NWP-20261211-11: a RESTORE-ODDATA that answered `OK NOSRC` (installed, no stored data) after GRANT-PERMS runs the
// bootwake op with kind `vpnonly` (the deferred always-on VPN apply only), never the broadcast op.

type bootWakeVpnReq struct{ op, name, uid, kind, srcUnit string }

// bootWakeVpnFakes replaces bootWakeOp (bootWakeFakes) and bootWakeVpnOnlyWorker with recorders, and both restore
// workers (barrierFakes) so that restoreOdOne's odrestore op answers reply. Each recorded call also signals on the
// returned channel.
func bootWakeVpnFakes(t *testing.T, reply string) (func() []bootWakeCall, func() []bootWakeVpnReq, <-chan struct{}) {
	t.Helper()
	got := bootWakeFakes(t)
	barrierFakes(t, "OK NONE", reply, nil, nil)
	var mu sync.Mutex
	var reqs []bootWakeVpnReq
	ran := make(chan struct{}, 8)
	oldVpn, oldBoot := bootWakeVpnOnlyWorker, bootWakeOp
	t.Cleanup(func() { bootWakeVpnOnlyWorker = oldVpn })
	bootWakeVpnOnlyWorker = func(dest, op, name, pass, uid, seSecret, kind, srcUnit, intent string, onProg func(string)) string {
		mu.Lock()
		reqs = append(reqs, bootWakeVpnReq{op, name, uid, kind, srcUnit})
		mu.Unlock()
		ran <- struct{}{}
		return "BOOTWAKE 0 0\n"
	}
	bootWakeOp = func(dest, uid, pkg string) string {
		r := oldBoot(dest, uid, pkg) // bootWakeFakes' recorder
		ran <- struct{}{}
		return r
	}
	return got, func() []bootWakeVpnReq {
		mu.Lock()
		defer mu.Unlock()
		return append([]bootWakeVpnReq(nil), reqs...)
	}, ran
}

// bootWakeVpnRestore runs restoreOdOne for pkg as user uid over a pipe and returns the reply line it wrote.
func bootWakeVpnRestore(t *testing.T, pkg, uid string) string {
	t.Helper()
	cli, srv := net.Pipe()
	defer cli.Close()
	line := make(chan string, 1)
	go func() {
		l, _ := bufio.NewReader(cli).ReadString('\n')
		line <- strings.TrimRight(l, "\n")
	}()
	restoreOdOne(srv, t.TempDir(), "bootwake-vpn-test", "pw", uid, "", pkg, "", "")
	srv.Close()
	return <-line
}

// bootWakeVpnWait waits up to 5 s for n recorded calls; then 100 ms more, so an extra call is seen too.
func bootWakeVpnWait(t *testing.T, ran <-chan struct{}, n int) {
	t.Helper()
	for i := 0; i < n; i++ {
		select {
		case <-ran:
		case <-time.After(5 * time.Second):
			t.Fatalf("only %d of %d bootwake call(s) ran within 5 s", i, n)
		}
	}
	time.Sleep(100 * time.Millisecond)
}

func TestBootWakeVpnOnly_NosrcAfterGrantRunsTheVpnOnlyOp(t *testing.T) {
	boot, vpn, ran := bootWakeVpnFakes(t, "OK NOSRC")
	bootWakeGate.arm("10")
	if r := bootWakeVpnRestore(t, "org.example.vpnnosrc", "10"); r != "OK NOSRC" {
		t.Fatalf("restoreOdOne wrote %q, want OK NOSRC", r)
	}
	bootWakeVpnWait(t, ran, 1)
	want := []bootWakeVpnReq{{"bootwake", "10", "10", "vpnonly", "org.example.vpnnosrc"}}
	if c := vpn(); !reflect.DeepEqual(c, want) {
		t.Errorf("OK NOSRC after GRANT-PERMS sent the worker %v, want one bootwake op of kind vpnonly for that package: %v", c, want)
	}
	if c := boot(); len(c) != 0 {
		t.Errorf("OK NOSRC ran the broadcast op: %v", c)
	}
}

func TestBootWakeVpnOnly_RestoredPackageRunsTheBroadcastOpOnly(t *testing.T) {
	boot, vpn, ran := bootWakeVpnFakes(t, "OK org.example.vpnrestored")
	bootWakeGate.arm("10")
	if bootWakeVpnOnlyAfterRestore("OK org.example.vpnrestored", "org.example.vpnrestored", "10") {
		t.Error("bootWakeVpnOnlyAfterRestore matches OK <pkg>")
	}
	bootWakeVpnRestore(t, "org.example.vpnrestored", "10")
	bootWakeVpnWait(t, ran, 1)
	if c := boot(); len(c) != 1 || c[0].op != "bootwake" || c[0].uid != "10" || c[0].pkg != "org.example.vpnrestored" {
		t.Errorf("OK <pkg> ran the broadcast op %v, want once, for user 10 and that package", c)
	}
	if c := vpn(); len(c) != 0 {
		t.Errorf("OK <pkg> ran the VPN-only op too: %v", c)
	}
}

func TestBootWakeVpnOnly_NosrcWithTheGateNotArmedForTheUidRunsNothing(t *testing.T) {
	for _, armed := range []string{"", "11"} {
		boot, vpn, ran := bootWakeVpnFakes(t, "OK NOSRC")
		bootWakeGate.clear()
		if armed != "" {
			bootWakeGate.arm(armed)
		}
		if bootWakeVpnOnlyAfterRestore("OK NOSRC", "org.example.vpnunarmed", "10") {
			t.Errorf("gate armed for %q: bootWakeVpnOnlyAfterRestore matches user 10", armed)
		}
		bootWakeVpnRestore(t, "org.example.vpnunarmed", "10")
		bootWakeVpnWait(t, ran, 0)
		if b, v := boot(), vpn(); len(b)+len(v) != 0 {
			t.Errorf("gate armed for %q: OK NOSRC for user 10 ran %v %v, want nothing", armed, b, v)
		}
	}
}

func TestBootWakeVpnOnly_NotreadyAndLocalRunNothing(t *testing.T) {
	for _, reply := range []string{"ERR-NOTREADY", "OK LOCAL"} {
		boot, vpn, ran := bootWakeVpnFakes(t, reply)
		bootWakeGate.arm("10")
		if bootWakeVpnOnlyAfterRestore(reply, "org.example.vpnother", "10") {
			t.Errorf("bootWakeVpnOnlyAfterRestore matches %q", reply)
		}
		bootWakeVpnRestore(t, "org.example.vpnother", "10")
		bootWakeVpnWait(t, ran, 0)
		if b, v := boot(), vpn(); len(b)+len(v) != 0 {
			t.Errorf("%s ran %v %v, want nothing", reply, b, v)
		}
	}
}

func TestBootWakeVpnOnly_LogLineHoldsTheUidNotThePackage(t *testing.T) {
	_, _, _ = bootWakeVpnFakes(t, "OK NOSRC")
	out := captureStderr(t, func() { bootWakeVpnOnly("D", "10", "org.example.vpnlogged") })
	if !strings.Contains(out, "[logind] bootwake user 10 one package, VPN only -> BOOTWAKE 0 0") {
		t.Errorf("log %q lacks the uid and the reply", out)
	}
	if strings.Contains(out, "org.example.vpnlogged") {
		t.Errorf("log %q names the package", out)
	}
}

func TestBootWakeVpnOnly_SourcePin(t *testing.T) {
	bootWakeFakes(t)
	restore := bootWakeFuncBody(t, "app_code.go", "restoreOdOne")
	if !bootWakeInOrder(restore, "if bootWakeAfterRestore(reply, pkg, uid) {", `goSafe("bootwake-pkg"`,
		"} else if bootWakeVpnOnlyAfterRestore(reply, pkg, uid) {",
		`goSafe("bootwake-vpn", func() { bootWakeVpnOnly(dest, uid, pkg) })`) {
		t.Error("restoreOdOne does not start the VPN-only bootwake as the else branch of the broadcast one")
	}
}

// NWP-20261230-02: the settle op the daemon runs after a wake that sent something (convergeSettleSoon).

type settleCall struct{ dest, name, pass, uid, se string }

// convergeSettleIdle waits up to 5 s for the settle goroutine to end, and fails the test if it does not.
func convergeSettleIdle(t *testing.T) {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); ; {
		convergeSettlePending.mu.Lock()
		run := convergeSettlePending.running
		convergeSettlePending.mu.Unlock()
		if !run {
			return
		}
		if time.Now().After(end) {
			t.Fatal("the settle goroutine still runs after 5 s")
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// convergeSettleFakes waits out any settle goroutine, sets convergeSettleDelay to 0 and replaces convergeSettleOp
// with a recorder that answers OK. Its cleanup waits the goroutine out again before it restores both.
func convergeSettleFakes(t *testing.T) func() []settleCall {
	t.Helper()
	convergeSettleIdle(t)
	var mu sync.Mutex
	var calls []settleCall
	oldOp, oldDelay := convergeSettleOp, convergeSettleDelay
	t.Cleanup(func() {
		convergeSettleIdle(t)
		convergeSettleOp, convergeSettleDelay = oldOp, oldDelay
	})
	convergeSettleOp = func(dest, name, pass, uid, se string) string {
		mu.Lock()
		defer mu.Unlock()
		calls = append(calls, settleCall{dest, name, pass, uid, se})
		return "OK\n"
	}
	convergeSettleDelay = 0
	return func() []settleCall {
		mu.Lock()
		defer mu.Unlock()
		return append([]settleCall(nil), calls...)
	}
}

// settleSession writes a session marker for name as user uid in a fresh dest.
func settleSession(t *testing.T, name, uid string) string {
	t.Helper()
	dest := t.TempDir()
	if err := markRoamSession(dest, name, "pw-"+name, uid, "se-"+name); err != nil {
		t.Fatal(err)
	}
	return dest
}

func TestConvergeSettleCall_AfterGrantTail(t *testing.T) {
	bootWakeFakes(t)
	got := convergeSettleFakes(t)
	dest := settleSession(t, "cvsettle-grant", "10")
	out := captureStderr(t, func() {
		grantTail(dest, "10")
		convergeSettleIdle(t)
	})
	want := []settleCall{{dest, "cvsettle-grant", "pw-cvsettle-grant", "10", "se-cvsettle-grant"}}
	if c := got(); !reflect.DeepEqual(c, want) {
		t.Fatalf("grantTail's wake (BOOTWAKE 2 3) ran the settle op %v, want once with the session's name and pass: %v", c, want)
	}
	if !strings.Contains(out, "[logind] convsettle user 10 -> OK (NWP-20261230-02)") || strings.Contains(out, "cvsettle-grant") {
		t.Errorf("the settle log %q lacks the uid and the reply word, or names the profile", out)
	}
	// An app's own one-package wake after its restore runs one more settle.
	bootWakePackage(dest, "10", "org.example.settleone")
	convergeSettleIdle(t)
	if c := got(); len(c) != 2 || c[1] != want[0] {
		t.Errorf("a one-package wake that sent something did not run one more settle: %v", c)
	}
}

func TestConvergeSettleCall_CoalescesWakes(t *testing.T) {
	bootWakeFakes(t)
	got := convergeSettleFakes(t)
	convergeSettleDelay = 300 * time.Millisecond
	dest := settleSession(t, "cvsettle-coalesce", "10")
	start := time.Now()
	grantTail(dest, "10")
	time.Sleep(100 * time.Millisecond)
	bootWakePackage(dest, "10", "org.example.settlecoal")
	second := time.Now()
	convergeSettleIdle(t)
	took := time.Since(second)
	if c := got(); len(c) != 1 {
		t.Fatalf("two wakes inside the delay ran the settle op %d time(s), want once: %v", len(c), c)
	}
	if took < 250*time.Millisecond {
		t.Errorf("the settle ran %v after the last wake (%v after the first), want the delay after the LAST wake",
			took, time.Since(start))
	}
}

func TestConvergeSettleCall_NothingSentNoOp(t *testing.T) {
	bootWakeFakes(t)
	got := convergeSettleFakes(t)
	dest := settleSession(t, "cvsettle-none", "10")
	for _, reply := range []string{"BOOTWAKE 0 0\n", "BOOTWAKE 0 3", "ERR-LIST", "ERR-PKG", "BOOTWAKE x 3", "BOOTWAKE 2"} {
		bootWakeOp = func(dest, uid, pkg string) string { return reply }
		grantTail(dest, "10")
		bootWakePackage(dest, "10", "org.example.settlenone")
		convergeSettleIdle(t)
		if c := got(); len(c) != 0 {
			t.Fatalf("the bootwake reply %q ran the settle op: %v", reply, c)
		}
	}
}

func TestConvergeSettleCall_OtherUidNoOp(t *testing.T) {
	bootWakeFakes(t)
	got := convergeSettleFakes(t)
	other := settleSession(t, "cvsettle-other", "11")
	none := t.TempDir()
	out := captureStderr(t, func() {
		grantTail(other, "10")
		convergeSettleIdle(t)
		grantTail(none, "10")
		convergeSettleIdle(t)
	})
	if c := got(); len(c) != 0 {
		t.Fatalf("a wake of user 10 ran the settle op while user 11 (or nobody) is signed in: %v", c)
	}
	if n := strings.Count(out, "[logind] convsettle: the woken session is not the signed-in one -- not run (NWP-20261230-02)"); n != 2 {
		t.Errorf("want the fixed not-run line twice, got %d in %q", n, out)
	}
	if strings.Contains(out, "cvsettle-other") {
		t.Errorf("the log %q names the profile", out)
	}
}

// NWP-20270105-06: the login daemon's BOOTWAKE-UPDATED <pkg> verb (handleBootWakeUpdated), sent through the real
// dispatcher (evictConn). Each test presents its caller with sessionPeerUID and gives its session its own profile name.

// bootWakeUpdatedPeer presents every caller as uid puid, and restores the read in t.Cleanup.
func bootWakeUpdatedPeer(t *testing.T, puid int) {
	t.Helper()
	old := sessionPeerUID
	t.Cleanup(func() { sessionPeerUID = old })
	sessionPeerUID = func(net.Conn) int { return puid }
}

// bootWakeUpdatedIdle waits up to 5 s until no wake this verb queued is still queued or running.
func bootWakeUpdatedIdle(t *testing.T) {
	t.Helper()
	for end := time.Now().Add(5 * time.Second); ; {
		bootWakeUpdatedMu.Lock()
		n := len(bootWakeUpdatedBusy)
		bootWakeUpdatedMu.Unlock()
		if n == 0 {
			return
		}
		if time.Now().After(end) {
			t.Fatal("a wake BOOTWAKE-UPDATED queued still runs after 5 s")
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// bootWakeUpdatedConn is a server conn whose reads end (io.EOF) after the request bytes, so a request cut short
// meets its end at once and not at the read deadline. Writes go to the pipe.
type bootWakeUpdatedConn struct {
	net.Conn
	req io.Reader
}

func (c bootWakeUpdatedConn) Read(b []byte) (int, error) { return c.req.Read(b) }

// bootWakeUpdatedCut sends req through the real dispatcher and ends the request after its bytes.
func bootWakeUpdatedCut(t *testing.T, dest, req string) string {
	t.Helper()
	cli, srv := net.Pipe()
	defer cli.Close()
	reply := make(chan string, 1)
	go func() {
		b, _ := io.ReadAll(cli)
		reply <- string(b)
	}()
	handleLogin(bootWakeUpdatedConn{srv, strings.NewReader(req)}, dest) // closes srv itself
	select {
	case s := <-reply:
		return strings.TrimRight(s, "\r\n")
	case <-time.After(5 * time.Second):
		t.Fatalf("%q: no reply within 5s", req)
		return ""
	}
}

func TestBootWakeUpdated_ArmedSessionWakesThePackage(t *testing.T) {
	got := bootWakeFakes(t)
	dest := settleSession(t, "bwupd-armed", "10")
	bootWakeGate.arm("10")
	bootWakeUpdatedPeer(t, 10*100000+10123)
	var reply string
	out := captureStderr(t, func() {
		reply = evictConn(t, dest, "BOOTWAKE-UPDATED\norg.example.bwupdarmed\n")
		bootWakeUpdatedIdle(t)
		convergeSettleIdle(t)
	})
	if reply != "OK" {
		t.Fatalf("an update in the armed session of user 10 answered %q, want OK", reply)
	}
	want := []bootWakeCall{{"bootwake", dest, "10", "org.example.bwupdarmed"}}
	if c := got(); !reflect.DeepEqual(c, want) {
		t.Errorf("the verb ran %v, want one bootwake op for user 10 and that package: %v", c, want)
	}
	if !strings.Contains(out, "[logind] bootwake after an update user 10: OK (NWP-20270105-06)\n") {
		t.Errorf("the log %q lacks the line with the uid and the reply", out)
	}
	if strings.Contains(out, "org.example.bwupdarmed") || strings.Contains(out, "bwupd-armed") {
		t.Errorf("the log %q names the package or the profile", out)
	}
}

func TestBootWakeUpdated_UnarmedRunsNothing(t *testing.T) {
	for _, c := range []struct {
		why, armed string
		marker     bool
	}{
		{"the gate is clear", "", true},
		{"the gate is armed for user 11", "11", true},
		{"no session marker", "10", false},
	} {
		got := bootWakeFakes(t)
		dest := t.TempDir()
		if c.marker {
			dest = settleSession(t, "bwupd-unarmed", "10")
		}
		if c.armed != "" {
			bootWakeGate.arm(c.armed)
		}
		bootWakeUpdatedPeer(t, 10*100000+10123)
		var reply string
		out := captureStderr(t, func() { reply = evictConn(t, dest, "BOOTWAKE-UPDATED\norg.example.bwupdunarmed\n") })
		bootWakeUpdatedIdle(t)
		if reply != "OK UNARMED" {
			t.Errorf("%s: the verb answered %q, want OK UNARMED", c.why, reply)
		}
		if n := got(); len(n) != 0 {
			t.Errorf("%s: the verb ran %v, want nothing", c.why, n)
		}
		if !strings.Contains(out, ": OK UNARMED (NWP-20270105-06)") {
			t.Errorf("%s: the log %q lacks the reply", c.why, out)
		}
	}
}

func TestBootWakeUpdated_OtherCallerDenied(t *testing.T) {
	for _, puid := range []int{11*100000 + 10123, 1000, -1} {
		got := bootWakeFakes(t)
		dest := settleSession(t, "bwupd-denied", "10")
		bootWakeGate.arm("10")
		bootWakeUpdatedPeer(t, puid)
		if r := evictConn(t, dest, "BOOTWAKE-UPDATED\norg.example.bwupddenied\n"); r != "DENIED" {
			t.Errorf("peer uid %d: the verb answered %q, want DENIED", puid, r)
		}
		bootWakeUpdatedIdle(t)
		if c := got(); len(c) != 0 {
			t.Errorf("peer uid %d: the verb ran %v, want nothing", puid, c)
		}
	}
}

func TestBootWakeUpdated_BadPackageRefused(t *testing.T) {
	long := "a." + strings.Repeat("b", 254)
	for _, pkg := range []string{"\n", "..\n", "a\n", "a/b.c\n", long + "\n", "org.example.bwupdcut"} {
		got := bootWakeFakes(t)
		dest := settleSession(t, "bwupd-badpkg", "10")
		bootWakeGate.arm("10")
		bootWakeUpdatedPeer(t, 10*100000+10123)
		var reply string
		out := captureStderr(t, func() { reply = bootWakeUpdatedCut(t, dest, "BOOTWAKE-UPDATED\n"+pkg) })
		bootWakeUpdatedIdle(t)
		if reply != "ERR-ARG" {
			t.Errorf("package line %q: the verb answered %q, want ERR-ARG", pkg, reply)
		}
		if c := got(); len(c) != 0 {
			t.Errorf("package line %q: the verb ran %v, want nothing", pkg, c)
		}
		if in := strings.TrimSuffix(pkg, "\n"); len(in) > 1 && strings.Contains(out, in) {
			t.Errorf("package line %q: the log %q names the input", pkg, out)
		}
	}
}

func TestBootWakeUpdated_OneAtATimePerPackage(t *testing.T) {
	bootWakeFakes(t)
	dest := settleSession(t, "bwupd-busy", "10")
	bootWakeGate.arm("10")
	bootWakeUpdatedPeer(t, 10*100000+10123)
	release := make(chan struct{})
	ran := make(chan string, 8)
	var once sync.Once
	t.Cleanup(func() { once.Do(func() { close(release) }); bootWakeUpdatedIdle(t) })
	bootWakeOp = func(dest, uid, pkg string) string {
		ran <- pkg
		<-release
		return "BOOTWAKE 0 1\n"
	}
	wait := func(n int) {
		t.Helper()
		for i := 0; i < n; i++ {
			select {
			case <-ran:
			case <-time.After(5 * time.Second):
				t.Fatalf("only %d of %d bootwake call(s) ran within 5 s", i, n)
			}
		}
	}
	send := func(pkg string) string {
		return evictConn(t, dest, "BOOTWAKE-UPDATED\n"+pkg+"\n")
	}
	if r := send("org.example.bwupdone"); r != "OK" {
		t.Fatalf("the first update answered %q, want OK", r)
	}
	wait(1)
	if r := send("org.example.bwupdone"); r != "OK BUSY" {
		t.Errorf("a second update of the same package while its wake runs answered %q, want OK BUSY", r)
	}
	if r := send("org.example.bwupdtwo"); r != "OK" {
		t.Errorf("an update of another package answered %q, want OK", r)
	}
	wait(1)
	once.Do(func() { close(release) })
	bootWakeUpdatedIdle(t)
	if r := send("org.example.bwupdone"); r != "OK" {
		t.Errorf("an update of the first package after its wake ended answered %q, want OK", r)
	}
	wait(1)
	bootWakeUpdatedIdle(t)
	select {
	case p := <-ran:
		t.Errorf("an extra bootwake call ran for %q", p)
	case <-time.After(100 * time.Millisecond):
	}
}

func TestBootWakeUpdated_IsConcurrentSafe(t *testing.T) {
	if !concurrentSafeCmd("BOOTWAKE-UPDATED") {
		t.Error("BOOTWAKE-UPDATED is serialised: the chooser's package-broadcast worker would wait behind a materialise that holds sessionMu")
	}
}
