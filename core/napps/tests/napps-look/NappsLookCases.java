package com.nowhere.napps;

/**
 * NWP-20261117-31: the cases for nApps' two palettes and the rule that picks one, compiled with NappsLook as-is by
 * core/vendor-common/bin/test-napps-look-java.sh. Every failure prints one "--- FAIL <case>: <detail>" line; the exit
 * code is 1 when any case failed. NWP-20261209-06: direction M's values and its new roles (surface, surface2, line,
 * onAccent), the gate's teal as the dark accent, and onAccent's contrast on accent in both looks.
 */
final class NappsLookCases {
    private static int failed;

    private static void check(String name, boolean ok, String detail) {
        if (!ok) {
            System.out.println("--- FAIL " + name + ": " + detail);
            failed++;
        }
    }

    private static String hex(int c) {
        return String.format("#%06X", c & 0xFFFFFF);
    }

    private static void eq(String name, int got, int want) {
        check(name, got == want, "got " + hex(got) + " (alpha " + (got >>> 24) + "), want " + hex(want)
                + " (alpha " + (want >>> 24) + ")");
    }

    // WCAG 2.x relative luminance of an opaque sRGB colour.
    private static double lin(int c8) {
        double c = c8 / 255.0;
        return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
    }

    private static double luminance(int c) {
        return 0.2126 * lin((c >> 16) & 0xFF) + 0.7152 * lin((c >> 8) & 0xFF) + 0.0722 * lin(c & 0xFF);
    }

    static double contrast(int a, int b) {
        double la = luminance(a), lb = luminance(b);
        return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
    }

    private static void aa(String name, int fg, int bg) {
        double r = contrast(fg, bg);
        System.out.println(String.format("  %s: %s on %s is %.2f:1", name, hex(fg), hex(bg), r));
        check(name, r >= 4.5, String.format("%s on %s is %.2f:1, want >= 4.5", hex(fg), hex(bg), r));
    }

    private static void opaque(String name, int c) {
        check(name, (c >>> 24) == 0xFF, hex(c) + " has alpha " + (c >>> 24) + ", want 255");
    }

    public static void main(String[] args) {
        NappsLook d = NappsLook.DARK, l = NappsLook.LIGHT;

        // K1 the Global key the gate mirrors its look to (GatePalette.GLOBAL_KEY), byte for byte.
        check("K1 GLOBAL_KEY", "nowhere.gate_look".equals(NappsLook.GLOBAL_KEY),
                "GLOBAL_KEY is \"" + NappsLook.GLOBAL_KEY + "\", want \"nowhere.gate_look\"");
        // K2 the one value that reads light.
        check("K2 LIGHT_VALUE", "light".equals(NappsLook.LIGHT_VALUE),
                "LIGHT_VALUE is \"" + NappsLook.LIGHT_VALUE + "\", want \"light\"");

        // L1 exactly "light" is light; L2 anything else, null included, is dark: no trim, no case folding.
        check("L1 light(\"light\")", NappsLook.light("light"), "is dark, want light");
        String[] dark = {null, "", "Light", " light", "light ", "dark", "LIGHT"};
        for (String s : dark) {
            check("L2 light(" + (s == null ? "null" : "\"" + s + "\"") + ")", !NappsLook.light(s), "is light, want dark");
        }

        // D1 DARK is direction M's (NWP-20261209-06): bg #0B0F14, the gate's teal #4FD6AC as the accent in place of
        // #4FD1C5, and the four new roles; ink, muted and warn are the old look's.
        eq("D1 DARK bg", d.bg, 0xFF0B0F14);
        eq("D1 DARK ink", d.ink, 0xFFEAF2F2);
        eq("D1 DARK muted", d.muted, 0xFF8FA3A6);
        eq("D1 DARK accent (the gate's teal)", d.accent, 0xFF4FD6AC);
        eq("D1 DARK warn", d.warn, 0xFFB0812E);
        eq("D1 DARK surface", d.surface, 0xFF151C20);
        eq("D1 DARK surface2", d.surface2, 0xFF1B2328);
        eq("D1 DARK line", d.line, 0xFF26313A);
        eq("D1 DARK onAccent", d.onAccent, 0xFF05281F);

        // D2 LIGHT is M's: the accent stays #087658; surface #FFFFFF, surface2 #EEF1F5, line #D0D7DE, onAccent #FFFFFF.
        eq("D2 LIGHT bg", l.bg, 0xFFF6F8FA);
        eq("D2 LIGHT accent", l.accent, 0xFF087658);
        eq("D2 LIGHT surface", l.surface, 0xFFFFFFFF);
        eq("D2 LIGHT surface2", l.surface2, 0xFFEEF1F5);
        eq("D2 LIGHT line", l.line, 0xFFD0D7DE);
        eq("D2 LIGHT onAccent", l.onAccent, 0xFFFFFFFF);

        // D3 of() picks the set light() names.
        check("D3 of(\"light\")", NappsLook.of("light") == l, "is not LIGHT");
        check("D3 of(null)", NappsLook.of(null) == d, "is not DARK");

        // A1 every LIGHT text role meets WCAG AA (4.5:1) on every LIGHT fill it is drawn on: the bg, a card (surface)
        // and the search bar and badge fill (surface2).
        int[] fills = {l.bg, l.surface, l.surface2};
        String[] fillNames = {"bg", "surface", "surface2"};
        for (int k = 0; k < fills.length; k++) {
            aa("A1 LIGHT ink on " + fillNames[k], l.ink, fills[k]);
            aa("A1 LIGHT muted on " + fillNames[k], l.muted, fills[k]);
            aa("A1 LIGHT accent on " + fillNames[k], l.accent, fills[k]);
            aa("A1 LIGHT warn on " + fillNames[k], l.warn, fills[k]);
        }

        // A3 onAccent on accent meets WCAG AA in both looks (Update, the page's button, the switch's chosen half).
        aa("A3 LIGHT onAccent on accent", l.onAccent, l.accent);
        aa("A3 DARK onAccent on accent", d.onAccent, d.accent);

        // A2 every value is opaque, so the ratios are honest.
        for (NappsLook p : new NappsLook[] {l, d}) {
            String n = p == l ? "LIGHT" : "DARK";
            opaque("A2 " + n + " bg", p.bg);
            opaque("A2 " + n + " ink", p.ink);
            opaque("A2 " + n + " muted", p.muted);
            opaque("A2 " + n + " accent", p.accent);
            opaque("A2 " + n + " warn", p.warn);
            opaque("A2 " + n + " surface", p.surface);
            opaque("A2 " + n + " surface2", p.surface2);
            opaque("A2 " + n + " line", p.line);
            opaque("A2 " + n + " onAccent", p.onAccent);
        }

        if (failed > 0) {
            System.out.println("  " + failed + " case(s) failed");
            System.exit(1);
        }
        System.out.println("  cases ok");
    }
}
