package main

// NWP-20261228-04: the texts' sign-in plans and the login daemon's GET-REC-TEXT-PLAN and REC-TEXT-PLAN-DONE
// (rec_text_wire.go). The tool's rows are strings; roamd and the store are not run. Every test has its own profile name
// and its own NOWHERE_STATE (rwSetup, rec_wire_test.go).

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The fixtures, as sms-rows prints them. D is deleted on the other phone, F read there, I only there, Q only there
// with a `?` field (never on the wire). D2 is D's identity with other flags: one record, one handle, one op.
var (
	rtwSmsD  = "s\t1\t6161\t100\t90\t6262\t0\t0\t0"
	rtwSmsD2 = "s\t1\t6161\t100\t90\t6262\t1\t0\t0"
	rtwSmsF  = "s\t1\t6363\t200\t190\t6464\t0\t0\t0"
	rtwSmsF1 = "s\t1\t6363\t200\t190\t6464\t1\t0\t0"
	rtwSmsI  = "s\t2\t6565\t300\t290\t6666\t0\t1\t0"
	rtwSmsQ  = "s\t2\t6767\t400\t390\t6868\t0\t?\t0"
	rtwMmsD  = "m\t6d31\t1\t100\t90\t0\t0\t0\t137:6161\t6262\t0"
	rtwMmsF  = "m\t6d32\t1\t200\t190\t0\t0\t0\t137:6363\t6464\t0"
	rtwMmsF1 = "m\t6d32\t1\t200\t190\t1\t0\t0\t137:6363\t6464\t0"
	rtwMmsI  = "m\t6d33\t2\t300\t290\t0\t1\t0\t151:6565\t6666\t0"
)

// The plans those fixtures give, op line by op line.
const (
	rtwWantSms = "d\t1\t6161\t100\t90\t6262\t0\t0\t0\n" +
		"f\t1\t6363\t200\t190\t6464\t1\t0\t0\n" +
		"i\t2\t6565\t300\t290\t6666\t0\t1\t0\n"
	rtwWantMms = "d\t6d31\t1\t100\t90\t0\t0\t0\t137:6161\t6262\t0\n" +
		"f\t6d32\t1\t200\t190\t1\t0\t0\t137:6363\t6464\t0\n" +
		"i\t6d33\t2\t300\t290\t0\t1\t0\t151:6565\t6666\t0\n"
)

func rtwSmsID(t *testing.T, l string) string { return recSmsHexID(rwDK, recSmsOne(t, l)) }
func rtwMmsID(t *testing.T, l string) string { return recMmsHexID(rwDK, recMmsOne(t, l)) }

// rtwSetDir writes a #rec directory: sms.set and mms.set from rows (nil: no file), sms.del and mms.del from ids (nil:
// no file).
func rtwSetDir(t *testing.T, sms, mms, smsDel, mmsDel []string) string {
	t.Helper()
	d := t.TempDir()
	mk := mergeKey(rwDK)
	w := func(name string, b []byte) {
		if err := os.WriteFile(filepath.Join(d, name), b, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if sms != nil {
		var rs []recSmsRow
		for _, l := range sms {
			rs = append(rs, recSmsOne(t, l))
		}
		w("sms.set", recSmsSetEncode(recSmsFromRows(mk, rs)))
	}
	if mms != nil {
		var rs []recMmsRow
		for _, l := range mms {
			rs = append(rs, recMmsOne(t, l))
		}
		b, _ := recMmsSetEncode(recMmsFromRows(mk, rs))
		w("mms.set", b)
	}
	for kind, ids := range map[string][]string{"sms": smsDel, "mms": mmsDel} {
		if ids == nil {
			continue
		}
		var es []recDelEntry
		for _, id := range ids {
			es = append(es, recDelEntry{ID: id, T: rwNow - 10})
		}
		w(kind+".del", recDelEncode(recDelSet{Kind: kind, Del: es}))
	}
	return d
}

// rtwSignin is an sms sign-in of profile with the live rows and a remote set (setDir, rc).
func rtwSignin(t *testing.T, profile, setDir, rc string, live ...string) string {
	t.Helper()
	t.Setenv("NOWHERE_REC_SET", setDir)
	t.Setenv("NOWHERE_REC_SET_RC", rc)
	code, out := recSmsDo(t, profile, rwPass, rwRows(live...))
	if code != 0 {
		t.Fatalf("rec-base sms exited %d: %s", code, out)
	}
	return out
}

// rtwWorld is the set every test signs in against: the remote side of each fixture.
func rtwWorld(t *testing.T) string {
	return rtwSetDir(t, []string{rtwSmsF1, rtwSmsI, rtwSmsQ}, []string{rtwMmsF1, rtwMmsI},
		[]string{rtwSmsID(t, rtwSmsD)}, []string{rtwMmsID(t, rtwMmsD)})
}

var rtwLive = []string{rtwSmsD, rtwSmsD2, rtwSmsF, rtwMmsD, rtwMmsF}

// TestRecTextWireSigninPlan: a remote SMS absent here is an i line, a remote deletion a d line (the live row as it is),
// a remote read flag an f line (the live row with the merged flags), in the order d, f, i; MMS likewise for a text-only
// MMS. The .ins pairs are the inserted ids and their digests, the deleted ids leave both base tables, and the merge key
// is written 0600. Under measure the earlier plans and key go and nothing is planned; an RC of 1 is `doubt set`.
func TestRecTextWireSigninPlan(t *testing.T) {
	const p = "rtwsignin"
	rwSetup(t, "1", p)
	out := rtwSignin(t, p, rtwWorld(t), "0", rtwLive...)
	for _, l := range []string{"rec plan sms: insert=1 delete=1 flags=1 dup=1 skip=1\n",
		"rec plan mms: insert=1 delete=1 flags=1 dup=0 skip=0\n"} {
		if !strings.Contains(out, l) {
			t.Fatalf("no %q in %q", l, out)
		}
	}
	sp, mp := recBaseFile(p, rwPass, "smsplan"), recBaseFile(p, rwPass, "mmsplan")
	if got := rwRead(sp); got != rtwWantSms {
		t.Fatalf("sms plan:\n got %q\nwant %q", got, rtwWantSms)
	}
	if got := rwRead(mp); got != rtwWantMms {
		t.Fatalf("mms plan:\n got %q\nwant %q", got, rtwWantMms)
	}
	for f, n := range map[string]int{sp: 9, mp: 11} {
		for _, l := range strings.Split(strings.TrimSuffix(rwRead(f), "\n"), "\n") {
			if c := len(strings.Split(l, "\t")); c != n {
				t.Fatalf("an op line has %d fields, want %d: %q", c, n, l)
			}
		}
	}
	si, mi := recSmsOne(t, rtwSmsI), recMmsOne(t, rtwMmsI)
	if got, w := rwRead(sp+".ins"), rtwSmsID(t, rtwSmsI)+"\t"+recSmsHexDigest(rwDK, si)+"\n"; got != w {
		t.Fatalf("sms .ins: got %q want %q", got, w)
	}
	if got, w := rwRead(mp+".ins"), rtwMmsID(t, rtwMmsI)+"\t"+recMmsHexDigest(rwDK, mi)+"\n"; got != w {
		t.Fatalf("mms .ins: got %q want %q", got, w)
	}
	ts, tm := recSmsLoad(t, recBaseFile(p, rwPass, "sms"), "sms"), recSmsLoad(t, recBaseFile(p, rwPass, "mms"), "mms")
	if _, ok := ts.IDs[rtwSmsID(t, rtwSmsD)]; ok || len(ts.IDs) != 1 {
		t.Fatalf("the sms base holds the deleted id, or %d ids", len(ts.IDs))
	}
	if _, ok := tm.IDs[rtwMmsID(t, rtwMmsD)]; ok || len(tm.IDs) != 1 {
		t.Fatalf("the mms base holds the deleted id, or %d ids", len(tm.IDs))
	}
	key := recBaseFile(p, rwPass, "textkey")
	if rwRead(key) != string(mergeKey(rwDK)) {
		t.Fatal("the sign-in wrote no merge key")
	}
	if st, err := os.Stat(key); err != nil || st.Mode().Perm() != 0o600 {
		t.Fatal("the key file is not 0600")
	}

	// A deletion set of the wrong kind is that kind's `doubt decode`; the other kind still plans.
	bad := rtwWorld(t)
	os.WriteFile(filepath.Join(bad, "sms.del"), recDelEncode(recDelSet{Kind: "mms"}), 0o600)
	out = rtwSignin(t, p, bad, "0", rtwLive...)
	if !strings.Contains(out, "rec plan sms: doubt decode\n") || rwExists(sp) || rwRead(mp) != rtwWantMms {
		t.Fatalf("a wrong-kind sms.del: %q", out)
	}

	// Under measure, and on with the records held back, the earlier plans and the key go, and nothing is planned.
	for _, c := range []struct{ what, mode, rec string }{{"measure", "measure", ""}, {"held back", "1", "0"}} {
		t.Setenv("NOWHERE_CONVERGE", "1")
		t.Setenv("NOWHERE_CONVERGE_REC", "")
		rtwSignin(t, p, rtwWorld(t), "0", rtwLive...)
		t.Setenv("NOWHERE_CONVERGE", c.mode)
		t.Setenv("NOWHERE_CONVERGE_REC", c.rec)
		out = rtwSignin(t, p, rtwWorld(t), "0", rtwLive...)
		for _, f := range []string{sp, sp + ".ins", mp, mp + ".ins", key} {
			if rwExists(f) {
				t.Fatalf("%s left a plan or key file: %q", c.what, out)
			}
		}
		if strings.Contains(out, "rec plan") {
			t.Fatalf("%s printed a plan line: %q", c.what, out)
		}
		if tb := recSmsLoad(t, recBaseFile(p, rwPass, "sms"), "sms"); len(tb.IDs) != 2 {
			t.Fatalf("%s trimmed the sms base: %d ids", c.what, len(tb.IDs))
		}
	}

	// A restore that did not exit 0: doubt set, no plan.
	t.Setenv("NOWHERE_CONVERGE", "1")
	t.Setenv("NOWHERE_CONVERGE_REC", "")
	out = rtwSignin(t, p, rtwWorld(t), "1", rtwLive...)
	if !strings.Contains(out, "rec plan sms: doubt set\n") || !strings.Contains(out, "rec plan mms: doubt set\n") ||
		rwExists(sp) || rwExists(mp) {
		t.Fatalf("RC 1: %q", out)
	}
}

func rtwGet(t *testing.T, dest, req string) string {
	t.Helper()
	return skipNoticeVerbDrive(t, req, func(c net.Conn, r *bufio.Reader) { handleGetRecTextPlan(c, r, dest) })
}

func rtwDone(t *testing.T, dest, req string) string {
	t.Helper()
	return skipNoticeVerbDrive(t, req, func(c net.Conn, r *bufio.Reader) { handleRecTextPlanDone(c, r, dest) })
}

// TestRecTextWireVerbs: the daemon serves each kind's plan with NOWHERE_CONVERGE unset in its own process; another
// kind is ERR; REC-TEXT-PLAN-DONE with failed 1 keeps the plan and the base, with failed 0 joins the .ins ids to that
// kind's base and removes that kind's plan only; no plan is NONE; a refused caller is NONE; GET-REC-PLAN is unchanged.
func TestRecTextWireVerbs(t *testing.T) {
	const p = "rtwverbs"
	rwSetup(t, "1", p)
	rtwSignin(t, p, rtwWorld(t), "0", rtwLive...)
	os.Unsetenv("NOWHERE_CONVERGE") // the login daemon has no flag (t.Setenv restores it)
	dest := rwSession(t, p)
	sp, mp := recWireFile(p, rwPass, "smsplan"), recWireFile(p, rwPass, "mmsplan")
	sb := recWireFile(p, rwPass, "sms")

	if got, w := rtwGet(t, dest, "sms\n"), "OK 3\n"+rtwWantSms+"END"; got != w {
		t.Fatalf("GET sms:\n got %q\nwant %q", got, w)
	}
	if got, w := rtwGet(t, dest, "mms\n"), "OK 3\n"+rtwWantMms+"END"; got != w {
		t.Fatalf("GET mms:\n got %q\nwant %q", got, w)
	}
	for _, req := range []string{"call\n", "smsplan\n", "\n", ""} {
		if got := rtwGet(t, dest, req); got != "ERR" {
			t.Fatalf("GET %q: %q", req, got)
		}
	}
	for _, req := range []string{"sms\t1\tx\t0\t0\n", "sms\t1\t1\t1\n", "call\t1\t1\t1\t0\n", "1\t1\t1\t0\n"} {
		if got := rtwDone(t, dest, req); got != "ERR" || !rwExists(sp) {
			t.Fatalf("DONE %q: %q, plan kept %v", req, got, rwExists(sp))
		}
	}
	if got := rtwDone(t, dest, "sms\t1\t1\t1\t1\n"); got != "OK" || !rwExists(sp) || !rwExists(sp+".ins") {
		t.Fatalf("DONE failed 1: %q, plan kept %v", got, rwExists(sp))
	}
	iid := rtwSmsID(t, rtwSmsI)
	if _, ok := recSmsLoad(t, sb, "sms").IDs[iid]; ok {
		t.Fatal("failed 1 joined the inserted id to the base")
	}
	if got := rtwDone(t, dest, "sms\t1\t1\t1\t0\n"); got != "OK" || rwExists(sp) || rwExists(sp+".ins") {
		t.Fatalf("DONE failed 0: %q, plan kept %v", got, rwExists(sp))
	}
	tb := recSmsLoad(t, sb, "sms")
	if tb.IDs[iid] != recSmsHexDigest(rwDK, recSmsOne(t, rtwSmsI)) || len(tb.IDs) != 2 {
		t.Fatalf("failed 0: the sms base does not hold the inserted text (%d ids)", len(tb.IDs))
	}
	if !rwExists(mp) || !rwExists(mp+".ins") {
		t.Fatal("DONE sms removed the mms plan")
	}
	if _, ok := recSmsLoad(t, recWireFile(p, rwPass, "mms"), "mms").IDs[rtwMmsID(t, rtwMmsI)]; ok {
		t.Fatal("DONE sms joined an mms id")
	}
	if got := rtwGet(t, dest, "sms\n"); got != "NONE" {
		t.Fatalf("GET sms with no plan: %q", got)
	}
	if got := rtwDone(t, dest, "sms\t0\t0\t0\t0\n"); got != "NONE" {
		t.Fatalf("DONE sms with no plan: %q", got)
	}
	if got := rwGet(t, dest); got != "NONE" {
		t.Fatalf("GET-REC-PLAN served a text plan: %q", got)
	}

	// A refused caller (another Android user) gets NONE and moves nothing.
	sessionPeerUID = func(net.Conn) int { return 11*100000 + 10123 }
	if got := rtwGet(t, dest, "mms\n"); got != "NONE" {
		t.Fatalf("a refused GET: %q", got)
	}
	if got := rtwDone(t, dest, "mms\t1\t1\t1\t0\n"); got != "NONE" || !rwExists(mp) {
		t.Fatalf("a refused DONE: %q, plan kept %v", got, rwExists(mp))
	}
}

// TestRecTextWireNoNames: no sign-in or daemon line holds a body, an address, an m_id or text part (as hex or as its
// text), an identity, a digest or the profile.
func TestRecTextWireNoNames(t *testing.T) {
	const p = "rtwnonames"
	hx := recSmsHx
	const body, addr, mid, text = "secret body words", "+15550199887", "mid-nonames@mmsc", "secret mms caption"
	live := []string{
		"s\t1\t" + hx(addr) + "\t1700000000000\t1699999999000\t" + hx(body) + "\t0\t0\t0",
		"m\t" + hx(mid) + "\t1\t1700000400\t1700000390\t0\t0\t0\t137:" + hx(addr) + "\t" + hx(text) + "\t0",
	}
	smsR := "s\t2\t" + hx(addr) + "\t1700000100000\t1700000090000\t" + hx(body+" two") + "\t1\t1\t0"
	smsR1 := "s\t1\t" + hx(addr) + "\t1700000000000\t1699999999000\t" + hx(body) + "\t1\t0\t0"
	mmsR := "m\tx\t2\t1700000500\t0\t1\t1\t0\t151:" + hx(addr) + "\t" + hx(text+" two") + "\t0"
	ef, err := os.CreateTemp(t.TempDir(), "stderr")
	if err != nil {
		t.Fatal(err)
	}
	saved := os.Stderr
	os.Stderr = ef
	defer func() { os.Stderr = saved }()
	var all strings.Builder
	rwSetup(t, "1", p)
	all.WriteString(rtwSignin(t, p, rtwSetDir(t, []string{smsR, smsR1}, []string{mmsR}, nil, []string{rtwMmsID(t, live[1])}), "0", live...))
	bad := rtwSetDir(t, nil, nil, nil, nil)
	os.WriteFile(filepath.Join(bad, "mms.set"), []byte("NRC\x01m\x09"+body), 0o600)
	all.WriteString(rtwSignin(t, p, bad, "0", live...))
	all.WriteString(rtwSignin(t, p, rtwSetDir(t, []string{smsR}, []string{mmsR}, nil, nil), "0", live...))
	os.Unsetenv("NOWHERE_CONVERGE")
	dest := rwSession(t, p)
	rtwGet(t, dest, "sms\n")
	rtwGet(t, dest, "mms\n")
	rtwGet(t, dest, "bogus\n")
	rtwDone(t, dest, "sms\t1\t0\t1\t1\n")
	rtwDone(t, dest, "sms\t1\t0\t1\t0\n")
	rtwDone(t, dest, "mms\t1\t0\t0\t0\n")
	os.Stderr = saved
	ef.Close()
	eb, _ := os.ReadFile(ef.Name())
	all.Write(eb)
	text2 := all.String()
	for _, w := range []string{"rec plan sms: insert=", "rec plan mms: insert=", "rec plan mms: doubt decode",
		"get-rec-text-plan: sms n=", "get-rec-text-plan: err", "rec-text-plan-done: sms"} {
		if !strings.Contains(text2, w) {
			t.Fatalf("the line %q under test is missing: %q", w, text2)
		}
	}
	mk := mergeKey(rwDK)
	sr, mr := recSmsOne(t, smsR), recMmsOne(t, mmsR)
	bad2 := []string{p, body, addr, mid, text, hx(body), hx(addr), hx(mid), hx(text), "1700000",
		rtwSmsID(t, live[0]), rtwMmsID(t, live[1]), rtwSmsID(t, smsR), rtwMmsID(t, mmsR),
		recSmsHexDigest(rwDK, sr), recMmsHexDigest(rwDK, mr), fmt.Sprintf("%x", mk)}
	for _, b := range bad2 {
		if strings.Contains(text2, b) {
			t.Fatalf("a line holds a fixture value (%d): %q", len(b), text2)
		}
	}
}
