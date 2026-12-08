#!/usr/bin/env bash
# test-drm-roam.sh [<nowhere_roamd.sh>] [--mutate] -- the profile's DRM licenses and per-origin certificates roam in the
# #drm scope (NWP-20261219-01; docs/product-decisions.md 2026-11-26), run for real.
#
# roamd's DRM ROAMING block (drm_trace, drm_capture, drm_push, drm_count, drm_lay), the cleanstorage reap's
# DRM-REAP block, btpark's park, the drmparkpush op and drm_wipe are extracted from nowhere_roamd.sh BY ANCHOR, never
# copied, and run against a fake store (DRM_STORE) and a fake agent under one `mktemp -d` root. The fake agent copies
# the stage it is handed into <root>/heads/<scope> (one directory per head, replaced only by a push that exits 0).
#   (a) the reap seals exactly the store's .lic and cert<hash>.bin files, then the wipe leaves only the provisioning names;
#   (b) the lay-down writes them back 1013:1013 0600 and touches no provisioning file;
#   (c) a provisioning name or a dotfile in the stage is never laid down;
#   (d) with another session live the reap neither seals nor wipes; the cold-lock park + reap path pushes from the
#       park at the cold lock (drmparkpush) and the reap removes the park only; a blocked push ends inside its bound
#       and, with roamd's real pw, leaves no staged credential behind;
#   (e) a sign-in over a live session lays nothing and logs the skipped count;
#   (f) no file name in any log line;
#   (g) the Go assertions (the purge of a deleted profile's #drm head, the scope lists, the cold-lock order and tie
#       state): `go test -run` in core/agent.
# Each case runs under each shell found (bash, dash, mksh; sh only when it is a distinct binary). --mutate applies each
# mutant to a copy (shell) or a Go overlay (Go), requires exactly one match, a parse / compile, and the named FAIL line.
#
#   bash test-drm-roam.sh            # the cases
#   bash test-drm-roam.sh --mutate   # ... plus mutations that must each CONVICT the suite
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
HERE=$(cd "$(dirname "$0")" && pwd)
SUT="${SUT:-$HERE/nowhere_roamd.sh}"
AGENTDIR="${AGENTDIR:-$HERE/../../agent}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

SHELLS=()
if [ -n "${ONLY_SHELL:-}" ]; then
  command -v "$ONLY_SHELL" >/dev/null 2>&1 || { echo "FAIL  ONLY_SHELL=$ONLY_SHELL is not an available shell"; exit 2; }
  SHELLS=("$ONLY_SHELL")
else
  for s in bash dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS+=("$s"); done
  if p=$(command -v sh 2>/dev/null); then
    r=$(readlink -f "$p"); dup=""
    for s in "${SHELLS[@]}"; do [ "$(readlink -f "$(command -v "$s")")" = "$r" ] && { dup=$s; break; }; done
    if [ -n "$dup" ]; then echo "skip shell sh: same binary as $dup"; else SHELLS+=(sh); fi
  fi
fi

PASS=0; FAIL=0; SH=all; SHP=""
ok(){ PASS=$((PASS+1)); printf '  ok    [%s] %s\n' "$SH" "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  [%s] %s\n' "$SH" "$1"; }

# --- extraction -------------------------------------------------------------------------------------------------
fn(){ awk -v f="$1() {" '$0 == f { on = 1 } on { print } on && /^}$/ { exit }' "$SUT"; }
FNS=""
for f in reap_live_other drm_trace drm_wipe drm_level_dir drm_capture drm_push drm_count drm_lay; do
  b=$(fn "$f"); [ -n "$b" ] || echo "MISSING FUNCTION $f"
  FNS="$FNS
$b"
done
PWFN=$(fn pw); [ -n "$PWFN" ] || echo "MISSING FUNCTION pw"
REAP=$(awk '/^  # DRM-REAP-BEGIN/ { on = 1 } on { print } /^  # DRM-REAP-END/ { exit }' "$SUT")
PARK=$(awk '/^    # NWP-20261219-01 \(DRM ROAMING above\): park/ { on = 1 } on { print } on && /drm: wiped at cold-lock of user/ { exit }' "$SUT")
PUSHOP=$(awk '/^if \[ "\$op" = "drmparkpush" \]; then$/ { on = 1 } on { print } on && /^fi$/ { exit }' "$SUT")
PUSHOP=$(printf '%s\n' "$PUSHOP" | sed 's/exit 0/return 0/g')
LANEK=$(awk '/^    \{   # lane K: #keys -> keystore-in\/<uid>\.pre$/ { on = 1 } on { print } on && /^    _kpid=\$!$/ { exit }' "$SUT")
LAND=$(grep -n -e '^      keystore_restore   # #210 p2' -e 'then drm_lay "\$DRM_IN_ROOT/\$uid" signin "\$uid"; fi$' -e '^      ks_signin_reset "\$uid"' "$SUT" | cut -d: -f1 | tr '\n' ' ')

# The fake agent: push copies the stage into heads/<scope> (FAKE_AGENT=fail exits 4, block sleeps); restore copies
# heads/<scope> into the target, or exits 0 with nothing (an absent head), or 5 (FAKE_AGENT=net5).
cat > "$W/agent" <<'EOF'
#!/bin/sh
R=$(dirname "$0")
case "$3" in @file:*) _n=${3#@file:}; _s=$(cat "$_n"); rm -f "$_n"; set -- "$1" "$2" "$_s" "$4" "$5" ;; esac   # resolveArgFiles
echo "$1 $3" >> "$R/agent.calls"
case "${FAKE_AGENT:-ok}" in
  fail) exit 4 ;;
  peek) case "$4" in @file:*) [ -f "${4#@file:}" ] && echo staged >> "$R/agent.peek" ;; esac ;;
  block) sleep 30; exit 0 ;;
  net5) exit 5 ;;
esac
h="$R/heads/$3"
case "$1" in
  push) rm -rf "$h.new"; mkdir -p "$R/heads"; cp -R "$5" "$h.new" && rm -rf "$h" && mv "$h.new" "$h" ;;
  restore) [ -d "$h" ] && cp -R "$h/." "$5/" ;;
esac
exit 0
EOF
chmod 755 "$W/agent"

ROOT_RUN=no; [ "$(id -u)" = 0 ] && ROOT_RUN=yes
# run <case dir> <body>: write the functions, stubs and body into a runner and run it under $SHP.
run(){
  local d="$1" f="$1/run.sh"
  cp "$W/agent" "$d/agent"
  {
    printf "R='%s'\n" "$d"
    printf '%s\n' 'LOG="$R/log"; STATE="$R/state"; DRM_STORE="$R/vendor/mediadrm"; AGENT="$R/agent"; RES="$R/res"'
    printf '%s\n' 'DRM_PARK_ROOT="$STATE/drm-park"; DRM_IN_ROOT="$STATE/drm-in"; DRM_PUSH_LIMIT="${DRM_PUSH_LIMIT:-9}"'
    printf '%s\n' 'name=drmtest-p; pass=pw; uid=11; _se_v=""; _fh_v=""; mkdir -p "$STATE"'
    if [ "${REAL_PW:-}" = 1 ]; then   # roamd's own pw (it stages a file under $STATE); print is a builtin of mksh only
      printf '%s\n' 'command -v print >/dev/null 2>&1 || print(){ while [ "$#" -gt 0 ]; do case "$1" in -*) [ "$1" = -- ] && { shift; break; }; shift ;; *) break ;; esac; done; printf "%s\n" "$*"; }'
      printf '%s\n' "$PWFN" 'pwv(){ [ -z "$1" ] || pw "$1"; }'
    else
      printf '%s\n' 'pw(){ printf "%s" "$1"; }' 'pwv(){ [ -z "$1" ] || pw "$1"; }'
    fi
    [ "$ROOT_RUN" = yes ] || printf '%s\n' 'chown(){ for _cl; do :; done; echo "$1 ${_cl##*/}" >> "$R/chown.log"; }'
    printf '%s\n' "$FNS" "$2"
  } > "$f"
  "$SHP" "$f" >"$d/out" 2>>"$d/stderr"
}
H1='Ab3_x-Yz9QwErTyUiOp12A'
PROV1="cert.bin oemcert.bin usgtable.bin"
PROV3="ay64.dat ay64.dat5 persistent.dat usgtable.bin"
mkstore(){   # mkstore <dir>: one license and one certificate per level, every provisioning name, a dotfile
  local s="$1/vendor/mediadrm/IDM1013" k
  mkdir -p "$s/L1" "$s/L3"
  echo lic1 > "$s/L1/ksid0A1B.lic"; echo cert1 > "$s/L1/cert${H1}1==.bin"
  echo lic3 > "$s/L3/ksidADD4E092.lic"; echo cert3 > "$s/L3/cert${H1}3==.bin"
  for k in $PROV1; do echo "prov-$k" > "$s/L1/$k"; done
  for k in $PROV3; do echo "prov-$k" > "$s/L3/$k"; done
  echo dot > "$s/L1/.private.lic"
}
names(){ (cd "$1" 2>/dev/null && find . -mindepth 1 \( -type f -o -type l \) | sed 's|^\./||' | LC_ALL=C sort | tr '\n' ' '); }
WANT_TRACE="L1/cert${H1}1==.bin L1/ksid0A1B.lic L3/cert${H1}3==.bin L3/ksidADD4E092.lic "
WANT_PROV="L1/.private.lic L1/cert.bin L1/oemcert.bin L1/usgtable.bin L3/ay64.dat L3/ay64.dat5 L3/persistent.dat L3/usgtable.bin "
nolog_names(){   # nolog_names <dir> <case>: no fixture name, keySetId or origin hash in the log or stdout
  local all; all=$(cat "$1/log" "$1/out" 2>/dev/null)
  case "$all" in
    *"$H1"*|*ksid*|*0A1B*|*ADD4E092*|*oemcert*|*usgtable*|*ay64*|*persistent*|*private*) no "(f) $2: a file name reached the log" ;;
    *) ok "(f) $2: no file name in the log" ;;
  esac
}

cases(){
echo "== [$SH] (a) the reap seals exactly the traces, then the wipe keeps only the provisioning names =="
T=$(mktemp -d -p "$W"); mkstore "$T"
run "$T" "$REAP"
[ "$(names "$T/heads/drmtest-p#drm")" = "$WANT_TRACE" ] && ok "(a) the #drm head holds exactly the two licenses and two certificates" \
  || no "(a) the #drm head holds '$(names "$T/heads/drmtest-p#drm")'"
[ "$(names "$T/vendor/mediadrm/IDM1013")" = "$WANT_PROV" ] && ok "(a) after the wipe only the provisioning names and the dotfile are left" \
  || no "(a) the store holds '$(names "$T/vendor/mediadrm/IDM1013")'"
c=$(grep -c 'drm: sealed lic=2 cert=2 at reap of user 11' "$T/log"); [ "$c" = 1 ] && ok "(a) one counts-only sealed line" || no "(a) $c sealed lines"
nolog_names "$T" "reap"
# a failed push keeps the previous head, and the wipe still runs
T=$(mktemp -d -p "$W"); mkstore "$T"; mkdir -p "$T/heads/drmtest-p#drm/L1"; echo old > "$T/heads/drmtest-p#drm/L1/old.lic"
FAKE_AGENT=fail run "$T" "$REAP"
[ "$(names "$T/heads/drmtest-p#drm")" = "L1/old.lic " ] && ok "(a) a failed push keeps the previous head" || no "(a) the head after a failed push: '$(names "$T/heads/drmtest-p#drm")'"
[ "$(names "$T/vendor/mediadrm/IDM1013")" = "$WANT_PROV" ] && ok "(a) the wipe runs after a failed push" || no "(a) a failed push stopped the wipe"
# an empty store seals an empty head
T=$(mktemp -d -p "$W"); mkdir -p "$T/vendor/mediadrm/IDM1013/L1" "$T/heads/drmtest-p#drm/L1"; echo old > "$T/heads/drmtest-p#drm/L1/old.lic"
run "$T" "$REAP"
[ -d "$T/heads/drmtest-p#drm" ] && [ -z "$(names "$T/heads/drmtest-p#drm")" ] && ok "(a) an empty store seals an empty head" \
  || no "(a) an empty store left the head '$(names "$T/heads/drmtest-p#drm")'"
# no credentials (a credless reap without the stash): nothing pushed, the store still wiped
T=$(mktemp -d -p "$W"); mkstore "$T"
run "$T" "pass=''; $REAP"
[ ! -e "$T/agent.calls" ] && ok "(a) a reap without credentials pushes nothing" || no "(a) a credless reap called the agent"

echo "== [$SH] (b)(c) the lay-down: traces back 1013:1013 0600, never a provisioning name =="
T=$(mktemp -d -p "$W"); mkstore "$T"; S="$T/stage"; mkdir -p "$S/L1" "$S/L3"
echo newlic > "$S/L1/ksid0A1B.lic"; echo newcert > "$S/L3/cert${H1}3==.bin"
echo EVIL > "$S/L1/oemcert.bin"; echo EVIL > "$S/L3/ay64.dat"; echo EVIL > "$S/L1/.hidden.lic"; echo EVIL > "$S/L3/ay64.dat7"
ln -s /etc/hostname "$S/L1/link.lic"
run "$T" 'drm_lay "$R/stage" signin 11'
D="$T/vendor/mediadrm/IDM1013"
[ "$(cat "$D/L1/ksid0A1B.lic" 2>/dev/null)" = newlic ] && [ "$(cat "$D/L3/cert${H1}3==.bin" 2>/dev/null)" = newcert ] \
  && ok "(b) the staged license and certificate are laid down" || no "(b) the traces were not laid down"
m1=$(stat -c %a "$D/L1/ksid0A1B.lic" 2>/dev/null); m3=$(stat -c %a "$D/L3/cert${H1}3==.bin" 2>/dev/null)
[ "$m1" = 600 ] && [ "$m3" = 600 ] && ok "(b) mode 0600" || no "(b) modes $m1 $m3"
if [ "$ROOT_RUN" = yes ]; then
  o=$(stat -c %u:%g "$D/L1/ksid0A1B.lic" "$D/L3/cert${H1}3==.bin" | tr '\n' ' ')
  [ "$o" = "1013:1013 1013:1013 " ] && ok "(b) owner 1013:1013" || no "(b) owners $o"
else
  c=$(grep -c '^1013:1013 \(nwtmp[0-9]*\.ksid0A1B\.lic\|certnwtmp[0-9]*\.cert'"$H1"'3==\.bin\)$' "$T/chown.log" 2>/dev/null)
  [ "$c" = 2 ] && ok "(b) chown 1013:1013 on each temp before its rename (stubbed: not root)" || no "(b) $c chown 1013:1013 calls"
fi
bad=""
for k in $PROV1; do [ "$(cat "$D/L1/$k")" = "prov-$k" ] || bad="$bad L1/$k"; done
for k in $PROV3; do [ "$(cat "$D/L3/$k")" = "prov-$k" ] || bad="$bad L3/$k"; done
[ -z "$bad" ] && ok "(c) every provisioning file keeps its bytes" || no "(c) provisioning files changed:$bad"
[ ! -e "$D/L1/.hidden.lic" ] && [ ! -e "$D/L3/ay64.dat7" ] && [ ! -e "$D/L1/link.lic" ] \
  && ok "(c) a staged dotfile, an unclassified name and a link are not laid down" || no "(c) a refused staged entry was laid down"
[ -z "$(cd "$D" && find . -name '*nwtmp*')" ] && ok "(b) no temp file is left" || no "(b) a temp file is left"
[ ! -e "$D/L3/ksidADD4E092.lic" ] && ok "(b) the lay-down first wipes the traces already in the store" || no "(b) an old trace survived the lay-down"
c=$(grep -c 'drm: laid lic=1 cert=1 skipped=5 at signin of user 11' "$T/log"); [ "$c" = 1 ] && ok "(b) one counts-only laid line" || no "(b) $c laid lines: $(cat "$T/log")"
nolog_names "$T" "lay-down"
T=$(mktemp -d -p "$W"); mkdir -p "$T/vendor/mediadrm" "$T/stage/L1"; echo x > "$T/stage/L1/a.lic"
run "$T" 'drm_lay "$R/stage" signin 11'
[ ! -e "$T/vendor/mediadrm/IDM1013" ] && ok "(b) IDM1013 is never created" || no "(b) the lay-down created IDM1013"

echo "== [$SH] (d) another session live; the cold-lock park; the parked reap =="
T=$(mktemp -d -p "$W"); mkstore "$T"; mkdir -p "$T/state"; printf 'other\npw\n12\n\n' > "$T/state/.roamsession"
run "$T" "$REAP"
[ ! -e "$T/agent.calls" ] && ok "(d) with another session live the reap seals nothing" || no "(d) the reap pushed with another session live"
[ "$(names "$T/vendor/mediadrm/IDM1013")" = "$WANT_TRACE$WANT_PROV" ] || [ "$(names "$T/vendor/mediadrm/IDM1013" | tr ' ' '\n' | LC_ALL=C sort | tr '\n' ' ')" = "$(printf '%s%s' "$WANT_TRACE" "$WANT_PROV" | tr ' ' '\n' | grep -v '^$' | LC_ALL=C sort | tr '\n' ' ')" ] \
  && ok "(d) with another session live the reap wipes nothing" || no "(d) the reap changed the store with another session live"
# btpark: park + wipe, no agent call
T=$(mktemp -d -p "$W"); mkstore "$T"
run "$T" "$PARK"
[ "$(names "$T/state/drm-park/11")" = "$WANT_TRACE" ] && ok "(d) btpark parks exactly the traces" || no "(d) the park holds '$(names "$T/state/drm-park/11")'"
[ "$(names "$T/vendor/mediadrm/IDM1013")" = "$WANT_PROV" ] && ok "(d) btpark wipes the store" || no "(d) btpark left '$(names "$T/vendor/mediadrm/IDM1013")'"
[ ! -e "$T/agent.calls" ] && ok "(d) btpark makes no network call" || no "(d) btpark called the agent"
# drmparkpush pushes the park; the park stays for the resume
run "$T" "op=drmparkpush; drmop(){ $PUSHOP
}; drmop"
[ "$(cat "$T/res")" = OK ] && [ "$(names "$T/heads/drmtest-p#drm")" = "$WANT_TRACE" ] && ok "(d) drmparkpush pushes the park as #drm" \
  || no "(d) drmparkpush: res '$(cat "$T/res")' head '$(names "$T/heads/drmtest-p#drm")'"
[ "$(names "$T/state/drm-park/11")" = "$WANT_TRACE" ] && ok "(d) the park stays for the resume" || no "(d) drmparkpush removed the park"
# the parked session's reap, another session live: the park goes, nothing is sealed, the store is untouched
printf 'other\npw\n12\n\n' > "$T/state/.roamsession"; echo live > "$T/vendor/mediadrm/IDM1013/L1/livesess.lic"; rm -f "$T/agent.calls"
run "$T" "pass=''; $REAP"
[ ! -e "$T/state/drm-park/11" ] && ok "(d) the parked reap removes the park" || no "(d) the parked reap kept the park"
[ ! -e "$T/agent.calls" ] && ok "(d) the parked reap seals nothing" || no "(d) the parked reap called the agent"
[ -f "$T/vendor/mediadrm/IDM1013/L1/livesess.lic" ] && ok "(d) the parked reap leaves the live session's file" || no "(d) the parked reap removed the live session's file"
# a parked reap with credentials and no live session still seals nothing (R3)
T=$(mktemp -d -p "$W"); mkstore "$T"; mkdir -p "$T/state/drm-park/11/L1"
run "$T" "$REAP"
[ ! -e "$T/agent.calls" ] && ok "(d) a parked reap never seals, credentials or not" || no "(d) a parked reap pushed"
# a blocked agent: drmparkpush ends inside its bound, keeps the park and publishes no head
T=$(mktemp -d -p "$W"); mkdir -p "$T/state/drm-park/11/L1"; echo x > "$T/state/drm-park/11/L1/a.lic"
t0=$(date +%s)
FAKE_AGENT=block DRM_PUSH_LIMIT=1 run "$T" "op=drmparkpush; drmop(){ $PUSHOP
}; drmop"
t1=$(date +%s)
[ $((t1 - t0)) -le 5 ] && ok "(d) a blocked push ends inside its bound ($((t1 - t0)) s, limit 1 s + 1 s kill)" || no "(d) a blocked push took $((t1 - t0)) s"
[ "$(cat "$T/res")" = ERR-DRM ] && [ ! -e "$T/heads/drmtest-p#drm" ] && [ -f "$T/state/drm-park/11/L1/a.lic" ] \
  && ok "(d) a timed-out push publishes no head and keeps the park" || no "(d) after a timeout: res '$(cat "$T/res")'"
grep -q 'DRM_PUSH_LIMIT="${DRM_PUSH_LIMIT:-7}"' "$SUT" && ok "(d) the push limit defaults to 7 s (8 s with the kill, inside the daemon's 8.5 s give-up)" || no "(d) the push limit default is not 7 s"
# R1: roamd's real pw stages the passphrase and the chip inputs as files; an agent blocked before it reads them must
# not leave them behind, and neither may one that ran (this fake agent never unlinks its argument files).
T=$(mktemp -d -p "$W"); mkdir -p "$T/state/drm-park/11/L1"; echo x > "$T/state/drm-park/11/L1/a.lic"
FAKE_AGENT=peek REAL_PW=1 run "$T" '_se_v=chipsec; _fh_v=hmacsec; drm_push "$R/state/drm-park/11" 5; echo "rc=$?" > "$R/rc"'
[ "$(cat "$T/agent.peek" 2>/dev/null)" = staged ] && ok "(d) control: the real pw staged the passphrase as a file" || no "(d) control: the real pw staged nothing"
left=$(cd "$T/state" && ls -A | grep -c '^\.pw\.' || true)
[ "$left" = 0 ] && ok "(d) a finished push leaves no staged credential" || no "(d) a finished push left $left staged credential(s)"
T=$(mktemp -d -p "$W"); mkdir -p "$T/state/drm-park/11/L1"; echo x > "$T/state/drm-park/11/L1/a.lic"
FAKE_AGENT=block REAL_PW=1 run "$T" '_se_v=chipsec; _fh_v=hmacsec; drm_push "$R/state/drm-park/11" 1; echo "rc=$?" > "$R/rc"'
left=$(cd "$T/state" && ls -A | grep -c '^\.pw\.' || true)
[ "$(cat "$T/rc")" = rc=124 ] && [ "$left" = 0 ] && ok "(d) a timed-out push leaves no staged credential" \
  || no "(d) a timed-out push leaves no staged credential: $(cat "$T/rc"), $left staged file(s) left"

echo "== [$SH] (e) a sign-in over a live session lays nothing =="
T=$(mktemp -d -p "$W"); mkdir -p "$T/vendor/mediadrm/IDM1013/L1" "$T/state" "$T/stage/L1" "$T/stage/L3"
echo live > "$T/vendor/mediadrm/IDM1013/L1/livesess.lic"; printf 'other\npw\n12\n\n' > "$T/state/.roamsession"
echo a > "$T/stage/L1/a.lic"; echo b > "$T/stage/L3/certXY.bin"
run "$T" 'drm_lay "$R/stage" signin 11'
[ "$(names "$T/vendor/mediadrm/IDM1013")" = "L1/livesess.lic " ] && ok "(e) the store is untouched" || no "(e) the store is '$(names "$T/vendor/mediadrm/IDM1013")'"
c=$(grep -c 'drm: laid lic=0 cert=0 skipped=2 at signin of user 11 (another session is live)' "$T/log"); [ "$c" = 1 ] && ok "(e) the skipped count is logged" || no "(e) $c skip lines"

echo "== [$SH] source: the wiring =="
[ -n "$REAP" ] && [ -n "$PARK" ] && [ -n "$PUSHOP" ] && ok "the reap block, the park and the drmparkpush op are found" || no "an anchor is missing"
c=$(printf '%s\n' "$LANEK" | grep -c '^      if \[ "\$_ksrc" = 0 \]; then drm_fetch; _dfrc=\$?; \[ "\$_dfrc" = 0 \] || _ksrc=\$_dfrc; fi$')
[ "$c" = 1 ] && ok "lane K fetches #drm after #keys and keeps either exit 5" || no "lane K has $c #drm fetch lines"
set -- $LAND
[ "$#" = 3 ] && [ "$1" -lt "$2" ] && [ "$2" -lt "$3" ] && ok "the landing lays down after ks_signin_reset and keystore_restore" || no "the landing order is '$LAND'"
c=$(grep -c '^      \[ -z "\${DRM_IN_ROOT:-}" \] || rm -rf "\$DRM_IN_ROOT/\$uid" 2>/dev/null   # NWP-20261219-01: and lane K.s #drm stage$' "$SUT")
[ "$c" = 2 ] && ok "both failed-sign-in arms remove the #drm stage" || no "$c failed-sign-in arms remove the #drm stage"
}

printf '%s\n' "$FNS" > "$W/parse.sh"
for SH in "${SHELLS[@]}"; do
  SHP=$(command -v "$SH")
  "$SHP" -n "$W/parse.sh" 2>/dev/null || { no "the DRM functions DO NOT PARSE under $SH"; continue; }
  cases
done
SH=all

# (g) the Go assertions.
GOTESTS='TestColdLockDRM|TestDRM|TestKDFGoldens_ScopeSuffixes|TestDeleteProfilePurgesAllScopes'
if [ -z "${ONLY_SHELL:-}" ] && [ "${SKIP_GO:-}" != 1 ]; then
  echo "== (g) Go: go test -run '$GOTESTS' =="
  if out=$(cd "$AGENTDIR" && go test -count=1 -run "$GOTESTS" . 2>&1); then ok "(g) the Go assertions pass"
  else no "(g) the Go assertions fail"; printf '%s\n' "$out" | grep -e '--- FAIL' -e 'FAIL' | head -20; fi
fi

if [ "$MUTATE" = yes ]; then
  echo
  echo "== shell mutants (each must CONVICT the suite under every shell) =="
  M=$(mktemp -d -p "$W")
  # smut <label> <python regex> <replacement> <the FAIL text that must appear>
  smut(){
    local label="$1" s out rc ev
    if ! python3 - "$SUT" "$M/m" "$2" "$3" <<'PY'
import re,sys
src,dst,pat,rep=sys.argv[1:5]
s=open(src).read()
if len(re.findall(pat,s,flags=re.M))!=1: sys.exit(1)
open(dst,'w').write(re.sub(pat,lambda m: rep,s,count=1,flags=re.M))
PY
    then no "MUTATION DID NOT MATCH EXACTLY ONCE: $label"; return; fi
    bash -n "$M/m" 2>/dev/null || { no "MUTANT DOES NOT PARSE: $label"; return; }
    for s in "${SHELLS[@]}"; do
      SH=$s
      out=$(ONLY_SHELL="$s" SKIP_GO=1 TMPDIR="$W" bash "$0" "$M/m" 2>&1); rc=$?
      ev=$(printf '%s\n' "$out" | grep -F "  FAIL  [$s] $4" || true)
      if [ "$rc" = 0 ]; then no "NOT CONVICTED: $label"
      elif [ -z "$ev" ]; then no "UNPROVEN: $label -- no '$4' FAIL line under $s"
      else ok "convicted: $label"; printf '%s\n' "$ev" | head -2 | sed 's/^/        /'; fi
    done
    SH=all
  }
  smut "the seal runs after the wipe" \
    '^    if \[ "\$_drpk" = no \] && \[ -n "\$name" \] && \[ -n "\$pass" \]; then$' \
    '    drm_wipe reap "$uid"
    if [ "$_drpk" = no ] && [ -n "$name" ] && [ -n "$pass" ]; then' "(a) the #drm head holds"
  smut "a provisioning name sealed (the capture skips the classifier)" \
    '^      drm_trace "\$_dcb" \|\| continue$' '      drm_trace "$_dcb" || DRM_T=cert' "(a) the #drm head holds"
  smut "a provisioning name laid down (the lay-down skips the classifier)" \
    '^      if ! drm_trace "\$_dyb" \|\| \[ ! -f "\$_dyf" \] \|\| \[ -L "\$_dyf" \]; then' \
    '      drm_trace "$_dyb" || DRM_T=lic; if [ ! -f "$_dyf" ] || [ -L "$_dyf" ]; then' "(c) provisioning files changed"
  smut "the live-other guard dropped from the reap" \
    '^  if reap_live_other "\$uid" >/dev/null; then\n    echo "\[roamd\] drm: another session is live' \
    '  if false; then
    echo "[roamd] drm: another session is live' "(d) the reap pushed with another session live"
  smut "the lay-down without the live-other guard" \
    '^  if reap_live_other "\$3" >/dev/null; then$' '  if false; then' "(e) the store is"
  smut "a file name logged" \
    '^      drm_trace "\$_dcb" \|\| continue$' '      drm_trace "$_dcb" || continue; echo "$_dcb" >> "$LOG"' "(f) reap: a file name reached the log"
  smut "the parked reap seals anyway" \
    '^    if \[ "\$_drpk" = no \] && \[ -n "\$name" \] && \[ -n "\$pass" \]; then$' \
    '    if [ -n "$name" ] && [ -n "$pass" ]; then' "(d) a parked reap pushed"
  smut "btpark pushes (a network call before the switch)" \
    '^    drm_wipe coldlock "\$uid"$' '    drm_push "$DRM_PARK_ROOT/$uid" 9; drm_wipe coldlock "$uid"' "(d) btpark called the agent"
  smut "the push bound removed" \
    ' timeout -k 1 "\$2" "\$AGENT" push s3' ' "$AGENT" push s3' "(d) a blocked push took"
  smut "drm_push leaves its staged credentials" \
    '^    case "\$_dpx" in "@file:\$STATE/\.pw\.roamd\$\{LANE#rw\}\."\*\) rm -f "\$\{_dpx#@file:\}" 2>/dev/null ;; esac$' \
    '    :' "(d) a timed-out push leaves no staged credential"
  smut "lane K forgets #drm" \
    '^      if \[ "\$_ksrc" = 0 \]; then drm_fetch; _dfrc=\$\?; \[ "\$_dfrc" = 0 \] \|\| _ksrc=\$_dfrc; fi$' \
    '      if [ "$_ksrc" = 0 ]; then drm_fetch; fi' "lane K has"
  rm -rf "$M"

  echo
  echo "== Go mutants (each must compile and FAIL its named test) =="
  # gmut <file> <label> <python regex> <replacement> <test name>
  gmut(){
    local f="$1" label="$2" m ov out
    m=$(mktemp -p "$W" gmut.XXXXXX) || exit 2
    mv "$m" "$m.go"; m="$m.go"
    ov=$(mktemp -p "$W" overlay.XXXXXX) || exit 2
    if ! python3 - "$AGENTDIR/$f" "$m" "$3" "$4" <<'PY'
import re,sys
src,dst,pat,rep=sys.argv[1:5]
s=open(src).read()
if len(re.findall(pat,s,flags=re.S))!=1: sys.exit(1)
open(dst,'w').write(re.sub(pat,lambda m: rep,s,count=1,flags=re.S))
PY
    then no "GO MUTATION DID NOT MATCH EXACTLY ONCE: $label"; return; fi
    printf '{"Replace":{"%s":"%s"}}\n' "$(cd "$AGENTDIR" && pwd)/$f" "$m" > "$ov"
    if ! out=$(cd "$AGENTDIR" && go vet -overlay "$ov" . 2>&1); then no "GO MUTANT DOES NOT COMPILE: $label"; printf '%s\n' "$out" | head -5; return; fi
    out=$(cd "$AGENTDIR" && go test -count=1 -overlay "$ov" -run "^$5\$" . 2>&1)
    case "$out" in
      *"--- FAIL: $5"*) ok "convicted: $label (--- FAIL: $5)" ;;
      *) no "NOT CONVICTED: $label -- no '--- FAIL: $5'"; printf '%s\n' "$out" | tail -3 ;;
    esac
  }
  gmut main.go "the push moved before the switch" \
    '(\tpendingReapMu\.Lock\(\)\n\tpendingSwitchGen\+\+     // NWP-20261217-18)' \
    '	coldLockDRMPush(dest, name, pass, uid, drmTie)
	pendingReapMu.Lock()
	pendingSwitchGen++     // NWP-20261217-18' TestColdLockDRMPushAfterSwitch
  gmut coldlock_drm.go "the tie state dropped from drmparkpush" '\tif tie != drmTieUntied \{' '	if false && tie != drmTieUntied {' TestColdLockDRMTieFlag
  gmut main.go "the purge forgets #drm" '"#apps", "#drm", "#rec", "#keys", "#wallet"\}' '"#apps", "#rec", "#keys", "#wallet"}' TestDRMDeleteHead
  gmut scope_index.go "the scope index forgets #drm" '"#apps", "#drm", "#rec", "#keys", "#wallet"\}' '"#apps", "#rec", "#keys", "#wallet"}' TestDRMScopeIndex
  gmut billing.go "the footprint forgets #drm" '\t\tblind = scopeFootprint\(base, profile\+"#drm", pass, se, refs\) \|\| blind\n' '' TestDRMFootprint
  gmut deferred_presence.go "deferred presence forgets #drm" '"#keys", "#drm"\}' '"#keys"}' TestDRMDeferredPresence
  gmut seal_prune_release.go "relGenScope forgets #drm" 'case "#de", "#sys", "#keys", "#apps", "#media", "#drm":' 'case "#de", "#sys", "#keys", "#apps", "#media":' TestDRMReleaseGeneration
  gmut seal_prune_release.go "scopeDropScopes forgets #drm" '"#media", "#drm"\}' '"#media"}' TestDRMScopeDropRecorded
  gmut seal_prune_release.go "the bare generation check bypassed for #drm" \
    'return i > 0 && \(scopeDropSuffix\(profile\) \|\| profile\[i:\] == "#media"\)' \
    'return i > 0 && profile[i:] != "#drm" && (scopeDropSuffix(profile) || profile[i:] == "#media")' TestDRMScopeDropChecksBare
  gmut scope_tie.go "the tie forgets #drm" '"#de", "#drm", "#rec"\}' '"#de", "#rec"}' TestDRMTie
  gmut se_tie.go "the untie forgets #drm" '"#apps", "#drm", "#rec"\}' '"#apps", "#rec"}' TestDRMUntie
  gmut main.go "the drmparkpush total deadline dropped" \
    'if dl\.passed\(\) \{' 'if false && dl.passed() {' TestDRMParkPushDeadline_LateAnswer
  gmut main.go "the deadline counts the poll's sleeps only (RF-001)" \
    'if dl\.passed\(\) \{' 'if dl.set() && slept >= drmParkPushGiveUp {' TestDRMParkPushDeadline_SlowStartCounts
  gmut main.go "the ctl.start unbounded (RF-001)" \
    '\tlaneCtlBy\(dl\.giveUpAt, lane\.svc, "worker-start", func\(\) \{ workerStart\(lane\.svc\) \}\)\n\tlast := ""' $'\tworkerStart(lane.svc)\n\tlast := ""' TestDRMParkPushDeadline_RealClockBlockedInit
  gmut worker_stop.go "drmparkpush not stopped at the give-up" 'return op == "odrestore" \|\| op == "drmparkpush"' 'return op == "odrestore"' TestDRMParkPushDeadline_LateAnswer
  gmut worker_stop.go "the ctl.stop unbounded (RF-001)" \
    'if !laneCtlBy\(end, lane\.svc, "worker-stop", func\(\) \{ workerStop\(lane\.svc\) \}\) \{' 'if workerStop(lane.svc); false {' TestDRMParkPushDeadline_RealClockBlockedInit
  gmut main.go "a late ctl call of a given-up op does not hold the lane (RF-003)" \
    'if n := laneCtlPending\(lane\.svc\); n > 0 \{' 'if n := laneCtlPending(lane.svc); false && n > 0 {' TestDRMParkPushDeadline_LateStopNotNextRequest
  gmut worker_stop.go "a late ctl call not counted (RF-003)" \
    '\tlaneCtlLate\[svc\]\+\+\n' '' TestDRMParkPushDeadline_LateStopNotNextRequest
  gmut worker_stop.go "an expired ctl call stays counted (RF-004)" \
    '\tif !ok && claimed\.CompareAndSwap\(false, true\) \{' $'\tif false && !ok && claimed.CompareAndSwap(false, true) {' TestDRMParkPushDeadline_ExpiredCtlCallNotCounted
  gmut worker_stop.go "an expired stop in the dispatch stays counted (RF-004)" \
    '\tif !ok && claimed\.CompareAndSwap\(false, true\) \{' $'\tif false && !ok && claimed.CompareAndSwap(false, true) {' TestDRMParkPushDeadline_ExpiryDuringDispatch
  gmut worker_stop.go "the drmparkpush stop wait counted, not timed" \
    '\} else if wait := end\.Sub\(workerNow\(\)\); wait > 0 \{' '} else if wait := workerTick; wait > 0 {' TestDRMParkPushDeadline_StopIgnored
  gmut worker_stop.go "the give-up keeps the staged pass files" '\t\tos\.Remove\(f\)\n' $'\t\t_ = f\n' TestDRMParkPushDeadline_LateAnswer
  gmut worker_stop.go "the give-up keeps the request" '\tos\.Remove\(filepath\.Join\(dest, lane\.req\)\)\n' '' TestDRMParkPushDeadline_DelayedStart
  gmut head_prefetch.go "the login prefetch forgets #drm" '"#apps", "#keys", "#drm"\}' '"#apps", "#keys"}' TestDRMPrefetch
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
