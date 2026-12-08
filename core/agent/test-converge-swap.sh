#!/usr/bin/env bash
# test-converge-swap.sh [--mutate] -- NWP-20261211-03, convergence slice 2's swap op (converge_swap.go, roamd's convswap
# arm). Two halves:
#   Go:    converge_swap_test.go (TestConvergeSwap*): converge-park plans a lost package from the CURRENT stored heads,
#          with that head's footer in the entry, plans before it lists, refuses (writing nothing) when the flag is off,
#          the package is not pinned or its span is not carryable; the seal after a park carries the stored span; the
#          CONVERGE-SWAP verb runs convswap and then odrestore, for the session's own chooser only.
#   roamd: the convswap arm, EXTRACTED from nowhere_roamd.sh (never copied) with $AGENT, am, pm, od_block_app,
#          od_fetch_data and stat stubbed and /data re-rooted to a temp tree, under every shell found (bash, sh, dash,
#          mksh): Clear (the live CE and DE data emptied after the fetch, each dir and its inode kept, the hold intact),
#          FetchFails (a failed fetch empties nothing), ParkFails (a failed park blocks and fetches nothing), StaleDrop
#          (RF-001: a scope the park left unlisted loses its old hold after the fetch, the listed scope's hold stays),
#          NoList (an unreadable list changes nothing), and the refusals NotOwned, Link and BadPkg. The Go half's
#          TestConvergeSwapRetry pins the other half of RF-001: a retry's fetch REPLACES a listed scope's old hold.
# --mutate breaks a COPY (the Go package in the temp root, roamd in a temp file), one step at a time. A Go mutant must
# compile and be CONVICTED by a `--- FAIL` line of the test named for it; a roamd mutant must apply and FAIL its named
# case under EACH shell. A mutant that does not apply, does not compile or is not convicted fails the suite.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
ROAMD="$PWD/../vendor-common/bin/nowhere_roamd.sh"
[ -f "$ROAMD" ] || { echo "no roamd at $ROAMD" >&2; exit 2; }
MUTATE=no; [ "${1:-}" = --mutate ] && MUTATE=yes

SHELLS=""
for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
echo "shells:$SHELLS"

# ---- the Go half, plain ----
out=$(go test -count=1 -run 'ConvergeSwap' -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1

# ---- the roamd half ----
fn_of() { awk -v n="$2" '$0 == n "() {" {f=1} f{print} f&&/^\}$/{exit}' "$1"; }
op_of() { awk -v a="  $2)" '$0 == a {f=1} f&&/^  [a-z0-9-]+\)$/&&$0 != a {exit} f{print}' "$1"; }
reroot() { sed -E 's#([" ])/data/#\1$D/data/#g'; }

# lib <roamd> <out>: the arm and its owner test, re-rooted, with every helper outside them stubbed.
lib() {
  local sut="$1" arm own unf
  arm=$(op_of "$sut" convswap)
  own=$(fn_of "$sut" conv_dest_owned)
  unf=$(fn_of "$sut" od_unf_path)
  case "$unf" in *unfetched.*) ;; *) echo "EXTRACT FAILED: od_unf_path" >&2; return 2 ;; esac
  case "$arm" in *converge-park*od_block_app*od_fetch_data*conv_dest_owned*) ;; *) echo "EXTRACT FAILED: convswap arm" >&2; return 2 ;; esac
  case "$own" in *packages.list*stat*) ;; *) echo "EXTRACT FAILED: conv_dest_owned" >&2; return 2 ;; esac
  {
    echo 'LOG="$D/log"; RES="$D/res"; STATE="$D/state"; uid=12; name=prof; pass=x; AGENT="$D/agent"'
    echo 'pw() { echo "@file:x"; }; pwv() { [ -z "$1" ] || pw "$1"; }; pkgname_ok() { case "$1" in *" "*|"") return 1;; esac; return 0; }'
    # stat -c %u DIR answers from DIR.owner (a sibling file), as the fake owner table of test-ext-appdata-reown.sh does
    echo 'stat() { cat "$3.owner" 2>/dev/null; }'
    echo 'od_block_app() { echo block >> "$CALLS"; return "${BLOCKRC:-0}"; }'
    # the fetch places the stored copy in the CE hold, as fetch-oddata does
    echo 'od_fetch_data() { echo fetch >> "$CALLS"; [ "${FETCHRC:-0}" = 0 ] || return 1; mkdir -p "$D/data/user/12/com.nowhere.chooser/.nowhere-odhold/$1/files"; echo stored > "$D/data/user/12/com.nowhere.chooser/.nowhere-odhold/$1/files/f"; }'
    printf '%s\n' "$own" | reroot
    printf '%s\n' "$unf"
    echo 'ODHOLD=".nowhere-odhold"'
    echo 'run_cs() { srcunit="$1"; case convswap in'
    printf '%s\n' "$arm" | reroot
    echo 'esac; }'
  } > "$2"
  cat > "$(dirname "$2")/agent" <<'EOF'
#!/bin/sh
echo "$1" >> "$CALLS"
exit "${PARKRC:-0}"
EOF
  chmod +x "$(dirname "$2")/agent"
}

# The fixture: X installed for user 12 (appId 10123, so uid 1210123), a live CE dir with a losing-only file, a dotfile
# and a subdir, and a live DE dir, both app-owned.
FIX='mkdir -p "$D/state/odfetch.12" "$D/data/system" "$D/data/user/12/com.a.x/files" "$D/data/user_de/12/com.a.x/shared_prefs"
echo "com.a.x 10123 0 /data/user/0/com.a.x default:targetSdkVersion=34 3003 0 1 com.android.vending" > "$D/data/system/packages.list"
echo losing > "$D/data/user/12/com.a.x/files/losing-only"; echo dot > "$D/data/user/12/com.a.x/.dot"
echo de > "$D/data/user_de/12/com.a.x/shared_prefs/d.xml"
echo 1210123 > "$D/data/user/12/com.a.x.owner"; echo 1210123 > "$D/data/user_de/12/com.a.x.owner"
printf "com.a.p\ncom.a.x\n" > "$D/state/odfetch.12/unfetched.ce"; printf "com.a.x\n" > "$D/state/odfetch.12/unfetched.de"
ce="$D/data/user/12/com.a.x"; de="$D/data/user_de/12/com.a.x"; ino0=$(ls -id "$ce" | cut -d" " -f1); dino0=$(ls -id "$de" | cut -d" " -f1)
calls() { tr "\n" " " < "$CALLS" 2>/dev/null; }
reply() { cat "$RES" 2>/dev/null; }
untouched() { [ "$(cat "$ce/files/losing-only" 2>/dev/null)" = losing ] && [ -e "$ce/.dot" ] && [ -e "$de/shared_prefs/d.xml" ] || { echo "the live data was emptied"; exit 1; }; }
'
CLEAR='( run_cs com.a.x ); [ "$(reply)" = OK ] || { echo "reply $(reply), log: $(cat "$D/log")"; exit 1; }
[ "$(calls)" = "converge-park block fetch " ] || { echo "calls: $(calls)"; exit 1; }
[ -d "$ce" ] && [ -d "$de" ] || { echo "a live dir is gone"; exit 1; }
[ -z "$(ls -A "$ce")" ] || { echo "CE still holds: $(ls -A "$ce")"; exit 1; }
[ -z "$(ls -A "$de")" ] || { echo "DE still holds: $(ls -A "$de")"; exit 1; }
[ "$(ls -id "$ce" | cut -d" " -f1)" = "$ino0" ] && [ "$(ls -id "$de" | cut -d" " -f1)" = "$dino0" ] || { echo "a dir was re-created"; exit 1; }
[ "$(cat "$D/data/user/12/com.nowhere.chooser/.nowhere-odhold/com.a.x/files/f")" = stored ] || { echo "the hold is not intact"; exit 1; }'
FETCHFAILS='( FETCHRC=1; export FETCHRC; run_cs com.a.x ); [ "$(reply)" = ERR-NOTREADY ] || { echo "reply $(reply)"; exit 1; }
[ "$(calls)" = "converge-park block fetch " ] || { echo "calls: $(calls)"; exit 1; }; untouched'
PARKFAILS='( PARKRC=1; export PARKRC; run_cs com.a.x ); [ "$(reply)" = ERR-NOTREADY ] || { echo "reply $(reply)"; exit 1; }
[ "$(calls)" = "converge-park " ] || { echo "calls: $(calls)"; exit 1; }; untouched'
NOTOWNED='echo 1210999 > "$D/data/user_de/12/com.a.x.owner"; ( run_cs com.a.x ); [ "$(reply)" = ERR-NOTREADY ] || { echo "reply $(reply)"; exit 1; }
[ -e "$de/shared_prefs/d.xml" ] || { echo "a dir another uid owns was emptied"; exit 1; }'
LINK='mkdir -p "$D/elsewhere"; echo keep > "$D/elsewhere/k"; rm -rf "$de"; ln -s "$D/elsewhere" "$de"; echo 1210123 > "$D/elsewhere.owner"
( run_cs com.a.x ); [ "$(reply)" = ERR-NOTREADY ] || { echo "reply $(reply)"; exit 1; }; [ -e "$D/elsewhere/k" ] || { echo "emptied through a link"; exit 1; }'
STALEDROP='printf "com.a.p\n" > "$D/state/odfetch.12/unfetched.de"; dh="$D/data/user_de/12/com.nowhere.chooser/.nowhere-odhold/com.a.x"
mkdir -p "$dh/shared_prefs" "$D/data/user_de/12/com.nowhere.chooser/.nowhere-odhold/com.a.p"; echo stale > "$dh/shared_prefs/d.xml"
( run_cs com.a.x ); [ "$(reply)" = OK ] || { echo "reply $(reply), log: $(cat "$D/log")"; exit 1; }
[ ! -e "$dh" ] || { echo "the stale DE hold survived: odrestore would place it"; exit 1; }
[ -d "$D/data/user_de/12/com.nowhere.chooser/.nowhere-odhold/com.a.p" ] || { echo "another package'"'"'s hold was dropped"; exit 1; }
[ "$(cat "$D/data/user/12/com.nowhere.chooser/.nowhere-odhold/com.a.x/files/f")" = stored ] || { echo "the fetched CE hold was dropped"; exit 1; }
[ -z "$(ls -A "$de")" ] || { echo "DE still holds: $(ls -A "$de")"; exit 1; }'
NOLIST='rm -f "$D/state/odfetch.12/unfetched.de"; ( run_cs com.a.x ); [ "$(reply)" = ERR-NOTREADY ] || { echo "reply $(reply)"; exit 1; }
[ "$(calls)" = "converge-park " ] || { echo "calls: $(calls)"; exit 1; }; untouched'
BADPKG='( run_cs "a b" ); [ "$(reply)" = ERR-PKG ] || { echo "reply $(reply)"; exit 1; }; [ -z "$(calls)" ] || { echo "calls: $(calls)"; exit 1; }; untouched'

# runcase <roamd> <shell> <case-script>: 0 pass, 1 fail (the why on stdout), 2 harness error
runcase() {
  local d rc o
  d=$(mktemp -d -p "$W") || return 2
  lib "$1" "$d/lib.sh" || { rm -rf "$d"; return 2; }
  o=$(D="$d" CALLS="$d/calls" "$2" -c '. "$D/lib.sh"; '"$FIX$3" 2>&1); rc=$?
  rm -rf "$d"
  printf '%s\n' "$o"
  return "$rc"
}

CASES="Clear FetchFails ParkFails StaleDrop NoList NotOwned Link BadPkg"
body() { case "$1" in Clear) echo "$CLEAR";; FetchFails) echo "$FETCHFAILS";; ParkFails) echo "$PARKFAILS";; StaleDrop) echo "$STALEDROP";; NoList) echo "$NOLIST";; NotOwned) echo "$NOTOWNED";; Link) echo "$LINK";; BadPkg) echo "$BADPKG";; esac; }

# suite <roamd> [quiet]: every case under every shell; prints "FAILED [<shell>] <case>" per failure
suite() {
  local sut="$1" quiet="${2:-}" c sh o rc fails=0
  for c in $CASES; do
    for sh in $SHELLS; do
      o=$(runcase "$sut" "$sh" "$(body "$c")"); rc=$?
      if [ "$rc" = 0 ]; then
        [ -n "$quiet" ] || echo "  ok    [$sh] $c"
      elif [ "$rc" = 2 ]; then
        echo "  HARNESS ERROR [$sh] $c: $o"; return 2
      else
        echo "  FAILED [$sh] $c: $o"; fails=$((fails+1))
      fi
    done
  done
  [ "$fails" = 0 ]
}

suite "$ROAMD" || { echo FAILED; exit 1; }
echo "roamd: all cases passed"
[ "$MUTATE" = yes ] || exit 0

MFAIL=0
# ---- roamd mutants: replace (or prefix) one whole line of the convswap arm in a copy ----
L_BLOCK='    od_block_app "$pkg" || { echo "[roamd] convswap $pkg not blocked -- not fetched (NWP-20261211-03) $(date)" >> "$LOG"; echo "ERR-NOTREADY" > "$RES"; chmod 600 "$RES"; exit 0; }'
L_PARK='    if [ "$_csrc" != 0 ]; then'
L_RM='      rm -rf "$_csd"/* "$_csd"/.[!.]* "$_csd"/..?* 2>/dev/null'
L_FETCH='    od_fetch_data "$pkg" || { echo "[roamd] convswap $pkg fetch failed -- the live data kept, the app stays blocked (NWP-20261211-03) $(date)" >> "$LOG"; echo "ERR-NOTREADY" > "$RES"; chmod 600 "$RES"; exit 0; }'
L_DROP='      rm -rf "$_csh" 2>/dev/null'
L_LIST='"*) ;; *) _csdrop="$_csdrop $_cssc" ;; esac'
for l in "$L_BLOCK" "$L_PARK" "$L_RM" "$L_FETCH" "$L_DROP" "$L_LIST"; do
  [ "$(op_of "$ROAMD" convswap | grep -cxF -- "$l")" = 1 ] || { echo "EXTRACTION FAILED: anchor not unique in the convswap arm: $l" >&2; exit 2; }
done
smut() { # smut <label> <case> <anchor> <replacement>
  local label="$1" want="$2" t out rc sh m conv=1
  t=$(mktemp -p "$W")
  awk -v A="$3" -v B="$4" '$0 == "  convswap)" {inarm=1} inarm && $0 == A && !done {done=1; print B; next} {print}' "$ROAMD" > "$t"
  if cmp -s "$t" "$ROAMD"; then echo "  FAIL  mutant did not apply: $label"; MFAIL=1; rm -f "$t"; return; fi
  out=$(suite "$t" quiet 2>&1); rc=$?
  rm -f "$t"
  for sh in $SHELLS; do m=$(printf '%s\n' "$out" | grep -F -- "FAILED [$sh] $want:"); [ -n "$m" ] || conv=0; done
  if [ "$rc" = 1 ] && [ "$conv" = 1 ]; then echo "  convicted $label: $want under every shell"
  else echo "  NOT CONVICTED (rc=$rc) $label"; printf '%s\n' "$out" | head -5; MFAIL=1; fi
}
echo "== roamd mutants =="
smut "S6 convswap skips od_block_app" Clear "$L_BLOCK" '    :'
smut "S7 convswap ignores converge-park's failure" ParkFails "$L_PARK" '    if false; then'
smut "S8 the dest is not emptied" Clear "$L_RM" '      :'
smut "S9 the dest is emptied before the fetch" FetchFails "$L_FETCH" '    rm -rf "/data/user/$uid/$pkg"/* "/data/user/$uid/$pkg"/.[!.]* "/data/user_de/$uid/$pkg"/* 2>/dev/null'"
$L_FETCH"
smut "S11 the stale hold of an unlisted scope is kept" StaleDrop "$L_DROP" '      :'
smut "S12 a listed scope counts as unlisted: its fetched hold is dropped" StaleDrop "$L_LIST" '"*) _csdrop="$_csdrop $_cssc" ;; *) _csdrop="$_csdrop $_cssc" ;; esac'

# ---- Go mutants: a copy of the package in the temp root ----
echo "== Go mutants =="
mkdir "$W/pkg" || exit 2
cp -a . "$W/pkg/" || exit 2
SRC=$PWD
cd "$W/pkg" || exit 2
gmut() { # gmut <label> <file> <required --- FAIL test> <python-regex pattern> <replacement>
  local label="$1" src="$2" want="$3" out rc nl=$'\n'
  python3 - "$src" "$4" "$5" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; MFAIL=1; cp "$SRC/$src" "$src"; return; }
import re,sys
src,pat,rep=sys.argv[1:4]
s=open(src).read()
s,c=re.subn(pat,lambda _m:rep,s,count=1,flags=re.S)
if c!=1: sys.exit(1)
open(src,'w').write(s)
PY
  if ! out=$(go vet . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; MFAIL=1; cp "$SRC/$src" "$src"; return
  fi
  out=$(go test -count=1 -run 'ConvergeSwap' . 2>&1); rc=$?
  if [ "$rc" != 0 ] && [[ "$nl$out" == *"$nl"*"--- FAIL: $want "* ]]; then
    echo "  convicted $label: --- FAIL: $want"
  elif [[ "$nl$out" == *"$nl"*'--- FAIL'* ]]; then
    echo "  WRONG-FAIL $label -- failed, but not in $want:"; grep -- '--- FAIL' <<<"$out"; MFAIL=1
  elif [ "$rc" = 0 ]; then
    echo "  NOT CONVICTED $label -- the run passed; its last lines:"; tail -n 15 <<<"$out"; MFAIL=1
  else
    # No --- FAIL line and a failing status: the binary exited (a panic, os.Exit or a timeout). Its tail would hide the
    # reason, so the whole run is shown (test-suite-report.sh (e) refuses a bare `tail -5` of "$out").
    echo "  BROKEN $label -- rc=$rc with no --- FAIL line; the whole run:"; printf '%s\n' "$out"; MFAIL=1
  fi
  cp "$SRC/$src" "$src"
}
gmut "S1 the pin check dropped" converge_swap.go TestConvergeSwapNotPinned \
  'case !convergeLoadPins\(name, pass\)\[pkg\]:\n\t\treturn "unpinned"\n\t' ''
gmut "S2 the plan from the sign-in plan, not the current head" converge_swap.go TestConvergeSwapPark \
  'plan\.Pkgs\[pkg\] = e\n' $'if old, ok := plan.Pkgs[pkg]; ok {\n\t\t\te = old\n\t\t}\n\t\tplan.Pkgs[pkg] = e\n'
gmut "S3 the list written before the plan" converge_swap.go TestConvergeSwapOrder \
  'for _, s := range todo \{\n\t\tif writeOdPlan\(s\.planPath, s\.plan\) != nil \{\n\t\t\treturn "write"\n\t\t\}\n\t\}\n\tfor _, s := range todo \{\n\t\tif addUnfetched\(s\.list, map\[string\]bool\{pkg: true\}\) != nil \{\n\t\t\treturn "write"\n\t\t\}\n\t\}' \
  $'for _, s := range todo {\n\t\tif addUnfetched(s.list, map[string]bool{pkg: true}) != nil {\n\t\t\treturn "write"\n\t\t}\n\t}\n\tfor _, s := range todo {\n\t\tif writeOdPlan(s.planPath, s.plan) != nil {\n\t\t\treturn "write"\n\t\t}\n\t}'
gmut "S4 a refused park still lists" converge_swap.go TestConvergeSwapNoSpan \
  'if !trusted \|\| len\(m\.Chunks\) == 0 \{\n\t\t\treturn "span"' $'if !trusted || len(m.Chunks) == 0 {\n\t\t\taddUnfetched(list, map[string]bool{pkg: true})\n\t\t\treturn "span"'
gmut "S5 the park's footer written plan-level" converge_swap.go TestConvergeSwapFooter \
  'plan\.Pkgs\[pkg\] = e\n' $'plan.Pkgs[pkg] = e\n\t\tplan.V, plan.Footer, plan.FSize = e.V, e.Footer, e.FSize\n'
gmut "S13 a converge-park entry overlays the hold instead of replacing it" unfetched_fetch.go TestConvergeSwapRetry \
  'if !replace \{' 'if replace || !replace {'
gmut "S14 a failed swap-in drops the old hold" unfetched_fetch.go TestConvergeSwapRetry \
  'if rerr := os\.Rename\(aside, target\); rerr != nil \{' 'if rerr := os.RemoveAll(aside); rerr != nil {'
gmut "S10 the fetch ignores the entry's own footer" unfetched_fetch.go TestConvergeSwapFooter \
  'if pp\.Footer != "" \{' 'if false && pp.Footer != "" {'
cd "$SRC" || exit 2
[ "$MFAIL" = 0 ] || { echo "MUTANTS FAILED"; exit 1; }
echo "all mutants convicted"
