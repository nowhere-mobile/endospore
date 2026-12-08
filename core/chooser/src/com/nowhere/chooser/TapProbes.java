package com.nowhere.chooser;

/** NWP-20261225-20: the daemon probes a Create or sign-in tap at the gate makes before any credential is used:
 *  GET-COLDLOCK, then GET-COLDLOCK-PENDING (only when GET-COLDLOCK named no uid), then OTA-STATUS. Backlog row: "The
 *  gate's Create profile shows "Getting ready…" for over three minutes on a wedged login daemon" (section B). Each
 *  probe used to wait out its own cap -- a 90 s read for each cold-lock probe, 8 s for OTA-STATUS, plus an 8 s connect
 *  each -- so with the login daemon stopped the gate said "Getting ready…" for about 188 s (lynx 2026120203), and up to
 *  about 286 s from the code. ProfileProbe is the precedent: short reads, and stop at the first silence.
 *
 *  THE BOUND. Both cold-lock verbs are DaemonReadCap QUICK verbs, so each reads for at most DaemonReadCap.SHORT_MS
 *  (10 s). run() stops at the first probe that does not answer. A stopped daemon is met by the first probe: its
 *  connect fails within the socket helper's CONNECT_CAP_MS (8 s), or its read gives up within SHORT_MS, so the tap
 *  reaches its line within BOUND_MS (20 s). The bound covers a daemon that is silent from the tap; one that stops
 *  between two probes that answered costs at most one more probe's connect and read.
 *
 *  The silent verdict comes before any credential is used, so its words (NO_ANSWER) are the same for every name and
 *  passphrase, create or sign-in: no existence oracle. Pure Java, no android.* import: the create-coldlock suite
 *  (core/vendor-common/bin/test-create-coldlock-java.sh) compiles this file directly. */
final class TapProbes {
    private TapProbes() {}

    /** One daemon round trip with the given read cap: the reply (all its lines, joined by \n, for a multi-line verb),
     *  "" for no answer. */
    interface Sender {
        String ask(String request, int capMs);
    }

    /** What the gate says when a probe does not answer: today's gate words for a daemon that did not answer. */
    static final String NO_ANSWER = "the phone didn't answer — try again in a moment";
    /** OTA-STATUS's read cap: otaStatusAndProg's fixed cap. The verb is not QUICK. */
    static final int OTA_CAP_MS = 8000;
    /** From the tap to the gate's line on a daemon that is silent from the tap: CONNECT_CAP_MS + SHORT_MS is 18 s;
     *  the rest is the worker's dispatch and the message. */
    static final int BOUND_MS = 20000;

    static final class Result {
        /** GET-COLDLOCK's reply, trimmed: "COLDLOCK <uid> <key> <pin> <name>", "NONE", or "" when silent. */
        final String coldLock;
        /** GET-COLDLOCK-PENDING's reply, trimmed; "" when not asked (GET-COLDLOCK named a uid) or silent. */
        final String pendingReply;
        /** OTA-STATUS's first line, trimmed; "" when silent or not reached. */
        final String otaState;
        /** True when a probe did not answer: the probes after it were not sent. */
        final boolean silent;

        Result(String coldLock, String pendingReply, String otaState, boolean silent) {
            this.coldLock = coldLock;
            this.pendingReply = pendingReply;
            this.otaState = otaState;
            this.silent = silent;
        }
    }

    static Result run(Sender s) {
        final String cl = reply(s, "GET-COLDLOCK\n", DaemonReadCap.forRequest("GET-COLDLOCK\n"));
        if (cl.isEmpty()) return new Result("", "", "", true);
        // NWP-20261022-25: a lock no unlock can revoke (a hand-switch's) may still be queued for the worker slot, with
        // no marker yet: GET-COLDLOCK named no uid. Ask for its uid; it feeds only the reap after a commit.
        String pending = "";
        if (coldLockUid(cl) <= 0) {
            pending = reply(s, "GET-COLDLOCK-PENDING\n", DaemonReadCap.forRequest("GET-COLDLOCK-PENDING\n"));
            if (pending.isEmpty()) return new Result(cl, "", "", true);
        }
        final String ota = reply(s, "OTA-STATUS\n", OTA_CAP_MS);
        if (ota.isEmpty()) return new Result(cl, pending, "", true);
        return new Result(cl, pending, ota.split("\n", 2)[0].trim(), false);
    }

    /** #123: the uid a GET-COLDLOCK reply names ("COLDLOCK <uid> ..."), or -1: NONE, a reply with no space after the
     *  uid, or a uid that is not a number. The rule roamLogin used before this class. */
    static int coldLockUid(String reply) {
        if (reply == null) return -1;
        String cl = reply.trim();
        if (!cl.startsWith("COLDLOCK ")) return -1;
        String r = cl.substring(9).trim();
        int sp = r.indexOf(' ');
        if (sp <= 0) return -1;
        try {
            return Integer.parseInt(r.substring(0, sp).trim());
        } catch (NumberFormatException e) {
            return -1;
        }
    }

    private static String reply(Sender s, String request, int capMs) {
        String r;
        try {
            r = s.ask(request, capMs);
        } catch (Throwable t) {
            r = null;
        }
        return r == null ? "" : r.trim();
    }
}
