#!/usr/bin/env bash
# test-sealed-heads.sh [--mutate] -- NWP-20261224-47: the byte format of the sealed vault and of the raw-head envelope
# (sealed_heads.go, docs/rotating-head-names-design.md section 12) against testdata/sealed-heads-v1.json, whose
# generator shares no code with it. Runs the focused Go tests; --mutate requires each mutant of sealed_heads.go to make
# the case named with it print a real `--- FAIL`: a mutant that does not apply, matches more than once, does not
# compile, or is caught only by another case is a failure, never a conviction. Mutants go in through
# `go test -overlay`, so the source tree is never edited. The overlay also leaves out every other test file of the
# package and the build is not optimised: 9 s of CPU a mutant and not 48. MUTJOBS=<n> (default 1) judges n of them at
# once through ci/mutjobs.sh; each judge has its own copy and temp directory under $W.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export GOTMPDIR="$W" TMPDIR="$W"

RUN='^TestSealedHeads'
out=$(go test -count=1 -run "$RUN" . 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = "--mutate" ] || exit 0

. ../../ci/mutjobs.sh || exit 2
mj_init "$W/judge" || exit 2
# judge <label> <case> <mutant dir>: test the package with the mutant's overlay and print its verdict; 0 only for a
# conviction by <case>. A job of mj_run.
judge() {
  local lbl="$1 [$2]" want="$2" d="$3" res rc
  res=$(TMPDIR="$d" GOTMPDIR="$d" go test -vet=off -gcflags='-N -l' -count=1 -overlay "$d/ov.json" -run "$RUN" . 2>&1); rc=$?
  rm -rf "$d"
  if [ "$rc" -ne 0 ] && [[ "$res" == *'--- FAIL'* ]] && [[ "$res" != *"--- FAIL: $want ("* ]]; then
    echo "  MISSED    $lbl -- it did not fail; these did:"
    grep -- '--- FAIL' <<<"$res"
    return 1
  fi
  score_mutant "$lbl" "$rc" "$res"
}
# mutate <label> <case> <old> <new> [<old> <new>...]: each <old> must occur exactly once in sealed_heads.go, and the
# test (or test/subtest) <case> must fail
mutate() {
  local lbl="$1" want="$2" d
  shift 2
  d=$(mktemp -d -p "$W" mut.XXXX) || { mj_now "  INERT     $lbl -- no temp directory" 1; return; }
  if ! python3 -I - "$d" "$@" <<'PY'
import glob, json, os, sys
s = open('sealed_heads.go', encoding='utf-8').read()
a = sys.argv[2:]
for old, new in zip(a[::2], a[1::2]):
    if s.count(old) != 1: raise SystemExit('mutant anchor matches %d times: %s' % (s.count(old), old[:60]))
    s = s.replace(old, new)
out = sys.argv[1] + '/sealed_heads.go'
open(out, 'w', encoding='utf-8').write(s)
ov = {os.path.abspath(t): '' for t in glob.glob('*_test.go') if t != 'sealed_heads_test.go'}
ov[os.path.abspath('sealed_heads.go')] = out
json.dump({'Replace': ov}, open(sys.argv[1] + '/ov.json', 'w'))
PY
  then mj_now "  INERT     $lbl -- the mutation did not apply exactly once" 1; return; fi
  mj_run "$lbl" judge "$lbl" "$want" "$d"
}

# The labels: another label is another key, and the two repositories could not read each other.
mutate "S1 slot outer label" TestSealedHeadsOpen/untied '"nowhere-slot-outer-v1"' '"nowhere-slot-outer-v2"'
mutate "S2 k_box label" TestSealedHeadsOpen/untied '"nowhere-vault-kbox-v1"' '"nowhere-vault-kbox-v2"'
mutate "S3 header label" TestSealedHeadsOpen/untied '"nowhere-vault-header-v1"' '"nowhere-vault-header-v2"'
mutate "S4 recovery seed label" TestSealedHeadsRecSeed '"nowhere-recovery-seed-v1"' '"nowhere-recovery-seed-v2"'
mutate "S5 envelope label" TestSealedHeadsEnvelopes/media '"nowhere-head-envelope-v1"' '"nowhere-head-envelope-v2"'
mutate "S6 envelope scope label" TestSealedHeadsEnvelopes/media '"nowhere-head-envelope-scope-v1"' '"nowhere-head-envelope-scope-v2"'

# What a blob is: old, sealed or damaged.
mutate "C1 damage passes for a raw head" TestSealedHeadsClassify/cut_inside_a_key \
  'if !sealedStrictJSON(body) {
		return vaultFormDamaged, nil' 'if !sealedStrictJSON(body) {
		return vaultFormNone, nil'
mutate "C2 slots_v3 found by a byte search" TestSealedHeadsClassify/old_label_is_slots_v3 \
  'at["slots_v3"] == nil &&' '!bytes.Contains(blob, []byte(`"slots_v3"`)) &&'
mutate "C3 old slots beside slots_v3 read as old" TestSealedHeadsShape/old_slots,_slots_v3 'at["slots_v3"] == nil &&' ''
mutate "C4 old slots beside k_box read as old" TestSealedHeadsClassify/old_with_k_box '&& at["k_box"] == nil' ''
mutate "C5 old slots beside header read as old" TestSealedHeadsClassify/old_with_header '&& at["header"] == nil' ''
mutate "C6 an old vault without a slot accepted" TestSealedHeadsClassify/old_slots_empty \
  'json.Unmarshal(at["slots"], &slots) != nil || len(slots) == 0' 'json.Unmarshal(at["slots"], &slots) != nil'
mutate "C7 v not checked" TestSealedHeadsRefusals/v1_with_slots_v3 'if ver != sealedVaultV {' 'if ver == 0 {'
mutate "C8 a later v accepted" TestSealedHeadsClassify/v3 'if ver != sealedVaultV {' 'if ver < sealedVaultV {'
mutate "C9 a repeated key accepted" TestSealedHeadsClassify/sealed_v_twice 'if open[n].seen[key] {' 'if false {'
mutate "C10 a repeated key accepted below the top level" TestSealedHeadsClassify/sealed_box_twice_in_a_slot_entry \
  'if open[n].seen[key] {' 'if n == 0 && open[n].seen[key] {'
mutate "C11 an empty slots_v3 accepted" TestSealedHeadsRefusals/slots_v3_empty 'if len(v.slots) == 0 {' 'if false {'
mutate "C12 a missing header accepted" TestSealedHeadsRefusals/header_missing \
  'if _, ok := sealedDecode(at[key], reflect.ValueOf(into).Elem()); !ok {' \
  'if _, ok := sealedDecode(at[key], reflect.ValueOf(into).Elem()); !ok && at[key] != nil {' \
  'if v.kBox == "" || v.header == "" {' 'if v.kBox == "" {'
mutate "C13 an empty header accepted" TestSealedHeadsShape/an_empty_header \
  'if v.kBox == "" || v.header == "" {' 'if v.kBox == "" {'
mutate "C14 a blob without the fixed end accepted" TestSealedHeadsRefusals/sig_missing \
  ' || string(blob[end-len(sigKey):end]) != sigKey || string(blob[end+sealedSigLen:]) != `"}` {' ' {' \
  'if string(at["sig"]) != `"`+v.sig+`"` {' 'if false {'
mutate "C15 the fixed end inside sig accepted" TestSealedHeadsShape/inside_sig 'if string(at["sig"]) != `"`+v.sig+`"` {' 'if false {'
mutate "C16 clear slots beside slots_v3 accepted" TestSealedHeadsRefusals/clear_slots_beside \
  'return ok || strings.EqualFold(name, "slots")' 'return ok'
mutate "C17 a header key in the clear accepted" TestSealedHeadsRefusals/clear_manifest_beside \
  '_, ok := sealedFold(name, sealedHeaderKeys)
	return ok || ' 'return '
mutate "C18 slots matched by exact case only" TestSealedHeadsClassify/beside_Slots 'strings.EqualFold(name, "slots")' 'name == "slots"'
mutate "C19 slots with a long s accepted" TestSealedHeadsClassify/beside_long_s_lots \
  'strings.EqualFold(name, "slots")' 'strings.ToLower(name) == "slots"'
mutate "C20 header keys matched by exact case only" TestSealedHeadsClassify/beside_Manifest 'strings.EqualFold(name, k)' 'name == k'
mutate "C21 a null taken for a value" TestSealedHeadsShape/by_is_null 'case bytes.Equal(raw, []byte("null")):' 'case false:'
mutate "C22 v absent taken for a vault of today" TestSealedHeadsClassify/old_v_absent \
  'if ver == sealedOldV &&' 'if ver < sealedVaultV &&'
mutate "C23 one of today's keys again in another letter case accepted" TestSealedHeadsClassify/old_Manifest_beside \
  '(spelled[k] ||' '(k == "" ||'
mutate "C24 one of today's keys in another letter case alone refused" TestSealedHeadsClassify/old,_Manifest_alone \
  '(spelled[k] ||' '(k != f.key ||'
mutate "C29 two foreign spellings of one of today's keys accepted" TestSealedHeadsClassify/old_Manifest_and_MANIFEST \
  '(spelled[k] ||' '(k != f.key && at[k] != nil ||'
mutate "C30 null under one of today's keys accepted" TestSealedHeadsClassify/old_pin_null \
  ' || k == f.key && string(f.raw) == "null"' ''
mutate "C31 a recovery seed from no words" TestSealedHeadsRecSeed 'if len(entropy) != 16 {' 'if false {'
mutate "C25 letter case compared by the lower-case form" TestSealedHeadsClassify/old_long_s_lots_beside \
  'strings.EqualFold(name, k)' 'strings.ToLower(name) == k'
mutate "C26 letter case compared by the upper-case form" TestSealedHeadsClassify/beside_head_kelvin_k_ind \
  'strings.EqualFold(name, k)' 'strings.ToUpper(name) == strings.ToUpper(k)'
mutate "C27 a dotless i taken for i" TestSealedHeadsClassify/sealed_dotless_i \
  'strings.EqualFold(name, k)' 'strings.ToLower(strings.ToUpper(name)) == k'
mutate "C28 text that is not UTF-8 accepted" TestSealedHeadsClassify/old_not_utf8 '!utf8.Valid(b) || ' '!utf8.Valid(nil) || '
mutate "C29 65 levels accepted" TestSealedHeadsClassify/sealed_65_levels \
  'len(open) == sealedMaxLevels' 'len(open) == sealedMaxLevels+1'
mutate "C30 64 levels refused" TestSealedHeadsOpen/levels_64 'len(open) == sealedMaxLevels' 'len(open) == sealedMaxLevels-1'

# What opens.
mutate "R1 a clear slot of any kind accepted" TestSealedHeadsClearKind 'if e.By == sealedByClear && s.Kind != "recovery" {' 'if false {'
mutate "R2 a slot without a kind accepted" TestSealedHeadsRefusals/slot_kind_empty \
  '!ok || s.Kind == "" || s.Wrapped == "" {' '!ok || s.Wrapped == "" {'
mutate "R3 a slot without a wrapped key accepted" TestSealedHeadsRefusals/slot_wrapped_empty \
  '!ok || s.Kind == "" || s.Wrapped == "" {' '!ok || s.Kind == "" {'
mutate "R4 a repeated key in a box accepted" TestSealedHeadsRefusals/slot_key_twice 'if !sealedStrictJSON(p) {' 'if !json.Valid(p) {'
mutate "R5 a slot box in another spelling accepted" TestSealedHeadsRefusals/slot_box_line_break \
  'sealedUnbox(key, e.Box)' 'unwrap(key, e.Box)'
mutate "R6 a header box in another spelling accepted" TestSealedHeadsRefusals/header_box_line_break \
  'sealedUnbox(sealedKey(dk, sealedHeaderLabel)' 'unwrap(sealedKey(dk, sealedHeaderLabel)'
mutate "R7 a k_box in another spelling accepted" TestSealedHeadsKBox/a_line_break \
  'sealedUnbox(sealedKey(k, sealedKBoxLabel)' 'unwrap(sealedKey(k, sealedKBoxLabel)'
mutate "R8 a rec_seed in another spelling accepted" TestSealedHeadsHeaderDamage/a_rec_seed_in_another_spelling \
  'v.SetBytes(b)
		return nil, ok' 'v.SetBytes(b)
		return nil, ok || len(b) == 32'
mutate "R9 a k_box that holds no object accepted" TestSealedHeadsKBox/a_list \
  'if _, ok = sealedRead(p, &b); !ok {' 'if sealedRead(p, &b); false {'
mutate "R10 an empty rec_seed accepted" TestSealedHeadsRefusals/header_rec_seed_empty \
  'if h.RecSeed != nil && len(h.RecSeed) != sealedKeyLen {
		return nil' 'if len(h.RecSeed) != 0 && len(h.RecSeed) != sealedKeyLen {
		return nil'
mutate "R11 a short rec_seed accepted" TestSealedHeadsRefusals/header_rec_seed_31_bytes \
  'if h.RecSeed != nil && len(h.RecSeed) != sealedKeyLen {
		return nil' 'if h.RecSeed != nil && len(h.RecSeed) == 0 {
		return nil'
mutate "R12 text after the header object accepted" TestSealedHeadsRefusals/header_is_two_objects 'if !utf8.Valid(b) || !json.Valid(b) {' 'if !utf8.Valid(b) {'
mutate "R13 a value of the wrong type accepted" TestSealedHeadsRefusals/header_version_is_text \
  'return nil, json.Unmarshal(raw, v.Addr().Interface()) == nil' '_ = json.Unmarshal(raw, v.Addr().Interface())
	return nil, true'
mutate "R14 a key in another letter case taken for the real one" TestSealedHeadsCarry 'at[f.key]
			if' 'at[strings.ToLower(f.key)]
			if'
mutate "R15 the first candidate taken for the DK" TestSealedHeadsIndex/only_prev_verifies \
  'if v.verify(dk) {
			return dk, true' 'if len(dk) == 32 {
			return dk, true'
mutate "R16 a recovery stopped by the slots it cannot open" TestSealedHeadsRecover/tied \
  'if e.By != by {
			continue' 'if e.By != by {
			closed++
			continue'
mutate "R17 an empty DK verifies" TestSealedHeadsWrongKeys/empty_dk 'if len(dk) != sealedKeyLen {' 'if false {'
mutate "R18 a DK of 33 bytes verifies" TestSealedHeadsWrongKeys/dk_33_bytes 'if len(dk) != sealedKeyLen {' 'if len(dk) == 0 {'
mutate "R19 an empty dk_scope opens an envelope" TestSealedHeadsWrongKeys/empty_dk_scope 'if len(secret) != sealedKeyLen {' 'if false {'
mutate "R20 a dk_scope of 33 bytes opens an envelope" TestSealedHeadsWrongKeys/dk_scope_33_bytes \
  'if len(secret) != sealedKeyLen {' 'if len(secret) == 0 {'
mutate "R21 a K of 33 bytes opens" TestSealedHeadsWrongKeys/k 'if len(secret) != sealedKeyLen {' 'if len(secret) == 0 {'
mutate "R22 a rec_seed of 33 bytes opens" TestSealedHeadsWrongKeys/rec_seed 'if len(secret) != sealedKeyLen {' 'if len(secret) == 0 {'
mutate "R23 a recovery slot under K not read" TestSealedHeadsPutRight/under_k \
  'if e.By == sealedByClear && s.Kind != "recovery" {' 'if (e.By == sealedByK) == (s.Kind == "recovery") {'

# The signature.
mutate "S16 sig over a re-serialised copy" TestSealedHeadsOpen/unknown_keys \
  'return hmac.Equal([]byte(sealedSig(dk, v.signed)), []byte(v.sig))' \
  'j, _ := json.Marshal(struct {
		V      int             `json:"v"`
		Slots  []sealedSlotBox `json:"slots_v3"`
		KBox   string          `json:"k_box"`
		Header string          `json:"header"`
		Sig    string          `json:"sig"`
	}{2, v.slots, v.kBox, v.header, ""})
	return hmac.Equal([]byte(sealedSig(dk, append(append([]byte{}, vaultMagic...), j...))), []byte(v.sig))'
mutate "S17 the header opened without the sig" TestSealedHeadsRefusals/sig_changed 'if !v.verify(dk) {' 'if false {'
mutate "S18 sig compared as bytes, not as text" TestSealedHeadsRefusals/sig_other_spelling \
  'return hmac.Equal([]byte(sealedSig(dk, v.signed)), []byte(v.sig))' \
  'a, _ := base64.StdEncoding.DecodeString(sealedSig(dk, v.signed))
	b, _ := base64.StdEncoding.DecodeString(v.sig)
	return hmac.Equal(a, b)'
mutate "S19 a damaged header read as an empty one" TestSealedHeadsRefusals/header_damaged_sig_good \
  'v.header)
	if !ok {
		return nil, errSealedHeader' 'v.header)
	if !ok {
		return &sealedHeader{}, nil'

# The writer.
mutate "S20 a constant nonce" TestSealedHeadsTwoSeals 'nonce = func() []byte { return randBytes(12) }' \
  'i := byte(0)
		nonce = func() []byte { i++; return append(make([]byte, 11), i) }'
mutate "S21 a repeated nonce accepted" TestSealedHeadsWriterRefuses/repeated_nonce \
  'len(n) != gcm.NonceSize() || seen[string(n)]' 'len(n) != gcm.NonceSize()'
mutate "S22 an unknown header key dropped" TestSealedHeadsExactBytes/unknown_keys \
  'sealedAppend(p, sealedHeaderKeys, h.extra)' 'sealedAppend(p, sealedHeaderKeys, nil)'
mutate "S23 an unknown slot key dropped" TestSealedHeadsExactBytes/unknown_slot_key \
  'sealedAppend(j, sealedSlotKeys, s.extra)' 'sealedAppend(j, sealedSlotKeys, nil)'
mutate "S24 an unopened slot left out of the list" TestSealedHeadsWriterRefuses/unopened_slot \
  '		all = append(all, s)' '		if s.Kind != "" {
			all = append(all, s)
		}'
mutate "S25 an unopened slot skipped by the writer" TestSealedHeadsWriterRefuses/unopened_slot \
  'return refuse("a slot that did not open")' 'continue'
mutate "S26 slot padding dropped" TestSealedHeadsExactBytes/untied \
  'inner := sealedPad(j, sealedSlotBlock)' 'inner := j'
mutate "S27 header padding dropped" TestSealedHeadsExactBytes/untied 'sealedPad(p, sealedHeaderBlock)' 'p'
mutate "S28 k_box padding dropped" TestSealedHeadsExactBytes/untied 'sealedPad(p, sealedKBoxLen)' 'p'
mutate "S29 the recovery slot written in the clear beside rec_seed" TestSealedHeadsExactBytes/untied \
  'case h.RecSeed != nil:' 'case false:' 'case s.from.By != "" && s.from.By != sealedByClear:' 'case false:'
mutate "S30 relay has no place in the header" TestSealedHeadsFieldGuard \
  '`json:"relay,omitempty"`' '`json:"relay_x,omitempty"`'
mutate "W1 a recovery slot read sealed written in the clear" TestSealedHeadsWriterRefuses/seed_lost \
  'case s.from.By != "" && s.from.By != sealedByClear:' 'case false:'
mutate "W2 an empty rec_seed written" TestSealedHeadsWriterRefuses/empty_seed \
  'if h.RecSeed != nil && len(h.RecSeed) != sealedKeyLen {
		return refuse' 'if len(h.RecSeed) != 0 && len(h.RecSeed) != sealedKeyLen {
		return refuse'
mutate "W12 a short rec_seed written" TestSealedHeadsWriterRefuses/short_seed \
  'if h.RecSeed != nil && len(h.RecSeed) != sealedKeyLen {
		return refuse' 'if h.RecSeed != nil && len(h.RecSeed) == 0 {
		return refuse'
mutate "W3 the recovery slot left where the caller had it" TestSealedHeadsExactBytes/untied \
  'if s.Kind == "recovery" {' 'if false {'
mutate "W4 the clear recovery slot written anew" TestSealedHeadsExactBytes/clear_key_order \
  'ok && reflect.DeepEqual(kept, s)' 'ok && len(kept.Kind) == 0'
mutate "W5 a changed clear recovery slot written as it was read" TestSealedHeadsClearBytes \
  'ok && reflect.DeepEqual(kept, s)' 'ok && len(kept.Kind) != 0'
mutate "W6 a key outside the header carried" TestSealedHeadsExactBytes/unknown_keys \
  'func vaultFormOf(blob []byte) vaultForm {' 'var outsideKept []sealedField

func vaultFormOf(blob []byte) vaultForm {' \
  '	return vaultFormSealed, v
' '	outsideKept = nil
	for _, f := range fields {
		if strings.HasPrefix(f.key, "x_") {
			outsideKept = append(outsideKept, f)
		}
	}
	return vaultFormSealed, v
' \
  '	head := string(vaultMagic) + ' '	if body, err = sealedAppend(body, nil, outsideKept); err != nil {
		return nil, err
	}
	head := string(vaultMagic) + '
mutate "W7 a carried value with a repeated key written" TestSealedHeadsWriterRefuses/extra_with_a_key_twice \
  '!sealedStrictJSON(out)' '!json.Valid(out)'
mutate "W8 a second recovery slot written" TestSealedHeadsRefusals/second_recovery_slot 'if len(last) > 1 {' 'if false {'
mutate "W9 a recovery slot read under K written in the clear" TestSealedHeadsWriterRefuses/under_k_and_no_seed \
  'case s.from.By != "" && s.from.By != sealedByClear:' 'case s.from.By == sealedByR:'
mutate "W10 a clear recovery slot left clear beside a rec_seed" TestSealedHeadsPutRight/clear \
  'case h.RecSeed != nil:' 'case h.RecSeed != nil && s.from.By != sealedByClear:'
mutate "W11 the levels counted for a carried value alone" TestSealedHeadsWriterRefuses/extra_65_levels \
  '!json.Valid(f.raw)' '!sealedStrictJSON(f.raw)' '!sealedStrictJSON(out)' '!json.Valid(out)'

# The envelope.
mutate "S31 the scope check skipped" TestSealedHeadsRefusals/envelope_other_scope \
  'if want, ok := headEnvelopeScope(scopeName); !ok || scope != want {' 'if _, ok := headEnvelopeScope(scopeName); !ok || scope == "" {'
mutate "S32 an upper-case manifest accepted" TestSealedHeadsRefusals/envelope_upper_case_manifest \
  'return len(s) == 2*sha256.Size && isLowerHex(s)' 'return len(s) == 2*sha256.Size && isLowerHex(strings.ToLower(s))'
mutate "S33 an envelope written at a bare head" TestSealedHeadsEnvelopes/a_bare_name \
  'if !strings.Contains(scopeName, "#") {' 'if false {'
mutate "E1 an envelope read at a bare head" TestSealedHeadsRefusals/envelope_at_a_bare_name \
  'if want, ok := headEnvelopeScope(scopeName); !ok || scope != want {' \
  'if h := sha256.Sum256([]byte(headEnvScopeLabel + "\x00" + scopeName)); scope != hex.EncodeToString(h[:]) {'
mutate "E2 another key order read by its places" TestSealedHeadsRefusals/envelope_key_order \
  'string(p) == headEnvelopeText(manifest, scope)' 'true'
mutate "E3 a third key accepted" TestSealedHeadsRefusals/envelope_extra_key \
  'if len(p) != at2+n+len(`"}`) {' 'if len(p) < at2+n+len(`"}`) {' \
  'string(p) == headEnvelopeText(manifest, scope)' 'p[0] == headEnvelopeText(manifest, scope)[0]'
mutate "E4 only the first key tried" TestSealedHeadsIndex/envelope_only_prev_opens \
  '		if !ok {
			continue
		}
		manifest, scope, ok :=' '		if !ok {
			break
		}
		manifest, scope, ok :='
mutate "E5 the opened text parsed" TestSealedHeadsRefusals/envelope_manifest_with_quote \
  'string(p) == headEnvelopeText(manifest, scope)' 'json.Valid(p) && string(p) == headEnvelopeText(manifest, scope)'

mj_drain
echo "== $((MJ_N - MJ_FAILS)) convicted, $MJ_FAILS not"
[ "$MJ_FAILS" -eq 0 ] && echo "== all mutations convicted" || { echo "== $MJ_FAILS mutation(s) not convicted"; exit 1; }
