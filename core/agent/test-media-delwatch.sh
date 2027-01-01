#!/usr/bin/env bash
# test-media-delwatch.sh [--mutate] -- runs media_delwatch_test.go (NWP-20270101-01): Q013's delete-watch measurement in
# mediad (media_delwatch.go), off unless NOWHERE_MEDIA_DELWATCH=measure, counts only. A new suite because no media
# suite runs a kernel watch: each pins one seal, serve or restore path. --mutate re-runs it with each check broken in
# turn, restoring the files on exit. Each mutant must be CONVICTED by a `--- FAIL` of the test it names; one that fails
# to apply or to compile counts as a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
FILES=(media_delwatch.go mediafs.go)
trap 'for f in "${FILES[@]}"; do [ -f "$W/$f.orig" ] && cp -f "$W/$f.orig" "$f"; done; rm -rf "$W"' EXIT
RUN=(go test -count=1 -run 'TestMediaDelWatch' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

for f in "${FILES[@]}"; do cp "$f" "$W/$f.orig"; done
fails=0
mut() { # mut <label> <test> <file> <python-regex pattern> <repl>
  local label="$1" test="$2" file="$3" res rc nl=$'\n'
  if ! python3 - "$file" "$4" "$5" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or len(re.findall(pat,s,flags=re.S))!=1: sys.exit(1)
open(p,'w').write(n)
PY
  then
    echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); cp -f "$W/$file.orig" "$file"; return
  fi
  res=$("${RUN[@]}" 2>&1); rc=$?
  if score_mutant "$label" "$rc" "$res"; then
    if [[ "$nl$res" != *"$nl--- FAIL: $test "* ]]; then
      echo "  WRONG     $label -- convicted, but not by $test"; fails=$((fails+1))
    fi
  else
    fails=$((fails+1))
  fi
  cp -f "$W/$file.orig" "$file"
}
mut "M1 the flag check removed" TestMediaDelWatchOffUnlessMeasure media_delwatch.go \
  '\tif os\.Getenv\(delWatchFlag\) != delWatchOn \{\n\t\treturn nil\n\t\}\n' ''
mut "M2 the own-prefix check removed" TestMediaDelWatchOwnTemps media_delwatch.go \
  '\t\t\tcase delWatchOwn\(e\.name\):\n\t\t\t\tw\.c\.own\+\+\n' ''
mut "M3 a paired move counted as mvout" TestMediaDelWatchMoves media_delwatch.go \
  'if to\[e\.cookie\] \{' 'if false && to[e.cookie] {'
mut "M4 the new-directory watch removed" TestMediaDelWatchNewDirectory media_delwatch.go \
  '(case e\.mask&unix\.IN_CREATE != 0:\n\t\t\tif isDir \{\n)\t\t\t\tw\.walk\(path\)[^\n]*\n' '\1'
mut "M5 ENOSPC classed as other" TestMediaDelWatchAddFailures media_delwatch.go \
  'case errors\.Is\(err, unix\.ENOSPC\):' 'case false:'
mut "M6 the cap ignored" TestMediaDelWatchCap media_delwatch.go \
  'if len\(w\.wds\) >= delWatchMaxDirs \{' 'if false {'
mut "M7 the overflow count dropped" TestMediaDelWatchOverflow media_delwatch.go \
  '\t\t\tw\.c\.overflow\+\+\n' ''
mut "M8 the counts line prints the event name" TestMediaDelWatchLinesHoldNoNames media_delwatch.go \
  '(\t\tevs = append\(evs, delWatchEvent\{)' '\t\tdelWatchPrint(name + "\\n")\n\1'
mut "M9 Stop moved after lander.Stop" TestMediaDelWatchRunMediadOrder mediafs.go \
  '\n\tdelWatch\.Stop\(\)[^\n]*\n(.*?)(\tlander\.Stop\(\)\n)' '\n\1\2\tdelWatch.Stop()\n'
mut "M10 records from a retired watch counted" TestMediaDelWatchRetiredWatchIgnored media_delwatch.go \
  '\t\tif !known \{\n\t\t\tcontinue' '\t\tif false && !known {\n\t\t\tcontinue'
mut "M11 an own-named directory that left keeps its watches" TestMediaDelWatchOwnDirectoryLeavesTree media_delwatch.go \
  '\t\t\tif isDir \{\n\t\t\t\t// It left the tree[^\n]*\n[^\n]*\n\t\t\t\tw\.unwatchBelow\(path\)\n\t\t\t\}\n(\t\t\tif delWatchOwn\(e\.name\) \{\n\t\t\t\tw\.c\.own\+\+\n\t\t\t\tcontinue\n\t\t\t\}\n\t\t\tw\.c\.mvout\+\+\n)' \
  '\1\t\t\tif isDir {\n\t\t\t\tw.unwatchBelow(path)\n\t\t\t}\n'
mut "M12 a read that ends inside a move does not wait for the rest" TestMediaDelWatchMoveOverTwoReads media_delwatch.go \
  'halfMove\(buf\[:n\]\) && len' 'false && halfMove(nil) && len'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
