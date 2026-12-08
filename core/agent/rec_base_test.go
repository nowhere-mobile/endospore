package main

// NWP-20261217-05: the call log's K2 identity, its base table and the #rec size measurement (rec_base.go). The tool's
// output is given as a string; nothing is executed. Every test has its own profile name and its own NOWHERE_STATE.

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
