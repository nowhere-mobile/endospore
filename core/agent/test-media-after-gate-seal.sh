#!/usr/bin/env bash
# test-media-after-gate-seal.sh [--mutate] -- runs media_after_gate_seal_test.go (NWP-20261128-03, backlog "A 179-second
# login, 95% of it bulk media restored INLINE before the gate opens", Q106 slice S3: the #media seal under an after-gate
# split, docs/media-after-gate.md §5), the TestMediaAfterGateSeal_Copy tests of roster_copy_test.go (NWP-20270107-20: the
# sealed list the sign-in keeps beside the login roster, mutants C1 on) and NWP-20270107-23's (a restored list that is gone
# refuses as restored-list-gone, mutants L1 on). P1-P3 are the passphrase change (NWP-20261224-37). --mutate re-runs it against a COPY of the package with one rule broken in turn.
# Each mutant must be CONVICTED by a `--- FAIL`; one that fails to apply, or fails to compile, counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
RUN=(go test -count=1 -run 'MediaAfterGateSeal' .)

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

P="$W/pkg"; mkdir -p "$P" || exit 2
cp ./*.go go.mod go.sum "$P"/ && cp -r blindrsa third_party "$P"/ || exit 2
fails=0
# mut <label> <file> <python-regex> <replacement>: apply to the copy, run the suite there, then restore the file.
mut() {
  local label="$1" f="$2" res rc
  cp "$P/$f" "$W/orig.go" || exit 2
  if python3 - "$P/$f" "$3" "$4" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or len(re.findall(pat,s,flags=re.S))!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  then
    res=$(cd "$P" && "${RUN[@]}" 2>&1); rc=$?
    score_mutant "$label" "$rc" "$res" || fails=$((fails+1))
  else
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1))
  fi
  cp "$W/orig.go" "$P/$f"
}
mut "M1 aftergateActive reads an unreadable marker as absent" media_after_gate.go \
  'if err != nil \{\n\t\treturn true' 'if err != nil {\n\t\treturn false'
mut "M2 the restored-set filter is removed" main.go \
  'restoredEss = essWithout\(restoredM\.Ess, unlanded\)' 'restoredEss = restoredM.Ess'
mut "M3 the carriedToLand filter is removed" main.go \
  'landRels := relsWithout\(carryRels, unlanded\)' 'landRels := carryRels'
mut "M4 the refusal becomes the walk-only publish" main.go \
  'if split && !mediaCarryRan \{' 'if false && split && !mediaCarryRan {'
mut "M5 walkChunks no longer skips a media temp" incremental_seal.go \
  'if info\.Mode\(\)\.IsRegular\(\) && isMediaTempName\(info\.Name\(\)\) \{' 'if false {'
mut "M6 the landed-roster check is removed (every background rel unlanded)" media_after_gate.go \
  'if landed == nil \|\| !landed\(rel\) \{' 'if true {'
mut "M7 the refusal is narrowed to the inner switch (the outer-gate decline publishes)" main.go \
  'if split && !mediaCarryRan \{' 'if split && !mediaCarryRan && mediaEssentialCarryOn(profile) && len(chunks) > 0 {'
mut "M8 the overlay under-walk no longer skips a media temp" incremental_seal.go \
  'if uinfo\.Mode\(\)\.IsRegular\(\) && isMediaTempName\(uinfo\.Name\(\)\) \{' 'if false {'
mut "M9 tarDirTo no longer skips a media temp" main.go \
  'if info\.Mode\(\)\.IsRegular\(\) && isMediaTempName\(info\.Name\(\)\) \{(\n\t\t\treturn nil // NWP-20261128-03: a media writer)' 'if false {\1'
mut "M10 the progress pre-walk prices a media temp" main.go \
  'if fi\.Mode\(\)\.IsRegular\(\) && isMediaTempName\(fi\.Name\(\)\) \{' 'if false {'
mut "M11 a marker without a roster is not a split" main.go \
  '\(aftergateActive\(rcptRef, splitRH\) \|\| \(splitRH == "" && aftergateMarkerPresent\(rcptRef\)\)\)' '(aftergateActive(rcptRef, splitRH))'
mut "M12 the landed roster is read after the walk, not before it" main.go \
  'unlandedBackground\(restoredM, landedPre, aftergateAll\(rcptRef\)\)' 'unlandedBackground(restoredM, loadLandedRoster(rcptRef, dk), aftergateAll(rcptRef)); _ = landedPre'
# NWP-20270107-20: the copy of the restored list (roster_copy.go) and its call sites.
mut "C1 keepRosterCopy writes nothing (T1)" roster_copy.go \
  'if publishReceiptFile\(f, b\) != nil \{' 'if false {'
mut "C2 the copy's first line is not compared (T3)" roster_copy.go \
  'if !ok \|\| string\(head\) != rh \{' 'if !ok || len(head) == 0 {'
mut "C3 an incomplete restore keeps a copy (T4)" roster_copy.go \
  'if skipped != 0 \|\| ' 'if '
mut "C4 the carry reads the store (T1)" main.go \
  'classifyRosterLoad\(base, dk, rcptRef, rh\)' 'classifyManifestLoad(base, dk, rosterManifest(base, rh))'
mut "C5 the lander refuses without trying the copy (T5)" media_lander_run.go \
  'if m, ok = loadRosterCopy\(key, ref, rh\); !ok \{' 'if true {'
mut "C6 the lander keeps the lost hash as its manifest (T5)" media_lander_run.go \
  '\t\tmh = ""\n' ''
mut "C7 the folder delete reads the store (T6)" delete_media_folder.go \
  'classifyRosterLoad\(base, key, ref, rh\)' 'classifyManifestLoad(base, key, rosterManifest(base, rh))'
mut "C8 a passphrase change leaves the copy behind (T7)" main.go \
  '\t\t_ = os\.Rename\(rosterCopyFile\(oldRef\), rosterCopyFile\(newRef\)\)[^\n]*\n' ''
mut "C9 the restore verb keeps no copy (T8)" main.go \
  '\t\tkeepRosterCopy\([^\n]*\n' ''
mut "C10 the copy is kept before finishRestore (T8)" main.go \
  '(\t\tfinishRestore\(profile, pass, restoredHead, skipped\)\n)(\t\tkeepRosterCopy\([^\n]*\n)' '\2\1'
mut "C11 the legacy arm keeps the whole tar (T8)" main.go \
  '\t\t\tmanifestBlob = nil [^\n]*\n' ''
# NWP-20270107-23: a restored list that is gone is a FINAL refusal, and nothing else is.
mut "L1 a store that did not answer counts as gone (first question)" media_list_gone.go \
  'if err != nil \{\n\t\treturn false' 'if err != nil {\n\t\treturn true'
mut "L1b a store that did not answer counts as gone (behind an envelope)" media_list_gone.go \
  'return err == nil && !there' 'return err != nil || !there'
mut "L2 a bare list that is there but does not open counts as gone" media_list_gone.go \
  'if mh == rh \{\n\t\treturn false' 'if mh == rh {\n\t\treturn true'
mut "L2b a list behind an envelope that is there but does not open counts as gone" media_list_gone.go \
  'return err == nil && !there' 'return err == nil'
mut "L3 the list behind the envelope is not asked" media_list_gone.go \
  'return err == nil && !there' 'return false'
mut "L4 the new word at every refusal" main.go \
  'if !restoredGone \{' 'if false && !restoredGone {'
mut "L5 the new word never" main.go \
  'restoredGone = restoredListGone\(base, rh\)' 'restoredGone = false'
mut "L6 the new word is not final" end_unsaved.go \
  '"unlock-lost-key", "restored-list-gone":' '"unlock-lost-key":'
# NWP-20261224-37: a passphrase change moves the marker and the two lists beside it.
mut "P1 a passphrase change leaves the marker behind" main.go \
  '\t\t_ = os\.Rename\(aftergateFile\(oldRef\), aftergateFile\(newRef\)\)\n' ''
mut "P2 a passphrase change leaves the landed roster behind" main.go \
  '\t\t_ = os\.Rename\(landedRosterFile\(oldRef\), landedRosterFile\(newRef\)\)\n' ''
mut "P3 a passphrase change leaves the corrupt roster behind" main.go \
  '\t\t_ = os\.Rename\(corruptRosterFile\(oldRef\), corruptRosterFile\(newRef\)\)\n' ''
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
