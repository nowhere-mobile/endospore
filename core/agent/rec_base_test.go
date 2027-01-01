package main

// NWP-20261217-05: the call log's K2 identity, its base table and the #rec size measurement (rec_base.go). The tool's
// output is given as a string; nothing is executed. Every test has its own profile name and its own NOWHERE_STATE.

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"golang.org/x/crypto/hkdf"
)

// recBaseEnv sets the flag and a fresh state dir, clears the summary path and replaces the DK resolver with one that
// answers dk for profile and nil for any other. It returns the number of resolver calls so far.
func recBaseEnv(t *testing.T, mode, profile string, dk []byte) *int {
	t.Helper()
	t.Setenv("NOWHERE_CONVERGE", mode)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", "")
	calls := new(int)
	old := recBaseResolveDK
	recBaseResolveDK = func(base, name, pass string) []byte {
		*calls++
		if name == profile {
			return dk
		}
		return nil
	}
	t.Cleanup(func() { recBaseResolveDK = old })
	return calls
}

// recBaseDo runs the verb on in. It returns the exit code and everything written to stdout and to stderr.
func recBaseDo(t *testing.T, profile, pass, in string) (int, string) {
	t.Helper()
	ef, err := os.CreateTemp(t.TempDir(), "stderr")
	if err != nil {
		t.Fatal(err)
	}
	saved := os.Stderr
	os.Stderr = ef
	var out bytes.Buffer
	rc := recBaseRun([]string{"s3", profile, pass, "call"}, strings.NewReader(in), &out)
	os.Stderr = saved
	ef.Close()
	eb, _ := os.ReadFile(ef.Name())
	return rc, out.String() + string(eb)
}

func recBaseRow(t *testing.T, line string) recCallRow {
	t.Helper()
	rows, ok := parseCallRows([]byte(line + "\nend 1\n"))
	if !ok || len(rows) != 1 {
		t.Fatalf("fixture row does not parse: %q", line)
	}
	return rows[0]
}

func recBaseID(dk []byte, r recCallRow) string { return hex.EncodeToString(callID(mergeKey(dk), r)) }

func recBaseDigest(dk []byte, r recCallRow) string {
	mk := mergeKey(dk)
	return hex.EncodeToString(recDigest(mk, callID(mk, r), r))
}

func recBaseLoad(t *testing.T, f string) recBaseTable {
	t.Helper()
	var tb recBaseTable
	if !convergeRead(f, &tb) {
		t.Fatalf("the base table does not read")
	}
	return tb
}

var (
	recBaseDK1 = bytes.Repeat([]byte{0x11}, 32)
	recBaseDK2 = bytes.Repeat([]byte{0x22}, 32)
)

const recBaseThree = "3135353530313031\t1700000000000\t42\t1\t0\t1\n" +
	"3135353530313032\t1700000100000\t0\t3\t1\t0\n" +
	"-\t1700000200000\t7\t2\t-\t?\n" +
	"end 3\n"

func TestRecBaseIdentity(t *testing.T) {
	r := recBaseRow(t, "3135353530313031\t1700000000000\t42\t1\t0\t1")
	if a, b := recBaseID(recBaseDK1, r), recBaseID(recBaseDK1, r); a != b {
		t.Errorf("same fields, same DK: ids differ on two runs")
	}
	if recBaseID(recBaseDK1, r) == recBaseID(recBaseDK2, r) {
		t.Errorf("a different DK gave the same id: the merge key is not from the DK")
	}
	// the length framing: "12","3" and "1","23" never frame alike
	if recBaseID(recBaseDK1, recBaseRow(t, "x\t12\t3\t1\t0\t0")) == recBaseID(recBaseDK1, recBaseRow(t, "x\t1\t23\t1\t0\t0")) {
		t.Errorf("date 12 duration 3 and date 1 duration 23 gave one id: the fields are not length-framed")
	}
	// a NULL number and an empty one
	if recBaseID(recBaseDK1, recBaseRow(t, "-\t5\t6\t1\t0\t0")) == recBaseID(recBaseDK1, recBaseRow(t, "x\t5\t6\t1\t0\t0")) {
		t.Errorf("a NULL number and an empty number gave one id")
	}
	// a NULL and a non-integer field
	if recBaseID(recBaseDK1, recBaseRow(t, "x\t-\t6\t1\t0\t0")) == recBaseID(recBaseDK1, recBaseRow(t, "x\t?\t6\t1\t0\t0")) {
		t.Errorf("a NULL date and a non-integer date gave one id")
	}
	// an independent vector: the merge key, the id and the digest built here byte by byte, so an encoding change
	// (a class byte or a length dropped, a field reordered) fails even where the fields still frame apart
	mk := make([]byte, 32)
	if _, err := io.ReadFull(hkdf.New(sha256.New, recBaseDK1, nil, []byte("nowhere-merge-id-v1")), mk); err != nil {
		t.Fatal(err)
	}
	mac := func(b []byte) string {
		m := hmac.New(sha256.New, mk)
		m.Write(b)
		return hex.EncodeToString(m.Sum(nil)[:16])
	}
	idMsg := append([]byte("call"),
		'v', 2, 0xab, 0xcd, // number: hex abcd, two bytes
		'v', 2, '1', '2', // date "12"
		'v', 1, '3', // duration "3"
		'v', 1, '1') // type "1"
	wantID := mac(idMsg)
	idRaw, _ := hex.DecodeString(wantID)
	wantDigest := mac(append(append([]byte("callrec"), idRaw...),
		'v', 1, '0', // new "0"
		'n', 0)) // is_read NULL
	vec := recBaseRow(t, "abcd\t12\t3\t1\t0\t-")
	if got := recBaseID(recBaseDK1, vec); got != wantID {
		t.Errorf("the id does not match the independent vector (class byte, uvarint length, bytes per field)")
	}
	if got := recBaseDigest(recBaseDK1, vec); got != wantDigest {
		t.Errorf("the digest does not match the independent vector")
	}
	// the flags move the digest, never the id
	read := recBaseRow(t, "3135353530313031\t1700000000000\t42\t1\t0\t1")
	unread := recBaseRow(t, "3135353530313031\t1700000000000\t42\t1\t1\t0")
	if recBaseID(recBaseDK1, read) != recBaseID(recBaseDK1, unread) {
		t.Errorf("the flags changed the id")
	}
	if recBaseDigest(recBaseDK1, read) == recBaseDigest(recBaseDK1, unread) {
		t.Errorf("the flags did not change the digest")
	}
	// two phones on one profile: the same table, byte for byte
	const prof = "rbIdentityProf"
	var tables [2][]byte
	for i := range tables {
		recBaseEnv(t, "measure", prof, recBaseDK1)
		if rc, out := recBaseDo(t, prof, "pw-identity", recBaseThree); rc != 0 {
			t.Fatalf("phone %d: rc %d %q", i, rc, out)
		}
		b, err := os.ReadFile(recBaseFile(prof, "pw-identity", "call"))
		if err != nil {
			t.Fatal(err)
		}
		tables[i] = b
	}
	if !bytes.Equal(tables[0], tables[1]) {
		t.Errorf("two phones on one profile wrote different tables")
	}
}

func TestRecBaseTable(t *testing.T) {
	const prof, pass = "rbTableProf", "pw-table"
	recBaseEnv(t, "1", prof, recBaseDK1)
	rc, out := recBaseDo(t, prof, pass, recBaseThree)
	if rc != 0 || !strings.HasPrefix(out, "rec base call: rows=3 dup=0 field_bytes=") {
		t.Fatalf("three rows: rc %d %q", rc, out)
	}
	f := recBaseFile(prof, pass, "call")
	if filepath.Dir(f) != filepath.Join(convergeDir(), "rec") {
		t.Errorf("the table is not under convergeDir()/rec")
	}
	st, err := os.Stat(f)
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != 0o600 {
		t.Errorf("the table's mode is %v, want 0600", st.Mode().Perm())
	}
	if !strings.HasSuffix(strings.TrimSpace(out), " table_bytes="+strconv.FormatInt(st.Size(), 10)) {
		t.Errorf("table_bytes is not the file's size %d: %q", st.Size(), out)
	}
	// field_bytes: 8+13+2+1+1+1, 8+13+1+1+1+1, 0+13+1+1+0+0
	if !strings.Contains(out, " field_bytes=66 ") {
		t.Errorf("field_bytes: %q, want 66", out)
	}
	tb := recBaseLoad(t, f)
	if tb.V != 1 || tb.Kind != "call" || len(tb.IDs) != 3 {
		t.Errorf("three rows: v %d kind %q %d ids", tb.V, tb.Kind, len(tb.IDs))
	}
	for id, dg := range tb.IDs {
		if len(id) != 32 || len(dg) != 32 {
			t.Errorf("an id or digest is not 32 hex")
		}
	}
	// a duplicate: the first row's digest stays, dup=1
	first := "3135353530313031\t1700000000000\t42\t1\t0\t1"
	again := "3135353530313031\t1700000000000\t42\t1\t1\t0"
	rc, out = recBaseDo(t, prof, pass, first+"\n"+again+"\n-\t5\t6\t1\t0\t0\nend 3\n")
	if rc != 0 || !strings.HasPrefix(out, "rec base call: rows=3 dup=1 ") {
		t.Fatalf("a duplicate: rc %d %q", rc, out)
	}
	tb = recBaseLoad(t, f)
	r := recBaseRow(t, first)
	if len(tb.IDs) != 2 || tb.IDs[recBaseID(recBaseDK1, r)] != recBaseDigest(recBaseDK1, r) {
		t.Errorf("a duplicate: %d ids, or the first row's digest was not kept", len(tb.IDs))
	}
	// an empty call log
	if rc, out = recBaseDo(t, prof, pass, "end 0\n"); rc != 0 || !strings.HasPrefix(out, "rec base call: rows=0 dup=0 field_bytes=0 ") {
		t.Errorf("an empty call log: rc %d %q", rc, out)
	}
	if tb = recBaseLoad(t, f); len(tb.IDs) != 0 {
		t.Errorf("an empty call log: %d ids", len(tb.IDs))
	}
	// refused: a scoped profile, another kind
	var o bytes.Buffer
	if rc := recBaseRun([]string{"s3", prof + "#de", pass, "call"}, strings.NewReader(recBaseThree), &o); rc != 2 {
		t.Errorf("a scoped profile: rc %d, want 2", rc)
	}
	if rc := recBaseRun([]string{"s3", prof, pass, "contacts"}, strings.NewReader(recBaseThree), &o); rc != 2 { // NWP-20261224-02: sms is a kind now
		t.Errorf("kind contacts: rc %d, want 2", rc)
	}
	if strings.Contains(o.String(), prof) {
		t.Errorf("a refusal echoed the profile")
	}
}

// recBaseCountingReader records whether anything read it.
type recBaseCountingReader struct{ read bool }

func (r *recBaseCountingReader) Read(p []byte) (int, error) { r.read = true; return 0, io.EOF }

func TestRecBaseOff(t *testing.T) {
	const prof, pass = "rbOffProf", "pw-off"
	for _, mode := range []string{"", "0", "yes", "on"} {
		calls := recBaseEnv(t, mode, prof, recBaseDK1)
		in := &recBaseCountingReader{}
		var out bytes.Buffer
		if rc := recBaseRun([]string{"s3", prof, pass, "call"}, in, &out); rc != 0 {
			t.Errorf("mode %q: rc %d, want 0", mode, rc)
		}
		if in.read || *calls != 0 || out.Len() != 0 {
			t.Errorf("mode %q: read stdin %v, resolved %d, printed %q", mode, in.read, *calls, out.String())
		}
		ents, _ := os.ReadDir(os.Getenv("NOWHERE_STATE"))
		if len(ents) != 0 {
			t.Errorf("mode %q: the state dir holds %d entries, want none", mode, len(ents))
		}
	}
	recBaseEnv(t, "measure", prof, recBaseDK1)
	if rc, out := recBaseDo(t, prof, pass, recBaseThree); rc != 0 {
		t.Fatalf("measure: rc %d %q", rc, out)
	}
	if _, err := os.Stat(recBaseFile(prof, pass, "call")); err != nil {
		t.Errorf("measure: no table written")
	}
}

func TestRecBaseStrict(t *testing.T) {
	const prof, pass = "rbStrictProf", "pw-strict"
	good := "3135353530313031\t1700000000000\t42\t1\t0\t1\n"
	cases := map[string]string{
		"no end":            good,
		"end 2 for 3 rows":  strings.TrimSuffix(recBaseThree, "end 3\n") + "end 2\n",
		"a five-field row":  "3135353530313031\t1700000000000\t42\t1\t0\nend 1\n",
		"a seven-field row": good[:len(good)-1] + "\t1\nend 1\n",
		"bad hex":           "31zz\t1\t2\t1\t0\t0\nend 1\n",
		"odd hex":           "313\t1\t2\t1\t0\t0\nend 1\n",
		"an empty number":   "\t1\t2\t1\t0\t0\nend 1\n",
		"a bad integer":     "x\t1a\t2\t1\t0\t0\nend 1\n",
		"an empty integer":  "x\t\t2\t1\t0\t0\nend 1\n",
		"a blank line":      good + "\nend 2\n",
		"data after end":    good + "end 1\nx\t1\t2\t1\t0\t0\n",
		"two ends":          good + "end 1\nend 1\n",
		"end without count": good + "end \n",
	}
	for name, in := range cases {
		recBaseEnv(t, "1", prof, recBaseDK1)
		f := recBaseFile(prof, pass, "call")
		if rc, out := recBaseDo(t, prof, pass, recBaseThree); rc != 0 {
			t.Fatalf("%s: the earlier table: rc %d %q", name, rc, out)
		}
		rc, out := recBaseDo(t, prof, pass, in)
		if rc != 1 || out != "rec base call: unread parse\n" {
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
	if rc := recBaseRun([]string{"s3", prof, pass, "call"}, big, &out); rc != 1 || out.String() != "rec base call: unread parse\n" {
		t.Errorf("oversized input: rc %d %q", rc, out.String())
	}
	// no DK, or a resolver panic: unread key, and the earlier table goes
	recBaseEnv(t, "1", prof, recBaseDK1)
	f := recBaseFile(prof, pass, "call")
	recBaseDo(t, prof, pass, recBaseThree)
	recBaseResolveDK = func(string, string, string) []byte { return nil }
	if rc, out := recBaseDo(t, prof, pass, recBaseThree); rc != 1 || out != "rec base call: unread key\n" {
		t.Errorf("no DK: rc %d %q", rc, out)
	}
	if _, err := os.Stat(f); err == nil {
		t.Errorf("no DK: the earlier table was kept")
	}
	recBaseResolveDK = func(string, string, string) []byte { panic("store key " + prof) }
	if rc, out := recBaseDo(t, prof, pass, recBaseThree); rc != 1 || out != "rec base call: unread key\n" {
		t.Errorf("a resolver panic: rc %d %q", rc, out)
	}
	// a write that fails: the rec dir is a file
	recBaseEnv(t, "1", prof, recBaseDK1)
	if err := os.MkdirAll(convergeDir(), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(convergeDir(), "rec"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	if rc, out := recBaseDo(t, prof, pass, recBaseThree); rc != 1 || out != "rec base call: unread write\n" {
		t.Errorf("a failed write: rc %d %q", rc, out)
	}
}

// TestRecBaseEmpty pins NWP-20261218-05: roamd's no-db path runs the verb on /dev/null. Zero bytes read `unread
// empty`, never `unread parse`; the earlier table goes and no key is resolved. A bare `end 0` is a table with no rows,
// and a newline alone is not empty input: it is a parse failure.
func TestRecBaseEmpty(t *testing.T) {
	const prof, pass = "rbEmptyProf", "pw-empty"
	for _, mode := range []string{"measure", "1"} {
		calls := recBaseEnv(t, mode, prof, recBaseDK1)
		f := recBaseFile(prof, pass, "call")
		if rc, out := recBaseDo(t, prof, pass, recBaseThree); rc != 0 {
			t.Fatalf("%s: the earlier table: rc %d %q", mode, rc, out)
		}
		before := *calls
		rc, out := recBaseDo(t, prof, pass, "")
		if rc != 1 || out != "rec base call: unread empty\n" {
			t.Errorf("%s: empty input: rc %d %q, want 1 and unread empty", mode, rc, out)
		}
		if *calls != before {
			t.Errorf("%s: empty input resolved a key %d time(s)", mode, *calls-before)
		}
		if _, err := os.Stat(f); err == nil {
			t.Errorf("%s: empty input kept the earlier table", mode)
		}
	}
	recBaseEnv(t, "1", prof, recBaseDK1)
	if rc, out := recBaseDo(t, prof, pass, "\n"); rc != 1 || out != "rec base call: unread parse\n" {
		t.Errorf("a newline alone: rc %d %q, want 1 and unread parse", rc, out)
	}
	recBaseEnv(t, "1", prof, recBaseDK1)
	rc, out := recBaseDo(t, prof, pass, "end 0\n")
	if rc != 0 || !strings.HasPrefix(out, "rec base call: rows=0 dup=0 field_bytes=0 table_bytes=") {
		t.Errorf("end 0: rc %d %q, want 0 and rows=0", rc, out)
	}
	if tb := recBaseLoad(t, recBaseFile(prof, pass, "call")); len(tb.IDs) != 0 {
		t.Errorf("end 0: the table holds %d ids, want none", len(tb.IDs))
	}
}

type recBaseDigitReader struct{}

func (recBaseDigitReader) Read(p []byte) (int, error) {
	for i := range p {
		p[i] = '0'
	}
	return len(p), nil
}

func TestRecBaseSummary(t *testing.T) {
	const prof, pass = "rbSummaryProf", "pw-summary"
	recBaseEnv(t, "measure", prof, recBaseDK1)
	sum := filepath.Join(t.TempDir(), "signin-summary.10")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", sum)
	rc, out := recBaseDo(t, prof, pass, recBaseThree)
	if rc != 0 {
		t.Fatalf("rc %d %q", rc, out)
	}
	b, err := os.ReadFile(sum)
	if err != nil {
		t.Fatal(err)
	}
	want := "v=1 recbase kind=call " + strings.TrimPrefix(strings.TrimSpace(out), "rec base call: ") + "\n"
	if string(b) != want {
		t.Errorf("the summary line %q, want %q", b, want)
	}
	got := signinSummaryStatus(sum)
	st, _ := os.Stat(recBaseFile(prof, pass, "call"))
	wantKeys := map[string]string{
		"signin_recbase_call_rows": "3", "signin_recbase_call_dup": "0",
		"signin_recbase_call_field_bytes": "66", "signin_recbase_call_table_bytes": strconv.FormatInt(st.Size(), 10),
	}
	if len(got) != len(wantKeys) {
		t.Errorf("%d keys %v, want %v", len(got), got, wantKeys)
	}
	for k, v := range wantKeys {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	// a relative path writes nothing
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", "signin-summary.rel")
	wd, _ := os.Getwd()
	recBaseDo(t, prof, pass, recBaseThree)
	if _, err := os.Stat(filepath.Join(wd, "signin-summary.rel")); err == nil {
		os.Remove(filepath.Join(wd, "signin-summary.rel"))
		t.Errorf("a relative summary path was written")
	}
	// a malformed recbase line makes the file unreadable, as any other line does
	for _, bad := range []string{
		"v=1 recbase kind=contacts rows=1 dup=0 field_bytes=2 table_bytes=3", // NWP-20261224-02: kind=sms reads now
		"v=1 recbase kind=call rows=1 dup=0 field_bytes=2",
		"v=1 recbase kind=call rows=1 dup=0 field_bytes=2 table_bytes=3 extra=1",
		"v=1 recbase kind=call rows=x dup=0 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=call dup=0 rows=1 field_bytes=2 table_bytes=3",
		"v=1 recbase kind=call rows=1234567890 dup=0 field_bytes=2 table_bytes=3",
	} {
		p := signinSummaryPlant(t, t.TempDir(), "s", "v=1 phase=in ms=5\n"+bad+"\n")
		if g := signinSummaryStatus(p); g["signin_summary"] != "unreadable" || len(g) != 1 {
			t.Errorf("malformed %q: %v, want unreadable alone", bad, g)
		}
	}
}

func TestRecBaseNoNames(t *testing.T) {
	const prof, pass = "rbNoNamesProfile", "pw-nonames-secret"
	const num = "15550104242"
	numHex := hex.EncodeToString([]byte(num))
	row := numHex + "\t1700000000000\t42\t1\t0\t1"
	recBaseEnv(t, "1", prof, recBaseDK1)
	sum := filepath.Join(t.TempDir(), "signin-summary.11")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", sum)
	_, okOut := recBaseDo(t, prof, pass, row+"\nend 1\n")
	tb := recBaseLoad(t, recBaseFile(prof, pass, "call"))
	_, parseOut := recBaseDo(t, prof, pass, row+"\n")            // no end: unread parse
	_, keyOut := recBaseDo(t, prof+"x", pass, row+"\nend 1\n")   // another profile: unread key
	_, refOut := recBaseDo(t, prof+"#de", pass, row+"\nend 1\n") // scoped: refused
	sb, _ := os.ReadFile(sum)
	forbidden := []string{num, numHex, strings.ToUpper(numHex), prof, pass, recBaseFile(prof, pass, "call")}
	for id, dg := range tb.IDs {
		forbidden = append(forbidden, id, dg)
	}
	for what, text := range map[string]string{"the success line": okOut, "the unread parse line": parseOut,
		"the unread key line": keyOut, "the refusal": refOut, "the summary": string(sb)} {
		for _, f := range forbidden {
			if strings.Contains(text, f) {
				t.Errorf("%s holds a number, id, digest, profile or path: %q", what, text)
			}
		}
	}
}

// The chooser works through a plan while a save leaves a newer one: the report of the first must not count as the
// second's, and a reported plan makes room for the next save's.
func TestS18RecsPlanReplaced(t *testing.T) {
	plan := filepath.Join(t.TempDir(), "plan")
	is := func(what, f, want string) {
		t.Helper()
		if b, _ := os.ReadFile(f); string(b) != want {
			t.Errorf("%s: %q, want %q", what, b, want)
		}
	}
	recPlanPend(plan, []byte("one\n"), []byte("1\n"))
	is("a pending plan is not served", plan, "")
	recPlanReady(plan)
	is("the plan after the push landed", plan, "one\n")
	recPlanServe(plan, []byte("one\n"))
	recPlanPend(plan, []byte("two\n"), []byte("2\n"))
	recPlanReady(plan)
	is("a plan the chooser has not reported stays", plan, "one\n")
	is("and the pending one is gone", plan+".next", "")
	if recPlanReplaced(plan) {
		t.Errorf("the served plan reads as replaced")
	}
	recWirePlanFiles(plan) // the chooser reported it
	recPlanPend(plan, []byte("two\n"), []byte("2\n"))
	recPlanReady(plan)
	is("the next save's plan takes its place", plan, "two\n")
	is("with its own pairs", plan+".ins", "2\n")
	if !recPlanReplaced(plan) {
		t.Errorf("the replaced plan reads as the served one")
	}
	recPlanPend(plan, nil, nil)
	recPlanReady(plan)
	is("no operation: nothing pending", plan, "two\n")
}

// The table's file: read only by the profile whose key made it, written only when it changes, never through a link, never
// into a folder that is not there, and not at all with the switch off.
func TestS18RecsTableFileOtherKey(t *testing.T) {
	t.Setenv("NOWHERE_CONVERGE", "1")
	dir := t.TempDir()
	f := filepath.Join(dir, "nowhere-rec-call")
	k1, k2 := bytes.Repeat([]byte{1}, 32), bytes.Repeat([]byte{2}, 32)
	tab := recBaseTable{V: 1, Kind: "call", IDs: map[string]string{strings.Repeat("a", 32): strings.Repeat("b", 32)}}
	put := func(what, dir string, mk []byte, want bool) {
		t.Helper()
		if wrote, err := recBesideWrite(dir, tab, mk); err != nil || wrote != want {
			t.Errorf("%s: wrote %v (%v), want %v", what, wrote, err, want)
		}
	}
	put("a new table", dir, k1, true)
	put("the same table", dir, k1, false)
	tab.At = 5
	put("only its age moved", dir, k1, true)
	if got, w := recBesideRead(dir, "call", k1); w != recBesideTable || len(got.IDs) != 1 || got.Tie != "" {
		t.Errorf("the profile's own table does not read")
	}
	if _, w := recBesideRead(dir, "call", k2); w != recBesideOther {
		t.Errorf("a table made under another key is taken for a base")
	}
	if _, w := recBesideRead(dir, "sms", k1); w != recBesideNone {
		t.Errorf("the calls' table reads as the texts'")
	}
	put("no folder", filepath.Join(dir, "none"), k1, false)
	other := filepath.Join(t.TempDir(), "other")
	if os.WriteFile(other, []byte("keep"), 0o600) != nil || os.Remove(f) != nil || os.Symlink(other, f) != nil || os.Symlink(other, f+".tmp") != nil {
		t.Fatal("fixture")
	}
	put("a link in the file's place", dir, k1, true)
	if b, _ := os.ReadFile(other); string(b) != "keep" {
		t.Errorf("the write went through a link")
	}
	if st, err := os.Lstat(f); err != nil || !st.Mode().IsRegular() || st.Mode().Perm() != 0o600 {
		t.Errorf("the table is not a private file of its own")
	}
	t.Setenv("NOWHERE_CONVERGE", "measure")
	os.Remove(f)
	put("measure", dir, k1, false)
	if _, err := os.Lstat(f); err == nil {
		t.Errorf("measure wrote a table")
	}
}

// A session table that does not read. The stamp of a save counts it as failed, so the save knows that the table beside that
// database is not the one of its rows, and a save has no base: the table beside the database may be older than what this
// session agreed on. One that is not there is passed over by the stamp, and a save starts from the table beside.
func TestS18RecsStampOfAnUnreadTable(t *testing.T) {
	const name, pass = "stampunread", "pw"
	recBaseEnv(t, "1", name, nil)
	mk := bytes.Repeat([]byte{1}, 32)
	good, _ := json.Marshal(recBaseTable{V: recKindV["call"], Kind: "call", IDs: map[string]string{strings.Repeat("a", 32): "x"}})
	beside := t.TempDir()
	t.Setenv("NOWHERE_REC_BASE_DIR", beside)
	if wrote, err := recBesideWrite(beside, recBaseTable{V: recKindV["call"], Kind: "call", IDs: map[string]string{strings.Repeat("b", 32): "x"}}, mk); err != nil || !wrote {
		t.Fatalf("fixture: the table beside the database: %v (%v)", wrote, err)
	}
	key, f := recBaseFile(name, pass, "callkey"), recBaseFile(name, pass, "call")
	if err := os.MkdirAll(filepath.Dir(key), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(key, mk, 0o600); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		what  string
		table []byte
		rc    int
		says  string
		base  string // the first letter of the id that a save's base holds, "" for no base
	}{
		{"no session table", nil, 0, "written=0 failed=0", "b"},
		{"a session table", good, 0, "written=1 failed=0", "a"},
		{"one that does not read", []byte("{"), 1, "written=0 failed=1", ""},
		{"one of another kind", []byte(`{"v":1,"kind":"event"}`), 1, "written=0 failed=1", ""},
		{"one of another version", []byte(`{"v":9,"kind":"call"}`), 1, "written=0 failed=1", ""},
	} {
		os.Remove(f)
		if c.table != nil {
			if err := os.WriteFile(f, c.table, 0o600); err != nil {
				t.Fatal(err)
			}
		}
		var out bytes.Buffer
		rc := recSaveRun([]string{"s3", name, pass, "stamp"}, strings.NewReader("call\t"+t.TempDir()+"\n"), &out)
		if rc != c.rc || !strings.Contains(out.String(), c.says) {
			t.Errorf("%s: exit %d, %q; want %d and %q", c.what, rc, out.String(), c.rc, c.says)
		}
		var got string
		if base, _, ok := recSaveBase(f, "call", mk); ok {
			for id := range base.IDs {
				got += id[:1]
			}
		}
		if got != c.base {
			t.Errorf("%s: a save starts from the base %q, want %q", c.what, got, c.base)
		}
	}
}

// What a read of the table beside a database found, and what each finding means at a sign-in, at a sign-in that did not
// read `#rec`, and at a save's stamp: no file (the database is its own base), this profile's table, a file that is no
// table of this profile's (no base, and no ground to delete a row here), and a file that does not read (nothing is done).
func TestS18RecsBesideWords(t *testing.T) {
	t.Setenv("NOWHERE_CONVERGE", "1")
	mk := bytes.Repeat([]byte{1}, 32)
	id, gone := strings.Repeat("a", 32), strings.Repeat("b", 32)
	tab := func(ids map[string]string) recBaseTable { return recBaseTable{V: 1, Kind: "call", IDs: ids} }
	live := tab(map[string]string{id: "x", gone: "x"})
	dels := recDelSet{Kind: "call", Del: []recDelEntry{{ID: gone, T: 1000}}}
	for _, c := range []struct {
		what    string
		plant   func(f string) error
		word    recBesideWord
		deleted bool // the sign-in removes the row that `#rec` holds as deleted
		unset   string
	}{
		{"no file", func(string) error { return nil }, recBesideNone, true, "live"},
		{"a broken file", func(f string) error { return os.WriteFile(f, []byte("{"), 0o600) }, recBesideOther, false, "none"},
		{"an older version", func(f string) error { return os.WriteFile(f, []byte(`{"v":0,"kind":"call"}`), 0o600) }, recBesideOther, false, "none"},
		{"a link to a table that would read", func(f string) error {
			far := filepath.Join(filepath.Dir(f), "far")
			if err := os.Mkdir(far, 0o700); err != nil {
				return err
			}
			if wrote, err := recBesideWrite(far, live, mk); err != nil || !wrote {
				return fmt.Errorf("the far table: %v (%v)", wrote, err)
			}
			return os.Symlink(filepath.Join(far, filepath.Base(f)), f)
		}, recBesideOther, false, "none"},
		{"a file that does not read", func(f string) error { return os.WriteFile(f, []byte("{}"), 0) }, recBesideUnread, false, "none"},
	} {
		if c.word == recBesideUnread && os.Geteuid() == 0 {
			continue // root reads every file
		}
		dir := t.TempDir()
		t.Setenv("NOWHERE_REC_BASE_DIR", dir)
		if err := c.plant(filepath.Join(dir, "nowhere-rec-call")); err != nil {
			t.Fatal(err)
		}
		beside, w := recBesideRead(dir, "call", mk)
		if w != c.word || len(beside.IDs) != 0 {
			t.Errorf("%s: read as %d with %d ids, want %d and none", c.what, w, len(beside.IDs), c.word)
			continue
		}
		if w != recBesideUnread {
			s := recSigninOf(live, beside, w, map[string]string{id: "x"}, dels, false)
			if s.deleted[gone] != c.deleted || s.base.IDs[id] != "x" {
				t.Errorf("%s: the sign-in removes the row %v, want %v (base %v)", c.what, s.deleted[gone], c.deleted, s.base.IDs)
			}
			if _, held := s.base.IDs[gone]; held {
				t.Errorf("%s: the deleted row stays in the base", c.what)
			}
			// The next save: the row that stayed is put back, so its deletion goes; the removed one stays deleted.
			st := recSaveStep(io.Discard, s.base, live.IDs, dels, true, 1001)
			if recWireDelIDs(st.del)[gone] != c.deleted {
				t.Errorf("%s: after the first save `#rec` holds the row as deleted: %v, want %v", c.what, !c.deleted, c.deleted)
			}
		}
		// A sign-in that did not read `#rec`: the live table is the session's base only when no file lay beside the database.
		f := filepath.Join(t.TempDir(), "session")
		if err := convergeWrite(f, live); err != nil {
			t.Fatal(err)
		}
		recSigninUnset(f, live, mk)
		_, err := os.Stat(f)
		if got := map[bool]string{true: "live", false: "none"}[err == nil]; got != c.unset {
			t.Errorf("%s: after a sign-in that did not read `#rec` the session's base is %s, want %s", c.what, got, c.unset)
		}
	}
}

// A sign-in that did not read `#rec` keeps what the table beside the database knows of the deletions: the newest of them, and
// the rows that another phone deleted and that are still here. Without those the first save would take such a row for one
// that was put back here, and the deleted record would come back on every phone.
func TestS18RecsUnreadSetKeepsWhatIsGone(t *testing.T) {
	t.Setenv("NOWHERE_CONVERGE", "1")
	mk := bytes.Repeat([]byte{1}, 32)
	id, gone := strings.Repeat("a", 32), strings.Repeat("b", 32)
	v := recKindV["call"]
	live := recBaseTable{V: v, Kind: "call", IDs: map[string]string{id: "x", gone: "x"}}
	dir := t.TempDir()
	t.Setenv("NOWHERE_REC_BASE_DIR", dir)
	if wrote, err := recBesideWrite(dir, recBaseTable{V: v, Kind: "call", IDs: map[string]string{id: "x"}, At: 1000, Gone: []string{gone}}, mk); err != nil || !wrote {
		t.Fatalf("fixture: %v (%v)", wrote, err)
	}
	f := filepath.Join(t.TempDir(), "session")
	if err := convergeWrite(f, live); err != nil {
		t.Fatal(err)
	}
	recSigninUnset(f, live, mk)
	var base recBaseTable
	if !convergeRead(f, &base) || base.At != 1000 {
		t.Fatalf("the session's base: %+v", base)
	}
	dels := recDelSet{Kind: "call", Del: []recDelEntry{{ID: gone, T: 1000}}}
	if st := recSaveStep(io.Discard, base, live.IDs, dels, true, 1001); !recWireDelIDs(st.del)[gone] {
		t.Fatal("the first save takes a row that another phone deleted for one that was put back here")
	}
}

// The table's age is the newest deletion that `#rec` held, not the clock: the table of a database that nobody touched
// stays the same bytes, and a deletion that another phone recorded since is newer than it whatever minute this save ran.
func TestS18RecsTableAgeIsNoClock(t *testing.T) {
	if got := recDelNewest(recDelSet{}); got != 0 {
		t.Errorf("no deletion: %d, want 0", got)
	}
	s := recDelSet{Del: []recDelEntry{{ID: "a", T: 7}, {ID: "b", T: 9}, {ID: "c", T: 8}}}
	if got := recDelNewest(s); got != 9 {
		t.Errorf("the newest deletion: %d, want 9", got)
	}
	live := recBaseTable{V: 1, Kind: "call", IDs: map[string]string{"z": "x"}}
	f := filepath.Join(t.TempDir(), "session")
	if err := convergeWrite(f, live); err != nil {
		t.Fatal(err)
	}
	var got recBaseTable
	if !recSigninWrite(f, recSigninOf(live, recBaseTable{}, recBesideNone, nil, s, false)) || !convergeRead(f, &got) || got.At != 9 {
		t.Errorf("a sign-in's base in the session's file knows the deletions up to %d, want 9", got.At)
	}
}

// The rule's table, one line a case: what a sign-in keeps as its base, what it never inserts, and what the first save then
// does. b, l, r: the digest the table, this database and `#rec` hold ("" none); d: `#rec` holds the id as deleted.
func TestS18RecsRuleTable(t *testing.T) {
	id := strings.Repeat("ab", 16)
	set := func(v string) map[string]string {
		if v == "" {
			return map[string]string{}
		}
		return map[string]string{id: v}
	}
	for _, c := range []struct {
		what, b, l, r string
		d             bool
		base          string // the session's base after the sign-in, "" none
		deleted, gone bool
		del, out      bool // after a save with nothing changed since: `#rec` holds it as deleted, the set holds it
	}{
		{"new here", "", "x", "", false, "", false, false, false, true},
		{"put back here", "", "x", "", true, "", false, false, false, true},
		{"new in the records", "", "", "x", false, "", false, false, false, true},
		{"deleted here", "x", "", "x", false, "x", true, false, true, false},
		{"deleted here and there", "x", "", "", true, "", true, false, true, false},
		{"deleted elsewhere", "x", "x", "", true, "", true, true, true, false},
		{"deleted elsewhere, changed here", "x", "y", "", true, "x", false, false, true, false},
		{"taken out elsewhere", "x", "x", "", false, "x", false, false, false, true},
		{"changed here", "x", "y", "x", false, "x", false, false, false, true},
		{"changed there", "x", "x", "y", false, "x", false, false, false, true},
		{"the same change on both", "x", "y", "y", false, "y", false, false, false, true},
		{"the same on both, not agreed", "", "x", "x", false, "x", false, false, false, true},
		{"different on both, not agreed", "", "x", "y", false, recNoDigest, false, false, false, true},
	} {
		dels := recDelSet{Kind: "contact"}
		if c.d {
			dels.Del = []recDelEntry{{ID: id, T: 1000}}
		}
		tab := func(v string) recBaseTable { return recBaseTable{V: 2, Kind: "contact", IDs: set(v), At: 1000} }
		// seven more records that nobody touches: one deletion is no mass deletion
		more := func(m map[string]string) map[string]string {
			for i := 0; i < 7; i++ {
				m[fmt.Sprintf("%032d", i)] = "x"
			}
			return m
		}
		beside, live := tab(c.b), tab(c.l)
		remote := more(set(c.r))
		more(beside.IDs)
		more(live.IDs)
		s := recSigninOf(live, beside, recBesideTable, remote, dels, true)
		if got := s.base.IDs[id]; got != c.base || s.deleted[id] != c.deleted || (len(s.base.Gone) > 0) != c.gone {
			t.Errorf("%s: a sign-in keeps %q deleted=%v gone=%v, want %q %v %v", c.what, got, s.deleted[id], len(s.base.Gone) > 0, c.base, c.deleted, c.gone)
		}
		st := recSaveStep(io.Discard, s.base, live.IDs, dels, true, 1001)
		v := recVerdict(s.base.IDs, live.IDs, remote, st.out)
		if _, out := v.Out[id]; recWireDelIDs(st.del)[id] != c.del || out != c.out {
			t.Errorf("%s: after a save deleted=%v held=%v, want %v %v", c.what, recWireDelIDs(st.del)[id], out, c.del, c.out)
		}
	}
}

// The database tool may print a fourth word on the end line of the contacts and of the calendar (recEndRest), and `?` as the
// UID of a recurring event's exception. Both are read; a fourth word of another shape is not a base.
func TestRecEndRestWord(t *testing.T) {
	ev := []string{"e"}
	for i := 1; i < recEventFields; i++ {
		ev = append(ev, map[byte]string{'h': "x", 'i': "0", 'r': ".", 'a': "."}[recEventKinds[i]])
	}
	ev[1] = "?"
	line := strings.Join(ev, "\t") + "\n"
	for _, c := range []struct {
		end string
		ok  bool
	}{{"0", true}, {"0 r12ab", true}, {"0 r", false}, {"0 x12", false}, {"0 r12 1", false}} {
		if _, _, ok := recContactParse([]byte("end 0 " + c.end + "\n")); ok != c.ok {
			t.Errorf("contacts, end 0 %s: read %v, want %v", c.end, ok, c.ok)
		}
		if _, _, ok := recEventParse([]byte("end 0 " + c.end + "\n")); ok != c.ok {
			t.Errorf("calendar, end 0 %s: read %v, want %v", c.end, ok, c.ok)
		}
		if rows, _, ok := recEventParse([]byte(line + "end 1 " + c.end + "\n")); ok != c.ok || ok && (len(rows) != 1 || recEventHasUID(rows[0])) {
			t.Errorf("an exception, end 1 %s: read %v, want %v and no UID", c.end, ok, c.ok)
		}
	}
}

// Told is not found: with a plan of two inserts a report counts as complete only when the chooser found both of them again.
func TestRecWireReportFound(t *testing.T) {
	plan := filepath.Join(t.TempDir(), "plan")
	if err := os.WriteFile(plan+".ins", []byte("a\tb\nc\td\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct {
		line   string
		failed uint64
		ok     bool
	}{{"2\t0\t0\t0\t2\n", 0, true}, {"0\t0\t0\t0\t2\n", 0, true}, {"2\t0\t0\t0\t1\n", 1, true}, {"2\t0\t0\t0\t0\n", 2, true},
		{"2\t0\t0\t0\n", 2, true}, {"2\t0\t0\t0\t3\n", 1, true}, {"1\t0\t0\t1\t2\n", 1, true}, {"2\t0\t0\t0\tx\n", 0, false}, {"2\t0\t0\n", 0, false}} {
		if got, ok := recWireReport(c.line, plan); ok != c.ok || ok && got[3] != c.failed {
			t.Errorf("the report %q: %d failed (read %v), want %d (%v)", c.line, got[3], ok, c.failed, c.ok)
		}
	}
}
