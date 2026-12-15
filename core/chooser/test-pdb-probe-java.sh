#!/usr/bin/env bash
# test-pdb-probe-java.sh [--mutate] -- NWP-20261205-20: the debug-only persistent-data-block probe
# (docs/fleet-lock-design.md section 7, checks 7 and 4; backlog section G "The persistent data block has never been
# proven readable + writable from the chooser"), and NWP-20261227-28: its Ed25519 check (section 7 check 10; backlog
# section G "Check 10 of docs/fleet-lock-design.md section 7 is unmeasured: whether Ed25519 verifies on the built
# image"), and NWP-20261230-09: its owner KDF check (docs/owner-claim-spec.md section 8 check L4; backlog section B
# "The owner slot's KDF iteration count is unmeasured on hardware (owner-claim-spec section 8 check L4), so arming
# cannot freeze KDF_ITERS").
#
# WHY. write() replaces the whole persistent data block, where the fleet enrolment record will live, so the probe must
# do nothing on a user build and must never overwrite data it did not write. PdbProbeReceiver refuses unless
# ro.debuggable is exactly "1", is not exported and has no intent-filter, and writes only PdbProbe.MARKER over an empty
# block or over the marker. Its lines carry sizes and codes, never the block's bytes. The Endospore framework overlay
# names the chooser in config_persistentDataPackageName, without which every read and write is refused.
#
# WHAT RUNS. PdbProbe (pure Java) is compiled with tests/pdb-probe/PdbProbeCases.java, OwnerSlot.java and
# PdbContainer.java (OwnerSlot's one dependency) and RUN: (A1/A2) only "1" is debuggable; (O1/O2) only "write" writes;
# (M1) the marker's bytes; (R1/R2) marker() only for exactly the marker;
# (W1/W2) mayWrite only over empty or the marker, never null or other data; (N1) readLen's three cases; (L1) every line
# is fixed tokens and digits in three default locales, the Ed25519 line for each of its six codes too; (E1) an error
# line keeps letters and digits of the class name; (D1) RFC 8032 section 7.1 TEST 1 verifies (ok) and the arguments
# stay unchanged; (D2) an unknown algorithm is noalg; (D3) a 31-byte key is nokey and a changed signature byte is
# reject; (D4) ed25519Once() gives the same code and all-digit ms twice, and a caller cannot change the cache; (D5) a
# provider that throws SignatureException on the flipped copy, or in update, is err, never ok or reject; (K1) a python3
# oracle, built here from docs/owner-identity-spec.md section 2.2 (hashlib.pbkdf2_hmac, then hmac) and never from the
# Java, equals KDF_EXPECTED, and kdfCheck(KDF_ITERS_CANDIDATE, KDF_EXPECTED) is ok; (K2) 599,999 iterations and a
# changed expected byte are mismatch, 0 iterations is err; (K3) kdfOnce() gives the same code and all-digit ms twice,
# and a caller cannot change the cache; (K4) KDF_ITERS_CANDIDATE is 600000 and at most OwnerSlot.MAX_KDF_ITERS.
# Pins on comment-stripped sources: (P1) the allowed( guard is onReceive's first statement and precedes every
# getSystemService, getStringExtra, new Thread, read( and write( in the file, and nothing calls goAsync or holds a
# PendingResult; (P2) the manifest receiver is exported="false" with no intent-filter; (P3) READ_OEM_UNLOCK_STATE is
# declared; (P4) the file has exactly one write( call, its argument is PdbProbe.MARKER, and a
# `if (!PdbProbe.mayWrite(data))` that returns comes before it; (P5) the overlay names com.nowhere.chooser in
# config_persistentDataPackageName; (P6) the receiver never turns bytes into text (new String(, Arrays.toString,
# HexFormat, Base64); (P7) ChooserActivity.gateReportJson calls PdbProbe.ed25519Once() and puts fleet_ed25519 and
# fleet_ed25519_ms, in that order, after GateBarsEvidence.put(this, st); (P8) probe() logs PdbProbe.ed25519Line before
# its getSystemService call; (P9) gateReportJson calls PdbProbe.kdfOnce() and puts owner_kdf then owner_kdf_ms, after
# the fleet_ed25519_ms put.
#
# What this does NOT prove: that the overlay reaches system_server, that the service find is allowed, or that read and
# write round-trip on a phone. That is the device run in PdbProbe's header, on lynx and husky userdebug. Nor that
# Ed25519 verifies on the built image: D1 runs on this JDK, and the answer for the phone is a gate issue report from a
# user build (fleet_ed25519). Nor the KDF's time on a phone: K3's ms is this JDK's, and L4's answer is a gate issue
# report from a user build on lynx and stallion (owner_kdf, owner_kdf_ms). The full `m NowhereChooser` build covers PdbProbeReceiver and ChooserActivity themselves.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS (exit 2), like the other javac suites.
#
#   bash test-pdb-probe-java.sh              # the cases and the pins
#   bash test-pdb-probe-java.sh --mutate     # ... plus mutants that must each CONVICT the suite
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/src/com/nowhere/chooser"
MUTATE=0
for a in "$@"; do
  case "$a" in --mutate) MUTATE=1 ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac
done

VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-pdb-probe-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -version 2>&1 | sed 's/^/using /'

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

SP="$SRC/PdbProbe.java"; RC="$SRC/PdbProbeReceiver.java"; MAN="$HERE/AndroidManifest.xml"
OVL="$HERE/../../editions/endospore/vendor/rro/NowhereFrameworkOverlay/res/values/config.xml"
CA="$SRC/ChooserActivity.java"
CASES="$HERE/tests/pdb-probe/PdbProbeCases.java"
OS="$SRC/OwnerSlot.java"; PC="$SRC/PdbContainer.java"

# K1's oracle: TAG_U (docs/owner-identity-spec.md section 2.2) of PdbProbe's fixed public inputs at 600,000, from python3.
ORACLE=$(python3 -c '
import hashlib, hmac
code = b"0123456789ABCDEF"; salt = bytes(range(0x00, 0x10)); dpub = bytes(range(0x10, 0x20))
k = hashlib.pbkdf2_hmac("sha256", code, salt, 600000, 32)
print(hmac.new(k, b"nwid/v1/U|" + dpub.hex().encode("ascii"), hashlib.sha256).hexdigest())') || {
  echo "test-pdb-probe-java: FAIL -- the python3 oracle did not run" >&2; exit 2; }

cases() { # cases <PdbProbe.java> [quiet]: 0 pass, 1 a case failed (or a file is missing), 2 did not compile
  local sp=$1 quiet=${2:-} cls out rc=0
  if [ ! -f "$sp" ] || [ ! -f "$CASES" ] || [ ! -f "$OS" ] || [ ! -f "$PC" ]; then
    [ -z "$quiet" ] && echo "FAIL A1-K4 $sp, $CASES, $OS or $PC is missing"
    return 1
  fi
  cls=$(mktemp -d -p "$W") || return 2
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$cls" "$sp" "$OS" "$PC" "$CASES" 2>&1); then
    [ -z "$quiet" ] && printf '%s\n' "$out"
    rm -rf "$cls"; return 2
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.PdbProbeCases "$ORACLE" 2>&1) || rc=$?
  [ -z "$quiet" ] && printf '%s\n' "$out"
  rm -rf "$cls"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

pins() { # pins <PdbProbeReceiver.java> <AndroidManifest.xml> <overlay config.xml> <ChooserActivity.java>: 0 hold, 1 failed, 2 extract
  python3 - "$1" "$2" "$3" "$4" <<'PY'
import io, os, re, sys
rc_path, man_path, ovl_path, ca_path = sys.argv[1:5]

def strip(s):
    """Drop // and /* */ comments; string and char literals are kept."""
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c == '"' or c == "'":
            j = i + 1
            while j < n and s[j] != c:
                j += 2 if s[j] == '\\' else 1
            out.append(s[i:j + 1]); i = j + 1
        elif s.startswith('//', i):
            j = s.find('\n', i); i = n if j < 0 else j
        elif s.startswith('/*', i):
            j = s.find('*/', i + 2); i = n if j < 0 else j + 2
        else:
            out.append(c); i += 1
    return ''.join(out)

def skip_lit(s, i):
    c = s[i]
    if c != '"' and c != "'":
        return i
    j = i + 1
    while j < len(s) and s[j] != c:
        j += 2 if s[j] == '\\' else 1
    return j + 1

def block(s, at):
    """(start, end) of the brace block that opens at the first '{' at or after `at`; literals are skipped."""
    k = at
    while k < len(s) and s[k] != '{':
        nk = skip_lit(s, k)
        k = nk if nk != k else k + 1
    if k >= len(s):
        return None
    j, d = k, 0
    while k < len(s):
        nk = skip_lit(s, k)
        if nk != k:
            k = nk; continue
        if s[k] == '{': d += 1
        elif s[k] == '}':
            d -= 1
            if d == 0: return j, k + 1
        k += 1
    return None

bad = []

# P1, P4, P6: the receiver
if not os.path.isfile(rc_path):
    for p in ('P1', 'P4', 'P6'):
        bad.append('%s %s is missing' % (p, rc_path))
else:
    src = strip(io.open(rc_path, encoding='utf-8').read())
    SIG = 'public void onReceive(Context ctx, Intent intent)'
    GUARD = 'if (!PdbProbe.allowed(sysProp("ro.debuggable", "0"))) { Log.i(PdbProbe.TAG, PdbProbe.REFUSED); return; }'
    at = src.find(SIG)
    b = block(src, at + len(SIG)) if at >= 0 else None
    if b is None:
        print("EXTRACTION FAILED: no '%s' body" % SIG); sys.exit(2)
    body = src[b[0] + 1:b[1]]
    if not ' '.join(body.split()).startswith(' '.join(GUARD.split())):
        bad.append('P1 onReceive does not open with `%s`' % GUARD)
    g = src.find(GUARD, b[0])
    if g < 0:
        bad.append('P1 the guard is missing')
    else:
        for tok in ('getSystemService', 'getStringExtra', 'new Thread', '.read(', '.write('):
            first = src.find(tok)
            if first < 0:
                bad.append('P1 the receiver never calls %s' % tok)
            elif first < g:
                bad.append('P1 %s comes before the ro.debuggable guard' % tok)
    for tok in ('goAsync', 'PendingResult'):
        if tok in src:
            bad.append('P1 the receiver names %s: the run must hold no broadcast result' % tok)
    writes = [m for m in re.finditer(r'\.write\(', src)]
    if len(writes) != 1:
        bad.append('P4 %d .write( calls in the receiver, want exactly 1' % len(writes))
    else:
        w = writes[0].start()
        if not src.startswith('.write(PdbProbe.MARKER)', w):
            bad.append('P4 the write\'s argument is not PdbProbe.MARKER')
        mw = re.search(r'if \(!PdbProbe\.mayWrite\(data\)\) \{\s*log\(PdbProbe\.SKIPPED\);\s*return;\s*\}', src)
        if mw is None:
            bad.append('P4 no `if (!PdbProbe.mayWrite(data)) { log(PdbProbe.SKIPPED); return; }`')
        elif mw.start() > w:
            bad.append('P4 the mayWrite check comes after the write')
    for tok in ('new String(', 'Arrays.toString', 'HexFormat', 'Base64'):
        if tok in src:
            bad.append('P6 the receiver names %s: the block\'s bytes must never become text' % tok)
    PSIG = 'private static void probe(Context app, boolean write)'
    pat = src.find(PSIG)
    pb = block(src, pat + len(PSIG)) if pat >= 0 else None
    if pb is None:
        print("EXTRACTION FAILED: no '%s' body" % PSIG); sys.exit(2)
    pbody = src[pb[0] + 1:pb[1]]
    el = pbody.find('log(PdbProbe.ed25519Line(')
    gs = pbody.find('getSystemService')
    if el < 0:
        bad.append('P8 probe() does not log PdbProbe.ed25519Line')
    elif gs < 0 or el > gs:
        bad.append('P8 probe() logs PdbProbe.ed25519Line after getSystemService')

# P7: the gate issue report carries the Ed25519 code and time
if not os.path.isfile(ca_path):
    bad.append('P7 %s is missing' % ca_path)
else:
    ca = strip(io.open(ca_path, encoding='utf-8').read())
    GSIG = 'private String gateReportJson('
    gat = ca.find(GSIG)
    gb = block(ca, gat + len(GSIG)) if gat >= 0 else None
    if gb is None:
        print("EXTRACTION FAILED: no '%s' body" % GSIG); sys.exit(2)
    gbody = ca[gb[0] + 1:gb[1]]
    seq = ['GateBarsEvidence.put(this, st);', 'String[] ed = PdbProbe.ed25519Once();',
           'st.put("fleet_ed25519", ed[0]);', 'st.put("fleet_ed25519_ms", ed[1]);']
    pos = -1
    for t in seq:
        if gbody.count(t) != 1:
            bad.append('P7 gateReportJson holds `%s` %d times, want 1' % (t, gbody.count(t))); break
        at = gbody.find(t)
        if at < pos:
            bad.append('P7 `%s` is out of order in gateReportJson' % t); break
        pos = at
    # P9: then the owner KDF code and time, after the fleet_ed25519_ms put
    seq9 = ['st.put("fleet_ed25519_ms", ed[1]);', 'String[] kdf = PdbProbe.kdfOnce();',
            'st.put("owner_kdf", kdf[0]);', 'st.put("owner_kdf_ms", kdf[1]);']
    pos = -1
    for t in seq9:
        if gbody.count(t) != 1:
            bad.append('P9 gateReportJson holds `%s` %d times, want 1' % (t, gbody.count(t))); break
        at = gbody.find(t)
        if at < pos:
            bad.append('P9 `%s` is out of order in gateReportJson' % t); break
        pos = at

# P2, P3: the manifest
man = re.sub(r'<!--.*?-->', '', io.open(man_path, encoding='utf-8').read(), flags=re.S)
els = list(re.finditer(r'<receiver\b[^>]*?android:name="\.PdbProbeReceiver"[^>]*?(/?)>', man, flags=re.S))
if len(els) != 1:
    bad.append('P2 %d .PdbProbeReceiver receivers in the manifest, want 1' % len(els))
else:
    e = els[0]
    if 'android:exported="false"' not in e.group(0):
        bad.append('P2 the receiver is not android:exported="false"')
    if e.group(1) != '/':
        end = man.find('</receiver>', e.end())
        inner = man[e.end():end if end >= 0 else len(man)]
        if '<intent-filter' in inner:
            bad.append('P2 the receiver has an intent-filter')
if not re.search(r'<uses-permission\s+android:name="android\.permission\.READ_OEM_UNLOCK_STATE"\s*/>', man):
    bad.append('P3 no <uses-permission> for android.permission.READ_OEM_UNLOCK_STATE')

# P5: the overlay
if not os.path.isfile(ovl_path):
    bad.append('P5 %s is missing' % ovl_path)
else:
    ovl = re.sub(r'<!--.*?-->', '', io.open(ovl_path, encoding='utf-8').read(), flags=re.S)
    vals = re.findall(r'<string\s+name="config_persistentDataPackageName"[^>]*>([^<]*)</string>', ovl)
    if vals != ['com.nowhere.chooser']:
        bad.append('P5 config_persistentDataPackageName is %r, want [\'com.nowhere.chooser\']' % (vals,))

for x in bad: print('PIN FAILED: ' + x)
if not bad: print('ok P1-P6 the guard comes first, the receiver is unexported with no intent-filter, '
                  'READ_OEM_UNLOCK_STATE is declared, the one write is the marker behind mayWrite, the overlay '
                  'names the chooser, and no bytes become text; P7-P8 the gate report carries fleet_ed25519 and '
                  'fleet_ed25519_ms after GateBarsEvidence, and probe() logs the Ed25519 line before getSystemService; '
                  'P9 the gate report carries owner_kdf and owner_kdf_ms after fleet_ed25519_ms')
sys.exit(1 if bad else 0)
PY
}

suite() { # suite <PdbProbe.java> <PdbProbeReceiver.java> <AndroidManifest.xml> <config.xml> <ChooserActivity.java> [quiet]
  local sp=$1 rc=$2 man=$3 ovl=$4 ca=$5 quiet=${6:-} crc=0 prc=0 pout
  cases "$sp" "$quiet" || crc=$?
  [ "$crc" -eq 2 ] && return 2
  pout=$(pins "$rc" "$man" "$ovl" "$ca" 2>&1) || prc=$?
  [ -z "$quiet" ] && [ -n "$pout" ] && printf '%s\n' "$pout"
  [ "$prc" -eq 2 ] && return 2
  if [ "$crc" -ne 0 ] || [ "$prc" -ne 0 ]; then return 1; fi
  return 0
}

suite "$SP" "$RC" "$MAN" "$OVL" "$CA"; rc=$?
if [ "$rc" -ne 0 ]; then echo "test-pdb-probe-java: FAIL (rc $rc)"; exit 1; fi
echo "test-pdb-probe-java: cases and pins pass"
[ "$MUTATE" -eq 1 ] || exit 0

fails=0
mutant() { # mutant <name> <which: sp|rc|man|ovl|ca> <python-regex> <replacement> [want: convicted|survives]
  local name=$1 which=$2 pat=$3 rep=$4 want=${5:-convicted} d src orig msp mrc mman movl mca rc=0
  d=$(mktemp -d -p "$W") || { fails=$((fails + 1)); return; }
  msp="$d/PdbProbe.java"; mrc="$d/PdbProbeReceiver.java"; mman="$d/AndroidManifest.xml"; movl="$d/config.xml"
  mca="$d/ChooserActivity.java"
  cp "$SP" "$msp"; cp "$RC" "$mrc"; cp "$MAN" "$mman"; cp "$OVL" "$movl"; cp "$CA" "$mca"
  case "$which" in
    sp) src=$msp; orig=$SP ;;
    rc) src=$mrc; orig=$RC ;;
    man) src=$mman; orig=$MAN ;;
    ovl) src=$movl; orig=$OVL ;;
    ca) src=$mca; orig=$CA ;;
    *) echo "  $name: ⚠ unknown file '$which'"; fails=$((fails + 1)); rm -rf "$d"; return ;;
  esac
  python3 - "$src" "$pat" "$rep" <<'PY'
import io, re, sys
p, pat, rep = sys.argv[1:4]
s = io.open(p, encoding='utf-8').read()
io.open(p, 'w', encoding='utf-8').write(re.sub(pat, rep, s, count=1, flags=re.S))
PY
  if cmp -s "$src" "$orig"; then
    echo "  $name: ⚠ NOT APPLIED"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  suite "$msp" "$mrc" "$mman" "$movl" "$mca" quiet; rc=$?
  if [ "$want" = survives ]; then
    if [ "$rc" -eq 0 ]; then echo "  $name: survives (control)"
    else echo "  $name: ⚠ the control FAILED the suite (rc $rc)"; fails=$((fails + 1)); fi
  elif [ "$rc" -eq 1 ]; then echo "  $name: convicted"
  elif [ "$rc" -eq 0 ]; then echo "  $name: ⚠ SURVIVED"; fails=$((fails + 1))
  else echo "  $name: ⚠ DID NOT COMPILE/EXTRACT"; fails=$((fails + 1)); fi
  rm -rf "$d"
}

G='if \(!PdbProbe\.allowed\(sysProp\("ro\.debuggable", "0"\)\)\) \{ Log\.i\(PdbProbe\.TAG, PdbProbe\.REFUSED\); return; \}\n\s*'
MW='if \(!PdbProbe\.mayWrite\(data\)\) \{\s*log\(PdbProbe\.SKIPPED\);\s*return;\s*\}'
echo "mutants:"
mutant "X1 allowed accepts any non-empty value (A2)" sp 'return "1"\.equals\(debuggable\);' 'return debuggable != null && !debuggable.isEmpty();'
mutant "X2 the guard removed (P1)" rc "$G" ''
mutant "X3 the guard moved after the thread starts (P1)" rc "$G(.*?t\.start\(\);)" '\1 if (!PdbProbe.allowed(sysProp("ro.debuggable", "0"))) { Log.i(PdbProbe.TAG, PdbProbe.REFUSED); return; }'
mutant "X4 the receiver exported (P2)" man '(android:name="\.PdbProbeReceiver" android:exported=)"false"' '\1"true"'
mutant "X5 an intent-filter added (P2)" man '(<receiver android:name="\.PdbProbeReceiver" android:exported="false")/>' '\1><intent-filter><action android:name="com.nowhere.chooser.PDB"/></intent-filter></receiver>'
mutant "X6 READ_OEM_UNLOCK_STATE dropped (P3)" man '\s*<uses-permission android:name="android\.permission\.READ_OEM_UNLOCK_STATE"/>' ''
mutant "X7 the mayWrite check removed (P4)" rc "$MW" ''
mutant "X8 mayWrite allows any readable block (W2)" sp 'return current != null && \(current\.length == 0 \|\| Arrays\.equals\(current, MARKER\)\);' 'return current != null;'
mutant "X9 the write carries other bytes (P4)" rc 'pdb\.write\(PdbProbe\.MARKER\)' 'pdb.write(new byte[0])'
mutant "X10 the overlay names another package (P5)" ovl '>com\.nowhere\.chooser<' '>com.android.settings<'
mutant "X11 the read's bytes are logged (P6)" rc '(log\(PdbProbe\.readLine\()' 'if (data != null) log(new String(data)); \1'
mutant "X12 marker() is true for a prefix (R2)" sp 'return data != null && Arrays\.equals\(data, MARKER\) \? 1 : 0;' 'return data != null && data.length > 0 && MARKER[0] == data[0] ? 1 : 0;'
mutant "X13 wantsWrite ignores case (O2)" sp 'return "write"\.equals\(op\);' 'return "write".equalsIgnoreCase(op);'
mutant "X14 ed25519Check returns ok without verifying (D2)" sp '(KeyFactory kf = KeyFactory\.getInstance\(alg\);)' 'if (alg != null) return "ok"; \1'
mutant "X15 the flipped-signature test inverted (D1)" sp 'if \(ed25519Verify\(alg, key, flipped\)\) return "forged";' 'if (!ed25519Verify(alg, key, flipped)) return "forged";'
mutant "X16 NoSuchAlgorithmException mapped to err (D2)" sp 'catch \(NoSuchAlgorithmException e\) \{\s*return "noalg";' 'catch (NoSuchAlgorithmException e) { return "err";'
mutant "X17 a short key mapped to err (D3)" sp 'catch \(InvalidKeySpecException \| InvalidKeyException e\) \{\s*return "nokey";' 'catch (InvalidKeySpecException | InvalidKeyException e) { return "err";'
mutant "X18 the fleet_ed25519 put dropped (P7)" ca '\s*st\.put\("fleet_ed25519", ed\[0\]\);' ''
mutant "X19 the fleet_ed25519_ms put dropped (P7)" ca '\s*st\.put\("fleet_ed25519_ms", ed\[1\]\);' ''
mutant "X20 the receiver's Ed25519 line removed (P8)" rc '\s*log\(PdbProbe\.ed25519Line\(PdbProbe\.ed25519Once\(\)\[0\], PdbProbe\.ed25519Once\(\)\[1\]\)\);' ''
mutant "X21 the line carries the provider's name (L1)" sp '"pdb: ed25519=%s ms=%s", code, ms\)' '"pdb: ed25519=%s ms=%s provider=%s", code, ms, java.security.Security.getProviders()[0].getName())'
mutant "X22 a SignatureException read as a failed verify (D5)" sp '(\s*)s\.update\(new byte\[0\]\);\s*return s\.verify\(sig\);' '\1try { s.update(new byte[0]); return s.verify(sig); } catch (SignatureException e) { return false; }'
mutant "X-K1 KDF_ITERS_CANDIDATE is 1000 (K1, K4)" sp 'static final int KDF_ITERS_CANDIDATE = 600000;' 'static final int KDF_ITERS_CANDIDATE = 1000;'
mutant "X-K2 kdfCheck returns ok without comparing (K2)" sp '(byte\[\] tag = OwnerSlot\.tagU\([^;]*\);)' '\1 if (tag != null) return "ok";'
mutant "X-K3 kdfOnce returns the cached array (K3)" sp 'return kdf\.clone\(\);' 'return kdf;'
mutant "X-K4 the owner_kdf put dropped (P9)" ca '\s*st\.put\("owner_kdf", kdf\[0\]\);' ''
mutant "X-K5 the owner_kdf_ms put dropped (P9)" ca '\s*st\.put\("owner_kdf_ms", kdf\[1\]\);' ''
mutant "X-K6 a mismatch reported as ok: only the length is compared (K2)" sp 'return Arrays\.equals\(tag, expected\) \?' 'return tag.length == expected.length ?'
mutant "C0 a comment edit (control)" rc '(\* NWP-20261205-20: the debug-only persistent-data-block probe verb)' '\1 (control edit)' survives

if [ "$fails" -ne 0 ]; then echo "test-pdb-probe-java: FAIL -- $fails mutant(s) not convicted"; exit 1; fi
echo "test-pdb-probe-java: all mutants convicted, the control survives"
