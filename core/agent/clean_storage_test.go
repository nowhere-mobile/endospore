package main

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"
)

// NWP-20270107-27: BOOT-SWEEP finishes the clean-up of a removed user that an Android restart cut off.
//
// Each case goes through the real BOOT-SWEEP arm with a fake worker, and asserts the worker ops in order with their
// user id and name field, the reply, the mailbox of user 15, and that no log line holds a credential.
func TestBootSweepFinishesACutOffReap(t *testing.T) {
	const (
		name   = "bootsweep-cutoff"
		pass   = "cutoff-horse-battery"
		secret = "c0ffee5ec7e7"
		full   = name + "\n" + pass + "\n15\n\n"
	)
	queue := func(p *string, uid string) func(*testing.T) {
		return func(*testing.T) {
			pendingReapMu.Lock()
			*p = uid
			pendingReapMu.Unlock()
		}
	}
	runs := []string{"cleanstorage 15 late", "bootsweep 0 x"}
	none := []string{"bootsweep 0 x"}
	for _, c := range []struct {
		label string
		creds string // "" = no file
		setup func(t *testing.T)
		ops   []string
	}{
		{"the user is gone", full, nil, runs},
		{"with a chip secret", name + "\n" + pass + "\n15\n" + secret + "\n", nil, runs},
		{"another user's removal is queued", full, queue(&pendingReapUID, "16"), runs},
		{"no file", "", nil, none},
		{"the user is still there", full, func(t *testing.T) {
			if err := os.Mkdir(filepath.Join(androidUsersDir, "15"), 0o700); err != nil {
				t.Fatal(err)
			}
		}, none},
		{"its switch is queued", full, queue(&pendingSwitchUID, "15"), none},
		{"its removal is queued", full, queue(&pendingReapUID, "15"), none},
		{"its lock is queued", full, queue(&pendingLockUID, "15"), none},
		{"a file cut short behind the third part", name + "\n" + pass + "\n15", nil, none},
		{"user 0", name + "\n" + pass + "\n0\n\n", nil, none},
		{"an id that is no number", name + "\n" + pass + "\nabc\n\n", nil, none},
	} {
		t.Run(c.label, func(t *testing.T) {
			gatePeer(t, 10123)
			f, _, _ := gateOnlyFixture(t, "BOOT-SWEEP", []abPlan{{lane: laneRW, text: "OK"}, {lane: laneRW, text: "OK"}})
			ropReapReset(t)
			clearLock := func() {
				pendingReapMu.Lock()
				pendingLockUID = ""
				pendingReapMu.Unlock()
			}
			clearLock()
			t.Cleanup(clearLock)
			mail := useTempIngest(t)
			useTempUsersDir(t)
			plant(t, mail, "telingest.15")
			if c.creds != "" {
				if err := os.WriteFile(filepath.Join(f.dest, ksLogoffCredsFile), []byte(c.creds), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			if c.setup != nil {
				c.setup(t)
			}
			var mu sync.Mutex
			var ops []string
			start := workerStart // abFakeInit's cleanup restores the real one
			workerStart = func(svc string) {
				if b, err := os.ReadFile(filepath.Join(f.dest, laneRW.req)); err == nil {
					if r := strings.Split(string(b), "\n"); len(r) > 3 { // op, name, passphrase, user id
						mu.Lock()
						ops = append(ops, r[0]+" "+r[3]+" "+r[1])
						mu.Unlock()
					}
				}
				start(svc)
			}

			stop := memoCapture(t)
			reply, _, answered := gateOnlyDrive(t, f.dest, "BOOT-SWEEP", "", 10*time.Second)
			waitGateOnly(t)
			logged := stop()

			if !answered || reply != "OK" {
				t.Errorf("BOOT-SWEEP answered %q (answered=%v), want OK", reply, answered)
			}
			mu.Lock()
			got := append([]string(nil), ops...)
			mu.Unlock()
			if !reflect.DeepEqual(got, c.ops) {
				t.Errorf("worker ops %q, want %q", got, c.ops)
			}
			ran := len(c.ops) == 2
			if _, err := os.Stat(filepath.Join(mail, "telingest.15")); os.IsNotExist(err) != ran {
				t.Errorf("the mailbox of user 15: stat says %v, want it gone=%v", err, ran)
			}
			line := "[logind] boot sweep: user 15 was removed and its clean-up never ran -- running it now\n"
			want := 0
			if ran {
				want = 1
			}
			if n := strings.Count(logged, line); n != want {
				t.Errorf("the boot sweep's line is there %d time(s), want %d, in:\n%s", n, want, logged)
			}
			for _, s := range []string{name, pass, secret} {
				if strings.Contains(logged, s) {
					t.Errorf("the log holds a credential of the file:\n%s", logged)
				}
			}
		})
	}
}
