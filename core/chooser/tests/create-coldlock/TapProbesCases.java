package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

// NWP-20261225-20: the cases for TapProbes, the probes a Create or sign-in tap makes before any credential is used.
// Fake Senders record each request and its read cap; none of them sleeps. args[0] = DaemonSocket.CONNECT_CAP_MS, which
// run.sh reads from DaemonSocket.java (that class imports android.*, so it is not compiled here). The bound case adds
// it to every recorded read cap: a raised connect cap, a probe sent after silence, or a long read cap breaks it.
public final class TapProbesCases {
    static int fails = 0, runs = 0;

    static void check(String name, boolean ok, Object got) {
        runs++;
        if (!ok) {
            fails++;
            System.out.println("FAIL " + name + "\n     got: " + got);
        }
    }

    /** Answers each request with the next reply in order; "" is no answer. Records request and cap. */
    static final class Fake implements TapProbes.Sender {
        final List<String> replies;
        final List<String> asked = new ArrayList<>();
        final List<Integer> caps = new ArrayList<>();

        Fake(String... replies) { this.replies = Arrays.asList(replies); }

        public String ask(String request, int capMs) {
            asked.add(request);
            caps.add(capMs);
            int i = asked.size() - 1;
            return i < replies.size() ? replies.get(i) : "";
        }

        String show() { return asked.toString().replace("\n", "\\n") + " caps " + caps; }

        /** Worst case from the tap: one connect plus one read for every request sent. */
        long worst(int connectCapMs) {
            long t = 0;
            for (int c : caps) t += connectCapMs + c;
            return t;
        }
    }

    public static void main(String[] a) {
        final int connectCap = Integer.parseInt(a[0]);
        final String CL = "GET-COLDLOCK\n", PEND = "GET-COLDLOCK-PENDING\n", OTA = "OTA-STATUS\n";

        // ---- the constants ----
        check("tap: NO_ANSWER is the gate's words, exact",
                "the phone didn't answer — try again in a moment".equals(TapProbes.NO_ANSWER), TapProbes.NO_ANSWER);
        check("tap: BOUND_MS is 20000", TapProbes.BOUND_MS == 20000, TapProbes.BOUND_MS);
        check("tap: OTA_CAP_MS is 8000", TapProbes.OTA_CAP_MS == 8000, TapProbes.OTA_CAP_MS);

        // ---- a daemon that never answers ----
        Fake f = new Fake();
        TapProbes.Result r = TapProbes.run(f);
        check("tap: a silent daemon is asked once, GET-COLDLOCK", f.asked.equals(Arrays.asList(CL)), f.show());
        check("tap: a silent daemon is silent", r.silent, r.silent);
        check("tap: GET-COLDLOCK's cap is SHORT_MS", !f.caps.isEmpty() && f.caps.get(0) == DaemonReadCap.SHORT_MS,
                f.show());
        check("tap: on a silent daemon the tap ends within BOUND_MS (connect + read of every request sent)",
                !f.caps.isEmpty() && f.worst(connectCap) <= TapProbes.BOUND_MS,
                f.worst(connectCap) + " ms (connect cap " + connectCap + "), " + f.show());

        // ---- NONE, then silence ----
        f = new Fake("NONE\n");
        r = TapProbes.run(f);
        check("tap: NONE then silence: GET-COLDLOCK, GET-COLDLOCK-PENDING, nothing more",
                f.asked.equals(Arrays.asList(CL, PEND)), f.show());
        check("tap: NONE then silence is silent", r.silent, r.silent);
        check("tap: GET-COLDLOCK-PENDING's cap is SHORT_MS",
                f.caps.size() == 2 && f.caps.get(1) == DaemonReadCap.SHORT_MS, f.show());

        // ---- a named uid, then OTA silence ----
        f = new Fake("COLDLOCK 12 nokey nopin x\n");
        r = TapProbes.run(f);
        check("tap: a named uid skips GET-COLDLOCK-PENDING", f.asked.equals(Arrays.asList(CL, OTA)), f.show());
        check("tap: a named uid then OTA silence is silent", r.silent, r.silent);
        check("tap: OTA-STATUS's cap is OTA_CAP_MS", f.caps.size() == 2 && f.caps.get(1) == TapProbes.OTA_CAP_MS,
                f.show());
        check("tap: a skipped pending probe leaves pendingReply empty", "".equals(r.pendingReply), r.pendingReply);

        // ---- every probe answers ----
        f = new Fake("NONE\n", "PENDING 14\n", "DOWNLOADING 0.5.63\nPROG 40\n");
        r = TapProbes.run(f);
        check("tap: all answering: three requests in order", f.asked.equals(Arrays.asList(CL, PEND, OTA)), f.show());
        check("tap: all answering is not silent", !r.silent, r.silent);
        check("tap: all answering carries the replies",
                "NONE".equals(r.coldLock) && "PENDING 14".equals(r.pendingReply)
                        && "DOWNLOADING 0.5.63".equals(r.otaState),
                r.coldLock + " | " + r.pendingReply + " | " + r.otaState);
        f = new Fake("COLDLOCK 12 nokey nopin Mary Ann\n", "NONE\n");
        r = TapProbes.run(f);
        check("tap: a named uid, OTA answering: two requests, not silent, the reply kept",
                f.asked.equals(Arrays.asList(CL, OTA)) && !r.silent && "COLDLOCK 12 nokey nopin Mary Ann".equals(r.coldLock)
                        && "NONE".equals(r.otaState), f.show() + " " + r.coldLock);
        // a GET-COLDLOCK that names no usable uid still asks the pending probe (today's rule)
        for (String cl : new String[]{"COLDLOCK x nokey nopin a", "COLDLOCK 12", "COLDLOCK 0 nokey nopin a", "ERR"}) {
            f = new Fake(cl, "NONE", "NONE");
            r = TapProbes.run(f);
            check("tap: '" + cl + "' names no uid, so the pending probe is asked",
                    f.asked.equals(Arrays.asList(CL, PEND, OTA)) && !r.silent, f.show());
        }
        // a Sender that throws is no answer
        r = TapProbes.run((req, cap) -> { throw new RuntimeException("x"); });
        check("tap: a Sender that throws is silent", r.silent, r.silent);
        // null is no answer
        r = TapProbes.run((req, cap) -> null);
        check("tap: a null reply is silent", r.silent, r.silent);

        // ---- the uid rule ----
        check("uid: COLDLOCK 12", TapProbes.coldLockUid("COLDLOCK 12 nokey nopin alice\n") == 12,
                TapProbes.coldLockUid("COLDLOCK 12 nokey nopin alice\n"));
        check("uid: NONE", TapProbes.coldLockUid("NONE") == -1, TapProbes.coldLockUid("NONE"));
        check("uid: null", TapProbes.coldLockUid(null) == -1, TapProbes.coldLockUid(null));
        check("uid: not a number", TapProbes.coldLockUid("COLDLOCK x nokey") == -1, TapProbes.coldLockUid("COLDLOCK x nokey"));

        System.out.println(fails == 0 ? "ALL " + runs + " PASS (TapProbes)" : fails + " of " + runs + " FAILED (TapProbes)");
        System.exit(fails == 0 ? 0 : 1);
    }
}
