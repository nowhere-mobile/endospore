package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.regex.Pattern;

// NWP-20261213-05: the cases for Profile's Data screen -- DataTab's bar arithmetic and reply reader (C1), and, read as
// data with comments stripped, the wiring in ProfileActivity (S1-S8). args: ProfileActivity.java, DataTab.java.
// A failed check prints "FAIL <case> <what>", so test-data-tab-java.sh --mutate can name the case that convicts.
public final class DataTabCases {
    static int fails = 0, runs = 0;

    static void check(String name, boolean ok, Object got) {
        runs++;
        if (!ok) {
            fails++;
            System.out.println("FAIL " + name + "\n     got: " + got);
        }
    }

    static String read(String p) throws Exception {
        return new String(Files.readAllBytes(Paths.get(p)), StandardCharsets.UTF_8);
    }

    /** The source with its comments dropped and its string and char literals kept, so prose can never satisfy a pin. */
    static String strip(String s) {
        StringBuilder b = new StringBuilder(s.length());
        int n = s.length(), i = 0;
        while (i < n) {
            char c = s.charAt(i);
            if (s.startsWith("//", i)) {
                while (i < n && s.charAt(i) != '\n') i++;
            } else if (s.startsWith("/*", i)) {
                int e = s.indexOf("*/", i + 2);
                i = e < 0 ? n : e + 2;
            } else if (c == '"' || c == '\'') {
                int st = i++;
                while (i < n && s.charAt(i) != c) i += s.charAt(i) == '\\' ? 2 : 1;
                i = Math.min(n, i + 1);
                b.append(s, st, i);
            } else {
                b.append(c);
                i++;
            }
        }
        return b.toString();
    }

    /** The body of the method whose declaration is sig, between its braces, matched by counting braces outside
     *  literals (so a lambda or an inner block never ends it early); "" when the method is absent. */
    static String body(String src, String sig) {
        int st = src.indexOf(sig);
        if (st < 0) return "";
        int open = src.indexOf('{', st + sig.length() - 1);
        if (open < 0) return "";
        int depth = 0, n = src.length();
        for (int i = open; i < n; i++) {
            char c = src.charAt(i);
            if (c == '"' || c == '\'') {
                i++;
                while (i < n && src.charAt(i) != c) i += src.charAt(i) == '\\' ? 2 : 1;
            } else if (c == '{') {
                depth++;
            } else if (c == '}' && --depth == 0) {
                return src.substring(open + 1, i);
            }
        }
        return "";
    }

    static int count(String s, String sub) {
        int n = 0;
        for (int i = s.indexOf(sub); i >= 0; i = s.indexOf(sub, i + sub.length())) n++;
        return n;
    }

    static final Pattern HEX = Pattern.compile("\\b0[xX][0-9A-Fa-f]+");

    public static void main(String[] a) throws Exception {
        // C1: the bar's fill in thousandths, -1 when a figure is unknown, clamped, no overflow; and covered= read as
        // entitledFrom reads entitled=.
        long[][] bar = {
            { -1, 10, -1 }, { 5, 0, -1 }, { 5, -1, -1 }, { 0, 10, 0 }, { 5, 10, 500 }, { 20, 10, 1000 },
            { 1_000_000_000_000_000L, 2_000_000_000_000_000L, 500 },
        };
        for (long[] c : bar) {
            int got = DataTab.barPermille(c[0], c[1]);
            check("C1 barPermille(" + c[0] + ", " + c[1] + ") is " + c[2], got == c[2], got);
        }
        check("C1 coveredFrom reads covered=", DataTab.coveredFrom("OK entitled=1 covered=1073741824") == 1073741824L,
                DataTab.coveredFrom("OK entitled=1 covered=1073741824"));
        check("C1 coveredFrom of an ERR is -1", DataTab.coveredFrom("ERR x") == -1, DataTab.coveredFrom("ERR x"));
        check("C1 coveredFrom of a non-number is -1", DataTab.coveredFrom("OK covered=x") == -1,
                DataTab.coveredFrom("OK covered=x"));

        String pa = strip(read(a[0])), dt = strip(read(a[1]));
        String data = body(pa, "private void showData() {");
        String storage = body(pa, "private void buildStorageCard(final LinearLayout ll) {");
        String yours = body(pa, "private void buildYourDataCard(final LinearLayout ll) {");
        String card = body(pa, "private LinearLayout dataCard(");
        String row = body(pa, "private void addSaveModeRow(LinearLayout parent) {");
        String apps = body(pa, "private void showYourApps() {");

        // S1: the two old screens open the Data screen and do nothing else.
        String ss = body(pa, "private void showStorage() {").trim(), sy = body(pa, "private void showYourData() {").trim();
        check("S1 showStorage() is exactly showData();", ss.equals("showData();"), ss);
        check("S1 showYourData() is exactly showData();", sy.equals("showData();"), sy);

        // S2: an optional tabRoot(ProfileTabs.Tab.DATA) first, the Storage card before the Your data card (each once),
        // then the Back link and presentation, the delta load and the poll, in that order.
        String d = data.trim();
        boolean rootOk = !d.contains("tabRoot(") || d.startsWith("tabRoot(ProfileTabs.Tab.DATA);");
        int bs = d.indexOf("buildStorageCard("), by = d.indexOf("buildYourDataCard("), fin = d.indexOf("finishMenuScreen(ll);"),
                lsd = d.indexOf("loadSealDelta();"), poll = d.indexOf("startSaveLinesPoll(savedHeadTv);");
        check("S2 showData builds Storage then Your data, each once", !d.isEmpty() && count(d, "buildStorageCard(") == 1
                && count(d, "buildYourDataCard(") == 1 && bs >= 0 && bs < by, bs + " " + by);
        check("S2 showData ends finishMenuScreen(ll), loadSealDelta(), startSaveLinesPoll(savedHeadTv), in that order",
                by >= 0 && by < fin && fin < lsd && lsd < poll && count(d, "finishMenuScreen(") == 1
                && count(d, "loadSealDelta(") == 1 && count(d, "startSaveLinesPoll(") == 1, fin + " " + lsd + " " + poll);
        check("S2 a tabRoot call in showData is its first statement, for DATA", rootOk, d);

        // S3: Save automatically is in the Your data card, once, after Restore a snapshot.
        int rs = yours.indexOf("\"Restore a snapshot\""), sm = yours.indexOf("addSaveModeRow(");
        check("S3 buildYourDataCard calls addSaveModeRow( once, after Restore a snapshot",
                count(yours, "addSaveModeRow(") == 1 && rs >= 0 && rs < sm, rs + " " + sm);

        // S7 (NWP-20261225-19): the status line and the bar sit directly under Back up now, before the Export a copy /
        // Restore a snapshot row, where the user's eyes are at the tap; each is added to the card once.
        String[] order = { "ll.addView(accentButton(\"Back up now\"", "ll.addView(dataStatusTv,", "ll.addView(dataBar,",
            "ll.addView(copyRow," };
        int prev = -1;
        boolean ordered = true;
        StringBuilder at = new StringBuilder();
        for (String o : order) {
            int i = yours.indexOf(o);
            at.append(o).append('@').append(i).append(" x").append(count(yours, o)).append("; ");
            if (count(yours, o) != 1 || i <= prev) ordered = false;
            prev = i;
        }
        check("S7 buildYourDataCard adds Back up now, dataStatusTv, dataBar, then the Export/Restore row, each once",
                ordered, at);

        // S8 (NWP-20261225-19): doBackup brings the status line and the bar into view once, at the tap: after its first
        // "Backing up…" setText and before its Thread starts, through a callback that runs once they are laid out.
        // Progress and the verdict (in the Thread) never scroll the screen again.
        String bk = body(pa, "private void doBackup() {");
        int first = bk.indexOf("st.setText(\"Backing up…\");"), thr = bk.indexOf("new Thread("),
                rect = bk.indexOf("requestRectangleOnScreen("), lay = bk.indexOf("addOnGlobalLayoutListener(");
        check("S8 doBackup calls requestRectangleOnScreen once, after its Backing up… line and before its Thread, from a "
                + "layout callback", count(bk, "requestRectangleOnScreen(") == 1 && count(bk, "addOnGlobalLayoutListener(") == 1
                && first >= 0 && first < lay && lay < rect && rect < thr,
                "setText@" + first + " layout@" + lay + " rect@" + rect + " Thread@" + thr);
        check("S8 doBackup has no other scroll (scrollTo, smoothScroll, fullScroll)", !bk.isEmpty()
                && !bk.contains("scrollTo(") && !bk.contains("smoothScroll") && !bk.contains("fullScroll("), bk.isEmpty() ? "no doBackup" : "a scroll");

        // S4: and it is gone from Your apps.
        check("S4 showYourApps holds no Save automatically row", !apps.isEmpty() && !apps.contains("\"Save automatically\"")
                && !apps.contains("addSaveModeRow(") && !apps.contains("showSaveModeDialog("),
                apps.isEmpty() ? "no showYourApps" : "a Save automatically row is in showYourApps");

        // S5: the Storage card keeps its three actions and does not present a screen of its own.
        check("S5 buildStorageCard keeps Start or extend a plan, What's using space and Plans & buying storage",
                storage.contains("\"Start or extend a plan\"") && storage.contains("\"What's using space\"")
                && storage.contains("\"Plans & buying storage\""), storage.isEmpty() ? "no buildStorageCard" : "an action is missing");
        check("S5 buildStorageCard has no setContentView", !storage.isEmpty() && !storage.contains("setContentView"),
                storage.isEmpty() ? "no buildStorageCard" : "setContentView");

        // S6: colours only through the palette, so the light look follows from applyProfileLook.
        String[][] parts = { { "showData", data }, { "buildStorageCard", storage }, { "buildYourDataCard", yours },
            { "dataCard", card }, { "addSaveModeRow", row }, { "DataTab.java", dt } };
        for (String[] p : parts) {
            check("S6 " + p[0] + " exists and holds no 0x colour literal or parseColor", !p[1].isEmpty()
                    && !HEX.matcher(p[1]).find() && !p[1].contains("parseColor"), p[1].isEmpty() ? "absent" : "a colour literal");
        }

        System.out.println(runs + " cases, " + fails + " failed");
        if (fails != 0) System.exit(1);
    }
}
