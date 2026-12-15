# roamd-harness-lib -- the shared harness of the bash suites that run roamd's own shell code on the host
# (NWP-20261220-09). It is SOURCED by a suite, never run, and it is not a suite: no CI step runs it, and the
# build installs nothing from it. The suites that source it name it, and the daemon script, themselves.
#
# WHY IT EXISTS. Each roamd suite re-implemented the same pieces: the shell list, extraction of a function by name,
# the scrub assignment, the print shim, and a mutant runner that judged one mutant after another. This file holds one
# copy of each, so a fix lands once and every suite on it gets it.
#
# ⚠ THIS FILE NAMES NO FILE. The mutation gate reads every file in this directory whose name holds "lib" and takes
# each file name it finds there as a trigger for EVERY suite in the directory. One file name here, in code or in a
# comment, would run hundreds of mutation passes on each change to that file.
#
# Every function is rh_-prefixed and every variable it uses is local. The runner reads five names the suite sets:
#   W          the suite's one temp root (each judge gets its own directory under it, and W is rebound to that
#              directory inside the judge)
#   RH_SRC     the script each mutation command reads
#   RH_JUDGE   a function: <kind> <label> <copy> -> its verdict lines on stdout; status 0 = the expected outcome
#              (a mutant convicted, a control that survived), anything else = not
#   RH_SAY     a function: <what> <kind> <label> -> the verdict line for a mutation that cannot be judged; <what> is
#              error-cmd (the mutation command failed), error-empty (the copy is empty) or inert (the copy is unchanged)
#   MUTJOBS    how many judges run at once (default 1, a positive integer)
# RH_TIME=1 makes rh_time print its stamps on stderr.
#
# Two shell lists: rh_shells for the plain cases (every shell found) and rh_mut_shells for the judges (mksh, the
# device's shell, alone when it is there; AGENTS.md "Mutate under the device shell", NWP-20261229-20).

# rh_shells -> the shells found among bash, sh, dash and mksh, in that order, on one line with a leading space. A
# shell whose resolved path is one already listed is left out, so a runner whose sh IS bash runs each case once.
# Each name left out gets one line on stderr. Status 1 when no shell is found.
rh_shells() {
  local cand p r seen=" " out=""
  for cand in bash sh dash mksh; do
    p=$(command -v "$cand" 2>/dev/null) || { echo "  skip  shell $cand not installed" >&2; continue; }
    r=$(readlink -f "$p" 2>/dev/null) || r=$p
    case "$seen" in *" $r "*) echo "  skip  shell $cand is $r, already listed" >&2; continue ;; esac
    seen="$seen$r "; out="$out $cand"
  done
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

# rh_mut_shells -> the shells a mutant is judged under, on one line with a leading space like rh_shells: " mksh"
# when rh_shells finds mksh, as AGENTS.md "Mutate under the device shell" asks (NWP-20261229-20). The plain cases
# still run under every shell rh_shells finds. With no mksh it prints rh_shells' whole list and one line on stderr:
# more work, never less coverage. Status 1 when rh_shells finds no shell.
rh_mut_shells() {
  local all
  all=$(rh_shells 2>/dev/null) || return 1   # the suite's own rh_shells call prints the skip lines
  case "$all " in
    *" mksh "*) printf '%s\n' " mksh" ;;
    *) echo "  note  mksh is not installed: mutants are judged under every shell found" >&2; printf '%s\n' "$all" ;;
  esac
}

# rh_fn <script> <name> -> the block from the line `<name>() {` to the first line `}` after it. A name with no such
# line, or a block with no closing line, prints its name on stderr and fails.
rh_fn() {
  local b
  b=$(awk -v n="$2() {" '$0==n{on=1} on{print} on&&$0=="}"{f=1; exit} END{exit !f}' "$1" 2>/dev/null) && [ -n "$b" ] \
    || { echo "rh_fn: no complete $2() block in $1" >&2; return 1; }
  printf '%s\n' "$b"
}

# rh_qn <script> -> roamd's quoting function qn, by name.
rh_qn() { rh_fn "$1" qn; }

# rh_scrub_sed <script> -> the first LOG_SCRUB_SED= assignment line, for the suite to eval; fails when there is none.
rh_scrub_sed() {
  local s
  s=$(grep -m1 '^LOG_SCRUB_SED=' "$1" 2>/dev/null) && [ -n "$s" ] || { echo "rh_scrub_sed: no LOG_SCRUB_SED= in $1" >&2; return 1; }
  printf '%s\n' "$s"
}

# rh_print_shim -> a print function for shells with no `print` builtin (bash and dash; mksh, the device's sh, has one).
rh_print_shim() {
  printf '%s\n' 'print() { local nl=1; while [ $# -gt 0 ]; do case "$1" in -rn|-nr) nl=0; shift ;; -r) shift ;; --) shift; break ;; *) break ;; esac; done; if [ "$nl" = 1 ]; then printf "%s\n" "$*"; else printf "%s" "$*"; fi; }'
}

# rh_time <phase> <source> <shell> <start> -- with RH_TIME=1, one stamp on stderr: the invocation (its pid), the
# source's base name, the shell, the phase and the ms since <start> (an EPOCHREALTIME value with the dot removed).
rh_time() {
  [ "${RH_TIME:-0}" = 1 ] || return 0
  local now=${EPOCHREALTIME/./}
  printf 'rh-time pid=%s src=%s sh=%s phase=%s ms=%s\n' "$BASHPID" "${2##*/}" "$3" "$1" "$(( (now - $4) / 1000 ))" >&2
}

# rh_mut <label> <command...> / rh_ctl <label> <command...> -- queue a mutant or a control. The copy is the output of
# `<command...> RH_SRC`, so a suite passes its own tool and expression (perl -0pe <expr>, sed <expr>) unchanged. A
# command that fails or prints nothing is an error, an unchanged copy is inert: each gets RH_SAY's line and counts
# as not passed, and no judge runs. Otherwise a judge runs in the background, at most MUTJOBS at once. Always 0.
rh_mut() { rh_queue mut "$@"; }
rh_ctl() { rh_queue ctl "$@"; }

rh_jobs_ok() {
  case "${MUTJOBS:-1}" in ''|*[!0-9]*|0) echo "MUTJOBS must be a positive integer, not '${MUTJOBS:-}'" >&2; exit 2 ;; esac
}

rh_queue() {
  local kind="$1" label="$2" n d q
  shift 2
  rh_jobs_ok
  mkdir -p "$W/rh-q" || exit 2
  n=0; for q in "$W"/rh-q/[0-9]*; do [ -d "$q" ] && n=$((n + 1)); done
  d="$W/rh-q/$(printf '%05d' "$n")"
  mkdir "$d" || exit 2
  printf '%s\n' "$label" > "$d/label"
  if ! "$@" "$RH_SRC" > "$d/m" 2>/dev/null; then rh_said "$d" error-cmd "$kind" "$label"; return 0; fi
  if [ ! -s "$d/m" ]; then rh_said "$d" error-empty "$kind" "$label"; return 0; fi
  if cmp -s "$RH_SRC" "$d/m"; then rh_said "$d" inert "$kind" "$label"; return 0; fi
  # wait -n returns the status of the judge it reaped; only 127 (no child left) ends the wait.
  while [ "$(rh_running)" -ge "${MUTJOBS:-1}" ]; do wait -n 2>/dev/null; [ "$?" = 127 ] && break; done
  (
    W="$d/w"
    mkdir "$W" || exit 2
    "$RH_JUDGE" "$kind" "$label" "$d/m" > "$d/out" 2>&1
    echo "$?" > "$d/st.tmp" && mv -f "$d/st.tmp" "$d/status"
  ) &
  echo "$!" > "$d/pid"
  rh_emit 0
  return 0
}

# rh_said <dir> <what> <kind> <label> -- a verdict with no judge: RH_SAY's line, counted as not passed.
rh_said() {
  "$RH_SAY" "$2" "$3" "$4" > "$1/out" 2>&1
  echo 1 > "$1/status"
}

# rh_running -> how many queued judges have not been reaped yet.
rh_running() {
  local q c=0
  for q in "$W"/rh-q/[0-9]*/pid; do
    [ -f "$q" ] || continue
    [ -f "${q%/pid}/status" ] && continue
    kill -0 "$(cat "$q")" 2>/dev/null && c=$((c + 1))
  done
  echo "$c"
}

# rh_emit <final> -- print, in the order they were queued, the verdicts not printed yet. With 0 it stops at the first
# judge still running; with 1 it waits for each. A judge that ended and left no status is BROKEN, never convicted.
rh_emit() {
  local q l p
  for q in "$W"/rh-q/[0-9]*; do
    [ -d "$q" ] || continue
    [ -e "$q/printed" ] && continue
    if [ ! -f "$q/status" ] && [ -f "$q/pid" ]; then
      p=$(cat "$q/pid")
      if kill -0 "$p" 2>/dev/null; then
        [ "$1" = 1 ] || return 0
        wait "$p" 2>/dev/null
      fi
    fi
    l=$(cat "$q/label")
    if [ ! -f "$q/status" ]; then echo "  BROKEN    $l -- the judge left no verdict"; echo 1 > "$q/printed"; continue; fi
    cat "$q/out"
    if [ "$(cat "$q/status")" = 0 ]; then echo 0 > "$q/printed"; else echo 1 > "$q/printed"; fi
  done
}

# rh_flush -- wait for every judge, print the rest of the verdicts in order, and empty the queue. Status: how many
# did not pass (at most 255), so 0 means every mutant convicted and every control survived.
rh_flush() {
  local q bad=0
  rh_emit 1
  wait
  for q in "$W"/rh-q/[0-9]*/printed; do
    [ -f "$q" ] || continue
    [ "$(cat "$q")" = 0 ] || bad=$((bad + 1))
  done
  rm -rf "$W/rh-q"
  [ "$bad" -le 255 ] || bad=255
  return "$bad"
}
