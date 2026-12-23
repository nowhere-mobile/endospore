#!/usr/bin/env bash
# test-tel-wire-java.sh [--mutate] -- NWP-20261022-11: the chooser half of the v2 SEAL-TEL wire, EXECUTED. Runs
# core/chooser/tests/tel-wire: TelArrival's telRequest, arrival ids, parse, untilAnswered, untilCap, sealDeadlineMs and
# confirmsArrival and sleepUntil (with the seal-deadline constants), lifted by name from the real source and compiled under plain
# javac, against core/agent/testdata/tel-wire-v2.txt -- the fixture the daemon's
# Go test (core/agent/tel_wire_contract_test.go) reads too, so the two sides are checked against each other and not
# only against pins of their own text (core/chooser/test-tel-seal.sh pins TelArrival byte for byte and executes nothing).
# A retry is shown to resend the identical request, which is what lets the daemon seal a repeated arrival once.
#
# It needs a JDK, and it FAILS when there is none: a Java suite that skips without one would read green on a runner that
# never ran it. javac/java come from PATH, then the build VM's prebuilt JDK 21. --mutate re-runs it against deliberately
# broken copies of the LIFTED class (never the source), each of which must fail a case.
#
#   bash test-tel-wire-java.sh            # the cases
#   bash test-tel-wire-java.sh --mutate   # ... plus mutations that must each CONVICT the suite
set -uo pipefail
MUTATE=no; for a in "$@"; do [ "$a" = --mutate ] && MUTATE=yes; done
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
CH="$ROOT/core/chooser"
FIX="$ROOT/core/agent/testdata/tel-wire-v2.txt"
RUN="$CH/tests/tel-wire/run.sh"
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-tel-wire-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -version 2>&1 | sed 's/^/using /' # proves which compiler ran
export JAVAC JAVA

# the one root every run's sources and classes live under (run.sh gets a subdirectory of it per baseline and per mutant)
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
RUNN=0
runit(){ # runit [<sed script>] -- one run.sh in its own fresh directory under $W
  RUNN=$((RUNN+1))
  bash "$RUN" "$CH" "$FIX" "${1:-}" "$W/run$RUNN"
}

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

echo "== the cases =="
runit; rc=$?
if [ "$rc" = 0 ]; then ok "every case passes"; else no "the suite did not pass (run.sh exit $rc: 1 a case, 2 cannot run, 3 no compile)"; fi

# --- mutations ------------------------------------------------------------------------------------------
if [ "$MUTATE" = yes ] && [ "$rc" = 0 ]; then
  echo
  echo "== mutations (each MUST be convicted by a case) =="
  mutate(){ # mutate <label> <sed script applied to the lifted TelArrival>
    runit "$2" >/dev/null 2>&1; local r=$?
    case "$r" in
      1) ok "convicted: $1" ;;
      0) no "NOT CONVICTED: $1 -- suite passes on broken code" ;;
      4) no "MUTATION INERT: $1" ;;
      *) no "MUTATION BROKEN (run.sh exit $r, not a case): $1" ;;
    esac
  }
  mutate "telRequest swaps when and mono" \
    's/b64(from) + "\\n" + when + "\\n"/b64(from) + "\\n" + mono + "\\n"/; s/^\( *\)+ mono + "\\n" + b64(body)/\1+ when + "\\n" + b64(body)/'
  mutate "telRequest sends <from> without base64" 's/+ b64(from) +/+ from +/'
  mutate "parse keeps the label base64-encoded" \
    's/r.label = new String(Base64.decode(f\[2\], Base64.NO_WRAP), StandardCharsets.UTF_8);/r.label = f[2];/'
  mutate "parse reads the live uid from f[i]" 's/Integer.parseInt(f\[i + 1\].trim())/Integer.parseInt(f[i].trim())/'
  mutate "mmsId ignores the transaction id" 's/txn != null \&\& !txn.isEmpty() ? "t" + txn : //'
  mutate "untilAnswered returns on ERR" 's/if (!"ERR".equals(last.kind)) return last;/return last;/'
  mutate "J1 parse never sets partial" 's/if ("PARTIAL".equals(f\[i\])) r.partial = true;//'
  mutate "J2 parse sets partial from STRIPPED" 's/"PARTIAL".equals(f\[i\])/"STRIPPED".equals(f[i])/'
  mutate "W2 parse drops OWNER's vis" 's/if (f.length > 1) r.vis = f\[1\];/if (f.length > 1 \&\& !"OWNER".equals(f[0])) r.vis = f[1];/'
  mutate "W3 parse drops NONE's vis" 's/if (f.length > 1) r.vis = f\[1\];/if (f.length > 1 \&\& !"NONE".equals(f[0])) r.vis = f[1];/'
  # NWP-20270102-09: a text's cap, and which late answer withdraws its loss notice
  mutate "T1 confirmsArrival confirms a partial" 's/if ("OK".equals(r.kind)) return !r.partial;/if ("OK".equals(r.kind)) return true;/'
  mutate "T2 confirmsArrival confirms ERR" 's/if (r == null) return false;/if (r == null) return false; if ("ERR".equals(r.kind)) return true;/'
  mutate "T3 confirmsArrival confirms UNRESOLVED and FULL" \
    's/return "OWNER".equals(r.kind) || "NONE".equals(r.kind) || "REMOVED".equals(r.kind);/return !"ERR".equals(r.kind);/'
  mutate "T4 the text cap is 60 s" 's/static final long SMS_NOTICE_CAP_MS = 10 \* 60_000L;/static final long SMS_NOTICE_CAP_MS = 60_000L;/'
  mutate "T5 sealDeadlineMs ignores the kind" 's/return "sms".equals(kind) ? SMS_NOTICE_CAP_MS : SEAL_DEADLINE_MS;/return SEAL_DEADLINE_MS;/'
  # RF-001: a text's final failure is held to its cap, and its last interval is tried (TelArrival.untilCap)
  mutate "T6 untilCap returns FULL and UNRESOLVED at once" \
    's/if (r != null \&\& !"ERR".equals(r.kind) \&\& !"UNRESOLVED".equals(r.kind) \&\& !"FULL".equals(r.kind)) return r;/if (r != null \&\& !"ERR".equals(r.kind)) return r;/'
  mutate "T7 untilCap makes no attempt at the cap" 's/final Reply at = untilAnswered(req, timeoutMs, stamp(), iccid);/final Reply at = null;/'
  mutate "T8 untilCap does not wait for the cap" 's/if (!sleepUntil(cap)) return r;//'
  mutate "T9 untilCap sends FULL and UNRESOLVED again" 's|if (r != null \&\& !"ERR".equals(r.kind)) return r; // UNRESOLVED or FULL: final, held to the cap||'
  # RF-002: the waits count elapsed time, so a suspended phone does not stretch a text's cap (TelArrival.sleepUntil)
  mutate "T10 sleepUntil is one awake-time sleep" 's/SystemClock.sleep(Math.min(left, WAIT_STEP_MS));/SystemClock.sleep(left);/'
  mutate "T11 the wait step is the whole cap" 's/static final long WAIT_STEP_MS = 5_000L;/static final long WAIT_STEP_MS = 600_000L;/'
  mutate "T12 sleepUntil sleeps a step for a passed deadline" 's/for (long left; (left = deadline - stamp()) > 0; ) {/try { SystemClock.sleep(WAIT_STEP_MS); } catch (InterruptedException ie) { return false; } for (long left; (left = deadline - stamp()) > 0; ) {/'
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
