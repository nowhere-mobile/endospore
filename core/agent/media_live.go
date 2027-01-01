package main

// NWP-20261223-08: ANOTHER HANDSET'S LIVE SESSION KEEPS THE #MEDIA HEAD IT RESTORED.
//
// Both #media releases (seal_prune_release.go: the #media vault's at its seal, and the bare-shaped one at a due bare
// seal) keep the head THIS phone's live session restored (sealPruneMediaRestored, NWP-20261220-02). With two phones
// signed into one profile, handset A's release could still free the head handset B's live session restored: A's
// login roster names only A's head, and B's after-gate carry then read B's restored manifest as load=3, refused every
// #media seal and could not sign out (docs/backlog.md section B, the row "Across two signed-in handsets, one
// handset's `#media` release can free the head the OTHER handset's live session restored").
//
// THE DESIGN (engineering, inside decided rules). Phones never talk to each other (docs/product-decisions.md,
// 2026-11-17, "two phones on one profile, the design questions (six answers), and N phones, not two", answer 7), and
// the knowledge rides the head every phone already reads (docs/multi-device-convergence.md §7.2, D1, "no new
// channel"). A phone cannot learn another handset's sessions, but every #media writer reads the current head and
// every #media release reads a head. So:
//
//   - A session that SEES another handset publishing lists the head it restored in the #media manifest it seals:
//     chunkManifest.Live, one mediaLive entry {H: the login roster's head, S: this session's tag, D: the unix day of
//     its last refresh}. The signal is the head this seal read differing from the restore receipt (the head this
//     session restored or last published), so a single phone never lists anything and its manifest stays
//     byte-identical (Live is omitempty).
//   - Every #media writer carries the list (mediaLiveNext): the others' entries unchanged, an entry not refreshed for
//     more than mediaLiveDays dropped. A session with an entry refreshes it at most once a day, and the sign-out seal
//     removes it.
//   - Each #media release keeps every listed head that is not expired and not its own (sealPruneMediaLive): the head
//     blob, the manifest it names (rosterManifest) and every chunk and deferred chunk, read strictly. A listed head
//     that cannot be read releases none of the #media records.
//
// The list is inside the DK-sealed manifest, so the store learns nothing new; no new store object is written. The
// session tag is 16 random hex digits in a file beside the login roster (mediaLiveTagFile): the restore-receipts
// directory of the state tmpfs, so it parks, restores and dies with the receipts and needs no threat-model row, as
// release_gen.go's header says of .scopedrop. No log line names a head or a tag: counts only.
//
// A CHANGED LIST REFUSES THE NO-CHANGE EXIT. The #media no-change exit (media_nochange.go) returns before the manifest
// exists and publishes nothing, so it refuses with "live-list" when the list this push would publish differs from the
// stored head's (mediaLiveSame): a sign-out seal whose session holds an entry reaches the manifest and drops it, an
// entry a day old is refreshed at most once a day, and an expired entry drops. A single phone lists nothing, so its
// idle pushes still end after the walk.
//
// RESIDUALS, stated rather than implied:
//   - The window: another handset's release between that handset's publish and this session's first #media seal
//     after it (the seal that sees the head move and lists) can still free this session's restored head. Since
//     NWP-20270107-20 that no longer stops this session: the sign-in keeps the head's sealed list in RAM
//     (roster_copy.go), and the carry, the lander and the folder delete read it. The cost is storage: once this
//     session lists a head the store has lost, sealPruneMediaLive cannot read it, so the other handset's #media
//     release frees nothing until this session signs out or mediaLiveDays pass.
//   - A writer on an older image drops Live; the listing session's next full seal re-adds it (the head moved). An
//     older image's release ignores Live.
//   - A session with no #media seal for more than mediaLiveDays (a phone left signed in offline) loses its
//     entry, so another handset's release can free its head again. That is the bound's cost: a phone that died
//     signed in must not pin chunks forever.
//   - A session whose tag cannot be read or made lists nothing and refreshes nothing (it carries the others'
//     entries): it has the single-phone protection only, until a later seal obtains its tag.

import (
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// mediaLive is one live session's entry in a #media manifest's Live list.
type mediaLive struct {
	H string `json:"h"` // the head the session restored, as its login roster records it (loginRosterHead)
	S string `json:"s"` // the session tag: 16 lowercase hex digits (mediaLiveTag)
	D int64  `json:"d"` // the unix day of the entry's last refresh
}

// mediaLiveDays is the most days an entry lives without a refresh. A var so a test can change it.
var mediaLiveDays int64 = 7

// mediaLiveNow is the clock the list reads. A var so a test can age an entry.
var mediaLiveNow = time.Now

// mediaLiveDay is t's unix day.
func mediaLiveDay(t time.Time) int64 { return t.Unix() / 86400 }

// mediaLiveFresh: an entry refreshed on day d is still listed on day today. Pure.
func mediaLiveFresh(d, today int64) bool { return today-d <= mediaLiveDays }

// mediaLiveValid: a well-formed entry. A malformed one is never carried: its head could not be read, and it would
// stop every #media release for mediaLiveDays. Pure.
func mediaLiveValid(e mediaLive) bool {
	return len(e.S) == 16 && isLowerHex(e.S) && isContentHash(e.H)
}

// mediaLiveNext is the Live list a #media seal publishes. Every valid entry of old refreshed within mediaLiveDays is
// carried, except own.S's; then, unless signOut, own is added when old held own.S or signal is set: its old day is
// kept while that is less than a day old, else it is today. own with an invalid tag or head adds nothing (a tag that
// could not be read). The result is sorted by S; nothing changed gives an identical list, and an empty one is nil, so
// a single phone's idle seal publishes the manifest it published before. Pure.
func mediaLiveNext(old []mediaLive, own mediaLive, signal, signOut bool, today int64) []mediaLive {
	var out []mediaLive
	var mine *mediaLive
	ownOK := mediaLiveValid(own)
	for _, e := range old {
		if ownOK && e.S == own.S {
			m := e
			mine = &m
			continue
		}
		if mediaLiveValid(e) && mediaLiveFresh(e.D, today) {
			out = append(out, e)
		}
	}
	if ownOK && !signOut && (mine != nil || signal) {
		d := today
		if mine != nil && today-mine.D < 1 {
			d = mine.D
		}
		out = append(out, mediaLive{H: own.H, S: own.S, D: d})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].S < out[j].S })
	return out
}

// mediaLiveSame: a and b are the same list, entry for entry. Pure.
func mediaLiveSame(a, b []mediaLive) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// mediaLiveTagFile is the session tag's file: beside the login roster, in the restore-receipts directory, or "" when
// receipts are not in use.
func mediaLiveTagFile(rcptRef string) string {
	f := loginRosterFile(rcptRef)
	if f == "" {
		return ""
	}
	return filepath.Join(filepath.Dir(f), "live."+rcptRef)
}

var errMediaLiveTag = errors.New("no session tag")

// mediaLiveTagRead is the session tag, or "" when there is none or it is not 16 lowercase hex digits.
func mediaLiveTagRead(rcptRef string) string {
	f := mediaLiveTagFile(rcptRef)
	if f == "" {
		return ""
	}
	b, err := os.ReadFile(f)
	if err != nil {
		return ""
	}
	s := strings.TrimSpace(string(b))
	if len(s) != 16 || !isLowerHex(s) {
		return ""
	}
	return s
}

// mediaLiveTag is this session's tag: read, or made once (8 random bytes, temp + rename, 0600) when the file is
// absent. A file that holds anything but a tag is an error and is left as it is, so one session never has two tags.
// The directory is never created: it exists while the login roster does.
func mediaLiveTag(rcptRef string) (string, error) {
	f := mediaLiveTagFile(rcptRef)
	if f == "" {
		return "", errMediaLiveTag
	}
	if _, err := os.Stat(f); err == nil {
		if s := mediaLiveTagRead(rcptRef); s != "" {
			return s, nil
		}
		return "", errMediaLiveTag
	} else if !os.IsNotExist(err) {
		return "", err
	}
	var raw [8]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", err
	}
	s := hex.EncodeToString(raw[:])
	tmp, err := os.CreateTemp(filepath.Dir(f), ".live-")
	if err != nil {
		return "", err
	}
	_, werr := tmp.WriteString(s + "\n")
	cerr := tmp.Close()
	if werr != nil || cerr != nil {
		os.Remove(tmp.Name())
		return "", errMediaLiveTag
	}
	if err := os.Chmod(tmp.Name(), 0o600); err != nil {
		os.Remove(tmp.Name())
		return "", err
	}
	if err := os.Rename(tmp.Name(), f); err != nil {
		os.Remove(tmp.Name())
		return "", err
	}
	return s, nil
}

// mediaLiveTagLine is the one line a seal prints when its tag cannot be read or made: no tag, head, path or error.
const mediaLiveTagLine = "push: #media live session tag unavailable\n"

// mediaLivePush is the Live list a #media seal of rcptRef publishes over old (the Live of the head it read, whose value
// is head). With no login roster, or the loginRosterNone sentinel, there is nothing to list: the others' entries are
// carried. signal: head is not the restore receipt's head, so another handset published since this session's
// restore or its last confirmed publish. signOut is the sign-out seal (signOutSeal). A tag that cannot be read or made
// prints mediaLiveTagLine and carries the others' entries; the seal goes on.
func mediaLivePush(rcptRef, head string, old []mediaLive, signOut bool) []mediaLive {
	today := mediaLiveDay(mediaLiveNow())
	rh := loginRosterHead(rcptRef)
	if rh == "" || rh == loginRosterNone {
		return mediaLiveNext(old, mediaLive{}, false, true, today)
	}
	tag, err := mediaLiveTag(rcptRef)
	if err != nil {
		fmt.Print(mediaLiveTagLine)
		return mediaLiveNext(old, mediaLive{}, false, true, today)
	}
	signal := head != "" && head != restoreReceiptHead(rcptRef)
	return mediaLiveNext(old, mediaLive{H: rh, S: tag, D: today}, signal, signOut, today)
}

// mediaLiveOf is the Live list of the #media manifest manifestHash, read strictly: a manifest that cannot be fetched,
// opened or parsed is an error; a non-CDC one lists nothing.
func mediaLiveOf(base string, dk []byte, manifestHash string) ([]mediaLive, error) {
	m, ml := classifyManifestLoad(base, dk, manifestHash)
	switch ml {
	case mlOK:
		return m.Live, nil
	case mlNotCDC:
		return nil, nil
	}
	return nil, errManifestUnreadable
}

// errMediaLiveUnreadable is a listed head that could not be read: the release frees none of the #media records.
var errMediaLiveUnreadable = errors.New("another session's head could not be read")

// mediaLiveReleaseErr carries the count of #media records the vault arm keeps for errMediaLiveUnreadable.
type mediaLiveReleaseErr struct{ n int }

func (e *mediaLiveReleaseErr) Error() string { return errMediaLiveUnreadable.Error() }
func (e *mediaLiveReleaseErr) Unwrap() error { return errMediaLiveUnreadable }

// mediaLiveWhy is the skip reason for an unreadable listed head: n #media records kept. Counts only.
func mediaLiveWhy(n int) string {
	return fmt.Sprintf("another session's head could not be read (%d kept)", n)
}

// sealPruneMediaLive is every blob key of the heads other live sessions listed: for each entry of live refreshed
// within mediaLiveDays of today whose tag is not ownTag (this phone keeps its own restored head through
// sealPruneMediaRestored), the head's blob and, through manifestBlobsStrict, the manifest it names (rosterManifest)
// and every chunk and deferred chunk. dk is the #media key. A read that fails, or any panic: (nil,
// errMediaLiveUnreadable), the panic value dropped (it can name a blob). A keep of one or more heads prints one
// line with their count, never a head or a tag.
func sealPruneMediaLive(base string, dk []byte, live []mediaLive, ownTag string, today int64) (set map[string]bool, err error) {
	defer func() {
		if r := recover(); r != nil {
			set, err = nil, errMediaLiveUnreadable
		}
	}()
	set = map[string]bool{}
	heads := map[string]bool{}
	for _, e := range live {
		if !mediaLiveFresh(e.D, today) || e.S == ownTag {
			continue
		}
		if !isContentHash(e.H) {
			return nil, errMediaLiveUnreadable
		}
		if heads[e.H] {
			continue
		}
		set["blob/"+e.H] = true
		if err := manifestBlobsStrict(base, dk, rosterManifest(base, e.H), set); err != nil {
			return nil, errMediaLiveUnreadable
		}
		heads[e.H] = true
	}
	if len(heads) > 0 {
		fmt.Printf("push: #media release kept %d other session head(s)\n", len(heads))
	}
	return set, nil
}
