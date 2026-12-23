package com.nowhere.chooser;

import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.BooleanSupplier;
import java.util.function.LongConsumer;
import java.util.function.Supplier;

/**
 * NWP-20270101-13: how Profile > Calls waits out the session lock. RELAY-STATUS, RELAY-HERE, RELAY-PAIR, RELAY-OFF
 * and RELAY-HERE-SET are in the agent's TryLock set (core/agent/main.go): while a sign-in's Auto sweep holds
 * sessionMu they answer a bare "BUSY", which changed nothing, so the caller asks again. A sweep takes minutes, so the
 * screen asks 2 s apart for up to 30 minutes (MAX_BUSY) while it is shown, and a switch change made during the lock is
 * held and sent once the lock is free. Pure (java.* only): compiled unchanged and run by
 * core/vendor-common/bin/test-relay-calls-java.sh.
 */
final class CallsWait {
    /** The gap between two asks. */
    static final long GAP_MS = 2000;
    /** The most asks in all while the reply is BUSY: 900 asks 2 s apart is 30 minutes, the thread is still bounded. */
    static final int MAX_BUSY = 900;
    /** The most asks that got no answer (null or ""), as the Calls screen asked before. */
    static final int MAX_EMPTY = 4;

    /** The switch changes waiting for the lock (hold() before the first ask, release() in a finally). */
    private static final AtomicInteger HELD = new AtomicInteger();

    private CallsWait() {}

    /**
     * Calls call until its reply is neither exactly "BUSY" nor empty (null or ""), and returns that reply. A BUSY is
     * asked again after sleep(gapMs) while the asks in all are below maxBusy; an empty reply while the empty asks are
     * below maxEmpty. When a limit is spent the last reply is returned ("" for a null). onFirstBusy runs once, at the
     * first BUSY. Before each ask after the first (after its sleep), wanted is read: false returns null at once,
     * without another ask, and so does an interrupted thread (its sleep no longer waits). So null means only "no
     * longer wanted". There is never a sleep after the last ask.
     */
    static String untilFree(Supplier<String> call, BooleanSupplier wanted, Runnable onFirstBusy, LongConsumer sleep,
                            long gapMs, int maxBusy, int maxEmpty) {
        int asks = 0;
        int empty = 0;
        boolean busySeen = false;
        while (true) {
            if (asks > 0) {
                sleep.accept(gapMs);
                if (Thread.currentThread().isInterrupted() || !wanted.getAsBoolean()) return null;
            }
            String reply = call.get();
            asks++;
            if (reply == null || reply.isEmpty()) {
                empty++;
                if (empty >= maxEmpty || asks >= maxBusy) return "";
                continue;
            }
            if (!"BUSY".equals(reply)) return reply;
            if (!busySeen) {
                busySeen = true;
                onFirstBusy.run();
            }
            if (asks >= maxBusy) return reply;
        }
    }

    /** The pause between two asks: Thread.sleep, the interrupt flag kept. */
    static void pause(long ms) {
        try {
            Thread.sleep(ms);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    /** A switch change starts waiting for the lock. */
    static void hold() {
        HELD.incrementAndGet();
    }

    /** A switch change has its final reply, or was dropped. */
    static void release() {
        HELD.decrementAndGet();
    }

    /** The count of switch changes waiting for the lock: while it is above 0 the Calls screen does not read. */
    static int held() {
        return HELD.get();
    }
}
