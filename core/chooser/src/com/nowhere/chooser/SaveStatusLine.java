package com.nowhere.chooser;

/**
 * The Profile screen's one-line save status for a stored session (NWP-20261104-09, Q058, docs/product-decisions.md;
 * soft red is the 2026-10-07 status-line decision). Pure and java.lang only so a javac suite compiles it directly.
 *
 * The inputs are what SEAL-DELTA reports: {@code run} (a save in flight, "" when none), {@code savedAgo} (the
 * formatted age of the last good save, null when there is none) and {@code verdict} (the last attempt's outcome:
 * "" | ok | fail | nocredit | refused | server; anything else is treated as none). First match wins. "server" is
 * not a SEAL-DELTA verdict: {@link #verdictOf} makes it from "fail" with the cause "server", a gateway 5xx
 * (NWP-20261220-06; docs/monitoring.md section 5's words, "the server refused the save").
 */
final class SaveStatusLine {
    private SaveStatusLine() {}

    static String text(String run, String savedAgo, String verdict) {
        final boolean saved = savedAgo != null && !savedAgo.isEmpty();
        if (run != null && !run.isEmpty()) return "Signed in · saving now…";
        if ("nocredit".equals(verdict)) return "Signed in · last save failed: plan out of credit";
        if ("server".equals(verdict)) return "Signed in · last save failed: the server refused the save";
        if ("fail".equals(verdict)) {
            return saved ? "Signed in · saved " + savedAgo + " · last try failed" : "Signed in · last save failed";
        }
        if ("refused".equals(verdict)) return "Signed in · last save held back";
        if (saved) return "Signed in · saved " + savedAgo;
        return "Signed in · not saved yet this session";
    }

    /** True when the line reports a failed save and is painted soft red; a held-back save is not a failure. */
    static boolean isError(String verdict) {
        return "fail".equals(verdict) || "nocredit".equals(verdict) || "server".equals(verdict);
    }

    /**
     * The verdict the line is drawn from, given SEAL-DELTA's {@code verdict} and {@code cause}: a failed save whose
     * cause is "server" (the gateway answered 5xx) becomes "server"; every other pair keeps its verdict, so an agent
     * that sends no cause gives the line it gave before.
     */
    static String verdictOf(String verdict, String cause) {
        return "fail".equals(verdict) && "server".equals(cause) ? "server" : verdict;
    }
}
