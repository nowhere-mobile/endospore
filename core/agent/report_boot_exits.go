package main

import (
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// NWP-20270108-16: what became of the apps that this session's boot wake woke, for an in-session issue report. Evidence
// for the backlog row "An app that is updated or killed in the middle of a session is not woken again": the report says
// how many of those apps ended since the sign-in, how many of them have no process now, and why they ended, as counts.
// No wake, no notice, no fix.
//
// PRIVACY: session scope only, and counts only. roamd's `bootexits` op (read-only lane) pipes the woken packages' names
// and one exit-info dump into `nowhere_agent bootexits <uid>`; the names stay in that process. The reply is one line of
// numbers under fixed words, and the daemon takes it only when it has exactly that shape (bootExitsReplyRe), so no app
// name can reach the log or the report. A read that failed is a fixed `not-collected-<why>`, never a zero.

// bootExitsMaxInput bounds the dump: it holds every package's history (the framework keeps 16 records per package).
const bootExitsMaxInput = 8 << 20

// The roots that the process check reads; vars so that a test can stand in for them.
var (
	bootExitsPackagesList = "/data/system/packages.list"
	bootExitsProcRoot     = "/proc"
)

var (
	bootExitsNowRe     = regexp.MustCompile(`^nowhere-now=(\d{1,12}) (\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)$`)
	bootExitsSessionRe = regexp.MustCompile(`^nowhere-session=(\d{1,12})$`)
	bootExitsPackageRe = regexp.MustCompile(`^\s*package: (\S+)\s*$`)
	bootExitsReplyRe   = regexp.MustCompile(`^OK (apps=\d{1,9} ended=\d{1,9} down=(?:\d{1,9}|\?) low_memory=\d{1,9} crash=\d{1,9} anr=\d{1,9} user=\d{1,9} updated=\d{1,9} other=\d{1,9} last_s=(?:\d{1,12}|-))$`)
)

// bootExitsReply reads roamd's stdin and answers for the verb. Input over the limit is a cut dump, so a failed read.
func bootExitsReply(in io.Reader, uid string) string {
	b, err := io.ReadAll(io.LimitReader(in, bootExitsMaxInput+1))
	if err != nil {
		return "ERR-DUMP the input could not be read"
	}
	if len(b) > bootExitsMaxInput {
		return "ERR-DUMP the input is too long"
	}
	return parseBootExits(string(b), uid)
}

// parseBootExits turns roamd's lines (the clock, the session's start, one nowhere-pkg line per woken package, the dump,
// the exit status) into the one-line reply, or `ERR-DUMP <why>` with fixed text.
//
// A record is matched by the `package:` line it stands under, never by its process name: a process may be `name:part`.
// The two clocks: the session's age is a difference of epochs, a record's age a difference of local stamps
// (gmsExitsClockLayout says why). A rewrite of the session marker during a session only withholds older records.
func parseBootExits(in, uid string) string {
	user, err := strconv.Atoi(uid)
	if err != nil || strings.Trim(uid, "0123456789") != "" {
		return "ERR-DUMP bad user id"
	}
	uid = strconv.Itoa(user)
	lines := strings.Split(strings.ReplaceAll(in, "\r\n", "\n"), "\n")
	nowMatch := bootExitsNowRe.FindStringSubmatch(lines[0])
	if nowMatch == nil {
		return "ERR-DUMP no clock line"
	}
	now, err := time.Parse(gmsExitsClockLayout, nowMatch[2])
	if err != nil {
		return "ERR-DUMP no clock line"
	}
	if len(lines) < 2 {
		return "ERR-DUMP no session line"
	}
	sessionMatch := bootExitsSessionRe.FindStringSubmatch(lines[1])
	if sessionMatch == nil {
		return "ERR-DUMP no session line"
	}
	// Both hold at most 12 digits, so neither parse can fail.
	nowEpoch, _ := strconv.ParseInt(nowMatch[1], 10, 64)
	sessionEpoch, _ := strconv.ParseInt(sessionMatch[1], 10, 64)
	sessionAge := nowEpoch - sessionEpoch
	if sessionAge < 0 { // a clock step: every record would be dropped, and the zeros would be false
		return "ERR-DUMP the session starts after the clock"
	}
	// The names are read from the lines above the dump only, so no text inside the dump can add one.
	body := 2
	listed := map[string]bool{}
	for body < len(lines) && strings.HasPrefix(lines[body], "nowhere-pkg=") {
		listed[strings.TrimPrefix(lines[body], "nowhere-pkg=")] = true
		body++
	}
	last := len(lines) - 1
	for last > body && strings.TrimSpace(lines[last]) == "" {
		last--
	}
	if last < body {
		return "ERR-DUMP no exit status line"
	}
	rc := gmsExitRcRe.FindStringSubmatch(lines[last])
	if rc == nil {
		return "ERR-DUMP no exit status line"
	}
	if rc[1] != "0" {
		return "ERR-DUMP dumpsys exited non-zero"
	}
	sawHeader := false
	for _, ln := range lines[body:last] {
		// dumpsys prints this at its own 10 s limit and can still exit 0: the dump is cut, so its counts are too low.
		if strings.Contains(ln, "DUMP TIMEOUT") {
			return "ERR-DUMP dumpsys timed out"
		}
		if strings.HasPrefix(strings.TrimSpace(ln), "ACTIVITY MANAGER PROCESS EXIT INFO") {
			sawHeader = true
		}
	}
	if !sawHeader {
		return "ERR-DUMP no framework header"
	}

	type block struct{ pkg, stamp, user, reason string }
	ended := map[string]bool{}
	counts := map[string]int{}
	newest := int64(-1)
	blocks, parsed := 0, 0
	pkg := ""
	var cur *block
	flush := func() {
		if cur == nil {
			return
		}
		b := cur
		cur = nil
		ts, perr := time.Parse(gmsExitsClockLayout, b.stamp)
		if perr != nil || b.reason == "" || b.pkg == "" {
			return
		}
		parsed++
		if b.user != uid {
			return
		}
		if !listed[b.pkg] {
			return
		}
		age := int64(now.Sub(ts) / time.Second)
		if age < 0 || age >= sessionAge {
			return
		}
		ended[b.pkg] = true
		counts[bootExitsBucket(b.reason)]++
		if newest < 0 || age < newest {
			newest = age
		}
	}
	for _, ln := range lines[body:last] {
		if m := bootExitsPackageRe.FindStringSubmatch(ln); m != nil {
			flush()
			pkg = m[1]
			continue
		}
		if gmsExitHeaderRe.MatchString(ln) {
			flush()
			cur = &block{pkg: pkg}
			blocks++
			continue
		}
		if cur == nil {
			continue
		}
		if m := gmsExitTimeRe.FindStringSubmatch(ln); m != nil && cur.stamp == "" {
			cur.stamp, cur.user = m[1], m[2]
		} else if m := gmsExitProcessRe.FindStringSubmatch(ln); m != nil && cur.reason == "" {
			cur.reason = normalizeGmsWord(m[2])
		}
	}
	flush()
	if blocks > 0 && parsed == 0 {
		return "ERR-DUMP no exit-info block parsed"
	}
	lastS := "-"
	if newest >= 0 {
		lastS = strconv.FormatInt(newest, 10)
	}
	return fmt.Sprintf("OK apps=%d ended=%d down=%s low_memory=%d crash=%d anr=%d user=%d updated=%d other=%d last_s=%s\n",
		len(listed), len(ended), bootExitsDown(user, ended), counts["low_memory"], counts["crash"], counts["anr"],
		counts["user"], counts["updated"], counts["other"], lastS)
}

// bootExitsBucket maps a normalised framework reason to the count it goes into.
func bootExitsBucket(reason string) string {
	switch reason {
	case "LOW_MEMORY":
		return "low_memory"
	case "APP_CRASH_EXCEPTION", "APP_CRASH_NATIVE":
		return "crash"
	case "ANR":
		return "anr"
	case "USER_REQUESTED":
		return "user"
	case "PACKAGE_UPDATED":
		return "updated"
	}
	return "other"
}

// bootExitsDown counts the ended packages that have no process of this user now, or `?` when it cannot tell. The rules
// are roamd's pkg_live_pids: a process counts by its real uid, a package that packages.list does not hold has no
// process, and a scan that saw no app process at all (uid % 100000 >= 10000) was blind, not empty. Both sources are
// read once. Packages that share one uid count as running while any of them runs.
func bootExitsDown(user int, ended map[string]bool) string {
	list, err := os.ReadFile(bootExitsPackagesList)
	if err != nil || len(list) == 0 {
		return "?"
	}
	appID := map[string]string{}
	for _, ln := range strings.Split(string(list), "\n") {
		f := strings.Fields(ln)
		if len(f) == 0 || !ended[f[0]] {
			continue
		}
		if len(f) < 2 {
			return "?"
		}
		appID[f[0]] = f[1]
	}
	dirs, err := os.ReadDir(bootExitsProcRoot)
	if err != nil {
		return "?"
	}
	live := map[int]bool{}
	sawApp := false
	for _, d := range dirs {
		if strings.Trim(d.Name(), "0123456789") != "" {
			continue
		}
		status, err := os.ReadFile(filepath.Join(bootExitsProcRoot, d.Name(), "status"))
		if err != nil {
			continue // a process that just ended, or a domain that stays unreadable by design
		}
		for _, ln := range strings.Split(string(status), "\n") {
			f := strings.Fields(ln)
			if len(f) < 2 || f[0] != "Uid:" {
				continue
			}
			if u, err := strconv.Atoi(f[1]); err == nil {
				live[u] = true
				sawApp = sawApp || u%100000 >= 10000
			}
			break
		}
	}
	if !sawApp {
		return "?"
	}
	down := 0
	for p := range ended {
		id, installed := appID[p]
		if !installed {
			down++
			continue
		}
		app, err := strconv.Atoi(id)
		if err != nil {
			return "?"
		}
		if !live[user*100000+app] {
			down++
		}
	}
	return strconv.Itoa(down)
}

// bootExitsWait bounds how long a report waits for the worker: a wedged worker costs one honest value, never the report.
var bootExitsWait = 15 * time.Second

// bootExitsWorker is the read-only-lane request; a var so that a test can stand in for the lane. Never a passphrase.
var bootExitsWorker = func(dest, name, uid string) string {
	return triggerRoamWorker(dest, "bootexits", name, "", uid, "", nil)
}

// fetchBootExits asks the worker for this session's counts. The op runs on in its goroutine if the wait expires; it
// only reads, and the lane's own slot keeps it from piling up.
func fetchBootExits(dest, name, uid string) string {
	if uid == "" || strings.Trim(uid, "0123456789") != "" {
		return ""
	}
	ch := make(chan string, 1)
	goSafe("bootexits", func() { ch <- bootExitsWorker(dest, name, uid) })
	select {
	case r := <-ch:
		return r
	case <-time.After(bootExitsWait):
		return fmt.Sprintf("ERR-TIMEOUT the worker did not answer within %s", bootExitsWait)
	}
}

// mergeBootExits sets boot_app_exits on an in-session report's status, after the size trim (about 120 bytes). It first
// deletes a caller-sent value, at both scopes, so only this file can set one; a gate report carries none.
func mergeBootExits(status map[string]string, fetch func() string, deviceScope bool) {
	delete(status, "boot_app_exits")
	if deviceScope || status == nil {
		return
	}
	reply := strings.TrimRight(strings.ReplaceAll(fetch(), "\r\n", "\n"), "\n")
	if m := bootExitsReplyRe.FindStringSubmatch(reply); m != nil {
		status["boot_app_exits"] = m[1]
		return
	}
	if strings.HasPrefix(reply, "ERR-NOLIST") {
		status["boot_app_exits"] = "not-collected-nolist"
		return
	}
	status["boot_app_exits"] = gmsExitsNotCollected(reply)
}
