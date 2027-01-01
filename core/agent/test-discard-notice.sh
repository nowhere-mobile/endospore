#!/usr/bin/env bash
# test-discard-notice.sh [--mutate] -- runs the discard-notice tests (NWP-20261211-02, the agent half of slice 2 of
# docs/multi-device-convergence.md: the winner per unit, the sealed discard record and its three verbs,
# discard_notice.go; NWP-20261227-04: its record-kind entry; NWP-20261230-03: its caller, rec-save's pending count
# (rec_record_save.go) moved into the list and sealed by the landed `#rec` push; NWP-20261231-01: the `#sys` entry, a
# stale `#sys` base refused with NOWHERE_CONVERGE=1 listed once per session and sealed by the refused push, its winner
# the `#sys` head's pby, main.go's pre-walk STALE BASE arm the caller); --mutate re-runs them against copies of
# discard_notice.go, converge.go, rec_record_save.go and main.go with each piece broken in turn, injected with
# `go test -overlay`, so the source tree is never edited. Each mutant must be CONVICTED by a
# `--- FAIL` of the test named for it; one that does not apply, does not compile, or fails another test only counts
# as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='DiscardNotice|RecRecordSaveDiscardPending'

out=$(go test -count=1 -run "$RUN_RE" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <want test> <file> <old> <new>: replaces the FIRST exact match of old in file
  local label="$1" want="$2" src="$3" m ov out rc
  shift 3
  m=$(mktemp -p "$W" mut.XXXX.go) && ov=$(mktemp -p "$W" ov.XXXX.json) || { echo "  INERT     $label -- no temp file"; fails=$((fails+1)); return; }
  python3 -I - "$src" "$m" "$@" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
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
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; fails=$((fails+1)); return
  fi
  out=$(go test -count=1 -overlay "$ov" -run "$RUN_RE" . 2>&1); rc=$?
  if ! score_mutant "$label" "$rc" "$out"; then fails=$((fails+1)); return; fi
  if [[ "$out" != *"--- FAIL: $want "* ]]; then
    echo "  WRONG-TEST $label -- $want did not fail"; fails=$((fails+1))
  fi
}
mut "N1 pby written under measure" TestDiscardNoticeOffMeasure discard_notice.go \
  'if p.mode != cvOn || p.scope == "#apps"' 'if p.mode == cvOff || p.scope == "#apps"'
mut "N2 the winner is this phone" TestDiscardNoticeWinner converge.go \
  $'\t\tw, _ := json.Marshal(won[u])' $'\t\tw, _ := json.Marshal(deviceLabel())'
mut "N3 a carried unit loses its pby" TestDiscardNoticeCarried discard_notice.go \
  'if w, ok := oldM.PkgBy[u]; ok {' 'if w, ok := oldM.PkgBy[u]; ok && false {'
mut "N4 a label named when it is this phone's" TestDiscardNoticeNaming discard_notice.go \
  'if label == "" || label == mine {' 'if label == "" {'
mut "N5 the shown mark ignored" TestDiscardNoticeShown discard_notice.go \
  'return discardNoticeLines(rec.E, shown.T, true), nil' 'return discardNoticeLines(rec.E, 0, true), nil'
mut "N6 no re-merge after a race" TestDiscardNoticeUnionRace discard_notice.go \
  $'\t\tcur = discardNoticeRecord{}\n\t\traw, err = discardNoticeLoad(base, ref, dk, &cur)' \
  $'\t\tvar moved discardNoticeRecord\n\t\traw, err = discardNoticeLoad(base, ref, dk, &moved)'
mut "N7 the gate skips sessionCaller" TestDiscardNoticeGate discard_notice.go \
  $'\tname, pass, ok := skipNoticeSession(conn, dest)\n\tif !ok {\n\t\tdiscardNoticeRefuse(conn, "get-discard-notice")' \
  $'\tname, pass, _ := readRoamSession(dest)\n\tok := name != ""\n\tif !ok {\n\t\tdiscardNoticeRefuse(conn, "get-discard-notice")'
mut "N21 GET-BEHIND skips sessionCaller" TestDiscardNoticeGate discard_notice.go \
  $'\tname, pass, ok := skipNoticeSession(conn, dest)\n\tif !ok {\n\t\tdiscardNoticeRefuse(conn, "get-behind")' \
  $'\tname, pass, _ := readRoamSession(dest)\n\tok := name != ""\n\tif !ok {\n\t\tdiscardNoticeRefuse(conn, "get-behind")'
mut "N8 written for a deleted profile" TestDiscardNoticeDeleted discard_notice.go \
  $'\tif write, why := skipNoticeRecoveryLive(base, v); !write {\n\t\tfmt.Println("push: discard notice not written (" + why + ")")\n\t\treturn false\n\t}\n\tbare, _ := convergeSplit(profile)' \
  $'\tbare, _ := convergeSplit(profile)'
mut "N9 a package name in a log line" TestDiscardNoticeNoNames discard_notice.go \
  'fmt.Printf("push: discard notice written n=%d\n", len(add))' 'fmt.Printf("push: discard notice written n=%d %s\n", len(add), add[0].U)'
mut "N10 the notice reply keeps one loser per unit and minute" TestDiscardNoticeLosers discard_notice.go \
  $'\t\tif perLoser {\n\t\t\tk.l = e.L\n\t\t}' $'\t\tif perLoser && false {\n\t\t\tk.l = e.L\n\t\t}'
mut "N11 the local reply capped at the record's 64" TestDiscardNoticeNowAll discard_notice.go \
  $'\tes = discardNoticeMerge(nil, es)\n\tmine := deviceLabel()' $'\tes = discardNoticeUnion(nil, es)\n\tmine := deviceLabel()'
mut "N12 the record kind check removed" TestDiscardNoticeRecordEntry discard_notice.go \
  'if kind != "contact" && kind != "event" {' 'if false {'
mut "N13 a record count of 0 accepted" TestDiscardNoticeRecordEntry discard_notice.go \
  'if n < 1 || n > discardNoticeRecordMax {' 'if n < 0 || n > discardNoticeRecordMax {'
mut "K1 no pending count written" TestRecRecordSaveDiscardPending rec_record_save.go \
  'if len(v.Discard) > 0 && recDiscardPendingWrite(' 'if false && recDiscardPendingWrite('
mut "K2 the pending count not removed on entry (a stale count re-told)" TestRecRecordSaveDiscardPending rec_record_save.go \
  $'\t\tos.Remove(pf) // a pending discard count' $'\t\t_ = pf // a pending discard count'
mut "K3 the pending count moved on a refused push" TestDiscardNoticeRecPendingKeptOnRefusal discard_notice.go \
  $'\tif dn == nil || (!dn.sysTell && (!dn.landed || refused)) {\n\t\treturn\n\t}\n\tbare, scope := convergeSplit(dn.profile)\n\tif scope == "#rec" {\n\t\tdiscardNoticeMoveRecPending(bare, dn.pass)\n\t}' \
  $'\tif dn == nil {\n\t\treturn\n\t}\n\tbare, scope := convergeSplit(dn.profile)\n\tif scope == "#rec" {\n\t\tdiscardNoticeMoveRecPending(bare, dn.pass)\n\t}\n\tif !dn.sysTell && (!dn.landed || refused) {\n\t\treturn\n\t}'
mut "K4 the pending count moved after the list is read (sealed by no push)" TestDiscardNoticeRecPendingSealed discard_notice.go \
  $'\tif scope == "#rec" {\n\t\tdiscardNoticeMoveRecPending(bare, dn.pass)\n\t}\n\tb, err := os.ReadFile(discardListFile(bare, dn.pass))' \
  $'\tb, err := os.ReadFile(discardListFile(bare, dn.pass))\n\tif scope == "#rec" {\n\t\tdiscardNoticeMoveRecPending(bare, dn.pass)\n\t}'
mut "K5 the pending count moved for every scope" TestDiscardNoticeRecPendingOtherScopes discard_notice.go \
  $'\tif scope == "#rec" {\n\t\tdiscardNoticeMoveRecPending' $'\tif scope == "#rec" || scope != "#rec" {\n\t\tdiscardNoticeMoveRecPending'
mut "K6 a record id in the pending line" TestRecRecordSaveDiscardPending rec_record_save.go \
  $'\tw, _ := json.Marshal(e.W)' $'\tw, _ := json.Marshal(fmt.Sprint(discard))'
mut "N14 the #sys entry not appended" TestDiscardNoticeSysRefused discard_notice.go \
  '_, werr := fh.WriteString(line)' '_, werr := fh.WriteString(line[:0])'
mut "N15 the #sys entry listed on every refusal of the session" TestDiscardNoticeSysRefused discard_notice.go \
  'if u, _, _ := strings.Cut(ln, "\t"); u == "#sys" {' 'if u, _, _ := strings.Cut(ln, "\t"); u == "#sys" && false {'
mut "N16 the refused #sys push seals nothing" TestDiscardNoticeSysRefused discard_notice.go \
  'if dn == nil || (!dn.sysTell && (!dn.landed || refused)) {' 'if dn == nil || !dn.landed || refused {'
mut "N17 a #sys entry listed for every stale-base refusal" TestDiscardNoticeSysOnlyThatRefusal main.go \
  'sc == "#sys" && discardNoticeSysRefused(bare, pass, oldM)' 'sc != "#none" && discardNoticeSysRefused(bare, pass, oldM)'
mut "N18 the #sys winner is this phone" TestDiscardNoticeSysRefused discard_notice.go \
  $'\tw, _ := json.Marshal(oldM.PkgBy["#sys"])' $'\tw, _ := json.Marshal(deviceLabel())'
mut "N19 the #sys pby written under measure" TestDiscardNoticeSysOnlyThatRefusal discard_notice.go \
  'sc == "#sys" && convergeMode() == cvOn {' 'sc == "#sys" && convergeMode() != cvOff {'
mut "N20 the #sys entry listed with the flag not on" TestDiscardNoticeSysOnlyThatRefusal discard_notice.go \
  $'\tif convergeMode() != cvOn {\n\t\treturn false\n\t}\n\tf := discardListFile(bare, pass)' $'\tf := discardListFile(bare, pass)'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
