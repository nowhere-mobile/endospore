package com.nowhere.relay.push;

/**
 * The session chooser's RELAY_OUTCOME result, read for phone B (docs/call-relay.md 5.1, 5.4; NWP-20261227-17). The
 * chooser answers with relaySigOutcome's class for role b, "-" while phone A has not decided, or "unknown". Phone B's
 * classes are off, no-join, bad-handshake, won, taken, cancelled, unanswered, ended and bad-frame. Every other word
 * (phone A's "accepted" included, "", null, any text) is {@link Step#WAIT}: only a word this phone knows moves the
 * ring, and an unknown one waits for the answer bound. java.* only, so the ring-race cases compile it unchanged.
 */
public final class OutcomeWord {
    /** What the ring race does with one outcome word. */
    public enum Step { WON, TAKEN, CANCEL, ENDED, WAIT }

    private OutcomeWord() {}

    public static Step step(String word) {
        if (word == null) return Step.WAIT;
        switch (word) {
            case "won": return Step.WON;
            case "taken": return Step.TAKEN;
            case "cancelled":
            case "unanswered":
            case "no-join":
            case "bad-handshake":
            case "bad-frame":
            case "off":
                return Step.CANCEL;
            case "ended": return Step.ENDED;
            default: return Step.WAIT;
        }
    }
}
