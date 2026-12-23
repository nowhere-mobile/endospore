package main

// NWP-20261224-02: the SMS and MMS K2 identities, their two base tables and the #rec size measurement (rec_sms.go).
// The tool's output is given as a string; nothing is executed. Every test has its own profile name and, through
// recBaseEnv (rec_base_test.go), its own NOWHERE_STATE and DK resolver.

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

// recSmsDo runs the verb's sms kind on in, through recBaseRun. It returns the exit code and everything written to
// stdout and to stderr.
func recSmsDo(t *testing.T, profile, pass, in string) (int, string) {
	t.Helper()
	ef, err := os.CreateTemp(t.TempDir(), "stderr")
	if err != nil {
		t.Fatal(err)
	}
	saved := os.Stderr
	os.Stderr = ef
	var out bytes.Buffer
	rc := recBaseRun([]string{"s3", profile, pass, "sms"}, strings.NewReader(in), &out)
	os.Stderr = saved
	ef.Close()
	eb, _ := os.ReadFile(ef.Name())
	return rc, out.String() + string(eb)
}

// recSmsOne parses one `s` row; recMmsOne one `m` row.
func recSmsOne(t *testing.T, line string) recSmsRow {
	t.Helper()
	s, m, ok := recSmsParse([]byte(line + "\nend 1\n"))
	if !ok || len(s) != 1 || len(m) != 0 {
		t.Fatalf("fixture sms row does not parse: %q", line)
	}
	return s[0]
}

func recMmsOne(t *testing.T, line string) recMmsRow {
	t.Helper()
	s, m, ok := recSmsParse([]byte(line + "\nend 1\n"))
	if !ok || len(s) != 0 || len(m) != 1 {
		t.Fatalf("fixture mms row does not parse: %q", line)
	}
	return m[0]
}

func recSmsHexID(dk []byte, r recSmsRow) string { return hex.EncodeToString(recSmsID(mergeKey(dk), r)) }
func recMmsHexID(dk []byte, r recMmsRow) string { return hex.EncodeToString(recMmsID(mergeKey(dk), r)) }

func recSmsHexDigest(dk []byte, r recSmsRow) string {
	mk := mergeKey(dk)
	return hex.EncodeToString(recSmsDigest(mk, "smsrec", recSmsID(mk, r), r.read, r.seen, r.locked))
}

func recMmsHexDigest(dk []byte, r recMmsRow) string {
	mk := mergeKey(dk)
	return hex.EncodeToString(recSmsDigest(mk, "mmsrec", recMmsID(mk, r), r.read, r.seen, r.locked))
}

func recSmsHx(s string) string { return hex.EncodeToString([]byte(s)) }

// The fixture: three SMS (the second the first's identity with other flags: a dup), three MMS (one keyed by m_id, one
// with a NULL m_id and nothing else, one with an empty m_id, a NULL date_sent and a NULL addr value).
const (
	recSmsAddr  = "+15550104242"
	recSmsAddr2 = "+15550104243"
	recSmsBody  = "hello rec sms"
	recSmsMID   = "mid-1@mmsc"
	recSmsText  = "photo caption"
	recSmsText2 = "second text"
)

var recSmsFixture = "s\t1\t" + recSmsHx(recSmsAddr) + "\t1700000000000\t1699999999000\t" + recSmsHx(recSmsBody) + "\t1\t0\t0\n" +
	"s\t1\t" + recSmsHx(recSmsAddr) + "\t1700000000000\t1699999999000\t" + recSmsHx(recSmsBody) + "\t0\t1\t1\n" +
	"s\t2\t-\t1700000300000\t0\tx\t-\t?\t0\n" +
	"m\t" + recSmsHx(recSmsMID) + "\t1\t1700000400\t1700000390\t1\t1\t0\t137:" + recSmsHx(recSmsAddr) + ",151:" + recSmsHx(recSmsAddr2) +
	"\t" + recSmsHx(recSmsText) + ",x\t2\n" +
	"m\t-\t2\t1700000500\t0\t0\t0\t0\t.\t.\t0\n" +
	"m\tx\t1\t1700000600\t-\t1\t-\t?\t130:-\t" + recSmsHx(recSmsText2) + "\t1\n" +
	"end 6\n"

// recSmsMergeKey is the merge key built here, not by mergeKey.
func recSmsMergeKey(t *testing.T, dk []byte) []byte {
	t.Helper()
	mk := make([]byte, 32)
	if _, err := io.ReadFull(hkdf.New(sha256.New, dk, nil, []byte("nowhere-merge-id-v1")), mk); err != nil {
		t.Fatal(err)
	}
	return mk
}

// TestRecSmsIdentity is Q1: an independent vector for each of the three identities and both digests, built here byte
// by byte (class byte, length, bytes per field), so a field dropped, reordered or re-encoded fails.
func TestRecSmsIdentity(t *testing.T) {
	mk := recSmsMergeKey(t, recBaseDK1)
	mac := func(b []byte) []byte {
		m := hmac.New(sha256.New, mk)
		m.Write(b)
		return m.Sum(nil)[:16]
	}
	// SMS: "sms" | type | address | date | date_sent | body
	sID := mac(append([]byte("sms"),
		'v', 1, '1', // type "1"
		'v', 2, 0xab, 0xcd, // address: hex abcd
		'v', 2, '1', '2', // date "12"
		'v', 1, '3', // date_sent "3"
		'v', 2, 'h', 'i')) // body: hex 6869
	sDg := mac(append(append([]byte("smsrec"), sID...), 'v', 1, '0', 'n', 0, 'v', 1, '1'))
	sr := recSmsOne(t, "s\t1\tabcd\t12\t3\t6869\t0\t-\t1")
	if got := recSmsHexID(recBaseDK1, sr); got != hex.EncodeToString(sID) {
		t.Errorf("the SMS id does not match the independent vector")
	}
	if got := recSmsHexDigest(recBaseDK1, sr); got != hex.EncodeToString(sDg) {
		t.Errorf("the SMS digest does not match the independent vector")
	}
	// MMS with m_id: "mms" | m_id | msg_box
	mID := mac(append([]byte("mms"),
		'v', 2, 'm', '1', // m_id: hex 6d31
		'v', 1, '4')) // msg_box "4"
	mDg := mac(append(append([]byte("mmsrec"), mID...), 'v', 1, '0', 'v', 1, '1', 'q', 0))
	mr := recMmsOne(t, "m\t6d31\t4\t12\t3\t0\t1\t?\t.\t.\t0")
	if got := recMmsHexID(recBaseDK1, mr); got != hex.EncodeToString(mID) {
		t.Errorf("the MMS (m_id) id does not match the independent vector")
	}
	if got := recMmsHexDigest(recBaseDK1, mr); got != hex.EncodeToString(mDg) {
		t.Errorf("the MMS digest does not match the independent vector")
	}
	// MMS without m_id: "mms" | msg_box | date | date_sent | A | X
	addrs := "137:ab,151:x"
	x := sha256.Sum256([]byte{'v', 2, 'h', 'i', 'n', 0}) // the parts 6869 and NULL, framed, in order
	fb := append([]byte("mms"),
		'v', 1, '2', // msg_box "2"
		'v', 2, '1', '2', // date "12"
		'n', 0, // date_sent NULL
		'v', byte(len(addrs))) // A: the addrs field as printed
	fb = append(fb, addrs...)
	fb = append(fb, 'v', 32) // X: SHA-256 of the framed text parts
	fb = append(fb, x[:]...)
	fID := mac(fb)
	fr := recMmsOne(t, "m\t-\t2\t12\t-\t1\t1\t1\t"+addrs+"\t6869,-\t0")
	if got := recMmsHexID(recBaseDK1, fr); got != hex.EncodeToString(fID) {
		t.Errorf("the MMS (no m_id) id does not match the independent vector")
	}
	// the fallback with no addr row and no text part: A is ".", X is SHA-256 of zero bytes
	e := sha256.Sum256(nil)
	eb := append([]byte("mms"), 'v', 1, '2', 'v', 2, '1', '2', 'v', 1, '3', 'v', 1, '.', 'v', 32)
	eb = append(eb, e[:]...)
	if got := recMmsHexID(recBaseDK1, recMmsOne(t, "m\tx\t2\t12\t3\t0\t0\t0\t.\t.\t5")); got != hex.EncodeToString(mac(eb)) {
		t.Errorf("the MMS (no m_id, no addr, no text) id does not match the independent vector")
	}
	// the DK keys every identity
	if recSmsHexID(recBaseDK1, sr) == recSmsHexID(recBaseDK2, sr) || recMmsHexID(recBaseDK1, mr) == recMmsHexID(recBaseDK2, mr) {
		t.Errorf("a different DK gave the same id: the merge key is not from the DK")
	}
}

// TestRecSmsFlags is Q2: read, seen and locked move the digest and never the id, on all three identities.
func TestRecSmsFlags(t *testing.T) {
	sa := recSmsOne(t, "s\t1\tabcd\t12\t3\t6869\t0\t0\t0")
	for _, other := range []string{"s\t1\tabcd\t12\t3\t6869\t1\t0\t0", "s\t1\tabcd\t12\t3\t6869\t0\t1\t0", "s\t1\tabcd\t12\t3\t6869\t0\t0\t1"} {
		sb := recSmsOne(t, other)
		if recSmsHexID(recBaseDK1, sa) != recSmsHexID(recBaseDK1, sb) {
			t.Errorf("SMS: a flag changed the id (%q)", other)
		}
		if recSmsHexDigest(recBaseDK1, sa) == recSmsHexDigest(recBaseDK1, sb) {
			t.Errorf("SMS: a flag did not change the digest (%q)", other)
		}
	}
	for _, pair := range [][2]string{
		{"m\t6d31\t1\t12\t3\t0\t0\t0\t.\t.\t0", "m\t6d31\t1\t12\t3\t1\t1\t1\t.\t.\t0"},
		{"m\t-\t1\t12\t3\t0\t0\t0\t1:ab\t6869\t0", "m\t-\t1\t12\t3\t1\t-\t?\t1:ab\t6869\t0"},
	} {
		ma, mb := recMmsOne(t, pair[0]), recMmsOne(t, pair[1])
		if recMmsHexID(recBaseDK1, ma) != recMmsHexID(recBaseDK1, mb) {
			t.Errorf("MMS: the flags changed the id (%q)", pair[0])
		}
		if recMmsHexDigest(recBaseDK1, ma) == recMmsHexDigest(recBaseDK1, mb) {
			t.Errorf("MMS: the flags did not change the digest (%q)", pair[0])
		}
	}
}

// TestRecSmsFallback is Q3: an MMS with an empty or NULL m_id takes the fallback, which its dates, addrs and text
// order move; an MMS with an m_id is keyed by m_id and msg_box alone.
func TestRecSmsFallback(t *testing.T) {
	id := func(l string) string { return recMmsHexID(recBaseDK1, recMmsOne(t, l)) }
	const fb = "\t1\t12\t3\t0\t0\t0\t1:ab\t6869,6a6b\t0"
	if id("m\tx"+fb) != id("m\t-"+fb) {
		t.Errorf("an empty m_id and a NULL m_id keyed apart: the empty one did not take the fallback")
	}
	if id("m\tx"+fb) == id("m\tx\t1\t12\t3\t0\t0\t0\t1:ab\t6a6b,6869\t0") {
		t.Errorf("the fallback: reordering the text parts did not change the id")
	}
	if id("m\tx"+fb) == id("m\tx\t1\t13\t3\t0\t0\t0\t1:ab\t6869,6a6b\t0") {
		t.Errorf("the fallback: another date did not change the id")
	}
	if id("m\tx"+fb) == id("m\tx\t1\t12\t3\t0\t0\t0\t1:ac\t6869,6a6b\t0") {
		t.Errorf("the fallback: another addr did not change the id")
	}
	if id("m\tx\t1\t12\t3\t0\t0\t0\t.\t.\t0") == id("m\tx\t1\t12\t3\t0\t0\t0\t.\tx\t0") {
		t.Errorf("the fallback: no text part and one empty part gave one id")
	}
	if id("m\tx"+fb) != id("m\tx\t1\t12\t3\t0\t0\t0\t1:ab\t6869,6a6b\t9") {
		t.Errorf("the fallback: the media count moved the id")
	}
	// with an m_id: the dates, the addrs, the texts and the media count do not move the id; msg_box does
	const mid = "m\t6d31"
	if id(mid+fb) != id(mid+"\t1\t99\t98\t0\t0\t0\t.\t.\t4") {
		t.Errorf("an MMS with an m_id: the dates, addrs or texts moved the id, so it did not key by m_id")
	}
	if id(mid+fb) == id(mid+"\t2\t12\t3\t0\t0\t0\t1:ab\t6869,6a6b\t0") {
		t.Errorf("an MMS with an m_id: another msg_box gave the same id")
	}
	if id(mid+fb) == id("m\t6d32"+fb) {
		t.Errorf("an MMS with an m_id: another m_id gave the same id")
	}
}

// recSmsSeed writes the earlier sms and mms tables and returns their paths.
func recSmsSeed(t *testing.T, prof, pass string) (string, string) {
	t.Helper()
	if rc, out := recSmsDo(t, prof, pass, recSmsFixture); rc != 0 {
		t.Fatalf("the earlier tables: rc %d %q", rc, out)
	}
	fs, fm := recBaseFile(prof, pass, "sms"), recBaseFile(prof, pass, "mms")
	for _, f := range []string{fs, fm} {
		if _, err := os.Stat(f); err != nil {
			t.Fatalf("the earlier table was not written")
		}
	}
	return fs, fm
}

// recSmsGone fails the test when either table is there.
func recSmsGone(t *testing.T, what, fs, fm string) {
	t.Helper()
	if _, err := os.Stat(fs); err == nil {
		t.Errorf("%s: the sms table was kept", what)
	}
	if _, err := os.Stat(fm); err == nil {
		t.Errorf("%s: the mms table was kept", what)
	}
}

// TestRecSmsStrict is Q4: any shape but the contract reads `unread parse` and leaves neither table; so do no key and a
// failed write, each with its own word.
func TestRecSmsStrict(t *testing.T) {
	const prof, pass = "rsStrictProf", "pw-sms-strict"
	s := "s\t1\tabcd\t12\t3\t6869\t0\t0\t0"
	m := "m\t6d31\t1\t12\t3\t0\t0\t0\t1:ab\t6869\t0"
	cases := map[string]string{
		"no end":                    s + "\n",
		"an eight-field s row":      "s\t1\tabcd\t12\t3\t6869\t0\t0\nend 1\n",
		"a ten-field s row":         s + "\t0\nend 1\n",
		"a ten-field m row":         "m\t6d31\t1\t12\t3\t0\t0\t0\t1:ab\t6869\nend 1\n",
		"a twelve-field m row":      m + "\t0\nend 1\n",
		"an s row of m's width":     "s\t6d31\t1\t12\t3\t0\t0\t0\t1:ab\t6869\t0\nend 1\n",
		"a bad kind letter":         "t" + s[1:] + "\nend 1\n",
		"a kind word":               "sms" + s[1:] + "\nend 1\n",
		"end 1 for 2 rows":          s + "\n" + m + "\nend 1\n",
		"end 3 for 2 rows":          s + "\n" + m + "\nend 3\n",
		"end 0 after a row":         s + "\nend 0\n",
		"an addr token with no :":   "m\t6d31\t1\t12\t3\t0\t0\t0\t1ab\t6869\t0\nend 1\n",
		"an addr value bad hex":     "m\t6d31\t1\t12\t3\t0\t0\t0\t1:zz\t6869\t0\nend 1\n",
		"an addr type not a number": "m\t6d31\t1\t12\t3\t0\t0\t0\ta:ab\t6869\t0\nend 1\n",
		"an empty addr token":       "m\t6d31\t1\t12\t3\t0\t0\t0\t1:ab,\t6869\t0\nend 1\n",
		"an empty addrs field":      "m\t6d31\t1\t12\t3\t0\t0\t0\t\t6869\t0\nend 1\n",
		"an addr value with a :":    "m\t6d31\t1\t12\t3\t0\t0\t0\t1:ab:cd\t6869\t0\nend 1\n",
		"an empty text part":        "m\t6d31\t1\t12\t3\t0\t0\t0\t1:ab\t6869,\t0\nend 1\n",
		"an empty texts field":      "m\t6d31\t1\t12\t3\t0\t0\t0\t1:ab\t\t0\nend 1\n",
		"a negative media":          "m\t6d31\t1\t12\t3\t0\t0\t0\t1:ab\t6869\t-1\nend 1\n",
		"a NULL media":              "m\t6d31\t1\t12\t3\t0\t0\t0\t1:ab\t6869\t-\nend 1\n",
		"a ten-digit media":         "m\t6d31\t1\t12\t3\t0\t0\t0\t1:ab\t6869\t1234567890\nend 1\n",
		"a bad m_id":                "m\t6d3\t1\t12\t3\t0\t0\t0\t1:ab\t6869\t0\nend 1\n",
		"a bad integer":             "s\t1\tabcd\t1a\t3\t6869\t0\t0\t0\nend 1\n",
		"an empty body":             "s\t1\tabcd\t12\t3\t\t0\t0\t0\nend 1\n",
		"a blank line":              s + "\n\nend 2\n",
		"trailing text after end":   s + "\nend 1\ntrailing\n",
		"two ends":                  s + "\nend 1\nend 1\n",
		"end without count":         s + "\nend \n",
		"a newline alone":           "\n",
	}
	for name, in := range cases {
		recBaseEnv(t, "1", prof, recBaseDK1)
		fs, fm := recSmsSeed(t, prof, pass)
		rc, out := recSmsDo(t, prof, pass, in)
		if rc != 1 || out != "rec base sms: unread parse\n" {
			t.Errorf("%s: rc %d %q, want 1 and unread parse", name, rc, out)
		}
		recSmsGone(t, name, fs, fm)
	}
	// over the 64 MiB bound
	recBaseEnv(t, "1", prof, recBaseDK1)
	var out bytes.Buffer
	big := io.LimitReader(recBaseDigitReader{}, recBaseMaxInput+2)
	if rc := recBaseRun([]string{"s3", prof, pass, "sms"}, big, &out); rc != 1 || out.String() != "rec base sms: unread parse\n" {
		t.Errorf("oversized input: rc %d %q", rc, out.String())
	}
	// no DK, or a resolver panic: unread key, and both earlier tables go
	for what, r := range map[string]func(string, string, string) []byte{
		"no DK":            func(string, string, string) []byte { return nil },
		"a resolver panic": func(string, string, string) []byte { panic("store key " + prof) },
	} {
		recBaseEnv(t, "1", prof, recBaseDK1)
		fs, fm := recSmsSeed(t, prof, pass)
		recBaseResolveDK = r
		if rc, out := recSmsDo(t, prof, pass, recSmsFixture); rc != 1 || out != "rec base sms: unread key\n" {
			t.Errorf("%s: rc %d %q, want 1 and unread key", what, rc, out)
		}
		recSmsGone(t, what, fs, fm)
	}
	// the second write fails (a non-empty directory where the mms table goes): the first table goes too
	recBaseEnv(t, "1", prof, recBaseDK1)
	fs, fm := recBaseFile(prof, pass, "sms"), recBaseFile(prof, pass, "mms")
	if err := os.MkdirAll(filepath.Join(fm, "block"), 0o700); err != nil {
		t.Fatal(err)
	}
	if rc, out := recSmsDo(t, prof, pass, recSmsFixture); rc != 1 || out != "rec base sms: unread write\n" {
		t.Errorf("a failed mms write: rc %d %q, want 1 and unread write alone", rc, out)
	}
	if _, err := os.Stat(fs); err == nil {
		t.Errorf("a failed mms write: the sms table was kept")
	}
}

// TestRecSmsOff is Q5: with NOWHERE_CONVERGE unset or 0, the sms kind reads nothing, resolves nothing, writes nothing
// and prints nothing.
func TestRecSmsOff(t *testing.T) {
	const prof, pass = "rsOffProf", "pw-sms-off"
	for _, mode := range []string{"", "0"} {
		calls := recBaseEnv(t, mode, prof, recBaseDK1)
		if mode == "" {
			os.Unsetenv("NOWHERE_CONVERGE")
		}
		in := &recBaseCountingReader{}
		var out bytes.Buffer
		if rc := recBaseRun([]string{"s3", prof, pass, "sms"}, in, &out); rc != 0 {
			t.Errorf("mode %q: rc %d, want 0", mode, rc)
		}
		if in.read || *calls != 0 || out.Len() != 0 {
			t.Errorf("mode %q: read stdin %v, resolved %d, printed %q", mode, in.read, *calls, out.String())
		}
		if ents, _ := os.ReadDir(os.Getenv("NOWHERE_STATE")); len(ents) != 0 {
			t.Errorf("mode %q: the state dir holds %d entries, want none", mode, len(ents))
		}
	}
}

// recSmsLoad reads a table and checks its version and kind.
func recSmsLoad(t *testing.T, f, kind string) recBaseTable {
	t.Helper()
	var tb recBaseTable
	if !convergeRead(f, &tb) {
		t.Fatalf("the %s table does not read", kind)
	}
	if tb.V != 1 || tb.Kind != kind {
		t.Errorf("the %s table: v %d kind %q", kind, tb.V, tb.Kind)
	}
	return tb
}

// TestRecSmsRun is Q6: the verb's sms kind writes both tables and the two measurement lines, and the summary gets
// both lines, which signinSummaryStatus reads.
func TestRecSmsRun(t *testing.T) {
	const prof, pass = "rsRunProf", "pw-sms-run"
	recBaseEnv(t, "measure", prof, recBaseDK1)
	sum := filepath.Join(t.TempDir(), "signin-summary.12")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", sum)
	t.Setenv("NOWHERE_MMS_PARTS", "3 70000 65536") // NWP-20270103-01: roamd's app_parts measurement
	rc, out := recSmsDo(t, prof, pass, recSmsFixture)
	if rc != 0 {
		t.Fatalf("rc %d %q, want 0", rc, out)
	}
	fs, fm := recBaseFile(prof, pass, "sms"), recBaseFile(prof, pass, "mms")
	if filepath.Dir(fs) != filepath.Join(convergeDir(), "rec") || filepath.Dir(fm) != filepath.Join(convergeDir(), "rec") || fs == fm {
		t.Errorf("the two tables are not two files under convergeDir()/rec")
	}
	ss, err := os.Stat(fs)
	if err != nil {
		t.Fatal(err)
	}
	sm, err := os.Stat(fm)
	if err != nil {
		t.Fatal(err)
	}
	if ss.Mode().Perm() != 0o600 || sm.Mode().Perm() != 0o600 {
		t.Errorf("the tables' modes are %v and %v, want 0600", ss.Mode().Perm(), sm.Mode().Perm())
	}
	// field_bytes. SMS: 12+13 + 1+13+13+1+1+1, the same again, 0+0 + 1+13+1+0+0+1 = 126.
	// MMS: 10 + 1+10+10+1+1+1 + 57 (the addrs as printed) + 13+0 = 104; 0 + 1+10+1+1+1+1 + 1 = 16;
	// 0 + 1+10+0+1+0+0 + 5 + 11 = 28: 148. media 2+0+1. NWP-20270103-01: two of the three MMS hold media, and the
	// part files are roamd's three of 70000 bytes, the largest 65536 (both in the lt256k bucket).
	sl := "rows=3 dup=1 field_bytes=126 table_bytes=" + strconv.FormatInt(ss.Size(), 10)
	ml := "rows=3 dup=0 field_bytes=148 media=3 table_bytes=" + strconv.FormatInt(sm.Size(), 10) +
		" media_msgs=2 part_files=3 part_bytes=lt256k part_max=lt256k"
	if want := "rec base sms: " + sl + "\nrec base mms: " + ml + "\n"; out != want {
		t.Errorf("the lines %q, want %q", out, want)
	}
	ts, tm := recSmsLoad(t, fs, "sms"), recSmsLoad(t, fm, "mms")
	if len(ts.IDs) != 2 || len(tm.IDs) != 3 {
		t.Errorf("%d sms ids and %d mms ids, want 2 and 3", len(ts.IDs), len(tm.IDs))
	}
	first := recSmsOne(t, strings.SplitN(recSmsFixture, "\n", 2)[0])
	if ts.IDs[recSmsHexID(recBaseDK1, first)] != recSmsHexDigest(recBaseDK1, first) {
		t.Errorf("the duplicate SMS: the first row's digest was not kept")
	}
	for _, l := range strings.Split(recSmsFixture, "\n")[3:6] {
		r := recMmsOne(t, l)
		if tm.IDs[recMmsHexID(recBaseDK1, r)] != recMmsHexDigest(recBaseDK1, r) {
			t.Errorf("an MMS's id or digest is not in the mms table")
		}
	}
	b, err := os.ReadFile(sum)
	if err != nil {
		t.Fatal(err)
	}
	if want := "v=1 recbase kind=sms " + sl + "\nv=1 recbase kind=mms " + ml + "\n"; string(b) != want {
		t.Errorf("the summary %q, want %q", b, want)
	}
	got := signinSummaryStatus(sum)
	want := map[string]string{
		"signin_recbase_sms_rows": "3", "signin_recbase_sms_dup": "1", "signin_recbase_sms_field_bytes": "126",
		"signin_recbase_sms_table_bytes": strconv.FormatInt(ss.Size(), 10),
		"signin_recbase_mms_rows":        "3", "signin_recbase_mms_dup": "0", "signin_recbase_mms_field_bytes": "148",
		"signin_recbase_mms_media": "3", "signin_recbase_mms_table_bytes": strconv.FormatInt(sm.Size(), 10),
		"signin_recbase_mms_media_msgs": "2", "signin_recbase_mms_part_files": "3",
		"signin_recbase_mms_part_bytes": "lt256k", "signin_recbase_mms_part_max": "lt256k",
	}
	if len(got) != len(want) {
		t.Errorf("%d summary keys %v, want %v", len(got), got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
	// NWP-20270103-01: what roamd hands in NOWHERE_MMS_PARTS. `none` (no app_parts dir) is three zeros; anything but
	// exactly three decimals of at most 15 digits is `?` for all three, the raw value never printed.
	for _, c := range []struct{ env, tail string }{
		{"none", " media_msgs=2 part_files=0 part_bytes=0 part_max=0"},
		{"", " media_msgs=2 part_files=? part_bytes=? part_max=?"},
		{"unset", " media_msgs=2 part_files=? part_bytes=? part_max=?"},
		{"unread", " media_msgs=2 part_files=? part_bytes=? part_max=?"},
		{"3 x 5", " media_msgs=2 part_files=? part_bytes=? part_max=?"},
		{"3 70000 65536 1", " media_msgs=2 part_files=? part_bytes=? part_max=?"},
		{"3 1234567890123456 65536", " media_msgs=2 part_files=? part_bytes=? part_max=?"},
	} {
		recBaseEnv(t, "measure", prof, recBaseDK1)
		t.Setenv("NOWHERE_SIGNIN_SUMMARY", sum)
		if c.env == "unset" {
			os.Unsetenv("NOWHERE_MMS_PARTS")
		} else {
			t.Setenv("NOWHERE_MMS_PARTS", c.env)
		}
		os.Remove(sum)
		rc, out := recSmsDo(t, prof, pass, recSmsFixture)
		lines := strings.Split(strings.TrimSuffix(out, "\n"), "\n")
		if rc != 0 || len(lines) != 2 || !strings.HasPrefix(lines[1], "rec base mms: rows=3 dup=0 field_bytes=148 media=3 table_bytes=") ||
			!strings.HasSuffix(lines[1], c.tail) {
			t.Errorf("NOWHERE_MMS_PARTS %q: rc %d %q, want the mms line to end %q", c.env, rc, out, c.tail)
		}
		if sb, _ := os.ReadFile(sum); !strings.HasSuffix(string(sb), c.tail+"\n") {
			t.Errorf("NOWHERE_MMS_PARTS %q: the summary %q, want the mms line to end %q", c.env, sb, c.tail)
		}
	}
	t.Setenv("NOWHERE_MMS_PARTS", "3 70000 65536")
	// two phones on one profile: the same tables, byte for byte
	sb, _ := os.ReadFile(fs)
	mb, _ := os.ReadFile(fm)
	recBaseEnv(t, "1", prof, recBaseDK1)
	if rc, out := recSmsDo(t, prof, pass, recSmsFixture); rc != 0 {
		t.Fatalf("the second phone: rc %d %q", rc, out)
	}
	sb2, _ := os.ReadFile(recBaseFile(prof, pass, "sms"))
	mb2, _ := os.ReadFile(recBaseFile(prof, pass, "mms"))
	if !bytes.Equal(sb, sb2) || !bytes.Equal(mb, mb2) {
		t.Errorf("two phones on one profile wrote different tables")
	}
	// one kind only, and no rows at all: both tables are written
	for in, wantOut := range map[string][2]string{
		"s\t1\tabcd\t12\t3\t6869\t0\t0\t0\nend 1\n": {"rows=1 dup=0 field_bytes=", "rows=0 dup=0 field_bytes=0 media=0 "},
		"end 0\n": {"rows=0 dup=0 field_bytes=0 ", "rows=0 dup=0 field_bytes=0 media=0 "},
	} {
		recBaseEnv(t, "1", prof, recBaseDK1)
		rc, out := recSmsDo(t, prof, pass, in)
		lines := strings.Split(strings.TrimSuffix(out, "\n"), "\n")
		if rc != 0 || len(lines) != 2 || !strings.HasPrefix(lines[0], "rec base sms: "+wantOut[0]) ||
			!strings.HasPrefix(lines[1], "rec base mms: "+wantOut[1]) {
			t.Errorf("%q: rc %d %q", in, rc, out)
			continue
		}
		recSmsLoad(t, recBaseFile(prof, pass, "sms"), "sms")
		if tm := recSmsLoad(t, recBaseFile(prof, pass, "mms"), "mms"); len(tm.IDs) != 0 {
			t.Errorf("%q: the mms table holds %d ids", in, len(tm.IDs))
		}
	}
	// the call kind is unchanged beside it; another kind is still refused
	recBaseEnv(t, "1", prof, recBaseDK1)
	if rc, out := recBaseDo(t, prof, pass, recBaseThree); rc != 0 || !strings.HasPrefix(out, "rec base call: rows=3 dup=0 field_bytes=66 ") {
		t.Errorf("kind call: rc %d %q", rc, out)
	}
	var o bytes.Buffer
	if rc := recBaseRun([]string{"s3", prof, pass, "mms"}, strings.NewReader(recSmsFixture), &o); rc != 2 ||
		o.String() != "rec base: refused (usage: rec-base <store> <profile> <pass> <call|sms|contact|event>)\n" {
		t.Errorf("kind mms: rc %d %q, want 2 and the usage line", rc, o.String())
	}
}

// TestRecMmsBytesBucket (NWP-20270103-01): every edge of the fixed byte ladder, each bound strict, k = 1024.
func TestRecMmsBytesBucket(t *testing.T) {
	const k, m, g = 1024, 1024 * 1024, 1024 * 1024 * 1024
	for _, c := range []struct {
		n    int64
		want string
	}{
		{0, "0"}, {1, "lt16k"}, {16*k - 1, "lt16k"}, {16 * k, "lt64k"}, {64*k - 1, "lt64k"}, {64 * k, "lt256k"},
		{256*k - 1, "lt256k"}, {256 * k, "lt1m"}, {m - 1, "lt1m"}, {m, "lt4m"}, {4*m - 1, "lt4m"}, {4 * m, "lt16m"},
		{16*m - 1, "lt16m"}, {16 * m, "lt64m"}, {64*m - 1, "lt64m"}, {64 * m, "lt256m"}, {256*m - 1, "lt256m"},
		{256 * m, "lt1g"}, {g - 1, "lt1g"}, {g, "ge1g"}, {999999999999999, "ge1g"},
	} {
		if got := recMmsBytesBucket(c.n); got != c.want {
			t.Errorf("recMmsBytesBucket(%d) = %q, want %q", c.n, got, c.want)
		}
	}
	for _, c := range []struct{ env, f, b, x string }{
		{"none", "0", "0", "0"}, {"3 90001 70000", "3", "lt256k", "lt256k"}, {"0 0 0", "0", "0", "0"},
		{"2 999999999999999 1073741824", "2", "ge1g", "ge1g"}, {"unread", "?", "?", "?"}, {"", "?", "?", "?"},
		{"3 x 5", "?", "?", "?"}, {"1 2", "?", "?", "?"}, {"1 2 3 4", "?", "?", "?"}, {"1  2 3", "?", "?", "?"},
		{"1 2 1234567890123456", "?", "?", "?"}, {"-1 2 3", "?", "?", "?"}, {" 1 2 3", "?", "?", "?"},
	} {
		if f, b, x := recMmsPartsMeasure(c.env); f != c.f || b != c.b || x != c.x {
			t.Errorf("recMmsPartsMeasure(%q) = %q %q %q, want %q %q %q", c.env, f, b, x, c.f, c.b, c.x)
		}
	}
}

// TestRecSmsEmpty is Q7: an empty stdin reads `unread empty`, resolves no key and removes both earlier tables.
func TestRecSmsEmpty(t *testing.T) {
	const prof, pass = "rsEmptyProf", "pw-sms-empty"
	for _, mode := range []string{"measure", "1"} {
		calls := recBaseEnv(t, mode, prof, recBaseDK1)
		fs, fm := recSmsSeed(t, prof, pass)
		before := *calls
		rc, out := recSmsDo(t, prof, pass, "")
		if rc != 1 || out != "rec base sms: unread empty\n" {
			t.Errorf("%s: empty input: rc %d %q, want 1 and unread empty", mode, rc, out)
		}
		if *calls != before {
			t.Errorf("%s: empty input resolved a key %d time(s)", mode, *calls-before)
		}
		recSmsGone(t, mode+": empty input", fs, fm)
	}
}

// TestRecSmsNoNames is Q8: no line holds an address, a body, an m_id, a text part, an identity, a digest, the
// profile, the passphrase or a path.
func TestRecSmsNoNames(t *testing.T) {
	const prof, pass = "rsNoNamesProfile", "pw-sms-nonames-secret"
	recBaseEnv(t, "1", prof, recBaseDK1)
	sum := filepath.Join(t.TempDir(), "signin-summary.13")
	t.Setenv("NOWHERE_SIGNIN_SUMMARY", sum)
	t.Setenv("NOWHERE_MMS_PARTS", "2 20001 20000") // NWP-20270103-01: the part-bytes tail is on the lines checked
	_, okOut := recSmsDo(t, prof, pass, recSmsFixture)
	if !strings.Contains(okOut, " media_msgs=2 part_files=2 part_bytes=lt64k part_max=lt64k\n") {
		t.Errorf("the success lines %q do not carry the part-bytes tail", okOut)
	}
	ts := recSmsLoad(t, recBaseFile(prof, pass, "sms"), "sms")
	tm := recSmsLoad(t, recBaseFile(prof, pass, "mms"), "mms")
	forbidden := []string{prof, pass, recBaseFile(prof, pass, "sms"), recBaseFile(prof, pass, "mms")}
	for _, s := range []string{recSmsAddr, recSmsAddr2, recSmsBody, recSmsMID, recSmsText, recSmsText2} {
		forbidden = append(forbidden, s, recSmsHx(s), strings.ToUpper(recSmsHx(s)))
	}
	for _, tb := range []recBaseTable{ts, tm} {
		for id, dg := range tb.IDs {
			forbidden = append(forbidden, id, dg)
		}
	}
	sb, _ := os.ReadFile(sum)
	_, parseOut := recSmsDo(t, prof, pass, strings.TrimSuffix(recSmsFixture, "end 6\n")) // no end: unread parse
	_, keyOut := recSmsDo(t, prof+"x", pass, recSmsFixture)                              // another profile: unread key
	_, refOut := recSmsDo(t, prof+"#de", pass, recSmsFixture)                            // scoped: refused
	for what, text := range map[string]string{"the success lines": okOut, "the unread parse line": parseOut,
		"the unread key line": keyOut, "the refusal": refOut, "the summary": string(sb)} {
		for _, f := range forbidden {
			if strings.Contains(text, f) {
				t.Errorf("%s holds an address, body, text, id, digest, profile or path: %q", what, text)
			}
		}
	}
}
