#!/usr/bin/env bash
# test-report-pager-java.sh [--mutate] -- PAST REPORTS on the Report-an-issue screen shows the newest five, and each tap
# on "Show older" adds five, until none remain (NWP-20261218-19).
#
# WHY THIS IS COMMITTED. Backlog row "Report an issue lists every past report, up to 50, at the foot of the screen"
# (Chester, 2026-11-15: "Can we have some kind of paging?"; on 2026-11-25 he chose paging over a separate screen).
# Before this slice ProfileActivity.ticketTable rendered every stored report, up to MAX_TICKETS (50).
#
# WHAT RUNS.
#   1. ReportPager.java (pure java.lang) is compiled ALONE and ReportPagerCases (below) runs over it: P0, P5, P6, P50,
#      PEND (taps past the end) and PNEG (negative and very large inputs).
#   2. ProfileActivity.ticketTable is LIFTED byte for byte (from its signature to the first line that is exactly "    }")
#      into a harness class over small Android and org.json stubs (below), compiled with ReportPager, and driven: the
#      harness counts the report rows and the "Show older" row in the card, and taps that row through its real click
#      listener. T0, T5, T6, T50, TORD (newest first), TONE (one header, one card), TREOPEN (a new screen starts at five).
#   ProfileActivity itself needs Android and cannot be compiled here; the merger's build host compiles the whole app.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS (exit 2), like the other javac suites.
#
#   bash test-report-pager-java.sh            # the cases
#   bash test-report-pager-java.sh --mutate   # ... plus broken copies that must each FAIL them
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/src/com/nowhere/chooser"
RP="${RP:-$SRC/ReportPager.java}"
PA="${PA:-$SRC/ProfileActivity.java}"
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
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
"$JAVAC" -version >/dev/null 2>&1 || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
[ -f "$PA" ] || { echo "FAIL: missing $PA" >&2; exit 2; }

# The one temp root: every class dir and every mutant live inside it, and the EXIT trap removes it on every path.
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); echo "  ok    $1"; }
no(){ FAIL=$((FAIL+1)); echo "  FAIL  $1"; }

# ⚠ Every match reads its input to the end (a here-string or a count, never `cmd | grep -q`).
count(){ local n; n=$(grep -cF -- "$2" <<<"$1"); echo "${n:-0}"; }
# tally <case output>: add its ok and FAIL lines to the totals.
tally(){ printf '%s\n' "$1"; PASS=$((PASS + $(count "$1" '  ok    '))); FAIL=$((FAIL + $(count "$1" '  FAIL  '))); }

PAGER_CASES='package com.nowhere.chooser;

public class ReportPagerCases {
    static int fails = 0;
    static void eq(String id, int got, int want, String why) {
        boolean c = got == want;
        System.out.println((c ? "  ok    " : "  FAIL  ") + id + " " + why + ": got " + got + ", want " + want);
        if (!c) fails++;
    }
    static void is(String id, boolean got, boolean want, String why) {
        boolean c = got == want;
        System.out.println((c ? "  ok    " : "  FAIL  ") + id + " " + why + ": got " + got + ", want " + want);
        if (!c) fails++;
    }

    public static void main(String[] a) {
        eq("P0", ReportPager.shown(0, 0), 0, "0 reports show 0");
        is("P0", ReportPager.hasMore(0, 0), false, "0 reports: no Show older");
        eq("P5", ReportPager.shown(5, 0), 5, "5 reports show 5");
        is("P5", ReportPager.hasMore(5, 0), false, "5 reports: no Show older");
        eq("P6", ReportPager.shown(6, 0), 5, "6 reports show 5 first");
        is("P6", ReportPager.hasMore(6, 0), true, "6 reports: Show older at first");
        eq("P6", ReportPager.shown(6, 1), 6, "6 reports show 6 after one tap");
        is("P6", ReportPager.hasMore(6, 1), false, "6 reports: no Show older after one tap");
        eq("P50", ReportPager.shown(50, 0), 5, "50 reports show 5 first");
        for (int t = 1; t <= 9; t++) {
            eq("P50", ReportPager.shown(50, t), 5 + 5 * t, "50 reports after " + t + " tap(s)");
            is("P50", ReportPager.hasMore(50, t), t < 9, "50 reports: Show older after " + t + " tap(s)");
        }
        for (int t = 10; t <= 12; t++) {
            eq("PEND", ReportPager.shown(50, t), 50, "50 reports after " + t + " taps stay 50");
            is("PEND", ReportPager.hasMore(50, t), false, "50 reports: no Show older after " + t + " taps");
            eq("PEND", ReportPager.shown(6, t), 6, "6 reports after " + t + " taps stay 6");
            is("PEND", ReportPager.hasMore(6, t), false, "6 reports: no Show older after " + t + " taps");
        }
        eq("PNEG", ReportPager.shown(-1, 0), 0, "a negative total shows 0");
        is("PNEG", ReportPager.hasMore(-1, 0), false, "a negative total: no Show older");
        eq("PNEG", ReportPager.shown(50, -3), 5, "negative taps count as 0");
        eq("PNEG", ReportPager.shown(50, Integer.MAX_VALUE), 50, "Integer.MAX_VALUE taps do not overflow");
        is("PNEG", ReportPager.hasMore(50, Integer.MAX_VALUE), false, "Integer.MAX_VALUE taps: no Show older");
        if (fails > 0) System.exit(1);
    }
}'

echo "== ReportPager under javac =="
if [ -f "$RP" ]; then
  d=$(mktemp -d -p "$W") || exit 2
  mkdir -p "$d/src/com/nowhere/chooser" "$d/classes" || exit 2
  cp -- "$RP" "$d/src/com/nowhere/chooser/ReportPager.java" || exit 2
  printf '%s\n' "$PAGER_CASES" > "$d/src/com/nowhere/chooser/ReportPagerCases.java" || exit 2
  out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/classes" "$d"/src/com/nowhere/chooser/*.java 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then
    tally "$("$JAVA" -Djava.io.tmpdir="$W" -cp "$d/classes" com.nowhere.chooser.ReportPagerCases)"
  else
    printf '%s\n' "$out"; no "P* ReportPager.java does not compile alone"
  fi
  if [ "$(count "$(cat -- "$RP")" 'import ')" -eq 0 ]; then ok "PIMP ReportPager imports nothing (java.lang only)"
  else no "PIMP ReportPager imports something"; fi
else
  no "P* no ReportPager.java at $RP"
fi

echo "== ProfileActivity.ticketTable, lifted over stubs =="
# The method: from its signature to the first line that is exactly four spaces and a brace.
TT=$(awk '/^    private void ticketTable\(LinearLayout parent\) \{$/ { on = 1 }
          on { print }
          on && /^    \}$/ { exit }' "$PA")
if [ -z "$TT" ]; then
  no "T* no 'private void ticketTable(LinearLayout parent) {' in $PA"
else
  d=$(mktemp -d -p "$W") || exit 2
  S="$d/src"; mkdir -p "$S/android/content" "$S/android/view" "$S/android/widget" "$S/android/graphics/drawable" \
    "$S/android/util" "$S/android/text" "$S/org/json" "$S/com/nowhere/chooser" "$d/classes" || exit 2
  cat > "$S/android/content/Context.java" <<'EOF'
package android.content;
public class Context {}
EOF
  cat > "$S/android/view/View.java" <<'EOF'
package android.view;
public class View {
    public interface OnClickListener { void onClick(View v); }
    public OnClickListener click;
    public View(android.content.Context c) {}
    public void setBackgroundColor(int c) {}
    public void setBackground(Object d) {}
    public void setPadding(int l, int t, int r, int b) {}
    public void setOnClickListener(OnClickListener l) { click = l; }
    public boolean performClick() { if (click == null) return false; click.onClick(this); return true; }
}
EOF
  cat > "$S/android/view/Gravity.java" <<'EOF'
package android.view;
public class Gravity { public static final int END = 8388613, CENTER = 17; }
EOF
  cat > "$S/android/view/ViewGroup.java" <<'EOF'
package android.view;
public class ViewGroup extends View {
    public final java.util.List<View> kids = new java.util.ArrayList<>();
    public ViewGroup(android.content.Context c) { super(c); }
    public void addView(View v, Object lp) { kids.add(v); }
    public void removeAllViews() { kids.clear(); }
}
EOF
  cat > "$S/android/widget/LinearLayout.java" <<'EOF'
package android.widget;
public class LinearLayout extends android.view.ViewGroup {
    public static final int VERTICAL = 1, HORIZONTAL = 0;
    public static class LayoutParams {
        public int topMargin, bottomMargin;
        public LayoutParams(int w, int h) {}
        public LayoutParams(int w, int h, float weight) {}
    }
    public LinearLayout(android.content.Context c) { super(c); }
    public void setOrientation(int o) {}
}
EOF
  cat > "$S/android/widget/TextView.java" <<'EOF'
package android.widget;
public class TextView extends android.view.View {
    public CharSequence text = "";
    public TextView(android.content.Context c) { super(c); }
    public void setText(CharSequence t) { text = t; }
    public void setTextColor(int c) {}
    public void setTextSize(int u, float s) {}
    public void setTypeface(Object t) {}
    public void setGravity(int g) {}
    public void setLetterSpacing(float s) {}
    public void setMaxLines(int n) {}
    public void setEllipsize(Object e) {}
}
EOF
  cat > "$S/android/graphics/drawable/GradientDrawable.java" <<'EOF'
package android.graphics.drawable;
public class GradientDrawable {
    public void setColor(int c) {}
    public void setCornerRadius(float r) {}
    public void setStroke(int w, int c) {}
}
EOF
  cat > "$S/android/graphics/Typeface.java" <<'EOF'
package android.graphics;
public class Typeface { public static final Typeface MONOSPACE = new Typeface(); }
EOF
  cat > "$S/android/util/TypedValue.java" <<'EOF'
package android.util;
public class TypedValue { public static final int COMPLEX_UNIT_SP = 2; }
EOF
  cat > "$S/android/text/TextUtils.java" <<'EOF'
package android.text;
public class TextUtils { public enum TruncateAt { END } }
EOF
  cat > "$S/org/json/JSONObject.java" <<'EOF'
package org.json;
public class JSONObject {
    final java.util.Map<String, Object> m = new java.util.HashMap<>();
    public JSONObject put(String k, Object v) { m.put(k, v); return this; }
    public String optString(String k, String def) { Object v = m.get(k); return v == null ? def : v.toString(); }
    public long optLong(String k, long def) { Object v = m.get(k); return v instanceof Number ? ((Number) v).longValue() : def; }
}
EOF
  cat > "$S/org/json/JSONArray.java" <<'EOF'
package org.json;
public class JSONArray {
    final java.util.List<Object> l = new java.util.ArrayList<>();
    public JSONArray put(Object o) { l.add(o); return this; }
    public int length() { return l.size(); }
    public JSONObject optJSONObject(int i) { Object o = i < l.size() ? l.get(i) : null; return o instanceof JSONObject ? (JSONObject) o : null; }
}
EOF
  {
    cat <<'EOF'
package com.nowhere.chooser;

import android.graphics.drawable.GradientDrawable;
import android.util.TypedValue;
import android.view.Gravity;
import android.widget.LinearLayout;
import android.widget.TextView;

public class TicketTableHarness extends android.content.Context {
    static final int MATCH = -1, WRAP = -2, MUTED = 1, INK = 2, ACCENT = 3, FIELD_BG = 4, FIELD_LN = 5;
    org.json.JSONArray tickets = new org.json.JSONArray();
    int dp(int v) { return v; }
    int dp(float v) { return (int) v; }
    String snapDate(long s) { return "d" + s; }
    org.json.JSONArray readTickets() { return tickets; }

EOF
    printf '%s\n' "$TT"
    cat <<'EOF'

    static int fails = 0;
    static void check(String id, boolean c, String why) {
        System.out.println((c ? "  ok    " : "  FAIL  ") + id + " " + why);
        if (!c) fails++;
    }
    /** A screen with n stored reports, newest first (r0 is the newest), as appendTicket stores them. */
    static TicketTableHarness screen(int n) {
        TicketTableHarness h = new TicketTableHarness();
        for (int i = 0; i < n; i++) h.tickets.put(new org.json.JSONObject().put("ticket", "r" + i).put("raised", 1000L - i));
        return h;
    }
    /** The card: the last view ticketTable adds to the parent (null when it added none). */
    static LinearLayout card(LinearLayout parent) {
        if (parent.kids.isEmpty()) return null;
        android.view.View v = parent.kids.get(parent.kids.size() - 1);
        return v instanceof LinearLayout ? (LinearLayout) v : null;
    }
    /** The report ids the card shows, in order: each report row is a horizontal LinearLayout, its first view the id. */
    static java.util.List<String> rows(LinearLayout card) {
        java.util.List<String> ids = new java.util.ArrayList<>();
        if (card == null) return ids;
        for (android.view.View v : card.kids)
            if (v instanceof LinearLayout && !((LinearLayout) v).kids.isEmpty())
                ids.add(((TextView) ((LinearLayout) v).kids.get(0)).text.toString());
        return ids;
    }
    /** The "Show older" rows in the card. */
    static java.util.List<TextView> older(LinearLayout card) {
        java.util.List<TextView> out = new java.util.ArrayList<>();
        if (card == null) return out;
        for (android.view.View v : card.kids)
            if (v instanceof TextView && "Show older".contentEquals(((TextView) v).text)) out.add((TextView) v);
        return out;
    }
    static java.util.List<String> want(int n) {
        java.util.List<String> ids = new java.util.ArrayList<>();
        for (int i = 0; i < n; i++) ids.add("r" + i);
        return ids;
    }
    /** Open the screen with total reports and tap "Show older" until it is gone, checking every page. */
    static void walk(String id, int total) {
        TicketTableHarness h = screen(total);
        LinearLayout parent = new LinearLayout(h);
        h.ticketTable(parent);
        LinearLayout c = card(parent);
        int before = parent.kids.size();
        for (int taps = 0; ; taps++) {
            int wantShown = Math.min(total, 5 + 5 * taps);
            boolean wantMore = wantShown < total;
            java.util.List<String> got = rows(c);
            check(id, got.size() == wantShown, total + " reports, " + taps + " tap(s): " + got.size() + " rows, want " + wantShown);
            check("TORD", got.equals(want(wantShown)), total + " reports, " + taps + " tap(s): rows newest first " + got);
            java.util.List<TextView> o = older(c);
            check(id, o.size() == (wantMore ? 1 : 0), total + " reports, " + taps + " tap(s): " + o.size() + " Show older row(s), want " + (wantMore ? 1 : 0));
            if (!o.isEmpty() && c.kids.get(c.kids.size() - 1) != o.get(0))
                check(id, false, total + " reports, " + taps + " tap(s): Show older is not the last row of the card");
            check("TONE", parent.kids.size() == before, total + " reports, " + taps + " tap(s): the parent still holds " + before + " views (one header, one card)");
            if (o.isEmpty() || taps > 12) break;
            check(id, o.get(0).performClick(), total + " reports, " + taps + " tap(s): Show older has a click listener");
        }
    }

    public static void main(String[] args) {
        TicketTableHarness h0 = screen(0);
        LinearLayout p0 = new LinearLayout(h0);
        h0.ticketTable(p0);
        check("T0", p0.kids.isEmpty(), "0 reports: ticketTable adds nothing (" + p0.kids.size() + " views)");

        TicketTableHarness h5 = screen(5);
        LinearLayout p5 = new LinearLayout(h5);
        h5.ticketTable(p5);
        check("TONE", p5.kids.size() == 2 && p5.kids.get(0) instanceof TextView
                && "PAST REPORTS".contentEquals(((TextView) p5.kids.get(0)).text), "5 reports: the header PAST REPORTS, then the card");

        walk("T5", 5);
        walk("T6", 6);
        walk("T11", 11);
        walk("T50", 50);

        TicketTableHarness hr = screen(50);
        LinearLayout p1 = new LinearLayout(hr);
        hr.ticketTable(p1);
        older(card(p1)).get(0).performClick();
        older(card(p1)).get(0).performClick();
        LinearLayout p2 = new LinearLayout(hr);
        hr.ticketTable(p2);
        check("TREOPEN", rows(card(p2)).size() == 5, "the screen opened again shows 5 rows, got " + rows(card(p2)).size());
        check("TREOPEN", rows(card(p1)).size() == 15, "the first screen keeps its 15 rows, got " + rows(card(p1)).size());
        if (fails > 0) System.exit(1);
    }
}
EOF
  } > "$S/com/nowhere/chooser/TicketTableHarness.java" || exit 2
  files=$(find "$S" -name '*.java' | sort)
  if [ -f "$RP" ]; then cp -- "$RP" "$S/com/nowhere/chooser/ReportPager.java" || exit 2; files="$files $S/com/nowhere/chooser/ReportPager.java"; fi
  # shellcheck disable=SC2086
  out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d/classes" $files 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then
    tout=$("$JAVA" -Djava.io.tmpdir="$W" -cp "$d/classes" com.nowhere.chooser.TicketTableHarness 2>&1)
    tally "$tout"
    [ "$(count "$tout" '  ok    ')" -gt 0 ] || no "T* the harness ran no case: $tout"
  else
    printf '%s\n' "$out"; no "T* the lifted ticketTable does not compile with ReportPager over the stubs"
  fi
fi

echo "== $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ] || exit 1
[ "$MUTATE" = yes ] || exit 0

PY=""
for c in python3 python; do
  if command -v "$c" >/dev/null 2>&1 && "$c" -c "pass" >/dev/null 2>&1; then PY=$c; break; fi
done
[ -n "$PY" ] || { echo "FAIL: --mutate needs python" >&2; exit 2; }

echo "== mutations (each MUST be convicted) =="
MPASS=0; MFAIL=0
# mutant <label> <RP|PA> <python statements calling r(old, new)>: r needs EXACTLY one match, or the mutant failed to
# apply, which is a failure, never a pass. The convicting assertion is the first FAIL line of the mutant's run.
mutant(){
  local label="$1" var="$2" py="$3" src out o rc
  src="${!var}"
  out=$(mktemp -p "$W" mut.XXXXXX.java) || exit 2
  "$PY" -c '
import sys
s = open(sys.argv[1], encoding="utf-8").read()
def r(old, new):
    global s
    if s.count(old) != 1: sys.exit(3)
    s = s.replace(old, new)
exec(sys.argv[3])
open(sys.argv[2], "w", encoding="utf-8").write(s)' "$src" "$out" "$py" || { MFAIL=$((MFAIL+1)); echo "  FAIL  MUTANT DID NOT APPLY: $label"; return; }
  if cmp -s "$src" "$out"; then MFAIL=$((MFAIL+1)); echo "  FAIL  MUTANT INERT: $label"; return; fi
  o=$(env "$var=$out" bash "$0" 2>&1); rc=$?
  if [ "$rc" -eq 1 ] && grep -qE '^  FAIL  ' <<<"$o"; then
    MPASS=$((MPASS+1)); echo "  ok    convicted: $label -- $(grep -E '^  FAIL  ' <<<"$o" | head -n1 | sed 's/^  FAIL  //')"
  else
    MFAIL=$((MFAIL+1)); echo "  FAIL  NOT CONVICTED: $label (rc=$rc)"
  fi
}
mutant "M1 page size 6" RP 'r("static final int PAGE = 5;", "static final int PAGE = 6;")'
mutant "M2 Show older shown at the end" RP 'r("return shown(total, taps) < total;", "return shown(total, taps) <= total;")'
mutant "M3 first page 10" RP 'r("long want = (long) PAGE + (long) PAGE * (long) Math.max(0, taps);", "long want = 10L + (long) PAGE * (long) Math.max(0, taps);")'
mutant "M4 ticketTable renders every report again" PA 'r("for (int i = 0; i < shown; i++) {", "for (int i = 0; i < a.length(); i++) {")'
mutant "M5 a tap does not clear the card first" PA 'r("                card.removeAllViews();\n", "")'
mutant "M6 a tap does not count" PA 'r("older.setOnClickListener(v -> { taps[0]++; self.run(); });", "older.setOnClickListener(v -> { self.run(); });")'
mutant "M7 Show older never drawn" PA 'r("if (ReportPager.hasMore(a.length(), taps[0])) {", "if (false) {")'
echo "== mutants: $MPASS convicted, $MFAIL failed =="
[ "$MFAIL" -eq 0 ]
