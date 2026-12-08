package main

// NWP-20261225-08: the calendar's identity, its base table and the #rec size measurement (rec_event.go). The tool's
// output is given as a string; nothing is executed. Every test has its own profile name and, through recBaseEnv
// (rec_base_test.go), its own NOWHERE_STATE and DK resolver.

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// recEventDo runs the verb's event kind on in, through recBaseRun. It returns the exit code and everything written to
// stdout and to stderr.
func recEventDo(t *testing.T, profile, pass, in string) (int, string) {
	t.Helper()
	ef, err := os.CreateTemp(t.TempDir(), "stderr")
	if err != nil {
		t.Fatal(err)
	}
	saved := os.Stderr
	os.Stderr = ef
	var out bytes.Buffer
	rc := recBaseRun([]string{"s3", profile, pass, "event"}, strings.NewReader(in), &out)
	os.Stderr = saved
	ef.Close()
	eb, _ := os.ReadFile(ef.Name())
	return rc, out.String() + string(eb)
}

// recEventOne parses one event line.
func recEventOne(t *testing.T, line string) recEventRow {
	t.Helper()
	rows, _, ok := recEventParse([]byte(line + "\nend 1 0\n"))
	if !ok || len(rows) != 1 {
		t.Fatalf("fixture event line does not parse: %q", line)
	}
	return rows[0]
}

func recEventHexID(dk []byte, r recEventRow) string {
	return hex.EncodeToString(recEventID(mergeKey(dk), r))
}

func recEventHexDigest(dk []byte, r recEventRow) string {
	mk := mergeKey(dk)
	return hex.EncodeToString(recEventDigest(mk, recEventID(mk, r), r))
}

// The fixture's text, each of which no line may hold.
const (
	recEventUID1   = "evt-one@nowhere.test"
	recEventUID2   = "evt-two@nowhere.test"
	recEventUID3   = "evt-gone@nowhere.test"
	recEventTitle  = "Dentist visit"
	recEventTitle2 = "Dentist visit moved"
	recEventPlace  = "Lindenweg 5"
	recEventZone   = "Europe/Berlin"
	recEventRule   = "FREQ=WEEKLY"
	recEventMail   = "guest@example.test"
	recEventGuest  = "A Guest"
)

// recEventLine is an event line: the nineteen fields after `e`, by index 1..19, from the defaults with the given
// fields replaced.
func recEventLine(set map[int]string) string {
	f := []string{"e",
		recSmsHx(recEventUID1), "0", recSmsHx(recEventTitle), recSmsHx(recEventPlace), "x", "1700000000000", "1700003600000",
		"-", recSmsHx(recEventZone), "-", "0", recSmsHx(recEventRule), "-", "-", "-", "0", "?",
		"10:1,30:1", recSmsHx(recEventMail) + ":" + recSmsHx(recEventGuest) + ":1:1:1"}
	for i, v := range set {
		f[i] = v
	}
	return strings.Join(f, "\t")
}

// The fixture: two events kept, one dup of the first (another title), two with no UID (NULL and empty), two deleted
// (1 and NULL), and four synced-account events counted by the tool.
var recEventFixture = recEventLine(nil) + "\n" +
	recEventLine(map[int]string{1: recSmsHx(recEventUID2), 3: "-", 4: "-", 6: "-", 7: "?", 9: "-", 12: "-", 18: ".", 19: "."}) + "\n" +
	recEventLine(map[int]string{3: recSmsHx(recEventTitle2)}) + "\n" +
	recEventLine(map[int]string{1: "-"}) + "\n" +
	recEventLine(map[int]string{1: "x"}) + "\n" +
	recEventLine(map[int]string{1: recSmsHx(recEventUID3), 2: "1"}) + "\n" +
	recEventLine(map[int]string{1: recSmsHx(recEventUID3), 2: "-"}) + "\n" +
	"end 7 4\n"

// TestRecEventIdentity is Z1: an independent vector for one id and one digest, built here byte by byte (class byte,
// length, bytes per field), so a field dropped, reordered or re-encoded fails.
func TestRecEventIdentity(t *testing.T) {
	mk := recSmsMergeKey(t, recBaseDK1)
	mac := func(b []byte) []byte {
		m := hmac.New(sha256.New, mk)
		m.Write(b)
		return m.Sum(nil)[:16]
	}
	// "event" | uid: hex 6162
	id := mac([]byte{'e', 'v', 'e', 'n', 't', 'v', 2, 'a', 'b'})
	att := "61:x:1:2:3" // attendees as printed: email hex 61, name empty, relationship 1, type 2, status 3
	db := append([]byte("eventrec"), id...)
	db = append(db,
		'v', 1, 'T', // title: hex 54
		'n', 0, // eventLocation NULL
		'v', 0, // description empty
		'v', 2, '1', '2', // dtstart "12"
		'q', 0, // dtend a non-integer
		'v', 1, 'P', // duration: hex 50
		'n', 0, // eventTimezone NULL
		'n', 0, // eventEndTimezone NULL
		'v', 1, '1', // allDay "1"
		'v', 1, 'R', // rrule: hex 52
		'n', 0, 'n', 0, 'n', 0, // rdate, exrule, exdate NULL
		'v', 1, '0', // availability "0"
		'v', 2, '-', '3', // accessLevel "-3"
		'v', 3, '5', ':', '1', // reminders as printed
		'v', byte(len(att))) // attendees as printed
	dg := mac(append(db, att...))
	r := recEventOne(t, "e\t6162\t0\t54\t-\tx\t12\t?\t50\t-\t-\t1\t52\t-\t-\t-\t0\t-3\t5:1\t"+att)
	if got := recEventHexID(recBaseDK1, r); got != hex.EncodeToString(id) {
		t.Errorf("the event id does not match the independent vector")
	}
	if got := recEventHexDigest(recBaseDK1, r); got != hex.EncodeToString(dg) {
		t.Errorf("the event digest does not match the independent vector")
	}
	// the UID alone is the identity: another UID, another id; the DK keys it
	if recEventHexID(recBaseDK1, r) == recEventHexID(recBaseDK1, recEventOne(t, "e\t6163\t0\t54\t-\tx\t12\t?\t50\t-\t-\t1\t52\t-\t-\t-\t0\t-3\t5:1\t"+att)) {
		t.Errorf("another UID gave the same id")
	}
	if recEventHexID(recBaseDK1, r) == recEventHexID(recBaseDK2, r) {
		t.Errorf("a different DK gave the same id: the merge key is not from the DK")
	}
}

// TestRecEventEdits is Z2: a title, a reminder or an attendee change moves the digest and never the id; so does every
// other digest field.
func TestRecEventEdits(t *testing.T) {
	a := recEventOne(t, recEventLine(nil))
	edits := map[string]map[int]string{
		"title":          {3: recSmsHx(recEventTitle2)},
		"a reminder":     {18: "10:1,15:1"},
		"no reminder":    {18: "."},
		"an attendee":    {19: recSmsHx(recEventMail) + ":" + recSmsHx(recEventGuest) + ":1:1:2"},
		"no attendee":    {19: "."},
		"location NULL":  {4: "-"},
		"description":    {5: "61"},
		"dtstart":        {6: "1700000000001"},
		"dtend":          {7: "-"},
		"duration":       {8: "50"},
		"timezone":       {9: "x"},
		"end timezone":   {10: "x"},
		"allDay":         {11: "1"},
		"rrule":          {12: "-"},
		"rdate":          {13: "x"},
		"exrule":         {14: "x"},
		"exdate":         {15: "x"},
		"availability":   {16: "1"},
		"accessLevel":    {17: "3"},
		"empty for NULL": {3: "x"},
	}
	for what, set := range edits {
		b := recEventOne(t, recEventLine(set))
		if recEventHexID(recBaseDK1, a) != recEventHexID(recBaseDK1, b) {
			t.Errorf("%s: the edit changed the id", what)
		}
		if recEventHexDigest(recBaseDK1, a) == recEventHexDigest(recBaseDK1, b) {
			t.Errorf("%s: the edit did not change the digest", what)
		}
	}
}

// recEventLoad reads the event table and checks its version and kind.
func recEventLoad(t *testing.T, f string) recBaseTable {
	t.Helper()
	var tb recBaseTable
	if !convergeRead(f, &tb) {
		t.Fatalf("the event table does not read")
	}
	if tb.V != 1 || tb.Kind != "event" {
		t.Errorf("the event table: v %d kind %q", tb.V, tb.Kind)
	}
	return tb
}

// TestRecEventLeftOut is Z3: events with a NULL or empty UID and deleted events are counted and are not in the table;
// a repeated UID keeps the first event.
func TestRecEventLeftOut(t *testing.T) {
	const prof, pass = "reLeftOutProf", "pw-event-leftout"
	recBaseEnv(t, "1", prof, recBaseDK1)
	rc, out := recEventDo(t, prof, pass, recEventFixture)
	if rc != 0 || !strings.HasPrefix(out, "rec base event: rows=2 nouid=2 deleted=2 dup=1 synced=4 ") {
		t.Fatalf("rc %d %q, want rows=2 nouid=2 deleted=2 dup=1 synced=4", rc, out)
	}
	tb := recEventLoad(t, recBaseFile(prof, pass, "event"))
	if len(tb.IDs) != 2 {
		t.Errorf("%d ids, want 2", len(tb.IDs))
	}
	first := recEventOne(t, recEventLine(nil))
	if tb.IDs[recEventHexID(recBaseDK1, first)] != recEventHexDigest(recBaseDK1, first) {
		t.Errorf("the repeated UID: the first event's digest was not kept")
	}
	gone := recEventOne(t, recEventLine(map[int]string{1: recSmsHx(recEventUID3), 2: "0"}))
	if _, in := tb.IDs[recEventHexID(recBaseDK1, gone)]; in {
		t.Errorf("a deleted event is in the table")
	}
	// one event of each kind left out, alone: each count is 1 and the table is empty
	for _, c := range []struct {
		set  map[int]string
		want string
	}{
		{map[int]string{1: "-"}, "nouid=1 deleted=0"},
		{map[int]string{1: "x"}, "nouid=1 deleted=0"},
		{map[int]string{2: "1"}, "nouid=0 deleted=1"},
		{map[int]string{2: "?"}, "nouid=0 deleted=1"},
	} {
		recBaseEnv(t, "1", prof, recBaseDK1)
		rc, out := recEventDo(t, prof, pass, recEventLine(c.set)+"\nend 1 0\n")
		if rc != 0 || !strings.HasPrefix(out, "rec base event: rows=0 "+c.want+" dup=0 synced=0 field_bytes=0 ") {
			t.Errorf("%v: rc %d %q, want rows=0 %s", c.set, rc, out, c.want)
		}
		if tb := recEventLoad(t, recBaseFile(prof, pass, "event")); len(tb.IDs) != 0 {
			t.Errorf("%v: %d ids, want none", c.set, len(tb.IDs))
		}
	}
}

// recEventSeed writes the earlier table and returns its path.
func recEventSeed(t *testing.T, prof, pass string) string {
	t.Helper()
	if rc, out := recEventDo(t, prof, pass, recEventFixture); rc != 0 {
		t.Fatalf("the earlier table: rc %d %q", rc, out)
	}
	f := recBaseFile(prof, pass, "event")
	if _, err := os.Stat(f); err != nil {
		t.Fatalf("the earlier table was not written")
	}
	return f
}

// TestRecEventStrict is Z4: any shape but the contract reads `unread parse` and leaves no table; so do no key and a
// failed write, each with its own word.
func TestRecEventStrict(t *testing.T) {
	const prof, pass = "reStrictProf", "pw-event-strict"
	e := recEventLine(nil)
	cases := map[string]string{
		"no end":                     e + "\n",
		"end without synced":         e + "\nend 1\n",
		"end with a bad synced":      e + "\nend 1 x\n",
		"end with a negative synced": e + "\nend 1 -1\n",
		"end with three words":       e + "\nend 1 0 0\n",
		"end 2 for 1 event":          e + "\nend 2 0\n",
		"end 0 after an event":       e + "\nend 0 0\n",
		"end 1 for 2 events":         e + "\n" + e + "\nend 1 0\n",
		"a ten-digit synced":         e + "\nend 1 1234567890\n",
		"19 fields":                  e[:strings.LastIndex(e, "\t")] + "\nend 1 0\n",
		"21 fields":                  e + "\t.\nend 1 0\n",
		"another kind letter":        "s" + e[1:] + "\nend 1 0\n",
		"a bad hex title":            recEventLine(map[int]string{3: "5"}) + "\nend 1 0\n",
		"an empty title":             recEventLine(map[int]string{3: ""}) + "\nend 1 0\n",
		"a bad integer":              recEventLine(map[int]string{6: "17x"}) + "\nend 1 0\n",
		"a hex deleted":              recEventLine(map[int]string{2: "ab"}) + "\nend 1 0\n",
		"an empty reminders":         recEventLine(map[int]string{18: ""}) + "\nend 1 0\n",
		"a one-part reminder":        recEventLine(map[int]string{18: "10"}) + "\nend 1 0\n",
		"a three-part reminder":      recEventLine(map[int]string{18: "10:1:1"}) + "\nend 1 0\n",
		"a hex reminder":             recEventLine(map[int]string{18: "ab:1"}) + "\nend 1 0\n",
		"an empty reminder token":    recEventLine(map[int]string{18: "10:1,"}) + "\nend 1 0\n",
		"unsorted reminders":         recEventLine(map[int]string{18: "30:1,10:1"}) + "\nend 1 0\n",
		"a four-part attendee":       recEventLine(map[int]string{19: "61:62:1:1"}) + "\nend 1 0\n",
		"a bad hex attendee":         recEventLine(map[int]string{19: "6:62:1:1:1"}) + "\nend 1 0\n",
		"an integer attendee status": recEventLine(map[int]string{19: "61:62:1:1:x"}) + "\nend 1 0\n",
		"unsorted attendees":         recEventLine(map[int]string{19: "62:x:1:1:1,61:x:1:1:1"}) + "\nend 1 0\n",
		"a blank line":               e + "\n\nend 2 0\n",
		"trailing text after end":    e + "\nend 1 0\ntrailing\n",
		"two ends":                   e + "\nend 1 0\nend 1 0\n",
		"a newline alone":            "\n",
	}
	for name, in := range cases {
		recBaseEnv(t, "1", prof, recBaseDK1)
		f := recEventSeed(t, prof, pass)
		rc, out := recEventDo(t, prof, pass, in)
		if rc != 1 || out != "rec base event: unread parse\n" {
			t.Errorf("%s: rc %d %q, want 1 and unread parse", name, rc, out)
		}
		if _, err := os.Stat(f); err == nil {
			t.Errorf("%s: the earlier table was kept", name)
		}
	}
	// over the 64 MiB bound
	recBaseEnv(t, "1", prof, recBaseDK1)
	var out bytes.Buffer
	big := io.LimitReader(recBaseDigitReader{}, recBaseMaxInput+2)
	if rc := recBaseRun([]string{"s3", prof, pass, "event"}, big, &out); rc != 1 || out.String() != "rec base event: unread parse\n" {
		t.Errorf("oversized input: rc %d %q", rc, out.String())
	}
	// no DK, or a resolver panic: unread key, and the earlier table goes
	for what, r := range map[string]func(string, string, string) []byte{
		"no DK":            func(string, string, string) []byte { return nil },
		"a resolver panic": func(string, string, string) []byte { panic("store key " + prof) },
	} {
		recBaseEnv(t, "1", prof, recBaseDK1)
		f := recEventSeed(t, prof, pass)
		recBaseResolveDK = r
		if rc, out := recEventDo(t, prof, pass, recEventFixture); rc != 1 || out != "rec base event: unread key\n" {
			t.Errorf("%s: rc %d %q, want 1 and unread key", what, rc, out)
		}
		if _, err := os.Stat(f); err == nil {
			t.Errorf("%s: the earlier table was kept", what)
		}
	}
	// the write fails (a non-empty directory where the table goes)
	recBaseEnv(t, "1", prof, recBaseDK1)
	f := recBaseFile(prof, pass, "event")
	if err := os.MkdirAll(filepath.Join(f, "block"), 0o700); err != nil {
		t.Fatal(err)
	}
	if rc, out := recEventDo(t, prof, pass, recEventFixture); rc != 1 || out != "rec base event: unread write\n" {
		t.Errorf("a failed write: rc %d %q, want 1 and unread write alone", rc, out)
	}
}

// TestRecEventOff is Z5: with NOWHERE_CONVERGE unset, 0 or another word, the event kind reads nothing, resolves
// nothing, writes nothing and prints nothing.
func TestRecEventOff(t *testing.T) {
	const prof, pass = "reOffProf", "pw-event-off"
	for _, mode := range []string{"", "0", "yes"} {
		calls := recBaseEnv(t, mode, prof, recBaseDK1)
		if mode == "" {
			os.Unsetenv("NOWHERE_CONVERGE")
		}
		sum := filepath.Join(t.TempDir(), "signin-summary.14")
		t.Setenv("NOWHERE_SIGNIN_SUMMARY", sum)
		in := &recBaseCountingReader{}
		var out bytes.Buffer
		if rc := recBaseRun([]string{"s3", prof, pass, "event"}, in, &out); rc != 0 {
			t.Errorf("mode %q: rc %d, want 0", mode, rc)
		}
		if in.read || *calls != 0 || out.Len() != 0 {
			t.Errorf("mode %q: read stdin %v, resolved %d, printed %q", mode, in.read, *calls, out.String())
		}
		if ents, _ := os.ReadDir(os.Getenv("NOWHERE_STATE")); len(ents) != 0 {
			t.Errorf("mode %q: the state dir holds %d entries, want none", mode, len(ents))
		}
		if _, err := os.Stat(sum); err == nil {
			t.Errorf("mode %q: the summary was written", mode)
		}
	}
}

// TestRecEventRun is Z6: the verb's event kind writes the table, the measurement line and the summary line, which
// signinSummaryStatus reads into the signin_recbase_event_* keys.
func TestRecEventRun(t *testing.T) {
	const prof, pass = "reRunProf", "pw-event-run"
	recBaseEnv(t, "measure", prof, recBaseDK1)
	sum := filepath.Join(t.TempDir(), "signin-summary.15")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", sum)
	rc, out := recEventDo(t, prof, pass, recEventFixture)
	if rc != 0 {
		t.Fatalf("rc %d %q, want 0", rc, out)
	}
	f := recBaseFile(prof, pass, "event")
	if filepath.Dir(f) != filepath.Join(convergeDir(), "rec") || f == recBaseFile(prof, pass, "sms") || f == recBaseFile(prof, pass, "call") {
		t.Errorf("the event table is not its own file under convergeDir()/rec")
	}
	st, err := os.Stat(f)
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != 0o600 {
		t.Errorf("the table's mode is %v, want 0600", st.Mode().Perm())
	}
	// field_bytes over the two kept events. The first: uid 20, deleted 1, title 13, place 11, description 0, dtstart 13,
	// dtend 13, duration 0, zone 13, end zone 0, allDay 1, rrule 11, rdate/exrule/exdate 0, availability 1, accessLevel
	// 0, reminders 9 ("10:1,30:1"), attendees as printed. The second: uid 20, deleted 1, title 0, place 0, description
	// 0, dtstart 0, dtend 0, duration 0, zone 0, end zone 0, allDay 1, rrule 0, availability 1, reminders 1, attendees 1.
	att := len(recSmsHx(recEventMail) + ":" + recSmsHx(recEventGuest) + ":1:1:1")
	fb := (20 + 1 + 13 + 11 + 13 + 13 + 13 + 1 + 11 + 1 + 9 + att) + (20 + 1 + 1 + 1 + 1 + 1)
	l := "rows=2 nouid=2 deleted=2 dup=1 synced=4 field_bytes=" + strconv.Itoa(fb) + " table_bytes=" + strconv.FormatInt(st.Size(), 10)
	if want := "rec base event: " + l + "\n"; out != want {
		t.Errorf("the line %q, want %q", out, want)
	}
	tb := recEventLoad(t, f)
	lines := strings.Split(recEventFixture, "\n")
	for _, i := range []int{0, 1} {
		r := recEventOne(t, lines[i])
		if tb.IDs[recEventHexID(recBaseDK1, r)] != recEventHexDigest(recBaseDK1, r) {
			t.Errorf("event %d's id or digest is not in the table", i)
		}
	}
	b, err := os.ReadFile(sum)
	if err != nil {
		t.Fatal(err)
	}
	if want := "v=1 recbase kind=event " + l + "\n"; string(b) != want {
		t.Errorf("the summary %q, want %q", b, want)
	}
	got := signinSummaryStatus(sum)
	want := map[string]string{
		"signin_recbase_event_rows": "2", "signin_recbase_event_nouid": "2", "signin_recbase_event_deleted": "2",
		"signin_recbase_event_dup": "1", "signin_recbase_event_synced": "4",
		"signin_recbase_event_field_bytes": strconv.Itoa(fb), "signin_recbase_event_table_bytes": strconv.FormatInt(st.Size(), 10),
	}
	if len(got) != len(want) {
		t.Errorf("%d summary keys %v, want %v", len(got), got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	// two phones on one profile: the same table, byte for byte
	tb1, _ := os.ReadFile(f)
	recBaseEnv(t, "1", prof, recBaseDK1)
	if rc, out := recEventDo(t, prof, pass, recEventFixture); rc != 0 {
		t.Fatalf("the second phone: rc %d %q", rc, out)
	}
	if tb2, _ := os.ReadFile(recBaseFile(prof, pass, "event")); !bytes.Equal(tb1, tb2) {
		t.Errorf("two phones on one profile wrote different tables")
	}
	// no local event: an empty table, the synced count still read
	recBaseEnv(t, "1", prof, recBaseDK1)
	if rc, out := recEventDo(t, prof, pass, "end 0 9\n"); rc != 0 ||
		!strings.HasPrefix(out, "rec base event: rows=0 nouid=0 deleted=0 dup=0 synced=9 field_bytes=0 table_bytes=") {
		t.Errorf("no local event: rc %d %q", rc, out)
	} else if tb := recEventLoad(t, recBaseFile(prof, pass, "event")); len(tb.IDs) != 0 {
		t.Errorf("no local event: %d ids", len(tb.IDs))
	}
	// the call and sms kinds are unchanged beside it; another kind is refused with the usage line
	recBaseEnv(t, "1", prof, recBaseDK1)
	if rc, out := recBaseDo(t, prof, pass, recBaseThree); rc != 0 || !strings.HasPrefix(out, "rec base call: rows=3 dup=0 field_bytes=66 ") {
		t.Errorf("kind call: rc %d %q", rc, out)
	}
	if rc, out := recSmsDo(t, prof, pass, recSmsFixture); rc != 0 || !strings.HasPrefix(out, "rec base sms: rows=3 dup=1 field_bytes=126 ") {
		t.Errorf("kind sms: rc %d %q", rc, out)
	}
	var o bytes.Buffer
	if rc := recBaseRun([]string{"s3", prof, pass, "events"}, strings.NewReader(recEventFixture), &o); rc != 2 ||
		o.String() != "rec base: refused (usage: rec-base <store> <profile> <pass> <call|sms|contact|event>)\n" {
		t.Errorf("kind events: rc %d %q, want 2 and the usage line", rc, o.String())
	}
}

// TestRecEventEmpty is Z7: an empty stdin reads `unread empty`, resolves no key and removes the earlier table.
func TestRecEventEmpty(t *testing.T) {
	const prof, pass = "reEmptyProf", "pw-event-empty"
	for _, mode := range []string{"measure", "1"} {
		calls := recBaseEnv(t, mode, prof, recBaseDK1)
		f := recEventSeed(t, prof, pass)
		before := *calls
		rc, out := recEventDo(t, prof, pass, "")
		if rc != 1 || out != "rec base event: unread empty\n" {
			t.Errorf("%s: empty input: rc %d %q, want 1 and unread empty", mode, rc, out)
		}
		if *calls != before {
			t.Errorf("%s: empty input resolved a key %d time(s)", mode, *calls-before)
		}
		if _, err := os.Stat(f); err == nil {
			t.Errorf("%s: empty input: the earlier table was kept", mode)
		}
	}
}

// TestRecEventNoNames is Z8: no line holds a title, a UID, a place, an address, a name, an identity, a digest, the
// profile, the passphrase or a path.
func TestRecEventNoNames(t *testing.T) {
	const prof, pass = "reNoNamesProfile", "pw-event-nonames-secret"
	recBaseEnv(t, "1", prof, recBaseDK1)
	sum := filepath.Join(t.TempDir(), "signin-summary.16")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", sum)
	_, okOut := recEventDo(t, prof, pass, recEventFixture)
	tb := recEventLoad(t, recBaseFile(prof, pass, "event"))
	forbidden := []string{prof, pass, recBaseFile(prof, pass, "event")}
	for _, s := range []string{recEventUID1, recEventUID2, recEventUID3, recEventTitle, recEventTitle2, recEventPlace,
		recEventZone, recEventRule, recEventMail, recEventGuest} {
		forbidden = append(forbidden, s, recSmsHx(s), strings.ToUpper(recSmsHx(s)))
	}
	for id, dg := range tb.IDs {
		forbidden = append(forbidden, id, dg)
	}
	sb, _ := os.ReadFile(sum)
	_, parseOut := recEventDo(t, prof, pass, strings.TrimSuffix(recEventFixture, "end 7 4\n")) // no end: unread parse
	_, keyOut := recEventDo(t, prof+"x", pass, recEventFixture)                                // another profile: unread key
	_, refOut := recEventDo(t, prof+"#de", pass, recEventFixture)                              // scoped: refused
	for what, text := range map[string]string{"the success line": okOut, "the unread parse line": parseOut,
		"the unread key line": keyOut, "the refusal": refOut, "the summary": string(sb)} {
		for _, f := range forbidden {
			if strings.Contains(text, f) {
				t.Errorf("%s holds a title, UID, place, address, id, digest, profile or path: %q", what, text)
			}
		}
	}
}
