#!/usr/bin/env bash
# test-gate-footer.sh [<chooser src dir>] [--mutate] -- the gate's bottom line reads the storefront landing drawing's
# text, "no account · nothing kept on this device", lower-case n (Chester, 2026-11-22: "lets sync both. i like the one
# from storefront", "lets go with the lower "n" as it ties with "nowhere""; docs/product-decisions.md, the 2026-11-22
# entry, and the 2026-11-20 entry "The gate is B3", its old quote superseded in place). NWP-20261216-11.
#   F1  buildGate's footer.setText is exactly the new string
#   F2  the old string "No account · nothing kept here" appears nowhere under core/chooser/src
#   F3  `footerView = footer;` is still present, so resume mode still hides the footnote
# --mutate convicts M1 (the old text restored, F1+F2), M2 (capital N, F1), M3 ("device" dropped, F1) and
# M4 (the footerView line removed, F3).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MUTATE=0; args=()
for a in "$@"; do if [ "$a" = "--mutate" ]; then MUTATE=1; else args+=("$a"); fi; done
SRC="${args[0]:-$here/src}"
W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT

NEW='footer.setText("no account · nothing kept on this device");'
OLD='No account · nothing kept here'

# check <src dir>: prints each failed assertion by name; returns non-zero if any failed.
check() {
  local src="$1" java fail=0 hits
  java="$src/com/nowhere/chooser/ChooserActivity.java"
  hits="$(grep -cF -- "$NEW" "$java")"
  [ "$hits" = 1 ] || { echo "FAIL F1: ChooserActivity.java holds $hits copies of: $NEW (want 1)"; fail=1; }
  hits="$(grep -rlF -- "$OLD" "$src")"
  [ -z "$hits" ] || { echo "FAIL F2: the old bottom line is still in: $hits"; fail=1; }
  hits="$(grep -cE '^[[:space:]]*footerView = footer;' "$java")"
  [ "$hits" = 1 ] || { echo "FAIL F3: ChooserActivity.java holds $hits 'footerView = footer;' lines (want 1)"; fail=1; }
  return $fail
}

if [ "$MUTATE" = 0 ]; then
  if out="$(check "$SRC")"; then echo "ok: the gate's bottom line is pinned (F1-F3)"; exit 0; fi
  echo "$out"; exit 1
fi

bad=0
# mutant <name> <expected assertion> <sed expression>: copies the source tree, applies the edit, wants a conviction
# by the named assertion.
mutant() {
  local name="$1" want="$2" expr="$3" d out
  d="$(mktemp -d -p "$W")"
  cp -r "$SRC/." "$d/"
  sed -i "$expr" "$d/com/nowhere/chooser/ChooserActivity.java"
  if cmp -s "$d/com/nowhere/chooser/ChooserActivity.java" "$SRC/com/nowhere/chooser/ChooserActivity.java"; then
    echo "FAIL: mutant $name did not apply"; bad=1; return
  fi
  if out="$(check "$d")"; then echo "SURVIVED: $name"; bad=1; return; fi
  case "$out" in
    *"FAIL $want:"*) echo "convicted: $name (by $want)";;
    *) echo "FAIL: $name was refused, but not by $want: $out"; bad=1;;
  esac
}
mutant "M1 the old text restored" F1 's/no account · nothing kept on this device/No account · nothing kept here/'
mutant "M1 the old text restored" F2 's/no account · nothing kept on this device/No account · nothing kept here/'
mutant "M2 capital N" F1 's/no account · nothing kept on this device/No account · nothing kept on this device/'
mutant "M3 \"device\" dropped" F1 's/nothing kept on this device/nothing kept on this/'
mutant "M4 the footerView line removed" F3 '/^[[:space:]]*footerView = footer;/d'
[ "$bad" = 0 ] && echo "ok: every mutant convicted (M1-M4)"
exit $bad
