#!/usr/bin/env bash
# test-portroot-stage.sh [--mutate] [roamd] -- NWP-20261223-11 (docs/portable-keys.md §7.2, §7.7 slice 2): roamd's
# staging of a session's portable key-root for keystore2, and every path that removes it.
#   stageroot   writes <uid>.<gen> (64 hex, no newline) to the dedicated tmpfs by write-then-rename, 0400, chown
#               1017:1017; nothing at all without the tmpfs (ERR-NOTMPFS); never over another session's <uid>.* file
#               (ERR-BUSY); ERR-UID / ERR-KEY for a malformed line 4 / line 5.
#   droproot    removes <uid>.<gen> only; another generation is ERR-STALE and stays.
#   portroot_drop_uid  (the reap) removes every file of one uid, after `keystore_push wait`.
#   portroot_boot      (the boot sweep) removes a file whose uid has no record, behind user 0's record.
# The arms are extracted with arm_of and the helpers by name; /dev, /data and /proc/mounts are re-rooted, the mount
# table is a fixture file, chown and mv are shims that record their arguments (mv also renames). Every case runs under
# each shell found of bash, sh, dash and mksh; under a shell without the `print` builtin a shim stands in for it.
# --mutate: each N mutant must be CONVICTED under every shell found; one that does not apply is INERT, a failure.
set -u
SUT=${2:-$(dirname "$0")/nowhere_roamd.sh}
[ "${1:-}" = --mutate ] || [ "${1:-}" = "" ] || SUT=$1
[ -f "$SUT" ] || { echo "no roamd at $SUT"; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

arm_of() { awk -v a="  $2)" '$0 == a {f=1} f{print} f&&/^    ;;$/{exit}' "$1"; }
fn_of() { awk -v n="$2" '$0 == n "() {" {f=1} f{print} f&&/^\}$/{exit}' "$1"; }
op_of() { sed -n "/^if \\[ \"\\\$op\" = \"$2\" \\]; then\$/,/^fi\$/p" "$1"; }
reroot() {
  printf '%s\n' "$1" | sed -E -e 's#([" =])/data/#\1$ROOT/data/#g' -e 's#^PORTROOT_DIR=/dev/#PORTROOT_DIR=$ROOT/dev/#' \
    -e 's#^PORTROOT_MOUNTS=/proc/mounts$#PORTROOT_MOUNTS=$ROOT/mounts#'
}
nleft() { printf '%s\n' "$1" | sed -E 's/(^|[[:space:]])#.*$//' | sed -e 's#\$ROOT/##g' -e 's#/dev/null##g' | grep -cE '(^|[^[:alnum:]_])/(data|dev|proc)/'; }

SHELLS=""
for s in bash sh dash mksh; do
  if command -v "$s" >/dev/null 2>&1; then SHELLS="$SHELLS $s"; else echo "skip $s (not found)"; fi
done
[ -n "$SHELLS" ] || { echo "no shell found"; exit 2; }

# Synthetic values only: no real key-root or generation.
KEY=5e1c0a7d93b24f6e8a01c7d5b3e9f2a4c6d8e0f1a3b5c7d9e2f4a6b8c0d1e3f5
KEY2=a3f1e0d8c6b4a2f9e7d5c3b1a0f8e6d4c2b0a9f7e5d3c1b8a6f4e2d0c9b7a5e3
GEN=0123456789abcdef
GEN2=fedcba9876543210

# extract <roamd> <dir>: the re-rooted arms and helpers as files in <dir>, or exit 2.
extract() {
  local f=$1 d=$2 a fn t defs n
  for a in stageroot droproot; do
    t=$(arm_of "$f" "$a")
    case "$t" in *'PORTROOT_DIR'*'
    ;;') ;; *) echo "EXTRACT FAILED: no $a arm in $f"; exit 2 ;; esac
    printf '%s\n' "$t" > "$d/$a.arm"
  done
  t=""
  for fn in userdir_has_record portroot_tmpfs portroot_drop_uid portroot_boot; do
    a=$(fn_of "$f" "$fn")
    [ -n "$a" ] || { echo "EXTRACT FAILED: function $fn not found in $f"; exit 2; }
    t="$t$a"$'\n'
  done
  n=$(grep -cxF -e 'PORTROOT_DIR=/dev/nowhere-portroot' -e 'PORTROOT_MOUNTS=/proc/mounts' "$f")
  [ "$n" = 2 ] || { echo "EXTRACT FAILED: the PORTROOT_DIR / PORTROOT_MOUNTS definitions ($n of 2)"; exit 2; }
  defs=$(grep -xE 'PORTROOT_(DIR|MOUNTS)=.*' "$f")
  t=$(reroot "$defs"$'\n'"$t")
  n=$(nleft "$t"); [ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: $n absolute path(s) left in the helpers"; exit 2; }
  printf '%s\n' "$t" > "$d/helpers.sh"
  for a in stageroot droproot; do
    t=$(reroot "$(cat "$d/$a.arm")")
    n=$(nleft "$t"); [ "$n" = 0 ] || { echo "RE-ROOT INCOMPLETE: $n absolute path(s) left in the $a arm"; exit 2; }
    printf '%s\n' "$t" > "$d/$a.arm"
  done
  op_of "$f" cleanstorage > "$d/clean.op"
  case "$(cat "$d/clean.op")" in *'keystore_push wait'*) ;; *) echo "EXTRACT FAILED: the cleanstorage op"; exit 2 ;; esac
}

# prologue <shell> <root>: what every driver starts with -- the paths, the shims, the helpers.
prologue() {
  local sh=$1 r=$2
  printf 'ROOT=%s\nLOG="$ROOT/roam.log"\nRES="$ROOT/res"\nSTATE="$ROOT/state"\n' "'$r'"
  printf 'chown() { echo "chown $*" >> "$ROOT/calls"; [ ! -e "$ROOT/chownfail" ]; }\n'
  printf 'mv() { echo "mv $*" >> "$ROOT/calls"; command mv "$@"; }\n'
  # mksh's print builtin is used as is; any other shell gets a shim: -r, -n, -rn/-nr, --, no newline under -n.
  if [ "$("$sh" -c 'print -rn -- "a\\b"' 2>/dev/null)" != 'a\b' ]; then
    cat <<'EOF'
print() {
  _pnl=1
  while [ $# -gt 0 ]; do
    case "$1" in -rn|-nr|-n) _pnl=0; shift ;; -r) shift ;; --) shift; break ;; *) break ;; esac
  done
  if [ "$_pnl" = 1 ]; then printf '%s\n' "$*"; else printf '%s' "$*"; fi
}
EOF
  fi
  cat "$WD/helpers.sh"
}

# run_arm <shell> <arm> <root> <uid> <line5>: runs the arm as roamd would; the reply in <root>/res.
run_arm() {
  local sh=$1 a=$2 r=$3 u=$4 l5=$5 drv
  drv=$(mktemp -p "$W")
  {
    prologue "$sh" "$r"
    printf 'op=%s\nname=x\npass=\nuid=%s\nsesec=%s\n_se_v="$sesec"\n' "$a" "'$u'" "'$l5'"
    printf 'case "$op" in\n'; cat "$WD/$a.arm"; printf 'esac\n'
  } > "$drv"
  "$sh" "$drv" 2>>"$r/stderr"
}

# run_fn <shell> <root> <command> <var>: runs one helper; <var>'s value in <root>/out.
run_fn() {
  local sh=$1 r=$2 c=$3 v=$4 drv
  drv=$(mktemp -p "$W")
  { prologue "$sh" "$r"; printf '%s\nprintf "%%s" "$%s" > "$ROOT/out"\n' "$c" "$v"; } > "$drv"
  "$sh" "$drv" 2>>"$r/stderr"
}

FAILS=0
fail() { echo "    FAIL $1"; FAILS=$((FAILS + 1)); }
res_is() { local got; got=$(cat "$1/res" 2>/dev/null); [ "$got" = "$2" ] || fail "$3: reply '$got', want '$2'"; }
out_is() { local got; got=$(cat "$1/out" 2>/dev/null); [ "$got" = "$2" ] || fail "$3: '$got', want '$2'"; }
noerr() { local e; e=$(cat "$1/stderr" 2>/dev/null); [ -z "$e" ] || fail "$2: stderr: $e"; }
# entries <dir>: every name in <dir>, dot files too, one per line, sorted.
entries() { ls -A "$1" 2>/dev/null | LC_ALL=C sort; }

# mkroot [notmpfs]: the portroot dir exists; the mount table lists it as a tmpfs unless notmpfs.
mkroot() {
  local r
  r=$(mktemp -d -p "$W")
  mkdir -p "$r/state" "$r/dev/nowhere-portroot" "$r/data/system/users"
  : > "$r/data/system/users/0.xml"
  {
    echo "proc /proc proc rw 0 0"
    echo "tmpfs $r/dev tmpfs rw 0 0"
    [ "${1:-}" = notmpfs ] || echo "tmpfs $r/dev/nowhere-portroot tmpfs rw,nosuid,nodev,noexec 0 0"
  } > "$r/mounts"
  printf '%s\n' "$r"
}

# cases <shell> <roamd>: every case once under one shell; the failed-check count in FAILS.
cases() {
  local sh=$1 sut=$2 r p u l k f log src a b c
  # S1 no tmpfs line (the directory exists, but nothing is mounted there): ERR-NOTMPFS, the directory empty.
  r=$(mkroot notmpfs); p="$r/dev/nowhere-portroot"
  run_arm "$sh" stageroot "$r" 17 "$GEN:$KEY"
  res_is "$r" ERR-NOTMPFS "S1 no tmpfs"
  [ -z "$(entries "$p")" ] || fail "S1 the directory holds: $(entries "$p" | tr '\n' ' ')"
  noerr "$r" S1
  # S1b a later mount over the tmpfs hides it: ERR-NOTMPFS too.
  r=$(mkroot); p="$r/dev/nowhere-portroot"; echo "/dev/block/x $p ext4 rw 0 0" >> "$r/mounts"
  run_arm "$sh" stageroot "$r" 17 "$GEN:$KEY"
  res_is "$r" ERR-NOTMPFS "S1b a mount over the tmpfs"
  [ -z "$(entries "$p")" ] || fail "S1b the directory holds: $(entries "$p" | tr '\n' ' ')"

  # S2 OK: one file <uid>.<gen>, 64 bytes, mode 0400, chown 1017:1017 and the rename recorded, no .tmp. left.
  r=$(mkroot); p="$r/dev/nowhere-portroot"
  run_arm "$sh" stageroot "$r" 17 "$GEN:$KEY"
  res_is "$r" OK "S2 a stage"
  [ "$(entries "$p")" = "17.$GEN" ] || fail "S2 the directory holds: $(entries "$p" | tr '\n' ' ')"
  [ "$(wc -c < "$p/17.$GEN" 2>/dev/null | tr -d ' ')" = 64 ] || fail "S2 the file is not 64 bytes"
  [ "$(cat "$p/17.$GEN" 2>/dev/null)" = "$KEY" ] || fail "S2 the file does not hold the key-root"
  [ "$(stat -c %a "$p/17.$GEN" 2>/dev/null)" = 400 ] || fail "S2 mode $(stat -c %a "$p/17.$GEN" 2>/dev/null), want 400"
  c=$(cat "$r/calls" 2>/dev/null)
  case "$c" in *"chown 1017:1017 $p/.tmp.17.$GEN"*) ;; *) fail "S2 no chown 1017:1017 of the temp: [$c]" ;; esac
  case "$c" in *"mv -f $p/.tmp.17.$GEN $p/17.$GEN"*) ;; *) fail "S2 no rename of the temp: [$c]" ;; esac
  noerr "$r" S2
  # S8 the log and the reply: the uid (control), never the key-root or the generation.
  log=$(cat "$r/roam.log" 2>/dev/null)
  case "$log" in *"[roamd] stageroot user 17: OK "*) ;; *) fail "S8 the log line is '$log'" ;; esac
  case "$log$(cat "$r/res")" in *"$KEY"*) fail "S8 the log or the reply holds the key-root" ;; esac
  case "$log$(cat "$r/res")" in *"$GEN"*) fail "S8 the log or the reply holds the generation" ;; esac
  case "$log" in *nowhere-portroot*) fail "S8 the log holds a path" ;; esac

  # S2b a chown that fails: ERR-WRITE, nothing left (neither the temp nor the final file).
  r=$(mkroot); p="$r/dev/nowhere-portroot"; : > "$r/chownfail"
  run_arm "$sh" stageroot "$r" 17 "$GEN:$KEY"
  res_is "$r" ERR-WRITE "S2b a failed chown"
  [ -z "$(entries "$p")" ] || fail "S2b the directory holds: $(entries "$p" | tr '\n' ' ')"

  # S3 a second stageroot for that uid, another generation: ERR-BUSY, the first file untouched; another uid stages.
  r=$(mkroot); p="$r/dev/nowhere-portroot"
  run_arm "$sh" stageroot "$r" 17 "$GEN:$KEY"
  run_arm "$sh" stageroot "$r" 17 "$GEN2:$KEY2"
  res_is "$r" ERR-BUSY "S3 the uid holds a key-root"
  [ "$(entries "$p")" = "17.$GEN" ] || fail "S3 the directory holds: $(entries "$p" | tr '\n' ' ')"
  [ "$(cat "$p/17.$GEN" 2>/dev/null)" = "$KEY" ] || fail "S3 the first file changed"
  # S3b a dangling link at <uid>.<other> is BUSY too, and stays a link.
  r=$(mkroot); p="$r/dev/nowhere-portroot"; ln -s "$r/nowhere" "$p/17.$GEN2"
  run_arm "$sh" stageroot "$r" 17 "$GEN:$KEY"
  res_is "$r" ERR-BUSY "S3b a dangling link"
  [ -L "$p/17.$GEN2" ] && [ ! -e "$r/nowhere" ] || fail "S3b the link changed or was followed"
  # S3c uid 170 is not uid 17: it stages beside 17's file.
  run_arm "$sh" stageroot "$r" 170 "$GEN:$KEY"
  res_is "$r" OK "S3c uid 170 beside uid 17"

  # S4 a bad uid: ERR-UID; a bad line 5: ERR-KEY; nothing written.
  for u in "" abc 9; do
    r=$(mkroot); p="$r/dev/nowhere-portroot"
    run_arm "$sh" stageroot "$r" "$u" "$GEN:$KEY"
    res_is "$r" ERR-UID "S4 uid '$u'"
    [ -z "$(entries "$p")" ] || fail "S4 uid '$u': the directory holds: $(entries "$p" | tr '\n' ' ')"
  done
  for l in "$GEN:$(printf '%s' "$KEY" | cut -c1-63)" "$GEN$KEY" "$GEN:$(printf '%s' "$KEY" | cut -c1-63)g" \
           "$(printf '%s' "$GEN" | cut -c1-15):$KEY" "$GEN:${KEY}0" "$GEN:$KEY:" ""; do
    r=$(mkroot); p="$r/dev/nowhere-portroot"
    run_arm "$sh" stageroot "$r" 17 "$l"
    res_is "$r" ERR-KEY "S4 line 5 of ${#l} chars"
    [ -z "$(entries "$p")" ] || fail "S4 line 5 of ${#l} chars: the directory holds: $(entries "$p" | tr '\n' ' ')"
  done

  # S5 droproot: the right generation removes the file (OK 1); another generation is ERR-STALE, the file kept;
  # nothing there is OK 0; a link is removed, its target kept.
  r=$(mkroot); p="$r/dev/nowhere-portroot"
  run_arm "$sh" stageroot "$r" 17 "$GEN:$KEY"
  run_arm "$sh" droproot "$r" 17 "$GEN2"
  res_is "$r" ERR-STALE "S5 another generation"
  [ -e "$p/17.$GEN" ] || fail "S5 another generation removed the file"
  run_arm "$sh" droproot "$r" 17 "$GEN"
  res_is "$r" "OK 1" "S5 the right generation"
  [ -z "$(entries "$p")" ] || fail "S5 the directory holds: $(entries "$p" | tr '\n' ' ')"
  run_arm "$sh" droproot "$r" 17 "$GEN"
  res_is "$r" "OK 0" "S5 nothing there"
  echo target > "$r/target"; ln -s "$r/target" "$p/17.$GEN"
  run_arm "$sh" droproot "$r" 17 "$GEN"
  res_is "$r" "OK 1" "S5 a link"
  [ ! -L "$p/17.$GEN" ] && [ -e "$r/target" ] || fail "S5 the link stayed or its target went"
  run_arm "$sh" droproot "$r" 9 "$GEN"; res_is "$r" ERR-UID "S5 uid 9"
  run_arm "$sh" droproot "$r" 17 "$GEN:$KEY"; res_is "$r" ERR-KEY "S5 a key-root on line 5"
  log=$(cat "$r/roam.log" 2>/dev/null)
  case "$log" in *"[roamd] droproot user 17: OK 1 "*) ;; *) fail "S8 the droproot log is '$log'" ;; esac
  case "$log" in *"$GEN"*|*"$KEY"*) fail "S8 the droproot log holds the generation or the key-root" ;; esac
  noerr "$r" S5

  # S6 the reap helper: every file of uid 17 (final, temp, link) goes; uid 170's and uid 18's stay; the link's target stays.
  r=$(mkroot); p="$r/dev/nowhere-portroot"; echo target > "$r/target"
  : > "$p/17.$GEN"; : > "$p/.tmp.17.$GEN2"; ln -s "$r/target" "$p/17.$GEN2"; : > "$p/170.$GEN"; : > "$p/18.$GEN"
  run_fn "$sh" "$r" 'portroot_drop_uid 17' PORTROOT_VERDICT
  out_is "$r" 3 "S6 the reap verdict"
  [ "$(entries "$p" | tr '\n' ' ')" = "170.$GEN 18.$GEN " ] || fail "S6 the directory holds: $(entries "$p" | tr '\n' ' ')"
  [ -e "$r/target" ] || fail "S6 the link's target was removed"
  run_fn "$sh" "$r" 'portroot_drop_uid 17' PORTROOT_VERDICT
  out_is "$r" none "S6 nothing left to remove"
  r=$(mkroot); rmdir "$r/dev/nowhere-portroot"
  run_fn "$sh" "$r" 'portroot_drop_uid 17' PORTROOT_VERDICT
  out_is "$r" none "S6 no directory"
  noerr "$r" S6

  # S7 the boot sweep: uid 17 has no record (removed, its temp too), uid 18 a backup record (kept), a foreign name kept.
  r=$(mkroot); p="$r/dev/nowhere-portroot"
  : > "$r/data/system/users/18.xml.backup"
  : > "$p/17.$GEN"; : > "$p/.tmp.17.$GEN2"; : > "$p/18.$GEN"; : > "$p/lost+found.x"
  run_fn "$sh" "$r" portroot_boot PORTROOT_BOOT
  out_is "$r" 2 "S7 the boot verdict"
  [ "$(entries "$p" | tr '\n' ' ')" = "18.$GEN lost+found.x " ] || fail "S7 the directory holds: $(entries "$p" | tr '\n' ' ')"
  # S7b user 0's record not visible: UNREACHABLE, nothing removed.
  r=$(mkroot); p="$r/dev/nowhere-portroot"; rm -f "$r/data/system/users/0.xml"; : > "$p/17.$GEN"
  run_fn "$sh" "$r" portroot_boot PORTROOT_BOOT
  out_is "$r" UNREACHABLE "S7b no record of user 0"
  [ -e "$p/17.$GEN" ] || fail "S7b a file was removed without the positive control"
  # S7c no directory: none.
  r=$(mkroot); rmdir "$r/dev/nowhere-portroot"
  run_fn "$sh" "$r" portroot_boot PORTROOT_BOOT
  out_is "$r" none "S7c no directory"
  noerr "$r" S7

  # S8 (source) the write is the print builtin into the temp, in a subshell with umask 077 and noclobber; no printf or
  # echo ever takes the key-root.
  a=$(arm_of "$sut" stageroot | sed -E 's/(^|[[:space:]])#.*$//')
  case "$a" in *'( umask 077; set -C; print -rn -- "$portroot_key" > "$portroot_tmp" )'*) ;;
    *) fail "S8 the key-root is not written by print -rn -- in a confined subshell" ;; esac
  k=$(printf '%s\n' "$a" | grep -E '(printf|echo)[^|;&]*portroot_key' | head -1)
  [ -z "$k" ] || fail "S8 printf or echo takes the key-root: $k"

  # S9 (source, comments stripped) the reap's call sits after `keystore_push wait`, its count-only line straight after
  # it, and both before the KS_CREDS removal.
  src=$(op_of "$sut" cleanstorage | sed -E 's/(^|[[:space:]])#.*$//' | grep -n .)
  a=$(printf '%s\n' "$src" | grep -E '^[0-9]+:  keystore_push wait *$' | cut -d: -f1)
  b=$(printf '%s\n' "$src" | grep -E '^[0-9]+:  portroot_drop_uid "\$uid" *$' | cut -d: -f1)
  c=$(printf '%s\n' "$src" | grep -E '^[0-9]+:  rm -f "\$KS_CREDS" 2>/dev/null *$' | cut -d: -f1)
  l=$(printf '%s\n' "$src" | grep -E '^[0-9]+:  echo "\[roamd\] reap: portroot user \$uid: \$PORTROOT_VERDICT \$\(date\)" >> "\$LOG" *$' | cut -d: -f1)
  if [ -z "$a" ] || [ -z "$b" ] || [ -z "$c" ] || [ -z "$l" ] || [ "$(printf '%s\n' "$a" "$b" "$c" "$l" | wc -l)" -ne 4 ]; then
    fail "S9 the anchors: wait=[$a] call=[$b] creds=[$c] line=[$l]"
  elif [ "$a" -ge "$b" ] || [ "$b" -ge "$c" ] || [ "$l" -ne $((b + 1)) ]; then
    fail "S9 the order: wait=$a call=$b line=$l creds=$c"
  fi
}

FAILED_SHELLS=""
# suite <roamd>: every case under every shell; FAILED_SHELLS holds the shells that failed.
suite() {
  local sh
  WD=$(mktemp -d -p "$W")
  ( extract "$1" "$WD" ) || { FAILED_SHELLS="$SHELLS"; echo "  EXTRACTION FAILED"; return; }
  FAILED_SHELLS=""
  for sh in $SHELLS; do
    FAILS=0
    cases "$sh" "$1"
    if [ "$FAILS" -eq 0 ]; then echo "  ok   $sh"; else echo "  FAIL $sh ($FAILS check(s))"; FAILED_SHELLS="$FAILED_SHELLS $sh"; fi
  done
}

echo "portroot staging of $SUT:"
suite "$SUT"
if [ -n "$FAILED_SHELLS" ]; then echo "FAIL: the portroot suite failed under:$FAILED_SHELLS"; exit 1; fi
echo "PASS: the portroot suite, under:$SHELLS"
[ "${1:-}" = --mutate ] || exit 0

BAD=0
# mutant <label> <python: list of (old, new) pairs, each to match exactly once>
mutant() {
  local label=$1 m sh
  m=$(mktemp -p "$W")
  if ! python3 - "$SUT" "$m" "$2" <<'PY'
import sys, ast
src, dst, pairs = sys.argv[1], sys.argv[2], ast.literal_eval(sys.argv[3])
s = open(src).read()
for old, new in pairs:
    if s.count(old) != 1:
        sys.exit(1)
    s = s.replace(old, new)
open(dst, "w").write(s)
PY
  then echo "INERT     $label -- the mutation did not apply"; BAD=$((BAD + 1)); return; fi
  if ! bash -n "$m" 2>/dev/null; then echo "BROKEN    $label -- the mutant does not parse"; BAD=$((BAD + 1)); return; fi
  echo "$label:"
  suite "$m" >/dev/null
  for sh in $SHELLS; do
    case " $FAILED_SHELLS " in
      *" $sh "*) echo "  CONVICTED $label under $sh" ;;
      *) echo "  SURVIVED  $label under $sh"; BAD=$((BAD + 1)) ;;
    esac
  done
}

mutant "N1 the tmpfs check removed (S1)" \
  "[('    if [ -z \"\$portroot_reply\" ] && ! portroot_tmpfs; then portroot_reply=ERR-NOTMPFS; fi\n', '')]"
mutant "N2 a direct write, no rename (S2)" \
  "[('portroot_tmp=\"\$PORTROOT_DIR/.tmp.\$uid.\$portroot_gen\"', 'portroot_tmp=\"\$PORTROOT_DIR/\$uid.\$portroot_gen\"'), ('         && mv -f \"\$portroot_tmp\" \"\$portroot_dst\" 2>/dev/null \\\\\n', '')]"
mutant "N3 chmod 0444 (S2)" \
  "[('chmod 0400 \"\$portroot_tmp\"', 'chmod 0444 \"\$portroot_tmp\"')]"
mutant "N4 the BUSY check removed (S3)" \
  "[('        portroot_reply=ERR-BUSY; break\n', '        break\n')]"
mutant "N5 droproot ignores the generation (S5)" \
  "[('\n      portroot_dst=\"\$PORTROOT_DIR/\$uid.\$portroot_gen\"\n', '\n      for portroot_dst in \"\$PORTROOT_DIR/\$uid\".*; do break; done\n')]"
mutant "N6 the boot sweep skips the record check (S7)" \
  "[('    userdir_has_record \"\$portroot_u\" && continue\n', '')]"
mutant "N7 the key-root logged (S8)" \
  "[('    portroot_key=\"\"; portroot_gen=\"\"; unset portroot_key', '    echo \"[roamd] stageroot staged \$portroot_key\" >> \"\$LOG\"; portroot_key=\"\"; portroot_gen=\"\"; unset portroot_key')]"
mutant "N8 the reap call moved before keystore_push wait (S9)" \
  "[('  portroot_drop_uid \"\$uid\"\n', ''), ('  keystore_push wait   # #210 p2', '  portroot_drop_uid \"\$uid\"\n  keystore_push wait   # #210 p2')]"

if [ "$BAD" -ne 0 ]; then echo "FAIL: $BAD mutant(s) not convicted"; exit 1; fi
echo "PASS: every mutant CONVICTED under:$SHELLS"
