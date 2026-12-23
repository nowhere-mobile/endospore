package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.regex.Pattern;

// NWP-20261213-05: the cases for Profile's Data screen -- DataTab's bar arithmetic and reply reader (C1), the remainder split
// (C2, NWP-20261214-08), revealAgain (C3, NWP-20270102-22), and, read as data with comments stripped, the wiring in
// ProfileActivity (S1-S10).
// args: ProfileActivity.java, DataTab.java.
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

        // C2 (NWP-20261214-08): the remainder split by the rollback history. Not measured -> {-1, -1, storeOther}; measured
        // -> versions = auto + manual, other = storeOther - versions, neither below 0, negatives read as 0.
        long[][] rem = {
            // storeOther, auto, manual, measured(1/0), versions, manual, other
            { 900, 0, 0, 0, -1, -1, 900 },
            { 900, 300, 200, 1, 500, 200, 400 },
            { 900, 600, 0, 1, 600, 0, 300 },
            { 100, 600, 200, 1, 800, 200, 0 },
            { 900, -5, -7, 1, 0, 0, 900 },
            { 0, 0, 0, 1, 0, 0, 0 },
        };
        for (long[] c : rem) {
            long[] got = DataTab.remainder(c[0], c[1], c[2], c[3] == 1);
            String want = c[4] + "," + c[5] + "," + c[6];
            String g = got[0] + "," + got[1] + "," + got[2];
            check("C2 remainder(" + c[0] + ", " + c[1] + ", " + c[2] + ", " + (c[3] == 1) + ") is " + want, g.equals(want), g);
        }
        String vl = DataTab.versionsLine("2.1 GB", null);
        check("C2 versionsLine without Back up now saves", vl.equals("2.1 GB of your plan · kept so you can go back to them with "
                + "Restore a snapshot"), vl);
        vl = DataTab.versionsLine("2.1 GB", "800 MB");
        check("C2 versionsLine names what Back up now saves hold", vl.equals("2.1 GB of your plan · kept so you can go back to "
                + "them with Restore a snapshot; 800 MB of it is held by your Back up now saves until newer ones replace them"), vl);
        check("C2 the remainder's titles", DataTab.REMAINDER_TITLE.equals("Recent backups and shared data")
                && DataTab.VERSIONS_TITLE.equals("Earlier versions") && DataTab.OTHER_TITLE.equals("Shared and other data"),
                DataTab.REMAINDER_TITLE + " / " + DataTab.VERSIONS_TITLE + " / " + DataTab.OTHER_TITLE);

        // C3 (NWP-20270102-22): revealAgain is true the first time and whenever the line's content y or height changed.
        int[][] rv = { { -1, 0, -1, 0, 1 }, { -1, 500, -1, 52, 1 }, { 500, 500, 52, 52, 0 }, { 500, 547, 52, 52, 1 },
            { 500, 500, 52, 104, 1 }, { 500, 453, 104, 52, 1 }, { 0, 0, 0, 0, 0 } };
        for (int[] c : rv) {
            boolean got = DataTab.revealAgain(c[0], c[1], c[2], c[3]);
            check("C3 revealAgain(" + c[0] + ", " + c[1] + ", " + c[2] + ", " + c[3] + ") is " + (c[4] == 1), got == (c[4] == 1), got);
        }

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

        // S8 (NWP-20261225-19, NWP-20270102-22): doBackup keeps the status line in view for the whole flow. One layout
        // listener, registered after its "Backing up…" line and before its Thread, measures the line's y in the scrolled
        // content from getTop() sums (never a scroll offset) and its height, and asks for the rectangle only when
        // DataTab.revealAgain says one changed. It is removed only once the flow has ended (endReveal, run by every end
        // on the UI thread) or the line has left the window, never after its first layout.
        String bk = body(pa, "private void doBackup() {");
        int first = bk.indexOf("st.setText(\"Backing up…\");"), thr = bk.indexOf("new Thread("),
                rect = bk.indexOf("requestRectangleOnScreen("), lay = bk.indexOf("obs[0].addOnGlobalLayoutListener(reveal);");
        check("S8 doBackup registers its one layout listener after its Backing up… line and before its Thread",
                count(bk, "addOnGlobalLayoutListener(") == 1 && first >= 0 && first < lay && lay < thr,
                "setText@" + first + " layout@" + lay + " Thread@" + thr);
        check("S8 requestRectangleOnScreen runs once, in the listener, only under DataTab.revealAgain",
                count(bk, "requestRectangleOnScreen(") == 1 && rect < lay && Pattern.compile(
                "if \\(DataTab\\.revealAgain\\(shown\\[0\\], y, shown\\[1\\], h\\)\\) \\{\\s*shown\\[0\\] = y;\\s*"
                + "shown\\[1\\] = h;\\s*st\\.requestRectangleOnScreen\\(").matcher(bk).find(), "rect@" + rect + " layout@" + lay);
        check("S8 the line's y is the getTop() sum up to the ScrollView's child, its height getHeight()",
                bk.contains("y += v.getTop();") && bk.contains("if (v.getParent() instanceof android.widget.ScrollView) break;")
                && bk.contains("final int h = st.getHeight();") && bk.contains("final int[] shown = { -1, -1 };")
                && !bk.contains("getScrollY(") && !bk.contains("getLocationOnScreen(") && !bk.contains("getLocationInWindow("),
                "the measure changed");
        check("S8 the listener is removed only when the flow ended or the line left the window", count(bk,
                "removeOnGlobalLayoutListener(") == 3 && bk.contains("if (ended[0]) obs[0].removeOnGlobalLayoutListener(this);")
                && bk.contains("if (obs[0].isAlive()) obs[0].removeOnGlobalLayoutListener(this);")
                && bk.contains("else if (obs[0].isAlive()) obs[0].removeOnGlobalLayoutListener(reveal);")
                && count(bk, "ended[0] = true;") == 1, count(bk, "removeOnGlobalLayoutListener(") + " removals");
        String eb = bk.substring(Math.max(0, bk.indexOf("final Runnable endReveal = () -> {")));
        eb = eb.substring(0, Math.max(0, eb.indexOf("};")));
        check("S8 endReveal marks the end and asks for the last layout", eb.contains("ended[0] = true;")
                && eb.contains("if (st.isAttachedToWindow()) st.requestLayout();"), eb.isEmpty() ? "no endReveal" : eb);
        // The five ends of the flow: landed unseen, never started, joined, the verdict, the refusal; each on the UI thread.
        check("S8 every end of the flow runs endReveal on the UI thread", count(bk, "endReveal.run();") == 5
                && count(bk, "st.setText(\"\"); endReveal.run(); });") == 2
                && bk.contains("st.setText(BACKUP_SLOW); endReveal.run(); });")
                && bk.contains("st.setText(msg); endReveal.run(); });")
                && Pattern.compile("st\\.setText\\(\"Backed up just now\\.\"\\);\\s*\\}\\s*endReveal\\.run\\(\\);\\s*\\}\\);")
                .matcher(bk).find(), count(bk, "endReveal.run();") + " calls");
        check("S8 doBackup has no other scroll (scrollTo, smoothScroll, fullScroll)", !bk.isEmpty()
                && !bk.contains("scrollTo(") && !bk.contains("smoothScroll") && !bk.contains("fullScroll("), bk.isEmpty() ? "no doBackup" : "a scroll");

        // S10 (NWP-20270102-22): at the poll's first SEALING frame doBackup loads SEAL-DELTA once, so liveRun is set and
        // the save-lines poll draws the running save in the headline instead of "No save since you signed in.".
        check("S10 the poll loads SEAL-DELTA once, at its first SEALING frame", Pattern.compile(
                "if \\(s\\.startsWith\\(\"SEALING\"\\)\\) \\{\\s*if \\(!sawSealing\\) \\{\\s*sawSealing = true;\\s*loadSealDelta\\(\\);\\s*\\}")
                .matcher(bk).find() && count(bk, "sawSealing = true;") == 1 && bk.contains("boolean sawSealing = false;"),
                "no first-SEALING load");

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

        // S9 (NWP-20261214-08): renderStorageList (the What's using space list) splits the remainder through DataTab.remainder once, draws the
        // earlier versions row (rem[0] > 0) before the other row, gates the other row on storeMeasured as before, and
        // parseStorageBreakdown reads the three snap_ fields.
        String sb = body(pa, "private void renderStorageList(final LinearLayout list, final StorageInfo si,");
        String parse = body(pa, "private StorageInfo parseStorageBreakdown(String json) {");
        int rcall = sb.indexOf("DataTab.remainder(si.storeOther, si.snapAuto, si.snapManual, si.snapMeasured)");
        int vrow = sb.indexOf("if (rem[0] > 0) {");
        int vtitle = sb.indexOf("DataTab.VERSIONS_TITLE");
        int orow = sb.indexOf("if (si.storeMeasured && rem[2] > 0) {");
        int otitle = sb.indexOf("rem[0] < 0 ? DataTab.REMAINDER_TITLE : DataTab.OTHER_TITLE");
        check("S9 renderStorageList: remainder once, the versions row, then the other row",
                count(sb, "DataTab.remainder(") == 1 && rcall >= 0 && rcall < vrow && vrow < vtitle && vtitle < orow && orow < otitle,
                "remainder@" + rcall + " versions@" + vrow + "/" + vtitle + " other@" + orow + "/" + otitle);
        check("S9 the old remainder row is gone", !sb.contains("\"Recent backups and shared data\""), "the literal title is back");
        check("S9 parseStorageBreakdown reads snap_auto, snap_manual and snap_measured",
                parse.contains("si.snapAuto      = o.optLong(\"snap_auto\", 0);")
                && parse.contains("si.snapManual    = o.optLong(\"snap_manual\", 0);")
                && parse.contains("si.snapMeasured  = o.optBoolean(\"snap_measured\", false);"),
                parse.isEmpty() ? "no parseStorageBreakdown" : "a snap_ field is not read");

        System.out.println(runs + " cases, " + fails + " failed");
        if (fails != 0) System.exit(1);
    }
}
