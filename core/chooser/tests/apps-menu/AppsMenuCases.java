package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.Arrays;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * NWP-20261213-04: AppsMenu, compiled as it stands, with PopupSheet. Args: ProfileActivity.java StorageSheets.java,
 * read as text for C4. Exit 1 when a case fails.
 */
public final class AppsMenuCases {
    private static int failed;

    private static void check(String id, boolean ok, String why) {
        if (ok) {
            System.out.println("  ok   " + id);
        } else {
            System.out.println("  FAIL " + id + " -- " + why);
            failed++;
        }
    }

    private static void eq(String id, Object want, Object got) {
        check(id, want.equals(got), "want " + want + ", got " + got);
    }

    public static void main(String[] a) throws Exception {
        String H = AppsMenu.HELD, M = AppsMenu.MEDIA, X = AppsMenu.ACCESS, R = AppsMenu.RECLAIM;

        // C1 the entries, in order
        eq("C1 online with access", Arrays.asList(H, M, X, R), AppsMenu.entries(false, true));
        eq("C1 offline with access", Arrays.asList(X, R), AppsMenu.entries(true, true));
        eq("C1 online without access", Arrays.asList(H, M, R), AppsMenu.entries(false, false));
        eq("C1 offline without access", Arrays.asList(R), AppsMenu.entries(true, false));

        // C2 the App access screens offered, carried first
        eq("C2 both", Arrays.asList("c", "g"), AppsMenu.access("c", true, "g", true));
        eq("C2 carried only", Arrays.asList("c"), AppsMenu.access("c", true, "g", false));
        eq("C2 Google only", Arrays.asList("g"), AppsMenu.access("c", false, "g", true));
        eq("C2 none", new ArrayList<String>(), AppsMenu.access("c", false, "g", false));

        // C3 the content description, byte for byte
        eq("C3 describe all four",
                "Apps this device is holding, Offline media, App access, Re-archive idle apps",
                AppsMenu.describe(AppsMenu.entries(false, true)));
        eq("C3 describe offline", "App access, Re-archive idle apps", AppsMenu.describe(AppsMenu.entries(true, true)));
        eq("C3 describe one", "Re-archive idle apps", AppsMenu.describe(AppsMenu.entries(true, false)));
        eq("C3 describe none", "", AppsMenu.describe(new ArrayList<String>()));
        eq("C3 the two new words", "Apps|App access", AppsMenu.TITLE + "|" + AppsMenu.ACCESS);

        // C4 the labels are today's: the screens' own titles and the reclaim sheet's title. (Superseded by
        // NWP-20261122-22: "the Settings tab's rows (showPreferences' rows until NWP-20261213-06 moved them into
        // showSettings)" -- Settings no longer draws HELD or MEDIA, so the "⋯" menu is their one door and its labels
        // match the screens they open; Settings names neither.)
        String pa = new String(Files.readAllBytes(Paths.get(a[0])), StandardCharsets.UTF_8);
        String ss = new String(Files.readAllBytes(Paths.get(a[1])), StandardCharsets.UTF_8);
        check("C4 HELD is showHeldApps' title", method(pa, "showHeldApps").contains("menuScreen(\"" + H + "\","),
                "showHeldApps' menuScreen title differs");
        check("C4 MEDIA is showOfflineMedia's title", method(pa, "showOfflineMedia").contains("menuScreen(\"" + M + "\","),
                "showOfflineMedia's menuScreen title differs");
        String settings = method(pa, "showSettings");
        check("C4 showSettings found", !settings.isEmpty(), "no showSettings");
        check("C4 Settings draws no HELD row", !settings.contains("\"" + H + "\""), "showSettings names HELD again");
        check("C4 Settings draws no MEDIA row", !settings.contains("\"" + M + "\""), "showSettings names MEDIA again");
        Matcher t = Pattern.compile("static final String RECLAIM_TITLE = \"([^\"]*)\";").matcher(ss);
        check("C4 RECLAIM is StorageSheets.RECLAIM_TITLE", t.find() && R.equals(t.group(1)), "RECLAIM_TITLE differs");

        // C5 the sheets break no PopupSheet rule: one card per entry, no chips, none current, only RECLAIM described
        for (boolean off : new boolean[] { false, true }) {
            List<PopupSheet.Option> o = new ArrayList<>();
            for (String e : AppsMenu.entries(off, true)) o.add(new PopupSheet.Option(e, null, R.equals(e) ? "3 days" : null, false));
            eq("C5 the menu sheet" + (off ? " offline" : ""), new ArrayList<String>(),
                    PopupSheet.violations(new PopupSheet.Picker(AppsMenu.TITLE, o)));
        }
        List<PopupSheet.Option> acc = new ArrayList<>();
        for (String e : AppsMenu.access("Accessibility and usage access", true, "Google accounts", true))
            acc.add(new PopupSheet.Option(e, null, null, false));
        eq("C5 the App access sheet", new ArrayList<String>(), PopupSheet.violations(new PopupSheet.Picker(AppsMenu.ACCESS, acc)));

        if (failed > 0) {
            System.out.println(failed + " case(s) failed");
            System.exit(1);
        }
        System.out.println("cases ok");
    }

    /** The text of `private void name() {` up to the next member at four spaces, or "" when there is none. */
    private static String method(String src, String name) {
        int s = src.indexOf("private void " + name + "() {");
        int e = s < 0 ? -1 : src.indexOf("\n    private ", s + 1);
        return e < 0 ? "" : src.substring(s, e);
    }
}
