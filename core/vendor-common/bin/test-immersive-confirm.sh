#!/usr/bin/env bash
# test-immersive-confirm.sh [<nowhere_roamd.sh>] [--mutate] -- the "Viewing full screen" prompt is marked seen for
# every new user (NWP-20261202-47).
#
# WHY THIS IS COMMITTED. Every sign-out cover hides the navigation bar (NWP-20261220-25), and SystemUI shows its one-time
# "Viewing full screen" card to any user whose Secure immersive_mode_confirmations is not "confirmed". Each sign-in is a
# new user, so without the grant lane's write the card covers every sign-out, and nothing but the card says so. The
# cases hold: the function writes exactly that key, value and user through `settings put`, logs success and failure,
# always returns 0 (a failed write must not abort the grant lane), and the grant lane calls it once for $uid.
#
# USER 0 TOO (NWP-20261224-09). SystemUI runs as user 0 and judged the sign-out cover by user 0's record, which read
# empty on a lynx sign-out on 2026-12-03, so the card came back. roamd marks user 0 at every boot (the bootsweep op,
# before base_retry_run) and again at each grant, in the lane, after the session user. I7 runs the function for user 0;
# G3 and G4 pin the two literal-0 calls and their places.
#
# The function is extracted from nowhere_roamd.sh BY ANCHOR, never copied. Pure logic: `settings` is stubbed.
#
#   bash test-immersive-confirm.sh            # the cases
#   bash test-immersive-confirm.sh --mutate   # ... plus mutations that must each CONVICT the suite
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT
SHELLS=""
if [ -n "${ROAM_SHELLS:-}" ]; then SHELLS="$ROAM_SHELLS"
else for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done; fi
[ -n "$SHELLS" ] || { echo "no shell found" >&2; exit 2; }

extract() {  # $1 = script -> stdout: the function
  local out
  out=$(sed -n '/^immersive_confirm_apply() {$/,/^}$/p' "$1")
  case "$out" in *immersive_confirm_apply*) printf '%s\n' "$out" ;; *) return 1 ;; esac
}

# run <script> <shell> <settings rc> [<user>] -> prints "rc=<n>" then the stub's argv log, then the roam log
run_case() {
  local f="$1" sh="$2" src="$3" u="${4:-13}" tmp
  tmp=$(mktemp -d -p "$W")
  {
    echo 'LOG="'"$tmp"'/roam.log"'
    echo 'settings() { echo "$*" >> "'"$tmp"'/argv"; return '"$src"'; }'
    extract "$f"
    echo 'immersive_confirm_apply '"$u"'; echo "rc=$?"'
  } > "$tmp/t.sh"
  "$sh" "$tmp/t.sh" 2>&1
  echo "--argv"; cat "$tmp/argv" 2>/dev/null
  echo "--log"; cat "$tmp/roam.log" 2>/dev/null
}

suite() {
  local f="$1" quiet="${2:-}" p=0 x=0 out sh
  ok(){ p=$((p+1)); [ -n "$quiet" ] || printf '  ok    %s\n' "$1"; }
  no(){ x=$((x+1)); [ -n "$quiet" ] || printf '  FAIL  %s\n' "$1"; }
  extract "$f" >/dev/null || { no "EXTRACTION FAILED -- immersive_confirm_apply moved in $f"; return 1; }
  for sh in $SHELLS; do
    out=$(run_case "$f" "$sh" 0)
    case "$out" in *"rc=0"*) ok "I1 [$sh] a good write returns 0" ;; *) no "I1 [$sh] a good write returns 0: $out" ;; esac
    case "$out" in *"--argv"$'\n'"put --user 13 secure immersive_mode_confirmations confirmed"$'\n'"--log"*) ok "I2 [$sh] one put of immersive_mode_confirmations=confirmed for user 13" ;;
      *) no "I2 [$sh] the put is not exactly 'put --user 13 secure immersive_mode_confirmations confirmed': $out" ;; esac
    case "$out" in *"[roamd] immersive: confirmed for user 13 "*) ok "I3 [$sh] success is logged" ;; *) no "I3 [$sh] success is not logged: $out" ;; esac
    out=$(run_case "$f" "$sh" 1)
    case "$out" in *"rc=0"*) ok "I4 [$sh] a failed write still returns 0" ;; *) no "I4 [$sh] a failed write aborts: $out" ;; esac
    case "$out" in *"[roamd] immersive: settings put FAILED for user 13 "*) ok "I5 [$sh] failure is logged" ;; *) no "I5 [$sh] failure is not logged: $out" ;; esac
    case "$out" in *"confirmed for user"*) no "I6 [$sh] a failed write logged as success" ;; *) ok "I6 [$sh] a failed write is not logged as success" ;; esac
    out=$(run_case "$f" "$sh" 0 0)
    case "$out" in *"--argv"$'\n'"put --user 0 secure immersive_mode_confirmations confirmed"$'\n'"--log"$'\n'"[roamd] immersive: confirmed for user 0 "*)
        ok "I7 [$sh] user 0: one put of immersive_mode_confirmations=confirmed, logged" ;;
      *) no "I7 [$sh] user 0: not exactly one 'put --user 0 secure immersive_mode_confirmations confirmed' and its log line: $out" ;; esac
  done
  # G1 the grant lane calls it once, for $uid, beside the other Secure applies and before the lane closes
  local n lane
  n=$(grep -c '^      immersive_confirm_apply "\$uid"' "$f")
  [ "$n" = 1 ] && ok "G1 the grant lane calls immersive_confirm_apply \"\$uid\" once" || no "G1 the grant lane calls it $n time(s), want 1"
  lane=$(awk '/^      aod_apply "\$uid"/{f=1} f{print} f&&/^    } &$/{exit}' "$f")
  case "$lane" in *'immersive_confirm_apply "$uid"'*) ok "G2 the call is in the grant lane, after aod_apply" ;; *) no "G2 the call is not in the grant lane after aod_apply" ;; esac
  # G3 the lane also marks user 0, once, after the "$uid" call (NWP-20261224-09). Executable lines only: the anchor
  # is the lane's indent and the command, so a comment never counts.
  local at
  at=$(printf '%s\n' "$lane" | awk '/^      immersive_confirm_apply "\$uid"/ {s = NR} /^      immersive_confirm_apply 0( |$)/ {z++; zl = NR}
    END {print (z == 1 && s && zl > s) ? "in" : "out z=" z + 0 " uid@" s + 0 " zero@" zl + 0}')
  [ "$at" = in ] && ok "G3 the grant lane calls immersive_confirm_apply 0 once, after the \"\$uid\" call" \
    || no "G3 the grant lane's user-0 call is missing, repeated or misplaced ($at)"
  # G4 the bootsweep op marks user 0, once, before base_retry_run boot (NWP-20261224-09)
  local op
  op=$(sed -n '/^if \[ "\$op" = "bootsweep" \]; then$/,/^fi$/p' "$f")
  at=$(printf '%s\n' "$op" | awk '/^  immersive_confirm_apply 0$/ {z++; zl = NR} /^  base_retry_run boot$/ {b++; bl = NR}
    END {print (z == 1 && b == 1 && zl < bl) ? "in" : "out z=" z + 0 " zero@" zl + 0 " retry@" bl + 0}')
  [ "$at" = in ] && ok "G4 the bootsweep op calls immersive_confirm_apply 0 once, before base_retry_run boot" \
    || no "G4 the bootsweep op's user-0 call is missing, repeated or misplaced ($at)"
  [ -n "$quiet" ] || echo "  $p ok, $x failed"
  [ "$x" = 0 ]
}

echo "== immersive_confirm_apply: $SUT"
suite "$SUT" || exit 1
echo "PASS"
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must make the suite FAIL)"
fails=0
mut() { # label perl-expr [case ids that must FAIL, e.g. "G3 G1"]
  local m="$W/m.sh" out id miss=""
  cp "$SUT" "$m"; perl -0pi -e "$2" "$m"
  if cmp -s "$SUT" "$m"; then echo "  INERT     $1"; fails=$((fails+1)); return; fi
  if out=$(suite "$m"); then echo "  SURVIVED  $1"; fails=$((fails+1)); return; fi
  for id in ${3:-}; do case "$out" in *"  FAIL  $id "*) ;; *) miss="$miss $id" ;; esac; done
  if [ -n "$miss" ]; then echo "  WRONG     $1 (failed, but not on:$miss)"; fails=$((fails+1)); else echo "  convicted $1"; fi
}
mut "M1 the wrong value"                's/immersive_mode_confirmations confirmed </immersive_mode_confirmations 1 </'
mut "M2 the wrong user"                 's/settings put --user "\$_uid" secure immersive_mode_confirmations/settings put --user 0 secure immersive_mode_confirmations/'
mut "M3 a failed write aborts the lane" 's/(immersive: settings put FAILED for user \$_uid \$\(date\)" >> "\$LOG"\n)/$1    return 1\n/'
mut "M4 a failure logged as success"    's/immersive: settings put FAILED for user/immersive: confirmed for user/'
mut "M5 success not logged"             's/\n\s*echo "\[roamd\] immersive: confirmed for user \$_uid \$\(date\)" >> "\$LOG"/\n    :/'
mut "M6 the grant lane does not call it" 's/\n      immersive_confirm_apply "\$uid"[^\n]*//'
mut "M7 the global table, not secure"   's/--user "\$_uid" secure immersive_mode_confirmations/--user "$_uid" global immersive_mode_confirmations/'
mut "M8 the grant lane does not mark user 0"   's/\n      immersive_confirm_apply 0 [^\n]*//' G3
mut "M9 the bootsweep op does not mark user 0" 's/\n  immersive_confirm_apply 0\n/\n/' G4
mut "M10 the grant lane marks \$uid, not 0"     's/(\n      immersive_confirm_apply )0 /$1"\$uid" /' "G3 G1"
mut "M11 bootsweep marks user 0 after its result line" 's/\n  immersive_confirm_apply 0\n(.*?\n  echo "\[roamd\] bootsweep result:[^\n]*\n)/\n$1  immersive_confirm_apply 0\n/s' G4
# The control: a comment edit must survive.
cp "$SUT" "$W/c.sh"; perl -0pi -e 's/(# NWP-20261202-47: mark Android)/$1 (control)/' "$W/c.sh"
if suite "$W/c.sh" quiet; then echo "  survived  control (a comment edit)"; else echo "  FAILED    control"; fails=$((fails+1)); fi
[ "$fails" = 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation problem(s)"; exit 1; }
