#!/usr/bin/env bash
# test-had-account-refusal.sh [<nowhere_roamd.sh>] [--mutate] -- the SEAL side of #743: acct_seal's account guard.
#
# WHY THIS IS COMMITTED. test-had-account-marker.sh pins when .had_account is WRITTEN. This pins what
# acct_seal does with it: a confirmed ZERO account rows on a marked profile returns 4 and removes the stage
# (the head is kept) -- UNLESS the drop was deliberate (NWP-20261104-06, dn-1025 #2): every account that arrived
# (the arrival record, nowhere-acct-arrival) carries a mark in the chooser's marks file, written BEFORE the
# account was removed. Then the drop seals, the log says so, and a sealed drop clears its mark and brings the
# arrival record down to what the head now holds. A positive count seals; an UNREADABLE count fails open; no
# marker, or no tool, never refuses. A wrong acceptance destroys a profile's accounts for good (every vanished
# account must be marked, never just one), a wrong refusal costs one repeated sign-out. The guard reads the marker
# with -e (NWP-20261123-19), so a directory left at .had_account keeps it armed, as a regular file does.
# It also pins the copy acct_seal takes before that guard: a file cut short refuses (S cases), and a -wal that held rows
# and goes away or is emptied during the copy costs one second copy, then a refusal (W cases, NWP-20270108-34).
#
# NWP-20270108-13: after a SHORT COPY at sign-in (acct_reload's flag, nowhere-acct-short; test-had-account-marker.sh pins
# when it is written) a positive count is no proof: a different account would replace every stored one. While the flag
# stands, each recorded account must be staged again or carry a mark, at every staged count, with or without
# .had_account. Cases F1-F9 pin that check, each case word, and that only a sealed push removes the flag.
#
#   bash test-had-account-refusal.sh            # the truth table, under every shell present
#   bash test-had-account-refusal.sh --mutate   # ... plus mutations that must each CONVICT the suite
#
# Pure shell -- no device, no db. acct_seal, acct_mark_file and acct_mark_hashes run WHOLE (lifted by name, as
# test-roamd-cause-vocab.sh does) with /data/ pointed at a temp root; nowhere_db_fix, `timeout` and $AGENT are
# stubs, `print` (a ksh builtin) and `qn` are shimmed. Exit 2 when an extraction fails or no shell ran; --mutate
# counts a mutant as convicted only when the suite exits 1 on it, so a mutant that breaks an anchor never passes.
set -uo pipefail

MUTATE=no; SUT=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SUT="$a" ;; esac; done
SUT="${SUT:-$(dirname "$0")/nowhere_roamd.sh}"
[ -f "$SUT" ] || { echo "no such script: $SUT" >&2; exit 2; }
[ ! -e /system/bin/nowhere_db_fix ] || { echo "refusing to run: /system/bin/nowhere_db_fix exists on this host" >&2; exit 2; }
[ ! -e /data/nowhere ] || { echo "refusing to run: /data/nowhere exists on this host" >&2; exit 2; }
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# --- extraction: the three functions, whole, by name ----------------------------------------------------
FUNCS=""
for fn in acct_seal acct_mark_file acct_mark_hashes; do
  body=$(awk -v h="$fn() {" '$0 == h {f=1} f{print} f&&/^\}$/{exit}' "$SUT")
  case "$body" in "$fn() {"*'}') FUNCS="$FUNCS$body
" ;; *) echo "EXTRACTION FAILED: $fn -- not found by name in $SUT" >&2; exit 2 ;; esac
done
FUNCS=$(printf '%s\n' "$FUNCS" | sed 's#/system/bin/nowhere_db_fix#$T/bin/nowhere_db_fix#g; s#/data/#$T/data/#g')
[ -z "$(printf '%s\n' "$FUNCS" | grep -v '^[[:space:]]*#' | grep -E '(^|[^T])/data/')" ] || { echo "EXTRACTION FAILED: a /data/ path escaped the rewrite" >&2; exit 2; }
case "$FUNCS" in
  *'accounts-count'*'return 4'*) ;;
  *) echo "EXTRACTION FAILED -- anchors moved in $SUT" >&2; exit 2 ;;
esac
QN=$(awk '$0 == "qn() {" {f=1} f{print} f&&/^\}$/{exit}' "$SUT")
case "$QN" in 'qn() {'*'}') ;; *) echo "EXTRACTION FAILED: qn -- anchors moved" >&2; exit 2 ;; esac
PRINT_SHIM='command -v print >/dev/null 2>&1 || print() { _pn=1; while [ $# -gt 0 ]; do case "$1" in -rn|-nr) _pn=0; shift ;; -r) shift ;; --) shift; break ;; *) break ;; esac; done; if [ "$_pn" = 1 ]; then command printf "%s\n" "$*"; else command printf "%s" "$*"; fi; }'
# Every grep, sed, cut, cat, tr, stat and printf the run executes is recorded with its argv, through _av: an exec'd argv is
# readable by `ps` (DIA-20260812-02), so the cases below assert that no mark hash reaches one. printf is on the list
# because it is /system/bin/printf on Android; bash and dash run it as a builtin, so only a wrapper sees it. print and
# echo are not recorded: mksh runs both as builtins and never execs them. _av and the print shim above write with
# `command printf`, so neither is recorded itself.
ARGV_SHIM='_av(){ command printf "%s\n" "$*" >> "$T/argv"; }; grep(){ _av "$@"; command grep "$@"; }; sed(){ _av "$@"; command sed "$@"; }; cut(){ _av "$@"; command cut "$@"; }; cat(){ _av "$@"; _chooser "$1" before; command cat "$@"; _ccr=$?; _chooser "$1" after; return "$_ccr"; }; tr(){ _av "$@"; command tr "$@"; }; stat(){ _av "$@"; case "$3" in */nowhere-acct-marks) [ ! -e "$T/nostat" ] || return 1 ;; esac; command stat "$@"; }; printf(){ _av "$@"; command printf "$@"; }'
# The chooser at work while acct_seal reads the marks file (NWP-20270108-13). $T/chooser says what it does:
#   opens     a sign-out writes its journal entry and its mark just BEFORE the read
#   sweeps    GoogleSignOut.sweep withdraws the mark and then clears the journal just AFTER the read
#   fails     both: a sign-out opens before the read, its removal fails, and GoogleSignOut.unmark puts the earlier marks
#             back and clears the journal after the read. The journal is empty at both checks.
#   journals  a sign-out writes its journal entry just after the read, and its mark not yet
#   settles   the removal lands just after the read: the journal is cleared, the marks file is not touched
# _put replaces a file through a temp and a rename, as ProfileActivity.acctMarksStore does. No $T/chooser, nothing.
CHOOSER_SHIM='_put(){ command cat > "$1.tmp" && mv -f "$1.tmp" "$1"; }
_chooser(){
  [ -e "$T/chooser" ] || return 0
  case "$1" in */nowhere-acct-marks) ;; *) return 0 ;; esac
  case "$(command cat "$T/chooser"):$2" in
    opens:before|fails:before) command cat "$1" > "$T/marks.was"; _put "$1.pending" < "$T/mark"; command cat "$T/marks.was" "$T/mark" | _put "$1" ;;
    sweeps:after) rm -f "$1"; rm -f "$1.pending" ;;
    fails:after) _put "$1" < "$T/marks.was"; rm -f "$1.pending" ;;
    journals:after) _put "$1.pending" < "$T/mark" ;;
    settles:after) rm -f "$1.pending" ;;
    *) return 0 ;;
  esac
  : > "$T/chooser.ran"
}'
# A short copy (NWP-20261118-03): cp runs for real, then cuts the staged CE file that $T/cut names to 4 bytes and
# exits 1, as a cp that hit ENOSPC part-way does. No $T/cut, no cut. The temp is inside $T, so inside $W. `command cat`
# keeps the cut out of the argv record ARGV_SHIM keeps.
# Each call is numbered and leaves a line in $T/cps. A case may leave a snippet in $T/cp.before.<n> or $T/cp.after.<n>:
# it runs just before or just after the real cp of call n (NWP-20270108-34). acct_seal copies CE, then DE, so calls 1 and
# 2 are the first try and calls 3 and 4 the second.
CP_SHIM='_cpc=0; cp(){ _cpc=$((_cpc+1)); echo "$_cpc" >> "$T/cps"; [ ! -f "$T/cp.before.$_cpc" ] || . "$T/cp.before.$_cpc"; command cp "$@"; _cprc=$?; [ ! -f "$T/cp.after.$_cpc" ] || . "$T/cp.after.$_cpc"; if [ -s "$T/cut" ]; then _cpn=$(command cat "$T/cut"); case "$_cpn" in accounts_de*) _cpf="$T/data/nowhere/acct-stage/de/$_cpn" ;; *) _cpf="$T/data/nowhere/acct-stage/ce/$_cpn" ;; esac; if [ -f "$_cpf" ]; then head -c 4 "$_cpf" > "$T/cut.tmp" && command cat "$T/cut.tmp" > "$_cpf"; _cprc=1; fi; fi; return "$_cprc"; }'

SHELLS=""
for s in bash sh dash mksh; do command -v "$s" >/dev/null 2>&1 && SHELLS="$SHELLS $s"; done
[ -n "${SUITE_SHELLS:-}" ] && SHELLS="$SUITE_SHELLS"
[ -n "$SHELLS" ] || { echo "no shell to run under" >&2; exit 2; }

# The mark hash, computed here and not by roamd. Planted names are reserved-domain, not real.
h(){ printf '%s' "nowhere-acct-mark-v1:$1" | sha256sum | cut -d' ' -f1; }
X=planted-x@example.invalid; Y=planted-y@example.invalid
HX=$(h "$X"); HY=$(h "$Y")
NL='
'

# setup <dir> : a fixture root. Files the case may set afterwards: count, google (stage db), arr, marks.
# mk <shell> <armed yes|no|dir> <tool: yes|no> <count> <google-output> <agent rc> <arrival|-> <marks|-> [<flag: yes>]
# The arrival and marks arguments are the files' exact text ("-" = no file).
CASE=0
mk(){
  T=$(mktemp -d -p "$W") || exit 2
  mkdir -p "$T/data/system_ce/7" "$T/data/system_de/7" "$T/data/nowhere" "$T/state" "$T/bin" "$T/user/7/com.nowhere.chooser/files"
  printf 'CE' > "$T/data/system_ce/7/accounts_ce.db"; printf 'DE' > "$T/data/system_de/7/accounts_de.db"
  [ "$2" = yes ] && : > "$T/state/.had_account"
  [ "$2" = dir ] && mkdir -p "$T/state/.had_account"
  if [ "$3" = yes ]; then
    printf '%s\n' "$4" > "$T/count"; printf '%s' "$5" > "$T/google"
    cat > "$T/bin/nowhere_db_fix" <<STUB
#!/usr/bin/env bash
case "\$1" in
  accounts-count) cat "$T/count" ;;
  accounts-google) cat "$T/google"; exit 0 ;;
  *) exit 2 ;;
esac
STUB
    chmod +x "$T/bin/nowhere_db_fix"
  fi
  printf '%s' "$6" > "$T/arc"
  [ "$7" = - ] || printf '%s' "$7" > "$T/data/system_ce/7/nowhere-acct-arrival"
  [ "$8" = - ] || printf '%s' "$8" > "$T/user/7/com.nowhere.chooser/files/nowhere-acct-marks"
  [ "${9:-no}" = no ] || : > "$T/data/system_ce/7/nowhere-acct-short"
}
FLAG_REL=data/system_ce/7/nowhere-acct-short
# What the push is handed, one "<file>=<content>" line per staged file, recorded before acct_seal removes the stage.
STAGED_SHIM='staged(){ for _sf in ce/accounts_ce.db ce/accounts_ce.db-wal de/accounts_de.db de/accounts_de.db-wal; do [ ! -e "$T/data/nowhere/acct-stage/$_sf" ] || echo "$_sf=$(command cat "$T/data/nowhere/acct-stage/$_sf")"; done; }'
MARKS_REL=user/7/com.nowhere.chooser/files/nowhere-acct-marks
ARR_REL=data/system_ce/7/nowhere-acct-arrival

# seal <shell> : run acct_seal in the fixture $T -> prints rc; the case reads files after.
seal(){
  {
    printf '%s\n%s\n%s\n%s\n' "$PRINT_SHIM" "$CHOOSER_SHIM" "$ARGV_SHIM" "$QN"
    printf 'T=%s; STATE=$T/state; LOG=$T/log; ACCT_MARK_ROOT=$T/user; name=probe; pass=x\n' "$T"
    printf '%s\n' "$STAGED_SHIM"
    printf 'pw(){ echo x; }; timeout(){ shift 3; "$@"; }\n'
    printf 'agent_stub(){ echo "$*" >> "$T/calls"; staged > "$T/pushed"; return "$(cat "$T/arc")"; }; AGENT=agent_stub\n'
    printf '%s\n' "$CP_SHIM"
    printf '%s\n' "$FUNCS"
    printf 'acct_seal 7; echo "$?" > "$T/res"\n'
  } > "$T/run.sh"
  : > "$T/calls"; : > "$T/cps"; rm -f "$T/pushed"
  "$1" "$T/run.sh" >/dev/null 2>&1
  cat "$T/res" 2>/dev/null
}
cps(){ grep -c . "$T/cps"; }
calls(){ grep -c . "$T/calls"; }
logs(){ tr '\n' ' ' < "$T/log" 2>/dev/null; }
lacks(){ case "$(logs)" in *"$1"*) return 1 ;; *) return 0 ;; esac; }
has(){ case "$(logs)" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
noargv(){ [ ! -e "$T/argv" ] || ! grep -qF -e "$HX" -e "$HY" "$T/argv"; }
# verdict <label> <shell> <problem...>
verdict(){ local l="$1" sh="$2"; shift 2; if [ $# -gt 0 ] && [ -n "$*" ]; then no "[$sh] $l -- $*"; else ok "[$sh] $l"; fi; }

# honour <label> <arrival> <marks> <google-after> : count 0, armed -> reaches the push
honour(){
  local label="$1" sh rc bad
  for sh in $SHELLS; do
    mk "$sh" yes yes 0 "$4" 0 "$2" "$3"; rc=$(seal "$sh"); bad=""
    [ "$rc" = 0 ] || bad="rc $rc want 0"
    [ "$(calls)" = 1 ] || bad="$bad; push calls $(calls) want 1"
    has "was signed out on purpose" || bad="$bad; log lacks the honour line"
    has "dn-1025 #2" || bad="$bad; log lacks dn-1025 #2"
    noargv || bad="$bad; a mark hash reached an exec'd argv"
    verdict "$label" "$sh" "$bad"
  done
}
# refuse <label> <case> <arrival> <marks> [<journal text>]
refuse(){
  local label="$1" sh rc bad
  for sh in $SHELLS; do
    mk "$sh" yes yes 0 "0" 0 "$3" "$4"
    [ -z "${5:-}" ] || printf '%s' "$5" > "$T/$MARKS_REL.pending"
    rc=$(seal "$sh"); bad=""
    [ "$rc" = 4 ] || bad="rc $rc want 4"
    [ "$(calls)" = 0 ] || bad="$bad; the push was reached"
    [ ! -d "$T/data/nowhere/acct-stage" ] || bad="$bad; stage left behind"
    has "ZERO account rows" || bad="$bad; log lacks ZERO account rows"
    has "#743" || bad="$bad; log lacks #743"
    has "case: $2" || bad="$bad; log lacks case: $2"
    noargv || bad="$bad; a mark hash reached an exec'd argv"
    verdict "$label" "$sh" "$bad"
  done
}
# plain <label> <armed> <tool> <count> <want-rc> <log-substring>
plain(){
  local label="$1" sh rc bad
  for sh in $SHELLS; do
    mk "$sh" "$2" "$3" "$4" "1
$X
" 0 "2
$HX
$HY
" "$HX
"; rc=$(seal "$sh"); bad=""
    [ "$rc" = "$5" ] || bad="rc $rc want $5"
    [ "$(calls)" = 1 ] || bad="$bad; push calls $(calls) want 1"
    [ -z "$6" ] || has "$6" || bad="$bad; log lacks '$6'"
    verdict "$label" "$sh" "$bad"
  done
}

echo "== a deliberate sign-out seals: every arriving account is marked =="
honour "T=1 marked"        "1
$HX
" "$HX
" "0
"
honour "T=2 both marked"   "2
$HX
$HY
" "$HX
$HY
" "0
"
echo "== any doubt refuses (rc 4, stage removed, the case named) =="
refuse "no marks file"                     "no mark"  "1
$HX
" -
refuse "empty marks file"                  "no mark"  "1
$HX
" ""
refuse "1 of 2 marked"                     "unmarked" "2
$HX
$HY
" "$HX
"
refuse "T=2 with one hash line"            "unmarked" "2
$HX
" "$HX
"
refuse "a ? line"                          "unmarked" "1
?
" "?
$HX
"
refuse "an open journal entry (a rollback that could not land)" "pending" "1
$HX
" "$HX
" "$HX
"
refuse "no arrival file"                   "no record" - "$HX
"
echo "== an emptied journal (nothing unsettled) does not block a marked drop =="
for sh in $SHELLS; do
  mk "$sh" yes yes 0 "0" 0 "1
$HX
" "$HX
"; : > "$T/$MARKS_REL.pending"; rc=$(seal "$sh"); bad=""
  [ "$rc" = 0 ] || bad="rc $rc want 0"
  [ "$(calls)" = 1 ] || bad="$bad; push calls $(calls) want 1"
  verdict "an empty journal seals a marked drop" "$sh" "$bad"
done
echo "== unchanged: positive count, unreadable count, no marker, no tool =="
plain "armed + count 1 seals"       yes yes 1  0 "row(s) staged"
plain "armed + count 7 seals"       yes yes 7  0 "row(s) staged"
plain "armed + count -1 fails open" yes yes -1 0 "row count unavailable"
plain "armed + junk fails open"     yes yes junk 0 "row count unavailable"
plain "armed + empty fails open"    yes yes "" 0 "row count unavailable"
plain "unarmed + count 0 seals"     no  yes 0  0 ""
plain "armed + tool absent seals"   yes no  0  0 ""

echo "== a CE copy cut short refuses; a whole copy seals (NWP-20261118-03) =="
# short <shell> <count> <cut: accounts_ce.db|accounts_ce.db-wal|-> <wal: yes|no> : an armed fixture whose CE db is
# 16 bytes (longer than the 4-byte cut), with a 16-byte -wal when asked.
short(){
  mk "$1" yes yes "$2" "" 0 - -
  printf '0123456789abcdef' > "$T/data/system_ce/7/accounts_ce.db"
  [ "$4" = yes ] && printf 'WAL-0123456789ab' > "$T/data/system_ce/7/accounts_ce.db-wal"
  case "$3" in accounts_de*) printf 'DE-0123456789abc' > "$T/data/system_de/7/accounts_de.db"; printf 'DW-0123456789abc' > "$T/data/system_de/7/accounts_de.db-wal" ;; esac
  [ "$3" = - ] || printf '%s' "$3" > "$T/cut"
}
# cut_refuses <label> <count> <file> : the staged <file> is cut short -> rc 4, stage removed, no push, the file named
cut_refuses(){
  local label="$1" sh rc bad
  for sh in $SHELLS; do
    short "$sh" "$2" "$3" yes; rc=$(seal "$sh"); bad=""
    [ "$rc" = 4 ] || bad="rc $rc want 4"
    [ "$(calls)" = 0 ] || bad="$bad; the push was reached"
    [ ! -d "$T/data/nowhere/acct-stage" ] || bad="$bad; stage left behind"
    has "$3 copied short (4B of 16B)" || bad="$bad; log lacks '$3 copied short (4B of 16B)'"
    lacks "row count unavailable" || bad="$bad; the fail-open arm ran on a short copy"
    verdict "$label" "$sh" "$bad"
  done
}
# whole_seals <label> <wal yes|no> : nothing cut -> seals as the positive case does
whole_seals(){
  local label="$1" sh rc bad
  for sh in $SHELLS; do
    short "$sh" 1 - "$2"; rc=$(seal "$sh"); bad=""
    [ "$rc" = 0 ] || bad="rc $rc want 0"
    [ "$(calls)" = 1 ] || bad="$bad; push calls $(calls) want 1"
    has "row(s) staged" || bad="$bad; log lacks 'row(s) staged'"
    lacks "copied short" || bad="$bad; a whole copy was called short"
    verdict "$label" "$sh" "$bad"
  done
}
# empty_refuses <label> <how: empty|absent> : the existing empty/absent refusal keeps its own line
empty_refuses(){
  local label="$1" sh rc bad
  for sh in $SHELLS; do
    mk "$sh" yes yes 1 "" 0 - -
    if [ "$2" = empty ]; then : > "$T/data/system_ce/7/accounts_ce.db"; else rm -f "$T/data/system_ce/7/accounts_ce.db"; fi
    rc=$(seal "$sh"); bad=""
    [ "$rc" = 4 ] || bad="rc $rc want 4"
    [ "$(calls)" = 0 ] || bad="$bad; the push was reached"
    [ ! -d "$T/data/nowhere/acct-stage" ] || bad="$bad; stage left behind"
    has "accounts_ce.db missing/empty in the stage" || bad="$bad; log lacks the empty-db refusal line"
    lacks "copied short" || bad="$bad; the short-copy guard took the empty case"
    verdict "$label" "$sh" "$bad"
  done
}
for sh in $SHELLS; do   # NWP-20261224-35: a CE db is never stored without its DE half
  mk "$sh" yes yes 1 "" 0 - -; rm -f "$T"/data/system_de/7/accounts_de.db*; rc=$(seal "$sh"); bad=""
  [ "$rc" = 4 ] || bad="rc $rc want 4"
  [ "$(calls)" = 0 ] || bad="$bad; the push was reached"
  [ ! -d "$T/data/nowhere/acct-stage" ] || bad="$bad; stage left behind"
  has "accounts_de.db missing/empty in the stage" || bad="$bad; log lacks the missing-DE line"
  verdict "S0 no DE db to store: refused, not sealed" "$sh" "$bad"
done
cut_refuses  "S1d a DE db cut short refuses too (NWP-20261224-35)" 1 accounts_de.db
cut_refuses  "S1e a DE -wal cut short refuses too (NWP-20261224-35)" 1 accounts_de.db-wal
cut_refuses  "S1 the staged db is cut short, count unreadable: refused, not sealed" "" accounts_ce.db
cut_refuses  "S2 the db is whole, the staged -wal is cut short: refused" 1 accounts_ce.db-wal
whole_seals  "S3 a whole db and a whole -wal seal" yes
whole_seals  "S4 no -wal at the source seals" no
empty_refuses "E1 an empty CE db keeps the empty-db refusal" empty
empty_refuses "E2 an absent CE db keeps the empty-db refusal" absent

echo "== a -wal that goes away or is emptied during the copy: one second copy, then a refusal (NWP-20270108-34) =="
CEWAL=data/system_ce/7/accounts_ce.db-wal; DEWAL=data/system_de/7/accounts_de.db-wal
# wal <shell> <ce -wal text|-> <de -wal text|-> : an armed fixture with count 1; "-" = no such file, "" = an empty one.
wal(){
  mk "$1" yes yes 1 "" 0 - -
  [ "$2" = - ] || printf '%s' "$2" > "$T/$CEWAL"
  [ "$3" = - ] || printf '%s' "$3" > "$T/$DEWAL"
}
# at <before|after> <cp call> <snippet> : what happens to the source around that call. fold <ce|de> <rm|empty> prints the
# snippet for what SQLite does: the rows go into the database (same size, so no size check sees it), then the -wal is
# removed or emptied. In W1, W2 and W6a the -wal goes before the copy and the database is folded just after it: the first
# copy holds the old database and no rows.
at(){ printf '%s\n' "$3" >> "$T/cp.$1.$2"; }
fold(){
  local d="$T/data/system_$1/7/accounts_$1.db"
  printf 'printf %%s F2 > "%s"; ' "$d"
  if [ "$2" = rm ]; then printf 'rm -f "%s-wal"' "$d"; else printf ': > "%s-wal"' "$d"; fi
}
# w_seals <label> <shell> <cp calls> <pushed files> : rc 0, one push of exactly these files, no refusal
w_seals(){
  local rc bad=""
  rc=$(seal "$2")
  [ "$rc" = 0 ] || bad="rc $rc want 0"
  [ "$(calls)" = 1 ] || bad="$bad; push calls $(calls) want 1"
  [ "$(cps)" = "$3" ] || bad="$bad; cp calls $(cps) want $3"
  [ "$(cat "$T/pushed" 2>/dev/null)" = "$4" ] || bad="$bad; pushed $(tr '\n' ' ' 2>/dev/null < "$T/pushed")"
  lacks "REFUSED" || bad="$bad; a REFUSED line"
  verdict "$1" "$2" "$bad"
}
# w_refuses <label> <shell> <file> : rc 4 after two tries, no push (the stored copy stays), no stage, one line, the file named
w_refuses(){
  local rc bad=""
  rc=$(seal "$2")
  [ "$rc" = 4 ] || bad="rc $rc want 4"
  [ "$(calls)" = 0 ] || bad="$bad; the push was reached"
  [ "$(cps)" = 4 ] || bad="$bad; cp calls $(cps) want 4"
  [ ! -d "$T/data/nowhere/acct-stage" ] || bad="$bad; stage left behind"
  has "#sys accounts REFUSED -- $3 went away or was emptied during the copy, twice; keeping the previous head" || bad="$bad; log lacks the refusal that names $3"
  [ "$(grep -c REFUSED "$T/log")" = 1 ] || bad="$bad; not exactly one REFUSED line"
  verdict "$1" "$2" "$bad"
}
for sh in $SHELLS; do
  wal "$sh" CEROWS -; at before 1 "rm -f '$T/$CEWAL'"; at after 1 "$(fold ce rm)"
  w_seals "W1 the CE -wal goes before the first copy: a second copy seals" "$sh" 4 "ce/accounts_ce.db=F2${NL}de/accounts_de.db=DE"
  wal "$sh" - DEROWS; at before 2 "rm -f '$T/$DEWAL'"; at after 2 "$(fold de rm)"
  w_seals "W2 the DE -wal goes before the first copy: a second copy seals" "$sh" 4 "ce/accounts_ce.db=CE${NL}de/accounts_de.db=F2"
  wal "$sh" CEROWS -; at after 1 "$(fold ce rm)"
  w_seals "W3 the CE -wal goes after it was copied: a second copy, without the first one's -wal" "$sh" 4 "ce/accounts_ce.db=F2${NL}de/accounts_de.db=DE"

  # the -wal stands again before the second look (after call 2), and goes again
  wal "$sh" CEROWS -; at before 1 "rm -f '$T/$CEWAL'"; at after 2 "echo CEROWS2 > '$T/$CEWAL'"; at before 3 "rm -f '$T/$CEWAL'"
  w_refuses "W4 CE the -wal goes in both tries: refused" "$sh" accounts_ce.db-wal
  wal "$sh" - DEROWS; at before 2 "rm -f '$T/$DEWAL'"; at after 2 "echo DEROWS2 > '$T/$DEWAL'"; at before 4 "rm -f '$T/$DEWAL'"
  w_refuses "W4 DE the -wal goes in both tries: refused" "$sh" accounts_de.db-wal
  wal "$sh" CEROWS DEROWS; at before 1 "$(fold ce rm)"; at before 4 "$(fold de empty)"
  w_refuses "W4 CE then DE, one in each try: refused, the second one named" "$sh" accounts_de.db-wal

  wal "$sh" - -
  w_seals "W5 no -wal at the source: one copy" "$sh" 2 "ce/accounts_ce.db=CE${NL}de/accounts_de.db=DE"
  wal "$sh" CEROWS -; at before 1 ": > '$T/$CEWAL'"; at after 1 "$(fold ce empty)"
  w_seals "W6a the CE -wal is emptied before the copy: a second copy seals" "$sh" 4 "ce/accounts_ce.db=F2${NL}ce/accounts_ce.db-wal=${NL}de/accounts_de.db=DE"
  wal "$sh" CEROWS -; at after 1 "$(fold ce empty)"
  w_seals "W6b the CE -wal is emptied after the copy: a second copy seals" "$sh" 4 "ce/accounts_ce.db=F2${NL}ce/accounts_ce.db-wal=${NL}de/accounts_de.db=DE"
  wal "$sh" "" -
  w_seals "W6c the CE -wal was empty from the start: one copy" "$sh" 2 "ce/accounts_ce.db=CE${NL}ce/accounts_ce.db-wal=${NL}de/accounts_de.db=DE"

  wal "$sh" CEROWS DEROWS; at before 1 "rm -rf '$T/data/system_ce/7' '$T/data/system_de/7'"; rc=$(seal "$sh"); bad=""
  [ "$rc" = 4 ] || bad="rc $rc want 4"
  [ "$(calls)" = 0 ] || bad="$bad; the push was reached"
  [ "$(cps)" -le 4 ] || bad="$bad; cp calls $(cps) want at most 4"
  [ ! -d "$T/data/nowhere/acct-stage" ] || bad="$bad; stage left behind"
  has "accounts_ce.db missing/empty in the stage" || bad="$bad; log lacks the empty-db refusal line"
  lacks "during the copy, twice" || bad="$bad; the -wal refusal took the case"
  verdict "W7 the whole user folder goes during the copy: the empty-db refusal, no loop" "$sh" "$bad"
done

echo "== a directory at .had_account keeps the guard armed (NWP-20261123-19) =="
for sh in $SHELLS; do
  mk "$sh" dir yes 0 "0
" 0 - -
  rc=$(seal "$sh"); bad=""
  [ "$rc" = 4 ] || bad="rc $rc want 4"
  [ "$(calls)" = 0 ] || bad="$bad; the push was reached"
  [ ! -d "$T/data/nowhere/acct-stage" ] || bad="$bad; stage left behind"
  has "case: no record" || bad="$bad; log lacks case: no record"
  has "#743" || bad="$bad; log lacks #743"
  verdict "a directory marker refuses a row-empty capture" "$sh" "$bad"

  mk "$sh" dir yes 1 "1
$Y
" 0 "2
$HX
$HY
" "$HX
$HY
"
  rc=$(seal "$sh"); bad=""
  [ "$rc" = 0 ] || bad="rc $rc want 0"
  [ "$(cat "$T/$ARR_REL" 2>/dev/null)" = "1${NL}$HY" ] || bad="$bad; arrival file is not the staged set"
  [ -d "$T/state/.had_account" ] || bad="$bad; the directory marker is gone"
  verdict "a directory marker: a sealed count 1 brings the arrival record to the head" "$sh" "$bad"
done

echo "== after a sealed push (rc 0) =="
for sh in $SHELLS; do
  # a mark whose account left is removed, one still staged is kept; same inode; arrival == staged set
  mk "$sh" yes yes 1 "1
$Y
" 0 "2
$HX
$HY
" "$HX
$HY
"
  i1=$(ls -i "$T/$MARKS_REL" | cut -d' ' -f1); rc=$(seal "$sh"); i2=$(ls -i "$T/$MARKS_REL" 2>/dev/null | cut -d' ' -f1); bad=""
  [ "$rc" = 0 ] || bad="rc $rc"
  [ "$(cat "$T/$MARKS_REL" 2>/dev/null)" = "$HY" ] || bad="$bad; marks file is not exactly the still-staged hash"
  [ "$i1" = "$i2" ] || bad="$bad; marks file inode changed ($i1 -> $i2)"
  [ "$(cat "$T/$ARR_REL" 2>/dev/null)" = "1${NL}$HY" ] || bad="$bad; arrival file is not the staged set"
  [ -f "$T/state/.had_account" ] || bad="$bad; .had_account removed on a non-empty head"
  noargv || bad="$bad; a mark hash reached an exec'd argv"
  verdict "mark of the departed account cleared, the staged one kept, in place; arrival = staged" "$sh" "$bad"

  # a honoured zero-count drop removes marks, arrival and .had_account
  mk "$sh" yes yes 0 "0
" 0 "1
$HX
" "$HX
"
  rc=$(seal "$sh"); bad=""
  [ "$rc" = 0 ] || bad="rc $rc"
  [ ! -e "$T/$MARKS_REL" ] || bad="$bad; marks file left"
  [ ! -e "$T/$ARR_REL" ] || bad="$bad; arrival file left"
  [ ! -e "$T/state/.had_account" ] || bad="$bad; .had_account left"
  verdict "a zero-count drop removes the marks, the arrival record and .had_account" "$sh" "$bad"

  # an unarmed profile: nothing created
  mk "$sh" no yes 1 "1
$Y
" 0 - "$HX
"
  rc=$(seal "$sh"); bad=""
  [ "$rc" = 0 ] || bad="rc $rc"
  [ ! -e "$T/state/.had_account" ] || bad="$bad; .had_account was created"
  [ ! -e "$T/$ARR_REL" ] || bad="$bad; an arrival file was created"
  [ ! -e "$T/$MARKS_REL" ] || bad="$bad; an unrelated mark survived"
  verdict "an unarmed profile never gets .had_account or an arrival record" "$sh" "$bad"

  # a failed push changes nothing
  mk "$sh" yes yes 0 "0
" 1 "1
$HX
" "$HX
"
  cp "$T/$MARKS_REL" "$T/m.before"; cp "$T/$ARR_REL" "$T/a.before"; rc=$(seal "$sh"); bad=""
  [ "$rc" = 1 ] || bad="rc $rc want 1"
  cmp -s "$T/m.before" "$T/$MARKS_REL" || bad="$bad; marks file changed after rc != 0"
  cmp -s "$T/a.before" "$T/$ARR_REL" || bad="$bad; arrival file changed after rc != 0"
  [ -f "$T/state/.had_account" ] || bad="$bad; .had_account removed after rc != 0"
  verdict "rc != 0 leaves the marks, the arrival record and .had_account alone" "$sh" "$bad"

  # two sign-outs in sequence
  mk "$sh" yes yes 1 "1
$Y
" 0 "2
$HX
$HY
" "$HX
"
  rc=$(seal "$sh"); bad=""
  [ "$rc" = 0 ] || bad="seal 1 rc $rc"
  printf '%s\n' "$HY" >> "$T/$MARKS_REL"
  printf '%s' "0
" > "$T/google"; printf '0\n' > "$T/count"
  : > "$T/calls"; rc=$(seal "$sh")
  [ "$rc" = 0 ] || bad="$bad; seal 2 rc $rc"
  [ "$(calls)" = 1 ] || bad="$bad; seal 2 did not reach the push"
  has "was signed out on purpose" || bad="$bad; seal 2 not honoured"
  verdict "two sign-outs in sequence: X, then Y, both seal" "$sh" "$bad"

  # no planted name, no hash in the log
  bad=""
  mk "$sh" yes yes 0 "0
" 0 "1
$HX
" "$HX
"; seal "$sh" >/dev/null
  has "planted" && bad="a planted name is in the log"
  has "$HX" && bad="$bad; a hash is in the log"
  mk "$sh" yes yes 0 "0
" 0 "2
$HX
$HY
" "$HX
"; seal "$sh" >/dev/null
  has "planted" && bad="$bad; a planted name is in the refusal log"
  has "$HX" && bad="$bad; a hash is in the refusal log"
  verdict "the log names neither an account nor a hash" "$sh" "$bad"
done

echo "== after a short copy (the flag): every stored account is staged again or marked, or the save refuses (NWP-20270108-13) =="
Z=planted-z@example.invalid; HZ=$(h "$Z")
# leakless : no planted name or hash in the log, no hash in a recorded argv -> prints the problem, or nothing
leakless(){
  local v
  for v in planted "$HX" "$HY" "$HZ"; do has "$v" && printf '; the log holds a planted name or hash'; done
  noargv && ! grep -qF -e "$HZ" "$T/argv" 2>/dev/null || printf "; a mark hash reached an exec'd argv"
}
# f_refuse <label> <case word> <armed> <tool> <count> <google> <arrival> <marks> [<journal>] : the flag stands -> refused
f_refuse(){
  local label="$1" sh rc bad n
  for sh in $SHELLS; do
    mk "$sh" "$3" "$4" "$5" "$6" 0 "$7" "$8" yes
    [ -z "${9:-}" ] || printf '%s' "$9" > "$T/$MARKS_REL.pending"
    rc=$(seal "$sh"); bad=""
    [ "$rc" = 4 ] || bad="rc $rc want 4"
    [ "$(calls)" = 0 ] || bad="$bad; the push was reached"
    [ ! -d "$T/data/nowhere/acct-stage" ] || bad="$bad; stage left behind"
    [ -e "$T/$FLAG_REL" ] || bad="$bad; the flag is gone after a refusal"
    n=$(grep '#sys accounts REFUSED' "$T/log" 2>/dev/null | grep 'short copy' | grep -c "case: $2 ")
    [ "$n" = 1 ] || bad="$bad; short-copy refusal lines with case: $2: $n, want 1"
    bad="$bad$(leakless)"
    verdict "$label" "$sh" "$bad"
  done
}
# f_seal <label> <count> <google> <arrival> <marks> <arrival after|-> : the flag stands -> sealed, and the flag is gone
f_seal(){
  local label="$1" sh rc bad want
  for sh in $SHELLS; do
    mk "$sh" yes yes "$2" "$3" 0 "$4" "$5" yes; rc=$(seal "$sh"); bad=""
    [ "$rc" = 0 ] || bad="rc $rc want 0"
    [ "$(calls)" = 1 ] || bad="$bad; push calls $(calls) want 1"
    lacks REFUSED || bad="$bad; a refusal was logged"
    [ ! -e "$T/$FLAG_REL" ] || bad="$bad; the flag is still there after a sealed push"
    if [ "$6" = - ]; then [ ! -e "$T/$ARR_REL" ] || bad="$bad; arrival file left"
    else [ "$(cat "$T/$ARR_REL" 2>/dev/null)" = "$6" ] || bad="$bad; arrival file is not the staged set"; fi
    bad="$bad$(leakless)"
    verdict "$label" "$sh" "$bad"
  done
}
R1="1$NL$HX$NL"; R2="2$NL$HX$NL$HY$NL"
f_refuse "F1 another account than the stored one"                  missing     yes yes 1 "1$NL$Y$NL" "$R1" -
f_seal   "F2 the same accounts again"                              2 "2$NL$X$NL$Y$NL" "$R2" - "2$NL$HX$NL$HY"
f_seal   "F2 the same accounts and one more"                       3 "3$NL$X$NL$Y$NL$Z$NL" "$R2" - "3$NL$HX$NL$HY$NL$HZ"
f_seal   "F3 one staged again, the other marked"                   1 "1$NL$X$NL" "$R2" "$HY$NL" "1$NL$HX"
f_refuse "F3 one staged again, the other marked, an open journal"  pending     yes yes 1 "1$NL$X$NL" "$R2" "$HY$NL" "$HY$NL"
# f_race <label> <chooser mode> <journal before|-> <marks before> : another account than the stored X is staged, and the
# chooser changes the marks file or its journal around acct_seal's read. The sign-out of X was not settled when the
# check began, so the save refuses.
f_race(){
  local label="$1" sh rc bad
  for sh in $SHELLS; do
    mk "$sh" yes yes 1 "1$NL$Y$NL" 0 "$R1" "$4" yes
    [ "$3" = - ] || printf '%s' "$3" > "$T/$MARKS_REL.pending"
    printf '%s\n' "$HX" > "$T/mark"; printf '%s' "$2" > "$T/chooser"
    rc=$(seal "$sh"); bad=""
    [ -e "$T/chooser.ran" ] || bad="the marks file was never read, so this case tested nothing"
    [ "$rc" = 4 ] || bad="$bad; rc $rc want 4"
    [ "$(calls)" = 0 ] || bad="$bad; the push was reached"
    [ ! -d "$T/data/nowhere/acct-stage" ] || bad="$bad; stage left behind"
    [ -e "$T/$FLAG_REL" ] || bad="$bad; the flag is gone after a refusal"
    has "case: pending" || bad="$bad; log lacks case: pending"
    bad="$bad$(leakless)"
    verdict "$label" "$sh" "$bad"
  done
}
f_race   "F3 a sweep withdraws the mark after it was read"         sweeps "$HX$NL" "$HX$NL"
f_race   "F3 a sign-out opens after the first journal check"       opens - "$HY$NL"
f_race   "F3 a sign-out opens and fails around the read"           fails - "$HZ$NL"
f_race   "F3 a journal entry lands right after the read"           journals - "$HX$NL"
f_race   "F3 the journal is cleared right after the read"          settles "$HX$NL" "$HX$NL"
# RF-001's own shape: X and Z stored, Z's sign-out settled, X's opens and fails around the read. And a marks file that
# stat cannot identify proves nothing, so a mark in it is not used.
for sh in $SHELLS; do
  mk "$sh" yes yes 1 "1$NL$Y$NL" 0 "2$NL$HX$NL$HZ$NL" "$HZ$NL" yes
  printf '%s\n' "$HX" > "$T/mark"; printf fails > "$T/chooser"
  rc=$(seal "$sh"); bad=""
  [ -e "$T/chooser.ran" ] || bad="the marks file was never read, so this case tested nothing"
  [ "$rc" = 4 ] && [ "$(calls)" = 0 ] || bad="$bad; rc $rc, push calls $(calls), want 4 and 0"
  [ ! -d "$T/data/nowhere/acct-stage" ] || bad="$bad; stage left behind"
  [ -e "$T/$FLAG_REL" ] || bad="$bad; the flag is gone after a refusal"
  has "case: pending" || bad="$bad; log lacks case: pending"
  [ "$(cat "$T/$MARKS_REL")" = "$HZ" ] && [ ! -e "$T/$MARKS_REL.pending" ] || bad="$bad; the fixture did not roll back"
  verdict "F3 a failed sign-out beside a settled one" "$sh" "$bad$(leakless)"
  mk "$sh" yes yes 1 "1$NL$Y$NL" 0 "$R1" "$HX$NL" yes; : > "$T/nostat"
  rc=$(seal "$sh"); bad=""
  [ "$rc" = 4 ] && [ "$(calls)" = 0 ] || bad="rc $rc, push calls $(calls), want 4 and 0"
  has "case: missing" || bad="$bad; log lacks case: missing"
  verdict "F3 a marks file that stat cannot identify" "$sh" "$bad$(leakless)"
done
f_refuse "F3 one staged again, the other without a mark"           missing     yes yes 1 "1$NL$X$NL" "$R2" -
f_refuse "F3 both absent, one mark"                                missing     yes yes 1 "1$NL$Z$NL" "$R2" "$HY$NL"
f_refuse "F4 no record"                                            "no record" yes yes 1 "1$NL$X$NL" - -
f_refuse "F4 staged count -1"                                      unread      yes yes -1 "-1$NL" "$R1" "$HX$NL"
f_refuse "F4 staged count junk"                                    unread      yes yes junk "junk$NL" "$R1" "$HX$NL"
f_refuse "F4 staged count empty"                                   unread      yes yes "" "" "$R1" "$HX$NL"
f_refuse "F4 no tool"                                              unread      yes no  1 "" "$R1" "$HX$NL"
f_refuse "F5 a stored account of another type (2 rows, 1 hash)"    unmatched   yes yes 1 "1$NL$X$NL" "2$NL$HX$NL" "$HX$NL"
f_refuse "F5 a ? line"                                             unmatched   yes yes 2 "2$NL$X$NL?$NL" "2$NL$HX$NL?$NL" "$HX$NL?$NL"
f_refuse "F5 an empty record"                                      unmatched   yes yes 1 "1$NL$X$NL" "" "$HX$NL"
f_seal   "F7 count 0, every stored account marked"                 0 "0$NL" "$R1" "$HX$NL" -
f_refuse "F9 count 0 with no .had_account and no mark"             missing     no  yes 0 "0$NL" "$R1" -
for sh in $SHELLS; do
  mk "$sh" yes yes 1 "1$NL$X$NL" 1 "$R1" - yes; rc=$(seal "$sh"); bad=""
  [ "$rc" = 1 ] || bad="rc $rc want 1"
  [ "$(calls)" = 1 ] || bad="$bad; push calls $(calls) want 1"
  [ -e "$T/$FLAG_REL" ] || bad="$bad; the flag is gone after a failed push"
  verdict "F6 a failed push keeps the flag" "$sh" "$bad"

  mk "$sh" yes yes 1 "1$NL$Y$NL" 0 "$R1" -; rc=$(seal "$sh"); bad=""
  [ "$rc" = 0 ] || bad="rc $rc want 0"
  [ "$(calls)" = 1 ] || bad="$bad; push calls $(calls) want 1"
  lacks "short copy" || bad="$bad; the short-copy check spoke without its flag"
  [ "$(cat "$T/$ARR_REL" 2>/dev/null)" = "1$NL$HY" ] || bad="$bad; arrival file is not the staged set"
  verdict "F8 no flag: another account seals as before" "$sh" "$bad"
done

if [ "$MUTATE" = yes ]; then
  echo
  echo "== mutations (each MUST be convicted, under EACH shell) =="
  M=$(mktemp -d -p "$W") || exit 2
  # mutate <desc> <sed expr> [<case>...] : each <case> named must itself FAIL, in that shell's own line
  mutate(){
    local desc="$1" expr="$2" s rc out c miss; shift 2
    if ! sed "$expr" "$SUT" > "$M/m.sh" 2>"$M/err"; then no "MUTATION BROKEN (sed): $desc"; return; fi
    if cmp -s "$SUT" "$M/m.sh"; then no "MUTATION INERT: $desc"; return; fi
    for s in $SHELLS; do
      out=$(SUITE_SHELLS="$s" bash "$0" "$M/m.sh" 2>&1); rc=$?
      miss=""
      for c in "$@"; do case "$out" in *"  FAIL  [$s] $c "*) ;; *) miss="$miss $c" ;; esac; done
      if [ "$rc" = 1 ] && [ -n "$miss" ]; then no "NOT CONVICTED [$s] by the case(s) named --$miss: $desc"; continue; fi
      case $rc in
        1) ok "convicted [$s]: $desc" ;;
        0) no "NOT CONVICTED [$s]: $desc -- suite passes on broken code" ;;
        *) no "NOT CONVICTED [$s] (rc $rc, extraction?): $desc" ;;
      esac
    done
  }
  mutate "the 0) arm is deleted (a rowless capture falls to the byte check and seals)" \
         '/^      0)$/,/^        ;;$/{/^      0)$/s/0)/9999999)/}'
  mutate "the unreadable arm refuses too (every unrelated schema change blocks all seals)" \
         "/^      ''|-1|\*\[!0-9\]\*)\$/,/^        ;;\$/{s/^        ;;\$/        return 4\n        ;;/}"
  mutate "the marker test is inverted (refuses account-less profiles, seals marked ones)" \
         '/^acct_seal() {$/,/^}$/s#^  if \[ -e "$STATE/.had_account" \] \&\& \[ -x /system/bin/nowhere_db_fix \]; then#  if [ ! -e "$STATE/.had_account" ] \&\& [ -x /system/bin/nowhere_db_fix ]; then#'
  mutate "the guard reads the marker with -f again (a directory at .had_account disarms it) (NWP-20261123-19)" \
         '/^acct_seal() {$/,/^}$/s#^  if \[ -e "$STATE/.had_account" \] \&\& \[ -x /system/bin/nowhere_db_fix \]; then#  if [ -f "$STATE/.had_account" ] \&\& [ -x /system/bin/nowhere_db_fix ]; then#'
  mutate "the arrival-record reader reads the marker with -f again (NWP-20261123-19)" \
         '/^acct_seal() {$/,/^}$/s/^    if \[ -e "\$STATE\/.had_account" \]; then$/    if [ -f "$STATE\/.had_account" ]; then/'
  mutate "the refusal leaves the stage behind" \
         '/case: \$_case/{n;d}'
  mutate "the refusal returns 0 (the caller seals as if it passed)" \
         '/case: \$_case/,/return 4/{s/return 4/return 0; return 4/}'
  mutate "honour when ANY arriving hash is marked" \
         '/case "\$_mks" in/s/\*) ;; \*) _case="unmarked" ;; esac ;;$/*) break ;; *) ;; esac ;;/'
  mutate "the guard hands the mark hash to grep (an argv ps can read)" \
         's/\*) case "\$_mks" in \*"\$_nl\$_h\$_nl"\*) ;; \*) _case="unmarked" ;; esac ;;$/*) grep -qxF -- "$_h" "$_mf" 2>\/dev\/null || _case="unmarked" ;;/'
  mutate "the guard hands the mark hash to printf (an argv ps can read on Android)" \
         's/\*) case "\$_mks" in \*"\$_nl\$_h\$_nl"\*) ;; \*) _case="unmarked" ;; esac ;;$/*) printf %s "$_h" | grep -qxF -f - "$_mf" 2>\/dev\/null || _case="unmarked" ;;/'
  mutate "the prune hands the mark hash to grep (an argv ps can read)" \
         's/if case "\$_sh" in \*"\$_nl\$_h\$_nl"\*) true ;; \*) false ;; esac; then$/if print -r -- "$_sh" | grep -qxF -- "$_h"; then/'
  mutate "the prune hands the staged hashes to printf (an argv ps can read on Android)" \
         's/^      _sh="\$_nl\$(print -r -- "\$_stg" | sed 1d)\$_nl"$/      _sh="$_nl$(printf "%s\\n" "$_stg" | sed 1d)$_nl"/'
  mutate "the T == hash-count check is dropped" \
         '/\[ "\$_hn" = "\$_t" \] || _case="unmarked"/d'
  mutate "the marks are cleared on rc != 0" \
         's/^  if \[ "\$r" = 0 \] \&\& \[ -n "\$_stg" \]; then$/  if [ -n "$_stg" ]; then/'
  mutate "the marks file is replaced by mv, not rewritten in place" \
         's#print -r -- "\$_keep" > "\$_mf" 2>>"\$LOG"#print -r -- "$_keep" > "$_mf.new" \&\& mv "$_mf.new" "$_mf"#'
  mutate "the arrival refresh is skipped" \
         's/elif ( umask 077; print -r -- "\$_stg" > "\$_arr" ) 2>>"\$LOG"; then/elif true; then/'
  mutate "an unarmed profile gets .had_account" \
         '/^acct_seal() {$/,/^}$/s/^    if \[ -e "\$STATE\/.had_account" \]; then$/    if : > "$STATE\/.had_account"; then/'
  mutate "the open journal is not consulted" \
         '/^          elif \[ -s "\$_mf.pending" \]; then$/s/-s/-e "\/nonexistent" -a -s/'
  mutate "a ? line is accepted" \
         "s/^                ''|'?') _case=\"unmarked\" ;;/                '') _case=\"unmarked\" ;;/"
  mutate "the short-copy check is deleted (a cut CE db seals) (NWP-20261118-03)" \
         '/^  for _wf in accounts_ce.db accounts_ce.db-wal accounts_de.db accounts_de.db-wal; do$/,/^  done$/d'
  mutate "the -wal leg is removed (a cut -wal seals) (NWP-20261118-03)" \
         's/^  for _wf in accounts_ce.db accounts_ce.db-wal accounts_de.db accounts_de.db-wal; do$/  for _wf in accounts_ce.db accounts_de.db accounts_de.db-wal; do/'
  mutate "a CE db seals without its DE half (NWP-20261224-35)" \
         's/^  if \[ ! -s "\$stage\/de\/accounts_de\.db" \]; then$/  if false; then/'
  mutate "the DE files are not checked (a cut DE db seals) (NWP-20261224-35)" \
         's/^  for _wf in accounts_ce.db accounts_ce.db-wal accounts_de.db accounts_de.db-wal; do$/  for _wf in accounts_ce.db accounts_ce.db-wal; do/'
  mutate "the size comparison is inverted (a whole copy refuses) (NWP-20261118-03)" \
         's/\[ "\$_wgot" != "\$_wsrc" \]/[ "$_wgot" = "$_wsrc" ]/'

  # NWP-20270108-13: the short-copy check. Each mutant must fail the case NAMED, under each shell's own line.
  # mutate_case <desc> <sed expr> <case label prefix>
  mutate_case(){
    local desc="$1" expr="$2" s out rc
    if ! sed "$expr" "$SUT" > "$M/m.sh" 2>"$M/err"; then no "MUTATION BROKEN (sed): $desc"; return; fi
    if cmp -s "$SUT" "$M/m.sh"; then no "MUTATION INERT: $desc"; return; fi
    for s in $SHELLS; do
      out=$(SUITE_SHELLS="$s" bash "$0" "$M/m.sh" 2>&1); rc=$?
      case "$rc:$out" in
        1:*"  FAIL  [$s] $3"*) ok "convicted by $3 [$s]: $desc" ;;
        *) no "NOT CONVICTED by $3 [$s] (rc $rc): $desc" ;;
      esac
    done
  }
  mutate_case "the short-copy check is removed" \
         's/^  if \[ -e "\$_shf" \]; then$/  if false; then/' "F1"
  mutate_case "the short-copy check is skipped at a count of 0" \
         's/^  if \[ -e "\$_shf" \]; then$/  if [ -e "$_shf" ] \&\& [ "$_stg" != 0 ]; then/' "F9"
  mutate_case "one marked account is enough" \
         's/^          case "\$_mks" in \*"\$_nl\$_h\$_nl"\*) ;; /          case "$_mks" in *"$_nl$_h$_nl"*) _sc=""; break ;; /' "F3 both absent"
  mutate_case "an unread staged set falls open" \
         's/^      _sc="unread"$/      :/' "F4 no tool"
  mutate_case "the short-copy check does not compare the count with the hash lines" \
         '/^      \[ "\$_hn" = "\$_t" \] || _sc="unmatched"$/d' "F5 a stored account of another type"
  mutate_case "the short-copy check does not read the journal" \
         '/^        \[ ! -s "\$_mf\.pending" \] || _pn=yes/d' "F3 one staged again, the other marked, an open journal"
  mutate_case "the journal is not checked before the marks are read" \
         '/^        \[ ! -s "\$_mf\.pending" \] || _pn=yes   # before/d' "F3 the journal is cleared right after the read"
  mutate_case "the journal is not checked again after the marks are read" \
         '/^        \[ ! -s "\$_mf\.pending" \] || _pn=yes   # after/d' "F3 a journal entry lands right after the read"
  for c in "F3 a sign-out opens and fails around the read" "F3 a failed sign-out beside a settled one"; do
    mutate_case "a marks file replaced around the read is trusted" \
           '/_pn=yes   # the marks file, last$/d' "$c"
  done
  mutate_case "a marks file that stat cannot identify is trusted" \
         '/^        \[ -n "\$_ms" \] || _mks="\$_nl"$/d' "F3 a marks file that stat cannot identify"
  mutate_case "the flag stays after a sealed push" \
         '/^  \[ "\$r" != 0 \] || rm -f "\$_shf" /d' "F2 the same accounts again"
  mutate_case "the flag is removed on rc 1" \
         's/^  \[ "\$r" != 0 \] || rm -f "\$_shf" /  rm -f "$_shf" /' "F6"
  GREP_MUT='s/^        case "\$_sh" in \*"\$_nl\$_h\$_nl"\*) continue ;; esac$/        print -r -- "$_sh" | grep -qxF -- "$_h" \&\& continue/'
  for c in "F1" "F2 the same accounts again" "F3 one staged again, the other marked"; do
    mutate_case "the short-copy check hands a mark hash to grep (an argv ps can read)" "$GREP_MUT" "$c"
  done
  # NWP-20270108-34: the look, the check behind the copy, and the one second try.
  mutate "the CE -wal is not looked for before the copy" \
         '/^    \[ -s "\/data\/system_ce\/\$uid\/accounts_ce\.db-wal" \] && _wce=1$/d' W1
  mutate "the DE -wal is not looked for before the copy" \
         '/^    \[ -s "\/data\/system_de\/\$uid\/accounts_de\.db-wal" \] && _wde=1$/d' W2
  mutate "the look is taken after the copy" \
         '/^    \[ -s "\/data\/system_[cd]e\/\$uid\/accounts_[cd]e\.db-wal" \] && _w[cd]e=1$/{H;d};/^    cp -a "\/data\/system_de\/\$uid\/accounts_de\.db" /{G}' W1
  mutate "only the stage is checked, not the source" \
         's/ || \[ ! -s "\/data\/system_[cd]e\/\$uid\/accounts_[cd]e\.db-wal" \]; }; then/; }; then/' W3
  mutate "no second try: the first loss refuses" \
         's/^    if \[ "\$_wtry" = 2 \]; then$/    if true; then/' W1
  mutate "a second loss is accepted" \
         's/^    \[ -n "\$_wlost" \] || break$/    [ -n "$_wlost" ] \&\& [ "$_wtry" = 1 ] || break/' "W4 CE" "W4 DE"
  mutate "the stage is not emptied before the second copy" \
         's/^    rm -rf "\$stage"; mkdir -p /    [ "$_wtry" = 2 ] || rm -rf "$stage"; mkdir -p /' W3
  mutate "an emptied source -wal does not count as lost" \
         's/ || \[ ! -s \("\/data\/system_[cd]e\/\$uid\/accounts_[cd]e\.db-wal"\) \]; }; then/ || [ ! -e \1 ]; }; then/' W6a W6b
  mutate "a -wal that was empty at the look is noted all the same" \
         's/^    \[ -s \("\/data\/system_[cd]e\/\$uid\/accounts_[cd]e\.db-wal" \] && _w[cd]e=1\)$/    [ -e \1/' W6c
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
