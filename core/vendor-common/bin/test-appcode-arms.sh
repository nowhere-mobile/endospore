#!/usr/bin/env bash
# test-appcode-arms.sh [<nowhere_roamd.sh>] [--mutate] -- roamd's materializeapp and stageapp arms clean up after a
# failure, and stageapp never leaves a downloaded APK in /data/nowhere (NWP-20261017-27).
#
# WHY THIS IS COMMITTED. Both arms were executed by no test except the package-name guard (test-appcode-pkg-guard.sh).
# What that leaves unpinned is what each arm does AFTER the guard:
#   materializeapp: a failed fetch (agent exit 1, or exit 0 with no dir) must leave NO .appcode/<pkg> and answer
#     ERR-FETCH, while a sibling app's in-flight set is left alone; success chowns the set to the chooser dir's owner and
#     answers `OK <pkg>`.
#   stageapp: /data/nowhere is plain /data, which survives power-off, so the stage /data/nowhere/fetchapp/<pkg> -- a
#     downloaded catalog APK set -- must be removed on EVERY path (success, no APK landed, no stage/chooser dir), or it
#     lingers across sessions (the amnesia rule). With no APK landed the answer is ERR-STAGE and the half-made
#     .appcode/<pkg> is removed too. The agent consumes both replies (app_code.go, catalog.go).
# NWP-20261109-11 (Q116): a sign-out cancels the download. The arm hands the agent NOWHERE_OD_CANCEL="$STATE/od-cancel"
# (the stub records what it saw), and a failed fetch with that marker present answers ERR-CANCELLED (and logs it) where
# the same failure without it stays ERR-FETCH; a set that landed whole is kept, marker or no marker.
# The roamed manifest.tsv is read by nothing at login (StoreInstaller), so nothing is asserted about it on a failure path.
#
# NWP-20261028-14: stageapp answers OK only when EVERY staged APK landed byte-identical. The daemon verified the stage,
# never the copies, and the chooser's installStaged commits whatever *.apk is in .appcode/<pkg> as one session, so
# (k) a split whose cp fails (ENOSPC) must not leave a base without its native libs, and (l) a cp that dies part-way
# (a cut file, exit 0) must not be committed. Both answer ERR-STAGE, leave no .appcode/<pkg> and no manifest line, and
# still remove the stage. A cp stub reaches the arm through run_case's CP_MODE.
#
# NWP-20261214-01: materializeapp with kind `staged` (roam.req line 6) copies the set the login daemon already downloaded
# into /data/nowhere/matapp/<uid>/<pkg> (app_prefetch.go), after the app's data fetch, with stageapp's cp + cmp loop.
#   (s1) set + data OK -> OK, both APKs copied byte-identical, the stage gone, the chown recorded, restore-app never run;
#   (s2) the data fetch fails -> ERR-FETCH, no .appcode/<pkg>, the stage gone;
#   (s3) no stage dir -> ERR-FETCH, restore-app never run (no fallback);
#   (s4) the stage is a link -> ERR-FETCH, the link's target untouched; (s4b) so is a link at matapp/<uid>;
#   (s5) one of two APKs fails or is cut (CP_MODE splitfail, splitcut) -> ERR-FETCH, no .appcode/<pkg>, the stage gone;
#   (s5c) the same with the sign-out marker -> ERR-CANCELLED;
#   (s6) an empty kind keeps case (a) unchanged; (s7) a uid that is not all digits -> ERR-FETCH, restore-app never run.
#
# NWP-20270107-36 (h55 #4): a package on $STATE/od-unparked.<uid> (the sign-in could not park its data) is not installed.
#   (u1) materializeapp, listed, kind empty and `staged` -> ERR-UNPARKED (mode 600), no data fetch, no restore-app, the
#     sibling kept, the staged set left to the daemon, pm not asked;
#   (u2) stageapp, listed, no code for this user, its data cannot be parked -> ERR-UNPARKED (mode 600), no set, the stage
#     GONE; (u3) with code: case (f), its data untouched;
#   (u4) a list of only longer and shorter names, an empty file, no file, a directory (unreadable) -> cases (a) and (f),
#     and stageapp does not ask pm; (u5) a uid that is not all digits -> the list is not read.
#   No refusal line names the package.
#
# NWP-20261224-45: stageapp first tries to park a listed app that has no code (od_park_listed, which runs hold_ondemand).
#   (p1) data on all four volumes -> OK, the data in the hold, the app off the list and every other name still on it;
#   (p2) an older hold -> merged, the newest file wins, a file only the hold has stays;
#   (p3) one volume that will not move (mv, and then a merge) -> ERR-UNPARKED, every byte still there, still listed;
#   (p4) a live mount on or under one of its dirs, or a media-unders line that names one -> ERR-UNPARKED, NOTHING moved; a
#     mount of an app with a longer name does not refuse;
#   (p5) a mount table that is missing or empty, a pm listing that fails or is empty, a listing that names the app, an app the
#     image ships, no chooser files dir, a Get mark that cannot be written -> ERR-UNPARKED, nothing moved;
#   (p6) the copy fails after the park -> ERR-STAGE, the data in the hold, the app off the list. The sign-in after it is
#     case (P) of test-reap-stale-ondemand.sh;
#   (p7) an older hold beside Android/data or obb while the after-gate marker stands (mediad's lander could write between the
#     merge's copy and its delete) -> ERR-UNPARKED, nothing moved; with no older hold there, or only a CE one -> OK;
#   (p8) the app got code while the park ran -> ERR-UNPARKED, the data in the hold; (p9) a merge that copies for long
#     writes progress lines. Every park leaves the app's name in the chooser's nowhere-getparked, with the names it had.
#   DATA=<words> plants a case's tree: ce de data obb (canonical, file f = NEW-<vol>), hold (an older CE hold), stuckde (the DE
#   hold dir is a file, so mv fails), stuckobb (an obb hold whose f is a directory, so the merge fails), mount=<path under
#   the root>, unders=<path>, nomi and emptymi (no mount table, an empty one), pmfail, pmempty, pmhas, ships, holddata and
#   holdobb (an older hold there), aftergate (the marker), premark (another app's Get mark), nomark (the mark cannot be
#   written), pmlate (the listing names the app once its CE hold is there).
#
# pkgname_ok, od_unparked_has, od_under_pkg, od_no_code, od_getparked_put, od_park_watched, od_park_listed, hold_ondemand, the ODHOLD= line and each arm are extracted BY ANCHOR (a function from `<name>() {` to its first `}` line; an arm from
# `  <op>)` to the arm-closing `    ;;` line), so the extraction works with either guard line. /data/nowhere/fetchapp is
# rewritten to a scratch root and USERDIR points into it; $AGENT is a stub whose behaviour the case picks, and
# stat/chown/restorecon are stubs (chown records its argv). Each case runs under every POSIX shell found (bash, and
# sh/dash/mksh where they are not bash), since the arms are POSIX.
#
#   bash test-appcode-arms.sh            # the cases
#   bash test-appcode-arms.sh --mutate   # ... plus mutations that must each CONVICT the suite
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT

PKG=org.fossify.math
SHELLS=()
seen=" "
for s in bash sh dash mksh; do
  p=$(command -v "$s" 2>/dev/null) || continue
  r=$(readlink -f "$p")
  case "$seen" in *" $r "*) continue ;; esac
  seen="$seen$r "; SHELLS+=("$p")
done

extract_arm() { # <script> <op> -> the arm text, or nothing
  awk -v start="  $2)" '
    $0 == start { on = 1 }
    on { print }
    on && $0 == "    ;;" { exit }' "$1"
}
extract_fn() { # <script> <name> -> the function text, or nothing
  awk -v start="$2() {" '
    $0 == start { on = 1 }
    on { print }
    on && $0 == "}" { exit }' "$1"
}

# volof <ce|de|data|obb> -> that volume's dir for user 12, under a case's root
volof() { case "$1" in ce) echo user/12 ;; de) echo user_de/12 ;; *) echo "media/12/Android/$1" ;; esac; }

# run_case <shell> <helper> <arm> <op> <agent:ok|fail|empty> <chooser:yes|no> <stage:none|apks|noapk|mapks|mlink|mulink>
#   [<cp:none|splitfail|splitcut> [<marker:yes|no> [<kind> [<od:ok|fail> [<uid> [<list> [<code:yes|no>]]]]]]]
#   -> key=value lines
# list: the text of $STATE/od-unparked.<uid>; `none`: no file; `dir`: a directory, which no cat can read. code: whether
# `pm path` finds code for the package. DATA in the environment plants the NWP-20261224-45 trees (the header).
# mapks: the daemon's stage /data/nowhere/matapp/12/<pkg> holds two APKs; mlink: that stage is a link to a dir holding
# them; mulink: matapp/12 is a link to a dir holding <pkg>/ with them.
run_case() {
  local sh="$1" helper="$2" arm="$3" op="$4" agent="$5" chooser="$6" stage="$7" cpmode="${8:-none}" marker="${9:-no}" kind="${10:-}" od="${11:-ok}" uidv="${12:-12}" list="${13-none}" code="${14:-no}" root files log
  root=$(mktemp -d -p "$W")
  files="$root/user/12/com.nowhere.chooser/files"
  mkdir -p "$root/nowhere/fetchapp" "$root/nowhere/matapp" "$root/user/12" "$root/state"
  case "$list" in
    none) ;;
    dir)  mkdir "$root/state/od-unparked.$uidv" ;;
    *)    printf '%s' "$list" > "$root/state/od-unparked.$uidv" ;;
  esac
  if [ "$chooser" = yes ]; then
    mkdir -p "$files/.appcode/other"; : > "$files/.appcode/other/base.apk"
  fi
  local w v ch=com.nowhere.chooser/.nowhere-odhold pmmode=""
  printf '21 1 253:5 / / rw - ext4 /dev/root rw\n' > "$root/mountinfo"
  for w in ${DATA:-}; do
    case "$w" in
      ce|de|data|obb) v=$(volof "$w"); mkdir -p "$root/$v/$PKG"; printf 'NEW-%s' "$w" > "$root/$v/$PKG/f" ;;
      hold)     mkdir -p "$root/user/12/$ch/$PKG"; printf OLD > "$root/user/12/$ch/$PKG/f"; printf ONLY > "$root/user/12/$ch/$PKG/only" ;;
      stuckde)  mkdir -p "$root/user_de/12/com.nowhere.chooser"; : > "$root/user_de/12/$ch" ;;
      stuckobb) mkdir -p "$root/media/12/Android/obb/$ch/$PKG/f"; printf OLD > "$root/media/12/Android/obb/$ch/$PKG/f/old" ;;
      mount=*)  printf '91 21 0:61 / %s rw - fuse /dev/fuse rw\n' "$root/${w#mount=}" >> "$root/mountinfo" ;;
      unders=*) printf '%s\t%s\n' "$root/${w#unders=}" "$root/hidden" >> "$root/state/media-unders" ;;
      nomi)     rm -f "$root/mountinfo" ;;
      emptymi)  : > "$root/mountinfo" ;;
      holddata|holdobb) v="media/12/Android/${w#hold}/$ch/$PKG"; mkdir -p "$root/$v"; printf OLD > "$root/$v/f" ;;
      aftergate) mkdir -p "$root/state/restore-receipts"; printf 'head all\n' > "$root/state/restore-receipts/aftergate.x" ;;
      premark)  printf 'com.other\n' > "$files/nowhere-getparked" ;;
      nomark)   mkdir "$files/nowhere-getparked.tmp" ;;
      pmfail|pmempty|pmhas|pmlate|ships) pmmode="$w" ;;
      *) echo "bad DATA word $w" >&2; exit 2 ;;
    esac
  done
  case "$stage" in
    apks)  mkdir -p "$root/nowhere/fetchapp/$PKG" "$root/orig"
           printf 'base-apk:%s:0123456789' "$PKG" > "$root/orig/base.apk"
           printf 'split-apk:%s:abcdefghijklmnop' "$PKG" > "$root/orig/split_config.apk"
           command cp "$root/orig/base.apk" "$root/orig/split_config.apk" "$root/nowhere/fetchapp/$PKG/"
           printf '%s\t1\n' "$PKG" > "$root/nowhere/fetchapp/$PKG/manifest.line" ;;
    noapk) mkdir -p "$root/nowhere/fetchapp/$PKG"; printf '%s\t1\n' "$PKG" > "$root/nowhere/fetchapp/$PKG/manifest.line" ;;
    mapks|mlink|mulink)
           mkdir -p "$root/orig"
           printf 'base-apk:%s:0123456789' "$PKG" > "$root/orig/base.apk"
           printf 'split-apk:%s:abcdefghijklmnop' "$PKG" > "$root/orig/split_config.apk"
           case "$stage" in
             mapks)  mkdir -p "$root/nowhere/matapp/12/$PKG"
                     command cp "$root/orig/base.apk" "$root/orig/split_config.apk" "$root/nowhere/matapp/12/$PKG/" ;;
             mlink)  mkdir -p "$root/target" "$root/nowhere/matapp/12"
                     command cp "$root/orig/base.apk" "$root/orig/split_config.apk" "$root/target/"
                     ln -s "$root/target" "$root/nowhere/matapp/12/$PKG" ;;
             mulink) mkdir -p "$root/target/$PKG"
                     command cp "$root/orig/base.apk" "$root/orig/split_config.apk" "$root/target/$PKG/"
                     ln -s "$root/target" "$root/nowhere/matapp/12" ;;
           esac ;;
  esac
  printf '#!/bin/sh\nprintf "%%s" "$NOWHERE_OD_CANCEL" > "${0%%/*}/agent.env"\ncase "$AGENT_MODE" in\n ok) mkdir -p "$6/$5" && : > "$6/$5/base.apk"; exit 0;;\n empty) exit 0;;\n *) mkdir -p "$6/$5"; : > "$6/$5/partial"; exit 1;;\nesac\n' \
    > "$root/agent"; chmod +x "$root/agent"
  arm=${arm//\/data\/nowhere\/fetchapp/$root/nowhere/fetchapp}
  arm=${arm//\/data\/nowhere\/matapp/$root/nowhere/matapp}
  # The parking helpers name /data paths, each opened by a double quote, and the mount table.
  helper=$(printf '%s\n' "$helper" | sed -e "s#\"/data/#\"$root/#g" -e "s#/proc/self/mountinfo#$root/mountinfo#g")
  ROOT="$root" PMMODE="$pmmode" OP="$op" PKGN="$PKG" ARM="$arm" HELPER="$helper" AGENT_MODE="$agent" CP_MODE="$cpmode" MARKER="$marker" SKIND="$kind" OD_MODE="$od" UIDV="$uidv" CODE="$code" "$sh" -c '
    LOG="$ROOT/log"; RES="$ROOT/res"; STATE="$ROOT/state"; mkdir -p "$STATE"
    if [ "$MARKER" = yes ]; then : > "$STATE/od-cancel"; fi
    AGENT="$ROOT/agent"; USERDIR="$ROOT/user/12"; uid="$UIDV"; name=x; pass=y; srcunit="$PKGN"; skind="$SKIND"
    pw() { printf "%s" "$1"; }
    stat() { echo 4242; }; restorecon() { :; }
    od_fetch_data() { echo "od_fetch_data $1" >> "$ROOT/od.log"; [ "$OD_MODE" = ok ]; }; od_listed() { return 1; }; od_block_app() { return 0; }; od_unblock_app() { :; }; od_pending_clear() { :; }; od_block_installed() { :; }; od_shipped_prep() { return 0; }; od_park_var() { :; }; od_unf_path() { echo "$STATE/odfetch.$1/unfetched.$2"; }   # NWP-20261130-03
    chown() { echo "chown $*" >> "$ROOT/chown.log"; }
    timeout() { shift 3; "$@"; }
    pm() { echo "pm $*" >> "$ROOT/pm.log"
      case "$PMMODE:$*" in
        pmfail:"list packages --user 12") return 1 ;;
        pmempty:"list packages --user 12") return 0 ;;
        pmlate:"list packages --user 12") echo package:android; if [ -d "$ROOT/user/12/com.nowhere.chooser/.nowhere-odhold/$PKGN" ]; then echo "package:$PKGN"; fi; return 0 ;;
        *:"list packages --user 12") echo package:android; if [ "$CODE" = yes ] || [ "$PMMODE" = pmhas ]; then echo "package:$PKGN"; fi; return 0 ;;
        ships:"list packages -s -u") echo package:android; echo "package:$PKGN"; return 0 ;;
        *:"list packages -s -u") echo package:android; return 0 ;;
        *:"list packages -3 -u") return 0 ;;
      esac
      if [ "$CODE" = yes ] && [ "$*" = "path --user $UIDV $PKGN" ]; then echo "package:/data/app/x/base.apk"; else return 1; fi; }
    sleep() { command sleep 0.1; }; cutoff_prog() { echo "$1" >> "$ROOT/prog.log"; }   # od_park_watched
    case "$CP_MODE" in
      growcp) OD_GROW_EVERY=1; cp() { if [ "$1" = -a ]; then for _g in 1 2 3; do head -c 200000 /dev/zero > "$3/grow$_g"; command sleep 0.5; done; fi; command cp "$@"; } ;;
      splitfail) cp() { case "$1" in *split_config.apk) return 1 ;; esac; command cp "$@"; } ;;
      splitcut)  cp() { case "$1" in *split_config.apk) _d="$2"; [ -d "$_d" ] && _d="$_d/${1##*/}"; head -c 4 "$1" > "$_d"; return 0 ;; esac; command cp "$@"; } ;;
    esac
    eval "$HELPER"
    eval "case $OP in
$ARM
esac"
    ' >/dev/null 2>&1 </dev/null
  printf 'reply=%s\n' "$(cat "$root/res" 2>/dev/null)"
  [ -e "$root/res" ] && printf 'mode=%s\n' "$(stat -c %a "$root/res")"
  [ -e "$root/pm.log" ] && echo ASKED-PM
  grep -q 'app REFUSED: .*(NWP-20270107-36)' "$root/log" 2>/dev/null && echo LOG-REFUSED
  grep -qF "$PKG" "$root/log" 2>/dev/null && echo LOG-NAMES-PKG
  for w in ce de data obb; do
    v="$root/$(volof "$w")"
    [ -f "$v/$PKG/f" ] && printf 'canon-%s=%s\n' "$w" "$(cat "$v/$PKG/f")"
    [ -f "$v/$ch/$PKG/f" ] && printf 'held-%s=%s\n' "$w" "$(cat "$v/$ch/$PKG/f")"
  done
  [ -f "$root/user/12/$ch/$PKG/only" ] && printf 'held-only=%s\n' "$(cat "$root/user/12/$ch/$PKG/only")"
  [ -f "$root/media/12/Android/obb/$ch/$PKG/f/old" ] && echo OLD-OBB-KEPT
  [ -f "$files/nowhere-getparked" ] && printf 'getmark=%s;\ngetmode=%s\n' "$(tr '\n' ',' < "$files/nowhere-getparked")" "$(stat -c %a "$files/nowhere-getparked")"
  [ -f "$root/prog.log" ] && grep -qx od "$root/prog.log" && echo PROGRESS
  [ -f "$root/state/od-unparked.12" ] && printf 'list=%s;\n' "$(tr '\n' ',' < "$root/state/od-unparked.12")"
  [ -f "$root/state/od-unparked.12" ] && printf 'listmode=%s\n' "$(stat -c %a "$root/state/od-unparked.12")"
  [ -n "$(find "$root/state" -maxdepth 1 -type f ! -name 'od-unparked.*' ! -name media-unders ! -name od-cancel 2>/dev/null)" ] && echo STATE-LITTER
  [ -e "$root/state/od-unparked.12.tmp" ] && echo STATE-LITTER
  [ -e "$files/.appcode/$PKG" ] && echo HAVE-PKG
  [ -e "$files/.appcode/$PKG/base.apk" ] && echo HAVE-BASE
  [ -e "$files/.appcode/$PKG/split_config.apk" ] && echo HAVE-SPLIT
  cmp -s "$root/orig/base.apk" "$files/.appcode/$PKG/base.apk" 2>/dev/null && echo BASE-WHOLE
  cmp -s "$root/orig/split_config.apk" "$files/.appcode/$PKG/split_config.apk" 2>/dev/null && echo SPLIT-WHOLE
  [ -e "$files/.appcode/other/base.apk" ] && echo HAVE-SIBLING
  [ -e "$root/nowhere/fetchapp/$PKG" ] && echo HAVE-STAGE
  { [ -e "$root/nowhere/matapp/12/$PKG" ] || [ -L "$root/nowhere/matapp/12/$PKG" ]; } && echo HAVE-MSTAGE
  { [ -f "$root/target/base.apk" ] && [ -f "$root/target/split_config.apk" ]; } && echo TARGET-INTACT
  { [ -f "$root/target/$PKG/base.apk" ] && [ -f "$root/target/$PKG/split_config.apk" ]; } && echo UTARGET-INTACT
  [ -f "$root/od.log" ] && echo RAN-ODFETCH
  [ -e "$root/user/12/com.nowhere.chooser" ] && echo HAVE-CHOOSER
  [ -e "$files/.appcode" ] && [ "$chooser" = no ] && echo MADE-APPCODE
  log=$(grep -o 'materializeapp [^ ]* CANCELLED for a sign-out' "$root/log" 2>/dev/null)
  [ -n "$log" ] && printf 'cancellog=%s\n' "$log"
  [ -f "$root/agent.env" ] && printf 'odenv=%s\n' "$(sed "s#$root#ROOT#g" "$root/agent.env")"
  log=$(grep -o 'stageapp [^ ]* FAILED ([^)]*)' "$root/log" 2>/dev/null)
  [ -n "$log" ] && printf 'log=%s\n' "$log"
  [ -f "$files/.appcode/manifest.tsv" ] && printf 'manifest=%s\n' "$(tr '\t\n' '  ' < "$files/.appcode/manifest.tsv")"
  [ -f "$root/chown.log" ] && sed "s#$root#ROOT#g" "$root/chown.log" | sed 's/^/chown: /'
  command rm -rf "$root"
  return 0
}

suite() {
  local f="$1" quiet="${2:-}" only="${3:-}" p=0 x=0 helper unp marm sarm sh out tag k near what list all rest still
  ok(){ p=$((p+1)); [ -n "$quiet" ] || printf '  ok    %s\n' "$1"; }
  no(){ x=$((x+1)); [ -n "$quiet" ] || printf '  FAIL  %s\n' "$1"; }
  has() { case "$out" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
  # expect <label> <present...> -- <absent...>
  expect() {
    local label="$1" w bad="" present=1; shift
    for w in "$@"; do
      if [ "$w" = -- ]; then present=0; continue; fi
      if [ "$present" = 1 ]; then has "$w" || bad="$bad missing[$w]"; else has "$w" && bad="$bad unwanted[$w]"; fi
    done
    if [ -z "$bad" ]; then ok "$tag $label"; else no "$tag $label:$bad  got: $(tr '\n' ' ' <<<"$out")"; fi
  }
  helper=$(extract_fn "$f" pkgname_ok)
  case "$helper" in *'return 1'*'return 0'*) ;; *) echo "EXTRACTION FAILED -- pkgname_ok moved in $f" >&2; return 2 ;; esac
  unp=$(extract_fn "$f" od_unparked_has)
  case "$unp" in *'od-unparked.'*'return 1'*) ;; *) echo "EXTRACTION FAILED -- od_unparked_has moved in $f" >&2; return 2 ;; esac
  helper="$helper
$unp
$(grep -m1 '^ODHOLD=' "$f")"
  for k in od_under_pkg od_no_code od_getparked_put od_park_watched od_park_listed hold_ondemand; do
    unp=$(extract_fn "$f" "$k")
    case "$unp" in "$k() {"*"}") ;; *) echo "EXTRACTION FAILED -- $k moved in $f" >&2; return 2 ;; esac
    helper="$helper
$unp"
  done
  # near: two names that hold PKG and one that PKG holds, never PKG itself
  near="$PKG.pro
com.$PKG
${PKG%.*}
"
  marm=$(extract_arm "$f" materializeapp)
  case "$marm" in *'restore-app'*'ERR-FETCH'*) ;; *) echo "EXTRACTION FAILED -- the materializeapp arm moved in $f" >&2; return 2 ;; esac
  sarm=$(extract_arm "$f" stageapp)
  case "$sarm" in *'fetchapp'*'ERR-STAGE'*) ;; *) echo "EXTRACTION FAILED -- the stageapp arm moved in $f" >&2; return 2 ;; esac
  for sh in "${SHELLS[@]}"; do
    [ -z "$only" ] || [ "$sh" = "$only" ] || continue
    tag="[${sh##*/}]"
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes none)
    expect "materializeapp (a) fetched -> OK, set present, sibling kept" "reply=OK $PKG" HAVE-BASE HAVE-SIBLING
    expect "materializeapp (a) chowns the set to the chooser dir's owner" "chown: chown -R 4242:4242 ROOT/user/12/com.nowhere.chooser/files/.appcode"
    out=$(run_case "$sh" "$helper" "$marm" materializeapp fail yes none)
    expect "materializeapp (b) agent exit 1 -> ERR-FETCH, no set, (d) sibling kept" "reply=ERR-FETCH" HAVE-SIBLING -- HAVE-PKG HAVE-BASE
    out=$(run_case "$sh" "$helper" "$marm" materializeapp empty yes none)
    expect "materializeapp (c) agent exit 0 but no dir -> ERR-FETCH, no set, (d) sibling kept" "reply=ERR-FETCH" HAVE-SIBLING -- HAVE-PKG
    out=$(run_case "$sh" "$helper" "$marm" materializeapp fail yes none none yes)
    expect "materializeapp (A1) agent exit 1 with the sign-out marker -> ERR-CANCELLED, no set, logged, sibling kept" \
      "reply=ERR-CANCELLED" "cancellog=materializeapp $PKG CANCELLED for a sign-out" HAVE-SIBLING -- HAVE-PKG HAVE-BASE reply=ERR-FETCH
    out=$(run_case "$sh" "$helper" "$marm" materializeapp fail yes none none no)
    expect "materializeapp (A2) agent exit 1 without the marker -> ERR-FETCH, not cancelled" "reply=ERR-FETCH" -- ERR-CANCELLED cancellog=
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes none none yes)
    expect "materializeapp (A3) a set that landed whole with the marker present is kept -> OK" "reply=OK $PKG" HAVE-BASE -- ERR-CANCELLED cancellog=
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes none none no)
    expect "materializeapp (A4) the agent sees NOWHERE_OD_CANCEL=\$STATE/od-cancel" "odenv=ROOT/state/od-cancel"
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok no none)
    expect "materializeapp (e) no chooser dir -> ERR-FETCH, nothing created" "reply=ERR-FETCH" -- HAVE-CHOOSER HAVE-PKG MADE-APPCODE

    out=$(run_case "$sh" "$helper" "$sarm" stageapp fail yes apks)
    expect "stageapp (f) two APKs -> OK, both copied, manifest line appended, stage GONE, (j) sibling kept" \
      "reply=OK $PKG" HAVE-BASE HAVE-SPLIT HAVE-SIBLING "manifest=$PKG 1" -- HAVE-STAGE
    expect "stageapp (m) both copies byte-identical to the stage content" BASE-WHOLE SPLIT-WHOLE
    expect "stageapp (f) chowns the set to the chooser dir's owner" "chown: chown -R 4242:4242 ROOT/user/12/com.nowhere.chooser/files/.appcode"
    out=$(run_case "$sh" "$helper" "$sarm" stageapp fail yes noapk)
    expect "stageapp (g) no *.apk -> ERR-STAGE, no set, stage GONE, (j) sibling kept" "reply=ERR-STAGE" HAVE-SIBLING "log=stageapp $PKG FAILED (0 of 0 apk copied whole)" -- HAVE-PKG HAVE-STAGE
    out=$(run_case "$sh" "$helper" "$sarm" stageapp fail yes apks splitfail)
    expect "stageapp (k) split cp fails -> ERR-STAGE, no set, no manifest line, stage GONE, sibling kept" \
      "reply=ERR-STAGE" HAVE-SIBLING "log=stageapp $PKG FAILED (1 of 2 apk copied whole)" -- HAVE-PKG HAVE-BASE HAVE-SPLIT HAVE-STAGE manifest=
    out=$(run_case "$sh" "$helper" "$sarm" stageapp fail yes apks splitcut)
    expect "stageapp (l) split copied cut (cp exit 0) -> ERR-STAGE, no set, no manifest line, stage GONE" \
      "reply=ERR-STAGE" HAVE-SIBLING "log=stageapp $PKG FAILED (1 of 2 apk copied whole)" -- HAVE-PKG HAVE-BASE HAVE-SPLIT HAVE-STAGE manifest=
    out=$(run_case "$sh" "$helper" "$sarm" stageapp fail no apks)
    expect "stageapp (h) no chooser dir -> ERR-STAGE, stage GONE" "reply=ERR-STAGE" -- HAVE-STAGE HAVE-PKG HAVE-CHOOSER
    out=$(run_case "$sh" "$helper" "$sarm" stageapp fail yes none)
    expect "stageapp (i) no stage dir -> ERR-STAGE, no set, (j) sibling kept" "reply=ERR-STAGE" HAVE-SIBLING -- HAVE-PKG HAVE-STAGE

    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes mapks none no staged ok)
    expect "materializeapp (s1) staged set + data OK -> OK, both copied whole, stage GONE, restore-app never run" \
      "reply=OK $PKG" HAVE-BASE HAVE-SPLIT BASE-WHOLE SPLIT-WHOLE HAVE-SIBLING RAN-ODFETCH -- HAVE-MSTAGE odenv=
    expect "materializeapp (s1) chowns the set to the chooser dir's owner" "chown: chown -R 4242:4242 ROOT/user/12/com.nowhere.chooser/files/.appcode"
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes mapks none no staged fail)
    expect "materializeapp (s2) the data fetch fails -> ERR-FETCH, no set, stage GONE" \
      "reply=ERR-FETCH" HAVE-SIBLING -- HAVE-PKG HAVE-MSTAGE odenv= "reply=OK"
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes none none no staged ok)
    expect "materializeapp (s3) no stage dir -> ERR-FETCH, restore-app never run" "reply=ERR-FETCH" -- HAVE-PKG odenv= RAN-ODFETCH
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes mlink none no staged ok)
    expect "materializeapp (s4) the stage is a link -> ERR-FETCH, the target untouched" \
      "reply=ERR-FETCH" TARGET-INTACT -- HAVE-PKG odenv= RAN-ODFETCH
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes mulink none no staged ok)
    expect "materializeapp (s4b) matapp/<uid> is a link -> ERR-FETCH, the target untouched" \
      "reply=ERR-FETCH" UTARGET-INTACT -- HAVE-PKG odenv= RAN-ODFETCH
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes mapks splitfail no staged ok)
    expect "materializeapp (s5) a split cp fails -> ERR-FETCH, no set, stage GONE" \
      "reply=ERR-FETCH" HAVE-SIBLING -- HAVE-PKG HAVE-BASE HAVE-SPLIT HAVE-MSTAGE odenv=
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes mapks splitcut no staged ok)
    expect "materializeapp (s5) a split copied cut (cp exit 0) -> ERR-FETCH, no set, stage GONE" \
      "reply=ERR-FETCH" HAVE-SIBLING -- HAVE-PKG HAVE-BASE HAVE-SPLIT HAVE-MSTAGE odenv=
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes mapks splitcut yes staged ok)
    expect "materializeapp (s5c) a cut copy with the sign-out marker -> ERR-CANCELLED, no set, stage GONE" \
      "reply=ERR-CANCELLED" "cancellog=materializeapp $PKG CANCELLED for a sign-out" -- HAVE-PKG HAVE-MSTAGE reply=ERR-FETCH
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes mapks none no "" ok)
    expect "materializeapp (s6) an empty kind is case (a): restore-app runs, the daemon's stage is not read" \
      "reply=OK $PKG" HAVE-BASE "odenv=ROOT/state/od-cancel" HAVE-MSTAGE -- HAVE-SPLIT
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes mapks none no staged ok 1a)
    expect "materializeapp (s7) a uid that is not all digits -> ERR-FETCH, restore-app never run" \
      "reply=ERR-FETCH" -- HAVE-PKG odenv= RAN-ODFETCH

    # NWP-20270107-36
    for k in "" staged; do
      out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes mapks none no "$k" ok 12 "com.a
$PKG
")
      expect "materializeapp (u1) listed, kind '$k' -> ERR-UNPARKED, nothing fetched, sibling and staged set left" \
        "reply=ERR-UNPARKED" mode=600 LOG-REFUSED HAVE-SIBLING HAVE-MSTAGE -- HAVE-PKG RAN-ODFETCH odenv= ASKED-PM LOG-NAMES-PKG chown:
    done
    out=$(DATA="ce pmfail" run_case "$sh" "$helper" "$sarm" stageapp fail yes apks none no "" ok 12 "$PKG
" no)
    expect "stageapp (u2) listed, no code, not parkable -> ERR-UNPARKED, no set, stage GONE, sibling kept" \
      "reply=ERR-UNPARKED" mode=600 LOG-REFUSED HAVE-SIBLING ASKED-PM canon-ce=NEW-ce -- HAVE-PKG HAVE-STAGE manifest= LOG-NAMES-PKG chown: ERR-STAGE
    out=$(DATA="ce data" run_case "$sh" "$helper" "$sarm" stageapp fail yes apks none no "" ok 12 "$PKG
" yes)
    expect "stageapp (u3) listed, with code -> OK, as case (f), its data untouched and still listed" \
      "reply=OK $PKG" BASE-WHOLE SPLIT-WHOLE HAVE-SIBLING "manifest=$PKG 1" canon-ce=NEW-ce canon-data=NEW-data "list=$PKG,;" -- HAVE-STAGE LOG-REFUSED held-
    for what in near empty none dir; do
      case "$what" in near) list="$near" ;; empty) list="" ;; *) list="$what" ;; esac
      out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes none none no "" ok 12 "$list")
      expect "materializeapp (u4) list '$what' -> OK, as case (a)" "reply=OK $PKG" HAVE-BASE HAVE-SIBLING RAN-ODFETCH -- LOG-REFUSED
      out=$(run_case "$sh" "$helper" "$sarm" stageapp fail yes apks none no "" ok 12 "$list" no)
      expect "stageapp (u4) list '$what' -> OK, as case (f), pm not asked" \
        "reply=OK $PKG" BASE-WHOLE SPLIT-WHOLE HAVE-SIBLING "manifest=$PKG 1" -- HAVE-STAGE LOG-REFUSED ASKED-PM
    done
    out=$(run_case "$sh" "$helper" "$marm" materializeapp ok yes none none no "" ok 1a "$PKG
")
    expect "materializeapp (u5) a uid that is not all digits: its list is not read" "reply=OK $PKG" -- LOG-REFUSED

    # NWP-20261224-45. get <DATA words> [<cp mode> [<chooser>]]: one store Get of a listed app with no code.
    get() { out=$(DATA="$1" run_case "$sh" "$helper" "$sarm" stageapp fail "${3:-yes}" apks "${2:-none}" no "" ok 12 "com.a
$PKG
$near" no); }
    all="held-ce=NEW-ce held-de=NEW-de held-data=NEW-data held-obb=NEW-obb"
    rest="list=com.a,$PKG.pro,com.$PKG,${PKG%.*},;"
    still="list=com.a,$PKG,$PKG.pro,com.$PKG,${PKG%.*},;"
    get "ce de data obb"
    expect "stageapp (p1) data on four volumes -> OK, all of it in the hold, only this app off the list" \
      "reply=OK $PKG" BASE-WHOLE SPLIT-WHOLE $all "$rest" listmode=600 "getmark=$PKG,;" getmode=600 "chown: chown 4242:4242 ROOT/user/12/com.nowhere.chooser/files/nowhere-getparked.tmp" -- canon- LOG-REFUSED HAVE-STAGE STATE-LITTER
    get ""
    expect "stageapp (p1) listed with nothing left in place -> OK, off the list" "reply=OK $PKG" "$rest" -- LOG-REFUSED held-
    get "ce premark"
    expect "stageapp (p1) another app's Get mark is kept" "reply=OK $PKG" "getmark=com.other,$PKG,;" -- LOG-REFUSED
    get "ce hold"
    expect "stageapp (p2) an older hold is merged, newest wins, its own file kept" \
      "reply=OK $PKG" held-ce=NEW-ce held-only=ONLY "$rest" -- canon- LOG-REFUSED
    get "ce de data stuckde"
    expect "stageapp (p3) DE will not move -> ERR-UNPARKED, nothing deleted, still listed" \
      "reply=ERR-UNPARKED" LOG-REFUSED held-ce=NEW-ce canon-de=NEW-de held-data=NEW-data "$still" "getmark=$PKG,;" -- HAVE-PKG HAVE-STAGE STATE-LITTER
    get "ce obb stuckobb"
    expect "stageapp (p3) the obb merge fails -> ERR-UNPARKED, both copies kept, still listed" \
      "reply=ERR-UNPARKED" LOG-REFUSED held-ce=NEW-ce canon-obb=NEW-obb OLD-OBB-KEPT "$still" -- HAVE-PKG HAVE-STAGE
    for k in "mount=media/12/Android/data/$PKG/files/x" "mount=user/12/$PKG" "mount=media/12/Android/obb/$PKG/y" "mount=user_de/12/$PKG/z" "unders=media/12/Android/data/$PKG/files/x"; do
      get "ce de data obb $k"
      expect "stageapp (p4) ${k%%=*} at ${k#*=} -> ERR-UNPARKED, nothing moved" \
        "reply=ERR-UNPARKED" LOG-REFUSED canon-ce=NEW-ce canon-de=NEW-de canon-data=NEW-data canon-obb=NEW-obb "$still" -- held- HAVE-PKG HAVE-STAGE LOG-NAMES-PKG getmark=
    done
    get "ce data mount=media/12/Android/data/$PKG.pro/files/x unders=media/12/Android/data/$PKG.pro/files/x"
    expect "stageapp (p4) a mount of an app with a longer name does not refuse" "reply=OK $PKG" held-ce=NEW-ce held-data=NEW-data -- canon- LOG-REFUSED
    for k in nomi emptymi pmfail pmempty pmhas ships nomark; do
      get "ce data $k"
      expect "stageapp (p5) $k -> ERR-UNPARKED, nothing moved" \
        "reply=ERR-UNPARKED" LOG-REFUSED canon-ce=NEW-ce canon-data=NEW-data "$still" -- held- HAVE-PKG HAVE-STAGE LOG-NAMES-PKG STATE-LITTER
    done
    get "ce" none no
    expect "stageapp (p5) no chooser files dir -> ERR-UNPARKED, none is made" "reply=ERR-UNPARKED" canon-ce=NEW-ce -- held- HAVE-CHOOSER HAVE-STAGE
    get "ce de data obb" splitfail
    expect "stageapp (p6) the copy fails after the park -> ERR-STAGE, the data kept in the hold, off the list" \
      "reply=ERR-STAGE" $all "$rest" "getmark=$PKG,;" -- canon- HAVE-PKG HAVE-STAGE manifest= LOG-REFUSED
    for k in data obb; do
      get "ce $k hold$k aftergate"
      expect "stageapp (p7) an older $k hold and the after-gate marker -> ERR-UNPARKED, nothing moved" \
        "reply=ERR-UNPARKED" LOG-REFUSED canon-ce=NEW-ce "canon-$k=NEW-$k" "held-$k=OLD" "$still" -- held-ce HAVE-PKG HAVE-STAGE getmark=
      get "ce $k hold$k"
      expect "stageapp (p7) the same with no marker -> merged, newest wins" "reply=OK $PKG" "held-$k=NEW-$k" -- canon- LOG-REFUSED
    done
    get "ce data hold aftergate"
    expect "stageapp (p7) the marker, but only an older CE hold -> OK" "reply=OK $PKG" held-ce=NEW-ce held-data=NEW-data -- canon- LOG-REFUSED
    get "ce data pmlate"
    expect "stageapp (p8) the app got code during the park -> ERR-UNPARKED, the data in the hold" \
      "reply=ERR-UNPARKED" LOG-REFUSED held-ce=NEW-ce held-data=NEW-data "$still" -- canon- HAVE-PKG HAVE-STAGE
    get "ce hold" growcp
    expect "stageapp (p9) a merge that copies for long writes progress" "reply=OK $PKG" held-ce=NEW-ce held-only=ONLY PROGRESS -- canon- LOG-REFUSED
  done
  [ -n "$quiet" ] || printf 'shells: %s\n%d passed, %d failed\n' "${SHELLS[*]}" "$p" "$x"
  [ "$x" = 0 ]
}

if [ "$MUTATE" = no ]; then suite "$SUT"; exit $?; fi

suite "$SUT" || { echo "baseline suite fails; fix it before mutating" >&2; exit 1; }
echo "-- mutations (each must be CONVICTED) --"
fail=0; tmp=$(mktemp -d -p "$W")
convict() { # <label> <mutant script>
  if cmp -s "$2" "$SUT"; then echo "  MUTANT FAILED TO APPLY: $1" >&2; fail=1; return; fi
  # every shell must convict on its own: a mutant that one shell still passes SURVIVED there
  local s
  for s in "${SHELLS[@]}"; do
    if suite "$2" quiet "$s" >/dev/null 2>&1; then echo "  SURVIVED  $1 [${s##*/}]"; fail=1; else echo "  convicted $1 [${s##*/}]"; fi
  done
}
# mut_arm <label> <op> <from> <to>: replace the first literal <from> inside the <op> arm with <to>
mut_arm() {
  local m="$tmp/m.sh"
  awk -v start="  $2)" -v from="$3" -v to="$4" '
    $0 == start { on = 1 }
    on && !done && index($0, from) {
      done = 1
      i = index($0, from); $0 = substr($0, 1, i - 1) to substr($0, i + length(from))
    }
    on && $0 == "    ;;" { on = 0 }
    { print }' "$SUT" > "$m"
  convict "$1" "$m"
}
mut_arm "materializeapp: failure branch keeps the half-made set" materializeapp '      rm -rf "$APPCODE/$pkg"' '      :'
mut_arm "materializeapp: success no longer requires the dir"      materializeapp '&& [ -d "$APPCODE/$pkg" ]; then' '&& true; then'
mut_arm "materializeapp A5: the sign-out marker test removed"     materializeapp '[ -e "$STATE/od-cancel" ]' 'false'
mut_arm "materializeapp A6: the agent is not told the marker path" materializeapp ' NOWHERE_OD_CANCEL="$STATE/od-cancel"' ''
mut_arm "materializeapp A7: the marker is checked on the success path" materializeapp 'echo "OK $pkg" > "$RES"' 'if [ -e "$STATE/od-cancel" ]; then echo "ERR-CANCELLED" > "$RES"; else echo "OK $pkg" > "$RES"; fi'
mut_arm "materializeapp s3: a missing stage falls back to restore-app" materializeapp '_mbad="no stage"' 'skind=""'
mut_arm "materializeapp s4: the stage link check removed"           materializeapp ' || [ -L "/data/nowhere/matapp/$uid/$pkg" ]' ''
mut_arm "materializeapp s1: the copy leaves the stage"              materializeapp '      rm -rf "$MSTAGE"' '      :'
mut_arm "materializeapp s2: a failed data fetch leaves the stage"   materializeapp 'if [ -n "$MSTAGE" ]; then rm -rf "$MSTAGE"; fi' ':'
mut_arm "materializeapp s5: the staged copy is not compared"        materializeapp ' && cmp -s "$_a" "$_d"' ''
mut_arm "stageapp: success path leaves the stage"                 stageapp '      rm -rf "$STAGE"  ' '      :  '
mut_arm "stageapp: no stage/chooser dir leaves the stage"         stageapp 'rm -rf "$STAGE" 2>/dev/null' ':'
mut_arm "stageapp: no apk landed keeps the half-made set (g)"     stageapp 'rm -rf "$APPCODE/$pkg"; echo "[roamd] stageapp $pkg FAILED ($n of' 'echo "[roamd] stageapp $pkg FAILED ($n of'
mut_arm "stageapp S1: OK on any copied apk, not all of them"      stageapp '[ "$n" -eq "$want" ]' 'true'
mut_arm "stageapp S2: the copy is no longer compared to the stage" stageapp ' && cmp -s "$_a" "$_d"' ''
mut_arm "stageapp S3: manifest line appended before the verdict"  stageapp '[ "$whole" = yes ] && [ -f "$STAGE/manifest.line" ]' '[ -f "$STAGE/manifest.line" ]'
mut_arm "stageapp S4: a shortfall keeps the half-made set (k)"    stageapp 'rm -rf "$APPCODE/$pkg"; echo "[roamd] stageapp $pkg FAILED ($n of' 'echo "[roamd] stageapp $pkg FAILED ($n of'
mut_arm "stageapp: pre-copy clear widened to all of .appcode"     stageapp 'rm -rf "$APPCODE/$pkg"       ' 'rm -rf "$APPCODE"            '
# NWP-20270107-36
# mut_fn <label> <function> <from> <to>: replace the first literal <from> inside <function> with <to>
mut_fn() {
  local m="$tmp/m.sh"
  awk -v start="$2() {" -v from="$3" -v to="$4" '
    $0 == start { on = 1 }
    on && !done && index($0, from) {
      done = 1
      i = index($0, from); $0 = substr($0, 1, i - 1) to substr($0, i + length(from))
    }
    on && $0 == "}" { on = 0 }
    { print }' "$SUT" > "$m"
  convict "$1" "$m"
}
mut_arm "materializeapp u1: the unparked check removed"           materializeapp 'if od_unparked_has "$pkg"; then' 'if false; then'
mut_arm "materializeapp u1: a listed package answers ERR-FETCH"   materializeapp 'ERR-UNPARKED' 'ERR-FETCH'
mut_arm "materializeapp u1: the refusal line names the package"   materializeapp 'materializeapp REFUSED: ' 'materializeapp REFUSED: $pkg '
mut_arm "stageapp u2: the unparked check removed"                 stageapp 'if od_unparked_has "$pkg" && ' 'if false && '
mut_arm "stageapp u2: the refusal keeps the stage"                stageapp 'rm -rf "$STAGE"; echo "[roamd] stageapp REFUSED' 'echo "[roamd] stageapp REFUSED'
mut_arm "stageapp u3: a listed app that has code is refused"      stageapp '[ -z "$(timeout -k 2 20 pm path --user "$uid" "$pkg" </dev/null 2>/dev/null)" ]' 'true'
mut_fn "od_unparked_has u4: the match without its newlines"       od_unparked_has '*"$_nl$1$_nl"*' '*"$1"*'
mut_fn "od_unparked_has u4: an unreadable list refuses"           od_unparked_has '2>/dev/null) || return 1' '2>/dev/null) || return 0'
mut_fn "od_unparked_has u5: the uid check removed"                od_unparked_has 'in ""|*[!0-9]*) return 1 ;; esac' 'in "") return 1 ;; esac'
# NWP-20261224-45
mut_arm "stageapp p1: a listed app is refused without a try to park" stageapp '! od_park_listed "$pkg"' 'true'
mut_arm "stageapp p3: a failed park goes on to the install"       stageapp '! od_park_listed "$pkg"' '! { od_park_listed "$pkg" || :; }'
mut_arm "stageapp u2: the refusal answers ERR-STAGE"              stageapp 'echo "ERR-UNPARKED"' 'echo "ERR-STAGE"'
mut_fn "od_park_listed p1: the app stays on the list"             od_park_listed 'mv -f "$_u.tmp" "$_u"' ':'
mut_fn "od_park_listed p1: the whole list is dropped"             od_park_listed 'grep -vxF -- "$1" "$_u"' ':'
mut_fn "od_park_listed p1: a name that holds the app's is dropped" od_park_listed 'grep -vxF' 'grep -vF'
mut_fn "od_park_listed p1: the one-line list is left behind"      od_park_listed '  rm -f "$_f"' '  :'
mut_fn "od_park_listed p3: the paths are not checked again"       od_park_listed 'if [ -e "$_v/$1" ] || [ -L "$_v/$1" ]; then return 1; fi' ':'
mut_fn "od_park_listed p4: the mount table is not asked"          od_park_listed 'if od_under_pkg "$1" "$_mp"; then' 'if false; then'
mut_fn "od_park_listed p4: media-unders is not asked"             od_park_listed 'if od_under_pkg "$1" "$_t"; then' 'if false; then'
mut_fn "od_under_pkg p4: only a mount ON a dir counts"            od_under_pkg '|"$_v/$1"/*)' ')'
mut_fn "od_under_pkg p4: only a mount UNDER a dir counts"         od_under_pkg '"$_v/$1"|' ''
mut_fn "od_under_pkg p4: a longer name counts"                    od_under_pkg '"$_v/$1"/*' '"$_v/$1"*'
mut_fn "od_under_pkg p4: the obb dir is not looked at"            od_under_pkg ' "/data/media/$uid/Android/obb"' ''
mut_fn "od_park_listed p5: a mount table with no line passes"     od_park_listed '_n=0 _f' '_n=1 _f'
mut_fn "od_no_code p5: a failed pm listing passes"            od_no_code '2>/dev/null) || return 1' '2>/dev/null) || _l=x'
mut_fn "od_no_code p5: an empty pm listing passes"            od_no_code '[ -n "$_l" ] || return 1' ':'
mut_fn "od_no_code p5: a listing that names the app passes"   od_no_code '*"${_nl}package:$1$_nl"*) return 1' '*"${_nl}package:$1$_nl"*) :'
mut_fn "od_park_listed p5: code is not asked before the move"     od_park_listed 'od_no_code "$1" || return 1' ':'
mut_fn "od_park_listed p1: no Get mark is written"                od_park_listed 'od_getparked_put "$uid" "${_l:+$_l$_nl}$1$_nl"' ':'
mut_fn "od_park_listed p1: the other Get marks are dropped"       od_park_listed '${_l:+$_l$_nl}' ''
mut_fn "od_park_listed p5: a mark that cannot be written passes"  od_park_listed '$1$_nl" || return 1 ;;' '$1$_nl" || : ;;'
mut_fn "od_park_listed p7: the after-gate marker is not asked"    od_park_listed 'if [ -e "$_t" ] || [ -L "$_t" ]; then return 1; fi' ':'
mut_fn "od_park_listed p7: a CE hold refuses too"                 od_park_listed '*/Android/*) ;; *) continue ;;' '*) ;;'
mut_fn "od_park_listed p8: code is not asked after the move"      od_park_listed 'if ! od_no_code "$1"; then' 'if false; then'
mut_fn "od_park_listed p9: a merge is not watched"                od_park_listed 'if [ -n "$_w" ]; then' 'if false; then'
mut_fn "od_park_watched p9: no progress line"                     od_park_watched 'cutoff_prog od' ':'
mut_fn "od_getparked_put p1: the mark is not the chooser's"       od_getparked_put 'chown "$_o:$_o" "$_g.tmp"' ':'
mut_fn "hold_ondemand p1: the one-line list is not read"          hold_ondemand '[ -z "${2:-}" ] || ak=$2' ':'
command rm -rf "$tmp"
[ "$fail" = 0 ] && echo "all mutants convicted" || { echo "SOME MUTANTS SURVIVED OR FAILED"; exit 1; }
