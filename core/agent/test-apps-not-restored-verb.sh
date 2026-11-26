#!/usr/bin/env bash
# test-apps-not-restored-verb.sh [--mutate] -- NWP-20261217-23: GET-APPS-NOT-RESTORED (apps_not_restored_verb.go)
# answers the live session's own user, and no other caller, with that profile's apps-not-restored list (written by
# excuseAppsSkips), else NONE. Backlog row "A kept app whose restore is skipped vanishes from Your apps, and every
# seal then refuses `#apps` for the session, with no notice" (h47 #2).
# --mutate applies each mutant to a pristine copy of its file (every copy restored on exit) and requires a real
# `--- FAIL`: a mutant that does not apply, or does not compile, is a failure, never a conviction.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES="apps_not_restored_verb.go main.go"
for f in $FILES; do cp "$f" "$W/$f.orig" || exit 2; done
trap 'for f in $FILES; do cp "$W/$f.orig" "$f"; done; rm -rf "$W"' EXIT
export GOTMPDIR="$W" TMPDIR="$W"

RUN="TestAppsNotRestoredVerb|TestConcurrentSafeCmd|TestNoLogPrintsAProfileNameOutsideQuotes"
out=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = "--mutate" ] || exit 0

FAILS=0
# mutate <label> <file> <old> <new>: replace the one <old> in a pristine copy of <file>, require a real --- FAIL
mutate() {
  local lbl="$1" file="$2" old="$3" new="$4" res rc
  cp "$W/$file.orig" "$file"
  if ! F="$file" OLD="$old" NEW="$new" python3 -c "
import os
f = os.environ['F']
s = open(f).read()
n = s.count(os.environ['OLD'])
if n != 1: raise SystemExit('mutant anchor matched %d times, want 1' % n)
open(f, 'w').write(s.replace(os.environ['OLD'], os.environ['NEW'], 1))"; then
    echo "  INERT     $lbl -- the mutation did not apply"; FAILS=$((FAILS+1)); cp "$W/$file.orig" "$file"; return
  fi
  res=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
  score_mutant "$lbl" "$rc" "$res" || FAILS=$((FAILS+1))
  cp "$W/$file.orig" "$file"
}
# A1: convicted by TestAppsNotRestoredVerbScoped's "caller in user 11".
mutate "A1 the sessionCaller check removed" apps_not_restored_verb.go \
  'case !sessionCaller(conn, uid):' 'case false && !sessionCaller(conn, uid):'
# A2: convicted by TestAppsNotRestoredVerbWire's "a ../x line" and TestAppsNotRestoredVerbScoped's "a ../x line".
mutate "A2 the validPkgName check removed" apps_not_restored_verb.go \
  'if !validPkgName(l) {' 'if false && !validPkgName(l) {'
# A3: convicted by TestAppsNotRestoredVerbScoped's "own user" and TestAppsNotRestoredVerbOwnProfileOnly's
# "only other lists" (the unscoped list is served).
mutate "A3 the #apps suffix dropped from the file name" apps_not_restored_verb.go \
  'appsNotRestoredFile(name+"#apps", pass)' 'appsNotRestoredFile(name, pass)'
# A4: convicted by TestAppsNotRestoredVerbHasALoginArm.
mutate "A4 the dispatch arm removed" main.go \
  'if name == "GET-APPS-NOT-RESTORED" {' 'if name == "GET-APPS-NOT-RESTORED-X" {'
# A5: convicted by TestAppsNotRestoredVerbLockFree and TestConcurrentSafeCmd.
mutate "A5 the concurrentSafeCmd entry removed" main.go \
  '		"GET-APPS-NOT-RESTORED",
' ''
# A6: convicted by TestAppsNotRestoredVerbScoped's "throwaway session" and "offline session".
mutate "A6 the localOnlySession check removed" apps_not_restored_verb.go \
  'case localOnlySession(dest):' 'case false && localOnlySession(dest):'
# A7: convicted by TestAppsNotRestoredVerbWire's "257 lines".
mutate "A7 the 256-line bound removed" apps_not_restored_verb.go \
  'if len(lines) > appsNotRestoredMaxLines {' 'if false && len(lines) > appsNotRestoredMaxLines {'
[ "$FAILS" -eq 0 ] && echo "== all mutations convicted" || { echo "== $FAILS mutation(s) not convicted"; exit 1; }
