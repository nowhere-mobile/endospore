package main

// barsprobe -- the status bar's live disable flags for display 0, for every issue report (NWP-20261217-21,
// docs/backlog.md section B: "The gate's status bar can lose every icon but the battery (no clock, Wi-Fi or
// signal), apparently after the Wi-Fi changes: seen on husky, while lynx on the same code showed them all").
//
// WHY THIS EXISTS. On husky and on lynx the flags were read by hand with `dumpsys statusbar`, and no report carried
// them. Neither the chooser's nor the login daemon's domain may run that dump. So roamd's read-only `barsprobe` op
// runs one `timeout 5 dumpsys statusbar` and pipes it into the agent verb `barsprobe`, which reduces the dump to ONE
// line of numbers:
//
//	BARSPROBE d1=<decimal> d2=<decimal> recs=<0..99>
//	BARSPROBE unread
//
// handleReportIssue asks for it at every scope (the flags are device-level, like the boot reason) and writes the
// status key gate_bars_now, rebuilt from a strict match of the reply.
//
// ⚠ ONLY NUMBERS LEAVE THIS FILE. The dump holds each disable record's package, token and user id, and every icon
// slot with its description. The parser never prints any text of the dump.
//
// THE FORMAT (AOSP frameworks/base/services/core/java/com/android/server/statusbar/StatusBarManagerService.dump):
// per display in mDisplayUiState, "  displayId=<n>", "    mDisabled1=0x<hex>" and "    mDisabled2=0x<hex>"
// (Integer.toHexString, so lower case and no leading zeros); then "  mDisableRecords.size=<n>" and one
// "    [<i>] userId=<u> what1=0x<HEX> what2=0x<HEX> pkg=<package> token=<binder>" per record (DisableRecord.toString);
// then mCurrentUserId, mIcons and the tile-request state. An older dump has no displayId line: the first pair is
// display 0's. No device capture exists: the fixtures in testdata/barsprobe are synthetic, and the match against a
// real GrapheneOS dump is device proof debt.

import (
	"bufio"
	"fmt"
	"io"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// barsProbeMaxBytes bounds the dump the verb reads. A longer dump is unread.
const barsProbeMaxBytes = 1 << 20

// barsProbeMaxLine bounds one line of the dump. A longer line is unread.
const barsProbeMaxLine = 16 << 10

// barsProbeRecsCap caps the disable-record count.
const barsProbeRecsCap = 99

// barsProbeUnread is the reply for a dump the parser cannot read.
const barsProbeUnread = "BARSPROBE unread"

var (
	barsProbeDisplayRE = regexp.MustCompile(`^displayId=([0-9]+)$`)
	barsProbeFlagRE    = regexp.MustCompile(`^mDisabled[12]=0x([0-9a-f]{1,8})$`)
)

// barsProbeFlag reads one mDisabled<n> line (trimmed) as an unsigned 32-bit value.
func barsProbeFlag(t string) (uint64, bool) {
	m := barsProbeFlagRE.FindStringSubmatch(t)
	if m == nil {
		return 0, false
	}
	v, err := strconv.ParseUint(m[1], 16, 32)
	if err != nil {
		return 0, false
	}
	return v, true
}

// parseBarsDump reduces `dumpsys statusbar` to the verb's one line. See the file comment for the format.
func parseBarsDump(lines []string) string {
	end, recs := -1, 0
	for i, l := range lines {
		v, ok := strings.CutPrefix(strings.TrimSpace(l), "mDisableRecords.size=")
		if !ok {
			continue
		}
		if end >= 0 {
			return barsProbeUnread // two record lists: not a dump this parser knows
		}
		n, ok := inputProbeCapped(v, barsProbeRecsCap)
		if !ok {
			return barsProbeUnread
		}
		end, recs = i, n
	}
	if end < 0 {
		return barsProbeUnread
	}
	// The display blocks come before the record list. With a displayId line, only display 0's block counts, from its
	// header to the next header or the record list. Without one, the whole head is display 0's.
	head := lines[:end]
	block := head
	headers := false
	for _, l := range head {
		if barsProbeDisplayRE.MatchString(strings.TrimSpace(l)) {
			headers = true
			break
		}
	}
	if headers {
		block = nil
		in, found := false, false
		for _, l := range head {
			if m := barsProbeDisplayRE.FindStringSubmatch(strings.TrimSpace(l)); m != nil {
				if m[1] == "0" {
					if found {
						return barsProbeUnread // display 0 twice
					}
					in, found = true, true
				} else {
					in = false
				}
				continue
			}
			if in {
				block = append(block, l)
			}
		}
		if !found {
			return barsProbeUnread
		}
	}
	var d1, d2 uint64
	have1, have2 := false, false
	for _, l := range block {
		t := strings.TrimSpace(l)
		switch {
		case strings.HasPrefix(t, "mDisabled1=") && !have1:
			v, ok := barsProbeFlag(t)
			if !ok {
				return barsProbeUnread
			}
			d1, have1 = v, true
		case strings.HasPrefix(t, "mDisabled2=") && !have2:
			v, ok := barsProbeFlag(t)
			if !ok {
				return barsProbeUnread
			}
			d2, have2 = v, true
		}
	}
	if !have1 || !have2 {
		return barsProbeUnread
	}
	return "BARSPROBE d1=" + strconv.FormatUint(d1, 10) + " d2=" + strconv.FormatUint(d2, 10) +
		" recs=" + strconv.Itoa(recs)
}

// barsProbeLine is the `barsprobe` verb: at most barsProbeMaxBytes of the dump on r, read to its end, one line back.
func barsProbeLine(r io.Reader) string {
	sc := bufio.NewScanner(io.LimitReader(r, barsProbeMaxBytes+1))
	sc.Buffer(make([]byte, 0, 4<<10), barsProbeMaxLine)
	var lines []string
	total := 0
	for sc.Scan() {
		total += len(sc.Bytes()) + 1
		if total > barsProbeMaxBytes {
			return barsProbeUnread
		}
		lines = append(lines, strings.TrimRight(sc.Text(), "\r"))
	}
	if sc.Err() != nil {
		return barsProbeUnread // a line over barsProbeMaxLine, or a read error
	}
	return parseBarsDump(lines)
}

// gateBarsKey is the report status key this file owns.
const gateBarsKey = "gate_bars_now"

// gateBarsWait bounds how long a report waits for the barsprobe worker, the lane wait included. A wedged worker costs
// the report one "unavailable" value, never the report.
var gateBarsWait = 10 * time.Second

// gateBarsWorker is the RO-lane request; a var so a test can replace it. No profile, no passphrase and no uid: the
// flags are the device's.
var gateBarsWorker = func(dest string) string {
	return triggerRoamWorker(dest, "barsprobe", "", "", "", "", nil)
}

// fetchGateBars asks the RO-lane worker for the status bar flags. The worker op runs on in its goroutine if the wait
// expires; it only reads, and the RO lane's own slot keeps it from piling up.
func fetchGateBars(dest string) string {
	ch := make(chan string, 1)
	// Read the worker before the goroutine starts: a test swaps gateBarsWorker and restores it in its cleanup while a
	// timed-out op may still be running (the race test-race.sh found at merge, NWP-20261217-21).
	w := gateBarsWorker
	goSafe("barsprobe", func() { ch <- w(dest) })
	select {
	case r := <-ch:
		return r
	case <-time.After(gateBarsWait):
		return fmt.Sprintf("ERR-TIMEOUT the worker did not answer within %s", gateBarsWait)
	}
}

// gateBarsReplyRE is the measured reply, the only one whose numbers are taken.
var gateBarsReplyRE = regexp.MustCompile(`^BARSPROBE d1=(0|[1-9][0-9]{0,9}) d2=(0|[1-9][0-9]{0,9}) recs=(0|[1-9][0-9]?)$`)

// gateBarsValue turns the worker's reply into the key's value: "d1=<n> d2=<n> recs=<n>" rebuilt from the numbers,
// "unread" for the exact unread reply, and "unavailable" for every other reply (ERR-TIMEOUT, ERR-WORKER-BUSY,
// ERR-LANE, ERR-READ, a malformed line or a value over 32 bits).
func gateBarsValue(reply string) string {
	reply = strings.TrimSuffix(reply, "\n")
	if reply == barsProbeUnread {
		return "unread"
	}
	m := gateBarsReplyRE.FindStringSubmatch(reply)
	if m == nil {
		return "unavailable"
	}
	d1, err1 := strconv.ParseUint(m[1], 10, 32)
	d2, err2 := strconv.ParseUint(m[2], 10, 32)
	recs, err3 := strconv.Atoi(m[3])
	if err1 != nil || err2 != nil || err3 != nil {
		return "unavailable"
	}
	return fmt.Sprintf("d1=%d d2=%d recs=%d", d1, d2, recs)
}

// mergeGateBars sets the report's gate_bars_now key at every scope. A caller-sent gate_bars_now is removed BEFORE the
// worker is asked, so the chooser can never supply the value.
func mergeGateBars(rep *issueReport, fetch func() string) {
	if rep == nil {
		return
	}
	delete(rep.Status, gateBarsKey)
	if rep.Status == nil {
		rep.Status = map[string]string{}
	}
	rep.Status[gateBarsKey] = gateBarsValue(fetch())
}
