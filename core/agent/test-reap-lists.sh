#!/usr/bin/env bash
# test-reap-lists.sh [--mutate] -- runs the reap's file-name-list cases (reap_lists_test.go; NWP-20261129-19, h59 #11):
# CLEAN-STORAGE with no session live or parked removes a departed session's plaintext lists and (NWP-20261201-35, h60
# #8) its content and group caches, sealcount and mnochange from the state tmpfs.
# NWP-20270107-27: it also runs the clean-up that BOOT-SWEEP finishes after an Android restart (clean_storage_test.go)
# and the offline sign-in's removal of the credentials file that clean-up reads (offline_session_test.go), M15 to M22.
# NWP-20270108-19: the same clean-up removes .session, .sessionpin and .sessionpin.tmp (P1 to P6), M23 to M28.
# NWP-20261224-64: the media service's state files (media_state_end_test.go): the same clean-up, BOOT-SWEEP and both
# sign-ins remove them, and a live, parked or saving session keeps them, M29 to M44.
# --mutate re-runs them against a COPY of the package with each rule broken in turn; the tree is never touched. Each
# mutant must be CONVICTED by a real `--- FAIL`; one that fails to apply or to compile is a failure.
set -uo pipefail
cd "$(dirname "$0")"
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W" GOTMPDIR="$W"
. ./suite-report.sh
RUN=(go test -count=1 -timeout 300s -run 'TestReapLists|TestBootSweepFinishes|TestHandleRoamInOffline|TestMediaStateEnd' -v .)

out=$("${RUN[@]}" 2>&1); rc=$?
report_plain_run "$rc" "$out" || exit 1
[ "${1:-}" = --mutate ] || exit 0

fails=0
mut() { # mut <label> <file> <python expression over s that returns the mutated text, or None when it does not apply>
  local label=$1 file=$2 expr=$3 P res mrc
  P=$(mktemp -d -p "$W") || { fails=$((fails+1)); return; }
  cp -a . "$P/agent" && rm -f "$P"/agent/*.orig
  if ! (cd "$P/agent" && python3 - "$file" "$expr" <<'PY'
import re, sys
p, expr = sys.argv[1:3]
s = open(p).read()
n = eval(expr)
if n is None or n == s: sys.exit(1)
open(p, 'w').write(n)
PY
  ); then echo "  INERT     $label -- the mutation did not apply"; fails=$((fails+1)); rm -rf "$P"; return; fi
  res=$(cd "$P/agent" && "${RUN[@]}" 2>&1); mrc=$?
  score_mutant "$label" "$mrc" "$res" || fails=$((fails+1))
  rm -rf "$P"
}
one() { echo "(lambda r: r[0] if r[1] == 1 else None)(re.subn($1, $2, s, count=1))"; }
mut "M1 the call removed" clean_storage.go \
  "$(one "r'\t\treapSessionLists\(dest\)[^\n]*\n'" "''")"
mut "M2 the marker check removed" reap_lists.go \
  "$(one "r'\tif _, _, _, state := readRoamSessionState\(dest\); state != roamSessionAbsent \{\n[^\n]*\n\t\}\n'" "''")"
mut "M3 the .coldlock check removed" reap_lists.go \
  "$(one "r'\tif _, err := os\.Lstat\(filepath\.Join\(dest, \"\.coldlock\"\)\); [^\n]*\n[^\n]*\n\t\}\n'" "''")"
scoped() { echo "(lambda m: (lambda r: s[:m.start()] + r[0] + s[m.end():] if r[1] == $2 else None)(re.subn(r'strings\.HasPrefix\(name,', 'strings.Contains(name,', m.group(0))) if m else None)(re.search(r'func $1\(.*?\n\}\n', s, re.S))"; }
mut "M4 isSessionFileList's prefix match as strings.Contains (L1: xscancache.1, xheal-handled-1, xapps-not-restored-1)" reap_lists.go \
  "$(scoped isSessionFileList 3)"
mut "M4b isSessionCache's prefix match as strings.Contains (L1: xcontentcache.1, xsealcount.1)" reap_lists.go \
  "$(scoped isSessionCache 1)"
mut "M5 directories removed too" reap_lists.go \
  "$(one "r'if !fi\.Mode\(\)\.IsRegular\(\) \{'" "'if !fi.Mode().IsRegular() && !fi.IsDir() {'")"
mut "M6 resetSealDeltaCaches dropped" reap_lists.go \
  "$(one "r'\tresetSealDeltaCaches\(\)[^\n]*\n'" "''")"
mut "M7 contentcache. dropped from isSessionCache (L1)" reap_lists.go \
  "$(one "r'\"contentcache\.\", '" "''")"
mut "M8 groupcache. dropped from isSessionCache (L1)" reap_lists.go \
  "$(one "r'\"groupcache\.\", '" "''")"
mut "M9 sealcount. dropped from isSessionCache (L1)" reap_lists.go \
  "$(one "r'\"sealcount\.\", '" "''")"
mut "M10 mnochange. dropped from isSessionCache (L1)" reap_lists.go \
  "$(one "r', \"mnochange\.\"'" "''")"
mut "M11 the contentCache reset removed (L9, L10)" reap_lists.go \
  "$(one "r'\tcontentCacheMu\.Lock\(\)\n\tcontentCache = nil\n\tcontentCacheLoadedTag = \"\"\n\tcontentCacheMu\.Unlock\(\)\n'" "''")"
mut "M12 the kept branch's early return dropped (L8, L2)" reap_lists.go \
  "$(one "r'\t\treturn 0, true\n'" "''")"
mut "M13 the IsRegular guard deleted (L1: groupcache.d, mnochange.link)" reap_lists.go \
  "$(one "r'(?s)fi, err := os\.Lstat\(p\)(.*?)\t\tif !fi\.Mode\(\)\.IsRegular\(\) \{\n\t\t\tcontinue\n\t\t\}\n'" "r'_, err := os.Lstat(p)\1'")"
mut "M14 apps-not-restored- dropped from isSessionFileList (L1)" reap_lists.go \
  "$(one "r' \|\|\n\t\tstrings\.HasPrefix\(name, \"apps-not-restored-\"\)'" "''")"
mut "M15 BOOT-SWEEP's call removed" main.go \
  "$(one "r'\t\tfinishCutOffReap\(dest\)\n'" "''")"
mut "M16 the call behind the bootsweep op" main.go \
  "$(one "r'(\t\tfinishCutOffReap\(dest\)\n)(\t\ttriggerRoamWorker\(dest, \"bootsweep\"[^\n]*\n)'" "r'\2\1'")"
mut "M17 the look for the user removed" clean_storage.go \
  "$(one "r'\tif !androidUserGone\(uid\) \{\n\t\treturn\n\t\}\n'" "''")"
mut "M18 the look at the queue removed" clean_storage.go \
  "$(one "r'\tif queued \{\n'" "'\tif queued && false {\n'")"
mut "M18a the queued switch not looked at" clean_storage.go \
  "$(one "r'uid == pendingSwitchUID \|\| '" "''")"
mut "M18b the queued removal not looked at" clean_storage.go \
  "$(one "r'uid == pendingReapUID \|\| '" "''")"
mut "M18c the queued lock not looked at" clean_storage.go \
  "$(one "r' \|\| uid == pendingLockUID'" "''")"
mut "M19 the count of the parts removed" clean_storage.go \
  "$(one "r'\tif len\(parts\) != 4 \{\n\t\treturn\n\t\}\n'" "''")"
mut "M20 the check of the id removed" clean_storage.go \
  "$(one "r'\tif !rerunReapUIDOK\(uid\) \{\n\t\treturn\n\t\}\n'" "''")"
mut "M21 x for late" clean_storage.go \
  "$(one "r'cleanStorage\(dest, uid, \"late\"\)'" "'cleanStorage(dest, uid, \"x\")'")"
mut "M22 the offline sign-in keeps the credentials file" main.go \
  "$(one "r'(removeWallet\(walletPathFor\(dest\)\)\n\tos\.Remove\(filepath\.Join\(dest, \"\.session\"\)\)[^\n]*\n(?:\t//[^\n]*\n)*)\tos\.Remove\(filepath\.Join\(dest, ksLogoffCredsFile\)\)\n'" "r'\1'")"
mut "M23 .sessionpin dropped from isSessionSecret (P1)" reap_lists.go \
  "$(one "r'case \"\.session\", \"\.sessionpin\", '" "'case \".session\", '")"
mut "M24 .sessionpin.tmp dropped from isSessionSecret (P1)" reap_lists.go \
  "$(one "r', \"\.sessionpin\.tmp\":'" "':'")"
mut "M25 .session dropped from isSessionSecret (P1)" reap_lists.go \
  "$(one "r'case \"\.session\", '" "'case '")"
mut "M26 a prefix match in place of the whole names (P1: .session.bak, .sessionpinx)" reap_lists.go \
  "$(one "r'secret := isSessionSecret\(e\.Name\(\)\)'" "'secret := isSessionSecret(e.Name()) || strings.HasPrefix(e.Name(), \".session\")'")"
mut "M27 the running save not looked at (P3)" reap_lists.go \
  "$(one "r'if secret && saveRunning \{'" "'if secret && saveRunning && false {'")"
mut "M28 a running save keeps the lists and caches too (P3)" reap_lists.go \
  "$(one "r'if secret && saveRunning \{'" "'if saveRunning {'")"
mut "M29 the clean-up leaves the media state (M1)" clean_storage.go \
  "$(one "r'\t\treapMediaState\(dest\)[^\n]*\n'" "''")"
mut "M30 the media state goes before the worker op, not behind it (M1)" clean_storage.go \
  "$(one "r'(?s)(\tout := triggerRoamWorker\(dest, \"cleanstorage\".*?)\t\treapMediaState\(dest\)[^\n]*\n'" "r'\treapMediaState(dest)\n\1'")"
mut "M31 the boot sweep leaves the media state (M3)" main.go \
  "$(one "r'\t\treapMediaState\(dest\)[^\n]*\n'" "''")"
mut "M32 the online sign-in leaves the media state (M4)" main.go \
  "$(one "r'\t\tsignInMediaState\(dest\)[^\n]*\n'" "''")"
mut "M33 the online sign-in takes it behind the marker (M7)" main.go \
  "$(one "r'(?s)\t\tsignInMediaState\(dest\)[^\n]*\n(.*?)(\t\tdropInPark\(dest\)[^\n]*\n)'" "r'\1\t\tsignInMediaState(dest)\n\2'")"
mut "M34 the offline sign-in leaves the media state (M6)" main.go \
  "$(one "r'\n\tsignInMediaState\(dest\)[^\n]*'" "''")"
mut "M35 the offline sign-in takes it before its first worker op (M6)" main.go \
  "$(one "r'(?s)(\ttriggerRoamWorker\(dest, \"btwipe\", \"x\", \"\", uid, \"\", nil\)\n\t// NWP-20270108-14.*?)\tsignInMediaState\(dest\)[^\n]*\n'" "r'\tsignInMediaState(dest)\n\1'")"
mut "M36 the offline sign-in does not stop an earlier mediad (M7)" main.go \
  "$(one "r'\tstopMediad\(dest\)\n(\ttriggerRoamWorker\(dest, \"btwipe\")'" "r'\1'")"
mut "M37 a live or parked session is not looked at (M2)" media_state_end.go \
  "$(one "r'saveRunning \|\| sessionLiveOrParked\(dest\)'" "'saveRunning'")"
mut "M38 the running save is not looked at (M2)" media_state_end.go \
  "$(one "r'saveRunning \|\| sessionLiveOrParked\(dest\)'" "'(saveRunning && false) || sessionLiveOrParked(dest)'")"
mut "M39 media.progress is not taken (M1)" media_state_end.go \
  "$(one "r'case mediaProgressFile, '" "'case '")"
mut "M40 media.heldapps is not taken (M1)" media_state_end.go \
  "$(one "r'mediaHeldAppsFile, '" "''")"
mut "M41 the staged copies are not taken (M1)" media_state_end.go \
  "$(one "r'switch strings\.TrimSuffix\(name, \"\.tmp\"\) \{'" "'switch name {'")"
mut "M42 the arriving session's media.restore-ok goes too (M4)" media_state_end.go \
  "$(one "r'case mediaProgressFile, '" "'case mediaRestoreOKFile, mediaProgressFile, '")"
mut "M43 links and directories go too (M1)" media_state_end.go \
  "$(one "r'err == nil && !fi\.Mode\(\)\.IsRegular\(\)'" "'err == nil && fi == nil'")"
mut "M44 a new media state name that nobody placed (M8)" media_server.go \
  "$(one "r'const mediaLandedFile = \"media\.landed\"'" "'const mediaLandedFile = \"media.landed\"\nconst mediaNewFile = \"media.newname\"'")"
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
