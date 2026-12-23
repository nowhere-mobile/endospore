import android.app.usage.UsageStatsManager;
import android.content.Context;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.*;

/**
 * NWP-20270103-11: the holder's half of remote release. ReleaseHonour (pure, compiled whole) and CredentialService's
 * claimsCycle, honourReleaseAsks and foregroundEvents (lifted as they are by run.sh) EXECUTED against the stubs in
 * stubs/ (AppHeld, DaemonSocket, UsageStatsManager, UsageEvents, Context, Log), plus source pins on
 * CredentialService.java and AppHeld.java.
 *
 * Args: CredentialService.java, AppHeld.java (the real sources, for the pins).
 */
public class ReleaseHonourCases {
    static int pass = 0, fail = 0;

    static void check(String name, boolean ok) {
        if (ok) { pass++; System.out.println("  ok    " + name); }
        else { fail++; System.out.println("  FAIL  " + name); }
    }

    static List<String> l(String... s) { return new ArrayList<>(Arrays.asList(s)); }

    static ReleaseHonour.Event res(long ms) { return new ReleaseHonour.Event(true, ms); }

    static ReleaseHonour.Event pau(long ms) { return new ReleaseHonour.Event(false, ms); }

    static List<ReleaseHonour.Event> ev(ReleaseHonour.Event... e) { return new ArrayList<>(Arrays.asList(e)); }

    static final ReleaseHonour.Verdict HONOUR = ReleaseHonour.Verdict.HONOUR;
    static final ReleaseHonour.Verdict IN_USE = ReleaseHonour.Verdict.IN_USE;
    static final ReleaseHonour.Verdict UNSAVED = ReleaseHonour.Verdict.UNSAVED;

    static final String HEADER = "# pkg\tasking-unit -- written by the seal; empty means no other device asks this one to let go\n";

    /** A fresh session: an empty files dir, a usage manager, and every scripted stub reset. */
    static Context fresh() throws Exception {
        Context c = new Context();
        // Not removed here: run.sh points java.io.tmpdir into the directory its EXIT trap removes.
        c.filesDir = Files.createTempDirectory("relhonour").toFile();
        c.usageStatsManager = new UsageStatsManager();
        synchronized (AppHeld.used) { AppHeld.used.clear(); }
        AppHeld.dropOnRefresh = new HashSet<>();
        AppHeld.onRefresh = null;
        AppHeld.onRelease = null;
        AppHeld.releases.clear();
        AppClaim.claims = new LinkedHashMap<>();
        AppClaim.names = new LinkedHashMap<>();
        AppClaim.receipt = new ArrayList<>();
        AppClaim.applyFn = (ctx, u) -> new AppClaim.Result(AppClaim.APPLIED, l(), l(), l(), l());
        DaemonSocket.calls.clear();
        DaemonSocket.reply = m -> m.equals("GET-SEAL-LANDED\n") ? "OK 1000" : m.equals("GET-SYNC-STATUS\n") ? "OK" : "";
        android.util.Log.lines.clear();
        return c;
    }

    static UsageStatsManager usm(Context c) { return (UsageStatsManager) c.usageStatsManager; }

    static void asks(Context c, String text) throws Exception {
        Files.write(new File(c.filesDir, ReleaseHonour.ASKS_IN).toPath(), text.getBytes(StandardCharsets.UTF_8));
    }

    static void use(Context c, String pkg, int type, long ms) { usm(c).events.add(new Object[] {pkg, type, ms}); }

    static List<String> logs(String prefix) {
        List<String> out = new ArrayList<>();
        synchronized (android.util.Log.lines) { for (String s : android.util.Log.lines) if (s.startsWith(prefix)) out.add(s); }
        return out;
    }

    static boolean anyLogNames(String... words) {
        synchronized (android.util.Log.lines) {
            for (String s : android.util.Log.lines) for (String w : words) if (s.contains(w)) return true;
        }
        return false;
    }

    /** The body of {@code static void <name>(} in src: the declaration to its closing brace at method indent. */
    static String body(String src, String name) {
        int i = src.indexOf("static void " + name + "(");
        if (i < 0) i = src.indexOf(" " + name + "(Context");
        if (i < 0) return "";
        int j = src.indexOf("\n    }\n", i);
        return j < 0 ? src.substring(i) : src.substring(i, j);
    }

    static String constRhs(String src, String decl) {
        int i = src.indexOf(decl);
        if (i < 0) return null;
        int j = src.indexOf(';', i);
        return src.substring(i + decl.length(), j).trim();
    }

    public static void main(String[] a) throws Exception {
        String cs = new String(Files.readAllBytes(new File(a[0]).toPath()), StandardCharsets.UTF_8);
        String ah = new String(Files.readAllBytes(new File(a[1]).toPath()), StandardCharsets.UTF_8);

        System.out.println("== H1 parseAsks (NWP-20270103-11) ==");
        List<String> p = ReleaseHonour.parseAsks(HEADER
                + "com.a\tunit-2\n"
                + "# com.b\tunit-2\n"
                + "#com.b\tunit-2\n"
                + "/data/x\tunit-2\n"
                + "com.e/..\tunit-2\n"
                + "..\\x\tunit-2\n"
                + "..\tunit-2\n"
                + "\tunit-2\n"
                + "notab\n"
                + "\n"
                + "com.a\tunit-3\n"
                + "com.c\tunit-2\r\n");
        check("H1 the valid lines' packages, once each, in file order", p.equals(l("com.a", "com.c")));
        check("H1 the header alone is no asks", ReleaseHonour.parseAsks(HEADER).isEmpty());
        check("H1 null text is no asks", ReleaseHonour.parseAsks(null).isEmpty());
        check("H1 the asking unit is not kept", !p.contains("unit-2") && !p.contains("unit-3"));

        System.out.println("== H2 verdict ==");
        long L = 1000; // landed at 1000 s = 1,000,000 ms
        check("H2 last event a resume -> IN_USE", ReleaseHonour.verdict("p", ev(res(500_000)), L, true) == IN_USE);
        check("H2 last event a resume, unclean save -> IN_USE (foreground first)",
                ReleaseHonour.verdict("p", ev(pau(1), res(2_000_000)), 0, false) == IN_USE);
        check("H2 paused before landed*1000 -> HONOUR", ReleaseHonour.verdict("p", ev(pau(999_999)), L, true) == HONOUR);
        check("H2 paused exactly at landed*1000 -> UNSAVED", ReleaseHonour.verdict("p", ev(pau(1_000_000)), L, true) == UNSAVED);
        check("H2 paused after landed*1000 -> UNSAVED", ReleaseHonour.verdict("p", ev(pau(1_500_000)), L, true) == UNSAVED);
        check("H2 landed 0 with an old pause -> UNSAVED", ReleaseHonour.verdict("p", ev(pau(1)), 0, true) == UNSAVED);
        check("H2 landed 0 with no events -> UNSAVED", ReleaseHonour.verdict("p", ev(), 0, true) == UNSAVED);
        check("H2 an OK PARTIAL:de=refused save with an old pause -> UNSAVED",
                ReleaseHonour.verdict("p", ev(pau(1)), L, ReleaseHonour.clean("OK PARTIAL:de=refused")) == UNSAVED);
        check("H2 a STALE save with an old pause -> UNSAVED",
                ReleaseHonour.verdict("p", ev(pau(1)), L, ReleaseHonour.clean("STALE")) == UNSAVED);
        check("H2 no events -> HONOUR", ReleaseHonour.verdict("p", ev(), L, true) == HONOUR);
        check("H2 null events -> HONOUR", ReleaseHonour.verdict("p", null, L, true) == HONOUR);
        check("H2 resume then pause before landed -> HONOUR",
                ReleaseHonour.verdict("p", ev(res(10), pau(999_000)), L, true) == HONOUR);
        check("H2 a stop counts as a pause", ReleaseHonour.foreground(ReleaseHonour.ACTIVITY_STOPPED, 5) != null
                && !ReleaseHonour.foreground(ReleaseHonour.ACTIVITY_STOPPED, 5).resumed);
        check("H2 resumed is 1, paused 2, stopped 23 (the platform's values)", ReleaseHonour.ACTIVITY_RESUMED == 1
                && ReleaseHonour.ACTIVITY_PAUSED == 2 && ReleaseHonour.ACTIVITY_STOPPED == 23);
        check("H2 a resume maps to a resume, another type to nothing",
                ReleaseHonour.foreground(1, 7).resumed && ReleaseHonour.foreground(1, 7).wallMs == 7
                        && ReleaseHonour.foreground(7, 7) == null && ReleaseHonour.foreground(0, 7) == null);
        check("H2 the window is AppHeld's USAGE_WINDOW_MS",
                ReleaseHonour.WINDOW_MS == 7L * 24 * 60 * 60 * 1000L
                        && "7L * 24 * 60 * 60 * 1000L".equals(constRhs(ah, "static final long USAGE_WINDOW_MS =")));

        System.out.println("== P-RH3 landedSeconds ==");
        check("P-RH3 no answer gives 0", ReleaseHonour.landedSeconds("") == 0);
        check("P-RH3 null gives 0", ReleaseHonour.landedSeconds(null) == 0);
        check("P-RH3 a malformed reply gives 0", ReleaseHonour.landedSeconds("ERR") == 0
                && ReleaseHonour.landedSeconds("OK x") == 0 && ReleaseHonour.landedSeconds("OK -5") == 0);
        check("P-RH3 OK 0 gives 0, OK 1234 gives 1234",
                ReleaseHonour.landedSeconds("OK 0") == 0 && ReleaseHonour.landedSeconds("OK 1234") == 1234);

        System.out.println("== P-RH4 clean ==");
        check("P-RH4 exactly OK is clean", ReleaseHonour.clean("OK"));
        check("P-RH4 OK PARTIAL is not clean", !ReleaseHonour.clean("OK PARTIAL:de=refused"));
        check("P-RH4 other cases and prefixes are not clean", !ReleaseHonour.clean("ok") && !ReleaseHonour.clean("Ok")
                && !ReleaseHonour.clean("OKAY") && !ReleaseHonour.clean("OK ") && !ReleaseHonour.clean(" OK"));
        check("P-RH4 STALE, IDLE, no answer and null are not clean", !ReleaseHonour.clean("STALE")
                && !ReleaseHonour.clean("STALE REFUSED") && !ReleaseHonour.clean("IDLE") && !ReleaseHonour.clean("")
                && !ReleaseHonour.clean(null));

        System.out.println("== honourReleaseAsks, executed ==");
        Context c = fresh();
        AppHeld.used.addAll(l("com.x", "com.z"));
        CsLifted.honourReleaseAsks(c);
        check("I1 no asks file: no daemon call, no query, nothing let go, no log line",
                DaemonSocket.calls.isEmpty() && usm(c).queries == 0 && AppHeld.releases.isEmpty()
                        && logs("I release asks").isEmpty());

        c = fresh();
        AppHeld.used.addAll(l("com.x", "com.z"));
        asks(c, HEADER);
        CsLifted.honourReleaseAsks(c);
        check("I2 a header-only file: no daemon call, nothing let go", DaemonSocket.calls.isEmpty()
                && usm(c).queries == 0 && AppHeld.releases.isEmpty());

        c = fresh();
        AppHeld.used.addAll(l("com.x", "com.z"));
        asks(c, HEADER + "com.x\tunit-2\ncom.y\tunit-2\n");
        use(c, "com.x", 1, 100_000L);
        use(c, "com.z", 1, 900_000L); // held and in the foreground, but not asked for
        use(c, "com.x", 2, 999_000L);
        use(c, "com.x", 23, 999_500L);
        CsLifted.honourReleaseAsks(c);
        check("I3 an idle asked app after a clean landed save is let go, through release, once",
                AppHeld.releases.equals(l("com.x")));
        check("I3 one GET-SEAL-LANDED and one GET-SYNC-STATUS round trip",
                DaemonSocket.calls.equals(l("GET-SEAL-LANDED\n", "GET-SYNC-STATUS\n")));
        check("I3 one usage query over the window", usm(c).queries == 1
                && usm(c).lastEnd - usm(c).lastBegin == ReleaseHonour.WINDOW_MS);
        check("I3 the counts line", logs("I release asks").equals(
                l("I release asks: 2 for this device, 1 let go, 0 in use, 0 not saved yet")));
        check("I3 no log line names a package or a unit", !anyLogNames("com.x", "com.y", "com.z", "unit-2"));

        c = fresh();
        AppHeld.used.addAll(l("com.z"));
        asks(c, HEADER + "com.x\tunit-2\n");
        CsLifted.honourReleaseAsks(c);
        check("I4 an ask for an app this phone does not hold: no daemon call, no query, nothing let go",
                DaemonSocket.calls.isEmpty() && usm(c).queries == 0 && AppHeld.releases.isEmpty());
        check("I4 the counts line", logs("I release asks").equals(
                l("I release asks: 1 for this device, 0 let go, 0 in use, 0 not saved yet")));

        c = fresh();
        AppHeld.used.addAll(l("com.x"));
        asks(c, HEADER + "com.x\tunit-2\n");
        DaemonSocket.reply = m -> "";
        use(c, "com.x", 2, 1L);
        CsLifted.honourReleaseAsks(c);
        check("P-RH3 no answer from the daemon: landed 0, nothing let go", AppHeld.releases.isEmpty()
                && logs("I release asks").equals(l("I release asks: 1 for this device, 0 let go, 0 in use, 1 not saved yet")));

        c = fresh();
        AppHeld.used.addAll(l("com.x"));
        asks(c, HEADER + "com.x\tunit-2\n");
        DaemonSocket.reply = m -> m.equals("GET-SEAL-LANDED\n") ? "OK 1000" : "OK PARTIAL:apps=refused";
        use(c, "com.x", 2, 1L);
        CsLifted.honourReleaseAsks(c);
        check("I5 an OK PARTIAL save lets nothing go", AppHeld.releases.isEmpty()
                && logs("I release asks").equals(l("I release asks: 1 for this device, 0 let go, 0 in use, 1 not saved yet")));

        c = fresh();
        AppHeld.used.addAll(l("com.x", "com.w"));
        asks(c, HEADER + "com.x\tunit-2\ncom.w\tunit-2\n");
        use(c, "com.x", 2, 1L);
        use(c, "com.x", 1, 2_000_000L);
        use(c, "com.w", 2, 1_200_000L);
        CsLifted.honourReleaseAsks(c);
        check("I6 an app in the foreground, and one used since the save, are not let go", AppHeld.releases.isEmpty()
                && logs("I release asks").equals(l("I release asks: 2 for this device, 0 let go, 1 in use, 1 not saved yet")));

        c = fresh();
        AppHeld.used.addAll(l("com.x"));
        asks(c, HEADER + "com.x\tunit-2\n");
        c.usageStatsManager = null;
        CsLifted.honourReleaseAsks(c);
        check("I7 no usage manager: nothing let go", AppHeld.releases.isEmpty() && logs("I release asks").isEmpty()
                && logs("W release asks").size() == 1 && !anyLogNames("com.x"));

        c = fresh();
        AppHeld.used.addAll(l("com.x"));
        asks(c, HEADER + "com.x\tunit-2\n");
        usm(c).fail = true;
        CsLifted.honourReleaseAsks(c);
        check("I8 a usage query that throws: nothing let go", AppHeld.releases.isEmpty() && logs("W release asks").size() == 1);

        c = fresh();
        AppHeld.used.addAll(l("com.x"));
        asks(c, HEADER + "com.x\tunit-2\n");
        usm(c).answerNull = true;
        CsLifted.honourReleaseAsks(c);
        check("I9 a null usage result: nothing let go", AppHeld.releases.isEmpty() && logs("W release asks").size() == 1);

        c = fresh();
        AppHeld.used.addAll(l("com.x"));
        new File(c.filesDir, ReleaseHonour.ASKS_IN).mkdir(); // unreadable as a file
        CsLifted.honourReleaseAsks(c);
        check("I10 an unreadable asks file is no asks", AppHeld.releases.isEmpty() && DaemonSocket.calls.isEmpty());

        System.out.println("== P-RH1 / P-RH2 the claims cycle ==");
        c = fresh();
        AppHeld.used.addAll(l("com.x"));
        asks(c, HEADER + "com.x\tunit-2\n");
        use(c, "com.x", 2, 1L);
        List<String> order = Collections.synchronizedList(new ArrayList<>());
        AppClaim.applyFn = (ctx, u) -> { order.add("apply"); return new AppClaim.Result(AppClaim.APPLIED, l(), l(), l(), l()); };
        AppHeld.onRelease = w -> order.add("release:" + w);
        AppHeld.onRefresh = () -> order.add("refresh");
        CsLifted.claimsCycle(c, 7);
        check("P-RH1 claimsCycle applies, lets go, then refreshes",
                order.equals(l("apply", "release:com.x", "refresh")));
        check("P-RH2 the cycle lets go of one package, never of all", AppHeld.releases.equals(l("com.x")));

        String cycle = body(cs, "claimsCycle");
        int iApply = cycle.indexOf("AppClaim.applyFromFile(ctx, userId);");
        int iAnnounce = cycle.indexOf("announceHolds(ctx, userId, applied);");
        int iHonour = cycle.indexOf("honourReleaseAsks(ctx);");
        int iRefresh = cycle.indexOf("AppHeld.refresh(ctx);");
        check("P-RH1 source: applyFromFile, announceHolds, honourReleaseAsks, AppHeld.refresh, in that order",
                iApply >= 0 && iAnnounce > iApply && iHonour > iAnnounce && iRefresh > iHonour);
        String honour = body(cs, "honourReleaseAsks");
        check("P-RH2 source: honourReleaseAsks lets go through AppHeld.release(ctx, pkg), never releaseAll",
                honour.contains("AppHeld.release(ctx, pkg);") && !honour.contains("releaseAll"));

        System.out.println();
        System.out.println("passed " + pass + ", failed " + fail);
        System.exit(fail == 0 ? 0 : 1);
    }
}
