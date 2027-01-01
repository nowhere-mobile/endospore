#!/usr/bin/env bash
# Tests of new-phone-keys.sh (NWP-20261224-61) with throwaway keys: a stub tree whose tools do what GrapheneOS's do, a keys home
# in a temp directory, a made-up passphrase. --mutate plants one fault at a time in the script; each must fail its own case.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
command -v openssl >/dev/null && command -v python3 >/dev/null || { echo "FAIL openssl or python3 is missing"; exit 1; }
P="made up for this test"
mkdir -p "$W/tree/development/tools" "$W/tree/external/avb" "$W/tree/script" "$W/base/known" "$W/base/old"
cat >"$W/tree/development/tools/make_key" <<'X'
#!/bin/bash
openssl genrsa 2048 2>/dev/null >"$1.tmp"; openssl req -new -x509 -sha256 -key "$1.tmp" -out "$1.x509.pem" -days 9 -subj "/CN=t" 2>/dev/null
openssl pkcs8 -in "$1.tmp" -topk8 -outform DER -out "$1.pk8" -nocrypt; rm "$1.tmp"; exit 1
X
cat >"$W/tree/external/avb/avbtool.py" <<'X'
#!/usr/bin/env python3
import subprocess, sys
k, o = sys.argv[sys.argv.index("--key") + 1], sys.argv[sys.argv.index("--output") + 1]
m = subprocess.run(["openssl", "rsa", "-in", k, "-noout", "-modulus"], capture_output=True, text=True).stdout.strip().split("=")[1]
open(o, "wb").write(b"\0\0\x10\0" + b"\1\2\3\4" + bytes.fromhex(m) + bytes(512))
X
cat >"$W/tree/script/encrypt-keys" <<'X'
#!/bin/bash
set -e
cd "$1"; [ -v password ] && [ -z "$password" ]; export new_password
[ -z "${STUB_SKIP:-}" ] || [ "$(basename "$PWD")" != "$STUB_SKIP" ] || exit "${STUB_RC:-0}"
for k in *.pk8; do openssl pkcs8 -topk8 -inform DER -in "$k" -outform DER -out "$k.n" -passout env:new_password; mv "$k.n" "$k"; done
openssl pkcs8 -topk8 -in avb.pem -out avb.n -passout env:new_password; mv avb.n avb.pem
X
chmod +x "$W/tree/development/tools/make_key" "$W/tree/external/avb/avbtool.py"
for d in known:"$P" old:another; do
  openssl genrsa 2048 2>/dev/null | openssl pkcs8 -topk8 -outform DER -out "$W/base/${d%%:*}/releasekey.pk8" -passout "pass:${d#*:}"
done
suite() {   # <dir with the scripts> <work dir>: prints FAIL <case> lines
  local B=$1 D=$2 H out rc; H="$D/home"; mkdir -p "$D/editions/endospore/devices/"{aa,bb,cc} "$D/shm"; cp -R "$W/base" "$H"
  mkdir -p "$D/editions/endospore/build"; cp "$B"/*.sh "$D/editions/endospore/build/"; B="$D/editions/endospore/build"
  sed -i "s#/dev/shm/#$D/shm/#" "$B/new-phone-keys.sh"
  run() { out=$(printf '%s\n' "$1" | NOWHERE_KEYS_HOME="$H" bash "$B/new-phone-keys.sh" "${@:2}" 2>&1); rc=$?; }
  is() { [ "$2" = "$3" ] || echo "FAIL $1: got '$2', want '$3'"; }
  homes() { ls -A "$H" | tr '\n' ' '; }
  run "wrong" "$W/tree" known aa;       is wrong-passphrase "$rc $(homes)" "3 known old "
  run "another" "$W/tree" known aa;     is another-phones-passphrase "$rc $(homes)" "3 known old "
  run "$P" "$W/tree" known aa old;      is not-in-the-tree "$rc $(homes)" "2 known old "
  mkdir "$D/editions/endospore/devices/old"
  run "$P" "$W/tree" known aa old;      is has-keys-already "$rc $(homes)" "3 known old "
  run "$P" "$W/tree" known aa aa;       is named-twice "$rc" 2
  STUB_SKIP=bb run "$P" "$W/tree" known aa bb;            is left-unlocked "$rc $(homes)" "1 known old "
  STUB_SKIP=bb STUB_RC=5 run "$P" "$W/tree" known aa bb;  is locking-failed "$rc $(homes)" "1 known old "
  run "$P" "$W/tree" known aa cc;       is good "$rc $(homes)" "0 aa cc known old "
  case "$out" in *"keys of old do not open"*) ;; *) echo "FAIL old-warned: no warning" ;; esac
  case "$out" in *"$P"*) echo "FAIL passphrase-printed" ;; esac
  is files "$(ls "$H/aa" 2>/dev/null | wc -l | tr -d ' ')" 22
  is rights "$(stat -c %a "$H/aa" "$H/aa/avb.pem" 2>/dev/null | tr '\n' ' ')" "700 600 "
  is opens "$(P="$P" openssl pkcs8 -inform DER -in "$H/cc/nfc.pk8" -passin env:P -out /dev/null 2>/dev/null; echo $?)" 0
  is nothing-left "$(ls -A "$D/shm" | wc -l | tr -d ' ')" 0
}
mkdir "$W/src"; cp "$HERE/gen-keys.sh" "$HERE/new-phone-keys.sh" "$W/src/"
if [ "${1:-}" != "--mutate" ]; then
  r=$(suite "$W/src" "$W/plain"); [ -z "$r" ] || { echo "$r"; exit 1; }
  echo "ok: 15 checks of new-phone-keys.sh"; exit 0
fi
n=0
mut() {   # <case that must fail> <old> <new>
  local m="$W/m$n"; mkdir -p "$m/src"; cp "$W/src/"*.sh "$m/src/"
  O="$2" N="$3" python3 -c 'import os,sys
p=sys.argv[1]; s=open(p).read(); assert s.count(os.environ["O"])==1, "plant does not match once: "+os.environ["O"]
open(p,"w").write(s.replace(os.environ["O"],os.environ["N"]))' "$m/src/new-phone-keys.sh" || { echo "BAD PLANT $1" >"$m/res"; n=$((n+1)); return; }
  ( r=$(suite "$m/src" "$m/run" 2>&1); case "$r" in *"FAIL $1"*) echo "convicted: $1" ;; *) echo "SURVIVED: $1 [$r]" ;; esac >"$m/res" ) &
  n=$((n+1)); [ $((n % 4)) != 0 ] || wait
}
mut wrong-passphrase 'opens "$KH/$KNOWN/releasekey.pk8" || die' 'true || die'
mut has-keys-already 'if [ -e "$KH/$d" ] ||' 'if false ||'
mut not-in-the-tree '[ -d "$SELF_DIR/../devices/$d" ] ||' 'true ||'
mut named-twice 'seen="$seen$d "' ':'
mut left-unlocked '-out /dev/null 2>/dev/null && { echo "${k##*/} is not locked"; return 1; }' '-out /dev/null 2>/dev/null && return 0'
mut locking-failed '[ "$bad" = 0 ] || die' 'true || die'
mut good '[ "$n" = 9 ]' '[ "$n" = 8 ]'
mut old-warned '|| echo "WARNING: the keys' '|| : "WARNING: the keys'
mut rights 'umask 077' 'umask 022'
mut nothing-left "trap 'rm -rf \"\$W\"' EXIT" ':'
wait; cat "$W"/m*/res; bad=$(cat "$W"/m*/res | grep -vc '^convicted'); echo "$n planted faults, $bad not convicted"; [ "$bad" = 0 ]
