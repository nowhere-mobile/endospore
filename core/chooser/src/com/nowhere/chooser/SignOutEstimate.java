package com.nowhere.chooser;

/**
 * NWP-20270101-04 (docs/product-decisions.md 2026-12-12, "show an estimated time left for the Auto sweep, sign-out and
 * sign-in, from the profile's own past timings"; the sign-out slice): the sign-out screen's time left. Pure Java, so
 * core/vendor-common/bin/test-seal-progress-java.sh compiles and runs it off the build host.
 *
 * One instance per sign-out screen. ProfileActivity.doLogoffImpl gives it every SEALING frame with a size ({@link
 * #frame}) and shows {@link #line} in the muted span under the saving line. The decision's sign-out estimate is the
 * bytes left to save over the upload rate measured during this sign-out, so nothing is stored and nothing goes to a
 * server: the rate lives in this object, in RAM, and dies with the screen. The screen runs in the signed-in session,
 * so the estimate shows only after the passphrase was accepted.
 *
 * The measured upload rate: only two consecutive save frames of the same segment count, as their bytes (when the
 * count went up) over their time. A prepare frame, another segment or a new round breaks the pair; the totals stay.
 *
 * Only the last leg gets an estimate ({@link #LAST_SEG}, roamd's last logoff leg "apps", the bar's last segment). A save
 * frame carries the bytes of its own scope only: the sizes of the legs that have not started are not known until they
 * start. Before the last leg, a number from the current leg alone would understate the time left, so none is shown.
 *
 * The estimate is a range, never a ticking count. It is made once per round, at the first save frame of the last leg
 * with at least {@link #MIN_RATE_MS} of measured save time, measured bytes and bytes left: mid = bytes left times the
 * measured ms per byte, low = 4/5 of mid, high = 5/4 of mid. Later frames of that leg do not change it. A new round
 * (#128: the segment index went backward) clears it, so the logoff's own round gets its own. The words are the Auto
 * sweep's ({@link SweepEstimate#line}, and {@link SweepEstimate#OVERRUN} once {@link SweepEstimate#overrun} says the
 * time passed the high end).
 */
final class SignOutEstimate {
    /** The bar's last segment: roamd's last logoff leg, "apps" (ProfileActivity.sealScopeIndex). */
    static final int LAST_SEG = 4;
    /** The least measured save time that makes a rate. */
    static final long MIN_RATE_MS = 5000L;

    private long bytes, ms;                 // the measured upload: bytes saved over ms, this sign-out's whole
    private boolean paired;                 // the last frame was a save frame (prevSeg, prevDone, prevAt hold it)
    private int prevSeg;
    private long prevDone, prevAt;
    private int seg = -1;                   // the segment of the last frame
    private boolean made;                   // an estimate of this round (low, high, estAt)
    private long low, high, estAt;

    /** One SEALING frame: save (else prepare), its segment, whether a new round starts with it, its byte pair, now (ms). */
    void frame(boolean save, int seg, boolean newRound, long done, long total, long now) {
        if (newRound) {
            made = false;
            paired = false;
        }
        this.seg = seg;
        if (!save) {
            paired = false;
            return;
        }
        if (paired && prevSeg == seg) {
            long d = done - prevDone;
            long t = now - prevAt;
            if (d > 0) bytes += d;
            if (t > 0) ms += t;
        }
        paired = true;
        prevSeg = seg;
        prevDone = done;
        prevAt = now;
        long left = total - done;
        if (!made && seg == LAST_SEG && ms >= MIN_RATE_MS && bytes > 0 && left > 0) {
            long mid = (long) ((double) left * ms / bytes);
            low = mid * 4 / 5;
            high = mid * 5 / 4;
            if (high <= low) high = low + 1;
            estAt = now;
            made = true;
        }
    }

    /** The words for now: "" with no estimate or before the last leg, else the range or the overrun. */
    String line(long now) {
        if (!made || seg != LAST_SEG) return "";
        if (SweepEstimate.overrun(estAt, high, now)) return SweepEstimate.OVERRUN;
        return SweepEstimate.line(low, high);
    }

    /** The measured bytes and ms, for the cases. */
    long measuredBytes() { return bytes; }
    long measuredMs() { return ms; }
}
