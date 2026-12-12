package main

// NWP-20261228-09 (slice 5 of docs/multi-device-convergence.md, §8.1 "Minting as built"; answer 4 of the 2026-11-17
// decision "two phones on one profile, the design questions (six answers), and N phones, not two"; M2 of the
// 2026-12-03 decision): THE MINT GATE. The base tables leave a local contact with no Nowhere id row (`unminted`) and a
// local-calendar event with no UID (`nouid`) out, so neither can converge. The session chooser (RecMintApply.java)
// gives each one its value, derived from the record's content (RecMint.java), so two phones that restored the same
// unminted record mint the same value. This file decides only WHETHER it may.
//
// THE MARKERS: recBaseFile(bare, pass, "mintc") and ("minte"). recContactRun and recEventRun remove theirs before
// their read and, with NOWHERE_CONVERGE=1 only, write it after their table is written. measure and off write none, so
// the chooser writes nothing to either provider under them. A failed read leaves none.
//
// THE VERB: "GET-REC-MINT\n" -> "OK <kinds>\n", kinds `contact`, `event` or `contact event` (that order), the
// markers read through recWireFile (this daemon has no NOWHERE_CONVERGE; the files the sign-in wrote alone gate it),
// or "NONE\n": no marker, no state tmpfs, or a caller skipNoticeSession refuses (the blind rule). The verb consumes
// nothing: a repeated call mints nothing twice, because a minted record holds its value.
//
// PRIVACY: one stderr line, `[logind] get-rec-mint: kinds=<n>` or `none`. No profile, path or value.

import (
	"fmt"
	"net"
	"os"
	"time"
)

// recMintKinds are the marker kinds and the word the verb names each by, in the reply's order.
var recMintKinds = [...]struct{ file, word string }{{"mintc", "contact"}, {"minte", "event"}}

// recMintClear removes a marker. Called before a base read, so a failure below it leaves none.
func recMintClear(bare, pass, kind string) {
	if f := recBaseFile(bare, pass, kind); f != "" {
		os.Remove(f)
	}
}

// recMintMark writes a marker after its base table was written, with NOWHERE_CONVERGE=1 only. A marker that did not
// write is removed: it is the chooser's only permission to write to a provider.
func recMintMark(bare, pass, kind string) {
	if convergeMode() != cvOn {
		return
	}
	f := recBaseFile(bare, pass, kind)
	if f == "" {
		return
	}
	if publishReceiptFile(f, []byte("1\n")) != nil {
		os.Remove(f)
	}
}

// handleGetRecMint answers "GET-REC-MINT\n" (the header's THE VERB).
func handleGetRecMint(conn net.Conn, dest string) {
	conn.SetDeadline(time.Now().Add(10 * time.Second))
	name, pass, ok := skipNoticeSession(conn, dest)
	if !ok {
		discardNoticeRefuse(conn, "get-rec-mint")
		return
	}
	reply := ""
	n := 0
	for _, k := range recMintKinds {
		f := recWireFile(name, pass, k.file)
		if f == "" {
			continue
		}
		if st, err := os.Stat(f); err != nil || !st.Mode().IsRegular() {
			continue
		}
		if n > 0 {
			reply += " "
		}
		reply += k.word
		n++
	}
	if n == 0 {
		discardNoticeRefuse(conn, "get-rec-mint")
		return
	}
	fmt.Fprintf(os.Stderr, "[logind] get-rec-mint: kinds=%d\n", n)
	fmt.Fprintf(conn, "OK %s\n", reply)
}
