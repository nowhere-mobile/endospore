#!/usr/bin/env bash
# test-kspark.sh [--mutate] [roamd] -- NWP-20261227-06 (docs/keystore-dump-at-lock.md §2-§4, §8 F1): roamd's cold-lock
# #keys seal, the `kspark <uid>` op, and the pieces around it:
#   kspark          the uid / argument checks; keystore_register_all BEFORE the request; the request <uid>.<16 hex>
#                   in KS_DUMPREQ (written as a dot temp, then renamed); a wait of KS_DUMP_WAIT s for .done or .fail;
#                   ONE `keystore_push once`; the KS_LOCKSEALED marker on a sealed push only; on every return after the
#                   request, this uid's dumps, the request, its temp and both answers removed (another uid's stay).
#   keystore_push   `once` makes one agent call under timeout -k 1 $KS_ONCE_LIMIT; without it the ladder makes four.
#   the reap        the notsealed block's line with the marker (new line, marker gone) and without (old line).
#   btresume        removes the marker; btpark does not.
#   staging_boot    removes every file in KS_DUMPREQ and keeps the dir.
# The arm, keystore_push and its helpers, the reap block, the bt op and staging_boot are extracted by anchor from the
# roamd under test; /data is re-rooted under one temp root. Stubs: keystore_register_all (records its call), the agent
# (records its call and the stage size, never the passphrase; exits with the rc in agent.rc), pw/pwv/qn/timeout.
# keystore2 is played by a background watcher that answers the request it sees. Every case runs under each shell found
# of bash, sh, dash and mksh. --mutate: each M mutant must be CONVICTED under every shell found; a mutant that does
# not apply is INERT, a failure. In --mutate the drivers set KS_DUMP_WAIT=1 to keep the no-answer cases short.
set -u
MODE=plain
case "${1:-}" in --mutate) MODE=mutate; shift ;; esac
SUT=${1:-$(dirname "$0")/nowhere_roamd.sh}
[ -f "$SUT" ] || { echo "no roamd at $SUT"; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

SHELLS=""
for s in bash sh dash mksh; do
  if command -v "$s" >/dev/null 2>&1; then SHELLS="$SHELLS $s"; else echo "skip $s (not found)"; fi
done
[ -n "$SHELLS" ] || { echo "no shell found"; exit 2; }

U=10          # the session's uid
U2=11         # another user: its dump 1100012.keys must survive every kspark of U
FAST=""       # set to 1 in --mutate: the drivers use KS_DUMP_WAIT=1

fn_of() { awk -v n="$2" '$0 == n "() {" {f=1} f{print} f&&/^\}$/{exit}' "$1"; }
arm_of() { awk -v a="  $2)" '$0 == a {f=1} f{print} f&&/^    ;;$/{exit}' "$1"; }
reroot() { sed -E 's#([" =(])/data/#\1$ROOT/data/#g'; }

# extract <roamd> <dir>: every piece as a file in <dir>, or exit 2.
extract() {
  local f=$1 d=$2 t fn n
  t=$(arm_of "$f" kspark)
  case "$t" in *'keystore_push once'*'ksp_clean'*'
    ;;') ;; *) echo "EXTRACT FAILED: no kspark arm in $f"; return 2 ;; esac
  printf '%s\n' "$t" | reroot > "$d/kspark.arm"
  : > "$d/push.sh"
  for fn in ks_in_dir ks_ns_mine keystore_push; do
    t=$(fn_of "$f" "$fn")
    [ -n "$t" ] || { echo "EXTRACT FAILED: function $fn"; return 2; }
    printf '%s\n' "$t" >> "$d/push.sh"
  done
  n=$(grep -cE '^KS_(DUMPREQ|LOCKSEALED|DUMP_WAIT|ONCE_LIMIT|DUMPNOW_VERSION)=' "$f")
  [ "$n" = 5 ] || { echo "EXTRACT FAILED: the KS_DUMPREQ/LOCKSEALED/DUMP_WAIT/ONCE_LIMIT/DUMPNOW_VERSION lines ($n of 5)"; return 2; }
  grep -E '^KS_(DUMPREQ|LOCKSEALED|DUMP_WAIT|ONCE_LIMIT|DUMPNOW_VERSION|EXPORT|IMPORT|MAP|IN|DROP)=' "$f" | reroot > "$d/defs.sh"
  n=$(grep -c '^KS_' "$d/defs.sh"); [ "$n" = 10 ] || { echo "EXTRACT FAILED: KS_* definitions ($n of 10)"; return 2; }
  # the reap's notsealed block, from its `if` to the marker removal after it
  t=$(awk '$0 == "  if [ \"$_ksv\" = notsealed ]; then" {f=1} f{print} f && /^  \[ -z "\$\{KS_LOCKSEALED:-\}" \] \|\| rm -f "\$KS_LOCKSEALED\/\$uid"/ {exit}' "$f")
  case "$t" in *'destroyed the unsealable #keys dump'*'KS_LOCKSEALED/$uid'*) ;; *) echo "EXTRACT FAILED: the reap's notsealed block"; return 2 ;; esac
  printf '%s\n' "$t" > "$d/reap.blk"
  t=$(sed -n '/^if \[ "\$op" = "btpark" \] || \[ "\$op" = "btresume" \]; then$/,/^fi$/p' "$f")
  case "$t" in *'bt_reset "/data/user/$uid" resume'*) ;; *) echo "EXTRACT FAILED: the btpark/btresume op"; return 2 ;; esac
  printf '%s\n' "$t" | reroot > "$d/bt.op"
  t=$(fn_of "$f" staging_boot)
  case "$t" in *'STAGING_BOOT=$_t'*) ;; *) echo "EXTRACT FAILED: staging_boot"; return 2 ;; esac
  printf '%s\n' "$t" | reroot > "$d/boot.sh"
  return 0
}

# prologue <shell> <root>: paths, stubs, the print shim where the shell has no print builtin.
prologue() {
  local sh=$1 r=$2
  printf 'ROOT=%s\nLOG="$ROOT/roam.log"\nRES="$ROOT/res"\nSTATE="$ROOT/state"\nAGENT="$ROOT/agent"\n' "'$r'"
  cat "$WD/defs.sh"
  [ -z "$FAST" ] || echo 'KS_DUMP_WAIT=1'
  cat <<'EOF'
KS_CREDS="$STATE/ks-logoff-creds"
_se_v=""; _fh_v=""
keystore_register_all() { echo "register_all $uid" >> "$ROOT/calls"; }
pw() { echo "@file:staged"; }
pwv() { [ -z "$1" ] || echo "@file:staged-v"; }
qn() { printf '"%s"' "$1"; }
ks_prog() { :; }
timeout() { echo "timeout $1 $2 $3" >> "$ROOT/calls"; shift 3; "$@"; }
EOF
  if [ "$("$sh" -c 'print -r -- "a\\b"' 2>/dev/null)" != 'a\b' ]; then
    cat <<'EOF'
print() {
  while [ $# -gt 0 ]; do case "$1" in -r) shift ;; --) shift; break ;; *) break ;; esac; done
  printf '%s\n' "$*"
}
EOF
  fi
  cat "$WD/push.sh"
}

# mkroot: a fresh root -- the request dir (keystore2's), the export dir with U2's dump, the map, the agent stub.
mkroot() {
  local r
  r=$(mktemp -d -p "$W")
  mkdir -p "$r/state" "$r/data/misc/keystore/nowhere-dumpreq" "$r/data/misc/keystore/nowhere-export" \
    "$r/data/misc/keystore/nowhere-import" "$r/data/nowhere"
  : > "$r/calls"
  echo foreign > "$r/data/misc/keystore/nowhere-export/${U2}00012.keys"
  printf '%s\n' "${U}00012 com.example.one" "${U}00034 com.example.two" "${U2}00012 com.example.one" > "$r/data/nowhere/keystore-map"
  cat > "$r/agent" <<EOF
#!/bin/sh
echo "agent \$1 se=\${NOWHERE_SE_SECRET:+set} stage=\$(ls "\$5" | wc -l | tr -d ' ')" >> '$r/calls'
[ ! -f '$r/agent.why' ] || cat '$r/agent.why' >> '$r/state/seal.refusal-why'
rc=\$(cat '$r/agent.rc' 2>/dev/null); exit \${rc:-0}
EOF
  chmod 755 "$r/agent"
  printf '%s\n' "$r"
}

# run_kspark <shell> <root> <uid> <name> <pass> [sesec]: the arm as roamd runs it; the reply in <root>/res.
run_kspark() {
  local sh=$1 r=$2 drv
  drv=$(mktemp -p "$W")
  {
    prologue "$sh" "$r"
    # kspark itself sleeps 0.2 s slices; a whole-second sleep is the retry ladder (mutant M4), skipped here.
    echo 'sleep() { case "$1" in 0.*) command sleep "$1" ;; *) : ;; esac; }'
    printf 'op=kspark\nuid=%s\nname=%s\npass=%s\nsesec=%s\n[ -z "$sesec" ] || _se_v="$sesec"\n' "'$3'" "'$4'" "'$5'" "'${6:-}'"
    printf 'case "$op" in\n'; cat "$WD/kspark.arm"; printf 'esac\n'
  } > "$drv"
  "$sh" "$drv" 2>>"$r/stderr"
}

# keystore2 <root> <answer> [dumps...]: in the background, wait for U's request, record it, write the dumps, answer.
# <answer> is `done:<line>` or `fail`.
keystore2() {
  local r=$1 a=$2 i f q d m; shift 2
  d="$r/data/misc/keystore/nowhere-dumpreq"
  for i in $(seq 1 200); do
    for f in "$d/$U".*; do
      [ -e "$f" ] || continue
      q=${f##*/}
      case "$q" in *.done|*.fail) continue ;; esac
      m=$(printf '%s\n' "$q" | grep -xE "$U\.[0-9a-f]{16}")
      if [ -n "$m" ]; then echo "request ok" >> "$r/calls"; else echo "request BADSHAPE $q" >> "$r/calls"; fi
      for f in "$@"; do echo dump > "$r/data/misc/keystore/nowhere-export/$f"; done
      case "$a" in
        done:*) printf '%s\n' "${a#done:}" > "$d/$q.done.t"; mv "$d/$q.done.t" "$d/$q.done" ;;
        fail) : > "$d/$q.fail" ;;
      esac
      return 0
    done
    sleep 0.02
  done
}

FAILS=0
fail() { echo "    FAIL $1"; FAILS=$((FAILS + 1)); }
res_is() { local got; got=$(cat "$1/res" 2>/dev/null); [ "$got" = "$2" ] || fail "$3: reply '$got', want '$2'"; }
has() { local c; c=$(cat "$1" 2>/dev/null); case "$c" in *"$2"*) ;; *) fail "$3: no '$2' in ${1##*/}" ;; esac; }
hasnt() { local c; c=$(cat "$1" 2>/dev/null); case "$c" in *"$2"*) fail "$3: '$2' in ${1##*/}" ;; esac; }
count_of() { local c; c=$(grep -c "$2" "$1" 2>/dev/null); printf '%s' "${c:-0}"; }
noerr() { local e; e=$(cat "$1/stderr" 2>/dev/null); [ -z "$e" ] || fail "$2: stderr: $e"; }
reqdir_empty() { local e; e=$(ls -A "$1/data/misc/keystore/nowhere-dumpreq" 2>/dev/null); [ -z "$e" ] || fail "$2: request dir holds: $(echo $e)"; }
mine_gone() {
  local f
  for f in "$1/data/misc/keystore/nowhere-export/$U"[0-9][0-9][0-9][0-9][0-9].keys; do
    [ -e "$f" ] && fail "$2: this user's dump ${f##*/} left"
  done
  return 0
}
foreign_kept() { [ -e "$1/data/misc/keystore/nowhere-export/${U2}00012.keys" ] || fail "$2 (K10): user $U2's dump removed"; }
marker() { [ -e "$1/state/ks-locksealed/$U" ]; }

# with_keystore2 <shell> <root> <answer> <dumps> -- <uid> <name> <pass> [sesec]: kspark with the watcher in the background.
with_keystore2() {
  local sh=$1 r=$2 a=$3 dumps=$4 kp; shift 5
  # shellcheck disable=SC2086
  keystore2 "$r" "$a" $dumps & kp=$!
  run_kspark "$sh" "$r" "$@"
  kill "$kp" 2>/dev/null; wait "$kp" 2>/dev/null
  return 0
}

# cases <shell>: every case once under one shell; failed checks counted in FAILS.
cases() {
  local sh=$1 r t0 t1 lim d n w
  w=3; [ -z "$FAST" ] || w=1
  # K1 answered and sealed.
  r=$(mkroot)
  with_keystore2 "$sh" "$r" "done:ns=2 rows=5" "${U}00012.keys ${U}00034.keys" -- "$U" prof pass1 aa55
  res_is "$r" OK K1; noerr "$r" K1
  marker "$r" || fail "K1: no ks-locksealed marker"
  mine_gone "$r" K1; foreign_kept "$r" K1; reqdir_empty "$r" K1
  has "$r/roam.log" "[roamd] kspark user $U: OK ns=2 rows=5 " K1
  n=$(count_of "$r/calls" '^agent '); [ "$n" = 1 ] || fail "K1: $n agent call(s), want 1"
  has "$r/calls" "agent push se= stage=2" "K1 (the chip input is empty, both dumps staged)"
  has "$r/calls" "timeout -k 1 7" "K1 (once's bound)"
  n=$(awk '/^register_all /{print NR; exit}' "$r/calls"); d=$(awk '/^request /{print NR; exit}' "$r/calls")
  [ -n "$n" ] && [ -n "$d" ] && [ "$n" -lt "$d" ] || fail "K1: register_all not called before the request ($n, $d)"
  has "$r/calls" "request ok" "K1 (request <uid>.<16 hex>)"
  hasnt "$r/roam.log" "pass1" "K1 (passphrase in the log)"; hasnt "$r/calls" "pass1" "K1 (passphrase recorded)"
  hasnt "$r/roam.log" "kspark user $U: OK ns=2 rows=5 kwhy" "K1 (kwhy on OK)"
  # K1b a malformed answer: counts read ?, the push still runs.
  r=$(mkroot)
  with_keystore2 "$sh" "$r" "done:ns=x2 rows=5;" "${U}00012.keys" -- "$U" prof pass1
  res_is "$r" OK K1b; has "$r/roam.log" "kspark user $U: OK ns=? rows=? " K1b
  # K2 no answer: the dump keystore2 left is removed, no push, bounded.
  r=$(mkroot); echo dump > "$r/data/misc/keystore/nowhere-export/${U}00012.keys"
  t0=$(date +%s); run_kspark "$sh" "$r" "$U" prof pass1; t1=$(date +%s)
  res_is "$r" ERR-NOANSWER K2; noerr "$r" K2
  n=$(count_of "$r/calls" '^agent '); [ "$n" = 0 ] || fail "K2: $n agent call(s) without an answer"
  mine_gone "$r" K2; foreign_kept "$r" K2; reqdir_empty "$r" K2
  [ $((t1 - t0)) -le $((w + 1)) ] || fail "K2: took $((t1 - t0)) s, KS_DUMP_WAIT is $w"
  has "$r/roam.log" "[roamd] kspark: keystore2 did not answer (is keystore-roam.sh NWP-20261227-06 applied?) user $U " K2
  has "$r/roam.log" "kspark user $U: ERR-NOANSWER ns=? rows=? " K2
  marker "$r" && fail "K2: marker written"
  # K2b no request dir: at once, no request, no push.
  r=$(mkroot); rmdir "$r/data/misc/keystore/nowhere-dumpreq"
  t0=$(date +%s); run_kspark "$sh" "$r" "$U" prof pass1; t1=$(date +%s)
  res_is "$r" ERR-NOANSWER K2b
  [ $((t1 - t0)) -le 1 ] || fail "K2b: took $((t1 - t0)) s with no request dir"
  [ ! -e "$r/data/misc/keystore/nowhere-dumpreq" ] || fail "K2b: roamd created the request dir"
  n=$(count_of "$r/calls" '^agent '); [ "$n" = 0 ] || fail "K2b: agent called"
  has "$r/roam.log" "keystore2 did not answer" K2b
  # K3 .fail: no push, cleaned.
  r=$(mkroot)
  with_keystore2 "$sh" "$r" fail "${U}00012.keys" -- "$U" prof pass1
  res_is "$r" ERR-KS K3; noerr "$r" K3
  n=$(count_of "$r/calls" '^agent '); [ "$n" = 0 ] || fail "K3: agent called on .fail"
  mine_gone "$r" K3; foreign_kept "$r" K3; reqdir_empty "$r" K3
  marker "$r" && fail "K3: marker written"
  # K4 a refused push (rc 4, `keys stale`): ERR-PUSH kwhy=stale, no marker, cleaned.
  r=$(mkroot); echo 4 > "$r/agent.rc"; echo "keys stale" > "$r/agent.why"
  with_keystore2 "$sh" "$r" "done:ns=1 rows=3" "${U}00012.keys" -- "$U" prof pass1
  res_is "$r" ERR-PUSH K4
  has "$r/roam.log" "kspark user $U: ERR-PUSH ns=1 rows=3 kwhy=stale " K4
  marker "$r" && fail "K4: marker written on a refused push"
  mine_gone "$r" K4; foreign_kept "$r" K4; reqdir_empty "$r" K4
  n=$(count_of "$r/calls" '^agent '); [ "$n" = 1 ] || fail "K4: $n agent call(s), want 1 (no ladder)"
  # K4b answered, nothing of this user dumped: OK NODUMP, no push.
  r=$(mkroot)
  with_keystore2 "$sh" "$r" "done:ns=0 rows=0" "" -- "$U" prof pass1
  res_is "$r" "OK NODUMP" K4b
  n=$(count_of "$r/calls" '^agent '); [ "$n" = 0 ] || fail "K4b: agent called with nothing to push"
  marker "$r" && fail "K4b: marker written"
  # K5 uids 9, 0, 012 and a non-number: ERR-UID, nothing written.
  for d in 9 0 012 1x; do
    r=$(mkroot); echo dump > "$r/data/misc/keystore/nowhere-export/${U}00012.keys"
    run_kspark "$sh" "$r" "$d" prof pass1
    res_is "$r" ERR-UID "K5 uid $d"; reqdir_empty "$r" "K5 uid $d"
    n=$(count_of "$r/calls" '^register_all\|^agent '); [ "$n" = 0 ] || fail "K5 uid $d: register_all or agent called"
    has "$r/roam.log" "kspark user -: ERR-UID " "K5 uid $d"
  done
  # K11 the request cannot be written: ERR-KS, no push, this user's dump still removed (as non-root only).
  if [ "$(id -u)" != 0 ]; then
    r=$(mkroot); echo dump > "$r/data/misc/keystore/nowhere-export/${U}00012.keys"
    chmod 555 "$r/data/misc/keystore/nowhere-dumpreq"
    run_kspark "$sh" "$r" "$U" prof pass1
    chmod 755 "$r/data/misc/keystore/nowhere-dumpreq"
    res_is "$r" ERR-KS K11; mine_gone "$r" K11; reqdir_empty "$r" K11
    n=$(count_of "$r/calls" '^agent '); [ "$n" = 0 ] || fail "K11: agent called"
  fi
  # K6 an empty passphrase or name: ERR-ARGS, nothing written.
  for d in "prof:" ":pass1"; do
    r=$(mkroot)
    run_kspark "$sh" "$r" "$U" "${d%%:*}" "${d#*:}"
    res_is "$r" ERR-ARGS "K6 $d"; reqdir_empty "$r" "K6 $d"
    n=$(count_of "$r/calls" '^register_all\|^agent '); [ "$n" = 0 ] || fail "K6 $d: register_all or agent called"
  done
  # K7 `once` makes one agent call on rc 1; the ladder (sleeps stubbed) makes four.
  for d in once ladder; do
    r=$(mkroot); echo 1 > "$r/agent.rc"; echo dump > "$r/data/misc/keystore/nowhere-export/${U}00012.keys"
    t0=$(mktemp -p "$W")
    { prologue "$sh" "$r"; echo 'sleep() { :; }'; printf 'uid=%s; name=prof; pass=pass1\n' "$U"
      if [ "$d" = once ]; then echo 'keystore_push once'; else echo 'keystore_push'; fi
      echo 'echo "$KS_VERDICT" > "$ROOT/res"'; } > "$t0"
    "$sh" "$t0" 2>>"$r/stderr"
    n=$(count_of "$r/calls" '^agent ')
    if [ "$d" = once ]; then
      [ "$n" = 1 ] || fail "K7: once made $n agent call(s), want 1"
      has "$r/calls" "timeout -k 1 7" "K7 once"
    else
      [ "$n" = 4 ] || fail "K7: the ladder made $n agent call(s), want 4"
      has "$r/calls" "timeout -k 5 3600" "K7 ladder"; hasnt "$r/calls" "timeout -k 1 " "K7 ladder"
    fi
    res_is "$r" notsealed "K7 $d"
  done
  # K8 the reap's line, with and without the marker.
  for d in marker none; do
    r=$(mkroot); echo dump > "$r/data/misc/keystore/nowhere-export/${U}00012.keys"
    [ "$d" = none ] || { mkdir -p "$r/state/ks-locksealed"; : > "$r/state/ks-locksealed/$U"; }
    t0=$(mktemp -p "$W")
    { prologue "$sh" "$r"; printf 'uid=%s; _ksv=notsealed\n' "$U"; cat "$WD/reap.blk"; } > "$t0"
    "$sh" "$t0" 2>>"$r/stderr"; noerr "$r" "K8 $d"
    mine_gone "$r" "K8 $d"; foreign_kept "$r" "K8 $d"
    marker "$r" && fail "K8 $d: the marker outlived the reap"
    if [ "$d" = marker ]; then
      has "$r/roam.log" "[roamd] reap: #keys sealed at its cold lock for user $U -- removed the later dump " "K8 marker"
      hasnt "$r/roam.log" "destroyed the unsealable" "K8 marker"
    else
      has "$r/roam.log" "[roamd] reap: destroyed the unsealable #keys dump for user $U (it could never be named again) " "K8 none"
      hasnt "$r/roam.log" "sealed at its cold lock" "K8 none"
    fi
  done
  # K12 btresume removes the marker; btpark keeps it.
  for d in btresume btpark; do
    r=$(mkroot); mkdir -p "$r/state/ks-locksealed"; : > "$r/state/ks-locksealed/$U"
    t0=$(mktemp -p "$W")
    { prologue "$sh" "$r"; printf 'op=%s; uid=%s; DRM_PARK_ROOT=""; BT_RESTORED=0\n' "$d" "$U"
      echo 'bt_seal_capture() { :; }; bt_reset() { :; }; drm_capture() { return 1; }; drm_wipe() { :; }; drm_lay() { :; }'
      cat "$WD/bt.op"; } > "$t0"
    "$sh" "$t0" 2>>"$r/stderr"
    res_is "$r" OK "K12 $d"
    if [ "$d" = btresume ]; then marker "$r" && fail "K12: btresume kept the marker"
    else marker "$r" || fail "K12: btpark removed the marker"; fi
  done
  # K9 staging_boot removes every file in KS_DUMPREQ, keeps the dir; an unset path and a linked dir are not read.
  for d in dir unset link; do
    r=$(mkroot); n="$r/data/misc/keystore/nowhere-dumpreq"
    mkdir -p "$r/data/system/users"; : > "$r/data/system/users/0.xml"
    if [ "$d" = link ]; then
      rmdir "$n"; mkdir -p "$r/outside"; ln -s "$r/outside" "$n"; n="$r/outside"
    fi
    : > "$n/$U.0123456789abcdef"; : > "$n/.$U.fedcba9876543210.tmp"; echo "ns=1 rows=1" > "$n/$U.0123456789abcdef.done"
    : > "$n/$U.0011223344556677.fail"; : > "$n/..odd"
    t0=$(mktemp -p "$W")
    { prologue "$sh" "$r"; echo 'userdir_has_record() { [ "$1" = 0 ]; }'
      [ "$d" != unset ] || echo 'KS_DUMPREQ=""'
      cat "$WD/boot.sh"; echo 'staging_boot; echo "$STAGING_BOOT" > "$ROOT/res"'; } > "$t0"
    "$sh" "$t0" 2>>"$r/stderr"; noerr "$r" "K9 $d"
    t1=$(ls -A "$n" | wc -l | tr -d ' ')
    case "$d" in
      dir)
        [ -d "$n" ] || fail "K9: the request dir was removed"
        [ "$t1" = 0 ] || fail "K9: $t1 file(s) left in the request dir"
        res_is "$r" 6 "K9 (5 request files + user $U2's dump)" ;;
      *) [ "$t1" = 5 ] || fail "K9 $d: the request dir was read ($t1 of 5 left)"; res_is "$r" 1 "K9 $d" ;;
    esac
  done
}

run_all() {
  local sut=$1 sh f0
  WD=$(mktemp -d -p "$W")
  extract "$sut" "$WD" || return 2
  FAILS=0
  for sh in $SHELLS; do
    f0=$FAILS
    cases "$sh"
    echo "  [$sh] $((FAILS - f0)) failed check(s)"
    SHFAILS="$SHFAILS $sh:$((FAILS - f0))"
  done
  return 0
}

if [ "$MODE" = plain ]; then
  echo "test-kspark: $SUT"
  SHFAILS=""
  run_all "$SUT" || exit 1
  if [ "$FAILS" = 0 ]; then echo "PASS test-kspark ($SHELLS )"; exit 0; fi
  echo "FAIL test-kspark: $FAILS failed check(s)"; exit 1
fi

# --mutate
FAST=1
MUTS=0; BAD=0
# mutate <label> <sed program...>: apply to a copy of roamd, then require a failed check under every shell.
mutate() {
  local label=$1 m sh c; shift
  m=$(mktemp -p "$W")
  sed "$@" "$SUT" > "$m"
  MUTS=$((MUTS + 1))
  if cmp -s "$SUT" "$m"; then echo "INERT $label (the mutation did not apply)"; BAD=$((BAD + 1)); return; fi
  SHFAILS=""
  run_all "$m" > "$W/mut.out" 2>&1; c=$?
  if [ "$c" = 2 ]; then echo "INERT $label (extraction failed)"; cat "$W/mut.out"; BAD=$((BAD + 1)); return; fi
  for sh in $SHFAILS; do
    case "$sh" in *:0) echo "SURVIVED $label under ${sh%:*}"; BAD=$((BAD + 1)); return ;; esac
  done
  echo "CONVICTED $label ($SHFAILS )"
}
mutate 'M1 the cleanup skipped on ERR-PUSH (K4)' \
  -e 's/^              \*) ksp_reply=ERR-PUSH ;;$/              *) ksp_reply=ERR-PUSH; ksp_clean() { :; } ;;/'
mutate 'M2 the push runs without an answer (K2)' \
  -e 's/^          elif \[ -e "\$KS_DUMPREQ\/\$ksp_req.done" \]; then$/          elif :; then/'
mutate 'M3 the uid floor dropped (K5 uid 9)' \
  -e '/^    \[ -n "\$ksp_reply" \] || \[ "\$uid" -ge 10 \] || ksp_reply=ERR-UID$/d'
mutate 'M4 once ignored: the ladder runs (K7)' \
  -e 's/^  if \[ "\$1" = once \]; then _kone=1; /  if false; then _kone=1; /'
mutate 'M5 the marker written on a refused push (K4)' \
  -e 's/^              \*) ksp_reply=ERR-PUSH ;;$/              *) mkdir -p "$KS_LOCKSEALED"; : > "$KS_LOCKSEALED\/$uid"; ksp_reply=ERR-PUSH ;;/'
mutate "M6 the cleanup removes every uid's dumps (K10)" \
  -e 's/for _kf in "\$KS_EXPORT\/\$uid"\[0-9\]\[0-9\]\[0-9\]\[0-9\]\[0-9\]\.keys; do/for _kf in "$KS_EXPORT"\/*.keys; do/'
mutate 'M7 staging_boot skips KS_DUMPREQ (K9)' \
  -e 's/^  if \[ -n "\${KS_DUMPREQ:-}" \] && \[ -d "\$KS_DUMPREQ" \]/  if false \&\& [ -d "$KS_DUMPREQ" ]/'
mutate 'M8 a chip input reaches the push (K1, the tie rule)' \
  -e '/^    _se_v=""   # the request.s chip input is empty by contract, as drmparkpush.s$/d'
echo "test-kspark --mutate: $MUTS mutant(s), $BAD not convicted"
[ "$BAD" = 0 ] || exit 1
exit 0
