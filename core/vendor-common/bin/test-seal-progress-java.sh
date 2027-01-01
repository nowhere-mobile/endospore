#!/usr/bin/env bash
# test-seal-progress-java.sh [--mutate] [ProfileActivity.java main.go] -- NWP-20261108-23: the Profile screen's
# seal-progress and partial-save readers (partialOf, partialMessage, partialWhat, sealPhase, sealBytes, sealScope,
# sealScopeLabel, sealScopeIndex, fmtBytes, sealPct) turn the agent's "SEALING <phase> <done> <total>[ <scope>]" frames
# and "DONE PARTIAL:<list>" into the sign-out screen, the Back up now line and the five-segment bar: the screen whose job
# is saying whether it is safe to power off. Eight of them ran under no test (fmtBytes was already run on every boundary
# by core/chooser/test-plan-gate-fmt.sh, and sealScopeLabel was run, through refusalScopeLabel, by tests/end-unsaved).
# This lifts the ten out of ProfileActivity.java into one class (the awk of tests/end-unsaved/run.sh), compiles it with
# core/chooser/tests/seal-progress/SealProgressCases ALONE, and runs it. Two cross-side checks pin the agent's half in
# core/agent/main.go:
#   (a) every `return "X"` of progScopeOf gets a sealScopeLabel other than "your data", and the five logoff legs (vault,
#       de, media, sys, apps) map to the bar's segments 0-4 under `static final int SEGS = 5;`;
#   (b) writeProg still frames "%s %d %d" with the scope appended LAST, and composeSealStatus still prefixes "SEALING ".
# A new scope token or a reordered frame fails by name.
#
# NWP-20270107-07 (docs/product-decisions.md 2026-12-24 "a time left has to be a range a person can plan by"; backlog
# "The sign-out shows no time left for almost all of its length ..." and "One unanswered status poll ends the sign-out
# screen's wait ..."): the sign-out screen's poll loop RUNS here. lift_loop takes doLogoffImpl from `boolean sealFailed`
# to the end of its `while (true) { ... }` block, with sealStatus(String[]) and sealReasonOf, into SignOutLifted; it is
# compiled with SignOutWait.java, RestorePhase.java, SweepEstimate.java and core/chooser/tests/seal-progress/
# SignOutWaitCases.java over that directory's stubs/, and run on a scripted daemon and clock: W the missing answers (a
# run of them ends the wait after 60 s, one never does) and the endings, T the time left at every SEALING poll that has
# an EST line, N every text without one, R what the reader reads. The pins (comments stripped): `sealStatusReason =
# rep[0];` right after the loop's read, no Log call of doLogoffImpl naming the time, `full` = roundOf + head, and
# SignOutWait.java imports java.* only. A loop that no longer lifts exits 2 (X2). E1-E16 convict them.
#
# It needs a JDK, and it FAILS when there is none (never a skip). javac/java come from PATH, then the build VM's JDK.
# --mutate re-runs the suite against broken copies (S1-S11, E1-E16, X1, X2), each of which must FAIL; a mutant that does not apply
# (INERT) or does not build (BROKEN) counts as a failure, never a pass.
#
#   bash test-seal-progress-java.sh                            # the cases and pins
#   bash test-seal-progress-java.sh --mutate                   # ... plus the mutants
#   bash test-seal-progress-java.sh <ProfileActivity.java> <main.go>   # against other copies
set -uo pipefail
MUTATE=no; args=()
for a in "$@"; do
  case "$a" in
    --mutate) MUTATE=yes ;;
    -*) echo "usage: $0 [--mutate] [ProfileActivity.java main.go]" >&2; exit 2 ;;
    *) args+=("$a") ;;
  esac
done
[ "${#args[@]}" = 0 ] || [ "${#args[@]}" = 2 ] || { echo "usage: $0 [--mutate] [ProfileActivity.java main.go]" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
PA=${args[0]:-$ROOT/core/chooser/src/com/nowhere/chooser/ProfileActivity.java}
GO=${args[1]:-$ROOT/core/agent/main.go}
CASES=$ROOT/core/chooser/tests/seal-progress/SealProgressCases.java
# NWP-20270107-07: the sign-out screen's wait, its words and its cases. SWF is the copy suite() compiles; a mutant sets
# its own.
SW=$ROOT/core/chooser/src/com/nowhere/chooser/SignOutWait.java
RP=$ROOT/core/chooser/src/com/nowhere/chooser/RestorePhase.java
SE=$ROOT/core/chooser/src/com/nowhere/chooser/SweepEstimate.java
SWCASES=$ROOT/core/chooser/tests/seal-progress/SignOutWaitCases.java
STUBS=$ROOT/core/chooser/tests/seal-progress/stubs
SWF=$SW
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-seal-progress-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 1
fi
"$JAVAC" -J-Djava.io.tmpdir="$W" -version 2>&1 | sed 's/^/using /' # proves which compiler ran
for f in "$PA" "$GO" "$CASES" "$SW" "$RP" "$SE" "$SWCASES"; do [ -f "$f" ] || { echo "FAIL: $f does not exist"; exit 1; }; done
HELPERS="partialOf partialMessage partialWhat sealPhase sealBytes sealScope sealScopeLabel sealScopeIndex fmtBytes sealPct"

# lift <ProfileActivity.java>: the helpers, signature line to closing brace, as one class.
lift() {
  echo "final class SealLifted {"
  # shellcheck disable=SC2086 # the names are a word list
  members "$1" $HELPERS
  echo "}"
}
# members <ProfileActivity.java> <name>...: those private static methods, package-private.
members() {
  local src="$1" m
  shift
  for m in "$@"; do
    awk -v m="$m" '
      !on && index($0, "private static ") && index($0, " " m "(") { on=1; depth=0 }
      on { print; n=gsub(/\{/,"{"); c=gsub(/\}/,"}"); depth+=n-c; if (depth==0 && n+c>0) exit }
    ' "$src" | sed 's/private static/static/'
  done
}
# gobody <main.go> <signature>: a top-level Go func from its signature line to the closing brace in column 0.
gobody() { awk -v sig="$2" 'index($0, sig) == 1 { on = 1 } on { print } on && /^}/ { exit }' "$1"; }
# lineof <text> <fixed string>: the first line number holding the string ("" if none).
lineof() { printf '%s\n' "$1" | grep -nF -- "$2" | head -n 1 | cut -d: -f1; }

# loop_src <ProfileActivity.java> <SignOutWait.java> <lift|pins>: lift prints doLogoffImpl from `boolean sealFailed` to
# the end of its one `while (true)` block; pins checks the NWP-20270107-07 source pins. 0 pass, 1 a pin failed, 2
# doLogoffImpl or that block was not found.
loop_src() {
  python3 - "$1" "$2" "$3" <<'PY'
import re, sys
pa, sw, mode = sys.argv[1:4]

def strip(s):
    # Drop // and /* */ comments; string and char literals are kept.
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c in '"\'':
            j = i + 1
            while j < n and s[j] != c:
                j += 2 if s[j] == '\\' else 1
            out.append(s[i:j + 1]); i = j + 1
        elif s.startswith('//', i):
            j = s.find('\n', i); i = n if j < 0 else j
        elif s.startswith('/*', i):
            j = s.find('*/', i + 2); i = n if j < 0 else j + 2
            out.append(' ')
        else:
            out.append(c); i += 1
    return ''.join(out)

def close(s, i, o='{', c='}'):
    # The index just past the bracket that closes the one at s[i].
    depth, j = 0, i
    while j < len(s):
        if s[j] == o:
            depth += 1
        elif s[j] == c:
            depth -= 1
            if depth == 0:
                return j + 1
        elif s[j] in '"\'':
            q = s[j]; j += 1
            while j < len(s) and s[j] != q:
                j += 2 if s[j] == '\\' else 1
        j += 1
    return len(s)

def norm(s):
    return re.sub(r'\s+', ' ', s)

src = strip(open(pa, encoding='utf-8').read())
i = src.find('private void doLogoffImpl(')
if i < 0:
    print('  MISS  doLogoffImpl not found in ProfileActivity.java'); sys.exit(2)
b0 = src.find('{', i)
raw = src[b0:close(src, b0)]
decl, loop = 'boolean sealFailed = false;', 'while (true) {'
if raw.count(decl) != 1 or raw.count(loop) != 1 or raw.find(decl) > raw.find(loop):
    print('  MISS  doLogoffImpl holds %d `%s` and %d `%s`, want one of each in that order'
          % (raw.count(decl), decl, raw.count(loop), loop)); sys.exit(2)
if mode == 'lift':
    w = raw.find(loop)
    print(raw[raw.find(decl):close(raw, w + len(loop) - 1)]); sys.exit(0)
body = norm(raw)
bad = []
if body.count('String st = sealStatus(rep); sealStatusReason = rep[0];') != 1 or body.count('sealStatus(') != 1:
    bad.append('`sealStatusReason = rep[0];` does not follow the one read of the loop')
if body.count('final String full = roundOf + head;') != 1:
    bad.append('`full` is no longer roundOf + head: the time belongs to the muted span only')
for m in re.finditer(r'\bLog\.[a-z]+\(', body):
    a = body[m.end() - 1:close(body, m.end() - 1, '(', ')')]
    if re.search(r'\b(timeLeft|rep|warn|SignOutWait)\b', a):
        bad.append('a Log call names the time left: %s' % a[:80])
sws = strip(open(sw, encoding='utf-8').read())
imps = re.findall(r'^\s*import\s+(?:static\s+)?([\w.]+)', sws, re.M)
if any(not x.startswith('java.') for x in imps) or re.search(r'\bandroid\b', sws):
    bad.append('SignOutWait.java reaches past java.* (imports %s)' % ', '.join(imps))
for b in bad:
    print('  PIN   (NWP-20270107-07) ' + b)
if not bad:
    print('ok   the sign-out wait pins')
sys.exit(1 if bad else 0)
PY
}
# lift_loop <ProfileActivity.java> <loop text>: the sign-out loop and its reader as one class. The loop's results become
# fields.
lift_loop() {
  echo "package com.nowhere.chooser;"
  echo "import java.io.BufferedReader;"
  echo "import java.io.InputStreamReader;"
  echo "import android.util.TypedValue;"
  echo "import android.view.View;"
  echo "final class SignOutLifted {"
  echo "  static final int MUTED = 0xFF888888;"
  echo "  volatile String sealStatusReason;"
  echo "  boolean sealFailed; String failWhy, failReason, partial;"
  echo "  void runOnUiThread(Runnable r) { r.run(); }"
  # shellcheck disable=SC2086 # the names are a word list
  members "$1" $HELPERS sealStatus sealReasonOf
  echo "  void loop(TextView tv, SealBar bar) {"
  printf '%s\n' "$2"
  echo "    this.sealFailed = sealFailed; this.failWhy = failWhy; this.failReason = failReason; this.partial = partial;"
  echo "  }"
  echo "}"
}

# suite <ProfileActivity.java> <main.go>: 0 pass, 1 a case or pin failed, 2 an extraction missed, 3 did not compile.
suite() {
  local pa="$1" go="$2" d m n segs scopes tok wbody cbody sprl addl asl loop out rc
  d=$(mktemp -d -p "$W") || return 2
  lift "$pa" > "$d/SealLifted.java"
  for m in $HELPERS; do
    grep -q " $m(" "$d/SealLifted.java" || { echo "  MISS  $m not extracted from ProfileActivity.java"; return 2; }
  done
  segs=$(grep -cF 'static final int SEGS = 5;' "$pa")
  [ "$segs" = 1 ] || { echo "  PIN   SealBar is no longer 'static final int SEGS = 5;' (found $segs)"; return 1; }

  # (a) the agent's scope tokens
  wbody=$(gobody "$go" 'func progScopeOf(')
  [ -n "$wbody" ] || { echo "  MISS  func progScopeOf( not found in main.go"; return 2; }
  scopes=$(printf '%s\n' "$wbody" | sed -n 's/.*return "\([^"]*\)".*/\1/p')
  for tok in $scopes; do
    case "$tok" in *[!a-z0-9_]*) echo "  PIN   progScopeOf returns \"$tok\", outside [a-z0-9_]: the readers' scope list cannot carry it"; return 1 ;; esac
  done
  n=$(printf '%s\n' "$scopes" | grep -c .)
  [ "$n" -ge 7 ] || { echo "  MISS  progScopeOf holds $n return literals, want at least 7 (the control)"; return 2; }
  for tok in vault de media sys apps; do
    case " $(echo $scopes) " in *" $tok "*) ;; *) echo "  PIN   progScopeOf no longer emits the logoff leg $tok"; return 1 ;; esac
  done

  # (b) the frame: writeProg "%s %d %d" + scope last; composeSealStatus "SEALING " prefix
  wbody=$(gobody "$go" 'func writeProg(')
  [ -n "$wbody" ] || { echo "  MISS  func writeProg( not found in main.go"; return 2; }
  n=$(printf '%s\n' "$wbody" | grep -cF 'fmt.Sprintf("%s %d %d", phase, done, total)')
  [ "$n" = 1 ] || { echo "  PIN   writeProg frame is no longer one fmt.Sprintf(\"%s %d %d\", phase, done, total) ($n)"; return 1; }
  sprl=$(lineof "$wbody" 'fmt.Sprintf("%s %d %d", phase, done, total)')
  n=$(printf '%s\n' "$wbody" | grep -cE '^[[:space:]]*line \+= ')
  [ "$n" = 1 ] || { echo "  PIN   writeProg appends to the frame $n times, want exactly the scope"; return 1; }
  addl=$(printf '%s\n' "$wbody" | grep -nE '^[[:space:]]*line \+= ' | head -n 1 | cut -d: -f1)
  asl=$(printf '%s\n' "$wbody" | sed -n "${addl}p")
  case "$asl" in *'line += " " + sc'*) ;; *) echo "  PIN   writeProg no longer appends the scope as line += \" \" + sc"; return 1 ;; esac
  [ "$addl" -gt "$sprl" ] || { echo "  PIN   writeProg appends the scope before the byte pair, not LAST"; return 1; }
  n=$(printf '%s\n' "$wbody" | sed -n "$((addl + 1)),\$p" | grep -cE '^[[:space:]]*line = ')
  [ "$n" = 0 ] || { echo "  PIN   writeProg reassigns the frame after the scope is appended"; return 1; }
  cbody=$(gobody "$go" 'func composeSealStatus(')
  [ -n "$cbody" ] || { echo "  MISS  func composeSealStatus( not found in main.go"; return 2; }
  [[ "$cbody" == *'"SEALING " + p'* ]] || { echo "  PIN   composeSealStatus no longer prefixes the line with \"SEALING \" + p"; return 1; }

  cp "$CASES" "$d/"
  out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d" "$d/SealLifted.java" "$d/SealProgressCases.java" 2>&1) \
    || { echo "  BUILD javac failed"; printf '%s\n' "$out" | head -20; return 3; }
  # shellcheck disable=SC2086 # the scope tokens are a word list
  out=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$d" SealProgressCases $scopes 2>&1); rc=$?
  printf '%s\n' "$out" | grep -v '^ok ' | sed 's/^/  /'
  [ "$rc" = 0 ] || return 1

  # NWP-20270107-07: the sign-out loop and its reader, run, then the pins.
  loop=$(loop_src "$pa" "$SWF" lift); rc=$?
  [ "$rc" = 0 ] || { printf '%s\n' "$loop"; return 2; }
  lift_loop "$pa" "$loop" > "$d/SignOutLifted.java"
  for m in sealStatus sealReasonOf; do
    grep -qF "static String $m(String" "$d/SignOutLifted.java" || { echo "  MISS  $m not extracted from ProfileActivity.java"; return 2; }
  done
  out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -sourcepath "$STUBS" -d "$d" "$d/SignOutLifted.java" "$SWF" "$RP" "$SE" "$SWCASES" 2>&1) \
    || { echo "  BUILD javac failed (the sign-out loop)"; printf '%s\n' "$out" | head -20; return 3; }
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dstdout.encoding=UTF-8 -cp "$d" com.nowhere.chooser.SignOutWaitCases 2>&1); rc=$?
  printf '%s\n' "$out" | grep -v '^ok ' | sed 's/^/  /'
  [ "$rc" = 0 ] || return 1
  out=$(loop_src "$pa" "$SWF" pins); rc=$?
  printf '%s\n' "$out" | grep -v '^ok ' | sed 's/^/  /'
  return "$rc"
}

echo "== $PA + $GO"
suite "$PA" "$GO"; rc=$?
[ "$rc" = 0 ] || { echo "FAILED (rc=$rc)"; [ "$rc" = 2 ] && exit 2; exit 1; }
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl"; exit 1; }
FAILS=0
# mut <label> <pa|go|sw> <anchor> <replacement> [<want> [<anchor2> <replacement2>]]: each anchor is a fixed string
# that occurs once in the target. With <want>, a conviction must print it (the named case or pin), not fail elsewhere.
mut() {
  local label="$1" which="$2" anchor="$3" repl="$4" want="${5:-}" anchor2="${6:-}" repl2="${7:-}" src d m n out rc
  case "$which" in pa) src="$PA" ;; go) src="$GO" ;; sw) src="$SW" ;; esac
  n=$(grep -cF -- "$anchor" "$src")
  if [ "$n" != 1 ]; then echo "  ERROR     $label -- anchor occurs $n times, want 1"; FAILS=$((FAILS + 1)); return; fi
  if [ -n "$anchor2" ]; then
    n=$(grep -cF -- "$anchor2" "$src")
    if [ "$n" != 1 ]; then echo "  ERROR     $label -- anchor2 occurs $n times, want 1"; FAILS=$((FAILS + 1)); return; fi
  fi
  d=$(mktemp -d -p "$W") || { FAILS=$((FAILS + 1)); return; }
  m="$d/$(basename "$src")"
  cp "$src" "$m"
  A="$anchor" B="$repl" perl -0pi -e 's/\Q$ENV{A}\E/$ENV{B}/' "$m" || { echo "  ERROR     $label -- perl failed"; FAILS=$((FAILS + 1)); return; }
  if [ -n "$anchor2" ]; then
    A="$anchor2" B="$repl2" perl -0pi -e 's/\Q$ENV{A}\E/$ENV{B}/' "$m" || { echo "  ERROR     $label -- perl failed"; FAILS=$((FAILS + 1)); return; }
  fi
  if cmp -s "$src" "$m"; then echo "  INERT     $label -- the mutation changed nothing"; FAILS=$((FAILS + 1)); return; fi
  case "$which" in
    pa) out=$(suite "$m" "$GO") ;;
    go) out=$(suite "$PA" "$m") ;;
    sw) out=$(SWF="$m" suite "$PA" "$GO") ;;
  esac
  rc=$?
  if [ "$rc" = 1 ] && [ -n "$want" ] && [[ "$out" != *"$want"* ]]; then
    echo "  WRONG     $label -- failed, but not on $want"; printf '%s\n' "$out" | head -10; FAILS=$((FAILS + 1)); return
  fi
  case "$rc" in
    1) echo "  convicted $label" ;;
    0) echo "  SURVIVED  $label"; FAILS=$((FAILS + 1)) ;;
    *) echo "  BROKEN    $label (rc=$rc)"; printf '%s\n' "$out" | head -20; FAILS=$((FAILS + 1)) ;;
  esac
}
echo "== mutants"
mut "S1 sealBytes scans from the left" pa 'for (int i = p.length - 2; i >= 1; i--)' 'for (int i = 1; i < p.length - 1; i++)'
mut "S2 sealPct clamp to 100 removed" pa '(pct > 100 ? 100 : (int) pct)' '(int) pct'
mut "S3 sealScope needs 4 fields not 5" pa 'return p.length >= 5 ? p[p.length - 1] : "";' 'return p.length >= 4 ? p[p.length - 1] : "";'
mut "S4 sealScopeIndex maps apps to -1" pa 'case "apps":  return 4;' 'case "apps":  return -1;'
mut "S5 sealScopeLabel loses the sys arm" pa 'case "sys": case "account":    return' 'case "account":    return'
mut "S6 partialWhat drops keys=" pa 'keys = parts.contains("keys=")' 'keys = false'
mut "S7 fmtBytes < 100 becomes <= 100" pa 'Math.round(mb * 10) < 100' 'Math.round(mb * 10) <= 100'
mut "S8 progScopeOf returns a new notes token" go '	case strings.HasSuffix(profile, "#wallet"):' $'	case strings.HasSuffix(profile, "#notes"):\n		return "notes"\n	case strings.HasSuffix(profile, "#wallet"):'
mut "S9 writeProg frame reordered" go 'fmt.Sprintf("%s %d %d", phase, done, total)' 'fmt.Sprintf("%d %d %s", done, total, phase)'
mut "S10 composeSealStatus loses the SEALING prefix" go 'lines := []string{"SEALING " + p}' 'lines := []string{"SEAL " + p}'
mut "S11 progScopeOf returns a hyphenated notes-v2 token" go '	case strings.HasSuffix(profile, "#wallet"):' $'	case strings.HasSuffix(profile, "#notes-v2"):\n		return "notes-v2"\n	case strings.HasSuffix(profile, "#wallet"):'
# NWP-20270107-07: the sign-out loop, its reader and SignOutWait.
mut "E1 a missing answer ends the wait" sw 'return now - since >= LOST_MS;' 'return true;' 'FAIL W1 one lost poll'
mut "E2 no run of missing answers ends it" sw 'return now - since >= LOST_MS;' 'return false;' 'FAIL W4 the 151st in a row leaves'
mut "E3 an answer does not end the run" sw 'losing = false;' '' 'FAIL W3 150 lost, one answer, 150 lost'
mut "E4 60 s to 6 s" sw 'LOST_MS = 60_000L' 'LOST_MS = 6_000L' 'FAIL W4 150 lost polls in a row'
mut "E5 the run timed from the last answer" sw 'losing = false;' 'losing = true; since = now;' 'FAIL W5 two minutes'
mut "E6 the read-on stops at KIND" pa '(l = in.readLine()) != null; )' '(l = in.readLine()) != null && !l.startsWith("KIND"); )' \
  'FAIL R1 two slots read to the end'
mut "E7 the read-on's failure loses SEALING" pa \
  'try { for (String l; (l = in.readLine()) != null; ) if (l.startsWith("EST ")) reason[1] = l; } catch (Exception ignore) {}' \
  'for (String l; (l = in.readLine()) != null; ) if (l.startsWith("EST ")) reason[1] = l;' 'FAIL R4 cut after KIND'
mut "E8 one-slot callers read on" pa 'if (reason.length > 1 && line != null' 'if (line != null' 'FAIL R1 one slot reads line 1 only'
mut "E9 the time only with a byte count" pa 'if (sized || !timeLeft.isEmpty()) {' 'if (sized) {' 'FAIL T1 before any byte count'
mut "E10 the time put into full" pa 'final String full = roundOf + head;' \
  'final String full = roundOf + head + (timeLeft.isEmpty() ? "" : "\n" + timeLeft);' 'FAIL T2 with a byte count' \
  'String warn = (timeLeft.isEmpty() ? "" : "\n" + timeLeft)' 'String warn = (sized || timeLeft.isEmpty() ? "" : "\n" + timeLeft)'
mut "E11 low and high swapped" sw 'Long.parseLong(m.group(1)), Long.parseLong(m.group(2))' \
  'Long.parseLong(m.group(2)), Long.parseLong(m.group(1))' 'FAIL T1 before any byte count, elapsed 0'
mut "E12 elapsed ignored" sw 'Long.parseLong(m.group(3))' '0L' 'FAIL T1 before any byte count, elapsed 30000'
mut "E13 a bad line read as 0" sw '([0-9]{1,18})");' '([0-9]{1,18})?.*");' 'FAIL R6 no time from "EST 96000 150000 x"' \
  'Long.parseLong(m.group(3))' '(m.group(3) == null ? 0L : Long.parseLong(m.group(3)))'
mut "E14 sealStatusReason not set" pa 'sealStatusReason = rep[0];' '' 'FAIL W7 FAILED NOCREDIT with its reason'
mut "E15 sealStatusReason not set right after the read (pin)" pa 'sealStatusReason = rep[0];' '' 'does not follow the one read' \
  'if (st == null) st = "";' 'sealStatusReason = rep[0]; if (st == null) st = "";'
mut "E16 the time logged (pin)" pa 'final String timeLeft = SignOutWait.line(rep[1]);' \
  'final String timeLeft = SignOutWait.line(rep[1]); Log.i("NowhereProfile", timeLeft);' 'a Log call names the time left'
# X1: a helper missing from ProfileActivity.java must exit 2 at the script boundary, not 1.
d=$(mktemp -d -p "$W") || exit 2
sed 's/ partialMessage(/ partialMessageGone(/' "$PA" > "$d/ProfileActivity.java"
cmp -s "$PA" "$d/ProfileActivity.java" && { echo "  INERT     X1 -- the rename changed nothing"; FAILS=$((FAILS + 1)); }
bash "$0" "$d/ProfileActivity.java" "$GO" >/dev/null 2>&1; rc=$?
if [ "$rc" = 2 ]; then echo "  convicted X1 missing helper exits 2"; else echo "  BROKEN    X1 missing helper exited $rc, want 2"; FAILS=$((FAILS + 1)); fi
# X2: a sign-out loop that no longer lifts must exit 2 as well.
awk '/private void doLogoffImpl\(/ { on = 1 } on && /while \(true\) \{/ { sub(/while \(true\)/, "for (;;)"); on = 0 } { print }' "$PA" > "$d/ProfileActivity.java"
cmp -s "$PA" "$d/ProfileActivity.java" && { echo "  INERT     X2 -- the edit changed nothing"; FAILS=$((FAILS + 1)); }
bash "$0" "$d/ProfileActivity.java" "$GO" >/dev/null 2>&1; rc=$?
if [ "$rc" = 2 ]; then echo "  convicted X2 a loop that does not lift exits 2"; else echo "  BROKEN    X2 exited $rc, want 2"; FAILS=$((FAILS + 1)); fi
[ "$FAILS" = 0 ] || { echo "FAILED: $FAILS mutant(s) not convicted"; exit 1; }
echo "== all mutations convicted"
