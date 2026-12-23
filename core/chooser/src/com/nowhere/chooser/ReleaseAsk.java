package com.nowhere.chooser;

/**
 * NWP-20270103-10: the ASKING half of remote release (backlog §C, "REMOTE RELEASE — ask the handset that holds an app
 * to let go of it"). Apps this device is holding offers an Ask on each app another device holds; the tap writes the
 * package and the time of the ask to {@link #FILE} in the session chooser's files dir. roamd points the agent at that
 * file (NOWHERE_RELREQ_LIST), and the next save publishes the ask (core/agent/app_claim.go, fileReleaseAsks and
 * releaseReqsToPublish). The holder lets go only when the app is idle there and its data is sealed; this side never
 * takes a hold (docs/product-decisions.md, 2026-09-12: "a handset can let go of its own holds, and can ASK another
 * handset to let go of one", slice 2: a request, not a grab, with visible progress and a completion notice).
 *
 * Pure (java.lang and java.util only), so the javac suite core/vendor-common/bin/test-app-claim-java.sh runs it. The
 * Android halves are ProfileActivity's held-elsewhere section (the Ask, its progress and its lapse) and
 * CredentialService's claims cycle (the completion notice).
 *
 * THE LINE RULES ARE THE AGENT'S. {@link #parse} skips exactly what fileReleaseAsks skips, so the screen never shows
 * an ask the save will not publish: a line is {@code pkg<TAB>unix-seconds}; only a CRLF line end is forgiven; a blank
 * line and a line starting '#' are skipped; a name that is empty or holds '/', '\', a space, a tab, CR, VT or FF is
 * skipped; a time that is not 1-12 decimal digits, or that is more than {@link #FUTURE_S} ahead of the clock, is
 * skipped; a package listed twice keeps its EARLIEST time.
 *
 * THE CLOCK. An ask lapses {@link #TTL_S} after it was made: the agent counts a request's life from the ask, so
 * {@link #withAsk} never refreshes a live ask (a refresh would stretch a request the holder may answer hours later,
 * the case the 2026-09-12 decision forbids). A lapsed ask can be made again. A line older than twice the clock is
 * dropped at the next write, so the file does not grow over a long session.
 */
final class ReleaseAsk {
    private ReleaseAsk() {}

    /** The asks, in the session chooser's files dir: roamd's RELREQLIST (nowhere_roamd.sh). */
    static final String FILE = "nowhere-relreq.list";

    /**
     * The life of an ask, in seconds: the agent's {@code claimTTL} (core/agent/app_claim.go), 60 minutes since
     * docs/product-decisions.md 2026-11-10 ("three answers to harvest 63").
     */
    static final long TTL_S = 3600;

    /** How far ahead of the clock an ask's time may be: fileReleaseAsks skips a later one. */
    static final long FUTURE_S = 300;

    /** The completion notice's id. The package is the notification TAG; {@link AppHoldNotice#NOTIF_ID} is the hold notice's. */
    static final int NOTIF_ID = 0x0D3E;

    private static final String HEADER = "# pkg\tunix-seconds of the ask -- written by the chooser (NWP-20270103-10)\n";

    /** The asks of {@code text}, by package, sorted; the future limit is checked against {@code nowS}. */
    static java.util.TreeMap<String, Long> parse(String text, long nowS) {
        return parse(text, nowS, true);
    }

    private static java.util.TreeMap<String, Long> parse(String text, long nowS, boolean future) {
        java.util.TreeMap<String, Long> out = new java.util.TreeMap<>();
        if (text == null) return out;
        for (String ln : text.split("\n", -1)) {
            if (ln.endsWith("\r")) ln = ln.substring(0, ln.length() - 1);
            if (blank(ln) || ln.startsWith("#")) continue;
            int tab = ln.indexOf('\t');
            if (tab < 0) continue;
            String pkg = ln.substring(0, tab);
            String ts = ln.substring(tab + 1);
            if (!validName(pkg)) continue;
            if (ts.isEmpty() || ts.length() > 12) continue;
            boolean digits = true;
            for (int i = 0; i < ts.length() && digits; i++) digits = ts.charAt(i) >= '0' && ts.charAt(i) <= '9';
            if (!digits) continue;
            long at = Long.parseLong(ts);
            if (future && at > nowS + FUTURE_S) continue;
            Long old = out.get(pkg);
            if (old == null || at < old) out.put(pkg, at);
        }
        return out;
    }

    /** Only white space, as Go's strings.TrimSpace sees it (String.strip needs API 33). */
    private static boolean blank(String ln) {
        for (int i = 0; i < ln.length(); i++) if (!Character.isWhitespace(ln.charAt(i))) return false;
        return true;
    }

    /** A package name fileReleaseAsks accepts: not empty, and no '/', '\', space, tab, CR, VT or FF. */
    static boolean validName(String pkg) {
        if (pkg == null || pkg.isEmpty()) return false;
        for (int i = 0; i < pkg.length(); i++) {
            char c = pkg.charAt(i);
            if (c == '/' || c == '\\' || c == ' ' || c == '\t' || c == '\r' || c == 0x0B || c == '\f') return false;
        }
        return true;
    }

    private static String render(java.util.TreeMap<String, Long> asks) {
        StringBuilder sb = new StringBuilder(HEADER);
        for (java.util.Map.Entry<String, Long> e : asks.entrySet()) {
            sb.append(e.getKey()).append('\t').append(e.getValue()).append('\n');
        }
        return sb.toString();
    }

    /**
     * The file's text with an ask of {@code pkg} at {@code nowS}. A LIVE ask of pkg is kept as it is: an ask is never
     * refreshed, because the agent's clock runs from the ask. A lapsed one is replaced. Lines older than twice
     * {@link #TTL_S} are dropped. Sorted by package. An invalid pkg adds nothing.
     */
    static String withAsk(String text, String pkg, long nowS) {
        java.util.TreeMap<String, Long> asks = parse(text, nowS);
        asks.values().removeIf(at -> nowS - at > 2 * TTL_S);
        if (validName(pkg)) {
            Long at = asks.get(pkg);
            if (at == null || nowS - at >= TTL_S) asks.put(pkg, nowS);
        }
        return render(asks);
    }

    /** The file's text without {@code pkg}; every other ask is kept, sorted by package. */
    static String without(String text, String pkg) {
        java.util.TreeMap<String, Long> asks = parse(text, 0L, false);
        asks.remove(pkg);
        return render(asks);
    }

    /** The time of the live ask of {@code pkg}, or -1 when there is none (absent, or {@link #TTL_S} old or older). */
    static long askedAt(String text, String pkg, long nowS) {
        Long at = parse(text, nowS).get(pkg);
        return at != null && nowS - at < TTL_S ? at : -1L;
    }

    /** True when the ask of {@code pkg} lapsed: between {@link #TTL_S} and twice that old, the span the file keeps. */
    static boolean lapsed(String text, String pkg, long nowS) {
        Long at = parse(text, nowS).get(pkg);
        return at != null && nowS - at >= TTL_S && nowS - at <= 2 * TTL_S;
    }

    /** How many asks of {@code text} are live at {@code nowS}. */
    static int liveCount(String text, long nowS) {
        int n = 0;
        for (long at : parse(text, nowS).values()) if (nowS - at < TTL_S) n++;
        return n;
    }

    /**
     * The live asks whose package {@code claimed} no longer lists, sorted: the other device let go of them. A null
     * {@code claimed} is an UNREADABLE claim record and completes nothing: it says nothing about what is held.
     */
    static java.util.List<String> completed(String text, java.util.Set<String> claimed, long nowS) {
        java.util.List<String> out = new java.util.ArrayList<>();
        if (claimed == null) return out;
        for (java.util.Map.Entry<String, Long> e : parse(text, nowS).entrySet()) {
            if (nowS - e.getValue() < TTL_S && !claimed.contains(e.getKey())) out.add(e.getKey());
        }
        return out;
    }

    // ---- the words (docs/product-decisions.md 2026-09-12: name the other device only when its name is not
    // ambiguous; otherwise say "your other device", HeldElsewhereCopy.WHERE) ----

    /** The Ask row: "Ask <where> to let go of <label>". */
    static String row(String where, String label) {
        return "Ask " + where(where) + " to let go of " + label;
    }

    /** The progress of a live ask made {@code minutesAgo} minutes ago; under a minute reads "just now". */
    static String progress(String where, long minutesAgo) {
        String asked = minutesAgo < 1 ? "Asked just now." : "Asked " + minutesAgo + " min ago.";
        return asked + " " + cap(where(where)) + " lets go of it when it is not in use there and its changes are "
                + "saved. Each device passes this on at its next save, so it can take up to an hour.";
    }

    /** The line for an ask that lapsed. */
    static String lapsedLine(String where, String label) {
        return cap(where(where)) + " did not let go of " + label + " within an hour. It may be in use there.";
    }

    /** The minutes since an ask at {@code at}; never negative (an ask up to {@link #FUTURE_S} ahead is live). */
    static long minutesAgo(long at, long nowS) {
        return nowS <= at ? 0 : (nowS - at) / 60;
    }

    /** The completion notice's title. */
    static String noticeTitle(String label) {
        return label + " can open here now";
    }

    /**
     * The completion notice's text. The claim record no longer names the holder once it lets go, so this is the
     * 2026-09-12 rule's unknown-name branch.
     */
    static final String NOTICE_BODY = "It is no longer in use on " + HeldElsewhereCopy.WHERE + ".";

    /** The holder as named on screen: the given words, else {@link HeldElsewhereCopy#WHERE}. */
    private static String where(String holder) {
        return holder == null || holder.isEmpty() ? HeldElsewhereCopy.WHERE : holder;
    }

    private static String cap(String s) {
        return s.isEmpty() ? s : Character.toUpperCase(s.charAt(0)) + s.substring(1);
    }
}
