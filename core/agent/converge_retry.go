package main

// NWP-20261211-01 (slice 1c of docs/multi-device-convergence.md, §9.4 and §5.3, the 1c row of §10): THE RETRY, behind
// NOWHERE_CONVERGE=1. Decisions: docs/product-decisions.md, 2026-10-20 ("two phones on one profile merge what can be
// merged record by record ..."), and 2026-11-17 ("two phones on one profile, the design questions (six answers), and N
// phones, not two", answer 7; "seven answers to harvest 69", item 2).
//
// THE PROBLEM. Slice 1b takes its verdicts against the head it read, and the stale-publish check (seal_cas.go) refuses
// the PUT when that head moved while the seal was in flight. With N phones on one profile that refusal is the common
// case: every phone but the first to publish is refused, and its change waits for the next interval, where it can be
// refused again.
//
// THE RETRY (§9.4). A converge round whose ONLY refusal is the stale-publish check on THIS scope's head re-reads the
// head and re-runs the verdict and the manifest, nothing else: the base and the local digests the walk took are kept,
// nothing is walked again and no chunk is uploaded again. A unit the re-read head moved takes the remote side and is
// carried by hash from that head; every other unit keeps the chunks the first flush already landed. At most
// convergeRetries retries, each after a randomised backoff, and the in-flight check is re-armed on the re-read head
// before every PUT, never weakened. A stop request ends the loop, and so does any PUT refusal or failure that is not
// the stale-publish check (a fence, a guard, a failed upload): only a stale refusal starts another attempt. A re-read
// head that is absent (deleted on another phone) or a deleted profile is never retried over. After the last refusal
// the refusal stands as it is: main exits exitSealRefused and roamd keeps its path.
//
// WHAT THE RE-READ HEAD KEEPS. The claims and labels (bare vault) are rebuilt by the seal's own rules over the re-read
// head, and its Gone map is merged three ways, so a retry never drops the winner's live claim or tombstone. #apps
// takes its verdict per app three ways (convergeRetakeApps). An app the re-read head no longer names is deleted only
// when its Gone names it; absence alone keeps the walked copy (§9.1). The package index is one file-aligned region: a
// merge equal to one side's index reuses that side's region, and any other merge seals one new index region.
//
// THE BASE (§5.3). The publish path's base advances only when a strict read of the head, after the flush, returns
// exactly the value this round wrote (convergeReadBack). A lost PUT race leaves the base unadvanced, so the change is
// published next round. The sign-in (restore) base write is unchanged.
//
// COST. A landed retry leases one more manifest blob (and, for a vault-shaped head, its vault blob) and the head
// pointer (and the vault's recovery pointer when it has one). It leases no data chunk: each one it names landed in the
// first flush or is carried from the re-read head. The merged package index is part of the manifest (the moderator's
// ruling on items 2 and 4, RF-007): an #apps merge whose index matches neither side seals the merged manifest.tsv (one
// small region, usually one chunk) once, in the retry bracket, and leases it there.
// TestConvergeRetryUploadsOnlyIndexChunks pins that the bracket leases nothing else.
//
// PRIVACY. One log line per push that retried: counts and fixed words only.

import (
	"archive/tar"
	"bytes"
	"encoding/json"
	"fmt"
	"math/rand"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// convergeRetries is the number of retries after the first refusal (§9.4).
const convergeRetries = 3

var (
	// convergeSleep and convergeRand are the backoff's clock and random source; tests replace them.
	convergeSleep = time.Sleep
	convergeRand  = rand.Float64
	// convergeReadBackHook is test-only: run between the PUT and the read-back of the head.
	convergeReadBackHook func()
	// convergeRetryPutHook is test-only: run after a retry's verdicts are taken, before its PUT.
	convergeRetryPutHook func()
)

// convergeBackoff is the wait before attempt k (1..convergeRetries): uniform in [250 ms, 1000 ms) times k.
func convergeBackoff(k int) time.Duration {
	ms := (250 + 750*convergeRand()) * float64(k)
	return time.Duration(ms * float64(time.Millisecond))
}

// convergeRetryOps are the three steps of one attempt, so the model test drives the same loop.
type convergeRetryOps struct {
	stop  func() bool                                       // a stop request: the loop ends before the next attempt
	read  func() (head string, m chunkManifest, ok bool)    // re-read the head
	build func(head string, m chunkManifest) (string, bool) // re-take the verdicts and assemble; "" = nothing to put
	put   func(head, val string) convergePut                // re-arm the in-flight check on head and publish val
}

// convergePut is what one PUT did. Only a stale refusal starts another attempt (item 1): a fence, a guard, a stop or
// a failed upload ends the loop with the refusal as it stands.
type convergePut int

const (
	cpLanded   convergePut = iota // the head is this attempt's
	cpStale                       // the stale-publish check refused it: the head moved again
	cpTerminal                    // any other refusal or failure: no further attempt
)

// convergeRetryResult is what the loop did.
type convergeRetryResult struct {
	attempts int
	landed   bool
	stopped  bool
	val      string
}

// convergeRetryLoop runs at most convergeRetries attempts.
func convergeRetryLoop(ops convergeRetryOps) convergeRetryResult {
	var res convergeRetryResult
	for k := 1; k <= convergeRetries; k++ {
		if ops.stop() {
			res.stopped = true
			return res
		}
		convergeSleep(convergeBackoff(k))
		if ops.stop() {
			res.stopped = true
			return res
		}
		res.attempts = k
		head, m, ok := ops.read()
		if !ok {
			return res
		}
		val, ok := ops.build(head, m)
		if !ok {
			return res
		}
		switch ops.put(head, val) {
		case cpLanded:
			res.landed, res.val = true, val
			return res
		case cpTerminal:
			return res
		}
	}
	return res
}

// convergeRetaken is one re-taken verdict over a re-read head.
type convergeRetaken struct {
	m       chunkManifest     // the re-assembled manifest
	flip    map[string]bool   // units that now take the remote side and did not in the walked manifest
	discard map[string]bool   // flipped units this phone changed: lost
	pin     map[string]bool   // flipped units whose live copy differs from the stored one
	won     map[string]string // the re-read head's PkgBy: a discard's winner on the discard list
}

// convergeRetake is the verdict of slice 1b (convergeMoved against the kept base, plus the pins) re-taken over a
// re-read head, and the manifest re-assembled from the walked one: each flipped unit's walked span is dropped and the
// re-read head's span is carried by hash before the footer. bsum and local are the base and the local digests the
// walk took; own is the plan's own units (NWP-20261228-01), which never take the remote side. ok is false when a unit
// cannot be separated or carried; the refusal then stands.
func convergeRetake(bsum, local map[string]string, pinned, own map[string]bool, walked, remote chunkManifest) (convergeRetaken, bool) {
	return (&convergePlan{bsum: bsum, own: own}).retakeUnits(local, pinned, walked, remote)
}

// retakeUnits is convergeRetake with the plan's own reading of a change (changedHere: the wake, the unfetched apps, the
// apps already behind and judged).
func (p *convergePlan) retakeUnits(local map[string]string, pinned map[string]bool, walked, remote chunkManifest) (convergeRetaken, bool) {
	out := convergeRetaken{m: walked, flip: map[string]bool{}, discard: map[string]bool{}, pin: map[string]bool{}}
	rs, ok := pkgSumOf(remote)
	if !ok {
		if len(remote.Chunks) != 0 {
			return out, false
		}
		rs = map[string]string{}
	}
	ws, ok := pkgSumOf(walked)
	if !ok || len(walked.Chunks) == 0 {
		return out, false
	}
	base := p.from
	base.Sum = p.bsum
	var opened map[string]bool
	if p.fresh {
		opened = p.opened
	}
	side := base.movedFor(remote, rs, opened, p.pinned)
	for _, from := range []map[string]bool{pinned, p.carry} {
		for u := range from { // a carried unit was not changed here: the re-read head's copy counts, one put back included
			if _, has := rs[u]; has {
				side[u] = true
			}
		}
	}
	for u := range p.own {
		delete(side, u) // NWP-20261228-01: this phone's own unit keeps its walked span (the plan's set, read once)
	}
	for u := range side {
		if wd, has := ws[u]; !has || wd != rs[u] {
			out.flip[u] = true
		}
	}
	if len(out.flip) == 0 {
		return out, true
	}
	n := len(walked.Chunks)
	drop := map[int]bool{}
	for u := range out.flip {
		if u == "" || u == chooserPkg {
			return out, false
		}
		if _, has := walked.PkgSpan[u]; has {
			if _, _, ok := pkgSpanChunks(walked, u); !ok {
				return out, false
			}
			for _, r := range walked.PkgSpan[u] {
				for i := r[0]; i < r[1]; i++ {
					drop[i] = true
				}
			}
		} else if _, has := ws[u]; has {
			return out, false // a digest with no span of its own: the unit cannot be separated
		}
		for rel := range walked.Deferred {
			if attrPkgForRel(rel) == u {
				return out, false
			}
		}
		if _, _, ok := pkgSpanChunks(remote, u); !ok {
			return out, false
		}
	}
	if drop[n-1] {
		return out, false // the footer is never a unit's
	}
	hasSizes := len(walked.Sizes) == n
	newIdx := make([]int, n)
	chunks := make([]string, 0, n)
	var sizes []int64
	for i := 0; i < n-1; i++ {
		if drop[i] {
			newIdx[i] = -1
			continue
		}
		newIdx[i] = len(chunks)
		chunks = append(chunks, walked.Chunks[i])
		if hasSizes {
			sizes = append(sizes, walked.Sizes[i])
		}
	}
	spans := map[string][][2]int{}
	for u, rr := range walked.PkgSpan {
		if out.flip[u] {
			continue
		}
		for _, r := range rr {
			if r[0] < 0 || r[1] > n-1 || r[0] >= r[1] || newIdx[r[0]] < 0 || newIdx[r[1]-1] < 0 {
				return out, false
			}
			spans[u] = append(spans[u], [2]int{newIdx[r[0]], newIdx[r[1]-1] + 1})
		}
	}
	names := make([]string, 0, len(out.flip))
	for u := range out.flip {
		names = append(names, u)
	}
	sort.Strings(names)
	for _, u := range names {
		c, z, _ := pkgSpanChunks(remote, u)
		start := len(chunks)
		chunks = append(chunks, c...)
		if hasSizes {
			if len(z) != len(c) {
				return out, false
			}
			sizes = append(sizes, z...)
		}
		spans[u] = [][2]int{{start, len(chunks)}}
	}
	chunks = append(chunks, walked.Chunks[n-1])
	if hasSizes {
		sizes = append(sizes, walked.Sizes[n-1])
	}
	m := walked
	m.Chunks, m.Sizes, m.PkgSpan = chunks, sizes, spans
	m.PkgSum = make(map[string]string, len(ws))
	for u, d := range ws {
		m.PkgSum[u] = d
	}
	m.Pkg = make(map[string]int64, len(walked.Pkg))
	for u, b := range walked.Pkg {
		m.Pkg[u] = b
	}
	for u := range out.flip {
		m.PkgSum[u] = rs[u]
		delete(m.Pkg, u)
		if b := remote.Pkg[u]; b > 0 {
			m.Pkg[u] = b
		}
	}
	if len(m.Pkg) == 0 {
		m.Pkg = nil
	}
	// NWP-20261211-02's winner field: a flipped unit's winner is the re-read head's, even when the walked
	// manifest has no labels at all (an older head, or an unchanged walk); a unit that does not flip keeps its own.
	var by map[string]string
	if walked.PkgBy != nil {
		by = make(map[string]string, len(walked.PkgBy))
		for u, w := range walked.PkgBy {
			by[u] = w
		}
	}
	for u := range out.flip {
		delete(by, u)
		if w, has := remote.PkgBy[u]; has {
			if by == nil {
				by = map[string]string{}
			}
			by[u] = w
		}
	}
	m.PkgBy = by
	out.m = m
	for u := range out.flip {
		ld, inL := local[u]
		if inL && ld == rs[u] {
			continue
		}
		if p.unf[u] {
			continue // never fetched to this phone: no copy of it lies here, so it is not behind
		}
		out.pin[u] = true
		if local != nil && p.changedHere(u, ld, inL) {
			out.discard[u] = true
		}
	}
	return out, true
}

// convergePublished is this round's record of the units each scope's confirmed head holds with the local digest.
// A scope enters it only after the read-back showed the head this push wrote (§5.3): a planned or refused publish
// never does. It is the evidence a retry's `skewed` count reads.
type convergePublished struct {
	V     int                 `json:"v"`
	Local map[string][]string `json:"local"` // scope ("" = vault) -> units published with the local digest
}

func convergePublishedFile(bare, pass, round string) string {
	d := convergeDir()
	if d == "" || round == "" {
		return ""
	}
	return filepath.Join(d, "published", convergeKey(convergeSessionKey(bare, pass), round))
}

// convergeNotePublished records, after a confirmed publish of scope, the units its head m holds with the local
// digest the walk took.
func convergeNotePublished(bare, pass, scope string, local map[string]string, m chunkManifest) {
	f := convergePublishedFile(bare, pass, envRound())
	if f == "" {
		return
	}
	var r convergePublished
	if !convergeRead(f, &r) || r.V != 1 {
		r = convergePublished{V: 1}
	}
	if r.Local == nil {
		r.Local = map[string][]string{}
	}
	us := []string{}
	for u, d := range local {
		if pd, ok := m.PkgSum[u]; ok && pd == d {
			us = append(us, u)
		}
	}
	sort.Strings(us)
	r.Local[scope] = us
	if convergeWrite(f, r) != nil {
		fmt.Println("converge: the published record was not updated (NWP-20261211-01)")
	}
}

// convergePublishedLocal is the set of units an earlier confirmed publish of another scope of this round holds as
// local.
func convergePublishedLocal(bare, pass, scope string) map[string]bool {
	out := map[string]bool{}
	f := convergePublishedFile(bare, pass, envRound())
	var r convergePublished
	if f == "" || !convergeRead(f, &r) || r.V != 1 {
		return out
	}
	for s, us := range r.Local {
		if s == scope {
			continue
		}
		for _, u := range us {
			out[u] = true
		}
	}
	return out
}

// convergeRoundAddRemote adds the units a retry flipped to this round's record, so the later scopes of the round take
// the remote side too. It returns the units an earlier scope of the round already published as local (skewed): the
// pin heals them next round. Only a confirmed publish counts (convergeNotePublished); a planned one does not.
func convergeRoundAddRemote(bare, pass, scope string, flip map[string]bool) int {
	f := convergeRoundFile(bare, pass, envRound())
	var r convergeRound
	if f == "" || !convergeRead(f, &r) || r.V != 1 {
		return 0
	}
	in := map[string]bool{}
	for _, u := range r.Remote {
		in[u] = true
	}
	pub := convergePublishedLocal(bare, pass, scope)
	skewed := 0
	for u := range flip {
		if in[u] {
			continue
		}
		if pub[u] {
			skewed++ // an earlier scope of this round published it as local, confirmed by its read-back
		}
		in[u] = true
		r.Remote = append(r.Remote, u)
	}
	sort.Strings(r.Remote)
	if convergeWrite(f, r) != nil {
		fmt.Println("converge: the round record was not updated by a retry (NWP-20261211-01)")
	}
	return skewed
}

// convergeReadBack advances the base of rcptRef to val only when a strict read of the head key hk returns exactly
// val (§5.3). Any other value or a read error leaves the base as it is. confirmed: the store shows the head this push
// wrote. A base that cannot be written stays when the sent record can bring it up at the next save (convergeOwnWork);
// without that record it is removed: none takes today's path, and an older one would read this phone's own save as another
// phone's.
func convergeReadBack(base, hk, rcptRef, val string, m chunkManifest, local map[string]string) (confirmed, advanced bool) {
	if convergeReadBackHook != nil {
		convergeReadBackHook()
	}
	var got []byte
	var ok bool
	if err := recovered(func() { got, ok = getRefBytesStrict(base, strings.TrimPrefix(hk, "ref/")) }); err != nil || !ok || string(got) != val {
		fmt.Println("converge: base-held -- the head read back is not the one this push wrote (NWP-20261211-01)")
		return false, false
	}
	f := convergeBaseFile(rcptRef)
	if f == "" {
		return true, true
	}
	if convergeWrite(f, convergeBaseOf(rcptRef, val, m, local)) == nil {
		os.Remove(convergeSentFile(rcptRef))
		return true, true
	}
	var s convergeSent
	if convergeRead(convergeSentFile(rcptRef), &s) && s.V == 1 && s.Base.Head == val {
		fmt.Println("converge: a base was not written; the next save brings it up (NWP-20261224-56)")
		return true, false
	}
	os.Remove(f)
	fmt.Println("converge: a base was not written; that scope takes today's path (NWP-20261209-03)")
	return true, false
}

// convergeRun is what pushProfile's tail hands the deferred retry step: everything the retry needs from the walk.
type convergeRun struct {
	base, profile, pass, rcptRef string
	dk                           []byte
	plan                         *convergePlan
	local                        map[string]string // the local digests the walk took (convergeLocalSums)
	walked                       chunkManifest     // the manifest the first attempt published
	old                          chunkManifest     // the stored manifest the walk read
	val                          string            // the head value the first attempt wrote
	vault                        bool              // a vault-shaped head: rebuilt from the re-read vault
	landed                       *chunkManifest    // NWP-20270102-20: the manifest a landed retry published, else nil
	asks                         map[string]int64  // NWP-20270102-20: the local release asks the seal read (bare vault), unfiltered
	signout                      *signoutSample    // NWP-20270107-06: this phone's whole-save sample the seal read (bare vault), or nil
	own                          bool              // the head the retry re-read is one of this session's own pushes (ownHead)
	built                        convergeRetaken   // what this push assembled last: the walked manifest, then each attempt's
}

// retake is this scope's verdict over a re-read head: the unit verdicts (convergeRetake for the data scopes,
// convergeRetakeApps for #apps), then the head's shared records rebuilt over the re-read head (convergeRetakeShared).
func (c *convergeRun) retake(rm chunkManifest) (convergeRetaken, bool) {
	if c.own {
		// Nothing in that head is another phone's change, and what this push assembled last was made on a newer head than
		// the late save read: it goes on top whole, with the changes of the other phones it already took. What it lost was
		// told and pinned when it was assembled.
		rt := c.built
		rt.discard, rt.pin = nil, nil
		return rt, true
	}
	if len(c.plan.unk) > 0 {
		// NWP-20261225-12: the round could not judge a unit (no digest), and convergeMoved reads a unit absent from
		// the base as moved: a retry would take a verdict on it. The refusal stands.
		return convergeRetaken{}, false
	}
	var rt convergeRetaken
	var ok bool
	if c.plan.scope == "#apps" {
		rt, ok = convergeRetakeApps(c.old, c.walked, rm, c.sealIndex)
	} else {
		// NWP-20261230-21: another phone's own unit in the re-read head takes that head's copy whatever the base says
		// (a copy returned to the base digest included), so it joins the pinned set convergeRetake always flips from.
		oth := convergeOtherOwn(rm, c.plan.own)
		side := c.plan.pinned
		if len(oth) > 0 {
			side = make(map[string]bool, len(c.plan.pinned)+len(oth))
			for u := range c.plan.pinned {
				side[u] = true
			}
			for u := range oth {
				side[u] = true
			}
		}
		rt, ok = c.plan.retakeUnits(c.local, side, c.walked, rm)
		if ok {
			convergeRetakeOther(&rt, c.plan.own, rm)
		}
	}
	if !ok {
		return rt, false
	}
	rt.won = rm.PkgBy
	unit, now := deviceUnitID(), time.Now().Unix()
	rt.m = convergeRetakeShared(c.plan.scope, c.old, rt.m, rm, unit, deviceLabel(), now)
	rt.m.Asks = convergeRetakeAsks(c.plan.scope, rm, rt.m.Claims, unit, c.asks, now)
	rt.m.SignOuts = convergeRetakeSignouts(c.plan.scope, rm, c.signout)
	return rt, true
}

// convergeRetakeOther applies the header's ANOTHER PHONE'S OWN UNITS of converge.go (NWP-20261230-21) to a retake: a
// flipped unit the re-read head names as another phone's own is carried from that head as any flip, but it is never a
// discard or a pin. The re-assembled head names each unit it publishes that the re-read head names as another phone's
// own under that phone's label, flipped or not (review RF-003: equal bytes can carry an ownership entry the walked
// head did not have). Any other flipped unit loses the walked head's entry (its copy is now the re-read head's).
// rt.m's PkgOwn is a new map when it changes.
func convergeRetakeOther(rt *convergeRetaken, own map[string]bool, rm chunkManifest) {
	oth := convergeOtherOwn(rm, own)
	pub, _ := pkgSumOf(rt.m)
	var hit []string // another phone's own units this head publishes
	for u := range oth {
		if _, has := pub[u]; has || rt.flip[u] {
			hit = append(hit, u)
		}
	}
	named := false
	for _, us := range rt.m.PkgOwn {
		for _, u := range us {
			named = named || rt.flip[u]
		}
	}
	if len(hit) == 0 && !named {
		return
	}
	for _, u := range hit {
		delete(rt.discard, u)
		delete(rt.pin, u)
	}
	po := map[string][]string{}
	for l, us := range rt.m.PkgOwn {
		for _, u := range us {
			if !rt.flip[u] && oth[u] == "" {
				po[l] = append(po[l], u)
			}
		}
	}
	for _, u := range hit {
		po[oth[u]] = append(po[oth[u]], u)
	}
	for l := range po {
		sort.Strings(po[l])
	}
	if len(po) == 0 {
		po = nil
	}
	rt.m.PkgOwn = po
}

// convergeRetakeShared rebuilds the records the walked manifest took from the head the walk read, over the re-read
// head, so a retry never reverts what the winner published there:
//   - Claims and Labels (bare vault only, where the seal writes them): by the seal's own rules, claimsToPublish and
//     labelsToPublish, from the re-read head's maps and the claims this unit held in the walked manifest. Another
//     unit's live claim and its label survive; this unit's claims are refreshed. Asks are rebuilt beside this
//     function, by convergeRetakeAsks, and SignOuts by convergeRetakeSignouts.
//   - Gone: a three-way merge. The re-read head's map, plus every entry this push added or changed, minus every
//     entry this push dropped, each against the head the walk read.
//
// m is never modified in place: the maps are new.
func convergeRetakeShared(scope string, old, m, rm chunkManifest, unit, label string, now int64) chunkManifest {
	if scope == "" {
		var held []string
		for pkg, cl := range m.Claims {
			if cl.Unit == unit {
				held = append(held, pkg)
			}
		}
		sort.Strings(held)
		m.Claims, _ = claimsToPublish(rm.Claims, unit, held, now)
		m.Labels = labelsToPublish(rm.Labels, m.Claims, unit, label)
	}
	if m.Gone != nil || old.Gone != nil || rm.Gone != nil {
		gone := map[string]int64{}
		for u, t := range rm.Gone {
			gone[u] = t
		}
		for u, t := range m.Gone {
			if ot, had := old.Gone[u]; !had || ot != t {
				gone[u] = t
			}
		}
		for u := range old.Gone {
			if _, kept := m.Gone[u]; !kept {
				delete(gone, u)
			}
		}
		if len(gone) == 0 {
			gone = nil
		}
		m.Gone = gone
	}
	return m
}

// convergeRetakeAsks rebuilds the release requests (NWP-20270102-20) over the re-read head rm by the seal's own rule,
// releaseReqsToPublish: another unit's live request in rm survives, and this unit's are rebuilt from asks, the local
// list the seal parsed, against claims, the claims the retry publishes. It never starts from the walked manifest's
// requests: the first attempt filtered those against the head it read, so an ask that lost to another unit's request
// there (first asker wins) would stay lost after that unit withdrew. A scoped push publishes none (the one home).
func convergeRetakeAsks(scope string, rm chunkManifest, claims map[string]appClaim, unit string, asks map[string]int64, now int64) map[string]releaseReq {
	if scope != "" {
		return nil
	}
	return releaseReqsToPublish(rm.Asks, unit, asks, claims, now)
}

// convergeRetakeSignouts rebuilds the whole-save times (NWP-20270107-06) over the re-read head rm by the seal's own rule,
// signoutsToPublish: another phone's entry in rm survives, and own, the sample the seal read, stands for this phone. It
// never starts from the walked manifest's list, which holds the head the first attempt read. A scoped push carries rm's
// list unchanged, as its seal carries the list of the head it read.
func convergeRetakeSignouts(scope string, rm chunkManifest, own *signoutSample) []signoutSample {
	if scope != "" {
		return rm.SignOuts
	}
	out, _ := signoutsToPublish(rm.SignOuts, own)
	return out
}

// convergeSameLines reports whether two package indexes hold the same lines.
func convergeSameLines(a, b map[string]string) bool {
	if len(a) != len(b) {
		return false
	}
	for u, l := range a {
		if bl, has := b[u]; !has || bl != l {
			return false
		}
	}
	return true
}

// convergeIndexFile is the bytes of a package index (manifest.tsv) holding exactly these lines, one per package in
// package order, each ending in a newline, as roamd writes it.
func convergeIndexFile(lines map[string]string) []byte {
	pkgs := make([]string, 0, len(lines))
	for u := range lines {
		pkgs = append(pkgs, u)
	}
	sort.Strings(pkgs)
	var b []byte
	for _, u := range pkgs {
		b = append(append(b, lines[u]...), '\n')
	}
	return b
}

// sealIndex seals a merged package index as one file-aligned region, the shape the walk gives every #apps file: the
// tar entry (the walked region's mode and mtime, ownership normalised), split by cdcSplit, each chunk sealed and
// posted as the walk's sealChunk does. It runs inside the retry's bracket, so in cap mode those chunks are leased
// there, once. sizes are the stored (sealed) sizes, as the manifest's Sizes records them.
func (c *convergeRun) sealIndex(file []byte, r essRegion) (chunks []string, sizes []int64, ok bool) {
	var tb bytes.Buffer
	tw := tar.NewWriter(&tb)
	hdr := &tar.Header{Name: appManifestRel, Typeflag: tar.TypeReg, Mode: int64(os.FileMode(r.Mode).Perm()), Size: int64(len(file)),
		ModTime: time.Unix(0, r.MT)}
	normalizeTarOwnership(hdr)
	if tw.WriteHeader(hdr) != nil {
		return nil, nil, false
	}
	if _, err := tw.Write(file); err != nil || tw.Flush() != nil {
		return nil, nil, false
	}
	compress := compressChunks()
	if err := recovered(func() {
		cdcSplit(&tb, func(ch []byte) {
			sb := seal(c.dk, packChunk(ch, compress))
			chunks = append(chunks, postBlob(c.base, sb))
			sizes = append(sizes, int64(len(sb)))
		})
	}); err != nil {
		return nil, nil, false
	}
	return chunks, sizes, len(chunks) > 0
}

// convergeRetakeApps is the #apps verdict re-taken over a re-read head, three ways per app against the head the walk
// read (old): an app the re-read head did not move keeps the walked side; an app only the re-read head moved takes
// its side; an app both moved to the same digest keeps the walked side; an app both moved apart takes the re-read
// head's side and is a discard (first wins, §9.1). Each app that takes the re-read head's side drops its walked files
// and carries the re-read head's by hash, before the footer, with its line, its deferred entries and its figure.
//
// An app the walk read and the re-read head no longer names is deleted only when the re-read head's Gone names it
// (§9.1: absence is never read as a deletion on its own); without that record the walked copy stays.
//
// The package index (manifest.tsv, one file-aligned region): when the merged lines equal the walked index it stays,
// when they equal the re-read head's its region is carried, and no chunk is uploaded (item 4). Any other merge (each
// side changed a different app's line) is sealed as one new manifest.tsv region by sealIdx, which gets the file bytes
// and the walked region's metadata and returns the region's chunks and stored sizes. A nil sealIdx, or one that fails,
// keeps the refusal, and the next round's walk publishes the change. ok is also false for any region that cannot be
// separated or carried.
func convergeRetakeApps(old, walked, rm chunkManifest, sealIdx func(file []byte, r essRegion) ([]string, []int64, bool)) (convergeRetaken, bool) {
	out := convergeRetaken{m: walked, flip: map[string]bool{}, discard: map[string]bool{}, pin: map[string]bool{}}
	osum, ws, rs := convergeAppsSums(old), convergeAppsSums(walked), convergeAppsSums(rm)
	units := map[string]bool{}
	for _, m := range []map[string]string{osum, ws, rs} {
		for u := range m {
			units[u] = true
		}
	}
	for u := range units {
		od, inO := osum[u]
		wd, inW := ws[u]
		rd, inR := rs[u]
		_, gone := rm.Gone[u]
		switch {
		case inR == inO && rd == od: // the re-read head did not move it
		case inW == inR && wd == rd: // both moved it to the same copy
		case !inR && !gone: // absent from the re-read head with no Gone: not a deletion, the walked copy stays
		case inW == inO && wd == od: // only the re-read head moved it
			out.flip[u] = true
			out.pin[u] = true
		default: // both moved it apart: the re-read head's copy landed first
			out.flip[u] = true
			out.pin[u] = true
			out.discard[u] = true
		}
	}
	if len(out.flip) == 0 {
		return out, true
	}
	n := len(walked.Chunks)
	if n == 0 {
		return out, false
	}
	// The merged index: the walked lines with each flipped app's line taken from the re-read head.
	lines := map[string]string{}
	for u, l := range walked.Apps {
		lines[u] = l
	}
	for u := range out.flip {
		delete(lines, u)
		if l, has := rm.Apps[u]; has {
			lines[u] = l
		}
	}
	idxFromRemote, idxNew := false, false
	switch {
	case convergeSameLines(lines, walked.Apps):
	case convergeSameLines(lines, rm.Apps):
		idxFromRemote = true
	default:
		idxNew = true // each side changed a different app's line: the merged index is sealed as a new region
	}
	take := map[string]bool{} // rels whose walked region leaves, and whose re-read region (if any) is carried
	for rel := range walked.Ess {
		if u := carryPkgOf(rel); out.flip[u] || ((idxFromRemote || idxNew) && rel == appManifestRel) {
			take[rel] = true
		}
	}
	var carry []string // rels carried from the re-read head
	for rel, r := range rm.Ess {
		if u := carryPkgOf(rel); out.flip[u] || (idxFromRemote && rel == appManifestRel) {
			if r.S < 0 || r.E > len(rm.Chunks) || r.E <= r.S {
				return out, false
			}
			take[rel] = true
			carry = append(carry, rel)
		}
	}
	if idxFromRemote || idxNew {
		if _, w := walked.Ess[appManifestRel]; !w {
			return out, false
		}
		if _, r := rm.Ess[appManifestRel]; !r && idxFromRemote {
			return out, false
		}
	}
	var idxChunks []string // idxNew: the merged index's region (idxReg) and its chunks
	var idxSizes []int64
	var idxReg essRegion
	if idxNew {
		if sealIdx == nil {
			return out, false
		}
		file := convergeIndexFile(lines)
		idxReg = walked.Ess[appManifestRel]
		idxReg.Size = int64(len(file))
		var ok bool
		if idxChunks, idxSizes, ok = sealIdx(file, idxReg); !ok || len(idxChunks) == 0 {
			return out, false
		}
	}
	sort.Strings(carry)
	drop := map[int]bool{}
	for rel, r := range walked.Ess {
		if !take[rel] {
			continue
		}
		if r.S < 0 || r.E > n-1 || r.E <= r.S {
			return out, false
		}
		for i := r.S; i < r.E; i++ {
			drop[i] = true
		}
	}
	for rel, r := range walked.Ess { // a kept region must not share a chunk with a dropped one
		if take[rel] {
			continue
		}
		for i := r.S; i < r.E; i++ {
			if drop[i] {
				return out, false
			}
		}
	}
	hasSizes := len(walked.Sizes) == n
	if hasSizes && len(rm.Sizes) != len(rm.Chunks) {
		return out, false
	}
	newIdx := make([]int, n)
	chunks := make([]string, 0, n)
	var sizes []int64
	for i := 0; i < n-1; i++ {
		if drop[i] {
			newIdx[i] = -1
			continue
		}
		newIdx[i] = len(chunks)
		chunks = append(chunks, walked.Chunks[i])
		if hasSizes {
			sizes = append(sizes, walked.Sizes[i])
		}
	}
	ess := map[string]essRegion{}
	for rel, r := range walked.Ess {
		if take[rel] {
			continue
		}
		if r.S < 0 || r.E > n-1 || r.E <= r.S || newIdx[r.S] < 0 || newIdx[r.E-1] < 0 {
			return out, false
		}
		r.S, r.E = newIdx[r.S], newIdx[r.E-1]+1
		ess[rel] = r
	}
	for _, rel := range carry {
		r := rm.Ess[rel]
		start := len(chunks)
		chunks = append(chunks, rm.Chunks[r.S:r.E]...)
		if hasSizes {
			sizes = append(sizes, rm.Sizes[r.S:r.E]...)
		}
		r.S, r.E = start, len(chunks)
		ess[rel] = r
	}
	if idxNew {
		if hasSizes && len(idxSizes) != len(idxChunks) {
			return out, false
		}
		r := idxReg
		r.S = len(chunks)
		chunks = append(chunks, idxChunks...)
		if hasSizes {
			sizes = append(sizes, idxSizes...)
		}
		r.E = len(chunks)
		ess[appManifestRel] = r
	}
	chunks = append(chunks, walked.Chunks[n-1])
	if hasSizes {
		sizes = append(sizes, walked.Sizes[n-1])
	}
	m := walked
	m.Chunks, m.Sizes, m.Ess = chunks, sizes, ess
	m.Apps = lines
	if len(m.Apps) == 0 {
		m.Apps = nil
	}
	m.Pkg = map[string]int64{}
	for u, b := range walked.Pkg {
		if !out.flip[u] {
			m.Pkg[u] = b
		}
	}
	for u := range out.flip {
		if b := rm.Pkg[u]; b > 0 {
			m.Pkg[u] = b
		}
	}
	if len(m.Pkg) == 0 {
		m.Pkg = nil
	}
	if walked.Deferred != nil || rm.Deferred != nil {
		def := map[string]deferredFile{}
		for rel, d := range walked.Deferred {
			if !out.flip[carryPkgOf(rel)] {
				def[rel] = d
			}
		}
		for rel, d := range rm.Deferred {
			if out.flip[carryPkgOf(rel)] {
				def[rel] = d
			}
		}
		if len(def) == 0 {
			def = nil
		}
		m.Deferred = def
	}
	out.m = m
	return out, true
}

// pushRefusalNow reads the refusal of the `push` process's bracket: the stale-publish check and the fence. Only
// the converge retry calls it, and only from pushProfile, whose process runs one bracket at a time; no other
// bracket can reset these globals between the flush and this read (NWP-20261009-07, NWP-20261211-01).
func pushRefusalNow() (stale, fence bool) {
	sealExpectMu.Lock()
	defer sealExpectMu.Unlock()
	return sealStaleHit, sealFenceHit
}

// setPushStaleRefusal sets the `push` process's stale-publish refusal after the converge retry: false when a
// retry head landed, true when the refusal stands. Same single-bracket caller as pushRefusalNow.
func setPushStaleRefusal(stale bool) {
	sealExpectMu.Lock()
	sealStaleHit = stale
	sealExpectMu.Unlock()
}

// convergeRetryEligible reports whether this push's refusal is the stale-publish check on this scope's head and
// nothing else (item 1): the flag on, a scope 1b verdicts with no doubt, the flush done, no stop, no fence, no guard.
func (c *convergeRun) eligible(flushed bool) bool {
	if c == nil || !flushed || convergeMode() != cvOn || c.plan == nil || !c.plan.apply || c.plan.why != "" {
		return false
	}
	if sealStopped.Load() || sealRefused || sealRefusedWhy != "" {
		return false
	}
	stale, fence := pushRefusalNow()
	if !stale || fence {
		return false
	}
	hk, _ := headWriteRef(c.profile, c.pass)
	var got []byte
	var ok bool
	if err := recovered(func() { got, ok = getRefBytesStrict(c.base, strings.TrimPrefix(hk, "ref/")) }); err != nil {
		return false
	}
	return !ok || string(got) != c.val // this scope's head is not the value this push wrote: its PUT was refused
}

// ownHead brings the plan's base up to what this session's own pushes have stored by now, before the verdicts on a
// re-read head (head, m). own: that head IS one of them (its answer was lost and it landed during this push), so nothing
// in it is another phone's change. settled false: the base could not be written, and there is nothing to judge by.
func (p *convergePlan) ownHead(ref, head string, m chunkManifest) (own, settled bool) {
	if !convergeOwnWork(ref, head, m) {
		return false, false
	}
	b, ok := convergeReadBase(ref)
	if ok && b.Idx {
		p.bsum, p.from = b.Sum, b
	}
	return ok && b.Head == head, true
}

// retakeFound records what a retry's verdicts found, before the retry's PUT: the lost changes and the apps that are
// behind here now. Both hold whether or not that PUT lands, because the re-read head is the stored one either way; and a
// push cut after its PUT must lose neither. The plan remembers them, so a further attempt tells nothing twice.
func (c *convergeRun) retakeFound(rt convergeRetaken) {
	convergeAppendDiscards(c.plan.bare, c.pass, c.plan.scope, rt.discard, rt.won)
	judged := map[string]string{}
	for u := range rt.pin {
		if c.local != nil {
			judged[u] = c.local[u] // "" when it has no data here
		}
	}
	c.plan.pin(rt.pin, judged)
}

// after runs once the push's flush is done: the retry when eligible, then the read-back base advance. It returns a
// replacement summary when a retry landed.
func (c *convergeRun) after(flushed bool) string {
	if c == nil || !flushed || sealStopped.Load() {
		return ""
	}
	retried := c.eligible(flushed)
	var res convergeRetryResult
	flipped, skewed := 0, 0
	m, val := c.walked, c.val
	if retried {
		var pending convergeRetaken
		var pv *vault
		c.built = convergeRetaken{m: c.walked}
		capN, capOpen := uint64(0), false
		closeBracket := func() {
			if capOpen {
				capAbort()
				capOpen = false
			}
		}
		res = convergeRetryLoop(convergeRetryOps{
			stop: sealStopAsked,
			read: func() (string, chunkManifest, bool) {
				h, rm, ok := convergeRemoteHead(c.base, c.profile, c.pass)
				if !ok || h == "" || profileDeleted(c.base, c.profile, c.pass) {
					// No head (another phone deleted the scope) or a deleted profile: a retry would publish the
					// walked data over the delete. The refusal stands (item 1: a delete is never retried).
					return "", chunkManifest{}, false
				}
				var settled bool
				if c.own, settled = c.plan.ownHead(c.rcptRef, h, rm); !settled {
					return "", chunkManifest{}, false // the refusal stands, and the next save tries the base again
				}
				return h, rm, true
			},
			build: func(h string, rm chunkManifest) (string, bool) {
				var rt convergeRetaken
				var out string
				err := recovered(func() {
					if capMode() {
						capN, capOpen = capBegin(), true
						capSetSession(c.profile, c.pass, c.dk) // the bracket pays and folds as the push's own flush does
					}
					var ok bool
					if rt, ok = c.retake(rm); !ok { // inside the bracket: a merged #apps index is sealed here, once
						return
					}
					mj, _ := json.Marshal(rt.m)
					mh := postBlob(c.base, seal(c.dk, append(append([]byte{}, cdcMagic...), mj...)))
					out = mh
					pv = nil
					if c.vault {
						v, ok := parseVault(getHeadBlob(c.base, h))
						if !ok || vaultHeaderReady(v, c.dk) != nil { // its older versions and its recovery address go on below
							out = ""
							return
						}
						sealRepointVault(c.base, c.profile, c.pass, c.dk, v, mh) // never arms spr nor a scopeDrop
						signVault(v, c.dk)
						out, pv = postBlob(c.base, serializeVault(v)), v
					}
				})
				if err != nil || out == "" {
					closeBracket()
					return "", false
				}
				pending, c.built = rt, rt
				return out, true
			},
			put: func(h, v string) convergePut {
				if convergeRetryPutHook != nil {
					convergeRetryPutHook()
				}
				clearStaleHit()
				expectRef(headKey(c.base, c.profile, c.pass), h) // the in-flight check, re-armed on the re-read head
				c.retakeFound(pending)
				if c.plan.refused() {
					closeBracket()
					return cpTerminal // the apps that are behind over that head are on no list
				}
				convergeNoteSent(c.profile, c.rcptRef, v, pv, pending.m, c.local)
				landed := false
				err := recovered(func() {
					putHead(c.base, c.profile, c.pass, v)
					if pv != nil {
						if pv.RecoveryRef != "" {
							expectRef(pv.RecoveryRef, getRef(c.base, pv.RecoveryRef))
							putRef(c.base, pv.RecoveryRef, v)
						}
						bumpAnchor(profileRefV2(c.profile, c.pass), pv.Version)
					}
					hk, _ := headWriteRef(c.profile, c.pass)
					rcpt := c.rcptRef
					capAfterPublish(hk, func() {
						if stale, fence := pushRefusalNow(); !stale && !fence {
							landed = true
							writeRestoreReceipt(rcpt, v)
						}
					})
					if capOpen {
						capOpen = false
						capFlush(capN)
					}
				})
				if err != nil {
					closeBracket()
					return cpTerminal // a failed blob or pointer PUT is never retried
				}
				stale, fence := pushRefusalNow()
				if fence || sealRefused || sealRefusedWhy != "" || sealStopped.Load() {
					return cpTerminal // a fence, a guard or a stop: the refusal stands as it is
				}
				if stale {
					return cpStale // the head moved again: the only refusal that starts another attempt
				}
				if !landed {
					return cpTerminal // neither landed nor stale: the flush did not complete
				}
				flipped += len(pending.flip)
				skewed += convergeRoundAddRemote(c.plan.bare, c.pass, c.plan.scope, pending.flip)
				m = pending.m
				return cpLanded
			},
		})
		if res.landed {
			val = res.val
			lm := m
			c.landed = &lm             // the seal's asks report reads the head that landed, not the walked one
			setPushStaleRefusal(false) // this push's refusal is replaced by the head that landed
		} else {
			setPushStaleRefusal(true) // the refusal stands as it was: main exits exitSealRefused
		}
	}
	hk, _ := headWriteRef(c.profile, c.pass)
	confirmed, advanced := convergeReadBack(c.base, hk, c.rcptRef, val, m, c.local)
	if confirmed && c.plan != nil {
		convergeNotePublished(c.plan.bare, c.pass, c.plan.scope, c.local, m)
	}
	if !retried {
		return ""
	}
	outcome, word := "gave-up", "held"
	if res.landed {
		outcome = "landed"
	}
	if res.stopped {
		outcome = "stopped"
	}
	if advanced {
		word = "advanced"
	}
	fmt.Printf("converge %s: retry scope %s attempts=%d %s flipped=%d skewed=%d base %s (NWP-20261211-01)\n",
		convergeMode(), convergeScopeWord(c.plan.scope), res.attempts, outcome, flipped, skewed, word)
	if !res.landed {
		return ""
	}
	return fmt.Sprintf("push: profile %s -> retried head %s published after %d attempt(s) (NWP-20261211-01)\n", logProfile(c.profile), short(val), res.attempts+1)
}

// envRound is this pass's round (roamd's NOWHERE_ROUND).
func envRound() string { return os.Getenv("NOWHERE_ROUND") }
