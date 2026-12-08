package main

// NWP-20261225-06: the contacts C1 identity, its base table and the #rec size measurement (rec_contact.go). The tool's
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

// recContactDo runs the verb's contact kind on in, through recBaseRun. It returns the exit code and everything written
// to stdout and to stderr.
func recContactDo(t *testing.T, profile, pass, in string) (int, string) {
	t.Helper()
	ef, err := os.CreateTemp(t.TempDir(), "stderr")
	if err != nil {
		t.Fatal(err)
	}
	saved := os.Stderr
	os.Stderr = ef
	var out bytes.Buffer
	rc := recBaseRun([]string{"s3", profile, pass, "contact"}, strings.NewReader(in), &out)
	os.Stderr = saved
	ef.Close()
	eb, _ := os.ReadFile(ef.Name())
	return rc, out.String() + string(eb)
}

// recContactHexID is a nid's identity under dk, through recContactID.
func recContactHexID(dk []byte, nid string) string {
	return hex.EncodeToString(recContactID(mergeKey(dk), []byte(nid)))
}

// The fixture's Nowhere ids, as their decoded bytes.
const (
	recContactNidA = "nowhere-contact-id-alpha"
	recContactNidB = "nowhere-contact-id-bravo"
	recContactNidC = "nowhere-contact-id-charlie"
)

// recContactFixture: two kept, two unminted (`-`, `x`), one multi, one deleted, and a dup of the first (another
// version, other bytes) with the first kept. field_bytes = 120 + 40 = 160.
var recContactFixture = "c\t" + recSmsHx(recContactNidA) + "\t5\t0\t3\t120\n" +
	"c\t" + recSmsHx(recContactNidB) + "\t2\t0\t1\t40\n" +
	"c\t-\t1\t0\t2\t50\n" +
	"c\tx\t1\t0\t2\t51\n" +
	"c\t+\t3\t0\t4\t60\n" +
	"c\t" + recSmsHx(recContactNidC) + "\t7\t1\t2\t70\n" +
	"c\t" + recSmsHx(recContactNidA) + "\t9\t0\t3\t999\n" +
	"end 7 4\n"

// TestRecContactIdentity is Q1: an independent vector for one identity, built here byte by byte (the domain, the class
// byte, the length, the bytes), so a nid dropped, re-framed or re-encoded fails.
func TestRecContactIdentity(t *testing.T) {
	mk := recSmsMergeKey(t, recBaseDK1)
	m := hmac.New(sha256.New, mk)
	m.Write(append([]byte("contact"), 'v', 3, 0xab, 0xcd, 0xef)) // nid: hex abcdef
	want := hex.EncodeToString(m.Sum(nil)[:16])
	rows, _, ok := recContactParse([]byte("c\tabcdef\t1\t0\t0\t0\nend 1 0\n"))
	if !ok || len(rows) != 1 {
		t.Fatalf("the fixture row does not parse")
	}
	tb, _ := recContactBuildBase(mergeKey(recBaseDK1), rows)
	if _, held := tb.IDs[want]; !held || len(tb.IDs) != 1 {
		t.Errorf("the contact id does not match the independent vector")
	}
	if recContactHexID(recBaseDK1, "\xab\xcd\xef") != want {
		t.Errorf("recContactID does not match the independent vector")
	}
	if recContactHexID(recBaseDK1, "\xab\xcd\xef") == recContactHexID(recBaseDK2, "\xab\xcd\xef") {
		t.Errorf("a different DK gave the same id: the merge key is not from the DK")
	}
	if recContactHexID(recBaseDK1, "\xab\xcd\xef") == recContactHexID(recBaseDK1, "\xab\xcd\xee") {
		t.Errorf("another nid gave the same id")
	}
}

// TestRecContactVersion is Q2: a version change moves the value, never the id.
func TestRecContactVersion(t *testing.T) {
	mk := mergeKey(recBaseDK1)
	build := func(in string) recBaseTable {
		rows, _, ok := recContactParse([]byte(in))
		if !ok {
			t.Fatalf("%q does not parse", in)
		}
		tb, _ := recContactBuildBase(mk, rows)
		return tb
	}
	a := build("c\tabcdef\t4\t0\t1\t10\nend 1 0\n")
	b := build("c\tabcdef\t5\t0\t1\t10\nend 1 0\n")
	id := recContactHexID(recBaseDK1, "\xab\xcd\xef")
	if len(a.IDs) != 1 || len(b.IDs) != 1 || a.IDs[id] != "4" || b.IDs[id] != "5" {
		t.Errorf("a version change: %v then %v, want one id, its value 4 then 5", a.IDs, b.IDs)
	}
	if c := build("c\tabcdef\t-\t0\t1\t10\nend 1 0\n"); c.IDs[id] != "-" {
		t.Errorf("a NULL version: value %q, want - as printed", c.IDs[id])
	}
}

// TestRecContactLeftOut is Q3: `-`, `x`, `+` and deleted rows and a repeated id are counted and absent from the table;
// a row that meets two conditions counts once, in the order unminted, multi, deleted, dup.
func TestRecContactLeftOut(t *testing.T) {
	mk := mergeKey(recBaseDK1)
	rows, synced, ok := recContactParse([]byte(recContactFixture))
	if !ok || len(rows) != 7 || synced != 4 {
		t.Fatalf("the fixture: ok %v, %d rows, synced %d", ok, len(rows), synced)
	}
	tb, c := recContactBuildBase(mk, rows)
	if c.unminted != 2 || c.multi != 1 || c.deleted != 1 || c.dup != 1 || c.fieldBytes != 160 {
		t.Errorf("counts %+v, want unminted 2 multi 1 deleted 1 dup 1 fieldBytes 160", c)
	}
	idA, idB, idC := recContactHexID(recBaseDK1, recContactNidA), recContactHexID(recBaseDK1, recContactNidB),
		recContactHexID(recBaseDK1, recContactNidC)
	if len(tb.IDs) != 2 || tb.IDs[idA] != "5" || tb.IDs[idB] != "2" {
		t.Errorf("the table %v, want the first A (version 5) and B (version 2) alone", tb.IDs)
	}
	if _, held := tb.IDs[idC]; held {
		t.Errorf("the deleted row is in the table")
	}
	for k := range tb.IDs {
		if k != idA && k != idB {
			t.Errorf("the table holds an id of a left-out row")
		}
	}
	// overlaps: each row counts once
	for in, want := range map[string]recContactCounts{
		"c\t-\t1\t1\t1\t5\nend 1 0\n":                                      {unminted: 1},
		"c\tx\t1\t?\t1\t5\nend 1 0\n":                                      {unminted: 1},
		"c\t+\t1\t1\t1\t5\nend 1 0\n":                                      {multi: 1},
		"c\tabcdef\t1\t-\t1\t5\nend 1 0\n":                                 {deleted: 1},
		"c\tabcdef\t1\t0\t1\t5\nc\tabcdef\t2\t1\t1\t6\nend 2 0\n":          {deleted: 1, fieldBytes: 5},
		"c\tabcdef\t1\t1\t1\t5\nc\tabcdef\t2\t0\t1\t6\nend 2 0\n":          {deleted: 1, fieldBytes: 6},
		"c\tabcdef\t1\t0\t1\t5\nc\tabcdef\t2\t0\t1\t6\nend 2 0\n":          {dup: 1, fieldBytes: 5},
		"c\tabcdef\t1\t0\t1\t5\nc\tabcdee\t2\t0\t1\t6\nend 2 0\n":          {fieldBytes: 11},
		"c\t+\t1\t0\t1\t5\nc\t-\t1\t0\t1\t6\nc\tab\t1\t0\t1\t7\nend 3 9\n": {multi: 1, unminted: 1, fieldBytes: 7},
	} {
		rows, _, ok := recContactParse([]byte(in))
		if !ok {
			t.Fatalf("%q does not parse", in)
		}
		if _, got := recContactBuildBase(mk, rows); got != want {
			t.Errorf("%q: counts %+v, want %+v", in, got, want)
		}
	}
}

// recContactSeed writes the earlier table and returns its path.
func recContactSeed(t *testing.T, prof, pass string) string {
	t.Helper()
	if rc, out := recContactDo(t, prof, pass, recContactFixture); rc != 0 {
		t.Fatalf("the earlier table: rc %d %q", rc, out)
	}
	f := recBaseFile(prof, pass, "contact")
	if _, err := os.Stat(f); err != nil {
		t.Fatalf("the earlier table was not written")
	}
	return f
}

// TestRecContactStrict is Q4: any shape but the contract reads `unread parse` and leaves no table; so do no key and a
// failed write, each with its own word.
func TestRecContactStrict(t *testing.T) {
	const prof, pass = "rcStrictProf", "pw-contact-strict"
	c := "c\tabcdef\t1\t0\t1\t5"
	cases := map[string]string{
		"no end":                    c + "\n",
		"a five-field row":          "c\tabcdef\t1\t0\t1\nend 1 0\n",
		"a seven-field row":         c + "\t0\nend 1 0\n",
		"a bad letter":              "s" + c[1:] + "\nend 1 0\n",
		"a kind word":               "contact" + c[1:] + "\nend 1 0\n",
		"end 1 for 2 rows":          c + "\n" + c + "\nend 1 0\n",
		"end 2 for 1 row":           c + "\nend 2 0\n",
		"end 0 after a row":         c + "\nend 0 0\n",
		"end without synced":        c + "\nend 1\n",
		"end with a fourth field":   c + "\nend 1 0 0\n",
		"a negative synced":         c + "\nend 1 -1\n",
		"a NULL synced":             c + "\nend 1 -\n",
		"end without count":         c + "\nend \n",
		"a tab in end":              c + "\nend\t1\t0\n",
		"upper-case hex":            "c\tABCDEF\t1\t0\t1\t5\nend 1 0\n",
		"odd hex":                   "c\tabcde\t1\t0\t1\t5\nend 1 0\n",
		"an empty nid":              "c\t\t1\t0\t1\t5\nend 1 0\n",
		"two pluses":                "c\t++\t1\t0\t1\t5\nend 1 0\n",
		"a bad version":             "c\tabcdef\t1a\t0\t1\t5\nend 1 0\n",
		"an empty deleted":          "c\tabcdef\t1\t\t1\t5\nend 1 0\n",
		"a NULL rows":               "c\tabcdef\t1\t0\t-\t5\nend 1 0\n",
		"a negative bytes":          "c\tabcdef\t1\t0\t1\t-5\nend 1 0\n",
		"a non-integer bytes":       "c\tabcdef\t1\t0\t1\t?\nend 1 0\n",
		"a nineteen-digit bytes":    "c\tabcdef\t1\t0\t1\t1234567890123456789\nend 1 0\n",
		"a blank line":              c + "\n\nend 2 0\n",
		"trailing text after end":   c + "\nend 1 0\ntrailing\n",
		"two ends":                  c + "\nend 1 0\nend 1 0\n",
		"a newline alone":           "\n",
		"a call row":                "3135\t1\t2\t1\t0\t1\nend 1 0\n",
		"the sms tool's end line":   c + "\nend 1\n",
		"a space-separated c line":  "c abcdef 1 0 1 5\nend 1 0\n",
		"a trailing tab on the row": c + "\t\nend 1 0\n",
	}
	for name, in := range cases {
		recBaseEnv(t, "1", prof, recBaseDK1)
		f := recContactSeed(t, prof, pass)
		rc, out := recContactDo(t, prof, pass, in)
		if rc != 1 || out != "rec base contact: unread parse\n" {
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
	if rc := recBaseRun([]string{"s3", prof, pass, "contact"}, big, &out); rc != 1 || out.String() != "rec base contact: unread parse\n" {
		t.Errorf("oversized input: rc %d %q", rc, out.String())
	}
	// no DK, or a resolver panic: unread key, and the earlier table goes
	for what, r := range map[string]func(string, string, string) []byte{
		"no DK":            func(string, string, string) []byte { return nil },
		"a resolver panic": func(string, string, string) []byte { panic("store key " + prof) },
	} {
		recBaseEnv(t, "1", prof, recBaseDK1)
		f := recContactSeed(t, prof, pass)
		recBaseResolveDK = r
		if rc, out := recContactDo(t, prof, pass, recContactFixture); rc != 1 || out != "rec base contact: unread key\n" {
			t.Errorf("%s: rc %d %q, want 1 and unread key", what, rc, out)
		}
		if _, err := os.Stat(f); err == nil {
			t.Errorf("%s: the earlier table was kept", what)
		}
	}
	// the write fails (a non-empty directory where the table goes)
	recBaseEnv(t, "1", prof, recBaseDK1)
	f := recBaseFile(prof, pass, "contact")
	if err := os.MkdirAll(filepath.Join(f, "block"), 0o700); err != nil {
		t.Fatal(err)
	}
	if rc, out := recContactDo(t, prof, pass, recContactFixture); rc != 1 || out != "rec base contact: unread write\n" {
		t.Errorf("a failed write: rc %d %q, want 1 and unread write alone", rc, out)
	}
}

// TestRecContactOff is Q5: with NOWHERE_CONVERGE unset or 0, the contact kind reads nothing, resolves nothing, writes
// nothing and prints nothing.
func TestRecContactOff(t *testing.T) {
	const prof, pass = "rcOffProf", "pw-contact-off"
	for _, mode := range []string{"", "0", "yes"} {
		calls := recBaseEnv(t, mode, prof, recBaseDK1)
		if mode == "" {
			os.Unsetenv("NOWHERE_CONVERGE")
		}
		sum := filepath.Join(t.TempDir(), "signin-summary.21")
		t.Setenv("NOWHERE_SIGNIN_SUMMARY", sum)
		in := &recBaseCountingReader{}
		var out bytes.Buffer
		if rc := recBaseRun([]string{"s3", prof, pass, "contact"}, in, &out); rc != 0 {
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

// TestRecContactRun is Q6: the verb's contact kind writes the table and the measurement line, and the summary gets the
// line, which signinSummaryStatus reads.
func TestRecContactRun(t *testing.T) {
	const prof, pass = "rcRunProf", "pw-contact-run"
	recBaseEnv(t, "measure", prof, recBaseDK1)
	sum := filepath.Join(t.TempDir(), "signin-summary.22")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", sum)
	rc, out := recContactDo(t, prof, pass, recContactFixture)
	if rc != 0 {
		t.Fatalf("rc %d %q, want 0", rc, out)
	}
	f := recBaseFile(prof, pass, "contact")
	if filepath.Dir(f) != filepath.Join(convergeDir(), "rec") || f == recBaseFile(prof, pass, "sms") || f == recBaseFile(prof, pass, "call") {
		t.Errorf("the table is not its own file under convergeDir()/rec")
	}
	st, err := os.Stat(f)
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != 0o600 {
		t.Errorf("the table's mode is %v, want 0600", st.Mode().Perm())
	}
	tbs := strconv.FormatInt(st.Size(), 10)
	l := "rows=7 unminted=2 multi=1 deleted=1 dup=1 synced=4 field_bytes=160 table_bytes=" + tbs
	if want := "rec base contact: " + l + "\n"; out != want {
		t.Errorf("the line %q, want %q", out, want)
	}
	raw, _ := os.ReadFile(f)
	want := `{"v":1,"kind":"contact","ids":{`
	if !bytes.HasPrefix(raw, []byte(want)) {
		t.Errorf("the table starts %q, want %q", raw, want)
	}
	tb := recSmsLoad(t, f, "contact")
	if len(tb.IDs) != 2 || tb.IDs[recContactHexID(recBaseDK1, recContactNidA)] != "5" || tb.IDs[recContactHexID(recBaseDK1, recContactNidB)] != "2" {
		t.Errorf("the table %v, want A at 5 and B at 2", tb.IDs)
	}
	b, err := os.ReadFile(sum)
	if err != nil {
		t.Fatal(err)
	}
	if want := "v=1 recbase kind=contact " + l + "\n"; string(b) != want {
		t.Errorf("the summary %q, want %q", b, want)
	}
	got := signinSummaryStatus(sum)
	wantKeys := map[string]string{
		"signin_recbase_contact_rows": "7", "signin_recbase_contact_unminted": "2", "signin_recbase_contact_multi": "1",
		"signin_recbase_contact_deleted": "1", "signin_recbase_contact_dup": "1", "signin_recbase_contact_synced": "4",
		"signin_recbase_contact_field_bytes": "160", "signin_recbase_contact_table_bytes": tbs,
	}
	if len(got) != len(wantKeys) {
		t.Errorf("%d summary keys %v, want %v", len(got), got, wantKeys)
	}
	for k, v := range wantKeys {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	// two phones on one profile: the same table, byte for byte
	recBaseEnv(t, "1", prof, recBaseDK1)
	if rc, out := recContactDo(t, prof, pass, recContactFixture); rc != 0 {
		t.Fatalf("the second phone: rc %d %q", rc, out)
	}
	if raw2, _ := os.ReadFile(recBaseFile(prof, pass, "contact")); !bytes.Equal(raw, raw2) {
		t.Errorf("two phones on one profile wrote different tables")
	}
	// no local raw contact: an empty table
	recBaseEnv(t, "1", prof, recBaseDK1)
	if rc, out := recContactDo(t, prof, pass, "end 0 12\n"); rc != 0 ||
		!strings.HasPrefix(out, "rec base contact: rows=0 unminted=0 multi=0 deleted=0 dup=0 synced=12 field_bytes=0 table_bytes=") {
		t.Errorf("end 0 12: rc %d %q", rc, out)
	}
	if tb := recSmsLoad(t, recBaseFile(prof, pass, "contact"), "contact"); len(tb.IDs) != 0 {
		t.Errorf("end 0 12: the table holds %d ids", len(tb.IDs))
	}
	// the other kinds are unchanged beside it; another kind is still refused
	recBaseEnv(t, "1", prof, recBaseDK1)
	if rc, out := recBaseDo(t, prof, pass, recBaseThree); rc != 0 || !strings.HasPrefix(out, "rec base call: rows=3 dup=0 field_bytes=66 ") {
		t.Errorf("kind call: rc %d %q", rc, out)
	}
	if rc, out := recSmsDo(t, prof, pass, recSmsFixture); rc != 0 || !strings.HasPrefix(out, "rec base sms: rows=3 dup=1 ") {
		t.Errorf("kind sms: rc %d %q", rc, out)
	}
	var o bytes.Buffer
	if rc := recBaseRun([]string{"s3", prof, pass, "contacts"}, strings.NewReader(recContactFixture), &o); rc != 2 ||
		!strings.HasPrefix(o.String(), "rec base: refused (usage: rec-base <store> <profile> <pass> <call|sms|contact") {
		t.Errorf("kind contacts: rc %d %q, want 2 and the usage line", rc, o.String())
	}
}

// TestRecContactEmpty is Q7: an empty stdin reads `unread empty`, resolves no key and removes the earlier table.
func TestRecContactEmpty(t *testing.T) {
	const prof, pass = "rcEmptyProf", "pw-contact-empty"
	for _, mode := range []string{"measure", "1"} {
		calls := recBaseEnv(t, mode, prof, recBaseDK1)
		f := recContactSeed(t, prof, pass)
		before := *calls
		rc, out := recContactDo(t, prof, pass, "")
		if rc != 1 || out != "rec base contact: unread empty\n" {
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

// TestRecContactNoNames is Q8: no line holds a Nowhere id, an identity, a version, the profile, the passphrase or a
// path.
func TestRecContactNoNames(t *testing.T) {
	const prof, pass = "rcNoNamesProfile", "pw-contact-nonames-secret"
	recBaseEnv(t, "1", prof, recBaseDK1)
	sum := filepath.Join(t.TempDir(), "signin-summary.23")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", sum)
	_, okOut := recContactDo(t, prof, pass, recContactFixture)
	tb := recSmsLoad(t, recBaseFile(prof, pass, "contact"), "contact")
	forbidden := []string{prof, pass, recBaseFile(prof, pass, "contact"), filepath.Dir(recBaseFile(prof, pass, "contact"))}
	for _, s := range []string{recContactNidA, recContactNidB, recContactNidC} {
		forbidden = append(forbidden, s, recSmsHx(s), strings.ToUpper(recSmsHx(s)))
	}
	for id := range tb.IDs {
		forbidden = append(forbidden, id, id[:16])
	}
	sb, _ := os.ReadFile(sum)
	_, parseOut := recContactDo(t, prof, pass, strings.TrimSuffix(recContactFixture, "end 7 4\n")) // no end: unread parse
	_, keyOut := recContactDo(t, prof+"x", pass, recContactFixture)                                // another profile: unread key
	_, refOut := recContactDo(t, prof+"#de", pass, recContactFixture)                              // scoped: refused
	for what, text := range map[string]string{"the success line": okOut, "the unread parse line": parseOut,
		"the unread key line": keyOut, "the refusal": refOut, "the summary": string(sb)} {
		if text == "" {
			t.Errorf("%s is empty", what)
		}
		for _, f := range forbidden {
			if strings.Contains(text, f) {
				t.Errorf("%s holds a nid, an id, a profile or a path: %q", what, text)
			}
		}
	}
}
