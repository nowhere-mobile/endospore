#!/usr/bin/env bash
# test-relay-pair.sh [--mutate] -- runs relay_pair_test.go (NWP-20261214-02): call relay R2, the pairing half. The
# profile's relay keypair and per-SIM switch sealed in the vault, phone A's record in relay-pairs (trusted only when it
# reads back), the session verbs RELAY-PAIR, RELAY-OFF and RELAY-STATUS, and the record deleted with the binding.
# NWP-20261223-06: the profile's kept ring endpoint in the vault (RELAY-ENDPOINT, RELAY-ENDPOINT-GET) and an unchanged
# RELAY-PAIR that mints no device key and writes nothing (the TestRelayEndpoint and TestRelayPair_ tests).
# NWP-20261227-11: the profile's one ring address (RELAY-PUSH, first-wins with a compare-and-swap on a re-mint), the
# SIM's own phone never writing it (OK OWN; RELAY-PAIR pairs with the kept Ep and never writes it), and a per-phone
# "Don't ring here" (RELAY-HERE, RELAY-HERE-SET) (the TestRelayVault_ tests, V1..V9; M25, M26 re-aimed, M28..M34).
# --mutate re-runs it with one of relay_pair.go, bindings.go or main.go broken in turn: each mutant is a mutated copy of
# that one file, put in place by `go test -overlay`; the checked-out tree is never touched. Each mutant must be CONVICTED
# by a `--- FAIL` that names its assertion; one that fails to apply, or fails to compile, counts as a failure. The
# control mutant (a comment) must SURVIVE.
# NWP-20270104-12: MUTJOBS=<n> (default 1, the serial run) judges n mutants at once through ci/mutjobs.sh. Each judge
# has its own files under $W (its mutated copy, its overlay, its TMPDIR and GOTMPDIR in one `mktemp -d -p "$W"` dir)
# and nothing else, so the judges share nothing. Every mutant edits one file, so an overlay replaces the old shared
# package copy, which was restored before each mutant and so could not be judged in parallel.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" "$W/tmp"
export GOTMPDIR="$W/gotmp" TMPDIR="$W/tmp"
RUN=(go test -count=1 -run '^TestRelay(Pair|Endpoint|Vault)' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
# judge <label> <mutant dir> <the assertion text>: run the tests with the mutant's overlay, print its verdict;
# 0 for a conviction on the assertion text, or for a control whose go test exited 0. A go test that exits non-zero with
# no `--- FAIL` (a bad overlay, a killed run) is BROKEN. A job of mj_run. Its TMPDIR and GOTMPDIR are its own, in
# <mutant dir>, which it removes.
judge() {
  local res grc rc=1
  if mkdir -p "$2/tmp"; then
    res=$(TMPDIR="$2/tmp" GOTMPDIR="$2/tmp" "${RUN[@]}" -overlay "$2/ov.json" 2>&1); grc=$?
    if [[ "$res" == *'build failed'* || "$res" == *'[setup failed]'* ]]; then
      echo "  BROKEN    $1 -- did not compile"
    elif [ "$grc" -ne 0 ] && [[ "$res" != *'--- FAIL'* ]]; then
      echo "  BROKEN    $1 -- go test exited $grc with no --- FAIL"
    elif [ -z "$3" ]; then
      if [ "$grc" -eq 0 ]; then echo "  survived  $1 (control)"; rc=0
      else echo "  CONVICTED $1 -- the control must survive"; fi
    elif [[ "$res" == *'--- FAIL'* && "$res" == *"$3"* ]]; then echo "  convicted $1 -- $3"; rc=0
    elif [[ "$res" == *'--- FAIL'* ]]; then echo "  WRONG     $1 -- failed, but not on: $3"
    else echo "  SURVIVED  $1"; fi
  else
    echo "  BROKEN    $1 -- no temp dir"
  fi
  rm -rf "$2"
  return "$rc"
}
# mut <label> <file> <python-regex pattern> <replacement> <the assertion text that must convict it>
# Each mutant edits its own copy of <file> in a `mktemp -d -p "$W"` dir; `go test -overlay` puts that copy in place of
# <file>, so the tree is never edited. An empty assertion text marks the control: it must compile and pass.
mut() {
  local d
  d=$(mktemp -d -p "$W" mut.XXXX) || { mj_now "  BROKEN    $1 -- no temp dir" 1; return; }
  cp -f "$2" "$d/$2" || { mj_now "  BROKEN    $1 -- the copy failed" 1; rm -rf "$d"; return; }
  python3 - "$d/$2" "$3" "$4" <<'PY' || { mj_now "  INERT     $1 -- the mutation did not apply" 1; rm -rf "$d"; return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$2" "$d/$2" > "$d/ov.json" || { mj_now "  BROKEN    $1 -- no overlay" 1; rm -rf "$d"; return; }
  mj_run "$1" judge "$1" "$d" "$5"
}
mut "M1 the read-back compare skipped" relay_pair.go 'if serializeRelayPair\(p\) != line \{' 'if false {' \
  'P3 a non-canonical field: read as 1 trusted'
mut "M2 the device key-pair check skipped" relay_pair.go 'if !relayKeyPairMatches\(dpriv, dpub\) \{' 'if false {' \
  'P3 a mismatched dev pub: read as 1 trusted'
mut "M3 relayPairFor without the binding check" relay_pair.go 'if !relayBacked\(p, readBindingsState\(\)\.lines\) \{' 'if false {' \
  'P3: relayPairFor trusted a record no bindings line backs'
mut "M4 removeBindingOwner keeps the record" bindings.go '\n\trelayPairsOnUnbind\(iccid, profileRef\)[^\n]*' '' \
  'P2: Unbind all left the SIM'
mut "M5 removeBindingOwnerEverywhere keeps the record" bindings.go '\n\trelayPairsOnProfileGone\(profileRef\)[^\n]*' '' \
  "P2: a deleted profile's relay record survived"
mut "M6 renameBindingOwnerEverywhereLocked does not re-key" bindings.go '\n\trelayPairsOnRename\(oldRef, newRef\)[^\n]*' '' \
  'P2: a rename did not re-key'
mut "M7 RELAY-OFF keeps the sims entry" relay_pair.go 'rs\.Sims = append\(rs\.Sims\[:i\], rs\.Sims\[i\+1:\]\.\.\.\)' '_ = i' \
  "P4: RELAY-OFF kept the SIM's vault entry"
mut "M8 RELAY-OFF keeps the record" relay_pair.go 'if had \{\n(\t+)if derr := dropRelayPairs\("off"' 'if false {\n\1if derr := dropRelayPairs("off"' \
  "P4: RELAY-OFF kept this phone's record"
mut "M9 the owner check skipped" relay_pair.go '(func ownedBinding.*?)if o\.ProfileRef == ref \{' '\1if o.ProfileRef == ref || true {' \
  'P5: RELAY-PAIR of a SIM this profile does not own'
mut "M10 sessionCaller skipped" relay_pair.go 'if !sessionCaller\(conn, uid\) \{' 'if false {' \
  'from another user'
mut "M11 no removal on a refused publish" relay_pair.go 'if wrote \{' 'if wrote && false {' \
  'P5: a refused publish left the record'
mut "M12 carryForward without Relay" main.go '\n\tnv\.Relay = old\.Relay[^\n]*' '' \
  'P6: carryForward dropped Relay'
mut "M13 relay-pairs written 0644" relay_pair.go 'os\.O_TRUNC, 0o600\)' 'os.O_TRUNC, 0o644)' \
  'P1: relay-pairs mode 644'
mut "M14 the post-write read-back skipped" relay_pair.go 'if bad != 0 \|\| !relayPairsEqual\(got, ps\) \{' 'if (bad != 0 || !relayPairsEqual(got, ps)) && false {' \
  'P3: a rename that did not read back was accepted'
mut "M15 RELAY-OFF reads an unreadable relay-pairs as no record" relay_pair.go '(func hasRelayPair.*?)return false, err' '\1return false, nil' \
  'P4: RELAY-OFF over an unreadable relay-pairs, no vault entry'
mut "M16 the last removal skips the directory sync" relay_pair.go '(// Synced when the file is already gone too[^\n]*\n\t+)if err := relayPairsDirSync\(dir\)' '\1if err := error(nil)' \
  'P4: RELAY-OFF removed the last record and did not sync the directory'
mut "M17 a failed directory sync of the last removal is ignored" relay_pair.go '(// Synced when the file is already gone too[^\n]*\n\t+)if err := relayPairsDirSync\(dir\); err != nil' '\1if err := relayPairsDirSync(dir); err != nil && false' \
  'P4: the last record'"'"'s removal reported success although the directory sync failed'
mut "M18 RELAY-STATUS drops the label field (NWP-20261217-11)" relay_pair.go 'sb\.WriteString\(b\.ICCID \+ " " \+ state \+ " " \+ label \+ "\\n"\)' 'sb.WriteString(b.ICCID + " " + state + "\\n"); _ = label' \
  'P7: RELAY-STATUS label field'
mut "M19 an empty label is not written as - (NWP-20261217-11)" relay_pair.go 'label := "-"' 'label := ""' \
  'P7: RELAY-STATUS label field'
mut "M20 the unchanged pairing skips the device key check (NWP-20261223-06)" relay_pair.go 'i >= 0 && rs\.Sims\[i\]\.Dev == rec\.DevPub \{' 'i >= 0 {' \
  'E6: RELAY-PAIR with the vault naming another device key'
mut "M21 the unchanged pairing still writes the record (NWP-20261223-06)" relay_pair.go '(\t+)(return errRelayUnchanged // an unchanged pairing)' '\1_ = putRelayPair(rec)\n\1\2' \
  'E6: an unchanged RELAY-PAIR rewrote relay-pairs'
mut "M22 RELAY-ENDPOINT publishes an unchanged endpoint (NWP-20261223-06)" relay_pair.go 'if rs\.Ep == ep \{' 'if false {' \
  'E2: RELAY-ENDPOINT of the kept endpoint'
mut "M23 RELAY-ENDPOINT creates a relay field (NWP-20261223-06)" relay_pair.go 'if rs == nil \{ // the relay was never turned on: nothing is kept, no keypair is minted\n(\t+)return errRelayUnchanged' 'if rs == nil {\n\1if rs, err = newRelaySealed(); err != nil {\n\1\treturn err\n\1}' \
  'E3: RELAY-ENDPOINT with no relay field'
mut "M24 RELAY-ENDPOINT-GET not gated by the flag (NWP-20261223-06)" relay_pair.go '(func handleRelayEndpointGet.*?)if !relayFlagOn\(\) \{' '\1if false {' \
  'E4: RELAY-ENDPOINT-GET with the flag off'
# M25, M26: NWP-20261227-11 re-aimed both. Before it RELAY-PAIR wrote its endpoint into Ep; now it never writes Ep and
# pairs with the kept one.
mut "M25 RELAY-PAIR pairs with its argument over the kept Ep (NWP-20261227-11)" relay_pair.go 'if rs\.Ep != "" \{\n(\t+)pairEp = rs\.Ep' 'if false {\n\1pairEp = rs.Ep' \
  'E7: RELAY-PAIR after the kept endpoint rotated'
mut "M26 the pairing record takes the argument, not the pairing endpoint (NWP-20261227-11)" relay_pair.go 'Endpoint: pairEp,' 'Endpoint: ep,' \
  'E8: an empty-endpoint pairing did not take the kept endpoint'
mut "M27 RELAY-ENDPOINT not dispatched (NWP-20261223-06)" main.go 'if name == "RELAY-ENDPOINT" \{' 'if name == "RELAY-ENDPOINT-X" {' \
  'E9: RELAY-ENDPOINT through handleLogin'
# NWP-20261227-11: one ring address per profile, and a per-phone "Don't ring here".
mut "M28 the compare-and-swap ignores prior (NWP-20261227-11)" relay_pair.go 'if !keptOK \|\| \(prior != "-" && keptTok == prior\) \{' 'if !keptOK || keptTok == "" {' \
  'V3: RELAY-PUSH with prior the kept token'
mut "M29 RELAY-PUSH overwrites a kept registration (NWP-20261227-11)" relay_pair.go 'if !keptOK \|\| \(prior != "-" && keptTok == prior\) \{' 'if true || !keptOK || keptTok == prior {' \
  'V2: a second registration with prior'
mut "M30 the own-phone check removed from RELAY-ENDPOINT (NWP-20261227-11)" relay_pair.go '(func handleRelayEndpoint\(.*?)if relayOwnPhone\(profileRefV2\(nm, ps\)\) \{' '\1if false {' \
  'V4: RELAY-ENDPOINT on the own phone'
mut "M31 RELAY-PAIR still writes Ep (NWP-20261227-11)" relay_pair.go '(\t+)return sealRelay\(cur, dk, rs\) // Ep untouched[^\n]*' '\1if ep != "" {\n\1\trs.Ep = ep\n\1}\n\1return sealRelay(cur, dk, rs)' \
  'E7: RELAY-PAIR with no kept endpoint wrote'
mut "M32 the Here tag ignores deviceUnitID (NWP-20261227-11)" relay_pair.go 'm\.Write\(\[\]byte\("nowhere-relay-here-v1\|" \+ unit\)\)' 'm.Write([]byte("nowhere-relay-here-v1|")); _ = unit' \
  'V7: RELAY-HERE on another phone'
mut "M33 RELAY-HERE not gated by the flag (NWP-20261227-11)" relay_pair.go '(func handleRelayHere\(.*?)if !relayFlagOn\(\) \{' '\1if false {' \
  'V8: RELAY-HERE with the flag off'
mut "M34 the kept registration logged (NWP-20261227-11)" relay_pair.go 'relayReply\(conn, verb, class, "OK "' 'relayReply(conn, verb, class+" "+kept, "OK "' \
  'V9: a log line holds'
mut "C1 control: a comment changed" relay_pair.go '// newRelayDeviceKey mints' '// newRelayDeviceKey makes' ''
mj_drain; fails=$((fails + MJ_FAILS))
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
