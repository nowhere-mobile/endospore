package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** NWP-20261220-08: which lost apps the session's chooser swaps now (slice 2 of docs/multi-device-convergence.md, §9.3,
 *  the chooser's half). Decision: docs/product-decisions.md, 2026-11-17 ("two phones on one profile, the design
 *  questions (six answers), and N phones, not two"), answer 1: the losing phone "swaps in the saved copy the next time
 *  the app is not on screen".
 *
 *  Pure: no Android type. ConvergeSwapReceiver reads GET-DISCARD-NOW (core/agent/discard_notice.go), turns the reply
 *  into units(), drops the apps it already swapped or tried MAX_ATTEMPTS times (pending()), and asks swapNow() for each
 *  one before it sends CONVERGE-SWAP (core/agent/converge_swap.go). The agent refuses the swap with the flag off, so
 *  this class decides only WHEN, never WHETHER convergence is on.
 *
 *  The on-screen rule, over the usage events since the session's start: an app is on screen while any of its
 *  activities has ACTIVITY_RESUMED as its last activity event; an app with no activity event is off screen, but only
 *  when the same query returned at least one event of any package. An empty query is an unreadable one (a denied
 *  usage appop gives one) and reads as on screen; a null list (no UsageStatsManager, a query that threw) reads the
 *  same. With the screen off every pending app is off screen. */
final class ConvergeSwap {
    private ConvergeSwap() {}

    /** The tries one app gets per session; an ERR reply, a timeout or a lost socket uses one. */
    static final int MAX_ATTEMPTS = 3;

    // android.app.usage.UsageEvents.Event's activity types (the platform's values).
    static final int ACTIVITY_RESUMED = 1, ACTIVITY_PAUSED = 2, ACTIVITY_STOPPED = 23;

    /** One usage event: its package, its activity class (may be null) and its type. */
    static final class Ev {
        final String pkg, cls;
        final int type;

        Ev(String pkg, String cls, int type) {
            this.pkg = pkg;
            this.cls = cls;
            this.type = type;
        }
    }

    /** The agent's validPkgName (core/agent/pkgname.go): dot-separated segments of [A-Za-z0-9_], each starting with
     *  a letter, at least two segments, at most 255 bytes. A special unit ("#keys", "media") is not a package. */
    static boolean validPkg(String s) {
        if (s == null || s.isEmpty() || s.length() > 255) return false;
        int segs = 0;
        boolean start = true;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c == '.') {
                if (start) return false;
                start = true;
            } else if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) {
                if (start) segs++;
                start = false;
            } else if ((c >= '0' && c <= '9') || c == '_') {
                if (start) return false;
            } else {
                return false;
            }
        }
        return !start && segs >= 2;
    }

    /** The lost apps in a GET-DISCARD-NOW reply ("<unit>\t<won>\t<lost>\t<minute>" lines, then END), each once, in
     *  reply order. NONE gives an empty list. A reply that is null, ERR, or has no END gives null: no candidates.
     *  The labels are read past and never kept. */
    static List<String> units(List<String> reply) {
        if (reply == null || reply.isEmpty()) return null;
        if (reply.size() == 1 && "NONE".equals(reply.get(0).trim())) return new ArrayList<>();
        if (!"END".equals(reply.get(reply.size() - 1).trim())) return null;
        LinkedHashSet<String> out = new LinkedHashSet<>();
        for (int i = 0; i < reply.size() - 1; i++) {
            String[] f = reply.get(i).split("\t", -1);
            if (f.length != 4 || !validPkg(f[0])) continue;
            out.add(f[0]);
        }
        return new ArrayList<>(out);
    }

    /** A behind app's words. KEYS: it may hold Keystore keys, so it would get the other phone's data under this phone's keys.
     *  IDLE: nothing that a person did is in the stored copy and not here, only what the app wrote by itself there. */
    static final int KEYS = 1, IDLE = 2;

    /** The apps of a GET-BEHIND reply (core/agent/discard_notice.go), in reply order: package -> its words. The stored copy
     *  of each is another phone's and is to be put in place here. A line is "<pkg>" and then its words, "keys" and "idle",
     *  each after a tab; an unknown word reads as keys, the careful answer. NONE gives an empty map. A reply that is null,
     *  ERR, has no END or holds a line that names no package gives null: the reader then knows nothing, so it swaps
     *  nothing and lifts no hold. */
    static LinkedHashMap<String, Integer> behind(List<String> reply) {
        if (reply == null || reply.isEmpty()) return null;
        if (reply.size() == 1 && "NONE".equals(reply.get(0).trim())) return new LinkedHashMap<>();
        if (!"END".equals(reply.get(reply.size() - 1).trim())) return null;
        LinkedHashMap<String, Integer> out = new LinkedHashMap<>();
        for (int i = 0; i < reply.size() - 1; i++) {
            String[] f = reply.get(i).split("\t", -1);
            if (!validPkg(f[0])) return null;
            int words = 0;
            for (int j = 1; j < f.length; j++) words |= "idle".equals(f[j]) ? IDLE : KEYS;
            out.put(f[0], words);
        }
        return out;
    }

    /** units less the apps already swapped this session and the apps that used all MAX_ATTEMPTS tries. */
    static List<String> pending(Collection<String> units, Set<String> swapped, Map<String, Integer> attempts) {
        List<String> out = new ArrayList<>();
        for (String u : units) {
            if (swapped.contains(u)) continue;
            Integer n = attempts.get(u);
            if (n != null && n >= MAX_ATTEMPTS) continue;
            out.add(u);
        }
        return out;
    }

    /** Whether pkg is swapped now: the screen is off, or the events show it off screen (the rule in the class doc). */
    static boolean swapNow(String pkg, boolean screenOff, List<Ev> events) {
        if (screenOff) return true;
        if (events == null) return false; // no usage manager or an unreadable query: on screen
        if (events.isEmpty()) return false; // an empty query is an unreadable one: on screen
        Map<String, Integer> last = new HashMap<>();
        for (Ev e : events) {
            if (!pkg.equals(e.pkg)) continue;
            if (e.type == ACTIVITY_RESUMED || e.type == ACTIVITY_PAUSED || e.type == ACTIVITY_STOPPED)
                last.put(e.cls == null ? "" : e.cls, e.type);
        }
        return !last.containsValue(ACTIVITY_RESUMED);
    }

    /** Only an exact OK line is a done swap. */
    static boolean ok(String reply) {
        return reply != null && "OK".equals(reply.trim());
    }

    /** The session's swap record: the apps swapped and the tries used, for one user serial. */
    static final class State {
        final long serial;
        final LinkedHashSet<String> swapped = new LinkedHashSet<>();
        final LinkedHashMap<String, Integer> attempts = new LinkedHashMap<>();

        State(long serial) {
            this.serial = serial;
        }
    }

    static final String HEADER = "converge-swap v1 ";

    /** The record as text: the header with the serial, then "s\t<pkg>" and "a\t<pkg>\t<n>" lines. */
    static String encode(State st) {
        StringBuilder b = new StringBuilder(HEADER).append(st.serial).append('\n');
        for (String p : st.swapped) b.append("s\t").append(p).append('\n');
        for (Map.Entry<String, Integer> e : st.attempts.entrySet())
            b.append("a\t").append(e.getKey()).append('\t').append(e.getValue()).append('\n');
        return b.toString();
    }

    /** The record for serial: an empty one when text is null (no file) or holds another serial (a new session on a
     *  reused user id). null when text is malformed: the caller swaps nothing on a record it cannot read. */
    static State decode(String text, long serial) {
        State st = new State(serial);
        if (text == null) return st;
        String[] lines = text.split("\n", -1);
        if (!lines[0].startsWith(HEADER)) return null;
        long s;
        try {
            s = Long.parseLong(lines[0].substring(HEADER.length()));
        } catch (NumberFormatException e) {
            return null;
        }
        if (s != serial) return st;
        for (int i = 1; i < lines.length; i++) {
            String l = lines[i];
            if (l.isEmpty()) continue;
            String[] f = l.split("\t", -1);
            if (f.length == 2 && "s".equals(f[0]) && validPkg(f[1])) {
                st.swapped.add(f[1]);
            } else if (f.length == 3 && "a".equals(f[0]) && validPkg(f[1])) {
                try {
                    int n = Integer.parseInt(f[2]);
                    if (n < 0) return null;
                    st.attempts.put(f[1], n);
                } catch (NumberFormatException e) {
                    return null;
                }
            } else {
                return null;
            }
        }
        return st;
    }
}
