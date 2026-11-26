package com.nowhere.chooser;

/** NWP-20261201-13 (backlog "An Auto sweep cannot be paused or stopped", Chester 2026-11-08: "just for the session"):
 *  the landing card's Pause and Stop. The card raises it on the main thread; UnarchiveService.sweepAuto reads it before
 *  the next chunk or MATERIALIZE-APP, so the app in flight always finishes. PAUSED holds the rest until a resume.
 *  STOPPED holds them for the rest of this process: they stay placeholders with their Auto mode and install on a tap.
 *
 *  A process static, as SignOutGate: the card and the service run in the chooser's one process in the roamed user. It
 *  is never written anywhere and never sealed, so the next sign-in, a new user and a new process, starts at NONE.
 *
 *  NWP-20261217-24 (docs/product-decisions.md 2026-11-09, h62 #5): a cold lock and its resume restart the chooser, so
 *  the login daemon holds a copy in RAM for the session. Each change goes to {@link #sink} as {@link #wire}'s
 *  SET-SWEEP-HOLD line, and a new process takes the daemon's copy once through {@link #seed}. Only while ARMED: an
 *  older daemon has no SET-SWEEP-HOLD arm, and its legacy login path takes an unknown verb, so nothing is sent until a
 *  GET-SWEEP-HOLD reply proves the arm is there. Until then the hold stays in this process, as before. */
final class SweepHold {
    enum State { NONE, PAUSED, STOPPED }

    /** What a sweep pass does with its card when it ends. CONTINUE leaves the card alone for the next pass. */
    enum Close { END, PAUSE, STOP, CONTINUE }

    private static final Object LOCK = new Object();
    private static State state = State.NONE;
    private static long card;
    /** The card of a pause that has ended and that no sweep pass has taken yet. In SweepHold and not on the Resume's
     *  thread: a Resume that lands after the paused broadcast joins the ending pass (SweepJoin) and its thread returns,
     *  so the pass that continues the card runs on the other thread. */
    private static long resumedCard;
    /** A GET-SWEEP-HOLD reply was recognised: the daemon has the arms, and {@link #sink} may send. */
    private static boolean armed;
    /** {@link #seed} has had its one recognised reply in this process. */
    private static boolean seeded;

    /** Takes each changed state's SET-SWEEP-HOLD line. UnarchiveService installs a sender that only queues it: it is
     *  called under LOCK, so the lines reach the daemon in the order of the changes. */
    static volatile java.util.function.Consumer<String> sink = line -> { };

    private SweepHold() {}

    /** The SET-SWEEP-HOLD request for state {@code s} and card {@code card}. */
    static String wire(State s, long card) {
        String w = s == State.PAUSED ? "paused" : s == State.STOPPED ? "stopped" : "none";
        return "SET-SWEEP-HOLD\n" + w + "\n" + card + "\n";
    }

    /** Under LOCK, after a change: send the new state if it changed and the daemon has the arm. */
    private static void publish(State before, long cardBefore) {
        if (!armed || (before == state && cardBefore == card)) return;
        sink.accept(wire(state, card));
    }

    /** Whether a GET-SWEEP-HOLD reply has armed the sender in this process. */
    static boolean armed() {
        synchronized (LOCK) { return armed; }
    }

    /** A new process takes the daemon's hold from GET-SWEEP-HOLD's reply: "HOLD paused <card>" or "HOLD stopped <card>"
     *  sets the state and card, once per process and only while the state is NONE, so a local Pause or Stop wins.
     *  "NONE" or a valid HOLD arms the sender; ERR, BLANK, null or anything malformed changes nothing and arms nothing.
     *  Returns whether a hold was applied. An applied seed sends nothing, as the daemon already has that state; when the
     *  first recognised reply differs from a local Pause or Stop made before it, the local state is sent. */
    static boolean seed(String reply) {
        if (reply == null) return false;
        String[] f = reply.trim().split(" ", -1);
        State s;
        long c;
        if (f.length == 1 && f[0].equals("NONE")) {
            s = State.NONE;
            c = 0;
        } else if (f.length == 3 && f[0].equals("HOLD") && (f[1].equals("paused") || f[1].equals("stopped"))) {
            s = f[1].equals("paused") ? State.PAUSED : State.STOPPED;
            if (f[2].isEmpty()) return false;
            for (int i = 0; i < f[2].length(); i++) {
                char ch = f[2].charAt(i);
                if (ch < '0' || ch > '9') return false;
            }
            try { c = Long.parseLong(f[2]); } catch (NumberFormatException e) { return false; }
        } else {
            return false;
        }
        synchronized (LOCK) {
            boolean first = !armed;
            armed = true;
            if (seeded) return false;
            seeded = true;
            if (s != State.NONE && state == State.NONE) {
                state = s;
                card = s == State.PAUSED ? c : 0;
                return true;
            }
            // A local Pause or Stop made before the arm was proven was never sent: the daemon gets it now.
            if (first) publish(s, s == State.PAUSED ? c : 0);
            return false;
        }
    }

    /** From NONE or PAUSED: the sweep holds after the app in flight. {@code sweep} is the card a resume continues. */
    static void pause(long sweep) {
        synchronized (LOCK) {
            if (state == State.STOPPED) return;
            State before = state;
            long cardBefore = card;
            state = State.PAUSED;
            card = sweep;
            publish(before, cardBefore);
        }
    }

    /** From NONE or PAUSED: the sweep ends after the app in flight. */
    static void stop() {
        synchronized (LOCK) {
            State before = state;
            long cardBefore = card;
            state = State.STOPPED;
            card = 0;
            publish(before, cardBefore);
        }
    }

    static boolean held() {
        synchronized (LOCK) { return state != State.NONE; }
    }

    static State state() {
        synchronized (LOCK) { return state; }
    }

    /** Ends a pause and returns its card id (0 if none), which {@link #takeResumed} gives to the next pass. A stop stays:
     *  only a by-hand start or a new process ends it. */
    static long resume() {
        synchronized (LOCK) {
            if (state != State.PAUSED) return 0;
            long resumed = card;
            state = State.NONE;
            card = 0;
            resumedCard = resumed;
            publish(State.PAUSED, resumed);
            return resumed;
        }
    }

    /** The card the next sweep pass continues, once (0 if none). */
    static long takeResumed() {
        synchronized (LOCK) {
            long resumed = resumedCard;
            resumedCard = 0;
            return resumed;
        }
    }

    /** A by-hand "Install pending apps now" is the user asking for every app now: it ends a pause or a stop. The pass it
     *  starts continues a paused card, which would otherwise offer a Resume with nothing left to resume. */
    static void clear() {
        synchronized (LOCK) {
            if (state == State.PAUSED) resumedCard = card;
            State before = state;
            long cardBefore = card;
            state = State.NONE;
            card = 0;
            publish(before, cardBefore);
        }
    }

    /** How a pass closes {@code sweep}'s card. {@code cut}: Pause or Stop left apps not started; a pass that finished
     *  every app ends its card even if Pause came late. A resume or a by-hand start can end the pause after the pass cut
     *  the sweep and before the pass closes the card. The next pass then continues that card, so it must stay open. */
    static Close close(long sweep, boolean cut) {
        synchronized (LOCK) {
            if (!cut) return Close.END;
            if (state == State.PAUSED) return Close.PAUSE;
            if (state == State.STOPPED) return Close.STOP;
            return sweep != 0 && resumedCard == sweep ? Close.CONTINUE : Close.END;
        }
    }

    /** The state's word, for log lines. */
    static String word() {
        switch (state()) {
            case PAUSED: return "paused";
            case STOPPED: return "stopped";
            default: return "none";
        }
    }
}
