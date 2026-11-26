#!/usr/bin/env bash
# test-oddata-prefetch.sh [--mutate] -- NWP-20261216-03 (U2c): MATERIALIZE-APP downloads the SEALED chunks of an app's
# skipped data in the login daemon (prefetchOdData, oddata_prefetch.go) before it queues for the RW slot, and the
# worker's fetch-oddata reads them through that stage (fetchOdDataStaged, odStageReader), fetching from the store only
# what the stage lacks or holds damaged. Runs the TestOdData tests; --mutate re-runs them against oddata_prefetch.go,
# app_prefetch.go, app_code.go and unfetched_fetch.go with one piece broken in turn, restoring every file on exit. Each
# mutant must apply, COMPILE and fail its named test (`--- FAIL: <test>`); a mutant that does not apply or does not
# build is a failure of this suite, never a pass. M1 and M8 are origin/main's behaviour (no prefetch; no stage read).
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES="oddata_prefetch.go app_prefetch.go app_code.go unfetched_fetch.go"
for f in $FILES; do cp "$f" "$W/$f.orig" || exit 2; done
trap 'for f in $FILES; do cp "$W/$f.orig" "$f"; done; rm -rf "$W"' EXIT
export GOTMPDIR="$W" TMPDIR="$W"
RUN='TestOdData'
out=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = "--mutate" ] || exit 0
FAILS=0
N=0
# mutate <label> <file> <convicting test> <from> <to>: replace the one occurrence of <from> with <to>
mutate() {
  local label="$1" file="$2" test="$3" from="$4" to="$5" output
  N=$((N+1))
  cp "$W/$file.orig" "$file"
  if ! python3 - "$file" "$from" "$to" <<'PY'
import sys
p, a, b = sys.argv[1:4]
s = open(p).read()
if s.count(a) != 1:
    sys.exit("the mutation anchor occurs %d times, want 1" % s.count(a))
open(p, "w").write(s.replace(a, b))
PY
  then
    echo "  FAIL  mutation did not apply: $label"; FAILS=$((FAILS+1)); return
  fi
  output=$(go test -count=1 -run "^${test}\$" . 2>&1)
  case "$output" in
    *"--- FAIL: $test"*) echo "  ok    convicted by $test: $label" ;;
    *"[build failed]"*|*"setup failed"*) echo "  FAIL  the mutant did not compile: $label"; FAILS=$((FAILS+1)) ;;
    *) echo "  FAIL  no assertion failure from $test: $label"; FAILS=$((FAILS+1)) ;;
  esac
  cp "$W/$file.orig" "$file"
}
PF='odStaged, odReply := prefetchOdData(dest, name, uid, pkg)'
mutate 'M1 the download runs inside the slot (no prefetch)' app_code.go TestOdDataBeforeWorker \
  "$PF" 'odStaged, odReply := 0, ""'
mutate 'M2 the prefetch decrypts the data into the stage' app_code.go TestOdDataCiphertextOnly \
  "$PF" 'odStaged, odReply := 1, ""; fetchOdData(appPrefetchStore, name, pass, pkg, odDataStageDir(uid, pkg), odDataStageDir(uid, pkg), odFetchDirOf(dest, uid))'
mutate 'M3 a chunk the stage lacks is not fetched from the store (no fallback)' oddata_prefetch.go TestOdDataPartialStage \
  $'\tr.fetched.Add(1)\n\treturn r.next(base, h)' $'\tr.fetched.Add(1)\n\tpanic("chunk " + h[:12] + " is not staged")'
mutate 'M4 a staged chunk is used without its hash check (no fallback for a corrupt one)' oddata_prefetch.go TestOdDataCorruptStage \
  'if b, ok := cacheRead(r.dir, h); ok {' 'if b, err := os.ReadFile(filepath.Join(r.dir, h)); err == nil {'
mutate 'M5 the stage stays after the reply' app_prefetch.go TestOdDataEveryReply \
  $'\t\t_ = os.RemoveAll(odDataStageDir(uid, pkg))\n' ''
mutate 'M6 a cancelled prefetch keeps its stage' oddata_prefetch.go TestOdDataCancel \
  $'\t\t_ = os.RemoveAll(stage)\n\t\treturn done(0, "ERR-CANCELLED", "cancelled")' $'\t\treturn done(0, "ERR-CANCELLED", "cancelled")'
mutate 'M7 no cancel check between chunks' oddata_prefetch.go TestOdDataCancel \
  $'\t\t\t\tif cancelled() {\n\t\t\t\t\tstop.Store(true)' $'\t\t\t\tif false {\n\t\t\t\t\tstop.Store(true)'
mutate 'M8 the worker reads every chunk from the store (no stage read)' unfetched_fetch.go TestOdDataFullStage \
  'cdcFetchChunk = sr.chunk // one verb' '_ = sr.chunk // one verb'
mutate 'M9 the session re-check covers only the APK stage' app_code.go TestOdDataSessionChanged \
  'if staged || odStaged > 0 {' 'if staged || odStaged > 0 && false {'
mutate 'M10 the footer is not staged' oddata_prefetch.go TestOdDataFullStage \
  $'\t\tadd(plan.Footer)\n' ''
mutate 'M11 a plan entry stages without its list line' oddata_prefetch.go TestOdDataUnlisted \
  'if err != nil || !parseUnfetched(lb)[pkg] {' 'if err != nil || !parseUnfetched(lb)[pkg] && false {'
mutate 'M12 a hash that is not a content hash names a stage file' oddata_prefetch.go TestOdDataPlanChunksRefusesBadHashes \
  'if chunkCacheName(h) && !seen[h] {' 'if h != "" && !seen[h] {'
mutate 'M13 the data stage sits beside the APK sets (<uid>/<pkg>.odd, RF-001)' oddata_prefetch.go TestOdDataSiblingPackage \
  'return filepath.Join(appPrefetchStageBase, uid, odDataStageDirName, pkg)' 'return filepath.Join(appPrefetchStageBase, uid, pkg+".odd")'
mutate 'M14 a reply removes the data stage through a link at .oddata' app_prefetch.go TestOdDataStageLinkRefused \
  'if odDataStageParentOK(uid) {' 'if true {'
[ "$FAILS" = 0 ] || { echo "== $FAILS mutant run(s) not convicted"; exit 1; }
echo "all $N mutant runs convicted"
