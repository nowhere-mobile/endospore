package main

import (
	"strings"
	"testing"
)

// NWP-20261211-19, backlog row "An issue report counts the gate's "may not have been saved" notices but not why or
// when each was posted, so the cause is lost once logcat rotates". The chooser's GateLossLog puts gate_loss_recent and
// gate_loss_active into a gate report as caller status, and every caller status value goes through statusValue. A
// value of the most entries either key holds (8), in the chooser's format "<reason> <kind> <yyyy-MM-ddTHH:mm:ssZ>"
// joined by ", ", must reach the ticket unchanged: no <num>, <token> or <email> rewrite of a reason word or a time.
func TestGateLossDetailSurvivesScrub(t *testing.T) {
	entries := []string{
		"err sms 2026-11-18T22:06:19Z",
		"no_answer call 2026-11-18T21:59:00Z",
		"unresolved mms 2026-11-18T20:00:01Z",
		"full sms 2026-11-17T23:59:59Z",
		"partial call 2026-11-17T08:30:00Z",
		"mms_download mms 2026-11-16T12:00:00Z",
		"mms_no_sim mms 2026-11-16T00:00:00Z",
		"handoff call 2026-11-15T06:07:08Z",
	}
	active := []string{"unknown message 2026-11-18T22:06:19Z", "other other 2026-11-18T22:06:19Z", "none", "unreadable"}
	for _, v := range []string{strings.Join(entries, ", "), strings.Join(active, ", ")} {
		if got := statusValue(v, nil); got != v {
			t.Errorf("statusValue rewrote a gate loss value:\n got %q\nwant %q", got, v)
		}
		if got := statusValue(v, []string{"a-passphrase-not-in-it"}); got != v {
			t.Errorf("statusValue with a secret list rewrote a gate loss value:\n got %q\nwant %q", got, v)
		}
	}
}
