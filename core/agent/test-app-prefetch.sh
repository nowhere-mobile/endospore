#!/usr/bin/env bash
# test-app-prefetch.sh [--mutate] -- NWP-20261214-01: MATERIALIZE-APP downloads the APK set in the login daemon
# (prefetchAppSet, app_prefetch.go) before it queues for the RW slot. Runs the TestAppPrefetch tests; --mutate re-runs
# them against app_prefetch.go / app_code.go with one piece broken in turn, restoring both files on exit. Each mutant
# must apply, COMPILE and fail its named test (`--- FAIL: <test>`); a mutant that does not apply or does not build is
# a failure of this suite, never a pass.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
cp app_prefetch.go "$W/app_prefetch.go.orig" || exit 2
cp app_code.go "$W/app_code.go.orig" || exit 2
trap 'cp "$W/app_prefetch.go.orig" app_prefetch.go; cp "$W/app_code.go.orig" app_code.go; rm -rf "$W"' EXIT
export GOTMPDIR="$W" TMPDIR="$W"
RUN='TestAppPrefetch'
out=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = "--mutate" ] || exit 0
FAILS=0
# mutate <label> <file> <convicting test> <from> <to>: replace the one occurrence of <from> with <to>
mutate() {
  local label="$1" file="$2" test="$3" from="$4" to="$5" output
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
  output=$(go test -count=1 -run "$test" . 2>&1)
  case "$output" in
    *"--- FAIL: $test"*) echo "  ok    convicted by $test: $label" ;;
    *"[build failed]"*|*"setup failed"*) echo "  FAIL  the mutant did not compile: $label"; FAILS=$((FAILS+1)) ;;
    *) echo "  FAIL  no assertion failure from $test: $label"; FAILS=$((FAILS+1)) ;;
  esac
  cp "$W/$file.orig" "$file"
}
mutate 'M1 the .part rename to <pkg> removed' app_prefetch.go TestAppPrefetchP1StagesTheWholeSet \
  'if err := os.Rename(part, final); err != nil {' 'if err := os.Rename(part, final+".x"); err != nil {'
mutate 'M2 the cancel check before the fetch removed' app_prefetch.go TestAppPrefetchP2CancelBeforeAndDuring \
  'if cancelled() { // a sign-out already asked' 'if false { // a sign-out already asked'
mutate 'M3 the stage RemoveAll on failure removed' app_prefetch.go TestAppPrefetchP3NoSuchPackage \
  $'\t\tos.RemoveAll(part)\n\t\treturn done(r, code)' $'\t\treturn done(r, code)'
mutate 'M3 the stage RemoveAll on failure removed' app_prefetch.go TestAppPrefetchP2CancelBeforeAndDuring \
  $'\t\tos.RemoveAll(part)\n\t\treturn done(r, code)' $'\t\treturn done(r, code)'
mutate 'M4 the session re-check before the slot removed' app_code.go TestAppPrefetchP5SessionChangedBeforeTheSlot \
  'if n, _, u := readRoamSession(dest); n != name || u != uid {'$'\n\t\t\t\tfmt.Fprint(os.Stderr, "[matapp] ERR-CANCELLED' \
  'if false {'$'\n\t\t\t\tfmt.Fprint(os.Stderr, "[matapp] ERR-CANCELLED'
mutate 'M5 the resume cache dropped' app_prefetch.go TestAppPrefetchP6ResumesFromOdchunks \
  'cacheDir:  cache,' 'cacheDir:  cache[:0],'
mutate 'M6 the package lock removed' app_code.go TestAppPrefetchP8OnePackageTwoRequests \
  'unlockPkg := lockAppPkg(pkg)' 'unlockPkg := func() {}'
mutate 'M7 scopeOwnerLocked for the SE-aware check' app_prefetch.go TestAppPrefetchP9HardenedProfileStages \
  'locked, unreadable := appPrefetchVaultLocked(base, name, pass, se)' 'locked, unreadable := scopeOwnerLocked(base, name+"#apps", pass)'
[ "$FAILS" = 0 ] || { echo "== $FAILS mutant run(s) not convicted"; exit 1; }
echo 'all 8 mutant runs convicted'
