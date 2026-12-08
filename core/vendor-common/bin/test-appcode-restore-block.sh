#!/usr/bin/env bash
# test-appcode-restore-block.sh [<nowhere_roamd.sh>] [--mutate] -- the sign-in's #apps restore into the gate's
# files/.appcode (NWP-20261129-42; backlog §H 'The sign-in's #apps restore into the gate's files/.appcode, whose failure
# arm is the only remover of a manifest-less set, ran under no test').
#
# WHY THIS IS COMMITTED. The in op restores the profile's #apps scope as root into USER 0's chooser files: cleartext APKs
# of every kept installed-mode app and a manifest.tsv naming every kept app and its mode. ChooserActivity's
# installRoamedAppCode returns BEFORE its try/finally when manifest.tsv is absent, so for a restore that wrote APKs but
# no manifest, the block's failure arm is the only remover until the boot sweep's appcode0 category or the next sign-in,
# and user 0's CE storage is effectively always unlocked. A regression that drops the failure arm's rm, the pre-restore
# rm or the manifest test leaves a profile's app list and APK bytes on durable storage after the session; one that drops
# the chown leaves the gate unable to read or delete its own staging. Each is silent on a device. Other suites reach this
# block only to get past it (test-signin-keystore-staging.sh), so nothing ran its branches.
#
# This suite runs the REAL block (see NWP-20261210-03 below), with /data/ re-rooted into a case dir, in a child of each shell found among bash, sh, dash and mksh (the device's /system/bin/sh). $AGENT is a
# script, so its real exit status reaches _aprc; the other helpers are shell functions. What the agent's restore does is the agent's own tests' job.
#
#   A1  a stale .appcode/old.app/base.apk is gone and the agent sees an empty .appcode. A1 runs inside A2, A3, A4, A6 and
#       A7. It cannot run in A5: a file under a CHOOSER0 that is missing does not exist.
#   A2  the agent writes an APK and exits 1: no .appcode, no chown, no restorecon
#   A3  the agent writes an APK, exits 0, writes no manifest.tsv: no .appcode, no chown, no restorecon
#   A4  the agent writes the APK and manifest.tsv and exits 0: .appcode stays, chowned to CHOOSER0's owner and relabelled
#   A5  CHOOSER0 is missing: no agent call, no .appcode
#   A6  mkdir is refused: no agent call, no .appcode
#   A7  the agent exits 5 (store unreachable) after a partial tree that holds manifest.tsv: as A2. The manifest is what
#       makes this case pin the exit status. _aprc is 5 after the block and the lane's status file holds 5, so the join's
#       verdict ends the sign-in as BLANK NET (NWP-20261201-16; test-in-scope-net-blank.sh F runs that verdict).
# (Superseded by NWP-20261216-02, backlog §B 'A nearly empty profile takes about 85 s from submit to home; target under 60
# s', cause 14: A1-A7 above name .appcode. Lane A now restores into files/.appcode.stage beside the vault, and the join,
# after the vault landed, renames the stage onto .appcode. So the block is now four parts: the CHOOSER0=, APPCODE= and
# APPCODE_STAGE= lines of in_lanes_early; lane A's group there; the join's status read of lane A, which the harness writes
# as one `read`; and the join's publication, from its PUBLISH LANE A'S STAGE comment to its `rm -rf "$APPCODE_STAGE"`.
# Every case plants a previous set in .appcode (held.app, a manifest.tsv) and a stale stage (old.app). The checks are:
#   A1  the stale .appcode.stage/old.app/base.apk is gone and the agent sees an empty stage (in A2, A3, A4, A6 and A7)
#   A2  the agent writes an APK and exits 1: no stage, the planted .appcode byte for byte, no chown, no restorecon, no mv
#   A3  the agent writes an APK, exits 0, writes no manifest.tsv: as A2 (the move never runs without a manifest)
#   A4  the agent writes the APK and manifest.tsv and exits 0: one mv of the stage onto .appcode, no stage left, .appcode
#       holds the new set and not the planted one, the chown and restorecon ran on the STAGE, one success line
#   A5  CHOOSER0 is missing: no agent call, no stage, no .appcode
#   A6  mkdir is refused: the refused mkdir is the stage's, no agent call, as A2
#   A7  the agent exits 5 after a partial tree that holds manifest.tsv: as A2; _aprc and the status file hold 5
#   A8  the agent's argument is the stage, never .appcode (in A2, A3, A4 and A7).)
#
# NWP-20261210-03: the block is lane A, a background group the `in` arm starts once the vault restore landed. The block
# is now the arm's two CHOOSER0= and APPCODE= lines (set in the parent, before the lanes start) followed by lane A's
# group, from its `{   # lane A` line to its closing `} &`, which the suite runs as `}` (in the foreground), so the
# group's variables reach the checks. test-in-scope-lanes.sh runs the lanes as the arm starts them.
# NWP-20261211-04: the CHOOSER0= and APPCODE= lines moved into in_lanes_early, which the arm runs before the vault restore
# (two-space indent); lane A's group still starts once the vault landed, so the block is those two lines and the group.
#
# The mutants edit the EXTRACTED block, not a copy of roamd, because M2 removes an extraction anchor: on a copy it would
# only ever reach EXTRACTION FAILED. --mutate also proves the refusals: an anchor missing or doubled, a /data path the
# re-root did not reach, and a missing stub each exit 2, so a broken harness can never read as a conviction.
#
#   bash test-appcode-restore-block.sh            # the cases, under every shell found
#   bash test-appcode-restore-block.sh --mutate   # ... plus mutants that must each CONVICT under every shell found
#
# Pure logic -- no device. Exit 0 all pass, 1 a check failed, 2 the harness could not run (never a pass).
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; -*) echo "usage: $0 [<nowhere_roamd.sh>] [--mutate]" >&2; exit 2 ;; *) SUT="$a" ;; esac; done
SELF="$0"
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT   # every case root, block and mutant copy is made inside it

SHELLS=""; for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
[ -n "$SHELLS" ] || { echo "no shell to run under" >&2; exit 2; }

PRINT_SHIM='command -v print >/dev/null 2>&1 || print() { _pn=1; while [ $# -gt 0 ]; do case "$1" in -rn|-nr) _pn=0; shift ;; -r) shift ;; --) shift; break ;; *) break ;; esac; done; if [ "$_pn" = 1 ]; then printf "%s\n" "$*"; else printf "%s" "$*"; fi; }'
sq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

ANCHOR_FIRST='  CHOOSER0="/data/user/0/com.nowhere.chooser/files"'   # NWP-20261211-04: in in_lanes_early
ANCHOR_APPCODE='  APPCODE="$CHOOSER0/.appcode"'
ANCHOR_STAGE='  APPCODE_STAGE="$CHOOSER0/.appcode.stage"   # NWP-20261216-02: lane A'"'"'s stage; the join renames it onto $APPCODE'
ANCHOR_LANE='    {   # lane A: #apps code -> user 0'"'"'s .appcode.stage (NWP-20261216-02; LANE A above)'
ANCHOR_RM='        rm -rf "$APPCODE_STAGE"'
ANCHOR_END='    } &'
ANCHOR_PUB='      # NWP-20261216-02: PUBLISH LANE A'"'"'S STAGE. This branch runs only after the vault landed. The join moves the stage'
ANCHOR_PUBEND='      rm -rf "$APPCODE_STAGE" 2>> "$LOG"'
FILES='data/user/0/com.nowhere.chooser/files'
SUCCESS='[roamd] IN "zqprofile" #apps code restored → user0 chooser '

# extract_block <roamd.sh> <out file> -> the re-rooted block; exit 2 when it cannot be read or re-rooted exactly.
extract_block() {
  local f="$1" out="$2" a c raw live
  for a in "$ANCHOR_FIRST" "$ANCHOR_APPCODE" "$ANCHOR_STAGE" "$ANCHOR_LANE" "$ANCHOR_RM" "$ANCHOR_PUB" "$ANCHOR_PUBEND"; do
    c=$(grep -cxF -- "$a" "$f")
    [ "$c" = 1 ] || { echo "EXTRACTION FAILED: '$a' appears $c times as a whole line in $f (want 1)" >&2; exit 2; }
  done
  # The three parent lines, then lane A's group; the group's closing `} &` is printed as `}`. Then the join's status read
  # (one `read`, as the join reads it) and the join's publication.
  raw=$(awk -v first="$ANCHOR_FIRST" -v ac="$ANCHOR_APPCODE" -v st="$ANCHOR_STAGE" -v lane="$ANCHOR_LANE" -v rm_line="$ANCHOR_RM" -v end="$ANCHOR_END" '
    $0 == first || $0 == ac || $0 == st { print; next }
    $0 == lane { on = 1 }
    on && $0 == rm_line { seen = 1 }
    on && seen && $0 == end { print "    }"; done = 1; exit }
    on { print }
    END { if (!done) print "NO-END" }' "$f")
  [ "$(printf '%s\n' "$raw" | tail -n 1)" = "    }" ] || { echo "EXTRACTION FAILED: no '$ANCHOR_END' after the failure arm's rm in $f" >&2; exit 2; }
  [ "$(printf '%s\n' "$raw" | head -n 2 | tail -n 1)" = "$ANCHOR_APPCODE" ] || { echo "EXTRACTION FAILED: '$ANCHOR_APPCODE' does not follow '$ANCHOR_FIRST' in $f" >&2; exit 2; }
  pub=$(awk -v a="$ANCHOR_PUB" -v b="$ANCHOR_PUBEND" '$0 == a { on = 1 } on { print } on && $0 == b { done = 1; exit } END { if (!done) print "NO-END" }' "$f")
  [ "$(printf '%s\n' "$pub" | tail -n 1)" = "$ANCHOR_PUBEND" ] || { echo "EXTRACTION FAILED: no '$ANCHOR_PUBEND' after the join's publication comment in $f" >&2; exit 2; }
  raw=$(printf '%s\n%s\n%s\n' "$raw" '      _aprc=1; if [ -f "$_inlanes/A" ]; then read -r _aprc < "$_inlanes/A" || _aprc=1; fi   # the join (harness)' "$pub")
  # Only the forms the block uses are rewritten, so the check below can still find any other /data path.
  printf '%s\n' "$raw" | sed -E 's#([" ])/data/#\1$ROOT/data/#g' > "$out"
  c=$(grep -cxF -- '  CHOOSER0="$ROOT/'"$FILES"'"' "$out")
  [ "$c" = 1 ] || { echo "RE-ROOT INCOMPLETE: the first line was not rewritten in $f" >&2; exit 2; }
  # The block runs a real rm -rf: this check comes before any child starts.
  live=$(sed -E -e 's/^[[:space:]]*#.*$//' -e 's/[[:space:]]#.*$//' -e 's#\$ROOT/data/##g' "$out")
  c=$(printf '%s\n' "$live" | grep -cE '(^|[^[:alnum:]_}/.-])/data([/"'"'"'[:space:]]|$)')
  [ "$c" = 0 ] || { echo "RE-ROOT INCOMPLETE: $c live line(s) of the block still hold an absolute /data path in $f" >&2; exit 2; }
}

# run_case <shell> <block file> <agent mode> <mkdir: real|refuse> <chooser: yes|no> -> sets ROOT_DIR, or HARNESS_ERR when
# the child did not run the block to its end. That is a harness failure, never a FAIL a mutant could be convicted by.
run_case() {
  local sh="$1" block="$2" mode="$3" md="$4" chooser="$5" root rc
  HARNESS_ERR=""
  root=$(mktemp -d -p "$W") || { HARNESS_ERR="no case dir"; return; }
  ROOT_DIR="$root"
  if [ "$chooser" = yes ]; then
    mkdir -p "$root/$FILES/.appcode.stage/old.app" "$root/$FILES/.appcode/held.app"
    : > "$root/$FILES/.appcode.stage/old.app/base.apk"
    echo planted > "$root/$FILES/.appcode/manifest.tsv"; echo apk > "$root/$FILES/.appcode/held.app/base.apk"
  fi
  : > "$root/log"
  mkdir -p "$root/lanes"   # the arm's lane dir; lane A writes its status there as its last step
  printf '%s\n' "$mode" > "$root/agent.mode"
  cat > "$root/agent" <<'AGENT'
#!/bin/sh
d=$(dirname "$0")
for a in "$@"; do printf '%s|' "$a"; done >> "$d/agent.argv"
echo >> "$d/agent.argv"
ls -A "$5" > "$d/agent.saw"
apk() { mkdir -p "$5/x.app" && : > "$5/x.app/base.apk"; }
case "$(cat "$d/agent.mode")" in
  ok)         apk "$@"; : > "$5/manifest.tsv"; exit 0 ;;
  nomanifest) apk "$@"; exit 0 ;;
  fail1)      apk "$@"; exit 1 ;;
  fail5)      apk "$@"; : > "$5/manifest.tsv"; exit 5 ;;
esac
exit 9
AGENT
  chmod +x "$root/agent"
  {
    printf '%s\n' "$PRINT_SHIM"
    printf 'set -u\n'
    printf 'ROOT=%s; MKDIR_MODE=%s\n' "$(sq "$root")" "$(sq "$md")"
    cat <<'STUB'
name=zqprofile; pass=zqpass; uid=11; _innet=""
LOG="$ROOT/log"; AGENT="$ROOT/agent"
_inlanes="$ROOT/lanes"; _inshare=6; NOWHERE_PROGRESS=""; _tlanes=0   # set by the arm before the lanes start (NWP-20261210-03; _tlanes NWP-20261211-05)
stat() { for _a in "$@"; do :; done; if [ "$_a" = "$ROOT/data/user/0/com.nowhere.chooser/files" ]; then echo 10077; else echo 0; fi; }
chown() { printf '%s\n' "$*" >> "$ROOT/chown.argv"; }
restorecon() { printf '%s\n' "$*" >> "$ROOT/restorecon.argv"; }
mkdir() { printf '%s\n' "$*" >> "$ROOT/mkdir.argv"; [ "$MKDIR_MODE" = real ] || return 1; command mkdir "$@"; }
mv() { printf '%s\n' "$*" >> "$ROOT/mv.argv"; command mv "$@"; }
_ms() { echo 0; }
_tlog() { :; }
qn() { printf '"%s"' "$1"; }
pw() { printf 'pw-%s' "$1"; }
pwv() { [ -z "$1" ] || pw "$1"; }
_se_v=""; _fh_v=""   # set at the top level in the script (NWP-20261205-18)
STUB
    cat "$block"
    printf 'printf "%%s\\n" "${_aprc-unset}" > "$ROOT/aprc"; printf "%%s\\n" "$_innet" > "$ROOT/innet"\n'
    printf ': > "$ROOT/reached"\n'
  } > "$root/case.sh"
  "$sh" "$root/case.sh" > "$root/child.out" 2>&1 </dev/null; rc=$?
  if [ "$rc" != 0 ]; then HARNESS_ERR="the child exited $rc: $(head -n 3 "$root/child.out")"
  elif [ ! -e "$root/reached" ]; then HARNESS_ERR="the child did not reach the end of the block"
  elif [ "$(grep -cE 'not found|syntax error|bad substitution|unbound variable|parameter not set' "$root/child.out")" != 0 ]; then
    HARNESS_ERR="a stub or a variable is missing: $(head -n 3 "$root/child.out")"
  fi
}

n_lines() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }

# cases <block file> <shell> -> prints one line per check; returns 0 all ok, 1 a check failed, 2 the harness could not run
cases() {
  local block="$1" sh="$2" p=0 x=0 R AC c
  chk() {
    local l="$1"; shift
    if "$@"; then p=$((p+1)); printf '  ok    %s\n' "$l"; else x=$((x+1)); printf '  FAIL  %s\n' "$l"; fi
  }
  # go <case> <agent mode> <mkdir> <chooser>: one case run; sets R and AC. A harness failure ends the suite with exit 2.
  go() {
    run_case "$sh" "$block" "$2" "$3" "$4"
    if [ -n "$HARNESS_ERR" ]; then echo "HARNESS ERROR $1 [$sh]: $HARNESS_ERR" >&2; return 2; fi
    R="$ROOT_DIR"; AC="$R/$FILES/.appcode"; ST="$R/$FILES/.appcode.stage"
  }
  no_success() { [ "$(grep -cF -- '#apps code restored' "$R/log")" = 0 ]; }
  # held: the planted .appcode is byte for byte as it was (two entries, their bytes)
  held() { [ "$(cat "$AC/manifest.tsv" 2>/dev/null)" = planted ] && [ "$(cat "$AC/held.app/base.apk" 2>/dev/null)" = apk ] \
    && [ "$(ls -A "$AC" 2>/dev/null | tr '\n' ' ')" = "held.app manifest.tsv " ] && [ "$(ls -A "$AC/held.app" 2>/dev/null)" = base.apk ]; }
  # stale_gone <case> [saw]: A1 inside this case; with `saw`, the agent ran and saw an empty stage.
  stale_gone() {
    chk "A1 [$sh] ($1) the stale .appcode.stage/old.app/base.apk is gone" [ ! -e "$ST/old.app/base.apk" ]
    [ "${2:-}" = saw ] && chk "A1 [$sh] ($1) the agent saw an empty stage (saw '$(tr '\n' ' ' < "$R/agent.saw" 2>/dev/null)')" \
      eval '[ -f "$R/agent.saw" ] && [ ! -s "$R/agent.saw" ]'
    return 0
  }
  agent_ran_once() {
    chk "A8 [$sh] ($1) one agent call, restore of the #apps scope into the stage, never .appcode (got '$(cat "$R/agent.argv" 2>/dev/null)')" \
      [ "$(cat "$R/agent.argv" 2>/dev/null)" = "restore|s3|pw-zqprofile#apps|pw-zqpass|$ST|" ]   # NWP-20261218-06: the scope is staged too
  }
  # nothing_left <case>: the fate every failed restore shares: no stage, .appcode as planted, nothing moved
  nothing_left() {
    chk "$1 [$sh] no stage remains" [ ! -e "$ST" ]
    if [ "$1" = A5 ]; then chk "$1 [$sh] no .appcode" [ ! -e "$AC" ]
    else chk "$1 [$sh] the planted .appcode is byte for byte as it was" held; fi
    chk "$1 [$sh] no mv (got '$(cat "$R/mv.argv" 2>/dev/null)')" [ ! -e "$R/mv.argv" ]
    chk "$1 [$sh] no chown (got '$(cat "$R/chown.argv" 2>/dev/null)')" [ ! -e "$R/chown.argv" ]
    chk "$1 [$sh] no restorecon (got '$(cat "$R/restorecon.argv" 2>/dev/null)')" [ ! -e "$R/restorecon.argv" ]
    chk "$1 [$sh] no success line" no_success
  }

  go A2 fail1 real yes || return 2
  stale_gone A2 saw; agent_ran_once A2; nothing_left A2

  go A3 nomanifest real yes || return 2
  stale_gone A3 saw; agent_ran_once A3; nothing_left A3

  go A4 ok real yes || return 2
  stale_gone A4 saw; agent_ran_once A4
  chk "A4 [$sh] one mv, of the stage onto .appcode (got '$(cat "$R/mv.argv" 2>/dev/null)')" \
    [ "$(cat "$R/mv.argv" 2>/dev/null)" = "$ST $AC" ]
  chk "A4 [$sh] no stage remains" [ ! -e "$ST" ]
  chk "A4 [$sh] .appcode holds the new APK and manifest.tsv, not the planted set" \
    eval '[ -f "$AC/x.app/base.apk" ] && [ -f "$AC/manifest.tsv" ] && [ ! -e "$AC/held.app" ] && [ "$(cat "$AC/manifest.tsv")" != planted ]'
  chk "A4 [$sh] chown -R to the owner stat printed for CHOOSER0, on the stage (got '$(cat "$R/chown.argv" 2>/dev/null)')" \
    [ "$(cat "$R/chown.argv" 2>/dev/null)" = "-R 10077:10077 $ST" ]
  chk "A4 [$sh] restorecon -R -D on the stage (got '$(cat "$R/restorecon.argv" 2>/dev/null)')" \
    [ "$(cat "$R/restorecon.argv" 2>/dev/null)" = "-R -D $ST" ]
  c=$(grep -cF -- "$SUCCESS" "$R/log")
  chk "A4 [$sh] one '#apps code restored' line in \$LOG (got $c)" [ "$c" = 1 ]

  go A5 ok real no || return 2
  chk "A5 [$sh] CHOOSER0 missing: no agent call" [ "$(n_lines "$R/agent.argv")" = 0 ]
  chk "A5 [$sh] CHOOSER0 stays missing" [ ! -e "$R/$FILES" ]
  nothing_left A5

  go A6 ok refuse yes || return 2
  chk "A6 [$sh] the refused mkdir is the one for the stage (got '$(cat "$R/mkdir.argv" 2>/dev/null)')" \
    [ "$(cat "$R/mkdir.argv" 2>/dev/null)" = "-p $ST" ]
  chk "A6 [$sh] mkdir refused: no agent call" [ "$(n_lines "$R/agent.argv")" = 0 ]
  nothing_left A6

  go A7 fail5 real yes || return 2
  stale_gone A7 saw; agent_ran_once A7; nothing_left A7
  chk "A7 [$sh] _aprc is 5 after the block (got '$(cat "$R/aprc")')" [ "$(cat "$R/aprc")" = 5 ]
  chk "A7 [$sh] the lane's status file holds 5 (got '$(cat "$R/lanes/A" 2>/dev/null)')" [ "$(cat "$R/lanes/A" 2>/dev/null)" = 5 ]

  printf '  -- [%s] %d passed, %d failed\n' "$sh" "$p" "$x"
  [ "$x" = 0 ]
}

# edit <id> <source> <dest>: one exact edit, which must match once, or exit non-zero. Bytes: roamd is not ours to decode.
edit() {
  python3 - "$1" "$2" "$3" <<'PY'
import sys
m, src, dst = sys.argv[1:]
s = open(src, 'rb').read()
FIRST = b'  CHOOSER0="/data/user/0/com.nowhere.chooser/files"\n'
FAIL_RM = b'        rm -rf "$APPCODE_STAGE"\n'
LANE_LINE = b"    {   # lane A: #apps code -> user 0's .appcode.stage (NWP-20261216-02; LANE A above)\n"
PUB_IF = b'      if [ "$_aprc" = 0 ] && [ -f "$APPCODE_STAGE/manifest.tsv" ] && [ ! -e "$_inlanes/stop" ]; then\n        rm -rf "$APPCODE" 2>> "$LOG"\n'
R = {
  # Mutants of the block.
  'M1': (b'\n      rm -rf "$APPCODE_STAGE"\n', b'\n'),
  'M2': (b'\n' + FAIL_RM, b'\n'),
  # NWP-20261216-02: the lane's manifest test; M3b, the join's
  'M3': (b'\n      if [ "$_aprc" = 0 ] && [ -f "$APPCODE_STAGE/manifest.tsv" ] && [ ! -e "$_inlanes/stop" ]; then\n        _tlog', b'\n      if [ "$_aprc" = 0 ] && [ ! -e "$_inlanes/stop" ]; then\n        _tlog'),
  'M3b': (PUB_IF, PUB_IF.replace(b' && [ -f "$APPCODE_STAGE/manifest.tsv" ]', b'')),
  'M4': (b'stat -c %u "$CHOOSER0"', b'stat -c %u "$APPCODE_STAGE"'),
  'M5': (b'\n        restorecon -R -D "$APPCODE_STAGE" 2>>"$LOG"\n', b'\n'),
  'M6': (b'elif [ -d "$CHOOSER0" ] && mkdir', b'elif mkdir'),
  'M7': (b'\n        wait "$_aag"; _aprc=$?\n', b'\n        wait "$_aag"; _aprc=0\n'),
  # NWP-20261216-02: the restore straight into $APPCODE; the stage left after the join; the move run on any status
  'M8': (b'"$(pw "$pass")" "$APPCODE_STAGE" >> "$LOG" 2>&1 &', b'"$(pw "$pass")" "$APPCODE" >> "$LOG" 2>&1 &'),
  # The lane removes a failed stage AND the join removes the stage on every path, so each of M2 and M10 drops the lane's
  # rm with the join's step it names: either alone is covered by the other, by design.
  'M2': [(b'\n' + FAIL_RM, b'\n'), (b'\n      rm -rf "$APPCODE_STAGE" 2>> "$LOG"\n', b'\n')],
  'M10': [(b'\n' + FAIL_RM, b'\n'), (PUB_IF, PUB_IF.replace(b'[ "$_aprc" = 0 ] && ', b''))],
  # Edits of a copy of roamd, which the suite must refuse.
  'X1': (b'\n' + FIRST, b'\n'),
  'X2': (b'\n' + FAIL_RM, b'\n'),
  'X3': (b'\n' + FIRST, b'\n' + FIRST + FIRST),
  'X4': (b'\n' + FAIL_RM, b'\n' + FAIL_RM + FAIL_RM),
  'X5': (b'\n' + LANE_LINE, b'\n' + LANE_LINE + b'          X=/data/leak\n'),
}
for a, b in (R[m] if isinstance(R[m], list) else [R[m]]):
    if s.count(a) != 1:
        sys.exit('%s matched %d times (want 1)' % (m, s.count(a)))
    s = s.replace(a, b, 1)
open(dst, 'wb').write(s)
PY
}

# run_mutants <block file>: each CONVICTED only when the cases return 1 with a FAIL line for each named case, under each
# shell. Anything else, a harness error included, fails the run.
run_mutants() {
  local block="$1" bad=0 entry m named desc c sh rc out k n miss
  for entry in \
    "M1|A1|the pre-restore rm of the stage removed" \
    "M3|A3|the lane's manifest.tsv test removed (the stage is chowned without a manifest)" \
    "M3b|A3|the join's manifest.tsv test removed (the move runs when the manifest is missing)" \
    "M4|A4|the chown's owner read from the stage, not CHOOSER0" \
    "M5|A4|the restorecon removed" \
    "M6|A5|the CHOOSER0 test removed" \
    "M7|A7|the agent's exit status ignored" \
    "M8|A8 A2|the restore straight into \$APPCODE" \
    "M2|A2 A3|the stage left after a failure (the lane's and the join's rm of the stage removed)" \
    "M10|A7|the move run on any status (the lane's rm and the join's status test removed: an exit 5 set is moved)"; do
    IFS='|' read -r m named desc <<< "$entry"
    c=$(mktemp -p "$W") || return 1
    if ! edit "$m" "$block" "$c"; then echo "  FAIL  $m did not apply: $desc"; bad=1; continue; fi
    for sh in $SHELLS; do
      out=$(cases "$c" "$sh" 2>&1); rc=$?
      miss=""
      for k in $named; do
        n=$(printf '%s\n' "$out" | grep -c "^  FAIL  $k \[$sh\]")
        [ "$n" -gt 0 ] || miss="$miss $k"
      done
      if [ "$rc" = 1 ] && [ -z "$miss" ]; then echo "  ok    $m CONVICTED under $sh ($named): $desc"
      else echo "  FAIL  $m rc=$rc under $sh (want 1), no FAIL line for:${miss:- (none missing)}: $desc"; bad=1; fi
    done
  done
  return $bad
}

# refused <label> <message> <script> <roamd>: that run must exit 2 and print <message>, before any case can pass or fail.
refused() {
  local out rc
  out=$(TMPDIR="$W" bash "$3" "$4" 2>&1); rc=$?
  case "$rc:$out" in
    2:*"$2"*) echo "  ok    $1: exit 2, $2"; return 0 ;;
    *) echo "  FAIL  $1: rc=$rc, want exit 2 and '$2'"; return 1 ;;
  esac
}

run_refusals() {
  local bad=0 entry x msg desc c
  for entry in \
    "X1|EXTRACTION FAILED|the first anchor is missing" \
    "X2|EXTRACTION FAILED|the failure arm's rm is missing" \
    "X3|EXTRACTION FAILED|the first anchor appears twice" \
    "X4|EXTRACTION FAILED|the failure arm's rm appears twice" \
    "X5|RE-ROOT INCOMPLETE|a live /data path the rewrite does not reach"; do
    IFS='|' read -r x msg desc <<< "$entry"
    c=$(mktemp -p "$W") || return 1
    if ! edit "$x" "$SUT" "$c"; then echo "  FAIL  $x did not apply: $desc"; bad=1; continue; fi
    refused "$x $desc" "$msg" "$SELF" "$c" || bad=1
  done
  c=$(mktemp -p "$W") || return 1
  sed '/^_ms() /d' "$SELF" > "$c"
  if cmp -s "$SELF" "$c"; then echo "  FAIL  X6 did not apply: a missing stub"; bad=1
  else refused "X6 a missing stub" "HARNESS ERROR" "$c" "$SUT" || bad=1; fi
  return $bad
}

BLOCK=$(mktemp -p "$W") || exit 2
extract_block "$SUT" "$BLOCK"
echo "the #apps restore block: $SUT"
echo "shells:$SHELLS"
FAILED=0
for s in $SHELLS; do
  cases "$BLOCK" "$s"; rc=$?
  case "$rc" in 0) ;; 1) FAILED=1 ;; *) exit 2 ;; esac
done
[ "$FAILED" = 0 ] || exit 1
if [ "$MUTATE" = yes ]; then
  command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 on this host -- the mutants did NOT run" >&2; exit 2; }
  echo "-- mutants (each must be CONVICTED under every shell found) --"
  BAD=0
  run_mutants "$BLOCK" || BAD=1
  echo "-- refusals (each must exit 2, so a broken harness never reads as a conviction) --"
  run_refusals || BAD=1
  [ "$BAD" = 0 ] || { echo "SOME MUTANTS SURVIVED OR FAILED"; exit 1; }
  echo "all mutants convicted"
fi
exit 0
