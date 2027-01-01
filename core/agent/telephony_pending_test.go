package main

import (
	"bufio"
	"errors"
	"net"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

// NWP-20261006-05 (option (b), Chester 2026-10-06): a sealed copy is kept, PENDING for the session it was handed to,
// until that session's chooser acknowledges inserting the row; a session that ends first leaves the copy for the
// profile's next sign-in.

func stageTwo(t *testing.T, ref, tag string) (*vault, []byte) {
	t.Helper()
	v, dk := vaultWithTelKey(t)
	for _, w := range []int64{101, 102} {
		if err := sealItemToInbox(ref, v.TelPub, tag, telItem{Kind: "sms", From: "+1", When: w, Body: "b"}); err != nil {
			t.Fatal(err)
		}
	}
	return v, dk
}

func TestHandedOffCopiesStayPendingUntilAcked(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	const ref = "refP"
	v, dk := stageTwo(t, ref, "")
	if n, err := stageTelInbox(v, dk, ref, "12"); n != 2 || err != nil {
		t.Fatalf("stage = %d, %v; want 2", n, err)
	}
	if l := listSealed(ref); l != nil {
		t.Fatalf("unstaged blobs left after the hand-off: %v", l)
	}
	p := listPending(ref)
	if len(p) != 2 || pendingUID(p[0]) != "12" || pendingUID(p[1]) != "12" {
		t.Fatalf("pending copies = %v, want two for user 12 -- the hand-off must keep a copy until the insert", p)
	}
	if n := ackPending("12", []string{"sms 101"}); n != 1 {
		t.Fatalf("ack of one landed row removed %d copies, want 1", n)
	}
	if l := listPending(ref); len(l) != 1 {
		t.Fatalf("after one ack, %d pending left, want 1 (the row not acknowledged)", len(l))
	}
	// Another session's ack does not touch user 12's copies.
	if n := ackPending("13", []string{"sms 102"}); n != 0 {
		t.Fatalf("user 13 acknowledged user 12's row (%d removed)", n)
	}
}

// The point of (b): a session that ends before inserting leaves the copy, and the profile's NEXT sign-in (a new uid)
// gets the row again -- and its copy becomes pending for that new session.
func TestPendingForAnEndedSessionIsStagedAtTheNextSignIn(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	const ref = "refP"
	v, dk := stageTwo(t, ref, "")
	if n, _ := stageTelInbox(v, dk, ref, "12"); n != 2 {
		t.Fatalf("first stage = %d, want 2", n)
	}
	if _, err := claimTelIngest("12"); err != nil { // user 12's chooser claims, then the session ends unacknowledged
		t.Fatal(err)
	}
	removeMailboxes("12")
	if n, err := stageTelInbox(v, dk, ref, "14"); n != 2 || err != nil {
		t.Fatalf("next sign-in stage = %d, %v; want both rows again", n, err)
	}
	for _, p := range listPending(ref) {
		if pendingUID(p) != "14" {
			t.Fatalf("a re-staged copy is still pending for the ended session: %s", p)
		}
	}
	if keys := mailboxKeys("14"); !keys["sms 101"] || !keys["sms 102"] {
		t.Fatalf("the new session's mailbox lacks the rows: %v", keys)
	}
}

// A resume of the SAME session must not queue a row twice while it still waits in the mailbox; once it has been
// claimed and never acknowledged, the resume stages it again.
func TestResumeDoesNotRestageARowStillQueued(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	const ref = "refP"
	v, dk := stageTwo(t, ref, "")
	stageTelInbox(v, dk, ref, "12")
	if n, _ := stageTelInbox(v, dk, ref, "12"); n != 0 {
		t.Fatalf("a resume staged %d rows that were still queued", n)
	}
	if strings.Count(string(mustClaim(t, "12")), "\n") != 2 {
		t.Fatal("the mailbox does not hold each row exactly once")
	}
	if n, _ := stageTelInbox(v, dk, ref, "12"); n != 2 {
		t.Fatalf("after a claim with no ack, a resume staged %d rows, want both", n)
	}
}

func mustClaim(t *testing.T, uid string) []byte {
	t.Helper()
	b, err := claimTelIngest(uid)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// A live arrival keeps a pending copy for the live session; an ack drops it.
func TestLiveArrivalKeepsAPendingCopy(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	dest := t.TempDir()
	if err := markRoamSession(dest, "alice", "pw", "10", ""); err != nil {
		t.Fatal(err)
	}
	v, _ := vaultWithTelKey(t)
	ref := profileRefV2("alice", "pw")
	b := simBinding{SubID: 1, ICCID: iccidX, Label: "L", Visibility: "open", Owners: []bindingOwner{{ref, v.TelPub}}}
	var appended string
	underTelMu(func() { _, appended, _ = deliverToOwners(dest, b, testSMS) })
	if appended != "10" {
		t.Fatalf("not delivered live: %q", appended)
	}
	p := listPending(ref)
	if len(p) != 1 || pendingUID(p[0]) != "10" || blobTag(p[0]) != simTag(iccidX) {
		t.Fatalf("live arrival pending copies = %v, want one for user 10 tagged with its SIM", p)
	}
	if n := ackPending("10", []string{itemRowKey(testSMS)}); n != 1 || listPending(ref) != nil {
		t.Fatalf("the ack removed %d and left %v", n, listPending(ref))
	}
}

// An unassign deletes the SIM's pending copies with its sealed ones (the 2026-09-24 decision).
func TestUnassignDeletesPendingCopies(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	const ref = "refP"
	v, dk := stageTwo(t, ref, simTag(iccidX))
	stageTelInbox(v, dk, ref, "12")
	if len(listPending(ref)) != 2 {
		t.Fatal("setup: no pending copies")
	}
	if n, err := deleteSimBlobs(simTag(iccidX)); n != 2 || err != nil {
		t.Fatalf("unassign deleted %d, %v; want both pending copies", n, err)
	}
}

// The verb: a caller with no peer credentials is refused, and a malformed count is refused before any read of keys.
func TestAckTelRowsVerb(t *testing.T) {
	useTempInbox(t)
	for _, c := range []struct{ req, want string }{
		{"1\nsms 1\n", "ERR"},    // net.Pipe has no peer uid
		{"x\n", "ERR count"},     // not a number
		{"99999\n", "ERR count"}, // over the cap
	} {
		server, client := net.Pipe()
		done := make(chan string, 1)
		go func() {
			l, _ := bufio.NewReader(client).ReadString('\n')
			done <- strings.TrimSpace(l)
		}()
		handleTelCmd(server, bufio.NewReader(strings.NewReader(c.req)), t.TempDir(), "ACK-TELROWS")
		server.Close()
		if got := <-done; got != c.want {
			t.Errorf("ACK-TELROWS %q -> %q, want %q", c.req, got, c.want)
		}
		client.Close()
	}
}

// NWP-20270108-14: Android gives user ids out from 10 again after a restart of its system server, so a new session can
// have the uid that an ended session's copies still wait under. Those copies get their sealed names back when it begins
// (releasePendingOf), or its receipts would delete another profile's texts.

// beginNewSession is a sign-in's bring-up as handleRoamIn runs it, ended when the test ends.
func beginNewSession(t *testing.T, uid string) {
	t.Helper()
	if err := beginTelStaging(uid, true); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { endTelStaging(uid) })
}

// T1: two profiles hold the same text, each handed to a session with uid 10. The acknowledgement of the live one's
// session deletes only its own copy; the other profile gets its text at its next sign-in.
func TestPendingNewSessionAckSparesTheOtherProfile(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	const refA, refB = "refNewSessA", "refNewSessB"
	it := telItem{Kind: "sms", From: "+1", When: 101, Body: "b"}
	vA, dkA := vaultWithTelKey(t)
	vB, dkB := vaultWithTelKey(t)
	hand := func(v *vault, dk []byte, ref string) { // an earlier session of uid 10 that claimed and never acknowledged
		t.Helper()
		if err := sealItemToInbox(ref, v.TelPub, simTag(iccidX), it); err != nil {
			t.Fatal(err)
		}
		if n, err := stageTelInbox(v, dk, ref, "10"); n != 1 || err != nil {
			t.Fatalf("setup: stage = %d, %v; want 1", n, err)
		}
		mustClaim(t, "10")
	}
	hand(vA, dkA, refA)
	hand(vB, dkB, refB)

	beginNewSession(t, "10") // the second profile signs in after the restart
	if n, err := stageTelInbox(vB, dkB, refB, "10"); n != 1 || err != nil {
		t.Fatalf("the new session staged %d, %v; want its one text", n, err)
	}
	if n := ackPending("10", []string{itemRowKey(it)}); n != 1 {
		t.Fatalf("the acknowledgement deleted %d copies, want only the live profile's", n)
	}
	if l := append(listPending(refB), listSealed(refB)...); len(l) != 0 {
		t.Fatalf("the live profile's copy outlived its acknowledgement: %v", l)
	}
	if s, p := listSealed(refA), listPending(refA); len(s) != 1 || len(p) != 0 {
		t.Fatalf("the other profile has sealed=%v pending=%v, want its one text sealed", s, p)
	}

	beginNewSession(t, "11")
	if n, err := stageTelInbox(vA, dkA, refA, "11"); n != 1 || err != nil {
		t.Fatalf("the other profile's next sign-in staged %d, %v; want its text", n, err)
	}
	if !mailboxKeys("11")[itemRowKey(it)] {
		t.Fatal("the other profile's text is not in its session's mailbox")
	}
}

// T2: the same profile signs in again under the same uid: its text is staged once.
func TestPendingNewSessionSameProfileStagesOnce(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	const ref = "refNewSessSame"
	v, dk := stageTwo(t, ref, "")
	stageTelInbox(v, dk, ref, "10")
	mustClaim(t, "10")
	beginNewSession(t, "10")
	if n, err := stageTelInbox(v, dk, ref, "10"); n != 2 || err != nil {
		t.Fatalf("staged %d, %v; want each of the two texts once", n, err)
	}
	if got := strings.Count(string(mustClaim(t, "10")), "\n"); got != 2 {
		t.Fatalf("the mailbox holds %d rows, want 2", got)
	}
	if s, p := listSealed(ref), listPending(ref); len(s) != 0 || len(p) != 2 {
		t.Fatalf("sealed=%v pending=%v, want the two copies pending once each", s, p)
	}
}

// The file names the tests below lay down: one tag, distinct random ids, a key hash.
const (
	pnsTag = "00112233445566aa"
	pnsKh  = "ffeeddccbbaa9988"
)

// putInbox writes one file per name into ref's buffer; its content is the name it is written under.
func putInbox(t *testing.T, ref string, names ...string) {
	t.Helper()
	if err := os.MkdirAll(telInboxDir(ref), 0o700); err != nil {
		t.Fatal(err)
	}
	for _, n := range names {
		if err := os.WriteFile(filepath.Join(telInboxDir(ref), n), []byte(n), 0o600); err != nil {
			t.Fatal(err)
		}
	}
}

// inboxFiles is ref's buffer as name -> content.
func inboxFiles(t *testing.T, ref string) map[string]string {
	t.Helper()
	ents, err := os.ReadDir(telInboxDir(ref))
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, e := range ents {
		b, err := os.ReadFile(filepath.Join(telInboxDir(ref), e.Name()))
		if err != nil {
			t.Fatal(err)
		}
		out[e.Name()] = string(b)
	}
	return out
}

func wantInbox(t *testing.T, ref string, want map[string]string) {
	t.Helper()
	if got := inboxFiles(t, ref); !reflect.DeepEqual(got, want) {
		t.Fatalf("the buffer holds %v\nwant %v", got, want)
	}
}

// T3: copies of other uids stay pending, the ones whose uid only starts with the new one's digits included.
func TestPendingNewSessionLeavesOtherUids(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	const ref = "refNewSessUids"
	p10 := "0000000000000001.10." + pnsKh + ".pend"
	p11 := "0000000000000002.11." + pnsKh + ".pend"
	p100 := "0000000000000003.100." + pnsKh + ".pend"
	putInbox(t, ref, p10, p11, p100)
	beginNewSession(t, "10")
	wantInbox(t, ref, map[string]string{"0000000000000001.seal": p10, p11: p11, p100: p100})
}

// T4: a tagged and an untagged copy have exactly the names they had before the hand-over.
func TestPendingNewSessionRestoresTheNames(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	const ref = "refNewSessNames"
	v, dk := stageTwo(t, ref, simTag(iccidX))
	if err := sealItemToInbox(ref, v.TelPub, "", telItem{Kind: "sms", From: "+1", When: 103, Body: "b"}); err != nil {
		t.Fatal(err)
	}
	before := inboxFiles(t, ref)
	if n, err := stageTelInbox(v, dk, ref, "10"); n != 3 || err != nil || len(listSealed(ref)) != 0 {
		t.Fatalf("setup: stage = %d, %v", n, err)
	}
	beginNewSession(t, "10")
	wantInbox(t, ref, before)
}

// T5: a RESUME continues the same session, so its pending copies stay its own.
func TestPendingNewSessionResumeKeepsThem(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	const ref = "refNewSessResume"
	p := pnsTag + ".0000000000000001.10." + pnsKh + ".pend"
	putInbox(t, ref, p)
	if err := beginTelStaging("10", false); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { endTelStaging("10") })
	wantInbox(t, ref, map[string]string{p: p})
}

// T6: whatever has the sealed name already is never overwritten: a file, or a link that points nowhere.
func TestPendingNewSessionNeverOverwrites(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	const ref, refLink = "refNewSessTaken", "refNewSessLink"
	seal := pnsTag + ".0000000000000001.seal"
	p := pnsTag + ".0000000000000001.10." + pnsKh + ".pend"
	putInbox(t, ref, seal, p)
	putInbox(t, refLink, p)
	link := filepath.Join(telInboxDir(refLink), seal)
	if err := os.Symlink("nowhere-to-be-found", link); err != nil {
		t.Fatal(err)
	}
	beginNewSession(t, "10")
	wantInbox(t, ref, map[string]string{seal: seal, p: p})
	if to, err := os.Readlink(link); err != nil || to != "nowhere-to-be-found" || len(listPending(refLink)) != 1 {
		t.Fatalf("the link is %q, %v and the pending copies are %v; want both untouched", to, err, listPending(refLink))
	}
}

// T7: a rename that fails leaves its copy pending, and the next one is still handled.
func TestPendingNewSessionGoesOnAfterAFailure(t *testing.T) {
	useTempInbox(t)
	useTempIngest(t)
	const ref = "refNewSessFail"
	p1 := "0000000000000001.10." + pnsKh + ".pend"
	p2 := "0000000000000002.10." + pnsKh + ".pend"
	putInbox(t, ref, p1, p2)
	old := renamePending
	t.Cleanup(func() { renamePending = old })
	renamePending = func(from, to string) error {
		if filepath.Base(from) == p1 {
			return errors.New("planted")
		}
		return os.Rename(from, to)
	}
	n := 0
	underTelMu(func() { n = releasePendingOf("10") })
	if n != 1 {
		t.Fatalf("renamed %d, want the one that could be", n)
	}
	wantInbox(t, ref, map[string]string{p1: p1, "0000000000000002.seal": p2})
}

// T8: one line with the count and nothing that says whose texts wait; no line, and no error, with nothing to do.
func TestPendingNewSessionLogsOnlyTheCount(t *testing.T) {
	useTempInbox(t)
	const ref1, ref2 = "refNewSessLogOne", "refNewSessLogTwo"
	putInbox(t, ref1, "0000000000000001.10."+pnsKh+".pend", pnsTag+".0000000000000002.10."+pnsKh+".pend")
	putInbox(t, ref2, "0000000000000003.10."+pnsKh+".pend")
	release := func(uid string, want int) string {
		return captureStderr(t, func() {
			if n := releasePendingOf(uid); n != want {
				t.Errorf("releasePendingOf(%q) = %d, want %d", uid, n, want)
			}
		})
	}
	if out := release("", 0); out != "" {
		t.Errorf("an empty uid logged %q", out)
	}
	const want = "[logind] new session: 3 waiting telephony copies got their sealed names back\n"
	if out := release("10", 3); out != want {
		t.Errorf("logged %q\nwant   %q", out, want)
	}
	if out := release("10", 0); out != "" {
		t.Errorf("nothing left to do, but logged %q", out)
	}
	telInboxBase = filepath.Join(telInboxBase, "missing") // useTempInbox puts it back
	if out := release("10", 0); out != "" {
		t.Errorf("a missing inbox logged %q", out)
	}
}

// T9, in the source: an offline sign-in stages nothing, but what arrives in it is acknowledged under its uid, so it
// releases under telMu before its marker names the uid. A RESUME never does.
func TestPendingNewSessionOfflineReleasesBeforeTheMarker(t *testing.T) {
	b, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	body := func(fn string) string { return strings.Join(stripComments(funcBody(t, string(b), fn)), "\n") }
	const call = "\n\tunderTelMu(func() { releasePendingOf(uid) })\n"
	off := body("handleRoamInOffline")
	if strings.Count(off, call) != 1 || strings.Count(off, "releasePendingOf") != 1 {
		t.Fatal("handleRoamInOffline must call releasePendingOf once, under telMu")
	}
	if mark := strings.Index(off, "markRoamSession("); mark < 0 || strings.Index(off, call) > mark {
		t.Fatal("handleRoamInOffline must release the pending copies before the marker names the uid")
	}
	if strings.Contains(body("handleResume"), "releasePendingOf") {
		t.Fatal("handleResume continues the same session: its pending copies are its own")
	}
}
