package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.List;

/**
 * NWP-20261220-16: cases over HandSwitchVerdict.decide and SignOutBegunReceiver (its stamp and runHandSwitch, the
 * watcher's sequence). Run by core/chooser/test-gate-switch-stamped.sh against the real sources. Each check prints
 * "ok    <NAME>" or "FAIL  <NAME>"; the suite's mutants are convicted by these names.
 */
public final class HandSwitchCases {
    static int fails = 0;
    static java.util.Set<String> failed = new java.util.TreeSet<>();

    static void check(String name, boolean cond, String what) {
        if (!cond) { fails++; failed.add(name); System.out.println("  FAIL  " + name + " " + what); }
    }

    static final long FAR = 1_000_000L; // a gate switch long ago, a sign-out never stamped
    static String d(int to, long gate, boolean so, boolean cl, boolean li, boolean ow, long sob, boolean act) {
        return HandSwitchVerdict.decide(to, gate, so, cl, li, ow, sob, act);
    }

    /** A scripted Env. The clock is ours; await advances it by the full wait unless onAwait acts first. */
    static final class FakeEnv implements SignOutBegunReceiver.Env {
        long now;
        int current = 0;
        boolean active = true;
        SignOutBegunReceiver.Guards g = new SignOutBegunReceiver.Guards(FAR, false, false, false, false);
        int statusReads = 0, coldLocks = 0, userReads = 0, awaits = 0;
        int statusBeforeAwait = 0;
        final List<String> words = new ArrayList<>();
        Runnable onAwait; // runs at the first await instead of the clock advance
        FakeEnv(long now) { this.now = now; }
        @Override public long uptime() { return now; }
        @Override public int currentUser() { userReads++; return current; }
        @Override public SignOutBegunReceiver.Guards guards() { return g; }
        @Override public boolean statusActive() { statusReads++; return active; }
        @Override public void coldLock() { coldLocks++; }
        @Override public void log(String w) { words.add(w); }
        @Override public void await(Object lock, long ms) {
            if (awaits == 0) statusBeforeAwait = statusReads;
            awaits++;
            if (awaits > 50) throw new IllegalStateException("wait loop does not end");
            if (onAwait != null) { Runnable r = onAwait; onAwait = null; r.run(); return; }
            now += ms;
        }
    }

    static void clear(int uid) { SignOutBegunReceiver.onSignal(uid, true, 0L); }

    public static void main(String[] a) {
        verdictOrder();
        receiverStamp();
        sequence();
        if (fails == 0) System.out.println("  ok    all HandSwitchVerdict / SignOutBegunReceiver cases");
        else System.out.println("  -- " + fails + " case(s) failed: " + failed);
        System.exit(fails == 0 ? 0 : 1);
    }

    static void verdictOrder() {
        final long B8 = 8_000L; // the throwaway end: sign-out begun 8 s before the switch
        // a switch to a user first of all, whatever else holds
        check("V_TO_USER_FIRST", "NO_TEARDOWN_TO_USER".equals(d(10, 0, true, true, true, true, B8, true)), "to=10");
        check("V_TO_USER_FIRST", "NO_TEARDOWN_TO_USER".equals(d(-1, FAR, false, false, false, false, -1, true)), "to=-1");
        // a gate-initiated switch within 20 s, before the flags and the sign-out
        check("V_GATE_SWITCH", "NO_TEARDOWN_GATE_SWITCH".equals(d(0, 5_000, true, true, true, true, B8, true)), "5 s");
        check("V_GATE_SWITCH", "NO_TEARDOWN_GATE_SWITCH".equals(d(0, 19_999, false, false, false, false, -1, true)), "19.999 s");
        check("V_GATE_SWITCH", "COLD_LOCK".equals(d(0, 20_000, false, false, false, false, -1, true)), "20 s is past it");
        // the four flags in today's left-to-right order, each ahead of the sign-out refusal
        check("V_ORDER_FLAGS", "NO_TEARDOWN_SIGNING_OUT".equals(d(0, FAR, true, true, true, true, B8, true)), "signingOut");
        check("V_ORDER_FLAGS", "NO_TEARDOWN_COLD_LOCK".equals(d(0, FAR, false, true, true, true, B8, true)), "coldLockLive");
        check("V_ORDER_FLAGS", "NO_TEARDOWN_LOGIN".equals(d(0, FAR, false, false, true, true, B8, true)), "loginInProgress");
        check("V_ORDER_FLAGS", "NO_TEARDOWN_OWNER".equals(d(0, FAR, false, false, false, true, B8, true)), "ownerSession");
        // the session's own sign-out, before STATUS
        check("V_SIGNOUT_RECENT", "DEFER_SIGNOUT".equals(d(0, FAR, false, false, false, false, B8, true)), "begun 8 s ago");
        check("V_SIGNOUT_RECENT", "DEFER_SIGNOUT".equals(d(0, FAR, false, false, false, false, B8, false)),
                "ahead of STATUS");
        check("V_SIGNOUT_RECENT", "DEFER_SIGNOUT".equals(d(0, FAR, false, false, false, false, 0, true)), "begun now");
        check("V_SIGNOUT_BOUNDARY", "DEFER_SIGNOUT".equals(d(0, FAR, false, false, false, false, 119_999, true)), "119.999 s");
        check("V_SIGNOUT_BOUNDARY", "COLD_LOCK".equals(d(0, FAR, false, false, false, false, 120_000, true)), "120 s");
        check("V_SIGNOUT_BOUNDARY", "COLD_LOCK".equals(d(0, FAR, false, false, false, false, 121_000, true)), "121 s");
        check("V_SIGNOUT_BOUNDARY", "COLD_LOCK".equals(d(0, FAR, false, false, false, false, -1, true)), "no stamp");
        // STATUS last
        check("V_STATUS", "NO_TEARDOWN_NO_SESSION".equals(d(0, FAR, false, false, false, false, -1, false)), "not ACTIVE");
        check("V_STATUS", "NO_TEARDOWN_NO_SESSION".equals(d(0, FAR, false, false, false, false, 121_000, false)),
                "not ACTIVE, old stamp");
        check("V_GRACE", HandSwitchVerdict.SIGN_OUT_GRACE_MS == 120_000L
                && HandSwitchVerdict.SIGN_OUT_GRACE_MS == 6 * HandSwitchVerdict.GATE_SWITCH_GRACE_MS, "120 s = 6 x 20 s");
    }

    static void receiverStamp() {
        check("R_UID_MATCH", !SignOutBegunReceiver.onSignal(0, false, 100), "user 0 must not stamp");
        check("R_UID_MATCH", !SignOutBegunReceiver.onSignal(-1, false, 100), "no uid must not stamp");
        check("R_UID_MATCH", SignOutBegunReceiver.sinceSignOutBegun(200) < 0, "nothing stamped");
        check("R_UID_MATCH", SignOutBegunReceiver.onSignal(10, false, 1_000), "uid 10 stamps");
        check("R_UID_MATCH", !SignOutBegunReceiver.onSignal(11, true, 2_000), "uid 11 must not clear uid 10's stamp");
        check("R_UID_MATCH", SignOutBegunReceiver.sinceSignOutBegun(3_000) == 2_000, "uid 10's stamp stands");
        // a repeated begin keeps the first stamp, so the deadline does not move
        SignOutBegunReceiver.onSignal(10, false, 50_000);
        check("R_DUP_BEGIN", SignOutBegunReceiver.sinceSignOutBegun(60_000) == 59_000, "first stamp kept");
        check("R_UID_MATCH", SignOutBegunReceiver.onSignal(10, true, 61_000), "uid 10 clears");
        check("R_UID_MATCH", SignOutBegunReceiver.sinceSignOutBegun(62_000) < 0, "cleared");
        // the broadcast: explicit, to user 0, the uid only (and the fixed end flag for an end)
        android.content.Context ctx = new android.content.Context();
        android.os.UserHandle.me = 12;
        SignOutBegunReceiver.sendBegun(ctx);
        check("R_SEND", ctx.lastTo == android.os.UserHandle.SYSTEM && ctx.lastSent.target == SignOutBegunReceiver.class
                && ctx.lastSent.extras.size() == 1
                && Integer.valueOf(12).equals(ctx.lastSent.extras.get(SignOutBegunReceiver.EXTRA_UID)), "begun send");
        SignOutBegunReceiver r = new SignOutBegunReceiver();
        android.os.SystemClock.now = 70_000;
        r.onReceive(ctx, ctx.lastSent);
        check("R_SEND", SignOutBegunReceiver.sinceSignOutBegun(71_000) == 1_000, "onReceive stamps uid 12");
        SignOutBegunReceiver.sendEnded(ctx);
        check("R_SEND", ctx.lastSent.extras.size() == 2
                && Boolean.TRUE.equals(ctx.lastSent.extras.get(SignOutBegunReceiver.EXTRA_ENDED)), "ended send");
        r.onReceive(ctx, ctx.lastSent);
        check("R_SEND", SignOutBegunReceiver.sinceSignOutBegun(72_000) < 0, "onReceive clears uid 12");
    }

    static void sequence() {
        // an early refusal reads no STATUS
        FakeEnv e = new FakeEnv(500_000);
        e.g = new SignOutBegunReceiver.Guards(5_000, false, false, false, false);
        String v = SignOutBegunReceiver.runHandSwitch(0, e);
        check("D_EARLY_NO_STATUS", "NO_TEARDOWN_GATE_SWITCH".equals(v) && e.statusReads == 0 && e.coldLocks == 0,
                "gate switch: " + v + " status=" + e.statusReads);
        e = new FakeEnv(500_000);
        v = SignOutBegunReceiver.runHandSwitch(10, e);
        check("D_EARLY_NO_STATUS", "NO_TEARDOWN_TO_USER".equals(v) && e.statusReads == 0 && e.coldLocks == 0,
                "to=10: " + v + " status=" + e.statusReads);
        // a hand-switch with no sign-out: today's COLD-LOCK, after one STATUS read
        e = new FakeEnv(500_000);
        v = SignOutBegunReceiver.runHandSwitch(0, e);
        check("D_PLAIN_HANDSWITCH", "COLD_LOCK".equals(v) && e.statusReads == 1 && e.coldLocks == 1 && e.awaits == 0,
                "no sign-out: " + v);
        e = new FakeEnv(500_000);
        e.active = false;
        v = SignOutBegunReceiver.runHandSwitch(0, e);
        check("D_PLAIN_HANDSWITCH", "NO_TEARDOWN_NO_SESSION".equals(v) && e.statusReads == 1 && e.coldLocks == 0,
                "no session: " + v);

        // the throwaway end: sign-out begun 8 s before the switch -> DEFER, no STATUS before the wait
        // ... the sign-out FAILED: SignOutEnded arrives, STATUS still ACTIVE, current user 0 -> COLD_LOCK once
        SignOutBegunReceiver.onSignal(20, false, 1_000_000);
        final FakeEnv f = new FakeEnv(1_008_000);
        f.onAwait = () -> SignOutBegunReceiver.onSignal(20, true, f.now + 3_000);
        v = SignOutBegunReceiver.runHandSwitch(0, f);
        check("D_THROWAWAY_DEFER", !f.words.isEmpty() && "DEFER_SIGNOUT".equals(f.words.get(0)) && f.statusBeforeAwait == 0,
                "first word " + f.words + " status before wait " + f.statusBeforeAwait);
        check("D_FAILED_SIGNOUT_RECHECK", "COLD_LOCK".equals(v) && f.statusReads == 1 && f.coldLocks == 1 && f.userReads == 1,
                "failed sign-out: " + v + " status=" + f.statusReads + " cold=" + f.coldLocks);

        // ... the sign-out COMPLETED: STATUS no longer ACTIVE -> no teardown
        SignOutBegunReceiver.onSignal(21, false, 2_000_000);
        final FakeEnv c = new FakeEnv(2_008_000);
        c.active = false;
        c.onAwait = () -> SignOutBegunReceiver.onSignal(21, true, c.now + 1_000);
        v = SignOutBegunReceiver.runHandSwitch(0, c);
        check("D_COMPLETED_SIGNOUT", "NO_TEARDOWN_NO_SESSION".equals(v) && c.statusReads == 1 && c.coldLocks == 0,
                "completed: " + v);

        // ... the current user is no longer 0 at the re-check -> nothing, and no STATUS
        SignOutBegunReceiver.onSignal(22, false, 3_000_000);
        final FakeEnv u = new FakeEnv(3_008_000);
        u.current = 22;
        u.onAwait = () -> SignOutBegunReceiver.onSignal(22, true, u.now + 1_000);
        v = SignOutBegunReceiver.runHandSwitch(0, u);
        check("D_USER_CHANGED", "NO_TEARDOWN_TO_USER".equals(v) && u.statusReads == 0 && u.coldLocks == 0,
                "user changed: " + v + " status=" + u.statusReads);

        // ... no SignOutEnded ever comes (one still sealing past 120 s): the grace runs out, then COLD_LOCK, which the
        // daemon answers "OK LOGOFF" while that logoff is in flight
        SignOutBegunReceiver.onSignal(23, false, 4_000_000);
        FakeEnv t = new FakeEnv(4_008_000);
        v = SignOutBegunReceiver.runHandSwitch(0, t);
        check("D_TIMEOUT_RECHECK", "COLD_LOCK".equals(v) && t.coldLocks == 1 && t.now >= 4_120_000 && t.statusBeforeAwait == 0,
                "timeout: " + v + " at " + t.now);
        check("D_TIMEOUT_RECHECK", SignOutBegunReceiver.sinceSignOutBegun(t.now) >= HandSwitchVerdict.SIGN_OUT_GRACE_MS,
                "the old stamp is past its grace");
        clear(23);

        // ... a second switch while the first waits: one re-check, at most one COLD-LOCK
        SignOutBegunReceiver.onSignal(24, false, 5_000_000);
        final FakeEnv p = new FakeEnv(5_008_000);
        final FakeEnv q = new FakeEnv(5_009_000);
        final String[] second = new String[1];
        p.onAwait = () -> {
            second[0] = SignOutBegunReceiver.runHandSwitch(0, q);
            SignOutBegunReceiver.onSignal(24, true, p.now + 1_000);
        };
        v = SignOutBegunReceiver.runHandSwitch(0, p);
        check("D_ONE_RECHECK", "COLD_LOCK".equals(v) && p.coldLocks == 1 && "DEFER_SIGNOUT".equals(second[0])
                && q.coldLocks == 0 && q.statusReads == 0 && q.awaits == 0, "second=" + second[0] + " q.cold=" + q.coldLocks);
        // after the re-check ran, a new deferral can wait again
        SignOutBegunReceiver.onSignal(25, false, 6_000_000);
        final FakeEnv n = new FakeEnv(6_001_000);
        n.onAwait = () -> SignOutBegunReceiver.onSignal(25, true, n.now);
        v = SignOutBegunReceiver.runHandSwitch(0, n);
        check("D_ONE_RECHECK", "COLD_LOCK".equals(v) && n.awaits == 1, "the pending claim is released: " + v);

        // the re-check reads the gate's flags fresh: a gate teardown that started meanwhile still owns it
        SignOutBegunReceiver.onSignal(26, false, 7_000_000);
        final FakeEnv o = new FakeEnv(7_001_000);
        o.onAwait = () -> {
            o.g = new SignOutBegunReceiver.Guards(FAR, true, false, false, false);
            SignOutBegunReceiver.onSignal(26, true, o.now);
        };
        v = SignOutBegunReceiver.runHandSwitch(0, o);
        check("D_RECHECK_FRESH_GUARDS", "NO_TEARDOWN_SIGNING_OUT".equals(v) && o.statusReads == 0 && o.coldLocks == 0,
                "fresh guards: " + v);
    }
}
