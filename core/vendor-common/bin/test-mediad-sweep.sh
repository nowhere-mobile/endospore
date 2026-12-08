#!/usr/bin/env bash
# test-mediad-sweep.sh [<nowhere_mediad.sh>] [--mutate] -- mediad's sweep-only mode and its start-time stale
# sweep are EXECUTED (NWP-20261022-16).
#
# WHY THIS IS COMMITTED. On Endospore, roamd's stop_mediad no longer unmounts (its confined domain lacks
# CAP_SYS_ADMIN): it removes mediad.req, drops $STATE/mediad.sweep, kicks mediad and reads /proc/mounts back. The
# SWEEP-ONLY MODE at the top of nowhere_mediad.sh is therefore how a sign-out detaches the on-demand media FUSE
# overlays and their .under binds, and a surviving mount is an amnesia failure (removeUser cannot delete through a
# mountpoint; a seal walk hangs on a dead-daemon mount). Three rules are load-bearing and were executed by no test:
#   - the sweep runs BEFORE the conf sourcing and the req read ("the marker means clean up, never serve"), so it
#     works with no credentials and with no req -- stop_mediad removes the req FIRST;
#   - each entry is classified by RE-READING /proc/mounts after a failed `umount -l` (one underlying mount appears
#     at several paths, so a sibling's failure is "already gone", not SWEEP-FAILED -- NWP-20260828-09); since
#     NWP-20261119-05 a failed entry is queued and ONE re-read after the loop classifies the whole queue;
#   - the marker, the list file and the pending files are removed on every path;
#   - a table that could not be READ (a failed read, or an empty one) is never reported as a clean sweep: the top
#     read logs SWEEP-UNREADABLE and the re-read after a failed umount counts the mount as "unverified", not
#     "already gone" (NWP-20261026-24; roamd's stop_mediad applies the same rule to its own read).
# The start path's stale sweep detaches ONLY this user's leftovers and decodes each path with unesc_mount
# (NWP-20260828-06: the escaped "\040" of a WhatsApp folder named a file that did not exist).
#
# NWP-20261109-02: every line that names a mount path prints it through qn as ONE quoted token (SWEEP-FAILED,
# stale overlay/bind detached, and their DETACH-FAILED lines), and umount's own stderr (`umount: <path>: <errno>`)
# no longer goes to the log: a failure line carries only the errno word, or `error`. mediad.log keeps a tail across
# every reap and log_scrub redacts quoted tokens only, so a bare folder name of a departed profile outlived the scrub
# and rode a later session's issue report (Q001 (e), docs/product-decisions.md). Q1-Q4 run the shipped LOG_SCRUB_SED
# (taken from nowhere_roamd.sh by name) over the log and demand that no part of the path survives.
#
# HOW. The pieces are extracted BY ANCHOR (EXTRACTION FAILED, exit 2, when an anchor moved or a block does not
# parse under `sh -n`), /proc/mounts is rewritten to a fixture file, and umount and date are PATH stubs. The stub
# umount succeeds unless the decoded path is listed in a fail file, and on success drops every fixture line that
# shares the detached line's DEVICE field -- so each fixture gives one underlying mount its own device field (m1,
# m2, ...) and one mount listed at three paths shares one (the script never reads that field; on a phone every
# overlay reads nowhere_media). Each block runs in a subshell, so its `exit 0` ends only that run, under every POSIX
# shell found (bash, and sh/dash/mksh where they are not bash). Cases 5 and 5b run the WHOLE script with every
# absolute path rewritten into the scratch root.
#
# A case may put its own `cat` (case_cat) or a umount that wrecks the fixture into the run, to make ONE read fail.
# A table is made unreadable by REPLACING the fixture file with a directory, never by chmod: a root runner ignores
# the mode bits.
#
# NWP-20261115-05: B1-B3 run the sweep against a table over 128 KiB under the device's printf limit (a printf
# stub in run_block: one argument over 131072 bytes fails with E2BIG, as /system/bin/printf does). P1/P2 must convict.
#
# NWP-20261119-05 (h49 #3): the sweep's work is linear in the mount count. The list holds every fuse.nowheremedia
# line before the .under binds, a failed umount reads nothing, and one re-read after the loop classifies the queue
# with two grep -f calls. W1 counts the table reads (case_cat's counter) for 60 folders: exactly two. W2 pins the
# order, W3 a pending entry that stays mounted, W4/W4b an unreadable final re-read, W5 a sweep with no failure (one
# read), W6 a re-read with no field 2, W7 (RF-001) many mounts that stay mounted beside many that detach: the traced
# commands after the loop (set -x, tracework) do not grow with the already-gone entries and grow by the same step for
# each further still-mounted one. The date stub prints 1000 for the first `date +%s` of a run and 1007 after, so
# every summary ends ` in 7s DATE`. Mutants M1-M7 (and M5b, the unreadable path) must convict.
#
# NWP-20261122-18: the start path's stale sweep reads the table ONCE (`_smt`) and keeps the status. SU1 dir (the
# table is a directory), SU1 status (case_cat prints the table and exits 1) and SU2 empty (a read that exits 0 and
# prints nothing) each log exactly one STALE-SWEEP-UNREADABLE line, call no umount, log no stale line and run to the
# end of the block. SU3 checks the source: the extracted block, comment lines dropped, names /proc/mounts once (the
# cat). C6 also demands no STALE-SWEEP-UNREADABLE line on a readable table. Mutants SM1-SM4 must convict.
#
# NWP-20261125-13: a sweep list the sweep cannot write is never a clean sweep. These cases run bash as --posix.
# U1: $SWEPT is a directory: one SWEEP-UNWRITABLE line, no summary, no umount, the marker and the other lists gone.
# U2: $PEND is a symlink to /dev/full (the full-tmpfs shape: the truncation succeeds, every write fails with ENOSPC
# and `[ -s ]` is false): two failed umounts count unverified, never nowhere. No other list may point at /dev/full:
# the block READS those, and a read of /dev/full never ends. U3: $STILL is a directory and the one failed umount stays
# listed: unverified, never gone and never dropped. U3b: as U3, but the umount stub removes the directory at the
# failure (AFTERFAIL=stillgone), so the later grep writes $STILL. Under dash a redirection error is status 2, which
# main already reads as an error, so U3 alone cannot convict U-M3 under dash; U3b does, under every shell. U4/U5:
# $PEND or $MNTSET is a directory: every pending entry unverified (today's result, pinned). Every planted directory
# holds one entry, because an empty btrfs directory has size 0 and `[ -s ]` would be false. EVERY plant case calls
# case_chmod, a no-op chmod on PATH: chmod follows U2's link, so a root runner would change /dev/full itself; and the
# block's `chmod 600` takes the search bit off a planted directory, so a non-root runner could not remove its entry
# (U3b's stub and the EXIT trap would both fail). c4x checks that the kept plant still has its search bit. Mutants
# U-M1..U-M4 must convict under every shell.
#
# This suite pins SHIPPED behaviour: its cases pass on main, except U1, U2, U3 (bash and mksh) and U3b, which fail on
# the code before NWP-20261125-13 by design. U4 and U5 pass there: they pin unchanged behaviour. What must fail is
# every mutant.
#
# NWP-20261210-29 (S20): the sweep logs one "sweep phases:" line after its summary: list, detach over <k> entries
# and classify, in ms, from four _ms stamps (the helper is extracted by anchor like the others, never redefined
# here). The date stub keeps a millisecond clock file for `date +%s%3N`: each umount call adds 200 ms and each
# case_cat table read adds 50 ms, so a phase's ms are exact. It also counts every `date` call (DATEALL). PH1 pins
# the split over six entries (two layers at three paths), PH2 a sweep with no failure (classify 0ms), PH3 a clock
# that prints nothing (unclocked), PH4 a line with no path that the shipped scrub leaves alone, and PH5 the cost:
# a 60-folder sweep makes exactly 7 date calls (main made 3), so no stamp runs per entry. Mutants P1-P6 must
# convict and the control PC must survive. PH1-PH5 fail on main by design (it has no phase line and no _ms).
#
# NWP-20261216-06: every block runs under a bound. On 2026-11-22 W7 failed under sh on a loaded build box (load ~85):
# its 400-entry block hit the flat 60 s bound, and the only signs were a missing summary, missing SWEEP-FAILED lines
# and C4 survivors. run_block now takes an optional bound (default 60 s). W7's fixtures pass the bound that `mixed`
# computes, 60 + ceil(entries / 2) s, where entries = stuck + 3 x gone (w7_bound; mixed 40 120 is 400 entries, 260 s).
# A block killed by its bound (timeout's status 124) prints `  TIMED OUT after <n>s: <case>, harness line <k>
# (<shell>)` and counts as a failed check; the block's status is returned unchanged. T1-T4 drive run_block itself
# (T1: a sleeping block past a 0.3 s bound). Mutant H1, run on a copy of this harness, drops the TIMED OUT line;
# T1 must convict it under every shell.
#
#   bash test-mediad-sweep.sh            # the cases
#   bash test-mediad-sweep.sh --mutate   # ... plus mutations that must each CONVICT the suite
#   bash test-mediad-sweep.sh --timeout-probe   # T1-T4 only (mutant H1 runs this on its copy)
#   bash test-mediad-sweep.sh --judge-probe     # P1-P3 through ci/mutjobs.sh only (mutant H2 runs this on its copy)
#
# NWP-20261220-22: MUTJOBS=<n> (default 1) judges n mutants at once through ci/mutjobs.sh (MUTJOBS_LIB names another
# copy; mutant H2 does). Every mutant is BUILT in this process, in order; its INERT and BROKEN text checks stay here.
# Each judge runs as its own job and writes its verdict to its own slot under $W; the verdicts print in declaration
# order, and a judge that left no verdict is BROKEN, never a pass. --judge-probe judges three planted mutants with
# MUTJOBS=2: P1 fails its expected case (convicted), P2 passes (SURVIVED), P3's judge is `true` and writes nothing
# (BROKEN). It prints those three lines in that order and exits 1. Mutant H2, run on a copy of this harness with a
# copy of the collector that reads a missing verdict as a conviction, is convicted when the probe prints anything
# else. The failed_on self-checks and H1 run in this process, as before.
set -uo pipefail

MUTATE=no; PROBE=no; JPROBE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; --timeout-probe) PROBE=yes ;; --judge-probe) JPROBE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_mediad.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

# The collector (ci/mutjobs.sh). A copy of this harness runs from $W, so the parent names the file by MUTJOBS_LIB.
MJLIB="${MUTJOBS_LIB:-$(cd "$(dirname "$0")/../../.." 2>/dev/null && pwd)/ci/mutjobs.sh}"
export MUTJOBS_LIB="$MJLIB"

# score_convict <label> <out> <rc> <expected>...: convict's verdict on one judge's output. One line; 0 = convicted.
score_convict() {
  local label="$1" out="$2" rc="$3" e miss=""; shift 3
  if [ "$rc" -eq 2 ]; then echo "  BROKEN    $label -- the mutant no longer extracts or parses"; return 1; fi
  if [ "$rc" -eq 0 ]; then echo "  SURVIVED  $label"; return 1; fi
  for e in "$@"; do
    case "$out" in *"FAIL  $e "*) ;; *) miss="$miss $e" ;; esac
  done
  if [ -n "$miss" ]; then echo "  UNCONVICTED $label -- it failed, but not on:$miss"; return 1; fi
  echo "  convicted $label"
}

if [ "$JPROBE" = yes ]; then
  [ -f "$MJLIB" ] || { echo "no collector: $MJLIB" >&2; exit 2; }
  . "$MJLIB"
  MUTJOBS=2; mj_init "$W/judge" || exit 2
  jp() { score_convict "$1" "$2" "$3" "$4"; }
  mj_run P1 jp P1 '  FAIL  X1 the planted case (bash)' 1 X1
  mj_run P2 jp P2 '  ok    X1 the planted case (bash)' 0 X1
  mj_run P3 true
  mj_drain
  [ "$MJ_FAILS" -eq 0 ] || exit 1
  exit 0
fi

# Shells: bash, plus sh/dash/mksh where they are a different interpreter (deduped by realpath).
SHELLS=""; SEEN=" "
for cand in bash sh dash mksh; do
  p=$(command -v "$cand" 2>/dev/null) || continue
  r=$(readlink -f "$p")
  case "$SEEN" in *" $r "*) continue ;; esac
  SEEN="$SEEN$r "; SHELLS="$SHELLS $p"
done
[ -n "$SHELLS" ] || { echo "no POSIX shell found" >&2; exit 2; }

# ---- extraction by anchor -------------------------------------------------------------------------------------
UNESC=$(awk 'index($0,"unesc_mount() {")==1{on=1} on{print} on&&$0=="}"{exit}' "$SUT")
QN=$(awk 'index($0,"qn() {")==1{on=1} on{print} on&&$0=="}"{exit}' "$SUT")
UERR=$(awk 'index($0,"umount_err() {")==1{on=1} on{print} on&&$0=="}"{exit}' "$SUT")
# NWP-20261210-29: _ms is one line, the same as roamd's (checked below).
MS=$(grep -m1 '^_ms() { ' "$SUT")
SWEEPBLK=$(awk '$0=="if [ -f \"$SWEEP\" ]; then"{on=1} on{print} on&&$0=="fi"{exit}' "$SUT")
STALEBLK=$(awk 'index($0,"_smt=$(cat /proc/mounts")==1{on=1} on{print} on&&$0=="unset _smt _smtrc"{exit}' "$SUT")

extract_fail() { echo "EXTRACTION FAILED: $1 in $SUT" >&2; exit 2; }
needs() { # needs <name> <text> <marker>...
  local what="$1" text="$2" mk; shift 2
  [ -n "$text" ] || extract_fail "$what (empty)"
  for mk in "$@"; do
    case "$text" in *"$mk"*) ;; *) extract_fail "$what (no '$mk')" ;; esac
  done
  printf '%s\n%s\n%s\n%s\n%s\n' "$UNESC" "$QN" "$UERR" "$MS" "$text" | sh -n 2>/dev/null || extract_fail "$what (does not parse)"
}
[ -n "$UNESC" ] || extract_fail "unesc_mount"
case "$UNESC" in *sed*) ;; *) extract_fail "unesc_mount (no sed)" ;; esac
printf '%s\n' "$UNESC" | sh -n 2>/dev/null || extract_fail "unesc_mount (does not parse)"
[ -n "$QN" ] || extract_fail "qn"
case "$QN" in *sed*) ;; *) extract_fail "qn (no sed)" ;; esac
case "$SWEEPBLK$STALEBLK" in *umount_err*) [ -n "$UERR" ] || extract_fail "umount_err" ;; esac
[ -n "$MS" ] || extract_fail "_ms"
case "$MS" in *'date +%s%3N'*) ;; *) extract_fail "_ms (no date +%s%3N)" ;; esac
printf '%s\n' "$MS" | sh -n 2>/dev/null || extract_fail "_ms (does not parse)"
needs "the sweep block" "$SWEEPBLK" 'mediad.sweep.list' 'sweep done:' 'sweep phases:'
needs "the stale sweep" "$STALEBLK" 'stale overlay detached' 'stale bind detached' 'STALE-SWEEP-UNREADABLE'
case "$STALEBLK" in *"unset _smt _smtrc") ;; *) extract_fail "the stale sweep (no end)" ;; esac

# LOG_SCRUB_SED by name from roamd (beside this file, not $SUT: a mutant copy lives in $W), and a positive control.
ROAMD="${SWEEP_ROAMD:-$(dirname "$0")/nowhere_roamd.sh}"   # SWEEP_ROAMD: mutant H1 runs a copy from $W
eval "$(grep -m1 '^LOG_SCRUB_SED=' "$ROAMD")"
[ -n "${LOG_SCRUB_SED:-}" ] || { echo "EXTRACTION FAILED: LOG_SCRUB_SED in $ROAMD" >&2; exit 2; }
[ "$MS" = "$(grep -m1 '^_ms() { ' "$ROAMD")" ] || extract_fail "_ms (not the same line as roamd's)"
[ "$(printf '%s\n' 'x "a b"' | sed -E "$LOG_SCRUB_SED")" = 'x "<name>"' ] \
  || { echo "EXTRACTION FAILED: LOG_SCRUB_SED does not redact a quoted token" >&2; exit 2; }
# test-log-name-scrub.sh's PRINT_SHIM, with one difference: each printf is `command printf` (NWP-20261115-05). bash
# and dash have no `print`; mksh (the device's sh) does. The shim stands in for mksh's builtin print, which nothing
# exec's and which has no argument length limit, so it must not reach run_block's printf stub (the device's limit).
PRINT_SHIM='print() { local nl=1; while [ $# -gt 0 ]; do case "$1" in -rn|-nr) nl=0; shift ;; -r) shift ;; --) shift; break ;; *) break ;; esac; done; if [ "$nl" = 1 ]; then command printf "%s\n" "$*"; else command printf "%s" "$*"; fi; }'

# ---- stubs ----------------------------------------------------------------------------------------------------
mkdir -p "$W/stubbin"
cat > "$W/stubbin/umount" <<'EOF'
#!/bin/sh
# Stub umount. Encodes the path into the /proc/mounts escapes with its OWN sed -- never the SUT's unesc_mount --
# ONCE per call and compares raw fields, so a fixture of hundreds of lines forks no sed per line (W1).
for P; do :; done
# What toybox prints when umount fails, per the case: `umount: <path>: <errno>`, or the variants umount_err guards.
fail_out() {
  case "${UMOUNT_ERR:-}" in
    nocolon) printf 'Invalid argument\n' >&2 ;;
    path) printf 'umount: %s\n' "$P" >&2 ;;
    long) printf 'umount: %s: %s\n' "$P" "$(printf 'x%.0s' $(seq 1 90))" >&2 ;;
    *) printf 'umount: %s: Invalid argument\n' "$P" >&2 ;;
  esac
}
printf '%s\n' "$P" >> "$CALLS"
# NWP-20261210-29: every umount call, failed or not, costs 200 ms on the case's clock.
if [ -n "${CLOCKF:-}" ] && [ -f "$CLOCKF" ]; then read -r c < "$CLOCKF"; echo $((c + 200)) > "$CLOCKF"; fi
if [ -e "$LISTF" ]; then stat -c %a "$LISTF" >> "$MODEF"; fi
if [ -e "$PENDF" ]; then stat -c %a "$PENDF" >> "$PMODEF"; fi
E=$(printf '%s' "$P" | sed -e 's/\\/\\134/g' -e 's/ /\\040/g' -e 's/	/\\011/g')
hit=""
while read -r dev mnt rest; do
  if [ "$mnt" = "$E" ]; then hit="$dev"; break; fi
done < "$FIXTURE"
[ -n "$hit" ] || { fail_out; exit 1; }
if grep -qxF "$P" "$FAILF" 2>/dev/null; then
  # AFTERFAIL: make the NEXT read of the table fail (dir), come back empty with a good status (empty), or come back
  # readable and non-empty with no second field (nofield).
  case "${AFTERFAIL:-}" in
    dir) rm -f "$FIXTURE"; mkdir "$FIXTURE" ;;
    empty) : > "$FIXTURE" ;;
    nofield) printf 'x\n' > "$FIXTURE" ;;
    # stillgone (NWP-20261125-13): remove the planted $STILL directory and record that it is gone.
    stillgone) rm -rf "$ROOT/state/mediad.sweep.still" && [ ! -e "$ROOT/state/mediad.sweep.still" ] && : > "$ROOT/stillgone.ok" ;;
  esac
  fail_out; exit 1
fi
awk -v dev="$hit" '$1 != dev' "$FIXTURE" > "$FIXTURE.new" && mv "$FIXTURE.new" "$FIXTURE"
exit 0
EOF
# Stub date: `date +%s` prints 1000 on its first call in a run and 1007 after (the counter is read with `read`, never
# with a cat: case_cat counts every cat); any other call prints DATE. NWP-20261210-29: `date +%s%3N` prints the case's
# clock file (CLOCKF), or nothing when it is missing; every call, of any kind, adds one to DATEALL.
cat > "$W/stubbin/date" <<'EOF'
#!/bin/sh
if [ -n "${DATEALL:-}" ]; then
  a=0; [ -f "$DATEALL" ] && read -r a < "$DATEALL"
  echo $((a + 1)) > "$DATEALL"
fi
if [ "${1:-}" = "+%s%3N" ]; then
  [ -n "${CLOCKF:-}" ] && [ -f "$CLOCKF" ] && { read -r c < "$CLOCKF"; echo "$c"; }
  exit 0
fi
if [ "${1:-}" = "+%s" ]; then
  n=0; [ -f "$DATECNT" ] && read -r n < "$DATECNT"
  n=$((n + 1)); echo "$n" > "$DATECNT"
  if [ "$n" -eq 1 ]; then echo 1000; else echo 1007; fi
  exit 0
fi
echo DATE
EOF
chmod +x "$W/stubbin/umount" "$W/stubbin/date"

# ---- helpers --------------------------------------------------------------------------------------------------
FAILS=0; CD=""; CASEBIN=""; AFTERFAIL=""; CATFROM=""; CATALT=""; UMOUNT_ERR=""; XT=""; SHOPT=""; FIXNAME=""; FIXBOUND=60
ok() { [ -n "${QUIET:-}" ] || printf '  ok    %s\n' "$1"; }
no() { FAILS=$((FAILS + 1)); printf '  FAIL  %s\n' "$1"; }

# new_case -> CD: a scratch case dir with state/, an empty mounts fixture and empty record files.
new_case() {
  CD=$(mktemp -d -p "$W")
  mkdir -p "$CD/state"
  : > "$CD/mounts"; : > "$CD/calls"; : > "$CD/fail"; : > "$CD/modes"; : > "$CD/pmodes"
  : > "$CD/state/mediad.sweep"
  echo 1763500000000 > "$CD/clock"              # NWP-20261210-29: a 13-digit start, as on a device (mksh wraps it)
  CASEBIN=""; AFTERFAIL=""; CATFROM=""; CATALT=""; UMOUNT_ERR=""; XT=""; SHOPT=""; FIXNAME=""; FIXBOUND=60
}

# case_cat <from-call> [<alt-file>]: put a `cat` of this case's own on PATH for this case only. It prints the
# fixture and exits 0 until its <from-call>th call; from then on it prints <alt-file> (default: the fixture) and
# exits 1. The counter lives in the case dir; the stub reads with `read`, never with a cat.
case_cat() {
  CASEBIN="$CD/bin"; CATFROM="$1"; CATALT="${2:-$CD/mounts}"
  mkdir -p "$CASEBIN"; echo 0 > "$CD/catcnt"
  cat > "$CASEBIN/cat" <<'EOF'
#!/bin/sh
n=0; read -r n < "$CATCNT"
n=$((n + 1)); echo "$n" > "$CATCNT"
if [ -f "$CLOCKF" ]; then read -r c < "$CLOCKF"; echo $((c + 50)) > "$CLOCKF"; fi
src="$FIXTURE"; [ "$n" -ge "$CATFROM" ] && src="$CATALT"
while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "$l"; done < "$src"
[ "$n" -ge "$CATFROM" ] && exit 1
exit 0
EOF
  chmod +x "$CASEBIN/cat"
}

# case_chmod (NWP-20261125-13): put a no-op `chmod` on PATH for this case only. Every plant case calls it (see the
# header): the block's `chmod 600` must not follow U2's /dev/full link or take the search bit off a planted directory.
case_chmod() {
  CASEBIN="$CD/bin"; mkdir -p "$CASEBIN"
  printf '#!/bin/sh\nexit 0\n' > "$CASEBIN/chmod"; chmod +x "$CASEBIN/chmod"
}

# plant_dir <name>: replace $STATE/<name> with a directory that holds one entry, so `[ -s ]` is true on every
# filesystem (an empty btrfs directory has size 0).
plant_dir() { mkdir "$CD/state/$1"; : > "$CD/state/$1/entry"; }

# mixed <stuck> <gone>: a fresh case of <stuck> layers whose umount fails and that stay mounted (one path each, in
# the fail file) and <gone> layers at three paths that detach, so each leaves two pending entries already gone. The
# block runs traced (set -x, to $CD/xtrace). It sets FIXBOUND, the bound W7 passes to run_block (w7_bound), and
# FIXNAME, which a TIMED OUT line prints.
mixed() {
  local k
  new_case; XT="$CD/xtrace"; FIXNAME="mixed $1 $2"; FIXBOUND=$(w7_bound "$1" "$2")
  for k in $(seq 1 "$2"); do
    printf 'g%s /data/user/10/com.x/files/G%s fuse.nowheremedia rw 0 0\n' "$k" "$k"
    printf 'g%s /data_mirror/data_ce/null/10/com.x/files/G%s fuse.nowheremedia rw 0 0\n' "$k" "$k"
    printf 'g%s /mnt/pass_through/0/emulated/10/com.x/files/G%s fuse.nowheremedia rw 0 0\n' "$k" "$k"
  done > "$CD/mounts"
  for k in $(seq 1 "$1"); do
    printf 's%s /data/user/10/com.y/files/S%s fuse.nowheremedia rw 0 0\n' "$k" "$k" >> "$CD/mounts"
    printf '/data/user/10/com.y/files/S%s\n' "$k" >> "$CD/fail"
  done
  printf '%s\n' '/dev/fuse /storage/emulated fuse rw 0 0' >> "$CD/mounts"
}

# tracework: the traced commands the block ran after its loop -- from the `[ -s <pending> ]` test to the summary
# echo. Every shell's xtrace prints one line per simple command; a count of lines is deterministic, a time is not.
tracework() {
  local line on=0 n=0
  while IFS= read -r line; do
    case "$line" in *"-s "*"/mediad.sweep.pending"*) on=1 ;; esac
    case "$line" in *"sweep done:"*) [ "$on" = 1 ] && break ;; esac
    [ "$on" = 1 ] && n=$((n + 1))
  done < "$CD/xtrace"
  printf '%s' "$n"
}

# unreadable: replace the fixture with a directory.
unreadable() { rm -f "$CD/mounts"; mkdir "$CD/mounts"; }

# w7_bound <stuck> <gone> (NWP-20261216-06): the bound in seconds of a `mixed <stuck> <gone>` block. The fixture
# lists stuck + 3 x gone entries (each gone layer at three paths; the one non-media line is not an entry), and the
# bound is 60 + ceil(entries / 2): 60 s of headroom plus 0.5 s per entry. mixed 40 120 -> 400 entries -> 260 s.
w7_bound() { echo $((60 + ($1 + 3 * $2 + 1) / 2)); }

# case_at <line>: the id of the case whose heading comment (`# C1: ...`, `# W7 (RF-001): ...`) is the nearest one at
# or above <line> of this harness. An id holds a digit after its capitals, or is all capitals with a colon.
case_at() {
  awk -v n="$1" 'NR > n { exit }
    $1 == "#" && ($2 ~ /^[A-Z]+[0-9]/ || $2 ~ /^[A-Z][A-Z]+:$/) { id = $2; sub(/:$/, "", id) }
    END { print (id == "" ? "?" : id) }' "$0"
}

# run_block <shell> <block-text> [<bound-seconds>]: run a block in a subshell of that shell against $CD. The block
# runs under the device's printf limit (NWP-20261115-05): the printf stub is test-stop-mediad-verify.sh's. It is
# killed after <bound-seconds> (default 60; W7 passes FIXBOUND). A kill by the bound (timeout's status 124) prints one
# TIMED OUT line that names the case and the shell, and counts as a failed check (NWP-20261216-06). The status of
# the block is returned unchanged, 124 included.
run_block() {
  local sh="$1" bound="${3:-60}" text txt rc
  text=$(printf '%s\n' "$2" | sed "s#/proc/mounts#$CD/mounts#g")
  txt='umask 022
STATE="$ROOT/state"; LOG="$ROOT/log"; SWEEP="$STATE/mediad.sweep"
USERDIR=/data/user/10; MEDIADIR=/data/media/10; uid=10
# The device mksh has no printf builtin: printf goes through exec(2), and one argument over MAX_ARG_STRLEN (128 KB)
# fails with E2BIG. bash and dash run a builtin that has no limit, so every shell gets the device limit here.
printf() {
  local __pa
  for __pa in "$@"; do
    if [ "${#__pa}" -gt 131072 ]; then echo "printf: Argument list too long" >&2; return 126; fi
  done
  command printf "$@"
}
command -v print >/dev/null 2>&1 || eval "$PSHIM"
eval "$UNESC"
eval "$QN"
eval "$UERR"
eval "$MS"
if [ -n "${XT:-}" ]; then exec 2>>"$XT"; set -x; fi
eval "$BLK"'
  env PATH="${CASEBIN:+$CASEBIN:}$W/stubbin:$PATH" XT="$XT" AFTERFAIL="$AFTERFAIL" UMOUNT_ERR="$UMOUNT_ERR" PSHIM="$PRINT_SHIM" QN="$QN" UERR="$UERR" MS="$MS" CLOCKF="$CD/clock" DATEALL="$CD/dateall" CATFROM="$CATFROM" CATALT="$CATALT" \
      CATCNT="$CD/catcnt" FIXTURE="$CD/mounts" CALLS="$CD/calls" FAILF="$CD/fail" \
      LISTF="$CD/state/mediad.sweep.list" MODEF="$CD/modes" PENDF="$CD/state/mediad.sweep.pending" PMODEF="$CD/pmodes" \
      DATECNT="$CD/datecnt" ROOT="$CD" UNESC="$UNESC" BLK="$text" \
      timeout "$bound" "$sh" $SHOPT -c "$txt" >/dev/null 2>&1
  rc=$?
  if [ "$rc" -eq 124 ]; then
    FAILS=$((FAILS + 1))
    printf '  TIMED OUT after %ss: %s, harness line %s (%s)\n' "$bound" "$(case_at "${BASH_LINENO[0]}")${FIXNAME:+ ($FIXNAME)}" "${BASH_LINENO[0]}" "$(basename "$sh")"
  fi
  return "$rc"
}
# SHOPT is unquoted on purpose: empty, it must vanish. The NWP-20261125-13 cases set it to --posix under bash.

logtext() { cat "$CD/log" 2>/dev/null; }
scrubbed() { sed -E "$LOG_SCRUB_SED" "$CD/log" 2>/dev/null; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

# mounts <line>...: write the fixture (printf '%s\n' keeps \040 literal).
mounts() { printf '%s\n' "$@" > "$CD/mounts"; }

# bigpad: append three non-media lines of about 48000 bytes each, each with its own device field, so the table is
# over MAX_ARG_STRLEN (131072). A fixture under 140000 bytes proves nothing, so the suite stops there (exit 2).
bigpad() {
  local k pad sz
  pad=$(awk 'BEGIN { s = "x"; while (length(s) < 48000) s = s s; print substr(s, 1, 48000) }')
  for k in 1 2 3; do
    printf 'pad%s /mnt/pad%s tmpfs rw,%s 0 0\n' "$k" "$k" "$pad" >> "$CD/mounts"
  done
  sz=$(wc -c < "$CD/mounts")
  [ "$sz" -gt 140000 ] || { echo "FIXTURE FAILED: the padded table is $sz bytes, not over 140000" >&2; exit 2; }
}

# c4 <label> <shell>: the marker, the list and the pending files (NWP-20261119-05) are gone after the run.
c4() {
  local f left=""
  for f in mediad.sweep mediad.sweep.list mediad.sweep.pending mediad.sweep.pending.why mediad.sweep.mounted \
           mediad.sweep.still; do
    [ ! -e "$CD/state/$f" ] || left="$left $f"
  done
  if [ -z "$left" ]; then ok "C4 $1: marker, list and pending files removed ($2)"
  else no "C4 $1: survived:$left ($2)"; fi
}

# c4x <label> <shell> <kept>: c4, except that the planted <kept> may stay (`rm -f` cannot remove a directory). The
# kept plant must still have its search bit: a case that forgot case_chmod fails here, on a root runner too.
c4x() {
  local f left=""
  for f in mediad.sweep mediad.sweep.list mediad.sweep.pending mediad.sweep.pending.why mediad.sweep.mounted \
           mediad.sweep.still; do
    [ "$f" = "$3" ] && continue
    [ ! -e "$CD/state/$f" ] || left="$left $f"
  done
  if [ -z "$left" ]; then ok "C4 $1: marker, list and pending files removed ($2)"
  else no "C4 $1: survived:$left ($2)"; fi
  if [ -e "$CD/state/$3" ] && [ ! -x "$CD/state/$3" ]; then no "C4 $1: planted $3 lost its search bit ($2)"; fi
}

# phaseline: the log's "sweep phases:" lines (NWP-20261210-29), newline-joined; dates: every `date` call of the case.
phaseline() { grep -F '[mediad] sweep phases:' "$CD/log" 2>/dev/null; }
dates() { local n=; read -r n < "$CD/dateall" 2>/dev/null; printf '%s' "${n:-0}"; }

# readcount: how many times this case's counting cat (case_cat) ran.
readcount() { local n=; read -r n < "$CD/catcnt" 2>/dev/null; printf '%s' "${n:-0}"; }

# q3 <case> <label>: after a failed umount the whole log holds no unquoted /data/ (quoted tokens stripped first).
q3() {
  local rest
  rest=$(sed -E 's/"([^"\\]|\\.)*"//g' "$CD/log" 2>/dev/null)
  case "$rest" in
    */data/*) no "$1 an unquoted /data/ is in mediad.log ($2)" ;;
    *) ok "$1 no unquoted /data/ in mediad.log ($2)" ;;
  esac
}

# stage_script <shell> <R>: the whole script with every absolute path rewritten into R, and the print shim on line 2
# for a shell without a print builtin, as test-mediad-serve.sh's stage does; mksh keeps its own print.
stage_script() {
  local sh="$1" R="$2" shim=""
  mkdir -p "$R/run" "$R/stub" "$R/proc" "$R/data/nowhere/state" "$R/system/etc/nowhere"
  case "$("$sh" -c 'command -v print' 2>/dev/null)" in print) ;; *) shim="eval '$PRINT_SHIM'" ;; esac
  sed -e 's@/system/etc/nowhere/nowhere.conf@__R__/system/etc/nowhere/nowhere.conf@g' \
      -e 's@/system/bin/nowhere_agent@__R__/stub/nowhere_agent@g' \
      -e 's@/proc/mounts@__R__/proc/mounts@g' \
      -e 's@/data/@__R__/data/@g' \
      -e "s@__R__@$R@g" "$SUT" \
    | SHIM="$shim" awk 'NR==1 && ENVIRON["SHIM"] != "" {print; print ENVIRON["SHIM"]; next} {print}' > "$R/run/mediad.sh"
  printf '#!/bin/sh\n: > "%s/canary.agent"\n' "$R" > "$R/stub/nowhere_agent"
  chmod +x "$R/stub/nowhere_agent"
  printf ': > "%s/canary.conf"\n' "$R" > "$R/system/etc/nowhere/nowhere.conf"
  cp "$R/system/etc/nowhere/nowhere.conf" "$R/data/nowhere/nowhere.conf"
  printf '%s\n' 'm1 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' > "$R/proc/mounts"
  : > "$R/calls"; : > "$R/modes"
  : > "$R/data/nowhere/state/mediad.sweep"
  echo 1763500000000 > "$R/clock"
}

run_script() { # run_script <shell> <R>
  ( cd "$2" && env -i PATH="$W/stubbin:/usr/bin:/bin" FIXTURE="$2/proc/mounts" CALLS="$2/calls" FAILF=/dev/null \
      LISTF="$2/data/nowhere/state/mediad.sweep.list" MODEF="$2/modes" \
      PENDF="$2/data/nowhere/state/mediad.sweep.pending" PMODEF="$2/pmodes" DATECNT="$2/datecnt" \
      CLOCKF="$2/clock" DATEALL="$2/dateall" timeout 60 "$1" "$2/run/mediad.sh" ) >/dev/null 2>&1
}

# case_timeout: put a `timeout` on PATH for this case only, which appends its bound to $CD/bounds and runs the real
# timeout (NWP-20261216-06). run_block's `env PATH=... timeout` finds it first.
REAL_TIMEOUT=$(command -v timeout) || { echo "no timeout command found" >&2; exit 2; }
case_timeout() {
  CASEBIN="$CD/bin"; mkdir -p "$CASEBIN"; : > "$CD/bounds"
  printf '#!/bin/sh\nprintf "%%s\\n" "$1" >> "%s/bounds"\nexec "%s" "$@"\n' "$CD" "$REAL_TIMEOUT" > "$CASEBIN/timeout"
  chmod +x "$CASEBIN/timeout"
}

# timeout_probe <shell> (NWP-20261216-06): run_block's bound and its TIMED OUT line. Each run_block runs in a command
# substitution, so a TIMED OUT line is captured and its FAILS increment stays in that subshell.
timeout_probe() {
  local sh="$1" label out rc lines bounds s g want b
  label=$(basename "$sh")

  # T1: a block that sleeps past a 0.3 s bound is killed: status 124 and one TIMED OUT line for T1 and this shell.
  new_case
  out=$(run_block "$sh" 'sleep 5' 0.3); rc=$?
  if [ "$rc" = 124 ]; then ok "T1 a block past its bound returns 124 ($label)"
  else no "T1 a block past its bound returned $rc, not 124 ($label)"; fi
  lines=$(printf '%s\n' "$out" | grep -cxE "  TIMED OUT after 0\.3s: T1, harness line [0-9]+ \($label\)")
  if [ "$lines" = 1 ]; then ok "T1 the TIMED OUT line names the bound, the case and the shell ($label)"
  else no "T1 the TIMED OUT line is missing or wrong: '$out' ($label)"; fi

  # T2: a block that fails by itself inside its bound keeps its own status and prints no TIMED OUT line.
  new_case
  out=$(run_block "$sh" 'exit 3' 30); rc=$?
  if [ "$rc" = 3 ] && [ -z "$out" ]; then ok "T2 a block's own nonzero status is kept, no TIMED OUT line ($label)"
  else no "T2 a block's exit 3 came back as $rc with '$out' ($label)"; fi

  # T3: with no bound, a block runs under 60 s (every case but W7).
  new_case; case_timeout
  out=$(run_block "$sh" ':'); rc=$?
  read -r bounds < "$CD/bounds"
  if [ "$rc" = 0 ] && [ "${bounds:-}" = 60 ]; then ok "T3 the default bound is 60 s ($label)"
  else no "T3 the default bound is '${bounds:-}', rc $rc, not 60 s ($label)"; fi

  # T4: W7's bound is 60 + ceil((stuck + 3 x gone) / 2) s for each of its five fixtures, mixed sets it, run_block
  # passes it to timeout, and each of W7's five run_block calls passes FIXBOUND.
  for want in '40 120 260' '10 5 73' '10 50 140' '20 5 78' '30 5 83'; do
    set -- $want; s=$1; g=$2; b=$3
    mixed "$s" "$g"; case_timeout
    out=$(run_block "$sh" ':' "$FIXBOUND"); rc=$?
    read -r bounds < "$CD/bounds"
    if [ "$FIXBOUND" = "$b" ] && [ "$(w7_bound "$s" "$g")" = "$b" ] && [ "${bounds:-}" = "$b" ]; then
      ok "T4 mixed $s $g runs under a ${b}s bound ($label)"
    else no "T4 mixed $s $g: FIXBOUND '$FIXBOUND', timeout got '${bounds:-}', not ${b}s ($label)"; fi
  done
  lines=$(awk '/^    mixed [0-9]+ [0-9]+/ { m = 1 } m && /run_block / { if (/run_block "\$sh" "\$SWEEPBLK" "\$FIXBOUND"/) n++; m = 0 }
    END { print n + 0 }' "$0")
  if [ "$lines" = 5 ]; then ok "T4 each of W7's five run_block calls passes FIXBOUND ($label)"
  else no "T4 $lines of W7's five run_block calls pass FIXBOUND ($label)"; fi
}

if [ "$PROBE" = yes ]; then
  for sh in $SHELLS; do timeout_probe "$sh"; done
  if [ "$FAILS" -gt 0 ]; then echo "FAILED: $FAILS check(s)"; exit 1; fi
  echo "PASS: run_block bound probe"; exit 0
fi

suite() {
  local sh label L R modes line bad want got rc S e n su
  echo "shells:$SHELLS"
  for sh in $SHELLS; do
    label=$(basename "$sh")
    timeout_probe "$sh"

    # C1: one mount listed at three paths -> one detach, two already gone.
    new_case
    mounts 'm1 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm1 /data_mirror/data_ce/null/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm1 /mnt/pass_through/0/emulated/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           '/dev/fuse /storage/emulated fuse rw 0 0'
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if has "$L" 'sweep done: 1 detached, 2 already gone, 0 FAILED, 0 unverified'; then ok "C1 one mount at three paths: 1 detached, 2 already gone ($label)"
    else no "C1 summary is not '1 detached, 2 already gone, 0 FAILED, 0 unverified': $L ($label)"; fi
    if has "$L" 'SWEEP-FAILED'; then no "C1 a sibling path was called SWEEP-FAILED ($label)"; else ok "C1 no SWEEP-FAILED ($label)"; fi
    if [ "$(grep -c . "$CD/calls")" = 3 ]; then ok "C1 all three paths were tried ($label)"; else no "C1 umount call count is not 3 ($label)"; fi
    modes=$(cat "$CD/modes"); bad=""
    while read -r line; do [ "$line" = 600 ] || bad=x; done < "$CD/modes"
    if [ -n "$modes" ] && [ -z "$bad" ]; then ok "C4 the list file was 0600 while it existed ($label)"
    else no "C4 the list file mode was not 0600: '$modes' ($label)"; fi
    modes=$(cat "$CD/pmodes"); bad=""
    while read -r line; do [ "$line" = 600 ] || bad=x; done < "$CD/pmodes"
    if [ -n "$modes" ] && [ -z "$bad" ]; then ok "C4 the pending file was 0600 while it existed ($label)"
    else no "C4 the pending file mode was not 0600: '$modes' ($label)"; fi
    c4 C1 "$label"

    # C2: a umount that fails while its line stays -> SWEEP-FAILED once, 1 FAILED.
    new_case
    mounts 'm1 /data/user/10/com.y/files/Movies fuse.nowheremedia rw 0 0'
    printf '%s\n' '/data/user/10/com.y/files/Movies' > "$CD/fail"
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    want='[mediad] SWEEP-FAILED (still mounted): "/data/user/10/com.y/files/Movies" (Invalid argument)'
    got=$(grep -cxF "$want" "$CD/log")
    if [ "$got" = 1 ]; then ok "C2 SWEEP-FAILED named once ($label)"; else no "C2 SWEEP-FAILED lines: $got: $(printf %s "$L" | tr '\n' ' ') ($label)"; fi
    if has "$L" 'sweep done: 0 detached, 0 already gone, 1 FAILED, 0 unverified'; then ok "C2 summary 1 FAILED ($label)"
    else no "C2 summary is not '0 detached, 0 already gone, 1 FAILED, 0 unverified': $L ($label)"; fi
    c4 C2 "$label"

    # C3: a WhatsApp folder (\040) -> umount gets the decoded path, never the escaped one.
    new_case
    mounts 'm1 /data/media/10/Android/media/com.whatsapp/WhatsApp/Media/WhatsApp\040Images fuse.nowheremedia rw 0 0' \
           'm2 /data/user/10/com.nowhere.chooser/files/.nowhere-media-ext/.under/WhatsApp\040Images ext4 rw 0 0'
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if grep -qxF '/data/media/10/Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Images' "$CD/calls" \
       && grep -qxF '/data/user/10/com.nowhere.chooser/files/.nowhere-media-ext/.under/WhatsApp Images' "$CD/calls"; then
      ok "C3 umount got the decoded WhatsApp Images paths ($label)"
    else no "C3 the decoded paths were not unmounted: $(cat "$CD/calls") ($label)"; fi
    if grep -qF '\040' "$CD/calls"; then no "C3 umount was handed the escaped path ($label)"; else ok "C3 never the escaped path ($label)"; fi
    if has "$L" 'sweep done: 2 detached, 0 already gone, 0 FAILED, 0 unverified'; then ok "C3 summary 2 detached ($label)"
    else no "C3 summary is not '2 detached, 0 already gone, 0 FAILED, 0 unverified': $L ($label)"; fi
    c4 C3 "$label"

    # B1 (NWP-20261115-05): three media mounts in a table over 128 KiB, under the device's printf limit -> all three
    # detached. The list read used to pass the table to grep as one printf argument: E2BIG, an empty list, 0 detached.
    new_case
    mounts 'm1 /data/user/10/com.x/files/A fuse.nowheremedia rw 0 0' \
           'm2 /data/user/10/com.x/files/B fuse.nowheremedia rw 0 0' \
           'm3 /data/user/10/com.x/files/C fuse.nowheremedia rw 0 0'
    bigpad
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if [ "$(grep -c . "$CD/calls")" = 3 ]; then ok "B1 three umount calls ($label)"; else no "B1 umount call count is not 3 ($label)"; fi
    if has "$L" 'sweep done: 3 detached, 0 already gone, 0 FAILED, 0 unverified'; then ok "B1 summary 3 detached ($label)"
    else no "B1 summary is not '3 detached, 0 already gone, 0 FAILED, 0 unverified' ($label)"; fi
    n=$(grep -c ' fuse.nowheremedia ' "$CD/mounts")
    if [ "$n" = 0 ]; then ok "B1 no media line left in the table ($label)"; else no "B1 $n media line(s) left in the table ($label)"; fi
    c4 B1 "$label"

    # B2: a still-mounted overlay in a table over 128 KiB -> SWEEP-FAILED names it once. The re-read used to read
    # E2BIG as "not listed" and count the stuck mount as already gone.
    new_case
    mounts 'm1 /data/user/10/com.x/files/A fuse.nowheremedia rw 0 0'
    bigpad
    printf '%s\n' '/data/user/10/com.x/files/A' > "$CD/fail"
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    want='[mediad] SWEEP-FAILED (still mounted): "/data/user/10/com.x/files/A" (Invalid argument)'
    if [ "$(grep -cxF "$want" "$CD/log")" = 1 ] && [ "$(grep -c 'SWEEP-FAILED' "$CD/log")" = 1 ]; then ok "B2 SWEEP-FAILED names the quoted path once ($label)"
    else no "B2 not exactly one SWEEP-FAILED line naming the quoted path ($label)"; fi
    if has "$L" 'sweep done: 0 detached, 0 already gone, 1 FAILED, 0 unverified'; then ok "B2 summary 1 FAILED ($label)"
    else no "B2 summary is not '0 detached, 0 already gone, 1 FAILED, 0 unverified' ($label)"; fi
    c4 B2 "$label"

    # B3: C1's one mount at three paths, in a table over 128 KiB -> 1 detached, 2 already gone. This fails on the old
    # code too (its list read got nothing: 0 detached); it pins the sibling rule under a big table, not a control.
    new_case
    mounts 'm1 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm1 /data_mirror/data_ce/null/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm1 /mnt/pass_through/0/emulated/10/com.x/files/DCIM fuse.nowheremedia rw 0 0'
    bigpad
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if has "$L" 'sweep done: 1 detached, 2 already gone, 0 FAILED, 0 unverified'; then ok "B3 summary 1 detached, 2 already gone ($label)"
    else no "B3 summary is not '1 detached, 2 already gone, 0 FAILED, 0 unverified' ($label)"; fi
    if has "$L" 'SWEEP-FAILED'; then no "B3 a sibling path was called SWEEP-FAILED ($label)"; else ok "B3 no SWEEP-FAILED ($label)"; fi
    c4 B3 "$label"

    # W1 (NWP-20261119-05, h49 #3): 60 folders, each one layer at three paths (one device field) plus its own .under
    # bind (a second device). The sweep reads the table exactly twice: once at the top, once after the loop. The old
    # loop re-read it for each of the 120 sibling failures (121 reads).
    new_case; case_cat 100000
    for n in $(seq 1 60); do
      printf 'm%s /data/user/10/com.x/files/F%s fuse.nowheremedia rw 0 0\n' "$n" "$n"
      printf 'm%s /data_mirror/data_ce/null/10/com.x/files/F%s fuse.nowheremedia rw 0 0\n' "$n" "$n"
      printf 'm%s /mnt/pass_through/0/emulated/10/com.x/files/F%s fuse.nowheremedia rw 0 0\n' "$n" "$n"
      printf 'b%s /data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/F%s ext4 rw 0 0\n' "$n" "$n"
    done > "$CD/mounts"
    printf '%s\n' '/dev/fuse /storage/emulated fuse rw 0 0' >> "$CD/mounts"
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    got=$(readcount)
    if [ "$got" = 2 ]; then ok "W1 60 folders: the table was read twice ($label)"
    else no "W1 60 folders: the table was read $got times, not 2 ($label)"; fi
    if [ "$(grep -cxF '[mediad] sweep done: 120 detached, 120 already gone, 0 FAILED, 0 unverified in 7s DATE' "$CD/log")" = 1 ]; then
      ok "W1 summary 120 detached, 120 already gone, in 7s ($label)"
    else no "W1 summary is not '120 detached, 120 already gone, 0 FAILED, 0 unverified in 7s DATE' ($label)"; fi
    if has "$L" 'SWEEP-FAILED'; then no "W1 a sibling path was called SWEEP-FAILED ($label)"; else ok "W1 no SWEEP-FAILED ($label)"; fi
    if [ "$(grep -c . "$CD/calls")" = 240 ]; then ok "W1 every one of the 240 entries was tried once ($label)"
    else no "W1 umount call count is not 240 ($label)"; fi
    c4 W1 "$label"

    # W2: every .under bind is listed BEFORE its layer in the table; the sweep still detaches every layer first.
    new_case
    for n in 1 2 3; do
      printf 'b%s /data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/F%s ext4 rw 0 0\n' "$n" "$n"
      printf 'm%s /data/user/10/com.x/files/F%s fuse.nowheremedia rw 0 0\n' "$n" "$n"
      printf 'm%s /data_mirror/data_ce/null/10/com.x/files/F%s fuse.nowheremedia rw 0 0\n' "$n" "$n"
      printf 'm%s /mnt/pass_through/0/emulated/10/com.x/files/F%s fuse.nowheremedia rw 0 0\n' "$n" "$n"
    done > "$CD/mounts"
    printf '%s\n' '/dev/fuse /storage/emulated fuse rw 0 0' >> "$CD/mounts"
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    e=$(grep -vn '/\.under/' "$CD/calls" | sed -n '$s/:.*//p')
    n=$(grep -n '/\.under/' "$CD/calls" | sed -n '1s/:.*//p')
    if [ -n "$e" ] && [ -n "$n" ] && [ "$e" -lt "$n" ]; then ok "W2 every layer path was tried before the first .under bind ($label)"
    else no "W2 a .under bind was tried before a layer path (last layer call ${e:-none}, first bind call ${n:-none}) ($label)"; fi
    if has "$L" 'sweep done: 6 detached, 6 already gone, 0 FAILED, 0 unverified'; then ok "W2 summary 6 detached, 6 already gone ($label)"
    else no "W2 summary is not '6 detached, 6 already gone, 0 FAILED, 0 unverified': $L ($label)"; fi
    c4 W2 "$label"

    # W3: a failed umount that stays mounted, beside one layer at three paths: SWEEP-FAILED once, its siblings gone,
    # and still ONE re-read.
    new_case; case_cat 100000
    mounts 'm1 /data/user/10/com.y/files/Movies fuse.nowheremedia rw 0 0' \
           'm2 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm2 /data_mirror/data_ce/null/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm2 /mnt/pass_through/0/emulated/10/com.x/files/DCIM fuse.nowheremedia rw 0 0'
    printf '%s\n' '/data/user/10/com.y/files/Movies' > "$CD/fail"
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    want='[mediad] SWEEP-FAILED (still mounted): "/data/user/10/com.y/files/Movies" (Invalid argument)'
    if [ "$(grep -cxF "$want" "$CD/log")" = 1 ] && [ "$(grep -c 'SWEEP-FAILED' "$CD/log")" = 1 ]; then ok "W3 the stuck mount is SWEEP-FAILED once ($label)"
    else no "W3 not exactly one SWEEP-FAILED line naming the stuck mount ($label)"; fi
    if has "$L" 'sweep done: 1 detached, 2 already gone, 1 FAILED, 0 unverified'; then ok "W3 summary 1 detached, 2 already gone, 1 FAILED ($label)"
    else no "W3 summary is not '1 detached, 2 already gone, 1 FAILED, 0 unverified' ($label)"; fi
    got=$(readcount)
    if [ "$got" = 2 ]; then ok "W3 the table was read twice ($label)"; else no "W3 the table was read $got times, not 2 ($label)"; fi
    c4 W3 "$label"

    # W4/W4b: the final re-read is unreadable (a directory) or empty: every pending entry is unverified, never gone.
    for e in dir empty; do
      new_case
      mounts 'm2 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
             'm2 /data_mirror/data_ce/null/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
             'm2 /mnt/pass_through/0/emulated/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
             'm1 /data/user/10/com.y/files/Movies fuse.nowheremedia rw 0 0'
      printf '%s\n' '/data/user/10/com.y/files/Movies' > "$CD/fail"; AFTERFAIL="$e"
      run_block "$sh" "$SWEEPBLK"; L=$(logtext)
      n=W4; [ "$e" = dir ] || n=W4b
      if has "$L" 'sweep done: 1 detached, 0 already gone, 0 FAILED, 3 unverified'; then ok "$n final re-read $e: 3 unverified ($label)"
      else no "$n summary is not '1 detached, 0 already gone, 0 FAILED, 3 unverified' ($label)"; fi
      if has "$L" 'SWEEP-FAILED'; then no "$n a path was named SWEEP-FAILED ($label)"; else ok "$n no SWEEP-FAILED ($label)"; fi
      c4 "$n" "$label"
    done

    # W5: no umount fails: the table is read once, and the summary carries the time.
    new_case; case_cat 100000
    mounts 'm1 /data/user/10/com.x/files/A fuse.nowheremedia rw 0 0' \
           'm2 /data/user/10/com.x/files/B fuse.nowheremedia rw 0 0' \
           'b1 /data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/A ext4 rw 0 0'
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    got=$(readcount)
    if [ "$got" = 1 ]; then ok "W5 no failure: the table was read once ($label)"; else no "W5 the table was read $got times, not 1 ($label)"; fi
    if [ "$(grep -cxF '[mediad] sweep done: 3 detached, 0 already gone, 0 FAILED, 0 unverified in 7s DATE' "$CD/log")" = 1 ]; then
      ok "W5 summary 3 detached in 7s ($label)"
    else no "W5 summary is not '3 detached, 0 already gone, 0 FAILED, 0 unverified in 7s DATE' ($label)"; fi
    c4 W5 "$label"

    # W7 (RF-001): the REPORTING is linear too. Many layers fail and stay mounted while others detach and leave
    # their sibling entries pending. The first cut walked every pending entry and searched the whole still-mounted
    # list for it: P x S work. Now the work after the loop must not grow with the already-gone entries at all, and
    # must grow by the same amount for each further still-mounted mount (traced commands, tracework).
    mixed 40 120
    run_block "$sh" "$SWEEPBLK" "$FIXBOUND"; L=$(logtext)
    if has "$L" 'sweep done: 120 detached, 240 already gone, 40 FAILED, 0 unverified'; then
      ok "W7 40 stuck, 120 detached: 240 already gone, 40 FAILED ($label)"
    else no "W7 summary is not '120 detached, 240 already gone, 40 FAILED, 0 unverified' ($label)"; fi
    got=0
    for n in $(seq 1 40); do
      want="[mediad] SWEEP-FAILED (still mounted): \"/data/user/10/com.y/files/S$n\" (Invalid argument)"
      [ "$(grep -cxF "$want" "$CD/log")" = 1 ] && got=$((got + 1))
    done
    if [ "$got" = 40 ] && [ "$(grep -c 'SWEEP-FAILED' "$CD/log")" = 40 ]; then ok "W7 each stuck mount is SWEEP-FAILED once, quoted ($label)"
    else no "W7 not exactly one quoted SWEEP-FAILED line for each of the 40 stuck mounts ($label)"; fi
    c4 W7 "$label"
    mixed 10 5; run_block "$sh" "$SWEEPBLK" "$FIXBOUND"; S=$(tracework)
    mixed 10 50; run_block "$sh" "$SWEEPBLK" "$FIXBOUND"; e=$(tracework)
    if [ "$S" -gt 0 ] && [ "$S" = "$e" ]; then ok "W7 the reporting work does not grow with 90 more already-gone entries ($label)"
    else no "W7 the reporting work grew with the already-gone entries: $S then $e traced commands ($label)"; fi
    mixed 20 5; run_block "$sh" "$SWEEPBLK" "$FIXBOUND"; n=$(tracework)
    mixed 30 5; run_block "$sh" "$SWEEPBLK" "$FIXBOUND"; got=$(tracework)
    if [ "$n" -gt "$S" ] && [ $((n - S)) = $((got - n)) ]; then ok "W7 each further still-mounted mount adds the same reporting work ($label)"
    else no "W7 the reporting work is not linear in the still-mounted count: $S, $n, $got traced commands ($label)"; fi

    # W6: the final re-read is readable and non-empty but has no second field: nothing proven, 1 unverified.
    new_case
    mounts 'm1 /data/user/10/com.y/files/Movies fuse.nowheremedia rw 0 0'
    printf '%s\n' '/data/user/10/com.y/files/Movies' > "$CD/fail"; AFTERFAIL=nofield
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if has "$L" 'sweep done: 0 detached, 0 already gone, 0 FAILED, 1 unverified'; then ok "W6 no field 2: 1 unverified ($label)"
    else no "W6 summary is not '0 detached, 0 already gone, 0 FAILED, 1 unverified' ($label)"; fi
    c4 W6 "$label"

    # C7: a completely EMPTY table is UNREADABLE (roamd's rule: no Linux system has an empty mounts table).
    # It used to be "all zero" -- NWP-20261026-24 changed that expectation deliberately.
    new_case
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if has "$L" 'SWEEP-UNREADABLE' && ! has "$L" 'sweep done:'; then ok "C7 empty table: SWEEP-UNREADABLE, no summary ($label)"
    else no "C7 an empty table was not called unreadable: $L ($label)"; fi
    c4 C7 "$label"

    # C7b: a table with only non-media lines is READABLE: all zero.
    new_case
    mounts '/dev/fuse /storage/emulated fuse rw 0 0' 'tmpfs /dev tmpfs rw 0 0'
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if has "$L" 'sweep done: 0 detached, 0 already gone, 0 FAILED, 0 unverified' && ! has "$L" 'SWEEP-UNREADABLE'; then ok "C7b non-media table: all zero ($label)"
    else no "C7b summary is not all zero: $L ($label)"; fi
    c4 C7b "$label"

    # CA: the table cannot be read and prints nothing (the fixture is a directory).
    new_case
    mounts 'm1 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0'; unreadable
    run_block "$sh" "$SWEEPBLK"; rc=$?; L=$(logtext)
    if has "$L" 'SWEEP-UNREADABLE' && ! has "$L" 'sweep done:'; then ok "CA unreadable table: SWEEP-UNREADABLE, no summary ($label)"
    else no "CA the log is wrong: $L ($label)"; fi
    if [ ! -s "$CD/calls" ]; then ok "CA no umount was called ($label)"; else no "CA umount was called: $(cat "$CD/calls") ($label)"; fi
    if [ "$rc" = 0 ]; then ok "CA exit 0 ($label)"; else no "CA the exit was $rc ($label)"; fi
    c4 CA "$label"

    # CA2: a read that failed AFTER printing a media line is just as unreadable.
    new_case
    mounts 'm1 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0'; case_cat 1
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if has "$L" 'SWEEP-UNREADABLE' && ! has "$L" 'sweep done:'; then ok "CA2 failed read with output: SWEEP-UNREADABLE ($label)"
    else no "CA2 the log is wrong: $L ($label)"; fi
    if [ ! -s "$CD/calls" ]; then ok "CA2 no umount was called ($label)"; else no "CA2 umount was called: $(cat "$CD/calls") ($label)"; fi
    c4 CA2 "$label"

    # CC: a failed umount whose re-read fails without output (the fixture became a directory): unverified.
    new_case
    mounts 'm1 /data/user/10/com.y/files/Movies fuse.nowheremedia rw 0 0'
    printf '%s\n' '/data/user/10/com.y/files/Movies' > "$CD/fail"; AFTERFAIL=dir
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if has "$L" 'sweep done: 0 detached, 0 already gone, 0 FAILED, 1 unverified'; then ok "CC failed re-read, no output: 1 unverified ($label)"
    else no "CC summary is not '1 unverified': $L ($label)"; fi
    if has "$L" 'SWEEP-FAILED'; then no "CC a path was named SWEEP-FAILED ($label)"; else ok "CC no path logged ($label)"; fi
    c4 CC "$label"

    # CC2: a failed umount whose re-read exits 1 but prints a table WITHOUT the mount: unverified, not gone.
    new_case
    mounts 'm1 /data/user/10/com.y/files/Movies fuse.nowheremedia rw 0 0'
    printf '%s\n' '/data/user/10/com.y/files/Movies' > "$CD/fail"
    printf '%s\n' '/dev/fuse /storage/emulated fuse rw 0 0' > "$CD/after"; case_cat 2 "$CD/after"
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if has "$L" 'sweep done: 0 detached, 0 already gone, 0 FAILED, 1 unverified'; then ok "CC2 failed re-read with output: 1 unverified ($label)"
    else no "CC2 summary is not '1 unverified': $L ($label)"; fi
    c4 CC2 "$label"

    # CC3: a failed umount whose re-read EXITS 0 BUT PRINTS NOTHING (the fixture was emptied): unverified.
    # (CC's directory fails the read's status AND prints nothing, so it cannot tell the empty check from the
    # status check; this case and CC2 each isolate one.)
    new_case
    mounts 'm1 /data/user/10/com.y/files/Movies fuse.nowheremedia rw 0 0'
    printf '%s\n' '/data/user/10/com.y/files/Movies' > "$CD/fail"; AFTERFAIL=empty
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if has "$L" 'sweep done: 0 detached, 0 already gone, 0 FAILED, 1 unverified'; then ok "CC3 empty re-read, good status: 1 unverified ($label)"
    else no "CC3 summary is not '1 unverified': $L ($label)"; fi
    c4 CC3 "$label"

    # U1-U5 (NWP-20261125-13): a sweep list the sweep cannot write. bash runs as --posix.
    # U1: the sweep list is a directory: SWEEP-UNWRITABLE, nothing detached, the marker and the other lists removed.
    new_case; [ "$label" = bash ] && SHOPT=--posix
    mounts 'm1 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0'
    plant_dir mediad.sweep.list; case_chmod
    run_block "$sh" "$SWEEPBLK"; rc=$?; L=$(logtext)
    if [ "$(grep -c 'SWEEP-UNWRITABLE: the sweep list could not be written -- nothing detached' "$CD/log" 2>/dev/null)" = 1 ]; then
      ok "U1 one SWEEP-UNWRITABLE line ($label)"
    else no "U1 not one SWEEP-UNWRITABLE line ($label)"; fi
    if has "$L" 'sweep done:'; then no "U1 an unwritable sweep list logged a summary ($label)"; else ok "U1 no summary ($label)"; fi
    if [ ! -s "$CD/calls" ]; then ok "U1 no umount was called ($label)"; else no "U1 umount was called ($label)"; fi
    if [ "$rc" = 0 ]; then ok "U1 exit 0 ($label)"; else no "U1 the exit was $rc ($label)"; fi
    c4x U1 "$label" mediad.sweep.list

    # U2: the queue exists but every write to it fails (a symlink to /dev/full). Two umounts fail, one detaches.
    new_case; [ "$label" = bash ] && SHOPT=--posix
    mounts 'm1 /data/user/10/com.x/files/A fuse.nowheremedia rw 0 0' \
           'm2 /data/user/10/com.y/files/B fuse.nowheremedia rw 0 0' \
           'm3 /data/user/10/com.y/files/C fuse.nowheremedia rw 0 0'
    printf '%s\n' '/data/user/10/com.y/files/B' '/data/user/10/com.y/files/C' > "$CD/fail"
    ln -s /dev/full "$CD/state/mediad.sweep.pending"; case_chmod
    run_block "$sh" "$SWEEPBLK"; L=$(logtext)
    if has "$L" 'sweep done: 1 detached, 0 already gone, 0 FAILED, 2 unverified'; then ok "U2 a queue that cannot be written: 2 unverified ($label)"
    else no "U2 summary is not '1 detached, 0 already gone, 0 FAILED, 2 unverified' ($label)"; fi
    if has "$L" 'SWEEP-FAILED'; then no "U2 a path was named SWEEP-FAILED ($label)"; else ok "U2 no SWEEP-FAILED ($label)"; fi
    if [ -c /dev/full ]; then ok "U2 /dev/full is still a character device ($label)"; else no "U2 /dev/full was changed ($label)"; fi
    c4 U2 "$label"

    # U3: the still-mounted list is a directory, and the one failed umount stays listed: unverified, never dropped.
    # U3b: the same, but the umount stub removes the directory at the failure, so the later grep writes the list.
    for e in U3 U3b; do
      new_case; [ "$label" = bash ] && SHOPT=--posix
      mounts 'm1 /data/user/10/com.y/files/Movies fuse.nowheremedia rw 0 0'
      printf '%s\n' '/data/user/10/com.y/files/Movies' > "$CD/fail"
      plant_dir mediad.sweep.still; case_chmod
      [ "$e" = U3b ] && AFTERFAIL=stillgone
      run_block "$sh" "$SWEEPBLK"; L=$(logtext)
      if has "$L" 'sweep done: 0 detached, 0 already gone, 0 FAILED, 1 unverified'; then ok "$e an unwritable still-mounted list: 1 unverified ($label)"
      else no "$e summary is not '0 detached, 0 already gone, 0 FAILED, 1 unverified' ($label)"; fi
      if has "$L" 'SWEEP-FAILED'; then no "$e a path was named SWEEP-FAILED ($label)"; else ok "$e no SWEEP-FAILED ($label)"; fi
      if [ "$e" = U3b ]; then
        if [ -e "$CD/stillgone.ok" ]; then ok "U3b the stub removed the still-mounted directory ($label)"
        else no "U3b the still-mounted directory survived the failing umount ($label)"; fi
        c4 U3b "$label"
      else
        c4x U3 "$label" mediad.sweep.still
      fi
    done

    # U4/U5: the queue or the re-read's mount set is a directory: every pending entry unverified (today's result).
    for e in 'U4 mediad.sweep.pending' 'U5 mediad.sweep.mounted'; do
      new_case; [ "$label" = bash ] && SHOPT=--posix
      mounts 'm1 /data/user/10/com.y/files/Movies fuse.nowheremedia rw 0 0'
      printf '%s\n' '/data/user/10/com.y/files/Movies' > "$CD/fail"
      plant_dir "${e#* }"; case_chmod
      run_block "$sh" "$SWEEPBLK"; L=$(logtext)
      if has "$L" 'sweep done: 0 detached, 0 already gone, 0 FAILED, 1 unverified'; then ok "${e% *} an unwritable ${e#* }: 1 unverified ($label)"
      else no "${e% *} summary is not '0 detached, 0 already gone, 0 FAILED, 1 unverified' ($label)"; fi
      if has "$L" 'SWEEP-FAILED'; then no "${e% *} a path was named SWEEP-FAILED ($label)"; else ok "${e% *} no SWEEP-FAILED ($label)"; fi
      c4x "${e% *}" "$label" "${e#* }"
    done

    # PH1 (NWP-20261210-29): C1's mount at three paths plus a second layer at three paths: six entries, two detached,
    # four queued. The clock moves 50 ms per table read (case_cat) and 200 ms per umount call, so the split is exact.
    new_case; case_cat 100000
    mounts 'm1 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm1 /data_mirror/data_ce/null/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm1 /mnt/pass_through/0/emulated/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm2 /data/user/10/com.x/files/Music fuse.nowheremedia rw 0 0' \
           'm2 /data_mirror/data_ce/null/10/com.x/files/Music fuse.nowheremedia rw 0 0' \
           'm2 /mnt/pass_through/0/emulated/10/com.x/files/Music fuse.nowheremedia rw 0 0' \
           '/dev/fuse /storage/emulated fuse rw 0 0'
    run_block "$sh" "$SWEEPBLK"
    n=$(grep -c . "$CD/calls")
    want="[mediad] sweep phases: list 50ms, detach $((200 * n))ms over 6 entries (2 detached, 4 queued), classify 50ms (NWP-20261210-29) DATE"
    if [ "$n" = 6 ] && [ "$(grep -cxF "$want" "$CD/log")" = 1 ] && [ "$(phaseline | grep -c .)" = 1 ]; then
      ok "PH1 list 50ms, detach 1200ms over 6 entries (2 detached, 4 queued), classify 50ms ($label)"
    else no "PH1 the phase line is not '${want#\[mediad\] }' ($n umount calls) ($label)"; fi
    got=$(awk -v s='[mediad] sweep done: 2 detached, 4 already gone, 0 FAILED, 0 unverified in 7s DATE' -v p="$want" \
          'prev == s && $0 == p {hit = 1} {prev = $0} END {print hit + 0}' "$CD/log")
    if [ "$got" = 1 ]; then ok "PH1 summary unchanged, and the phase line is the line right after it ($label)"
    else no "PH1 summary is not '2 detached, 4 already gone, 0 FAILED, 0 unverified in 7s DATE' with the phase line next ($label)"; fi
    # PH4: the line holds counts and ms only (no path, no fixture fragment), and the shipped scrub leaves it alone.
    L=$(phaseline)
    case "$L" in
      ''|*/*|*data*|*DCIM*|*Music*|*com.x*|*fuse*|*user*|*mirror*|*emulated*) no "PH4 the phase line holds a path or a fixture fragment: $L ($label)" ;;
      *) ok "PH4 the phase line holds no path and no fixture fragment ($label)" ;;
    esac
    S=$(printf '%s\n' "$L" | sed -E "$LOG_SCRUB_SED")
    if [ -n "$L" ] && [ "$S" = "$L" ]; then ok "PH4 LOG_SCRUB_SED leaves the phase line unchanged ($label)"
    else no "PH4 LOG_SCRUB_SED changed the phase line to: $S ($label)"; fi
    c4 PH1 "$label"

    # PH2: W5's fixture, no umount fails: nothing queued, no re-read, classify 0ms.
    new_case; case_cat 100000
    mounts 'm1 /data/user/10/com.x/files/A fuse.nowheremedia rw 0 0' \
           'm2 /data/user/10/com.x/files/B fuse.nowheremedia rw 0 0' \
           'b1 /data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/A ext4 rw 0 0'
    run_block "$sh" "$SWEEPBLK"
    want='[mediad] sweep phases: list 50ms, detach 600ms over 3 entries (3 detached, 0 queued), classify 0ms (NWP-20261210-29) DATE'
    if [ "$(grep -cxF "$want" "$CD/log")" = 1 ]; then ok "PH2 no failure: 0 queued, classify 0ms ($label)"
    else no "PH2 the phase line is not '${want#\[mediad\] }' ($label)"; fi

    # PH3: `date +%s%3N` prints nothing (no clock file): one unclocked line, no numbers, and the summary as before.
    new_case; case_cat 100000; rm -f "$CD/clock"
    mounts 'm1 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm1 /data_mirror/data_ce/null/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           '/dev/fuse /storage/emulated fuse rw 0 0'
    run_block "$sh" "$SWEEPBLK"
    if [ "$(phaseline)" = '[mediad] sweep phases: unclocked (NWP-20261210-29) DATE' ]; then ok "PH3 an unreadable clock: sweep phases: unclocked ($label)"
    else no "PH3 the phase line is not 'sweep phases: unclocked': $(phaseline) ($label)"; fi
    if grep -qxF '[mediad] sweep done: 1 detached, 1 already gone, 0 FAILED, 0 unverified in 7s DATE' "$CD/log"; then ok "PH3 summary unchanged ($label)"
    else no "PH3 summary is not '1 detached, 1 already gone, 0 FAILED, 0 unverified in 7s DATE' ($label)"; fi

    # PH5 (cost guard): W1's 60-folder table (240 entries). The sweep calls date exactly 7 times: _t0, _t1, the one
    # formatted date both lines share, and the four stamps. main called it 3 times; a stamp per entry adds 240.
    new_case
    for n in $(seq 1 60); do
      printf 'm%s /data/user/10/com.x/files/F%s fuse.nowheremedia rw 0 0\n' "$n" "$n"
      printf 'm%s /data_mirror/data_ce/null/10/com.x/files/F%s fuse.nowheremedia rw 0 0\n' "$n" "$n"
      printf 'm%s /mnt/pass_through/0/emulated/10/com.x/files/F%s fuse.nowheremedia rw 0 0\n' "$n" "$n"
      printf 'b%s /data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/F%s ext4 rw 0 0\n' "$n" "$n"
    done > "$CD/mounts"
    run_block "$sh" "$SWEEPBLK"; got=$(dates)
    if [ "$got" = 7 ]; then ok "PH5 60 folders: exactly 7 date calls, 4 more than main's 3 ($label)"
    else no "PH5 60 folders: $got date calls, not 7 ($label)"; fi
    if [ "$(phaseline | grep -c 'over 240 entries (120 detached, 120 queued)')" = 1 ]; then ok "PH5 the phase line counts 240 entries ($label)"
    else no "PH5 the phase line does not count 240 entries: $(phaseline) ($label)"; fi

    # PH6: W4's fixture (the final re-read is a directory): classification adds the 3 queued entries to unverified
    # AFTER the loop; the entry count is taken before that, so it stays 4.
    new_case
    mounts 'm2 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm2 /data_mirror/data_ce/null/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm2 /mnt/pass_through/0/emulated/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm1 /data/user/10/com.y/files/Movies fuse.nowheremedia rw 0 0'
    printf '%s\n' '/data/user/10/com.y/files/Movies' > "$CD/fail"; AFTERFAIL=dir
    run_block "$sh" "$SWEEPBLK"
    want='[mediad] sweep phases: list 0ms, detach 800ms over 4 entries (1 detached, 3 queued), classify 0ms (NWP-20261210-29) DATE'
    if [ "$(grep -cxF "$want" "$CD/log")" = 1 ] && grep -qF '3 unverified in 7s' "$CD/log"; then
      ok "PH6 the entry count is taken before classification: 4 entries, 3 unverified after ($label)"
    else no "PH6 the phase line is not '${want#\[mediad\] }' ($label)"; fi

    # C6: the start path detaches ONLY user 10's leftovers.
    new_case
    mounts 'm1 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm2 /data/media/10/Android/media/com.whatsapp/WhatsApp/Media/WhatsApp\040Images fuse.nowheremedia rw 0 0' \
           'm3 /data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/DCIM ext4 rw 0 0' \
           'm4 /data/user/10==deleted==/com.nowhere.chooser/files/.nowhere-media/.under/DCIM ext4 rw 0 0' \
           'm5 /data/user/11/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm6 /data/user/11/com.nowhere.chooser/files/.nowhere-media/.under/DCIM ext4 rw 0 0' \
           'm7 /data/user/110/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
           'm8 /data/user/110/com.nowhere.chooser/files/.nowhere-media/.under/DCIM ext4 rw 0 0' \
           '/dev/fuse /storage/emulated fuse rw 0 0'
    run_block "$sh" "$STALEBLK"; L=$(logtext)
    want=$(printf '%s\n' '/data/media/10/Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Images' \
             '/data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/DCIM' \
             '/data/user/10/com.x/files/DCIM' \
             '/data/user/10==deleted==/com.nowhere.chooser/files/.nowhere-media/.under/DCIM' | sort)
    got=$(sort "$CD/calls")
    if [ "$got" = "$want" ]; then ok "C6 exactly user 10's four mounts were detached ($label)"
    else no "C6 detached set differs: $got ($label)"; fi
    if [ "$(grep -c '^m[5678] ' "$CD/mounts")" = 4 ] && grep -q '^/dev/fuse ' "$CD/mounts"; then ok "C6 user 11, user 110 and /storage/emulated left mounted ($label)"
    else no "C6 another user's mount was detached ($label)"; fi
    if [ "$(grep -c 'stale overlay detached' "$CD/log")" = 2 ] && [ "$(grep -c 'stale bind detached' "$CD/log")" = 2 ] \
       && ! has "$L" 'DETACH-FAILED'; then ok "C6 two overlays and two binds logged ($label)"
    else no "C6 the stale log is wrong: $L ($label)"; fi
    if [ "$(grep -c 'stale overlay detached: "/data/' "$CD/log")" = 2 ] && [ "$(grep -c 'stale bind detached: "/data/' "$CD/log")" = 2 ]; then
      ok "C6 each stale line holds a quoted path ($label)"
    else no "C6 a stale line holds a bare path ($label)"; fi
    if has "$L" 'STALE-SWEEP-UNREADABLE'; then no "C6 STALE-SWEEP-UNREADABLE on a readable table ($label)"
    else ok "C6 no STALE-SWEEP-UNREADABLE on a readable table ($label)"; fi

    # SU1/SU2 (NWP-20261122-18): a stale-sweep read that failed or printed nothing logs STALE-SWEEP-UNREADABLE once,
    # detaches nothing, logs no stale line and runs to its end (a marker after the block). Each table holds a user-10
    # overlay and a user-10 .under bind, so a sweep that read it would detach both.
    for su in 'SU1 dir' 'SU1 status' 'SU2 empty'; do
      new_case
      case "$su" in
        'SU1 dir') mounts 'm1 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
                          'm2 /data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/DCIM ext4 rw 0 0'
                   unreadable ;;
        'SU1 status') mounts 'm1 /data/user/10/com.x/files/DCIM fuse.nowheremedia rw 0 0' \
                             'm2 /data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/DCIM ext4 rw 0 0'
                      case_cat 1 ;;
        'SU2 empty') ;;
      esac
      run_block "$sh" "$STALEBLK
: > \"\$ROOT/reached\""
      if [ "$(grep -c 'STALE-SWEEP-UNREADABLE' "$CD/log" 2>/dev/null)" = 1 ]; then ok "$su: one STALE-SWEEP-UNREADABLE line ($label)"
      else no "$su: not one STALE-SWEEP-UNREADABLE line ($label)"; fi
      if [ -s "$CD/calls" ]; then no "$su: umount was called ($label)"; else ok "$su: no umount call ($label)"; fi
      if grep -q -e 'stale overlay detached' -e 'stale bind detached' "$CD/log" 2>/dev/null; then no "$su: a stale line was logged ($label)"
      else ok "$su: no stale line logged ($label)"; fi
      if [ -e "$CD/reached" ]; then ok "$su: the block ran to its end ($label)"; else no "$su: the block did not run to its end ($label)"; fi
    done

    # SU3 (NWP-20261122-18): the stale sweep reads /proc/mounts once, through its kept-status cat; neither loop
    # reads the table again on its own.
    n=$(printf '%s\n' "$STALEBLK" | grep -v '^[[:space:]]*#' | grep -o '/proc/mounts' | wc -l)
    if [ "$((n))" -eq 1 ]; then ok "SU3 the stale sweep names /proc/mounts once ($label)"
    else no "SU3 the stale sweep names /proc/mounts $((n)) times ($label)"; fi

    # Q1: a failed detach that stays mounted, in a folder the user named with spaces and quotes.
    new_case
    mounts 'm1 /data/media/10/Pictures/Trip\040"A"\040one fuse.nowheremedia rw 0 0'
    printf '%s\n' '/data/media/10/Pictures/Trip "A" one' > "$CD/fail"
    run_block "$sh" "$SWEEPBLK"
    want='[mediad] SWEEP-FAILED (still mounted): "/data/media/10/Pictures/Trip \"A\" one" (Invalid argument)'
    if [ "$(grep -cxF "$want" "$CD/log")" = 1 ]; then ok "Q1 the SWEEP-FAILED line holds the quoted path and the errno word ($label)"
    else no "Q1 the SWEEP-FAILED line is not the quoted path + errno ($label)"; fi
    if grep -qxF '[mediad] sweep done: 0 detached, 0 already gone, 1 FAILED, 0 unverified in 7s DATE' "$CD/log"; then ok "Q1 summary 1 FAILED ($label)"
    else no "Q1 summary is not '0 detached, 0 already gone, 1 FAILED, 0 unverified' ($label)"; fi
    S=$(scrubbed)
    case "$S" in *Trip*|*/data/media/10/Pictures*) no "Q1 the scrubbed log still holds the folder ($label)" ;; *) ok "Q1 the scrubbed log holds none of the folder ($label)" ;; esac
    q3 Q1 "$label"

    # Q2: the start path: a detached overlay, a failed overlay and a failed bind each log a quoted path.
    new_case
    mounts 'm1 /data/user/10/com.x/files/DCIM\040Old fuse.nowheremedia rw 0 0' \
           'm2 /data/media/10/DCIM/Trip\040Overlay fuse.nowheremedia rw 0 0' \
           'm3 /data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/Bind\040Folder ext4 rw 0 0'
    printf '%s\n' '/data/media/10/DCIM/Trip Overlay' '/data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/Bind Folder' > "$CD/fail"
    run_block "$sh" "$STALEBLK"
    for want in '[mediad] stale overlay detached: "/data/user/10/com.x/files/DCIM Old"' \
                '[mediad] STALE-OVERLAY-DETACH-FAILED: "/data/media/10/DCIM/Trip Overlay" (Invalid argument)' \
                '[mediad] STALE-BIND-DETACH-FAILED: "/data/user/10/com.nowhere.chooser/files/.nowhere-media/.under/Bind Folder" (Invalid argument)'; do
      if [ "$(grep -cxF "$want" "$CD/log")" = 1 ]; then ok "Q2 logged once: ${want%%\"*} ($label)"
      else no "Q2 not logged exactly once: ${want%%\"*} ($label)"; fi
    done
    S=$(scrubbed)
    case "$S" in *"DCIM Old"*|*"Trip Overlay"*|*"Bind Folder"*|*DCIM*|*Trip*|*Bind*) no "Q2 the scrubbed log still holds a folder ($label)" ;; *) ok "Q2 the scrubbed log holds none of the folders ($label)" ;; esac
    q3 Q2 "$label"

    # Q4: an umount error with no ": ", one that is only a path, and one past 80 bytes all read `error`.
    for e in nocolon path long; do
      new_case
      mounts 'm1 /data/user/10/com.y/files/Movies fuse.nowheremedia rw 0 0'
      printf '%s\n' '/data/user/10/com.y/files/Movies' > "$CD/fail"; UMOUNT_ERR="$e"
      run_block "$sh" "$SWEEPBLK"
      want='[mediad] SWEEP-FAILED (still mounted): "/data/user/10/com.y/files/Movies" (error)'
      if [ "$(grep -cxF "$want" "$CD/log")" = 1 ]; then ok "Q4 $e: the line ends (error) ($label)"
      else no "Q4 $e: the line does not end (error) ($label)"; fi
      q3 "Q4 $e" "$label"
    done

    # C5: the WHOLE script, marker AND a req -> only the sweep runs.
    R=$(mktemp -d -p "$W"); stage_script "$sh" "$R"
    printf 'x\nx\n10\n\n' > "$R/data/nowhere/state/mediad.req"; cp "$R/data/nowhere/state/mediad.req" "$R/req.orig"
    run_script "$sh" "$R"; L=$(cat "$R/data/nowhere/mediad.log" 2>/dev/null)
    if cmp -s "$R/req.orig" "$R/data/nowhere/state/mediad.req"; then ok "C5 the req is untouched ($label)"; else no "C5 the req was consumed ($label)"; fi
    if [ -e "$R/canary.conf" ]; then no "C5 a conf was sourced before the sweep ($label)"; else ok "C5 no conf sourced ($label)"; fi
    if [ -e "$R/canary.agent" ]; then no "C5 the agent was exec'd ($label)"; else ok "C5 the agent was never exec'd ($label)"; fi
    if [ -e "$R/data/nowhere/state/mediad.sweep" ]; then no "C5 the marker survived ($label)"; else ok "C5 marker gone ($label)"; fi
    if has "$L" 'sweep done: 1 detached' && ! has "$L" '[mediad] start'; then ok "C5 only the sweep ran ($label)"
    else no "C5 the log is wrong: $L ($label)"; fi
    if has "$L" 'sweep phases: list 0ms, detach 200ms over 1 entries (1 detached, 0 queued), classify 0ms'; then
      ok "C5 the whole script logs the phase line ($label)"
    else no "C5 the whole script logged no phase line: $L ($label)"; fi

    # C5b: marker and NO req -- the real sign-out shape (stop_mediad removed the req first).
    R=$(mktemp -d -p "$W"); stage_script "$sh" "$R"
    run_script "$sh" "$R"; L=$(cat "$R/data/nowhere/mediad.log" 2>/dev/null)
    if has "$L" 'sweep done:'; then ok "C5b sweep ran with no req ($label)"; else no "C5b no sweep summary: $L ($label)"; fi
    if [ -e "$R/data/nowhere/state/mediad.sweep" ]; then no "C5b the marker survived ($label)"; else ok "C5b marker gone ($label)"; fi
    if has "$L" '[mediad] no req'; then no "C5b the script reached the req read ($label)"; else ok "C5b never reached 'no req' ($label)"; fi
    if [ -e "$R/canary.conf" ] || [ -e "$R/canary.agent" ]; then no "C5b a conf or the agent ran ($label)"; else ok "C5b no conf, no agent ($label)"; fi
  done
}

echo "== $SUT"
suite
if [ "$FAILS" -gt 0 ]; then echo "FAILED: $FAILS check(s)"; exit 1; fi
if [ "$MUTATE" != yes ]; then echo "PASS: mediad sweep cases"; exit 0; fi

# ---- mutants --------------------------------------------------------------------------------------------------
echo "== mutations (each must be CONVICTED)"
MFAILS=0
# mutate <label> <expected-case-label>... -- <sed-program | python>: the copy is $MUT, built by the caller.
# NWP-20261220-22: the judges run through ci/mutjobs.sh, MUTJOBS at once; the verdicts print in declaration order.
[ -f "$MJLIB" ] || { echo "no collector: $MJLIB" >&2; exit 2; }
. "$MJLIB"
mj_init "$W/judge" || exit 2
judge_convict() { # judge_convict <label> <copy> <expected>...: one judge, run as a job by mj_run
  local label="$1" copy="$2" out rc; shift 2
  out=$(TMPDIR="$W" bash "$0" "$copy" 2>&1); rc=$?
  score_convict "$label" "$out" "$rc" "$@"
}
convict() { # convict <label> <copy> <expected>...
  local label="$1" copy="$2"
  if cmp -s "$SUT" "$copy"; then mj_now "  INERT     $label -- the mutation changed nothing" 1; return; fi
  mj_run "$label" judge_convict "$@"
}
sedmut() { # sedmut <label> <sed-program> <expected>...
  local label="$1" prog="$2" copy; shift 2
  copy=$(mktemp -p "$W")
  sed -e "$prog" "$SUT" > "$copy"
  convict "$label" "$copy" "$@"
}

# NWP-20261119-05: the re-read's verdict is the two grep -f calls; dropping it makes every pending entry FAILED.
sedmut 'the re-read dropped (every failed umount is FAILED)' \
  '/^if \[ -f "\$SWEEP" \]; then$/,/^fi$/{s/_gone=\$(grep -cvxF -f "\$MNTSET" "\$PEND")/_gone=0/;s/grep -F -f "\$MNTSET" "\$PENDWHY" > "\$STILL"/cp "$PENDWHY" "$STILL"/;}' C1
sedmut 'the escaped path unmounted in the sweep' \
  '/^if \[ -f "\$SWEEP" \]; then$/,/^fi$/s/if _ue=\$(umount -l "\$m" 2>&1); then/if _ue=$(umount -l "$mnt" 2>\&1); then/' C3
# The top read's and the re-read's checks are one line each, with their own variables, so each mutant touches one.
sedmut 'S1 the top read status ignored (empty check kept)' \
  's/if \[ "\$_mtrc" -ne 0 \] || \[ -z "\$_mt" \]; then/if [ -z "$_mt" ]; then/' CA2
sedmut 'S2 an empty table treated as readable' \
  's/if \[ "\$_mtrc" -ne 0 \] || \[ -z "\$_mt" \]; then/if [ "$_mtrc" -ne 0 ]; then/' C7
sedmut 'S3 the re-read status ignored (empty check kept)' \
  's/if \[ "\$_rrrc" -ne 0 \] || \[ -z "\$_rr" \]; then/if [ -z "$_rr" ]; then/' CC2
sedmut 'S4 the marker rm skipped on the unreadable path' '/^    rm -f "\$SWEEP"$/d' C4
# NWP-20261119-05: an empty re-read also gives an empty $MNTSET, which the empty-pattern guard counts unverified, so
# the empty check alone is now an EQUIVALENT mutant. S5 removes both: the empty check and the guard.
sedmut 'S5 the re-read empty check removed (status kept)' \
  's/if \[ "\$_rrrc" -ne 0 \] || \[ -z "\$_rr" \]; then/if [ "$_rrrc" -ne 0 ]; then/;s/if \[ -s "\$MNTSET" \]; then/if true; then/' CC3
sedmut 'the marker rm removed' '/^  rm -f "\$SWEEP"$/d' C4
sedmut "the stale sweep's per-user filter widened" \
  's#"\$USERDIR"/\*|"\$MEDIADIR"/\*)#/data/user/*|"$MEDIADIR"/*)#' C6

# failed_on <output> <case> <shell>: true when ONE line of <output> is `  FAIL  <case> ... (<shell>)` -- the case
# and the shell tag on the same line, the tag at its end. A case pattern's `*` runs across newlines, so matching the
# whole output let a bash FAIL followed by an mksh `ok` line pass for mksh.
failed_on() {
  local line
  while IFS= read -r line; do
    case "$line" in "  FAIL  $2 "*"($3)") return 0 ;; esac
  done <<EOF
$1
EOF
  return 1
}
# The scoring itself is checked: a FAIL under one shell must not convict another that passed, whichever comes first.
_mixed='  FAIL  Q1 quoted path (bash)
  ok    Q1 quoted path (mksh)'
if ! failed_on "$_mixed" 'Q1 quoted' bash || failed_on "$_mixed" 'Q1 quoted' mksh; then
  echo "  BROKEN    failed_on lets one shell's FAIL convict another"; MFAILS=$((MFAILS + 1))
fi
_mixed='  ok    Q1 quoted path (bash)
  FAIL  Q1 quoted path (mksh)'
if failed_on "$_mixed" 'Q1 quoted' bash || ! failed_on "$_mixed" 'Q1 quoted' mksh; then
  echo "  BROKEN    failed_on lets one shell's FAIL convict another"; MFAILS=$((MFAILS + 1))
fi

# convict_each <label> <copy> <case>...: like convict, but EVERY shell found must fail EVERY named case on its own
# line (`  FAIL  <case> ... (<shell>)`): mksh reads a non-number in `[ x -lt N ]` as 0 where bash and dash error, so
# a mutant convicted under one shell says nothing about another. The new cases' FAIL lines hold no log text.
judge_each() { # judge_each <label> <copy> <case>...: convict_each's judge, run as a job by mj_run
  local label="$1" copy="$2" out rc e sh l miss=""; shift 2
  out=$(TMPDIR="$W" bash "$0" "$copy" 2>&1); rc=$?
  if [ "$rc" -eq 2 ]; then echo "  BROKEN    $label -- the mutant no longer extracts or parses"; return 1; fi
  if [ "$rc" -eq 0 ]; then echo "  SURVIVED  $label"; return 1; fi
  for sh in $SHELLS; do
    l=$(basename "$sh")
    for e in "$@"; do
      failed_on "$out" "$e" "$l" || miss="$miss $e/$l"
    done
  done
  if [ -n "$miss" ]; then echo "  UNCONVICTED $label -- it failed, but not on:$miss"; return 1; fi
  echo "  convicted $label (every shell)"
}
convict_each() {
  local label="$1" copy="$2"
  if cmp -s "$SUT" "$copy"; then mj_now "  INERT     $label -- the mutation changed nothing" 1; return; fi
  mj_run "$label" judge_each "$@"
}
sedmut_each() { # sedmut_each <label> <sed-program> <case>...
  local label="$1" prog="$2" copy; shift 2
  copy=$(mktemp -p "$W")
  sed -e "$prog" "$SUT" > "$copy"
  convict_each "$label" "$copy" "$@"
}

# NWP-20261109-02: the mount-path lines and the umount capture.
sedmut_each 'NWP-20261109-02 S1 SWEEP-FAILED prints the bare path' \
  's/SWEEP-FAILED (still mounted): \$(qn "\$m")/SWEEP-FAILED (still mounted): $m/' C2 Q1 'Q1 an unquoted'
sedmut_each 'NWP-20261109-02 S2 stale overlay detached prints the bare path' \
  's/stale overlay detached: \$(qn "\$m")/stale overlay detached: $m/' C6 Q2
sedmut_each 'NWP-20261109-02 S3 STALE-BIND-DETACH-FAILED prints the bare path' \
  's/STALE-BIND-DETACH-FAILED: \$(qn "\$m")/STALE-BIND-DETACH-FAILED: $m/' Q2
sedmut_each 'NWP-20261109-02 S4 the sweep umount appends its stderr to the log again' \
  '/^if \[ -f "\$SWEEP" \]; then$/,/^fi$/s/if _ue=\$(umount -l "\$m" 2>&1); then/if umount -l "$m" 2>> "$LOG"; then/' Q1 'Q1 an unquoted'
sedmut_each 'NWP-20261109-02 S5 <err> keeps the whole stderr line' \
  "s/^  printf '%s' \"\$e\"\$/  printf '%s' \"\$1\"/" Q1 'Q1 an unquoted'
# NWP-20261115-05: both reads of the table reach grep through the print builtin, never as a printf argument.
sedmut_each 'NWP-20261115-05 P1 the list read goes through printf again' \
  '/^if \[ -f "\$SWEEP" \]; then$/,/^fi$/s/^  print -r -- "\$_mt" |/  printf '"'"'%s\\n'"'"' "$_mt" |/' B1 B2 B3
sedmut_each 'NWP-20261115-05 P2 the re-read goes through printf again' \
  '/^if \[ -f "\$SWEEP" \]; then$/,/^fi$/s/print -r -- "\$_rr" |/printf '"'"'%s\\n'"'"' "$_rr" |/' B2 B3

# NWP-20261119-05 (h49 #3): pymut_each <label> <old> <new> <case>... -- an exact text edit that must match ONCE in
# the SUT (no match, or more than one, is BROKEN, never a pass), convicted under every shell.
pymut_each() {
  local label="$1" old="$2" new="$3" copy; shift 3
  copy=$(mktemp -p "$W")
  if python3 -I -c '
import sys
src, dst, old, new = sys.argv[1:5]
t = open(src).read()
if t.count(old) != 1:
    sys.exit(1)
open(dst, "w").write(t.replace(old, new))
' "$SUT" "$copy" "$old" "$new"; then convict_each "$label" "$copy" "$@"
  else mj_now "  BROKEN    $label -- the text to mutate is not in the script exactly once" 1; fi
}
pymut_each 'M1 the per-failure table read restored inside the loop' \
'        n_pend=$((n_pend + 1))
' '        n_pend=$((n_pend + 1))
        _rx=$(cat /proc/mounts 2>>"$LOG")
' W1 W3
pymut_each 'M2 the list in table order' \
'  print -r -- "$_mt" | grep -e " fuse.nowheremedia " > "$SWEPT"
  print -r -- "$_mt" | grep -v -e " fuse.nowheremedia " | grep -e "/.nowhere-media[^/]*/.under/" >> "$SWEPT"
' '  print -r -- "$_mt" | grep -e " fuse.nowheremedia " -e "/.nowhere-media[^/]*/.under/" > "$SWEPT"
' W2
pymut_each 'M3 a still-mounted pending entry counted gone' \
'_gone=$(grep -cvxF -f "$MNTSET" "$PEND"); _grc=$?     # pending entries the kernel no longer lists
        grep -F -f "$MNTSET" "$PENDWHY" > "$STILL"; _src=$?' '_gone=$n_pend; _grc=$?
        : > "$STILL"; _src=$?' W3
pymut_each 'M4 an unreadable final re-read counted gone' \
'    if [ "$_rrrc" -ne 0 ] || [ -z "$_rr" ]; then
      n_unk=$((n_unk + n_pend))
' '    if [ "$_rrrc" -ne 0 ] || [ -z "$_rr" ]; then
      n_gone=$((n_gone + n_pend))
' W4 W4b
pymut_each 'M5 the pending file not removed on the end path' \
'
  rm -f "$PEND" "$PENDWHY" "$MNTSET" "$STILL"
' '
  rm -f "$PENDWHY" "$MNTSET" "$STILL"
' 'C4 W5:'
pymut_each 'M5b the pending file not removed on the unreadable path' \
'nothing detached $(date)" >> "$LOG"
    rm -f "$SWEPT"
    rm -f "$PEND" "$PENDWHY" "$MNTSET" "$STILL"
' 'nothing detached $(date)" >> "$LOG"
    rm -f "$SWEPT"
    rm -f "$PENDWHY" "$MNTSET" "$STILL"
' 'C4 CA:'
pymut_each 'M7 the reporting searches the whole still-mounted list for each pending entry (RF-001)' \
'        while read -r k w; do
          m=$(unesc_mount "$k")
          n_fail=$((n_fail + 1))
          print -r -- "[mediad] SWEEP-FAILED (still mounted): $(qn "$m") ($w)" >> "$LOG"
        done < "$STILL"
' '        _still=$(grep -F -f "$MNTSET" "$PENDWHY"); _nl="
"
        while read -r k w; do
          case "$_nl$_still$_nl" in
            *"$_nl $k $w$_nl"*)
              m=$(unesc_mount "$k")
              n_fail=$((n_fail + 1))
              print -r -- "[mediad] SWEEP-FAILED (still mounted): $(qn "$m") ($w)" >> "$LOG"
              ;;
          esac
        done < "$PENDWHY"
' 'W7 the reporting work grew'
pymut_each 'M6 the empty-pattern guard removed' \
'      if [ -s "$MNTSET" ]; then
' '      if true; then
' W6
# NWP-20261125-13: a sweep list the sweep cannot write is never a clean sweep.
pymut_each 'U-M1 the SWEPT status check dropped' \
'  if [ "$_swrc" -ne 0 ]; then
' '  if false; then
' U1
pymut_each 'U-M2 the mid-loop queue-write check dropped' \
'      if print -r -- " $mnt " >> "$PEND" && print -r -- " $mnt $(umount_err "$_ue")" >> "$PENDWHY"; then
        n_pend=$((n_pend + 1))
      else
        n_unk=$((n_unk + 1)); _qbad=1
      fi
' '      print -r -- " $mnt " >> "$PEND"
      print -r -- " $mnt $(umount_err "$_ue")" >> "$PENDWHY"
      n_pend=$((n_pend + 1))
' U2
pymut_each 'U-M3 the STILL status check dropped' \
'[ "$_src" -gt 1 ] || [ "$_strc" -ne 0 ]; then' '[ "$_src" -gt 1 ]; then' U3b
pymut_each 'U-M4 the SWEEP-UNWRITABLE arm keeps the marker' \
'nothing detached (NWP-20261125-13) $(date)" >> "$LOG"
    rm -f "$SWEPT"
    rm -f "$PEND" "$PENDWHY" "$MNTSET" "$STILL"
    rm -f "$SWEEP"
' 'nothing detached (NWP-20261125-13) $(date)" >> "$LOG"
    rm -f "$SWEPT"
    rm -f "$PEND" "$PENDWHY" "$MNTSET" "$STILL"
' 'C4 U1:'
# NWP-20261122-18: the start path's stale sweep and its one kept-status read.
pymut_each 'SM1 (task M1) the stale read status ignored' \
'_smt=$(cat /proc/mounts 2>>"$LOG"); _smtrc=$?
' '_smt=$(cat /proc/mounts 2>>"$LOG"); _smtrc=0
' 'SU1 status:'
pymut_each 'SM2 (task M2) the stale read empty check dropped' \
'if [ "$_smtrc" -ne 0 ] || [ -z "$_smt" ]; then
' 'if [ "$_smtrc" -ne 0 ]; then
' 'SU2 empty:'
pymut_each 'SM3 (task M3) the overlay loop reads /proc/mounts again' \
'  print -r -- "$_smt" | grep -e " fuse.nowheremedia " | while' \
'  grep " fuse.nowheremedia " /proc/mounts 2>/dev/null | while' SU3
pymut_each 'SM4 (task M4) STALE-SWEEP-UNREADABLE logged on a readable table' \
'if [ "$_smtrc" -ne 0 ] || [ -z "$_smt" ]; then
  echo "[mediad] STALE-SWEEP-UNREADABLE: the mount table could not be read -- no stale overlay or bind was checked $(date)" >> "$LOG"
else
' 'echo "[mediad] STALE-SWEEP-UNREADABLE: the mount table could not be read -- no stale overlay or bind was checked $(date)" >> "$LOG"
if [ "$_smtrc" -ne 0 ] || [ -z "$_smt" ]; then
  :
else
' 'C6 STALE-SWEEP-UNREADABLE'

# NWP-20261210-29: pymutn_each <label> <old> <new> [<old> <new>]... -- <case>...: like pymut_each, with several exact
# edits, each of which must match ONCE.
pymutn_each() {
  local label="$1" copy; shift
  local -a pairs=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do pairs+=("$1"); shift; done
  [ "${1:-}" = -- ] && shift
  copy=$(mktemp -p "$W")
  if python3 -I -c '
import sys
src, dst = sys.argv[1:3]
p = sys.argv[3:]
t = open(src).read()
if len(p) % 2:
    sys.exit(1)
for i in range(0, len(p), 2):
    if t.count(p[i]) != 1:
        sys.exit(1)
    t = t.replace(p[i], p[i + 1])
open(dst, "w").write(t)
' "$SUT" "$copy" "${pairs[@]}"; then convict_each "$label" "$copy" "$@"
  else mj_now "  BROKEN    $label -- a text to mutate is not in the script exactly once" 1; fi
}
pymutn_each 'P1 the after-loop stamp taken before the loop' \
'  done < "$SWEPT"
  _p2=$(_ms); _pk=' '  done < "$SWEPT"
  _pk=' \
'  while read -r _dev mnt _rest; do
' '  _p2=$(_ms)
  while read -r _dev mnt _rest; do
' -- 'PH1 the phase line'
pymutn_each 'P2 the list stamp taken after the loop' \
'  _p1=$(_ms)
' '' '_p2=$(_ms); ' '_p1=$(_ms); _p2=$(_ms); ' -- 'PH1 the phase line'
pymut_each 'P3 a stamp added inside the loop' \
'    m=$(unesc_mount "$mnt")
' '    _px=$(_ms)
    m=$(unesc_mount "$mnt")
' 'PH5 60 folders:'
pymut_each 'P4 n_pend dropped from the line' \
'($n_ok detached, $n_pend queued)' '($n_ok detached)' 'PH1 the phase line'
pymut_each 'P4b n_pend dropped from the entry count' \
'_pk=$((n_ok + n_pend + n_unk))' '_pk=$((n_ok + n_unk))' 'PH1 the phase line'
pymut_each 'P5 the unclocked guard removed' \
'    *" 0 "*)
      echo "[mediad] sweep phases: unclocked (NWP-20261210-29) $_pdate" >> "$LOG" ;;
' '' 'PH3 the phase line'
pymut_each 'P6 the phase line written into the summary line' \
'  echo "[mediad] sweep done: $n_ok detached, $n_gone already gone, $n_fail FAILED, $n_unk unverified in ${_dt}s $_pdate" >> "$LOG"
' '  printf "%s " "[mediad] sweep done: $n_ok detached, $n_gone already gone, $n_fail FAILED, $n_unk unverified in ${_dt}s $_pdate" >> "$LOG"
' 'PH1 summary is not' 'W1 summary is not' 'Q1 summary is not'
pymutn_each 'P7 the entry count taken after classification' \
'_p2=$(_ms); _pk=$((n_ok + n_pend + n_unk)); _prr=0' '_p2=$(_ms); _prr=0' \
'  _p3=$(_ms)
' '  _p3=$(_ms); _pk=$((n_ok + n_pend + n_unk))
' -- 'PH6 the phase line'
# The control: a comment-only edit in the phase block must SURVIVE (the cases pin behaviour, not comment text).
judge_pc() { # judge_pc <copy>: the control's judge; 0 when the suite passes on it
  if TMPDIR="$W" bash "$0" "$1" >/dev/null 2>&1; then echo "  survived  PC the control (a comment edit), as it must"
  else echo "  KILLED    PC the control (a comment edit) failed the suite: a case pins comment text"; return 1; fi
}
copy=$(mktemp -p "$W")
if python3 -I -c '
import sys
t = open(sys.argv[1]).read()
old = "Four stamps per sweep, never one per entry."
if t.count(old) != 1:
    sys.exit(1)
open(sys.argv[2], "w").write(t.replace(old, "Four stamps a sweep, and none for an entry."))
' "$SUT" "$copy"; then
  if cmp -s "$SUT" "$copy"; then mj_now "  INERT     PC the control changed nothing" 1
  else mj_run 'PC the control' judge_pc "$copy"; fi
else mj_now "  BROKEN    PC the control -- the comment text is not in the script exactly once" 1; fi

copy=$(mktemp -p "$W")
if python3 -I - "$SUT" "$copy" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
lines = open(src).read().split("\n")
try:
    a = lines.index('if [ -f "$SWEEP" ]; then')
    b = a + 1 + lines[a + 1:].index("fi")
    c = next(i for i, l in enumerate(lines) if l.startswith('rm -f "$REQ"'))
except (ValueError, StopIteration):
    sys.exit(1)
if c < b:
    sys.exit(1)
blk = lines[a:b + 1]
out = lines[:a] + lines[b + 1:c + 1] + blk + lines[c + 1:]
open(dst, "w").write("\n".join(out))
PY
then convict 'the sweep moved below the req read' "$copy" C5 C5b
else mj_now "  BROKEN    the sweep moved below the req read -- an anchor is missing" 1; fi
# Every judge ends here; its verdicts are printed in declaration order and each one that is not a conviction fails.
mj_drain
MFAILS=$((MFAILS + MJ_FAILS))

# H1 (NWP-20261216-06): a HARNESS mutant. A copy of this harness without run_block's TIMED OUT line runs only T1-T4
# (--timeout-probe); T1's line check must fail under every shell, and no other check may.
H1_LINE="^    printf '  TIMED OUT after "
copy=$(mktemp -p "$W")
grep -v "$H1_LINE" "$0" > "$copy"
if [ "$(grep -c "$H1_LINE" "$0")" != 1 ] || ! bash -n "$copy"; then
  echo "  BROKEN    H1 the TIMED OUT line dropped -- the line is not in the harness exactly once"; MFAILS=$((MFAILS + 1))
else
  out=$(TMPDIR="$W" SWEEP_ROAMD="$ROAMD" bash "$copy" --timeout-probe "$SUT" 2>&1); rc=$?
  miss=""
  for sh in $SHELLS; do
    failed_on "$out" 'T1 the TIMED OUT line' "$(basename "$sh")" || miss="$miss $(basename "$sh")"
  done
  other=$(printf '%s\n' "$out" | grep -c '^  FAIL  ' ); nsh=$(set -- $SHELLS; echo $#)
  if [ "$rc" = 2 ]; then echo "  BROKEN    H1 the TIMED OUT line dropped -- the copy no longer extracts or parses"; MFAILS=$((MFAILS + 1))
  elif [ "$rc" != 1 ]; then echo "  SURVIVED  H1 the TIMED OUT line dropped (rc $rc)"; MFAILS=$((MFAILS + 1))
  elif [ -n "$miss" ]; then echo "  UNCONVICTED H1 the TIMED OUT line dropped -- T1 passed under:$miss"; MFAILS=$((MFAILS + 1))
  elif [ "$other" != "$nsh" ]; then echo "  UNCONVICTED H1 the TIMED OUT line dropped -- $other FAIL lines, not $nsh"; MFAILS=$((MFAILS + 1))
  else echo "  convicted H1 the TIMED OUT line dropped (every shell)"; fi
fi

# H2 (NWP-20261220-22): a COLLECTOR mutant. The real harness's --judge-probe must print exactly the three reference
# verdicts and exit 1. A copy of ci/mutjobs.sh that reads a missing verdict as a conviction, run by a copy of this
# harness with --judge-probe, must print anything else. An edit, parse or launch failure is BROKEN, never a conviction.
H2_REF='  convicted P1
  SURVIVED  P2
  BROKEN    P3 -- the judge left no verdict'
H2_OLD="    printf '  BROKEN    %s -- the judge left no verdict\\n' \"\$label\"
    MJ_FAILS=\$((MJ_FAILS + 1))
"
H2_NEW="    printf '  convicted %s\\n' \"\$label\"
"
copy=$(mktemp -p "$W"); hlib=$(mktemp -p "$W")
cp "$0" "$copy"
out=$(TMPDIR="$W" bash "$0" --judge-probe "$SUT" 2>&1); rc=$?
if [ "$rc" != 1 ] || [ "$out" != "$H2_REF" ]; then
  echo "  BROKEN    H2 a missing verdict read as convicted -- the real probe printed (rc $rc): $out"; MFAILS=$((MFAILS + 1))
elif ! python3 -I -c '
import sys
t = open(sys.argv[1]).read()
if t.count(sys.argv[3]) != 1:
    sys.exit(1)
open(sys.argv[2], "w").write(t.replace(sys.argv[3], sys.argv[4]))
' "$MJLIB" "$hlib" "$H2_OLD" "$H2_NEW" || ! bash -n "$hlib" || ! bash -n "$copy"; then
  echo "  BROKEN    H2 a missing verdict read as convicted -- the branch is not in the collector exactly once"; MFAILS=$((MFAILS + 1))
else
  out=$(TMPDIR="$W" MUTJOBS_LIB="$hlib" bash "$copy" --judge-probe "$SUT" 2>&1); rc=$?
  if [ "$rc" = 2 ]; then echo "  BROKEN    H2 a missing verdict read as convicted -- the copy did not run (rc 2)"; MFAILS=$((MFAILS + 1))
  elif [ "$out" = "$H2_REF" ]; then echo "  SURVIVED  H2 a missing verdict read as convicted"; MFAILS=$((MFAILS + 1))
  else echo "  convicted H2 a missing verdict read as convicted"; fi
fi

if [ "$MFAILS" -gt 0 ]; then echo "FAILED: $MFAILS mutant(s) not convicted"; exit 1; fi
echo "PASS: all mutants convicted"
