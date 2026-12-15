#!/usr/bin/env bash
# test-relay-flag.sh [--mutate] -- runs relay_flag_test.go (NWP-20261217-16): call relay R7, NOWHERE_CALL_RELAY. Only
# the exact value 1 is on; while it is off RELAY-PAIR answers ERR-OFF and writes nothing, RELAY-STATUS answers OFF, both
# before the session check, and RELAY-OFF still removes a pairing. The flag-on behaviour is test-relay-pair.sh's.
# NWP-20261230-08 (F6-F9): the owner switch /data/nowhere/relay-owner turns the flag on only where the ring key
# NOWHERE_CALL_RELAY_OWNER is exactly 1, read at each call; GET-RELAY-OWNER and SET-RELAY-OWNER are owner-mode verbs.
# --mutate re-runs it against a COPY of core/agent under a temp root, relay_flag.go and relay_pair.go broken in turn; the
# checked-out tree is never touched (owner_key.go is broken too, for M11). Each mutant must be CONVICTED by a `--- FAIL`
# that names its assertion; one that fails to apply, or fails to compile, counts as a failure. The control mutant (a
# comment) must SURVIVE.
set -uo pipefail
cd "$(dirname "$0")"
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/gotmp" "$W/tmp"
export GOTMPDIR="$W/gotmp" TMPDIR="$W/tmp"
RUN=(go test -count=1 -run '^TestRelayFlag' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

cp -a . "$W/agent"
fails=0
# mut <label> <file in the copy> <python-regex pattern> <replacement> <the assertion text that must convict it>
# An empty assertion text marks the control: it must compile and pass.
mut() {
  local res f
  for f in relay_flag.go relay_pair.go owner_key.go; do cp -f "$f" "$W/agent/$f"; done
  python3 - "$W/agent/$2" "$3" "$4" <<'PY' || { echo "  INERT     $1 -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
p,pat,rep=sys.argv[1:4]
s=open(p).read()
n,c=re.subn(pat,rep,s,count=1,flags=re.S)
if c!=1 or n==s: sys.exit(1)
open(p,'w').write(n)
PY
  res=$(cd "$W/agent" && "${RUN[@]}" 2>&1)
  if [[ "$res" == *'build failed'* || "$res" == *'[setup failed]'* ]]; then
    echo "  BROKEN    $1 -- did not compile"; fails=$((fails+1))
  elif [ -z "$5" ]; then
    if [[ "$res" == *'--- FAIL'* ]]; then echo "  CONVICTED $1 -- the control must survive"; fails=$((fails+1))
    else echo "  survived  $1 (control)"; fi
  elif [[ "$res" == *'--- FAIL'* && "$res" == *"$5"* ]]; then echo "  convicted $1 -- $5"
  elif [[ "$res" == *'--- FAIL'* ]]; then echo "  WRONG     $1 -- failed, but not on: $5"; fails=$((fails+1))
  else echo "  SURVIVED  $1"; fails=$((fails+1)); fi
}
mut "M1 the flag on by default" relay_flag.go 'return os\.Getenv\("NOWHERE_CALL_RELAY"\) == "1"' \
  'return os.Getenv("NOWHERE_CALL_RELAY") != "0"' \
  'F1: unset NOWHERE_CALL_RELAY reads as on'
mut "M2 the flag accepts \"true\"" relay_flag.go 'return os\.Getenv\("NOWHERE_CALL_RELAY"\) == "1"' \
  'return os.Getenv("NOWHERE_CALL_RELAY") == "1" || os.Getenv("NOWHERE_CALL_RELAY") == "true"' \
  'F1: NOWHERE_CALL_RELAY="true" reads as on'
mut "M3 RELAY-OFF gated by the flag" relay_pair.go '(const verb = "relay-off"\n)' \
  '\1\tif !relayFlagOn() {\n\t\trelayReply(conn, verb, "off", "ERR-OFF\\n")\n\t\treturn\n\t}\n' \
  'F4: RELAY-OFF with the flag off'
mut "M4 RELAY-PAIR writes a record while off" relay_pair.go 'if !relayFlagOn\(\) \{(\n\t+relayReply\(conn, verb, "off", "ERR-OFF)' \
  'if false {\1' \
  'F2: RELAY-PAIR with the flag off wrote this phone'"'"'s record'
mut "M5 RELAY-STATUS not gated" relay_pair.go 'if !relayFlagOn\(\) \{(\n\t+relayReply\(conn, verb, "off", "OFF)' \
  'if false {\1' \
  'F4: RELAY-STATUS with the flag off'
mut "M6 the ring always allows the owner switch" relay_flag.go 'return os\.Getenv\("NOWHERE_CALL_RELAY_OWNER"\) == "1"' \
  'return true' \
  'the owner switch turned the relay on where the ring does not allow it'
mut "M7 relayFlagOn drops the owner clause" relay_flag.go ' \|\| \(relayOwnerAllowed\(\) && relayOwnerOn\(\)\)' \
  '' \
  'F6: the ring allows the owner switch and its file holds 1, but the relay reads as off'
mut "M8 the owner file is on unless it holds 0" relay_flag.go 'strings\.TrimSpace\(string\(b\)\) == "1"' \
  'strings.TrimSpace(string(b)) != "0"' \
  'F6: relay-owner file "true" reads as on'
mut "M9 SET-RELAY-OWNER without the ERR-NA guard" relay_flag.go '(v, _ := r\.ReadString\(.\\n.\)\n)\tif !relayOwnerAllowed\(\) \{' \
  '\1\tif false {' \
  'F7: SET-RELAY-OWNER 1 where the ring does not allow it'
mut "M10 GET-RELAY-OWNER answers 0 for NA" relay_flag.go 'fmt\.Fprint\(conn, "NA\\n"\)' \
  'fmt.Fprint(conn, "0\\n")' \
  'F7: GET-RELAY-OWNER where the ring does not allow it'
mut "M11 the two verbs leave ownerModeCmd" owner_key.go '\n\t\t"GET-RELAY-OWNER", "SET-RELAY-OWNER",' \
  '' \
  'F8: a roamed caller'"'"'s'
mut "M12 relayOwnerOn caches its first read" relay_flag.go 'func relayOwnerOn\(\) bool \{\n\tb, err := os\.ReadFile\(relayOwnerPath\)\n\treturn err == nil && strings\.TrimSpace\(string\(b\)\) == "1"\n\}' \
  'var relayOwnerCache *bool\n\nfunc relayOwnerOn() bool {\n\tif relayOwnerCache != nil {\n\t\treturn *relayOwnerCache\n\t}\n\tb, err := os.ReadFile(relayOwnerPath)\n\tv := err == nil && strings.TrimSpace(string(b)) == "1"\n\trelayOwnerCache = &v\n\treturn v\n}' \
  'F6: the owner switch is cached'
mut "C1 control: a comment changed" relay_flag.go '// relayFlagOn reads' '// relayFlagOn looks up' ''
[ "$fails" -eq 0 ] && echo "== all mutations convicted, the control survived" || { echo "== $fails mutation(s) not as required"; exit 1; }
