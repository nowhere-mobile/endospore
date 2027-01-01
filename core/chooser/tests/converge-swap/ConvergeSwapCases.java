package com.nowhere.chooser;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.util.Log;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;

/** NWP-20261220-08: the cases of test-converge-swap-java.sh. Each failed check prints "--- FAIL <check>: ...". */
public class ConvergeSwapCases {
    static int fails;
    static final String A = "com.example.alpha", B = "org.sample.beta", C = "net.demo.gamma";

    static void check(String id, boolean ok, String what) {
        if (!ok) { fails++; System.out.println("--- FAIL " + id + ": " + what); }
    }

    static List<String> L(String... s) { return new ArrayList<>(Arrays.asList(s)); }

    static ConvergeSwap.Ev ev(String pkg, String cls, int type) { return new ConvergeSwap.Ev(pkg, cls, type); }

    static Object[] row(String pkg, String cls, int type) { return new Object[] {pkg, cls, type}; }

    static final int RES = ConvergeSwap.ACTIVITY_RESUMED, PAU = ConvergeSwap.ACTIVITY_PAUSED, STO = ConvergeSwap.ACTIVITY_STOPPED;

    /** A fresh session: an empty record dir, screen on, usage readable, no events. */
    static Context fresh() throws Exception {
        Context.noBackup = java.nio.file.Files.createTempDirectory("cvs").toFile();
        Context.interactive = 1; Context.usage = true; Context.serial = 7; Context.created = 1000;
        android.app.usage.UsageStatsManager.events = new ArrayList<>();
        DaemonSocket.SWAPS.clear(); DaemonSocket.swapReply = "OK"; DaemonSocket.swapSleepMs = 0;
        DaemonSocket.discard = L(A + "\tthis phone\tother phone\t5", "END");
        return new Context();
    }

    static void waitFor(java.util.function.BooleanSupplier c) throws Exception {
        for (int i = 0; i < 400 && !c.getAsBoolean(); i++) Thread.sleep(5);
    }

    static long passLines() {
        synchronized (Log.LINES) { return Log.LINES.stream().filter(s -> s.startsWith("converge-swap: pending=")).count(); }
    }

    static void settleThreads(String name) throws Exception {
        waitFor(() -> Thread.getAllStackTraces().keySet().stream().noneMatch(t -> name.equals(t.getName())));
    }

    public static void main(String[] args) throws Exception {
        // parse-units: units only, an invalid package or special unit dropped, NONE empty, ERR / no END unreadable
        List<String> u = ConvergeSwap.units(L(A + "\tw\tl\t5", "#keys\tw\tl\t5", "media\tw\tl\t5", A + "\tw\tl\t6",
                "garbage", "1com.bad.pkg\tw\tl\t5", B + "\tw\tl", C + "\tw\tl\t7", "END"));
        check("parse-units", u != null && u.equals(L(A, C)), "units of a mixed reply, got " + u);
        check("parse-units", ConvergeSwap.units(L("NONE")) != null && ConvergeSwap.units(L("NONE")).isEmpty(), "NONE is no unit");
        check("parse-units", ConvergeSwap.units(L("ERR")) == null, "ERR is unreadable");
        check("parse-units", ConvergeSwap.units(L(A + "\tw\tl\t5")) == null, "a reply with no END is unreadable");
        check("parse-units", ConvergeSwap.units(null) == null && ConvergeSwap.units(L()) == null, "no reply is unreadable");
        for (String p : new String[] {"a.b", "com.x_1.y9", A}) check("parse-units", ConvergeSwap.validPkg(p), p + " is a package");
        for (String p : new String[] {"", "com", ".a.b", "a..b", "a.b.", "a.1b", "a.b-c", "#keys", "a b.c", null})
            check("parse-units", !ConvergeSwap.validPkg(p), p + " is not a package");

        // parse-behind: GET-BEHIND's apps in order, with their words; what cannot be read is null, never "none"
        Map<String, Integer> bh = ConvergeSwap.behind(L(B, A + "\tkeys", C + "\tlater", "com.d\tidle", "com.e\tkeys\tidle", "END"));
        check("parse-behind", bh != null && new ArrayList<>(bh.keySet()).equals(L(B, A, C, "com.d", "com.e")), "the apps in reply order, got " + bh);
        check("parse-behind", bh != null && new ArrayList<>(bh.values()).equals(Arrays.asList(0, 1, 1, 2, 3)),
                "no word, keys, an unknown word as keys, idle, both: " + bh);
        check("parse-behind", ConvergeSwap.behind(L("NONE")) != null && ConvergeSwap.behind(L("NONE")).isEmpty(), "NONE is no app");
        check("parse-behind", ConvergeSwap.behind(L("END")) != null && ConvergeSwap.behind(L("END")).isEmpty(), "END alone is no app");
        for (List<String> bad : Arrays.asList(null, L(), L("ERR"), L(A), L(A, "garbage", "END"), L("", "END")))
            check("parse-behind", ConvergeSwap.behind(bad) == null, "unreadable: " + bad);

        // swapped-filter and attempt-cap over pending()
        Map<String, Integer> att = new HashMap<>();
        att.put(B, 2); att.put(C, ConvergeSwap.MAX_ATTEMPTS);
        List<String> pend = ConvergeSwap.pending(L(A, B, C), new HashSet<>(L(A)), att);
        check("swapped-filter", !pend.contains(A), "a swapped app is pending again: " + pend);
        check("attempt-cap", pend.equals(L(B)), "2 tries pending, 3 not: " + pend);
        check("attempt-cap", ConvergeSwap.MAX_ATTEMPTS == 3, "MAX_ATTEMPTS is 3");

        // usage-order: the on-screen rule over event sequences
        List<ConvergeSwap.Ev> other = L2(ev(B, "B", RES));
        check("usage-order", !ConvergeSwap.swapNow(A, false, L2(ev(A, "X", RES))), "resumed only -> wait");
        check("usage-order", ConvergeSwap.swapNow(A, false, L2(ev(A, "X", RES), ev(A, "X", PAU))), "resumed then paused -> swap");
        check("usage-order", ConvergeSwap.swapNow(A, false, L2(ev(A, "X", RES), ev(A, "X", STO))), "resumed then stopped -> swap");
        check("usage-order", !ConvergeSwap.swapNow(A, false, L2(ev(A, "X", RES), ev(A, "X", PAU), ev(A, "X", RES))), "resumed again -> wait");
        check("usage-order", !ConvergeSwap.swapNow(A, false, L2(ev(A, "X", RES), ev(A, "X", PAU), ev(A, "Y", RES), ev(A, "X", STO))),
                "a second activity on screen while the first stops -> wait");
        check("usage-order", ConvergeSwap.swapNow(A, false, L2(ev(A, "X", RES), ev(B, "B", RES), ev(A, "X", STO))), "another app in front -> swap");
        // absent-package / empty-query / null
        check("absent-package", ConvergeSwap.swapNow(A, false, other), "no event of the app, one of another -> swap");
        check("empty-query", !ConvergeSwap.swapNow(A, false, L2()), "an empty query -> wait");
        check("null-manager", !ConvergeSwap.swapNow(A, false, null), "no events (no manager) -> wait");
        // screen-off
        check("screen-off", ConvergeSwap.swapNow(A, true, null) && ConvergeSwap.swapNow(A, true, L2())
                && ConvergeSwap.swapNow(A, true, L2(ev(A, "X", RES))), "screen off -> swap all");
        check("ok-only", ConvergeSwap.ok("OK") && !ConvergeSwap.ok("ERR") && !ConvergeSwap.ok("") && !ConvergeSwap.ok(null)
                && !ConvergeSwap.ok("OKAY"), "only an exact OK is a done swap");

        // session-reset: the record round-trips; another serial starts empty; a malformed record reads null
        ConvergeSwap.State st = new ConvergeSwap.State(7); st.swapped.add(A); st.attempts.put(B, 2);
        ConvergeSwap.State back = ConvergeSwap.decode(ConvergeSwap.encode(st), 7);
        check("session-reset", back != null && back.swapped.equals(st.swapped) && back.attempts.equals(st.attempts), "the record round-trips");
        ConvergeSwap.State other8 = ConvergeSwap.decode(ConvergeSwap.encode(st), 8);
        check("session-reset", other8 != null && other8.swapped.isEmpty() && other8.attempts.isEmpty(), "another serial starts empty");
        check("session-reset", ConvergeSwap.decode("junk\n", 7) == null && ConvergeSwap.decode(ConvergeSwap.HEADER + "7\nx\ty\n", 7) == null,
                "a malformed record is unreadable");

        // ---- the receiver, run as a pass (runPass on this thread)
        Context app = fresh();
        android.app.usage.UsageStatsManager.events = L3(row(A, "X", RES));
        ConvergeSwapReceiver.runPass(app, L(A));
        check("usage-order", DaemonSocket.SWAPS.isEmpty(), "the receiver swapped an app on screen: " + DaemonSocket.SWAPS);
        check("usage-order", android.app.usage.UsageStatsManager.lastSince == 1000, "the query does not start at the session's start");
        android.app.usage.UsageStatsManager.events = L3(row(A, "X", RES), row(A, "X", PAU));
        ConvergeSwapReceiver.runPass(app, L(A));
        check("command-selection", DaemonSocket.SWAPS.equals(L(A)), "one CONVERGE-SWAP for the paused app, got " + DaemonSocket.SWAPS);
        ConvergeSwapReceiver.runPass(app, L(A));
        check("ok-only", DaemonSocket.SWAPS.equals(L(A)), "an app swapped with OK was swapped again: " + DaemonSocket.SWAPS);
        // empty query, screen on: wait for every app
        app = fresh();
        android.app.usage.UsageStatsManager.events = L3();
        ConvergeSwapReceiver.runPass(app, L(A, B));
        check("empty-query", DaemonSocket.SWAPS.isEmpty(), "an empty query swapped: " + DaemonSocket.SWAPS);
        // only the apps ConvergeSwap returned: B is on screen, C has no event while another app has some
        android.app.usage.UsageStatsManager.events = L3(row(B, "B", RES), row(A, "X", PAU));
        ConvergeSwapReceiver.runPass(app, L(A, B, C));
        check("command-selection", DaemonSocket.SWAPS.equals(L(A, C)), "swaps A and C, not B: " + DaemonSocket.SWAPS);
        // a screen-off trigger counts only while the screen is still off: each pass reads the screen state itself
        app = fresh();
        android.app.usage.UsageStatsManager.events = L3(row(A, "X", RES));
        Context.interactive = 1;
        ConvergeSwapReceiver.runPass(app, L(A));
        check("delayed-screen-off", DaemonSocket.SWAPS.isEmpty(), "a screen-off trigger swapped with the screen on again");
        Context.interactive = -1;
        ConvergeSwapReceiver.runPass(app, L(A));
        check("delayed-screen-off", DaemonSocket.SWAPS.isEmpty(), "an unknown screen state swapped an app on screen");
        Context.interactive = 0;
        ConvergeSwapReceiver.runPass(app, L(A));
        check("screen-off", DaemonSocket.SWAPS.equals(L(A)), "screen off swaps the app on screen: " + DaemonSocket.SWAPS);
        // landed-screen-off (RF-001): a landed-save trigger with the screen off swaps, whatever the usage data reads
        app = fresh(); Context.interactive = 0; Context.usage = false;
        ConvergeSwapReceiver.runPass(app, L(A));
        check("landed-screen-off", DaemonSocket.SWAPS.equals(L(A)), "a landed save with the screen off and no usage manager did not swap: " + DaemonSocket.SWAPS);
        app = fresh(); Context.interactive = 0;
        android.app.usage.UsageStatsManager.events = L3();
        ConvergeSwapReceiver.runPass(app, L(A, B));
        check("landed-screen-off", DaemonSocket.SWAPS.equals(L(A, B)), "a landed save with the screen off and an empty query did not swap: " + DaemonSocket.SWAPS);
        // through onReceive: the screen-off trigger found nothing, then a save landed with the screen still off
        app = fresh(); Context.interactive = 0; DaemonSocket.discard = L("NONE");
        android.app.usage.UsageStatsManager.events = L3(row(A, "X", RES));
        BroadcastReceiver.RESULTS.clear();
        new ConvergeSwapReceiver().onReceive(app, new android.content.Intent());
        settleThreads("nowhere-converge-read");
        DaemonSocket.discard = L(A + "\tthis phone\tother phone\t5", "END");
        long b0 = passLines();
        new ConvergeSwapReceiver().onReceive(app, new android.content.Intent());
        waitFor(() -> passLines() > b0);
        check("landed-screen-off", DaemonSocket.SWAPS.equals(L(A)), "a later landed save with the screen still off did not swap: " + DaemonSocket.SWAPS);
        // ok-only + attempt-cap: ERR leaves it pending, at most 3 tries
        app = fresh(); Context.interactive = 0; DaemonSocket.swapReply = "ERR";
        for (int i = 0; i < 5; i++) ConvergeSwapReceiver.runPass(app, L(A));
        check("ok-only", DaemonSocket.SWAPS.size() >= 2, "an ERR recorded the app as swapped: " + DaemonSocket.SWAPS.size() + " tries");
        check("attempt-cap", DaemonSocket.SWAPS.size() == 3, "3 tries per app, got " + DaemonSocket.SWAPS.size());
        // session-reset in the receiver: a new serial swaps again
        DaemonSocket.SWAPS.clear(); DaemonSocket.swapReply = "OK"; Context.serial = 8;
        ConvergeSwapReceiver.runPass(app, L(A));
        check("session-reset", DaemonSocket.SWAPS.equals(L(A)), "a new serial did not clear the record: " + DaemonSocket.SWAPS);
        java.nio.file.Files.write(new java.io.File(Context.noBackup, ConvergeSwapReceiver.STATE_FILE).toPath(), "junk\n".getBytes());
        DaemonSocket.SWAPS.clear();
        ConvergeSwapReceiver.runPass(app, L(B));
        check("session-reset", DaemonSocket.SWAPS.isEmpty(), "an unreadable record still swapped");
        // null-manager: screen on -> no swap, one fixed-word log; screen off still swaps
        app = fresh(); Context.usage = false;
        ConvergeSwapReceiver.runPass(app, L(A));
        ConvergeSwapReceiver.runPass(app, L(A));
        check("null-manager", DaemonSocket.SWAPS.isEmpty(), "a null manager swapped with the screen on");
        long nu;
        synchronized (Log.LINES) { nu = Log.LINES.stream().filter(s -> s.equals("converge-swap: no-usage-manager")).count(); }
        check("null-manager", nu == 1, "the null manager is logged once with its fixed word, got " + nu);
        Context.interactive = 0;
        ConvergeSwapReceiver.runPass(app, L(A));
        check("null-manager", DaemonSocket.SWAPS.equals(L(A)), "screen off with a null manager did not swap");

        // ---- broadcast-finish: through onReceive, the swap runs only after finish()
        app = fresh(); Context.interactive = 0;
        BroadcastReceiver.RESULTS.clear(); DaemonSocket.UNFINISHED_AT_SWAP.set(0);
        long before = passLines();
        new ConvergeSwapReceiver().onReceive(app, new android.content.Intent());
        waitFor(() -> passLines() > before);
        check("broadcast-finish", DaemonSocket.SWAPS.equals(L(A)), "the broadcast did not swap: " + DaemonSocket.SWAPS);
        check("broadcast-finish", DaemonSocket.UNFINISHED_AT_SWAP.get() == 0, "a swap ran before PendingResult.finish()");
        check("broadcast-finish", BroadcastReceiver.RESULTS.size() == 1 && BroadcastReceiver.RESULTS.get(0).finished, "the broadcast was not finished");
        // a NONE list finishes and swaps nothing
        app = fresh(); Context.interactive = 0; DaemonSocket.discard = L("NONE");
        new ConvergeSwapReceiver().onReceive(app, new android.content.Intent());
        settleThreads("nowhere-converge-read");
        check("broadcast-finish", BroadcastReceiver.RESULTS.get(1).finished && DaemonSocket.SWAPS.isEmpty(), "NONE swapped or left the broadcast open");

        // ---- serialized-worker: many triggers at once, never two swaps at once
        app = fresh(); Context.interactive = 0; DaemonSocket.swapSleepMs = 30; DaemonSocket.MAX_IN_SWAP.set(0);
        DaemonSocket.SWAP_THREADS.clear();
        final Context fapp = app;
        long b2 = passLines();
        List<Thread> ts = new ArrayList<>();
        for (int i = 0; i < 6; i++) ts.add(new Thread(() -> ConvergeSwapReceiver.enqueue(fapp, L(A, B, C))));
        for (Thread t : ts) t.start();
        for (Thread t : ts) t.join();
        waitFor(() -> DaemonSocket.SWAPS.size() >= 3 && passLines() > b2);
        Thread.sleep(150);
        check("serialized-worker", DaemonSocket.MAX_IN_SWAP.get() == 1, "two swaps at once: " + DaemonSocket.MAX_IN_SWAP.get());
        check("serialized-worker", new HashSet<>(DaemonSocket.SWAPS).equals(new HashSet<>(L(A, B, C))) && DaemonSocket.SWAPS.size() == 3,
                "each app swapped once over six triggers: " + DaemonSocket.SWAPS);
        check("serialized-worker", DaemonSocket.SWAP_THREADS.equals(new HashSet<>(L("nowhere-converge-swap"))),
                "a swap ran off the one worker thread: " + DaemonSocket.SWAP_THREADS);
        DaemonSocket.swapSleepMs = 0;

        // ---- private-logs: no line names a package
        synchronized (Log.LINES) {
            for (String l : Log.LINES)
                check("private-logs", !l.contains(A) && !l.contains(B) && !l.contains(C) && !l.contains("phone"), "a log line names a package or label: " + l);
        }

        // ---- the relay (user 0)
        Context.SENT.clear(); DaemonSocket.SEAL_READS.set(0); android.os.SystemClock.now = 1000;
        DaemonSocket.sealReply = "OK 5";
        ConvergeSwapRelay.tick(app, 10); settleThreads("nowhere-converge-relay");
        check("relay-hooks", Context.SENT.equals(L("ConvergeSwapReceiver 10")), "the first stamp sends once to user 10: " + Context.SENT);
        ConvergeSwapRelay.tick(app, 10); settleThreads("nowhere-converge-relay");
        check("relay-hooks", DaemonSocket.SEAL_READS.get() == 1, "a second read inside 60 s: " + DaemonSocket.SEAL_READS.get());
        android.os.SystemClock.now += ConvergeSwapRelay.POLL_MS;
        ConvergeSwapRelay.tick(app, 10); settleThreads("nowhere-converge-relay");
        check("relay-hooks", DaemonSocket.SEAL_READS.get() == 2 && Context.SENT.size() == 1, "an unchanged stamp sent: " + Context.SENT);
        DaemonSocket.sealReply = "BUSY";
        android.os.SystemClock.now += ConvergeSwapRelay.POLL_MS;
        ConvergeSwapRelay.tick(app, 10); settleThreads("nowhere-converge-relay");
        check("relay-hooks", Context.SENT.size() == 1, "an unreadable reply sent: " + Context.SENT);
        DaemonSocket.sealReply = "OK 6";
        android.os.SystemClock.now += ConvergeSwapRelay.POLL_MS;
        ConvergeSwapRelay.tick(app, 10); settleThreads("nowhere-converge-relay");
        check("relay-hooks", Context.SENT.size() == 2, "a moved stamp did not send: " + Context.SENT);
        ConvergeSwapRelay.screenOff(app);
        check("relay-hooks", Context.SENT.size() == 3 && Context.SENT.get(2).equals("ConvergeSwapReceiver 10"), "screen off sends at once: " + Context.SENT);
        ConvergeSwapRelay.end(app);
        ConvergeSwapRelay.screenOff(app);
        check("relay-hooks", Context.SENT.size() == 3, "screen off with no session sent: " + Context.SENT);
        ConvergeSwapRelay.tick(app, 11); settleThreads("nowhere-converge-relay");
        check("relay-hooks", Context.SENT.size() == 4 && Context.SENT.get(3).equals("ConvergeSwapReceiver 11"),
                "a new session's first stamp sends to it: " + Context.SENT);

        System.out.println(fails == 0 ? "PASS converge-swap cases" : fails + " case check(s) failed");
        System.exit(fails == 0 ? 0 : 1);
    }

    @SafeVarargs static <T> List<T> L2(T... s) { return new ArrayList<>(Arrays.asList(s)); }
    static List<Object[]> L3(Object[]... s) { return new ArrayList<>(Arrays.asList(s)); }
}
