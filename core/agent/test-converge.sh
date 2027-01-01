#!/usr/bin/env bash
# test-converge.sh [--mutate] -- runs the convergence tests (NWP-20261209-03, slice 1b of docs/multi-device-convergence.md:
# first-wins carry behind NOWHERE_CONVERGE, converge.go); --mutate re-runs them against copies of converge.go and main.go
# with each piece broken in turn, injected with `go test -overlay`, so the source tree is never edited. Each mutant must be
# CONVICTED by a `--- FAIL` of the test named for it; one that does not apply, does not compile, or fails another test only
# counts as a failure. M17 restores RF-007's defect. M16 changes only manifest metadata (no restored file, no chunk count): Off and Measure compare
# every published byte, so it must still be convicted (RF-006). NWP-20261220-07 (slice 7) adds two twowriter_test.go tests
# that assert with the flag on, and M18-M21, which break the data scopes' carry (converge.go) and the round tag
# (round_tag.go, main.go) under them. NWP-20261225-12 adds U6-U10: a unit unknown in a partial head (`punk`) takes
# today's path for that unit only (converge.go, main.go), and a retry refuses a plan with one (converge_retry.go). U11
# and U12 break the round-wide unknown set: collected before the index guard, and read by every scope's plan. U13
# reads a scope's base only after its stored head read, so an unreadable head drops that base's unknown units.
# NWP-20261228-01 adds O1-O7: this phone's own units (the unit "", the chooser and the session's converge.own list,
# minus the record providers) take no verdict. O1 leaves them in the round's Remote, O2 reads a missing list as an
# empty one, O3 compares them in #apps, O4 lets Gone delete one, O5 counts them as discards, O6 lets the retry flip
# one, O7 makes a record provider own.
# NWP-20261228-03 (slice 8's guard timing) adds R1-R4: NOWHERE_CONVERGE=1 arms the stale-base guard for the
# vault, #de, #keys and #apps (seqGuardArmed, restore_receipt.go; the pre-walk STALE BASE arm, main.go). R1 drops the
# flag, R2 arms it under measure, R3 arms it for every scope, R4 checks the refusal before the exempt arm.
# NWP-20261230-10 arms the guard for a stale #sys base and the #media site after the walk under NOWHERE_CONVERGE=1, and
# re-anchors R1-R3 on seqGuardArmed's new return line (R3 is judged by the full-seal and #wallet cases). R5 leaves #sys
# unarmed, R6 leaves #media unarmed (the declining carry publishes), R7 keeps NOWHERE_SEQ_GUARD alone on the #media
# allowed arm (the folding carry is refused), R8 arms #sys under measure.
# NWP-20261230-21 adds X1-X6: another phone's own units (the head's `pown` names them under a label that is not this
# phone's, and they are not own here) take no verdict and are carried with their entry. X1 writes no pown, X2 leaves
# them in the round's Remote, X3 counts them as discards, X4 drops the label check (one label on both phones then
# reads the other's units as another phone's), X5 writes pown under measure, X6 drops a carried unit's pown entry.
# X7 lets a base's missing digest make another phone's own unit unknown again (A's stale copy then replaces B's), X8
# lets a retry take the ordinary verdict on one (B's copy returned to the base digest is then overwritten), X9 lets
# a retry name only flipped units under the re-read head's label (B's entry over equal bytes is then dropped).
# M18 is judged by ConvergeOnArmsTheGuard since then: with the guard armed a plan that never applies is refused, which
# the sequential-overwrite test accepts, so only a test that needs the applying plan to publish convicts it.
# NWP-20261230-01 adds the ConvergeSettle tests (converge_settle_test.go) and W1-W6: the settle record of the sign-in
# boot wake (converge_settle.go) makes an app whose only local write is the wake's read as unchanged here. W1 a woken
# app reads as changed here, W2 applySettled carries nothing, W3 a dead entry still reads as live, W4 a settle overwrites
# a live entry, W5 own units are settled, W6 the local-side woke carry is pinned.
# NWP-20270104-11 adds M22: an app absent from the stored #apps head is never doubt (§9.1, keep local unless Gone names
# it); M22 restores the doubt when Gone does not name it. O3's anchor follows the new condition.
# NWP-20270108-32: each go test run gets GO_TIMEOUT (30 minutes), not go's default of 10. A run past it is reported as
# TIMED-OUT, never convicted and apart from BROKEN; --mutate first checks that verdict on itself (SELF-CHECK FAILED ends it).
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='Converge|ConvergeSettle|TestTwoWriters_ALaterSealFromAStaleHandset|TestTwoWriters_LegsFromDifferentRounds'
# Go's default of 10 minutes was passed under load (mutants M20 and O1, harvest 96). 30 minutes is still below the
# shortest step limit CI uses (3600 s), so a run that hangs is named by this suite and not cut off by the runner.
GO_TIMEOUT=30m

timed_out() { # timed_out <rc> <output>: true only for a failed run with go's own timeout panic at the start of a line
  local rc="$1" out="$2" nl=$'\n'
  [ "$rc" -ne 0 ] && [[ "$nl$out" == *"${nl}panic: test timed out after "* ]]
}

out=$(go test -count=1 -timeout "$GO_TIMEOUT" -run "$RUN_RE" -v . 2>&1); rc=$?
if timed_out "$rc" "$out"; then echo "TIMED-OUT the plain run -- go test ran past $GO_TIMEOUT: a loaded host, or a test that hangs"; fi
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
# NWP-20261221-04: MUTJOBS=<n> (default 1, the serial run) judges n mutants at once through ci/mutjobs.sh. The parent
# writes each mutant and its overlay in declaration order; the judge reads them through `go vet/test -overlay`, so the
# judges share nothing and print their verdicts in declaration order.
. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
judge() { # judge <label> <want test> <overlay>: one mutant's verdict, run as a job by mj_run
  local label="$1" want="$2" ov="$3" out rc
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; return 1
  fi
  out=$(go test -count=1 -timeout "$GO_TIMEOUT" -overlay "$ov" -run "$RUN_RE" . 2>&1); rc=$?
  # Before score_mutant: a run that timed out may hold a `--- FAIL` line of an earlier test, and is still no conviction.
  if timed_out "$rc" "$out"; then
    echo "  TIMED-OUT $label -- go test ran past $GO_TIMEOUT: a loaded host, or a mutant that hangs"
    tail -n 15 <<<"$out"; return 1
  fi
  if ! score_mutant "$label" "$rc" "$out"; then return 1; fi
  if [[ "$out" != *"--- FAIL: $want "* ]]; then
    echo "  WRONG-TEST $label -- $want did not fail"; return 1
  fi
  return 0
}
mut() { # mut <label> <want test> <file> <old> <new>: replaces the FIRST exact match of old in file
  local label="$1" want="$2" src="$3" m ov
  shift 3
  m=$(mktemp -p "$W" mut.XXXX.go) && ov=$(mktemp -p "$W" ov.XXXX.json) || { mj_now "  INERT     $label -- no temp file" 1; return; }
  python3 -I - "$src" "$m" "$@" <<'PY' || { mj_now "  INERT     $label -- the mutation did not apply" 1; return; }
import sys
src, dst, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
s = open(src).read()
for k in range(0, len(pairs), 2):
    old, new = pairs[k], pairs[k + 1]
    if old not in s:
        sys.exit(1)
    s = s.replace(old, new, 1)
open(dst, 'w').write(s)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$m" >"$ov"
  mj_run "$label" judge "$label" "$want" "$ov"
}
self_check() { # the TIMED-OUT verdict on a real run cut off at 1 ms, and three outputs that are not a timeout
  local ov out rc
  ov=$(mktemp -p "$W" ov.XXXX.json) && printf '{"Replace":{}}\n' >"$ov" || { echo "SELF-CHECK FAILED: no temp file"; return 1; }
  out=$(GO_TIMEOUT=1ms judge self-check TestConvergeMeasure "$ov"); rc=$?
  if [ "$rc" -ne 1 ] || [[ "$out" != "  TIMED-OUT "* ]]; then
    echo "SELF-CHECK FAILED: a run past its limit is not reported as TIMED-OUT with status 1 (status $rc); it said:"
    printf '%s\n' "$out"; return 1
  fi
  if timed_out 0 'panic: test timed out after 1ms'; then
    echo "SELF-CHECK FAILED: a run with status 0 reads as timed out"; return 1
  fi
  if timed_out 1 'log: panic: test timed out after 1ms'; then
    echo "SELF-CHECK FAILED: the timeout words in the middle of a line read as timed out"; return 1
  fi
  if timed_out 1 'signal: killed'; then
    echo "SELF-CHECK FAILED: a killed run reads as timed out"; return 1
  fi
  echo "== self-check: a run past its limit is TIMED-OUT; a passed run, the words mid-line and a killed run are not"
}
self_check || exit 1
mut "M1 measure applies the verdicts" TestConvergeMeasure converge.go \
  $'\tp.apply = p.mode == cvOn\n\treturn p\n}\n\n// convergeKeySet' $'\tp.apply = p.mode != cvOff\n\treturn p\n}\n\n// convergeKeySet'
mut "M2 off writes the base" TestConvergeOff converge.go \
  $'func convergeBaseFile(ref string) string {\n\td := convergeDir()' \
  $'func convergeBaseFile(ref string) string {\n\td := filepath.Join(os.Getenv("NOWHERE_STATE"), "converge")'
mut "M3 the side read from the vault alone" TestConvergeAcrossScopesFromDE converge.go \
  $'opened, behind) {\n\t\t\tremote[u] = true\n' $'opened, behind) {\n\t\t\tif sc != "" {\n\t\t\t\tbreak\n\t\t\t}\n\t\t\tremote[u] = true\n'
mut "M4 the pin ignored" TestConvergeSamePackage converge.go \
  $'\tfor u := range behind {\n\t\tremote[u] = true\n\t}\n' '' \
  $'\tfor u := range p.pinned {\n\t\tp.remote[u] = true // behind since the round was written, or the round could not read the list\n\t}\n' ''
mut "M5 absence deletes without Gone" TestConvergeDeletion converge.go \
  '!has && gone[u] && !p.remote[u]' '!has && !p.remote[u]'
mut "M6 same bytes counted as a discard" TestConvergeSameBytes converge.go \
  $'\t\tcase inL && ld == rd:\n\t\t\tc.same++' $'\t\tcase false:\n\t\t\tc.same++'
mut "M7 the stale-base exemption without a fold" TestConvergeStaleBase converge.go \
  $'\treturn p != nil && p.apply && p.why == ""\n}' $'\treturn p != nil\n}'
mut "M8 per-bundle #keys grouping under measure" TestConvergeKeysSpan main.go \
  'strings.HasSuffix(profile, "#keys") && convergeMode() == cvOn {' 'strings.HasSuffix(profile, "#keys") && convergeMode() != cvOff {'
mut "M9 the session state outside the receipts" TestConvergePinsEndWithSession converge.go \
  $'\td := restoreReceiptDir()\n\tif d == "" {\n\t\treturn ""\n\t}\n\treturn filepath.Join(d, "converge")' \
  $'\td := os.Getenv("NOWHERE_STATE")\n\tif d == "" {\n\t\treturn ""\n\t}\n\treturn filepath.Join(d, "converge")'
mut "M10 the session deletion record ignored" TestConvergeDeletion converge.go \
  'dels := convergeLoadDels(bare, pass)' 'dels := map[string]bool{}'
mut "M11 a moved head takes today's path" TestConvergeMovedHead converge.go \
  'p.refuse = p.mode == cvOn' 'p.refuse = false'
mut "M12 the convergence carry ignores the unfetched carry" TestConvergeCarryOverlap converge.go \
  '		if _, ok := already[u]; ok {' '		if false {'
mut "M13 an app moved outside the verdicts is exempt" TestConvergeAppsMovedOutsideVerdict converge.go \
  $'\t\t\t\treturn doubt("apps-moved")' $'\t\t\t\tcontinue'
mut "M14 the #apps push is never exempt from STALE BASE" TestConvergeAppsStaleBase converge.go \
  $'\treturn p != nil && p.apply && p.why == ""\n}' $'\treturn p != nil && p.apply && p.why == "" && p.scope != "#apps"\n}'
mut "M15 the #apps carry is not checked" TestConvergeAppsCarryCheck converge.go \
  $'\tp.carried = false\n\tidx := appManifestLines(src)' $'\tif true {\n\t\tp.carried = true\n\t\treturn\n\t}\n\tidx := appManifestLines(src)'
mut "M16 measure changes the published metadata, not the files" TestConvergeMeasure main.go \
  $'\tpkgBytes = mergeCarried(pkgBytes, cvPkg)' $'\tif cvPlan != nil {\n\t\tpkgBytes = mergeCarried(pkgBytes, map[string]int64{"cv.measure": 1})\n\t}\n\tpkgBytes = mergeCarried(pkgBytes, cvPkg)'
mut "M17 a local removal is not a discard (RF-007)" TestConvergeRemovedLocalDiscard converge.go \
  $'localMoved := p.changedHere(u, ld, inL)\n' $'localMoved := p.changedHere(u, ld, inL) && inL\n'
mut "M18 the data scopes never apply the verdicts" TestTwoWriters_ConvergeOnArmsTheGuard converge.go \
  $'\tp.rby = oldM.PkgBy // NWP-20261211-02: the winner of each unit, for the discard list\n\tp.apply = p.mode == cvOn' \
  $'\tp.rby = oldM.PkgBy // NWP-20261211-02: the winner of each unit, for the discard list\n\tp.apply = false'
mut "M19 no push carries a round tag" TestTwoWriters_LegsFromDifferentRoundsMustBeDetectable round_tag.go \
  $'func pushRoundTag(profile, pass string) *roundTag {\n\tif convergeMode() != cvOn {' \
  $'func pushRoundTag(profile, pass string) *roundTag {\n\tif true {'
mut "M20 the compare adds no round part" TestTwoWriters_LegsFromDifferentRoundsMustBeDetectable round_tag.go \
  'add = append(add, w+"=round")' '_ = add'
mut "M21 every scope copies the stored vault head's q" TestTwoWriters_LegsFromDifferentRoundsMustBeDetectable main.go \
  $'\tpushRnd := pushRoundTag(profile, pass)\n' \
  $'\tpushRnd := pushRoundTag(profile, pass)\n\tif bare, sc := convergeSplit(profile); pushRnd != nil && sc != "" {\n\t\tif _, vm, ok := convergeRemoteHead(base, bare, pass); ok && vm.Rnd != nil {\n\t\t\tpushRnd.Q = vm.Rnd.Q\n\t\t}\n\t}\n'
mut "M22 an app the stored head lacks is doubt unless Gone names it" TestConvergeAppsAbsentRemoteKeepsLocal converge.go \
  '!inR || p.own[u] {' '(!inR && gone[u]) || p.own[u] {'
mut "U6 the round puts an unknown unit in Remote" TestConvergeUnknownUnindexedCounterpart converge.go \
  $'\tfor u := range unk {\n\t\tdelete(remote, u)' $'\tfor u := range unk {\n\t\t_ = u'
mut "U7 a partial base read as unindexed-base" TestConvergeUnknownUnits converge.go \
  'b.Sum, unk, b.Idx = pkgSumPartOf(m)' $'b.Sum, unk, b.Idx = pkgSumPartOf(m)\n\t\tb.Idx = b.Idx && len(unk) == 0'
mut "U8 Gone deletes a remote-unknown unit" TestConvergeUnknownGone converge.go \
  '&& !p.remote[u] && !p.unk[u] {' '&& !p.remote[u] {'
mut "U9 a partial seal hands convergeLocalSums no index" TestConvergeUnknownDiscard main.go \
  'locIdx := pkgIdx || len(pkgUnk) > 0' 'locIdx := pkgIdx'
mut "U10 retake without its unknown guard" TestConvergeUnknownRetake converge_retry.go \
  $'\tif len(c.plan.unk) > 0 {' $'\tif false {'
mut "U11 the round skips the unknown sets of a scope with no index (RF-001)" TestConvergeUnknownUnindexedCounterpart converge.go \
  $'\t\trs, rUnk, rIdx := pkgSumPartOf(m)\n' $'\t\trs, rUnk, rIdx := pkgSumPartOf(m)\n\t\tif !hasB || !b.Idx || !rIdx {\n\t\t\tcontinue\n\t\t}\n'
mut "U12 a scope's plan ignores the round's unknown units (RF-002)" TestConvergeUnknownGoneAcrossScopes converge.go \
  'range [][]string{r.Unk, b.Unk} {' 'range [][]string{b.Unk} {'
mut "U13 the round reads a base only after its stored head read (RF-001)" TestConvergeUnknownBaseUnreadableRemote converge.go \
  $'\t\tif hasB {\n\t\t\tfor _, u := range b.Unk {\n' $'\t\tif hasB && readable {\n\t\t\tfor _, u := range b.Unk {\n'
mut "O1 the round leaves own units in Remote" TestTwoWriters_ConvergeKeepsEachPhonesOwnUnits converge.go \
  'delete(remote, u) // NWP-20261228-01' '_ = u // NWP-20261228-01'
mut "O2 a missing own list read as an empty one" TestConvergeOwnListMissing converge.go \
  $'\tif err != nil || len(b) == 0 {\n\t\treturn nil, false' \
  $'\tif os.IsNotExist(err) {\n\t\treturn map[string]bool{"": true, chooserPkg: true}, true\n\t}\n\tif err != nil || len(b) == 0 {\n\t\treturn nil, false'
mut "O3 own units compared in #apps" TestConvergeOwnAppsNotMoved converge.go \
  '!inR || p.own[u] {' '!inR {'
mut "O4 Gone deletes an own unit" TestConvergeOwnNotDeleted converge.go \
  '!p.own[u] && p.other[u] == "" && !has && gone[u]' 'p.other[u] == "" && !has && gone[u]'
mut "O5 own units counted as discards" TestTwoWriters_ConvergeKeepsEachPhonesOwnUnits converge.go \
  'c.own++ // NWP-20261228-01' 'c.discard++ // NWP-20261228-01'
mut "O6 the retake ignores own units" TestConvergeRetryKeepsOwnUnits converge_retry.go \
  'delete(side, u) // NWP-20261228-01' '_ = u // NWP-20261228-01'
mut "O7 convergeNotOwn not applied" TestConvergeOwnNeverProviders converge.go \
  $'range convergeNotOwn {\n\t\tdelete(own, u)' $'range convergeNotOwn {\n\t\t_ = u'
mut "R1 the carry does not arm the guard" TestTwoWriters_ConvergeOnArmsTheGuard restore_receipt.go \
  'return seqGuardEnabled() || (convergeMode() == cvOn && (convergeScopeOn(profile) ||' \
  'return seqGuardEnabled() || (false && (convergeScopeOn(profile) ||'
mut "R2 measure arms the guard" TestConvergeGuardArmedOnlyWhenOn restore_receipt.go \
  'return seqGuardEnabled() || (convergeMode() == cvOn && (convergeScopeOn(profile) ||' \
  'return seqGuardEnabled() || (convergeMode() != cvOff && (convergeScopeOn(profile) ||'
mut "R3 the carry arms the guard for every scope" TestConvergeGuardArmedOnlyWhenOn restore_receipt.go \
  'return seqGuardEnabled() || (convergeMode() == cvOn && (convergeScopeOn(profile) ||' \
  'return seqGuardEnabled() || (convergeMode() == cvOn || (convergeScopeOn(profile) ||'
mut "R4 the refusal checked before the exempt arm" TestTwoWriters_ConvergeOnArmsTheGuard main.go \
  'rh != head && cvPlan.exempt() {' 'rh != head && cvPlan.exempt() && !seqGuardArmed(profile) {'
mut "W1 a woken app reads as changed here" TestConvergeSettleWakeIsNotAChange converge.go \
  'if p.woke[u] || p.unf[u] {' 'if p.unf[u] {'
mut "W2 applySettled sets no carry" TestConvergeSettleWakeWithNoRemoteEditPublishesNothing converge_settle.go \
  $'\t\tp.carry[u] = true\n' $'\t\t_ = u\n'
mut "W3 the settle entry's liveness dropped" TestConvergeSettleLaterEditPublishes converge_settle.go \
  'if convergeLive(e, p.bsum, u) && !p.own[u]' 'if !p.own[u]'
mut "W4 a live settle entry overwritten" TestConvergeSettleNotTwice converge_settle.go \
  'case had && e.B == bd:' 'case false && had && e.B == bd:'
mut "W5 own units settled" TestConvergeSettleOwnAndMissingList converge_settle.go \
  $'\t\t\tif own[u] {\n\t\t\t\tcontinue' $'\t\t\tif false && own[u] {\n\t\t\t\tcontinue'
mut "W6 the local-side woke carry pinned" TestConvergeSettleLaterEditPublishes converge.go \
  $'\t\t\tc.woke++\n' $'\t\t\tc.woke++\n\t\t\tif p.carry[u] && !p.remote[u] {\n\t\t\t\tpin[u] = true\n\t\t\t}\n'
mut "R5 the flag does not arm #sys" TestConvergeGuardArmedOnlyWhenOn restore_receipt.go \
  '(incrementalSeal() && (sc == "#sys" ||' '(incrementalSeal() && (sc == "#sys-" ||'
mut "R6 the flag does not arm #media" TestConvergeGuardMediaUnderConverge restore_receipt.go \
  '(sc == "#media" && mediaEssentialCarryOn(profile))' '(sc == "#media-" && mediaEssentialCarryOn(profile))'
mut "R7 the #media allowed arm keeps NOWHERE_SEQ_GUARD alone" TestConvergeGuardMediaUnderConverge main.go \
  'if seqGuardArmed(profile) && mediaCarryRan {' 'if seqGuardEnabled() && mediaCarryRan {'
mut "R8 measure arms #sys" TestConvergeGuardArmedOnlyWhenOn restore_receipt.go \
  'return seqGuardEnabled() || (convergeMode() == cvOn &&' \
  'return seqGuardEnabled() || (convergeMode() == cvMeasure && sc == "#sys") || (convergeMode() == cvOn &&'
mut "X1 the seal writes no pown" TestTwoWriters_ConvergeKeepsEachPhonesOwnUnits main.go \
  'PkgOwn: convergePkgOwn(cvPlan, pkgSum)' 'PkgOwn: nil'
mut "X2 the round leaves another phone's own units in Remote" TestTwoWriters_ConvergeKeepsEachPhonesOwnUnits converge.go \
  'delete(remote, u) // NWP-20261230-21' '_ = u // NWP-20261230-21'
mut "X3 another phone's own units counted as discards" TestTwoWriters_ConvergeKeepsEachPhonesOwnUnits converge.go \
  'c.other++ // NWP-20261230-21' 'c.discard++ // NWP-20261230-21'
mut "X4 the label check dropped" TestConvergeOtherOwnFallbacks converge.go \
  $'\t\tif l == me {\n\t\t\tcontinue // one label on both phones' $'\t\tif l == me && false {\n\t\t\tcontinue // one label on both phones'
mut "X5 pown written under measure" TestConvergeMeasure converge.go \
  'p == nil || p.mode != cvOn || p.scope == "#apps" || p.own == nil' 'p == nil || p.scope == "#apps" || p.own == nil'
mut "X6 a carried unit of another phone loses its pown entry" TestTwoWriters_ConvergeKeepsEachPhonesOwnUnits converge.go \
  'case carried && p.othc[u]:' 'case false && carried && p.othc[u]:'
mut "X7 a unit unknown in the base is not another phone's own" TestConvergeOtherOwnPartialBase converge.go \
  $'\t\tdelete(p.remote, u)\n\t\tdelete(p.unk, u)\n' $'\t\tdelete(p.remote, u)\n\t}\n\tfor u := range p.unk {\n\t\tdelete(p.other, u)\n'
mut "X8 the retry takes the ordinary verdict on another phone's own unit" TestConvergeOtherOwnRetryReturnToBase converge_retry.go \
  $'\tif len(oth) > 0 {\n\t\t\tside = make' $'\tif false {\n\t\t\tside = make'
mut "X9 a retry keeps another phone's ownership only on a flipped unit" TestConvergeOtherOwnRetrySameDigestOwnership converge_retry.go \
  'if _, has := pub[u]; has || rt.flip[u] {' 'if _, has := pub[u]; (has && false) || rt.flip[u] {'
mj_drain; fails=$((fails + MJ_FAILS))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
