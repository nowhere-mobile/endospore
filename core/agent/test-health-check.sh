#!/usr/bin/env bash
# test-health-check.sh [--mutate] -- the login daemon's health checks, part 1 (NWP-20261201-08, backlog: The phone cannot
# tell its user about a known fault it could detect). Every 5 minutes of a session roamd's read-only `healthprobe` reads
# `dumpsys activity oom`, the agent reduces it to one line, and rule play-push-frozen fires when Play services' persistent
# process has been cached 15 minutes or more with no GmsCompat binding. GET-HEALTH serves the last results to the gate and
# a session's issue report carries them as health_* keys.
# NWP-20261227-09 adds rule save-failing (health_save.go, health_save_test.go; it reads main.go and health_fix.go): FIRING
# when the last 3 periodic saves failed or were refused, or no save completed for more than twice the save interval.
# NWP-20270103-06: a landed save measures save-failing again at once (healthRecheckSave in health_save.go), G24-G28.
#
# Runs health_check_test.go, then the `healthprobe)` arm of nowhere_roamd.sh, extracted by anchor, under every shell found
# (bash sh dash mksh). --mutate breaks each guard in turn; each mutant must be CONVICTED. A Go mutant needs a real
# `--- FAIL`; one that fails to apply or compile is a failure. A shell mutant needs a failed assertion under EACH shell.
# NWP-20270103-08: MUTJOBS=<n> (default 1, the serial run) judges n Go mutants at once through ci/mutjobs.sh. The
# parent makes each mutant's package copy under $W (`mktemp -d -p "$W"`); its judge runs the tests there, scores them,
# prints one verdict block and removes the copy. Each judge has its own copy under $W and nothing else, so the judges
# share nothing; the verdicts print in declaration order. The Go verdicts are drained before the shell mutants run.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
. ./suite-report.sh
TESTS='Health|GmsOom|PlayPushFrozen'
ROAMD=../vendor-common/bin/nowhere_roamd.sh

out=$(go test -count=1 -timeout 180s -run "$TESTS" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1

SHELLS=""
for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
[ -n "$SHELLS" ] || { echo "no shell to run under" >&2; exit 2; }

extract_arm() { sed -n '/^  healthprobe)$/,/^    ;;$/p' "$1"; }
case "$(extract_arm "$ROAMD")" in *'exit 0'*) ;; *) echo "EXTRACTION FAILED: the healthprobe) arm of $ROAMD" >&2; exit 2 ;; esac

# probe <shell> <roamd copy> <uid> <agent mode> -- runs the arm in a new dir under $W and prints the dir. The stub agent
# records whether $RES already exists while the agent runs, its arguments and the dump it read.
probe() {
  local sh=$1 sut=$2 uid=$3 mode=$4 T arm
  T=$(mktemp -d -p "$W") || exit 2
  arm=$(extract_arm "$sut")
  cat > "$T/agent" <<STUB
#!/bin/sh
[ -e "$T/res" ] && echo seen > "$T/res-during"
echo ran >> "$T/agent-ran"
echo "\$*" > "$T/agent-args"
cat > "$T/agent-stdin"
case "$mode" in
  good) echo 'gms adj=920 state=CAC bound=0' ;;
  empty) : ;;
esac
exit 0
STUB
  chmod 700 "$T/agent"
  {
    printf 'T="$1"; uid="$2"; RES="$T/res"; LOG="$T/log"; AGENT="$T/agent"; op=healthprobe\n'
    printf 'dumpsys() { echo "$*" > "$T/dumpsys-args"; echo the-dump; echo dumpsys-stderr-noise >&2; }\n'
    printf 'case "$op" in\n%s\nesac\necho fell-through > "$T/fell"\n' "$arm"
  } > "$T/run.sh"
  "$sh" "$T/run.sh" "$T" "$uid" >/dev/null 2>&1
  printf '%s\n' "$T"
}

# cases <shell> <roamd copy> -- prints one `FAIL <assertion>` line per failed assertion, one `ok` line per pass.
cases() {
  local sh=$1 sut=$2 T u
  chk() { if [ "$1" = yes ]; then echo "ok   $2"; else echo "FAIL $2"; fi; }
  is() { if [ "$1" = "$2" ]; then echo yes; else echo no; fi; }

  T=$(probe "$sh" "$sut" 11 good)
  chk "$(is "$(cat "$T/res" 2>/dev/null)" 'gms adj=920 state=CAC bound=0')" "A1 the agent's line reaches \$RES"
  chk "$(is "$([ -e "$T/res.part" ] && echo left)" '')" "A2 \$RES.part is gone after the rename"
  chk "$(is "$([ -e "$T/res-during" ] && echo seen)" '')" "A3 published by rename: no \$RES while the agent writes"
  chk "$(is "$(stat -c %a "$T/res" 2>/dev/null)" 600)" "A4 \$RES is mode 600"
  chk "$(is "$(cat "$T/agent-args" 2>/dev/null)" 'healthoom 11')" "A5 the agent runs healthoom for this uid"
  chk "$(is "$(cat "$T/dumpsys-args" 2>/dev/null)" 'activity oom')" "A6 dumpsys reads activity oom"
  chk "$(is "$(cat "$T/agent-stdin" 2>/dev/null)" 'the-dump')" "A7 the agent reads the dump on stdin"
  chk "$(is "$(grep -c '^\[roamd\] healthprobe -> gms ' "$T/log")" 1)" "A8 one log line with the first word"
  chk "$(is "$(wc -l < "$T/log" | tr -d ' ')" 1)" "A9 the log holds only that line (no dumpsys stderr)"
  chk "$(is "$([ -e "$T/fell" ] && echo fell)" '')" "A10 the arm exits"

  for u in 0 "" 1a; do
    T=$(probe "$sh" "$sut" "$u" good)
    chk "$(is "$(cat "$T/res" 2>/dev/null)" ERR-NOSESSION)" "B1 uid '$u': ERR-NOSESSION"
    chk "$(is "$([ -e "$T/agent-ran" ] && echo ran)" '')" "B2 uid '$u': the agent does not run"
    chk "$(is "$(grep -c '^\[roamd\] healthprobe -> ERR-NOSESSION ' "$T/log")" 1)" "B3 uid '$u': the log names ERR-NOSESSION"
  done

  T=$(probe "$sh" "$sut" 11 empty)
  chk "$(is "$(cat "$T/res" 2>/dev/null)" 'ERR-READ the agent printed nothing')" "C1 an empty answer is ERR-READ"
  chk "$(is "$(grep -c '^\[roamd\] healthprobe -> ERR-READ ' "$T/log")" 1)" "C2 the log names ERR-READ"
}

echo; echo "== the healthprobe) arm =="
for s in $SHELLS; do
  r=$(cases "$s" "$ROAMD")
  f=$(grep '^FAIL' <<<"$r" || true)
  if [ -n "$f" ]; then printf '[%s]\n%s\n' "$s" "$f"; echo FAILED; exit 1; fi
  echo "  ok [$s] $(grep -c '^ok' <<<"$r") assertions"
done
[ "${1:-}" = --mutate ] || exit 0

echo; echo "== Go mutants (each MUST be convicted) =="
fails=0
VC=$(cd ../vendor-common && pwd) || exit 2
. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
# judge <label> <copy root>: run the tests in the mutant's copy <R>/agent, print its verdict and the tests that failed
# as one block, remove the copy; 0 only for a conviction. A job of mj_run.
judge() {
  local res mrc rc=1
  res=$(cd "$2/agent" && go test -count=1 -timeout 180s -run "$TESTS" -v . 2>&1); mrc=$?
  if score_mutant "$1" "$mrc" "$res"; then
    sed -n 's/^--- FAIL: \([^ ]*\).*/      by \1/p' <<<"$res"
    rc=0
  fi
  rm -rf "$2"
  return "$rc"
}
# mut <label> <file> <regex> <replacement>: exactly one substitution in a package copy; needs a real `--- FAIL`, and the
# tests that failed are printed. The copy is <R>/agent beside a link to the real ../vendor-common, which
# TestHealthProbeIsWired reads.
mut() {
  local label=$1 file=$2 R P
  R=$(mktemp -d -p "$W") || { mj_now "  BROKEN    $label -- no temp dir" 1; return; }
  P="$R/agent"
  { cp -a . "$P" && ln -s "$VC" "$R/vendor-common"; } || { mj_now "  BROKEN    $label -- the copy failed" 1; rm -rf "$R"; return; }
  python3 - "$P/$file" "$3" "$4" <<'PY' || { mj_now "  INERT     $label -- the mutation did not apply" 1; rm -rf "$R"; return; }
import re, sys
p, pat, repl = sys.argv[1:4]
s = open(p).read()
n, k = re.subn(pat, lambda m: m.expand(repl), s, count=1)
if k != 1 or n == s: sys.exit(1)
open(p, 'w').write(n)
PY
  mj_run "$label" judge "$label" "$R"
}

mut "G1 15 minutes becomes 1 minute" health_check.go \
  'const healthPlayFrozenAfter = 15 \* time\.Minute' 'const healthPlayFrozenAfter = 1 * time.Minute'
mut "G2 >= 900 becomes > 920" health_check.go 'p\.adj >= 900 && !p\.bound' 'p.adj > 920 && !p.bound'
mut "G3 the binding is ignored" health_check.go 'p\.adj >= 900 && !p\.bound' 'p.adj >= 900'
mut "G4 an unmeasured check counts as bad" health_check.go \
  'if !p\.measured \{\n\t\treturn\n\t\}' 'if !p.measured {\n\t\tp = healthProbe{measured: true, adj: 920}\n\t}'
mut "G5 the uid filter is dropped" health_check.go \
  'persistent/u` \+ uid \+ `a\[0-9\]\+\$`' 'persistent/u[0-9]+a[0-9]+$`'
mut "G6 adj is read from curRaw=" health_check.go 'const gmsOomAdjField = "cur="' 'const gmsOomAdjField = "curRaw="'
mut "G7 mergeHealth ignores deviceScope" health_check.go 'if deviceScope \|\| status == nil' 'if status == nil'
mut "G8 GET-HEALTH's caller check is removed" health_check.go \
  'if !gateCallerOK\(ownerPeerUID\(conn\)\) \{' 'if false {'
mut "G9 the report does not merge the results" report_issue.go '\n\tmergeHealth\(rep\.Status, uid, deviceScope\)[^\n]*' ''
mut "G10 the clock keeps its monotonic reading" health_check.go \
  'var healthNow = func\(\) time\.Time \{ return time\.Now\(\)\.Round\(0\) \}' 'var healthNow = func() time.Time { return time.Now() }'
# NWP-20261227-09: rule save-failing (health_save.go, health_save_test.go). G14 and G18 delete a call in main.go and
# are convicted by TestHealthSaveWiredInMain; G19 adds save-failing to health_fix.go's healthFixes.
mut "G11 the streak needs 4" health_save.go 'const healthSaveFailStreak = 3' 'const healthSaveFailStreak = 4'
mut "G12 the quiet time needs 3*interval" health_save.go 'case quiet > 2\*in\.interval && ' 'case quiet > 3*in.interval && '
mut "G13 a landed save keeps the streak" health_save.go \
  '(func saveHealthLanded\(now time\.Time\) \{\n\tsaveHealth\.Lock\(\)\n)\tsaveHealth\.failStreak = 0\n' '\1'
mut "G14 the no-change skip does not settle" main.go \
  '\n\t\t\tsaveHealthSettled\(healthNow\(\)\) // NWP-20261227-09: an unchanged session is not a failed save' ''
mut "G15 the save mode is ignored" health_save.go 'case in\.local \|\| in\.modeDefers:' 'case in.local:'
mut "G16 a Back up now in flight updates checkedAt" health_save.go \
  'if in\.manualInFlight \{\n\t\treturn\n\t\}' 'if in.manualInFlight {\n\t\tr.checkedAt = now\n\t\treturn\n\t}'
mut "G17 SKIP-SUPERSEDED counts in the streak" health_save.go ', v == "SKIP-SUPERSEDED":' ':'
mut "G18 handleBackup's accept arm records no Fix" main.go \
  '\tsaveHealthFixIfFiring\(uid\) // NWP-20261227-09: an accepted Back up now is save-failing.s Fix\n' ''
mut "G19 healthFixes gains save-failing" health_fix.go \
  'map\[string\]string\{"play-push-frozen": "playrestart"\}' 'map[string]string{"play-push-frozen": "playrestart", "save-failing": "playrestart"}'
mut "G20 seal-in-flight settles" health_save.go '\t"login":       true,\n' '\t"login":       true,\n\t"seal-in-flight": true,\n'
mut "G21 the two-cycle guard is dropped" health_save.go 'case quiet > 2\*in\.interval && in\.cycles >= 2:' 'case quiet > 2*in.interval:'
mut "G22 the Fix is recorded whatever the verdict" health_save.go '\tif !firing \{\n\t\treturn false\n' '\tif false && !firing {\n\t\treturn false\n'
mut "G23 a zero settledAt is not seeded" health_save.go \
  '\tif saveHealth\.settledAt\.IsZero\(\) \{\n\t\tsaveHealth\.settledAt = now\.Round\(0\)\n\t\}\n' ''
# NWP-20270103-06: a landed save measures save-failing again at once (healthRecheckSave, saveHealthRecheckLoop).
mut "G24 saveHealthLanded sends no signal" health_save.go \
  '\tselect \{\n\tcase saveHealthRecheck <- struct\{\}\{\}:\n\tdefault:\n\t\}\n' ''
mut "G25 the re-check keeps manualInFlight" health_save.go '\n\tin\.manualInFlight = false\n' '\n'
mut "G26 the re-check applies nothing" health_save.go \
  '\t\t\trule\.apply\(r, healthInputs\{save: in\}, now\)\n' '\t\t\t_ = in\n'
mut "G27 the stale-sequence skip is removed" health_save.go '\tif in\.landed < r\.landed \{\n\t\treturn\n\t\}\n' ''
mut "G28 the re-check sends a probe and counts a check" health_save.go \
  '(\tin := saveHealthInputs\(dest, now\) // before healthMu)' '\thealthProbeWorker(dest, name, uid)\n\thealthMu.Lock()\n\thealthState.checks++\n\thealthMu.Unlock()\n\1'
mj_drain; fails=$((fails + MJ_FAILS))

echo; echo "== shell mutants (each MUST be convicted under each shell) =="
# smut <label> <sed script>: a mutant of a copy of roamd must fail an assertion under every shell.
smut() {
  local label=$1 m="$W/m.sh" s r f
  if ! sed "$2" "$ROAMD" > "$m"; then echo "  BROKEN    $label -- sed failed"; fails=$((fails+1)); return; fi
  if cmp -s "$ROAMD" "$m"; then echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; fi
  for s in $SHELLS; do
    r=$(cases "$s" "$m")
    f=$(grep '^FAIL' <<<"$r" | head -n 1 || true)
    if [ -n "$f" ]; then echo "  convicted $label [$s] by ${f#FAIL }"
    else echo "  SURVIVED  $label [$s]"; fails=$((fails+1)); fi
  done
  rm -f "$m"
}
smut "S1 the arm writes \$RES in place" 's@"\$AGENT" healthoom "\$uid" > "\$RES.part"@"$AGENT" healthoom "$uid" > "$RES"@'
smut "S2 the uid guard is dropped" "s@^      ''|0|\*\[!0-9\]\*) echo \"ERR-NOSESSION\"@      never-a-uid) echo \"ERR-NOSESSION\"@"
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
