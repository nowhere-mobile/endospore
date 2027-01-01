#!/usr/bin/env bash
# test-web-package-dl-url.sh [<make-web-package.sh>] [--mutate] -- a new release's manifest names its image on
# dl.nowhere.mobile, at the key ci/publish-images.sh uploads it to, BEFORE the release key signs it (NWP-20261219-04).
#
# make-web-package.sh writes the manifest the Manifest Signer signs. Its images[0].url must be
#   https://dl.nowhere.mobile/endospore/<device>/<OTA version>/<device>-webfactory-<BN>.zip
# (docs/product-decisions.md, 2026-11-13), with the base from NOWHERE_DL_BASE (https://<host> only). The block between
# the `# >>> dl-url` and `# <<< dl-url` anchors is extracted and run, never copied; the lines that call it and the
# manifest's url line are pinned in the script itself. Anchors that move fail the suite with exit 2.
#
# Asserts:
#   dl-url        the URL from the default base, an OTA version and the webfactory file name;
#   dl-base       a base with a path, a port, a trailing slash, http or a query is refused; a plain host is accepted;
#   dl-inputs     a device, an OTA version or a file name of the wrong shape mints no URL;
#   dl-wired      the script checks NOWHERE_DL_BASE before it writes anything, derives IMG_URL from OTA_VER and the
#                 webfactory's own name, and the manifest's "url" is $IMG_URL;
#   dl-version    the manifest's "version" is still REL_VER;
#   phone-names   (NWP-20261224-61) the README published with the source names every phone under devices/, by the label
#                 make-web-package.sh stamps, and so does the edition's own README (absent in the public tree). A phone
#                 with no label yet is named by its codename. A release adds the directory; the text must follow.
#
# --mutate: each mutant (the list is at the bottom) must fail the check it names. One that does not apply is an ERROR.
# Pure logic: no build, no tree, no network.
set -uo pipefail

W="$(mktemp -d)" || exit 2
trap 'rm -rf "$W"' EXIT

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/make-web-package.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }

FAILED=()
ok() { printf '  ok    %s\n' "$1"; }
no() { FAILED+=("$1"); printf '  FAIL  %s: %s\n' "$1" "$2"; }

BLOCK="$(sed -n '/^# >>> dl-url/,/^# <<< dl-url/p' "$SUT")"
case "$BLOCK" in
  *'dl_base_ok()'*'image_url()'*'# <<< dl-url'*) ;;
  *) echo "EXTRACTION FAILED -- the dl-url anchors moved in $SUT" >&2; exit 2 ;;
esac

run() { # run <shell lines>: the block, then the lines, in a subshell of their own
  local f
  f="$(mktemp -p "$W")"
  { printf '%s\n' "$BLOCK"; printf '%s\n' "$1"; } > "$f"
  bash "$f" 2>&1
}

got="$(run 'image_url https://dl.nowhere.mobile lynx 0.5.63 lynx-webfactory-2026122001.zip')"
if [ "$got" = "https://dl.nowhere.mobile/endospore/lynx/0.5.63/lynx-webfactory-2026122001.zip" ]; then ok dl-url
else no dl-url "got [$got]"; fi

bad=""
for b in https://dl.nowhere.mobile/x https://dl.nowhere.mobile/ https://dl.nowhere.mobile:8443 http://dl.nowhere.mobile \
  'https://dl.nowhere.mobile?q' https://DL.nowhere.mobile https://dl '' 'https://u@dl.nowhere.mobile'; do
  r="$(run "dl_base_ok '$b' && echo accepted")"
  [ "$r" = accepted ] && bad+="[$b] "
done
r="$(run 'dl_base_ok https://dl.example.org && echo accepted')"
if [ -z "$bad" ] && [ "$r" = accepted ]; then ok dl-base; else no dl-base "accepted ${bad:-nothing wrong}; plain host: [$r]"; fi

bad=""
for args in 'Lynx 0.5.63 Lynx-webfactory-2026122001.zip' 'lynx 2026.12.20.01 lynx-webfactory-2026122001.zip' \
  'lynx 0.5.63 tegu-webfactory-2026122001.zip' 'lynx 0.5.63 lynx-factory-2026122001.zip' 'lynx 0.5 lynx-webfactory-1.zip'; do
  r="$(run "image_url https://dl.nowhere.mobile $args || echo refused")"
  [ "$r" = refused ] || bad+="[$args -> $r] "
done
if [ -z "$bad" ]; then ok dl-inputs; else no dl-inputs "$bad"; fi

body="$(cat "$SUT")"
first_write="$(grep -n -m1 -e '^unzip -q' -e '^WORK=' "$SUT" | cut -d: -f1)"
check_line="$(grep -n -m1 -F 'dl_base_ok "$DL_BASE" ||' "$SUT" | cut -d: -f1)"
case "$body" in
  *'DL_BASE="${NOWHERE_DL_BASE:-https://dl.nowhere.mobile}"'*'IMG_URL="$(image_url "$DL_BASE" "$DEVICE" "$OTA_VER" "${OUT##*/}")"'*'"url": "$IMG_URL",'*)
    if [ -n "$check_line" ] && [ -n "$first_write" ] && [ "$check_line" -lt "$first_write" ] \
      && [ "$(grep -c -F '"url": ' "$SUT")" = 1 ]; then ok dl-wired
    else no dl-wired "the base check (line ${check_line:-none}) is not before the first write (line ${first_write:-none}), or a second url line"; fi ;;
  *) no dl-wired "the manifest url is not \$IMG_URL from image_url \$DL_BASE \$DEVICE \$OTA_VER \${OUT##*/}" ;;
esac
case "$body" in *'"version": "$REL_VER",'*) ok dl-version ;; *) no dl-version "the manifest version is not REL_VER" ;; esac

ED="$(cd "$(dirname "$0")/.." && pwd)"
PUBLIC_README="${WP_PUBLIC_README:-$ED/public/README.md}"
bad=""; phones=0
for d in "$ED"/devices/*/; do
  d="$(basename "$d")"; phones=$((phones + 1))
  label="$(sed -n "s/^  $d) *LABEL=\"\(Pixel [^\"]*\)\" *;;\$/\1/p" "$SUT")"
  for f in "$PUBLIC_README" "$ED/README.md"; do
    [ "$f" = "$ED/README.md" ] && [ ! -f "$f" ] && continue
    if [ "$f" = "$ED/README.md" ]; then want="| \`$d\` |${label:+ $label |}"; else want="\`$d\`${label:+ ($label)}"; fi
    case "$(tr '\n' ' ' < "$f" | tr -s ' ')" in *"$want"*) ;; *) bad+="[${f##*/endospore/}: $want] " ;; esac
  done
done
if [ -z "$bad" ] && [ "$phones" -gt 0 ]; then ok phone-names; else no phone-names "$phones phones; not named: $bad"; fi

if [ "$MUTATE" = yes ]; then
  echo "== mutants (each must be convicted by the check it names) =="
  if [ "${#FAILED[@]}" -ne 0 ]; then echo "ERROR: the unmutated script fails ${FAILED[*]}"; exit 2; fi
  survived=0
  mutant() { # mutant <label> <check> <sed expression>
    local label="$1" want="$2" expr="$3" m out
    m="$(mktemp -p "$W")"
    sed "$expr" "$SUT" > "$m"
    if cmp -s "$SUT" "$m"; then echo "ERROR: mutant '$label' did not apply"; exit 2; fi
    out="$(bash "$0" "$m" 2>&1)"
    case "$out" in
      *"FAIL  $want:"*) echo "  mutant $label: convicted by '$want'" ;;
      *) echo "  mutant $label: SURVIVED ('$want' passed)"; survived=$((survived + 1)) ;;
    esac
  }
  mutant "storefront path kept" dl-wired 's@"url": "$IMG_URL",@"url": "/install/endospore/$DEVICE/$REL_VER/img/factory.zip",@'
  mutant "base with a path accepted" dl-base 's@(\\.\[a-z0-9\](\[a-z0-9-\]\*\[a-z0-9\])?)+\$ \]\]@(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+(/.*)?$ ]]@'
  mutant "build version in the URL" dl-url "s@printf '%s/endospore/%s/%s/%s' \"\$1\" \"\$2\" \"\$3\" \"\$4\"@printf '%s/endospore/%s/%s/%s' \"\$1\" \"\$2\" \"2026.12.20.01\" \"\$4\"@"
  mutant "file name unchecked" dl-inputs 's@ && \$4 == "\$2-webfactory-"\[0-9\]\*".zip" \]\]@ ]]@'
  mutant "base checked after the first write" dl-wired 's@^dl_base_ok "\$DL_BASE" ||@true ||@'
  mutant "two labels swapped" phone-names 's@^  blazer)   LABEL="Pixel 10 Pro" @  blazer)   LABEL="Pixel 10 Pro XL" @'
  # The text of the release before: its README without one phone.
  sed '/`shiba`/d' "$PUBLIC_README" > "$W/README.md"
  case "$(WP_PUBLIC_README="$W/README.md" bash "$0" "$SUT" 2>&1)" in
    *"FAIL  phone-names:"*'`shiba` (Pixel 8)'*) echo "  mutant a phone missing from the public README: convicted by 'phone-names'" ;;
    *) echo "  mutant a phone missing from the public README: SURVIVED"; survived=$((survived + 1)) ;;
  esac
  if [ "$survived" -ne 0 ]; then echo "$survived mutant(s) SURVIVED"; exit 1; fi
  echo "all 7 mutants convicted"
fi

if [ "${#FAILED[@]}" -ne 0 ]; then echo "FAILED: ${FAILED[*]}"; exit 1; fi
echo "passed"
