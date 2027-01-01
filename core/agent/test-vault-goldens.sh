#!/usr/bin/env bash
# test-vault-goldens.sh [--mutate] -- NWP-20261104-11: the vault head's bytes and Sig and the chunk manifest's json names
# are pinned (vault_golden_test.go). NWP-20270108-15: and every publish of a vault goes through vaultBlob, given the name
# and passphrase that open it (TestVaultBlob*, vault_fields_test.go). Runs the focused Go tests; --mutate applies each
# mutant in place to main.go, scope_tie.go or pin.go (restored on exit) and requires a real `--- FAIL`: a mutant that
# does not apply, matches more than once, or does not compile is a failure, never a conviction.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
SAVED=0 # 1 once every file below has its copy: an exit before that removes $W and touches no source
trap '[ "$SAVED" = 1 ] && restore; rm -rf "$W"' EXIT
MUTATED=(main.go scope_tie.go pin.go) # every file a mutant edits: each has its own copy, put back by restore
restore() { local f; for f in "${MUTATED[@]}"; do cp "$W/$f.orig" "$f"; done; }
for f in "${MUTATED[@]}"; do cp "$f" "$W/$f.orig" || exit 2; done
SAVED=1
export GOTMPDIR="$W" TMPDIR="$W"

RUN='TestVaultGolden|TestManifestWireNames|TestVaultBlob'
out=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = "--mutate" ] || exit 0

FAILS=0
# judge <label> [test]: run the tests against the mutated file and require a real --- FAIL, of <test> when it is named
judge() {
  local lbl="$1" want="${2:-}" res
  res=$(go test -count=1 -run "$RUN" . 2>&1)
  if grep -q -- "--- FAIL: $want" <<<"$res"; then echo "  convicted $lbl"
  elif grep -q -E 'build failed|cannot|undefined|declared and not used|syntax error' <<<"$res"; then
    echo "  BROKEN    $lbl -- the mutant did not compile"; FAILS=$((FAILS+1))
  else echo "  SURVIVED  $lbl${want:+ -- $want did not fail}"; FAILS=$((FAILS+1)); fi
}
# mutate <label> <old> <new> [file] [test]: <old> must occur exactly once in [file] (main.go); [test] must convict it
mutate() {
  local lbl="$1" file="${4:-main.go}"
  restore
  if [ ! -f "$W/$file.orig" ]; then
    echo "  INERT     $lbl -- $file is not in MUTATED, so nothing would restore it"; FAILS=$((FAILS+1)); return
  fi
  if ! OLD="$2" NEW="$3" FILE="$file" python3 -c "
import os
s = open(os.environ['FILE']).read()
if s.count(os.environ['OLD']) != 1: raise SystemExit('mutant anchor matches %d times' % s.count(os.environ['OLD']))
open(os.environ['FILE'],'w').write(s.replace(os.environ['OLD'], os.environ['NEW']))"; then
    echo "  INERT     $lbl -- the mutation did not apply exactly once"; FAILS=$((FAILS+1)); return
  fi
  judge "$lbl" "${5:-}"
}
# move <label> <line-substr> <above|below> <target-substr>: each substring matches exactly one line; the first line is
# removed and re-inserted directly above/below the second
move() {
  local lbl="$1"
  restore
  if ! SRC="$2" WHERE="$3" TGT="$4" python3 -c "
import os
L = open('main.go').read().split('\n')
src = [i for i, l in enumerate(L) if os.environ['SRC'] in l]
tgt = [i for i, l in enumerate(L) if os.environ['TGT'] in l]
if len(src) != 1 or len(tgt) != 1: raise SystemExit('anchors match %d and %d lines' % (len(src), len(tgt)))
line = L.pop(src[0])
t = tgt[0] - (1 if src[0] < tgt[0] else 0)
L.insert(t if os.environ['WHERE'] == 'above' else t + 1, line)
open('main.go','w').write('\n'.join(L))"; then
    echo "  INERT     $lbl -- the move did not apply"; FAILS=$((FAILS+1)); return
  fi
  judge "$lbl"
}

move "V1 vault RecoveryRef below Version" 'RecoveryRef string     `json:"recovery_ref"`' below 'Version     uint64     `json:"version"`'
mutate "V2 head-sig HMAC label" 'h.Write([]byte("nowhere-head-sig"))' 'h.Write([]byte("nowhere-head-sig2"))'
mutate "V3 vault magic" 'var vaultMagic = []byte("DSPRVLT1")' 'var vaultMagic = []byte("DSPRVLT2")'
move "V4 vault Scopes above Sig" 'Scopes      string     `json:"scopes,omitempty"`' above 'Sig         string     `json:"sig"`'
mutate "V5 deferredFile Sz tag" 'Sz     []int64  `json:"z,omitempty"`' 'Sz     []int64  `json:"sz,omitempty"`'
mutate "V6 essRegion E tag" '`json:"e"`' '`json:"end"`'
move "V7 vault TelPub above Sig" 'TelPub      string     `json:"tel_pub,omitempty"`' above 'Sig         string     `json:"sig"`'
mutate "V8 keyslot LabelSealed tag (NWP-20261114-24)" '`json:"label_sealed,omitempty"`' '`json:"label_seal,omitempty"`'
# NWP-20270108-15: one function turns a vault into the bytes a head names
mutate "V9 a passphrase change passes the OLD passphrase" 'mustVaultBlob(v, dk, name, newpass)' \
  'mustVaultBlob(v, dk, name, oldpass)' main.go TestVaultBlobOpensWithItsArguments
mutate "V10 a scope's publisher passes the bare name" 'mustVaultBlob(nv, newKey, scoped, pass)' \
  'mustVaultBlob(nv, newKey, name, pass)' scope_tie.go TestVaultBlobOpensWithItsArguments
mutate "V11 one publisher back on signVault and serializeVault" \
  $'\t\tvh := postBlob(base, mustVaultBlob(cur, dk, name, pass))\n' \
  $'\t\tsignVault(cur, dk)\n\t\tvh := postBlob(base, serializeVault(cur))\n' pin.go TestVaultBlobEverySite
mutate "V12 a second call for the recovery ref of one publish" 'putRef(base, cur.RecoveryRef, vh)' \
  'putRef(base, cur.RecoveryRef, postBlob(base, mustVaultBlob(cur, dk, name, pass)))' pin.go TestVaultBlobEverySite
mutate "V13 vaultBlob does not sign" $'\tsignVault(v, dk)\n\tout := serializeVault(v)\n' \
  $'\tout := serializeVault(v)\n' main.go TestVaultBlobSameBytes

restore
[ "$FAILS" -eq 0 ] && echo "== all mutations convicted" || { echo "== $FAILS mutation(s) not convicted"; exit 1; }
