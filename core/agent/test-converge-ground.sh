#!/usr/bin/env bash
# test-converge-ground.sh [--mutate] -- runs the tests of the ground of the two-phone merging (NWP-20261224-56,
# docs/multi-device-convergence.md 10.2: what a save knows of this phone's own last push, of an earlier version put back,
# of an app whose data were never fetched here, of the apps that are behind here, and of the record table beside its
# database); --mutate runs each planted fault against the one test named for it, on a copy injected with
# `go test -overlay`, so the source tree is never edited. A planted fault must be CONVICTED by a `--- FAIL` of its test;
# one that does not apply, does not compile, or passes counts as a failure.
#
# O1-O19 this phone's own push: read back late, cut after it landed, under another phone's head, put back on purpose.
# B1-B6 the base: one that cannot be written, one an older release left, one of an unknown head.
# P1-P14 the list of the apps that are behind here, and what the person is told of an edit that lost there.
# F1-F9 an app whose data were never fetched to this phone, or were fetched after the sign-in.
# V1-V3 the older versions lie in the vault's header: a header that does not open refuses the save, and a retry.
# R1-R7 the record table beside its database: what a read of it found, and the deletions it knows.
# M1-M7 with the switch on "measure" nothing of this is written, and no record while the records are held back.
#
# A suite of its own, not more of test-converge.sh or test-converge-retry.sh: its tests drive whole phones against one
# store and match no pattern of theirs, and each of those two already takes about half an hour with --mutate. Measured
# on ci-01 (2026-12-30): plain about 64 s, --mutate about 5 min with MUTJOBS=8.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='TestS18|TestFetchOdData_PlanDigest|TestAppsNoHeadReceipt|TestRecWireGates'
GO_TIMEOUT=30m

out=$(go test -count=1 -timeout "$GO_TIMEOUT" -run "$RUN_RE" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
judge() { # judge <label> <want test> <overlay>: one planted fault's verdict, run as a job by mj_run
  local label="$1" want="$2" ov="$3" out rc
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; return 1
  fi
  out=$(go test -count=1 -timeout "$GO_TIMEOUT" -overlay "$ov" -run "^${want}\$" . 2>&1); rc=$?
  score_mutant "$label" "$rc" "$out"
}
mut() { # mut <label> <want test> <file> <old> <new> [<old> <new>]...: replaces the FIRST exact match of old in file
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
mut "O1 the last push is known only by the list of the older ones" TestS18AppsSaveCutAfterItLanded converge.go \
  'case noted && (s.Base.Head == head || (m.Snd != "" && s.Snd == m.Snd)):' 'case noted && false:'
mut "O2 a head put back on purpose passes for the push it came from" TestS18PutBackOfAnOwnSaveStays converge.go \
  'if p == (convergeOwnPushT{m.Snd, m.sealed}) {' 'if p.Snd == m.Snd {'
mut "O3 an earlier own push is not known again" TestS18OwnOlderSaveLandsAfterTheNext converge.go \
  'case convergeOwnMark(ref, m):' 'case false && convergeOwnMark(ref, m):'
mut "O4 a retry over this phone's own late head judges it as another phone's" TestS18OwnLateHeadKeepsTheOthersChange converge_retry.go \
  'return ok && b.Head == head' 'return false'
mut "O5 that retry publishes what the save walked, without the change an earlier retry took" TestS18OwnLateHeadAfterTheOthers converge_retry.go \
  'pending, c.built = rt, rt' 'pending = rt'
mut "O6 a lost base is not taken back from this phone's own head" TestAppsNoHeadReceipt_ALostBaseAfterTheFirstPushIsADoubt converge.go \
  'return ok && b.Head == head && restoreReceiptHead(ref) == head ||' 'return !ok || b.Head == head && restoreReceiptHead(ref) == head ||'
mut "O7 a lost base is read as empty though something landed" TestAppsNoHeadReceipt_ALostBaseAfterTheFirstPushIsADoubt converge.go \
  'if haveRestoreReceipt(ref) || loginRosterHead(ref) != loginRosterNone {' 'if false {'
mut "O8 an own save under another phone's head is not told apart" TestS18OwnWorkOverAnEmptyIndexedBase converge.go \
  'if rs[u] == d && b.Sum[u] != d {' 'if false && rs[u] == d && b.Sum[u] != d {'
mut "O9 a push that never landed moves the base" TestS18AppsSaveThatNeverLanded converge.go \
  'if rs[u] == d && b.Sum[u] != d {' 'if (rs[u] == d || true) && b.Sum[u] != d {'
mut "O10 a first save of the app code that was cut is not known again" TestS18AppsCodeSaveCutUnderAnotherPhones converge.go \
  'if haveRestoreReceipt(ref) || loginRosterHead(ref) != loginRosterNone {' 'if true {'
mut "O11 the older versions do not say that the last push landed" TestS18PutBackOfAnOwnSaveStays converge.go \
  'case noted && (m.past[s.Man] || (' 'case noted && (false && m.past[s.Man] || ('
mut "O12 a first save that the store answered is not known without a base" TestS18FirstSaveNotSeenBackUnderAnotherPhones converge.go \
  '(!ok || s.Base.Idx && !b.Idx) && landed()' '(ok && s.Base.Idx && !b.Idx) && landed()'
mut "O13 the same over a base without digests" TestS18FirstSaveNotSeenBackUnderAnotherPhones converge.go \
  '(!ok || s.Base.Idx && !b.Idx) && landed()' '!ok && landed()'
mut "O14 a first save that never landed counts as stored" TestS18FirstSaveNotSeenBackUnderAnotherPhones converge.go \
  '(!ok || s.Base.Idx && !b.Idx) && landed()' '(!ok || s.Base.Idx && !b.Idx)'  \
  $'\tlanded := func() bool { return restoreReceiptHead(ref) == s.Base.Head }\n' ''
mut "O15 a receipt that was not written is never written" TestS18ReceiptThatCannotBeWritten converge.go \
  'return ok && b.Head == head && restoreReceiptHead(ref) == head ||' 'return ok && b.Head == head ||'
mut "O16 a copy fetched before a late save lands counts as that save's" TestS18FetchBeforeALateSaveLands converge.go \
  $'\t\ts.Base.Head = head\n' $'\t\ts.Base.Head = head\n\t\tfor u, d := range s.Fetched {\n\t\t\ts.Base.placed(u, d)\n\t\t}\n'
mut "O17 a part is judged though its base was not brought up" TestS18BaseThatComesBackWithinASave converge.go \
  $'\t\tif settled {\n\t\t\tr.Heads[sc] = h' $'\t\tif settled || true {\n\t\t\tr.Heads[sc] = h'
mut "O18 a retry judges though the base was not brought up" TestS18LateSaveWithNoRoomForTheBase converge_retry.go \
  'if !convergeOwnWork(ref, head, m) {' 'if !convergeOwnWork(ref, head, m) && false {'
mut "O19 a retry puts a carried copy over a version put back" TestS18PutBackDuringASaveStays converge_retry.go \
  '[]map[string]bool{pinned, p.carry}' '[]map[string]bool{pinned}'
mut "B1 an indexed base without a unit has no map" TestS18OwnWorkOverAnEmptyIndexedBase converge.go \
  'if b.Idx && b.Sum == nil {' 'if false {'
mut "B2 a base that cannot be written goes, though the push is noted" TestS18BaseThatCannotBeWritten converge_retry.go \
  's.V == 1 && s.Base.Head == val {' 's.V == 1 && s.Base.Head == val && false {'
mut "B3 a landed save counts as unpublished when its base was not written" TestS18BaseThatCannotBeWritten converge_retry.go \
  'if confirmed && c.plan != nil {' 'if confirmed && advanced && c.plan != nil {'
mut "B4 a head whose manifest is not known replaces an indexed base" TestS18AppsPinChangeDoesNotHideTheOther converge.go \
  'ok && old.Idx && convergeMode() == cvOn {' 'ok && old.Idx && false {'
mut "B5 the note of a push goes though its base was not written" TestS18BaseThatCannotBeWrittenUnderAnotherPhones converge.go \
  $'\t\tif settled {\n\t\t\tos.Remove(f)' $'\t\tif settled || true {\n\t\t\tos.Remove(f)'
mut "B6 a base is not tried again once the older one is gone" TestS18BaseThatCannotBeWrittenUnderAnotherPhones converge.go \
  'if wrote = convergeWrite(f, b) == nil; !wrote {' 'if !wrote {'
mut "P1 a list that does not read is an empty one" TestS18BehindListThatDoesNotRead converge.go \
  'if perr != nil && perr != errConvergePins && p.mode == cvOn {' 'if perr != nil && false {'
mut "P2 a file that holds no list refuses every save" TestS18BehindListThatDoesNotRead converge.go \
  'if perr != nil && perr != errConvergePins && p.mode == cvOn {' 'if perr != nil && p.mode == cvOn {'
mut "P3 the daemon answers none for a list that does not read" TestS18BehindListThatDoesNotRead discard_notice.go \
  $'\tif err != nil {\n\t\treturn nil, nil, nil, err\n\t}\n\tset := map[string]bool{}' \
  $'\tif err != nil {\n\t\treturn nil, nil, nil, nil\n\t}\n\tset := map[string]bool{}'
mut "P4 one lost edit is told again by each part" TestS18AppsOneLostEditIsOneNotice converge.go \
  $'\t\tif !had {\n' $'\t\tif !had || true {\n'
mut "P5 an edit made on the older copy is not told" TestS18AppsEditOnAnOldCopyIsToldOnce converge.go \
  $'\tif d, ok := p.judged[u]; ok {\n\t\treturn ld != d\n\t}\n' $'\tif _, ok := p.judged[u]; ok {\n\t\treturn false\n\t}\n'
mut "P6 a lost edit of a stopped save is never sealed" TestS18LostEditOfAStoppedSaveIsOneNotice discard_notice.go \
  $'\tb, err := os.ReadFile(discardNoticeSealedFile(bare, pass))\n\tif err != nil {\n\t\treturn 0\n' \
  $'\tb, err := os.ReadFile(discardNoticeSealedFile(bare, pass))\n\tif err != nil {\n\t\tif fi, e := os.Stat(discardListFile(bare, pass)); e == nil {\n\t\t\treturn fi.Size()\n\t\t}\n\t\treturn 0\n'
mut "P7 an app that falls behind within a save is not held back" TestS18AnAppThatFallsBehindWithinASaveIsHeldBack converge.go \
  $'\tfor u := range p.pinned {\n\t\tp.remote[u] = true // behind since the round was written, or the round could not read the list\n\t}\n' ''
mut "P8 a save goes on though the app it found behind is on no list" TestS18BehindListThatCannotBeWritten converge.go \
  'if !kept && !p.pinned[u] && !signOutSeal() {' 'if false && !kept && !p.pinned[u] && !signOutSeal() {'
mut "P9 a sign-out is refused for that" TestS18BehindListThatCannotBeWritten converge.go \
  'if !kept && !p.pinned[u] && !signOutSeal() {' 'if !kept && !p.pinned[u] {'
mut "P10 a retry goes on though the app it found behind is on no list" TestS18BehindListThatCannotBeWritten converge_retry.go \
  $'\t\t\t\tif c.plan.refused() {\n' $'\t\t\t\tif c.plan.refused() && false {\n'
mut "P11 half a line stays in the list of the lost edits" TestS18DiscardListOnAFullDisk converge.go \
  'if err != nil && serr == nil {' 'if err != nil && serr == nil && st == nil {'
mut "P12 a notice that a sign-out stopped counts as written" TestS18NoticeThatASignOutStoppedIsWrittenLater discard_notice.go \
  'case !vd.StaleHit && !landed:' 'case !vd.StaleHit && !landed && false:'
mut "P13 a lost edit that is told late keeps a minute that no card shows" TestS18LostEditOfAStoppedSaveIsOneNotice discard_notice.go \
  'if e.T <= shown && !held[key(e)] {' 'if false && e.T <= shown && !held[key(e)] {'
mut "P14 an entry that is in the record already gets a new minute" TestS18NoticeMinuteMovesOnlyWhenItWouldNotShow discard_notice.go \
  'if e.T <= shown && !held[key(e)] {' 'if e.T <= shown {'
mut "F1 an app never fetched here reads as removed here" TestS18AppsUnfetchedIsNotTold converge.go \
  'if p.woke[u] || p.unf[u] {' 'if p.woke[u] {'
mut "F2 a fetched app stays on the base of the sign-in" TestS18FetchedAppIsOnTheCopyPlaced converge.go \
  $'\tb.Sum[pkg] = sum\n' $'\t_ = sum\n'
mut "F3 the sign-in's own plan names no digest" TestFetchOdData_PlanDigest unfetched_fetch.go \
  $'Sum: sums[p]' $'Sum: sums[p+"?"]'
mut "F4 a fetch that was cut leaves the base on the older copy" TestS18FetchedAppIsOnTheCopyPlaced unfetched_fetch.go \
  $'\t\tconvergeFetched(profile, pass, pkg, pp.Sum)\n\t\treturn pp.Bytes' $'\t\treturn pp.Bytes'
mut "F5 a removed app beside unfetched ones is not told" TestS18RemovedAppBesideUnfetchedOnesIsTold converge.go \
  $'\tfor u := range excl {\n\t\tp.unf[u] = true\n\t}\n' $'\tp.unf = excl\n'
mut "F6 a folder's mode is part of an app's digest" TestS18FolderModesAreNoChange pkg_sum.go \
  'if r.typ == tar.TypeDir {' 'if false {'
mut "F7 a fetch after a save that was cut is forgotten" TestS18FetchedAppIsOnTheCopyPlaced converge.go \
  $'\t\ts.Fetched[pkg] = sum\n' ''
mut "F8 an app that the base does not know stays unknown after its fetch" TestS18FetchMakesAnUnknownAppKnown converge.go \
  $'\tb.Unk = slices.DeleteFunc(b.Unk, func(u string) bool { return u == pkg })\n' $'\t_ = slices.Contains(b.Unk, pkg)\n'
mut "F9 a save without the list of the never fetched apps judges them" TestS18AppsUnfetchedIsNotTold converge.go \
  $'\tif !ok {\n\t\tif !p.logged {\n\t\t\tp.logged = true\n' $'\tif !ok {\n\t\tif !p.logged {\n'
mut "V1 a header that does not open reads as no older version" TestS18UnreadHeaderRefusesTheSave main.go \
  'if v != nil && vaultHeaderReady(v, dk) != nil {' 'if false {'
mut "V2 the round reads a stored head whose header does not open" TestS18EarlierVersionNeedsTheHeader converge.go \
  'if vaultHeaderReady(v, dk) != nil {' 'if false {'
mut "V3 a retry builds on a vault whose header does not open" TestS18UnreadHeaderEndsTheRetry converge_retry.go \
  'if !ok || vaultHeaderReady(v, c.dk) != nil {' 'if !ok {'
mut "R1 a table that does not read passes for none" TestS18RecsBesideWords rec_beside.go \
  'return nil, recBesideUnread' 'return nil, recBesideNone'
mut "R2 a table of another key deletes rows here" TestS18RecsBesideWords rec_beside.go \
  'if here && w == recBesideOther {' 'if false {'
mut "R3 a table is as old as the clock, not as its newest deletion" TestS18RecsTableAgeIsNoClock rec_beside.go \
  $'\t\tif e.T > t {\n\t\t\tt = e.T\n\t\t}\n' $'\t\t_ = e\n\t\tt = time.Now().Unix() / 60\n' \
  $'\t"syscall"\n)' $'\t"syscall"\n\t"time"\n)'
mut "R4 a link beside the database is followed" TestS18RecsBesideWords rec_beside.go \
  'if err == nil && !st.Mode().IsRegular() {' 'if false {' \
  'st, err := os.Lstat(f)' '_, err := os.Lstat(f)'
mut "R5 a session table that does not read is passed over" TestS18RecsStampOfAnUnreadTable rec_beside.go \
  $'\t\t\tif !convergeRead(f, &t) || t.Kind != k || t.V != recKindV[k] {\n\t\t\t\tfailed++\n' \
  $'\t\t\tif !convergeRead(f, &t) || t.Kind != k || t.V != recKindV[k] {\n'
mut "R6 a table that differs only in its age is not written" TestS18RecsTableFileOtherKey rec_beside.go \
  'bytes.Equal(o, b) {' 'func() bool { var x recBaseTable; _ = json.Unmarshal(o, &x); x.At = t.At; y, _ := json.Marshal(x); return bytes.Equal(y, b) }() {'
mut "R7 a sign-in that read no deletions forgets what is gone" TestS18RecsUnreadSetKeepsWhatIsGone rec_beside.go \
  's.base.At, s.base.Gone = beside.At, beside.Gone' 's.base.At = beside.At'
mut "M1 a save under measure marks its push" TestS18CritMeasureSendsNoMark converge.go \
  $'func convergeOwnPush() string {\n\tif convergeMode() != cvOn {' $'func convergeOwnPush() string {\n\tif convergeMode() == cvOff {'
mut "M2 a fetch under measure writes the plan's digest" TestFetchOdData_PlanDigest unfetched_fetch.go \
  $'func odPlanSums(m chunkManifest) map[string]string {\n\tif convergeMode() != cvOn {' \
  $'func odPlanSums(m chunkManifest) map[string]string {\n\tif convergeMode() == cvOff {'
mut "M3 the records merge under measure" TestRecWireGates rec_beside.go \
  'return convergeMode() == cvOn && os.Getenv' 'return convergeMode() != cvOff && os.Getenv'
mut "M4 measure keeps an older base over a head it did not see" TestS18MeasureWritesTheReleasesFiles converge.go \
  'ok && old.Idx && convergeMode() == cvOn {' 'ok && old.Idx {'
mut "M5 measure writes into the round what was opened here" TestS18MeasureWritesTheReleasesFiles converge.go \
  $'\tif convergeMode() == cvOn {\n\t\tr.Opened' $'\tif convergeMode() != cvOff {\n\t\tr.Opened'
mut "M6 measure takes the never fetched apps apart" TestS18MeasureWritesTheReleasesFiles converge.go \
  'if p == nil || p.mode != cvOn {' 'if p == nil || p.mode == cvOff {'
mut "M7 the records merge while they are held back" TestRecWireGates rec_beside.go \
  'os.Getenv("NOWHERE_CONVERGE_REC") != "0"' 'os.Getenv("NOWHERE_CONVERGE_REC") != "held"'
mj_drain; fails=$((fails + MJ_FAILS))
[ "$fails" -eq 0 ] && echo "== all planted faults convicted" || { echo "== $fails planted fault(s) not convicted"; exit 1; }
