#!/usr/bin/env bash
# test-endospore-priv-shortcut-find.sh [--mutate] -- roamd may look up the shortcut service, and relabel the shortcut
# icons it places, on an Endospore build (NWP-20261210-35, NWP-20261210-36).
#
# WHY COMMITTED. roamd runs as endospore_priv on Endospore. shortcut_apply (grant) and shortcut_late (odrestore) run
# `cmd shortcut unload-user` before they place a profile's pinned home-screen shortcuts. The find was SEEN denied on
# lynx 2026120802 (enforcing, 2026-12-10): `avc: denied { find } ... name=shortcut ... tclass=service_manager`, cmd
# printed `Can't find service shortcut`, roamd logged `unload-failed`, and every pinned shortcut was lost at every
# sign-in. Nothing breaks at build time when the line goes, so this pins it as text:
#   a. the grant line appears exactly once, as a whole uncommented line, in endospore.te;
#   b. no other live line of endospore.te names shortcut_service, so a widened grant fails;
#   c. roamd still runs `cmd shortcut`, the reason for the grant (if it stops, drop the grant and this test together);
#   d. no neverallow in core/ or editions/ sepolicy names endospore_priv with shortcut_service;
#   e. the permissionmgr_service find is still there -- a control that must match, so a broken grep cannot pass.
# NWP-20261210-36: with the find granted, the next step failed on lynx 2026121001: the place's `restorecon -R` was
# denied `relabelto` on shortcut_manager_icons (the bitmaps/ subtree), so roamd logged `placefail`, never marked the
# session applied, and its seal kept the old record. So, for that type too:
#   f. the icon grant lines (dir, file) each appear exactly once, uncommented;
#   g. no other live line of endospore.te names shortcut_manager_icons;
#   h. roamd still runs `restorecon -R "$_live"`, the reason for that grant;
#   and (d) also fails on a neverallow naming endospore_priv with shortcut_manager_icons.
# The policy compile (the real neverallow check) and the device proof are the build host's.
#
#   bash test-endospore-priv-shortcut-find.sh            # the checks
#   bash test-endospore-priv-shortcut-find.sh --mutate   # ... plus broken copies that must each be CONVICTED
#
# TE=<file>, ROAMD=<file> and POLICY_DIRS="<dir> ..." override the inputs.
set -uo pipefail
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
TE="${TE:-$ROOT/editions/endospore/vendor/sepolicy/endospore.te}"
ROAMD="${ROAMD:-$ROOT/core/vendor-common/bin/nowhere_roamd.sh}"
POLICY_DIRS="${POLICY_DIRS:-$ROOT/core $ROOT/editions}"
[ -f "$TE" ] || { echo "no such file: $TE" >&2; exit 2; }
[ -f "$ROAMD" ] || { echo "no such file: $ROAMD" >&2; exit 2; }
for d in $POLICY_DIRS; do [ -d "$d" ] || { echo "no such dir: $d" >&2; exit 2; }; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

GRANT='allow endospore_priv shortcut_service:service_manager find;'
CONTROL='allow endospore_priv permissionmgr_service:service_manager find;'
ICON_DIR='allow endospore_priv shortcut_manager_icons:dir { create_dir_perms relabelto };'
ICON_FILE='allow endospore_priv shortcut_manager_icons:file { create_file_perms relabelto };'
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# (a) the grant, a whole line, exactly once: -x does not count a commented or reshaped copy.
c_line(){ local n; n=$(grep -cxF -- "$GRANT" "$1"); [ "$n" = 1 ] || { echo "    (a) found $n times"; return 1; }; }
# (b) the live lines (comments stripped, trailing blanks trimmed) naming shortcut_service as a whole word must be
# exactly the grant line.
c_surface(){
  local got
  got=$(sed 's/#.*//; s/[[:space:]]*$//' "$1" | awk '{
          n = split($0, t, /[^A-Za-z0-9_]+/)
          for (i = 1; i <= n; i++) if (t[i] == "shortcut_service") { print; next }
        }')
  [ "$got" = "$GRANT" ] && return 0
  echo "    (b) the live shortcut_service lines are:"; printf '      %s\n' "$got"
  return 1
}
# (c) roamd's live code (comments stripped) still runs `cmd shortcut`. Counted, not grep -q: under pipefail an early
# grep -q exit gives sed a SIGPIPE and the pipeline reads as a failure even when the line is there.
c_reason(){ local n; n=$(sed 's/#.*//' "$1" | grep -cE '(^|[^A-Za-z0-9_])cmd shortcut '); [ "${n:-0}" -gt 0 ]; }
# (d) every *.te under the dirs, comments stripped, split into statements on ';'. A macro call has no ';', so the
# word neverallow is found anywhere in a record and only the text from it on is read.
c_never(){
  local files hit
  files=$(find "$@" -name '*.te' -type f 2>/dev/null) || return 1
  [ -n "$files" ] || return 1
  # shellcheck disable=SC2086
  hit=$(sed 's/#.*//' $files | tr '\n' ' ' | tr ';' '\n' \
        | awk '{ s = " " $0 " "
                 p = match(s, /[^A-Za-z0-9_]neverallow[^A-Za-z0-9_]/)
                 if (!p) next
                 s = substr(s, p + 1)
                 n = split(s, t, /[^A-Za-z0-9_]+/); ep = 0; sv = 0
                 for (i = 1; i <= n; i++) {
                   if (t[i] == "endospore_priv") ep = 1
                   if (t[i] == "shortcut_service" || t[i] == "shortcut_manager_icons") sv = 1
                 }
                 if (ep && sv) print s }')
  [ -z "$hit" ]
}
# (e) the control.
c_control(){ local n; n=$(grep -cxF -- "$CONTROL" "$1"); [ "$n" = 1 ]; }
# (f) the two icon grants, each a whole line exactly once.
c_icons(){
  local l n
  for l in "$ICON_DIR" "$ICON_FILE"; do
    n=$(grep -cxF -- "$l" "$1"); [ "$n" = 1 ] || { echo "    (f) found $n times: $l"; return 1; }
  done
}
# (g) the live lines naming shortcut_manager_icons as a whole word must be exactly the two grants, in that order.
c_icon_surface(){
  local got want
  got=$(sed 's/#.*//; s/[[:space:]]*$//' "$1" | awk '{
          n = split($0, t, /[^A-Za-z0-9_]+/)
          for (i = 1; i <= n; i++) if (t[i] == "shortcut_manager_icons") { print; next }
        }')
  want=$(printf '%s\n%s' "$ICON_DIR" "$ICON_FILE")
  [ "$got" = "$want" ] && return 0
  echo "    (g) the live shortcut_manager_icons lines are:"; printf '      %s\n' "$got"
  return 1
}
# (h) roamd's live code still relabels the placed tree. Counted, for the same SIGPIPE reason as (c).
c_icon_reason(){ local n; n=$(sed 's/#.*//' "$1" | grep -cF 'restorecon -R "$_live"'); [ "${n:-0}" -gt 0 ]; }

echo "== endospore_priv may look up the shortcut service =="
c_line "$TE"           && ok "(a) endospore.te holds the shortcut_service find exactly once, uncommented" \
                       || no "(a) the shortcut_service find is missing, commented out, reshaped or duplicated in $TE"
c_surface "$TE"        && ok "(b) no other live line of endospore.te names shortcut_service" \
                       || no "(b) the shortcut_service surface of $TE is not exactly the grant line"
c_reason "$ROAMD"      && ok "(c) roamd still runs cmd shortcut, so the grant is still needed" \
                       || no "(c) roamd no longer runs cmd shortcut: drop the grant and this test together"
# shellcheck disable=SC2086
c_never $POLICY_DIRS   && ok "(d) no neverallow names endospore_priv with shortcut_service" \
                       || no "(d) a neverallow in the policy names endospore_priv with shortcut_service"
c_control "$TE"        && ok "(e) control: the permissionmgr_service find is still present" \
                       || no "(e) control: the permissionmgr_service find is gone -- the check itself cannot be trusted"
c_icons "$TE"          && ok "(f) endospore.te holds the shortcut_manager_icons dir and file grants exactly once each" \
                       || no "(f) a shortcut_manager_icons grant is missing, commented out, reshaped or duplicated in $TE"
c_icon_surface "$TE"   && ok "(g) no other live line of endospore.te names shortcut_manager_icons" \
                       || no "(g) the shortcut_manager_icons surface of $TE is not exactly the two grant lines"
c_icon_reason "$ROAMD" && ok "(h) roamd still restorecons the placed shortcut tree, so the icon grant is still needed" \
                       || no "(h) roamd no longer restorecons the placed tree: drop the icon grants and this check together"

if [ "$MUTATE" = yes ]; then
  echo; echo "== mutations (each MUST be convicted) =="
  mut(){ # mut <label> <check> <file> <sed-expr>  -- on a copy of <file>
    local x; x=$(mktemp -p "$W")
    if ! sed "$4" "$3" > "$x" 2>/dev/null; then no "MUTATION BROKEN (sed): $1"; return; fi
    if cmp -s "$3" "$x"; then no "MUTATION INERT: $1"; return; fi
    if "$2" "$x" >/dev/null; then no "NOT CONVICTED: $1"; else ok "convicted by $2: $1"; fi
  }
  mut "S1 the shortcut_service find deleted"      c_line    "$TE" '/^allow endospore_priv shortcut_service:service_manager find;$/d'
  mut "S2 the shortcut_service find commented out" c_line   "$TE" 's/^allow endospore_priv shortcut_service:service_manager find;$/# &/'
  mut "S3 the shortcut_service find duplicated"   c_line    "$TE" '/^allow endospore_priv shortcut_service:service_manager find;$/p'
  mut "S4 a widened shortcut_service grant appended" c_surface "$TE" '$a allow endospore_priv shortcut_service:service_manager { find add };'
  mut "S5 roamd's cmd shortcut calls removed"     c_reason  "$ROAMD" 's/cmd shortcut /cmd shortcutx /g'
  mut "S6 the control (permissionmgr_service) deleted" c_control "$TE" '/^allow endospore_priv permissionmgr_service:service_manager find;$/d'
  mut "S8 the icon dir grant deleted"            c_icons   "$TE" '/^allow endospore_priv shortcut_manager_icons:dir /d'
  mut "S9 the icon file grant loses relabelto"   c_icons   "$TE" 's/^\(allow endospore_priv shortcut_manager_icons:file { create_file_perms\) relabelto };$/\1 };/'
  mut "S10 the icon dir grant commented out"     c_icons   "$TE" 's/^allow endospore_priv shortcut_manager_icons:dir .*$/# &/'
  mut "S11 a widened icon grant appended"        c_icon_surface "$TE" '$a allow endospore_priv shortcut_manager_icons:lnk_file relabelto;'
  mut "S12 roamd's restorecon of the placed tree removed" c_icon_reason "$ROAMD" 's/restorecon -R "\$_live"/true "$_live"/g'
  # S7: a neverallow spread over lines after a macro call, planted in a copy of endospore.te in its own dir.
  nd=$(mktemp -d -p "$W")
  cp "$TE" "$nd/endospore.te"
  printf 'binder_call(endospore_priv, system_server)\nneverallow endospore_priv {\n    shortcut_service # planted\n}:service_manager find;\n' >> "$nd/endospore.te"
  if c_never "$nd"; then no "NOT CONVICTED: S7 a multi-line neverallow after a macro call planted"
  else ok "convicted by c_never: S7 a multi-line neverallow after a macro call planted"; fi
  cp "$TE" "$nd/endospore.te"
  printf 'neverallow endospore_priv shortcut_manager_icons:dir relabelto;\n' >> "$nd/endospore.te"
  if c_never "$nd"; then no "NOT CONVICTED: S13 a neverallow on shortcut_manager_icons planted"
  else ok "convicted by c_never: S13 a neverallow on shortcut_manager_icons planted"; fi
  # ... and one only in a comment must not count.
  cp "$TE" "$nd/endospore.te"
  printf '# neverallow endospore_priv shortcut_service:service_manager find;\n' >> "$nd/endospore.te"
  if c_never "$nd"; then ok "a commented neverallow is not a neverallow"; else no "a commented neverallow was read as a statement"; fi
  # ... and a commented cmd shortcut must not count as the reason.
  x=$(mktemp -p "$W"); sed 's/cmd shortcut /cmd shortcutx /g' "$ROAMD" > "$x"; printf '# cmd shortcut unload-user\n' >> "$x"
  if c_reason "$x"; then no "a commented cmd shortcut was read as live code"; else ok "a commented cmd shortcut is not a reason"; fi
fi

echo; echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
