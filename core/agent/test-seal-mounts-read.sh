#!/usr/bin/env bash
# test-seal-mounts-read.sh [--mutate] -- two RETRY refusals of a seal: the mount table cannot be read whole, refused
# before anything is walked (NWP-20261109-17), and Android removed the user while the walk read its files, "user-gone"
# (seal_user_gone.go, NWP-20270107-29). The same hook counts the files a save could not open, for one line without a name
# (NWP-20270108-23). Plain: the SealMountsRead, SealUserGone and SealOpenMiss tests plus the PushGuard /
# ParseMediaOverlay tests that pin the refusal sites and the table parser. --mutate applies each of the 31 mutants, M1-M4,
# U1-U13 and N1-N14, to a copy of its file, builds it through `go test -overlay` (the tree itself is never edited, so up
# to four mutants run at once, as memory allows) and runs the SealMountsRead, SealUserGone and SealOpenMiss tests; each
# must be CONVICTED by the named `--- FAIL`. A mutant that fails to apply or to compile is a failure.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
# The files a mutant may break. ci/mutate-gate.sh finds this suite's targets by these names.
FILES=(media_seal.go main.go end_unsaved.go incremental_seal.go seal_user_gone.go)
# Compiling this package takes 3 GB (measured 2026-12-29), so four mutants at once took 12.6 GB and a machine with 15 GB
# swapped until its job timed out. JOBS is one mutant for each 3 GB that is free after 1 GB is left alone, 1 to 4 of them.
# Free is the smallest of MemAvailable and, for each cgroup v2 this shell is in, its limit less what it cannot drop.
free_mb() {
  local free cg max high cur file lim
  free=$(awk '/^MemAvailable:/ {print int($2 / 1024)}' /proc/meminfo)
  cg=$(sed -n 's/^0:://p' /proc/self/cgroup)
  while [ -n "$cg" ] && [ "$cg" != / ]; do
    if read -r max <"/sys/fs/cgroup$cg/memory.max" && read -r high <"/sys/fs/cgroup$cg/memory.high" &&
        read -r cur <"/sys/fs/cgroup$cg/memory.current"; then
      file=$(awk '$1 == "inactive_file" {print $2}' "/sys/fs/cgroup$cg/memory.stat")
      for lim in "$max" "$high"; do
        [ "$lim" != max ] || continue
        lim=$(((lim - cur + ${file:-0}) / 1048576))
        [ "$lim" -ge "$free" ] || free=$lim
      done
    fi
    cg=${cg%/*}
  done 2>/dev/null
  echo "$free"
}
FREE=$(free_mb 2>/dev/null)
JOBS=$(((${FREE:-0} - 1024) / 3072))
[ "$JOBS" -le 4 ] || JOBS=4
[ "$JOBS" -ge 1 ] || JOBS=1

out=$(go test -count=1 -run 'TestSealMountsRead|TestSealUserGone|TestSealOpenMiss|TestPushGuard|TestParseMediaOverlay' . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

echo "== $JOBS mutant(s) at once, ${FREE:-?} MB free"
n=0
# mut <label> <file> <mutator> <convicting test>... -- <mutator> is a python3 program run with the file's text in `s`,
# leaving the mutated text in `s`; it exits 1 when its anchor is not found exactly once. The verdict goes to $W/<n>/verdict.
mut() {
  n=$((n+1))
  while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n; done
  run_mut "$W/$n" "$@" >"$W/verdict.$n" 2>&1 &
}
run_mut() {
  local d="$1" label="$2" file="$3" prog="$4" res want
  shift 4
  mkdir "$d"
  [[ " ${FILES[*]} " == *" $file "* ]] || { echo "  BROKEN    $label -- $file is not in FILES"; return; }
  python3 -c "
import json, os, sys
f, d = sys.argv[1:]
s = pristine = open(f).read()
$prog
if s == pristine:
    sys.exit(1)
open(d + '/' + f, 'w').write(s)
json.dump({'Replace': {os.path.abspath(f): d + '/' + f}}, open(d + '/overlay.json', 'w'))
" "$file" "$d" || { echo "  INERT     $label -- the mutation did not apply"; return; }
  res=$(go test -overlay "$d/overlay.json" -count=1 -run 'TestSealMountsRead|TestSealUserGone|TestSealOpenMiss' . 2>&1)
  if [[ "$res" == *'[build failed]'* ]]; then echo "  BROKEN    $label -- did not compile"; tail -n 15 <<<"$res"; return; fi
  for want in "$@"; do
    if [[ "$res" == *"--- FAIL: $want"* ]]; then echo "  convicted $label by $want"
    else echo "  SURVIVED  $label -- no --- FAIL: $want"; fi
  done
}
# M1: the scanner's error is ignored, so a read error or an over-long line is a short table again.
M1='
old = "if err := sc.Err(); err != nil {"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "if err := sc.Err(); false && err != nil {")
'
# M2: an open error other than "does not exist" is answered as no overlays.
M2='
old = "return nil, err // the table exists"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "return nil, nil // the table exists")
'
# M3: pushProfile ignores the error and walks on the short map.
M3='
old = "\tif uerr != nil {\n\t\tsealRefusedWhy = \"mounts-unread\""
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "\tif false && uerr != nil {\n\t\tsealRefusedWhy = \"mounts-unread\"")
'
# M4: the reason is classed FINAL, so a transient read failure offers the sign-out without saving. Anchored on the
# function's one FINAL case clause, whatever it lists and however it wraps: other slices add FINAL reasons to it
# (NWP-20261111-01 added the locks-changed / unlock-lost four on a second line).
M4='
head = "func refusalReasonFinal(reason string) bool {\n\tswitch reason {\n\tcase \"shrink\","
end = ":\n\t\treturn true\n\t}\n\treturn false\n}"
if s.count(head) != 1:
    sys.exit(1)
i = s.index(head)
j = s.find(end, i)
if j < 0 or "\n\tcase " in s[i + len(head):j]:
    sys.exit(1)
s = s[:j] + ", \"mounts-unread\"" + s[j:]
'
# U1: the look's answer is not used.
U1='
old = "sealKeyGone.Load(); userGone || keyGone {"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "sealKeyGone.Load(); (userGone && false) || keyGone {")
'
# U2: the folder list is read behind the walk, so it holds only what is left.
U2='
early = "\t\ttops = sealTopFolders(src)\n\t\tranges, seen,"
look = "\t\ttopsGone, userGone = sealTopsGone(src, tops) // NWP-20270107-29"
if s.count(early) != 1 or s.count(look) != 1:
    sys.exit(1)
s = s.replace(early, "\t\tranges, seen,").replace(look, "\t\ttops = sealTopFolders(src)\n" + look)
'
# U3, U4: all of the folders, or any of them, instead of more than half.
U3='
old = "gone*2 > len(tops)"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "(gone > 0 && gone == len(tops))")
'
U4='
old = "gone*2 > len(tops)"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "gone > 0")
'
# U5: every error of the look counts as a folder that went away.
U5='
old = "name)); errors.Is(err, fs.ErrNotExist) {"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "name)); err != nil {")
'
# U6: a tree that is itself gone does not count.
U6='
old = " || errors.Is(err, fs.ErrNotExist)\n"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, " || (false && err != nil)\n")
'
# U7, U8: the per-file writer, or the grouped one, does not note its failed open.
U7='
old = "\t\tnoteSealOpenErr(rel, err) // NWP-20270107-29: ENOKEY refuses the whole save, after the walk\n"
end = "\t\treturn false, es, nil     // vanished after the walk -> skip entirely (no header), matches tarDirTo\n"
if s.count(old + end) != 1:
    sys.exit(1)
s = s.replace(old + end, end)
'
U8='
old = "\t\tnoteSealOpenErr(rel, err) // NWP-20270107-29: ENOKEY refuses the whole save, after the walk\n"
end = "\t\treturn false, es, nil     // vanished after the walk -> skip entirely (no header), matches writeTarEntry\n"
if s.count(old + end) != 1:
    sys.exit(1)
s = s.replace(old + end, end)
'
# U9: any failed open says that the key is gone.
U9='
old = "if errors.Is(err, unix.ENOKEY) {"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "if err != nil || errors.Is(err, unix.ENOKEY) {")
'
# U10: the verdict of the last push is not reset.
U10='
old = "\tsealKeyGone.Store(false) // NWP-20270107-29"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "\t// NWP-20270107-29")
'
# U11: the NOWHERE_SEAL_FULL arm does not look.
U11='
old = "\t\ttopsGone, userGone = sealTopsGone(src, tops)\n\t}\n\tpwg.Wait()\n"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "\t}\n\tpwg.Wait()\n")
'
# U12: the look stands behind sealAfterWalkHook, that is later than the end of the walk.
U12='
look = "\t\ttopsGone, userGone = sealTopsGone(src, tops) // NWP-20270107-29: right behind the walk, never later\n"
hook = "\t\tif sealAfterWalkHook != nil {\n\t\t\tsealAfterWalkHook()\n\t\t}\n"
if s.count(look + hook) != 1:
    sys.exit(1)
s = s.replace(look + hook, hook + look)
'
# U13: the reason is classed FINAL, as M4 does it.
U13=${M4//mounts-unread/user-gone}
# N1: a file that no longer exists is counted.
N1='
old = "\tif errors.Is(err, fs.ErrNotExist) {\n\t\treturn\n\t}\n"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "")
'
# N2: every call is counted, not every rel.
N2='
old = "sealOpenMiss[rel] = "
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "sealOpenMiss[fmt.Sprint(rel, len(sealOpenMiss))] = ")
'
# N3: the files of the last push are not forgotten.
N3='
old = "\tsealOpenMissReset()      // NWP-20270108-23"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "\t// NWP-20270108-23")
'
# N4: a file whose stored bytes are kept is counted as missing.
N4='
old = "\t\treturn ess || def\n"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "\t\treturn false && (ess || def)\n")
'
# N5: every file with a "keeping the stored essential span" line (the walk cleared its `seen`) is counted as kept.
N5='
old = "\t\treturn ess || def\n"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "\t\twalked, visited := seen[rel]\n\t\treturn ess || def || (visited && !walked)\n")
'
# N6, N7: the grouped writer, or the per-file one, does not note its failed open: U8 and U7, convicted by the count.
N6=$U8
N7=$U7
# N8: the line is printed for a refused save.
N8='
old = "if mnoFlushed && !refused {"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "if mnoFlushed && (true || !refused) {")
'
# N9: a converge retry that landed keeps the line of the walked manifest.
N9='
old = "\t\tif cvRun != nil && cvRun.landed != nil {\n\t\t\topenMiss = "
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, old.replace("landed != nil {", "landed != nil && false {"))
'
# N10: a file that the package copy the retry took does hold is counted as missing.
N10='
old = "return ess || def || held[rel]\n"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "return ess || def || (false && held[rel])\n")
'
# N11: every file of a package the retry took is counted as kept, whether or not the copy holds it.
N11='
old = "\t\t\tbyUnit[u][rel] = true\n"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, old + "\t\t\theld[rel] = true\n")
'
# N12: the look into that copy has no bound.
N12='
old = "if !time.Now().Before(deadline) || sealStopAsked() {"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "if sealStopAsked() {")
'
# N13: a file whose look did not finish is counted as missing.
N13='
old = "\t\tcase unchecked[rel]:\n"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "\t\tcase false && unchecked[rel]:\n")
'
# N14: a look that a failed read or the bound ended counts as finished.
N14='
old = "done = err == io.EOF && len(chunks) == 0\n"
if s.count(old) != 1:
    sys.exit(1)
s = s.replace(old, "done = true\n")
'
mut "M1 sc.Err() ignored" media_seal.go "$M1" TestSealMountsRead_ReadErrorIsAnError TestSealMountsRead_LongLine
mut "M2 an open error answered as no overlays" media_seal.go "$M2" TestSealMountsRead_ProcMountsOpen
mut "M3 pushProfile ignores the mount-table error" main.go "$M3" TestSealMountsRead_PushRefusesBeforeAnythingIsSpent
mut "M4 mounts-unread classed FINAL" end_unsaved.go "$M4" TestSealMountsRead_ReasonIsRetry
mut "U1 the look is not used" main.go "$U1" TestSealUserGone_Removed
mut "U2 the folder list is read behind the walk" main.go "$U2" TestSealUserGone_Removed
mut "U3 only all folders gone refuses" seal_user_gone.go "$U3" TestSealUserGone_Part
mut "U4 any folder gone refuses" seal_user_gone.go "$U4" TestSealUserGone_OneApp
mut "U5 every Lstat error counts as gone" seal_user_gone.go "$U5" TestSealUserGone_Rule
mut "U6 a missing tree does not count" seal_user_gone.go "$U6" TestSealUserGone_NoTree
mut "U7 writeTarEntrySummed does not note the error" incremental_seal.go "$U7" TestSealUserGone_KeyGone/large
mut "U8 writeGroupedEntrySummed does not note the error" incremental_seal.go "$U8" TestSealUserGone_KeyGone/small
mut "U9 every failed open counts as the key gone" seal_user_gone.go "$U9" TestSealUserGone_KeyGone
mut "U10 the key verdict is not reset" main.go "$U10" TestSealUserGone_KeyGone
mut "U11 the NOWHERE_SEAL_FULL arm does not look" main.go "$U11" TestSealUserGone_Legacy
mut "U12 the look stands behind sealAfterWalkHook" main.go "$U12" TestSealUserGone_AfterWalk
mut "U13 user-gone classed FINAL" end_unsaved.go "$U13" TestSealUserGone_ReasonIsRetry
mut "N1 a vanished file is counted" seal_user_gone.go "$N1" TestSealOpenMiss_Gone
mut "N2 counted per call, not per file" seal_user_gone.go "$N2" TestSealOpenMiss_Once
mut "N3 the noted files are not reset" main.go "$N3" TestSealOpenMiss_Reset
mut "N4 a kept file is counted as missing" main.go "$N4" TestSealOpenMiss_Kept
mut "N5 every file with a keeping line is counted as kept" main.go "$N5" TestSealOpenMiss_Large
mut "N6 the grouped writer does not note the file" incremental_seal.go "$N6" TestSealOpenMiss_Small
mut "N7 the per-file writer does not note the file" incremental_seal.go "$N7" TestSealOpenMiss_Large
mut "N8 the line is printed for a refused save" main.go "$N8" TestSealOpenMiss_Quiet
mut "N9 a landed retry keeps the walked count" main.go "$N9" TestSealOpenMiss_Retry
mut "N10 a file the retry's package copy holds is counted as missing" seal_user_gone.go "$N10" TestSealOpenMiss_VaultRetry/both_phones
mut "N11 every file of a package the retry took is counted as kept" seal_user_gone.go "$N11" TestSealOpenMiss_VaultRetry/a_new_file
mut "N12 the look into the package copy has no bound" seal_user_gone.go "$N12" TestSealOpenMiss_VaultRetry/no_time_to_look
mut "N13 a file with an unfinished look is counted as missing" seal_user_gone.go "$N13" TestSealOpenMiss_VaultRetry/no_time_to_look TestSealOpenMiss_VaultRetry/a_chunk_that_cannot TestSealOpenMiss_Forms
mut "N14 an unfinished look counts as finished" seal_user_gone.go "$N14" TestSealOpenMiss_VaultRetry/no_time_to_look
wait
fails=0
for ((i = 1; i <= n; i++)); do
  verdict=$(<"$W/verdict.$i")
  printf '%s\n' "$verdict"
  if [[ "$verdict" != *'  convicted '* || "$verdict" =~ \ \ (INERT|BROKEN|SURVIVED)\  ]]; then fails=$((fails+1)); fi
done
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
