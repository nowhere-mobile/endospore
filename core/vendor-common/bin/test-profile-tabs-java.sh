#!/usr/bin/env bash
# test-profile-tabs-java.sh [--mutate] -- Profile's bottom tab bar, its routing table and tab-aware Back, run under javac
# (NWP-20261213-01).
#
# WHY THIS IS COMMITTED. docs/product-decisions.md 2026-11-20, "DECIDED: the Profile app is redesigned with four tabs
# (Session, Apps, Data, Settings) ...", and the backlog row "Profile is redesigned: four tabs and the Doorway icon
# (Session, Apps, Data, Settings), in the gate's look, dark and light". This slice is the shell only: the bar, one
# routing table, the Back rule and the tab sets. Back from Apps, Data or Settings goes to Session; Back on Session
# leaves the app; a throwaway session shows Session and Settings only; an offline session hides Data.
#
# Cases (ProfileTabs, ProfileBack and GatePalette compiled under javac):
#   T1 visible(): stored = all four, throwaway = Session and Settings, offline (with or without LOCAL) = all but Data,
#      in bar order, and allowed() agrees with it;
#   T2 the four labels, byte for byte;
#   T3 ProfileBack.decide: the Session root LEAVE, the Apps, Data and Settings roots HOME (with and without a target),
#      a sub-screen with a target TARGET, without one TAB, and SWALLOW on every screen during a sign-out;
#   T4 wantCallback is false only on the Session root with no sign-out;
#   T5 the tab roles' values in both looks, and accent on tabPill, accent and tabIdle on tabBg each 4.5:1 or more.
# Source checks on ProfileActivity with comments stripped:
#   T6 setContentView sets shownView to its own argument before any wrap, once, moves pendingTab into shownTab, and a
#      tab root nulls backTarget, records lastTab and gets tabBar(shownTab);
#   T7 finishMenuScreen draws its Back link only when pendingTab is null, and no tab's root method draws one itself;
#   T8 the default finishMenuScreen overload's parent is backToTab;
#   T9 tabRoutes has exactly four rows, one per tab, and each row's method starts with tabRoot(<that tab>);
#   T10 openTab returns during a sign-out and checks allowed(); the probe's apply re-checks allowed() for shownTab after
#       its menu redraw; goBack and syncBackCallback pass shownTab, HOME opens Session and TAB calls backToTab;
#   T11 tabBar reads GatePalette.active() and holds no literal colour and no static colour field;
#   T12 the four vectors exist: 24dp, viewport 24, a white stroke of width 1.8 and no fill;
#   T14 tabBar records the tabs it draws in barTabs, setContentView keeps a tab root's frame in tabFrame (null on a
#       sub-screen), redrawTabBar swaps that frame's bar for tabBar(shownTab), and the probe's apply calls it when
#       ProfileTabs.barStale says the bar's tabs changed.
# The probe's answer, run (T13): ProfileTabs.barStale, then the body of the probe's apply callback, lifted out of
# ProfileActivity into a harness whose showConfirm, openTab and redrawTabBar record the bar they draw. A tab shown
# before the answer that stays allowed (Settings, then a throwaway or offline answer; Apps, then an offline one) keeps
# its screen and its bar loses the tabs the answer took away; a tab the answer took away opens Session.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-profile-tabs-java.sh            # the cases and the source checks
#   bash test-profile-tabs-java.sh --mutate   # ... plus broken copies that must each FAIL by their named check
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
TABS="${PROFILE_TABS_SRC:-$SRC/ProfileTabs.java}"
BACK="${PROFILE_BACK_SRC:-$SRC/ProfileBack.java}"
PALETTE="${GATE_PALETTE_SRC:-$SRC/GatePalette.java}"
PROFILE="${PROFILE_ACTIVITY_SRC:-$SRC/ProfileActivity.java}"
DRAW="${CHOOSER_DRAWABLE_DIR:-$root/core/chooser/res/drawable}"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip: install a JDK or run it on the" \
       "build VM." >&2
  exit 2
fi
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 for the source checks -- refusing to report" >&2; exit 2; }
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }

CASES=$(mktemp -p "$W" ProfileTabsCases.XXXXXX) || exit 2
cat > "$CASES" <<'JAVA'
package com.nowhere.chooser;

import java.util.Arrays;

public class ProfileTabsCases {
    static int n = 0;
    static java.util.Set<String> failed = new java.util.TreeSet<>();
    static void eq(String id, String what, Object got, Object want) {
        n++;
        if (!want.equals(got)) {
            failed.add(id);
            System.out.println("--- FAIL " + id + " " + what + ": got " + got + ", want " + want);
        }
    }
    static double lum(int c) {
        double[] v = { ((c >> 16) & 255) / 255.0, ((c >> 8) & 255) / 255.0, (c & 255) / 255.0 };
        for (int i = 0; i < 3; i++) v[i] = v[i] <= 0.04045 ? v[i] / 12.92 : Math.pow((v[i] + 0.055) / 1.055, 2.4);
        return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2];
    }
    static double ratio(int a, int b) {
        double x = lum(a), y = lum(b);
        return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
    }
    static void contrast(String what, int fg, int bg) {
        n++;
        double r = ratio(fg, bg);
        if (r < 4.5) {
            failed.add("T5");
            System.out.printf("--- FAIL T5 %s: %.2f:1, want 4.5:1 or more%n", what, r);
        }
    }
    static String hex(int c) { return String.format("%08X", c); }

    public static void main(String[] a) {
        final ProfileTabs.Tab S = ProfileTabs.Tab.SESSION, A = ProfileTabs.Tab.APPS, D = ProfileTabs.Tab.DATA,
                T = ProfileTabs.Tab.SETTINGS;
        // T1 the four sets, in bar order; allowed() agrees with visible().
        boolean[][] flags = { {false, false}, {true, false}, {false, true}, {true, true} };
        String[] names = { "stored", "throwaway", "offline", "offline+local" };
        ProfileTabs.Tab[][] want = { {S, A, D, T}, {S, T}, {S, A, T}, {S, A, T} };
        for (int i = 0; i < 4; i++) {
            ProfileTabs.Tab[] got = ProfileTabs.visible(flags[i][0], flags[i][1]);
            eq("T1", names[i] + " visible", Arrays.toString(got), Arrays.toString(want[i]));
            for (ProfileTabs.Tab t : ProfileTabs.Tab.values())
                eq("T1", names[i] + " allowed(" + t + ")", ProfileTabs.allowed(t, flags[i][0], flags[i][1]),
                        Arrays.asList(want[i]).contains(t));
        }
        eq("T1", "the enum's order", Arrays.toString(ProfileTabs.Tab.values()), Arrays.toString(new Object[] {S, A, D, T}));
        // T2 the labels: the decision's four words.
        eq("T2", "label SESSION", ProfileTabs.label(S), "Session");
        eq("T2", "label APPS", ProfileTabs.label(A), "Apps");
        eq("T2", "label DATA", ProfileTabs.label(D), "Data");
        eq("T2", "label SETTINGS", ProfileTabs.label(T), "Settings");
        // T3 decide.
        for (boolean target : new boolean[] {false, true}) {
            eq("T3", "Session root, target=" + target, ProfileBack.decide(false, S, target), ProfileBack.Act.LEAVE);
            for (ProfileTabs.Tab t : new ProfileTabs.Tab[] {A, D, T})
                eq("T3", t + " root, target=" + target, ProfileBack.decide(false, t, target), ProfileBack.Act.HOME);
        }
        eq("T3", "a sub-screen with a target", ProfileBack.decide(false, null, true), ProfileBack.Act.TARGET);
        eq("T3", "a sub-screen without a target", ProfileBack.decide(false, null, false), ProfileBack.Act.TAB);
        ProfileTabs.Tab[] roots = { S, A, D, T, null };
        for (ProfileTabs.Tab t : roots)
            for (boolean target : new boolean[] {false, true})
                eq("T3", "sign-out, root=" + t + " target=" + target, ProfileBack.decide(true, t, target),
                        ProfileBack.Act.SWALLOW);
        // T4 wantCallback.
        for (ProfileTabs.Tab t : roots) {
            eq("T4", "root=" + t, ProfileBack.wantCallback(false, t), t != S);
            eq("T4", "sign-out, root=" + t, ProfileBack.wantCallback(true, t), true);
        }
        // T5 the tab roles and their contrast.
        GatePalette L = GatePalette.LIGHT, K = GatePalette.DARK;
        eq("T5", "LIGHT tabBg", hex(L.tabBg), "FFFFFFFF");
        eq("T5", "LIGHT tabLn", hex(L.tabLn), "FFCDD6E0");
        eq("T5", "LIGHT tabPill", hex(L.tabPill), "FFDCEFE8");
        eq("T5", "LIGHT tabIdle", hex(L.tabIdle), "FF5A6878");
        eq("T5", "DARK tabBg", hex(K.tabBg), "FF0D1218");
        eq("T5", "DARK tabLn", hex(K.tabLn), "FF1E2731");
        eq("T5", "DARK tabPill", hex(K.tabPill), "FF0E2A23");
        eq("T5", "DARK tabIdle", hex(K.tabIdle), "FF8FA0AE");
        for (GatePalette p : new GatePalette[] {L, K}) {
            String look = p == L ? "LIGHT" : "DARK";
            contrast(look + " accent on tabPill", p.accent, p.tabPill);
            contrast(look + " accent on tabBg", p.accent, p.tabBg);
            contrast(look + " tabIdle on tabBg", p.tabIdle, p.tabBg);
        }
        if (!failed.isEmpty()) { System.out.println(failed + " failed, of " + n + " cases"); System.exit(1); }
        System.out.println("ok " + n + " cases");
    }
}
JAVA

HARNESS=$(mktemp -p "$W" ProbeHarness.XXXXXX) || exit 2
cat > "$HARNESS" <<'JAVA'
package com.nowhere.chooser;

public class ProbeHarness {
    // Stand-ins for the members the apply body touches; ProfileTabs is the real class.
    static final class OtaUpdate { static Object parse(java.util.List<String> l) { return null; } }
    static final class Result {
        final String sessionType; final boolean offline; final String name; final java.util.List<String> otaLines;
        Result(String t, boolean o) { sessionType = t; offline = o; name = null; otaLines = java.util.Collections.emptyList(); }
    }
    final Object confirmView = new Object();
    Object shownView, updateStatus;
    String sessionType = "CHECKING", sessionName;
    boolean offlineSession, probed, updateFresh, loggingOff; // updateFresh: NWP-20270101-09
    ProfileTabs.Tab shownTab;
    ProfileTabs.Tab[] barTabs;
    int contentDraws;

    void root(ProfileTabs.Tab t) {
        shownTab = t;
        shownView = t == ProfileTabs.Tab.SESSION ? confirmView : new Object();
        barTabs = ProfileTabs.visible("LOCAL".equals(sessionType), offlineSession);
        contentDraws++;
    }
    void showConfirm() { root(ProfileTabs.Tab.SESSION); }
    void openTab(ProfileTabs.Tab t) {
        if (loggingOff) return;
        if (!ProfileTabs.allowed(t, "LOCAL".equals(sessionType), offlineSession)) t = ProfileTabs.Tab.SESSION;
        root(t);
    }
    void redrawTabBar() {
        if (shownTab == null) return;
        barTabs = ProfileTabs.visible("LOCAL".equals(sessionType), offlineSession);
    }
    void subScreen() { shownTab = null; shownView = new Object(); contentDraws++; }
    void sweepGoogleMarks() {}
    void openUpdateIfAsked() {}
    void openDataIfAsked() {} // NWP-20261218-10: the free-full notice's tap, a no-op here

    void apply(Result r) {
//BODY
    }
}
JAVA

PROBE=$(mktemp -p "$W" ProbeCases.XXXXXX) || exit 2
cat > "$PROBE" <<'JAVA'
package com.nowhere.chooser;

import java.util.Arrays;

public class ProbeCases {
    static int n = 0;
    static boolean bad = false;
    static void eq(String what, Object got, Object want) {
        n++;
        if (!want.equals(got)) { bad = true; System.out.println("--- FAIL T13 " + what + ": got " + got + ", want " + want); }
    }
    public static void main(String[] a) {
        final ProfileTabs.Tab S = ProfileTabs.Tab.SESSION, A = ProfileTabs.Tab.APPS, D = ProfileTabs.Tab.DATA,
                T = ProfileTabs.Tab.SETTINGS;
        ProfileTabs.Tab[] all = ProfileTabs.visible(false, false);
        // barStale on its own.
        eq("barStale: no tab root", ProfileTabs.barStale(null, all, true, false), false);
        eq("barStale: the same set", ProfileTabs.barStale(T, all, false, false), false);
        eq("barStale: a throwaway after all four", ProfileTabs.barStale(T, all, true, false), true);
        eq("barStale: offline after all four", ProfileTabs.barStale(A, all, true, true), true);
        eq("barStale: no bar drawn", ProfileTabs.barStale(S, null, false, false), true);
        // The callback. Each row: the tab opened while CHECKING, the answer (sessionType, offline), then the tab, the
        // bar's tabs and whether the tab's content was drawn again.
        Object[][] seq = {
            {T, "LOCAL", false, T, new ProfileTabs.Tab[] {S, T}, false},
            {T, "LOCAL", true, T, new ProfileTabs.Tab[] {S, A, T}, false},
            {A, "LOCAL", true, A, new ProfileTabs.Tab[] {S, A, T}, false},
            {A, "LOCAL", false, S, new ProfileTabs.Tab[] {S, T}, true},
            {D, "LOCAL", true, S, new ProfileTabs.Tab[] {S, A, T}, true},
            {D, "STORED", false, D, new ProfileTabs.Tab[] {S, A, D, T}, false},
            {S, "LOCAL", false, S, new ProfileTabs.Tab[] {S, T}, true},
        };
        for (Object[] c : seq) {
            ProbeHarness h = new ProbeHarness();
            h.showConfirm();
            h.openTab((ProfileTabs.Tab) c[0]);
            int draws = h.contentDraws;
            h.apply(new ProbeHarness.Result((String) c[1], (Boolean) c[2]));
            String what = c[0] + " then " + c[1] + ((Boolean) c[2] ? " offline" : "");
            eq(what + ": the tab", h.shownTab, c[3]);
            eq(what + ": the bar", Arrays.toString(h.barTabs), Arrays.toString((ProfileTabs.Tab[]) c[4]));
            eq(what + ": the content drawn again", h.contentDraws > draws, c[5]);
        }
        // A sub-screen has no bar: the answer opens nothing.
        ProbeHarness h = new ProbeHarness();
        h.showConfirm();
        h.openTab(T);
        h.subScreen();
        int draws = h.contentDraws;
        h.apply(new ProbeHarness.Result("LOCAL", false));
        eq("a sub-screen: the tab", String.valueOf(h.shownTab), "null");
        eq("a sub-screen: the content drawn again", h.contentDraws > draws, false);
        if (bad) { System.out.println("T13 failed, of " + n + " cases"); System.exit(1); }
        System.out.println("ok " + n + " probe cases");
    }
}
JAVA

PINS=$(mktemp -p "$W" pins.XXXXXX) || exit 2
cat > "$PINS" <<'PY'
import os, re, sys

profile, draw = sys.argv[1], sys.argv[2]
bad = set()

def fail(tid, what):
    bad.add(tid)
    print("--- FAIL %s %s" % (tid, what))

def strip(src):
    """Comments out, string and char literals kept, line breaks kept."""
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
        elif src.startswith("/*", i):
            j = src.find("*/", i + 2)
            j = n if j < 0 else j + 2
            out.append("\n" * src.count("\n", i, j))
            i = j
        elif c in "\"'":
            j = i + 1
            while j < n and src[j] != c:
                j += 2 if src[j] == "\\" else 1
            out.append(src[i:j + 1])
            i = j + 1
        else:
            out.append(c)
            i += 1
    return "".join(out)

src = strip(open(profile, encoding="utf-8").read())
lines = src.split("\n")

def method(sig):
    """The member whose declaration line contains sig, through the first line that is exactly '    }'."""
    for k, ln in enumerate(lines):
        if sig in ln and ln.startswith("    ") and not ln.startswith("     "):
            body = []
            for m in lines[k:]:
                body.append(m)
                if m == "    }":
                    return "\n".join(body)
            return "\n".join(body)
    return ""

def block(text, opener):
    """The text inside the braces of the first `opener ... {`, '' when absent."""
    i = text.find(opener)
    if i < 0:
        return ""
    i = text.find("{", i)
    if i < 0:
        return ""
    depth, j = 0, i
    while j < len(text):
        if text[j] == "{":
            depth += 1
        elif text[j] == "}":
            depth -= 1
            if depth == 0:
                return text[i + 1:j]
        j += 1
    return ""

def stmts(text):
    return [s.strip() for s in text.split("\n") if s.strip()]

def apply_body():
    """The body of the probe's apply callback: the lambda it posts with runOnUiThread."""
    return block(block(method("private void probeSession()"), "public void apply(ProfileProbe.Result r)"),
                 "runOnUiThread(() ->")

if len(sys.argv) > 3 and sys.argv[3] == "--body":
    body = apply_body()
    if not body.strip():
        print("--- FAIL T13 no apply(ProfileProbe.Result) callback with a runOnUiThread body in probeSession")
        sys.exit(1)
    sys.stdout.write(body)
    sys.exit(0)

# T6 setContentView.
scv = method("public void setContentView(android.view.View view)")
if not scv:
    fail("T6", "no setContentView(android.view.View) override")
else:
    st = stmts(scv)
    sv = [k for k, s in enumerate(st) if s == "shownView = view;"]
    wraps = [k for k, s in enumerate(st) if re.match(r"view\s*=", s)]
    sup = [k for k, s in enumerate(st) if s == "super.setContentView(view);"]
    if len(sv) != 1:
        fail("T6", "shownView = view; appears %d times in setContentView, want once" % len(sv))
    if any(re.match(r"shownView\s*=", s) and s != "shownView = view;" for s in st):
        fail("T6", "shownView is set to something other than the caller's view")
    if not wraps or not sv or sv[0] > min(wraps):
        fail("T6", "shownView = view; is not before the wrap (view = <the framed root>)")
    if len(sup) != 1 or (wraps and sup[0] < max(wraps)):
        fail("T6", "super.setContentView(view); is not once, after the wrap")
    for need in ("backTarget = pendingBack;", "pendingBack = null;", "shownTab = pendingTab;", "pendingTab = null;"):
        if need not in st:
            fail("T6", "setContentView lost " + need)
    tab = block(scv, "if (shownTab != null)")
    ts = stmts(tab)
    if "backTarget = null;" not in ts:
        fail("T6", "a tab root keeps its backTarget (no backTarget = null; under if (shownTab != null))")
    if "lastTab = shownTab;" not in ts:
        fail("T6", "a tab root does not record lastTab")
    if "tabBar(shownTab)" not in tab:
        fail("T6", "a tab root is not given tabBar(shownTab)")
    if not any(re.match(r"view\s*=", s) for s in ts):
        fail("T6", "the wrap is not inside if (shownTab != null)")
    if "backTarget = pendingBack;" in st and "shownTab = pendingTab;" in st and \
            st.index("shownTab = pendingTab;") < st.index("backTarget = pendingBack;"):
        fail("T6", "shownTab is read before backTarget takes pendingBack")

# T7 finishMenuScreen: the Back link only when pendingTab is null; no tab root draws its own.
fin = method("private void finishMenuScreen(LinearLayout ll, Runnable onBack, LinearLayout head)")
guard = block(fin, "if (pendingTab == null)")
if not fin:
    fail("T7", "no finishMenuScreen(ll, onBack, head)")
elif "backLink(back, onBack);" not in guard or "ll.addView(back" not in guard:
    fail("T7", "finishMenuScreen's Back link is not under if (pendingTab == null)")
else:
    rest = fin.replace(guard, "")
    if "backLink(" in rest or "addView(back" in rest:
        fail("T7", "finishMenuScreen draws a Back link outside if (pendingTab == null)")

# T8 the default overload.
fd = method("private void finishMenuScreen(LinearLayout ll) {")
if "finishMenuScreen(ll, this::backToTab);" not in stmts(fd):
    fail("T8", "the default finishMenuScreen overload's parent is not this::backToTab")

# T9 the routing table.
rows = re.findall(r"tabRoutes\.put\(ProfileTabs\.Tab\.(\w+),\s*this::(\w+)\);", src)
if len(re.findall(r"tabRoutes\.put\(", src)) != 4 or sorted(t for t, _ in rows) != ["APPS", "DATA", "SESSION", "SETTINGS"]:
    fail("T9", "tabRoutes is not exactly four rows, one per tab: %r" % rows)
for t, m in rows:
    body = method("private void %s() {" % m)
    st = stmts(body)
    if len(st) < 2 or st[1] != "tabRoot(ProfileTabs.Tab.%s);" % t:
        fail("T9", "%s's route %s() does not start with tabRoot(ProfileTabs.Tab.%s);" % (t, m, t))
    if "backLink(" in body:
        fail("T7", "%s's root %s() draws a Back link of its own" % (t, m))
tr = stmts(method("private void tabRoot(ProfileTabs.Tab t)"))
if "pendingTab = t;" not in tr:
    fail("T9", "tabRoot does not set pendingTab")

# T10 openTab, the probe, goBack and syncBackCallback.
ot = stmts(method("private void openTab(ProfileTabs.Tab t)"))
allowed = 'if (!ProfileTabs.allowed(t, "LOCAL".equals(sessionType), offlineSession)) t = ProfileTabs.Tab.SESSION;'
run = "tabRoutes.get(t).run();"
if "if (loggingOff) return;" not in ot:
    fail("T10", "openTab does not return during a sign-out")
if allowed not in ot:
    fail("T10", "openTab does not check ProfileTabs.allowed() for this session")
if run not in ot or (allowed in ot and ot.index(allowed) > ot.index(run)) or \
        ("if (loggingOff) return;" in ot and ot.index("if (loggingOff) return;") > ot.index(run)):
    fail("T10", "openTab does not run the route after its checks")
bt = stmts(method("private void backToTab()"))
if "openTab(lastTab == null ? ProfileTabs.Tab.SESSION : lastTab);" not in bt:
    fail("T10", "backToTab does not open lastTab, Session before any")
probe = method("private void probeSession()")
apply_ = block(probe, "public void apply(ProfileProbe.Result r)")
redraw = apply_.find("if (shownView == confirmView) showConfirm();")
chk = apply_.find('ProfileTabs.allowed(shownTab, "LOCAL".equals(sessionType), offlineSession)')
if redraw < 0 or chk < redraw or "shownTab != null" not in apply_[redraw:] or \
        "openTab(ProfileTabs.Tab.SESSION);" not in apply_[chk:]:
    fail("T10", "the probe's apply does not re-check allowed() for shownTab after its redraw")
gb = method("private void goBack()")
if "ProfileBack.decide(loggingOff, shownTab, backTarget != null)" not in gb:
    fail("T10", "goBack does not ask ProfileBack.decide with shownTab")
if "case HOME: openTab(ProfileTabs.Tab.SESSION); return;" not in gb or "case TAB: backToTab(); return;" not in gb:
    fail("T10", "goBack's HOME does not open Session or its TAB does not call backToTab")
if "ProfileBack.wantCallback(loggingOff, shownTab)" not in method("private void syncBackCallback()"):
    fail("T10", "syncBackCallback does not ask wantCallback with shownTab")

# T11 the bar's colours.
bar = method("private android.view.View tabBar(ProfileTabs.Tab active)")
if not bar:
    fail("T11", "no tabBar(ProfileTabs.Tab)")
else:
    if "GatePalette.active()" not in bar:
        fail("T11", "tabBar does not read GatePalette.active()")
    lit = re.findall(r"0x[0-9A-Fa-f]{6,8}|\bColor\.\w+|parseColor|#[0-9A-Fa-f]{6}", bar)
    if lit:
        fail("T11", "tabBar holds a literal colour: %r" % lit)
    stat = re.findall(r"\b(BG|INK|MUTED|ACCENT|ON_ACCENT|FIELD_BG|FIELD_LN|HINT|FIELD_TX|DANGER)\b", bar)
    if stat:
        fail("T11", "tabBar reads a static colour field, not the palette: %r" % sorted(set(stat)))

# T12 the vectors.
for name in ("session", "apps", "data", "settings"):
    f = os.path.join(draw, "ic_tab_%s.xml" % name)
    if not os.path.isfile(f):
        fail("T12", "res/drawable/ic_tab_%s.xml does not exist" % name)
        continue
    x = open(f, encoding="utf-8").read()
    for need in ('android:width="24dp"', 'android:height="24dp"', 'android:viewportWidth="24"',
                 'android:viewportHeight="24"', 'android:strokeColor="#FFFFFFFF"', 'android:strokeWidth="1.8"'):
        if need not in x:
            fail("T12", "ic_tab_%s.xml lacks %s" % (name, need))
    for fc in re.findall(r'android:fillColor="([^"]*)"', x):
        if fc != "#00000000":
            fail("T12", "ic_tab_%s.xml has a fill %s" % (name, fc))
    if x.count("<path") < 1:
        fail("T12", "ic_tab_%s.xml has no path" % name)

# T14 the bar's redraw in place.
if "barTabs = ProfileTabs.visible(\"LOCAL\".equals(sessionType), offlineSession);" not in stmts(bar) or \
        not re.search(r"for \(ProfileTabs\.Tab t : barTabs\)", bar):
    fail("T14", "tabBar does not record the tabs it draws in barTabs")
if "tabFrame = null;" not in stmts(scv) or "tabFrame = framed;" not in stmts(block(scv, "if (shownTab != null)")):
    fail("T14", "setContentView does not keep a tab root's frame in tabFrame, null on a sub-screen")
rd = method("private void redrawTabBar()")
rs = stmts(rd)
if "framed.removeViewAt(1);" not in rs or \
        "framed.addView(tabBar(shownTab), new LinearLayout.LayoutParams(MATCH, WRAP));" not in rs or \
        "tabFrame" not in rd:
    fail("T14", "redrawTabBar does not swap tabFrame's bar for tabBar(shownTab)")
ab = apply_body()
stale = ab.find('ProfileTabs.barStale(shownTab, barTabs, "LOCAL".equals(sessionType), offlineSession)')
gone = ab.find('ProfileTabs.allowed(shownTab, "LOCAL".equals(sessionType), offlineSession)')
if stale < 0 or gone < 0 or stale < gone or "redrawTabBar();" not in ab[stale:]:
    fail("T14", "the probe's apply does not redraw the bar when barStale, after its allowed() check")

if bad:
    print("source: FAILED " + " ".join(sorted(bad)))
    sys.exit(1)
print("source: ok")
PY

# cases <tabs> <back> <palette> <profile> -> 0 pass, 1 a case failed or a class is missing, 3 did not compile.
cases() {
  local tabs="$1" back="$2" pal="$3" prof="$4" d out rc f body
  for f in "$tabs" "$back" "$pal"; do
    [ -f "$f" ] || { echo "--- FAIL T1 $(basename "$f") does not exist"; return 1; }
  done
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$tabs" "$d/src/com/nowhere/chooser/ProfileTabs.java"
  cp "$back" "$d/src/com/nowhere/chooser/ProfileBack.java"
  cp "$pal" "$d/src/com/nowhere/chooser/GatePalette.java"
  cp "$CASES" "$d/src/com/nowhere/chooser/ProfileTabsCases.java"
  cp "$PROBE" "$d/src/com/nowhere/chooser/ProbeCases.java"
  # T13: the probe's apply body, lifted out of ProfileActivity into the harness.
  if ! body=$(python3 "$PINS" "$prof" /nonexistent --body); then
    echo "$body"; rm -rf "$d"; return 1
  fi
  BODY="$body" python3 -c 'import os, sys; t = open(sys.argv[1], encoding="utf-8").read(); open(sys.argv[2], "w", encoding="utf-8").write(t.replace("//BODY", os.environ["BODY"]))' \
    "$HARNESS" "$d/src/com/nowhere/chooser/ProbeHarness.java" || { rm -rf "$d"; return 3; }
  if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java; then
    rm -rf "$d"; return 3
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.ProfileTabsCases 2>&1)
  rc=$?
  echo "$out"
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.ProbeCases 2>&1) || rc=1
  echo "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

# suite <tabs> <back> <palette> <profile> <drawable dir> -> 0 pass, 1 a check failed, 3 no compile.
suite() {
  local rc src
  echo "== cases"
  cases "$1" "$2" "$3" "$4"; rc=$?
  [ "$rc" -eq 3 ] && return 3
  echo "== source checks"
  python3 "$PINS" "$4" "$5"; src=$?
  [ "$src" -eq 0 ] || rc=1
  return "$rc"
}

suite "$TABS" "$BACK" "$PALETTE" "$PROFILE" "$DRAW"; rc=$?
[ "$rc" -eq 0 ] || { echo "FAILED (rc=$rc)"; exit 1; }
echo "PASS"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named --- FAIL; one that does not apply or compile is a failure)"

# mut <label> <check> <tabs|back|palette|profile|draw> <perl-expr> -> 0 when convicted by <check> (or, for the
# control, when check is "-" and the copy still passes).
mut() {
  local label="$1" check="$2" which="$3" expr="$4" d orig c o rc
  local tb="$TABS" bk="$BACK" pl="$PALETTE" pr="$PROFILE" dr="$DRAW"
  case "$which" in
    tabs) orig="$TABS" ;; back) orig="$BACK" ;; palette) orig="$PALETTE" ;; profile) orig="$PROFILE" ;;
    draw) orig="$DRAW/ic_tab_settings.xml" ;;
  esac
  d=$(mktemp -d -p "$W") || return 1
  if [ "$which" = draw ]; then cp -r "$DRAW" "$d/drawable"; c="$d/drawable/ic_tab_settings.xml"; dr="$d/drawable"
  else c="$d/$(basename "$orig")"; cp "$orig" "$c"; fi
  if ! perl -0pi -e "$expr" "$c"; then
    echo "  ERROR     $label -- perl failed on the mutation"; rm -rf "$d"; return 1
  fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $label -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  case "$which" in tabs) tb="$c" ;; back) bk="$c" ;; palette) pl="$c" ;; profile) pr="$c" ;; esac
  o=$(suite "$tb" "$bk" "$pl" "$pr" "$dr" 2>&1); rc=$?
  rm -rf "$d"
  if [ "$check" = - ]; then
    [ "$rc" -eq 0 ] && { echo "  passes    $label (control)"; return 0; }
    echo "  BROKEN    $label -- the control failed (rc=$rc)"; printf '%s\n' "$o" | grep -- '--- FAIL' | sed 's/^/            /'
    return 1
  fi
  case "$rc" in
    1) if [[ "$o" == *"--- FAIL $check "* ]]; then echo "  CONVICTED $label (by $check)"; return 0; fi
       echo "  BROKEN    $label -- rc=1 without a --- FAIL $check"
       printf '%s\n' "$o" | grep -- '--- FAIL' | sed 's/^/            /'; return 1 ;;
    0) echo "  SURVIVED  $label"; return 1 ;;
    *) echo "  BROKEN    $label -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
}
fails=0
mut "N1 visible(local) adds DATA" T1 tabs \
  's/THROWAWAY = \{ Tab\.SESSION, Tab\.SETTINGS \};/THROWAWAY = { Tab.SESSION, Tab.DATA, Tab.SETTINGS };/' || fails=$((fails+1))
mut "N2 offline keeps DATA" T1 tabs \
  's/OFFLINE = \{ Tab\.SESSION, Tab\.APPS, Tab\.SETTINGS \};/OFFLINE = { Tab.SESSION, Tab.APPS, Tab.DATA, Tab.SETTINGS };/' \
  || fails=$((fails+1))
mut "N3 a non-Session root returns LEAVE" T3 back 's/if \(root != null\) return Act\.HOME;/if (root != null) return Act.LEAVE;/' \
  || fails=$((fails+1))
mut "N4 the SESSION root returns HOME" T3 back \
  's/if \(root == ProfileTabs\.Tab\.SESSION\) return Act\.LEAVE;/if (root == ProfileTabs.Tab.SESSION) return Act.HOME;/' \
  || fails=$((fails+1))
mut "N5 no target returns HOME" T3 back 's/return Act\.TAB;/return Act.HOME;/' || fails=$((fails+1))
mut "N6 wantCallback true on Session" T4 back 's/return loggingOff \|\| root != ProfileTabs\.Tab\.SESSION;/return true;/' \
  || fails=$((fails+1))
mut "N7 backTarget kept on a tab root" T6 profile 's/\n[ \t]*backTarget = null;\n[ \t]*lastTab = shownTab;\n/\n            lastTab = shownTab;\n/' \
  || fails=$((fails+1))
mut "N8 shownView = the wrapped root" T6 profile \
  's/\n[ \t]*shownView = view;\n/\n/; s/(\n[ \t]*view = framed;\n)/$1        shownView = view;\n/' || fails=$((fails+1))
mut "N9 the DATA target's tabRoot removed" T9 profile 's/\n[ \t]*tabRoot\(ProfileTabs\.Tab\.DATA\);\n/\n/' || fails=$((fails+1))
mut "N10 the link drawn on a tab root" T7 profile 's/if \(pendingTab == null\) \{/if (true) {/' || fails=$((fails+1))
mut "N11 openTab skips allowed()" T10 profile \
  's/\n[ \t]*if \(!ProfileTabs\.allowed\(t, "LOCAL"\.equals\(sessionType\), offlineSession\)\) t = ProfileTabs\.Tab\.SESSION;\n/\n/' \
  || fails=$((fails+1))
mut "N12 LIGHT tabPill 0xFFB7DDCF" T5 palette 's/tabPill    = light \? 0xFFDCEFE8/tabPill    = light ? 0xFFB7DDCF/' \
  || fails=$((fails+1))
mut "N13 the probe's allowed() check removed" T10 profile \
  's/\n[ \t]*if \(shownTab != null && !ProfileTabs\.allowed\(shownTab, [^\n]*\n[ \t]*openTab\(ProfileTabs\.Tab\.SESSION\);\n/\n/' \
  || fails=$((fails+1))
mut "N14 the bar paints a literal colour" T11 profile 's/(row\.setBackgroundColor\()p\.tabBg\)/${1}0xFF0D1218)/' || fails=$((fails+1))
mut "N15 the settings vector's stroke thinned" T12 draw 's/android:strokeWidth="1\.8"/android:strokeWidth="2"/' || fails=$((fails+1))
mut "N16 the default overload goes to Session" T8 profile 's/finishMenuScreen\(ll, this::backToTab\);/finishMenuScreen(ll, this::showConfirm);/' \
  || fails=$((fails+1))
mut "N17 barStale never stale" T13 tabs 's/if \(shown == null\) return false;/if (true) return false;/' || fails=$((fails+1))
mut "N18 the probe's bar redraw removed" T13 profile \
  's/\n[ \t]*else if \(ProfileTabs\.barStale\([^\n]*\n[ \t]*redrawTabBar\(\);\n/\n/' || fails=$((fails+1))
mut "N19 redrawTabBar keeps the old bar" T14 profile 's/\n[ \t]*framed\.removeViewAt\(1\);\n/\n/' || fails=$((fails+1))
mut "N20 tabBar does not record barTabs" T14 profile \
  's/\n[ \t]*barTabs = ProfileTabs\.visible\("LOCAL"\.equals\(sessionType\), offlineSession\);\n([ \t]*)for \(ProfileTabs\.Tab t : barTabs\)/\n$1for (ProfileTabs.Tab t : ProfileTabs.visible("LOCAL".equals(sessionType), offlineSession))/' \
  || fails=$((fails+1))
mut "C1 control: a comment edit" - profile 's|(// NWP-20261213-01: the one routing table)|$1 (control edit)|' || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
