#!/usr/bin/env bash
# sign-release.sh [--preflight-only] <BN> <verified-commit> <dev>[:<out-dir>]... -- sign every device of one release in ONE sitting (NWP-20261122-01).
#
# WHY. build-device.sh --release prompts once per device, only after that device's own `m`. So N devices cost N attended
# prompts spread over hours, and a wrong passphrase shows only after the first device's ~17 minutes of signing. Nothing
# checked for other processes of the signing user, which can read /dev/shm/generate-release.* (release_keys.* on an
# older tree) and a child's environment mid-sitting. Decided 2026-10-30 ("every release is proved on a canary first ...",
# "thinking about all 17") and 2026-11-01 (h52 #4, "twenty-two answers to harvests 50, 51 and 52 ..."),
# docs/product-decisions.md.
#
# HOW. Build each device unattended first (`VARIANT=user OUT_DIR=<out> build-device.sh <dev> <BN>`). This script never
# runs `m`. It then, in this order:
#   1. preflights EVERY device before any prompt: the verified commit; per device the target-files' build number, user
#      build, os-ref, source commit, patch markers and release ring; the keys (a tree with no keys/ is linked to the keys
#      home first, keys-home.sh); GrapheneOS full support (support-guard.sh);
#      the OTA stamp; TMPDIR's free space; stale key dirs of this user in /dev/shm; decrypt-keys' password gate. Each
#      refusal names the device; nothing is signed;
#   2. refuses while another process of the signing user runs (sitting-guard.sh), and names each one;
#   3. reads the passphrase ONCE (`read -rs`, never echoed, never exported, an empty one refused);
#   4. proves it on every device's keys before signing anything;
#   5. signs up to SIGN_JOBS devices at once (NWP-20261224-40), each in a background child that alone receives the
#      passphrase. envsetup, lunch and finalize.sh take turns; the long steps after them overlap, as GrapheneOS's own
#      script/generate-releases.sh does (`parallel -j4`). A device that fails stops no other. This user's key dirs are
#      swept whenever no signer runs, and on EXIT, INT, TERM and HUP after every signer has ended;
#   6. writes one bundle releases/<BN>/manifests-<BN>.tar for the local manifest-signing loop (docs/release-runbook.md §4).
#
# Run it INTERACTIVELY in tmux. Defaults as build-device.sh: ENDOSPORE_TREE, ENDOSPORE_REPO; an out dir defaults to
# out-<dev> and a relative one is relative to the tree. Knobs: SIGN_JOBS (devices signed at once, 1 to 9, default 4; 1
# is one after another), TMPDIR (default /mnt/build/tmp), SIGN_MIN_TMP_GIB (default 10 plus 10 per device signed at
# once), SIGN_SHM_DIR (/dev/shm), NOWHERE_OTA_STORE_CONF and NOWHERE_AGENT (as build-device.sh --release).
# Output: each device's full output is in releases/<BN>/sign-<dev>.log (mode 600). The terminal gets only whole lines:
# each device's steps, its warnings, its VERIFY lines, its minutes, and the end of its log when it fails. The Release
# Desk reads those lines (release_desk.py SIGN_LINES), so two devices' output must never share one.
#   exit 0  every device signed      exit 1  a refusal, or a device failed      exit 2  usage
# Pinned by test-sign-release.sh (--mutate).
#
# --preflight-only (first argument only; NWP-20261202-14, docs/release-desk.md §4.3 item 2) runs steps 1 and 2, then
# exits before the prompt: it never reads stdin, never runs openssl, generate-release or tar, and makes no key dir. Its
# stdout holds ONLY these lines, fields separated by one TAB (every other line of the run goes to stderr):
#   PREFLIGHT<TAB><OK|FAIL|WARN><TAB><device or -><TAB><check><TAB><text>
#   PREFLIGHT<TAB>PASS   or   PREFLIGHT<TAB>REFUSED<TAB><number of FAIL lines>       (the last line)
# <check> is one of: commit ota-conf (once), then per device image build-number build-type os-ref source-commit
# patch-markers ring keys signer-key support ota-stamp, then tmpdir stale-keys upstream-gate session (once; device -).
# A check that ran prints one OK line (empty text) or one FAIL line per refusal, whose text is the refusal's own words
# with every TAB and newline turned into a space; WARN is only signer-key (no id_ed25519). A check that did not run
# prints nothing. A commit refusal does not stop the run: every device's source-commit then FAILs. A session FAIL's
# text is sitting-guard.sh's own stderr words without its `pid <n> <comm>` lines, which stay on stderr only.
#   exit 0  PASS      exit 1  REFUSED      exit 2  usage (no last line)
# The grammar is pinned by test-sign-release.sh and the Release Desk's suite.
set -uo pipefail

usage() {
  echo "usage: sign-release.sh [--preflight-only] <BN> <verified-commit> <dev>[:<out-dir>]..." >&2
  [ -z "${1:-}" ] || echo "    $1" >&2
  exit 2
}
PF=""
if [ "${1:-}" = --preflight-only ]; then PF=1; shift; fi
[ "$#" -ge 3 ] || usage "name the build number, the verified commit and at least one device"
BN="$1"; VERIFIED="$2"; shift 2
case "$BN" in [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;; *) usage "build number '$BN' is not 10 digits" ;; esac
DEVS=(); OUTS=()
for a in "$@"; do
  d="${a%%:*}"; o="out-$d"
  case "$a" in *:*) o="${a#*:}"; [ -n "$o" ] || usage "device '$d' names an empty out dir" ;; esac
  case "$d" in '' | *[!a-z0-9]*) usage "bad device '$d' -- use lowercase alphanumerics" ;; esac
  for e in "${DEVS[@]}"; do [ "$e" = "$d" ] && usage "device '$d' is named twice"; done
  DEVS+=("$d"); OUTS+=("$o")
done
# Preflight-only: fd 3 is the original stdout and holds only the PREFLIGHT lines; every other stdout line goes to stderr.
[ -z "$PF" ] || exec 3>&1 1>&2

TREE="${ENDOSPORE_TREE:-/mnt/build/graphene/grapheneos-2026121600}"
REPO="${ENDOSPORE_REPO:-/mnt/build/nowhere-phone}"
B="$REPO/editions/endospore/build"
SHM="${SIGN_SHM_DIR:-/dev/shm}"
JOBS="${SIGN_JOBS:-4}"
case "$JOBS" in [1-9]) ;; *) usage "SIGN_JOBS '$JOBS' is not a number from 1 to 9" ;; esac
[ "$JOBS" -le "${#DEVS[@]}" ] || JOBS="${#DEVS[@]}"
MIN_GIB="${SIGN_MIN_TMP_GIB:-$(( 10 + 10 * JOBS ))}"
MY_UID=$(id -u)

# ---- the ONE handler: on EXIT, INT, TERM and HUP --------------------------------------------------------------------
# An inherited PW (or password) keeps its export flag through a plain assignment, and `read` would then put the
# passphrase in every child's environment: unset both first, so PW is a fresh unexported shell variable.
unset PW password
PW=""; SWEPT=""; T=""; ARMED=""
declare -A RUN=()   # signer pid (its process group too) -> device
own_key_dirs() {   # this uid's decrypted-key dirs in SHM, the current and an older tree's names; never another uid's
  find "$SHM" -mindepth 1 -maxdepth 1 -user "$MY_UID" \( -name 'generate-release.*' -o -name 'decrypt-keys.*' -o -name 'release_keys.*' -o -name 'decrypt_keys.*' \) -print 2>/dev/null
}
sweep_keys() {     # rm -rf, not a shred: accepted by name (h52 #4); /dev/shm is memory
  local d
  while IFS= read -r d; do [ -n "$d" ] && rm -rf -- "$d"; done <<< "$(own_key_dirs)"
}
end_groups() {     # <pgid>...: TERM to each whole process group, up to 5 s in all for them to empty, then KILL
  local g n=0
  for g in "$@"; do kill -TERM -- "-$g" 2>/dev/null; done
  for g in "$@"; do
    while [ "$n" -lt 50 ] && kill -0 -- "-$g" 2>/dev/null; do sleep 0.1; n=$((n+1)); done
    kill -KILL -- "-$g" 2>/dev/null || continue
    n=0; while [ "$n" -lt 20 ] && kill -0 -- "-$g" 2>/dev/null; do sleep 0.1; n=$((n+1)); done; n=50
  done
}
end_signers() {    # two lists: `jobs -p` also names a signer started just before the signal, and RUN one whose shell
  local groups     # has died already (bash forgets that job) while generate-release runs on
  groups="$(jobs -p) ${!RUN[*]}"
  [ -n "${groups// /}" ] || return
  # shellcheck disable=SC2086 -- one pgid per word
  end_groups $groups
  # shellcheck disable=SC2086
  wait $groups 2>/dev/null
}
sweep() {          # $1 exit code, $2 the signal's name (signal traps only)
  [ -n "$SWEPT" ] && return
  SWEPT=1
  # The cleanup's own children are in this process group: a second signal would kill the one that lists the signers,
  # and none of them would be ended. Ignored here, it is ignored in those children too.
  trap '' HUP INT TERM
  end_signers
  PW=""; unset PW
  [ -z "$ARMED" ] || sweep_keys
  [ -z "$T" ] || rm -rf -- "$T"
  [ -z "${2:-}" ] || echo "sign-release: $2: every signer ended, key dirs swept" >&2
  exit "$1"
}
trap 'sweep $?' EXIT
trap 'sweep 129 HUP' HUP
trap 'sweep 130 INT' INT
trap 'sweep 143 TERM' TERM

export TMPDIR="${TMPDIR:-/mnt/build/tmp}"
mkdir -p "$TMPDIR" || { echo "cannot create TMPDIR=$TMPDIR" >&2; exit 1; }
T=$(mktemp -d -p "$TMPDIR" sign-release.XXXXXXXX) || { echo "cannot make a temp dir in $TMPDIR" >&2; exit 1; }

REFUSED=0; NFAIL=0; declare -A PFF=()
pf_line() {        # <OK|FAIL|WARN> <dev|-> <check> <text>: one PREFLIGHT line on fd 3, in preflight-only mode only
  [ -n "$PF" ] || return 0
  printf 'PREFLIGHT\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$(printf '%s' "$4" | tr '\t\n' '  ')" >&3
}
pf_fail() { PFF["$1 $2"]=1; NFAIL=$((NFAIL+1)); pf_line FAIL "$1" "$2" "$3"; }
pf_ok() { [ -n "${PFF["$1 $2"]:-}" ] || pf_line OK "$1" "$2" ""; }   # <dev|-> <check>: after the check ran, OK unless it refused
refuse() { echo "REFUSING: $3" >&2; REFUSED=1; pf_fail "$1" "$2" "$3"; }   # <dev|-> <check> <text>

# ---- PREFLIGHT: every device, before any prompt ---------------------------------------------------------------------
# 2a: the verified commit, once (Q094). Its exit code passes through, as in build-device.sh. Preflight-only goes on with
# FULL empty, so every device's source-commit check refuses too.
if [ -z "$PF" ]; then   # normal mode: a commit refusal ends the run here
  sh "$B/verified-commit-guard.sh" "$REPO" "$VERIFIED" || exit $?
  FULL=$(git -C "$REPO" rev-parse --verify "$VERIFIED^{commit}") || { echo "cannot resolve $VERIFIED in $REPO" >&2; exit 1; }
else
  FULL=""
  sh "$B/verified-commit-guard.sh" "$REPO" "$VERIFIED" 2> "$T/commit.err"; rc=$?
  cat "$T/commit.err" >&2
  if [ "$rc" != 0 ]; then
    e=$(cat "$T/commit.err"); REFUSED=1; pf_fail - commit "${e:-verified-commit-guard.sh exit $rc}"
  elif ! FULL=$(git -C "$REPO" rev-parse --verify "$VERIFIED^{commit}"); then
    FULL=""; echo "cannot resolve $VERIFIED in $REPO" >&2; REFUSED=1; pf_fail - commit "cannot resolve $VERIFIED in $REPO"
  else
    pf_ok - commit
  fi
fi

# 2d: the OTA stamp check needs the store conf and an agent; the text is build-device.sh's.
OTA_AGENT="${NOWHERE_AGENT:-/tmp/agent_host}"
OTA_OK=1
if [ -z "${NOWHERE_OTA_STORE_CONF:-}" ] || [ ! -f "$NOWHERE_OTA_STORE_CONF" ] || [ ! -x "$OTA_AGENT" ]; then
  echo "REFUSING --release: the OTA version check needs NOWHERE_OTA_STORE_CONF (path to the store conf) and an agent" >&2
  echo "    binary (NOWHERE_AGENT, default /tmp/agent_host); one of them is missing. Without them a stamp the field" >&2
  echo "    already has cannot be told from a new one." >&2
  REFUSED=1; OTA_OK=0
  pf_fail - ota-conf "the OTA version check needs NOWHERE_OTA_STORE_CONF (path to the store conf) and an agent"
fi
[ "$OTA_OK" = 0 ] || pf_ok - ota-conf
STAMP=$(tr -d '[:space:]' < "$REPO/core/vendor-common/etc/nowhere-ota-version")

# ':.*' not ':user.*', byte for byte build-device.sh's FPRE.
FPRE='s/^ro\.vendor\.build\.fingerprint=.*\/\([^:]*\):.*/\1/p'
. "$B/target-files-path.sh" || exit 1
check_image() {    # <dev> <out>: 2b, on the target-files zip build-device.sh left
  local DEV="$1" OUT="$2" ABS TFI IMG_BN IMG_TYPE IMG_OSREF IMG_COMMIT RING D
  case "$OUT" in /*) ABS="$OUT" ;; *) ABS="$TREE/$OUT" ;; esac
  TFI=$(nowhere_target_files "$ABS" "$DEV") || TFI=""
  if [ ! -f "$TFI" ]; then
    refuse "$DEV" image "$DEV: no target-files at $TFI -- build it first: VARIANT=user OUT_DIR=$OUT build-device.sh $DEV $BN"
    return
  fi
  pf_ok "$DEV" image
  IMG_BN=$(unzip -p "$TFI" VENDOR/build.prop 2>/dev/null | sed -n "$FPRE" | head -1)
  [ "$IMG_BN" = "$BN" ] || refuse "$DEV" build-number "$DEV: image baked build number '$IMG_BN', not $BN"
  pf_ok "$DEV" build-number
  IMG_TYPE=$(unzip -p "$TFI" SYSTEM/build.prop 2>/dev/null | sed -n 's/^ro\.build\.type=//p' | head -1)
  [ "$IMG_TYPE" = user ] || refuse "$DEV" build-type "$DEV: image is a '$IMG_TYPE' build, not user"
  pf_ok "$DEV" build-type
  IMG_OSREF=$(unzip -p "$TFI" SYSTEM/etc/nowhere/os-ref 2>/dev/null | tr -d '\n')
  [ "$IMG_OSREF" = "os-$DEV" ] || refuse "$DEV" os-ref "$DEV: image os-ref is '$IMG_OSREF', not os-$DEV"
  pf_ok "$DEV" os-ref
  IMG_COMMIT=$(unzip -p "$TFI" SYSTEM/etc/nowhere/source-commit 2>/dev/null | tr -d '\n')
  [ -n "$FULL" ] && [ "$IMG_COMMIT" = "$FULL" ] || refuse "$DEV" source-commit "$DEV: image was staged from '$IMG_COMMIT', not the verified commit ${FULL:-<unresolved>}"
  pf_ok "$DEV" source-commit
  python3 "$B/check-patch-markers.py" --table "$B/patch-markers.tsv" --zip "$TFI" >&2 || refuse "$DEV" patch-markers "$DEV: a framework patch's artifact literal is missing"
  pf_ok "$DEV" patch-markers
  # The sitting signs the RECORD's release ring, whatever NOWHERE_RING the operator's shell holds.
  if ! RING=$(env -u NOWHERE_RING -u NOWHERE_RING_OVERRIDE sh "$B/ring-for-build.sh" "$DEV" release); then
    refuse "$DEV" ring "$DEV: ring-for-build.sh has no release ring"
    return
  fi
  D=$(mktemp -d -p "$T" ring.XXXXXXXX) || { refuse "$DEV" ring "$DEV: cannot make a temp dir"; return; }
  # assert-baked-ring.sh takes a DIRECTORY; its no-ring control needs an os-ref-* there. No conf in the image, no file.
  printf '%s\n' "$IMG_OSREF" > "$D/os-ref-$DEV"
  if unzip -l "$TFI" SYSTEM/etc/nowhere/nowhere.conf >/dev/null 2>&1; then
    unzip -p "$TFI" SYSTEM/etc/nowhere/nowhere.conf > "$D/nowhere.conf" 2>/dev/null
  fi
  if ! sh "$B/assert-baked-ring.sh" "$D" "$RING" "$REPO" >&2; then
    refuse "$DEV" ring "$DEV: the image does not bake its release ring '$RING'"
    echo "    $DEV: rebuild with NOWHERE_RING=$RING NOWHERE_RING_OVERRIDE=1 VARIANT=user OUT_DIR=$OUT build-device.sh $DEV $BN" >&2
  fi
  pf_ok "$DEV" ring
}
check_keys() {     # <dev>: 2c, the key files build-device.sh checks before its own prompt
  local DEV="$1" K="$TREE/keys/$1" f
  # NWP-20261105-19: as build-device.sh --release, keys-home.sh first links a tree with no keys/ to the keys home (it never
  # creates a key). Its refusal is this device's; the file checks below would only repeat it.
  if ! sh "$B/keys-home.sh" "$TREE" "$DEV" >&2; then
    refuse "$DEV" keys "$DEV: no usable keys/$DEV (keys-home.sh, above)"
    return
  fi
  f=$(compgen -G "$K/*.pk8" || true)
  [ -n "$f" ] || refuse "$DEV" keys "$DEV: keys/$DEV/*.pk8 is MISSING"
  [ -f "$K/avb.pem" ] || refuse "$DEV" keys "$DEV: keys/$DEV/avb.pem is MISSING"
  [ -f "$K/avb_pkmd.bin" ] || refuse "$DEV" keys "$DEV: keys/$DEV/avb_pkmd.bin is MISSING -- restore it from the off-box key backup, never gen-keys.sh"
  pf_ok "$DEV" keys
  if [ ! -f "$K/id_ed25519" ]; then
    echo "WARNING: keys/$DEV/id_ed25519 is MISSING -- $DEV-install-$BN.zip will have NO signature" >&2
    pf_line WARN "$DEV" signer-key "$DEV: keys/$DEV/id_ed25519 is MISSING -- $DEV-install-$BN.zip will have NO signature"
  else
    pf_ok "$DEV" signer-key
  fi
}
check_tmp() {      # 2e: unlike build-device.sh, an unmeasurable df REFUSES: the sitting is the expensive part
  local kb gib
  kb=$(df -Pk "$TMPDIR" 2>/dev/null | awk 'NR==2 {print $4}')
  case "$kb" in
    *[!0-9]* | "") refuse - tmpdir "could not measure the free space of TMPDIR $TMPDIR" ;;
    *) gib=$(( kb / 1024 / 1024 ))
       [ "$gib" -ge "$MIN_GIB" ] || refuse - tmpdir "TMPDIR $TMPDIR has $gib GiB free, the sitting needs $MIN_GIB (about 9 GiB per device signed at once, $JOBS here)" ;;
  esac
}
check_stale_key_dirs() {   # 2f: a key dir left by a sitting that died without its sweep
  local s
  s=$(own_key_dirs)
  [ -z "$s" ] || refuse - stale-keys "stale key dir(s) of this user in $SHM: $(printf '%s' "$s" | tr '\n' ' ')-- a sitting died without its sweep; remove them"
}
check_upstream_gate() {    # 2g: what this script relies on in the GrapheneOS tree's script/: 2026110200's strings
  local a b                #     or -v password, as older trees and 2026121600 write it; any other is refused (NWP-20261205-05)
  a=$(cat "$TREE/script/decrypt-keys" 2>/dev/null); b=$(cat "$TREE/script/generate-release.sh" 2>/dev/null)
  case "$a" in
    *'"${password+defined}" = defined'*) ;;
    *'-v password'*) ;;
    *) refuse - upstream-gate "an upstream sync changed the password gate or the key dir; re-read them before signing (script/decrypt-keys has neither '\"\${password+defined}\" = defined' nor '-v password')"; return ;;
  esac
  case "$b" in
    *'/dev/shm/generate-release.'*) ;;
    *'/dev/shm/release_keys.'*) ;;
    *) refuse - upstream-gate "an upstream sync changed the password gate or the key dir; re-read them before signing (script/generate-release.sh has neither '/dev/shm/generate-release.' nor '/dev/shm/release_keys.')" ;;
  esac
}

case "$MIN_GIB" in *[!0-9]*) usage "SIGN_MIN_TMP_GIB '$MIN_GIB' is not a number" ;; esac
for i in "${!DEVS[@]}"; do
  check_image "${DEVS[$i]}" "${OUTS[$i]}"
  check_keys "${DEVS[$i]}"
  sh "$B/support-guard.sh" "${DEVS[$i]}" || refuse "${DEVS[$i]}" support "${DEVS[$i]}: past GrapheneOS's full support"
  pf_ok "${DEVS[$i]}" support
  if [ "$OTA_OK" = 1 ]; then
    bash "$B/ota-field-guard.sh" "${DEVS[$i]}" "$STAMP" "$NOWHERE_OTA_STORE_CONF" "$OTA_AGENT" >&2 || refuse "${DEVS[$i]}" ota-stamp "${DEVS[$i]}: the OTA stamp $STAMP is not above the field's"
    pf_ok "${DEVS[$i]}" ota-stamp
  fi
done
check_tmp
pf_ok - tmpdir
check_stale_key_dirs
pf_ok - stale-keys
check_upstream_gate
pf_ok - upstream-gate
if [ "$REFUSED" = 1 ]; then
  echo "sign-release: preflight refused -- nothing was signed, no passphrase was asked for" >&2
  [ -n "$PF" ] || exit 1
else
  echo "sign-release: preflight passed for ${DEVS[*]} at $BN (commit $FULL)"
fi

# ---- preflight-only: the session guard, the verdict line, and out before the prompt ------------------------------------
if [ -n "$PF" ]; then
  # The guard's stderr is kept in $T and copied to stderr; the FAIL text is its own words without the `pid <n> <comm>`
  # lines, so the names stay on stderr only and a process-table failure reads as itself.
  if sh "$B/sitting-guard.sh" "$$" 2> "$T/session.err"; then rc=0; else rc=$?; fi
  cat "$T/session.err" >&2
  if [ "$rc" = 0 ]; then pf_ok - session; else
    REFUSED=1; why=$(grep -v '^pid [0-9]' "$T/session.err" | tr '\n' ' ' | sed 's/ *$//')
    pf_fail - session "${why:-sitting-guard.sh refused (exit $rc) and printed no reason}"
  fi
  if [ "$NFAIL" = 0 ]; then printf 'PREFLIGHT\tPASS\n' >&3; else printf 'PREFLIGHT\tREFUSED\t%d\n' "$NFAIL" >&3; fi
  exit "$(( NFAIL > 0 ))"
fi

# ---- the same-user refusal ------------------------------------------------------------------------------------------
sh "$B/sitting-guard.sh" "$$" || exit 1
# From here every key dir of this uid is the sitting's own (the guard just proved no other process of it runs), so the
# handler sweeps them. Before, a preflight refusal leaves a stale dir for the operator to read and remove.
ARMED=1

# ---- ONE prompt ---------------------------------------------------------------------------------------------------
# PW is never exported: it reaches a process only as a one-command prefix (the openssl proofs and generate-release).
printf 'passphrase for the release keys (one prompt for %d device(s)): ' "${#DEVS[@]}" >&2
IFS= read -rs PW
echo >&2
[ -n "$PW" ] || { echo "empty passphrase -- refusing (an empty-but-defined password makes decrypt-keys prompt per key on /dev/tty)" >&2; exit 1; }

# ---- PROVE it on every key, before anything is signed ----------------------------------------------------------------
prove_keys() {
  local DEV k hdr
  for DEV in "${DEVS[@]}"; do
    for k in "$TREE/keys/$DEV"/*.pk8; do
      password="$PW" openssl pkcs8 -inform DER -in "$k" -passin env:password -out /dev/null </dev/null >/dev/null 2>&1 \
        || { echo "the passphrase does not open $k -- nothing was signed" >&2; return 1; }
    done
    k="$TREE/keys/$DEV/avb.pem"
    hdr=$(head -1 "$k" 2>/dev/null)
    case "$hdr" in
      *ENCRYPTED*)
        password="$PW" openssl pkey -in "$k" -noout -passin env:password </dev/null >/dev/null 2>&1 \
          || { echo "the passphrase does not open $k -- nothing was signed" >&2; return 1; } ;;
    esac
  done
}
prove_keys || exit 1
echo "sign-release: the passphrase opens every key of ${DEVS[*]}"

# ---- SIGN, up to JOBS devices at once -------------------------------------------------------------------------------
# TWIN: build-device.sh's tail after its avb_pkmd.bin check (finalize, generate-release, make-web-package, VERIFY). Read
# a change to one against the other. Two differences on purpose: `password` is given to generate-release (one prompt
# here, not one per device), and nothing here runs `m` or re-stages.
#
# In a signer fd 1 and 2 are its log, fd 4 the sitting's stdout and fd 5 its stderr. say and die write whole lines.
say() { printf '%s\n' "$1" >&4; printf '%s\n' "$1"; }
die() { printf '%s\n' "$1" >&5; printf '%s\n' "$1"; exit 1; }
sign_one() {       # <dev> <out>, in a subshell
  local DEV="$1" OUT="$2" R TF WF NOTE
  cd "$TREE" || die "$DEV: cd $TREE FAILED"
  # As given, like build-device.sh's OUT_DIR: a relative out dir is relative to the tree, which is the cwd here.
  export OUT_DIR="$OUT" BUILD_NUMBER="$BN"
  # As build-device.sh (#740): derive BUILD_DATETIME from the BN, so a warm out dir's build_date.txt never wins.
  if [ -z "${BUILD_DATETIME:-}" ]; then
    local _bd="${BN:0:8}" _bseq="${BN:8}" _epoch
    if _epoch=$(date -u -d "${_bd:0:4}-${_bd:4:2}-${_bd:6:2} 00:00:00" +%s 2>/dev/null); then
      export BUILD_DATETIME=$((_epoch + 10#${_bseq:-0}))
    else
      export BUILD_DATETIME=$(date -u +%s)
    fi
  fi
  # One device at a time up to the end of finalize.sh: these run the build system in the one shared tree. The lock is
  # fd 9 of this subshell alone (9>&- on each step), so nothing a step leaves running can hold it.
  exec 9> "$T/tree.lock"
  flock 9 || die "$DEV: the tree lock FAILED"
  source build/envsetup.sh >/dev/null 2>&1 9>&- || die "$DEV: envsetup FAILED"
  [ "$BUILD_NUMBER" = "$BN" ] || die "$DEV: BUILD_NUMBER is '$BUILD_NUMBER' after envsetup, not '$BN' -- FAILED"
  lunch "$DEV-cur-user" >/dev/null 2>&1 9>&- || die "$DEV: lunch $DEV-cur-user FAILED"
  say "== $DEV: finalize (BUILD_DATETIME $BUILD_DATETIME) =="
  bash script/finalize.sh 9>&- || die "$DEV: finalize FAILED"
  exec 9>&-
  say "== $DEV: generate-release =="
  password="$PW" bash script/generate-release.sh "$DEV" "$BN" || die "$DEV: generate-release FAILED"
  R="$TREE/releases/$BN/release-$DEV-$BN"
  NOTE=$(bash "$B/sign-install-zip.sh" "$R" "$DEV" "$BN" "$TREE/keys/$DEV/id_ed25519" 2>&1)
  case "$NOTE" in *WARNING*) printf '%s\n' "$NOTE" >&5 ;; esac
  printf '%s\n' "$NOTE"
  say "== $DEV: make-web-package =="
  bash "$B/make-web-package.sh" "$R" "$DEV" "$BN" || die "$DEV: make-web-package FAILED"
  TF="$R/$DEV-target_files.zip"; WF="$R/$DEV-webfactory-$BN.zip"
  # Every line names its device: bash writes them one by one, so another device's line can land between two of them.
  NOTE="== $DEV: VERIFY ==
   $DEV os-ref (signed)   = $(unzip -p "$TF" SYSTEM/etc/nowhere/os-ref 2>/dev/null | tr -d '\n')  (want os-$DEV)
   $DEV build fingerprint = $(unzip -p "$TF" VENDOR/build.prop 2>/dev/null | grep -m1 '^ro.vendor.build.fingerprint=' | cut -d= -f2-)
   $DEV nowhere_seed_home = $(unzip -l "$TF" SYSTEM/bin/nowhere_seed_home 2>/dev/null | grep -c 'SYSTEM/bin/nowhere_seed_home') (want 1)
   $DEV sqlite3           = $(unzip -l "$TF" SYSTEM/bin/sqlite3 2>/dev/null | grep -c 'SYSTEM/bin/sqlite3') (want 0)
   $DEV webfactory        = $(stat -c %s "$WF" 2>/dev/null) bytes
   $DEV sha256            = $(sha256sum "$WF" 2>/dev/null | cut -d' ' -f1)"
  say "$NOTE"
  say "== $DEV RELEASE DONE -- $R =="
}
declare -A BEGAN=() RESULT=()
LOGS="$TREE/releases/$BN"
mkdir -p "$LOGS" || { echo "sign-release: cannot create $LOGS -- nothing was signed" >&2; exit 1; }
start_signer() {   # <dev> <out>
  # In the background, in its own process group, so end_signers reaches generate-release and its openssl too.
  ( umask 077; : > "$LOGS/sign-$1.log" )
  BEGAN[$1]=$SECONDS
  set -m
  ( trap - EXIT INT TERM HUP; exec 4>&1 5>&2 > "$LOGS/sign-$1.log" 2>&1; sign_one "$1" "$2" ) </dev/null &
  RUN[$!]=$1
  set +m
}
reap_signers() {   # waits until at least one signer has ended, and records each one that has
  local p DEV rc n=0
  while :; do
    for p in "${!RUN[@]}"; do
      kill -0 "$p" 2>/dev/null && continue
      wait "$p"; rc=$?
      end_groups "$p"   # a signer's shell killed alone (kill -9, out of memory) leaves generate-release running
      DEV="${RUN[$p]}"; unset "RUN[$p]"; n=1
      if [ "$rc" = 0 ]; then RESULT[$DEV]=signed; else
        RESULT[$DEV]=failed
        echo "sign-release: $DEV FAILED (exit $rc); the other devices go on. The end of $LOGS/sign-$DEV.log:" >&2
        tail -n 20 "$LOGS/sign-$DEV.log" 2>/dev/null | sed "s/^/    $DEV | /" >&2
      fi
      # A dir names no device, so none is removed while another signer may own it. generate-release.sh and decrypt-keys
      # remove their own on exit; what a killed one left stays until no signer runs, at the latest the sitting's end.
      [ "${#RUN[@]}" -gt 0 ] || sweep_keys
      echo "sign-release: $DEV ended after $(( (SECONDS - BEGAN[$DEV] + 30) / 60 )) min"
    done
    [ "$n" = 0 ] || return 0
    sleep 0.2
  done
}
echo "sign-release: ${#DEVS[@]} device(s), $JOBS at once; each one's full output is in $LOGS/sign-<device>.log"
SITTING=$SECONDS
for i in "${!DEVS[@]}"; do
  while [ "${#RUN[@]}" -ge "$JOBS" ]; do reap_signers; done
  start_signer "${DEVS[$i]}" "${OUTS[$i]}"
done
while [ "${#RUN[@]}" -gt 0 ]; do reap_signers; done
PW=""; unset PW
echo "sign-release: the signing took $(( (SECONDS - SITTING + 30) / 60 )) min for ${#DEVS[@]} device(s), $JOBS at once"
SIGNED=(); FAILED=()
for DEV in "${DEVS[@]}"; do
  if [ "${RESULT[$DEV]:-}" = signed ]; then SIGNED+=("$DEV"); else FAILED+=("$DEV"); fi
done

# ---- BUNDLE and summary ---------------------------------------------------------------------------------------------
if [ "${#SIGNED[@]}" -gt 0 ]; then
  TARF="$TREE/releases/$BN/manifests-$BN.tar"
  TARGS=()
  for DEV in "${SIGNED[@]}"; do TARGS+=(-C "$TREE/releases/$BN/release-$DEV-$BN" "$DEV-manifest-$BN.json"); done
  if tar -cf "$TARF" "${TARGS[@]}"; then
    echo "manifest bundle: $TARF"
    echo "copy it to the operator machine and sign every manifest in one loop (docs/release-runbook.md §4):"
    echo "    tar -xf manifests-$BN.tar && for m in *-manifest-$BN.json; do <the local release tool, the edition's release key> \"\$m\"; done"
  else
    echo "sign-release: could not write $TARF" >&2
    FAILED+=("bundle")
  fi
fi
for DEV in "${SIGNED[@]}"; do echo "  $DEV signed"; done
for DEV in "${FAILED[@]}"; do echo "  $DEV FAILED"; done
[ "${#FAILED[@]}" -eq 0 ] || exit 1
exit 0
