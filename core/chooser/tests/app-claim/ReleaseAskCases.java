import android.app.NotificationManager;
import android.content.Context;
import android.content.pm.PackageManager;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.*;

/**
 * NWP-20270103-10: the asking half of remote release. R1-R6 run the pure ReleaseAsk (compiled as it is); E1-E6 run
 * CredentialService's completeReleaseAsks and claimsCycle, lifted as they are by run.sh, over the Android stubs in
 * stubs/ (E7-E9: the notice waits until this device has let go of the app too; E10: the file is read raw); P-RA1
 * and P-RA2 pin what cannot be compiled here: ProfileActivity's Ask writes the list off the UI thread
 * through ReleaseAsk.withAsk, and claimsCycle completes the asks right after announceHolds, reading
 * AppClaim.claimsForScreen (null for an unreadable record), never claimedElsewhere (empty for one).
 *
 * Arguments: the ProfileActivity.java and CredentialService.java to pin.
 */
public class ReleaseAskCases {
    static int pass = 0, fail = 0;

    static void check(String name, boolean ok) {
        if (ok) { pass++; System.out.println("  ok    " + name); }
        else { fail++; System.out.println("  FAIL  " + name); }
    }

    static List<String> l(String... s) { return new ArrayList<>(Arrays.asList(s)); }

    static final long NOW = 1_800_000_000L;

    static String line(String pkg, long at) { return pkg + "\t" + at + "\n"; }

    // ---- the source helpers (as AppClaimCases has them) ----

    static String src(String path) throws Exception {
        return new String(Files.readAllBytes(new File(path).toPath()), StandardCharsets.UTF_8);
    }

    /** {@code s} with its comments removed; string and char literals are copied verbatim. */
    static String stripComments(String s) {
        StringBuilder out = new StringBuilder();
        int i = 0, n = s.length();
        while (i < n) {
            char c = s.charAt(i);
            if (c == '/' && i + 1 < n && s.charAt(i + 1) == '/') {
                while (i < n && s.charAt(i) != '\n') i++;
            } else if (c == '/' && i + 1 < n && s.charAt(i + 1) == '*') {
                int e = s.indexOf("*/", i + 2);
                i = e < 0 ? n : e + 2;
                out.append(' ');
            } else if (c == '"' || c == '\'') {
                int j = i + 1;
                while (j < n && s.charAt(j) != c) j += s.charAt(j) == '\\' ? 2 : 1;
                j = Math.min(j + 1, n);
                out.append(s, i, j);
                i = j;
            } else {
                out.append(c);
                i++;
            }
        }
        return out.toString();
    }

    /** The braced body of the first declaration starting {@code decl} in comment-free {@code s}; "" when absent. */
    static String body(String s, String decl) {
        int at = s.indexOf(decl);
        if (at < 0) return "";
        int open = s.indexOf('{', at);
        if (open < 0) return "";
        int depth = 0;
        for (int i = open; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c == '"' || c == '\'') {
                int j = i + 1;
                while (j < s.length() && s.charAt(j) != c) j += s.charAt(j) == '\\' ? 2 : 1;
                i = j;
            } else if (c == '{') {
                depth++;
            } else if (c == '}' && --depth == 0) {
                return s.substring(open, i + 1);
            }
        }
        return "";
    }

    /** True when every needle is in {@code s}, each after the one before it. */
    static boolean inOrder(String s, String... needles) {
        int from = 0;
        for (String n : needles) {
            int at = s.indexOf(n, from);
            if (at < 0) return false;
            from = at + n.length();
        }
        return true;
    }

    // ---- the executed cycle ----

    static Context fresh() throws Exception {
        Context c = new Context();
        // Not removed here: run.sh points java.io.tmpdir into the directory its EXIT trap removes.
        c.filesDir = Files.createTempDirectory("releaseask").toFile();
        c.notificationManager = new NotificationManager();
        c.packageManager = new PackageManager();
        c.packageManager.labels.put("com.x", "Notally");
        c.packageManager.labels.put("com.a", "Alpha");
        synchronized (AppHeld.used) { AppHeld.used.clear(); }
        AppHeld.dropOnRefresh = new HashSet<>();
        AppHeld.onRefresh = null;
        AppClaim.claims = new LinkedHashMap<>();
        AppClaim.names = new LinkedHashMap<>();
        AppClaim.receipt = new ArrayList<>();
        AppClaim.suspended = new HashSet<>();
        AppClaim.applyFn = null;
        android.util.Log.lines.clear();
        return c;
    }

    static NotificationManager nm(Context c) { return (NotificationManager) c.notificationManager; }

    static List<String> events(Context c, String prefix) {
        List<String> out = new ArrayList<>();
        synchronized (nm(c).events) { for (String e : nm(c).events) if (e.startsWith(prefix)) out.add(e); }
        return out;
    }

    static File asks(Context c) { return new File(c.filesDir, ReleaseAsk.FILE); }

    static String read(File f) throws Exception {
        return f.isFile() ? new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8) : null;
    }

    static void write(File f, String text) throws Exception {
        Files.write(f.toPath(), text.getBytes(StandardCharsets.UTF_8));
    }

    static boolean logsQuiet() {
        for (String ln : android.util.Log.lines) {
            if (ln.contains("com.") || ln.contains("Notally") || ln.contains("Alpha") || ln.contains("Pixel")) return false;
        }
        return true;
    }

    public static void main(String[] a) throws Exception {
        if (a.length != 2) { System.out.println("usage: ReleaseAskCases <ProfileActivity.java> <CredentialService.java>"); System.exit(2); }
        long now = System.currentTimeMillis() / 1000L;

        System.out.println("== ReleaseAsk (NWP-20270103-10) ==");
        check("R0 the file is roamd's RELREQLIST name, and the clock is claimTTL", ReleaseAsk.FILE.equals("nowhere-relreq.list")
                && ReleaseAsk.TTL_S == 3600 && ReleaseAsk.FUTURE_S == 300);

        // R1: added once, never refreshed while live.
        String t1 = ReleaseAsk.withAsk(null, "com.x", NOW);
        String t2 = ReleaseAsk.withAsk(t1, "com.x", NOW + 600);
        String t3 = ReleaseAsk.withAsk(t2, "com.x", NOW + 3599);
        check("R1 withAsk writes pkg<TAB>now once", t1.contains("\n" + line("com.x", NOW))
                && t1.split("com.x", -1).length == 2 && ReleaseAsk.askedAt(t1, "com.x", NOW) == NOW);
        check("R1 a live ask is never refreshed (the agent's clock runs from the ask)", t2.equals(t1) && t3.equals(t1)
                && ReleaseAsk.askedAt(t3, "com.x", NOW + 3599) == NOW);
        check("R1 a second package is added beside it, sorted", ReleaseAsk.withAsk(t1, "com.a", NOW + 5)
                .endsWith(line("com.a", NOW + 5) + line("com.x", NOW)));
        check("R1 an invalid package adds nothing", ReleaseAsk.withAsk(t1, "com/x", NOW).equals(t1)
                && ReleaseAsk.withAsk(t1, "", NOW).equals(t1));

        // R2: a lapsed ask is replaced; lines older than 2*TTL_S are dropped.
        String r2 = ReleaseAsk.withAsk(line("com.x", NOW - 3600) + line("com.keep", NOW - 7200)
                + line("com.old", NOW - 7201), "com.x", NOW);
        check("R2 a lapsed ask is replaced by a new one", ReleaseAsk.askedAt(r2, "com.x", NOW) == NOW
                && r2.contains(line("com.x", NOW)));
        check("R2 a line 7200 s old is kept (its lapse still shows), one 7201 s old is dropped",
                r2.contains(line("com.keep", NOW - 7200)) && !r2.contains("com.old"));
        check("R2 a write for another package prunes too", !ReleaseAsk.withAsk(line("com.old", NOW - 7201), "com.y", NOW)
                .contains("com.old"));

        // R3: the agent's line rules.
        String r3 = "# a comment\n" + line("#com.h", NOW) + line("a/b", NOW) + line("a\\b", NOW) + line("a b", NOW)
                + line(" com.f", NOW) + line("", NOW) + "com.g " + NOW + "\n" + "com.e\t" + NOW + "\t\n"
                + "com.y\t1234567890123\n" + "com.q\t\n" + "com.n\t12a\n" + "com.v\u000B\t" + NOW + "\n"
                + line("com.z", NOW + 301) + line("com.w", NOW + 300) + "com.c\t" + NOW + "\r\n"
                + line("com.d", NOW - 10) + line("com.d", NOW - 100) + line("com.d", NOW - 50) + "   \n\n";
        TreeMap<String, Long> p = ReleaseAsk.parse(r3, NOW);
        Map<String, Long> want = new TreeMap<>();
        want.put("com.w", NOW + 300);
        want.put("com.c", NOW);
        want.put("com.d", NOW - 100);
        check("R3 the parse skips a comment, a path, a backslash, a space, an empty name, no tab, an extra tab, "
                + "a 13-digit time, a non-digit time, a VT, a time 301 s ahead; forgives CRLF; keeps the earliest duplicate",
                p.equals(want));
        check("R3 a 12-digit time is a time", ReleaseAsk.parse(line("com.t", 123456789012L), 999_999_999_999L)
                .get("com.t") == 123456789012L);
        check("R3 withAsk writes back only what the parse kept", ReleaseAsk.withAsk(r3, "com.x", NOW)
                .equals(ReleaseAsk.withAsk(line("com.c", NOW) + line("com.d", NOW - 100) + line("com.w", NOW + 300),
                        "com.x", NOW)));
        check("R3 without removes one package and keeps the rest", ReleaseAsk.without(line("com.a", NOW) + line("com.x", NOW),
                "com.x").endsWith("\n" + line("com.a", NOW)) && !ReleaseAsk.without(line("com.x", NOW), "com.x").contains("com.x"));

        // R4: the edges of the clock.
        String r4 = line("com.x", NOW);
        check("R4 live at 3599 s", ReleaseAsk.askedAt(r4, "com.x", NOW + 3599) == NOW && !ReleaseAsk.lapsed(r4, "com.x", NOW + 3599));
        check("R4 lapsed at 3600 s", ReleaseAsk.askedAt(r4, "com.x", NOW + 3600) == -1 && ReleaseAsk.lapsed(r4, "com.x", NOW + 3600));
        check("R4 still lapsed at 7200 s, gone at 7201 s", ReleaseAsk.lapsed(r4, "com.x", NOW + 7200)
                && !ReleaseAsk.lapsed(r4, "com.x", NOW + 7201) && ReleaseAsk.askedAt(r4, "com.x", NOW + 7201) == -1);
        check("R4 no ask: askedAt -1, not lapsed", ReleaseAsk.askedAt(r4, "com.y", NOW) == -1 && !ReleaseAsk.lapsed(r4, "com.y", NOW)
                && ReleaseAsk.askedAt(null, "com.x", NOW) == -1);
        check("R4 an ask up to 300 s ahead is live", ReleaseAsk.askedAt(line("com.x", NOW + 300), "com.x", NOW) == NOW + 300);
        check("R4 liveCount", ReleaseAsk.liveCount(line("com.a", NOW - 3599) + line("com.b", NOW - 3600), NOW) == 1);

        // R5: completion.
        String r5 = line("com.a", NOW - 60) + line("com.b", NOW - 60) + line("com.c", NOW - 4000);
        check("R5 a live ask whose package the record no longer lists is completed (a lapsed one is not)",
                ReleaseAsk.completed(r5, new HashSet<>(l("com.b")), NOW).equals(l("com.a")));
        check("R5 an unreadable record (null) completes nothing", ReleaseAsk.completed(r5, null, NOW).isEmpty());
        check("R5 a package still held completes nothing", ReleaseAsk.completed(r5, new HashSet<>(l("com.a", "com.b")), NOW).isEmpty());
        check("R5 no list completes nothing", ReleaseAsk.completed(null, new HashSet<>(), NOW).isEmpty());

        // R6: the words.
        String tail = " lets go of it when it is not in use there and its changes are saved. Each device passes this on at "
                + "its next save, so it can take up to an hour.";
        check("R6 the Ask row", ReleaseAsk.row(null, "Notally").equals("Ask your other device to let go of Notally")
                && ReleaseAsk.row("Pixel 8", "Notally").equals("Ask Pixel 8 to let go of Notally")
                && ReleaseAsk.row(HeldElsewhereCopy.WHERE, "Notally").equals("Ask your other device to let go of Notally"));
        check("R6 the progress, under a minute", ReleaseAsk.progress(null, 0).equals("Asked just now. Your other device" + tail)
                && ReleaseAsk.progress(HeldElsewhereCopy.WHERE, 0).equals("Asked just now. Your other device" + tail));
        check("R6 the progress, in minutes", ReleaseAsk.progress("Pixel 8", 5).equals("Asked 5 min ago. Pixel 8" + tail)
                && ReleaseAsk.progress(null, 1).equals("Asked 1 min ago. Your other device" + tail));
        check("R6 the lapse", ReleaseAsk.lapsedLine(null, "Notally")
                .equals("Your other device did not let go of Notally within an hour. It may be in use there.")
                && ReleaseAsk.lapsedLine("Pixel 8", "Notally")
                .equals("Pixel 8 did not let go of Notally within an hour. It may be in use there."));
        check("R6 the notice", ReleaseAsk.noticeTitle("Notally").equals("Notally can open here now")
                && ReleaseAsk.NOTICE_BODY.equals("It is no longer in use on your other device."));
        check("R6 minutes are never negative", ReleaseAsk.minutesAgo(NOW + 100, NOW) == 0 && ReleaseAsk.minutesAgo(NOW - 59, NOW) == 0
                && ReleaseAsk.minutesAgo(NOW - 119, NOW) == 1);
        check("R6 the completion notice has its own id", ReleaseAsk.NOTIF_ID != AppHoldNotice.NOTIF_ID);

        System.out.println("== completeReleaseAsks, executed (NWP-20270103-10) ==");
        Context c = fresh();
        write(asks(c), line("com.x", now - 60) + line("com.a", now - 60));
        AppClaim.claims.put("com.a", "unit-2"); // com.x is no longer held elsewhere
        CsLifted.completeReleaseAsks(c, 10);
        check("E1 a released app posts one notice on nowhere_hold, cancels its hold notice, leaves the list",
                events(c, "notify:").equals(l("notify:com.x:Notally can open here now:nowhere_hold:true"))
                        && events(c, "cancel:").equals(l("cancel:com.x"))
                        && ReleaseAsk.parse(read(asks(c)), now).keySet().equals(new TreeSet<>(l("com.a")))
                        && !new File(c.filesDir, ReleaseAsk.FILE + ".tmp").exists());
        check("E1 the log is counts only", logsQuiet()
                && android.util.Log.lines.equals(l("I release asks: 2 live, 1 completed (NWP-20270103-10)")));
        CsLifted.completeReleaseAsks(c, 10);
        check("E1 a second cycle posts nothing more", events(c, "notify:").size() == 1);

        c = fresh();
        String keep = line("com.x", now - 60);
        write(asks(c), keep);
        AppClaim.claims = null; // the record is present but unreadable
        CsLifted.completeReleaseAsks(c, 10);
        check("E2 an unreadable record completes nothing and keeps the list", events(c, "notify:").isEmpty()
                && events(c, "cancel:").isEmpty() && keep.equals(read(asks(c))));

        c = fresh();
        write(asks(c), keep);
        AppClaim.claims.put("com.x", "unit-2");
        CsLifted.completeReleaseAsks(c, 10);
        check("E3 an app still held completes nothing", events(c, "notify:").isEmpty() && keep.equals(read(asks(c))));

        c = fresh();
        write(asks(c), keep);
        nm(c).failNotify = true;
        CsLifted.completeReleaseAsks(c, 10);
        check("E4 a failed post keeps the ask for the next cycle, and logs the fixed line", keep.equals(read(asks(c)))
                && events(c, "cancel:").isEmpty()
                && android.util.Log.lines.equals(l("W release asks failed: the asks are kept (NWP-20270103-10)")));
        nm(c).failNotify = false;
        CsLifted.completeReleaseAsks(c, 10);
        check("E4 the next cycle posts it", events(c, "notify:").size() == 1 && !read(asks(c)).contains("com.x"));

        c = fresh();
        write(asks(c), line("com.gone", now - 60));
        CsLifted.completeReleaseAsks(c, 10);
        check("E5 an app no longer installed leaves the list with no notice", events(c, "notify:").isEmpty()
                && !read(asks(c)).contains("com.gone"));

        c = fresh();
        write(asks(c), keep);
        AppClaim.applyFn = (ctx, u) -> new AppClaim.Result(AppClaim.APPLIED, l(), l(), l(), l());
        CsLifted.claimsCycle(c, 10);
        check("E6 the claims cycle completes the asks", events(c, "notify:").equals(l("notify:com.x:Notally can open here now:nowhere_hold:true")));
        c = fresh();
        AppClaim.applyFn = (ctx, u) -> new AppClaim.Result(AppClaim.APPLIED, l(), l(), l(), l());
        CsLifted.claimsCycle(c, 10);
        check("E6 no list: the cycle logs nothing about asks", android.util.Log.lines.isEmpty() && read(asks(c)) == null);

        // E7-E9 (RF-001): the record no longer lists the app, but this device has not let go of it yet.
        c = fresh();
        write(asks(c), keep);
        AppClaim.receipt = l("com.x"); // a refused release, or the data barrier: the receipt keeps its line
        CsLifted.completeReleaseAsks(c, 10);
        check("E7 a receipt that still lists the app defers the notice and keeps the ask", events(c, "notify:").isEmpty()
                && events(c, "cancel:").isEmpty() && keep.equals(read(asks(c)))
                && android.util.Log.lines.equals(l("I release asks: 1 live, 0 completed (NWP-20270103-10)")));
        AppClaim.receipt = l();
        CsLifted.completeReleaseAsks(c, 10);
        CsLifted.completeReleaseAsks(c, 10);
        check("E7 once the receipt lets go, the notice posts once", events(c, "notify:")
                .equals(l("notify:com.x:Notally can open here now:nowhere_hold:true")) && !read(asks(c)).contains("com.x"));

        c = fresh();
        write(asks(c), keep);
        AppClaim.suspended.add("com.x"); // the framework still suspends it
        CsLifted.completeReleaseAsks(c, 10);
        check("E8 an app still suspended here defers the notice and keeps the ask", events(c, "notify:").isEmpty()
                && keep.equals(read(asks(c))));
        AppClaim.suspended.clear();
        CsLifted.completeReleaseAsks(c, 10);
        CsLifted.completeReleaseAsks(c, 10);
        check("E8 once it is not suspended, the notice posts once", events(c, "notify:").size() == 1
                && !read(asks(c)).contains("com.x"));

        c = fresh();
        write(asks(c), keep);
        AppClaim.receipt = null; // the receipt is present but unreadable
        CsLifted.completeReleaseAsks(c, 10);
        check("E9 an unreadable receipt defers the notice and keeps the ask", events(c, "notify:").isEmpty()
                && events(c, "cancel:").isEmpty() && keep.equals(read(asks(c))));
        AppClaim.receipt = l();
        CsLifted.completeReleaseAsks(c, 10);
        CsLifted.completeReleaseAsks(c, 10);
        check("E9 once the receipt reads, the notice posts once", events(c, "notify:").size() == 1);

        // E10 (RF-002): the file is read raw. A lone CR does not end a line, as in the agent's fileReleaseAsks.
        c = fresh();
        long t0 = 1_700_000_000L;
        write(asks(c), "com.x\t" + t0 + "\rjunk\n");
        String raw = CsLifted.readReleaseAsks(asks(c));
        check("E10 readReleaseAsks keeps a lone CR inside its line", ("com.x\t" + t0 + "\rjunk\n").equals(raw)
                && ReleaseAsk.askedAt(raw, "com.x", t0 + 1) == -1);
        String next = ReleaseAsk.withAsk(raw, "com.y", t0 + 1);
        check("E10 adding another app does not turn the malformed line into an ask of com.x",
                !next.contains("com.x") && ReleaseAsk.parse(next, t0 + 1).keySet().equals(new TreeSet<>(l("com.y"))));
        check("E10 absent reads as empty, unreadable as null", "".equals(CsLifted.readReleaseAsks(new File(c.filesDir, "none")))
                && CsLifted.readReleaseAsks(c.filesDir) == null);

        System.out.println("== source pins (NWP-20270103-10) ==");
        String pa = stripComments(src(a[0]));
        String cs = stripComments(src(a[1]));
        String ask = body(pa, "private void askRelease(");
        check("P-RA1 the Ask writes the list on a worker thread, through ReleaseAsk.withAsk, then redraws on the UI thread",
                inOrder(ask, "new Thread(", "synchronized (ReleaseAsk.class)", "StoreInstaller.writeAtomic(f, ReleaseAsk.withAsk(",
                        "runOnUiThread(", "showHeldApps()", "\"nowhere-relask\").start();"));
        check("P-RA1 a list that cannot be read is never written; it is read raw", inOrder(ask,
                "CredentialService.readReleaseAsks(f)", "if (text != null)", "StoreInstaller.writeAtomic(")
                && !ask.contains("AppHeld.readText("));
        String held = body(pa, "private void showHeldApps(");
        check("P-RA1 the held-elsewhere section offers the Ask and shows the progress and the lapse",
                inOrder(held, "AppClaim.holdGroups(", "ReleaseAsk.askedAt(", "ReleaseAsk.progress(", "ReleaseAsk.lapsed(",
                        "ReleaseAsk.lapsedLine(", "ReleaseAsk.row(", "askRelease(pkg)")
                        && held.contains("CredentialService.readReleaseAsks(new java.io.File(getFilesDir(), ReleaseAsk.FILE))")
                        && !held.contains("AppHeld.readText(new java.io.File(getFilesDir(), ReleaseAsk.FILE))"));
        String cycle = body(cs, "static void claimsCycle(");
        String done = body(cs, "static void completeReleaseAsks(");
        check("P-RA2 claimsCycle completes the asks right after announceHolds, before AppHeld.refresh",
                inOrder(cycle, "announceHolds(ctx, userId, applied);", "completeReleaseAsks(ctx, userId);", "AppHeld.refresh(ctx);"));
        check("P-RA2 the completion reads claimsForScreen, never claimedElsewhere",
                done.contains("AppClaim.claimsForScreen(ctx)") && !done.contains("claimedElsewhere"));
        check("P-RA2 the completion checks this device's own release before it posts",
                inOrder(done, "ReleaseAsk.completed(", "AppClaim.holdsOnRecord(ctx, userId)", "AppClaim.heldNow(ctx, userId, pkg)",
                        "nm.notify(") && done.contains("readReleaseAsks(f)"));
        check("P-RA2 the completion holds the list's lock and posts with its own id, cancelling the hold notice's",
                inOrder(done, "synchronized (ReleaseAsk.class)", "nm.notify(pkg, ReleaseAsk.NOTIF_ID,",
                        "nm.cancel(pkg, AppHoldNotice.NOTIF_ID);", "ReleaseAsk.without(text, pkg)", "writeNoticed(f, text);"));

        System.out.println("passed " + pass + ", failed " + fail);
        System.exit(fail == 0 ? 0 : 1);
    }
}
