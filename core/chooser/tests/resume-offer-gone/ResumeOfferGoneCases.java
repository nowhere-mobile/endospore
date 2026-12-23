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
// NWP-20270101-14: R1-R7 cover ResumeOfferGone.reveal (the GET-COLDLOCK reveal's ENTER / EXIT / KEEP rule) and P-a-P-e
// pin its use in applyColdLockReveal and the re-ask, over ChooserActivity with its comments stripped.
public final class ResumeOfferGoneCases {
    static int fails = 0, runs = 0;
    static Method exits, reveal;
    static Integer ENTER, EXIT, KEEP;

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

    static Integer reveal(String reply) {
        if (reveal == null) return null;
        try {
            return (Integer) reveal.invoke(null, reply);
        } catch (Exception e) {
            return null;
        }
    }

    static String kind(Integer k) {
        if (k == null) return reveal == null ? "ResumeOfferGone.reveal is missing" : "null";
        if (k.equals(ENTER)) return "ENTER";
        if (k.equals(EXIT)) return "EXIT";
        if (k.equals(KEEP)) return "KEEP";
        return "unknown " + k;
    }

    static void revealIs(String id, String reply, Integer want, String wantName) {
        Integer got = reveal(reply);
        String shown = reply == null ? "null" : "\"" + reply.replace("\n", "\\n") + "\"";
        check(id + " reveal(" + shown + ") is " + wantName, got != null && want != null && got.equals(want), kind(got));
    }

    /** Java source with its comments removed; string and char literals are kept as they are. */
    static String stripComments(String src) {
        if (src == null) return null;
        StringBuilder out = new StringBuilder(src.length());
        int n = src.length();
        for (int i = 0; i < n; i++) {
            char c = src.charAt(i);
            if (c == '"' || c == '\'') {
                int j = i + 1;
                while (j < n && src.charAt(j) != c) j += src.charAt(j) == '\\' ? 2 : 1;
                int end = Math.min(j + 1, n);
                out.append(src, i, end);
                i = end - 1;
            } else if (c == '/' && i + 1 < n && src.charAt(i + 1) == '/') {
                while (i < n && src.charAt(i) != '\n') i++;
                if (i < n) out.append('\n');
            } else if (c == '/' && i + 1 < n && src.charAt(i + 1) == '*') {
                int e = src.indexOf("*/", i + 2);
                i = e < 0 ? n : e + 1;
                out.append(' ');
            } else {
                out.append(c);
            }
        }
        return out.toString();
    }

    static int count(String hay, String needle) {
        if (hay == null) return -1;
        int k = 0;
        for (int i = hay.indexOf(needle); i >= 0; i = hay.indexOf(needle, i + 1)) k++;
        return k;
    }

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
        try {
            Class<?> c = Class.forName("com.nowhere.chooser.ResumeOfferGone");
            reveal = c.getDeclaredMethod("reveal", String.class);
            reveal.setAccessible(true);
            java.lang.reflect.Field f;
            f = c.getDeclaredField("REVEAL_ENTER"); f.setAccessible(true); ENTER = f.getInt(null);
            f = c.getDeclaredField("REVEAL_EXIT"); f.setAccessible(true); EXIT = f.getInt(null);
            f = c.getDeclaredField("REVEAL_KEEP"); f.setAccessible(true); KEEP = f.getInt(null);
        } catch (ReflectiveOperationException e) {
            reveal = null;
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

        // R1-R7 (NWP-20270101-14): the reveal rule. Only an exact NONE leaves resume mode; no answer keeps the screen.
        check("R0 REVEAL_ENTER, REVEAL_EXIT, REVEAL_KEEP are 1, 2, 3",
                Integer.valueOf(1).equals(ENTER) && Integer.valueOf(2).equals(EXIT) && Integer.valueOf(3).equals(KEEP),
                ENTER + "/" + EXIT + "/" + KEEP);
        revealIs("R1", "COLDLOCK 11 nokey nopin a b", ENTER, "ENTER");
        revealIs("R1", "COLDLOCK 11 fido2 pin name", ENTER, "ENTER");
        revealIs("R2", "NONE", EXIT, "EXIT");
        revealIs("R3", "", KEEP, "KEEP");
        revealIs("R3", null, KEEP, "KEEP");
        revealIs("R3", "   ", KEEP, "KEEP");
        revealIs("R4", "ERR-WORKER-BUSY", KEEP, "KEEP");
        revealIs("R5", "COLDLOCK 11 nokey", KEEP, "KEEP");
        revealIs("R5", "COLDLOCK 11 nokey nopin", KEEP, "KEEP");
        revealIs("R5", "COLDLOCK", KEEP, "KEEP");
        revealIs("R6", " NONE\n", EXIT, "EXIT");
        revealIs("R7", "NONEX", KEEP, "KEEP");
        revealIs("R7", "NONE 11", KEEP, "KEEP");
        revealIs("R7", "none", KEEP, "KEEP");

        // P-ctl: the comment stripping keeps code and string literals and drops comments.
        String ctl = stripComments("a(\"x // y\"); // exitResumeMode();\n/* reapOrphanSecondaryUsers */ b('/');");
        check("P-ctl stripComments keeps code and literals, drops comments",
                "a(\"x // y\"); \n  b('/');".equals(ctl), ctl);

        // P-a: applyColdLockReveal asks ResumeOfferGone.reveal, and calls exitResumeMode only in its REVEAL_EXIT branch.
        String ar = stripComments(body(src, "private void applyColdLockReveal(String cl) {"));
        check("P-a applyColdLockReveal exists and still tears the cover down",
                ar != null && ar.contains("if (coverShown) { setContentView(gateView); coverShown = false; }"), null);
        String exitArm = null, keepArm = null, enterArm = null;
        if (ar != null) {
            int rv = ar.indexOf("int kind = ResumeOfferGone.reveal(cl);");
            int en = ar.indexOf("if (kind == ResumeOfferGone.REVEAL_ENTER) {", rv);
            int ex = ar.indexOf("} else if (kind == ResumeOfferGone.REVEAL_EXIT) {", en);
            int kp = ex < 0 ? -1 : ar.indexOf("} else {", ex);
            check("P-a applyColdLockReveal switches on ResumeOfferGone.reveal(cl): ENTER, then EXIT, then else",
                    rv >= 0 && en > rv && ex > en && kp > ex, rv + "/" + en + "/" + ex + "/" + kp);
            if (en >= 0 && ex > en) enterArm = ar.substring(en, ex);
            if (ex >= 0 && kp > ex) exitArm = body(ar.substring(ex + 1), "else if (kind == ResumeOfferGone.REVEAL_EXIT) {");
            if (kp >= 0) keepArm = body(ar.substring(kp + 1), "else {");
            check("P-a exitResumeMode() is called once in applyColdLockReveal, in the REVEAL_EXIT branch",
                    count(ar, "exitResumeMode(") == 1 && exitArm != null && exitArm.trim().equals("exitResumeMode();"),
                    count(ar, "exitResumeMode(") + " / exit arm: " + exitArm);
            check("P-a the ENTER branch calls enterResumeMode", enterArm != null && enterArm.contains("enterResumeMode("), enterArm);
            check("P-a the cover teardown and the screen-flag clear come before the switch",
                    ar.indexOf("coverShown = false;") >= 0 && ar.indexOf("FLAG_KEEP_SCREEN_ON") > ar.indexOf("coverShown = false;")
                            && rv > ar.indexOf("FLAG_KEEP_SCREEN_ON"), null);
            check("P-a an ENTER over the resume screen clears only the waiting line",
                    enterArm != null && enterArm.contains("if (resumeMode && TapProbes.NO_ANSWER.contentEquals(result.getText())) result.setText(\"\");"),
                    enterArm);
        }

        // P-b: the KEEP branch shows the waiting line on the resume screen and posts the re-ask.
        check("P-b the KEEP branch posts the re-ask", keepArm != null && keepArm.contains("scheduleRevealReask();"), keepArm);
        check("P-b the KEEP branch sets the waiting line only in resume mode",
                keepArm != null && keepArm.contains("if (resumeMode) { result.setTextColor(MUTED); result.setText(TapProbes.NO_ANSWER); }"),
                keepArm);
        check("P-b the KEEP branch leaves resume mode and the form alone",
                keepArm != null && !keepArm.contains("exitResumeMode(") && !keepArm.contains("enterResumeMode(")
                        && !keepArm.contains("passField") && !keepArm.contains("resumeMode ="), keepArm);
        String sr = stripComments(body(src, "private void scheduleRevealReask() {"));
        check("P-b scheduleRevealReask removes a pending re-ask before it posts one, REVEAL_REASK_MS later",
                sr != null && sr.indexOf("revealReaskHandler.removeCallbacks(revealReask);") >= 0
                        && sr.indexOf("revealReaskHandler.postDelayed(revealReask, REVEAL_REASK_MS);")
                        > sr.indexOf("revealReaskHandler.removeCallbacks(revealReask);"), sr);
        String bare = stripComments(src);
        check("P-b REVEAL_REASK_MS is 5000 and the re-ask is reaskColdLockReveal on the main looper",
                bare.contains("private static final long REVEAL_REASK_MS = 5000;")
                        && bare.contains("private final android.os.Handler revealReaskHandler = new android.os.Handler(android.os.Looper.getMainLooper());")
                        && bare.contains("private final Runnable revealReask = this::reaskColdLockReveal;"), null);
        check("P-b scheduleRevealReask is called only from the KEEP branch", count(bare, "scheduleRevealReask();") == 1,
                count(bare, "scheduleRevealReask();"));

        // P-c: onPause, and every sign-in, create or resume that starts, drops a pending re-ask.
        String cr = stripComments(body(src, "private void cancelRevealReask() {"));
        check("P-c cancelRevealReask removes the re-ask",
                cr != null && cr.trim().equals("revealReaskHandler.removeCallbacks(revealReask);"), cr);
        String op = stripComments(body(src, "protected void onPause() {"));
        check("P-c onPause drops the re-ask", op != null && op.contains("cancelRevealReask();"), null);
        String rsb = stripComments(body(src, "private void resume(final String pass, final boolean keyAlreadyAsserted) {"));
        check("P-c resume drops the re-ask right after it sets resumeBusy",
                rsb != null && rsb.contains("resumeBusy = true; sResumeBusy = true;\n        cancelRevealReask();"), null);
        String rl = stripComments(body(src, "private void roamLogin(final String name, final String pw, final boolean isCreate, final String keyMode) {"));
        int rlc = rl == null ? -1 : rl.indexOf("cancelRevealReask();");
        int rlt = rl == null ? -1 : rl.indexOf("new Thread(");
        check("P-c a sign-in or create (roamLogin) drops the re-ask before its worker starts", rlc >= 0 && rlt > rlc, rlc + "/" + rlt);

        // P-d: the re-ask re-runs the reveal (GET-COLDLOCK, the re-check, applyColdLockReveal) but no orphan sweep.
        String rq = stripComments(body(src, "private void reaskColdLockReveal() {"));
        check("P-d reaskColdLockReveal exists", rq != null, null);
        if (rq != null) {
            check("P-d the re-ask runs no #73 orphan sweep", !rq.contains("reapOrphanSecondaryUsers"), rq);
            int front = rq.indexOf("if (sLiveGate != this) return;");
            int get = rq.indexOf("sendDaemon(\"GET-COLDLOCK\\n\").trim();");
            int ui = rq.indexOf("runOnUiThread(", get);
            String stands = "if (SwitchCoverHold.revealStandsAside(signingOut, resumeBusy, loginInProgress, switchingIn)) return;";
            int re = rq.indexOf(stands, ui);
            int app = rq.indexOf("applyColdLockReveal(cl);", re);
            check("P-d the re-ask asks GET-COLDLOCK off the UI thread, re-checks revealStandsAside on it, then applies",
                    front >= 0 && get > front && ui > get && re > ui && app > re && count(rq, "applyColdLockReveal(cl);") == 1,
                    front + "/" + get + "/" + ui + "/" + re + "/" + app);
            check("P-d the re-ask checks the gate is in front on the UI thread too", count(rq, "if (sLiveGate != this) return;") == 2,
                    count(rq, "if (sLiveGate != this) return;"));
        }

        // P-e: the waiting line is the first-run screen's existing words, and the KEEP log line names no reply.
        String line = "\"the phone didn't answer — try again in a moment\"";
        java.nio.file.Path tp = Paths.get(a[0]).resolveSibling("TapProbes.java");
        String tps = Files.exists(tp) ? stripComments(new String(Files.readAllBytes(tp), StandardCharsets.UTF_8)) : null;
        check("P-e the KEEP line is TapProbes.NO_ANSWER, the existing literal",
                tps != null && tps.contains("static final String NO_ANSWER = " + line + ";"), tp);
        check("P-e the literal is also on the first-run screen", count(bare, line) == 1, count(bare, line));
        check("P-e no second constant holds the literal", !bare.contains("REVEAL_NO_ANSWER"), null);
        Matcher kl = Pattern.compile("android\\.util\\.Log\\.[iw]\\(\"NowhereChooser\", \"cold-lock reveal kept the screen \\(no answer\\), re-asking\"\\);")
                .matcher(keepArm == null ? "" : keepArm);
        check("P-e the KEEP branch logs its fixed line, with no reply text", kl.find(), keepArm);
        check("P-e the KEEP branch logs once and never the reply", count(keepArm, "android.util.Log.") == 1 && keepArm != null
                && !Pattern.compile("\\bcl\\b").matcher(keepArm.replaceAll("\"(?:[^\"\\\\]|\\\\.)*\"", "\"\"")).find(), keepArm);

        System.out.println(runs + " checks, " + fails + " failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
