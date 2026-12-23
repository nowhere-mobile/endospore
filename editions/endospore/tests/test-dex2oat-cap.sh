#!/usr/bin/env bash
# test-dex2oat-cap.sh [--mutate] -- the Endospore install-time dex2oat cap (NWP-20261228-17) and its per-device
# little-core cpu-set (NWP-20270104-01).
#
# Backlog row "The Auto sweep and the after-gate restore run at full priority and make the phone hot and slow":
# Endospore images bake dalvik.vm.dex2oat-threads=2 as a product property in editions/endospore/endospore.mk. The
# boot-, background- and restore-dex2oat properties and every pm.dexopt property stay unset, and Diaspore is not
# changed. endospore.mk inherits vendor/endospore/dex2oat-$(TARGET_PRODUCT).mk, staged from the device tier
# (editions/endospore/devices/<dev>/vendor/dex2oat-<dev>.mk); lynx and husky set dalvik.vm.dex2oat-cpu-set=0,1,2,3
# (their little cores). Every check reads the make text with `#` comments stripped first, so a comment cannot satisfy
# a pin.
#
#   D1  endospore.mk holds exactly one non-comment dalvik.vm.dex2oat-threads, value 2, in a
#       PRODUCT_PRODUCT_PROPERTIES += block (continuation lines followed).
#   D2  no non-comment line of a text file under editions/ or core/vendor-common/ sets a dalvik.vm.boot-dex2oat-,
#       dalvik.vm.background-dex2oat-, dalvik.vm.restore-dex2oat- or pm.dexopt. property: as name=value, or as a
#       setprop / resetprop command. A file with a NUL byte in its first 8 KiB is binary and is skipped. Both
#       edition make files (endospore.mk, diaspore.mk) must be among the files read (coverage control).
#   D3  editions/diaspore/diaspore.mk sets no dalvik.vm.dex2oat- property.
#   D4  control: the same block parser finds ro.nowhere.brand=endospore in a PRODUCT_PRODUCT_PROPERTIES += block.
#   D5  endospore.mk holds exactly one $(call inherit-product-if-exists, vendor/endospore/dex2oat-$(TARGET_PRODUCT).mk)
#       and no dalvik.vm.dex2oat-cpu-set: the edition tier holds no CPU numbers.
#   D6  devices/lynx/vendor/dex2oat-lynx.mk and devices/husky/vendor/dex2oat-husky.mk exist, and the
#       PRODUCT_PRODUCT_PROPERTIES += blocks of each are exactly ['dalvik.vm.dex2oat-cpu-set=0,1,2,3'].
#   D7  every editions/endospore/devices/*/vendor/dex2oat-*.mk is named dex2oat-<its own device dir>.mk, makes no
#       assignment but PRODUCT_PRODUCT_PROPERTIES +=, and sets no property but dalvik.vm.dex2oat-cpu-set, as a list of
#       CPU numbers (N or N,N,...).
#
# --mutate: each mutant edits a copy of one file (endospore.mk, diaspore.mk, core/vendor-common/etc/nowhere.rc,
# dex2oat-lynx.mk or dex2oat-husky.mk),
# is refused if the edit changed nothing, and must be CONVICTED by the check named beside it:
#   X1 value 4 (D1)  X2 line removed (D1)  X3 block is PRODUCT_VENDOR_PROPERTIES (D1)  X4 line commented out (D1)
#   X5 background-dex2oat-threads=2 added beside it (D2)  X6 pm.dexopt.install=verify added (D2)
#   X7 the threads line added to diaspore.mk (D3)  X8 a restore-dex2oat setprop under a nowhere.rc trigger (D2)
#   X9 lynx's value 0-7 (D6)  X10 husky's value 4,5,6,7 (D6)  X11 the inherit line removed (D5)
#   X12 $(TARGET_PRODUCT) replaced by $(TARGET_DEVICE) in the inherit (D5)  X13 the cpu-set added to endospore.mk's
#   threads block (D5)  X14 background-dex2oat-cpu-set added to dex2oat-lynx.mk (D2)
#   X15 a second property added to dex2oat-husky.mk (D6)
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
SELF_REL=editions/endospore/tests/test-dex2oat-cap.sh

MODE=plain
case "${1:-}" in
  "") ;;
  --mutate) MODE=mutate ;;
  *) echo "usage: $0 [--mutate]" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "usage: $0 [--mutate]" >&2; exit 2; }

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 is required" >&2; exit 2; }

CHECK="$W/check.py"
cat > "$CHECK" <<'PY'
import os, re, sys

root = sys.argv[1]
self_rel = sys.argv[2]
overrides = {}
for arg in sys.argv[3:]:
    rel, _, path = arg.partition("=")
    overrides[rel] = path

ENDO = "editions/endospore/endospore.mk"
DIAS = "editions/diaspore/diaspore.mk"
fails = []

def path_of(rel):
    return overrides.get(rel, os.path.join(root, rel))

def read_text(rel):
    with open(path_of(rel), "rb") as f:
        data = f.read()
    return data.decode("utf-8", errors="replace")

def strip_comments(text):
    return "\n".join(line.split("#", 1)[0] for line in text.split("\n"))

def logical_lines(text):
    # Make continuation: a line ending in a backslash joins the next one.
    out, cur = [], ""
    for line in strip_comments(text).split("\n"):
        s = line.rstrip()
        if s.endswith("\\"):
            cur += s[:-1] + " "
            continue
        out.append(cur + line)
        cur = ""
    if cur:
        out.append(cur)
    return out

ASSIGN = re.compile(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*(\+=|:=|\?=|=)(.*)$")

def blocks(text):
    """(variable, operator, [tokens]) for every make assignment."""
    res = []
    for line in logical_lines(text):
        m = ASSIGN.match(line)
        if m:
            res.append((m.group(1), m.group(2), m.group(3).split()))
    return res

def product_props(text):
    toks = []
    for var, op, t in blocks(text):
        if var == "PRODUCT_PRODUCT_PROPERTIES" and op == "+=":
            toks.extend(t)
    return toks

try:
    endo = read_text(ENDO)
    dias = read_text(DIAS)
except OSError as e:
    print("FAIL: cannot read an edition make file: %s" % e)
    sys.exit(1)

# D4 control first: a broken parser must not pass as a D1 verdict.
if "ro.nowhere.brand=endospore" in product_props(endo):
    print("PASS D4: the block parser finds ro.nowhere.brand=endospore in endospore.mk")
else:
    fails.append("D4: the block parser does not find ro.nowhere.brand=endospore -- the parser is broken")

# D1
THREADS = "dalvik.vm.dex2oat-threads"
uses = re.findall(r"(?<![\w.-])" + re.escape(THREADS) + r"(?![\w.-])", strip_comments(endo))
in_block = [t for t in product_props(endo) if t.split("=", 1)[0] == THREADS]
if len(uses) != 1:
    fails.append("D1: endospore.mk names %s %d times outside comments, want exactly 1" % (THREADS, len(uses)))
elif in_block != [THREADS + "=2"]:
    fails.append("D1: endospore.mk's PRODUCT_PRODUCT_PROPERTIES += blocks hold %r, want ['%s=2']" % (in_block, THREADS))
else:
    print("PASS D1: endospore.mk sets %s=2 once, in a PRODUCT_PRODUCT_PROPERTIES += block" % THREADS)

# D2
BANNED = r"(?:dalvik\.vm\.(?:boot|background|restore)-dex2oat-[\w.-]*|pm\.dexopt\.[\w.-]+)"
SET_ASSIGN = re.compile(r"(?<![\w.-])(" + BANNED + r")\s*=")
SET_CMD = re.compile(r"(?:^|[;&|(`]|\s)(?:setprop|resetprop)\s+(" + BANNED + r")(?![\w.-])")
seen = set()
d2_hits = []
d2_err = []
rels = set()
for top in ("editions", "core/vendor-common"):
    for dirpath, dirnames, filenames in os.walk(os.path.join(root, top)):
        dirnames.sort()
        for fn in sorted(filenames):
            full = os.path.join(dirpath, fn)
            rels.add(os.path.relpath(full, root).replace(os.sep, "/"))
rels |= set(overrides)
for rel in sorted(rels):
    if rel == self_rel:
        continue
    p = path_of(rel)
    if os.path.islink(p) and not os.path.exists(p):
        continue
    try:
        with open(p, "rb") as f:
            data = f.read()
    except OSError as e:
        d2_err.append("%s: %s" % (rel, e))
        continue
    if b"\0" in data[:8192]:
        continue
    seen.add(rel)
    text = "\n".join(logical_lines(data.decode("utf-8", errors="replace")))
    for n, line in enumerate(text.split("\n"), 1):
        for m in SET_ASSIGN.finditer(line):
            d2_hits.append("%s: sets %s" % (rel, m.group(1)))
        for m in SET_CMD.finditer(line):
            d2_hits.append("%s: setprop/resetprop %s" % (rel, m.group(1)))
if d2_err:
    fails.append("D2: cannot read: " + "; ".join(d2_err))
missing = [r for r in (ENDO, DIAS) if r not in seen]
if missing:
    fails.append("D2: the scan did not read %s" % ", ".join(missing))
else:
    print("PASS D2 control: the scan read %s and %s as text (%d text files)" % (ENDO, DIAS, len(seen)))
if d2_hits:
    fails.append("D2: a boot/background/restore dex2oat or pm.dexopt property is set: " + "; ".join(d2_hits))
elif not d2_err:
    print("PASS D2: no boot/background/restore-dex2oat or pm.dexopt property is set under editions/ or core/vendor-common/")

# D3
if re.search(r"dalvik\.vm\.dex2oat-", strip_comments(dias)):
    fails.append("D3: diaspore.mk sets a dalvik.vm.dex2oat- property")
else:
    print("PASS D3: diaspore.mk sets no dalvik.vm.dex2oat- property")

# D5
INHERIT = "$(call inherit-product-if-exists, vendor/endospore/dex2oat-$(TARGET_PRODUCT).mk)"
CPUSET = "dalvik.vm.dex2oat-cpu-set"
endo_nc = strip_comments(endo)
n_inh = sum(1 for line in endo_nc.split("\n") if line.strip() == INHERIT)
if n_inh != 1:
    fails.append("D5: endospore.mk holds %d lines '%s', want exactly 1" % (n_inh, INHERIT))
elif CPUSET in endo_nc:
    fails.append("D5: endospore.mk names %s outside comments: the edition tier holds no CPU numbers" % CPUSET)
else:
    print("PASS D5: endospore.mk inherits dex2oat-$(TARGET_PRODUCT).mk once and sets no %s" % CPUSET)

# D6
WANT = [CPUSET + "=0,1,2,3"]
d6_ok = True
for dev in ("lynx", "husky"):
    rel = "editions/endospore/devices/%s/vendor/dex2oat-%s.mk" % (dev, dev)
    try:
        got = product_props(read_text(rel))
    except OSError as e:
        fails.append("D6: cannot open %s: %s" % (rel, e))
        d6_ok = False
        continue
    if got != WANT:
        fails.append("D6: %s's PRODUCT_PRODUCT_PROPERTIES += blocks hold %r, want %r" % (rel, got, WANT))
        d6_ok = False
if d6_ok:
    print("PASS D6: dex2oat-lynx.mk and dex2oat-husky.mk each set exactly %s" % WANT[0])

# D7
DEVS = "editions/endospore/devices"
CPULIST = re.compile(r"^[0-9]+(?:,[0-9]+)*$")
d7 = []
for dev in sorted(os.listdir(os.path.join(root, DEVS))):
    vdir = os.path.join(root, DEVS, dev, "vendor")
    if not os.path.isdir(vdir):
        continue
    for fn in sorted(os.listdir(vdir)):
        if not (fn.startswith("dex2oat") and fn.endswith(".mk")):
            continue
        rel = "%s/%s/vendor/%s" % (DEVS, dev, fn)
        if fn != "dex2oat-%s.mk" % dev:
            fails.append("D7: %s is not named dex2oat-%s.mk" % (rel, dev))
            continue
        try:
            text = read_text(rel)
        except OSError as e:
            fails.append("D7: cannot open %s: %s" % (rel, e))
            continue
        for var, op, toks in blocks(text):
            if (var, op) != ("PRODUCT_PRODUCT_PROPERTIES", "+="):
                fails.append("D7: %s assigns %s %s" % (rel, var, op))
                continue
            for t in toks:
                name, _, val = t.partition("=")
                if name != CPUSET or not CPULIST.match(val):
                    fails.append("D7: %s sets %r, want only %s=<CPU list>" % (rel, t, CPUSET))
        d7.append(dev)
if not [d for d in fails if d.startswith("D7:")]:
    if "lynx" in d7 and "husky" in d7:
        print("PASS D7: every device dex2oat file is named for its device and sets only a cpu-set list (%s)" % ", ".join(d7))
    else:
        fails.append("D7: the scan did not read lynx's and husky's files (read: %r)" % d7)

for f in fails:
    print("FAIL " + f)
sys.exit(1 if fails else 0)
PY

# run_check [rel=copy ...] -- the checker over the tree, with copies standing in for the named files.
run_check() { python3 "$CHECK" "$ROOT" "$SELF_REL" "$@"; }

out=$(run_check 2>&1); rc=$?
printf '%s\n' "$out"
if [ "$rc" -ne 0 ]; then
  echo "FAIL: test-dex2oat-cap.sh plain run"
  exit 1
fi
echo "OK: test-dex2oat-cap.sh plain run (D1-D7)"
[ "$MODE" = mutate ] || exit 0

# The payloads of X5, X6, X8 and X14 are built from pieces, so this file never holds a banned setting as one string.
P_BG="dalvik.vm.background-""dex2oat-threads=2"
P_PM="pm.dexopt"".install=verify"
P_RC="    setprop ""dalvik.vm.restore-""dex2oat-threads 2"
P_BGCS="dalvik.vm.background-""dex2oat-cpu-set=0,1,2,3"

# mutate <id> <rel> <want-check> <python edit, reading src from s and writing the result to s>
mutate() {
  local id="$1" rel="$2" want="$3" edit="$4"
  local d copy mout mrc
  d=$(mktemp -d -p "$W") || return 1
  copy="$d/$(basename "$rel")"
  cp "$ROOT/$rel" "$copy" || { echo "FAIL $id: cannot copy $rel"; return 1; }
  if ! P_BG="$P_BG" P_PM="$P_PM" P_RC="$P_RC" P_BGCS="$P_BGCS" python3 - "$copy" "$edit" <<'PY'
import os, sys
path, edit = sys.argv[1], sys.argv[2]
s = open(path, encoding="utf-8").read()
P_BG, P_PM, P_RC, P_BGCS = os.environ["P_BG"], os.environ["P_PM"], os.environ["P_RC"], os.environ["P_BGCS"]
exec(edit)
open(path, "w", encoding="utf-8").write(s)
PY
  then
    echo "FAIL $id: the edit did not apply"; return 1
  fi
  if cmp -s "$ROOT/$rel" "$copy"; then
    echo "FAIL $id: the edit changed nothing"; return 1
  fi
  mout=$(run_check "$rel=$copy" 2>&1); mrc=$?
  if [ "$mrc" -eq 0 ]; then
    echo "FAIL $id: SURVIVED (the suite passed the mutant)"; return 1
  fi
  case "$mout" in
    *"FAIL $want:"*) ;;
    *) printf '%s\n' "$mout"; echo "FAIL $id: failed, but not on $want"; return 1 ;;
  esac
  case "$mout" in
    *"FAIL D4:"*|*"cannot read"*) printf '%s\n' "$mout"; echo "FAIL $id: a control or read failed"; return 1 ;;
  esac
  echo "CONVICTED $id by $want"
}

ENDO=editions/endospore/endospore.mk
DIAS=editions/diaspore/diaspore.mk
RC=core/vendor-common/etc/nowhere.rc
L='    dalvik.vm.dex2oat-threads=2'
LYNX=editions/endospore/devices/lynx/vendor/dex2oat-lynx.mk
HUSKY=editions/endospore/devices/husky/vendor/dex2oat-husky.mk
CS='    dalvik.vm.dex2oat-cpu-set=0,1,2,3'
INH='$(call inherit-product-if-exists, vendor/endospore/dex2oat-$(TARGET_PRODUCT).mk)'

bad=0
mutate X1 "$ENDO" D1 "s = s.replace('$L\n', '    dalvik.vm.dex2oat-threads=4\n', 1)" || bad=1
mutate X2 "$ENDO" D1 "s = s.replace('PRODUCT_PRODUCT_PROPERTIES += \\\\\n$L\n', '', 1)" || bad=1
mutate X3 "$ENDO" D1 "s = s.replace('PRODUCT_PRODUCT_PROPERTIES += \\\\\n$L\n', 'PRODUCT_VENDOR_PROPERTIES += \\\\\n$L\n', 1)" || bad=1
mutate X4 "$ENDO" D1 "s = s.replace('$L\n', '#$L\n', 1)" || bad=1
mutate X5 "$ENDO" D2 "s = s.replace('$L\n', '$L \\\\\n    ' + P_BG + '\n', 1)" || bad=1
mutate X6 "$ENDO" D2 "s = s.replace('$L\n', '$L \\\\\n    ' + P_PM + '\n', 1)" || bad=1
mutate X7 "$DIAS" D3 "s = s.rstrip('\n') + '\n\nPRODUCT_PRODUCT_PROPERTIES += \\\\\n$L\n'" || bad=1
mutate X8 "$RC" D2 "
import re
m = re.search(r'^on [^\n]*\n', s, re.M)
if not m: raise SystemExit('no on-trigger in nowhere.rc')
s = s[:m.end()] + P_RC + '\n' + s[m.end():]" || bad=1
mutate X9 "$LYNX" D6 "s = s.replace('$CS\n', '    dalvik.vm.dex2oat-cpu-set=0-7\n', 1)" || bad=1
mutate X10 "$HUSKY" D6 "s = s.replace('$CS\n', '    dalvik.vm.dex2oat-cpu-set=4,5,6,7\n', 1)" || bad=1
mutate X11 "$ENDO" D5 "s = s.replace('$INH\n', '', 1)" || bad=1
mutate X12 "$ENDO" D5 "s = s.replace('$INH\n', '$INH\n'.replace('TARGET_PRODUCT', 'TARGET_DEVICE'), 1)" || bad=1
mutate X13 "$ENDO" D5 "s = s.replace('$L\n', '$L \\\\\n$CS\n', 1)" || bad=1
mutate X14 "$LYNX" D2 "s = s.replace('$CS\n', '$CS \\\\\n    ' + P_BGCS + '\n', 1)" || bad=1
mutate X15 "$HUSKY" D6 "s = s.replace('$CS\n', '$CS \\\\\n    dalvik.vm.dex2oat-threads=1\n', 1)" || bad=1

if [ "$bad" -ne 0 ]; then
  echo "FAIL: test-dex2oat-cap.sh --mutate (a mutant survived or did not apply)"
  exit 1
fi
echo "OK: test-dex2oat-cap.sh --mutate (X1-X15 CONVICTED)"
