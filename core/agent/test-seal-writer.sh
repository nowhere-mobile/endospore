#!/usr/bin/env bash
# test-seal-writer.sh [--mutate] -- runs seal_writer_test.go (NWP-20261201-12, h62 #4: each push's roam.log line names what
# it found changed since the last seal, by writer class and data kind, in counts and fixed words only) and save_kinds_test.go
# (NWP-20270103-05: each save's sealed bytes and changed files by folder kind, in save-kinds.<label> and the issue report;
# NWP-20270104-13: the "other" kind split by folder shape, the record's third line).
# --mutate re-runs it against copies of seal_writer.go, incremental_seal.go, save_kinds.go, day_summary.go and main.go with each rule
# broken in turn, injected with `go test -overlay`, so the source tree is never edited. The source pins read the mutant
# copy through SAVE_KINDS_SRC_OVERLAY, since the overlay changes what compiles and not what a test reads. Each mutant must be CONVICTED by a real `--- FAIL` of every test it names; one that
# does not apply, does not compile, fails another test only, or dies without a FAIL line counts as a failure.
set -uo pipefail
cd "$(dirname "$0")" || exit 2
. ./suite-report.sh
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
RUN=(go test -count=1 -run 'TestSealWriter' .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <tests that must fail, space-separated> <file> <python-regex pattern> <replacement> [more pairs]
  local label="$1" wants="$2" src="$3" m="$W/mut.go" ov="$W/overlay.json" out want
  python3 - "$src" "$m" "${@:4}" <<'PY' || { echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); return; }
import re,sys
src,dst=sys.argv[1:3]
rest=sys.argv[3:]
s=open(src).read()
for pat,rep in zip(rest[0::2],rest[1::2]):
    s,c=re.subn(pat,lambda _m:rep,s,flags=re.S)
    if c!=1: sys.exit(1)
open(dst,'w').write(s)
PY
  printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$src" "$m" >"$ov"
  out=$(SAVE_KINDS_SRC_OVERLAY="$src=$m" go test -count=1 -overlay "$ov" -run 'TestSealWriter' . 2>&1)
  if [[ "$out" == *'build failed'* ]]; then
    echo "  NOCOMPILE $label"; head -5 <<<"$out"; fails=$((fails+1)); return
  fi
  for want in $wants; do
    if grep -q -- "--- FAIL: $want " <<<"$out"; then
      echo "  convicted $label: $(grep -m1 -- "--- FAIL: $want " <<<"$out")"
    elif grep -q -- '--- FAIL' <<<"$out"; then
      echo "  WRONG-TEST $label -- $want did not fail: $(grep -m1 -- '--- FAIL' <<<"$out")"; fails=$((fails+1))
    elif [ -n "$out" ] && ! grep -q '^ok' <<<"$out"; then
      echo "  NOFAIL-LINE $label -- failed without a --- FAIL line"; fails=$((fails+1))
    else
      echo "  SURVIVED  $label"; fails=$((fails+1))
    fi
  done
}
mut "m1 the play set returns app" "TestSealWriterClass TestSealWriterTallyNamesTheChangedWriter" seal_writer.go \
  'return "play"' 'return "app"'
mut "m2 a group hit counted as a miss" TestSealWriterTallyNamesTheChangedWriter incremental_seal.go \
  'sc\.noteGroup\(key, gs\.start, gs\.end, true, true, regFiles, nil\)\n' $'sc.noteGroup(key, gs.start, gs.end, true, true, regFiles, nil)\n\t\t\t\tsc.noteWriterGroupMiss(g)\n'
mut "m3 the since test dropped, every file counted" TestSealWriterTallyNamesTheChangedWriter seal_writer.go \
  'if sc\.writer\.since\.IsZero\(\) \|\| info\.ModTime\(\)\.Before\(sc\.writer\.since\) \{' 'if sc.writer.since.IsZero() {'
mut "m4 the line prints the map keys, keyed by the package" TestSealWriterLineNamesNoPackage seal_writer.go \
  'for _, w := range words \{' 'for w := range m {' \
  'class := sealWriterClass\(e\.rel\)' 'class := attrPkgForRel(e.rel)' \
  'class, kind := sealWriterClass\(rel\), sealWriterKind\(rel\)' 'class, kind := attrPkgForRel(rel), sealWriterKind(rel)'
mut "m5 the forceFull guard removed from sealWriterLine" TestSealWriterForceFull seal_writer.go \
  'if !forceFull \{' 'if true {'
mut "m6 newFileScanCache records no baseline" TestSealWriterBaselineIsTheGroupCacheTime incremental_seal.go \
  'sc\.writer\.since = fi\.ModTime\(\)' '_ = fi'
mut "m7 beginWalk does not start the counters again" TestSealWriterBaselineIsTheGroupCacheTime incremental_seal.go \
  '\t*sc\.writer\.reset\(\)\n' ''
mut "m8 the large-file arm does not count" TestSealWriterLargeFileCounted incremental_seal.go \
  'st\.large\+\+\n\t*sc\.noteWriterFile\(rel, info\) // NWP-20261201-12\n' $'st.large++\n'
mut "m9 a forced walk counts group misses" TestSealWriterForceFull incremental_seal.go \
  'if !forceFull \{\n(\t*sc\.noteWriterGroupMiss)' $'if true {\n\t\t\tsc.noteWriterGroupMiss'
mut "m10 the small-file arm does not count" TestSealWriterTallyNamesTheChangedWriter incremental_seal.go \
  '\t*sc\.noteWriterFile\(rel, info\) // NWP-20261201-12: this arm[^\n]*\n' ''
# NWP-20270103-05: the save-kinds measurement (save_kinds.go, and its wiring in main.go).
mut "K1 saveKindOf drops code_cache into cache" TestSealWriterSaveKindsOf save_kinds.go \
  '\t\treturn next\n\t\}\n\treturn "other"' $'\t\tif next == "code_cache" {\n\t\t\treturn "cache"\n\t\t}\n\t\treturn next\n\t}\n\treturn "other"'
mut "K2 a kind missing from the print list" "TestSealWriterSaveKindsOf TestSealWriterSaveKindsRecordShape" save_kinds.go \
  '"shared_prefs", "no_backup", "other"\}' '"shared_prefs", "other"}'
mut "K3 a cache-hit chunk counted as fresh" TestSealWriterSaveKindsFreshArm main.go \
  'results\[i\] = h\n\t\tpmu\.Unlock\(\)\n\t\tatomic\.AddInt64\(&blobCacheHits' \
  $'results[i] = h\n\t\tfreshOf[i] = 1\n\t\tpmu.Unlock()\n\t\tatomic.AddInt64(&blobCacheHits'
mut "K4 the top line carries the package" TestSealWriterSaveKindsNamesNoPackage save_kinds.go \
  'saveKindsTop\{kib: rs\[i\]\.bytes >> 10, kind: rs\[i\]\.kind\}' 'saveKindsTop{kib: rs[i].bytes >> 10, kind: rs[i].pkg}'
# K5: TwoPushes' second push is unchanged and writes no record since NWP-20270104-14, so RecordShape convicts the sum.
mut "K5 the sum is not added" TestSealWriterSaveKindsRecordShape save_kinds.go \
  'sumKiB\[k\] \+= p\.kib\[k\]' 'sumKiB[k] = p.kib[k]'
mut "K6 the shape check accepts any line" TestSealWriterSaveKindsRecordShape save_kinds.go \
  'func saveKindsLines\(text string\) \[\]string \{\n' \
  $'func saveKindsLines(text string) []string {\n\treturn strings.Split(strings.TrimSuffix(text, "\\n"), "\\n")\n'
mut "K7 the sign-in removal deleted" TestSealWriterSaveKindsSignInRemoval main.go \
  '\t\t// NWP-20270103-05: the departed session.s save-kinds records go, on the same rule\.\n\t\tremoveSaveKinds\(dest\)\n' '' \
  '\n\t// NWP-20270103-05: the departed session.s save-kinds records go, on the same rule\.\n\tremoveSaveKinds\(dest\)\n' $'\n'
mut "K8 a deferred chunk has no package" TestSealWriterSaveKindsDeferredApk incremental_seal.go \
  'dkind, dpkg := saveKindOf\(rel\), attrPkgForRel\(rel\)' 'dkind, dpkg := saveKindOf(rel), ""'
mut "K9 the share overflows" TestSealWriterSaveKindsLargeGroup save_kinds.go \
  '\thi, lo := bits\.Mul64[^\n]*\n\tq, _ := bits\.Div64[^\n]*\n\treturn int64\(q\)' $'\t_ = bits.Mul64\n\treturn span * w / sum'
mut "K10 a package's share is the sum of its rounded kind shares" TestSealWriterSaveKindsMixedKindShare save_kinds.go \
  'pf := pkgOf\(pkg\)\n\t\t\tpf\.bytes \+= b\n\t\t\tfor kind, w := range m \{\n\t\t\t\tpf\.kinds\[kind\] \+= skShare\(span, w, wsum\)' \
  $'pf := pkgOf(pkg)\n\t\t\tfor kind, w := range m {\n\t\t\t\tpf.bytes += skShare(span, w, wsum)\n\t\t\t\tpf.kinds[kind] += skShare(span, w, wsum)'
# NWP-20270104-13: the "other" kind split by folder shape (saveOtherOf, the record's third line).
mut "O1 webcache matched by prefix (Cachex counts)" TestSealWriterSaveKindsOtherOf save_kinds.go \
  'if saveWebCacheDirs\[c\] \{' 'if func() bool { for d := range saveWebCacheDirs { if strings.HasPrefix(c, d) { return true } }; return false }() {'
mut "O2 the webcache rule checked after app_webview" TestSealWriterSaveKindsOtherOf save_kinds.go \
  '\tparts := strings\.Split\(filepath\.ToSlash\(rel\), "/"\)\n\tat := 1' \
  $'\tif next == "app_webview" {\n\t\treturn "app_webview"\n\t}\n\tparts := strings.Split(filepath.ToSlash(rel), "/")\n\tat := 1'
mut "O3 app_webview folded into app_other" TestSealWriterSaveKindsOtherOf save_kinds.go \
  '\tcase "app_webview":\n\t\treturn "app_webview"\n' ''
mut "O4 the large-file call removed" TestSealWriterSaveKindsOtherWalk incremental_seal.go \
  '\n\t{6}acct\.ownOther\(i, rel\) // NWP-20270104-13\n' $'\n'
mut "O5 the group weights not split" TestSealWriterSaveKindsOtherWalk save_kinds.go \
  '\t\tgs\.others\[saveOtherOf\(rel\)\] \+= n\n' ''
mut "O6 the other sum not carried" TestSealWriterSaveKindsOtherWalk save_kinds.go \
  'oSumKiB\[w\] \+= p\.other\[w\]' 'oSumKiB[w] = p.other[w]'
mut "O7 the shape check skips the other line" TestSealWriterSaveKindsOtherShape save_kinds.go \
  '!saveKindsOtherRe\.MatchString\(lines\[2\]\)' 'false'
mut "O8 the folder's own name written in place of app_other" TestSealWriterSaveKindsOtherNamesNothing save_kinds.go \
  '\treturn "app_other"\n\}' $'\treturn next\n}' \
  'for _, w := range saveOtherWords \{\n\t\tout = append\(out, fmt\.Sprintf\("%s=%d", w, m\[w\]\)\)' \
  $'ks := []string{}\n\tfor k := range m {\n\t\tks = append(ks, k)\n\t}\n\tsort.Strings(ks)\n\tfor _, w := range ks {\n\t\tout = append(out, fmt.Sprintf("%s=%d", w, m[w]))'
# NWP-20270104-14: the day summary's kinds field (day_summary.go), the unchanged-scope guard and the sign-out removal.
mut "D1 kinds summed from every record, older ones included" TestSealWriterSaveKindsDaySummaryLine day_summary.go \
  'if st\.ModTime\(\)\.Before\(t0\) \{ // an earlier run.s record\n\t\t\tcontinue\n\t\t\}\n' $'_ = st\n'
mut "D2 an unreadable record of this run skipped, not -" TestSealWriterSaveKindsDaySummaryLine day_summary.go \
  'lines, _ := saveKindsRead\(p\)\n\t\tif lines == nil \{\n\t\t\treturn "-"' $'lines, _ := saveKindsRead(p)\n\t\tif lines == nil {\n\t\t\tcontinue'
mut "D3 the save regex accepts kinds without kib" TestSealWriterSaveKindsDaySummaryShape day_summary.go \
  '\( kib=\(\[0-9\]\{1,15\}\|-\)\( kinds=\(-\|\[0-9\]\{1,15\}\(,\[0-9\]\{1,15\}\)\{6\}\)\)\?\)\?\$' \
  '( kib=([0-9]{1,15}|-))?( kinds=(-|[0-9]{1,15}(,[0-9]{1,15}){6}))?$'
mut "D4 the save regex accepts any digit count in kinds" TestSealWriterSaveKindsDaySummaryShape day_summary.go \
  'kinds=\(-\|\[0-9\]\{1,15\}\(,\[0-9\]\{1,15\}\)\{6\}\)' 'kinds=(-|[0-9]+(,[0-9]+){6})'
mut "D5 the nil/zero guard removed" "TestSealWriterSaveKindsUnchangedNoRecord TestSealWriterSaveKindsTwoPushes" save_kinds.go \
  '\tif !saveKindsAttributed\(p\) \{ // NWP-20270104-14[^\n]*\n\t\treturn\n\t\}\n' ''
mut "D6 the sign-out removal deleted" TestSealWriterSaveKindsSignOutRemoval main.go \
  '\t+// NWP-20270104-14: and its save-kinds records[^\n]*\n\t+// A refused or failed sign-out[^\n]*\n\t+removeSaveKinds\(dest\)\n' ''
mut "D7 the sign-out removal moved to the top of handleLogout" TestSealWriterSaveKindsSignOutRemoval main.go \
  '\t+// NWP-20270104-14: and its save-kinds records[^\n]*\n\t+// A refused or failed sign-out[^\n]*\n\t+removeSaveKinds\(dest\)\n' '' \
  'func handleLogout\(conn net\.Conn, dest string\) \{\n' $'func handleLogout(conn net.Conn, dest string) {\n\tremoveSaveKinds(dest)\n'
[ "$fails" -eq 0 ] && echo "== all 35 mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
