package com.nowhere.chooser;

/**
 * NWP-20261213-02: what the Profile app's Session tab (ProfileActivity.showConfirm) draws, as pure decisions
 * (docs/product-decisions.md 2026-11-20, "the Profile app is redesigned with four tabs"; frames B-Home, B-Home-light
 * and B-Throwaway). The session card shows the profile's initial, its name, its save status and Back up, Lock and
 * Log off side by side; a throwaway shows "Save to your store" first, then "Log off…".
 *
 * parts() mirrors the conditions the screen had before this slice, part for part: nothing is offered in a state where
 * it was not offered before. Pure java.lang, so core/chooser/test-session-tab-java.sh compiles it as-is.
 *
 * NWP-20261220-12 (backlog section C, "Profile's Session tab gains a "This session" card of shortcuts ...", Task 1):
 * below the identity card, the "This session" card. Its rows are shortcuts to screens that exist today, each shown
 * only where that screen is offered, on the destination's own rule: the save row (moved, unchanged), Storage
 * (ProfileTabs: the Data tab), Google account (GoogleSignOut.offered and at least one account), SIM (SettingsRows.net
 * and a SIM case from the gate), Privacy level (moved, unchanged) and Standby and auto-wipe (SettingsRows.standby).
 * Each value is one its destination shows; a value whose read failed is null, and the row then has no second line.
 */
final class SessionTab {
    private SessionTab() {}

    /** One element of the Session tab, in screen order. */
    enum Part {
        /** The offline session's note (#49). */
        OFFLINE_NOTE,
        /** A throwaway: the accent "Save to your store", its note, then the outlined "Log off…". */
        SAVE_TO_STORE, SAVE_NOTE, LOG_OFF_MORE,
        /** Lock and Log off, side by side. */
        LOCK, LOG_OFF,
        /** An offline throwaway: "Log off" alone, full width. */
        LOG_OFF_ALONE,
        /** The "This session" card's rows, in its order. SAVE_ROW: the save status with Back up, a stored session
         *  whose state is known. STORAGE: opens the Data tab. GOOGLE: opens the Google accounts screen. SIM: opens
         *  "Mobile data, hotspot, location". PRIVACY: the Privacy level row (PresetPicker.cardShown). STANDBY: opens
         *  "Standby and auto-wipe". */
        SAVE_ROW, STORAGE, GOOGLE, SIM, PRIVACY, STANDBY,
        /** The Update card, while an update is offered, below the "This session" card. */
        UPDATE
    }

    /** The "This session" card's header. */
    static final String CARD_TITLE = "This session";
    /** The shortcut rows' titles. */
    static final String STORAGE_TITLE = "Storage", GOOGLE_TITLE = "Google account", SIM_TITLE = "SIM",
            STANDBY_TITLE = "Standby and auto-wipe";
    static final String SIM_NONE = "None assigned to this profile";
    static final String SIM_OWNED = "Assigned to this profile";

    /** The facts the destinations' rules read that the session type does not hold, read by ProfileActivity at draw
     *  time. googleCount: the Google accounts on this phone, -1 when the read failed. simCase: the gate sent a SIM case
     *  (SimCaseReceiver.stored() is not null). mobile, hotspot, loc: the three rows "Mobile data, hotspot, location"
     *  can hold (SettingsRows.net). */
    static final class Offers {
        final boolean hasName, mobile, hotspot, loc, simCase;
        final int googleCount;

        Offers(boolean hasName, boolean mobile, boolean hotspot, boolean loc, boolean simCase, int googleCount) {
            this.hasName = hasName;
            this.mobile = mobile;
            this.hotspot = hotspot;
            this.loc = loc;
            this.simCase = simCase;
            this.googleCount = googleCount;
        }
    }

    static final String SIGNED_IN_PREFIX = "Signed in · ";

    /** The first code point of the trimmed name, as typed (no case change); null for a null or blank name. */
    static String initial(String name) {
        if (name == null) return null;
        String t = name.trim();
        if (t.isEmpty()) return null;
        return t.substring(0, t.offsetByCodePoints(0, 1));
    }

    /** The header draws the person glyph, not an initial: a throwaway, or no initial to draw. */
    static boolean glyph(String sessionType, boolean offline, String name) {
        return ("LOCAL".equals(sessionType) && !offline) || initial(name) == null;
    }

    /** A SaveStatusLine line for the save row: without its leading "Signed in · ", the first letter upper-cased. A line
     *  with no such prefix is returned unchanged; null is "". */
    static String saveText(String line) {
        if (line == null) return "";
        if (!line.startsWith(SIGNED_IN_PREFIX)) return line;
        String t = line.substring(SIGNED_IN_PREFIX.length());
        if (t.isEmpty()) return t;
        int first = t.codePointAt(0);
        return new StringBuilder().appendCodePoint(Character.toUpperCase(first))
                .append(t.substring(Character.charCount(first))).toString();
    }

    /** The Session tab's parts, in order, for the session's type ("STORED", "LOCAL", "CHECKING", "UNKNOWN"), whether
     *  it started offline, whether an update is offered, and the destinations' other facts (o). The identity card's
     *  parts come first, then the "This session" card's, then UPDATE. */
    static Part[] parts(String sessionType, boolean offline, boolean updateAvail, Offers o) {
        final boolean local = "LOCAL".equals(sessionType);
        final boolean unknown = "CHECKING".equals(sessionType) || "UNKNOWN".equals(sessionType);
        Part[] out = new Part[Part.values().length];
        int n = 0;
        if (offline) out[n++] = Part.OFFLINE_NOTE;
        if (local && !offline) {
            out[n++] = Part.SAVE_TO_STORE;
            out[n++] = Part.SAVE_NOTE;
            out[n++] = Part.LOG_OFF_MORE;
        }
        if (!local) {
            out[n++] = Part.LOCK;
            out[n++] = Part.LOG_OFF;
        }
        if (local && offline) out[n++] = Part.LOG_OFF_ALONE;
        // --- the "This session" card ---
        if (!offline && !local && !unknown) out[n++] = Part.SAVE_ROW;
        if (ProfileTabs.allowed(ProfileTabs.Tab.DATA, local, offline)) out[n++] = Part.STORAGE;
        if (GoogleSignOut.offered(sessionType, offline) && o.googleCount >= 1) out[n++] = Part.GOOGLE;
        if (SettingsRows.net(sessionType, offline, o.hasName, o.mobile, o.hotspot, o.loc) && o.simCase) out[n++] = Part.SIM;
        if (PresetPicker.cardShown(local, offline)) out[n++] = Part.PRIVACY;
        if (SettingsRows.standby(sessionType, offline, o.hasName)) out[n++] = Part.STANDBY;
        if (updateAvail) out[n++] = Part.UPDATE;
        Part[] r = new Part[n];
        System.arraycopy(out, 0, r, 0, n);
        return r;
    }

    /** p is a row of the "This session" card. */
    static boolean inCard(Part p) {
        return p == Part.SAVE_ROW || p == Part.STORAGE || p == Part.GOOGLE || p == Part.SIM || p == Part.PRIVACY
                || p == Part.STANDBY;
    }

    /** Storage's second line: "<used> of <plan>", then " · <term>" when the plan's term is known. used and plan are the
     *  Data tab's figures (GET-USAGE's bytes=, GET-ENTITLEMENT's covered=, both as humanBytes); null when either read
     *  failed, so the row has no second line. */
    static String storageLine(String used, String plan, String term) {
        if (used == null || plan == null || used.isEmpty() || plan.isEmpty()) return null;
        return used + " of " + plan + (term == null || term.isEmpty() ? "" : " · " + term);
    }

    /** NWP-20270101-16: the outcome class of one daemon read behind the Storage line, for the chooser log. text is the
     *  reply's text, timedOut and unreachable its failure flags (ProfileActivity.DaemonReply). The flags go first, so
     *  a timeout is "timeout" even when text came back; then "" is "empty", a first token that starts with ERR is
     *  "err", and every other reply is "ok". Only these five words come out: never the reply, a size or a date. */
    static String readClass(String text, boolean timedOut, boolean unreachable) {
        if (timedOut) return "timeout";
        if (unreachable) return "unreachable";
        final String t = text == null ? "" : text.trim();
        if (t.isEmpty()) return "empty";
        if (t.split("\\s+", 2)[0].startsWith("ERR")) return "err";
        return "ok";
    }

    /** NWP-20270101-16: the one chooser log line of a Storage plan read: the class of each of its three reads
     *  (readClass) and how long the read took. A class that is not one of readClass's five is written as "err", so
     *  the line never holds a reply's text. */
    static String storageReadLog(String billingClass, String usageClass, String entClass, long ms) {
        return "session storage read: billing=" + logClass(billingClass) + " usage=" + logClass(usageClass)
                + " ent=" + logClass(entClass) + " ms=" + ms;
    }

    private static String logClass(String c) {
        return "ok".equals(c) || "timeout".equals(c) || "unreachable".equals(c) || "empty".equals(c) ? c : "err";
    }

    /** How long a confirmed plan runs, in the Data tab's words: left = the plan's last period minus this one. */
    static String daysLeft(long left) {
        return left <= 0 ? "expires today" : left == 1 ? "1 day left" : left + " days left";
    }

    /** Storage's term, from the same two answers the Data tab's Storage card reads (ProfileActivity.formatBilling):
     *  billReply is GET-BILLING (this phone's wallet), entitled the gateway's GET-ENTITLEMENT grant in bytes (-1: not
     *  asked or no answer, 0: no grant), nowSec the clock in seconds. The term follows that card's arms, in its order,
     *  and takes only the arms this short line can state truthfully:
     *    no wallet on this phone and no grant (entitled 0)       "free tier"
     *    a purchase not yet started (through <= 0, pending > 0) "starting shortly"
     *    a live wallet term the gateway confirms (entitled > 0)  daysLeft
     *  Every other arm gives null, so the line states no term: a wallet the gateway does not show (a plan moving to a
     *  new passphrase, or one the servers do not hold), a gateway not asked yet or not reached, a plan never leased, a
     *  plan that has expired, and a grant this phone holds no wallet for. None of them is ever "free tier". */
    static String planTerm(String billReply, long entitled, long nowSec) {
        if (billReply == null || !billReply.startsWith("OK")) return entitled == 0 ? "free tier" : null;
        long through = -1, epochsec = 604800, pending = 0;
        for (String tok : billReply.split("\\s+")) {
            int eq = tok.indexOf('=');
            if (eq < 0) continue;
            final String k = tok.substring(0, eq);
            try {
                long v = Long.parseLong(tok.substring(eq + 1));
                if ("through".equals(k)) through = v;
                else if ("epochsec".equals(k)) epochsec = v;
                else if ("pending".equals(k)) pending = v;
            } catch (NumberFormatException ignore) { }
        }
        if (through <= 0) return pending > 0 ? "starting shortly" : null;
        final long nowEp = epochsec > 0 ? nowSec / epochsec : 0;
        if (through < nowEp || entitled <= 0) return null;
        return daysLeft(through - nowEp);
    }

    /** Google account's second line, "<n> signed in"; null for no account or a failed read (the row is not shown). */
    static String googleLine(int n) {
        return n < 1 ? null : n + " signed in";
    }

    /** SIM's second line. ownsAny and notOwned are the gate's SIM case (ForeignSimLine.Case). labels are the labels
     *  RELAY-STATUS lists for the SIMs this profile owns, in reply order (null for a SIM with no label, shown as "SIM");
     *  null or empty when RELAY-STATUS answered OFF, ERR or nothing, and then an owned SIM reads "Assigned to this
     *  profile". No identifier and no number ever reaches this line: the labels are all it is given. */
    static String simLine(boolean ownsAny, String[] labels, int notOwned) {
        StringBuilder b = new StringBuilder();
        if (!ownsAny) {
            b.append(SIM_NONE);
        } else if (labels == null || labels.length == 0) {
            b.append(SIM_OWNED);
        } else {
            for (int i = 0; i < labels.length; i++) {
                if (i > 0) b.append(", ");
                String l = labels[i] == null ? "" : labels[i].trim();
                b.append(l.isEmpty() ? SIM_TITLE : l);
            }
        }
        if (notOwned > 0) b.append(" · the owner keeps ").append(notOwned);
        return b.toString();
    }

    /** Tie to this phone's state from an SE-STATUS reply, in words; null for any other reply (no chip, another phone,
     *  an error, no answer), which adds nothing to the line. */
    static String tieText(String seStatus) {
        String s = seStatus == null ? "" : seStatus.trim();
        if ("OK TIED".equals(s)) return "tied to this phone";
        if ("OK TIED PARTIAL".equals(s)) return "partly tied to this phone";
        if ("OK UNTIED".equals(s)) return "not tied to this phone";
        return null;
    }

    /** Standby and auto-wipe's second line, "<idle> · wipe <wipe>", then " · <tie>" when tie is not null. idle is
     *  StandbySheets.current, wipe WipeChoice.selected; an index out of range (an old idle= no card matches, or a prefs
     *  read that failed, passed as -1) gives null, so the row has no second line. */
    static String standbyLine(int idle, int wipe, String tie) {
        if (idle < 0 || idle >= StandbySheets.LABELS.length || wipe < 0 || wipe >= WipeChoice.LABELS.length) return null;
        String w = WipeChoice.LABELS[wipe];
        w = Character.toLowerCase(w.charAt(0)) + w.substring(1);
        return StandbySheets.LABELS[idle] + " · wipe " + w + (tie == null ? "" : " · " + tie);
    }

    /** p is in parts. */
    static boolean has(Part[] parts, Part p) {
        for (Part x : parts) if (x == p) return true;
        return false;
    }
}
