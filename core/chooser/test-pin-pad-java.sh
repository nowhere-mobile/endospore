#!/usr/bin/env bash
# test-pin-pad-java.sh [--mutate] -- the cold-lock PIN pad (NWP-20261218-17).
#
# WHY THIS IS COMMITTED. Backlog section C, "At the cold-lock unlock, a profile with a Session PIN should get a number
# pad, not the full keyboard": with the cold-lock pin flag set, the resume screen shows a PIN pad (dots, the eye, 0-9,
# delete, OK) in place of the passphrase field, and the digits are never in an EditText. The chooser does not compile
# off the build host, so this suite checks three things javac can reach:
#   B  PinPadState itself, compiled as-is: append, delete, clear, the 16-digit maximum, toCharsAndWipe, and every
#      slot of its buffer after each of them (read by reflection); and placeLine, the pad's place evidence line
#      (NWP-20270101-15).
#   L  the ChooserActivity members that hand the PIN to the resume submit, LIFTED byte for byte into a harness:
#      resumeEntry, resumeEntryPeek, takePadPin, peekPadPin, returnPinToPad, clearPinPad.
#   S  source pins over ChooserActivity.java (comments stripped): the PIN branch builds no EditText and never calls
#      toString on the digits, the eye stays, a screen-off / leaving resume / a wrong PIN clear the pad, every resume
#      submit reads resumeEntry, no keyboard is raised over the pad, no log line names the digits, and every
#      appearance of the pad logs its place (logPinPadPlace after showPinPad in enterResumeMode, and in onResume).
# --mutate runs broken copies; each must fail the assertion its name gives, never a compile error or a missed edit.
#
# FAILS WHEN THERE IS NO JAVAC OR PYTHON3, IT NEVER SKIPS.
#
#   bash test-pin-pad-java.sh            # B, L and S against the tree
#   bash test-pin-pad-java.sh --mutate   # ... plus the mutants
#   PIN_PAD_SRC=<dir> checks the ChooserActivity.java and PinPadState.java in <dir> instead of the tree's.
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
SRCDIR="${PIN_PAD_SRC:-$here/src/com/nowhere/chooser}"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip." >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "FAIL: this suite needs python3" >&2; exit 2; }
command -v perl >/dev/null 2>&1 || { echo "FAIL: this suite needs perl for its mutants" >&2; exit 2; }

# ---- the B and L cases ----
CASES="$W/PinPadCases.java"
cat > "$CASES" <<'JAVA'
package com.nowhere.chooser;

public class PinPadCases {
    static int fails = 0, runs = 0;
    static void check(String name, boolean ok, String why) {
        runs++;
        if (ok) { System.out.println("  ok   " + name); return; }
        fails++;
        System.out.println("--- FAIL " + name + (why == null ? "" : ": " + why));
    }
    static char[] slots(PinPadState p) throws Exception {
        java.lang.reflect.Field f = PinPadState.class.getDeclaredField("buf");
        f.setAccessible(true);
        return (char[]) f.get(p);
    }
    static boolean zeroFrom(char[] b, int from) {
        for (int i = from; i < b.length; i++) if (b[i] != '\0') return false;
        return true;
    }
    static String shown(PinPadState p) {
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < p.length(); i++) b.append(p.charAt(i));
        return b.toString();
    }
    static PinPadState typed(String digits) {
        PinPadState p = new PinPadState();
        for (int i = 0; i < digits.length(); i++) p.append(digits.charAt(i));
        return p;
    }
    interface Case { void run() throws Exception; }
    static void guard(String name, Case c) {
        try { c.run(); } catch (Throwable t) { check(name, false, "threw " + t); }
    }

    public static void main(String[] a) {
        guard("max_length_is_16", () -> check("max_length_is_16", PinPadState.MAX_LENGTH == 16, "" + PinPadState.MAX_LENGTH));
        guard("append_keeps_order_and_leading_zero", () -> {
            PinPadState p = typed("0071");
            check("append_keeps_order_and_leading_zero", p.length() == 4 && "0071".equals(shown(p)), shown(p));
        });
        guard("append_refuses_a_non_digit", () -> {
            PinPadState p = typed("12");
            boolean threw = false;
            try { p.append('a'); } catch (IllegalArgumentException e) { threw = true; }
            try { p.append('/'); } catch (IllegalArgumentException e) { threw = threw && true; }
            check("append_refuses_a_non_digit", threw && p.length() == 2 && "12".equals(shown(p)) && zeroFrom(slots(p), 2),
                    "threw=" + threw + " len=" + p.length());
        });
        guard("append_stops_at_16", () -> {
            PinPadState p = typed("1234567890123456");
            boolean took = p.append('7');
            check("append_stops_at_16", !took && p.length() == 16 && "1234567890123456".equals(shown(p)),
                    "took=" + took + " len=" + p.length());
        });
        guard("delete_removes_exactly_one", () -> {
            PinPadState p = typed("4321");
            p.delete();
            char[] b = slots(p);
            check("delete_removes_exactly_one", p.length() == 3 && "432".equals(shown(p)) && zeroFrom(b, 3),
                    "len=" + p.length());
        });
        guard("delete_on_empty_is_a_no_op", () -> {
            PinPadState p = new PinPadState();
            p.delete();
            p.append('5');
            check("delete_on_empty_is_a_no_op", p.length() == 1 && "5".equals(shown(p)), "len=" + p.length());
        });
        guard("clear_zeroes_every_slot", () -> {
            PinPadState p = typed("98765");
            p.clear();
            check("clear_zeroes_every_slot", p.length() == 0 && zeroFrom(slots(p), 0), "len=" + p.length());
        });
        guard("transfer_returns_the_digits", () -> {
            PinPadState p = typed("024680");
            char[] c = p.toCharsAndWipe();
            check("transfer_returns_the_digits", c.length == 6 && "024680".equals(new String(c)), new String(c));
        });
        guard("transfer_zeroes_every_slot", () -> {
            PinPadState p = typed("1357");
            char[] c = p.toCharsAndWipe();
            check("transfer_zeroes_every_slot", c.length == 4 && p.length() == 0 && zeroFrom(slots(p), 0)
                    && c != slots(p), "len=" + p.length());
        });
        guard("pad_is_reusable_after_transfer", () -> {
            PinPadState p = typed("1111");
            p.toCharsAndWipe();
            p.append('2');
            char[] c = p.toCharsAndWipe();
            check("pad_is_reusable_after_transfer", c.length == 1 && c[0] == '2' && p.length() == 0, new String(c));
        });

        // ---- B: the place line (NWP-20270101-15) ----
        guard("place_line_exact", () -> {
            String l = PinPadState.placeLine("enter", 1500, 0, 2400, 2400, 1, "");
            check("place_line_exact", ("pin pad place (enter): top=1500 scroll=0 view=2400 content=2400 result_lines=1"
                    + " shown=-").equals(l) && "pin pad place (resume): top=7 scroll=8 view=9 content=10 result_lines=0 shown=-"
                    .equals(PinPadState.placeLine("resume", 7, 8, 9, 10, 0, null)), l);
        });
        guard("place_line_keeps_the_list", () -> {
            String l = PinPadState.placeLine("resume", 900, 12, 2400, 2600, 2, "install,keys,alt,notice");
            check("place_line_keeps_the_list", l.endsWith(" result_lines=2 shown=install,keys,alt,notice")
                    && l.startsWith("pin pad place (resume): top=900 scroll=12 view=2400 content=2600 "), l);
        });
        guard("place_line_other_why", () -> {
            String l = PinPadState.placeLine("x", 1, 2, 3, 4, 5, "sim"), n = PinPadState.placeLine(null, 1, 2, 3, 4, 5, "sim");
            check("place_line_other_why", l.startsWith("pin pad place (other): top=1 ") && l.equals(n), l + " / " + n);
        });
        guard("place_line_negative_is_minus_one", () -> {
            String l = PinPadState.placeLine("enter", 1500, -40, 2400, 2400, 1, "");
            String all = PinPadState.placeLine("enter", -2, -3, -4, -5, -6, "");
            check("place_line_negative_is_minus_one", l.contains(" scroll=-1 view=2400 ")
                    && ("pin pad place (enter): top=-1 scroll=-1 view=-1 content=-1 result_lines=-1 shown=-").equals(all),
                    l + " / " + all);
        });

        // ---- L: the lifted ChooserActivity members ----
        guard("take_parks_and_empties_the_pad", () -> {
            Lifted g = new Lifted();
            for (char c : "2468".toCharArray()) g.pinPad.append(c);
            String first = g.resumeEntry();
            String again = g.resumeEntry();
            check("take_parks_and_empties_the_pad", "2468".equals(first) && "2468".equals(again)
                    && g.pinPad.length() == 0 && zeroFrom(slots(g.pinPad), 0) && "2468".equals(g.resumePinTaken),
                    first + "/" + again + " len=" + g.pinPad.length());
        });
        guard("take_on_an_empty_pad_takes_nothing", () -> {
            Lifted g = new Lifted();
            String e = g.resumeEntry();
            check("take_on_an_empty_pad_takes_nothing", "".equals(e) && g.resumePinTaken == null, e);
        });
        guard("peek_leaves_the_pad", () -> {
            Lifted g = new Lifted();
            for (char c : "5150".toCharArray()) g.pinPad.append(c);
            String p = g.resumeEntryPeek();
            check("peek_leaves_the_pad", "5150".equals(p) && g.pinPad.length() == 4 && g.resumePinTaken == null, p);
        });
        guard("peek_reads_the_taken_pin", () -> {
            Lifted g = new Lifted();
            for (char c : "9090".toCharArray()) g.pinPad.append(c);
            g.resumeEntry();
            String p = g.resumeEntryPeek();
            check("peek_reads_the_taken_pin", "9090".equals(p), p);
        });
        guard("return_puts_the_pin_back", () -> {
            Lifted g = new Lifted();
            for (char c : "3141".toCharArray()) g.pinPad.append(c);
            g.resumeEntry();
            g.returnPinToPad();
            boolean back = g.pinPad.length() == 4 && g.resumePinTaken == null;
            String next = g.resumeEntry();
            check("return_puts_the_pin_back", back && "3141".equals(next), "len=" + g.pinPad.length() + " next=" + next);
        });
        guard("clear_drops_the_taken_pin", () -> {
            Lifted g = new Lifted();
            for (char c : "7777".toCharArray()) g.pinPad.append(c);
            g.resumeEntry();
            g.pinPadRevealed = true;
            g.clearPinPad();
            String next = g.resumeEntry();
            check("clear_drops_the_taken_pin", g.resumePinTaken == null && "".equals(next) && !g.pinPadRevealed
                    && g.pinPad.length() == 0, "next=" + next);
        });
        guard("passphrase_resume_reads_the_field", () -> {
            Lifted g = new Lifted();
            g.pinPadShown = false;
            g.passField.t = "correct horse";
            for (char c : "12".toCharArray()) g.pinPad.append(c);
            String e = g.resumeEntry(), p = g.resumeEntryPeek();
            check("passphrase_resume_reads_the_field", "correct horse".equals(e) && "correct horse".equals(p)
                    && g.pinPad.length() == 2 && g.resumePinTaken == null, e);
        });
        System.out.println(fails == 0 ? "ALL " + runs + " PASS" : fails + " of " + runs + " FAILED");
        System.exit(fails == 0 ? 0 : 1);
    }
}
JAVA

# ---- the lifter and the source pins (python3) ----
PY="$W/pins.py"
cat > "$PY" <<'PYEOF'
import re, sys

mode, src = sys.argv[1], sys.argv[2]
s = open(src, encoding="utf-8").read()

def strip_comments(t):
    out, i, n = [], 0, len(t)
    while i < n:
        c = t[i]
        if t.startswith("//", i):
            j = t.find("\n", i); i = n if j < 0 else j
        elif t.startswith("/*", i):
            j = t.find("*/", i + 2); i = n if j < 0 else j + 2
        elif c == '"' or c == "'":
            j = i + 1
            while j < n and t[j] != c:
                j += 2 if t[j] == "\\" else 1
            out.append(t[i:j + 1]); i = j + 1
        else:
            out.append(c); i += 1
    return "".join(out)

def method(t, sig):
    """The member that starts at the line holding `sig`, through its closing brace."""
    at = t.find(sig)
    if at < 0:
        return None
    at = t.rfind("\n", 0, at) + 1
    b = t.find("{", at)
    depth, i = 0, b
    while i < len(t):
        if t[i] == "{": depth += 1
        elif t[i] == "}":
            depth -= 1
            if depth == 0:
                return t[at:i + 1]
        elif t[i] == '"':
            i += 1
            while t[i] != '"':
                i += 2 if t[i] == "\\" else 1
        elif t[i] == "'":
            i += 1
            while t[i] != "'":
                i += 2 if t[i] == "\\" else 1
        i += 1
    return None

LIFT = ["private String resumeEntry() {", "private String resumeEntryPeek() {", "private String takePadPin() {",
        "private String peekPadPin() {", "private void returnPinToPad() {", "private void clearPinPad() {"]

if mode == "lift":
    parts = []
    for sig in LIFT:
        m = method(s, sig)
        if m is None:
            print("--- FAIL lift: " + sig + " is not in " + src)
            sys.exit(1)
        parts.append(m.replace("private ", "", 1))
    print("""package com.nowhere.chooser;
final class Lifted {
    final PinPadState pinPad = new PinPadState();
    boolean pinPadShown = true, pinPadRevealed = false;
    String resumePinTaken = null;
    final Field passField = new Field();
    static final class Field { String t = ""; Text getText() { return new Text(t); } }
    static final class Text { final String s; Text(String s) { this.s = s; } public String toString() { return s; } }
    void renderPinPad() { }
    void setPinPadRevealed(boolean on) { pinPadRevealed = on; renderPinPad(); }
""" + "\n".join(parts) + "\n}")
    sys.exit(0)

c = strip_comments(s)
fails = 0
def pin(name, ok, why=""):
    global fails
    if ok:
        print("  ok   " + name)
    else:
        fails += 1
        print("--- FAIL " + name + (": " + why if why else ""))

def body(sig):
    m = method(c, sig)
    return m if m is not None else ""

PAD = {sig: body(sig) for sig in [
    "private LinearLayout buildPinPad() {", "private void renderPinPad() {", "private void setPinPadRevealed(boolean on) {",
    "private void showPinPad(boolean on) {", "private void clearPinPad() {", "private String takePadPin() {",
    "private String peekPadPin() {", "private void returnPinToPad() {"]}
missing = [k for k, v in PAD.items() if not v]
enter = body("private void enterResumeMode(String name, String uid, boolean needsKey, boolean needsPin) {")
exit_ = body("private void exitResumeMode() {")
clear = body("private void clearSignInFields() {")
lock = body("private void lockGateForm(boolean lock) {")
refail = body("private void resumeFailReenable() {")
resume = body("private void resume(final String pass, final boolean keyAlreadyAsserted) {")
nudge = body("private void scheduleGateKbNudge(final long delay) {")
pause = body("protected void onPause() {")
onres = body("protected void onResume() {")
place = body("private void logPinPadPlace(final String why) {")
setcv = body("public void setContentView(android.view.View view) {")
pad_all = "".join(PAD.values())

# pin_branch_has_no_edittext
pin("pin_branch_has_no_edittext",
    not missing and enter and "EditText" not in pad_all and not re.search(r"(?<![\w.])field\(", pad_all)
    and "new EditText" not in enter,
    "missing " + ", ".join(missing) if missing else "an EditText or field( in the PIN pad members or enterResumeMode")

# pin_branch_never_strings_the_digits
take, peek = PAD["private String takePadPin() {"], PAD["private String peekPadPin() {"]
bad = [t for t in ("toString(", "String.valueOf(", 'valueOf(', '"" +', "+ \"\"", "StringBuilder", "Integer.") if t in pad_all]
fill = re.compile(r"finally\s*\{\s*java\.util\.Arrays\.fill\(c, '\\0'\);\s*\}")
pin("pin_branch_never_strings_the_digits",
    not missing and not bad and take.count("new String(c)") == 1 and peek.count("new String(c)") == 1
    and "pinPad.toCharsAndWipe()" in take and fill.search(take) and fill.search(peek),
    "found " + ", ".join(bad) if bad else "takePadPin/peekPadPin: one new String(c) each, from toCharsAndWipe, zeroed in finally")

# pin_eye_stays_visible
bp = PAD["private LinearLayout buildPinPad() {"]
pin("pin_eye_stays_visible",
    bp.count("pinPadEye = PassReveal.eye(") == 1 and bp.count("dotsRow.addView(pinPadEye,") == 1
    and bp.count("pinPadEye.setOnClickListener(v -> setPinPadRevealed(!pinPadRevealed));") == 1
    and "pinPadEye.setVisibility(" not in c and "PassReveal.setToggleVisible(passField, true);" in enter,
    "the pad's eye is not built, added and wired once, or something hides it")

# pin_masked_by_default
rp = PAD["private void renderPinPad() {"]
pin("pin_masked_by_default",
    re.search(r"private boolean pinPadShown = false, pinPadRevealed = false;", c) is not None
    and re.search(r"if \(pinPadRevealed && n > 0\) \{\s*for \(int i = 0; i < n; i\+\+\) pinPadGlyphs\[i\] = pinPad\.charAt\(i\);", rp)
    and "pinPadDots.setText(PIN_DOTS, 0, n);" in rp
    and "setPinPadRevealed(false);" in PAD["private void clearPinPad() {"],
    "the digits are drawn without the eye on, or a clear leaves the eye on")

# pin_resume_shows_the_pad
pin("pin_resume_shows_the_pad",
    "showPinPad(needsPin);" in enter and "TYPE_CLASS_NUMBER" not in enter and "TYPE_CLASS_NUMBER" not in refail
    and re.search(r"if \(needsPin\) \{\s*hideKeyboard\(\);\s*\} else \{\s*passField\.requestFocus\(\);\s*nudgeGateKeyboard\(\);\s*\}", enter),
    "enterResumeMode does not show the pad for needsPin, or still makes passField numeric")

# pad_place_logged_on_enter / pad_place_logged_on_resume (NWP-20270101-15): every appearance of the pad logs where it
# sits. enterResumeMode returns early once resume mode is up, so onResume carries the line for a second appearance.
place_ok = ("android.util.Log.i(\"NowhereChooser\", PinPadState.placeLine(why, top, scroll, viewH, contentH, lines, below));"
            in place and "pad.post(" in place)
pin("pad_place_logged_on_enter",
    place_ok and re.search(r"showPinPad\(needsPin\);\s*if \(needsPin\) logPinPadPlace\(\"enter\"\);", enter),
    "logPinPadPlace(\"enter\") does not follow showPinPad(needsPin) under needsPin, or logPinPadPlace does not log placeLine")
pin("pad_place_logged_on_resume",
    place_ok and re.search(r"if \(resumeMode && pinPadShown\) logPinPadPlace\(\"resume\"\);", onres),
    "onResume does not call logPinPadPlace(\"resume\") when resumeMode && pinPadShown")

# screen_off_clears_pad
pin("screen_off_clears_pad", clear.count("clearPinPad();") == 1, "clearSignInFields calls clearPinPad() %d times" % clear.count("clearPinPad();"))

# leaving_resume_clears_pad
sp = PAD["private void showPinPad(boolean on) {"]
pin("leaving_resume_clears_pad", exit_.count("showPinPad(false);") == 1 and "clearPinPad();" in sp,
    "exitResumeMode does not call showPinPad(false), or showPinPad does not clear")

# wrong_pin_clears_pad
wr = re.search(r"else if \(v\.kind == ResumeReply\.WRONG\) \{(.*?)\}", resume, re.S)
wt = wr.group(1) if wr else ""
pin("wrong_pin_clears_pad", 0 <= wt.find("clearPinPad();") < wt.find("resumeFailReenable();"),
    "the WRONG arm does not clear the pad before resumeFailReenable")

# pad_locks_with_form
pin("pad_locks_with_form",
    "for (View k : pinPadKeys) { k.setEnabled(!lock); k.setAlpha(a); }" in lock
    and "if (pinPadEye != null) { pinPadEye.setEnabled(!lock); pinPadEye.setAlpha(a); }" in lock
    and re.search(r"if \(lock\) setPinPadRevealed\(false\);\s*else returnPinToPad\(\);", lock),
    "lockGateForm does not lock the pad's keys and eye, or does not give a taken PIN back on unlock")

# submit_reads_resume_entry
need = ["String rp0 = resumeEntry();", "if (resumeMode && !resumeBusy) resume(resumeEntry());", "resume(rp0); return;",
        "if (resumeMode) { resumeBusy = false; sResumeBusy = false; resume(resumeEntry()); return; }",
        "box[0] = resumeName; box[1] = resumeEntryPeek();", "String p = resumeEntry();"]
gone = [n for n in need if c.count(n) != 1]
pin("submit_reads_resume_entry", not gone and "resume(passField" not in c,
    "missing or repeated: " + " | ".join(gone))

# no_keyboard_over_pad
pin("no_keyboard_over_pad",
    "if (pinPadShown) return;" in nudge and re.search(r"lockGateForm\(false\);\s*if \(pinPadShown\) return;", refail),
    "the keyboard nudge or resumeFailReenable can raise a keyboard over the pad")

# pause_masks_pad
pin("pause_masks_pad", "setPinPadRevealed(false);" in pause and "setPinPadRevealed(false);" in setcv,
    "onPause or the setContentView override leaves the pad's digits shown")

# no_log_carries_a_digit
logs = re.findall(r"\bLog\.[a-z]\((?:[^;]|\"[^\"]*\")*?\);", c)
leak = [l for l in logs if re.search(r"\b(pinPad\w*|resumePinTaken|takePadPin|peekPadPin|resumeEntry\w*|rp0|PIN_DOTS)\b", l)]
pin("no_log_carries_a_digit", logs and not missing and not leak and "Log." not in pad_all,
    "; ".join(leak)[:300] or ("missing the pad members" if missing else "a Log call in the pad members"))

print("S: %d failed" % fails if fails else "S: all pins hold")
sys.exit(1 if fails else 0)
PYEOF

# suite <dir holding ChooserActivity.java and PinPadState.java> -> 0 pass, 1 an assertion failed
suite() {
  local dir="$1" cls lifted rc=0 out
  cls=$(mktemp -d -p "$W") || return 2
  lifted="$cls/Lifted.java"
  echo "== B + L: PinPadState and the lifted members ($dir)"
  if [ ! -f "$dir/PinPadState.java" ]; then
    echo "--- FAIL B: the required class PinPadState is missing ($dir/PinPadState.java)"
    rc=1
  elif ! python3 "$PY" lift "$dir/ChooserActivity.java" > "$lifted"; then
    cat "$lifted"
    rc=1
  elif ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -encoding UTF-8 -d "$cls" "$dir/PinPadState.java" "$lifted" "$CASES" 2>&1); then
    echo "$out"
    echo "--- FAIL compile: PinPadState, the lifted members or the cases do not compile"
    rc=1
  else
    "$JAVA" -Djava.io.tmpdir="$W" -cp "$cls" com.nowhere.chooser.PinPadCases || rc=1
  fi
  rm -rf "$cls"
  echo "== S: source pins ($dir/ChooserActivity.java)"
  python3 "$PY" pins "$dir/ChooserActivity.java" || rc=1
  return $rc
}

suite "$SRCDIR" || { echo "FAILED"; exit 1; }
echo "PASS"
[ "$MUTATE" = yes ] || exit 0

# mut <name> <assertion> <file> <perl -0pe expression>: a copy with one edit must fail <assertion>.
mut() {
  local name="$1" want="$2" file="$3" expr="$4" d out
  d=$(mktemp -d -p "$W") || return 1
  cp "$SRCDIR/ChooserActivity.java" "$SRCDIR/PinPadState.java" "$d/"
  perl -0pi -e "$expr" "$d/$file"
  if cmp -s "$d/$file" "$SRCDIR/$file"; then
    echo "  MUTANT NOT APPLIED: $name"; rm -rf "$d"; return 1
  fi
  out=$(suite "$d" 2>&1)
  rm -rf "$d"
  if printf '%s\n' "$out" | grep -qF -- "--- FAIL compile"; then
    echo "  MUTANT DID NOT COMPILE (not a conviction): $name"; return 1
  fi
  case "$out" in
    *"--- FAIL $want"*) echo "  convicted: $name ($want)"; return 0 ;;
  esac
  echo "  SURVIVED: $name (want --- FAIL $want)"
  printf '%s\n' "$out" | grep -- '--- FAIL' | head -5
  return 1
}

echo "== mutants"
fails=0
mut "M1 no wipe on transfer" transfer_zeroes_every_slot PinPadState.java \
  's/(char\[\] out = java\.util\.Arrays\.copyOf\(buf, len\);\n)\s*clear\(\);\n/$1        len = 0;\n/' || fails=$((fails+1))
mut "M2 the maximum ignored" append_stops_at_16 PinPadState.java \
  's/\n\s*if \(len >= MAX_LENGTH\) return false;//' || fails=$((fails+1))
mut "M3 delete removes two" delete_removes_exactly_one PinPadState.java \
  's/        len--;\n        buf\[len\] = .\\0.;/        len--;\n        buf[len] = (char) 0;\n        if (len > 0) { len--; buf[len] = (char) 0; }/' || fails=$((fails+1))
mut "M4 an EditText in the PIN branch" pin_branch_has_no_edittext ChooserActivity.java \
  's/(    private LinearLayout buildPinPad\(\) \{\n)/$1        EditText pinField = new EditText(this);\n/' || fails=$((fails+1))
mut "M5 the eye hidden on the pad" pin_eye_stays_visible ChooserActivity.java \
  's/(    private void showPinPad\(boolean on\) \{\n)/$1        if (pinPadEye != null) pinPadEye.setVisibility(on ? View.GONE : View.VISIBLE);\n/' || fails=$((fails+1))
mut "M6 no clear on screen-off" screen_off_clears_pad ChooserActivity.java \
  's/\n\s*clearPinPad\(\); \/\/ NWP-20261218-17: the PIN pad is a sign-in field too[^\n]*//' || fails=$((fails+1))
mut "M7 the take leaves the digits on the pad" take_parks_and_empties_the_pad ChooserActivity.java \
  's/char\[\] c = pinPad\.toCharsAndWipe\(\);/char[] c = new char[pinPad.length()]; for (int i = 0; i < c.length; i++) c[i] = pinPad.charAt(i);/' || fails=$((fails+1))
mut "M8 toString on the digits" pin_branch_never_strings_the_digits ChooserActivity.java \
  's/(    private String peekPadPin\(\) \{.*?)return new String\(c\);/$1return new StringBuilder().append(c).toString();/s' || fails=$((fails+1))
mut "M9 a wrong PIN keeps the dots" wrong_pin_clears_pad ChooserActivity.java \
  's/\n\s*clearPinPad\(\); \/\/ NWP-20261218-17: a wrong PIN empties the dots[^\n]*//' || fails=$((fails+1))
mut "M10 leaving resume keeps the pad" leaving_resume_clears_pad ChooserActivity.java \
  's/\n\s*showPinPad\(false\);\n(\s*passField\.setInputType)/\n$1/' || fails=$((fails+1))
mut "M11 opening the form drops the taken PIN" pad_locks_with_form ChooserActivity.java \
  's/\n\s*else returnPinToPad\(\);//' || fails=$((fails+1))
mut "M12 Retry reads the passphrase field" submit_reads_resume_entry ChooserActivity.java \
  's/sResumeBusy = false; resume\(resumeEntry\(\)\); return; \}/sResumeBusy = false; resume(passField.getText().toString()); return; }/' || fails=$((fails+1))
mut "M13 the keyboard nudge over the pad" no_keyboard_over_pad ChooserActivity.java \
  's/\n\s*if \(pinPadShown\) return; \/\/ NWP-20261218-17: a PIN resume has the pad[^\n]*//' || fails=$((fails+1))
mut "M14 a clear keeps the taken PIN" clear_drops_the_taken_pin ChooserActivity.java \
  's/(    private void clearPinPad\(\) \{\n\s*pinPad\.clear\(\);\n)\s*resumePinTaken = null;\n/$1/' || fails=$((fails+1))
mut "M15 a log line names the PIN" no_log_carries_a_digit ChooserActivity.java \
  's/"screen off: sign-in fields cleared \(NWP-20261117-09\)"\);/"screen off: sign-in fields cleared (NWP-20261117-09) " + resumePinTaken);/' || fails=$((fails+1))
mut "M16 the digits drawn with the eye off" pin_masked_by_default ChooserActivity.java \
  's/if \(pinPadRevealed && n > 0\) \{/if (n > 0) {/' || fails=$((fails+1))
mut "M17 the PIN resume still uses the number field" pin_resume_shows_the_pad ChooserActivity.java \
  's/\n\s*showPinPad\(needsPin\);\n\s*if \(needsPin\) logPinPadPlace[^\n]*\n\s*passField\.setInputType\(InputType\.TYPE_CLASS_TEXT \| InputType\.TYPE_TEXT_VARIATION_PASSWORD\);/\n        passField.setInputType(needsPin ? InputType.TYPE_CLASS_NUMBER : InputType.TYPE_CLASS_TEXT);/' || fails=$((fails+1))
mut "M18 the pause leaves the digits shown" pause_masks_pad ChooserActivity.java \
  's/\n\s*setPinPadRevealed\(false\); \/\/ NWP-20261218-17: the PIN pad.s digits go back to dots//' || fails=$((fails+1))
mut "M19 a peek empties the pad" peek_leaves_the_pad ChooserActivity.java \
  's/(    private String resumeEntryPeek\(\) \{\n\s*return pinPadShown \? )peekPadPin\(\)/$1takePadPin()/' || fails=$((fails+1))
mut "M20 the form opening drops the PIN instead of returning it" return_puts_the_pin_back ChooserActivity.java \
  's/(    private void returnPinToPad\(\) \{.*?)pinPad\.append\(c\);/$1;/s' || fails=$((fails+1))
mut "Q1 no place line on a second appearance" pad_place_logged_on_resume ChooserActivity.java \
  's/\n\s*if \(resumeMode && pinPadShown\) logPinPadPlace\("resume"\);//' || fails=$((fails+1))
mut "Q2 no place line on enter" pad_place_logged_on_enter ChooserActivity.java \
  's/\n\s*if \(needsPin\) logPinPadPlace\("enter"\);[^\n]*//' || fails=$((fails+1))
mut "Q3 the place line drops result_lines" place_line_exact PinPadState.java \
  's/ \+ " result_lines=" \+ place\(resultLines\)//' || fails=$((fails+1))
mut "Q4 the place line logs the PIN length" no_log_carries_a_digit ChooserActivity.java \
  's/PinPadState\.placeLine\(why, top, scroll, viewH, contentH, lines, below\)\);/PinPadState.placeLine(why, top, scroll, viewH, contentH, lines, below) + " n=" + pinPad.length());/' || fails=$((fails+1))

if [ "$fails" -ne 0 ]; then echo "FAILED: $fails mutant(s) not convicted"; exit 1; fi
echo "PASS: every mutant convicted"
