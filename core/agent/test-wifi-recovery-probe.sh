#!/usr/bin/env bash
# test-wifi-recovery-probe.sh [--mutate] -- NWP-20261217-17: the wifirecovery verb (wifi_recovery_probe.go), roamd's
# read-only wifirecovery arm and endospore_priv's wifi_service find. Runs the TestWifiRecovery* cases of
# wifi_recovery_probe_test.go, then the arm under every shell found (bash sh dash mksh) with a stub agent, then the
# named static cases. --mutate re-runs them with one guard broken at a time; each mutant must be CONVICTED by the case
# named beside it (a mutant that does not apply, does not compile, or fails some other case only, is a failure).
#
# The fixtures in testdata/wifirecovery are SYNTHETIC (see its README.md); the match against a real lynx and husky
# dump is device proof debt.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
ROAMD=../vendor-common/bin/nowhere_roamd.sh
TE=../../editions/endospore/vendor/sepolicy/endospore.te
SRC=wifi_recovery_probe.go
cp "$SRC" "$W/src.orig" && cp "$ROAMD" "$W/roamd.orig" && cp "$TE" "$W/te.orig" || exit 2
trap 'cp -f "$W/src.orig" "$SRC"; cp -f "$W/roamd.orig" "$ROAMD"; cp -f "$W/te.orig" "$TE"; rm -rf "$W"' EXIT
export TMPDIR="$W"
RUN=(go test -count=1 -run 'TestWifiRecovery' .)

SHELLS=""
for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done

# arm_case <shell> <name> <uid> <stub mode> -- runs roamd's wifirecovery arm, extracted by anchor, with a stub agent.
# Prints the RES content; leaves the RES mode, the log and the stub's argv in the run's own dir ($W/arm.dir).
arm_case() {
  local sh="$1" T
  T=$(mktemp -d -p "$W") || exit 2
  rm -rf "$W/arm.dir"; ln -s "$T" "$W/arm.dir"
  cat > "$T/agent" <<EOF
#!/bin/sh
printf '%s\n' "\$*" > "$T/argv"
echo "stub-stderr-noise" >&2
[ "$4" = empty ] && exit 0
echo "wifirecovery status=1 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=3 http=1 https=2"
EOF
  chmod 700 "$T/agent"
  { printf 'AGENT="$1"; RES="$2"; LOG="$3"; name="$4"; uid="$5"; op=wifirecovery\n'
    printf 'case "$op" in\n'
    sed -n '/^  wifirecovery)$/,/^    ;;$/p' "$ROAMD"
    printf 'esac\n'
  } > "$T/run.sh"
  "$sh" "$T/run.sh" "$T/agent" "$T/res" "$T/log" "$2" "$3" >/dev/null 2>&1
  stat -c %a "$T/res" > "$T/mode" 2>/dev/null
  cat "$T/res" 2>/dev/null
}

# checks -- the arm under each shell, then the static cases. Prints `  ok    [<where>] <case>` or `  FAIL  [<where>] <case>`.
checks() {
  local fails=0 sh res argv log arm te
  ok() { printf '  ok    [%s] %s\n' "$1" "$2"; }
  no() { printf '  FAIL  [%s] %s\n' "$1" "$2"; fails=$((fails+1)); }
  arm=$(sed -n '/^  wifirecovery)$/,/^    ;;$/p' "$ROAMD")
  [ -n "$arm" ] || { no static "arm-extracted: no wifirecovery arm in roamd"; return 1; }
  for sh in $SHELLS; do
    res=$(arm_case "$sh" 1795397220000 1795397580000 line)
    argv=$(cat "$W/arm.dir/argv" 2>/dev/null); log=$(cat "$W/arm.dir/log" 2>/dev/null)
    if [ "$res" = "wifirecovery status=1 sw=58120 valid=-1 vr=0 ping=0 arp=1 auto=1 dns=3 http=1 https=2" ] &&
       [ "$(cat "$W/arm.dir/mode")" = 600 ] && [ ! -e "$W/arm.dir/res.part" ]; then
      ok "$sh" "arm-reply: the agent's line lands in RES, mode 600, no RES.part left"
    else no "$sh" "arm-reply: RES [$res] mode [$(cat "$W/arm.dir/mode")]"; fi
    case "$argv" in
      "wifirecovery 1795397220000 1795397580000 "[+-][0-9][0-9][0-9][0-9]) ok "$sh" "arm-argv: since, until and the zone reach the agent" ;;
      *) no "$sh" "arm-argv: the agent got [$argv]" ;;
    esac
    case "$log" in
      *stub-stderr-noise*) no "$sh" "arm-log: agent stderr reached the log" ;;
      *"[roamd] wifirecovery -> wifirecovery "*) ok "$sh" "arm-log: one line with the first word, no agent stderr" ;;
      *) no "$sh" "arm-log: got [$log]" ;;
    esac
    res=$(arm_case "$sh" "1795397220000x" 1795397580000 line)
    if [ "$res" = ERR-ARGS ] && [ ! -e "$W/arm.dir/argv" ]; then ok "$sh" "arm-args: a non-decimal since_ms is ERR-ARGS, the agent never runs"
    else no "$sh" "arm-args: non-decimal since_ms gave [$res]"; fi
    res=$(arm_case "$sh" 1795397220000 "" line)
    if [ "$res" = ERR-ARGS ] && [ ! -e "$W/arm.dir/argv" ]; then ok "$sh" "arm-args: an empty until_ms is ERR-ARGS"
    else no "$sh" "arm-args: empty until_ms gave [$res]"; fi
    res=$(arm_case "$sh" 9999999999999999 99999999999999999 line)
    case "$res" in wifirecovery*) ok "$sh" "arm-args: long decimals pass to the agent (no shell arithmetic)" ;; *) no "$sh" "arm-args: long decimals gave [$res]" ;; esac
    res=$(arm_case "$sh" 1795397220000 1795397580000 empty)
    case "$res" in "ERR-READ"*) ok "$sh" "arm-empty: an agent that prints nothing is ERR-READ" ;; *) no "$sh" "arm-empty: got [$res]" ;; esac
  done

  case "$arm" in
    *'      timeout 8 "$AGENT" wifirecovery "$name" "$uid" "$(date +%z)" > "$RES.part" 2>/dev/null'*)
      ok static "worker-timeout-eight: the agent runs under timeout 8, into RES.part, stderr to /dev/null" ;;
    *) no static "worker-timeout-eight: the arm's agent line is not the bounded one" ;;
  esac
  case "$arm" in
    *'chmod 600 "$RES.part"'*'mv -f "$RES.part" "$RES"'*'[roamd] wifirecovery -> $_wrw'*)
      ok static "res-part-rename: chmod 600, rename into RES, then the log line" ;;
    *) no static "res-part-rename: the arm does not publish RES.part by rename" ;;
  esac
  case "$arm" in
    *'$(('*|*' -lt '*|*' -gt '*|*' -le '*|*' -ge '*) no static "no-shell-arithmetic: the arm compares the bounds in the shell" ;;
    *) ok static "no-shell-arithmetic: the arm checks the bounds as strings only" ;;
  esac
  te=$(awk '/^allow endospore_priv \{$/{b="";f=1} f{b=b $0 "\n"} f&&/^\}:service_manager find;$/{print b; f=0}' "$TE")
  case "$te" in
    *$'\n    wifi_service\n'*) ok static "wifi-service-find: endospore_priv may find wifi_service (dumpsys wifi)" ;;
    *) no static "wifi-service-find: endospore_priv's find list has no wifi_service" ;;
  esac
  [ "$fails" -eq 0 ]
}

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
checks || { echo FAILED; exit 1; }
[ "${1:-}" = --mutate ] || exit 0

fails=0
restore() { cp -f "$W/src.orig" "$SRC"; cp -f "$W/roamd.orig" "$ROAMD"; cp -f "$W/te.orig" "$TE"; }
apply() { # apply <file> <python-regex pattern> <replacement>
  python3 - "$1" "$2" "$3" <<'PY'
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,lambda m: rep,s,count=1,flags=re.M)
if c!=1: sys.exit(1)
open(p,'w').write(n)
PY
}
mut() { # mut <label> <convicting test> <file> <pattern> <replacement>
  local label="$1" want="$2" res mrc nl=$'\n'
  apply "$3" "$4" "$5" || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); restore; return; }
  res=$("${RUN[@]}" 2>&1); mrc=$?
  if score_mutant "$label" "$mrc" "$res"; then
    if [[ "$nl$res" != *"$nl"*"--- FAIL: $want"* ]]; then
      echo "  WRONG     $label -- convicted, but not by $want"; fails=$((fails+1))
    fi
  else
    fails=$((fails+1))
  fi
  restore
}
smut() { # smut <label> <convicting static case> <file> <pattern> <replacement>
  local label="$1" want="$2" res
  apply "$3" "$4" "$5" || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); restore; return; }
  res=$(checks 2>&1)
  if [[ "$res" == *"FAIL  [static] $want:"* ]]; then echo "  convicted $label"
  else echo "  SURVIVED  $label -- no FAIL of [static] $want"; fails=$((fails+1)); fi
  restore
}
mut "M1 CONNECTED counts as validated" 'TestWifiRecoveryValidationNotConnected' "$SRC" \
  'cur\[e\.net\] = &wrState\{validated: false\}' 'cur[e.net] = &wrState{validated: true}'
mut "M2 a cellular or VPN VALIDATED counts" 'TestWifiRecoveryWindowNetwork' "$SRC" \
  'e\.event != "VALIDATED" \|\| e\.transports != "WIFI" \|\| ' 'e.event != "VALIDATED" || '
mut "M3 a pre-switch VALIDATED counts" 'TestWifiRecoveryWindowNetwork' "$SRC" \
  '\|\| ets\[k\] < anchor \|\| ' '|| '
mut "M4 missing evidence printed 0" 'TestWifiRecoveryProbeUnavailable' "$SRC" \
  '^const wrNone = -1$' 'const wrNone = 0'
mut "M5 the probe types merged" 'TestWifiRecoveryProbeCounts' "$SRC" \
  'counts\[kind\]\+\+' 'counts[0]++'
mut "M6 an SSID printed" 'TestWifiRecoveryPrivacy' "$SRC" \
  'return wifiRecoveryFormat\(f\) // the one measured reply' \
  'return wifiRecoveryFormat(f) + " " + regexp.MustCompile(`SSID="[^"]*"`).FindString(string(reads[0].out))'
mut "M7 the coverage check dropped" 'TestWifiRecoveryHistoryCoverage' "$SRC" \
  'return h\.ok && len\(h\.recs\) > 0 && h\.oldest <= since' 'return h.ok && len(h.recs) > 0'
mut "M8 duplicates counted twice" 'TestWifiRecoveryDedup' "$SRC" \
  'if seen\[r\] \{' 'if seen[r] && false {'
mut "M9 dumpsys wifi loses timeout 5" 'TestWifiRecoveryWorkerTimeout' "$SRC" \
  'wrArgvWifi  = \[\]string\{"timeout", "5", "dumpsys", "wifi"\}' 'wrArgvWifi  = []string{"dumpsys", "wifi"}'
mut "M10 a second ping" 'TestWifiRecoveryPingOnce' "$SRC" \
  'pr := wifiRecoveryRunner\(ctx, wifiRecoveryPingArgv\(router\)\)' \
  'pr := wifiRecoveryRunner(ctx, wifiRecoveryPingArgv(router))
		pr = wifiRecoveryRunner(ctx, wifiRecoveryPingArgv(router))'
mut "M14 every read cut by the deadline reads unread, not partial" 'TestWifiRecoveryWorkerTimeout' "$SRC" \
  'f\.status = 2 // a read cut by the deadline makes the reply partial, never unread' '_ = anyCut'
mut "M15 an unknown switch-log record skipped" 'TestWifiRecoveryProbeUnavailable' "$SRC" \
  'if wrSwitchesOf\(sw\) && wrCovered\(sw, since\) \{' 'if wrCovered(sw, since) {'
smut "M11 roamd's arm loses timeout 8" 'worker-timeout-eight' "$ROAMD" \
  '^      timeout 8 "\$AGENT" wifirecovery ' '      "$AGENT" wifirecovery '
smut "M12 roamd's arm writes RES in place" 'res-part-rename' "$ROAMD" \
  '^    mv -f "\$RES\.part" "\$RES" 2>>"\$LOG"\n    echo "\[roamd\] wifirecovery' \
  '    cp -f "$RES.part" "$RES" 2>>"$LOG"
    echo "[roamd] wifirecovery'
smut "M13 endospore_priv loses wifi_service:find" 'wifi-service-find' "$TE" \
  '^    wifi_service\n' ''
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
