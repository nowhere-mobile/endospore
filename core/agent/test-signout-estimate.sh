#!/usr/bin/env bash
# test-signout-estimate.sh [--mutate] -- runs signout_estimate_test.go (NWP-20270107-06, backlog: "The sign-out shows no
# time left for almost all of its length: the estimate exists only while the last part of the save uploads"). The daemon
# times each whole periodic or manual save (signout-save), the bare vault keeps the newest per phone (SignOuts), the
# restore hands this phone's back (signout-est), and SEAL-STATUS ends with `EST <low> <high> <elapsed>` in a sign-out.
# Its own suite, not test-signin-home.sh: that one already builds the package once for each of its 32 mutants.
# --mutate breaks signout_estimate.go / main.go / reap_lists.go / converge_retry.go one part at a time, each in a COPY of the package; the
# tree is never touched. Each mutant must be CONVICTED by its named test's `--- FAIL`; one that fails to apply, or to
# compile, is a failure. The control (a comment edit) must survive. MUTJOBS=<n> judges n mutants at once (ci/mutjobs.sh).
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" || exit 2
export TMPDIR="$W" GOTMPDIR="$W/gotmp"
EST=signout_estimate.go
MAIN=main.go
REAP=reap_lists.go
RETRY=converge_retry.go

out=$(go test -count=1 -run 'TestSignoutEst' . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
VC=$(cd ../vendor-common && pwd) || exit 2
. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
# judge <label> <copy root> [<convicting test>]: one mutant's verdict, run as a job by mj_run. With no test it is the
# control, which runs the whole suite and must pass. Nearly all of a judge's time is one build of the package, so it is
# built without vet, optimisation and debug data; the plain run above is the normal build.
judge() {
  local label="$1" R="$2" want="${3:-}" re='TestSignoutEst' res rrc
  [ -z "$want" ] || re="^$want\$"
  res=$(cd "$R/agent" && go test -vet=off -gcflags='-N -l' -ldflags='-s -w' -count=1 -timeout 300s -run "$re" -v . 2>&1); rrc=$?
  rm -rf "$R"
  if [[ "$res" == *'[build failed]'* ]]; then
    echo "  BROKEN    $label -- did not compile: $(printf '%s\n' "$res" | head -n 5 | cut -c1-300)"; return 1
  fi
  if [ -z "$want" ]; then
    if [ "$rrc" -eq 0 ]; then echo "  survived  $label (control)"; return 0; fi
    echo "  CONTROL FAILED $label"; return 1
  fi
  if [ "$rrc" -ne 0 ] && [[ "$res" == *"--- FAIL: $want ("* ]]; then echo "  convicted $label by $want"; return 0; fi
  echo "  SURVIVED  $label -- no --- FAIL: $want"; return 1
}
# mut <label> <file> <python-regex> <replacement> [<convicting test>]: exactly one match, in the mutant's own copy
mut() {
  local label="$1" file="$2" pat="$3" rep="$4" want="${5:-}" R
  R=$(mktemp -d -p "$W") || { mj_now "  INERT     $label -- no temp dir" 1; return; }
  { cp -a . "$R/agent" && ln -s "$VC" "$R/vendor-common"; } || { mj_now "  INERT     $label -- the package copy failed" 1; rm -rf "$R"; return; }
  python3 - "$R/agent/$file" "$pat" "$rep" <<'PY' || { mj_now "  INERT     $label -- the mutation did not apply exactly once" 1; rm -rf "$R"; return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  mj_run "$label" judge "$label" "$R" "$want"
}
KINDS='intent != "periodic" && intent != "manual"\) \{'
mut "M1 a promote counts" $EST "$KINDS" 'intent != "periodic" && intent != "manual" && intent != "promote") {' TestSignoutEstOtherSavesLeaveIt
mut "M2 the sign-out's own save counts" $EST "$KINDS" 'intent != "periodic" && intent != "manual" && intent != "") {' TestSignoutEstOtherSavesLeaveIt
mut "M3 a PARTIAL save counts" $EST ' \|\| sealPartsOf\(out\) != ""' '' TestSignoutEstOtherSavesLeaveIt
mut "M4 a skipped apps push counts" $EST 'return !strings\.HasSuffix\(e, "\+push 0ms/0KiB"\)' 'return true' TestSignoutEstOtherSavesLeaveIt
mut "M5 an older split counts" $EST 'st\.ModTime\(\)\.Before\(tHold\)' 'st == nil' TestSignoutEstOtherSavesLeaveIt
mut "M6 the 1000 s bound gone" $EST ' \|\| hold > signoutSaveMaxHold' '' TestSignoutEstBound
mut "M7 the hash not compared" $EST 'm\[2\] != signoutProfileID\(profile\)' 'profile == ""' TestSignoutEstSealPush
mut "M8 the .roamsession check put back" $EST '(\tm := signoutRead\(loginStateDir\(\), signoutSaveFile)' '\tif n, _, _ := readRoamSession(loginStateDir()); n != profile {\n\t\treturn nil\n\t}\n\1' TestSignoutEstSealPush
mut "M9 a scoped push adds" $MAIN '\tsignoutsIdx := oldM\.SignOuts ' '\tsignoutsIdx, _ := signoutsToPublish(oldM.SignOuts, signoutSealSample(strings.SplitN(profile, "#", 2)[0])) ' TestSignoutEstSealPush
mut "M10 a scoped push drops its head's list" $MAIN '\tsignoutsIdx := oldM\.SignOuts ' '\tvar signoutsIdx []signoutSample ' TestSignoutEstSealPush
mut "M11 other phones dropped" $EST '\t\tall = append\(all, o\)\n' '' TestSignoutEstSealPush
mut "M12 the stage ignores NOWHERE_UNIT_SRC" $EST ' \|\| os\.Getenv\("NOWHERE_UNIT_SRC"\) != ""' '' TestSignoutEstStage
mut "M13 the restore verb does not stage" $MAIN '\t\t\tsignoutEstStage\(m\)[^\n]*\n' '' TestSignoutEstStageWiring
mut "M14 not removed at ROAM-IN's start" $MAIN '\n\tsignoutEstForget\(dest\)\n' '\n' TestSignoutEstRoamInRemoval
mut "M15 removed at ROAM-IN's return" $MAIN '\n\tsignoutEstForget\(dest\)\n' '\n\tsignoutEstForget(dest)\n\tdefer signoutEstForget(dest)\n' TestSignoutEstRoamInRemoval
mut "M16 the announce clears nothing" $MAIN 'signoutUID, signoutStart = uid, time\.Time\{\}' 'signoutUID = uid' TestSignoutEstLogout
mut "M17 the start taken at LOGOUT" $MAIN 'signoutUID, signoutStart = uid, time\.Time\{\}' 'signoutUID, signoutStart = uid, time.Now().Round(0)' TestSignoutEstLogout
mut "M18 the cutoff never starts the clock" $MAIN '\t\tsignoutEstBegin\(dest, uid, tHold\)[^\n]*\n' '' TestSignoutEstLogout
mut "M19 high = S * 5/4" $EST 'signoutHighNum = 25' 'signoutHighNum = 20' TestSignoutEstLogout
mut "M20 EST in a periodic run" $MAIN 'if runKind == "logoff" \{(\n\t\t\tif est := )' 'if runKind != "" {\1' TestSignoutEstOtherReplies
mut "M21 signout-est read before signout-save" $EST '(\tif m := signoutRead\(dest, signoutSaveFile.*?\n\t\}\n)(\tif m := signoutRead\(dest, signoutEstFile.*?\n\t\}\n)' '\2\1' TestSignoutEstSource
mut "M22 the uid not compared" $EST '(signoutSaveRe\); m != nil) && m\[1\] == uid' '\1' TestSignoutEstSource
mut "M23 a carried time's uid not compared" $EST '(signoutEstRe\); m != nil) && m\[1\] == uid' '\1' TestSignoutEstSource
mut "M24 not removed at the reap" $REAP 'return isSignoutEstFile\(name\)' 'return false' TestSignoutEstReapRemoval
mut "M25 an unknown size refused" $EST '(return !strings\.HasSuffix\(e, "\+push 0ms/0KiB"\))' '\1 && !strings.Contains(e, "?")' TestSignoutEstWholeSaveStores
mut "M26 login.log holds the time" $EST '_, from := signoutEstPick\(dest, uid\)\n(\tfmt\.Fprintf\(os\.Stderr, "\[logind\] logout user %s: time left from=%s)\\n", uid, from\)' 'ms, from := signoutEstPick(dest, uid)\n\1 ms=%d\\n", uid, from, ms)' TestSignoutEstSource
mut "M27 a converge retry keeps the first head's list" $RETRY '\trt\.m\.SignOuts = convergeRetakeSignouts\([^\n]*\n' '' TestSignoutEstRetryKeepsOtherPhones
mut "M28 a converge retry over a vault head loses this phone's save" $MAIN ' signout: signoutOwn, val: vh,' ' val: vh,' TestSignoutEstRetryKeepsOtherPhones
mut "M29 a scoped converge retry adds" $RETRY 'if scope != "" \{\n\t\treturn rm\.SignOuts\n\t\}\n' '' TestSignoutEstRetryKeepsOtherPhones
mut "M30 a converge retry over a legacy bare head loses this phone's save" $MAIN ' signout: signoutOwn, val: manifestHash,' ' val: manifestHash,' TestSignoutEstRetryKeepsOtherPhones
mut "C0 a comment edit" $EST '// signoutWrite publishes one of the two files:' '// signoutWrite publishes one of the files:'
mj_drain
fails=$((fails + MJ_FAILS))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
