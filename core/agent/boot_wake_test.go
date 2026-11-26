package main

// NWP-20261114-05: the daemon's calls of roamd's bootwake op (boot_wake.go). No test here reaches a real worker: each
// one replaces bootWakeOp and seedHomeOp, and restores them and clears bootWakeGate in t.Cleanup, so no later test
// that drives handleRestoreOdData finds the gate armed.

import (
	"bufio"
	"net"
	"os"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"
)

type bootWakeCall struct{ op, dest, uid, pkg string }

// bootWakeFakes replaces the two worker hooks with recorders and sets grantTailDelay to 0. It returns a reader of
// the calls made so far.
func bootWakeFakes(t *testing.T) func() []bootWakeCall {
	t.Helper()
	var mu sync.Mutex
	var calls []bootWakeCall
	oldBoot, oldSeed, oldDelay := bootWakeOp, seedHomeOp, grantTailDelay
	bootWakeGate.clear()
	t.Cleanup(func() {
		bootWakeOp, seedHomeOp, grantTailDelay = oldBoot, oldSeed, oldDelay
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
	grantTailDelay = 0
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
