package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * NWP-20261211-14: the cases for OwnerGroups and the B3 palette roles, compiled with both classes as-is by
 * core/vendor-common/bin/test-owner-groups-java.sh. Every expected value here is written out from the decision
 * (docs/product-decisions.md 2026-11-20) and its frames, never read back from OwnerGroups. Every failure prints one
 * "--- FAIL <case>: <detail>" line; the exit code is 1 when any case failed.
 */
final class OwnerGroupsCases {
    private static int failed;

    private static void check(String name, boolean ok, String detail) {
        if (!ok) {
            System.out.println("--- FAIL " + name + ": " + detail);
            failed++;
        }
    }

    private static void eqs(String name, String got, String want) {
        check(name, want.equals(got), "got \"" + got + "\", want \"" + want + "\"");
    }

    private static void eqa(String name, String[] got, String... want) {
        check(name, Arrays.equals(got, want), "got " + Arrays.toString(got) + ", want " + Arrays.toString(want));
    }

    private static String hex(int c) {
        return String.format("#%08X", c);
    }

    private static void eqc(String name, int got, int want) {
        check(name, got == want, "got " + hex(got) + ", want " + hex(want));
    }

    private static double lin(int c8) {
        double c = c8 / 255.0;
        return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
    }

    private static double luminance(int c) {
        return 0.2126 * lin((c >> 16) & 0xFF) + 0.7152 * lin((c >> 8) & 0xFF) + 0.0722 * lin(c & 0xFF);
    }

    private static double contrast(int a, int b) {
        double la = luminance(a), lb = luminance(b);
        return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
    }

    public static void main(String[] args) {
        // COVER: every destination Owner settings had before the regroup, and every one added since (NWP-20261230-12:
        // relay), exactly once across the groups and the home.
        String[] today = {"sim", "inbox", "compose", "notices", "mobiledata", "appearance", "clock",
            "store", "backup", "passphrase", "system", "report", "leave"};
        eqa("COVER TODAY", OwnerGroups.TODAY, today);
        eqa("ADDED", OwnerGroups.ADDED, "relay");
        List<String> all = new ArrayList<>(Arrays.asList(today));
        all.add("relay");
        List<String> seen = new ArrayList<>();
        for (String g : OwnerGroups.GROUPS) seen.addAll(Arrays.asList(OwnerGroups.rows(g)));
        seen.add(OwnerGroups.HOME_ROW);
        for (String k : all) {
            int n = 0;
            for (String s : seen) if (s.equals(k)) n++;
            check("COVER " + k, n == 1, k + " is placed " + n + " times, want once");
        }
        for (String s : seen) check("COVER only", all.contains(s), s + " is not a destination of today's menu or added since");
        check("COVER count", seen.size() == all.size(), seen.size() + " places, want " + all.size());

        // ORDER: the groups and each group's rows.
        eqa("ORDER groups", OwnerGroups.GROUPS, "lines", "gate", "data", "phone");
        eqs("ORDER LINES id", OwnerGroups.LINES, "lines");
        eqs("ORDER GATE id", OwnerGroups.GATE, "gate");
        eqs("ORDER DATA id", OwnerGroups.DATA, "data");
        eqs("ORDER PHONE id", OwnerGroups.PHONE, "phone");
        eqs("ORDER HOME_ROW", OwnerGroups.HOME_ROW, "leave");
        eqa("ORDER lines", OwnerGroups.rows("lines"), "sim", "inbox", "compose", "notices", "mobiledata");
        eqa("ORDER gate", OwnerGroups.rows("gate"), "appearance", "clock");
        eqa("ORDER data", OwnerGroups.rows("data"), "store", "backup");
        eqa("ORDER phone", OwnerGroups.rows("phone"), "passphrase", "system", "report", "relay");
        eqa("ORDER unknown", OwnerGroups.rows("leave"));

        // WORDS: the decided titles and subtitles, byte for byte.
        eqs("WORDS home title", OwnerGroups.HOME_TITLE, "Owner settings");
        eqs("WORDS home sub", OwnerGroups.HOME_SUB, "Only you, with the device passphrase");
        eqs("WORDS lines title", OwnerGroups.title("lines"), "Lines & calls");
        eqs("WORDS gate title", OwnerGroups.title("gate"), "The gate");
        eqs("WORDS data title", OwnerGroups.title("data"), "Your data");
        eqs("WORDS phone title", OwnerGroups.title("phone"), "This phone");
        eqs("WORDS lines tile", OwnerGroups.tileSub("lines"), "SIM lines, messages & calls, mobile data");
        eqs("WORDS gate tile", OwnerGroups.tileSub("gate"), "Appearance, lock screen clock");
        eqs("WORDS data tile", OwnerGroups.tileSub("data"), "Store settings, backup");
        eqs("WORDS phone tile", OwnerGroups.tileSub("phone"), "Device passphrase, system settings, report an issue");
        eqs("WORDS lines page", OwnerGroups.pageSub("lines"), "Which profile each SIM belongs to, and the line nobody owns");
        eqs("WORDS gate page", OwnerGroups.pageSub("gate"), "");
        eqs("WORDS data page", OwnerGroups.pageSub("data"), "");
        eqs("WORDS phone page", OwnerGroups.pageSub("phone"), "");
        for (String g : OwnerGroups.GROUPS) {
            for (String w : new String[] {OwnerGroups.title(g), OwnerGroups.tileSub(g), OwnerGroups.pageSub(g)}) {
                check("WORDS no Messages & calls", !w.contains("Messages & calls"), g + ": \"" + w + "\"");
            }
        }

        // ICON_MAP: the tile and Lines row icons, and no icon on the other groups' rows.
        String[][] tiles = {{"lines", "ic_owner_lines"}, {"gate", "ic_owner_gate"}, {"data", "ic_owner_data"},
            {"phone", "ic_owner_phone"}};
        for (String[] t : tiles) eqs("ICON_MAP tile " + t[0], OwnerGroups.tileIcon(t[0]), t[1]);
        String[][] rows = {{"sim", "ic_owner_lines"}, {"inbox", "ic_gate_message"}, {"compose", "ic_owner_compose"},
            {"notices", "ic_owner_bell"}, {"mobiledata", "ic_owner_bars"}, {"appearance", ""}, {"clock", ""},
            {"store", ""}, {"backup", ""}, {"passphrase", ""}, {"system", ""}, {"report", ""}, {"relay", ""}, {"leave", ""}};
        for (String[] r : rows) eqs("ICON_MAP row " + r[0], OwnerGroups.rowIcon(r[0]), r[1]);

        // PALETTE: the thirteen B3 roles, LIGHT then DARK.
        Object[][] roles = {
            {"glyph", 0xFF5A6878, 0xFF8595A4}, {"secondary", 0xFF57606A, 0xFFA7B3BF},
            {"subtle", 0xFF5A6878, 0xFF8FA0AE}, {"footnote", 0xFF5C6570, 0xFF7E8C99},
            {"dangerText", 0xFFB3401B, 0xFFE87A7A}, {"chipBg", 0xFFE6F4EF, 0xFF12201D},
            {"chipLn", 0xFFB7DDCF, 0xFF1D3A33}, {"chipTx", 0xFF0B3D2E, 0xFFCDEFE3},
            {"cardLn", 0xFFD0D7DE, 0xFF1E2731}, {"divider", 0xFFE3E8EE, 0xFF1C252F},
            {"chevron", 0xFF8C959F, 0xFF5C6A78}, {"buttonLn", 0xFFCDD6E0, 0xFF2C3946},
            {"dangerLn", 0xFFE8C4B8, 0xFF3A2226},
        };
        for (Object[] r : roles) {
            String n = (String) r[0];
            eqc("PALETTE LIGHT " + n, role(GatePalette.LIGHT, n), (Integer) r[1]);
            eqc("PALETTE DARK " + n, role(GatePalette.DARK, n), (Integer) r[2]);
        }

        // CONTRAST: the LIGHT text roles of the new pages meet WCAG AA (4.5:1) on bg and on fieldBg.
        GatePalette l = GatePalette.LIGHT;
        String[] text = {"secondary", "subtle", "dangerText"};
        for (String n : text) {
            for (Object[] bg : new Object[][] {{"bg", l.bg}, {"fieldBg", l.fieldBg}}) {
                double c = contrast(role(l, n), (Integer) bg[1]);
                check("CONTRAST " + n + " on " + bg[0], c >= 4.5, String.format("%.2f:1, want 4.5:1", c));
            }
        }

        if (failed > 0) {
            System.out.println(failed + " case(s) failed");
            System.exit(1);
        }
        System.out.println("  cases ok");
    }

    private static int role(GatePalette p, String n) {
        switch (n) {
            case "glyph": return p.glyph;
            case "secondary": return p.secondary;
            case "subtle": return p.subtle;
            case "footnote": return p.footnote;
            case "dangerText": return p.dangerText;
            case "chipBg": return p.chipBg;
            case "chipLn": return p.chipLn;
            case "chipTx": return p.chipTx;
            case "cardLn": return p.cardLn;
            case "divider": return p.divider;
            case "chevron": return p.chevron;
            case "buttonLn": return p.buttonLn;
            case "dangerLn": return p.dangerLn;
            default: throw new IllegalArgumentException(n);
        }
    }
}
