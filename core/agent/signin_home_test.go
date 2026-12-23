package main

// NWP-20261211-16: the gate's tap-to-home, create and switch times as sign-in summary lines, status keys and the day
// summary's home field (signin_home.go).

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// signinHomeGateKeys are the three keys the gate's lines give.
var signinHomeGateKeys = []string{"signin_home_ms", "signin_create_ms", "signin_switch_ms"}

// signinHomeSetup seats a live session of uid in a fresh dest, with a fresh state dir, and sets the peer to the user-0
// gate. It returns dest and the session's summary path.
func signinHomeSetup(t *testing.T, name, uid string) (dest, sum string) {
	t.Helper()
	dest = dsSetup(t, name, uid, 10123)
	return dest, filepath.Join(loginStateDir(), signinSummaryPrefix+uid)
}

// signinHomeVerb sends one SIGNIN-HOME request with its five lines through the real handleLogin.
func signinHomeVerb(t *testing.T, dest, lines string) string {
	t.Helper()
	c := &dsConn{r: strings.NewReader("SIGNIN-HOME\n" + lines)}
	handleLogin(c, dest)
	return strings.TrimSpace(c.out.String())
}

func TestSigninHomeKeys(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 phase=in ms=50000\nv=1 phase=home ms=88000\nv=1 phase=create ms=4100\nv=1 phase=switch ms=2300\n"))
	want := map[string]string{"signin_in_ms": "50000", "signin_home_ms": "88000", "signin_create_ms": "4100", "signin_switch_ms": "2300"}
	if len(got) != len(want) {
		t.Errorf("%d keys %v, want %v", len(got), got, want)
	}
	for k, v := range want {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
}

func TestSigninHomeAbsent(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 phase=in ms=50000\nv=1 phase=reown ms=10\nv=1 phase=acct ms=20\n"))
	if got["signin_summary"] != "" || got["signin_in_ms"] != "50000" {
		t.Fatalf("a summary without the gate's lines: %v", got)
	}
	for _, k := range signinHomeGateKeys {
		if v, ok := got[k]; ok {
			t.Errorf("%s = %q, want no key", k, v)
		}
	}
}

// Two home lines (a summary written twice): the later is the value, not the sum; reown still adds.
func TestSigninHomeLaterReplaces(t *testing.T) {
	got := signinSummaryStatus(signinSummaryPlant(t, t.TempDir(), "s",
		"v=1 phase=home ms=9000\nv=1 phase=create ms=300\nv=1 phase=switch ms=200\nv=1 phase=reown ms=5\nv=1 phase=reown ms=6\n"+
			"v=1 phase=home ms=7000\nv=1 phase=create ms=400\nv=1 phase=switch ms=100\n"))
	for k, v := range map[string]string{"signin_home_ms": "7000", "signin_create_ms": "400", "signin_switch_ms": "100", "signin_reown_ms": "11"} {
		if got[k] != v {
			t.Errorf("%s = %q, want %q", k, got[k], v)
		}
	}
}

func TestSigninHomeVerb(t *testing.T) {
	dest, sum := signinHomeSetup(t, "shtest01", "21")
	const prior = "v=1 phase=in ms=50000\n"
	if err := os.WriteFile(sum, []byte(prior), 0o600); err != nil {
		t.Fatal(err)
	}
	for label, req := range map[string]string{
		"another uid":     "22\n9000\n3000\n2000\n0\n",
		"a letter":        "21\n90a0\n3000\n2000\n0\n",
		"13 digits":       "21\n1000000000000\n3000\n2000\n0\n",
		"a 10-digit uid":  "0000000021\n9000\n3000\n2000\n0\n",
		"an empty ms":     "21\n\n3000\n2000\n0\n",
		"switch > home":   "21\n9000\n3000\n9001\n0\n",
		"create > home":   "21\n9000\n9001\n2000\n0\n",
		"four lines":      "21\n9000\n3000\n2000\n",
		"no final ending": "21\n9000\n3000\n2000\n0",
	} {
		if got := signinHomeVerb(t, dest, req); got != "ERR-ARGS" {
			t.Errorf("%s: %q, want ERR-ARGS", label, got)
		}
		if b, err := os.ReadFile(sum); err != nil || string(b) != prior {
			t.Errorf("%s: the summary reads %q (%v), want it unchanged", label, b, err)
		}
	}
	if got := signinHomeVerb(t, dest, "21\n9000\n3000\n2000\n0\n"); got != "OK" {
		t.Fatalf("a good request: %q, want OK", got)
	}
	want := prior + "v=1 phase=home ms=9000\nv=1 phase=create ms=3000\nv=1 phase=switch ms=2000\n"
	if b, err := os.ReadFile(sum); err != nil || string(b) != want {
		t.Fatalf("the summary reads %q (%v), want %q", b, err, want)
	}
	if fi, err := os.Stat(sum); err != nil || fi.Mode().Perm() != 0o600 {
		t.Errorf("the summary's mode: %v %v", fi, err)
	}
	// home equal to switch and to create is a good request (the bound is inclusive).
	if got := signinHomeVerb(t, dest, "21\n500\n500\n500\n0\n"); got != "OK" {
		t.Errorf("home == create == switch: %q, want OK", got)
	}
	st := signinSummaryStatus(sum)
	for k, v := range map[string]string{"signin_home_ms": "500", "signin_create_ms": "500", "signin_switch_ms": "500", "signin_in_ms": "50000"} {
		if st[k] != v {
			t.Errorf("after two good requests %s = %q, want %q", k, st[k], v)
		}
	}
}

// No live session: nothing to time, nothing written.
func TestSigninHomeVerbNoSession(t *testing.T) {
	dest, _ := signinHomeSetup(t, "", "")
	if got := signinHomeVerb(t, dest, "21\n9000\n3000\n2000\n0\n"); got != "ERR-ARGS" {
		t.Errorf("no session: %q, want ERR-ARGS", got)
	}
	if _, err := os.Stat(filepath.Join(loginStateDir(), signinSummaryPrefix+"21")); err == nil {
		t.Error("no session: a summary was written")
	}
}

// A state dir the append cannot open answers ERR-STATE.
func TestSigninHomeVerbWriteFails(t *testing.T) {
	dest, _ := signinHomeSetup(t, "shtest03", "23")
	t.Setenv("NOWHERE_STATE", filepath.Join(t.TempDir(), "missing"))
	if got := signinHomeVerb(t, dest, "23\n9000\n3000\n2000\n0\n"); got != "ERR-STATE" {
		t.Errorf("an unwritable state dir: %q, want ERR-STATE", got)
	}
}

func TestDaySummarySigninHome(t *testing.T) {
	dsSetup(t, "shtest04", "", 0)
	sum := filepath.Join(loginStateDir(), signinSummaryPrefix+"24")
	vault := "v=1 scope=vault ms=1500 chunks=3 cached=1 fetched=2 heal_ms=0 store_reads=3 cap_calls=1 fetched_bytes=0 wait_ms=0 write_ms=0 unfetched_pkgs=0 unfetched_bytes=0 unfetched_chunks=0\n"
	if err := os.WriteFile(sum, []byte(vault), 0o600); err != nil {
		t.Fatal(err)
	}
	if got, want := daySummarySigninLine("24"), "v=1 t=1800000000 ev=signin ms=1500+-+-+-+- home=-"; got != want {
		t.Errorf("no home line: %q, want %q", got, want)
	}
	if err := os.WriteFile(sum, []byte(vault+"v=1 phase=home ms=88000\nv=1 phase=create ms=4100\nv=1 phase=switch ms=2300\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	line := daySummarySigninLine("24")
	if want := "v=1 t=1800000000 ev=signin ms=1500+-+-+-+- home=88000"; line != want {
		t.Errorf("with a home line: %q, want %q", line, want)
	}
	for _, l := range []string{line, "v=1 t=1 ev=signin ms=1+2+3+4+5 home=-"} {
		if _, ok := daySummaryLineT(l); !ok {
			t.Errorf("%q does not read as a day-summary line", l)
		}
	}
	for _, l := range []string{"v=1 t=1 ev=signin ms=1+2+3+4+5", "v=1 t=1 ev=signin ms=1+2+3+4+5 home=alice", "v=1 t=1 ev=signin ms=1+2+3+4+5 home=1000000000000"} {
		if _, ok := daySummaryLineT(l); ok {
			t.Errorf("%q reads as a day-summary line", l)
		}
	}
}
