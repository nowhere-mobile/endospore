package com.nowhere.chooser;

import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

// NWP-20261211-17: the cases for ResumeOfferGone (the gate's rule for withdrawing a resume offer whose user it removed)
// and the pins on its call sites in ChooserActivity. args: ChooserActivity.java. ResumeOfferGone is reached by
// reflection, so the pins still run (and report) against a tree that has no such class: C1 then FAILs as "missing".
// Every FAIL line starts with its case id, which the --mutate driver matches.
public final class ResumeOfferGoneCases {
    static int fails = 0, runs = 0;
    static Method exits;

    static void check(String name, boolean ok, Object got) {
        runs++;
        if (!ok) {
            fails++;
            System.out.println("FAIL " + name + "\n     got: " + got);
        }
    }

    static Boolean exits(boolean mode, String offered, int removed) {
        if (exits == null) return null;
        try {
            return (Boolean) exits.invoke(null, mode, offered, removed);
        } catch (Exception e) {
            return null;
        }
    }

    static boolean isFalse(Boolean b) { return b != null && !b; }

    /** The body of the method whose header is {@code header}: from the header to the matching close brace. */
    static String body(String src, String header) {
        int h = src.indexOf(header);
        if (h < 0) return null;
        int open = src.indexOf('{', h + header.length() - 1);
        int depth = 0;
        for (int i = open; i < src.length(); i++) {
            char c = src.charAt(i);
            if (c == '{') depth++;
            else if (c == '}' && --depth == 0) return src.substring(open + 1, i);
        }
        return null;
    }

    /** The first statement line of a block: the first line that is neither blank nor a // comment. */
    static String firstStatement(String block) {
        if (block == null) return null;
        for (String line : block.split("\n")) {
            String t = line.trim();
            if (t.isEmpty() || t.startsWith("//")) continue;
            return t;
        }
        return null;
    }

    static final String GUARD = "if (ResumeOfferGone.exits(resumeMode, resumeUid, sGoneOfferUid)) { hideRestore(); exitResumeMode(); return; }";

    public static void main(String[] a) throws Exception {
        try {
            Class<?> c = Class.forName("com.nowhere.chooser.ResumeOfferGone");
            exits = c.getDeclaredMethod("exits", boolean.class, String.class, int.class);
            exits.setAccessible(true);
        } catch (ReflectiveOperationException e) {
            exits = null;
        }

        // C1-C5: the pure rule.
        Boolean c1 = exits(true, "10", 10);
        check("C1 an offer for the removed uid, in resume mode, exits", c1 != null && c1,
                exits == null ? "ResumeOfferGone.exits is missing" : c1);
        check("C1 a larger uid exits too", Boolean.TRUE.equals(exits(true, "123", 123)), exits(true, "123", 123));
        check("C1 leading zeros parse to the same uid", Boolean.TRUE.equals(exits(true, "010", 10)), exits(true, "010", 10));
        check("C2 not in resume mode does not exit", isFalse(exits(false, "10", 10)), exits(false, "10", 10));
        check("C3 another uid does not exit", isFalse(exits(true, "11", 10)), exits(true, "11", 10));
        check("C3 another uid does not exit (reverse)", isFalse(exits(true, "10", 11)), exits(true, "10", 11));
        String[] bad = {null, "", "1a", "0", " 10", "10 ", "+10", "-10", "99999999999999999999"};
        for (String b : bad) {
            int removed = "0".equals(b) ? 0 : 10;
            check("C4 offered uid " + (b == null ? "null" : "\"" + b + "\"") + " does not exit", isFalse(exits(true, b, removed)),
                    exits(true, b, removed));
        }
        check("C5 removedUid -1 does not exit", isFalse(exits(true, "-1", -1)), exits(true, "-1", -1));
        check("C5 removedUid -1 against an offer does not exit", isFalse(exits(true, "10", -1)), exits(true, "10", -1));
        check("C5 removedUid 0 does not exit", isFalse(exits(true, "0", 0)), exits(true, "0", 0));
        check("C5 removedUid 9 does not exit", isFalse(exits(true, "9", 9)), exits(true, "9", 9));

        String src = new String(Files.readAllBytes(Paths.get(a[0])), StandardCharsets.UTF_8);

        // The field.
        int busyField = src.indexOf("private static volatile boolean sResumeBusy = false;");
        int goneField = src.indexOf("private static volatile int sGoneOfferUid = -1;");
        check("P0 sGoneOfferUid is a static volatile int, -1, beside sResumeBusy",
                busyField >= 0 && goneField > busyField && goneField - busyField < 800, busyField + "/" + goneField);

        // P1: doRemove's wiped branch.
        String dr = body(src, "private static void doRemove(Context ctx, final int uid) {");
        check("P1 doRemove exists", dr != null, null);
        if (dr != null) {
            int wiped = dr.indexOf("\" wiped\");");
            int b1 = dr.indexOf("ChooserActivity g = sLiveGate;", wiped);
            int set = dr.indexOf("sGoneOfferUid = uid;", wiped);
            check("P1 the wiped branch assigns sGoneOfferUid = uid before its first sLiveGate block",
                    wiped >= 0 && set > wiped && b1 > set, wiped + "/" + set + "/" + b1);
            int ex = dr.indexOf("if (ResumeOfferGone.exits(g.resumeMode, g.resumeUid, uid)) {", b1);
            int xr = ex < 0 ? -1 : dr.indexOf("g.exitResumeMode();", ex);
            int close = ex < 0 ? -1 : dr.indexOf("}", ex + "if (ResumeOfferGone.exits(g.resumeMode, g.resumeUid, uid)) {".length());
            int apply = dr.indexOf("g.applySigningOutUi();", b1);
            int relogin = dr.indexOf("maybeRelogin(", b1);
            int b2 = dr.indexOf("ChooserActivity g = sLiveGate;", b1 + 1);
            check("P1 the first sLiveGate block calls exitResumeMode under ResumeOfferGone.exits(g.resumeMode, g.resumeUid, uid)",
                    b1 >= 0 && ex > b1 && xr > ex && xr < close, b1 + "/" + ex + "/" + xr + "/" + close);
            check("P1 the exit comes before the first block's g.applySigningOutUi()", xr > 0 && apply > xr, xr + "/" + apply);
            check("P1 the exit comes before maybeRelogin and the second sLiveGate block",
                    xr > 0 && relogin > xr && b2 > relogin, xr + "/" + relogin + "/" + b2);
            check("P1 the exit hides the restore UI first",
                    ex > 0 && xr > 0 && dr.substring(ex, xr).contains("g.hideRestore();"), ex < 0 || xr < 0 ? null : dr.substring(ex, xr));
        }

        // P2: consumeNoneRemoval.
        String cn = body(src, "private void consumeNoneRemoval() {");
        check("P2 consumeNoneRemoval exists", cn != null, null);
        if (cn != null) {
            int on = cn.indexOf("ColdWipeGate.onNone(");
            int nr = cn.indexOf("if (r == ColdWipeGate.NONE_REMOVED) {", on);
            String arm = nr < 0 ? null : body(cn.substring(nr), "if (r == ColdWipeGate.NONE_REMOVED) {");
            check("P2 the NONE_REMOVED arm follows onNone", on >= 0 && nr > on && arm != null, on + "/" + nr);
            if (arm != null) {
                int set = arm.indexOf("sGoneOfferUid = uid;");
                int ui = arm.indexOf("runOnUiThread(");
                int ex = arm.indexOf("if (ResumeOfferGone.exits(resumeMode, resumeUid, uid)) {", ui);
                int xr = arm.indexOf("exitResumeMode();", ex);
                check("P2 the NONE_REMOVED arm sets sGoneOfferUid", set >= 0, arm);
                check("P2 the NONE_REMOVED arm exits resume mode under exits() on the UI thread",
                        ui >= 0 && ex > ui && xr > ex, ui + "/" + ex + "/" + xr);
            }
            int all = 0;
            for (int i = cn.indexOf("exitResumeMode("); i >= 0; i = cn.indexOf("exitResumeMode(", i + 1)) all++;
            int sets = 0;
            for (int i = cn.indexOf("sGoneOfferUid ="); i >= 0; i = cn.indexOf("sGoneOfferUid =", i + 1)) sets++;
            check("P2 consumeNoneRemoval exits and sets only in the NONE_REMOVED arm", all == 1 && sets == 1, all + "/" + sets);
        }

        // P3: enterResumeMode's first statement.
        String er = body(src, "private void enterResumeMode(String name, String uid, boolean needsKey, boolean needsPin) {");
        String er1 = firstStatement(er);
        check("P3 enterResumeMode's first statement clears a matching sGoneOfferUid",
                er1 != null && er1.startsWith("if (String.valueOf(sGoneOfferUid).equals(uid)) sGoneOfferUid = -1;"), er1);

        // P4: resume(pass, keyAlreadyAsserted).
        String rs = body(src, "private void resume(final String pass, final boolean keyAlreadyAsserted) {");
        check("P4 resume(pass, keyAlreadyAsserted) exists", rs != null, null);
        if (rs != null) {
            String r1 = firstStatement(rs);
            check("P4 resume's first statement is the removed-offer guard", GUARD.equals(r1), r1);
            int g = rs.indexOf(GUARD);
            int send = rs.indexOf("sendDaemon");
            check("P4 the guard returns before any sendDaemon", g >= 0 && send > g, g + "/" + send);
            Matcher busy = Pattern.compile("if \\(resumeBusy\\) \\{\\s*android\\.util\\.Log\\.i\\(\"NowhereChooser\", "
                    + "\"resume: submit ignored, a resume is already running \\(NWP-20261211-17\\)\"\\);\\s*return;\\s*\\}").matcher(rs);
            check("P4 the busy return logs", busy.find(), null);
            int gone = rs.indexOf("if (v.kind == ResumeReply.GONE) {");
            int goneLog = rs.indexOf("\"resume: no cold lock (NONE), back to the normal gate (NWP-20261211-17)\"", gone);
            int goneExit = rs.indexOf("exitResumeMode();", gone);
            check("P4 the GONE arm logs, then exits", gone >= 0 && goneLog > gone && goneExit > goneLog && goneLog - gone < 300,
                    gone + "/" + goneLog + "/" + goneExit);
        }

        // P4b: the btn listener's resumeMode branch.
        String lh = "btn.setOnClickListener(v -> {";
        int lst = src.indexOf(lh);
        int rmb = lst < 0 ? -1 : src.indexOf("if (resumeMode) {", lst);
        String br = rmb < 0 ? null : body(src.substring(rmb), "if (resumeMode) {");
        check("P4b the btn listener opens with its resumeMode branch", lst >= 0 && rmb > lst && rmb - lst < 80, lst + "/" + rmb);
        if (br != null) {
            String b1 = firstStatement(br);
            check("P4b the resumeMode branch's first statement is the removed-offer guard", GUARD.equals(b1), b1);
            int g = br.indexOf(GUARD);
            int fb = br.indexOf("nfcArmHandler.postDelayed(nfcResumeUsbFallback");
            int empty = br.indexOf("if (rp0.isEmpty())");
            check("P4b the guard comes before the empty-pass check and the NFC fallback",
                    g >= 0 && empty > g && fb > g, g + "/" + empty + "/" + fb);
        }

        // P5: the new log lines print no profile name.
        Matcher m = Pattern.compile("android\\.util\\.Log\\.[iw]\\(\"NowhereChooser\",((?:[^;]|\"[^\"]*\")*?)\\);").matcher(src);
        int seen = 0;
        while (m.find()) {
            String stmt = m.group(1);
            if (!stmt.contains("NWP-20261211-17")) continue;
            seen++;
            String code = stmt.replaceAll("\"(?:[^\"\\\\]|\\\\.)*\"", "\"\"");
            check("P5 a NWP-20261211-17 log line carries no name variable",
                    !Pattern.compile("\\b(resumeName|name|nm|profile|pname)\\b").matcher(code).find(), stmt);
        }
        check("P5 the four NWP-20261211-17 log lines are there", seen == 4, seen);

        System.out.println(runs + " checks, " + fails + " failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
