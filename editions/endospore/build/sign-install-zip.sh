#!/usr/bin/env bash
# sign-install-zip.sh <release-dir> <device> <BN> <key> -- signs <device>-install-<BN>.zip when generate-release.sh did not.
#
# WHY. GrapheneOS's script/generate-release.sh signs that zip (the command-line install) only behind an `if` on one key
# file. Until 2026110200 the file was id_ed25519, the key gen-keys.sh makes; 2026121600 looks for id_ecdsa, which no
# device of ours has, and skips without a word (NWP-20261224-36). script/ is the GrapheneOS tree's and a repo sync
# rewrites it, so the step lives here. sign-release.sh and build-device.sh call it right after generate-release.sh.
#
# A signature that is already there is kept. A missing key or zip, or a failed ssh-keygen, WARNS and exits 0: the web
# installer checks the MANIFEST's signature, so the release ships without this one. The key has no passphrase.
set -u
[ "$#" = 4 ] || { echo "usage: $0 <release-dir> <device> <BN> <key>" >&2; exit 2; }
Z="$1/$2-install-$3.zip"; KEY="$4"
warn() { echo "WARNING: $2-install-$3.zip has NO signature: $1" >&2; exit 0; }
[ -s "$Z.sig" ] && { echo "   install zip       = signed by generate-release.sh"; exit 0; }
[ -f "$Z" ] || warn "the zip is not in the release directory" "$2" "$3"
[ -f "$KEY" ] || warn "keys/$2/id_ed25519 is missing" "$2" "$3"
rm -f "$Z.sig"
ssh-keygen -Y sign -n "factory images" -f "$KEY" "$Z" </dev/null >/dev/null 2>&1 && [ -s "$Z.sig" ] \
  || { rm -f "$Z.sig"; warn "ssh-keygen failed" "$2" "$3"; }
echo "   install zip       = signed with id_ed25519"
