package com.nowhere.chooser;

import android.content.Context;
import android.graphics.Typeface;
import android.util.Log;

/**
 * The B3 redesign's two typefaces (docs/product-decisions.md 2026-11-20, "the gate is redesigned as B3"): Space
 * Grotesk for headings (the wordmark and the clock) and Inter for body text. Both are bundled in res/font under the SIL
 * Open Font License 1.1; each licence is in res/raw (ofl_space_grotesk.txt, ofl_inter.txt). A font that does not load
 * falls back to the system sans-serif at the asked weight, so a missing file costs the look, never the gate.
 * Shared by the gate (NWP-20261211-10), Gate settings and Owner settings: one copy.
 */
final class GateFonts {
    private GateFonts() {}

    /** The heading face: Space Grotesk Regular at weight 400 and above, else Space Grotesk Light. */
    static Typeface heading(Context c, int w) {
        return load(c, w >= 400 ? "space_grotesk_regular" : "space_grotesk_light", w);
    }

    /** The body face: Inter Medium at weight 500 and above, else Inter Regular. */
    static Typeface body(Context c, int w) {
        return load(c, w >= 500 ? "inter_medium" : "inter_regular", w);
    }

    private static Typeface load(Context c, String name, int w) {
        try {
            int id = c.getResources().getIdentifier(name, "font", c.getPackageName());
            if (id != 0) {
                Typeface t = c.getResources().getFont(id);
                if (t != null) return t;
            }
        } catch (RuntimeException e) {
            Log.w("NowhereChooser", "gate font " + name, e);
        }
        return Typeface.create(Typeface.SANS_SERIF, w, false);
    }
}
