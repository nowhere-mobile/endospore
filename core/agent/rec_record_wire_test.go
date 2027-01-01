package main

// NWP-20261229-02: the contacts' and events' sign-in plans and the login daemon's GET-REC-RECORD-PLAN and
// REC-RECORD-PLAN-DONE (rec_record_wire.go). The tools' rows are strings; roamd and the store are not run. Every test
// has its own profile name and its own NOWHERE_STATE (rwSetup, rec_wire_test.go).

import (
	"bufio"
	"bytes"
	"encoding/hex"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The contact fixture's Nowhere ids: A held on both phones and unchanged, B edited on the other phone, C deleted
// there, D only there, E only here.
const (
	rrwNidA = "rrw-contact-nid-alpha"
	rrwNidB = "rrw-contact-nid-bravo"
	rrwNidC = "rrw-contact-nid-charlie"
	rrwNidD = "rrw-contact-nid-delta"
	rrwNidE = "rrw-contact-nid-echo"
)

// rrwC is one contact as contacts-rows prints it: the c line, then its d lines (each from recContactD, in byte order).
func rrwC(nid string, d ...string) string {
	return fmt.Sprintf("c\t%s\t1\t0\t%d\t10\n", recSmsHx(nid), len(d)) + strings.Join(d, "")
}

// rrwPlus is a d line as the wire's continuation line: `+` and the same fields.
func rrwPlus(d string) string { return "+" + strings.TrimPrefix(d, "d") }

var (
	rrwCA  = rrwC(rrwNidA, recContactD(recContactName, "Alpha"), recContactD(recContactPhone, "555", "2"))
	rrwCB  = rrwC(rrwNidB, recContactD(recContactName, "Bravo"))
	rrwCB1 = rrwC(rrwNidB, recContactD(recContactName, "Bravo New"))
	rrwCC  = rrwC(rrwNidC, recContactD(recContactName, "Charlie"))
	rrwCD  = rrwC(rrwNidD, recContactD(recContactName, "Delta"), recContactD(recContactPhone, "777", "2"))
	rrwCE  = rrwC(rrwNidE, recContactD(recContactName, "Echo"))
)

// rrwContactLive is this phone's contacts at sign-in.
var rrwContactLive = []string{rrwCA, rrwCB, rrwCC, rrwCE}

// rrwWantContact is the contact plan the fixture gives: C deleted, B replaced, D inserted, in the order d, r, i.
var rrwWantContact = "d\t" + recSmsHx(rrwNidC) + "\n" +
	"r\t" + recSmsHx(rrwNidB) + "\t1\n" + rrwPlus(recContactD(recContactName, "Bravo New")) +
	"i\t" + recSmsHx(rrwNidD) + "\t2\n" + rrwPlus(recContactD(recContactName, "Delta")) +
	rrwPlus(recContactD(recContactPhone, "777", "2"))

// rrwContactRows parses contacts as the tool prints them.
func rrwContactRows(t *testing.T, cs ...string) []recContactRow {
	t.Helper()
	rows, _, ok := recContactParse([]byte(strings.Join(cs, "") + fmt.Sprintf("end %d 0\n", len(cs))))
	if !ok {
		t.Fatal("a contact fixture does not parse")
	}
	return rows
}

func rrwContactID(nid string) string { return recContactHexID(rwDK, nid) }

// rrwContactDigest is a contact's base value, as the table and the set key it.
func rrwContactDigest(t *testing.T, c string) string {
	mk := mergeKey(rwDK)
	s := recContactSetFromRows(mk, rrwContactRows(t, c))
	return recContactSetDigests(mk, s)[s[0].ID]
}

// The event fixture's UIDs: 1 unchanged, 2 edited on the other phone, 3 deleted there, 4 only there, 5 only here; 6
// only there with a `?` field, 7 held here and edited there with a `?` field (neither is ever on the wire).
const (
	rrwUID1 = "rrw-evt-1@nowhere.test"
	rrwUID2 = "rrw-evt-2@nowhere.test"
	rrwUID3 = "rrw-evt-3@nowhere.test"
	rrwUID4 = "rrw-evt-4@nowhere.test"
	rrwUID5 = "rrw-evt-5@nowhere.test"
	rrwUID6 = "rrw-evt-6@nowhere.test"
	rrwUID7 = "rrw-evt-7@nowhere.test"
)

// rrwE is an event line with the uid, title and accessLevel given (recEventLine's defaults otherwise).
func rrwE(uid, title, access string) string {
	return recEventLine(map[int]string{1: recSmsHx(uid), 3: recSmsHx(title), 17: access})
}

var (
	rrwE1  = rrwE(rrwUID1, "One", "0")
	rrwE2  = rrwE(rrwUID2, "Two", "0")
	rrwE21 = rrwE(rrwUID2, "Two moved", "0")
	rrwE3  = rrwE(rrwUID3, "Three", "0")
	rrwE4  = rrwE(rrwUID4, "Four", "0")
	rrwE5  = rrwE(rrwUID5, "Five", "0")
	rrwE6  = rrwE(rrwUID6, "Six", "?")
	rrwE7  = rrwE(rrwUID7, "Seven", "0")
	rrwE71 = rrwE(rrwUID7, "Seven moved", "?")
)

var rrwEventLive = []string{rrwE1, rrwE2, rrwE3, rrwE5, rrwE7}

// rrwWantEvent is the event plan the fixture gives: 3 deleted, 2 replaced, 4 inserted; 6 and 7 skipped.
var rrwWantEvent = "d\t" + recSmsHx(rrwUID3) + "\n" +
	"r\t" + strings.TrimPrefix(rrwE21, "e\t") + "\n" +
	"i\t" + strings.TrimPrefix(rrwE4, "e\t") + "\n"

func rrwEventID(t *testing.T, l string) string     { return recEventHexID(rwDK, recEventOne(t, l)) }
func rrwEventDigest(t *testing.T, l string) string { return recEventHexDigest(rwDK, recEventOne(t, l)) }

// rrwSetDir writes a #rec directory: contact.set and event.set from the rows (nil: no file), contact.del and
// event.del from the ids (nil: no file).
func rrwSetDir(t *testing.T, contacts, events, contactDel, eventDel []string) string {
	t.Helper()
	d := t.TempDir()
	mk := mergeKey(rwDK)
	w := func(name string, b []byte) {
		if err := os.WriteFile(filepath.Join(d, name), b, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if contacts != nil {
		w("contact.set", recContactSetEncode(recContactSetFromRows(mk, rrwContactRows(t, contacts...))))
	}
	if events != nil {
		var es []recSetEvent
		for _, l := range events {
			es = append(es, recSetEvent{ID: rrwEventID(t, l), Row: recEventOne(t, l)})
		}
		w("event.set", recEventSetEncode(es))
	}
	for kind, ids := range map[string][]string{"contact": contactDel, "event": eventDel} {
		if ids == nil {
			continue
		}
		var es []recDelEntry
		for _, id := range ids {
			es = append(es, recDelEntry{ID: id, T: rwNow - 10})
		}
		// recDelEncode writes the entries as given; the set is sorted by id
		for i := range es {
			for j := i + 1; j < len(es); j++ {
				if es[j].ID < es[i].ID {
					es[i], es[j] = es[j], es[i]
				}
			}
		}
		w(kind+".del", recDelEncode(recDelSet{Kind: kind, Del: es}))
	}
	return d
}

// rrwWorld is the remote side of every fixture.
func rrwWorld(t *testing.T) string {
	return rrwSetDir(t, []string{rrwCA, rrwCB1, rrwCD}, []string{rrwE1, rrwE21, rrwE4, rrwE6, rrwE71},
		[]string{rrwContactID(rrwNidC)}, []string{rrwEventID(t, rrwE3)})
}

// rrwSignin is a contact and an event sign-in of profile with the live rows and a remote set (setDir, rc). It returns
// both runs' output.
func rrwSignin(t *testing.T, profile, setDir, rc string, contacts, events []string) string {
	t.Helper()
	t.Setenv("NOWHERE_REC_SET", setDir)
	t.Setenv("NOWHERE_REC_SET_RC", rc)
	code, out := recContactDo(t, profile, rwPass, strings.Join(contacts, "")+fmt.Sprintf("end %d 0\n", len(contacts)))
	if code != 0 {
		t.Fatalf("rec-base contact exited %d: %s", code, out)
	}
	code, out2 := recEventDo(t, profile, rwPass, strings.Join(events, "\n")+fmt.Sprintf("\nend %d 0\n", len(events)))
	if code != 0 {
		t.Fatalf("rec-base event exited %d: %s", code, out2)
	}
	return out + out2
}

// TestRecRecordWireSigninPlan: for each kind, a remote-only record is an i line (a contact with its data rows as `+`
// lines), a remote edit of a held record an r line, a remote deletion a d line that also leaves the base, a live-only
// record nothing; a record with a `?` field is skipped with no op and no .ins pair. The .ins pairs are the r and i ids
// with the REMOTE digests, and each kind's merge key is written 0600. Under measure the earlier plans and keys go and
// nothing is planned; an RC of 1 is `doubt set`.
func TestRecRecordWireSigninPlan(t *testing.T) {
	const p = "rrwsignin"
	rwSetup(t, "1", p)
	out := rrwSignin(t, p, rrwWorld(t), "0", rrwContactLive, rrwEventLive)
	for _, l := range []string{"rec plan contact: insert=1 replace=1 delete=1 skip=0\n",
		"rec plan event: insert=1 replace=1 delete=1 skip=2\n"} {
		if !strings.Contains(out, l) {
			t.Fatalf("no %q in %q", l, out)
		}
	}
	cp, ep := recBaseFile(p, rwPass, "contactplan"), recBaseFile(p, rwPass, "eventplan")
	if got := rwRead(cp); got != rrwWantContact {
		t.Fatalf("contact plan:\n got %q\nwant %q", got, rrwWantContact)
	}
	if got := rwRead(ep); got != rrwWantEvent {
		t.Fatalf("event plan:\n got %q\nwant %q", got, rrwWantEvent)
	}
	for _, l := range strings.Split(strings.TrimSuffix(rwRead(ep), "\n"), "\n") {
		if n := len(strings.Split(l, "\t")); (l[0] == 'd' && n != 2) || (l[0] != 'd' && n != 20) {
			t.Fatalf("an event op line has %d fields: %q", n, l)
		}
	}
	for _, l := range strings.Split(strings.TrimSuffix(rwRead(cp), "\n"), "\n") {
		if n := len(strings.Split(l, "\t")); (l[0] == '+' && n != 17) || (l[0] == 'd' && n != 2) ||
			((l[0] == 'r' || l[0] == 'i') && n != 3) {
			t.Fatalf("a contact line has %d fields: %q", n, l)
		}
	}
	wantCIns := rrwContactID(rrwNidB) + "\t" + rrwContactDigest(t, rrwCB1) + "\n" +
		rrwContactID(rrwNidD) + "\t" + rrwContactDigest(t, rrwCD) + "\n"
	if got := rwRead(cp + ".ins"); got != wantCIns {
		t.Fatalf("contact .ins:\n got %q\nwant %q", got, wantCIns)
	}
	wantEIns := rrwEventID(t, rrwE21) + "\t" + rrwEventDigest(t, rrwE21) + "\n" +
		rrwEventID(t, rrwE4) + "\t" + rrwEventDigest(t, rrwE4) + "\n"
	if got := rwRead(ep + ".ins"); got != wantEIns {
		t.Fatalf("event .ins:\n got %q\nwant %q", got, wantEIns)
	}
	for _, skipped := range []string{rrwE6, rrwE71} {
		if strings.Contains(rwRead(ep+".ins"), rrwEventID(t, skipped)) || strings.Contains(rwRead(ep), recSmsHx(
			map[string]string{rrwE6: rrwUID6, rrwE71: rrwUID7}[skipped])) {
			t.Fatal("a skipped event is on the wire or has a pair")
		}
	}

	// The base is the sign-in table, less the remote deletions: B and 2 keep their LOCAL digests until the DONE.
	tc := recContactLoad(t, recBaseFile(p, rwPass, "contact"))
	if _, ok := tc.IDs[rrwContactID(rrwNidC)]; ok || len(tc.IDs) != 3 {
		t.Fatalf("the contact base holds the deleted id, or %d ids", len(tc.IDs))
	}
	if tc.IDs[rrwContactID(rrwNidB)] != rrwContactDigest(t, rrwCB) {
		t.Fatal("the sign-in moved the contact base of a replaced record")
	}
	te := recSmsLoad(t, recBaseFile(p, rwPass, "event"), "event")
	if _, ok := te.IDs[rrwEventID(t, rrwE3)]; ok || len(te.IDs) != 4 {
		t.Fatalf("the event base holds the deleted id, or %d ids", len(te.IDs))
	}
	for _, k := range []string{"contactkey", "eventkey"} {
		key := recBaseFile(p, rwPass, k)
		if rwRead(key) != string(mergeKey(rwDK)) {
			t.Fatalf("the sign-in wrote no %s", k)
		}
		if st, err := os.Stat(key); err != nil || st.Mode().Perm() != 0o600 {
			t.Fatalf("the %s file is not 0600", k)
		}
	}

	// No remote edit, no plan: the sign-in against a set equal to the live table plans nothing and writes no file.
	out = rrwSignin(t, p, rrwSetDir(t, rrwContactLive, []string{rrwE1}, nil, nil), "0", rrwContactLive, []string{rrwE1})
	if !strings.Contains(out, "rec plan contact: insert=0 replace=0 delete=0 skip=0\n") || rwExists(cp) || rwExists(ep) {
		t.Fatalf("an equal set: %q", out)
	}

	// A deletion set of the wrong kind is that kind's `doubt decode`; the other kind still plans.
	bad := rrwWorld(t)
	os.WriteFile(filepath.Join(bad, "contact.del"), recDelEncode(recDelSet{Kind: "event"}), 0o600)
	out = rrwSignin(t, p, bad, "0", rrwContactLive, rrwEventLive)
	if !strings.Contains(out, "rec plan contact: doubt decode\n") || rwExists(cp) || rwRead(ep) != rrwWantEvent {
		t.Fatalf("a wrong-kind contact.del: %q", out)
	}

	// Under measure, and on with the records held back, the earlier plans and keys go, nothing is planned, and the base
	// is not trimmed.
	for _, c := range []struct{ what, mode, rec string }{{"measure", "measure", ""}, {"held back", "1", "0"}} {
		t.Setenv("NOWHERE_CONVERGE", "1")
		t.Setenv("NOWHERE_CONVERGE_REC", "")
		rrwSignin(t, p, rrwWorld(t), "0", rrwContactLive, rrwEventLive)
		t.Setenv("NOWHERE_CONVERGE", c.mode)
		t.Setenv("NOWHERE_CONVERGE_REC", c.rec)
		out = rrwSignin(t, p, rrwWorld(t), "0", rrwContactLive, rrwEventLive)
		for _, f := range []string{cp, cp + ".ins", ep, ep + ".ins", recBaseFile(p, rwPass, "contactkey"),
			recBaseFile(p, rwPass, "eventkey")} {
			if rwExists(f) {
				t.Fatalf("%s left a plan or key file: %q", c.what, out)
			}
		}
		if strings.Contains(out, "rec plan") {
			t.Fatalf("%s printed a plan line: %q", c.what, out)
		}
		if tb := recContactLoad(t, recBaseFile(p, rwPass, "contact")); len(tb.IDs) != 4 {
			t.Fatalf("%s trimmed the contact base: %d ids", c.what, len(tb.IDs))
		}
	}

	// Off, a direct call still removes the earlier plan and key.
	t.Setenv("NOWHERE_CONVERGE", "1")
	t.Setenv("NOWHERE_CONVERGE_REC", "")
	rrwSignin(t, p, rrwWorld(t), "0", rrwContactLive, rrwEventLive)
	t.Setenv("NOWHERE_CONVERGE", "")
	var b bytes.Buffer
	recPlanSigninRecord(&b, "contact", p, rwPass, mergeKey(rwDK), rrwContactRows(t, rrwContactLive...),
		recBaseTable{V: 2, Kind: "contact"}, recWireFile(p, rwPass, "contact"))
	if rwExists(recWireFile(p, rwPass, "contactplan")) || rwExists(recWireFile(p, rwPass, "contactkey")) || b.Len() != 0 {
		t.Fatalf("off kept the earlier plan or key, or printed %q", b.String())
	}

	// A restore that did not exit 0: doubt set, no plan.
	t.Setenv("NOWHERE_CONVERGE", "1")
	out = rrwSignin(t, p, rrwWorld(t), "1", rrwContactLive, rrwEventLive)
	if !strings.Contains(out, "rec plan contact: doubt set\n") || !strings.Contains(out, "rec plan event: doubt set\n") ||
		rwExists(cp) || rwExists(ep) {
		t.Fatalf("RC 1: %q", out)
	}
}

func rrwGet(t *testing.T, dest, req string) string {
	t.Helper()
	return skipNoticeVerbDrive(t, req, func(c net.Conn, r *bufio.Reader) { handleGetRecRecordPlan(c, r, dest) })
}

func rrwDone(t *testing.T, dest, req string) string {
	t.Helper()
	return skipNoticeVerbDrive(t, req, func(c net.Conn, r *bufio.Reader) { handleRecRecordPlanDone(c, r, dest) })
}

// TestRecRecordWireVerbs: the daemon serves each kind's plan with NOWHERE_CONVERGE unset in its own process, n counting
// every line; another kind is ERR; REC-RECORD-PLAN-DONE with failed 1 keeps the plan and the base, with failed 0 SETS
// the .ins pairs (an r id's held digest overwritten, an i id added, a skipped record untouched) and removes that kind's
// plan only; no plan is NONE; a refused caller is NONE.
func TestRecRecordWireVerbs(t *testing.T) {
	const p = "rrwverbs"
	rwSetup(t, "1", p)
	rrwSignin(t, p, rrwWorld(t), "0", rrwContactLive, rrwEventLive)
	os.Unsetenv("NOWHERE_CONVERGE") // the login daemon has no flag (t.Setenv restores it)
	dest := rwSession(t, p)
	cp, ep := recWireFile(p, rwPass, "contactplan"), recWireFile(p, rwPass, "eventplan")
	cb, eb := recWireFile(p, rwPass, "contact"), recWireFile(p, rwPass, "event")

	if got, w := rrwGet(t, dest, "contact\n"), "OK 6\n"+rrwWantContact+"END"; got != w {
		t.Fatalf("GET contact:\n got %q\nwant %q", got, w)
	}
	if got, w := rrwGet(t, dest, "event\n"), "OK 3\n"+rrwWantEvent+"END"; got != w {
		t.Fatalf("GET event:\n got %q\nwant %q", got, w)
	}
	for _, req := range []string{"call\n", "sms\n", "contactplan\n", "\n", ""} {
		if got := rrwGet(t, dest, req); got != "ERR" {
			t.Fatalf("GET %q: %q", req, got)
		}
	}
	for _, req := range []string{"contact\t1\tx\t1\t0\n", "contact\t1\t1\t1\n", "sms\t1\t1\t1\t0\n", "1\t1\t1\t0\n"} {
		if got := rrwDone(t, dest, req); got != "ERR" || !rwExists(cp) {
			t.Fatalf("DONE %q: %q, plan kept %v", req, got, rwExists(cp))
		}
	}

	// failed 1: the plan, its pairs and the base all stay.
	if got := rrwDone(t, dest, "contact\t1\t1\t1\t1\n"); got != "OK" || !rwExists(cp) || !rwExists(cp+".ins") {
		t.Fatalf("DONE failed 1: %q, plan kept %v", got, rwExists(cp))
	}
	tc := recContactLoad(t, cb)
	if _, ok := tc.IDs[rrwContactID(rrwNidD)]; ok || tc.IDs[rrwContactID(rrwNidB)] != rrwContactDigest(t, rrwCB) {
		t.Fatal("failed 1 moved the contact base")
	}

	// failed 0: B's held digest becomes the remote one, D joins, the plan goes; the event plan stays.
	if got := rrwDone(t, dest, "contact\t1\t1\t1\t0\n"); got != "OK" || rwExists(cp) || rwExists(cp+".ins") {
		t.Fatalf("DONE failed 0: %q, plan kept %v", got, rwExists(cp))
	}
	tc = recContactLoad(t, cb)
	if tc.IDs[rrwContactID(rrwNidB)] != rrwContactDigest(t, rrwCB1) {
		t.Fatal("failed 0 did not overwrite the replaced contact's digest")
	}
	if tc.IDs[rrwContactID(rrwNidD)] != rrwContactDigest(t, rrwCD) || len(tc.IDs) != 4 {
		t.Fatalf("failed 0: the contact base does not hold the inserted contact (%d ids)", len(tc.IDs))
	}
	if !rwExists(ep) || !rwExists(ep+".ins") {
		t.Fatal("DONE contact removed the event plan")
	}

	if got := rrwDone(t, dest, "event\t1\t1\t1\t0\n"); got != "OK" || rwExists(ep) {
		t.Fatalf("DONE event failed 0: %q", got)
	}
	te := recSmsLoad(t, eb, "event")
	if te.IDs[rrwEventID(t, rrwE21)] != rrwEventDigest(t, rrwE21) || te.IDs[rrwEventID(t, rrwE4)] != rrwEventDigest(t, rrwE4) {
		t.Fatal("failed 0 did not set the replaced and inserted events' digests")
	}
	if _, ok := te.IDs[rrwEventID(t, rrwE6)]; ok || te.IDs[rrwEventID(t, rrwE7)] != rrwEventDigest(t, rrwE7) ||
		len(te.IDs) != 5 {
		t.Fatalf("failed 0 moved a skipped event's base (%d ids)", len(te.IDs))
	}

	if got := rrwGet(t, dest, "contact\n"); got != "NONE" {
		t.Fatalf("GET contact with no plan: %q", got)
	}
	if got := rrwDone(t, dest, "event\t0\t0\t0\t0\n"); got != "NONE" {
		t.Fatalf("DONE event with no plan: %q", got)
	}
	if got := rtwGet(t, dest, "sms\n"); got != "NONE" {
		t.Fatalf("GET-REC-TEXT-PLAN served a record plan: %q", got)
	}

	// A refused caller (another Android user) gets NONE and moves nothing, a bad kind included.
	os.Setenv("NOWHERE_CONVERGE", "1")
	rrwSignin(t, p, rrwWorld(t), "0", rrwContactLive, rrwEventLive)
	os.Unsetenv("NOWHERE_CONVERGE")
	sessionPeerUID = func(net.Conn) int { return 11*100000 + 10123 }
	for _, req := range []string{"event\n", "bogus\n"} {
		if got := rrwGet(t, dest, req); got != "NONE" {
			t.Fatalf("a refused GET %q: %q", req, got)
		}
	}
	if got := rrwDone(t, dest, "event\t1\t1\t1\t0\n"); got != "NONE" || !rwExists(ep) {
		t.Fatalf("a refused DONE: %q, plan kept %v", got, rwExists(ep))
	}
}

// TestRecRecordWireNoNames: no sign-in or daemon line holds a contact's name, number or nid, an event's title or UID
// (as text or hex), an identity, a digest, the merge key or the profile.
func TestRecRecordWireNoNames(t *testing.T) {
	const p = "rrwnonames"
	ef, err := os.CreateTemp(t.TempDir(), "stderr")
	if err != nil {
		t.Fatal(err)
	}
	saved := os.Stderr
	os.Stderr = ef
	defer func() { os.Stderr = saved }()
	var all strings.Builder
	rwSetup(t, "1", p)
	all.WriteString(rrwSignin(t, p, rrwWorld(t), "0", rrwContactLive, rrwEventLive))
	bad := rrwSetDir(t, nil, nil, nil, nil)
	os.WriteFile(filepath.Join(bad, "event.set"), []byte("NRC\x01e\x09"+rrwUID1), 0o600)
	all.WriteString(rrwSignin(t, p, bad, "0", rrwContactLive, rrwEventLive))
	all.WriteString(rrwSignin(t, p, rrwWorld(t), "0", rrwContactLive, rrwEventLive))
	os.Unsetenv("NOWHERE_CONVERGE")
	dest := rwSession(t, p)
	rrwGet(t, dest, "contact\n")
	rrwGet(t, dest, "event\n")
	rrwGet(t, dest, "bogus\n")
	rrwDone(t, dest, "contact\t1\t1\t1\t1\n")
	rrwDone(t, dest, "contact\t1\t1\t1\t0\n")
	rrwDone(t, dest, "event\t1\t1\t1\t0\n")
	os.Stderr = saved
	ef.Close()
	eb, _ := os.ReadFile(ef.Name())
	all.Write(eb)
	text := all.String()
	for _, w := range []string{"rec plan contact: insert=", "rec plan event: insert=", "rec plan event: doubt decode",
		"get-rec-record-plan: contact n=", "get-rec-record-plan: err", "rec-record-plan-done: contact"} {
		if !strings.Contains(text, w) {
			t.Fatalf("the line %q under test is missing: %q", w, text)
		}
	}
	bad2 := []string{p, "Alpha", "Bravo", "Charlie", "Delta", "Echo", "555", "777", "One", "Two", "Three", "Four",
		fmt.Sprintf("%x", mergeKey(rwDK))}
	for _, nid := range []string{rrwNidA, rrwNidB, rrwNidC, rrwNidD, rrwNidE} {
		bad2 = append(bad2, nid, recSmsHx(nid), rrwContactID(nid))
	}
	for _, c := range []string{rrwCA, rrwCB, rrwCB1, rrwCD} {
		bad2 = append(bad2, rrwContactDigest(t, c))
	}
	for _, uid := range []string{rrwUID1, rrwUID2, rrwUID3, rrwUID4, rrwUID5} {
		bad2 = append(bad2, uid, recSmsHx(uid))
	}
	for _, e := range []string{rrwE1, rrwE2, rrwE21, rrwE3, rrwE4} {
		bad2 = append(bad2, rrwEventID(t, e), rrwEventDigest(t, e))
	}
	for _, s := range []string{"Alpha", "Delta", "Two moved"} {
		bad2 = append(bad2, hex.EncodeToString([]byte(s)))
	}
	for _, b := range bad2 {
		if strings.Contains(text, b) {
			t.Fatalf("a line holds a fixture value (%d): %q", len(b), text)
		}
	}
}
