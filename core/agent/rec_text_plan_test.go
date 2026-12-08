package main

// NWP-20261226-03: the texts' merge-in plans (rec_text_plan.go). test-rec-base.sh runs these (RecTextPlan) and mutates
// rec_text_plan.go through `go test -overlay` (T1-T6, T9).

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"math/rand"
	"reflect"
	"regexp"
	"sort"
	"strings"
	"testing"
)

// rtpMK is this file's merge key: its own DK, shared with no other test.
var rtpMK = mergeKey(bytes.Repeat([]byte{0x26}, 32))

func rtpV(s string) recField { return recField{class: 'v', b: []byte(s)} }

// rtpSms is an SMS row: a received text (type 1) at date, with the three flags as "0"/"1".
func rtpSms(addr, body, date, read, seen, locked string) recSmsRow {
	return recSmsRow{typ: rtpV("1"), address: rtpV(addr), date: rtpV(date), dateSent: rtpV(date), body: rtpV(body),
		read: rtpV(read), seen: rtpV(seen), locked: rtpV(locked)}
}

// rtpMms is an MMS row in the inbox (msg_box 1); mid "" is a NULL m_id, so the fallback identity.
func rtpMms(mid, date, addrs string, texts []string, media int64, read, seen, locked string) recMmsRow {
	r := recMmsRow{mID: recField{class: 'n'}, msgBox: rtpV("1"), date: rtpV(date), dateSent: rtpV(date),
		read: rtpV(read), seen: rtpV(seen), locked: rtpV(locked), addrs: []byte(addrs), texts: []recField{}, media: media}
	if mid != "" {
		r.mID = rtpV(mid)
	}
	for _, s := range texts {
		r.texts = append(r.texts, rtpV(s))
	}
	return r
}

func rtpSmsID(r recSmsRow) string { return hex.EncodeToString(recSmsID(rtpMK, r)) }
func rtpMmsID(r recMmsRow) string { return hex.EncodeToString(recMmsID(rtpMK, r)) }

func rtpLiveSms(h string, r recSmsRow) recPlanLiveSms {
	return recPlanLiveSms{H: h, ID: rtpSmsID(r), Row: r}
}
func rtpLiveMms(h string, r recMmsRow) recPlanLiveMms {
	return recPlanLiveMms{H: h, ID: rtpMmsID(r), Row: r}
}

func rtpIDs[R any](s []recTextSet[R]) []string {
	out := make([]string, len(s))
	for i, r := range s {
		out[i] = r.ID
	}
	return out
}

func rtpSorted(ids ...string) []string {
	s := append([]string(nil), ids...)
	sort.Strings(s)
	return s
}

// The fixture bodies and addresses; TestRecTextPlanNoNames looks for each in the lines.
const (
	rtpAddrA = "+15550000101"
	rtpAddrB = "+15550000202"
	rtpBodyA = "see you at the harbour at nine"
	rtpBodyB = "the parcel is with the neighbour"
	rtpBodyC = "running late, start without me"
	rtpBodyD = "delete this one please"
	rtpTextM = "photos from saturday"
	rtpAddrM = "137:2b3135353530303030313031,151:2b3135353530303030323032"
)

// TestRecTextPlanSms: insert, delete and Out over fixture rows, ids computed with recSmsID.
func TestRecTextPlanSms(t *testing.T) {
	a := rtpSms(rtpAddrA, rtpBodyA, "1700000000000", "1", "1", "0") // live only
	b := rtpSms(rtpAddrA, rtpBodyB, "1700000001000", "1", "1", "0") // live and remote
	c := rtpSms(rtpAddrB, rtpBodyC, "1700000002000", "0", "0", "0") // remote only
	d := rtpSms(rtpAddrB, rtpBodyD, "1700000003000", "1", "1", "0") // deleted, live and remote
	remote := recSmsFromRows(rtpMK, []recSmsRow{c, d, b})
	if want := rtpSorted(rtpSmsID(b), rtpSmsID(c), rtpSmsID(d)); !reflect.DeepEqual(rtpIDs(remote), want) {
		t.Fatalf("recSmsFromRows ids %v, want %v", rtpIDs(remote), want)
	}
	live := []recPlanLiveSms{rtpLiveSms("h1", a), rtpLiveSms("h2", b), rtpLiveSms("h4", d)}
	p := recPlanSms(live, remote, map[string]bool{rtpSmsID(d): true})
	if p.Ins != 1 || len(p.Insert) != 1 || p.Insert[0].ID != rtpSmsID(c) || !reflect.DeepEqual(p.Insert[0].Row, c) {
		t.Errorf("Insert %+v, want the remote-only text", p.Insert)
	}
	if p.Del != 1 || !reflect.DeepEqual(p.Delete, []string{"h4"}) {
		t.Errorf("Delete %v, want [h4]", p.Delete)
	}
	if p.Flg != 0 || len(p.Flags) != 0 || p.Dup != 0 {
		t.Errorf("unchanged texts give flags or dups: %+v", p)
	}
	if want := rtpSorted(rtpSmsID(a), rtpSmsID(b), rtpSmsID(c)); !reflect.DeepEqual(rtpIDs(p.Out), want) {
		t.Fatalf("Out %v, want %v", rtpIDs(p.Out), want)
	}
	byID := map[string]recSmsRow{rtpSmsID(a): a, rtpSmsID(b): b, rtpSmsID(c): c}
	for _, r := range p.Out {
		if !reflect.DeepEqual(r.Row, byID[r.ID]) {
			t.Errorf("Out row %s changed: %+v", r.ID, r.Row)
		}
	}
	// recSmsFromRows: a repeated identity is one record, its flags OR'd.
	b2 := b
	b2.read, b2.locked = rtpV("0"), rtpV("1")
	one := recSmsFromRows(rtpMK, []recSmsRow{b2, b})
	if len(one) != 1 || one[0].ID != rtpSmsID(b) || string(one[0].Row.read.b) != "1" || string(one[0].Row.locked.b) != "1" {
		t.Errorf("two rows of one identity: %+v, want one record, read and locked set", one)
	}
}

// TestRecTextPlanFlags: read, seen and locked each alone. A live row that differs from the remote copy only in that
// flag, set remotely, gets one op setting it; set only locally, no op.
func TestRecTextPlanFlags(t *testing.T) {
	for i, name := range []string{"read", "seen", "locked"} {
		set := func(f [3]string) [3]string { f[i] = "1"; return f }
		zero := [3]string{"0", "0", "0"}
		on := set(zero)
		check := func(t *testing.T, flags []recPlanTextFlag, outFlags [3]recField) {
			t.Helper()
			if len(flags) != 1 || flags[0].H != "h1" {
				t.Fatalf("Flags %+v, want one op for h1", flags)
			}
			got := [3]string{string(flags[0].Read.b), string(flags[0].Seen.b), string(flags[0].Locked.b)}
			if got != on {
				t.Errorf("op %v, want %v", got, on)
			}
			if o := [3]string{string(outFlags[0].b), string(outFlags[1].b), string(outFlags[2].b)}; o != on {
				t.Errorf("Out flags %v, want %v", o, on)
			}
		}
		t.Run("sms/"+name, func(t *testing.T) {
			l := rtpSms(rtpAddrA, rtpBodyA, "1700000000000", zero[0], zero[1], zero[2])
			r := rtpSms(rtpAddrA, rtpBodyA, "1700000000000", on[0], on[1], on[2])
			p := recPlanSms([]recPlanLiveSms{rtpLiveSms("h1", l)}, recSmsFromRows(rtpMK, []recSmsRow{r}), nil)
			if p.Flg != 1 || len(p.Out) != 1 || p.Ins != 0 {
				t.Fatalf("plan %+v, want one flag op and one record", p)
			}
			check(t, p.Flags, [3]recField{p.Out[0].Row.read, p.Out[0].Row.seen, p.Out[0].Row.locked})
			// set only on this phone: the OR keeps it, no op
			p = recPlanSms([]recPlanLiveSms{rtpLiveSms("h1", r)}, recSmsFromRows(rtpMK, []recSmsRow{l}), nil)
			if p.Flg != 0 || len(p.Flags) != 0 {
				t.Errorf("a flag set only on this phone gives an op: %+v", p.Flags)
			}
		})
		t.Run("mms/"+name, func(t *testing.T) {
			l := rtpMms("mid-1", "1700000000", rtpAddrM, []string{rtpTextM}, 2, zero[0], zero[1], zero[2])
			r := rtpMms("mid-1", "1700000000", rtpAddrM, []string{rtpTextM}, 2, on[0], on[1], on[2])
			p := recPlanMms([]recPlanLiveMms{rtpLiveMms("h1", l)}, recMmsFromRows(rtpMK, []recMmsRow{r}), nil)
			if p.Flg != 1 || len(p.Out) != 1 || p.Ins != 0 {
				t.Fatalf("plan %+v, want one flag op and one record", p)
			}
			check(t, p.Flags, [3]recField{p.Out[0].Row.read, p.Out[0].Row.seen, p.Out[0].Row.locked})
		})
	}
}

// TestRecTextPlanDeleted: a deleted remote id is never inserted; every live handle of a deleted id is deleted; a false
// value deletes nothing.
func TestRecTextPlanDeleted(t *testing.T) {
	x := rtpSms(rtpAddrA, rtpBodyA, "1700000000000", "1", "1", "0")
	y := rtpSms(rtpAddrB, rtpBodyD, "1700000005000", "1", "1", "0")
	z := rtpSms(rtpAddrB, rtpBodyC, "1700000006000", "0", "0", "0")
	remote := recSmsFromRows(rtpMK, []recSmsRow{x, y, z})
	p := recPlanSms([]recPlanLiveSms{rtpLiveSms("h7", y), rtpLiveSms("h3", y)}, remote,
		map[string]bool{rtpSmsID(x): true, rtpSmsID(y): true, rtpSmsID(z): false})
	for _, r := range p.Insert {
		if r.ID == rtpSmsID(x) {
			t.Errorf("a deleted remote text is inserted")
		}
	}
	if !reflect.DeepEqual(rtpIDs(p.Out), []string{rtpSmsID(z)}) {
		t.Errorf("Out %v, want only the text deleted=false", rtpIDs(p.Out))
	}
	if !reflect.DeepEqual(rtpIDs(p.Insert), []string{rtpSmsID(z)}) || p.Ins != 1 {
		t.Errorf("Insert %v, want only the text deleted=false", rtpIDs(p.Insert))
	}
	if !reflect.DeepEqual(p.Delete, []string{"h3", "h7"}) || p.Del != 2 || p.Flg != 0 {
		t.Errorf("Delete %v, want both handles of the deleted text, no flags", p.Delete)
	}
	// The MMS likewise.
	m := rtpMms("mid-del", "1700000000", rtpAddrM, []string{rtpTextM}, 1, "1", "1", "0")
	pm := recPlanMms([]recPlanLiveMms{rtpLiveMms("m1", m)}, recMmsFromRows(rtpMK, []recMmsRow{m}), map[string]bool{rtpMmsID(m): true})
	if pm.Ins != 0 || len(pm.Out) != 0 || !reflect.DeepEqual(pm.Delete, []string{"m1"}) {
		t.Errorf("a deleted MMS: %+v, want only its delete", pm)
	}
	pm = recPlanMms(nil, recMmsFromRows(rtpMK, []recMmsRow{m}), map[string]bool{rtpMmsID(m): true})
	if pm.Ins != 0 || len(pm.Insert) != 0 || len(pm.Out) != 0 {
		t.Errorf("a deleted remote MMS is inserted: %+v", pm)
	}
}

// TestRecTextPlanDup: two live rows of one id are one record: Dup 1, no delete, one Out record; their flags are
// reconciled to the OR.
func TestRecTextPlanDup(t *testing.T) {
	a := rtpSms(rtpAddrA, rtpBodyA, "1700000000000", "1", "0", "0")
	a2 := a
	a2.seen = rtpV("1")
	p := recPlanSms([]recPlanLiveSms{rtpLiveSms("h1", a), rtpLiveSms("h2", a2)}, nil, nil)
	if p.Dup != 1 || p.Del != 0 || len(p.Delete) != 0 || p.Ins != 0 {
		t.Errorf("two live rows of one id: %+v, want Dup 1, no delete, no insert", p)
	}
	if len(p.Out) != 1 || p.Out[0].ID != rtpSmsID(a) || string(p.Out[0].Row.seen.b) != "1" {
		t.Fatalf("Out %+v, want one record with seen set", p.Out)
	}
	if len(p.Flags) != 1 || p.Flags[0].H != "h1" || string(p.Flags[0].Seen.b) != "1" {
		t.Errorf("Flags %+v, want h1 given seen", p.Flags)
	}
	m := rtpMms("", "1700000000", rtpAddrM, []string{rtpTextM}, 0, "1", "1", "0")
	pm := recPlanMms([]recPlanLiveMms{rtpLiveMms("m1", m), rtpLiveMms("m2", m)}, recMmsFromRows(rtpMK, []recMmsRow{m}), nil)
	if pm.Dup != 1 || len(pm.Out) != 1 || pm.Del != 0 || pm.Ins != 0 || pm.Flg != 0 {
		t.Errorf("two live MMS rows of one id: %+v, want Dup 1 and one record", pm)
	}
}

// TestRecTextPlanMms: a media MMS and a text-only MMS are both inserted, each with its addrs, text parts and media
// count unchanged, in Insert and in Out.
func TestRecTextPlanMms(t *testing.T) {
	media := rtpMms("mid-media", "1700000100", rtpAddrM, []string{rtpTextM}, 3, "0", "0", "0")
	textOnly := rtpMms("", "1700000200", "137:2b3135353530303030323032", []string{"part one", "part two"}, 0, "1", "1", "0")
	want := map[string]recMmsRow{rtpMmsID(media): media, rtpMmsID(textOnly): textOnly}
	remote := recMmsFromRows(rtpMK, []recMmsRow{textOnly, media})
	if !reflect.DeepEqual(rtpIDs(remote), rtpSorted(rtpMmsID(media), rtpMmsID(textOnly))) {
		t.Fatalf("recMmsFromRows ids %v", rtpIDs(remote))
	}
	p := recPlanMms(nil, remote, nil)
	if p.Ins != 2 || !reflect.DeepEqual(rtpIDs(p.Insert), rtpSorted(rtpMmsID(media), rtpMmsID(textOnly))) {
		t.Fatalf("Insert %v (Ins %d), want both MMS", rtpIDs(p.Insert), p.Ins)
	}
	for what, recs := range map[string][]recSetMms{"Insert": p.Insert, "Out": p.Out} {
		if len(recs) != 2 {
			t.Errorf("%s holds %d records, want 2", what, len(recs))
		}
		for _, r := range recs {
			if !reflect.DeepEqual(r.Row, want[r.ID]) {
				t.Errorf("%s: MMS %s changed: got %+v, want %+v", what, r.ID, r.Row, want[r.ID])
			}
			if r.Row.media != want[r.ID].media {
				t.Errorf("%s: media count %d, want %d", what, r.Row.media, want[r.ID].media)
			}
		}
	}
	// A flag op applies to a media MMS like any other.
	live := media
	live.read = rtpV("0")
	remoteRead := media
	remoteRead.read = rtpV("1")
	p = recPlanMms([]recPlanLiveMms{rtpLiveMms("m9", live)}, recMmsFromRows(rtpMK, []recMmsRow{remoteRead}), nil)
	if p.Flg != 1 || p.Ins != 0 || len(p.Out) != 1 || p.Out[0].Row.media != 3 {
		t.Errorf("a media MMS read on another phone: %+v, want one flag op", p)
	}
}

// rtpCloneField, rtpCloneMmsRow and rtpCloneSmsRow deep-copy inputs, to see they are not changed.
func rtpCloneField(f recField) recField {
	return recField{class: f.class, b: append([]byte(nil), f.b...)}
}

func rtpCloneMmsRow(r recMmsRow) recMmsRow {
	c := r
	for _, p := range []*recField{&c.mID, &c.msgBox, &c.date, &c.dateSent, &c.read, &c.seen, &c.locked} {
		*p = rtpCloneField(*p)
	}
	c.addrs = append([]byte(nil), r.addrs...)
	c.texts = make([]recField, len(r.texts))
	for i, f := range r.texts {
		c.texts[i] = rtpCloneField(f)
	}
	return c
}

func rtpCloneSmsRow(r recSmsRow) recSmsRow {
	c := r
	for _, p := range []*recField{&c.typ, &c.address, &c.date, &c.dateSent, &c.body, &c.read, &c.seen, &c.locked} {
		*p = rtpCloneField(*p)
	}
	return c
}

// TestRecTextPlanOrder: shuffled inputs give an identical plan, and the inputs are not changed.
func TestRecTextPlanOrder(t *testing.T) {
	a := rtpSms(rtpAddrA, rtpBodyA, "1700000000000", "0", "1", "0")
	a2 := a
	a2.read = rtpV("1")
	b := rtpSms(rtpAddrA, rtpBodyB, "1700000001000", "0", "0", "0")
	bR := b
	bR.locked = rtpV("1")
	bR2 := b
	bR2.seen = rtpV("1")
	c := rtpSms(rtpAddrB, rtpBodyC, "1700000002000", "1", "1", "0")
	d := rtpSms(rtpAddrB, rtpBodyD, "1700000003000", "1", "1", "0")
	liveS := []recPlanLiveSms{rtpLiveSms("s1", a), rtpLiveSms("s2", a2), rtpLiveSms("s3", b), rtpLiveSms("s4", d)}
	remS := []recSetSms{{ID: rtpSmsID(bR), Row: bR}, {ID: rtpSmsID(bR2), Row: bR2}, {ID: rtpSmsID(c), Row: c}, {ID: rtpSmsID(d), Row: d}}
	delS := map[string]bool{rtpSmsID(d): true}

	m := rtpMms("mid-x", "1700000100", rtpAddrM, []string{rtpTextM}, 2, "0", "0", "0")
	mOther := rtpMms("mid-x", "1700000999", "137:x", []string{"other"}, 5, "1", "0", "0") // same id, other fields
	n := rtpMms("", "1700000200", rtpAddrM, []string{"a", "b"}, 0, "0", "0", "1")
	liveM := []recPlanLiveMms{rtpLiveMms("m1", n)}
	remM := []recSetMms{{ID: rtpMmsID(m), Row: m}, {ID: rtpMmsID(mOther), Row: mOther}, {ID: rtpMmsID(n), Row: n}}
	if rtpMmsID(m) != rtpMmsID(mOther) {
		t.Fatalf("fixture: one m_id must be one identity")
	}

	snapS := func(l []recPlanLiveSms, r []recSetSms) string {
		var s []string
		for _, x := range l {
			s = append(s, fmt.Sprintf("%s %s %x", x.H, x.ID, recTextSmsFrame(x.Row)))
		}
		for _, x := range r {
			s = append(s, fmt.Sprintf("%s %x", x.ID, recTextSmsFrame(x.Row)))
		}
		return strings.Join(s, "\n")
	}
	snapM := func(l []recPlanLiveMms, r []recSetMms) string {
		var s []string
		for _, x := range l {
			s = append(s, fmt.Sprintf("%s %s %x", x.H, x.ID, recTextMmsFrame(x.Row)))
		}
		for _, x := range r {
			s = append(s, fmt.Sprintf("%s %x", x.ID, recTextMmsFrame(x.Row)))
		}
		return strings.Join(s, "\n")
	}
	beforeS, beforeM := snapS(liveS, remS), snapM(liveM, remM)
	wantS := recPlanSms(liveS, remS, delS)
	wantM := recPlanMms(liveM, remM, nil)
	if snapS(liveS, remS) != beforeS || snapM(liveM, remM) != beforeM {
		t.Fatalf("the plan changed its inputs")
	}
	if wantS.Ins != 1 || wantS.Del != 1 || wantS.Dup != 1 || len(wantS.Out) != 3 || wantM.Ins != 1 || len(wantM.Out) != 2 {
		t.Fatalf("control plans: sms %+v mms %+v", wantS, wantM)
	}
	rng := rand.New(rand.NewSource(20261226))
	for i := 0; i < 50; i++ {
		ls := append([]recPlanLiveSms(nil), liveS...)
		for j := range ls {
			ls[j].Row = rtpCloneSmsRow(ls[j].Row)
		}
		rs := append([]recSetSms(nil), remS...)
		lm := append([]recPlanLiveMms(nil), liveM...)
		rm := append([]recSetMms(nil), remM...)
		for j := range rm {
			rm[j].Row = rtpCloneMmsRow(rm[j].Row)
		}
		rng.Shuffle(len(ls), func(x, y int) { ls[x], ls[y] = ls[y], ls[x] })
		rng.Shuffle(len(rs), func(x, y int) { rs[x], rs[y] = rs[y], rs[x] })
		rng.Shuffle(len(lm), func(x, y int) { lm[x], lm[y] = lm[y], lm[x] })
		rng.Shuffle(len(rm), func(x, y int) { rm[x], rm[y] = rm[y], rm[x] })
		if got := recPlanSms(ls, rs, delS); !reflect.DeepEqual(got, wantS) {
			t.Fatalf("shuffle %d: the SMS plan differs:\n got %+v\nwant %+v", i, got, wantS)
		}
		if got := recPlanMms(lm, rm, nil); !reflect.DeepEqual(got, wantM) {
			t.Fatalf("shuffle %d: the MMS plan differs:\n got %+v\nwant %+v", i, got, wantM)
		}
	}
}

// TestRecTextPlanNoNames: the line holds counts and fixed words, never a fixture body, address or id.
func TestRecTextPlanNoNames(t *testing.T) {
	a := rtpSms(rtpAddrA, rtpBodyA, "1700000000000", "0", "0", "0")
	a2 := a
	a2.read = rtpV("1")
	c := rtpSms(rtpAddrB, rtpBodyC, "1700000002000", "1", "1", "0")
	d := rtpSms(rtpAddrB, rtpBodyD, "1700000003000", "1", "1", "0")
	p := recPlanSms([]recPlanLiveSms{rtpLiveSms("h1", a), rtpLiveSms("h2", a2), rtpLiveSms("h3", d)},
		recSmsFromRows(rtpMK, []recSmsRow{c, a}), map[string]bool{rtpSmsID(d): true})
	m := rtpMms("mid-n", "1700000100", rtpAddrM, []string{rtpTextM}, 2, "0", "0", "0")
	pm := recPlanMms(nil, recMmsFromRows(rtpMK, []recMmsRow{m}), nil)
	lines := map[string]string{
		recTextPlanLine("sms", p.Counts()):  "rec plan sms: insert=1 delete=1 flags=1 dup=1",
		recTextPlanLine("mms", pm.Counts()): "rec plan mms: insert=1 delete=0 flags=0 dup=0",
	}
	secrets := []string{rtpAddrA, rtpAddrB, rtpBodyA, rtpBodyB, rtpBodyC, rtpBodyD, rtpTextM, rtpAddrM, "mid-n",
		rtpSmsID(a), rtpSmsID(c), rtpSmsID(d), rtpMmsID(m), "h1", "h2", "h3"}
	for got, want := range lines {
		if got != want {
			t.Errorf("line %q, want %q", got, want)
		}
		for _, s := range secrets {
			if strings.Contains(got, s) {
				t.Errorf("the line holds fixture text %q: %q", s, got)
			}
		}
		if regexp.MustCompile(`[0-9a-f]{32}`).MatchString(got) {
			t.Errorf("the line holds an identity: %q", got)
		}
	}
}
