package com.nowhere.chooser;

import java.util.Arrays;
import java.util.List;
import java.util.Locale;

/**
 * NWP-20261211-10: the B3 gate's pure pieces (docs/product-decisions.md 2026-11-20): GateClock's formats, the Trouble
 * sheet's model, the thirteen B3 palette roles and their contrast, and GateFonts' choice and fallback. Compiled by
 * core/vendor-common/bin/test-gate-b3-java.sh with the Android stubs beside this file. Each failing case prints
 * "--- FAIL <name>"; the suite's mutants name the case that convicts them.
 */
public final class GateB3Cases {
    private static int failed;

    private static void check(String name, boolean ok, String detail) {
        if (ok) System.out.println("  ok    " + name);
        else { failed++; System.out.println("--- FAIL " + name + ": " + detail); }
    }

    private static double lin(int c8) {
        double c = c8 / 255.0;
        return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
    }

    private static double luminance(int c) {
        return 0.2126 * lin((c >> 16) & 0xFF) + 0.7152 * lin((c >> 8) & 0xFF) + 0.0722 * lin(c & 0xFF);
    }

    static double contrast(int a, int b) {
        double x = luminance(a), y = luminance(b);
        return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
    }

    /** A face's stub name; "null" for a null face, so a case fails instead of the run dying. */
    private static String nm(android.graphics.Typeface t) { return t == null ? "null" : t.name; }

    private static String hex(int c) { return String.format("0x%08X", c); }

    public static void main(String[] args) {
        // GateClock: the constants and the formats each TextClock carries.
        check("C-CLOCK-CONSTANTS", "h".equals(GateClock.HOUR_12) && "HH".equals(GateClock.HOUR_24)
                && "mm".equals(GateClock.MINUTE), GateClock.HOUR_12 + " " + GateClock.HOUR_24 + " " + GateClock.MINUTE);
        check("C-CLOCK-SKELETON", "EEEEMMMMd".equals(GateClock.DATE_SKELETON), GateClock.DATE_SKELETON);
        android.content.Context ctx = new android.content.Context();
        android.widget.TextClock h = GateClock.hours(ctx);
        check("C-CLOCK-HOURS", "h".equals(String.valueOf(h.f12)) && "HH".equals(String.valueOf(h.f24)), h.f12 + " / " + h.f24);
        android.widget.TextClock m = GateClock.minutes(ctx);
        check("C-CLOCK-MINUTES", "mm".equals(String.valueOf(m.f12)) && "mm".equals(String.valueOf(m.f24)), m.f12 + " / " + m.f24);
        android.widget.TextClock d = GateClock.date(ctx);
        String want = "best:" + Locale.getDefault() + ":EEEEMMMMd";
        check("C-CLOCK-DATE", want.equals(String.valueOf(d.f12)) && want.equals(String.valueOf(d.f24)),
                d.f12 + " / " + d.f24 + ", want " + want + " for both");

        // The Trouble sheet: the words exact, Forgot first, Restore only with multi-device, no rules breach.
        check("C-TROUBLE-WORDS", "Trouble signing in?".equals(GateTroubleSheet.TITLE)
                && "Forgot your passphrase?".equals(GateTroubleSheet.FORGOT)
                && "Restore from another device".equals(GateTroubleSheet.RESTORE)
                && GateTroubleSheet.FORGOT_INDEX == 0 && GateTroubleSheet.RESTORE_INDEX == 1, "the title, the two names or the indexes changed");
        PopupSheet.Picker off = GateTroubleSheet.model(false);
        check("C-TROUBLE-OFF", off != null && "Trouble signing in?".equals(off.title) && off.options.size() == 1
                && "Forgot your passphrase?".equals(off.options.get(0).name),
                "model(false) must hold only Forgot your passphrase?");
        PopupSheet.Picker on = GateTroubleSheet.model(true);
        check("C-TROUBLE-ON", on != null && "Trouble signing in?".equals(on.title) && on.options.size() == 2
                && "Forgot your passphrase?".equals(on.options.get(0).name)
                && "Restore from another device".equals(on.options.get(1).name),
                "model(true) must hold Forgot your passphrase?, then Restore from another device");
        boolean noneCurrent = true;
        for (PopupSheet.Picker p : new PopupSheet.Picker[] {off, on}) {
            if (p == null) continue;
            for (PopupSheet.Option o : p.options) {
                if (o.current || !o.chips.isEmpty() || !"".equals(o.description)) noneCurrent = false;
            }
        }
        check("C-TROUBLE-PLAIN", noneCurrent, "an option is current or carries chips or a description");
        check("C-TROUBLE-RULES", PopupSheet.violations(off).isEmpty() && PopupSheet.violations(on).isEmpty(),
                PopupSheet.violations(off) + " " + PopupSheet.violations(on));

        // The thirteen B3 roles, both looks (LIGHT | DARK).
        GatePalette L = GatePalette.LIGHT, D = GatePalette.DARK;
        int[][] roles = {
            {L.glyph, 0xFF5A6878, D.glyph, 0xFF8595A4}, {L.secondary, 0xFF57606A, D.secondary, 0xFFA7B3BF},
            {L.subtle, 0xFF5A6878, D.subtle, 0xFF8FA0AE}, {L.footnote, 0xFF5C6570, D.footnote, 0xFF7E8C99},
            {L.dangerText, 0xFFB3401B, D.dangerText, 0xFFE87A7A}, {L.chipBg, 0xFFE6F4EF, D.chipBg, 0xFF12201D},
            {L.chipLn, 0xFFB7DDCF, D.chipLn, 0xFF1D3A33}, {L.chipTx, 0xFF0B3D2E, D.chipTx, 0xFFCDEFE3},
            {L.cardLn, 0xFFD0D7DE, D.cardLn, 0xFF1E2731}, {L.divider, 0xFFE3E8EE, D.divider, 0xFF1C252F},
            {L.chevron, 0xFF8C959F, D.chevron, 0xFF5C6A78}, {L.buttonLn, 0xFFCDD6E0, D.buttonLn, 0xFF2C3946},
            {L.dangerLn, 0xFFE8C4B8, D.dangerLn, 0xFF3A2226},
        };
        List<String> names = Arrays.asList("glyph", "secondary", "subtle", "footnote", "dangerText", "chipBg", "chipLn",
                "chipTx", "cardLn", "divider", "chevron", "buttonLn", "dangerLn");
        for (int i = 0; i < roles.length; i++) {
            int[] r = roles[i];
            check("C-ROLE " + names.get(i), r[0] == r[1] && r[2] == r[3],
                    "LIGHT " + hex(r[0]) + " want " + hex(r[1]) + ", DARK " + hex(r[2]) + " want " + hex(r[3]));
        }
        // WCAG AA (4.5:1) for the B3 text roles on LIGHT's bg and fieldBg, and chipTx on chipBg.
        String[] textNames = {"secondary", "subtle", "footnote", "dangerText", "glyph"};
        int[] text = {L.secondary, L.subtle, L.footnote, L.dangerText, L.glyph};
        for (int i = 0; i < text.length; i++) {
            double a = contrast(text[i], L.bg), b = contrast(text[i], L.fieldBg);
            check("C-CONTRAST " + textNames[i], a >= 4.5 && b >= 4.5,
                    String.format("%.2f:1 on bg, %.2f:1 on fieldBg, want 4.5:1", a, b));
        }
        double chip = contrast(L.chipTx, L.chipBg);
        check("C-CONTRAST chipTx", chip >= 4.5, String.format("%.2f:1 on chipBg, want 4.5:1", chip));

        // GateFonts: the face per weight, the resource it asks for, and the fallback.
        android.content.Context fc = new android.content.Context();
        fc.resources.ids.put("space_grotesk_light", 11);
        fc.resources.ids.put("space_grotesk_regular", 12);
        fc.resources.ids.put("inter_regular", 13);
        fc.resources.ids.put("inter_medium", 14);
        check("C-FONTS-WEIGHTS", "font#11".equals(nm(GateFonts.heading(fc, 300)))
                && "font#11".equals(nm(GateFonts.heading(fc, 399))) && "font#12".equals(nm(GateFonts.heading(fc, 400)))
                && "font#13".equals(nm(GateFonts.body(fc, 400))) && "font#13".equals(nm(GateFonts.body(fc, 499)))
                && "font#14".equals(nm(GateFonts.body(fc, 500))), "a weight picked the wrong face");
        check("C-FONTS-LOOKUP", fc.resources.asked.contains("font/space_grotesk_light@com.nowhere.chooser")
                && fc.resources.asked.contains("font/inter_medium@com.nowhere.chooser"), String.valueOf(fc.resources.asked));
        android.content.Context none = new android.content.Context();
        int before = android.util.Log.warned.size();
        check("C-FONTS-FALLBACK", "fallback:sans-serif:300:false".equals(nm(GateFonts.heading(none, 300)))
                && "fallback:sans-serif:500:false".equals(nm(GateFonts.body(none, 500)))
                && android.util.Log.warned.size() == before, "a missing font must fall back to sans-serif at its weight, quietly");
        android.content.Context bad = new android.content.Context();
        bad.resources.ids.put("inter_regular", 13);
        bad.resources.fontThrows = new RuntimeException("not found");
        String got = nm(GateFonts.body(bad, 400));
        check("C-FONTS-THROWS", "fallback:sans-serif:400:false".equals(got)
                && android.util.Log.warned.contains("NowhereChooser|gate font inter_regular|true"),
                got + " " + android.util.Log.warned);

        System.out.println(failed == 0 ? "GateB3Cases: all cases pass" : "GateB3Cases: " + failed + " case(s) FAILED");
        System.exit(failed == 0 ? 0 : 1);
    }
}
