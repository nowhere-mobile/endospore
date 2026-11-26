#!/usr/bin/env bash
# test-rec-base.sh [--mutate] -- NWP-20261217-05 (slice 3 of docs/multi-device-convergence.md: the call log's K2
# identity, its base table and the #rec size measurement, behind NOWHERE_CONVERGE).
#
# Go: `go test -run 'RecBase|SigninSummary'` (rec_base_test.go, signin_summary_test.go).
# roamd: rec_base_call is extracted BY NAME from nowhere_roamd.sh and run under every shell found among bash, sh, dash
# and mksh, with nowhere_db_fix, cp and $AGENT stubbed:
#   R1 off (NOWHERE_CONVERGE unset, 0 or another word): nothing runs, no line, no stage
#   R2 on (measure, 1): the tool reads the staged copy (db and -wal), the agent gets its rows, the stage is gone after,
#      and roamd logs `rc=<n>`; an agent exit 3 is logged and the helper still returns 0
#   R3 no tool: `unread no-tool`, the agent runs on an empty stdin (it removes the earlier table), no stage
#   R4 no db: `unread no-db`, likewise
#   R5 the call site: once, after the mms-remap block's `fi`, inside `if [ -z "$_innet" ]`
# --mutate: each mutant must be CONVICTED by the test or roamd case named for it; one that does not apply, does not
# compile, or fails only another test counts as a failure. Go mutants go in through `go test -overlay`, so the source
# tree is never edited. B2 drops only the uvarint length and keeps the class byte: the fields still frame apart, so
# TestRecBaseIdentity convicts it through its independent vector (the id and digest built byte by byte in the test).
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN_RE='RecBase|SigninSummary'
ROAMD=../vendor-common/bin/nowhere_roamd.sh
MUTATE=0
[ "${1:-}" = --mutate ] && MUTATE=1

out=$(go test -count=1 -run "$RUN_RE" -v . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1

# ---------------------------------------------------------------------------------------------------- roamd
SHELLS=()
seen=" "
for s in bash sh dash mksh; do
  p=$(command -v "$s" 2>/dev/null) || continue
  r=$(readlink -f "$p")
  case "$seen" in *" $r "*) continue ;; esac
  seen="$seen$r "; SHELLS+=("$p")
done
[ "${#SHELLS[@]}" -gt 0 ] || { echo "FAIL: no shell found"; exit 2; }
echo "shells: ${SHELLS[*]}"

FN=$(mktemp -p "$W" fn.XXXX) || exit 2
awk '$0 == "rec_base_call() { # <uid>" {f=1} f{print} f&&/^\}$/{exit}' "$ROAMD" > "$FN"
if [ ! -s "$FN" ] || ! grep -q 'calllog-rows' "$FN"; then echo "FAIL: could not extract rec_base_call from $ROAMD"; exit 2; fi

TOTAL=0
DBREL='data/user_de/10/com.android.providers.contacts/databases/calllog.db'
ROWS=$'3135353530313031\t1700000000000\t42\t1\t0\t1\nend 1'

# run_case <shell> <fn file> <mode> <db yes|no> <tool yes|no> [agent rc]: sets T, the case root. The helper's status
# goes to $T/rc; the stubs record to $T/calls; a stage seen by the tool is recorded as `staged db` / `staged wal`.
T=
run_case() {
  local sh=$1 fn=$2 mode=$3 db=$4 tool=$5 arc=${6:-0}
  T=$(mktemp -d -p "$W" case.XXXX) || return 1
  mkdir -p "$T/bin" "$T/state" "$(dirname "$T/$DBREL")"
  if [ "$db" = yes ]; then printf 'db' > "$T/$DBREL"; printf 'wal' > "$T/$DBREL-wal"; fi
  if [ "$tool" = yes ]; then
    cat > "$T/bin/nowhere_db_fix" <<EOF
#!/bin/sh
echo "tool \$1" >> "$T/calls"
[ -f "\$2" ] && echo "staged db" >> "$T/calls"
[ -f "\$2-wal" ] && echo "staged wal" >> "$T/calls"
printf '%s\n' '$(printf '%s' "$ROWS" | sed -n 1p)' 'end 1'
EOF
    chmod +x "$T/bin/nowhere_db_fix"
  fi
  cat > "$T/agent" <<EOF
#!/bin/sh
echo "agent \$1 \$2 \$3 \$4 \$5" >> "$T/calls"
in=\$(cat)
if [ -z "\$in" ]; then echo "agent stdin empty" >> "$T/calls"; else echo "agent stdin \$in" | tr '\t\n' ' _' >> "$T/calls"; echo >> "$T/calls"; fi
echo "rec base call: stub"
exit $arc
EOF
  chmod +x "$T/agent"
  sed -e "s#/data/#$T/data/#g" -e "s#/system/bin/nowhere_db_fix#$T/bin/nowhere_db_fix#g" "$fn" > "$T/fn"
  {
    printf 'LOG="%s/log"; STATE="%s/state"; AGENT="%s/agent"; name="rbprof"; pass="rbpass"; _se_v=""; _fh_v=""\n' "$T" "$T" "$T"
    case "$mode" in unset) printf 'unset NOWHERE_CONVERGE\n' ;; *) printf 'NOWHERE_CONVERGE="%s"\n' "$mode" ;; esac
    printf 'pw() { printf "%%s\\n" "%s/pwfile"; }\n' "$T"
    printf 'pwv() { [ -z "$1" ] || pw "$1"; }\n'
    printf 'cp() { echo "cp" >> "%s/calls"; command cp "$@"; }\n' "$T"
    cat "$T/fn"
    printf 'rec_base_call 10; echo "$?" > "%s/rc"\n' "$T"
  } > "$T/run.sh"
  : > "$T/log"
  if [ "${sh##*/}" = bash ]; then "$sh" --posix "$T/run.sh" >/dev/null 2>&1
  else "$sh" "$T/run.sh" >/dev/null 2>&1; fi
  return 0
}

logged() { local c; c=$(cat "$T/log" 2>/dev/null); case "$c" in *"$1"*) return 0 ;; esac; return 1; }
calls() { local c; c=$(cat "$T/calls" 2>/dev/null); case "$c" in *"$1"*) return 0 ;; esac; return 1; }

# cases <shell> <fn file> <quiet>: R1-R4; prints each failed check (every check when not quiet); returns the number of
# failed checks. A check's name starts with its case (R1 ...), so a mutant run can say which case convicted it.
FAILED=
cases() {
  local sh=$1 fn=$2 quiet=$3 n=0 m
  FAILED=
  chk() {
    if [ "$1" = 0 ]; then [ -n "$quiet" ] || echo "  ok    [$sh] $2"
    else [ -n "$quiet" ] || echo "  FAIL  [$sh] $2"; n=$((n + 1)); FAILED="$FAILED|$2"; fi
  }
  t() { if "$@"; then echo 0; else echo 1; fi; }
  for m in unset 0 yes; do
    run_case "$sh" "$fn" "$m" yes yes || return 99
    chk "$(t [ ! -e "$T/calls" ])" "R1 off ($m): nothing runs"
    chk "$(t [ ! -s "$T/log" ])" "R1 off ($m): no line"
    chk "$(t [ ! -e "$T/state/recbase" ])" "R1 off ($m): no stage"
    chk "$(t [ "$(cat "$T/rc")" = 0 ])" "R1 off ($m): returns 0"
  done
  for m in measure 1; do
    run_case "$sh" "$fn" "$m" yes yes || return 99
    chk "$(t calls "tool calllog-rows")" "R2 on ($m): the tool reads the call log"
    chk "$(t calls "staged db")" "R2 on ($m): the tool reads the staged db"
    chk "$(t calls "staged wal")" "R2 on ($m): the -wal is staged beside it"
    chk "$(t calls "agent rec-base s3 rbprof $T/pwfile call")" "R2 on ($m): the agent runs rec-base with the pass file"
    chk "$(t calls "agent stdin 3135353530313031 1700000000000 42 1 0 1_end 1")" "R2 on ($m): the agent reads the tool's rows"
    chk "$(t [ ! -e "$T/state/recbase" ])" "R2 on ($m): the stage is gone after the call"
    chk "$(t logged "[roamd] rec base call: rc=0 (user 10)")" "R2 on ($m): roamd logs rc=0"
    chk "$(t [ "$(cat "$T/rc")" = 0 ])" "R2 on ($m): returns 0"
  done
  run_case "$sh" "$fn" measure yes yes 3 || return 99
  chk "$(t logged "[roamd] rec base call: rc=3 (user 10)")" "R2 on, agent exit 3: roamd logs rc=3"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "R2 on, agent exit 3: returns 0"
  chk "$(t [ ! -e "$T/state/recbase" ])" "R2 on, agent exit 3: the stage is gone after the call"
  run_case "$sh" "$fn" measure yes no || return 99
  chk "$(t logged "[roamd] rec base call: unread no-tool (user 10)")" "R3 no tool: unread no-tool"
  chk "$(t calls "agent stdin empty")" "R3 no tool: the agent runs on an empty stdin"
  chk "$(t [ ! -e "$T/state/recbase" ])" "R3 no tool: no stage"
  chk "$(t [ "$(cat "$T/rc")" = 0 ])" "R3 no tool: returns 0"
  run_case "$sh" "$fn" 1 no yes || return 99
  chk "$(t logged "[roamd] rec base call: unread no-db (user 10)")" "R4 no db: unread no-db"
  chk "$(t calls "agent stdin empty")" "R4 no db: the agent runs on an empty stdin"
  chk "$(t [ ! -e "$T/state/recbase" ])" "R4 no db: no stage"
  return "$n"
}

for SH in "${SHELLS[@]}"; do
  cases "$SH" "$FN" ""; f=$?
  TOTAL=$((TOTAL + f))
done

# R5: the call site, statically
SITE=$(awk '
  $0 == "          unset _mmsrc" { s = 1; next }
  s == 1 { if ($0 == "        fi") { s = 2; next } else { s = 0 } }
  s == 2 { if ($0 ~ /^        rec_base_call "\$uid"( |$)/) { s = 3; next } else { s = 0 } }
  s == 3 { if ($0 == "      fi") { print "ok" } s = 0 }
' "$ROAMD")
NCALL=$(grep -cE '^[[:space:]]*rec_base_call "\$uid"' "$ROAMD")
INNET=$(awk '/^      if \[ -z "\$_innet" \]; then .*MMS remap/ {f=1} f && /^        rec_base_call "\$uid"/ {print "in"; exit} f && /^      fi$/ {exit}' "$ROAMD")
if [ "$SITE" = ok ] && [ "$NCALL" = 1 ] && [ "$INNET" = in ]; then echo "  ok    R5 the call site: once, after the mms-remap fi, inside if [ -z \"\$_innet\" ]"
else echo "  FAIL  R5 the call site (after-fi '$SITE', calls $NCALL, in-innet '$INNET')"; TOTAL=$((TOTAL + 1)); fi

if [ "$TOTAL" -gt 0 ]; then echo "FAILED: $TOTAL roamd check(s)"; exit 1; fi
echo "== roamd: all cases pass"
[ "$MUTATE" = 1 ] || exit 0

# ---------------------------------------------------------------------------------------------------- mutants
fails=0
mut() { # mut <label> <want test> <file> <old> <new> ...: replaces the FIRST exact match of each old in file
  local label="$1" want="$2" src="$3" m ov out rc
  shift 3
  m=$(mktemp -p "$W" mut.XXXX.go) && ov=$(mktemp -p "$W" ov.XXXX.json) || { echo "  INERT     $label -- no temp file"; fails=$((fails+1)); return; }
  python3 -I - "$src" "$m" "$@" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import sys
src, dst, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
s = open(src).read()
for k in range(0, len(pairs), 2):
    old, new = pairs[k], pairs[k + 1]
    if old not in s:
        sys.exit(1)
    s = s.replace(old, new, 1)
open(dst, 'w').write(s)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$m" >"$ov"
  if ! out=$(go vet -overlay "$ov" . 2>&1); then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; fails=$((fails+1)); return
  fi
  out=$(go test -count=1 -overlay "$ov" -run "$RUN_RE" . 2>&1); rc=$?
  if ! score_mutant "$label" "$rc" "$out"; then fails=$((fails+1)); return; fi
  if [[ "$out" != *"--- FAIL: $want "* ]]; then
    echo "  WRONG-TEST $label -- $want did not fail"; fails=$((fails+1))
  fi
}
mut "B1 the merge key not from the DK" TestRecBaseIdentity rec_base.go \
  'hkdf.New(sha256.New, dk, nil, []byte("nowhere-merge-id-v1"))' 'hkdf.New(sha256.New, []byte("constant"), nil, []byte("nowhere-merge-id-v1"))'
mut "B2 no length framing (the class byte kept)" TestRecBaseIdentity rec_base.go \
  $'\tdst = binary.AppendUvarint(dst, uint64(len(f.b)))\n' $'\t_ = binary.AppendUvarint\n'
mut "B3 the flags in the id" TestRecBaseIdentity rec_base.go \
  'range []recField{r.number, r.date, r.duration, r.typ}' 'range []recField{r.number, r.date, r.duration, r.typ, r.isNew, r.isRead}'
mut "B4 written with the flag off" TestRecBaseOff rec_base.go \
  $'func recBaseRun(args []string, in io.Reader, out io.Writer) int {\n\tif convergeDir() == "" {' \
  $'func recBaseRun(args []string, in io.Reader, out io.Writer) int {\n\tif false {' \
  $'func recBaseFile(bare, pass, kind string) string {\n\td := convergeDir()' \
  $'func recBaseFile(bare, pass, kind string) string {\n\td := filepath.Join(os.Getenv("NOWHERE_STATE"), "converge")'
mut "B5 the end count not checked" TestRecBaseStrict rec_base.go \
  'if err != nil || want != len(lines)-1 {' 'if err != nil {'
mut "B6 a parse failure keeps the old table" TestRecBaseStrict rec_base.go \
  $'\tos.Remove(f) // no base until this read has passed: a failure below leaves none\n' '' \
  $'\t\tos.Remove(f)\n\t\tfmt.Fprintf(out, "rec base call: unread %s\\n", why)' $'\t\tfmt.Fprintf(out, "rec base call: unread %s\\n", why)'
mut "B7 the number in the stdout line" TestRecBaseNoNames rec_base.go \
  'fmt.Fprintf(out, "rec base call: rows=%d dup=%d field_bytes=%d table_bytes=%d\n", len(rows), dup, fb, st.Size())' \
  'fmt.Fprintf(out, "rec base call: rows=%d dup=%d field_bytes=%d table_bytes=%d last=%x\n", len(rows), dup, fb, st.Size(), func() []byte { if len(rows) > 0 { return rows[len(rows)-1].number.b }; return nil }())'

# roamd mutants: each must fail its named case under EVERY shell.
smut() { # smut <label> <case prefix> <old line> <new line>
  local label="$1" want="$2" old="$3" new="$4" mf n sh f
  mf=$(mktemp -p "$W" smut.XXXX) || { echo "  INERT     $label"; fails=$((fails+1)); return; }
  n=$(awk -v o="$old" '$0 == o {n++} END {print n + 0}' "$FN")
  if [ "$n" != 1 ]; then echo "  INERT     $label -- the line is not there once"; fails=$((fails+1)); return; fi
  awk -v o="$old" -v nw="$new" '$0 == o {$0 = nw} {print}' "$FN" > "$mf"
  for sh in "${SHELLS[@]}"; do
    cases "$sh" "$mf" quiet; f=$?
    if [ "$f" = 99 ]; then echo "  BROKEN    $label [$sh] -- a case could not run"; fails=$((fails+1))
    elif [ "$f" -gt 0 ] && [[ "$FAILED" == *"|$want"* ]]; then echo "  convicted $label [$sh]"
    elif [ "$f" -gt 0 ]; then echo "  WRONG-TEST $label [$sh] -- $want did not fail ($FAILED)"; fails=$((fails+1))
    else echo "  SURVIVED  $label [$sh]"; fails=$((fails+1)); fi
  done
}
smut "B8 roamd runs with the flag off" "R1 off" \
  '  case "${NOWHERE_CONVERGE:-}" in measure|1) ;; *) return 0 ;; esac' \
  '  case "${NOWHERE_CONVERGE:-}" in *) ;; esac'
smut "B9 roamd leaves the stage" "R2 on" \
  '  rm -rf "$_st"   # the stage never outlives the call' \
  '  :'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
