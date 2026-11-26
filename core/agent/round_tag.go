package main

// NWP-20261217-06 (slice 6 of docs/multi-device-convergence.md, §10 row 6, acceptance (c)): THE ROUND TAG, behind
// NOWHERE_CONVERGE. "Every head carries its round (unit, sequence); a restore that finds scopes from different rounds
// says so." Bounded by docs/product-decisions.md, 2026-11-04 ("two answers to harvest 58", h58 #1): a mismatch is a
// failed leg of the last round, never a scope left unsaved because it did not change.
//
// THE TAG. With NOWHERE_CONVERGE=1 and a NOWHERE_ROUND, every manifest pushProfile publishes carries Rnd = {this
// phone's unit id, the round's sequence q}. The bare vault push plans the round (convergePlanRound) and records
// q = 1 + the largest q among the vault, #de and #keys heads it already reads; every push of the round takes q from
// that round file. A push whose round file is absent or unreadable writes q=0, which matches no planned vault tag.
// Off and measure write no tag: the heads stay byte-identical to the build before this slice. The vault structure is
// not touched (an older image cannot verify a vault field it does not know); the tag lives in the content manifest.
//
// WHICH SCOPES ARE COMPARED. The vault, #de and #media: roamd's out op pushes them on every round when their tree
// exists, and pushProfile publishes a manifest and a head whether or not the content changed, so a head of an earlier
// round in one of them is a failed leg of the last round. The one early end, #media's no-change exit
// (media_nochange.go), is refused with "round-tag" when the stored head's tag is not this round's. #keys (pushed only at the reap), #apps and #sys (which may
// return before pushing) skip rounds by design and are never compared.
//
// THE RESTORE. A complete restore (finishRestore's skipped==0 arm) of the vault, #de or #media, in a process with the
// flag on and NOWHERE_LASTSAVE_OUT set, writes the head's tag to <NOWHERE_LASTSAVE_OUT>.rnd.<vault|de|media>.
//
// THE SIGN-IN. The login daemon has no NOWHERE_CONVERGE in its env, so compareRoundTags is gated by the tag files
// alone: they exist only when the restore ran with the flag on. A #de or #media tag whose (unit, q) differs from the
// vault's adds `<scope>=round` to lastsave.<uid>, which the decided last-save card already reads (no new word). An
// absent or malformed tag says nothing: doubt says nothing. The three files are removed after every compare.
//
// PRIVACY: the tag files hold a unit id and a number, on the state tmpfs only. Log lines hold fixed scope words, never
// a unit, a sequence or a profile.

import (
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// roundTag is the round a published head belongs to: the unit that published it and the round's sequence.
type roundTag struct {
	U string `json:"u"`
	Q uint64 `json:"q"`
}

// roundTagNext is the sequence of the round after the largest one seen. It never wraps: past the largest sequence it
// gives the reserved 0, which no planned round carries.
func roundTagNext(max uint64) uint64 {
	if max == math.MaxUint64 {
		return 0
	}
	return max + 1
}

// pushRoundTag is the tag a push of profile publishes: nil unless the flag is on and a round is set. q comes from the
// round file the bare vault push of this round planned, for every scope (#media included, which takes no part in the
// verdicts); a missing or unreadable round file gives q=0.
func pushRoundTag(profile, pass string) *roundTag {
	if convergeMode() != cvOn {
		return nil
	}
	round := os.Getenv("NOWHERE_ROUND")
	if round == "" {
		return nil
	}
	bare, _ := convergeSplit(profile)
	var q uint64
	if f := convergeRoundFile(bare, pass, round); f != "" {
		var r convergeRound
		if convergeRead(f, &r) && r.V == 1 && r.Round == round {
			q = r.Q
		}
	}
	return &roundTag{U: deviceUnitID(), Q: q}
}

// roundTagStale says whether a push that writes tag over a head carrying had must publish even when nothing else
// changed: it writes a tag (the flag is on, a round is set) and the head carries no tag or another one. With the flag
// off tag is nil, so the #media no-change exit stays exactly as before.
func roundTagStale(tag, had *roundTag) bool {
	return tag != nil && (had == nil || *had != *tag)
}

// roundTagWords maps a restored scope to its tag file's word. Only the scopes every round pushes are here.
var roundTagWords = map[string]string{"": "vault", "#de": "de", "#media": "media"}

// roundTagCompared are the scopes compared against the vault's tag, in the order their parts are added.
var roundTagCompared = []string{"de", "media"}

// roundTagMax bounds a tag file: one line `v=1 u=<64 hex> q=<20 digits>` is far under it.
const roundTagMax = 128

// roundTagFile is the tag file of one scope beside the last-save note out.
func roundTagFile(out, word string) string { return out + ".rnd." + word }

// roundUnitOK says whether u matches [0-9a-f]{1,64}.
func roundUnitOK(u string) bool {
	if len(u) == 0 || len(u) > 64 {
		return false
	}
	for i := 0; i < len(u); i++ {
		if c := u[i]; !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// restoreRnd is the tag of the manifest the restore case of this process is restoring (nil: untagged, legacy, or not
// yet decoded). The restore case resets it before it decodes the head; finishRestore's complete arm writes it.
var restoreRnd *roundTag

// writeRestoreRoundTag is finishRestore's complete arm: it writes restoreRnd to the scope's tag file. Nothing when the
// flag is not on in this process, NOWHERE_LASTSAVE_OUT is unset, the head carried no tag, the scope is not compared or
// the unit is not well formed. A failed write leaves no file (doubt says nothing).
func writeRestoreRoundTag(profile string) {
	if convergeMode() != cvOn || restoreRnd == nil {
		return
	}
	out := os.Getenv("NOWHERE_LASTSAVE_OUT")
	if out == "" {
		return
	}
	_, sc := convergeSplit(profile)
	word, ok := roundTagWords[sc]
	if !ok || !roundUnitOK(restoreRnd.U) {
		return
	}
	f := roundTagFile(out, word)
	line := "v=1 u=" + restoreRnd.U + " q=" + strconv.FormatUint(restoreRnd.Q, 10) + "\n"
	if publishReceiptFile(f, []byte(line)) != nil {
		os.Remove(f)
		fmt.Fprintln(os.Stderr, "[restore] the round tag was not written (NWP-20261217-06)")
	}
}

// readRoundTag reads one tag file: exactly `v=1 u=<unit> q=<digits>` and an LF. ok is false when it is absent,
// oversized or any other shape.
func readRoundTag(f string) (t roundTag, ok bool) {
	fh, err := os.Open(f)
	if err != nil {
		return t, false
	}
	defer fh.Close()
	b, err := io.ReadAll(io.LimitReader(fh, roundTagMax+1))
	if err != nil || len(b) > roundTagMax {
		return t, false
	}
	line, found := strings.CutSuffix(string(b), "\n")
	if !found || strings.ContainsAny(line, "\r\n") {
		return t, false
	}
	f1, f2, f3, three := lastSaveFields(line)
	if !three || f1 != "v=1" || !strings.HasPrefix(f2, "u=") || !strings.HasPrefix(f3, "q=") {
		return t, false
	}
	u, qs := strings.TrimPrefix(f2, "u="), strings.TrimPrefix(f3, "q=")
	if !roundUnitOK(u) || qs == "" || strings.Trim(qs, "0123456789") != "" {
		return t, false
	}
	q, err := strconv.ParseUint(qs, 10, 64)
	if err != nil {
		return t, false
	}
	return roundTag{U: u, Q: q}, true
}

// roundPartsUnion adds the parts of add whose scope have does not name yet. A scope have already names keeps its
// cause. have must pass roundPartsOK or be "".
func roundPartsUnion(have string, add []string) string {
	named := map[string]bool{}
	var out []string
	if have != "" {
		for _, it := range strings.Split(have, ",") {
			sc, _, _ := strings.Cut(it, "=")
			named[sc] = true
			out = append(out, it)
		}
	}
	for _, it := range add {
		sc, _, _ := strings.Cut(it, "=")
		if !named[sc] {
			named[sc] = true
			out = append(out, it)
		}
	}
	return strings.Join(out, ",")
}

// lastSaveStamp is the t field of a valid lastsave.<uid> line, or "" when the line is not valid.
func lastSaveStamp(dir, uid string) string {
	if lastSaveLine(dir, uid) == "" {
		return ""
	}
	b, err := os.ReadFile(filepath.Join(dir, "lastsave."+uid))
	if err != nil {
		return ""
	}
	_, _, f3, ok := lastSaveFields(strings.TrimSuffix(string(b), "\n"))
	if !ok {
		return ""
	}
	return strings.TrimPrefix(f3, "t=")
}

// compareRoundTags is the sign-in's half (handleRoamIn, right before it reads lastsave.<uid>): when the restored
// vault, #de and #media heads come from different rounds, it adds `<scope>=round` to lastsave.<uid>, so the decided
// last-save card shows. It then removes the three tag files, whatever it found.
func compareRoundTags(dir, uid string) {
	if uid == "" || strings.Trim(uid, "0123456789") != "" {
		return
	}
	out := filepath.Join(dir, "lastsave."+uid)
	defer func() {
		for _, w := range []string{"vault", "de", "media"} {
			os.Remove(roundTagFile(out, w))
		}
	}()
	v, ok := readRoundTag(roundTagFile(out, "vault"))
	if !ok {
		return
	}
	var add, words []string
	for _, w := range roundTagCompared {
		if t, ok := readRoundTag(roundTagFile(out, w)); ok && t != v {
			add = append(add, w+"=round")
			words = append(words, w)
		}
	}
	if len(add) == 0 {
		return
	}
	fmt.Fprintf(os.Stderr, "[logind] sign-in: scopes from different saves: %s\n", strings.Join(words, " "))
	have := lastSaveLine(dir, uid)
	parts := roundPartsUnion(have, add)
	if !roundPartsOK(parts) || parts == have {
		return
	}
	ts := lastSaveStamp(dir, uid)
	if ts == "" {
		ts = strconv.FormatInt(time.Now().Unix(), 10)
	}
	if publishReceiptFile(out, []byte("v=1 unsaved="+parts+" t="+ts+"\n")) != nil || lastSaveLine(dir, uid) != parts {
		fmt.Fprintln(os.Stderr, "[logind] sign-in: the different-saves note was not written (NWP-20261217-06)")
	}
}
