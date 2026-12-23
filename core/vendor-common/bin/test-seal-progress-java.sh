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
# NWP-20270101-04 (docs/product-decisions.md 2026-12-12 "show an estimated time left for the Auto sweep, sign-out and
# sign-in, from the profile's own past timings"; backlog "Show an estimated time left for the Auto sweep, sign-out and
# sign-in, from this profile's own past timings", the sign-out slice): SignOutEstimate.java (pure Java) is compiled with
# SweepEstimate.java (the words) and core/chooser/tests/seal-progress/SignOutEstimateCases.java and RUN: T1 the upload
# rate counts only consecutive save frames of one segment; T2 no line before MIN_RATE_MS (5000 ms) of save time; T3 no
# line on segments 0-3, and on segment 4 (apps) 100 MB left at 1 MB/s reads "About 1-3 minutes left"; T4 later frames
# of that leg do not change it; T5 "Taking longer than usual" at estAt + high + 1, not at estAt + high; T6 a new round
# clears it and the next round's apps leg makes a new one; T7 no bytes left, no line. The pins (comments stripped) hold
# doLogoffImpl to: one `final SignOutEstimate est`, before the SEALING block; one est.frame( inside that block, after
# `final boolean newRound` and before runOnUiThread, with estLine read between them; estLine only in `warn` (the muted
# span), never in `full` or `head`; no Log call naming estLine, dt or est. SignOutEstimate.java imports java.* only.
# M1-M9 convict them; M9 runs a copy of core/chooser/test-landing-line-java.sh whose P28 tuple lacks
# SignOutEstimate.java, and that copy must fail on P28.
#
# It needs a JDK, and it FAILS when there is none (never a skip). javac/java come from PATH, then the build VM's JDK.
# --mutate re-runs the suite against broken copies (S1-S11, X1, M1-M9), each of which must FAIL; a mutant that does not apply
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
# NWP-20270101-04: the sign-out estimate, its words and its cases. SOF / SEF are the copies suite() compiles; a mutant
# sets its own.
SO=$ROOT/core/chooser/src/com/nowhere/chooser/SignOutEstimate.java
SE=$ROOT/core/chooser/src/com/nowhere/chooser/SweepEstimate.java
SOCASES=$ROOT/core/chooser/tests/seal-progress/SignOutEstimateCases.java
SOF=$SO; SEF=$SE
LLSUITE=$ROOT/core/chooser/test-landing-line-java.sh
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
for f in "$PA" "$GO" "$CASES" "$SO" "$SE" "$SOCASES" "$LLSUITE"; do [ -f "$f" ] || { echo "FAIL: $f does not exist"; exit 1; }; done
HELPERS="partialOf partialMessage partialWhat sealPhase sealBytes sealScope sealScopeLabel sealScopeIndex fmtBytes sealPct"

# lift <ProfileActivity.java>: the helpers, signature line to closing brace, as one class.
lift() {
  local src="$1" m
  echo "final class SealLifted {"
  for m in $HELPERS; do
    awk -v m="$m" '
      !on && index($0, "private static ") && index($0, " " m "(") { on=1; depth=0 }
      on { print; n=gsub(/\{/,"{"); c=gsub(/\}/,"}"); depth+=n-c; if (depth==0 && n+c>0) exit }
    ' "$src" | sed 's/private static/static/'
  done
  echo "}"
}
# gobody <main.go> <signature>: a top-level Go func from its signature line to the closing brace in column 0.
gobody() { awk -v sig="$2" 'index($0, sig) == 1 { on = 1 } on { print } on && /^}/ { exit }' "$1"; }
# lineof <text> <fixed string>: the first line number holding the string ("" if none).
lineof() { printf '%s\n' "$1" | grep -nF -- "$2" | head -n 1 | cut -d: -f1; }

# sopins <ProfileActivity.java> <SignOutEstimate.java>: the NWP-20270101-04 source pins. 0 pass, 1 a pin failed,
# 2 doLogoffImpl or its SEALING block was not found.
sopins() {
  python3 - "$1" "$2" <<'PY'
import re, sys
pa, so = sys.argv[1], sys.argv[2]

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
body = norm(src[b0:close(src, b0)])
sk = 'if (st.startsWith("SEALING")) {'
if body.count(sk) != 1:
    print('  MISS  doLogoffImpl holds %d SEALING blocks, want 1' % body.count(sk)); sys.exit(2)
k = body.find(sk)
s0 = k + len(sk) - 1
seal = body[s0:close(body, s0)]
bad = []
decl = 'final SignOutEstimate est = new SignOutEstimate();'
if body.count(decl) != 1 or body.find(decl) > k:
    bad.append('no one `%s` before the SEALING block' % decl)
fr = 'est.frame(sv, segIdx, newRound, dt[0], dt[1], android.os.SystemClock.elapsedRealtime());'
el = 'final String estLine = est.line(android.os.SystemClock.elapsedRealtime());'
nr, f, e, ro = seal.find('final boolean newRound'), seal.find(fr), seal.find(el), seal.find('runOnUiThread(')
if body.count('est.frame(') != 1 or seal.count(fr) != 1 or not (0 <= nr < f < ro):
    bad.append('est.frame( is not once, inside the SEALING block, after `final boolean newRound` and before runOnUiThread')
if body.count('est.line(') != 1 or seal.count(el) != 1 or not (f < e < ro):
    bad.append('estLine is not read once, after est.frame( and before runOnUiThread')
warn = ('String warn = (estLine.isEmpty() ? "" : "\\n" + estLine) + "\\n\\nKeep this screen open until it\'s done.'
        '\\nLeaving now can lose your latest changes.";')
if seal.count(warn) != 1:
    bad.append('the estimate does not lead `warn` (the muted span), or the warning sentence changed')
if seal.count('final String full = roundOf + head;') != 1:
    bad.append('`full` is no longer roundOf + head: the estimate belongs to the muted span only')
h0 = seal.find('final String head =')
if h0 < 0 or 'est' in re.findall(r'\b\w+\b', seal[h0:seal.find(';', h0)]) \
        or 'estLine' in seal[h0:seal.find(';', h0)]:
    bad.append('`head` is missing or names the estimate')
rest = body.replace(warn, '').replace(el, '')
if 'estLine' in rest:
    bad.append('estLine is used outside `warn`')
for m in re.finditer(r'\bLog\.[a-z]+\(', body):
    a = body[m.end() - 1:close(body, m.end() - 1, '(', ')')]
    if re.search(r'\b(estLine|dt|est)\b', a):
        bad.append('a Log call names the estimate, the byte pair or est: %s' % a[:80])
sos = strip(open(so, encoding='utf-8').read())
imps = re.findall(r'^\s*import\s+(?:static\s+)?([\w.]+)', sos, re.M)
if any(not x.startswith('java.') for x in imps) or re.search(r'\bandroid\b', sos):
    bad.append('SignOutEstimate.java reaches past java.* (imports %s)' % ', '.join(imps))
for b in bad:
    print('  PIN   (NWP-20270101-04) ' + b)
if not bad:
    print('ok   the sign-out estimate pins')
sys.exit(1 if bad else 0)
PY
}

# suite <ProfileActivity.java> <main.go>: 0 pass, 1 a case or pin failed, 2 an extraction missed, 3 did not compile.
suite() {
  local pa="$1" go="$2" d m n segs scopes tok wbody cbody sprl addl asl out rc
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

  # NWP-20270101-04: the sign-out estimate, its words (SEF) and its cases, then the pins.
  out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d" "$SOF" "$SEF" "$SOCASES" 2>&1) \
    || { echo "  BUILD javac failed (SignOutEstimate)"; printf '%s\n' "$out" | head -20; return 3; }
  out=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$d" com.nowhere.chooser.SignOutEstimateCases 2>&1); rc=$?
  printf '%s\n' "$out" | grep -v '^ok ' | sed 's/^/  /'
  [ "$rc" = 0 ] || return 1
  out=$(sopins "$pa" "$SOF"); rc=$?
  printf '%s\n' "$out" | grep -v '^ok ' | sed 's/^/  /'
  return "$rc"
}

echo "== $PA + $GO"
suite "$PA" "$GO"; rc=$?
[ "$rc" = 0 ] || { echo "FAILED (rc=$rc)"; [ "$rc" = 2 ] && exit 2; exit 1; }
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl"; exit 1; }
FAILS=0
# mut <label> <pa|go|so|se> <anchor> <replacement> [<want> [<anchor2> <replacement2>]]: each anchor is a fixed string
# that occurs once in the target. With <want>, a conviction must print it (the named case or pin), not fail elsewhere.
mut() {
  local label="$1" which="$2" anchor="$3" repl="$4" want="${5:-}" anchor2="${6:-}" repl2="${7:-}" src d m n out rc
  case "$which" in pa) src="$PA" ;; go) src="$GO" ;; so) src="$SO" ;; se) src="$SE" ;; esac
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
    so) out=$(SOF="$m" suite "$PA" "$GO") ;;
    se) out=$(SEF="$m" suite "$PA" "$GO") ;;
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
# NWP-20270101-04: the sign-out estimate.
SOD='SignOutEstimate.java'
mut "M1 the rate counts a cross-seg delta (T1)" so 'if (paired && prevSeg == seg) {' 'if (paired) {' 'FAIL T1 seg change'
mut "M2 MIN_RATE_MS 0 (T2)" so 'static final long MIN_RATE_MS = 5000L;' 'static final long MIN_RATE_MS = 0L;' 'FAIL T2 no line'
mut "M3 LAST_SEG 3 (T3)" so 'static final int LAST_SEG = 4;' 'static final int LAST_SEG = 3;' 'FAIL T3 no line on seg 3'
mut "M4 re-estimate every frame (T4)" so 'if (!made && seg == LAST_SEG' 'if (seg == LAST_SEG' 'FAIL T4 the range did not'
mut "M5 the overrun at >= high (T5, SweepEstimate copy)" se 'return now - estAt > high;' 'return now - estAt >= high;' 'FAIL T5 at estAt + high: still'
mut "M6 a new round does not clear the estimate (T6)" so 'made = false;' ';' 'FAIL T6 second round range'
mut "M7 est.frame( moved out of the SEALING block (pin)" pa \
  'est.frame(sv, segIdx, newRound, dt[0], dt[1], android.os.SystemClock.elapsedRealtime());' '' \
  'est.frame( is not once, inside the SEALING block' \
  'final SignOutEstimate est = new SignOutEstimate();' \
  $'final SignOutEstimate est = new SignOutEstimate();\n                est.frame(false, -1, false, 0, 0, android.os.SystemClock.elapsedRealtime());'
mut "M8 estLine put into full (pin)" pa 'final String full = roundOf + head;' \
  'final String full = roundOf + head + (estLine.isEmpty() ? "" : "\n" + estLine);' '`full` is no longer roundOf + head'
# M9: P28 of core/chooser/test-landing-line-java.sh lets SignOutEstimate.java read SweepEstimate. A copy of that suite
# without SignOutEstimate.java in its tuple runs in a mirror of core/chooser (the same src/, tests/ and manifest, and
# ../agent), so its HERE paths resolve, and it must fail on P28 naming SignOutEstimate.java.
m9() {
  local d ch anchor n out rc
  anchor="if fn not in ('LandingNoticeActivity.java', 'SweepEstimate.java', 'SignOutEstimate.java', 'RestorePhase.java') and 'SweepEstimate.' in o28:"
  n=$(grep -cF -- "$anchor" "$LLSUITE")
  if [ "$n" != 1 ]; then echo "  ERROR     M9 -- the P28 tuple occurs $n times in test-landing-line-java.sh, want 1"; FAILS=$((FAILS + 1)); return; fi
  d=$(mktemp -d -p "$W") || { FAILS=$((FAILS + 1)); return; }
  ch="$d/chooser"; mkdir "$ch" || { FAILS=$((FAILS + 1)); return; }
  ln -s "$ROOT/core/chooser/src" "$ch/src"; ln -s "$ROOT/core/chooser/tests" "$ch/tests"
  ln -s "$ROOT/core/chooser/AndroidManifest.xml" "$ch/AndroidManifest.xml"; ln -s "$ROOT/core/agent" "$d/agent"
  cp "$LLSUITE" "$ch/test-landing-line-java.sh"
  A="$anchor" B="if fn not in ('LandingNoticeActivity.java', 'SweepEstimate.java', 'RestorePhase.java') and 'SweepEstimate.' in o28:" \
    perl -0pi -e 's/\Q$ENV{A}\E/$ENV{B}/' "$ch/test-landing-line-java.sh"
  if cmp -s "$LLSUITE" "$ch/test-landing-line-java.sh"; then echo "  INERT     M9 -- the mutation changed nothing"; FAILS=$((FAILS + 1)); return; fi
  out=$(bash "$ch/test-landing-line-java.sh" 2>&1); rc=$?
  if [ "$rc" != 0 ] && [[ "$out" == *"(P28) $SOD reads SweepEstimate"* ]]; then
    echo "  convicted M9 P28 tuple without $SOD (test-landing-line-java.sh fails P28)"
  else
    echo "  SURVIVED  M9 P28 tuple without $SOD (rc=$rc)"; printf '%s\n' "$out" | tail -10; FAILS=$((FAILS + 1))
  fi
}
m9
# X1: a helper missing from ProfileActivity.java must exit 2 at the script boundary, not 1.
d=$(mktemp -d -p "$W") || exit 2
sed 's/ partialMessage(/ partialMessageGone(/' "$PA" > "$d/ProfileActivity.java"
cmp -s "$PA" "$d/ProfileActivity.java" && { echo "  INERT     X1 -- the rename changed nothing"; FAILS=$((FAILS + 1)); }
bash "$0" "$d/ProfileActivity.java" "$GO" >/dev/null 2>&1; rc=$?
if [ "$rc" = 2 ]; then echo "  convicted X1 missing helper exits 2"; else echo "  BROKEN    X1 missing helper exited $rc, want 2"; FAILS=$((FAILS + 1)); fi
[ "$FAILS" = 0 ] || { echo "FAILED: $FAILS mutant(s) not convicted"; exit 1; }
echo "== all mutations convicted"
