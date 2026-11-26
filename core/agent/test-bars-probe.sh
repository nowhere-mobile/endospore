#!/usr/bin/env bash
# test-bars-probe.sh [--mutate] -- NWP-20261217-21: the barsprobe verb (bars_probe.go), the issue report's
# gate_bars_now key, roamd's barsprobe arm and the endospore.te grant it needs. Runs the TestBarsProbe* cases of
# bars_probe_test.go, then pins the grant
#   allow endospore_priv statusbar_service:service_manager find;
# as text: with comment lines stripped it appears exactly once as a whole line, and it is the only live line of
# endospore.te that names statusbar_service (as test-endospore-priv-phone-nfc-grants.sh does for its grants).
# --mutate re-runs the checks with one guard broken at a time, and each mutant must be CONVICTED by the case named
# beside it (a mutant that does not apply, does not compile, or fails some other case only, is a failure).
#
# The fixtures in testdata/barsprobe are SYNTHETIC: no device capture exists. They are written from AOSP
# StatusBarManagerService.dump. The match against a real GrapheneOS dump, and the grant on an enforcing image, are
# device proof debt.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
ROAMD=../vendor-common/bin/nowhere_roamd.sh
TE=../../editions/endospore/vendor/sepolicy/endospore.te
cp bars_probe.go "$W/bars_probe.go.orig" && cp "$ROAMD" "$W/roamd.orig" || exit 2
trap 'cp -f "$W/bars_probe.go.orig" bars_probe.go; cp -f "$W/roamd.orig" "$ROAMD"; rm -rf "$W"' EXIT
export TMPDIR="$W"
RUN=(go test -count=1 -run 'TestBarsProbe' .)
GRANT='allow endospore_priv statusbar_service:service_manager find;'

# te_grant <file>: the grant, live, exactly once, and the only live line naming statusbar_service. Prints why not.
te_grant() {
  local live n other
  live=$(sed 's/#.*//; s/[[:space:]]*$//' "$1")
  n=$(grep -cxF -- "$GRANT" <<<"$live")
  [ "$n" = 1 ] || { echo "    the grant is live $n times, want 1"; return 1; }
  other=$(grep -w 'statusbar_service' <<<"$live" | grep -vxF -- "$GRANT")
  [ -z "$other" ] || { echo "    another live line names statusbar_service: $other"; return 1; }
  # control: the input_service find of the same domain is still read, so a broken read cannot pass
  [[ "$live" == *$'\n    input_service\n'* ]] || { echo "    control: no input_service in the live text"; return 1; }
  return 0
}

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
if te_grant "$TE"; then echo "  ok    G1 endospore.te grants endospore_priv statusbar_service:find, once, and nothing else names it"
else echo "  FAIL  G1 endospore.te grant"; exit 1; fi
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <convicting test> <file> <python-regex pattern> <replacement>
  local label="$1" want="$2" file="$3" res mrc nl=$'\n'
  python3 - "$file" "$4" "$5" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.M)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  res=$("${RUN[@]}" 2>&1); mrc=$?
  if score_mutant "$label" "$mrc" "$res"; then
    if [[ "$nl$res" != *"$nl"*"--- FAIL: $want "* ]]; then
      echo "  WRONG     $label -- convicted, but not by $want"; fails=$((fails+1))
    fi
  else
    fails=$((fails+1))
  fi
  cp -f "$W/bars_probe.go.orig" bars_probe.go; cp -f "$W/roamd.orig" "$ROAMD"
}
mut "M1 the flags parsed as decimal, not hex" 'TestBarsProbeRowValues' bars_probe.go \
  'strconv\.ParseUint\(m\[1\], 16, 32\)' 'strconv.ParseUint(m[1], 10, 32)'
mut "M2 display 1 taken over display 0" 'TestBarsProbeTwoDisplays' bars_probe.go \
  'if m\[1\] == "0" \{' 'if m[1] == "1" {'
mut "M3 the line prints a disable record's package" 'TestBarsProbeOutputHoldsNoDumpText' bars_probe.go \
  '" recs=" \+ strconv\.Itoa\(recs\)$' '" recs=" + strconv.Itoa(recs) + " " + strings.TrimSpace(lines[end+1])'
mut "M4 the unread arm prints d1=0" 'TestBarsProbeUnreadIsExact' bars_probe.go \
  'const barsProbeUnread = "BARSPROBE unread"' 'const barsProbeUnread = "BARSPROBE d1=0"'
mut "M5 the caller-sent gate_bars_now is kept until the worker answers" 'TestBarsProbeMergeCallerKey' bars_probe.go \
  '^\tdelete\(rep\.Status, gateBarsKey\)\n' ''
mut "M6 roamd's arm loses timeout 5" 'TestBarsProbeWorkerArm' "$ROAMD" \
  'timeout 5 dumpsys statusbar ' 'dumpsys statusbar '

# M7: the grant deleted from a copy of endospore.te must fail G1.
cp "$TE" "$W/te.mut" || exit 2
python3 - "$W/te.mut" "$GRANT" <<'PY' || { echo "  INERT     M7 endospore.te loses the statusbar_service grant"; fails=$((fails+1)); }
import sys
p,g=sys.argv[1:3]
s=open(p).read()
if s.count(g+"\n")!=1: sys.exit(1)
open(p,'w').write(s.replace(g+"\n",""))
PY
if [ -s "$W/te.mut" ] && ! cmp -s "$TE" "$W/te.mut"; then
  if te_grant "$W/te.mut" >/dev/null; then echo "  SURVIVED  M7 endospore.te loses the statusbar_service grant"; fails=$((fails+1))
  else echo "  convicted M7 endospore.te loses the statusbar_service grant (by G1)"; fi
fi
# M8: the grant turned into a comment must fail G1 too (a commented copy is not a grant).
sed "s|^$GRANT\$|# $GRANT|" "$TE" > "$W/te.mut2"
if cmp -s "$TE" "$W/te.mut2"; then echo "  INERT     M8 the grant commented out"; fails=$((fails+1))
elif te_grant "$W/te.mut2" >/dev/null; then echo "  SURVIVED  M8 the grant commented out"; fails=$((fails+1))
else echo "  convicted M8 the grant commented out (by G1)"; fi
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
