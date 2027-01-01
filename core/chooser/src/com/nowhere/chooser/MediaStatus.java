package com.nowhere.chooser;

import java.util.List;

/** NWP-20261117-15: the GET-MEDIA-STATUS reply, one line per kind. mediad's writeProg (core/agent/media_server.go)
 *  writes up to five lines -- "LOADING <done> <total> <nfiles> <name>" while a fetch runs, "DAMAGED <nfiles> <name>"
 *  once a chunk is proven corrupt, "INCOMPLETE <napps> <app>" after a short #media restore, (NWP-20261201-14)
 *  "RESTORING <done B> <total B> <files left>" while the after-gate #media restore has files left, numbers only, and
 *  (NWP-20261207-11) "RESTORE-WAITING", the token alone, after it while that restore is parked on the network, and
 *  (NWP-20261218-03) "RESTORE-HELD <apps>" while every file it has left is a parked app's held file, a count only --
 *  and the daemon relays them whole, or "IDLE". route() returns {loading, damaged, incomplete, restoring, waiting,
 *  held}: the first line of each kind, trimmed and whole (a name may hold spaces), null when absent; the waiting slot
 *  takes only a line that equals RESTORE-WAITING. Other lines are ignored and the order does not matter. restoring()
 *  validates a RESTORING line and restoringPermille() scales its bytes to the notification's 0-1000 bar
 *  (NWP-20261202-28); restoreWaiting() says whether the notification shows WAITING_BODY. java.* only, so
 *  test-media-status-java.sh compiles it with its cases. */
final class MediaStatus {
    private MediaStatus() {}

    /** The media notification's title while the after-gate restore runs (docs/media-after-gate.md §10 O3). */
    static final String RESTORING_TITLE = "Restoring photos and files";

    /** The media notification's body while the after-gate restore is parked on the network (§10 O3, NWP-20261207-11). */
    static final String WAITING_BODY = "Waiting for a network";

    /** NWP-20261218-03: the media notification's title when the user's own photos and files are restored and only a
     *  parked app's files are left (they arrive at that app's install). */
    static final String RESTORED_TITLE = "Photos and files restored";

    /** NWP-20270101-12: the request code of the finished form's tap (ChooserActivity.postMediaNotice), which opens
     *  Profile on Your apps. It equals the notice's id (ChooserActivity.NOTIF_MEDIA_ID), so the notice has one
     *  PendingIntent. */
    static final int HELD_TAP_REQUEST = 0x0D1C;

    static String[] route(List<String> lines) {
        String[] out = new String[6];
        if (lines == null) return out;
        for (String raw : lines) {
            if (raw == null) continue;
            String line = raw.trim();
            int slot = line.startsWith("LOADING") ? 0
                    : line.startsWith("DAMAGED") ? 1
                    : line.startsWith("INCOMPLETE") ? 2
                    : line.startsWith("RESTORING") ? 3
                    : line.equals("RESTORE-WAITING") ? 4
                    : line.startsWith("RESTORE-HELD") ? 5 : -1;
            if (slot >= 0 && out[slot] == null) out[slot] = line;
        }
        return out;
    }

    /** "RESTORING <done> <total> <left>" -> {done, total, left}: three non-negative integers, left > 0 and
     *  done <= total. Anything else (null, a missing or extra field, a sign, a non-number, left 0) -> null. */
    static long[] restoring(String line) {
        if (line == null) return null;
        String[] f = line.trim().split("\\s+");
        if (f.length != 4 || !f[0].equals("RESTORING")) return null;
        long[] v = new long[3];
        for (int i = 0; i < 3; i++) {
            if (!f[i + 1].matches("[0-9]+")) return null;
            try {
                v[i] = Long.parseLong(f[i + 1]);
            } catch (NumberFormatException e) {
                return null; // overflow
            }
        }
        if (v[2] <= 0) return null; // left 0: the set is empty, nothing to show
        if (v[0] > v[1]) return null; // done > total: a broken line
        return v;
    }

    /** NWP-20261207-11: whether the after-gate restore is parked on the network -- a valid RESTORING line in slot 3
     *  and the RESTORE-WAITING line in slot 4. A lone RESTORE-WAITING line is not a restore. */
    static boolean restoreWaiting(String[] routed) {
        return routed != null && routed.length > 4 && restoring(routed[3]) != null && routed[4] != null;
    }

    /** NWP-20261218-03: the number of parked apps whose held files are all the after-gate restore has left -- a valid
     *  RESTORING line in slot 3 and "RESTORE-HELD <apps>" in slot 5, apps 1 to 9 digits and above 0. Anything else
     *  (no RESTORING line, a missing or extra field, a sign, a non-number, 0) -> 0, the restore still runs. */
    static int restoreHeld(String[] routed) {
        if (routed == null || routed.length <= 5 || routed[5] == null || restoring(routed[3]) == null) return 0;
        String[] f = routed[5].trim().split("\\s+");
        if (f.length != 2 || !f[0].equals("RESTORE-HELD") || !f[1].matches("[0-9]{1,9}")) return 0;
        return Integer.parseInt(f[1]);
    }

    /** NWP-20261218-03: whether the RESTORING notice takes its finished form -- only held app files are left and the
     *  restore is not parked on the network (RESTORE-WAITING outranks RESTORE-HELD). The finished form has
     *  RESTORED_TITLE, heldBody, no bar, and is not ongoing, so the user can dismiss it. It never says "waiting": a
     *  parked app can stay parked all session. */
    static boolean restoreFinished(boolean waiting, int heldApps) {
        return !waiting && heldApps > 0;
    }

    /** NWP-20261218-03: the RESTORING notice's title. */
    static String restoreTitle(boolean waiting, int heldApps) {
        return restoreFinished(waiting, heldApps) ? RESTORED_TITLE : RESTORING_TITLE;
    }

    /** NWP-20261218-03: the RESTORING notice's body: WAITING_BODY while parked, heldBody in the finished form, else
     *  bytes (the "<done> / <total>" text the caller formats). */
    static String restoreBody(boolean waiting, int heldApps, String bytes) {
        return restoreBody(waiting, heldApps, bytes, null);
    }

    /** NWP-20270108-24: restoreBody whose finished form names heldName, a cleanLabel result; null keeps the count. */
    static String restoreBody(boolean waiting, int heldApps, String bytes, String heldName) {
        if (waiting) return WAITING_BODY;
        if (restoreFinished(waiting, heldApps)) return heldBody(heldName, heldApps);
        return bytes;
    }

    /** NWP-20261218-03: whether the RESTORING notice draws its byte bar: every form but the finished one. */
    static boolean restoreBar(boolean waiting, int heldApps) {
        return !restoreFinished(waiting, heldApps);
    }

    /** NWP-20261218-03: the finished form's body, for n parked apps (n above 0). */
    static String heldBody(int n) {
        return n == 1 ? "Files for 1 app arrive when it is installed"
                : "Files for " + n + " apps arrive when they are installed";
    }

    /** NWP-20270108-24: the finished form's body that names one parked app and counts the others (n above 0, the named
     *  app included). A null or blank name gives heldBody(n). */
    static String heldBody(String name, int n) {
        if (name == null || name.trim().isEmpty()) return heldBody(n);
        if (n == 1) return "Files for " + name + " arrive when it is installed";
        return "Files for " + name + " and " + (n - 1) + (n == 2 ? " more app" : " more apps")
                + " arrive when they are installed";
    }

    /** NWP-20270108-24: the package names of a GET-MEDIA-HELD-APPS reply (one per line, sorted by mediad), trimmed and
     *  in reply order. Empty when the reply gives no names for n apps: null, no line, IDLE, a line that holds a space,
     *  or a number of names other than n. The names and the count come from two reads, so they can disagree; the
     *  notice then says the count alone. */
    static List<String> heldPkgs(List<String> lines, int n) {
        List<String> out = new java.util.ArrayList<>();
        if (lines == null) return out;
        for (String raw : lines) {
            String line = raw == null ? "" : raw.trim();
            if (line.isEmpty()) continue;
            if (line.equals("IDLE") || line.indexOf(' ') >= 0) return new java.util.ArrayList<>();
            out.add(line);
        }
        return out.size() == n ? out : new java.util.ArrayList<>();
    }

    /** NWP-20270108-24: the most characters of an app's label that the notice shows. */
    static final int LABEL_MAX = 30;

    /** NWP-20270108-24: an app's label for one line of the notice. The app chose the text, so each run of control
     *  characters and white space becomes one space, the ends are trimmed, and a label longer than LABEL_MAX code
     *  points is cut there with an ellipsis. Null when nothing is left. */
    static String cleanLabel(CharSequence label) {
        return cleanLabel(label, null);
    }

    /** NWP-20270108-24: cleanLabel of pkg's label; null too when the label is only the package name. The two are
     *  compared after the cleaning, so no-break spaces around the name do not hide it, and before the cut, so a long
     *  package name is still known. */
    static String cleanLabel(CharSequence label, String pkg) {
        if (label == null) return null;
        String s = label.toString().replaceAll("[\\p{Cc}\\p{Z}\\s]+", " ").trim();
        if (s.isEmpty() || s.equals(pkg)) return null;
        if (s.codePointCount(0, s.length()) <= LABEL_MAX) return s;
        return s.substring(0, s.offsetByCodePoints(0, LABEL_MAX)).trim() + "\u2026";
    }

    /** The determinate bar of a parsed RESTORING line: done/total scaled to 0-1000. A total of 0 is a known size (the
     *  files left are empty), so it is 0, never the indeterminate bar. Computed in double so done * 1000 cannot
     *  overflow a long. */
    static int restoringPermille(long done, long total) {
        if (total <= 0 || done <= 0) return 0;
        if (done >= total) return 1000;
        return (int) ((double) done * 1000 / total);
    }

    /** NWP-20261114-34: the GET-MEDIA-LANDED reply as a counter, or null when it is not one (an empty or failed read,
     *  a non-number, a negative). mediad's media.landed counts the background runs that made files local since its
     *  start; the daemon answers "0" when there is none. */
    static String landed(String reply) {
        if (reply == null) return null;
        String v = reply.trim();
        if (v.isEmpty() || v.length() > 9) return null;
        for (int i = 0; i < v.length(); i++) {
            char c = v.charAt(i);
            if (c < '0' || c > '9') return null;
        }
        return String.valueOf(Integer.parseInt(v)); // "007" and "7" are one count
    }

    /** NWP-20261114-34: whether the gate starts the session's media rescan, given the count it last saw for the session
     *  (seen, "0" at the session's first tick, since each mediad start counts from 0) and this tick's reply. A changed,
     *  non-zero count is new landed files; "0" after a non-zero count is a mediad restart, which landed nothing yet; a
     *  read that is not a count changes nothing. A changed count, not a larger one: a restarted mediad counts from 1. */
    static boolean rescanAfterLanding(String seen, String reply) {
        String now = landed(reply);
        return now != null && !now.equals("0") && !now.equals(seen);
    }

    /** NWP-20261208-09: the cap on how long the gate holds a landed-media rescan behind the Auto sweep. */
    static final long RESCAN_SWEEP_CAP_MS = 60L * 60 * 1000;

    /** NWP-20261208-09: whether the gate holds the session's landed-media rescan for one more tick, given the daemon's
     *  GET-SWEEP reply and how long the rescan has waited. The scan MediaProvider runs opens every file it indexes,
     *  and through mediad's overlay each open of a deferred file fetches from the store: on frankel 0.5.58 it made
     *  1,510 stub reads of 250 ms or more in 937 s beside a 50-app Auto sweep. True only for "LIVE <seconds>" (1-9
     *  digits) and 0 <= heldMs < capMs; NONE, an empty read (a timeout), a malformed reply, a negative held time and
     *  the cap all run the scan, as before. The lease expires by itself 10 minutes after the sweep's last app
     *  (autoSweepLease); the cap is the backstop, so a stuck lease cannot keep the Gallery partial for a whole session
     *  (a 49-app sweep ran 3,079 s, NW-e39d98931a8f). */
    static boolean holdRescanForSweep(String sweepReply, long heldMs, long capMs) {
        if (sweepReply == null || heldMs < 0 || heldMs >= capMs) return false;
        String v = sweepReply.trim();
        if (!v.startsWith("LIVE ")) return false;
        String n = v.substring(5);
        if (n.isEmpty() || n.length() > 9) return false;
        for (int i = 0; i < n.length(); i++) {
            char c = n.charAt(i);
            if (c < '0' || c > '9') return false;
        }
        return true;
    }
}
