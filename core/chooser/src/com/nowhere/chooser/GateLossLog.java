package com.nowhere.chooser;

/**
 * NWP-20261211-19: why and when the gate posted each "may not have been saved" loss notice, for the backlog row "An
 * issue report counts the gate's "may not have been saved" notices but not why or when each was posted, so the cause is
 * lost once logcat rotates". Chester, frankel 0.5.58, 2026-11-20: the report said gate_loss_notices=1 and nothing more;
 * the cause was only in logcat, which a user-build report cannot read, and logcat had rotated by the time he looked.
 *
 * Every SmsDeliverReceiver.postLossNotice call names a reason class (the constants below). The notice keeps it as its
 * own nowhere_reason extra, and this class keeps the last RING_MAX posts of this chooser process in a ring, newest
 * first. A gate issue report carries both: gate_loss_recent (the ring, dismissed notices included; empty again after a
 * chooser restart) and gate_loss_active (the active TEL_LOSS_TAG notices, from their own extras, so they survive a
 * restart). Each entry is "<reason> <kind> <yyyy-MM-ddTHH:mm:ssZ>", UTC.
 *
 * Gate scope (GateNoticeEvidence says why): the gate report is reached only behind the owner verify, and the owner
 * sets the SIM bindings, so a reason class -- partial included -- tells the viewer nothing the owner does not hold.
 * Nothing here carries a line, a number, a SIM, an arrival id or a profile, and nothing here writes a log line. A
 * notice is read by its nowhere_reason and nowhere_kind extras and its post time only, never its title or text.
 *
 * Every value is a String (the daemon decodes the report's status as map[string]string). Each key has its own try, and
 * a failed read writes "unreadable": a key is never omitted, so a missing key means an older chooser.
 *
 * Everything but put() is java.lang/java.util/java.text only, so core/chooser/tests/gate-loss-log lifts and runs it.
 */
final class GateLossLog {
    private GateLossLog() {}

    static final String ERR = "err";                   // settle: the final reply was ERR
    static final String NO_ANSWER = "no_answer";       // settle: no reply by the seal deadline
    static final String UNRESOLVED = "unresolved";     // settle: the SIM was not identified, or its link is unknown
    static final String FULL = "full";                 // settle: the store is full
    static final String PARTIAL = "partial";           // settle: OK PARTIAL, kept for some owners (Q029)
    static final String MMS_DOWNLOAD = "mms_download"; // postDownloadLoss: a gate MMS download failed
    static final String MMS_NO_SIM = "mms_no_sim";     // WapPushDeliverReceiver: an MMS with no identifiable SIM
    static final String HANDOFF = "handoff";           // the 4-argument postLossNotice: a failed call hand-off

    static final int RING_MAX = 8;

    private static final java.util.ArrayDeque<Object[]> RING = new java.util.ArrayDeque<>(); // {reason, kind, Long}

    /** The reason class settle's failure branch passes for a final reply of this kind; null means no reply. */
    static String forReply(String replyKind) {
        if (replyKind == null) return NO_ANSWER;
        switch (replyKind) {
            case "ERR": return ERR;
            case "UNRESOLVED": return UNRESOLVED;
            case "FULL": return FULL;
            default: return "other";
        }
    }

    /** A reason this class names, else "other": no caller's free text reaches a report. */
    static String reasonOf(String reason) {
        if (reason == null) return "other";
        switch (reason) {
            case ERR: case NO_ANSWER: case UNRESOLVED: case FULL: case PARTIAL:
            case MMS_DOWNLOAD: case MMS_NO_SIM: case HANDOFF:
                return reason;
            default: return "other";
        }
    }

    /** The arrival kind a caller passes ("call", "sms", "mms"), else "other". */
    static String kindOf(String kind) {
        if ("call".equals(kind) || "sms".equals(kind) || "mms".equals(kind)) return kind;
        return "other";
    }

    /** One post: kept newest first, at most RING_MAX. */
    static void note(String reason, String kind, long millis) {
        synchronized (RING) {
            RING.addFirst(new Object[]{reasonOf(reason), kindOf(kind), millis});
            while (RING.size() > RING_MAX) RING.removeLast();
        }
    }

    /** millis as yyyy-MM-ddTHH:mm:ssZ, in UTC. A formatter per call: SimpleDateFormat is not thread-safe. */
    static String utc(long millis) {
        java.text.SimpleDateFormat f = new java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", java.util.Locale.ROOT);
        f.setTimeZone(java.util.TimeZone.getTimeZone("UTC"));
        return f.format(new java.util.Date(millis));
    }

    /** The ring, newest first: "<reason> <kind> <utc>" joined by ", ", or "none". */
    static String format() {
        final Object[][] snap;
        synchronized (RING) { snap = RING.toArray(new Object[0][]); }
        StringBuilder b = new StringBuilder();
        for (Object[] e : snap) {
            if (b.length() > 0) b.append(", ");
            b.append(e[0]).append(' ').append(e[1]).append(' ').append(utc((Long) e[2]));
        }
        return b.length() == 0 ? "none" : b.toString();
    }

    /** The active notices, newest first, at most RING_MAX: "<reason or unknown> <kind> <utc>", or "none". A notice
     *  posted before NWP-20261211-19 has no reason: "unknown". Its kind is the notice's own nowhere_kind. */
    static String formatActive(String[] reasons, String[] kinds, long[] whens) {
        final int n = whens.length;
        Integer[] order = new Integer[n];
        for (int i = 0; i < n; i++) order[i] = i;
        java.util.Arrays.sort(order, (x, y) -> Long.compare(whens[y], whens[x]));
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < n && i < RING_MAX; i++) {
            final int k = order[i];
            final String kind = "call".equals(kinds[k]) || "message".equals(kinds[k]) ? kinds[k] : "other";
            if (b.length() > 0) b.append(", ");
            b.append(reasons[k] == null ? "unknown" : reasonOf(reasons[k])).append(' ').append(kind).append(' ')
                    .append(utc(whens[k]));
        }
        return b.length() == 0 ? "none" : b.toString();
    }

    private static void putQuiet(org.json.JSONObject st, String k, String v) {
        try { st.put(k, v); } catch (Throwable ignore) {}
    }

    static void put(android.content.Context ctx, org.json.JSONObject st) {
        try {
            st.put("gate_loss_recent", format());
        } catch (Throwable t) { putQuiet(st, "gate_loss_recent", "unreadable"); }
        try {
            // One read of the chooser's own active notices in user 0; only the loss tag's, by their two extras and when.
            android.app.NotificationManager nm = ctx.getSystemService(android.app.NotificationManager.class);
            android.service.notification.StatusBarNotification[] act = nm.getActiveNotifications();
            java.util.List<android.app.Notification> loss = new java.util.ArrayList<>();
            for (android.service.notification.StatusBarNotification s : act) {
                if (SmsDeliverReceiver.TEL_LOSS_TAG.equals(s.getTag())) loss.add(s.getNotification());
            }
            String[] reasons = new String[loss.size()], kinds = new String[loss.size()];
            long[] whens = new long[loss.size()];
            for (int i = 0; i < loss.size(); i++) {
                reasons[i] = loss.get(i).extras.getString("nowhere_reason");
                kinds[i] = loss.get(i).extras.getString("nowhere_kind");
                whens[i] = loss.get(i).when;
            }
            st.put("gate_loss_active", formatActive(reasons, kinds, whens));
        } catch (Throwable t) { putQuiet(st, "gate_loss_active", "unreadable"); }
    }
}
