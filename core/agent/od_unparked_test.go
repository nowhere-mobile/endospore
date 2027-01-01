package main

import (
	"io"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// NWP-20270107-36 (h55 #4): MATERIALIZE-APP downloads nothing for a package whose data the sign-in could not park.

const odUnparkedPkg = "org.example.notes"

// odUnparkedAsk runs MATERIALIZE-APP for odUnparkedPkg in uid 12's session with both seams replaced. setup makes the
// list, or not, at the path it is given. It returns the reply, how often each seam was called, and stderr.
func odUnparkedAsk(t *testing.T, name string, stream bool, setup func(list string)) (reply string, sets, ops int, logged string) {
	t.Helper()
	odState(t)
	dest := t.TempDir()
	if err := markRoamSession(dest, name, "pass-"+name, "12", ""); err != nil {
		t.Fatal(err)
	}
	setup(filepath.Join(dest, "od-unparked.12"))
	oldSet, oldOp := materializeAppSet, materializeWorker
	defer func() { materializeAppSet, materializeWorker = oldSet, oldOp }()
	materializeAppSet = func(dest, name, pass, uid, pkg string, onProg func(string)) (bool, string) {
		sets++
		return false, ""
	}
	materializeWorker = func(dest, op, name, pass, uid, seSecret, kind, srcUnit, intent string, onProg func(string)) string {
		ops++
		return "OK " + srcUnit
	}
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	oldErr := os.Stderr
	os.Stderr = w
	errText := make(chan string, 1)
	go func() { b, _ := io.ReadAll(r); r.Close(); errText <- string(b) }()
	cli, srv := net.Pipe()
	done := make(chan struct{})
	go func() {
		defer close(done)
		defer srv.Close()
		handleMaterializeApp(srv, dest, odUnparkedPkg, stream)
	}()
	b, _ := io.ReadAll(cli)
	<-done
	os.Stderr = oldErr
	w.Close()
	return strings.TrimSpace(string(b)), sets, ops, <-errText
}

func odUnparkedWrite(t *testing.T, text string) func(string) {
	return func(list string) {
		if err := os.WriteFile(list, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
}

func TestOdUnparkedListedIsRefused(t *testing.T) {
	for _, stream := range []bool{false, true} {
		reply, sets, ops, logged := odUnparkedAsk(t, "unparked-listed", stream,
			odUnparkedWrite(t, "com.a\n"+odUnparkedPkg+"\ncom.b\n"))
		if reply != "ERR-UNPARKED" {
			t.Errorf("stream=%v: reply %q, want ERR-UNPARKED", stream, reply)
		}
		if sets != 0 || ops != 0 {
			t.Errorf("stream=%v: the prefetch ran %d time(s) and the worker %d, want none", stream, sets, ops)
		}
		if l := odLease(odUnparkedPkg); !l.IsZero() {
			t.Errorf("stream=%v: a refused package holds a lease to %v", stream, l)
		}
		if strings.Count(logged, "ERR-UNPARKED") != 1 {
			t.Errorf("stream=%v: want one refusal line, got %q", stream, logged)
		}
		if strings.Contains(logged, odUnparkedPkg) || strings.Contains(logged, "unparked-listed") {
			t.Errorf("stream=%v: the log names the package or the profile: %q", stream, logged)
		}
	}
}

func TestOdUnparkedOtherListsAskTheWorker(t *testing.T) {
	for _, c := range []struct {
		what  string
		setup func(string)
	}{
		{"longer and shorter names", odUnparkedWrite(t, odUnparkedPkg+".pro\ncom."+odUnparkedPkg+"\norg.example\n")},
		{"an empty file", odUnparkedWrite(t, "")},
		{"no file", func(string) {}},
		{"a directory", func(list string) {
			if err := os.Mkdir(list, 0o700); err != nil {
				t.Fatal(err)
			}
		}},
	} {
		t.Run(c.what, func(t *testing.T) {
			reply, sets, ops, _ := odUnparkedAsk(t, "unparked-other", false, c.setup)
			if reply != "OK "+odUnparkedPkg || sets != 1 || ops != 1 {
				t.Errorf("reply %q, prefetch %d, worker %d; want OK and one of each", reply, sets, ops)
			}
		})
	}
}

// A uid that is not all digits never names a list, whatever is at the path.
func TestOdUnparkedUidMustBeDigits(t *testing.T) {
	dest := t.TempDir()
	for _, uid := range []string{"", "1a", "12"} {
		odUnparkedWrite(t, odUnparkedPkg+"\n")(filepath.Join(dest, "od-unparked."+uid))
		if got, want := odUnparkedListed(dest, uid, odUnparkedPkg), uid == "12"; got != want {
			t.Errorf("uid %q: listed=%v, want %v", uid, got, want)
		}
	}
}

// The writer, roamd's own reader and the daemon must name one file: a drift is silent, and nothing would be refused.
func TestOdUnparkedNameMatchesRoamd(t *testing.T) {
	b, err := os.ReadFile("../vendor-common/bin/nowhere_roamd.sh")
	if err != nil {
		t.Fatal(err)
	}
	for fn, want := range map[string]string{
		"reap_stale_ondemand": `_out="$STATE/` + odUnparkedPrefix + `$uid"`,
		"od_unparked_has":     `cat "$STATE/` + odUnparkedPrefix + `$uid"`,
	} {
		body := regexp.MustCompile(`(?s)\n` + fn + `\(\) \{\n(.*?)\n\}\n`).FindSubmatch(b)
		if body == nil {
			t.Errorf("no %s in nowhere_roamd.sh", fn)
			continue
		}
		if !strings.Contains(string(body[1]), want) {
			t.Errorf("%s does not hold %s", fn, want)
		}
	}
}
