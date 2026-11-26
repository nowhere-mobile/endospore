package com.nowhere.chooser;

/**
 * NWP-20261211-15: cases for Gate settings in two cards (docs/product-decisions.md 2026-11-20). GateWifiName.label, the
 * thirteen B3 roles of GatePalette in both looks, and the WCAG AA floor (4.5:1) of the three B3 text roles on the LIGHT
 * page and card. Run by core/vendor-common/bin/test-gate-settings-cards-java.sh. Each failure line names its case.
 */
public final class GateSettingsCardsCases {
    private static int fails = 0;

    private static void eq(String name, Object got, Object want) {
        if (want == null ? got == null : want.equals(got)) return;
        fails++;
        System.out.println("--- FAIL " + name + ": got <" + got + ">, want <" + want + ">");
    }

    private static double lin(int c8) {
        double c = c8 / 255.0;
        return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
    }

    private static double luminance(int c) {
        return 0.2126 * lin((c >> 16) & 0xFF) + 0.7152 * lin((c >> 8) & 0xFF) + 0.0722 * lin(c & 0xFF);
    }

    private static double contrast(int a, int b) {
        double la = luminance(a), lb = luminance(b);
        return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
    }

    private static void floor(String name, int fg, int bg) {
        double c = contrast(fg, bg);
        if (c >= 4.5) return;
        fails++;
        System.out.printf("--- FAIL contrast %s: %.2f:1, want at least 4.5:1%n", name, c);
    }

    private static String hex(int v) {
        return String.format("%08X", v);
    }

    private static void role(String name, int light, int dark, int wantLight, int wantDark) {
        eq("role " + name + " LIGHT", hex(light), hex(wantLight));
        eq("role " + name + " DARK", hex(dark), hex(wantDark));
    }

    public static void main(String[] a) {
        // GateWifiName.label
        eq("label quoted", GateWifiName.label("\"Home net\""), "Home net");
        eq("label null", GateWifiName.label(null), GateWifiName.FALLBACK);
        eq("label empty", GateWifiName.label(""), GateWifiName.FALLBACK);
        eq("label quotes only", GateWifiName.label("\"\""), GateWifiName.FALLBACK);
        eq("label unknown ssid", GateWifiName.label("<unknown ssid>"), GateWifiName.FALLBACK);
        eq("label quoted unknown ssid", GateWifiName.label("\"<unknown ssid>\""), GateWifiName.FALLBACK);
        eq("label inner quotes kept", GateWifiName.label("\"Cafe \"Two\" net\""), "Cafe \"Two\" net");
        eq("label one pair only", GateWifiName.label("\"\"x\"\""), "\"x\"");
        eq("label unquoted", GateWifiName.label("plain"), "plain");
        eq("label FALLBACK", GateWifiName.FALLBACK, "Join a network");

        // The thirteen B3 roles, LIGHT | DARK.
        GatePalette L = GatePalette.LIGHT, D = GatePalette.DARK;
        role("glyph", L.glyph, D.glyph, 0xFF5A6878, 0xFF8595A4);
        role("secondary", L.secondary, D.secondary, 0xFF57606A, 0xFFA7B3BF);
        role("subtle", L.subtle, D.subtle, 0xFF5A6878, 0xFF8FA0AE);
        role("footnote", L.footnote, D.footnote, 0xFF5C6570, 0xFF7E8C99);
        role("dangerText", L.dangerText, D.dangerText, 0xFFB3401B, 0xFFE87A7A);
        role("chipBg", L.chipBg, D.chipBg, 0xFFE6F4EF, 0xFF12201D);
        role("chipLn", L.chipLn, D.chipLn, 0xFFB7DDCF, 0xFF1D3A33);
        role("chipTx", L.chipTx, D.chipTx, 0xFF0B3D2E, 0xFFCDEFE3);
        role("cardLn", L.cardLn, D.cardLn, 0xFFD0D7DE, 0xFF1E2731);
        role("divider", L.divider, D.divider, 0xFFE3E8EE, 0xFF1C252F);
        role("chevron", L.chevron, D.chevron, 0xFF8C959F, 0xFF5C6A78);
        role("buttonLn", L.buttonLn, D.buttonLn, 0xFFCDD6E0, 0xFF2C3946);
        role("dangerLn", L.dangerLn, D.dangerLn, 0xFFE8C4B8, 0xFF3A2226);

        // The B3 text roles meet 4.5:1 on the LIGHT page and the LIGHT card.
        floor("secondary on bg", L.secondary, L.bg);
        floor("secondary on fieldBg", L.secondary, L.fieldBg);
        floor("subtle on bg", L.subtle, L.bg);
        floor("subtle on fieldBg", L.subtle, L.fieldBg);
        floor("glyph on bg", L.glyph, L.bg);
        floor("glyph on fieldBg", L.glyph, L.fieldBg);

        if (fails > 0) {
            System.out.println("FAILED: " + fails + " case(s)");
            System.exit(1);
        }
        System.out.println("cases: ok");
    }
}
