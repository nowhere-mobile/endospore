#!/usr/bin/env bash
# test-signin-keystore-staging.sh [<nowhere_roamd.sh>] [--mutate] -- a LANDED sign-in starts with no other session's
# Keystore staging, and a sign-in that does not land touches nothing (NWP-20261108-01).
#
# WHY THIS IS COMMITTED. keystore-in (restored #keys bundles, named <pkg>.keys) was cleared only by keystore_restore,
# which the `in)` arm called only after a successful #apps restore. A profile with no #apps head (every new profile)
# therefore inherited the previous session's keystore-in; keystore_register_all, at every `out`, then promoted those
# bundles into the new user's apps and the first sign-out sealed them into the new profile's #keys. The arm also ran a
# keystore_push "retry" that could only name a DEPARTED identity's unfinished-reap dump, and a top-level clear of the
# import dir that ran for a refused sign-in too. ks_signin_reset, called once after the CE restore landed, replaces
# all three. This suite drives the REAL extracted `in)` arm and the REAL ks_signin_reset under every shell found,
# with the agent and every other helper stubbed, and asserts WHICH planted files survived.
#
# NWP-20261108-06 (K1-K4, N1-N4): keystore_restore, the only restore of <name>#keys, ran only inside the #apps-success
# branch, so a profile that keeps no apps never restored its #keys head and every sign-out after its first had its
# #keys push refused for want of a receipt. It now runs once on every landed sign-in, after ks_signin_reset, with an
# #apps manifest or without one; on a refused or failed sign-in it never runs.
#
# NWP-20261112-01 (S5, S7, S8, S1b; U1-U5): keystore-in was ONE flat dir, cleared whole by every landed sign-in and
# by keystore_restore, so a sign-in that landed and then failed over a cold-locked user 10 replaced user 10's
# unopened-app bundles with the arriving profile's. Bundles now live at keystore-in/<uid>/ (ks_in_dir): the REAL
# keystore_restore writes only its own user's dir, and ks_signin_reset removes only that dir, flat files of the older
# layout and the dirs of users with no record (userdir_has_record), keeping a parked user's. S1b calls ks_signin_reset
# directly, because in the arm the real restore clears keystore-in/11 as well.
#
# NWP-20261114-10 (S9-S11, S9b; P1-P4): ks_signin_reset removed every nowhere-import/<ns>.keys, so a landing over a
# cold-locked user 10 deleted the bundles keystore_register had moved there for user 10's unopened apps. It now keeps a
# file whose owner (<ns> less its last five digits) is another user with a record, and removes this uid's, a departed
# user's, a malformed name and a symbolic link. S9 plants users/11.xml too, so keeping this uid's own import (P3) fails.
#
# NWP-20261207-06 (U6-U8, V1-V3; docs/product-decisions.md, "eight answers to harvest 62 ...", 2026-11-09, #6): a #keys
# restore that cannot reach the store (exit 5) ends the sign-in as BLANK NET, so the store request left the landing.
# The REAL keystore_fetch runs before the scope verdict and stages into keystore-in/<uid>.pre (exit 5: removed, return
# 5; any other failure: the partial set kept, return 0); the REAL keystore_restore, still after ks_signin_reset, moves
# the .pre dir onto keystore-in/<uid> and sends no store request. S1, S2, K1 and K2 therefore prove the bundle reaches
# keystore-in/11 through the promotion. A roamd without keystore_fetch is not an extraction failure: the cases fail.
# NWP-20261210-03: keystore_fetch runs in lane K, a background group beside the #media and #apps lanes, joined before
# the verdict; K2 no longer pins its order against the #apps restore. test-in-scope-lanes.sh runs the lanes.
#
# NWP-20261208-29 (U9; V4): the #keys restore reports its progress under its own phase `keys`. With no phase the agent
# wrote `data`, which the gate shows as "Restoring your profile", after "Restoring your apps"; `appcode` would make the
# sign-in summary write a second scope=apps line. U9 asserts what keystore_fetch's agent call sees in NOWHERE_PHASE.
#
# NWP-20261122-21 (S3, V5): lane S runs the REAL acct_fetch (the #sys restore into acct-hold-<uid>) beside the vault
# restore, so a FAILED vault has asked for #sys too. The simulated #sys restore stages a hold file whatever its status,
# and the simulated vault restore waits until it has, so S3's byte-for-byte check also proves the failure arm removed
# the hold. acct_restore stays a no-op stub: what it does with the hold is test-acct-place.sh's.
#
# NWP-20270104-08 (C1-C3; P5, R1-R7): ks_signin_reset started one rm per dropped entry and keystore_restore counted its
# bundles with ls | wc, so the sign-in tail's Keystore part started more processes the more it dropped (docs/backlog.md,
# "A sign-in starts a process for nearly every step, ..."). C1 calls both directly with rm, ls, wc, grep and mv counted:
# the rm count is the same for 1 and 8 entries of each kind, at most 5, and no ls or wc runs. C2 pins the outcome for
# awkward names, a *.keys dir, a parked user and symbolic links: origin/main's outcome for every entry that is not a
# link, and for a link the moderator's rule (RF-006): it is decided against the tree as it was before both batch rm
# calls. C3 pins that an entry rm left in place is not counted, and that a link to it still goes. R1-R7 are the cut's
# mutants.
#
# NWP-20270108-31 (O1-O9; Q1-Q12): an OFFLINE sign-in runs no `in` op, so ks_signin_reset never cleared the files a
# departed user of the same id had left. The btwipe op, which handleRoamInOffline sends before its session marker, now
# calls ks_uid_clear. The O cases run the REAL btwipe arm and the REAL ks_uid_clear; the order check proves that roamd
# defines the helper above the arm, and O9 reads core/agent/main.go for the call. The Q mutants run the O cases only, and
# each must fail the case its name gives.
#
#   bash test-signin-keystore-staging.sh              # the cases
#   bash test-signin-keystore-staging.sh --mutate     # ... plus mutants of roamd that must each CONVICT under every shell
#
# Pure logic -- no device. Exit 0 all pass, 1 a check failed, 2 the harness could not extract (never a pass).
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
MAINGO="$(dirname "$0")/../../agent/main.go"   # O9 reads it, and changes nothing in it
[ -f "$MAINGO" ] || { echo "no such file: $MAINGO" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT   # every case root and mutant copy is made inside it

SHELLS=""
if [ -n "${SEED_SHELLS:-}" ]; then SHELLS="$SEED_SHELLS"
else for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done; fi
[ -n "$SHELLS" ] || { echo "no shell found" >&2; exit 2; }

fn_of() { awk -v n="$2" '$0 == n "() {" {f=1} f{print} f&&/^\}$/{exit}' "$1"; }
bt_of() { awk '$0 == "if [ \"$op\" = \"btwipe\" ]; then" {f=1} f{print} f&&/^fi$/{exit}' "$1"; }   # the btwipe arm, a top-level if
arm_of() { awk -v a="  $2)" '$0 == a {f=1} f{print} f&&/^    ;;$/{exit}' "$1"; }
reroot() { printf '%s\n' "$1" | sed -E 's#([" ])/data/#\1$ROOT/data/#g'; }
nleft() { printf '%s\n' "$1" | sed -E 's/(^|[[:space:]])#.*$//' | sed 's#\$ROOT/data/##g' | grep -cE '(^|[^[:alnum:]_])/data/'; }

PLANTED_MAP='1110001 com.ex.a
1110002 com.ex.b
1010003 com.ex.c'
# C2's outcome. Every entry that is not a link ends as it did on origin/main (e60f49987, before NWP-20270104-08): the
# *.keys dir survives (rm -f refuses a directory, so it is not counted), the dangling import link and the link to itself
# are never eligible ([ -e ] is false), each name holding a space or a * went as one entry, the outside link went and
# its target stayed, the flat link into the departed dir 12 went, and the link to the *.keys dir went while the dir
# stayed. Three links follow the moderator's rule (RF-006) and go, counted: the import link into 12, the import link
# to the flat bundle com.ex*.keys and the second of the two chained import links 1210001/1210002. origin/main left those
# three dangling and uncounted, and logged 5 import(s) where this logs 8.
C2_TREE='d data
d data/misc
d data/misc/keystore
d data/misc/keystore/nowhere-export
d data/misc/keystore/nowhere-import
d data/nowhere
d data/nowhere/keystore-in
d data/nowhere/keystore-in/10
d data/nowhere/keystore-in/11
d data/nowhere/keystore-in/com.exdir.keys
d data/system
d data/system/users
d data/user
d data/user/11
f data/misc/keystore/nowhere-import/1010004.keys
f data/misc/keystore/target
f data/nowhere/keystore-in/10/com.ex.p.keys
f data/nowhere/keystore-in/11/com.ex sp.keys
f data/nowhere/keystore-in/11/com.ex.r.keys
f data/nowhere/keystore-in/com.exdir.keys/inner
f data/nowhere/keystore-map
f data/system/users/10.xml
f sim/target
l data/misc/keystore/nowhere-import/1210007.keys -> ROOT/sim/missing
l data/misc/keystore/nowhere-import/1210019.keys -> 1210019.keys'
C2_RESET='[roamd] IN keystore staging reset for user 11: 1 bundle(s) left by an earlier session, 3 flat bundle(s) of an older build, 1 departed session dir(s), 1 parked session dir(s) kept, 8 import(s), 1 parked import(s) kept, 2 unsealed dump(s), 2 map row(s) of an earlier user 11 (NWP-20261108-01, NWP-20261112-01)'
C2_RESTORED='[roamd] IN "zqprofile" #keys restored (2 bundle(s)) D'

suite() {  # suite <roamd.sh> [quiet|fails] [shells] [O|S] -> 0 all ok, 1 a check failed, 2 the harness could not run
  # fails: print the FAIL lines only; O: run the offline sign-in's cases only; S: all but those
  local f="$1" quiet="${2:-}" shells="${3:-$SHELLS}" only="${4:-}" BTA KUC a b before RB p=0 x=0 QN IN RI KR KSD KID UDR KRS KFS IEL ACF n sh R HARN="" fa fn u I kf sp c1n
  say() { [ -n "$quiet" ] || printf '%s\n' "$1"; }
  chk() {
    local l="$1"; shift
    if "$@"; then p=$((p+1)); say "  ok    $l"; else x=$((x+1)); if [ "$quiet" = fails ]; then printf '  FAIL  %s\n' "$l"; else say "  FAIL  $l"; fi; fi
  }
  eqv() { [ "$1" = "$2" ]; }
  absent() { [ ! -e "$1" ]; }
  has_line() { grep -qxF -- "$2" "$1" 2>/dev/null; }
  no_line() { ! grep -qF -- "$2" "$1" 2>/dev/null; }
  nlines() { grep -cxF -- "$2" "$1" 2>/dev/null || true; }
  calline() { grep -nxF -- "$2" "$1" 2>/dev/null | head -1 | cut -d: -f1; }

  QN=$(fn_of "$f" qn)
  IN=$(arm_of "$f" in)
  KR=$(fn_of "$f" ks_signin_reset)   # absent on a roamd without the fix: NOT an extraction failure, the cases then fail
  KSD=$(grep -E '^KS_(MAP|EXPORT|IMPORT|IN)=' "$f" | sed -E 's#=/data/#=$ROOT/data/#')
  [ -n "$QN" ] || { echo "EXTRACTION FAILED: function qn not found in $f" >&2; return 2; }
  # NWP-20261112-01: the real keystore_restore and the two helpers it and ks_signin_reset call
  KID=$(fn_of "$f" ks_in_dir); UDR=$(fn_of "$f" userdir_has_record); KRS=$(fn_of "$f" keystore_restore)
  for fn in KID UDR KRS; do
    eval "[ -n \"\$$fn\" ]" || { echo "EXTRACTION FAILED: ks_in_dir, userdir_has_record or keystore_restore not found in $f" >&2; return 2; }
  done
  KFS=$(fn_of "$f" keystore_fetch)   # NWP-20261207-06: absent on a roamd without the fix; the cases then fail
  # NWP-20261219-01: lane K's #drm fetch is test-drm-roam.sh's; here it stages nothing and answers 0
  [ -z "$KFS" ] || KFS="$KFS
drm_fetch() { return 0; }"
  IEL=$(fn_of "$f" in_lanes_early)   # NWP-20261211-04: lane K (keystore_fetch) starts in it, beside the vault restore
  [ -n "$IEL" ] || IEL='in_lanes_early() { return 0; }'   # a roamd before NWP-20261211-04: the arm never calls it
  ACF=$(fn_of "$f" acct_fetch)   # NWP-20261122-21: lane S (in in_lanes_early) runs it beside the vault restore
  [ -n "$ACF" ] || { echo "EXTRACTION FAILED: function acct_fetch not found in $f" >&2; return 2; }
  KID=$(reroot "$KID"); UDR=$(reroot "$UDR"); KRS=$(reroot "$KRS"); KFS=$(reroot "$KFS"); IEL=$(reroot "$IEL"); ACF=$(reroot "$ACF")
  case "$ACF" in *'"$ROOT/data/nowhere/acct-hold-'*) ;; *) echo "RE-ROOT FAILED: acct_fetch's hold path" >&2; return 2 ;; esac
  n=$(nleft "$KID$UDR$KRS$KFS$IEL$ACF")
  [ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: ks_in_dir, userdir_has_record or keystore_restore keeps $n absolute /data path(s)" >&2; return 2; }
  case "$IN" in *'echo "NEEDKEY" > "$RES"'*'echo "BLANK" > "$RES"'*'headblobs'*) ;; *) echo "EXTRACTION FAILED: the in arm in $f" >&2; return 2 ;; esac
  [ "$(printf '%s\n' "$KSD" | grep -c .)" = 4 ] || { echo "EXTRACTION FAILED: the four KS_ definitions in $f" >&2; return 2; }
  RI=$(reroot "$IN")
  n=$(nleft "$RI")
  [ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: the in arm keeps $n absolute /data path(s) in live code" >&2; return 2; }
  printf '%s\n' "$QN" > "$W/qn.sh"
  printf '%s\n' "$KR" > "$W/kr.sh"
  printf '%s\n' "$KSD" > "$W/ksd.sh"
  printf '%s\n' "$KID" > "$W/ksdir.sh"
  printf '%s\n' "$UDR" > "$W/udr.sh"
  printf '%s\n' "$KRS" > "$W/krs.sh"
  printf '%s\n' "$KFS" > "$W/kfs.sh"
  printf '%s\n' "$IEL" > "$W/iel.sh"
  printf '%s\n' "$ACF" > "$W/acf.sh"
  printf 'case "$op" in\n%s\nesac\n' "$RI" > "$W/arm.sh"
  # NWP-20270108-31: absent on a roamd without the fix: NOT an extraction failure, the O cases then fail
  KUC=$(fn_of "$f" ks_uid_clear)
  BTA=$(bt_of "$f")
  case "$BTA" in *'echo "$_btw" > "$RES"'*'exit 0'*) ;; *) echo "EXTRACTION FAILED: the btwipe arm in $f" >&2; return 2 ;; esac
  BTA=$(reroot "$BTA")
  n=$(nleft "$KUC$BTA")
  [ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: ks_uid_clear or the btwipe arm keeps $n absolute /data path(s)" >&2; return 2; }
  printf '%s\n' "$KUC" > "$W/kuc.sh"
  printf '%s\n' "$BTA" > "$W/bta.sh"

  harness_check() {
    local e
    e=$(grep -m1 -E 'command not found|not found|unbound variable|syntax error|bad substitution' "$1/sim/stderr" 2>/dev/null)
    [ -z "$e" ] || HARN="$HARN [$e]"
  }
  # the stub preamble every case script sources, after its ROOT/uid/SIM_* line
  cat > "$W/pre.sh" <<'EOF'
op=in; name=zqprofile; pass=pw; keymode=""; srcunit=""; sesec=""
[ "$SIM_MODE" = needkey ] && keymode=nfcfirst
LOG="$ROOT/roam.log"; RES="$ROOT/res"; STATE="$ROOT/state"; USERDIR="$ROOT/data/user/$uid"; AGENT=agent_sim
# simwait <file>: up to 4 s for the file to exist, on REAL sleeps (`command sleep`: the arm's sleep is stubbed)
simwait() { _simw=0; while [ ! -e "$1" ]; do [ "$_simw" -ge 200 ] && return 1; command sleep 0.02; _simw=$((_simw+1)); done; return 0; }
agent_sim() {
  case "$1" in
    fido2-is-enrolled)
      case "$SIM_MODE" in
        probe5) return 5 ;;
        probe2) return 2 ;;
        needkey) return 0 ;;
        *) return 1 ;;
      esac ;;
    fido2-hmac) printf '%s\n' aabbccddeeff00112233445566778899; printf '%s' P > "$5/.fido2slots.pre" ;;
    restore)
      echo "restore $3" >> "$ROOT/calls"
      # NWP-20261122-21: #sys (lane S) stages a hold whatever its status; the vault ends only once it has
      case "$3" in *'#sys') mkdir -p "$5/ce"; echo rows > "$5/ce/accounts_ce.db"; : > "$ROOT/sim/sys.started" ;; esac
      case "$3" in pw-zqprofile) for _simd in "$STATE"/in-lanes.*; do [ -d "$_simd" ] && simwait "$ROOT/sim/sys.started"; done ;; esac
      case "$SIM_MODE" in
        blank) return 1 ;;
        blanknet) return 5 ;;
      esac
      case "$3" in *'#apps') [ -n "$SIM_APPCODE" ] && : > "$5/manifest.tsv" ;; esac
      case "$3" in *'#keys') echo r > "$5/com.ex.r.keys"; printf 'phase=%s\n' "${NOWHERE_PHASE:-}" > "$ROOT/keys-phase" ;; esac
      # NWP-20261207-06: keys5 / keys1 -- the #keys restore wrote its bundle and then exited 5 / 1
      case "$3:$SIM_MODE" in *'#keys:keys5') return 5 ;; *'#keys:keys1') return 1 ;; esac
      return 0 ;;
    *) return 1 ;;
  esac
}
# NWP-20261218-06: roamd stages the profile name through pw too; the stub marks a staged name as pw-<value>
pw() { if [ "$1" = "$pass" ]; then printf '%s\n' "$ROOT/sim/pw"; else printf 'pw-%s\n' "$1"; fi; }
pwv() { [ -z "$1" ] || pw "$1"; }
_se_v=""; _fh_v=""   # set at the top level in the script (NWP-20261205-18)
_ms() { echo 0; }
_pc() { _PC=""; }   # NWP-20261224-10: the processes count reads nothing here
od_fetch_data() { return 0; }; od_listed() { return 1; }; od_block_app() { return 0; }; od_unblock_app() { :; }; od_pending_clear() { :; }; od_block_installed() { :; }; od_shipped_prep() { return 0; }; od_park_var() { :; }; od_unf_path() { echo "$STATE/odfetch.$1/unfetched.$2"; }   # NWP-20261130-03
sleep() { return 0; }
for t in stop_mediad usb_host relabel_launcher remap_per_pkg _tlog _ssum acct_restore remap_tree reown_ext_appdata \
         hold_ondemand od_parked_report reap_stale_ondemand reap_orphan_provisioned restorecon \
         uiderrors_floor_take uiderrors_floor_commit tz_surface sroam_surface rec_base_call rec_base_sms rec_base_contact rec_base_event; do
  eval "$t() { :; }"
done
in_scope_tokens() { printf '+de +media'; }   # NWP-20261113-15: the IN line's scope tokens
bt_reset() { BT_RESTORED=0; return 0; }
print() {
  local nl=1
  while [ $# -gt 0 ]; do case "$1" in -rn|-nr) nl=0; shift ;; -r) shift ;; --) shift; break ;; *) break ;; esac; done
  if [ "$nl" = 1 ]; then printf '%s\n' "$*"; else printf '%s' "$*"; fi
}
timeout() { shift 3; "$@"; }
keystore_push() { echo keystore_push >> "$ROOT/calls"; }
if [ -n "$GREPFAIL" ]; then
  grep() { case "$*" in *-vE*keystore-map*) printf partial; return 2 ;; esac; command grep "$@"; }
fi
EOF
  libs() { printf '. "%s"\n' "$W/pre.sh" "$W/ksd.sh" "$W/qn.sh" "$W/ksdir.sh" "$W/udr.sh" "$W/kr.sh" "$W/kfs.sh" "$W/acf.sh" "$W/iel.sh" "$W/krs.sh"; }
  # run_case <root> <shell> <ok|blank|blanknet|probe5|probe2|needkey> [appcode] [grepfail]: the REAL arm in <shell>
  run_case() {
    local ROOT="$1" s="$2" mode="$3" appcode="" gf="" a
    shift 3; for a in "$@"; do case "$a" in appcode) appcode=1 ;; grepfail) gf=1 ;; esac; done
    {
      printf "ROOT='%s'; uid=11; SIM_MODE='%s'; SIM_APPCODE='%s'; GREPFAIL='%s'\n" "$ROOT" "$mode" "$appcode" "$gf"
      libs
      printf '. "%s"\n' "$W/arm.sh"
    } > "$ROOT/case.sh"
    "$s" "$ROOT/case.sh" >/dev/null 2>>"$ROOT/sim/stderr"
    harness_check "$ROOT"
  }
  # run_fn <root> <shell> <uid> <command> [<sim mode>, default ok]: one roamd function called directly, uid as given,
  # the same stubs
  run_fn() {
    local ROOT="$1" s="$2"
    {
      printf "ROOT='%s'; uid='%s'; SIM_MODE='%s'; SIM_APPCODE=''; GREPFAIL=''\n" "$ROOT" "$3" "${5:-ok}"
      libs
      printf '%s\n' "$4"
    } > "$ROOT/fn.sh"
    "$s" "$ROOT/fn.sh" >/dev/null 2>>"$ROOT/sim/stderr"
    harness_check "$ROOT"
  }
  # run_bt <root> <shell> <uid> [grepfail] [btfail] [rmlog]: the REAL btwipe arm in <shell>, as the offline sign-in sends it
  run_bt() {
    local ROOT="$1" s="$2" u="$3" gf="" a
    shift 3; for a in "$@"; do [ "$a" = grepfail ] && gf=1; done
    {
      printf "ROOT='%s'; uid='%s'; SIM_MODE=ok; SIM_APPCODE=''; GREPFAIL='%s'\n" "$ROOT" "$u" "$gf"
      printf '. "%s"\n' "$W/pre.sh" "$W/ksd.sh" "$W/kuc.sh"
      printf 'op=btwipe\nlog_scrub() { :; }\nreap_ledger_trim() { :; }\n'
      for a in "$@"; do
        case "$a" in
          btfail) printf 'bt_reset() { return 1; }\n' ;;
          rmlog) printf 'rm() { echo "$1 $(($# - 1))" >> "$ROOT/sim/rms"; command rm "$@"; }\n' ;;
        esac
      done
      printf '. "%s"\n' "$W/bta.sh"
      printf 'echo "the arm did not exit: not found" >&2\n'
    } > "$ROOT/bt.sh"
    "$s" "$ROOT/bt.sh" >/dev/null 2>>"$ROOT/sim/stderr"
    harness_check "$ROOT"
  }
  # oplant: user 11's leftover (a dump, an import, a bundle with its .carried, two map rows) beside a parked user 10's
  OKEEP='1010003 com.ex.c
12100010 com.ex.long
211000 com.ex.short
1010004'
  oplant() {
    R=$(mktemp -d -p "$W"); O="$R/data/nowhere/keystore-in"; I="$R/data/misc/keystore/nowhere-import"; E="$R/data/misc/keystore/nowhere-export"
    mkdir -p "$R/sim" "$R/state" "$O/11" "$O/10" "$I" "$E" "$R/data/system/users"
    echo e > "$E/1110001.keys"; echo i > "$I/1110001.keys"; echo a > "$O/11/com.ex.a.keys"; echo c > "$O/11/.carried"
    : > "$R/data/system/users/10.xml"
    echo e10 > "$E/1010003.keys"; echo i10 > "$I/1010004.keys"; echo p > "$O/10/com.ex.p.keys"; echo c10 > "$O/10/.carried"
    printf '%s\n' "1110001 com.ex.a" "1010003 com.ex.c" "12100010 com.ex.long" "1110002" "211000 com.ex.short" "1010004" > "$R/data/nowhere/keystore-map"
  }
  # otree: every entry under data/ with its type and link target, and every file's checksum
  otree() { ( cd "$1" && find data -printf '%y %p %l\n' | LC_ALL=C sort ); snap "$1"; }
  ogone() {
    local q
    for q in "$E/1110001.keys" "$I/1110001.keys" "$O/11"; do [ ! -e "$q" ] && [ ! -L "$q" ] || return 1; done
    ! grep -qE '^11[0-9]{5}( |$)' "$R/data/nowhere/keystore-map"
  }
  olines() { grep -cF -- "$2" "$1/roam.log" 2>/dev/null || true; }
  mkroot() {  # mkroot [nomap|emptymap]: plants one session's leftover staging
    R=$(mktemp -d -p "$W")
    mkdir -p "$R/sim" "$R/state" "$R/data/nowhere/keystore-in" "$R/data/misc/keystore/nowhere-import" \
             "$R/data/misc/keystore/nowhere-export" "$R/data/user/11" "$R/data/nowhere/keystore-in/11" "$R/data/system/users"
    echo a > "$R/data/nowhere/keystore-in/11/com.ex.a.keys"   # a recycled uid's leftover (NWP-20261112-01)
    echo i > "$R/data/misc/keystore/nowhere-import/1110009.keys"
    echo e2 > "$R/data/misc/keystore/nowhere-export/1110002.keys"
    echo e3 > "$R/data/misc/keystore/nowhere-export/1010003.keys"
    case "${1:-}" in
      nomap) ;;
      emptymap) : > "$R/data/nowhere/keystore-map" ;;
      *) printf '%s\n' "$PLANTED_MAP" > "$R/data/nowhere/keystore-map" ;;
    esac
  }
  # NWP-20270104-08 (C1-C3): every tool the reset and the promotion may start, counted into sim/tools, then run
  C1WRAP='date() { echo D; }
rm() { echo rm >> "$ROOT/sim/tools"; _c1f=$1; for _c1a in "$@"; do [ "$_c1a" = "$_c1f" ] || printf "%s %s\n" "$_c1f" "${_c1a#"$ROOT"/}" >> "$ROOT/sim/rmargs"; done; command rm "$@"; }
ls() { echo ls >> "$ROOT/sim/tools"; command ls "$@"; }
wc() { echo wc >> "$ROOT/sim/tools"; command wc "$@"; }
grep() { echo grep >> "$ROOT/sim/tools"; command grep "$@"; }
mv() { echo mv >> "$ROOT/sim/tools"; command mv "$@"; }'
  # an rm that leaves one named entry of each list in place and answers 1, as a failed removal does; it removes the rest
  C3RM='rm() {
  _c3n=$#; _c3k=0
  for _c3a in "$@"; do
    case "$_c3a" in */keystore-in/com.ex.f2.keys|*/keystore-in/22|*/nowhere-import/1210002.keys|*/nowhere-export/1110002.keys) _c3k=1 ;; *) set -- "$@" "$_c3a" ;; esac
  done
  shift "$_c3n"; command rm "$@"; [ "$_c3k" = 0 ]
}'
  ntool() { command grep -cx -- "$2" "$1/sim/tools" 2>/dev/null || true; }
  # c1plant <N>: this uid's leftover, a parked user 10 (dir and import), the map, and N flat bundles, departed session dirs
  # (21..2N), imports of departed user 12, export dumps and bundles staged in keystore-in/11.pre
  c1plant() {
    local k=1 KI I E
    R=$(mktemp -d -p "$W"); KI="$R/data/nowhere/keystore-in"; I="$R/data/misc/keystore/nowhere-import"; E="$R/data/misc/keystore/nowhere-export"
    mkdir -p "$R/sim" "$R/state" "$KI/11" "$KI/10" "$KI/11.pre" "$I" "$E" "$R/data/user/11" "$R/data/system/users"
    echo a > "$KI/11/com.ex.a.keys"; echo p > "$KI/10/com.ex.p.keys"; : > "$R/data/system/users/10.xml"; echo k10 > "$I/1010004.keys"
    printf '%s\n' "$PLANTED_MAP" > "$R/data/nowhere/keystore-map"
    while [ "$k" -le "$1" ]; do
      echo f > "$KI/com.ex.f$k.keys"; mkdir "$KI/2$k"; echo g > "$KI/2$k/com.ex.g.keys"
      echo b > "$I/121000$k.keys"; echo c > "$E/111000$k.keys"; echo r > "$KI/11.pre/com.ex.r$k.keys"
      k=$((k + 1))
    done
  }
  # c1args <N>: each argument C1's rm calls get, with its flag, sorted: rm -rf only for this uid's dir (the reset's and
  # the promotion's) and the departed dirs, rm -f for every file (RF-002)
  c1args() {
    local k=1
    { echo "-rf data/nowhere/keystore-in/11"; echo "-rf data/nowhere/keystore-in/11"; echo "-f data/nowhere/keystore-map.signin"
      while [ "$k" -le "$1" ]; do
        echo "-rf data/nowhere/keystore-in/2$k"; echo "-f data/nowhere/keystore-in/com.ex.f$k.keys"
        echo "-f data/misc/keystore/nowhere-import/121000$k.keys"; echo "-f data/misc/keystore/nowhere-export/111000$k.keys"
        k=$((k + 1))
      done; } | LC_ALL=C sort
  }
  c3gone() {
    local k
    for k in 1 3; do
      absent "$1/data/nowhere/keystore-in/com.ex.f$k.keys" && absent "$1/data/nowhere/keystore-in/2$k" &&
        absent "$1/data/misc/keystore/nowhere-import/121000$k.keys" && absent "$1/data/misc/keystore/nowhere-export/111000$k.keys" || return 1
    done
  }
  # c2plant: names holding a space or a *, a link and a dangling link in the import dir, a directory named *.keys among
  # the flat bundles, a departed user 12 and a parked user 10, and the link cases of the moderator's rule (RF-006)
  c2plant() {
    local KI I E
    R=$(mktemp -d -p "$W"); KI="$R/data/nowhere/keystore-in"; I="$R/data/misc/keystore/nowhere-import"; E="$R/data/misc/keystore/nowhere-export"
    mkdir -p "$R/sim" "$R/state" "$KI/11" "$KI/10" "$KI/12" "$KI/11.pre" "$KI/com.exdir.keys" "$I" "$E" "$R/data/user/11" "$R/data/system/users"
    echo a > "$KI/11/com.ex.a.keys"; echo p > "$KI/10/com.ex.p.keys"; : > "$R/data/system/users/10.xml"; echo q > "$KI/12/com.ex.q.keys"
    echo s > "$KI/com.ex sp.keys"; echo t > "$KI/com.ex*.keys"; echo d > "$KI/com.exdir.keys/inner"
    echo k10 > "$I/1010004.keys"; echo z > "$I/10*.keys"; echo y > "$I/1210 5.keys"
    echo t > "$R/sim/target"; ln -s "$R/sim/target" "$I/1010006.keys"; ln -s "$R/sim/missing" "$I/1210007.keys"
    echo e > "$E/1110 02.keys"; echo e > "$E/1110003.keys"
    echo r > "$KI/11.pre/com.ex sp.keys"; echo r > "$KI/11.pre/com.ex.r.keys"
    # links as origin/main decided them too: a flat link into the departed dir 12 goes; a link to the *.keys dir goes
    # and the dir stays; a link to itself never resolves ([ -e ] is false) and stays
    ln -s 12/com.ex.q.keys "$KI/com.ex.lnk.keys"; ln -s ../../../nowhere/keystore-in/com.exdir.keys "$I/1210016.keys"
    ln -s 1210019.keys "$I/1210019.keys"
    # links the rule decides by the tree before the batch (RF-006), where origin/main left each dangling, uncounted: an
    # import link into the departed dir 12, an import link to a flat bundle, and the second of two chained import links
    ln -s ../../../nowhere/keystore-in/12/com.ex.q.keys "$I/1210015.keys"; ln -s ../../../nowhere/keystore-in/com.ex*.keys "$I/1210017.keys"
    echo t > "$R/data/misc/keystore/target"; ln -s ../target "$I/1210001.keys"; ln -s 1210001.keys "$I/1210002.keys"
    printf '%s\n' "$PLANTED_MAP" > "$R/data/nowhere/keystore-map"
  }
  # c2tree: one line per entry under data/ and the link target: its type, path and (a link) its target, the root as ROOT
  c2tree() { ( cd "$1" && find data sim/target \( -type l -printf '%y %p -> %l\n' \) -o -printf '%y %p\n' | LC_ALL=C sort | sed "s#$1#ROOT#g" ); }
  # one line per planted file: its path and checksum, so a refused sign-in is proven byte for byte
  snap() { ( cd "$1/data" && find . -type f | LC_ALL=C sort | while read -r q; do printf '%s %s\n' "$q" "$(cksum < "$q")"; done ); }
  only_restored() {
    [ "$(find "$1/data/nowhere/keystore-in" "$1/data/misc/keystore/nowhere-import" "$1/data/misc/keystore/nowhere-export" -name '*.keys' 2>/dev/null)" = "$1/data/nowhere/keystore-in/11/com.ex.r.keys" ]
  }
  held() { [ "$(cat "$1" 2>/dev/null)" = "$2" ]; }
  # one-line code pins on the extracted arm, comments stripped
  armcode() { printf '%s\n' "$IN" | grep -vE '^[[:space:]]*#'; }
  lineno() { printf '%s\n' "$IN" | grep -nF -- "$1" | grep -vE '^[0-9]+:[[:space:]]*#' | head -1 | cut -d: -f1; }

  ocases() {  # the offline sign-in's cases, under $sh (NWP-20270108-31)
    say "== [$sh] order: roamd defines ks_uid_clear above the btwipe arm (NWP-20270108-31) =="
    a=$(calline "$f" 'ks_uid_clear() {'); b=$(calline "$f" 'if [ "$op" = "btwipe" ]; then')
    chk "order [$sh] one definition, and it stands above the arm" eval '[ "$(nlines "$f" "ks_uid_clear() {")" = 1 ] && [ -n "$b" ] && [ "$a" -lt "$b" ]'

    say "== [$sh] O1, O2, O7: an offline sign-in as user 11 drops what a departed user 11 left; parked user 10 keeps its own (NWP-20270108-31) =="
    oplant
    before=$(otree "$R" | grep -vE '1110001|keystore-in/11|keystore-map')
    run_bt "$R" "$sh" 11 rmlog
    chk "O1 [$sh] the reply is OK" held "$R/res" OK
    chk "O1 [$sh] the dump, the import and keystore-in/11 with its .carried are gone, and user 11's map rows" ogone
    chk "O1 [$sh] the other map rows are byte for byte the same, and in order" held "$R/data/nowhere/keystore-map" "$OKEEP"
    chk "O1 [$sh] one rm -f takes both files, one rm -rf the folder, one rm -f the map's temp" eqv "$(cat "$R/sim/rms" 2>/dev/null)" "-f 2
-rf 1
-f 1"
    chk "O2 [$sh] parked user 10's dump, import and bundle dir are as they were, and nothing else changed" eqv "$(otree "$R" | grep -vE 'keystore-map')" "$before"
    chk "O2 [$sh] parked user 10's map rows stay" eqv "$(grep -cE '^10[0-9]{5}( |$)' "$R/data/nowhere/keystore-map")" 2
    chk "O7 [$sh] one line, with the counts and the uid" eqv "$(olines "$R" 'btwipe: Keystore staging left under user 11 removed: 1 dump(s), 1 import(s), 1 session dir(s), 2 map row(s) (NWP-20270108-31)')/$(olines "$R" NWP-20270108-31)" 1/1
    chk "O7 [$sh] the log names no package, namespace or profile" eqv "$(grep -cE 'com\.ex|11100|10100|zqprofile' "$R/roam.log")" 0
    before=$(otree "$R")
    run_bt "$R" "$sh" 11
    chk "O7 [$sh] nothing to remove: no line, and the tree is unchanged" eval '[ "$(olines "$R" NWP-20270108-31)" = 1 ] && [ "$(otree "$R")" = "$before" ]'
    command rm -rf "$R"

    say "== [$sh] O3: user 10's files are those with exactly five digits after the 10 (NWP-20270108-31) =="
    oplant
    for a in "$E" "$I"; do for b in 1010001 10010001 110001; do echo "$b" > "$a/$b.keys"; done; done
    printf '%s\n' "1010001 com.ex.c" "10010001 com.ex.long" "110001 com.ex.short" > "$R/data/nowhere/keystore-map"
    run_bt "$R" "$sh" 10
    chk "O3 [$sh] 1010001.keys is gone from both" eval 'absent "$E/1010001.keys" && absent "$I/1010001.keys"'
    chk "O3 [$sh] the files of user 100 and of user 1 stay in both" eval 'held "$E/10010001.keys" 10010001 && held "$I/10010001.keys" 10010001 && held "$E/110001.keys" 110001 && held "$I/110001.keys" 110001'
    chk "O3 [$sh] and so do their map rows" held "$R/data/nowhere/keystore-map" "10010001 com.ex.long
110001 com.ex.short"
    command rm -rf "$R"

    say "== [$sh] O4: the boot's uid 0, and any uid that is no session user's, touches nothing (NWP-20270108-31) =="
    for u in 0 '' 5 011 1x; do
      oplant
      echo s > "$R/data/nowhere/keystore-map.signin"
      echo z > "$E/${u}10001.keys"; echo z > "$I/${u}10001.keys"; mkdir -p "$O/$u"; echo z > "$O/$u/com.ex.z.keys"
      echo "${u}10001 com.ex.z" >> "$R/data/nowhere/keystore-map"
      before=$(otree "$R")
      run_bt "$R" "$sh" "$u"
      chk "O4 [$sh] uid '$u': the tree is byte for byte as it was, and the reply is OK" eval '[ "$(otree "$R")" = "$before" ] && held "$R/res" OK && [ "$(olines "$R" NWP-20270108-31)" = 0 ]'
      command rm -rf "$R"
    done

    say "== [$sh] O5: a name that is not this user's stays; a symbolic link that is goes, and is never followed (NWP-20270108-31) =="
    oplant
    for a in "$E" "$I"; do
      for b in '11100 1.keys' '1110001 .keys' '11*.keys' '11100*1.keys' 1110001x.keys 111000.keys; do echo k > "$a/$b"; done
      mkdir "$a/1110002.keys"; echo k > "$a/1110002.keys/inner"
    done
    mkdir "$O/11.pre"; echo k > "$O/11.pre/com.ex.r.keys"; echo k > "$O/com.ex.flat.keys"; echo 1110001 > "$R/data/misc/keystore/nowhere-ns-keys"
    before=$(otree "$R" | grep -vE '1110001\.keys|keystore-in/11[/ ]|keystore-map')
    echo t > "$R/sim/target"; ln -s "$R/sim/target" "$E/1110003.keys"; ln -s "$R/sim/missing" "$I/1110004.keys"
    run_bt "$R" "$sh" 11
    chk "O5 [$sh] every other name, the folder 1110002.keys, the .pre dir, the flat bundle and the census stay" eqv "$(otree "$R" | grep -v keystore-map)" "$before"
    chk "O5 [$sh] the live and the broken link went and are counted, the link's target stays" eval 'held "$R/sim/target" t && [ "$(olines "$R" ": 2 dump(s), 2 import(s), 1 session dir(s), 2 map row(s)")" = 1 ]'
    command rm -rf "$R"

    say "== [$sh] O6: a map prune that fails leaves the map alone (NWP-20270108-31) =="
    oplant; cp "$R/data/nowhere/keystore-map" "$R/sim/map.before"
    run_bt "$R" "$sh" 11 grepfail
    chk "O6 [$sh] the map is byte for byte as it was" cmp -s "$R/data/nowhere/keystore-map" "$R/sim/map.before"
    chk "O6 [$sh] no temp is left" absent "$R/data/nowhere/keystore-map.signin"
    chk "O6 [$sh] one FAILED line, and no map row counted" eqv "$(olines "$R" FAILED)/$(olines "$R" ', 0 map row(s)')" 1/1
    chk "O6 [$sh] the reply is still OK" held "$R/res" OK
    command rm -rf "$R"

    say "== [$sh] O8: a failed Bluetooth clear keeps its reply, and the files go all the same (NWP-20270108-31) =="
    oplant; printf '%s\n' "1110001 com.ex.a" "1110002" > "$R/data/nowhere/keystore-map"   # every row is user 11's: grep -v answers 1
    run_bt "$R" "$sh" 11 btfail
    chk "O8 [$sh] the reply is ERR-BT" held "$R/res" ERR-BT
    chk "O8 [$sh] user 11's files are gone, and the map is empty" eval 'ogone && [ -f "$R/data/nowhere/keystore-map" ] && [ ! -s "$R/data/nowhere/keystore-map" ]'
    command rm -rf "$R"
  }

  for sh in $shells; do
    [ "$only" = S ] || ocases
    [ "$only" != O ] || continue
    say "== [$sh] S1: a landed sign-in leaves no other session's staging =="
    mkroot; R1="$R"
    run_case "$R" "$sh" ok
    chk "S1 [$sh] the reply is OK 11" held "$R/res" "OK 11"
    chk "S1 [$sh] the only .keys under keystore-in, import or export is the one keystore_restore staged (NWP-20261108-06)" only_restored "$R"
    chk "S1 [$sh] keystore-in holds this user's dir only" eqv "$(ls -A "$R/data/nowhere/keystore-in" 2>/dev/null)" 11
    chk "S1 [$sh] and that dir holds that one bundle only" eqv "$(ls -A "$R/data/nowhere/keystore-in/11" 2>/dev/null)" com.ex.r.keys
    chk "S1 [$sh] keystore-map is exactly this uid's complement" held "$R/data/nowhere/keystore-map" "1010003 com.ex.c"
    chk "S1 [$sh] no .kssignin temp is left in the state dir" eqv "$(ls -A "$R/state" | grep -c '^\.kssignin')" 0

    say "== [$sh] S4: the log line carries counts only =="
    chk "S4 [$sh] exactly one reset line" eqv "$(grep -cF 'keystore staging reset for user 11:' "$R/roam.log" 2>/dev/null)" 1
    chk "S4 [$sh] the line is the eight counts" has_line "$R/roam.log" "[roamd] IN keystore staging reset for user 11: 1 bundle(s) left by an earlier session, 0 flat bundle(s) of an older build, 0 departed session dir(s), 0 parked session dir(s) kept, 1 import(s), 0 parked import(s) kept, 2 unsealed dump(s), 2 map row(s) of an earlier user 11 (NWP-20261108-01, NWP-20261112-01)"
    chk "S4 [$sh] it names no package, namespace or profile" eqv "$(grep 'keystore staging reset' "$R/roam.log" 2>/dev/null | grep -cE 'com\.ex|11100|zqprofile')" 0
    chk "K1 [$sh] no chooser dir: the #keys fetch ran exactly once" eqv "$(nlines "$R/calls" 'restore pw-zqprofile#keys')" 1
    command rm -rf "$R1"

    say "== [$sh] K1: a landed sign-in whose #apps restore leaves no manifest still restores #keys =="
    mkroot; mkdir -p "$R/data/user/0/com.nowhere.chooser/files"
    run_case "$R" "$sh" ok
    chk "K1 [$sh] the #apps restore ran" has_line "$R/calls" 'restore pw-zqprofile#apps'
    chk "K1 [$sh] no manifest: the #keys fetch ran exactly once" eqv "$(nlines "$R/calls" 'restore pw-zqprofile#keys')" 1
    chk "K1 [$sh] its bundle survived the arm (it ran after ks_signin_reset)" held "$R/data/nowhere/keystore-in/11/com.ex.r.keys" r
    chk "K1 [$sh] the earlier session's bundle did not" absent "$R/data/nowhere/keystore-in/11/com.ex.a.keys"
    command rm -rf "$R"

    say "== [$sh] S2: no keystore_push; keystore_restore runs after the reset =="
    mkroot; mkdir -p "$R/data/user/0/com.nowhere.chooser/files"
    run_case "$R" "$sh" ok appcode
    chk "S2 [$sh] keystore_restore was called" has_line "$R/calls" 'restore pw-zqprofile#keys'
    chk "S2 [$sh] keystore_push was never called" no_line "$R/calls" keystore_push
    chk "S2 [$sh] the bundle keystore_restore staged survived the arm" held "$R/data/nowhere/keystore-in/11/com.ex.r.keys" r
    chk "S2 [$sh] the earlier session's bundle did not" absent "$R/data/nowhere/keystore-in/11/com.ex.a.keys"
    chk "K2 [$sh] with a manifest: the #keys fetch ran exactly once" eqv "$(nlines "$R/calls" 'restore pw-zqprofile#keys')" 1
    a=$(calline "$R/calls" 'restore pw-zqprofile#apps'); b=$(calline "$R/calls" 'restore pw-zqprofile#keys')
    # NWP-20261210-03: the #apps and #keys restores run as two lanes at once, so their order in the calls file is not
    # fixed; both run, once each, before the landing promotes the .pre dir.
    chk "K2 [$sh] the #apps restore ran too, in its own lane" eval '[ -n "$a" ] && [ -n "$b" ]'
    command rm -rf "$R"

    say "== [$sh] S3: a refused or failed sign-in touches nothing =="
    for fa in needkey blank blanknet probe5 probe2; do
      mkroot; : > "$R/data/system/users/10.xml"; echo k10 > "$R/data/misc/keystore/nowhere-import/1010004.keys"
      before=$(snap "$R")
      run_case "$R" "$sh" "$fa" appcode
      chk "S3 [$sh] $fa: every planted file is byte for byte as it was" eqv "$(snap "$R")" "$before"
      chk "S11 [$sh] $fa: user 10's staged import is untouched" held "$R/data/misc/keystore/nowhere-import/1010004.keys" k10
      # NWP-20261211-04: lane K starts beside the vault restore, so a FAILED vault (blank, blanknet) may have asked for
      # #keys; nothing it fetched stays staged. A REFUSED sign-in (needkey, probe5, probe2) starts no lane at all.
      case "$fa" in
        blank|blanknet) chk "K3 [$sh] $fa: no keystore-in/11.pre is left" absent "$R/data/nowhere/keystore-in/11.pre" ;;
        *) chk "K3 [$sh] $fa: no #keys restore was asked of the agent" no_line "$R/calls" 'restore pw-zqprofile#keys' ;;
      esac
      # NWP-20261122-21: lane S, likewise, fetched #sys beside a FAILED vault, and its hold is gone (the snap above covers
      # its file too); a REFUSED sign-in asked for no #sys
      case "$fa" in
        blank|blanknet) chk "V5 [$sh] $fa: lane S fetched #sys beside the vault, and no acct-hold-11 is left" eval 'has_line "$R/calls" "restore pw-zqprofile#sys" && absent "$R/data/nowhere/acct-hold-11"' ;;
        *) chk "V5 [$sh] $fa: no #sys restore was asked of the agent, and no acct-hold-11 exists" eval 'no_line "$R/calls" "restore pw-zqprofile#sys" && absent "$R/data/nowhere/acct-hold-11"' ;;
      esac
      chk "S3 [$sh] $fa: keystore_push was never called" no_line "$R/calls" keystore_push
      command rm -rf "$R"
    done

    say "== [$sh] S1b: ks_signin_reset removes this uid's own keystore-in dir (NWP-20261112-01) =="
    mkroot; run_fn "$R" "$sh" 11 'ks_signin_reset 11'
    chk "S1b [$sh] keystore-in/11 is gone" absent "$R/data/nowhere/keystore-in/11"
    command rm -rf "$R"

    say "== [$sh] C1: the reset and the promotion start the same rm count for 1 and 8 entries, and no ls or wc (NWP-20270104-08) =="
    c1n=""
    for u in 1 8; do
      c1plant "$u"
      run_fn "$R" "$sh" 11 "$C1WRAP"'
ks_signin_reset 11; keystore_restore'
      chk "C1 [$sh] N=$u: the reset line carries N in each dropped count" has_line "$R/roam.log" "[roamd] IN keystore staging reset for user 11: 1 bundle(s) left by an earlier session, $u flat bundle(s) of an older build, $u departed session dir(s), 1 parked session dir(s) kept, $u import(s), 1 parked import(s) kept, $u unsealed dump(s), 2 map row(s) of an earlier user 11 (NWP-20261108-01, NWP-20261112-01)"
      chk "C1 [$sh] N=$u: the restored line counts N bundles" has_line "$R/roam.log" "[roamd] IN \"zqprofile\" #keys restored ($u bundle(s)) D"
      chk "C1 [$sh] N=$u: no ls and no wc ran" eqv "$(ntool "$R" ls)/$(ntool "$R" wc)" 0/0
      chk "C1 [$sh] N=$u: at most 5 rm ran (got $(ntool "$R" rm))" eval '[ "$(ntool "$R" rm)" -le 5 ]'
      chk "C1 [$sh] N=$u: rm -rf got only this uid's dir and the departed dirs, rm -f each file, each once" eqv "$(LC_ALL=C sort "$R/sim/rmargs" 2>/dev/null)" "$(c1args "$u")"
      chk "C1 [$sh] N=$u: the map prune ran its two greps, and one mv beside the promotion's" eqv "$(ntool "$R" grep)/$(ntool "$R" mv)" 2/2
      chk "C1 [$sh] N=$u: the parked user's dir and import are kept" eval 'held "$R/data/nowhere/keystore-in/10/com.ex.p.keys" p && held "$R/data/misc/keystore/nowhere-import/1010004.keys" k10'
      c1n="$c1n $(ntool "$R" rm)"
      command rm -rf "$R"
    done
    chk "C1 [$sh] the rm count does not grow with N (got$c1n)" eval 'set -- $c1n; [ "$#" = 2 ] && [ "$1" = "$2" ]'

    say "== [$sh] C2: names with a space or a *, a link, a *.keys dir and a parked user end as they did (NWP-20270104-08) =="
    c2plant
    run_fn "$R" "$sh" 11 "$C1WRAP"'
ks_signin_reset 11; keystore_restore'
    chk "C2 [$sh] the surviving tree is the frozen one" eqv "$(c2tree "$R")" "$C2_TREE"
    chk "C2 [$sh] at most 5 rm ran (got $(ntool "$R" rm))" eval '[ "$(ntool "$R" rm)" -le 5 ]'
    chk "C2 [$sh] the reset line is the frozen one" has_line "$R/roam.log" "$C2_RESET"
    chk "C2 [$sh] the restored line is the frozen one" has_line "$R/roam.log" "$C2_RESTORED"
    chk "C2 [$sh] the log holds those two roamd lines only (rm's own refusal of the dir is beside them)" eqv "$(grep -c '^\[roamd\]' "$R/roam.log" 2>/dev/null)" 2
    command rm -rf "$R"

    say "== [$sh] C3: an entry rm leaves in place survives and is not counted; the others are (NWP-20270104-08) =="
    c1plant 3
    # RF-006: two import links into the flat set, one to a bundle rm removes and one to the bundle rm refuses. Both are
    # decided before the batch, so both go and count, whatever rm then does to their targets
    ln -s ../../../nowhere/keystore-in/com.ex.f1.keys "$R/data/misc/keystore/nowhere-import/1210008.keys"
    ln -s ../../../nowhere/keystore-in/com.ex.f2.keys "$R/data/misc/keystore/nowhere-import/1210009.keys"
    run_fn "$R" "$sh" 11 "$C3RM"'
ks_signin_reset 11'
    chk "C3 [$sh] the kept flat bundle, departed dir, import and dump survive" eval '[ -f "$R/data/nowhere/keystore-in/com.ex.f2.keys" ] && [ -d "$R/data/nowhere/keystore-in/22" ] && [ -f "$R/data/misc/keystore/nowhere-import/1210002.keys" ] && [ -f "$R/data/misc/keystore/nowhere-export/1110002.keys" ]'
    chk "C3 [$sh] the other entries of each list are gone" c3gone "$R"
    chk "C3 [$sh] both import links are gone, the one to the refused bundle too (RF-006)" eval '[ -z "$(find "$R/data" -type l)" ]'
    chk "C3 [$sh] the reset line counts only the entries that went, the two links among the imports" has_line "$R/roam.log" "[roamd] IN keystore staging reset for user 11: 1 bundle(s) left by an earlier session, 2 flat bundle(s) of an older build, 2 departed session dir(s), 1 parked session dir(s) kept, 4 import(s), 1 parked import(s) kept, 2 unsealed dump(s), 2 map row(s) of an earlier user 11 (NWP-20261108-01, NWP-20261112-01)"
    command rm -rf "$R"
    c1plant 0
    run_fn "$R" "$sh" 11 "$C1WRAP"'
ks_signin_reset 11'
    chk "C3 [$sh] nothing to drop: only this uid's dir removal and the temp removal run rm" eqv "$(ntool "$R" rm)" 2
    command rm -rf "$R"

    say "== [$sh] S5: a sign-in that lands keeps a parked user's restored bundles (NWP-20261112-01) =="
    mkroot; mkdir -p "$R/data/nowhere/keystore-in/10"; echo p > "$R/data/nowhere/keystore-in/10/com.ex.p.keys"
    cp "$R/data/nowhere/keystore-in/10/com.ex.p.keys" "$R/sim/p.before"; : > "$R/data/system/users/10.xml"
    run_case "$R" "$sh" ok
    chk "S5 [$sh] the reply is OK 11" held "$R/res" "OK 11"
    chk "S5 [$sh] user 10's bundle is byte for byte as it was" cmp -s "$R/data/nowhere/keystore-in/10/com.ex.p.keys" "$R/sim/p.before"
    chk "S5 [$sh] the arriving profile's bundle is in keystore-in/11" held "$R/data/nowhere/keystore-in/11/com.ex.r.keys" r
    chk "S5 [$sh] no flat bundle is in keystore-in" eqv "$(find "$R/data/nowhere/keystore-in" -maxdepth 1 -type f -name '*.keys' 2>/dev/null)" ""
    chk "S5 [$sh] the log counts one parked session dir kept" eqv "$(grep -cF ', 1 parked session dir(s) kept,' "$R/roam.log" 2>/dev/null)" 1
    command rm -rf "$R"

    say "== [$sh] S7: a departed user's dir and an older build's flat bundle go; a parked user's stays (NWP-20261112-01) =="
    mkroot; mkdir -p "$R/data/nowhere/keystore-in/10" "$R/data/nowhere/keystore-in/12"
    echo p > "$R/data/nowhere/keystore-in/10/com.ex.p.keys"; : > "$R/data/system/users/10.xml"
    echo q > "$R/data/nowhere/keystore-in/12/com.ex.q.keys"; echo o > "$R/data/nowhere/keystore-in/com.ex.old.keys"
    run_case "$R" "$sh" ok
    chk "S7 [$sh] keystore-in/12 (no record for user 12) is gone" absent "$R/data/nowhere/keystore-in/12"
    chk "S7 [$sh] the flat bundle of the older layout is gone" absent "$R/data/nowhere/keystore-in/com.ex.old.keys"
    chk "S7 [$sh] keystore-in/10 (user 10 has a record) is kept" held "$R/data/nowhere/keystore-in/10/com.ex.p.keys" p
    chk "S7 [$sh] the log counts 1 flat, 1 departed, 1 parked" eqv "$(grep -cF ': 1 bundle(s) left by an earlier session, 1 flat bundle(s) of an older build, 1 departed session dir(s), 1 parked session dir(s) kept,' "$R/roam.log" 2>/dev/null)" 1
    command rm -rf "$R"

    say "== [$sh] S9: a sign-in that lands keeps a parked user's staged imports (NWP-20261114-10) =="
    mkroot; I="$R/data/misc/keystore/nowhere-import"
    : > "$R/data/system/users/10.xml"; : > "$R/data/system/users/11.xml"   # user 10 is parked; 11 is the landing user
    echo k10 > "$I/1010004.keys"; cp "$I/1010004.keys" "$R/sim/k10.before"
    echo k12 > "$I/1210005.keys"; echo x > "$I/x.keys"   # 1110009.keys (this uid) comes from mkroot
    run_case "$R" "$sh" ok
    chk "S9 [$sh] the reply is OK 11" held "$R/res" "OK 11"
    chk "S9 [$sh] user 10's import is byte for byte as it was" cmp -s "$I/1010004.keys" "$R/sim/k10.before"
    chk "S9 [$sh] this uid's import is gone" absent "$I/1110009.keys"
    chk "S9 [$sh] the import of user 12 (no record) is gone" absent "$I/1210005.keys"
    chk "S9 [$sh] the malformed name is gone" absent "$I/x.keys"
    chk "S9 [$sh] the log counts 3 removed, 1 parked import kept" eqv "$(grep -cF ', 3 import(s), 1 parked import(s) kept,' "$R/roam.log" 2>/dev/null)" 1
    chk "S9 [$sh] the reset line names no namespace" eqv "$(grep 'keystore staging reset' "$R/roam.log" 2>/dev/null | grep -cE '1010004|com\.ex|zqprofile')" 0
    command rm -rf "$R"

    say "== [$sh] S9b: a symbolic link in the import dir is removed, never followed (NWP-20261114-10) =="
    mkroot; I="$R/data/misc/keystore/nowhere-import"
    : > "$R/data/system/users/10.xml"; echo t > "$R/sim/target"; ln -s "$R/sim/target" "$I/1010006.keys"
    run_case "$R" "$sh" ok
    chk "S9b [$sh] the link is gone" eval '[ ! -e "$I/1010006.keys" ] && [ ! -L "$I/1010006.keys" ]'
    chk "S9b [$sh] its target is untouched" held "$R/sim/target" t
    chk "S9b [$sh] the log counts 2 removed, 0 parked import kept" eqv "$(grep -cF ', 2 import(s), 0 parked import(s) kept,' "$R/roam.log" 2>/dev/null)" 1
    command rm -rf "$R"

    say "== [$sh] S10: an import whose owner has no record is removed (NWP-20261114-10) =="
    mkroot; I="$R/data/misc/keystore/nowhere-import"
    : > "$R/data/system/users/0.xml"; echo k10 > "$I/1010004.keys"   # only user 0's record, as a control
    run_case "$R" "$sh" ok
    chk "S10 [$sh] user 10's import is gone" absent "$I/1010004.keys"
    chk "S10 [$sh] the log counts 2 removed, 0 parked import kept" eqv "$(grep -cF ', 2 import(s), 0 parked import(s) kept,' "$R/roam.log" 2>/dev/null)" 1
    command rm -rf "$R"

    say "== [$sh] S8: with no numeric uid keystore_fetch and keystore_restore write nothing under keystore-in (NWP-20261112-01) =="
    for u in '' 1x; do
      mkroot; command rm -rf "$R/data/nowhere/keystore-in/11"
      mkdir -p "$R/data/nowhere/keystore-in/10"; echo p > "$R/data/nowhere/keystore-in/10/com.ex.p.keys"
      run_fn "$R" "$sh" "$u" 'keystore_fetch; keystore_restore'
      chk "S8 [$sh] uid '$u': keystore-in holds only user 10's bundle" eqv "$(cd "$R/data/nowhere/keystore-in" && find . -print | LC_ALL=C sort | tr '\n' ' ')" ". ./10 ./10/com.ex.p.keys "
      chk "S8 [$sh] uid '$u': no #keys restore was asked of the agent" no_line "$R/calls" 'restore pw-zqprofile#keys'
      chk "S8 [$sh] uid '$u': one skipped line" eqv "$(grep -cF 'IN keystore restore skipped: no user id in scope, 0 bundle(s) staged' "$R/roam.log" 2>/dev/null)" 1
      command rm -rf "$R"
    done

    say "== [$sh] U6: keystore_fetch on an agent exit 5 returns 5 and leaves nothing staged (NWP-20261207-06) =="
    mkroot; run_fn "$R" "$sh" 11 'keystore_fetch; echo "rc=$?" > "$ROOT/rc"' keys5
    chk "U6 [$sh] keystore_fetch returned 5" held "$R/rc" "rc=5"
    chk "U6 [$sh] no keystore-in/11.pre is left" absent "$R/data/nowhere/keystore-in/11.pre"
    chk "U6 [$sh] keystore-in/11 is as mkroot planted it" eval '[ "$(ls -A "$R/data/nowhere/keystore-in/11" 2>/dev/null)" = com.ex.a.keys ] && held "$R/data/nowhere/keystore-in/11/com.ex.a.keys" a'
    command rm -rf "$R"

    say "== [$sh] U7: keystore_fetch on an agent exit 1 returns 0 and keeps the partial set in .pre (NWP-20261207-06) =="
    mkroot; run_fn "$R" "$sh" 11 'keystore_fetch; echo "rc=$?" > "$ROOT/rc"' keys1
    chk "U7 [$sh] keystore_fetch returned 0" held "$R/rc" "rc=0"
    chk "U7 [$sh] keystore-in/11.pre holds the partial set" eval '[ "$(ls -A "$R/data/nowhere/keystore-in/11.pre" 2>/dev/null)" = com.ex.r.keys ] && held "$R/data/nowhere/keystore-in/11.pre/com.ex.r.keys" r'
    chk "U7 [$sh] keystore-in/11 is as mkroot planted it" eval '[ "$(ls -A "$R/data/nowhere/keystore-in/11" 2>/dev/null)" = com.ex.a.keys ] && held "$R/data/nowhere/keystore-in/11/com.ex.a.keys" a'
    command rm -rf "$R"

    say "== [$sh] U9: keystore_fetch runs the #keys restore under NOWHERE_PHASE=keys (NWP-20261208-29) =="
    mkroot; run_fn "$R" "$sh" 11 'unset NOWHERE_PHASE; keystore_fetch'
    chk "U9 [$sh] the #keys restore runs under NOWHERE_PHASE=keys" held "$R/keys-phase" "phase=keys"
    command rm -rf "$R"

    say "== [$sh] U8: keystore_restore moves keystore-in/11.pre onto keystore-in/11, with no store request (NWP-20261207-06) =="
    mkroot; mkdir -p "$R/data/nowhere/keystore-in/11.pre"; echo r > "$R/data/nowhere/keystore-in/11.pre/com.ex.r.keys"
    run_fn "$R" "$sh" 11 keystore_restore
    chk "U8 [$sh] keystore-in/11 holds exactly the fetched bundle" eval '[ "$(ls -A "$R/data/nowhere/keystore-in/11" 2>/dev/null)" = com.ex.r.keys ] && held "$R/data/nowhere/keystore-in/11/com.ex.r.keys" r'
    chk "U8 [$sh] no keystore-in/11.pre is left" absent "$R/data/nowhere/keystore-in/11.pre"
    chk "U8 [$sh] no #keys restore was asked of the agent" no_line "$R/calls" 'restore pw-zqprofile#keys'
    chk "U8 [$sh] one restored line counts the bundle" eqv "$(grep -cF '#keys restored (1 bundle(s))' "$R/roam.log" 2>/dev/null)" 1
    command rm -rf "$R"

    say "== [$sh] S12: the map is only ever rewritten from a whole prune =="
    mkroot nomap; run_case "$R" "$sh" ok
    chk "S12 [$sh] an absent map is not created" absent "$R/data/nowhere/keystore-map"
    command rm -rf "$R"
    mkroot emptymap; run_case "$R" "$sh" ok
    chk "S12 [$sh] an empty map stays empty" eqv "$(wc -c < "$R/data/nowhere/keystore-map" | tr -d ' ')" 0
    command rm -rf "$R"
    mkroot; printf '%s\n' "$PLANTED_MAP" > "$W/map.before"
    run_case "$R" "$sh" ok grepfail
    chk "S12 [$sh] a prune that fails (grep status 2) leaves the map byte for byte" cmp -s "$R/data/nowhere/keystore-map" "$W/map.before"
    chk "S12 [$sh] and leaves no temp behind" eqv "$(ls -A "$R/state" | grep -c '^\.kssignin')" 0
    command rm -rf "$R"

    say "== [$sh] S6: source pins on the arm =="
    n=$(armcode | grep -cF 'ks_signin_reset "$uid"')
    chk "S6 [$sh] exactly one ks_signin_reset \"\$uid\" in the arm" eqv "$n" 1
    # NWP-20261211-04: keystore_fetch runs in lane K, which in_lanes_early starts as the first term of the CE restore's
    # elif, so the fetch starts with the CE restore (the same line) and still precedes the verdict
    a=$(lineno 'NOWHERE_PHASE=apps NOWHERE_CLAIMS_SEED'); kf=$(lineno 'elif in_lanes_early && od_shipped_prep && '); v=$(lineno 'if [ -n "$_innet" ]; then'); b=$(lineno 'ks_signin_reset "$uid"'); c=$(lineno 'keystore_restore   # #210 p2')
    chk "S6 [$sh] it follows the CE restore (whose elif starts keystore_fetch's lane) and the scope verdict, and precedes keystore_restore (NWP-20261207-06, NWP-20261211-04)" eval '[ -n "$a" ] && [ -n "$kf" ] && [ -n "$v" ] && [ -n "$b" ] && [ -n "$c" ] && [ "$a" = "$kf" ] && [ "$kf" -lt "$v" ] && [ "$v" -lt "$b" ] && [ "$b" -lt "$c" ]'
    chk "S6 [$sh] exactly one keystore_fetch call in the arm and in_lanes_early, in lane K (NWP-20261207-06, NWP-20261211-04)" \
      eval '[ "$(armcode | sed -E "s/[[:space:]]#[[:space:]].*\$//" | grep -c keystore_fetch)/$(printf "%s\n" "$IEL" | grep -vE "^[[:space:]]*#" | sed -E "s/[[:space:]]#[[:space:]].*\$//" | grep -c keystore_fetch)/$(printf "%s\n" "$IEL" | grep -cxF "      keystore_fetch; _ksrc=\$?")" = 0/1/1 ]'
    chk "S6 [$sh] exactly one in_lanes_early call in the arm (NWP-20261211-04)" eqv "$(armcode | sed -E 's/[[:space:]]#[[:space:]].*$//' | grep -c 'in_lanes_early')" 1
    chk "S6 [$sh] the arm calls no keystore_push" eqv "$(armcode | grep -c 'keystore_push')" 0
    chk "S6 [$sh] no top-level KS_IMPORT clear on every in" eqv "$(grep -cF '[ "$op" = "in" ] && rm -f "$KS_IMPORT"' "$f")" 0

    say "== [$sh] K4: source pins on the keystore_restore call =="
    chk "K4 [$sh] exactly one keystore_restore call in the arm" eqv "$(armcode | grep -cxE '[[:space:]]*keystore_restore([[:space:]].*)?')" 1
    # (Superseded by NWP-20261216-02: "the #apps block's fi" -- the #apps restore runs in lane A, in in_lanes_early, and the
    # arm's #apps step is the join's publication of lane A's stage; its last line is the join's removal of the stage.)
    a=$(lineno '      rm -rf "$APPCODE_STAGE" 2>> "$LOG"')
    b=$(printf '%s\n' "$IN" | grep -nE '^[[:space:]]*keystore_restore([[:space:]]|$)' | head -1 | cut -d: -f1)
    c=$(printf '%s\n' "$IN" | grep -nF '# Roamed prefs' | head -1 | cut -d: -f1)
    chk "K4 [$sh] it follows the join's publication of lane A's stage and precedes # Roamed prefs" eval '[ -n "$a" ] && [ -n "$b" ] && [ -n "$c" ] && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ]'
  done

  # NWP-20270108-31: O9, the sender. Comments are blanked, so a commented-out call is no call.
  RB=$(awk '/^func handleRoamInOffline\(/ {f=1} f{print} f&&/^}$/{exit}' "$MAINGO" | sed -E 's#(^|[[:space:]])//.*$##')
  a=$(printf '%s\n' "$RB" | grep -nxF -- "$(printf '\ttriggerRoamWorker(dest, "btwipe", "x", "", uid, "", nil)')" | cut -d: -f1)
  b=$(printf '%s\n' "$RB" | grep -nF 'markRoamSession(' | head -1 | cut -d: -f1)
  chk "O9 handleRoamInOffline sends btwipe once, with the session's uid, before markRoamSession" eval '[ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]'

  chk "the harness ran clean (no undefined function, unbound variable or parse error)" eqv "$HARN" ""
  say ""
  say "$p passed, $x failed"
  [ "$x" = 0 ]
}

if [ "$MUTATE" = no ]; then suite "$SUT"; exit $?; fi

suite "$SUT"; rc=$?
[ "$rc" = 0 ] || exit "$rc"

# --- mutants ------------------------------------------------------------------------------------------------
# Each is a transform of roamd's text, by exact line; a mutant that changes nothing is a failure of the suite.
L_CALL='      ks_signin_reset "$uid"   # NWP-20261108-01: this landed sign-in drops every other session'"'"'s Keystore staging, before keystore_restore'
L_RF='      for _pn in media.restore-ok .btlogoff .had_account; do [ -e "$STATE/$_pn" ] && mv "$STATE/$_pn" "$PARK/" 2>> "$LOG"; done'
L_PRUNE='    grep -vE "^${_ksu}[0-9]{5}( |$)" "$KS_MAP" > "$_kst" 2>/dev/null; _ksr=$?'
# NWP-20270104-08: the lines that collect a flat bundle, an import to drop and an export dump (U4, P5, M5 skip them)
L_FLAT='  for _ksf in "$KS_IN"/*.keys; do [ -e "$_ksf" ] || continue; set -- "$@" "$_ksf"; done   # flat bundles of an older build'
L_IMP='    set -- "$@" "$_ksf"   # an import to drop'
L_EXP='  for _ksf in "$KS_EXPORT"/*.keys; do [ -e "$_ksf" ] || continue; set -- "$@" "$_ksf"; done   # unsealed export dumps'
L_KR='      keystore_restore   # #210 p2: promote the name#keys bundles keystore_fetch staged; keystore_register promotes each bundle at the tap'
L_RMIN='    rm -rf "$KS_IN/$_ksu" 2>>"$LOG"'
L_KRRM='  rm -rf "$_krd"; mkdir -p "$_krd" 2>>"$LOG" || return 0'
L_KEEP='    if userdir_has_record "$_ksn"; then _ksk=$((_ksk + 1)); continue; fi'
L_GONE='    _ksl="$_ksl$_ksn,"   # a departed session dir'
# NWP-20270104-08: the two batch removals and the dirs' guard, the two gone-checks, the imports loop and
# keystore_restore's count
L_RMF='  [ "$#" -gt 0 ] && rm -f "$@" 2>>"$LOG"   # the files, in one rm -f'
L_RMD='    rm -rf "$@" 2>>"$LOG"'
L_DGRD='  if [ -n "$_ksl" ]; then   # the departed session dirs, in one rm -rf'
L_CNT='    [ ! -e "$_ksf" ] && [ ! -L "$_ksf" ] || continue   # a file that went'
L_GCNT='    for _ksf in "$@"; do [ ! -e "$_ksf" ] && [ ! -L "$_ksf" ] && _ksg=$((_ksg + 1)); done   # a dir that went'
L_ILOOP='  for _ksf in "$KS_IMPORT"/*.keys; do'
M_R1='  for _ksf in "$KS_IN"/*.keys; do [ -e "$_ksf" ] || continue; rm -f "$_ksf" 2>>"$LOG" && _kse=$((_kse + 1)); done'
M_R3D='    for _ksf in "$@"; do _ksg=$((_ksg + 1)); done'
M_R6D='  if :; then'
M_R7='  _ksy=$_ksl; while [ -n "$_ksy" ]; do command rm -rf "$KS_IN/${_ksy%%,*}"; _ksy=${_ksy#*,}; done'
L_KCNT='  for _f in "$_krd"/*; do { [ -e "$_f" ] || [ -L "$_f" ]; } && _n=$((_n + 1)); done'
M_R5='  _n=$(ls "$_krd" 2>/dev/null | wc -l)'
L_KID='  case "$_u" in '"''"'|*[!0-9]*) return 1 ;; esac'
L_AC='[ "$op" = "in" ] && rm -f "$STATE"/.armcred.* 2>/dev/null   # DIA-20260813-09: a new session must re-arm before ARM-PIN may claim PINSET'
L_WB='    if [ "$_ksr" = 0 ] || [ "$_ksr" = 1 ]; then mv -f "$_kst" "$KS_MAP" 2>>"$LOG" || { _ksd=0; echo "[roamd] IN keystore-map rewrite FAILED -- the map is unchanged (NWP-20261124-24)" >> "$LOG"; }; else _ksd=0; fi'
L_RIN='          print -r -- "[roamd] IN $(qn "$name") #apps code restored → user0 chooser $(date)" >> "$LOG"'   # NWP-20261216-02: in the join's publication
L_IOWN='      case "$_ksn" in '"''"'|*[!0-9]*) ;; ??????*) _kso=${_ksn%?????} ;; esac'
L_IKEEP='    if [ -n "$_kso" ] && [ "$_kso" != "$_ksu" ] && userdir_has_record "$_kso"; then _ksj=$((_ksj + 1)); continue; fi'
L_KFR='  if [ "$_kfr" = 5 ]; then rm -rf "$_krd" 2>>"$LOG"; return 5; fi'
L_PROM='  if [ -e "$_krd" ] || ! mv "$_krd.pre" "$_krd" 2>>"$LOG"; then'
L_PRE='  _krd="$_krd.pre"'
L_KFETCH='"$AGENT" restore s3 "$(pw "${name}#keys")"'   # NWP-20261208-29: a part of keystore_fetch's agent line (V4)
L_HF='      rm -rf "/data/nowhere/acct-hold-$uid" 2>> "$LOG"   # NWP-20261122-21: what lane S staged, account rows in cleartext'
M_P2='      case "$_ksn" in '"''"'|*[!0-9]*) ;; ??????*) _kso=${_ksn%"${_ksn#?????}"} ;; esac'
M_P3='    if [ -n "$_kso" ] && userdir_has_record "$_kso"; then _ksj=$((_ksj + 1)); continue; fi'
M_P4='    if [ -n "$_kso" ] && [ "$_kso" != "$_ksu" ] && userdir_has_record "$_kso"; then continue; fi'
for l in "$L_CALL" "$L_RF" "$L_PRUNE" "$L_EXP" "$L_KR" "$L_RMIN" "$L_AC" "$L_WB" "$L_RIN" \
         "$L_KRRM" "$L_KEEP" "$L_GONE" "$L_FLAT" "$L_KID" "$L_IOWN" "$L_IKEEP" "$L_KFR" "$L_PROM" "$L_PRE" "$L_HF" \
         "$L_IMP" "$L_RMF" "$L_RMD" "$L_DGRD" "$L_CNT" "$L_GCNT" "$L_KCNT" "$L_ILOOP"; do
  [ "$(grep -cxF -- "$l" "$SUT")" = 1 ] || { echo "EXTRACTION FAILED: anchor line not unique in $SUT: $l" >&2; exit 2; }
done
[ "$(grep -cF -- "$L_KFETCH" "$SUT")" = 1 ] || { echo "EXTRACTION FAILED: keystore_fetch's agent line not unique in $SUT" >&2; exit 2; }
export L_CALL L_RF L_PRUNE L_EXP L_KR L_RMIN L_AC L_WB L_RIN L_KRRM L_KEEP L_GONE L_FLAT L_KID L_IOWN L_IKEEP \
       L_KFR L_PROM L_PRE L_KFETCH L_HF M_P2 M_P3 M_P4 L_IMP L_RMF L_RMD L_CNT L_GCNT L_KCNT M_R1 M_R5 \
       L_DGRD L_ILOOP M_R3D M_R6D M_R7
MFAIL=0
# mut <name> <awk-program>: awk reads the anchors from the environment
mut() {
  local name="$1" prog="$2" t out r s
  t=$(mktemp -p "$W")
  awk "$prog" "$SUT" > "$t"
  if cmp -s "$t" "$SUT"; then echo "  FAIL  mutant did not apply: $name"; MFAIL=1; command rm -f "$t"; return; fi
  for s in $SHELLS; do
    out=$(suite "$t" quiet "$s" S 2>&1); r=$?
    if [ "$r" = 1 ]; then echo "  ok    CONVICTED [$s]: $name"
    else echo "  FAIL  NOT CONVICTED [$s] (rc=$r): $name"; MFAIL=1; fi
  done
  command rm -f "$t"
}
mut "M1 the call is removed" '$0 == ENVIRON["L_CALL"] {next} {print}'
mut "M2 the call runs above the CE restore, in the commit arm" '$0 == ENVIRON["L_CALL"] {next} {print} $0 == ENVIRON["L_RF"] {print ENVIRON["L_CALL"]}'
mut "M3 the prune drops every row" '$0 == ENVIRON["L_PRUNE"] {print "    : > \"$_kst\"; _ksr=0"; next} {print}'
mut "M4 the prune keeps this uid's rows" '$0 == ENVIRON["L_PRUNE"] {sub(/\^\$\{_ksu\}/, "^x${_ksu}")} {print}'
mut "M5 keystore-export is not cleared" '$0 == ENVIRON["L_EXP"] {next} {print}'
mut "M6 the keystore_push retry is restored" '$0 == ENVIRON["L_KR"] {print "      keystore_push"} {print}'
mut "M7 this uid's keystore-in dir is not cleared" '$0 == ENVIRON["L_RMIN"] {next} {print}'
mut "M8 the top-level import clear is restored" '$0 == ENVIRON["L_AC"] {print "[ \"$op\" = \"in\" ] && rm -f \"$KS_IMPORT\"/*.keys 2>/dev/null"} {print}'
mut "M9 the map is written back whatever grep said" '$0 == ENVIRON["L_WB"] {print "    mv -f \"$_kst\" \"$KS_MAP\" 2>>\"$LOG\""; next} {print}'
mut "N1 the keystore_restore call moved back inside the #apps branch (since NWP-20261216-02, the join's publication)" '$0 == ENVIRON["L_KR"] {next} {print} $0 == ENVIRON["L_RIN"] {print "        keystore_restore"}'
mut "N2 a second keystore_restore call added inside the #apps branch" '{print} $0 == ENVIRON["L_RIN"] {print "        keystore_restore"}'
mut "N3 the keystore_restore call moved above ks_signin_reset" '$0 == ENVIRON["L_KR"] {next} $0 == ENVIRON["L_CALL"] {print "      keystore_restore"} {print}'
mut "N4 the keystore_restore call removed" '$0 == ENVIRON["L_KR"] {next} {print}'
mut "U1 keystore_fetch removes keystore-in whole (S5 convicts)" '$0 == ENVIRON["L_KRRM"] {print "  rm -rf \"$KS_IN\"; mkdir -p \"$_krd\" 2>>\"$LOG\" || return 0"; next} {print}'
mut "U2 ks_signin_reset removes every subdir" '$0 == ENVIRON["L_KEEP"] {next} {print}'
mut "U3 ks_signin_reset keeps a subdir without a record" '$0 == ENVIRON["L_GONE"] {next} {print}'
mut "U4 ks_signin_reset keeps flat bundles" '$0 == ENVIRON["L_FLAT"] {next} {print}'
mut "U5 ks_in_dir accepts an empty or non-numeric uid" '$0 == ENVIRON["L_KID"] {next} {print}'
mut "P1 the record check on imports dropped (every import removed)" '$0 == ENVIRON["L_IKEEP"] {next} {print}'
mut "P2 the owner is the first five digits" '$0 == ENVIRON["L_IOWN"] {print ENVIRON["M_P2"]; next} {print}'
mut "P3 this uid's own import kept" '$0 == ENVIRON["L_IKEEP"] {print ENVIRON["M_P3"]; next} {print}'
mut "P4 the kept count never incremented" '$0 == ENVIRON["L_IKEEP"] {print ENVIRON["M_P4"]; next} {print}'
mut "P5 an import that should go is kept (S9, S9b, S10 convict)" '$0 == ENVIRON["L_IMP"] {next} {print}'
# NWP-20270104-08: the batch removals
mut "R1 each flat bundle removed by its own rm again (C1 convicts)" '$0 == ENVIRON["L_FLAT"] {print ENVIRON["M_R1"]; next} {print}'
mut "R2 the files list removed with rm -rf (C2 convicts: the *.keys dir goes)" '$0 == ENVIRON["L_RMF"] {sub(/rm -f/, "rm -rf")} {print}'
mut "R3 a file counted whether or not it is gone (C3 convicts)" '$0 == ENVIRON["L_CNT"] {next} {print}'
mut "R3d a departed dir counted whether or not it is gone (C3 convicts)" '$0 == ENVIRON["L_GCNT"] {print ENVIRON["M_R3D"]; next} {print}'
mut "R4 the files list expanded unquoted (C2 convicts)" '$0 == ENVIRON["L_RMF"] {sub(/"\$@"/, "$@")} {print}'
mut "R5 keystore_restore counts with ls again (C1 convicts)" '$0 == ENVIRON["L_KCNT"] {print ENVIRON["M_R5"]; next} {print}'
mut "R6 an empty files list still runs rm (C3's nothing-to-drop case convicts)" '$0 == ENVIRON["L_RMF"] {sub(/\[ "\$#" -gt 0 \] && /, "")} {print}'
mut "R6d an empty dirs list still runs rm (C3's nothing-to-drop case convicts)" '$0 == ENVIRON["L_DGRD"] {print ENVIRON["M_R6D"]; next} {print}'
# RF-006: every entry is decided against the tree as it was before both batch rm calls
mut "R7 the departed dirs go before the imports are decided (C2 convicts: the import link into 12 stays)" '$0 == ENVIRON["L_ILOOP"] {print ENVIRON["M_R7"]} {print}'
mut "V1 keystore_fetch's rc-5 return dropped (U6 convicts: rc=0, .pre left)" '$0 == ENVIRON["L_KFR"] {next} {print}'
mut "V2 keystore_restore's promotion dropped (U8, S1, K1 convict)" '$0 == ENVIRON["L_PROM"] {print "  if [ -e \"$_krd\" ]; then"; next} {print}'
mut "V3 keystore_fetch writes keystore-in/<uid> directly (U6, U7 convict)" '$0 == ENVIRON["L_PRE"] {next} {print}'
mut "V4 keystore_fetch's NOWHERE_PHASE=keys dropped (U9 convicts)" 'index($0, ENVIRON["L_KFETCH"]) {sub(/NOWHERE_PHASE=keys /, "")} {print}'
mut "V5 the failed vault's arm no longer removes the acct-hold (S3, V5 convict)" '$0 == ENVIRON["L_HF"] {next} {print}'
# NWP-20270108-31: mutants of the offline sign-in's clear. mutq <case> <name> <awk-program>: the O cases only, and the
# case named must be among those that fail, with the harness clean.
Q_CALL='  ks_uid_clear "$uid"   # NWP-20270108-31: an offline sign-in drops the Keystore files left under its user id; the boot'"'"'s uid 0 is a no-op'
Q_ARM='if [ "$op" = "btwipe" ]; then'
Q_ID='  case "$_kcu" in '"''"'|*[!0-9]*|0*|[0-9]) return 0 ;; esac'
Q_EXP='  for _kcf in "$KS_EXPORT/$_kcu"[0-9][0-9][0-9][0-9][0-9].keys; do { [ -f "$_kcf" ] || [ -L "$_kcf" ]; } && set -- "$@" "$_kcf"; done'
Q_IMP='  for _kcf in "$KS_IMPORT/$_kcu"[0-9][0-9][0-9][0-9][0-9].keys; do { [ -f "$_kcf" ] || [ -L "$_kcf" ]; } && set -- "$@" "$_kcf"; done'
Q_DIR='    rm -rf "$_kcf" 2>/dev/null   # this uid'"'"'s restored bundles'
Q_PRUNE='      grep -vE "^${_kcu}[0-9]{5}( |$)" "$KS_MAP" > "$KS_MAP.signin" 2>/dev/null; _kcr=$?'
Q_MV='      if [ "$_kcr" -le 1 ] && mv -f "$KS_MAP.signin" "$KS_MAP" 2>/dev/null; then _kct=$_kcn; _kcr=0; else _kcr=2; fi'
for l in "$Q_CALL" "$Q_ARM" "$Q_ID" "$Q_EXP" "$Q_IMP" "$Q_DIR" "$Q_PRUNE" "$Q_MV"; do
  [ "$(grep -cxF -- "$l" "$SUT")" = 1 ] || { echo "EXTRACTION FAILED: anchor line not unique in $SUT: $l" >&2; exit 2; }
done
export Q_CALL Q_ARM Q_ID Q_EXP Q_IMP Q_DIR Q_PRUNE Q_MV
mutq() {
  local want="$1" name="$2" prog="$3" t out r s
  t=$(mktemp -p "$W")
  awk "$prog" "$SUT" > "$t"
  if cmp -s "$t" "$SUT"; then echo "  FAIL  mutant did not apply: $name"; MFAIL=1; command rm -f "$t"; return; fi
  for s in $SHELLS; do
    if ! "$s" -n "$t" 2>/dev/null; then echo "  FAIL  mutant does not parse [$s]: $name"; MFAIL=1; continue; fi
    out=$(suite "$t" fails "$s" O 2>&1); r=$?
    case "$r:$out" in
      *"FAIL  the harness ran clean"*) echo "  FAIL  the harness broke [$s]: $name"; MFAIL=1 ;;
      1:*"FAIL  $want [$s]"*) echo "  ok    CONVICTED [$s] by $want: $name" ;;
      *) echo "  FAIL  NOT CONVICTED [$s] by $want (rc=$r): $name"; MFAIL=1 ;;
    esac
  done
  command rm -f "$t"
}
mutq O1 "Q1 the call is removed from the arm" '$0 == ENVIRON["Q_CALL"] {next} {print}'
mutq O1 "Q2 the call is moved below the arm, into no op" '$0 == ENVIRON["Q_CALL"] {next} {print} $0 == ENVIRON["Q_ARM"] {f=1} f && $0 == "fi" {print ENVIRON["Q_CALL"]; f=0}'
mutq order "Q3 the helper is defined below the arm" '$0 == "ks_uid_clear() {" {h=1} h {b = b $0 "\n"; if ($0 == "}") h=0; next} {print} $0 == ENVIRON["Q_ARM"] {f=1} f && $0 == "fi" {printf "%s", b; f=0}'
mutq O3 "Q4 a file name with six digits after the uid is taken too" '$0 == ENVIRON["Q_EXP"] || $0 == ENVIRON["Q_IMP"] {a=$0; sub(/\.keys; do/, "[0-9].keys; do", a); print; print a; next} {print}'
mutq O3 "Q5 a map row with six digits after the uid is dropped too" '$0 == ENVIRON["Q_PRUNE"] {sub(/\{5\}/, "{5,6}")} {print}'
mutq O4 "Q6 the uid check is dropped" '$0 == ENVIRON["Q_ID"] {next} {print}'
mutq O2 "Q7 the export folder is emptied whole, as ks_signin_reset does" '$0 == ENVIRON["Q_EXP"] {sub(/"\$KS_EXPORT\/\$_kcu"(\[0-9\])+/, "\"$KS_EXPORT\"/*")} {print}'
mutq O1 "Q8 the import folder is skipped" '$0 == ENVIRON["Q_IMP"] {next} {print}'
mutq O1 "Q9 keystore-in/<uid> is skipped" '$0 == ENVIRON["Q_DIR"] {next} {print}'
mutq O1 "Q10 the map rows are kept" '$0 == ENVIRON["Q_MV"] {print "      _kcr=0"; next} {print}'
mutq O6 "Q11 the map is renamed after a failed grep" '$0 == ENVIRON["Q_MV"] {sub(/\[ "\$_kcr" -le 1 \] && /, "")} {print}'
mutq O1 "Q12 the export folder is skipped" '$0 == ENVIRON["Q_EXP"] {next} {print}'
[ "$MFAIL" = 0 ] || exit 1
echo "all mutants convicted"
