#!/usr/bin/env bash
# Make the signing keys of phones that have none yet, and lock them with the release passphrase, in one sitting
# (NWP-20261224-61). Run by the owner of the passphrase, in a terminal, on the build host:
#   Usage: new-phone-keys.sh <tree> <known device> <new device>...
#   e.g.   new-phone-keys.sh /mnt/build/graphene/grapheneos-2026121600 lynx panther cheetah
#
# gen-keys.sh leaves its keys unlocked until somebody runs script/encrypt-keys, and a passphrase mistyped there would show
# only when a release is signed. Here:
#   1. The passphrase is asked for once and must open the releasekey of <known device>, a phone we already sign.
#   2. gen-keys.sh works in a directory of this user in /dev/shm, so no unlocked signing key ever touches a disk.
#   3. Every key is locked, then checked: it opens with the passphrase, not without it, and matches its public half.
#   4. Only then do the keys move to the keys home, one whole phone at a time.
# It never changes a phone that already has a directory in the keys home: it refuses before it asks for the passphrase.
# id_ed25519 (OTA metadata) stays unlocked, as for every phone: script/encrypt-keys does not cover it.
# Exit: 0 all made; 1 a step failed; 2 usage; 3 refused. The passphrase is never printed, logged or an argument.
set -uo pipefail
umask 077
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
die() { echo "new-phone-keys: $2" >&2; exit "$1"; }
[ $# -ge 3 ] || die 2 "usage: new-phone-keys.sh <tree> <known device> <new device>..."
TREE=$1; KNOWN=$2; shift 2
KH="${NOWHERE_KEYS_HOME:-/mnt/build/keys/endospore}"
[ -d "$KH" ] || die 3 "no keys home at $KH"
[ -f "$TREE/script/encrypt-keys" ] && [ -f "$TREE/development/tools/make_key" ] || die 2 "$TREE is not a GrapheneOS tree"
[ -f "$KH/$KNOWN/releasekey.pk8" ] || die 3 "$KNOWN has no releasekey in the keys home"
seen=" "
for d in "$@"; do
  case "$d" in ""|*[!a-z0-9]*) die 2 "'$d' is not a device name" ;; esac
  case "$seen" in *" $d "*) die 2 "$d is named twice" ;; esac
  seen="$seen$d "
  [ -d "$SELF_DIR/../devices/$d" ] || die 2 "$d has no directory under editions/endospore/devices"
  if [ -e "$KH/$d" ] || [ -L "$KH/$d" ]; then die 3 "$d already has keys in the keys home; nothing was made"; fi
done
[ -e "$TREE/keys" ] || [ -L "$TREE/keys" ] && [ "$(readlink -f "$TREE/keys")" != "$(readlink -f "$KH")" ] \
  && die 3 "$TREE/keys is not the keys home; see docs/release-runbook.md section 1b"

W=$(mktemp -d /dev/shm/new-phone-keys.XXXXXXXXXX) || die 1 "no work directory in /dev/shm"
trap 'rm -rf "$W"' EXIT
trap 'exit 1' INT TERM HUP
# gen-keys.sh and encrypt-keys read the tree by paths from the tree's root. A tree whose keys/ is a link to the real home would
# make gen-keys.sh refuse the work directory, so it runs in a directory of links that has no keys/.
mkdir "$W/tree" "$W/home" || die 1 "could not prepare $W"
for e in development external script prebuilts; do [ -e "$TREE/$e" ] && ln -s "$(readlink -f "$TREE/$e")" "$W/tree/$e"; done

read -rsp "Passphrase for the release keys: " PW; echo
[ -n "$PW" ] || die 3 "no passphrase given; nothing was made"
opens() { PW="$PW" openssl pkcs8 -inform DER -in "$1" -passin env:PW -out /dev/null 2>/dev/null; }
if openssl pkcs8 -inform DER -in "$KH/$KNOWN/releasekey.pk8" -nocrypt -out /dev/null 2>/dev/null; then
  die 3 "the releasekey of $KNOWN is not locked, so it cannot prove the passphrase; nothing was made"
fi
opens "$KH/$KNOWN/releasekey.pk8" || die 3 "this is not the passphrase of the release keys; nothing was made"
# A phone whose keys were made earlier under another passphrase would stop the whole signing, so every one is tried now.
for k in "$KH"/*/releasekey.pk8; do
  opens "$k" || echo "WARNING: the keys of $(basename "$(dirname "$k")") do not open with this passphrase" >&2
done
echo "The passphrase is right. Making keys for: $*"

pub() { sha256sum | cut -c1-64; }
one() {   # <dev>: made and locked in the work directory, then checked
  local d=$1 h="$W/home/$1" k a b n=0
  (cd "$W/tree" && NOWHERE_KEYS_HOME="$W/home" bash "$SELF_DIR/gen-keys.sh" "$d") >"$W/$d.log" 2>&1 || { echo "gen-keys.sh failed"; return 1; }
  (password="" new_password="$PW" bash "$W/tree/script/encrypt-keys" "$h") >>"$W/$d.log" 2>&1 </dev/null || { echo "encrypt-keys failed"; return 1; }
  for k in "$h"/*.pk8; do
    n=$((n + 1))
    openssl pkcs8 -inform DER -in "$k" -nocrypt -out /dev/null 2>/dev/null && { echo "${k##*/} is not locked"; return 1; }
    opens "$k" || { echo "${k##*/} does not open"; return 1; }
    a=$(PW="$PW" openssl pkcs8 -inform DER -in "$k" -passin env:PW 2>/dev/null | openssl pkey -pubout 2>/dev/null | pub)
    b=$(openssl x509 -in "${k%.pk8}.x509.pem" -noout -pubkey 2>/dev/null | pub)
    [ "$a" = "$b" ] || { echo "${k##*/} does not match its certificate"; return 1; }
  done
  [ "$n" = 9 ] || { echo "$n keys instead of 9"; return 1; }
  head -1 "$h/avb.pem" | grep -q ENCRYPTED || { echo "avb.pem is not locked"; return 1; }
  a=$(PW="$PW" openssl rsa -in "$h/avb.pem" -passin env:PW -noout -modulus 2>/dev/null | sed 's/^Modulus=//' | tr 'A-F' 'a-f')
  b=$(od -An -v -tx1 -j8 -N512 "$h/avb_pkmd.bin" | tr -d ' \n')   # AvbRSAPublicKeyHeader: two 32-bit words, then the modulus
  [ ${#a} = 1024 ] && [ "$a" = "$b" ] || { echo "avb.pem does not match avb_pkmd.bin"; return 1; }
  [ -s "$h/id_ed25519" ] && [ -s "$h/id_ed25519.pub" ] || { echo "id_ed25519 is missing"; return 1; }
  [ "$(ls "$h" | wc -l)" = 22 ] || { echo "$(ls "$h" | wc -l) files instead of 22"; return 1; }
}
for d in "$@"; do ( one "$d" >"$W/$d.why" 2>&1; echo $? >"$W/$d.rc" ) & done
wait
bad=0
for d in "$@"; do [ "$(cat "$W/$d.rc" 2>/dev/null)" = 0 ] || { echo "$d: FAILED: $(cat "$W/$d.why" 2>/dev/null)"; bad=1; }; done
[ "$bad" = 0 ] || die 1 "nothing was put into the keys home"
for d in "$@"; do
  rm -rf "$KH/.new-$d"
  cp -R "$W/home/$d" "$KH/.new-$d" && diff -r "$W/home/$d" "$KH/.new-$d" >/dev/null && mv -T "$KH/.new-$d" "$KH/$d" \
    || { rm -rf "$KH/.new-$d"; die 1 "$d could not be copied to the keys home; the phones named above it are complete"; }
  echo "$d: made, locked and checked"
done
sync
echo "DONE: $# phones. Now add these directories of $KH to the offline backup: $*"
