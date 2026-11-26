package com.nowhere.napps;

/**
 * NWP-20261117-31: nApps' two palettes and the rule that picks one (docs/product-decisions.md, 2026-10-29, "Profile
 * and nApps follow the gate's light/dark look"). The gate's choice reaches a session as the Global setting GLOBAL_KEY
 * (ChooserActivity.mirrorGateLook, NWP-20261117-21). This APK depends on the chooser for data only, so the key and the
 * colours are restated here, not shared; test-napps-look-java.sh pins GLOBAL_KEY equal to GatePalette.GLOBAL_KEY.
 *
 * NWP-20261209-06 (docs/product-decisions.md, 2026-11-17, "nApps gets the mixed look (M) ..."): the values of
 * direction M. The roles surface (a card, the bottom bar), surface2 (the search bar and the badge fill), line (a
 * border, a meter's track) and onAccent (text on an accent fill) are new; the dark bg is M's #0B0F14 and the dark
 * accent is the gate's teal #4FD6AC in place of #4FD1C5. Every LIGHT text role meets WCAG AA (4.5:1) on every LIGHT
 * fill it is drawn on, and onAccent meets it on accent in both looks, pinned by NappsLookCases. Pure java.lang, so the
 * cases compile it as-is. No other nApps class holds a colour literal.
 */
final class NappsLook {
    static final String GLOBAL_KEY = "nowhere.gate_look";
    static final String LIGHT_VALUE = "light";

    final int bg, ink, muted, accent, warn, surface, surface2, line, onAccent;

    private NappsLook(boolean light) {
        // role    = light ?    LIGHT   :    DARK
        bg       = light ? 0xFFF6F8FA : 0xFF0B0F14;
        ink      = light ? 0xFF16202A : 0xFFEAF2F2;
        muted    = light ? 0xFF5A6878 : 0xFF8FA3A6;
        accent   = light ? 0xFF087658 : 0xFF4FD6AC;
        warn     = light ? 0xFF8A5A00 : 0xFFB0812E;
        surface  = light ? 0xFFFFFFFF : 0xFF151C20;
        surface2 = light ? 0xFFEEF1F5 : 0xFF1B2328;
        line     = light ? 0xFFD0D7DE : 0xFF26313A;
        onAccent = light ? 0xFFFFFFFF : 0xFF05281F;
    }

    static final NappsLook DARK = new NappsLook(false);
    static final NappsLook LIGHT = new NappsLook(true);

    /** True only for exactly "light": no trim, no case folding. Anything else, null included, is dark. */
    static boolean light(String stored) {
        return LIGHT_VALUE.equals(stored);
    }

    /** The look the Global setting names: LIGHT for exactly "light", else DARK. */
    static NappsLook of(String stored) {
        return light(stored) ? LIGHT : DARK;
    }
}
