package main

// NWP-20261225-03: slice 3 wired, the agent half (rec_wire.go): the sign-in plan, the login daemon's GET-REC-PLAN and
// REC-PLAN-DONE, rec-save call and rec-save commit. The tool's rows are strings; roamd and the store are not run. Every
// test has its own profile name and its own NOWHERE_STATE (recBaseEnv).

import (
	"bufio"
	"bytes"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

const (
	rwPass = "rw pass phrase"
	// The fixture numbers, as the tool prints them (hex of the stored bytes): "15550101" .. "15550104".
	rwNumA = "3135353530313031"
	rwNumB = "3135353530313032"
	rwNumC = "3135353530313033"
	rwNumD = "3135353530313034"
	rwNow  = int64(29_000_000) // a unix minute in 2025
)

var rwDK = bytes.Repeat([]byte{0x5a}, 32)

// rwSetup is recBaseEnv with the clock fixed at rwNow and the #rec environment cleared.
func rwSetup(t *testing.T, mode, profile string) {
	t.Helper()
	recBaseEnv(t, mode, profile, rwDK)
	old := recWireNow
	recWireNow = func() int64 { return rwNow }
	t.Cleanup(func() { recWireNow = old })
	for _, k := range []string{"NOWHERE_REC_SET", "NOWHERE_REC_SET_RC", "NOWHERE_REC_OUT"} {
		t.Setenv(k, "")
	}
}

// rwRows is the tool's output for lines.
func rwRows(lines ...string) string {
	return strings.Join(lines, "\n") + fmt.Sprintf("\nend %d\n", len(lines))
}

// rwSetDir writes a #rec directory: call.set from rows (nil: no file), call.del from dels (nil: no file).
func rwSetDir(t *testing.T, rows []string, dels []recDelEntry) string {
	t.Helper()
	d := t.TempDir()
	mk := mergeKey(rwDK)
	if rows != nil {
		var rs []recCallRow
		for _, l := range rows {
			rs = append(rs, recBaseRow(t, l))
		}
		if err := os.WriteFile(filepath.Join(d, "call.set"), recSetEncode(recSetFromRows(mk, rs)), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if dels != nil {
		if err := os.WriteFile(filepath.Join(d, "call.del"), recDelEncode(recDelSet{Kind: "call", Del: dels}), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	return d
}

func rwID(t *testing.T, line string) string { return recBaseID(rwDK, recBaseRow(t, line)) }

func rwRead(f string) string {
	b, err := os.ReadFile(f)
	if err != nil {
		return "<none>"
	}
	return string(b)
}

func rwExists(f string) bool { _, err := os.Stat(f); return err == nil }

// rwSave runs rec-save with args on in; it returns the exit code and stdout.
func rwSave(profile, verb, in string) (int, string) {
	var out bytes.Buffer
	rc := recSaveRun([]string{"s3", profile, rwPass, verb}, strings.NewReader(in), &out)
	return rc, out.String()
}

// rwReceipt writes the vault's restore receipt, which deletion detection needs.
func rwReceipt(t *testing.T, profile string) {
	t.Helper()
	if err := publishReceiptFile(receiptFile(profileRefV2(profile, rwPass)), []byte("h\n")); err != nil {
		t.Fatal(err)
	}
}

var (
	rwA  = rwNumA + "\t1700000000000\t42\t1\t0\t0"
	rwA1 = rwNumA + "\t1700000000000\t42\t1\t0\t1" // A read on the other phone
	rwB  = rwNumB + "\t1700000100000\t7\t2\t0\t1"
	rwC  = rwNumC + "\t1700000200000\t0\t3\t1\t0"
	rwQ  = rwNumD + "\t?\t5\t1\t0\t1" // a `?` field: never in a plan
	rwD  = rwNumD + "\t1700000400000\t3\t1\t0\t1"
)

// rwSignin is a sign-in of profile with live rows and a remote set (setDir, rc).
func rwSignin(t *testing.T, profile, setDir, rc, live string) string {
	t.Helper()
	t.Setenv("NOWHERE_REC_SET", setDir)
	t.Setenv("NOWHERE_REC_SET_RC", rc)
	code, out := recBaseDo(t, profile, rwPass, live)
	if code != 0 {
		t.Fatalf("rec-base call exited %d: %s", code, out)
	}
	return out
}

// W1: the remote deletion of a live call is a `d` op, a remote call the live rows lack is an `i` op, a remote flag is
// an `f` op, in the order d, f, i; the inserted record's pair is in .ins; the deleted id leaves the base.
func TestRecWireSignin(t *testing.T) {
	const p = "rwsignin"
	rwSetup(t, "1", p)
	set := rwSetDir(t, []string{rwA1, rwC}, []recDelEntry{{ID: rwID(t, rwB), T: rwNow - 10}, {ID: rwID(t, rwQ), T: rwNow - 10}})
	out := rwSignin(t, p, set, "0", rwRows(rwA, rwB, rwQ))
	if !strings.Contains(out, "rec plan call: insert=1 delete=1 flags=1 dup=0 skip=1\n") {
		t.Fatalf("plan line: %q", out)
	}
	plan := recBaseFile(p, rwPass, "callplan")
	want := "d\t" + rwNumB + "\t1700000100000\t7\t2\n" +
		"f\t" + rwNumA + "\t1700000000000\t42\t1\t0\t1\n" +
		"i\t" + rwNumC + "\t1700000200000\t0\t3\t1\t0\n"
	if got := rwRead(plan); got != want {
		t.Fatalf("plan:\n got %q\nwant %q", got, want)
	}
	if got, w := rwRead(plan+".ins"), rwID(t, rwC)+"\t"+recBaseDigest(rwDK, recBaseRow(t, rwC))+"\n"; got != w {
		t.Fatalf(".ins: got %q want %q", got, w)
	}
	tb := recBaseLoad(t, recBaseFile(p, rwPass, "call"))
	if _, ok := tb.IDs[rwID(t, rwB)]; ok {
		t.Fatal("a call deleted by record is still in the base")
	}
	if _, ok := tb.IDs[rwID(t, rwA)]; !ok || len(tb.IDs) != 1 {
		t.Fatalf("base ids: %d, A held %v", len(tb.IDs), ok)
	}
	// A second sign-in with nothing to do removes the first plan.
	out = rwSignin(t, p, rwSetDir(t, nil, nil), "0", rwRows(rwA))
	if rwExists(plan) || rwExists(plan+".ins") || !strings.Contains(out, "insert=0 delete=0 flags=0") {
		t.Fatalf("a no-op sign-in left a plan: %q", out)
	}
}

// W2: off, measure, on with the records held back, a restore that did not exit 0 and a set that does not decode: no plan.
func TestRecWireGates(t *testing.T) {
	cases := []struct{ name, mode, rc, line string }{
		{"off", "", "0", ""},
		{"measure", "measure", "0", ""},
		{"held back", "1", "0", ""},
		{"rc", "1", "1", "rec plan call: doubt set\n"},
		{"rc unset", "1", "", "rec plan call: doubt set\n"},
		{"bad set", "1", "0", "rec plan call: doubt decode\n"},
	}
	for i, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			p := fmt.Sprintf("rwgates%d", i)
			rwSetup(t, c.mode, p)
			if c.name == "held back" {
				t.Setenv("NOWHERE_CONVERGE_REC", "0")
			}
			set := rwSetDir(t, []string{rwC}, nil)
			if c.name == "bad set" {
				os.WriteFile(filepath.Join(set, "call.set"), []byte("NRC\x09junk"), 0o600)
			}
			out := rwSignin(t, p, set, c.rc, rwRows(rwA))
			if rwExists(recWireFile(p, rwPass, "callplan")) || rwExists(recWireFile(p, rwPass, "callplan")+".ins") {
				t.Fatalf("a plan was written: %q", out)
			}
			if c.line != "" && !strings.Contains(out, c.line) {
				t.Fatalf("want %q in %q", c.line, out)
			}
			if c.line == "" && strings.Contains(out, "rec plan") {
				t.Fatalf("a plan line: %q", out)
			}
		})
	}
}

// rwSession is a live session of profile for Android user 10, the caller set to that user.
func rwSession(t *testing.T, profile string) string {
	t.Helper()
	dest := t.TempDir()
	if err := writeRoamSession(dest, profile, rwPass, "10", "", true); err != nil {
		t.Fatal(err)
	}
	old := sessionPeerUID
	t.Cleanup(func() { sessionPeerUID = old })
	sessionPeerUID = func(net.Conn) int { return 10*100000 + 10123 }
	return dest
}

func rwGet(t *testing.T, dest string) string {
	t.Helper()
	return skipNoticeVerbDrive(t, "", func(c net.Conn, _ *bufio.Reader) { handleGetRecPlan(c, dest) })
}

func rwDone(t *testing.T, dest, req string) string {
	t.Helper()
	return skipNoticeVerbDrive(t, req, func(c net.Conn, r *bufio.Reader) { handleRecPlanDone(c, r, dest) })
}

// W3: the daemon serves the plan the sign-in wrote with NOWHERE_CONVERGE unset in its own process; REC-PLAN-DONE with
// failed 0 adds the inserted ids to the base, with failed 1 does not, and removes both files either way.
func TestRecWireDaemon(t *testing.T) {
	const p = "rwdaemon"
	rwSetup(t, "1", p)
	set := rwSetDir(t, []string{rwA, rwC}, []recDelEntry{{ID: rwID(t, rwB), T: rwNow - 10}})
	signin := func() { rwSignin(t, p, set, "0", rwRows(rwA, rwB)) }
	signin()
	plan, base := recBaseFile(p, rwPass, "callplan"), recBaseFile(p, rwPass, "call")
	if plan != recWireFile(p, rwPass, "callplan") || base != recWireFile(p, rwPass, "call") {
		t.Fatal("recWireFile is not recBaseFile's path with the flag on")
	}
	os.Unsetenv("NOWHERE_CONVERGE") // the login daemon has no flag (t.Setenv restores it)
	dest := rwSession(t, p)

	want := "OK 2\nd\t" + rwNumB + "\t1700000100000\t7\t2\ni\t" + rwNumC + "\t1700000200000\t0\t3\t1\t0\nEND"
	if got := rwGet(t, dest); got != want {
		t.Fatalf("GET-REC-PLAN:\n got %q\nwant %q", got, want)
	}
	if got := rwDone(t, dest, "1\tx\t0\t0\n"); got != "ERR" || !rwExists(plan) {
		t.Fatalf("a bad count line: %q, plan kept %v", got, rwExists(plan))
	}
	if got := rwDone(t, dest, "0\t1\t0\t1\n"); got != "OK" {
		t.Fatalf("REC-PLAN-DONE failed 1: %q", got)
	}
	if rwExists(plan) || rwExists(plan+".ins") {
		t.Fatal("failed 1 left the plan files")
	}
	if _, ok := recBaseLoad(t, base).IDs[rwID(t, rwC)]; ok {
		t.Fatal("failed 1 added the inserted id to the base")
	}
	if got := rwGet(t, dest); got != "NONE" {
		t.Fatalf("no plan: %q", got)
	}

	t.Setenv("NOWHERE_CONVERGE", "1")
	signin()
	os.Unsetenv("NOWHERE_CONVERGE")
	if got := rwDone(t, dest, "1\t1\t0\t0\n"); got != "OK" {
		t.Fatalf("REC-PLAN-DONE failed 0: %q", got)
	}
	if rwExists(plan) || rwExists(plan+".ins") {
		t.Fatal("failed 0 left the plan files")
	}
	tb := recBaseLoad(t, base)
	if tb.IDs[rwID(t, rwC)] != recBaseDigest(rwDK, recBaseRow(t, rwC)) || len(tb.IDs) != 2 {
		t.Fatalf("failed 0: the base does not hold the inserted call (%d ids)", len(tb.IDs))
	}
}

// rwSaveWorld signs in with base rows, writes the receipt and sets a fresh NOWHERE_REC_OUT. It returns the out dir.
func rwSaveWorld(t *testing.T, p string, base string) string {
	t.Helper()
	rwSetup(t, "1", p)
	rwSignin(t, p, "", "", base)
	rwReceipt(t, p)
	o := t.TempDir()
	t.Setenv("NOWHERE_REC_OUT", o)
	return o
}

func rwDecodeOut(t *testing.T, o string) ([]recSetCall, recDelSet) {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(o, "call.set"))
	if err != nil {
		t.Fatal("no call.set")
	}
	s, err := recSetDecode(mergeKey(rwDK), b)
	if err != nil {
		t.Fatal(err)
	}
	db, err := os.ReadFile(filepath.Join(o, "call.del"))
	if err != nil {
		t.Fatal("no call.del")
	}
	d, err := recDelDecode(db)
	if err != nil {
		t.Fatal(err)
	}
	return s, d
}

// W4: a live call missing from the base is recorded at t = now and is not in call.set; a remote-only call stays.
func TestRecWireSave(t *testing.T) {
	const p = "rwsave"
	e := rwNumA + "\t1700000300000\t9\t1\t0\t1"
	o := rwSaveWorld(t, p, rwRows(rwA, rwB, rwQ, e, rwD))
	t.Setenv("NOWHERE_REC_SET", rwSetDir(t, []string{rwC}, nil))
	t.Setenv("NOWHERE_REC_SET_RC", "0")
	rc, out := rwSave(p, "call", rwRows(rwA, rwB, rwQ, rwD))
	if rc != 0 || !strings.Contains(out, "rec del call: ok would=1 base=5\n") ||
		!strings.Contains(out, "rec save call: out=5 recorded=1 del=1\n") {
		t.Fatalf("rc %d: %q", rc, out)
	}
	s, d := rwDecodeOut(t, o)
	ids := map[string]bool{}
	for _, r := range s {
		ids[r.ID] = true
	}
	if ids[rwID(t, e)] {
		t.Fatal("the deleted call is in call.set")
	}
	if !ids[rwID(t, rwC)] {
		t.Fatal("the remote-only call left call.set")
	}
	if len(d.Del) != 1 || d.Del[0] != (recDelEntry{ID: rwID(t, e), T: rwNow}) {
		t.Fatalf("call.del: %+v", d.Del)
	}

	// Each refusal is exit 1 and writes nothing.
	for _, c := range []struct{ env, val, in, line string }{
		{"NOWHERE_REC_SET_RC", "1", rwRows(rwA), "doubt set"},
		{"NOWHERE_REC_SET", "", rwRows(rwA), "doubt set"},
		{"", "", "", "unread empty"},
		{"", "", "x\nend 1\n", "unread parse"},
	} {
		o2 := t.TempDir()
		t.Setenv("NOWHERE_REC_OUT", o2)
		t.Setenv("NOWHERE_REC_SET", rwSetDir(t, []string{rwC}, nil))
		t.Setenv("NOWHERE_REC_SET_RC", "0")
		if c.env != "" {
			t.Setenv(c.env, c.val)
		}
		rc, out := rwSave(p, "call", c.in)
		if ents, _ := os.ReadDir(o2); rc != 1 || out != "rec save call: "+c.line+"\n" || len(ents) != 0 ||
			rwExists(recBaseFile(p, rwPass, "call")+".next") {
			t.Fatalf("%s: rc %d %q, %d files", c.line, rc, out, len(ents))
		}
	}
	t.Setenv("NOWHERE_REC_SET_RC", "0")
	bad := rwSetDir(t, nil, nil)
	os.WriteFile(filepath.Join(bad, "call.del"), []byte(`{"v":2,"kind":"call","del":[]}`), 0o600)
	t.Setenv("NOWHERE_REC_SET", bad)
	if rc, out := rwSave(p, "call", rwRows(rwA)); rc != 1 || out != "rec save call: doubt decode\n" {
		t.Fatalf("a bad del: rc %d %q", rc, out)
	}
	base := recBaseFile(p, rwPass, "call")
	t.Setenv("NOWHERE_REC_SET", rwSetDir(t, nil, nil))
	old := time.Unix((rwNow-recDelKeepMin-1)*60, 0)
	os.Chtimes(base, old, old)
	if rc, out := rwSave(p, "call", rwRows(rwA)); rc != 1 || out != "rec save call: doubt old-base\n" {
		t.Fatalf("an old base: rc %d %q", rc, out)
	}
	os.Remove(base)
	if rc, out := rwSave(p, "call", rwRows(rwA)); rc != 1 || out != "rec save call: doubt no-base\n" {
		t.Fatalf("no base: rc %d %q", rc, out)
	}
	t.Setenv("NOWHERE_CONVERGE", "measure")
	if rc, out := rwSave(p, "call", rwRows(rwA)); rc != 3 || out != "" {
		t.Fatalf("flag measure: rc %d %q", rc, out)
	}
}

// rwNumbered is n distinct rows.
func rwNumbered(n int) []string {
	var l []string
	for i := 0; i < n; i++ {
		l = append(l, fmt.Sprintf("%x\t17000%08d\t1\t1\t0\t1", 0x31000000+i, i))
	}
	return l
}

// W5: more than 200 candidates, or more than a quarter of the base, record nothing ("bound"); 200 and a quarter do.
func TestRecWireBound(t *testing.T) {
	cases := []struct {
		name       string
		base, gone int
		verdict    string
	}{
		{"count 201", 1000, 201, "bound"},
		{"count 200", 1000, 200, "ok"},
		{"quarter over", 8, 3, "bound"},
		{"quarter", 8, 2, "ok"},
	}
	for i, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			p := fmt.Sprintf("rwbound%d", i)
			rows := rwNumbered(c.base)
			o := rwSaveWorld(t, p, rwRows(rows...))
			t.Setenv("NOWHERE_REC_SET", rwSetDir(t, nil, nil))
			t.Setenv("NOWHERE_REC_SET_RC", "0")
			rc, out := rwSave(p, "call", rwRows(rows[c.gone:]...))
			if rc != 0 || !strings.Contains(out, fmt.Sprintf("rec del call: %s would=%d base=%d\n", c.verdict, c.gone, c.base)) {
				t.Fatalf("rc %d: %q", rc, out)
			}
			_, d := rwDecodeOut(t, o)
			want := 0
			if c.verdict == "ok" {
				want = c.gone
			}
			if len(d.Del) != want || !strings.Contains(out, fmt.Sprintf("recorded=%d del=%d\n", want, want)) {
				t.Fatalf("recorded %d, want %d: %q", len(d.Del), want, out)
			}
		})
	}
	// No restore receipt: doubt, nothing recorded.
	const p = "rwboundnorc"
	o := rwSaveWorld(t, p, rwRows(rwA, rwB, rwC, rwQ))
	os.Remove(receiptFile(profileRefV2(p, rwPass)))
	t.Setenv("NOWHERE_REC_SET", rwSetDir(t, nil, nil))
	t.Setenv("NOWHERE_REC_SET_RC", "0")
	rc, out := rwSave(p, "call", rwRows(rwA, rwB, rwC))
	if _, d := rwDecodeOut(t, o); rc != 0 || len(d.Del) != 0 || !strings.Contains(out, "rec del call: doubt would=1 base=4\n") {
		t.Fatalf("no receipt: rc %d %q", rc, out)
	}
}

// W6: a save whose call.set and call.del equal what was read is exit 3 and writes nothing.
func TestRecWireUnchanged(t *testing.T) {
	const p = "rwunchanged"
	o := rwSaveWorld(t, p, rwRows(rwA, rwB))
	t.Setenv("NOWHERE_REC_SET", rwSetDir(t, nil, nil))
	t.Setenv("NOWHERE_REC_SET_RC", "0")
	if rc, out := rwSave(p, "call", rwRows(rwA, rwB)); rc != 0 {
		t.Fatalf("first save: rc %d %q", rc, out)
	}
	if rc, out := rwSave(p, "commit", ""); rc != 0 || out != "rec save commit: ok n=1\n" {
		t.Fatalf("commit: rc %d %q", rc, out)
	}
	t.Setenv("NOWHERE_REC_SET", o)
	o2 := t.TempDir()
	t.Setenv("NOWHERE_REC_OUT", o2)
	rc, out := rwSave(p, "call", rwRows(rwB, rwA))
	if ents, _ := os.ReadDir(o2); rc != 3 || !strings.HasSuffix(out, "rec save call: unchanged\n") || len(ents) != 0 ||
		rwExists(recBaseFile(p, rwPass, "call")+".next") {
		t.Fatalf("rc %d %q, %d files", rc, out, len(ents))
	}
}

// W7: a save leaves the base as it was and writes ".next"; commit renames it over the base; a second commit is none.
func TestRecWireCommit(t *testing.T) {
	const p = "rwcommit"
	rwSaveWorld(t, p, rwRows(rwA, rwB))
	t.Setenv("NOWHERE_REC_SET", rwSetDir(t, []string{rwC}, nil))
	t.Setenv("NOWHERE_REC_SET_RC", "0")
	base := recBaseFile(p, rwPass, "call")
	before := rwRead(base)
	if rc, out := rwSave(p, "call", rwRows(rwA, rwB, rwC)); rc != 0 {
		t.Fatalf("save: rc %d %q", rc, out)
	}
	next := rwRead(base + ".next")
	if rwRead(base) != before || next == "<none>" || next == before {
		t.Fatal("the save moved the base, or wrote no pending base")
	}
	if rc, out := rwSave(p, "commit", ""); rc != 0 || out != "rec save commit: ok n=1\n" {
		t.Fatalf("commit: rc %d %q", rc, out)
	}
	if rwRead(base) != next || rwExists(base+".next") {
		t.Fatal("commit did not move the pending base over the base")
	}
	if rc, out := rwSave(p, "commit", ""); rc != 0 || out != "rec save commit: none\n" {
		t.Fatalf("second commit: rc %d %q", rc, out)
	}
	// A save that is refused removes an earlier pending base: commit then has none.
	rwSave(p, "call", rwRows(rwA, rwB, rwC))
	t.Setenv("NOWHERE_REC_SET_RC", "1")
	rwSave(p, "call", rwRows(rwA))
	if rc, out := rwSave(p, "commit", ""); rc != 0 || out != "rec save commit: none\n" {
		t.Fatalf("commit after a refused save: rc %d %q", rc, out)
	}
	if rc, _ := rwSave(p, "bogus", ""); rc != 2 {
		t.Fatalf("usage: rc %d", rc)
	}
}

// rwProdResolve is the production DK resolver, taken before any test replaces it (W9).
var rwProdResolve = recBaseResolveDK

// W9 (RF-001): rec-save makes no store read. The sign-in writes the session's merge key (not the DK) beside the base;
// rec-save then runs with the production resolver and every dial refused and counted, and writes its out. Without the
// key file it reads `unread key`, still with no store read. With the flag off the sign-in writes no key.
func TestRecWireLocalOnly(t *testing.T) {
	const p = "rwlocal"
	o := rwSaveWorld(t, p, rwRows(rwA, rwB))
	key := recBaseFile(p, rwPass, "callkey")
	if k := rwRead(key); k != string(mergeKey(rwDK)) {
		t.Fatalf("the sign-in wrote no merge key (%d bytes)", len(k))
	}
	if st, err := os.Stat(key); err != nil || st.Mode().Perm() != 0o600 {
		t.Fatal("the key file is not 0600")
	}
	resolves, dials := 0, 0
	recBaseResolveDK = func(base, name, pass string) (dk []byte) {
		resolves++
		defer func() {
			if recover() != nil {
				dk = nil
			}
		}()
		return rwProdResolve(base, name, pass)
	}
	oldDial := dialControl
	dialControl = func(string, string, syscall.RawConn) error {
		dials++
		return fmt.Errorf("store access refused")
	}
	t.Cleanup(func() { dialControl = oldDial })
	t.Setenv("NOWHERE_REC_SET", rwSetDir(t, []string{rwC}, nil))
	t.Setenv("NOWHERE_REC_SET_RC", "0")
	rc, out := rwSave(p, "call", rwRows(rwA, rwB))
	if rc != 0 || !strings.Contains(out, "rec save call: out=3 recorded=0 del=0\n") || !rwExists(filepath.Join(o, "call.set")) {
		t.Fatalf("rec-save with the store refused: rc %d %q", rc, out)
	}
	if resolves != 0 || dials != 0 {
		t.Fatalf("rec-save read the store: %d resolves, %d dials", resolves, dials)
	}
	os.Remove(key)
	os.Remove(filepath.Join(o, "call.set"))
	os.Remove(filepath.Join(o, "call.del"))
	if rc, out := rwSave(p, "call", rwRows(rwA, rwB)); rc != 1 || out != "rec save call: unread key\n" || rwExists(filepath.Join(o, "call.set")) {
		t.Fatalf("no key file: rc %d %q", rc, out)
	}
	if resolves != 0 || dials != 0 {
		t.Fatalf("rec-save without a key read the store: %d resolves, %d dials", resolves, dials)
	}

	const q = "rwlocaloff"
	rwSetup(t, "measure", q)
	rwSignin(t, q, "", "", rwRows(rwA))
	if rwExists(recBaseFile(q, rwPass, "callkey")) {
		t.Fatal("the sign-in wrote a merge key with the flag at measure")
	}
}

// W8: no line of the sign-in, the save, the commit or the two daemon verbs holds a fixture number (as hex or as its
// digits), an identity, a digest or the profile.
func TestRecWireNoNames(t *testing.T) {
	const p = "rwnonames"
	ef, err := os.CreateTemp(t.TempDir(), "stderr")
	if err != nil {
		t.Fatal(err)
	}
	saved := os.Stderr
	os.Stderr = ef
	defer func() { os.Stderr = saved }()
	var all strings.Builder
	rwSaveWorld(t, p, rwRows(rwA, rwB))
	all.WriteString(rwSignin(t, p, rwSetDir(t, []string{rwA1, rwC}, []recDelEntry{{ID: rwID(t, rwB), T: rwNow}}), "0", rwRows(rwA, rwB)))
	os.Unsetenv("NOWHERE_CONVERGE")
	dest := rwSession(t, p)
	rwGet(t, dest)
	rwDone(t, dest, "1\t1\t1\t0\n")
	t.Setenv("NOWHERE_CONVERGE", "1")
	t.Setenv("NOWHERE_REC_SET", rwSetDir(t, []string{rwC}, nil))
	_, s := rwSave(p, "call", rwRows(rwA, rwC))
	all.WriteString(s)
	_, s = rwSave(p, "commit", "")
	all.WriteString(s)
	os.Stderr = saved
	ef.Close()
	eb, _ := os.ReadFile(ef.Name())
	all.Write(eb)
	text := all.String()
	if !strings.Contains(text, "rec plan call:") || !strings.Contains(text, "rec save call:") || !strings.Contains(text, "rec-plan-done:") {
		t.Fatalf("the lines under test are missing: %q", text)
	}
	bad := []string{p, rwNumA, rwNumB, rwNumC, "15550101", "15550102", "15550103", "1700000",
		rwID(t, rwA), rwID(t, rwB), rwID(t, rwC), recBaseDigest(rwDK, recBaseRow(t, rwC))}
	for _, b := range bad {
		if strings.Contains(text, b) {
			t.Fatalf("a line holds a fixture value: %q", text)
		}
	}
}
