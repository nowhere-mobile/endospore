#!/usr/bin/env bash
# test-appgone-record-java.sh [--mutate] -- an UNINSTALL is recorded in files/nowhere-appgone.list as well as the Off
# record, an Off never is, and a re-keep retires both lines (NWP-20261023-10).
#
# WHY THIS IS COMMITTED. nowhere-appoff.list holds Offs and uninstalls alike (DECIDED 2026-09-26), so the account
# tombstone the 2026-09-06 decision needs cannot go live without tombstoning every Off: with the flag on, one Off on
# one handset would delete the app from every signed-in handset. The chooser half of the split is a second file, the
# uninstall record, written only by the two uninstall writers (the logoff prune's `uninstalled` set -- never its `drop`
# set, which also holds bundled-system apps -- and the phantom-line reconcile), retired with the Off line by
# clearTurnedOff. Its consumer is roamd's appcode_seal; until that lands nothing reads it.
#
# WHAT RUNS. core/chooser/tests/appgone-record/run.sh lifts recordUninstalled, readUninstalled, clearUninstalled,
# APPKEEP_LOCK and writeAtomic with its seam from StoreInstaller.java, and keepSetAll from ProfileActivity.java, by
# signature, and runs AppgoneRecordCases. The call sites need an Activity and cannot be lifted, so they are PINNED in
# code only (comments dropped, string literals emptied except the file name): captureAppCode passes `uninstalled`
# after its recordTurnedOff loop, reconcilePhantomKeepLines passes `drop`, clearTurnedOff starts with
# clearUninstalled, no Off writer calls recordUninstalled, and only StoreInstaller.java names the file.
#
# NWP-20270107-21 (backlog row "An app installed in a session whose app code did not get stored at the sign-out is
# written down as uninstalled at the next sign-in, and that session's sign-out drops its data from the profile"): run.sh
# lifts the login-time reconcile itself too and runs PhantomReconcileCases on real files. T1-T14 are sign-ins: an app
# whose code was not stored stays kept (T1-T3), also when the code list is missing or unreadable (T5, T6), at later
# sign-ins (T7, T8) and across the wait for the store (T9); a real phantom is still pruned with its three records (T4,
# T10, T14); the entries of nowhere-appmissing.list end when they should (T11, T12). Mutants N1-N10 must each be
# convicted by the case named with it. LastSaveCopy.java is the third file a mutant can edit.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS (exit 2), like the other javac suites.
#
#   bash test-appgone-record-java.sh            # the cases and the pins
#   bash test-appgone-record-java.sh --mutate   # ... plus broken copies that must each FAIL them
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PA0="$HERE/src/com/nowhere/chooser/ProfileActivity.java"
SI0="$HERE/src/com/nowhere/chooser/StoreInstaller.java"
LS="$HERE/src/com/nowhere/chooser/LastSaveCopy.java"
PA="${PA:-$PA0}"
SI="${SI:-$SI0}"
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
RUN="$HERE/tests/appgone-record/run.sh"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip: install a JDK or run it on the" \
       "build VM." >&2
  exit 2
fi
export JAVAC JAVA
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
[ -f "$PA" ] && [ -f "$SI" ] && [ -f "$LS" ] && [ -f "$RUN" ] || { echo "FAIL: missing $PA, $SI, $LS or $RUN" >&2; exit 2; }

# The one temp root: run.sh and every mutant live inside it, and the EXIT trap removes it on every path.
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export W

# ⚠ Every match reads its input to the end (a here-string or a count, never `cmd | grep -q`): under pipefail grep -q
# can SIGPIPE its producer and flip an absence check.
# codeonly: each line reduced to CODE -- comments dropped, string, char and text-block literals emptied. Same scanner
# as test-playdep-lock.sh.
codeonly(){ awk -v SQ="'" '
  BEGIN { inblock=0; intext=0 }
  {
    code=""; n=length($0); i=1
    while (i<=n) {
      c=substr($0, i, 1); two=substr($0, i, 2)
      if (inblock) { if (two=="*/") { inblock=0; i+=2 } else i++; continue }
      if (intext) { if (substr($0, i, 3)=="\"\"\"") { intext=0; i+=3 } else i++; continue }
      if (two=="//") break
      if (two=="/*") { inblock=1; i+=2; continue }
      if (substr($0, i, 3)=="\"\"\"") { intext=1; i+=3; code=code "\"\""; continue }
      if (c=="\"" || c==SQ) {
        q=c; i++; start_i=i
        while (i<=n) { d=substr($0, i, 1); if (d=="\\") { i+=2; continue }; if (d==q) break; i++ }
        lit=substr($0, start_i, i-start_i)
        i++; if (q=="\"" && lit=="nowhere-appgone.list") code=code q lit q; else code=code q q; continue
      }
      code=code c; i++
    }
    print code
  }'; }
# method <file> <signature-regex>: the method, code only, from its signature line to the brace that closes it.
# Fails (rc 3) when the anchor is missing or its braces do not balance. Reads to EOF.
method(){ codeonly < "$1" | RE="$2" awk '
  !on && $0 ~ ENVIRON["RE"] { on=1 }
  on && !done { print; n=length($0); for (i=1;i<=n && !done;i++) { c=substr($0,i,1); if (c=="{") d++; else if (c=="}") { d--; if (d==0) done=1 } } }
  END { if (!done) exit 3 }'; }
# rawmethod <file> <signature-regex>: the same lines, comments and literals intact (codeonly keeps one line per line).
rawmethod(){
  local a b
  a=$(codeonly < "$1" | RE="$2" awk '$0 ~ ENVIRON["RE"] { print NR; exit }')
  [ -n "$a" ] || return 3
  b=$(method "$1" "$2" | wc -l) || return 3
  sed -n "${a},$((a + b - 1))p" "$1"
}

# bodyline <body> <regex>: the first line number of the body matching the regex, or empty
firstline(){ RE="$2" awk '$0 ~ ENVIRON["RE"] { print NR; exit }' <<<"$1"; }

# pins <ProfileActivity.java> <StoreInstaller.java>: 0 all hold, 1 a pin failed, 2 an anchor moved.
pins() {
  local pa="$1" si="$2" bad=0 body a b n f hits
  # (d1) captureAppCode: recordUninstalled(this, uninstalled), once, after the recordTurnedOff loop, never drop
  body=$(method "$pa" 'private void captureAppCode\(\) \{') && [ -n "$body" ] || { echo "EXTRACTION FAILED -- captureAppCode" >&2; return 2; }
  a=$(firstline "$body" 'for \(String pkg : uninstalled\) recordTurnedOff\(pkg\);')
  b=$(firstline "$body" 'StoreInstaller\.recordUninstalled\(this, uninstalled\)')
  n=$(grep -cE 'StoreInstaller\.recordUninstalled\(' <<<"$body")
  if [ -n "$a" ] && [ -n "$b" ] && [ "$b" -gt "$a" ] && [ "$n" = 1 ]; then
    echo "  ok    captureAppCode records its uninstalled set, once, after the Off loop"
  else
    echo "  FAIL  captureAppCode does not call StoreInstaller.recordUninstalled(this, uninstalled) once after its recordTurnedOff loop"; bad=1
  fi
  # (d2) reconcilePhantomKeepLines: recordUninstalled(ctx, drop), once, after its recordTurnedOff loop
  body=$(method "$pa" 'static void reconcilePhantomKeepLines\(android\.content\.Context ctx\) \{') && [ -n "$body" ] || { echo "EXTRACTION FAILED -- reconcilePhantomKeepLines" >&2; return 2; }
  a=$(firstline "$body" 'for \(String pkg : drop\) StoreInstaller\.recordTurnedOff\(ctx, pkg\);')
  b=$(firstline "$body" 'StoreInstaller\.recordUninstalled\(ctx, drop\)')
  n=$(grep -cE 'StoreInstaller\.recordUninstalled\(' <<<"$body")
  if [ -n "$a" ] && [ -n "$b" ] && [ "$b" -gt "$a" ] && [ "$n" = 1 ]; then
    echo "  ok    reconcilePhantomKeepLines records its drop set, once, after the Off loop"
  else
    echo "  FAIL  reconcilePhantomKeepLines does not call StoreInstaller.recordUninstalled(ctx, drop) once after its recordTurnedOff loop"; bad=1
  fi
  # (d3) clearTurnedOff's first statement retires the uninstall line
  body=$(method "$si" 'static void clearTurnedOff\(Context ctx, java\.util\.Collection<String> pkgs\) \{') && [ -n "$body" ] || { echo "EXTRACTION FAILED -- clearTurnedOff" >&2; return 2; }
  f=$(sed 1d <<<"$body" | awk 'NF { gsub(/[[:space:]]+/, " "); sub(/^ /, ""); sub(/ $/, ""); print; exit }')
  if [ "$f" = 'clearUninstalled(ctx, pkgs);' ]; then
    echo "  ok    clearTurnedOff's first statement is clearUninstalled(ctx, pkgs);"
  else
    echo "  FAIL  clearTurnedOff's first statement is not clearUninstalled(ctx, pkgs); (it is: ${f:-nothing})"; bad=1
  fi
  # (d4) no Off writer records an uninstall
  for spec in 'setAppModeLocked|private java\.util\.Set<String> setAppModeLocked\(' \
              'confirmDropAndSignOut|private void confirmDropAndSignOut\(' \
              'applyStorageDrop|private void applyStorageDrop\('; do
    n=${spec%%|*}
    body=$(method "$pa" "${spec#*|}") && [ -n "$body" ] || { echo "EXTRACTION FAILED -- $n" >&2; return 2; }
    if grep -qE '(^|[^[:alnum:]_$])recordUninstalled([^[:alnum:]_$]|$)' <<<"$body"; then
      echo "  FAIL  $n calls recordUninstalled -- an Off would be tombstoned"; bad=1
    else
      echo "  ok    $n never calls recordUninstalled"
    fi
  done
  # (d5) only StoreInstaller.java names the file; recordUninstalled and clearUninstalled each name it
  hits=""
  for f in $(find "$HERE/src" -name '*.java' | LC_ALL=C sort); do
    case "$f" in "$PA0") f="$pa" ;; "$SI0") f="$si" ;; esac
    if [ "$(codeonly < "$f" | grep -cF '"nowhere-appgone.list"')" -gt 0 ]; then hits="$hits $(basename "$f")"; fi
  done
  if [ "$hits" = " StoreInstaller.java" ]; then
    echo "  ok    only StoreInstaller.java names \"nowhere-appgone.list\""
  else
    echo "  FAIL  files naming \"nowhere-appgone.list\":${hits:- none} (want exactly StoreInstaller.java)"; bad=1
  fi
  for spec in 'recordUninstalled|static void recordUninstalled\(Context ctx, ' 'clearUninstalled|static void clearUninstalled\(Context ctx, '; do
    n=${spec%%|*}
    body=$(method "$si" "${spec#*|}") && [ -n "$body" ] || { echo "EXTRACTION FAILED -- $n" >&2; return 2; }
    if grep -qF '"nowhere-appgone.list"' <<<"$body"; then
      echo "  ok    $n works on \"nowhere-appgone.list\""
    else
      echo "  FAIL  $n does not name \"nowhere-appgone.list\""; bad=1
    fi
  done
  return "$bad"
}

# suite <ProfileActivity.java> <StoreInstaller.java> <LastSaveCopy.java> -> 0 pass, 1 a case or pin failed (only this may convict a
# mutant), 2 a member did not extract, 3 the lifted classes did not compile. The pins run even when the cases are red.
suite() {
  local rc=0 prc=0
  bash "$RUN" "$1" "$2" "$3" || rc=$?
  [ "$rc" -le 1 ] || [ "$rc" -eq 2 ] || return "$rc"
  pins "$1" "$2" || prc=$?
  [ "$prc" -le 1 ] || return 2
  [ "$rc" -le 1 ] || return "$rc"
  [ "$rc" = 0 ] && [ "$prc" = 0 ] && return 0
  return 1
}

echo "== $PA"
suite "$PA" "$SI" "$LS"; rc=$?
if [ "$rc" -ne 0 ]; then echo "FAILED (rc=$rc)"; [ "$rc" -eq 1 ] && exit 1 || exit 2; fi
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED; one that does not apply or compile is a failure)"
mut() { # mut <label> <PA|SI|LS> <perl-expr> <lines-that-must-change> [<the case that must FAIL>]
  local d m rc changed orig pa si ls out; d=$(mktemp -d -p "$W")
  pa="$PA"; si="$SI"; ls="$LS"
  case "$2" in
    PA) orig="$PA"; m="$d/ProfileActivity.java"; pa="$m" ;;
    SI) orig="$SI"; m="$d/StoreInstaller.java"; si="$m" ;;
    LS) orig="$LS"; m="$d/LastSaveCopy.java"; ls="$m" ;;
    *) echo "  ERROR     $1 -- no file $2"; rm -rf "$d"; return 1 ;;
  esac
  if ! perl -0pe "$3" "$orig" > "$m"; then echo "  ERROR     $1 -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if [ ! -s "$m" ]; then echo "  ERROR     $1 -- the mutant is empty"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$m"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  changed=$(diff "$orig" "$m" | grep -c "^[<>]")
  if [ "$changed" -ne "$4" ]; then
    echo "  ERROR     $1 -- the mutation changed $changed line(s), expected $4"; rm -rf "$d"; return 1; fi
  # a mutant with a named case is convicted by that case alone, so the pins (most of a run's time) are not run for it
  if [ -n "${5:-}" ]; then out=$(bash "$RUN" "$pa" "$si" "$ls" 2>&1); rc=$?
  else out=$(suite "$pa" "$si" "$ls" 2>&1); rc=$?; fi
  rm -rf "$d"
  if [ "$rc" = 1 ] && [ -n "${5:-}" ] && [ "$(grep -cF "  FAIL  $5 " <<<"$out")" = 0 ]; then
    echo "  SURVIVED  $1 -- it failed the suite, but not case $5"; return 1; fi
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) echo "  convicted $1"; return 0 ;;
    *) echo "  BROKEN    $1 -- the mutant did not extract or compile (rc=$rc)"; return 1 ;;
  esac
}
fails=0
mut "C1 captureAppCode records drop (bundled-system apps too) instead of uninstalled" PA 's/recordUninstalled\(this, uninstalled\)/recordUninstalled(this, drop)/' 2 || fails=$((fails+1))
mut "C2 setAppModeLocked's Off branch records an uninstall" PA 's/(\n            recordTurnedOff\(pkg\);\n)/$1            StoreInstaller.recordUninstalled(this, java.util.Collections.singleton(pkg));\n/' 1 || fails=$((fails+1))
mut "C3 clearUninstalled drops its kept guard" SI 's/onDisk\.contains\(p\) && s\.remove\(p\)\) retired\+\+/s.remove(p)) retired++/' 2 || fails=$((fails+1))
mut "C4 recordUninstalled appends a package that is already listed" SI 's/if \(s\.add\(p\.trim\(\)\)\) added\+\+;/s.add(p.trim()); added++;/' 2 || fails=$((fails+1))
mut "C5 clearTurnedOff no longer retires the uninstall line" SI 's/        clearUninstalled\(ctx, pkgs\);[^\n]*\n//' 1 || fails=$((fails+1))
mut "C6 recordUninstalled writes nowhere-appoff.list instead" SI 's/(static void recordUninstalled\(.*?File f = new File\(ctx\.getFilesDir\(\), )"nowhere-appgone\.list"/$1"nowhere-appoff.list"/s' 2 || fails=$((fails+1))
mut "C7 reconcilePhantomKeepLines no longer records its uninstalls" PA 's/            StoreInstaller\.recordUninstalled\(ctx, drop\);[^\n]*\n//' 1 || fails=$((fails+1))
# NWP-20270107-21: the reconcile after a save that did not store the apps' code
mut "N1 the reconcile ignores the last save's answer" PA 's/ != null \|\| !appsStored\) lost\.add/ != null) lost.add/' 2 T2 || fails=$((fails+1))
mut "N2 no answer from the daemon counts as stored" LS 's/if \("NONE"\.equals\(reply\)\) return true;/if (reply == null || reply.isEmpty() || "NONE".equals(reply)) return true;/' 2 T3 || fails=$((fails+1))
mut "N3 apps is found inside a cause" LS 's/if \("apps"\.equals\(it\.substring\(0, it\.indexOf\(\x27=\x27\)\)\)\) return false;/if (it.contains("apps")) return false;/' 2 T4 || fails=$((fails+1))
mut "N4 the code line is ignored" PA 's/codes == null \|\| AppCodeLine\.lineOf\(codes, pkg\) != null \|\| /codes == null || /' 2 T1 || fails=$((fails+1))
mut "N5 the evidence is read after the wait" PA 's/(            java\.io\.File codeFile = .*?            StoreInstaller\.recordMissing\(ctx, lost\);\n)(.*?)(            java\.util\.LinkedHashSet<String> drop = )/$2$1$3/s' 14 T9 || fails=$((fails+1))
mut "N6 the missing record is written after the wait" PA 's/(            StoreInstaller\.recordMissing\(ctx, lost\);\n)(.*?)(            java\.util\.LinkedHashSet<String> drop = )/$2$1$3/s' 2 T9 || fails=$((fails+1))
mut "N7 the missing record is ignored" PA 's/            drop\.removeAll\(missing\);\n//' 1 T7 || fails=$((fails+1))
mut "N8 no code list reads as no line" PA 's/codeFile\.exists\(\) \? SettingsText\.read\(codeFile\) : null;/SettingsText.read(codeFile);/' 2 T5 || fails=$((fails+1))
mut "N9 an unreadable missing record reads empty" SI 's/(readMissing\(Context ctx\) \{.*?)return null;/$1return new java.util.LinkedHashSet<>();/s' 2 T8 || fails=$((fails+1))
mut "N10 pmKnows decides that the app is back" PA 's/ \|\| onDeviceNow\(pm, pkg\)\) over\.add/ || pmKnows(pm, pkg)) over.add/' 2 T11 || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
