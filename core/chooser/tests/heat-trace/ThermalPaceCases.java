package com.nowhere.chooser;

/** NWP-20270104-02: ThermalPace's wait between two apps. Each failed case prints "FAIL T<n> ..."; exits 1 on any. */
public final class ThermalPaceCases {
    private static int fails = 0;

    private static void eq(String id, String what, long got, long want) {
        if (got == want) {
            System.out.println("ok " + id + " " + what);
        } else {
            System.out.println("FAIL " + id + " " + what + ": got " + got + " want " + want);
            fails++;
        }
    }

    public static void main(String[] args) {
        // T1: below MODERATE the sweep goes at once.
        eq("T1", "status 0 (NONE) goes now", ThermalPace.next(0, 0L), 0L);
        eq("T1", "status 1 (LIGHT) goes now", ThermalPace.next(1, 0L), 0L);

        // T2: MODERATE (2) to SHUTDOWN (6) wait one poll.
        for (int s = 2; s <= 6; s++) eq("T2", "status " + s + " waits one poll", ThermalPace.next(s, 0L), 15_000L);
        eq("T2", "POLL_MS is 15 s", ThermalPace.POLL_MS, 15_000L);

        // T3: the bound. The last poll is cut to what is left; at or past the bound the sweep goes.
        eq("T3", "MAX_WAIT_MS is 3 min", ThermalPace.MAX_WAIT_MS, 180_000L);
        eq("T3", "the last poll is cut to what is left", ThermalPace.next(3, 170_000L), 10_000L);
        eq("T3", "a full poll still fits", ThermalPace.next(3, 165_000L), 15_000L);
        eq("T3", "waited == MAX_WAIT_MS goes now", ThermalPace.next(6, 180_000L), 0L);
        eq("T3", "waited > MAX_WAIT_MS goes now", ThermalPace.next(6, 200_000L), 0L);
        long w = 0;
        int polls = 0;
        for (long d; (d = ThermalPace.next(5, w)) > 0 && polls < 100; polls++) w += d;
        eq("T3", "a status that never drops waits MAX_WAIT_MS in all", w, 180_000L);

        // T4: a failed read never holds the sweep.
        eq("T4", "status -1 (a failed read) goes now", ThermalPace.next(-1, 0L), 0L);
        eq("T4", "status 7 (outside 0..6) goes now", ThermalPace.next(7, 0L), 0L);

        // T5: the bound stays below SweepStall.STALL_MS (5 minutes).
        eq("T5", "MAX_WAIT_MS < 5 min", ThermalPace.MAX_WAIT_MS < 5L * 60 * 1000 ? 1 : 0, 1);

        // T6: a fake status source 3, 3, 2, 1, read as heatPace reads it: three polls, 45 s, stops at the 1.
        int[] fake = {3, 3, 2, 1};
        int r = 0;
        long waited = 0;
        while (true) {
            long d = ThermalPace.next(fake[r], waited);
            if (d == 0) break;
            waited += d;
            r++;
        }
        eq("T6", "the fake sequence 3,3,2,1 waits 45 s", waited, 45_000L);
        eq("T6", "it stops at the 1 (the fourth read)", r, 3);

        if (fails > 0) {
            System.out.println(fails + " ThermalPace case(s) FAILED");
            System.exit(1);
        }
    }
}
