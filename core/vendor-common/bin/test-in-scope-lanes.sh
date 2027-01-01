#!/usr/bin/env bash
# test-in-scope-lanes.sh [<nowhere_roamd.sh>] [--mutate] -- the sign-in's #media, #apps code and #keys restores run as
# background lanes beside the #de and #sys restores, and are joined before the verdict (NWP-20261210-03; backlog §B 'A
# nearly empty profile takes about 85 s from submit to home; target under 60 s', cause 1).
#
# WHY THIS IS COMMITTED. The `in)` arm restored the parts one after another: the vault (CE), #de, #sys, #media, #apps code,
# #keys, each its own agent process. Only the vault restore has to run first and alone (the login gate; the #139/#734
# heal). #media writes /data/media/<uid>, #apps user 0's .appcode and #keys keystore-in/<uid>.pre, so none of them waits
# for the CE reown, #de or #sys. The arm now starts them as three lanes (M, A, K) once the vault landed, gives every
# concurrent agent restore a quarter of NOWHERE_DOWNLOAD_WORKERS (one budget), relays each lane's progress file in the old
# order once the foreground chain ends, reads each lane's status back from a file, and decides the verdict in the decided
# precedence de, sys, media, apps, keys. A regression here is silent on a device: a lane that runs serially again costs the
# sign-in its time back; a lane before the vault lands restores for a profile the gate never admitted; a lane writing the
# foreground's progress file makes the bar jump between labels; a status read as 0 lands a sign-in whose scope failed.
# NWP-20261211-04 (cause 8): lanes M (#media) and K (#keys) now start BESIDE the vault restore, in in_lanes_early, the first
# term of its elif, so the NEEDKEY and could-not-tell arms start none; the vault gets the rest of the budget (12 of 24)
# while they run. Lane A (#apps code), #de and #sys still start once it landed: #de reads the keep list the vault writes,
# #sys writes the CE user dir, and lane A rewrites user 0's shared .appcode, which a sign-in that does not land must leave
# alone. A vault that fails stops M and K (a stop file, then TERM to each pid file's children and the pid) and removes
# what they staged before the BLANK. A regression is silent too: a lane that waits for the vault again costs the sign-in
# its time back; a lane A that starts early removes the shared .appcode for a profile the gate never admitted; a failure
# arm that waits for the downloads holds a damaged vault's BLANK for minutes.
# (Superseded by NWP-20261122-21: "the vault gets the rest of the budget (12 of 24) while they run" and "#de and #sys
# still start once it landed: #de reads the keep list the vault writes, #sys writes the CE user dir" -- the vault keeps
# the whole budget, and #de (lane D) and #sys (lane S) start beside it in in_lanes_early. Lane D's restore waits only for
# the vault's keep-ready signal before it reads the keep list (NOWHERE_KEEP_WAIT; the vault names the file in
# NOWHERE_KEEP_READY and the arm creates it again at the vault's landing). Lane S writes only acct-hold-<uid>
# (acct_fetch); acct_restore still runs after the CE barrier and reads lane S's status instead of restoring. A vault that
# fails stops D and S too and removes acct-hold-<uid>. Each reown is told `owned` when the restore that wrote its dir left
# its owned marker. A regression is silent: a lane D that reads the keep list before the vault wrote it fetches every
# parked app's DE data; a status read wrong lands a sign-in whose #de or #sys could not reach the store; a failure arm
# that leaves the hold leaves the profile's account rows in cleartext.)
# (Superseded by NWP-20261216-02, cause 14: "Lane A (#apps code) ... still start once it landed" and "a lane A that starts
# early removes the shared .appcode for a profile the gate never admitted" -- lane A starts beside the vault too, in
# in_lanes_early, and restores into user 0's files/.appcode.stage, never into .appcode. The join, after the vault landed,
# renames the stage onto .appcode only when lane A's status is 0 and the stage holds manifest.tsv; every other case
# removes the stage and leaves .appcode byte for byte as it was. A vault that fails stops lane A and removes its stage.
# A regression is silent: a lane A that waits for the vault costs the sign-in 3-4 s; a move before the vault's verdict or
# a restore into .appcode replaces the shared set for a profile the gate never admitted; a stage left behind keeps a
# profile's app list and APKs in cleartext on user 0's storage.)
#
# The arm is EXTRACTED by anchor, never copied, and re-rooted to a temp tree, with the REAL qn, in_scope_tokens,
# ks_in_dir, acct_restore, acct_fetch, keystore_fetch, in_lanes_early, restore_media_tail and _restore_tail_prog (so the
# tail's "finishing" lines are real). A roamd without in_lanes_early (origin/main before NWP-20261211-04) gets an empty one,
# and one without acct_fetch (before NWP-20261122-21) none, so its cases fail on their assertions, never on extraction.
# $AGENT is an executable stub, so every agent restore is a real
# process and sees its real environment. Per store ref it appends `start <scope> <ms> W=<NOWHERE_DOWNLOAD_WORKERS> P=<NOWHERE_PROGRESS>`
# and later `end <scope> <ms>` to one event file, writes a progress line `<phase> <n> 2 <scope>`, sleeps and exits per case.
# THE KEEP-LIST HANDOFF, as the agent does it: after a first pass (SL1_<scope> seconds) a restore whose command names
# NOWHERE_KEEP_READY creates that file and records `keepready <scope> <ms>` (unless NOSIG_<scope> is set: a vault that
# never ran the pass that signals); a restore whose command names NOWHERE_KEEP_WAIT then waits for that file (3 s at most,
# `keepwait-timeout <scope>` when it ran out); the #de restore records `keepread de <ms>` when it reads the keep list. A
# restore that ends 0 creates the NOWHERE_RESTORE_OWNED marker its command names (unless OWN0_<scope> is set).
# It records `term <scope>` when it gets a TERM, and every pid it and its sleeps have, so each case kills what is left.
# WAITF_<scope> names files under sim/ that it waits for (5 s at most) before it ends: the V cases use it to fail the
# vault only once the lanes reached a known point. Every runner is bounded by `timeout 8`, so a failure arm that waits
# for a download fails its 5 s check instead of stalling the suite; the L7 cases and J1, whose barriers may wait on a
# loaded host, get 45 s, and one of them that `timeout` ends is a harness error (rc 2), never a failed check.
# The helpers the arm calls record `call <name>` in the same file, so the file is in real-time order. The arm's `sleep`
# is 0.05 s (real in J1).
# NO CLOCK AND NO READER IN THE L7 CASES AND J1 (NWP-20270108-30). They sampled the shared progress file every 500 ms
# against fixed lane delays, and J1 wanted the join under 300 ms, so a loaded host failed them with nothing wrong. Now the
# stubs record what the join does: `fgframe <rank>` (the shared file's label at in-fg), `frame <media|finishing|apps|keys>
# <phase>` for each frame the join moves onto the shared file, read from the frame itself, and `tick` for each 0.2 s sleep
# of the join. Bounded barriers (400 polls of 0.05 s) put the lanes in the state a case wants; a barrier that runs out
# prints BARRIER TIMEOUT, a harness error. "Joined" (sim/joined) means that the join has listed the ended lanes: it is made
# at the join's first relay or first `wait`, whichever comes first (a join that relays nothing has only the second).
# LANES_SLOW=<seconds> makes the _tlog, mv and sleep stubs wait that long at every call, which plants a loaded host. It is
# for a proof of the L7 cases and J1 (the V cases have their own 5 s limits); CI never sets it.
# Cases run under every shell found among bash, sh, dash and mksh (the device's /system/bin/sh), each in a CHILD of that
# shell, which records its identity.
#   L1  all 0: the #media and #keys starts precede the vault's end, the #apps, #de and #sys starts follow it
#       (NWP-20261211-04); the #media, #apps and #keys starts precede the #de end, and the #de start precedes their ends
#       (they overlap); reown-de after the #de end; restore_media_tail after the #media end; OK 11; the IN line's tokens
#       are origin/main's `(+de +media)`; one TIMING in-lanes line; no lane file left.
#       (Superseded by NWP-20261122-21: "the #apps, #de and #sys starts follow it" -- the #apps start follows the vault's
#       end, the #de and #sys starts precede it. Also: exactly one #sys restore (acct_restore does not fetch again), and
#       the CE and DE reowns are each told `owned`: the vault and lane D left their owned markers.)
#   L2  every concurrent call's W is 6 with no NOWHERE_DOWNLOAD_WORKERS and 2 with 8; the vault's is the rest while M and
#       K run beside it (12; 4 with 8); a lane's P ends in .<lane>, the foreground's is NOWHERE_PROGRESS.
#       (Superseded by NWP-20261122-21: "the vault's is the rest while M and K run beside it (12; 4 with 8)" -- the vault's
#       W is the whole budget, 24 and 8; #de's P ends in .D and #sys's in .S, the vault's is NOWHERE_PROGRESS.)
#   LD1 lane D (NWP-20261122-21): the vault signals keep-ready after a 0.5 s first pass and ends 0.5 s later: the #de
#       start precedes the signal, the #de keep-list read follows it and precedes the vault's end; no keep wait ran out.
#   LD2 the vault never signals: the #de keep-list read follows the vault's end (the arm's keep-ready at the landing), and
#       no keep wait ran out.
#   LS1 lane S (NWP-20261122-21): #sys 5: BLANK NET naming sys, from lane S's status; one #sys restore; no hold left.
#   LO  neither the vault nor lane D leaves an owned marker: the CE and DE reowns run whole (not `owned`).
#   L3  #de 5 and #apps 5: BLANK NET naming de; no .appcode, acct hold, .pre or lane dir left; no landing step; no rescan.
#   L3b #de 5 and #apps 0: as L3, and lane A's restored set is removed by the BLANK NET arm.
#   L4  #keys 5 only: BLANK NET naming keys.
#   L5  #media 1: lands, `!media(rc=1)` as today, no rescan.     L5b no media dir: the media token is `-media`.
#   L6  lane M dies before it writes its status: the missing status file reads as 1 (`!media(rc=1)`), never 0.
#   L7  the labels the join puts on the shared progress file: the foreground's at in-fg, then media, finishing (the real
#       media tail), appcode, keys; each shows, and never an earlier one after a later one. L7: lanes M, A and K end only
#       after joined. L7c: all three still run at joined; #apps and #keys end while #media is relayed (lane M waits for
#       them before its tail), so only the join's hold keeps their frames up: at least 3 ticks from each source's first
#       frame to the next one's, and from the last one's to the end of the join. L7d: the foreground waits at in-fg for
#       lane M's tail, so the #media frame and the tail's frame are both waiting at the join. NWP-20261211-05 flipped L7b:
#       every lane ended before the join (in-fg waits for the three status files), and NO lane label shows (the join does
#       not relay or dwell on an ended lane); the bar never steps back.
#   J1  every lane ends before the join, by L7b's barrier (NWP-20261211-05, backlog cause 10): each lane's TIMING precedes
#       the foreground's in-fg; the join relays no frame, and logs one TIMING in-join, a number. The relay's absence is
#       the check of the old dwell (0.6 s per source, four sources); the number has no limit (NWP-20270108-30).
#   L8  the lane dir cannot be made (RF-002): no lane runs; a stale .appcode set and keystore-in/11.pre planted from a
#       previous sign-in are both removed; the sign-in lands with `!media(rc=1)` and logs that no lane started.
#       (Superseded by NWP-20261216-02: "a stale .appcode set ... removed" -- no #apps restore ran, so the planted
#       .appcode stays byte for byte and only a planted stale .appcode.stage is removed.)
#   L9  (NWP-20261216-02) #apps exits 1: the sign-in lands, the planted .appcode stays byte for byte, no stage, no move.
#   L10 (NWP-20261216-02) #apps exits 0 with no manifest.tsv: as L9.
#   L1 also (NWP-20261216-02): the #apps start precedes the vault's end; exactly one move of the stage onto .appcode, and
#       no stage left.
#   V1  the vault exits 1 while the #media and #keys stubs sleep 30 s: BLANK within 5 s; both stubs got TERM; no
#       keystore-in/11.pre, lane dir or lane progress file left; a planted .appcode set survives untouched; no landing.
#       (Superseded in part by NWP-20261122-21: the #de and #sys stubs sleep 30 s beside them and get TERM too, no
#       acct-hold-11 is left, and only the #apps restore never starts: #de and #sys start beside the vault by design.)
#   V2  the vault exits 5: BLANK NET within 5 s, the same stops and clean-up.
#   V3  a key-enrolled profile signs in with no key (NEEDKEY): no restore starts at all.
#   V4  the vault exits 1 before lane M wrote its pid (lane M is held between its first stop check and its agent): BLANK
#       within 5 s and no agent left running (the lane's own check of the stop file after its pid write).
#   V5  all 0: OK 11 and exactly one TIMING in-vault line.
#   V6  the lane dir cannot be made and the vault exits 1: BLANK; a planted .appcode set survives; no keystore-in/11.pre.
#   (NWP-20261216-02: V1 and V2 also check that the #apps agent got TERM and that no stage is left; "only the #apps
#   restore never starts" above is superseded: lane A starts beside the vault.)
#   V7  (NWP-20261216-02) lane A ended with a whole set in its stage, and then the vault exits 1: BLANK; the planted
#       .appcode survives byte for byte; no stage; no move.
#
#   bash test-in-scope-lanes.sh              # the cases
#   bash test-in-scope-lanes.sh --mutate     # ... plus mutants of roamd that must each CONVICT under every shell, each
#                                            # by its named assertion in its named case (only that case runs)
#   bash test-in-scope-lanes.sh <old roamd>  # L1 and V1 fail against origin/main's arm (lanes after the vault)
#
# Pure logic -- no device. Exit 0 all pass, 1 a check failed, 2 the harness could not extract or run (never a pass).
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; -*) echo "usage: $0 [<nowhere_roamd.sh>] [--mutate]" >&2; exit 2 ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT   # every case root and mutant copy is made inside it

SHELLS=""; for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
[ -n "$SHELLS" ] || { echo "no shell to run under" >&2; exit 2; }
IDPROBE='_id="${KSH_VERSION:+ksh:$KSH_VERSION}${BASH_VERSION:+bash:$BASH_VERSION}"; [ -n "$_id" ] || _id=posix; _pr=none; command -v print >/dev/null 2>&1 && _pr=builtin'
REF_SH=""; command -v sh >/dev/null 2>&1 && REF_SH=$(sh -c "$IDPROBE; printf '%s|%s\n' \"\$_id\" \"\$_pr\"")
PRINT_SHIM='command -v print >/dev/null 2>&1 || print() { _pn=1; while [ $# -gt 0 ]; do case "$1" in -rn|-nr) _pn=0; shift ;; -r) shift ;; --) shift; break ;; *) break ;; esac; done; if [ "$_pn" = 1 ]; then printf "%s\n" "$*"; else printf "%s" "$*"; fi; }'
sq(){ printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
# idok <shell> <id file> -> 0 iff the file holds at least one line and every line is that shell's identity
idok(){
  local s="$1" f="$2" l n=0
  [ -s "$f" ] || return 1
  while IFS= read -r l; do
    n=$((n+1))
    case "$s" in
      bash) case "$l" in bash:*'|none') ;; *) return 1 ;; esac ;;
      dash) [ "$l" = 'posix|none' ] || return 1 ;;
      mksh) case "$l" in 'ksh:|'*) return 1 ;; ksh:?*'|builtin') ;; *) return 1 ;; esac ;;
      sh)   [ "$l" = "$REF_SH" ] || return 1 ;;
      *)    return 1 ;;
    esac
  done < "$f"
  [ "$n" -gt 0 ]
}

fn_of() { awk -v n="$2" '$0 == n "() {" {f=1} f{print} f&&/^\}$/{exit}' "$1"; }
arm_of() { awk -v a="  $2)" '$0 == a {f=1} f{print} f&&/^    ;;$/{exit}' "$1"; }
APPCODE_REL=data/user/0/com.nowhere.chooser/files/.appcode
STAGE_REL=data/user/0/com.nowhere.chooser/files/.appcode.stage   # NWP-20261216-02: lane A's stage
reroot() { printf '%s\n' "$1" | sed -E 's#([" ])/data/#\1$ROOT/data/#g'; }
nleft() { printf '%s\n' "$1" | sed -E 's/(^|[[:space:]])#.*$//' | sed 's#\$ROOT/data/##g' | grep -cE '(^|[^[:alnum:]_])/data/'; }

# The agent: one process per call. sim/case sets RC_<scope>, SL_<scope> (seconds) and KILL_<scope> (1: kill the caller,
# the lane's subshell, before exiting). Events go to sim/events, in real-time order.
AGENT_SRC='#!/bin/sh
R=$(dirname "$0")
echo "$$" >> "$R/sim/pids"
case "$1" in
  restore) ;;
  fido2-is-enrolled) . "$R/sim/case"; exit "${RC_fido2:-1}" ;;
  *) exit 1 ;;
esac
case "$3" in pw-*) ;; *) echo "bare-profile $3" >> "$R/sim/events"; exit 1 ;; esac   # NWP-20261218-06: the profile arrives through pw
case "$3" in *"#"*) sc=${3#*#} ;; *) sc=vault ;; esac
. "$R/sim/case"
eval "rc=\${RC_$sc:-0}; sl=\${SL_$sc:-0}; kl=\${KILL_$sc:-}; wf=\${WAITF_$sc:-}; sl1=\${SL1_$sc:-0}; nosig=\${NOSIG_$sc:-}; own0=\${OWN0_$sc:-}"
ms() { date +%s%3N; }
_s=""
trap "echo \"term \$sc\" >> \"\$R/sim/events\"; [ -z \"\$_s\" ] || kill \"\$_s\" 2>/dev/null; exit 143" TERM
# nap <seconds>: a sleep a TERM interrupts at once (a trapped signal waits for a foreground child)
nap() { sleep "$1" & _s=$!; echo "$_s" >> "$R/sim/pids"; wait "$_s"; }
prog() {
  [ -n "${NOWHERE_PROGRESS:-}" ] || return 0
  printf "%s %s 2 %s\n" "${NOWHERE_PHASE:-data}" "$1" "$sc" > "$NOWHERE_PROGRESS.tmp" && mv -f "$NOWHERE_PROGRESS.tmp" "$NOWHERE_PROGRESS"
}
echo "start $sc $(ms) W=${NOWHERE_DOWNLOAD_WORKERS-} P=${NOWHERE_PROGRESS-}" >> "$R/sim/events"
prog 1
case "$sc" in
  vault) printf "org.example.held\n" > "$R/state/claims.seed" ;;
  apps) mkdir -p "$5/x.app"; : > "$5/x.app/base.apk"; [ -n "${NOMAN_apps:-}" ] || : > "$5/manifest.tsv" ;;
  sys) mkdir -p "$5/ce"; echo rows > "$5/ce/accounts_ce.db" ;;
  keys) : > "$5/x.keys" ;;
esac
: > "$R/sim/started.$sc"
# THE KEEP-LIST HANDOFF (NWP-20261122-21): the first pass, the keep-ready signal, the keep wait, the keep-list read
nap "$sl1"
if [ -n "${NOWHERE_KEEP_READY:-}" ] && [ -z "$nosig" ]; then
  # the event is logged BEFORE the signal file exists (NWP-20261130-23): logged after it, a loaded host let lane D see
  # the file and log its keep-list read first, and the LD1 order check failed unmutated (3 of 20 stress runs)
  echo "keepready $sc $(ms)" >> "$R/sim/events"; : > "$NOWHERE_KEEP_READY"
fi
if [ -n "${NOWHERE_KEEP_WAIT:-}" ]; then
  n=0; while [ ! -e "$NOWHERE_KEEP_WAIT" ] && [ "$n" -lt 60 ]; do sleep 0.05; n=$((n+1)); done
  [ -e "$NOWHERE_KEEP_WAIT" ] || echo "keepwait-timeout $sc $(ms)" >> "$R/sim/events"
fi
[ "$sc" != de ] || echo "keepread de $(ms)" >> "$R/sim/events"
for f in $wf; do
  n=0; while [ ! -e "$R/sim/$f" ] && [ "$n" -lt 100 ]; do sleep 0.05; n=$((n+1)); done
done
[ -z "$wf" ] || nap 0.3
nap "$sl" || nap 2   # a stop TERMs the children first, then this process: wait here for that TERM
prog 2
echo "end $sc $(ms)" >> "$R/sim/events"
: > "$R/sim/ended.$sc"
[ -n "$kl" ] && kill -9 "$PPID"
# a restore that owned its whole scope says so (core/agent/restore_owner.go)
[ "$rc" != 0 ] || [ -z "${NOWHERE_RESTORE_OWNED:-}" ] || [ -n "$own0" ] || : > "$NOWHERE_RESTORE_OWNED"
exit "$rc"
'

# suite <roamd.sh> <shell> [quiet [<case id>]] -> 0 all ok, 1 a case failed, 2 the harness could not run. With a case id,
# only that case runs (a mutant's named case). When FAILS names a file, every failed check appends its label there.
suite() {
  local f="$1" SH="$2" quiet="${3:-}" only="${4:-}" p=0 x=0 _j1 VDL QN IST KID ACR ACF KSF IEL RTP RMT IN RI R S n PF want vw sc _l2w EL NOID=0 WRONGSH=0 HARN="" HARNN=0 HARN1=""
  say() { [ -n "$quiet" ] || printf '%s\n' "$1"; }
  chk() {
    local l="$1"; shift
    if "$@"; then p=$((p+1)); say "  ok    [$SH] $l"
    else x=$((x+1)); say "  FAIL  [$SH] $l"; [ -z "${FAILS:-}" ] || printf '%s\n' "$l" >> "$FAILS"; fi
  }
  on() { [ -z "$only" ] || [ "$only" = "$1" ]; }   # on <case id>: that case runs
  eqv() { [ "$1" = "$2" ]; }
  absent() { [ ! -e "$1" ]; }
  holds() { [ -f "$1" ] && [ "$(cat "$1")" = "$2" ]; }
  has_log() { local c; c=$(cat "$1" 2>/dev/null); case "$c" in *"$2"*) return 0 ;; esac; return 1; }
  nolog() { ! has_log "$1" "$2"; }
  # nostart_within <polls>: 0 iff no `start` line appears in sim/events within <polls> x 0.05 s, on real sleeps
  nostart_within() {
    local n=0
    while [ "$n" -lt "$1" ]; do
      grep -q '^start ' "$R/sim/events" 2>/dev/null && return 1
      command sleep 0.05; n=$((n+1))
    done
    ! grep -q '^start ' "$R/sim/events" 2>/dev/null
  }
  # ln_of <regex>: the first line number in sim/events matching it, or 0
  ln_of() { local c; c=$(grep -nE -- "$1" "$R/sim/events" 2>/dev/null | head -n 1 | cut -d: -f1); printf '%s' "${c:-0}"; }
  # before <regex a> <regex b>: both present, a's first line before b's
  before() { local a b; a=$(ln_of "$1"); b=$(ln_of "$2"); [ "$a" -gt 0 ] && [ "$b" -gt 0 ] && [ "$a" -lt "$b" ]; }
  ncall() { local c; c=$(grep -cxF -- "call $1" "$R/sim/events" 2>/dev/null); printf '%s' "${c:-0}"; }
  # wof <scope>: the W= value of that scope's start line
  wof() { sed -n "s/^start $1 [0-9]* W=\([^ ]*\) P=.*/\1/p" "$R/sim/events" | head -n 1; }
  pof() { sed -n "s/^start $1 [0-9]* W=[^ ]* P=\(.*\)$/\1/p" "$R/sim/events" | head -n 1; }

  QN=$(fn_of "$f" qn); IST=$(fn_of "$f" in_scope_tokens); KID=$(fn_of "$f" ks_in_dir)
  ACR=$(fn_of "$f" acct_restore); KSF=$(fn_of "$f" keystore_fetch)
  # NWP-20261219-01: lane K's #drm fetch is test-drm-roam.sh's; here it stages nothing and answers 0
  KSF="$KSF
drm_fetch() { return 0; }"
  ACF=$(fn_of "$f" acct_fetch)   # NWP-20261122-21: lane S's #sys restore; absent before it (acct_restore restored itself)
  RTP=$(fn_of "$f" _restore_tail_prog); RMT=$(fn_of "$f" restore_media_tail)
  IEL=$(fn_of "$f" in_lanes_early)   # NWP-20261211-04: absent on origin/main, whose arm never calls it
  [ -n "$IEL" ] || IEL='in_lanes_early() { return 0; }'
  IN=$(arm_of "$f" in)
  for n in QN IST KID ACR KSF RTP RMT; do
    eval "[ -n \"\$$n\" ]" || { echo "EXTRACTION FAILED: a function ($n) not found in $f" >&2; return 2; }
  done
  case "$IN" in *'echo "NEEDKEY" > "$RES"'*'"${name}#de"'*'echo "OK $uid" > "$RES"'*) ;;
    *) echo "EXTRACTION FAILED: the in arm in $f" >&2; return 2 ;; esac
  case "$IEL$IN" in *'"${name}#apps"'*) ;; *) echo "EXTRACTION FAILED: the #apps restore in in_lanes_early or the in arm of $f" >&2; return 2 ;; esac
  case "$IEL$IN" in *'"${name}#media"'*) ;; *) echo "EXTRACTION FAILED: the #media restore in in_lanes_early or the in arm of $f" >&2; return 2 ;; esac
  RI=$(reroot "$IN"); ACR=$(reroot "$ACR"); ACF=$(reroot "$ACF"); IEL=$(reroot "$IEL")
  n=$(printf '%s\n' "$RI" | grep -o '\$ROOT/data/' | grep -c .)
  [ "$n" -ge 5 ] || { echo "RE-ROOT FAILED: the in arm has $n rewritten paths, want >= 5" >&2; return 2; }
  RMT=$(printf '%s\n' "$RMT" | sed '1s/^restore_media_tail() {$/_rmt_real() {/')
  n=$(nleft "$RI$ACR$ACF$KSF$IEL$RMT$RTP")
  [ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: $n absolute /data path(s) left in live code" >&2; return 2; }

  harness_check() {
    local e
    e=$(grep -m1 -E 'not found|unbound variable|parameter not set|syntax error|Syntax error|bad substitution|Bad substitution|BARRIER TIMEOUT' "$1/sim/stderr" 2>/dev/null)
    [ -z "$e" ] || { HARN="$HARN [$e]"; HARNN=$((HARNN+1)); [ -n "$HARN1" ] || HARN1="$e"; }
  }
  idcheck() {
    if [ ! -s "$1/sim/shell.id" ]; then NOID=1
    elif ! idok "$SH" "$1/sim/shell.id"; then WRONGSH=1; fi
  }
  # mkrunner <file> <root> <NOWHERE_DOWNLOAD_WORKERS or "-" for unset>
  mkrunner() {
    {
      printf '%s; printf "%%s|%%s\\n" "$_id" "$_pr" >> %s\n' "$IDPROBE" "$(sq "$2/sim/shell.id")"
      printf '%s\n' "$PRINT_SHIM"
      printf 'set -u\n'
      printf 'ROOT=%s; uid=11; op=in; name=prof; pass=pw; keymode=""; srcunit=""; sesec=""\n' "$(sq "$2")"
      if [ "$3" = - ]; then printf 'unset NOWHERE_DOWNLOAD_WORKERS\n'; else printf 'export NOWHERE_DOWNLOAD_WORKERS=%s\n' "$(sq "$3")"; fi
      cat <<'STUB'
LOG="$ROOT/roam.log"; RES="$ROOT/res"; STATE="$ROOT/state"; USERDIR="$ROOT/data/user/$uid"; AGENT="$ROOT/agent"
KS_IN="$ROOT/data/nowhere/keystore-in"
export NOWHERE_PROGRESS="$STATE/roam.progress"   # exported at the head of the script
rec() { printf 'call %s\n' "$*" >> "$ROOT/sim/events"; }
pw() { printf 'pw-%s\n' "$1"; }   # NWP-20261218-06: carries its value, so the agent stub sees the profile staged, never bare
pwv() { [ -z "$1" ] || pw "$1"; }
# sim/slowms holds lane M between its first stop check and its agent (V4): its first _ms marks sim/m_ms, then waits
# until the vault-failure arm wrote the lane dir's stop file (at most 5 s). NWP-20261224-10: this was a fixed 1 s
# sleep, and on a loaded host the arm wrote the stop after lane M's second check, so the agent ran on (mksh, step 617).
_ms() {
  case "${NOWHERE_PROGRESS:-}" in *.M) if [ -e "$ROOT/sim/slowms" ] && [ ! -e "$ROOT/sim/m_ms" ]; then
    : > "$ROOT/sim/m_ms"; _msw=0
    while [ "$_msw" -lt 100 ] && [ ! -e "${_inlanes:-/nonexistent}/stop" ]; do command sleep 0.05; _msw=$((_msw + 1)); done
  fi ;; esac
  date +%s%3N
}
# NWP-20270108-30: the L7 cases' and J1's records and barriers (see the header). _tj is set by the join alone, in the
# foreground shell, so a non-empty _tj says that the join runs.
_slow() { [ -z "${LANES_SLOW:-}" ] || command sleep "$LANES_SLOW"; }
# _barrier <what> <file>...: wait until every file exists, 400 polls of 0.05 s in all
_barrier() {
  _bwhat="$1"; shift; _bw=0
  for _bf in "$@"; do
    while [ ! -e "$_bf" ]; do
      _bw=$((_bw+1))
      [ "$_bw" -le 400 ] || { echo "BARRIER TIMEOUT: $(cat "$ROOT/sim/id") $_bwhat" >&2; return 1; }
      command sleep 0.05
    done
  done
}
_tlog() {
  _slow
  case "$1" in
    lane-[MAK])   # just before the lane's status write
      [ ! -e "$ROOT/sim/hold.$1" ] || _barrier "$1 waits for the join" "$ROOT/sim/joined" ;;
    in-fg)
      [ ! -e "$ROOT/sim/fg-after-lanes" ] || _barrier "in-fg waits for the lanes' ends" "$_inlanes/M" "$_inlanes/A" "$_inlanes/K"
      [ ! -e "$ROOT/sim/fg-after-tail" ] || _barrier "in-fg waits for lane M's tail" "$ROOT/sim/tail"
      _f1=""; _f4=""; read -r _f1 _f2 _f3 _f4 2>/dev/null < "$NOWHERE_PROGRESS"
      case "$_f1:$_f4" in finishing:*) _f1=2 ;; *:media) _f1=1 ;; *:apps) _f1=3 ;; *:keys) _f1=4 ;; *:vault|*:de|*:sys) _f1=0 ;; *) _f1=none ;; esac
      printf 'fgframe %s\n' "$_f1" >> "$ROOT/sim/events" ;;
  esac
  printf 'TIMING %s %s\n' "$1" "$(( $(_ms) - ${2:-0} ))" >> "$ROOT/sim/tlog"; rec "tlog $1"
}
# the join's relay of a lane frame; NWP-20261216-02: the stage's move
mv() {
  _slow; _f1=""; _f4=""
  case "$*" in
    *"/relay "*) rec relay; [ -z "${_tj:-}" ] || read -r _f1 _f2 _f3 _f4 2>/dev/null < "$2" ;;
    *"/.appcode.stage "*) rec mv-stage ;;
  esac
  command mv "$@" || return $?
  [ -n "$_f1" ] || return 0
  [ "$_f1" != finishing ] || _f4=finishing
  printf 'frame %s %s\n' "${_f4:-none}" "$_f1" >> "$ROOT/sim/events"; : > "$ROOT/sim/joined"
}
wait() { [ -z "${_tj:-}" ] || : > "$ROOT/sim/joined"; command wait "$@"; }
od_fetch_data() { return 0; }; od_listed() { return 1; }; od_block_app() { return 0; }; od_unblock_app() { :; }; od_pending_clear() { :; }; od_block_installed() { :; }; od_shipped_prep() { return 0; }; od_park_var() { :; }; od_unf_path() { echo "$STATE/odfetch.$1/unfetched.$2"; }
_pc() { _PC=""; }   # NWP-20261224-10: the processes count reads nothing here
_sum0=0; _sumt=0; _sum0p=""; _sump=""; _se_v=""; _fh_v=""   # set above the `in` arm in the script
acct_mark_file() { return 1; }
sleep() {
  _slow
  [ -z "${_tj:-}" ] || [ "$1" != 0.2 ] || echo tick >> "$ROOT/sim/events"
  if [ -e "$ROOT/sim/realsleep" ]; then command sleep "$1"; else command sleep 0.05; fi
}
for t in usb_host remap_media_db insert_deferred_media remap_tree reown_ext_appdata keystore_push uiderrors_floor_take _ssum rec_base_call rec_base_sms rec_base_contact rec_base_event; do
  eval "$t() { :; }"
done
for t in relabel_launcher rescan_media ks_signin_reset keystore_restore tz_surface sroam_surface \
         hold_ondemand od_parked_report reap_stale_ondemand reap_orphan_provisioned uiderrors_floor_commit stop_mediad; do
  eval "$t() { rec $t; }"
done
# L7c: lane M starts its tail only once lanes A and K ended. L7d: sim/tail says that the tail's frames are written.
restore_media_tail() {
  rec restore_media_tail
  [ ! -e "$ROOT/sim/tail-after-AK" ] || _barrier "lane M's tail waits for lanes A and K" "$_inlanes/A" "$_inlanes/K"
  _rmt_real "$@"
  : > "$ROOT/sim/tail"
}
remap_per_pkg() { case "$1" in *user_de*) rec remap_per_pkg de ${2:+"$2"} ;; *) rec remap_per_pkg ce ${2:+"$2"} ;; esac; }   # $2: owned (NWP-20261122-21)
bt_reset() { rec bt_reset; BT_RESTORED=0; return 0; }
restorecon() { :; }
mkdir() { case "$*" in *in-lanes.*) [ -e "$ROOT/sim/nolanedir" ] && return 1 ;; esac; command mkdir "$@"; }
STUB
      printf '%s\n' "$QN" "$IST" "$KID" "$ACR" "$ACF" "$KSF" "$IEL" "$RTP" "$RMT"
      printf 'case "$op" in\n%s\nesac\n' "$RI"
    } > "$1"
  }
  # mkroot <media dir 0|1> <case lines>: the case root; user 11's DE dir, its media dir (1), both chooser files dirs
  mkroot() {
    R=$(mktemp -d -p "$W"); S="$R/state"
    mkdir -p "$R/sim" "$S" "$R/data/nowhere" "$R/data/user/11/com.nowhere.chooser/files" \
      "$R/data/user/0/com.nowhere.chooser/files" "$R/data/system/users/11" "$R/data/user_de/11"
    [ "$1" = 1 ] && mkdir -p "$R/data/media/11"
    : > "$R/sim/events"; : > "$R/sim/pids"
    printf '%s\n' "$2" > "$R/sim/case"
    printf '%s' "$AGENT_SRC" > "$R/agent"; chmod +x "$R/agent"
    return 0
  }
  # run_in [<NOWHERE_DOWNLOAD_WORKERS>]: EL is the runner's wall in ms. Bounded at RUN_LIMIT seconds (8); then every pid
  # an agent stub recorded (and its children) is killed, so no case leaves a process behind. Where sim/id names the case
  # (the L7 cases and J1, by barriers()), a runner that `timeout` ended is a harness error.
  run_in() {
    local t0 t1 q trc
    mkrunner "$R/sim/run.sh" "$R" "${1:--}"
    t0=$(date +%s%3N)
    timeout -k 1 "${RUN_LIMIT:-8}" "$SH" "$R/sim/run.sh" >/dev/null 2>>"$R/sim/stderr"; trc=$?
    t1=$(date +%s%3N); EL=$((t1 - t0))
    case "$trc" in 124|137) [ ! -e "$R/sim/id" ] || echo "BARRIER TIMEOUT: $(cat "$R/sim/id") the runner's ${RUN_LIMIT:-8} s limit" >> "$R/sim/stderr" ;; esac
    # NWP-20261130-23: ALIVE_WAIT=<polls> lets a TERMed agent finish exiting (up to <polls> x 0.05 s) before the count.
    # V4 sets it: the lane TERMs its own agent, which on a loaded host was still on its way out at the instant of a
    # single count (pci-r1129e step 613, and the stress run of this slice), though nothing runs on. An agent that was
    # never stopped (E7: SL_media=30) is still alive after it, so the count stays a real check.
    q=0; while [ "$q" -lt "${ALIVE_WAIT:-0}" ] && [ "$(alive)" != 0 ]; do command sleep 0.05; q=$((q+1)); done
    alive > "$R/sim/alive"
    reap_stubs
    harness_check "$R"
    idcheck "$R"
  }
  # barriers <case id> <flag>...: name the case for its barriers and turn them on (files under sim/, read by the stubs)
  barriers() { local b; printf '%s\n' "$1" > "$R/sim/id"; shift; for b in "$@"; do : > "$R/sim/$b"; done; }
  # qstop: how a mutant's run of an L7 case or of J1 ends. 0: go on. 2: a harness error, before any failed check, so a
  # barrier that ran out never convicts; its text goes to FAILS. 1: a check failed. A plain run always goes on.
  qstop() {
    [ -n "$quiet" ] || return 0
    [ -z "$HARN" ] || { [ -z "${FAILS:-}" ] || printf 'HARNESS ERROR: %s\n' "$HARN1" >> "$FAILS"; return 2; }
    [ "$x" = 0 ]
  }
  # alive: the agent stubs (and their sleeps) still running
  alive() { local q n=0; while read -r q; do kill -0 "$q" 2>/dev/null && n=$((n+1)); done < "$R/sim/pids"; printf '%s' "$n"; }
  reap_stubs() {
    local q
    [ "$(alive)" = 0 ] && return 0
    command sleep 0.2
    while read -r q; do pkill -KILL -P "$q" 2>/dev/null; kill -KILL "$q" 2>/dev/null; done < "$R/sim/pids"
    command sleep 0.2
  }
  lanes_gone() {
    [ -z "$(ls -A "$S" | grep -E '^in-lanes|^roam\.progress\.')" ]
  }
  landed() {
    chk "$1 the reply is OK 11" holds "$R/res" "OK 11"
    chk "$1 the IN line names ($2)" has_log "$R/roam.log" "IN \"prof\" -> user 11 ($2)"
  }
  blank() {
    chk "$1 the reply is exactly BLANK NET" holds "$R/res" "BLANK NET"
    chk "$1 the BLANK NET line names $2" has_log "$R/roam.log" "IN \"prof\" BLANK NET (the $2 restore could not reach the store)"
    chk "$1 no landing step (ks_signin_reset, keystore_restore, stop_mediad)" \
      eval '[ "$(ncall ks_signin_reset)$(ncall keystore_restore)$(ncall stop_mediad)" = 000 ]'
    chk "$1 no rescan" eqv "$(ncall rescan_media)" 0
    chk "$1 no .appcode left" absent "$R/$APPCODE_REL"
    chk "$1 no .appcode.stage left" absent "$R/$STAGE_REL"
    chk "$1 no account hold left" absent "$R/data/nowhere/acct-hold-11"
    chk "$1 no keystore-in/11.pre left" absent "$R/data/nowhere/keystore-in/11.pre"
    chk "$1 no lane dir and no lane progress file left" lanes_gone
  }

  PF=$(mktemp -p "$W") || return 2
  mkrunner "$PF" "$W" -
  if ! "$SH" -n "$PF" 2>/dev/null; then
    command rm -f "$PF"; chk "THE ARM DOES NOT PARSE under $SH" false; return 1
  fi
  command rm -f "$PF"

  if on L1; then
    say "== L1: all 0 -> #media and #keys start beside the vault, #apps, #de and #sys once it landed; the lanes overlap #de =="
    mkroot 1 'SL_vault=0.3; SL_de=0.8; SL_sys=0.1; SL_media=1.0; SL_apps=0.3; SL_keys=1.0'; run_in
    chk "L1 the #media and #keys starts precede the vault's end (NWP-20261211-04)" \
      eval 'before "^start media " "^end vault " && before "^start keys " "^end vault "'
    chk "L1 the #apps start precedes the vault's end (lane A beside the vault, NWP-20261216-02)" before "^start apps " "^end vault "
    chk "L1 the #de and #sys starts precede the vault's end (lanes D and S, NWP-20261122-21)" \
      eval 'before "^start de " "^end vault " && before "^start sys " "^end vault "'
    chk "L1 exactly one #sys restore (acct_restore read lane S's status, it did not fetch again)" \
      eqv "$(grep -c '^start sys ' "$R/sim/events")" 1
    chk "L1 the CE reown is told owned (the vault left its ce-owned marker)" eqv "$(ncall 'remap_per_pkg ce owned')" 1
    chk "L1 the DE reown is told owned (lane D's restore left its de-owned marker)" eqv "$(ncall 'remap_per_pkg de owned')" 1
    chk "L1 the #media, #apps and #keys starts precede the #de end" \
      eval 'before "^start media " "^end de " && before "^start apps " "^end de " && before "^start keys " "^end de "'
    chk "L1 the #de start precedes the #media, #apps and #keys ends (they overlap)" \
      eval 'before "^start de " "^end media " && before "^start de " "^end apps " && before "^start de " "^end keys "'
    chk "L1 reown-de after the #de end" before "^end de " "^call remap_per_pkg de( owned)?$"
    chk "L1 restore_media_tail after the #media end" before "^end media " "^call restore_media_tail$"
    landed L1 '+de +media'
    chk "L1 one rescan, after the lanes' join" eqv "$(ncall rescan_media)" 1
    chk "L1 one TIMING in-lanes line" eqv "$(grep -c '^TIMING in-lanes ' "$R/sim/tlog" 2>/dev/null)" 1
    chk "L1 the #apps set stays for the gate" eval '[ -f "$R/$APPCODE_REL/manifest.tsv" ]'
    chk "L1 exactly one move of the stage onto .appcode, after the vault's end (NWP-20261216-02)" \
      eval '[ "$(ncall mv-stage)" = 1 ] && before "^end vault " "^call mv-stage$"'
    chk "L1 no .appcode.stage left" absent "$R/$STAGE_REL"
    chk "L1 no lane dir and no lane progress file left" lanes_gone
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  say ""
  if on L2; then
    say "== L2: one download budget; each lane its own progress file =="
    for _l2w in - 8; do
      mkroot 1 'SL_de=0.2; SL_media=0.1'; run_in "$_l2w"
      if [ "$_l2w" = - ]; then want=6; vw=24; else want=2; vw=8; fi
      chk "L2 ($_l2w) the vault's W is the whole budget (NWP-20261122-21) ('$vw', got '$(wof vault)')" eqv "$(wof vault)" "$vw"
      for sc in de sys media apps keys; do
        chk "L2 ($_l2w) the #$sc restore's W is $want (got '$(wof $sc)')" eqv "$(wof $sc)" "$want"
      done
      chk "L2 ($_l2w) the vault's P is NOWHERE_PROGRESS" eqv "$(pof vault)" "$S/roam.progress"
      chk "L2 ($_l2w) lane M's P ends in .M, A's in .A, K's in .K" \
        eval '[ "$(pof media)" = "$S/roam.progress.M" ] && [ "$(pof apps)" = "$S/roam.progress.A" ] && [ "$(pof keys)" = "$S/roam.progress.K" ]'
      chk "L2 ($_l2w) lane D's P ends in .D, S's in .S (NWP-20261122-21)" \
        eval '[ "$(pof de)" = "$S/roam.progress.D" ] && [ "$(pof sys)" = "$S/roam.progress.S" ]'
      command rm -rf "$R"
    done
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
  fi

  say ""
  # NWP-20261122-21: lane D (#de) starts beside the vault and reads the keep list only once the vault said it is final
  if on LD1; then
    say "== LD1: lane D starts beside the vault; its keep-list read waits for the vault's keep-ready signal =="
    mkroot 1 'SL1_vault=0.5; SL_vault=0.5; SL_de=0.1'; run_in
    chk "LD1 the #de start precedes the vault's keep-ready signal (lane D beside the vault)" before "^start de " "^keepready vault "
    chk "LD1 the #de keep-list read follows the vault's keep-ready signal" before "^keepready vault " "^keepread de "
    chk "LD1 the #de keep-list read precedes the vault's end (the vault's signal ended the wait)" before "^keepread de " "^end vault "
    chk "LD1 no keep wait ran out" eqv "$(ln_of '^keepwait-timeout ')" 0
    landed LD1 '+de +media'
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi
  if on LD2; then
    say "== LD2: the vault never signals: the arm's keep-ready at the vault's landing ends lane D's wait =="
    mkroot 1 'NOSIG_vault=1; SL_vault=0.5; SL_de=0.1'; run_in
    chk "LD2 the vault sent no keep-ready signal" eqv "$(ln_of '^keepready vault ')" 0
    chk "LD2 the #de keep-list read follows the vault's end" before "^end vault " "^keepread de "
    chk "LD2 no keep wait ran out" eqv "$(ln_of '^keepwait-timeout ')" 0
    landed LD2 '+de +media'
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi
  # NWP-20261122-21: lane S (#sys) fetches beside the vault; acct_restore reads its status
  if on LS1; then
    say "== LS1: lane S's #sys exits 5 -> BLANK NET (sys), from the status acct_restore read =="
    mkroot 1 'RC_sys=5'; run_in
    blank LS1 sys
    chk "LS1 exactly one #sys restore" eqv "$(grep -c '^start sys ' "$R/sim/events")" 1
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi
  if on LO; then
    say "== LO: no owned marker from the vault or lane D: both reowns run whole =="
    mkroot 1 'OWN0_vault=1; OWN0_de=1'; run_in
    chk "LO the CE reown runs whole (not owned)" eval '[ "$(ncall "remap_per_pkg ce")" = 1 ] && [ "$(ncall "remap_per_pkg ce owned")" = 0 ]'
    chk "LO the DE reown runs whole (not owned)" eval '[ "$(ncall "remap_per_pkg de")" = 1 ] && [ "$(ncall "remap_per_pkg de owned")" = 0 ]'
    landed LO '+de +media'
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  say ""
  if on L3; then
    say "== L3: #de 5 and #apps 5 -> BLANK NET (de) =="
    mkroot 1 'RC_de=5; RC_apps=5'; run_in
    blank L3 de
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi
  if on L3b; then
    say "== L3b: #de 5 and #apps 0 -> BLANK NET (de), and lane A's set is removed =="
    mkroot 1 'RC_de=5'; run_in
    blank L3b de
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  say ""
  if on L4; then
    say "== L4: #keys 5 only -> BLANK NET (keys) =="
    mkroot 1 'RC_keys=5'; run_in
    blank L4 keys
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  say ""
  if on L5; then
    say "== L5: #media 1 lands as today, no rescan =="
    mkroot 1 'RC_media=1; SL_de=0.3'; run_in
    landed L5 '+de !media(rc=1)'
    chk "L5 no rescan" eqv "$(ncall rescan_media)" 0
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi
  if on L5b; then
    say "== L5b: no media dir -> the media token is -media =="
    mkroot 0 ''; run_in
    landed L5b '+de -media'
    chk "L5b no #media restore ran" eqv "$(ln_of '^start media ')" 0
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  say ""
  if on L6; then
    say "== L6: lane M dies before its status file: read as 1, never 0 =="
    mkroot 1 'KILL_media=1'; run_in
    landed L6 '+de !media(rc=1)'
    chk "L6 no rescan" eqv "$(ncall rescan_media)" 0
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  say ""
  # L7: the labels the join puts on the SHARED file. Rank: vault, de, sys 0; media 1; finishing 2; apps 3; keys 4; any
  # other x. RK: the rank at in-fg, then every frame's. FO: the frames' first occurrences.
  # l7 <case id> <all|none> <barrier flag>...: all, every label shows in order; none, no lane label at all
  l7() {
    local id="$1" mode="$2" RK FO GAPS; shift 2
    mkroot 1 ''; barriers "$id" "$@"
    RUN_LIMIT=45 run_in
    RK=$(awk '$1 == "fgframe" { printf "%s", $2 }
      $1 == "frame" { r = "x"; if ($2 == "media") r = 1; if ($2 == "finishing") r = 2; if ($2 == "apps") r = 3; if ($2 == "keys") r = 4; printf "%s", r }' "$R/sim/events")
    FO=$(printf '%s\n' "${RK#?}" | awk '{ for (i = 1; i <= length($0); i++) { c = substr($0, i, 1); if (!(c in s)) { s[c] = 1; printf "%s", c } } }')
    if [ "$mode" = all ]; then
      chk "$id the reader saw the foreground, then media, finishing, appcode and keys (ranks '$RK')" \
        eval '[ "${RK%"${RK#?}"}" = 0 ] && [ "$FO" = 1234 ]'
      chk "$id each lane's label is its own phase (media, appcode)" \
        eval '[ "$(sed -n "s/^frame media //p" "$R/sim/events" | sort -u)" = media ] && [ "$(sed -n "s/^frame apps //p" "$R/sim/events" | sort -u)" = appcode ]'
    else
      chk "$id the foreground's label is up at in-fg and the join relays no ended lane's frame (ranks '$RK')" eqv "$RK" 0
    fi
    chk "$id never an earlier label after a later one (ranks '$RK')" \
      eval 'printf "%s\n" "$RK" | awk "{for(i=2;i<=length(\$0);i++) if (substr(\$0,i,1) < substr(\$0,i-1,1)) exit 1}"'
    if [ "$id" = L7c ]; then
      # the ticks from each source's first frame to the next source's, and from the last one's to the end of the join
      GAPS=$(awk '$0 == "tick" { t++ }
        ($1 == "frame" && !($2 in s)) || $0 == "call tlog in-join" { s[$2] = 1; if (n++) printf "%s%d", (n > 2 ? " " : ""), t - p; p = t }
        $0 == "call tlog in-join" { exit }' "$R/sim/events")
      chk "$id an ended lane's frame is held for 3 ticks (media, finishing, appcode, keys: '$GAPS')" \
        eval 'printf "%s\n" "$GAPS" | awk "NF != 4 { exit 1 } { for (i = 1; i <= 4; i++) if (\$i < 3) exit 1 }"'
    fi
    landed "$id" '+de +media'
    chk "$id no lane dir and no lane progress file left" lanes_gone
    command rm -rf "$R"
  }
  say ""
  if on L7; then
    say "== L7: the lanes still run when the foreground ends; each label shows, in order =="
    l7 L7 all hold.lane-M hold.lane-A hold.lane-K
    qstop || return $?
  fi
  if on L7b; then
    say "== L7b: every lane ended before the join; no lane label shows, and the bar never steps back =="
    l7 L7b none fg-after-lanes
    qstop || return $?
  fi
  if on L7c; then
    say "== L7c: all lanes still run at the join; #apps and #keys end while #media is relayed; each label is still held =="
    l7 L7c all hold.lane-A hold.lane-K tail-after-AK
    qstop || return $?
  fi
  if on L7d; then
    say "== L7d: lane M runs at the join with both its #media frame and its tail's frame written; each label shows =="
    l7 L7d all hold.lane-M hold.lane-A hold.lane-K fg-after-tail
    qstop || return $?
  fi
  if on J1; then
    say "== J1: every lane ends before the join: the join relays nothing =="
    mkroot 1 ''; : > "$R/sim/realsleep"; barriers J1 fg-after-lanes; RUN_LIMIT=45 run_in
    chk "J1 each lane's TIMING (lane-M, lane-A, lane-K) precedes the foreground's in-fg" \
      eval 'before "^call tlog lane-M$" "^call tlog in-fg$" && before "^call tlog lane-A$" "^call tlog in-fg$" && before "^call tlog lane-K$" "^call tlog in-fg$"'
    # only the relays after the foreground's in-fg are the join's: the #de wait relays lane D's frames before it (NWP-20261122-21)
    _j1=$(awk '$0 == "call tlog in-fg" { f = 1 } f && $0 == "call relay" { n++ } END { print n + 0 }' "$R/sim/events")
    chk "J1 the join relayed no lane frame (relays after in-fg: $_j1)" eqv "$_j1" 0
    _j1=$(grep '^TIMING in-join ' "$R/sim/tlog" 2>/dev/null)
    chk "J1 exactly one TIMING in-join, a number ('$_j1')" \
      eval '[ "$(printf "%s\n" "$_j1" | grep -c .)" = 1 ] && case "${_j1#TIMING in-join }" in ""|*[!0-9]*) false ;; *) true ;; esac'
    landed J1 '+de +media'
    chk "J1 no lane dir and no lane progress file left" lanes_gone
    qstop || return $?
    command rm -rf "$R"
  fi

  # plant_appcode: a set in user 0's .appcode that this sign-in must leave alone; appcode_kept: it is still there, as planted
  plant_appcode() { mkdir -p "$R/$APPCODE_REL/held.app"; echo planted > "$R/$APPCODE_REL/manifest.tsv"; echo apk > "$R/$APPCODE_REL/held.app/base.apk"; }
  appcode_kept() { holds "$R/$APPCODE_REL/manifest.tsv" planted && holds "$R/$APPCODE_REL/held.app/base.apk" apk && [ "$(ls -A "$R/$APPCODE_REL" | wc -l)" = 2 ] && [ "$(ls -A "$R/$APPCODE_REL/held.app")" = base.apk ]; }
  say ""
  if on L8; then
    say "== L8: the lane dir cannot be made: no lane runs; a previous sign-in's .pre and stage go, .appcode stays =="
    mkroot 1 ''; : > "$R/sim/nolanedir"; plant_appcode
    mkdir -p "$R/$STAGE_REL/old.app" "$R/data/nowhere/keystore-in/11.pre"
    echo stale > "$R/$STAGE_REL/manifest.tsv"; : > "$R/data/nowhere/keystore-in/11.pre/x.keys"
    run_in
    landed L8 '+de !media(rc=1)'
    chk "L8 the log says no lane started" has_log "$R/roam.log" "IN restore lanes NOT started: no lane dir (user 11)"
    chk "L8 no lane restore ran (#media, #apps, #keys)" \
      eval '[ "$(ln_of "^start media ")$(ln_of "^start apps ")$(ln_of "^start keys ")" = 000 ]'
    chk "L8 the planted .appcode stays byte for byte (no #apps restore ran, NWP-20261216-02)" appcode_kept
    chk "L8 the stale .appcode.stage is removed" absent "$R/$STAGE_REL"
    chk "L8 no move of a stage" eqv "$(ncall mv-stage)" 0
    chk "L8 the stale keystore-in/11.pre is removed" absent "$R/data/nowhere/keystore-in/11.pre"
    chk "L8 no lane dir and no lane progress file left" lanes_gone
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi
  # NWP-20261216-02: a landed sign-in whose lane A failed, or ended 0 with no manifest, leaves .appcode as it was
  if on L9; then
    say "== L9: #apps exits 1: the sign-in lands, .appcode stays byte for byte, no stage =="
    mkroot 1 'RC_apps=1'; plant_appcode; run_in
    landed L9 '+de +media'
    chk "L9 the planted .appcode stays byte for byte" appcode_kept
    chk "L9 no .appcode.stage left" absent "$R/$STAGE_REL"
    chk "L9 no move of the stage" eqv "$(ncall mv-stage)" 0
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi
  if on L10; then
    say "== L10: #apps exits 0 with no manifest.tsv: the sign-in lands, .appcode stays byte for byte, no stage =="
    mkroot 1 'NOMAN_apps=1'; plant_appcode; run_in
    landed L10 '+de +media'
    chk "L10 the planted .appcode stays byte for byte" appcode_kept
    chk "L10 no .appcode.stage left" absent "$R/$STAGE_REL"
    chk "L10 no move of the stage" eqv "$(ncall mv-stage)" 0
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  say ""
  # NWP-20261211-04: a vault that fails stops lanes M and K and removes what they staged; lane A never starts.
  # (Superseded by NWP-20261216-02: "lane A never starts" -- it starts beside the vault, is stopped too, and its stage goes.)
  # vfail <id> <reply>: the checks every failed-vault case shares
  vfail() {
    chk "$1 the reply is exactly $2" holds "$R/res" "$2"
    chk "$1 the reply came within 5 s (${EL} ms)" eval '[ "$EL" -lt 5000 ]'
    chk "$1 the #media and #keys agents got TERM" \
      eval '[ "$(grep -cx "term media" "$R/sim/events")" -ge 1 ] && [ "$(grep -cx "term keys" "$R/sim/events")" -ge 1 ]'
    chk "$1 no keystore-in/11.pre left" absent "$R/data/nowhere/keystore-in/11.pre"
    chk "$1 no lane dir and no lane progress file left" lanes_gone
    chk "$1 the planted .appcode set survives untouched" appcode_kept
    # (Superseded by NWP-20261122-21: "no #apps, #de or #sys restore" -- #de and #sys start beside the vault by design;
    # the checks below say they were stopped and what lane S staged is gone.)
    # (Superseded by NWP-20261216-02: "no #apps restore" -- lane A starts beside the vault; it is stopped, its stage goes.)
    chk "$1 no landing step and no move of the stage" \
      eval '[ "$(ncall ks_signin_reset)$(ncall keystore_restore)$(ncall stop_mediad)$(ncall mv-stage)" = 0000 ]'
    chk "$1 the #apps agent got TERM (lane A stopped)" eval '[ "$(grep -cx "term apps" "$R/sim/events")" -ge 1 ]'
    chk "$1 no .appcode.stage left (what lane A staged)" absent "$R/$STAGE_REL"
    chk "$1 the #de and #sys agents got TERM (lanes D and S stopped)" \
      eval '[ "$(grep -cx "term de" "$R/sim/events")" -ge 1 ] && [ "$(grep -cx "term sys" "$R/sim/events")" -ge 1 ]'
    chk "$1 no acct-hold-11 left (what lane S staged)" absent "$R/data/nowhere/acct-hold-11"
    chk "$1 no reown ran" eval '[ "$(grep -c "^call remap_per_pkg " "$R/sim/events")" = 0 ]'
  }
  # the #de and #sys stubs (lanes D and S, NWP-20261122-21) download for 30 s beside #media and #keys
  VDL='WAITF_vault="started.media started.keys started.de started.sys started.apps"; SL_media=30; SL_keys=30; SL_de=30; SL_sys=30; SL_apps=30'
  if on V1; then
    say "== V1: the vault exits 1 while #media, #keys, #de and #sys download: all stop, BLANK at once =="
    mkroot 1 "RC_vault=1; $VDL"; plant_appcode; run_in
    vfail V1 BLANK
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi
  if on V2; then
    say "== V2: the vault exits 5 while #media, #keys, #de and #sys download: BLANK NET, the same stops =="
    mkroot 1 "RC_vault=5; $VDL"; plant_appcode; run_in
    vfail V2 "BLANK NET"
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  if on V3; then
    say "== V3: a key-enrolled profile with no key (NEEDKEY) starts no restore =="
    mkroot 1 'RC_fido2=0'; run_in
    chk "V3 the reply is NEEDKEY" holds "$R/res" NEEDKEY
    # NWP-20261130-23: a restore started in the background writes its `start` line when its process gets there, not
    # when the arm returns, so V3 watches sim/events for 2 s instead of reading it once: on a loaded host the single
    # read came first and N2 (a lane started before the key guards) went unconvicted (pci-r1129c, 2026-11-29).
    chk "V3 no restore started at all" nostart_within 40
    chk "V3 no lane dir and no lane progress file left" lanes_gone
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  if on V4; then
    say "== V4: the vault exits 1 before lane M wrote its pid: the lane stops its own agent =="
    mkroot 1 'RC_vault=1; WAITF_vault="m_ms"; SL_media=30'; : > "$R/sim/slowms"; ALIVE_WAIT=40 run_in
    chk "V4 lane M passed its first stop check before the vault failed" eval '[ -e "$R/sim/m_ms" ]'
    chk "V4 the reply is exactly BLANK" holds "$R/res" BLANK
    chk "V4 the reply came within 5 s (${EL} ms)" eval '[ "$EL" -lt 5000 ]'
    chk "V4 no agent was left running when the arm ended" eval '[ "$(cat "$R/sim/alive" 2>/dev/null)" = 0 ]'
    chk "V4 no lane dir and no lane progress file left" lanes_gone
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  if on V5; then
    say "== V5: all 0: OK and one TIMING in-vault line =="
    mkroot 1 ''; run_in
    landed V5 '+de +media'
    chk "V5 exactly one TIMING in-vault line" eqv "$(grep -c '^TIMING in-vault ' "$R/sim/tlog" 2>/dev/null)" 1
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  if on V6; then
    say "== V6: no lane dir and the vault exits 1: user 0's .appcode is left alone =="
    mkroot 1 'RC_vault=1'; : > "$R/sim/nolanedir"; plant_appcode
    mkdir -p "$R/data/nowhere/keystore-in/11.pre"; : > "$R/data/nowhere/keystore-in/11.pre/x.keys"
    run_in
    chk "V6 the reply is exactly BLANK" holds "$R/res" BLANK
    chk "V6 the planted .appcode set survives untouched" appcode_kept
    chk "V6 no keystore-in/11.pre left" absent "$R/data/nowhere/keystore-in/11.pre"
    chk "V6 no lane dir and no lane progress file left" lanes_gone
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  # NWP-20261216-02: lane A ended with a whole set in its stage before the vault failed
  if on V7; then
    say "== V7: lane A ended with a whole set, then the vault exits 1: .appcode stays byte for byte, no stage =="
    mkroot 1 'RC_vault=1; WAITF_vault="ended.apps"'; plant_appcode; run_in
    chk "V7 lane A's agent ended before the vault's" before "^end apps " "^end vault "
    chk "V7 the reply is exactly BLANK" holds "$R/res" BLANK
    chk "V7 the planted .appcode set survives untouched" appcode_kept
    chk "V7 no .appcode.stage left" absent "$R/$STAGE_REL"
    chk "V7 no move of the stage" eqv "$(ncall mv-stage)" 0
    chk "V7 no lane dir and no lane progress file left" lanes_gone
    [ -n "$quiet" ] && [ "$x" != 0 ] && return 1
    command rm -rf "$R"
  fi

  say ""
  chk "the harness ran clean (no undefined function, unbound variable or parse error)" eqv "$HARN" ""
  if [ "$NOID" = 1 ]; then echo "HARNESS ERROR: a runner left no identity: $SH did not launch it" >&2; return 2; fi
  if [ -n "$HARN" ]; then echo "HARNESS ERROR: a runner under $SH failed at run time, in $HARNN case(s); the first: $HARN1" >&2; return 2; fi
  chk "identity: every case ran under $SH" eqv "$WRONGSH" 0
  say "  -- [$SH] $p passed, $x failed"
  [ "$x" = 0 ]
}

echo "the sign-in's restore lanes: $SUT"
echo "shells:$SHELLS"
echo "sh identity: $REF_SH"
rc=0
for s in $SHELLS; do
  suite "$SUT" "$s"; r=$?
  if [ "$r" = 2 ]; then rc=2; elif [ "$r" != 0 ] && [ "$rc" = 0 ]; then rc=1; fi
done
if [ "$MUTATE" = no ]; then exit "$rc"; fi
[ "$rc" = 0 ] || exit "$rc"

# --- mutants ------------------------------------------------------------------------------------------------
# Each is one exact-text transform of roamd (python, bytes); one that changes nothing, or matches other than once, is a
# failure of the suite. A mutant is CONVICTED only by a failing check under EACH shell; a harness error never convicts.
mutate_to() {
  python3 - "$1" "$SUT" "$2" <<'PY'
import sys
m, src, dst = sys.argv[1:]
s = open(src).read()
LM = '    } &\n    _mpid=$!\n'
LA = '    } &\n    _apid=$!\n'
LK = '    } &\n    _kpid=$!\n'
# NWP-20261211-04: lane K's block in in_lanes_early, lane A's at the vault's landing
KBLK = ('    {   # lane K: #keys -> keystore-in/<uid>.pre\n'
        '      NOWHERE_PROGRESS="${NOWHERE_PROGRESS:+$NOWHERE_PROGRESS.K}"\n'
        '      keystore_fetch; _ksrc=$?\n'
        # NWP-20261219-01: the #drm fetch beside #keys is part of lane K's block, so E1 moves both
        '      # NWP-20261219-01: #drm -> $DRM_IN_ROOT/<uid>, after #keys, with its rules: either fetch\'s exit 5 is the lane\'s.\n'
        '      if [ "$_ksrc" = 0 ]; then drm_fetch; _dfrc=$?; [ "$_dfrc" = 0 ] || _ksrc=$_dfrc; fi\n'
        '      _tlog lane-K "$_tlanes"   # NWP-20261211-05: lane K\'s wall\n'
        '      echo "$_ksrc" > "$_inlanes/K"\n'
        '    } &\n    _kpid=$!\n')
a0 = s.index('    # App CODE restore (#200)')
ABLK = s[a0:s.index(LA, a0) + len(LA)]
VLAND = '      _tlog in-vault "$_tv"   # NWP-20261211-04: the vault restore\'s wall, from its start to here\n'
ACHOWN = '        _tlog appcode-chown "$_tt"\n'
PUBIF = '      if [ "$_aprc" = 0 ] && [ -f "$APPCODE_STAGE/manifest.tsv" ] && [ ! -e "$_inlanes/stop" ]; then\n        rm -rf "$APPCODE" 2>> "$LOG"\n'
LFAILRM = '        rm -rf "$APPCODE_STAGE"\n'
JOINRM = '      rm -rf "$APPCODE_STAGE" 2>> "$LOG"\n'
VFAILRM = '      rm -rf "$APPCODE_STAGE" 2>> "$LOG"   # NWP-20261216-02: what lane A staged, after its wait; .appcode stays as it was\n'
VERDICT = ('      if [ "$_derc" = 5 ]; then _innet=de\n'
           '      elif [ "${_acrc:-}" = 5 ]; then _innet=sys\n'
           '      elif [ "$_mdrc" = 5 ]; then _innet=media\n'
           '      elif [ "$_aprc" = 5 ]; then _innet=apps\n'
           '      elif [ "$_ksrc" = 5 ]; then _innet=keys\n')
REVERSED = ('      if [ "$_ksrc" = 5 ]; then _innet=keys\n'
            '      elif [ "$_aprc" = 5 ]; then _innet=apps\n'
            '      elif [ "$_mdrc" = 5 ]; then _innet=media\n'
            '      elif [ "${_acrc:-}" = 5 ]; then _innet=sys\n'
            '      elif [ "$_derc" = 5 ]; then _innet=de\n')
RESCAN = ('      if [ -z "$_innet" ] && [ "$_mdrc" = 0 ]; then\n'
          '        rescan_media "$uid"   # NWP-20261113-45: the provider scanned before this restore; ask it to index what landed\n'
          '      fi\n')
R = {
  'N1': [(LM, '        }\n        _mpid=""\n'), (LA, '        }\n        _apid=""\n'), (LK, '        }\n        _kpid=""\n')],
  'N2': [('    _ceok=""; _innet=""; _cerp=""\n', '    _ceok=""; _innet=""; _cerp=""\n    { keystore_fetch; } >/dev/null 2>&1 &\n')],
  'N3': [('  _inshare=$(( _inw / 4 ))\n', '  _inshare=$_inw\n')],
  'N4': [('      NOWHERE_PROGRESS="${NOWHERE_PROGRESS:+$NOWHERE_PROGRESS.M}"\n', '      :\n')],
  'N5': [(VERDICT, REVERSED)],
  'N6': [('      rm -rf "$APPCODE" "$APPCODE_STAGE" "$_inlanes" 2>> "$LOG"\n', '      rm -rf "$APPCODE_STAGE" "$_inlanes" 2>> "$LOG"\n')],
  'N7': [('      _mdrc=1; _aprc=1; _ksrc=1\n', '      _mdrc=0; _aprc=0; _ksrc=0\n')],
  'N8': [('      if [ -f "$_inlanes/M" ]; then read -r _mdrc < "$_inlanes/M" || _mdrc=1; fi\n', '')],
  'N9': [(RESCAN, ''), (LM, LM + '        rescan_media "$uid"\n')],
  'N10': [('      for _ln in M T A K; do\n', '      for _ln in M T A K M; do\n')],
  'N11': [('            [ "$_lk" -ge 3 ] && break   # shown for 0.6 s: the daemon has read it\n', '            break\n')],
  'N12': [('      NOWHERE_PROGRESS="${_inpb:+$_inpb.T}"   # the tail\'s "finishing" lines: its own file, read by the join as T\n', '')],
  # (Superseded by NWP-20261216-02: N13 also dropped the no-lane-dir rm of .appcode, which is gone by design.)
  'N13': [('    if _inksd=$(ks_in_dir); then rm -rf "$_inksd.pre" 2>> "$LOG"; fi\n', '')],
  # NWP-20261211-04
  # (Superseded by NWP-20261216-02: "(LA, LA + KBLK)" -- lane A is in in_lanes_early too, so E1 puts lane K at the vault's landing.)
  'E1': [(KBLK, ''), (VLAND, VLAND + KBLK)],
  # (Superseded by NWP-20261216-02: E2 was "lane A starts beside the vault", which is now the code; E2 is the move back.)
  'E2': [(ABLK, ''), (VLAND, VLAND + ABLK)],
  # NWP-20261216-02: lane A's stage
  'P1': [(ACHOWN, ACHOWN + '        rm -rf "$APPCODE"; mv "$APPCODE_STAGE" "$APPCODE"\n')],
  'P2': [('"$(pw "$pass")" "$APPCODE_STAGE" >> "$LOG" 2>&1 &', '"$(pw "$pass")" "$APPCODE" >> "$LOG" 2>&1 &')],
  'P3': [(VFAILRM, '')],
  'P4': [(LFAILRM, ''), (JOINRM, '')],
  'P5': [(PUBIF, PUBIF.replace(' && [ -f "$APPCODE_STAGE/manifest.tsv" ]', ''))],
  'P6': [('        echo "$_aag" > "$_inlanes/A.pid"\n', '')],
  'E3': [('          { pkill -TERM -P "$_lp"; kill -TERM "$_lp"; } 2>/dev/null\n', '          :\n')],
  'E4': [('      if _kpd=$(ks_in_dir); then rm -rf "$_kpd.pre" 2>> "$LOG"; fi   # what lane K staged\n', '')],
  # (Superseded by NWP-20261122-21: E5 was "the vault keeps the whole budget", which is now the code; E5 is the split back.)
  'E5': [('  _invw=$_inw   # NWP-20261122-21: the vault keeps the whole budget\n', '  _invw=$(( _inw - 2 * _inshare ))\n')],
  # NWP-20261122-21: lanes D and S
  'S1': [('NOWHERE_RESTORE_OWNED="$_inlanes/de-owned" NOWHERE_KEEP_WAIT="$_inkr" ', 'NOWHERE_RESTORE_OWNED="$_inlanes/de-owned" ')],
  'S2': [('      [ -z "$_inkr" ] || ( : > "$_inkr" ) 2>> "$LOG"   # the subshell form', '      :   # the subshell form')],
  'S3': [('NOWHERE_KEEP_READY="$_inkr" NOWHERE_DOWNLOAD_WORKERS="$_invw" ', 'NOWHERE_DOWNLOAD_WORKERS="$_invw" ')],
  'S4': [('        if [ -f "$_inlanes/D" ]; then read -r _derc < "$_inlanes/D" || _derc=1; fi\n', '')],
  'S5': [('if [ -n "$_slrc" ]; then acct_restore "$uid" "$_slrc"; else acct_restore "$uid"; fi; _acrc=$?', 'acct_restore "$uid" 0; _acrc=$?')],
  'S6': [('if [ -n "$_slrc" ]; then acct_restore "$uid" "$_slrc"; else acct_restore "$uid"; fi; _acrc=$?', 'acct_restore "$uid"; _acrc=$?')],
  'S7': [('      rm -rf "/data/nowhere/acct-hold-$uid" 2>> "$LOG"   # NWP-20261122-21: what lane S staged, account rows in cleartext\n', '')],
  'S8': [('          echo "$_dag" > "$_inlanes/D.pid"\n', '')],
  'S9': [('        echo "$_sag" > "$_inlanes/S.pid"\n', '')],
  'O1': [('remap_per_pkg "$USERDIR" "$_ceo"', 'remap_per_pkg "$USERDIR"')],
  'O2': [('        _derl=1   # lane D ran this restore: its owned marker may stand (the DE reown below)\n', '')],
  'O3': [('      _ceo=""; [ -n "$_inkr" ] && [ -e "$_inlanes/ce-owned" ] && _ceo=owned\n', '      _ceo=owned\n')],
  'O4': [('        _deo=""; [ -n "$_derl" ] && [ -e "$_inlanes/de-owned" ] && _deo=owned', '        _deo=owned')],
  'E6': [('    if [ -n "$_probe" ]; then\n      :   # the key check could not tell', '    in_lanes_early\n    if [ -n "$_probe" ]; then\n      :   # the key check could not tell')],
  'E7': [('          [ -e "$_inlanes/stop" ] && { pkill -TERM -P "$_mag"; kill -TERM "$_mag"; } 2>/dev/null\n', '')],
  'E8': [('    if _inksd=$(ks_in_dir); then rm -rf "$_inksd.pre" 2>> "$LOG"; fi\n', '    rm -rf "$APPCODE" 2>> "$LOG"\n    if _inksd=$(ks_in_dir); then rm -rf "$_inksd.pre" 2>> "$LOG"; fi\n')],
  'D1': [('        case "$_lend" in *"$_lf"*) continue ;; esac   # ended before the join: not relayed, no dwell (NWP-20261211-05)\n', '')],
  'D2': [('        if [ -e "$_inlanes/$_lf" ] || ! kill -0 "$_lp" 2>/dev/null; then\n          _lend="$_lend$_lf"\n', '        if :; then\n          _lend="$_lend$_lf"\n')],
  'C1': [('  _inshare=$(( _inw / 4 ))\n', '  # a comment the cases cannot see\n  _inshare=$(( _inw / 4 ))\n')],
}
for a, b in R[m]:
    if s.count(a) != 1:
        sys.exit('%s: an anchor matched %d times (want 1): %r' % (m, s.count(a), a[:80]))
    s = s.replace(a, b, 1)
open(dst, 'w').write(s)
PY
}
MFAIL=0
# mut <id> convict <case> <assertion> <description>: only <case> runs, and the mutant is CONVICTED under a shell only when
# the check labelled <assertion> (a prefix of its label) failed there. A failure of another check never counts: an early
# case's failure would hide whether the named assertion sees the mutant at all (RF-001).
# mut <id> survive - - <description>: every case runs and all pass.
mut() {
  local id="$1" want="$2" cs="$3" as="$4" desc="$5" t s r fl hit
  t=$(mktemp -p "$W") || exit 2
  if ! mutate_to "$id" "$t" || cmp -s "$t" "$SUT"; then echo "  FAIL  mutant did not apply: $id $desc"; MFAIL=1; command rm -f "$t"; return; fi
  for s in $SHELLS; do
    fl=$(mktemp -p "$W") || exit 2
    if [ "$want" = convict ]; then
      FAILS="$fl" suite "$t" "$s" quiet "$cs" >/dev/null 2>&1; r=$?
      hit=$(awk -v a="$as" 'index($0, a) == 1 { n++ } END { print n + 0 }' "$fl")
      if [ "$r" = 1 ] && [ "$hit" -gt 0 ]; then echo "  ok    CONVICTED [$s] by '$as': $id $desc"
      else
        echo "  FAIL  NOT CONVICTED [$s] by '$as' (rc=$r): $id $desc"; MFAIL=1
        sed 's/^/          failed instead: /' "$fl"
      fi
    else
      FAILS="$fl" suite "$t" "$s" quiet >/dev/null 2>&1; r=$?
      if [ "$r" = 0 ]; then echo "  ok    SURVIVED as it must [$s]: $id $desc"
      else
        echo "  FAIL  the control mutant did not survive [$s] (rc=$r): $id $desc"; MFAIL=1
        sed 's/^/          failed check: /' "$fl"
      fi
    fi
    command rm -f "$fl"
  done
  command rm -f "$t"
}
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 on this host -- the mutants did NOT run" >&2; exit 2; }
echo "== mutants (each must CONVICT under every shell found, by the assertion it names) =="
mut N1 convict L1 "L1 the #de start precedes the #media, #apps and #keys ends" "the lanes run in the foreground (no overlap with #de)"
mut N2 convict V3 "V3 no restore started at all" "a lane starts before the key guards (a NEEDKEY sign-in starts the #keys restore)"
mut N3 convict L2 "L2 (-) the #de restore's W is 6" "the download share is not divided (W is 24, not 6)"
mut N4 convict L2 "L2 (-) lane M's P ends in .M" "lane M writes NOWHERE_PROGRESS (its P is the foreground's)"
mut N5 convict L3 "L3 the BLANK NET line names de" "the verdict's precedence reversed (BLANK NET names apps, not de)"
mut N6 convict L3b "L3b no .appcode left" "the BLANK NET arm keeps APPCODE (lane A's set is left)"
mut N7 convict L6 "L6 the IN line names" "a missing status file read as 0 (+media for a lane that died)"
mut N8 convict L5b "L5b the IN line names" "_mdrc not read back from lane M (!media(rc=1) for a skip)"
mut N9 convict L5 "L5 no rescan" "the rescan before the join (a rescan after a #media 1)"
mut N10 convict L7 "L7 never an earlier label after a later one" "the relay goes back to lane M after K (media after keys)"
mut N11 convict L7c "L7c an ended lane's frame is held for 3 ticks" "the relay does not hold a lane's frame for the daemon's poll"
mut N12 convict L7d "L7d the reader saw the foreground, then media" "the media tail writes lane M's progress file (its finishing lines replace the media label)"
mut N13 convict L8 "L8 the stale keystore-in/11.pre is removed" "no lane dir, and the stale keystore-in/11.pre is kept"
mut E1 convict L1 "L1 the #media and #keys starts precede the vault's end" "lane K starts after the vault again"
mut E2 convict L1 "L1 the #apps start precedes the vault's end" "lane A starts only after the vault landed again (NWP-20261216-02)"
mut P1 convict V7 "V7 the planted .appcode set survives untouched" "the move before the vault's verdict (lane A moves its stage onto .appcode itself)"
mut P2 convict V7 "V7 the planted .appcode set survives untouched" "the restore straight into \$APPCODE"
mut P3 convict V7 "V7 no .appcode.stage left" "the vault-failure arm leaves lane A's stage"
mut P4 convict L9 "L9 no .appcode.stage left" "the stage left after a failure (the lane's and the join's rm of the stage removed)"
mut P5 convict L10 "L10 the planted .appcode stays byte for byte" "the move run when the manifest is missing (the join removes .appcode)"
mut P6 convict V1 "V1 the reply came within 5 s" "lane A writes no pid file (the failure arm cannot stop its agent; the BLANK waits for its download)"
mut E3 convict V1 "V1 the reply came within 5 s" "the failure arm sends no TERM (the BLANK waits for the downloads)"
mut E4 convict V1 "V1 no keystore-in/11.pre left" "the failure arm leaves keystore-in/<uid>.pre"
mut E5 convict L2 "L2 (-) the vault's W is the whole budget" "the vault's budget split again beside the lanes (its W is 12, not 24)"
mut S1 convict LD1 "LD1 the #de keep-list read follows the vault's keep-ready signal" "lane D started without NOWHERE_KEEP_WAIT (it reads the keep list before the vault wrote it)"
mut S2 convict LD2 "LD2 no keep wait ran out" "the arm's keep-ready touch at the vault's landing removed (a vault that never signals holds lane D)"
mut S3 convict LD1 "LD1 the #de keep-list read precedes the vault's end" "the vault's command names no NOWHERE_KEEP_READY (lane D waits for the landing)"
mut S4 convict L3b "L3b the BLANK NET line names de" "lane D's status not read (a #de exit 5 reads as 1 and the sign-in lands)"
mut S5 convict LS1 "LS1 the BLANK NET line names sys" "lane S's status ignored (acct_restore told 0 for a #sys exit 5)"
mut S6 convict L1 "L1 exactly one #sys restore" "acct_restore fetches #sys again after lane S"
mut S7 convict V1 "V1 no acct-hold-11 left" "the vault-failure arm leaves acct-hold-<uid> (lane S's account rows in cleartext)"
mut S8 convict V1 "V1 the reply came within 5 s" "lane D writes no pid file (the failure arm cannot stop its agent; the BLANK waits for its download)"
mut S9 convict V1 "V1 the reply came within 5 s" "lane S writes no pid file (the failure arm cannot stop its agent; the BLANK waits for its download)"
mut O1 convict L1 "L1 the CE reown is told owned" "the CE reown ignores the vault's owned marker"
mut O2 convict L1 "L1 the DE reown is told owned" "the DE reown ignores lane D's owned marker (_derl never set)"
mut O3 convict LO "LO the CE reown runs whole" "the CE reown told owned with no marker"
mut O4 convict LO "LO the DE reown runs whole" "the DE reown told owned with no marker"
# E6 names the lane-dir check: in_lanes_early's mkdir runs before the NEEDKEY reply, but the background agent's "start"
# event can land after the reap (seen under mksh on the farm, 2026-11-28), so the start count is a race for this mutant.
mut E6 convict V3 "V3 no lane dir and no lane progress file left" "in_lanes_early runs before the key guards (a NEEDKEY sign-in leaves its lane dir)"
mut E7 convict V4 "V4 the reply came within 5 s" "lane M does not check the stop after its pid write (its agent runs on)"
mut E8 convict V6 "V6 the planted .appcode set survives untouched" "the no-lane-dir path removes .appcode before the vault"
mut D1 convict J1 "J1 the join relayed no lane frame" "an ended lane is still relayed and dwells (the join relays its frame)"
mut D2 convict L7c "L7c the reader saw the foreground, then media" "a lane still running at the join is not relayed (media, finishing, appcode, keys unseen)"
mut C1 survive - - "control: a comment line added (must SURVIVE)"
[ "$MFAIL" = 0 ] || exit 1
echo "all mutants convicted by their named assertions, the control survived"
