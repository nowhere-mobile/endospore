package main

// NWP-20261124-12: A BETA SESSION'S DAY SUMMARY AS ONE ISSUE-REPORT STATUS KEY (slice 1 of two).
//
// The backlog row "A beta profile has no way to send a diagnostic report on a schedule ..." and the decision of
// 2026-11-02 in docs/product-decisions.md ("on the beta stack only, a profile can opt in to a diagnostic report every
// 6 hours with an all-day summary"): a report's logs are each log's last 299 lines, so a report sent after a bad
// afternoon holds only the last hour, and the sign-in and saves that went wrong earlier are gone. Nothing kept a
// session-long record. This file keeps one, numbers only, while the session has opted in.
//
// "Beta" is the device's STORE being the beta stack (the decision's "Beta only" inference), not the build type or
// the OTA ring: every Endospore release image is built with the beta-setup ring, whose conf sets only
// NOWHERE_GATEWAY_DEFAULT. So daySummaryOffered reads GATEWAY_URL alone -- the value a managed enrolment writes --
// and never NOWHERE_GATEWAY_DEFAULT or issueGatewayURL's fallback to it.
//
// The opt-in marker is $STATE/day-summary-on.<uid>; the summary is $STATE/day-summary.<uid> (the state tmpfs),
// written only while the marker exists. Its only line shapes, one per event:
//
//	v=1 t=<unix s> ev=signin ms=<vault>+<de>+<media>+<apps>+<sys> home=<n|->           DIAG-SUMMARY on, from signin-summary.<uid>
//	v=1 t=<unix s> ev=save ms=<n> rc=<ok|partial|refused|timeout|busy|err> kib=<n|-> kinds=<k>,<k>,<k>,<k>,<k>,<k>,<k>|-
//	                                                                                   triggerRoamWorkerKind, periodic + manual
//	v=1 t=<unix s> ev=sweep apps=<n> ok=<n> fail=<n> ms=<n>                            DIAG-EVENT sweep (the chooser's Auto sweep)
//	v=1 t=<unix s> ev=report kind=<scheduled|by_hand|failure|none> rc=<ok|net|nogw|toobig|disabled|http>
//	                                                                                   handleReportIssue, session scope
//	v=1 t=<unix s> ev=vpnstate app=<1|0|-> lock=<1|0|-> pend=<1|0|-> net=<1|0|->       REPORT-ISSUE, a sent in-session report
//	v=1 t=<unix s> ev=vpn at=<at> rc=<rc> s=<n|-> lock=<0|1|->                         daySummaryTakeVpn, from roamd's .vpndiag.<uid>
//
// The report line (NWP-20261202-11) is written by handleReportIssue AFTER its reply, on the send path and on ERR-NOGW,
// at session scope only: a preview, a gate report and a device-scope report write none. kind is the caller's
// report_kind (scheduled, by_hand or failure, else none; failure since NWP-20270102-07) and rc is the reply's class;
// no ticket, no tag. The line is written after this report was built, so it shows in the NEXT report: that report
// tells whether a scheduled report reached the agent and how the gateway answered.
//
// A vpn line (NWP-20261202-41) is one always-on VPN apply. at: signin = the sign-in's vpnup (retryVpnup); seal = the
// deferred apply at a save; install = the deferred apply after one package's install (bootwake). rc is one of
// applied|none|nohelper|deferred|notready|gaveup|dropped|other. s is whole seconds from this session's sign-in (the
// instant retryVpnup started), "-" when the daemon has none (a restart, or after daySummaryForget). lock is the
// lockdown of the choice applied or deferred, "-" for none or unknown. The line names no app, tunnel, profile or path:
// roamd notes only closed codes in $STATE/.vpndiag.<uid>, and the take drops any record line of another shape.
//
// The signin line's times exclude the heal since NWP-20261130-08 (signin_summary.go); this line carries no heal figure.
//
// Its home (NWP-20261211-16) is signin_home_ms, the gate's tap to the switch completing (signin_home.go), "-" when the
// summary has no home line. The signin line is written ONCE, at the session's first `DIAG-SUMMARY on`, which the
// in-session chooser sends from DiagReportJob.arm at the landing's Auto sweep (UnarchiveService.sweepAuto). When that
// lands before the gate's SIGNIN-HOME, the line reads home=- for the whole session: the in-session report's
// signin_home_ms key still carries the number. No second signin line is written and the first is never rewritten.
//
// A save line's kib (NWP-20261128-29) is that run's upload KiB, the sum of <dest>/seal-split (push_stat.go), or "-"
// when the run left none. A save line without kib (written before NWP-20261128-29) still reads.
//
// A save line's kinds (NWP-20270104-14) is that run's sealed KiB by folder kind, in saveKindWords' order (cache,
// code_cache, files, databases, shared_prefs, no_backup, other): the sum of the push lines of this run's
// save-kinds.<label> records (save_kinds.go), or "-" when no record is this run's or one of this run's records is
// unreadable. It is seven numbers and fixed words only: no package, path or profile name. It follows kib only; a save
// line without it (written before NWP-20270104-14) still reads. It adds at most 118 bytes to a save line, so the
// longest save line is 191 bytes and a newline. The 16 KiB bound is unchanged: at least 64 of the longest save lines
// fit beside a full 4 KiB of other lines (85 with no other line), and a typical save line of about 90 bytes leaves
// room for about 180 saves.
//
// A vpnstate line (NWP-20261202-43) is the always-on VPN's live state, read by roamd's read-only vpnstate op when an
// in-session report is sent: an app set, always_on_vpn_lockdown, a pending block for that app, and that app's
// INTERNET grant, each 1, 0 or - (unread). It carries no package name. A preview appends nothing.
//
// Each append drops lines older than 24 h, then bounds every line that is not a save (sign-in, sweep) to 4 KiB,
// oldest first, then drops the oldest save lines until the file is at most 16 KiB (NWP-20261202-09). An in-session
// report reads its own uid's file whole into one key:
//
//	day_summary   the file's lines joined by ';', or "unreadable" when the file is over 16 KiB or ANY line is of
//	              another shape
//
// A missing or empty file gives no key. It never copies any other text: no profile name, no path, no package.
// Diagnostics only: nothing about what is saved, restored, or when, changes, and every error is ignored.

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// daySummaryPrefix and daySummaryOnPrefix name the summary and the opt-in marker in the state tmpfs.
const daySummaryPrefix = "day-summary."
const daySummaryOnPrefix = "day-summary-on."

// daySummaryMaxBytes bounds the file: the writer keeps it at most this long, and a longer file reads as unreadable.
const daySummaryMaxBytes = 16 << 10

// daySummaryKeptMaxBytes bounds every line that is NOT ev=save (signin, sweep, and any later non-save shape), so a
// session's own DIAG-EVENT calls cannot fill the file and saves always have at least 12 KiB (NWP-20261202-09).
const daySummaryKeptMaxBytes = 4 << 10

// daySummaryMaxAge is how far back the summary reaches.
const daySummaryMaxAge = 24 * time.Hour

// daySummaryBetaHost is the beta stack's gateway host, the ONE place it is named here. A test pins it to
// rings/beta.conf's GATEWAY_URL and rings/beta-setup.conf's NOWHERE_GATEWAY_DEFAULT.
const daySummaryBetaHost = "api-beta.nowhere.mobile"

// daySummaryNow is the clock; tests replace it.
var daySummaryNow = time.Now

// daySummaryMu serialises every write, opt-in, opt-out and forget of the two files, every take of the VPN record, and
// daySummaryVpnSignin.
var daySummaryMu sync.Mutex

// The file's only accepted line shapes, and DIAG-EVENT's only accepted argument.
var daySummarySigninRe = regexp.MustCompile(`^v=1 t=([0-9]{1,12}) ev=signin ms=([0-9]{1,12}|-)\+([0-9]{1,12}|-)\+([0-9]{1,12}|-)\+([0-9]{1,12}|-)\+([0-9]{1,12}|-) home=([0-9]{1,12}|-)$`)
var daySummarySaveRe = regexp.MustCompile(`^v=1 t=([0-9]{1,12}) ev=save ms=([0-9]{1,12}) rc=(ok|partial|refused|timeout|busy|err)( kib=([0-9]{1,15}|-)( kinds=(-|[0-9]{1,15}(,[0-9]{1,15}){6}))?)?$`)
var daySummarySweepRe = regexp.MustCompile(`^v=1 t=([0-9]{1,12}) ev=sweep apps=([0-9]{1,12}) ok=([0-9]{1,12}) fail=([0-9]{1,12}) ms=([0-9]{1,12})$`)
var daySummaryReportRe = regexp.MustCompile(`^v=1 t=([0-9]{1,12}) ev=report kind=(scheduled|by_hand|failure|none) rc=(ok|net|nogw|toobig|disabled|http)$`)
var daySummaryVpnStateRe = regexp.MustCompile(`^v=1 t=([0-9]{1,12}) ev=vpnstate app=(1|0|-) lock=(1|0|-) pend=(1|0|-) net=(1|0|-)$`)
var daySummaryVpnRe = regexp.MustCompile(`^v=1 t=([0-9]{1,12}) ev=vpn at=(signin|seal|install) rc=(applied|none|nohelper|deferred|notready|gaveup|dropped|other) s=([0-9]{1,9}|-) lock=(0|1|-)$`)
var daySummaryEventRe = regexp.MustCompile(`^sweep ([0-9]{1,12}) ([0-9]{1,12}) ([0-9]{1,12}) ([0-9]{1,12})$`)

// daySummaryLineT returns a line's t when the line has one of the six shapes.
func daySummaryLineT(l string) (int64, bool) {
	for _, re := range []*regexp.Regexp{daySummarySigninRe, daySummarySaveRe, daySummaryVpnStateRe, daySummaryVpnRe, daySummarySweepRe, daySummaryReportRe} {
		if m := re.FindStringSubmatch(l); m != nil {
			t, err := strconv.ParseInt(m[1], 10, 64)
			return t, err == nil
		}
	}
	return 0, false
}

// daySummaryIsSave reports whether an accepted line is a save line; every other line is the kept class.
func daySummaryIsSave(l string) bool { return daySummarySaveRe.MatchString(l) }

// daySummaryOldest is the index of keep's oldest line of the class (save or not), or -1.
func daySummaryOldest(keep []string, save bool) int {
	for i, l := range keep {
		if daySummaryIsSave(l) == save {
			return i
		}
	}
	return -1
}

// daySummaryVpnStateLine is the vpnstate line for v, the "app=.. lock=.. pend=.. net=.." value mergeVpnState rebuilt.
func daySummaryVpnStateLine(t time.Time, v string) string {
	return fmt.Sprintf("v=1 t=%d ev=vpnstate %s", t.Unix(), v)
}

// daySummaryUIDOK is mergeSigninSummary's uid check: non-empty, digits only.
func daySummaryUIDOK(uid string) bool { return uid != "" && strings.Trim(uid, "0123456789") == "" }

func daySummaryPath(uid string) string { return filepath.Join(loginStateDir(), daySummaryPrefix+uid) }

func daySummaryMarker(uid string) string {
	return filepath.Join(loginStateDir(), daySummaryOnPrefix+uid)
}

// daySummaryOffered: the phone is ENROLLED on the beta stack -- GATEWAY_URL's host is exactly the beta host.
func daySummaryOffered() bool {
	u, err := url.Parse(strings.TrimSpace(os.Getenv("GATEWAY_URL")))
	return err == nil && u.Scheme == "https" && u.Host == daySummaryBetaHost
}

// daySummaryOn reports whether the session (uid) has opted in.
func daySummaryOn(uid string) bool {
	if !daySummaryUIDOK(uid) {
		return false
	}
	_, err := os.Stat(daySummaryMarker(uid))
	return err == nil
}

// daySummaryAppend appends one line to the uid's summary while its marker exists. Every error is ignored.
func daySummaryAppend(uid, line string) {
	if !daySummaryUIDOK(uid) {
		return
	}
	daySummaryMu.Lock()
	defer daySummaryMu.Unlock()
	daySummaryAppendLocked(uid, line)
}

// daySummaryAppendLocked is daySummaryAppend's body; the caller holds daySummaryMu. Read, drop the lines older than
// 24 h (and any line of another shape), append, drop the oldest non-save lines until they total at most 4 KiB,
// then the oldest save lines (the oldest line of any kind once no save is left) until at most 16 KiB, then temp +
// rename. The survivors keep their file order.
func daySummaryAppendLocked(uid, line string) {
	if !daySummaryOn(uid) {
		return
	}
	path := daySummaryPath(uid)
	now := daySummaryNow().Unix()
	var keep []string
	if f, err := os.Open(path); err == nil {
		b, _ := io.ReadAll(io.LimitReader(f, daySummaryMaxBytes+1))
		_ = f.Close()
		for _, l := range strings.Split(string(b), "\n") {
			if t, ok := daySummaryLineT(l); ok && now-t <= int64(daySummaryMaxAge/time.Second) {
				keep = append(keep, l)
			}
		}
	}
	keep = append(keep, line)
	size, kept := 0, 0
	for _, l := range keep {
		size += len(l) + 1
		if !daySummaryIsSave(l) {
			kept += len(l) + 1
		}
	}
	for kept > daySummaryKeptMaxBytes {
		i := daySummaryOldest(keep, false)
		kept -= len(keep[i]) + 1
		size -= len(keep[i]) + 1
		keep = append(keep[:i], keep[i+1:]...)
	}
	for size > daySummaryMaxBytes && len(keep) > 1 {
		i := daySummaryOldest(keep, true)
		if i < 0 {
			i = 0
		}
		size -= len(keep[i]) + 1
		keep = append(keep[:i], keep[i+1:]...)
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(strings.Join(keep, "\n")+"\n"), 0o600); err != nil {
		_ = os.Remove(tmp)
		return
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
	}
}

// daySummarySigninLine is the signin line, built from the session's signin-summary.<uid> (`-` for a missing scope or
// a missing home).
func daySummarySigninLine(uid string) string {
	s := signinSummaryStatus(filepath.Join(loginStateDir(), signinSummaryPrefix+uid))
	parts := make([]string, 0, 5)
	for _, scope := range []string{"vault", "de", "media", "apps", "sys"} {
		v := s["signin_"+scope+"_ms"]
		if v == "" || strings.Trim(v, "0123456789") != "" {
			v = "-"
		}
		parts = append(parts, v)
	}
	home := s["signin_home_ms"]
	if home == "" || strings.Trim(home, "0123456789") != "" {
		home = "-"
	}
	return fmt.Sprintf("v=1 t=%d ev=signin ms=%s home=%s", daySummaryNow().Unix(), strings.Join(parts, "+"), home)
}

// daySummarySaveRC is the CLOSED map from a save's worker reply to the save line's rc word.
func daySummarySaveRC(out string) string {
	switch v := sealVerb(out); {
	case (v == "OK" || strings.HasPrefix(v, "OK ")) && strings.Contains(out, " PARTIAL:"):
		return "partial"
	case v == "OK" || strings.HasPrefix(v, "OK "):
		return "ok"
	case v == "ERR-REFUSED":
		return "refused"
	case v == "ERR-TIMEOUT":
		return "timeout"
	case v == workerBusy:
		return "busy"
	}
	return "err"
}

// daySummarySaveKiB is the save line's kib: the sum of this run's seal split (push_stat.go), or "-". The split is
// this run's only when out is a verdict roamd's out arm wrote (sealSplitVerdicts) and the file is not older than
// the op's start (t0): a run whose out arm wrote nothing must not read an older run's file. It never removes the
// file (syncLoop's takeSealSplit does).
func daySummarySaveKiB(dest string, t0 time.Time, out string) string {
	if !sealSplitVerdicts[sealVerb(out)] {
		return "-"
	}
	st, err := os.Stat(filepath.Join(dest, sealSplitFile))
	if err != nil || st.ModTime().Before(t0) {
		return "-"
	}
	kib, ok := sealSplitKiB(readSealSplit(dest))
	if !ok {
		return "-"
	}
	return strconv.FormatInt(kib, 10)
}

// daySummaryKindsMax is the largest kinds figure, 15 digits as kib's: a sum past it gives "-", never a longer number.
const daySummaryKindsMax = 999999999999999

// daySummarySaveKinds is the save line's kinds (NWP-20270104-14): this run's sealed KiB by folder kind, the sum of the
// push lines (never the session sums) of every save-kinds.<label> record that is this run's on daySummarySaveKiB's
// rule -- out is a verdict roamd's out arm wrote (sealSplitVerdicts) and the record is not older than t0. "-" when no
// record is this run's, when one of this run's records is unreadable (saveKindsRead), or when a sum passes 15 digits.
// An absent record is a scope this run did not push. It reads only; the sign-in and the landed sign-out remove the
// records (removeSaveKinds).
func daySummarySaveKinds(dest string, t0 time.Time, out string) string {
	if !sealSplitVerdicts[sealVerb(out)] {
		return "-"
	}
	sums := make([]int64, len(saveKindWords))
	found := false
	for _, label := range saveKindsLabels {
		p := filepath.Join(dest, saveKindsPrefix+label)
		st, err := os.Stat(p)
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return "-"
		}
		if st.ModTime().Before(t0) { // an earlier run's record
			continue
		}
		lines, _ := saveKindsRead(p)
		if lines == nil {
			return "-"
		}
		m := saveKindsPushRe.FindStringSubmatch(lines[0])
		if m == nil {
			return "-"
		}
		for i := range saveKindWords {
			n, err := strconv.ParseInt(m[3+i], 10, 64)
			if err != nil || n > daySummaryKindsMax-sums[i] {
				return "-"
			}
			sums[i] += n
		}
		found = true
	}
	if !found {
		return "-"
	}
	parts := make([]string, len(sums))
	for i, n := range sums {
		parts[i] = strconv.FormatInt(n, 10)
	}
	return strings.Join(parts, ",")
}

// daySummaryRecordSave is triggerRoamWorkerKind's deferred writer: one save line for every return of a periodic or
// manual (Back up now) `out`, with the op's WALL ms (t0 is time.Now().Round(0), NWP-20260913-18), its reply's rc and
// this run's upload KiB (daySummarySaveKiB) and sealed KiB by folder kind (daySummarySaveKinds). The marker check is
// in the append, so a session that has not opted in writes nothing.
func daySummaryRecordSave(op, intent, uid, dest string, t0 time.Time, out *string) {
	if op != "out" || (intent != "periodic" && intent != "manual") || out == nil {
		return
	}
	daySummaryAppend(uid, fmt.Sprintf("v=1 t=%d ev=save ms=%d rc=%s kib=%s kinds=%s", daySummaryNow().Unix(),
		time.Since(t0).Milliseconds(), daySummarySaveRC(*out), daySummarySaveKiB(dest, t0, *out),
		daySummarySaveKinds(dest, t0, *out)))
}

// daySummaryReportKind is the report line's kind: the caller's report_kind when it is scheduled, by_hand or failure
// (the chooser's failure-triggered report, NWP-20270102-07), else none.
func daySummaryReportKind(v string) string {
	if v == "scheduled" || v == "by_hand" || v == "failure" {
		return v
	}
	return "none"
}

// daySummaryReportRC is the CLOSED map from handleReportIssue's reply (without its newline) to the report line's rc
// word. The ticket after "OK " is never read. The handler's only other reply is "ERR <code>", so the fallback is http.
func daySummaryReportRC(reply string) string {
	switch {
	case reply == "OK" || strings.HasPrefix(reply, "OK "):
		return "ok"
	case reply == "ERR-NET":
		return "net"
	case reply == "ERR-NOGW":
		return "nogw"
	case reply == "ERR-TOOBIG":
		return "toobig"
	case reply == "ERR-DISABLED":
		return "disabled"
	}
	return "http"
}

// daySummaryRecordReport is handleReportIssue's writer: one report line after the reply is written, at session scope
// only. The marker check is in the append, so a session that has not opted in writes nothing.
func daySummaryRecordReport(uid string, deviceScope bool, kind, rc string) {
	if deviceScope {
		return
	}
	daySummaryAppend(uid, fmt.Sprintf("v=1 t=%d ev=report kind=%s rc=%s", daySummaryNow().Unix(), kind, rc))
}

// daySummaryForget removes the uid's marker and summary: the completed sign-out of that session (handleLogout).
func daySummaryForget(uid string) {
	if !daySummaryUIDOK(uid) {
		return
	}
	daySummaryMu.Lock()
	defer daySummaryMu.Unlock()
	path := daySummaryPath(uid)
	_ = os.Remove(daySummaryMarker(uid))
	_ = os.Remove(path)
	_ = os.Remove(path + ".tmp")
	_ = os.Remove(daySummaryVpnRecord(uid))
	delete(daySummaryVpnSignin, uid)
}

// daySummaryVpnPrefix names roamd's VPN apply record in the state tmpfs (vpn_diag_note, NWP-20261202-41): one line per
// apply, `at=<at> rc=<rc> lock=<lock>`, at most 8. A take reads at most daySummaryVpnMaxBytes of it.
const daySummaryVpnPrefix = ".vpndiag."
const daySummaryVpnMaxBytes = 4 << 10

// daySummaryVpnRecordRe is the record's only accepted line shape; the take drops every other line.
var daySummaryVpnRecordRe = regexp.MustCompile(`^at=(signin|seal|install) rc=(applied|none|nohelper|deferred|notready|gaveup|dropped|other) lock=(0|1|-)$`)

// daySummaryVpnSignin is each session's sign-in instant (daySummaryVpnStart), the zero of a vpn line's s.
var daySummaryVpnSignin = map[string]time.Time{}

func daySummaryVpnRecord(uid string) string {
	return filepath.Join(loginStateDir(), daySummaryVpnPrefix+uid)
}

// daySummaryVpnStart records uid's sign-in instant: retryVpnup's start, the moment the sign-in's restore resolved.
func daySummaryVpnStart(uid string) {
	if !daySummaryUIDOK(uid) {
		return
	}
	daySummaryMu.Lock()
	defer daySummaryMu.Unlock()
	daySummaryVpnSignin[uid] = daySummaryNow()
}

// daySummaryVpnRC is the CLOSED map from a vpnup reply to a signin vpn line's rc.
func daySummaryVpnRC(reply string) string {
	switch vpnupReplyToken(reply) {
	case "OK APPLIED":
		return "applied"
	case "OK NONE":
		return "none"
	case "OK NOHELPER":
		return "nohelper"
	case "OK DEFERRED":
		return "deferred"
	}
	return "other"
}

// daySummaryTakeVpn turns roamd's VPN apply record into vpn lines: it reads at most 4 KiB, removes the record (on
// every path, a session that has not opted in included) and appends one line per valid record line. signinRC, when
// not empty, is the sign-in's own outcome: a line `at=signin rc=<signinRC> lock=-` is appended when the record held
// no signin line. The marker check is in the append.
func daySummaryTakeVpn(uid, signinRC string) {
	if !daySummaryUIDOK(uid) {
		return
	}
	daySummaryMu.Lock()
	defer daySummaryMu.Unlock()
	path := daySummaryVpnRecord(uid)
	var b []byte
	if f, err := os.Open(path); err == nil {
		b, _ = io.ReadAll(io.LimitReader(f, daySummaryVpnMaxBytes))
		_ = f.Close()
	}
	_ = os.Remove(path)
	now := daySummaryNow()
	s := "-"
	if t0, ok := daySummaryVpnSignin[uid]; ok {
		if d := int64(now.Sub(t0) / time.Second); d >= 0 && d <= 999999999 {
			s = strconv.FormatInt(d, 10)
		}
	}
	line := func(at, rc, lock string) string {
		return fmt.Sprintf("v=1 t=%d ev=vpn at=%s rc=%s s=%s lock=%s", now.Unix(), at, rc, s, lock)
	}
	signin := false
	for _, l := range strings.Split(string(b), "\n") {
		m := daySummaryVpnRecordRe.FindStringSubmatch(l)
		if m == nil {
			continue
		}
		signin = signin || m[1] == "signin"
		daySummaryAppendLocked(uid, line(m[1], m[2], m[3]))
	}
	if signinRC != "" && !signin {
		daySummaryAppendLocked(uid, line("signin", signinRC, "-"))
	}
}

// daySummaryVpnAfterOp is triggerRoamWorkerKind's deferred take for the ops that run vpn_deferred_retry (out, bootwake).
func daySummaryVpnAfterOp(op, uid string) {
	if op == "out" || op == "bootwake" {
		daySummaryTakeVpn(uid, "")
	}
}

// daySummaryStatus renders a summary file as the day_summary key the file header describes.
func daySummaryStatus(path string) map[string]string {
	unreadable := map[string]string{"day_summary": "unreadable"}
	f, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) {
		return map[string]string{}
	}
	if err != nil {
		return unreadable
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, daySummaryMaxBytes+1))
	if err != nil || len(b) > daySummaryMaxBytes {
		return unreadable
	}
	if len(b) == 0 {
		return map[string]string{}
	}
	lines := strings.Split(strings.TrimSuffix(string(b), "\n"), "\n")
	for _, l := range lines {
		if _, ok := daySummaryLineT(l); !ok {
			return unreadable
		}
	}
	return map[string]string{"day_summary": strings.Join(lines, ";")}
}

// mergeDaySummary adds the session's own day summary (uid) to an in-session report's status, after
// buildIssueReportWith (so outside its size trim, as mergeSigninSummary). It deletes every caller-sent day_* key
// first, at every scope, so only this file can set one. Never read at device scope: a gate report carries none.
func mergeDaySummary(status map[string]string, uid string, deviceScope bool) {
	for k := range status { // a nil map ranges zero times
		if strings.HasPrefix(k, "day_") {
			delete(status, k)
		}
	}
	if deviceScope || status == nil || !daySummaryUIDOK(uid) {
		return
	}
	for k, v := range daySummaryStatus(daySummaryPath(uid)) {
		status[k] = v
	}
}

// daySummaryCaller is both verbs' caller check: the peer must be the live session's own Android user
// (peerUID / 100000 == the session's uid). User 0, root, system and every other user are refused with DENIED, before
// the request's argument is read; the log line names the verb only.
func daySummaryCaller(conn net.Conn, dest, verb string) (string, bool) {
	_, _, uid := readRoamSession(dest)
	peer := ownerPeerUID(conn)
	if daySummaryUIDOK(uid) && peer >= 0 && strconv.Itoa(peer/100000) == uid {
		return uid, true
	}
	fmt.Fprintf(os.Stderr, "[logind] %s: DENIED, not the live session's user (NWP-20261124-12)\n", verb)
	conn.Write([]byte("DENIED\n"))
	return "", false
}

// daySummaryArg reads the request's second line (the argument), as SIGNIN-SHOWN reads its code.
func daySummaryArg(r *bufio.Reader) (string, bool) {
	a, err := r.ReadString('\n')
	if err != nil && a == "" {
		return "", false
	}
	return strings.TrimRight(a, "\r\n"), true
}

// handleDiagSummary is DIAG-SUMMARY <on|off|status>, from the live session's own user only.
//
//	status -> OFFERED <0|1> ON <0|1>
//	on     -> ERR-NOT-BETA unless daySummaryOffered; else the marker, the signin line when no file exists yet, OK
//	off    -> the marker and the file removed, OK
func handleDiagSummary(conn net.Conn, r *bufio.Reader, dest string) {
	uid, ok := daySummaryCaller(conn, dest, "DIAG-SUMMARY")
	if !ok {
		return
	}
	arg, _ := daySummaryArg(r)
	b2i := func(b bool) int {
		if b {
			return 1
		}
		return 0
	}
	switch arg {
	case "status":
		fmt.Fprintf(conn, "OFFERED %d ON %d\n", b2i(daySummaryOffered()), b2i(daySummaryOn(uid)))
	case "on":
		if !daySummaryOffered() {
			conn.Write([]byte("ERR-NOT-BETA\n"))
			return
		}
		daySummaryMu.Lock()
		f, err := os.OpenFile(daySummaryMarker(uid), os.O_WRONLY|os.O_CREATE, 0o600)
		if err == nil {
			_ = f.Close()
			if _, serr := os.Stat(daySummaryPath(uid)); errors.Is(serr, fs.ErrNotExist) {
				daySummaryAppendLocked(uid, daySummarySigninLine(uid))
			}
		}
		daySummaryMu.Unlock()
		if err != nil {
			conn.Write([]byte("ERR-STATE\n"))
			return
		}
		conn.Write([]byte("OK\n"))
	case "off":
		daySummaryForget(uid)
		conn.Write([]byte("OK\n"))
	default:
		conn.Write([]byte("ERR-ARGS\n"))
	}
}

// handleDiagEvent is DIAG-EVENT sweep <apps> <ok> <fail> <ms>, from the live session's own user only, digits only.
// It appends one sweep line when the session has opted in (a no-op otherwise) and answers OK.
func handleDiagEvent(conn net.Conn, r *bufio.Reader, dest string) {
	uid, ok := daySummaryCaller(conn, dest, "DIAG-EVENT")
	if !ok {
		return
	}
	arg, _ := daySummaryArg(r)
	m := daySummaryEventRe.FindStringSubmatch(arg)
	if m == nil {
		conn.Write([]byte("ERR-ARGS\n"))
		return
	}
	daySummaryAppend(uid, fmt.Sprintf("v=1 t=%d ev=sweep apps=%s ok=%s fail=%s ms=%s", daySummaryNow().Unix(),
		m[1], m[2], m[3], m[4]))
	conn.Write([]byte("OK\n"))
}
