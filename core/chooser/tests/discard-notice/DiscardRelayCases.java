package com.nowhere.chooser;

import android.content.Context;
import android.os.SystemClock;

/**
 * NWP-20261220-04: the RELAY cases of core/vendor-common/bin/test-discard-notice-java.sh. The REAL DiscardNowRelay,
 * BackNowCycle and DaemonReadCap compile against the stubs beside this file and run: a read at once, then not before
 * 60 s; a broadcast only when the landed stamp moves to a new positive value; a failed read or send changes nothing
 * that would lose a later send; a session change reads again; a read that ends after its session sends nothing.
 */
public final class DiscardRelayCases {
    private static int fails;

    private static void check(boolean ok, String what) {
        if (ok) System.out.println("ok RELAY " + what);
        else { fails++; System.out.println("FAIL RELAY " + what); }
    }

    /** Wait for every relay read thread to finish. */
    private static void settle() throws InterruptedException {
        for (int i = 0; i < 200; i++) {
            boolean live = false;
            for (Thread t : Thread.getAllStackTraces().keySet()) {
                if ("nowhere-discard-now".equals(t.getName()) && t.isAlive()) { live = true; t.join(5000); }
            }
            if (!live) return;
        }
    }

    private static void tick(Context app, int uid) throws InterruptedException {
        DiscardNowRelay.tick(app, uid);
        settle();
    }

    public static void main(String[] a) throws Exception {
        Context app = new Context();
        DaemonSocket.reply = "OK 0";
        tick(app, 10);
        check(DaemonSocket.READS.get() == 1, "the first tick of a session reads at once");
        check(Context.SENT.isEmpty(), "a stamp of 0 (no seal landed) sends nothing");
        DaemonSocket.reply = "OK 500";
        SystemClock.now += 30_000;
        tick(app, 10);
        check(DaemonSocket.READS.get() == 1 && Context.SENT.isEmpty(), "a tick 30 s later reads nothing");
        SystemClock.now += 30_000;
        tick(app, 10);
        check(DaemonSocket.READS.get() == 2 && Context.SENT.size() == 1 && Context.SENT.get(0) == 10,
                "60 s after the last read it reads again and a moved stamp sends one broadcast to the session user");
        SystemClock.now += 60_000;
        tick(app, 10);
        check(DaemonSocket.READS.get() == 3 && Context.SENT.size() == 1, "the same stamp again sends nothing");
        DaemonSocket.reply = "";
        SystemClock.now += 60_000;
        tick(app, 10);
        check(Context.SENT.size() == 1, "a failed read sends nothing");
        DaemonSocket.reply = "OK 500";
        SystemClock.now += 60_000;
        tick(app, 10);
        check(Context.SENT.size() == 1, "a failed read keeps the last stamp: the same stamp after it sends nothing");
        DaemonSocket.reply = "OK 600";
        Context.failSend = true;
        SystemClock.now += 60_000;
        tick(app, 10);
        Context.failSend = false;
        check(Context.SENT.size() == 1, "a refused send records nothing");
        SystemClock.now += 60_000;
        tick(app, 10);
        check(Context.SENT.size() == 2, "after a refused send the same stamp sends again");

        // A session change: the new session reads at once and its first positive stamp is news.
        tick(app, 11);
        check(DaemonSocket.READS.get() == 8 && Context.SENT.size() == 3 && Context.SENT.get(2) == 11,
                "a new session reads at once and sends to its own user");

        // end(): the next session starts over, and a read that ends after end() sends nothing.
        DiscardNowRelay.end(app);
        DaemonSocket.reply = "OK 700";
        DaemonSocket.gate = new java.util.concurrent.CountDownLatch(1);
        DiscardNowRelay.tick(app, 12);
        for (int i = 0; i < 100 && DaemonSocket.READS.get() < 9; i++) Thread.sleep(10);
        DiscardNowRelay.end(app);
        DaemonSocket.gate.countDown();
        settle();
        DaemonSocket.gate = null;
        check(DaemonSocket.READS.get() == 9 && Context.SENT.size() == 3, "a read that ends after its session ended sends nothing");
        tick(app, 12);
        check(DaemonSocket.READS.get() == 10 && Context.SENT.size() == 4 && Context.SENT.get(3) == 12,
                "after end() the next tick reads at once and the stale read did not hold the latch");

        System.out.println(fails == 0 ? "PASS DiscardRelayCases" : "FAIL DiscardRelayCases: " + fails);
        System.exit(Math.min(fails, 100));
    }
}
