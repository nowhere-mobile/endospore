package com.nowhere.chooser;

/**
 * NWP-20261122-22: where the gate scrolls when the keyboard is up (java.lang only, so it runs under javac).
 *
 * Chester, 2026-11-22: tapping the profile field brought the keyboard up over the passphrase field and part of the
 * profile field; the gate scrolled only as far as Android's own focus scroll takes it, the focused field's edge. The
 * gate now scrolls so that the part below the focused field shows too, with a margin: from the profile field, the
 * passphrase row and its arrow; from the passphrase, the row itself or, creating a profile, the confirm field.
 *
 * All values are pixels in the scroll content's coordinates. The rule: never scroll back up (a scroll the user or
 * Android made stays); scroll down just far enough that revealBottom + margin is in view; but never so far that the
 * focused field's top leaves the top of the viewport, so on a screen too short for both the focused field wins.
 */
final class GateKbReveal {
    private GateKbReveal() {}

    /** The scroll position to move to: curY when nothing needs to move. viewport is the visible height. */
    static int scrollFor(int curY, int viewport, int focusTop, int revealBottom, int margin) {
        if (viewport <= 0 || revealBottom < focusTop) return curY;
        int want = revealBottom + margin - viewport;   // the reveal's bottom, plus the margin, at the viewport's bottom
        int cap = focusTop;                            // the focused field's top at the viewport's top, at most
        int to = Math.min(want, cap);
        return Math.max(curY, to);
    }
}
