package com.nowhere.chooser;

/** NWP-20261218-04 (docs/product-decisions.md 2026-11-23, option (a); Chester 2026-11-25: "yes, go with option 2 with
 *  the open anyway button"): while an app's hand-back waits for its shared-storage files (Android/data, obb), the install
 *  notice says so, and after {@link #OPEN_AFTER_S} seconds it offers "Open now anyway". The hand-back itself has no time
 *  bound; the 10 s only decides when the action shows.
 *
 *  This class is the notice's wait state, and nothing else: it parses the login daemon's HOLD-WAIT and HOLD-OPEN-NOW
 *  replies, keeps the wait of the install member the notice names, and says what the notice shows. It is pure Java
 *  (java.* only) so a javac suite runs it off the build host (core/chooser/test-hold-open-anyway-java.sh).
 *
 *  GENERATIONS. {@link #start} begins a new install member and a new generation. A poll reply or a tap carries the
 *  package and the generation it was made for; one that does not match the current member is dropped, so a slow reply
 *  can never paint one app's wait over another app's notice.
 *
 *  THE POLL. This class also keeps the service's HOLD-WAIT poll ({@link #watch}, {@link #idleStop}, {@link #unwatch}),
 *  under the same lock as the member. A tick that finds no member stops the poll in the same step as its check, so it can
 *  never cancel the poll that a new member's start found running and relied on.
 *
 *  Without roamd's half of the wait, HOLD-WAIT answers NONE, nothing is kept, and the notice is today's. Thread-safe. */
final class HoldWait {
    /** The action shows once the wait has lasted this long, by the daemon's count. */
    static final long OPEN_AFTER_S = 10;
    /** How often the service asks HOLD-WAIT while an install member runs. */
    static final long POLL_MS = 2000;

    // ## New words (NWP-20261218-04)
    /** The phase while the hand-back waits: "App files are arriving for <app> (n of m)…". */
    static final String PHASE = "App files are arriving for ";
    /** The progress line: "<bytes> remaining". */
    static final String REMAINING = " remaining";
    /** The action. */
    static final String ACTION = "Open now anyway";
    /** The one-line warning that comes with the action. */
    static final String WARNING = "App files are still arriving. Opening now may start the app without them.";

    /** What the notice shows for a kept wait. */
    static final class View {
        final String pkg;
        final long gen, secs, bytes;
        final boolean action;
        View(String pkg, long gen, long secs, long bytes) {
            this.pkg = pkg; this.gen = gen; this.secs = secs; this.bytes = bytes;
            this.action = secs >= OPEN_AFTER_S;
        }
    }

    private String pkg;       // the current install member, or null
    private long gen;         // its generation
    private boolean waiting;  // a WAITING reply for it is kept
    private boolean opened;   // HOLD-OPEN-NOW answered OK for it: later WAITING replies are dropped
    private long secs, bytes; // the kept WAITING numbers
    private java.util.concurrent.Future<?> poll; // the service's HOLD-WAIT poll, or null

    /** A non-negative decimal long: ASCII digits only, no sign, no overflow. -1 otherwise. PURE. */
    static long digits(String s) {
        if (s == null || s.isEmpty() || s.length() > 19) return -1;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c < '0' || c > '9') return -1;
        }
        try { return Long.parseLong(s); } catch (NumberFormatException e) { return -1; }
    }

    /** A HOLD-WAIT reply as {seconds-since, pending-bytes}: exactly "WAITING <n> <n>". Null for NONE and for anything
     *  else (a malformed line, an empty reply from a failed send). PURE. */
    static long[] parse(String reply) {
        if (reply == null) return null;
        String[] f = reply.split(" ", -1);
        if (f.length != 3 || !"WAITING".equals(f[0])) return null;
        long s = digits(f[1]), b = digits(f[2]);
        if (s < 0 || b < 0) return null;
        return new long[] { s, b };
    }

    /** A new install member owns the notice: a new generation, nothing kept. Returns that generation. */
    synchronized long start(String p) {
        pkg = p; gen++; waiting = false; opened = false; secs = 0; bytes = 0;
        return gen;
    }

    /** The current member and its generation, for a poll to ask about: {pkg, gen} or null. */
    synchronized Object[] current() {
        return pkg == null ? null : new Object[] { pkg, gen };
    }

    /** Applies a HOLD-WAIT reply asked for (p, g). WAITING keeps the wait (unless the user opened the app early); NONE
     *  ends a kept wait. A malformed or empty reply changes nothing. A reply for another member or generation is dropped.
     *  Returns whether the notice must be posted again. */
    synchronized boolean onReply(String p, long g, String reply) {
        if (p == null || !p.equals(pkg) || g != gen) return false;
        if ("NONE".equals(reply)) {
            if (!waiting) return false;
            waiting = false;
            return true;
        }
        long[] w = parse(reply);
        if (w == null || opened) return false;
        boolean was = waiting, act = was && secs >= OPEN_AFTER_S;
        boolean changed = !was || w[1] != bytes || act != (w[0] >= OPEN_AFTER_S);
        waiting = true; secs = w[0]; bytes = w[1];
        return changed;
    }

    /** What the notice shows for member {@code named}: the kept wait, or null for today's notice. */
    synchronized View view(String named) {
        if (!waiting || named == null || !named.equals(pkg)) return null;
        return new View(pkg, gen, secs, bytes);
    }

    /** A tap on the action for (p, g) may send HOLD-OPEN-NOW: the wait is still kept for that member and its action shows. */
    synchronized boolean canOpen(String p, long g) {
        return waiting && !opened && p != null && p.equals(pkg) && g == gen && secs >= OPEN_AFTER_S;
    }

    /** Applies the HOLD-OPEN-NOW reply for (p, g). OK ends the wait for this member, so the notice returns to its phase
     *  and a later WAITING (roamd has not acted yet) is dropped. Anything else changes nothing. Returns whether the notice
     *  must be posted again. */
    synchronized boolean opened(String p, long g, String reply) {
        if (!"OK".equals(reply) || p == null || !p.equals(pkg) || g != gen) return false;
        opened = true;
        boolean was = waiting;
        waiting = false;
        return was;
    }

    /** Member {@code p} has finished: its wait, if this member is the one kept, ends with it. */
    synchronized void finish(String p) {
        if (p != null && p.equals(pkg)) clear();
    }

    /** No member: the notice has nothing to name. */
    synchronized void clear() {
        pkg = null; gen++; waiting = false; opened = false; secs = 0; bytes = 0;
    }

    /** Starts the poll through {@code starter} unless one runs. A null from {@code starter} (the poll did not start)
     *  keeps no poll, so the next member's start tries again. */
    synchronized void watch(java.util.function.Supplier<? extends java.util.concurrent.Future<?>> starter) {
        if (poll != null && !poll.isDone()) return;
        poll = starter.get();
    }

    /** One tick's idle check and the stop, as one step under this lock: with no member, or when {@code active} says no
     *  install runs, it cancels the poll and returns true. {@link #start} and {@link #watch} take the same lock, so a
     *  member that starts during the check either is seen here or finds no poll and starts a new one. */
    synchronized boolean idleStop(java.util.function.BooleanSupplier active) {
        String p = pkg;
        boolean busy = active.getAsBoolean();
        if (p != null && busy) return false;
        stopPoll();
        return true;
    }

    /** Stops the poll: the service ends. */
    synchronized void unwatch() { stopPoll(); }

    /** Whether a poll runs. */
    synchronized boolean watching() { return poll != null && !poll.isDone(); }

    private void stopPoll() {
        if (poll != null) poll.cancel(false);
        poll = null;
    }

    /** The phase title while waiting: "App files are arriving for Ring (2 of 3)…". PURE. */
    static String title(CharSequence app, int pos, int total) {
        return PHASE + app + (total > 1 ? " (" + pos + " of " + total + ")" : "") + "…";
    }
}
