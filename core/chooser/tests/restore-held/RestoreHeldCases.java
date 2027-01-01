package com.nowhere.chooser;

import java.util.Arrays;
import java.util.List;

/** NWP-20261218-03: the RESTORE-HELD line and the restore notice's finished form, run by test-restore-held-java.sh over
 *  the real MediaStatus. Each case prints "ok <id>" or "FAIL <id>"; the suite's mutants name the id that must fail.
 *  Exit 0 when every case holds, 1 otherwise. */
public final class RestoreHeldCases {
    private static int bad = 0;

    private static void eq(String id, Object got, Object want) {
        if (java.util.Objects.equals(got, want)) {
            System.out.println("  ok    " + id);
        } else {
            System.out.println("  FAIL  " + id + ": got " + got + ", want " + want);
            bad++;
        }
    }

    private static String[] routed(String... lines) {
        return MediaStatus.route(Arrays.asList(lines));
    }

    /** The form the notice posts for one reply: title | body | bar | finished. */
    private static String form(String... lines) {
        String[] r = routed(lines);
        boolean waiting = MediaStatus.restoreWaiting(r);
        int held = MediaStatus.restoreHeld(r);
        return MediaStatus.restoreTitle(waiting, held) + " | " + MediaStatus.restoreBody(waiting, held, "6 MB / 6 MB")
                + " | bar=" + MediaStatus.restoreBar(waiting, held) + " | finished=" + MediaStatus.restoreFinished(waiting, held);
    }

    public static void main(String[] args) {
        final String rest = "RESTORING 6806024 6806183 1";
        // K1-K3: route gives the line slot 5, restoreHeld reads its count beside a valid RESTORING line.
        String[] r = routed(rest, "RESTORE-HELD 1");
        eq("K1 route has six slots, RESTORE-HELD in slot 5", r.length + " " + (r.length > 5 ? r[5] : null), "6 RESTORE-HELD 1");
        eq("K2 restoreHeld reads 1", MediaStatus.restoreHeld(r), 1);
        eq("K3 restoreHeld reads 3, line order does not matter", MediaStatus.restoreHeld(routed("RESTORE-HELD 3", rest)), 3);
        // K4: no RESTORING line (an orphan RESTORE-HELD), or left 0, is not a restore.
        eq("K4 an orphan RESTORE-HELD is 0", MediaStatus.restoreHeld(routed("RESTORE-HELD 2")), 0);
        eq("K4b RESTORE-HELD beside RESTORING with left 0 is 0", MediaStatus.restoreHeld(routed("RESTORING 5 5 0", "RESTORE-HELD 2")), 0);
        // K5: malformed counts are 0.
        List<String> badLines = Arrays.asList("RESTORE-HELD", "RESTORE-HELD 0", "RESTORE-HELD -1", "RESTORE-HELD +1",
                "RESTORE-HELD x", "RESTORE-HELD 1 2", "RESTORE-HELD 9999999999", "RESTORE-HELDX 1", "RESTORE-HELD org.example");
        for (String b : badLines) {
            eq("K5 malformed is 0: " + b, MediaStatus.restoreHeld(routed(rest, b)), 0);
        }
        eq("K5b null and short arrays are 0", MediaStatus.restoreHeld(null) + MediaStatus.restoreHeld(new String[5]), 0);

        // K6: the held body, for 1 and for n -- the new words, and never "waiting".
        eq("K6 heldBody(1)", MediaStatus.heldBody(1), "Files for 1 app arrive when it is installed");
        eq("K6b heldBody(3)", MediaStatus.heldBody(3), "Files for 3 apps arrive when they are installed");
        eq("K6c the finished title", MediaStatus.RESTORED_TITLE, "Photos and files restored");
        eq("K6d no held body says waiting", (MediaStatus.heldBody(1) + MediaStatus.heldBody(2)).toLowerCase().contains("wait"), false);

        // K7: RESTORE-HELD shows the finished form: the finished title, the held body, no bar.
        eq("K7 one held app: the finished form, no bar", form(rest, "RESTORE-HELD 1"),
                "Photos and files restored | Files for 1 app arrive when it is installed | bar=false | finished=true");
        eq("K7b two held apps: the finished form, no bar", form(rest, "RESTORE-HELD 2"),
                "Photos and files restored | Files for 2 apps arrive when they are installed | bar=false | finished=true");
        eq("K7c the finished form keeps no restoring title", MediaStatus.restoreTitle(false, 1).equals(MediaStatus.RESTORING_TITLE), false);
        eq("K7d the finished form draws no bar", MediaStatus.restoreBar(false, 4), false);

        // K8: RESTORE-WAITING outranks RESTORE-HELD: today's waiting form, with its bar.
        eq("K8 waiting outranks held", form(rest, "RESTORE-WAITING", "RESTORE-HELD 2"),
                "Restoring photos and files | Waiting for a network | bar=true | finished=false");

        // K9: no RESTORE-HELD line (or a malformed one) is today's byte bar.
        eq("K9 absent line: today's bar", form(rest),
                "Restoring photos and files | 6 MB / 6 MB | bar=true | finished=false");
        eq("K9b malformed line: today's bar", form(rest, "RESTORE-HELD 0"),
                "Restoring photos and files | 6 MB / 6 MB | bar=true | finished=false");

        // K10 (NWP-20270101-12): the finished notice's tap has one PendingIntent, keyed by the notice's id.
        eq("K10 HELD_TAP_REQUEST is the media notice's id", MediaStatus.HELD_TAP_REQUEST, 0x0D1C);

        // K11 (NWP-20270108-24): heldPkgs -- the names of a GET-MEDIA-HELD-APPS reply, or none.
        eq("K11 null gives no names", MediaStatus.heldPkgs(null, 1), Arrays.asList());
        eq("K11b no line and blank lines give no names", MediaStatus.heldPkgs(Arrays.asList(), 0) + " "
                + MediaStatus.heldPkgs(Arrays.asList("", "  ", null), 1), "[] []");
        eq("K11c IDLE gives no names", MediaStatus.heldPkgs(Arrays.asList("IDLE"), 1), Arrays.asList());
        eq("K11d one name, trimmed", MediaStatus.heldPkgs(Arrays.asList(" org.example.a ", ""), 1), Arrays.asList("org.example.a"));
        eq("K11e three names, in order", MediaStatus.heldPkgs(Arrays.asList("org.example.a", "org.example.b", "org.example.c"), 3),
                Arrays.asList("org.example.a", "org.example.b", "org.example.c"));
        eq("K11f fewer or more names than n give none", MediaStatus.heldPkgs(Arrays.asList("org.example.a"), 2) + " "
                + MediaStatus.heldPkgs(Arrays.asList("org.example.a", "org.example.b"), 1), "[] []");
        eq("K11g a line with a space gives no names", MediaStatus.heldPkgs(Arrays.asList("org.example.a", "ERR no session"), 2),
                Arrays.asList());

        // K12: cleanLabel -- one line, at most 30 characters and an ellipsis.
        final String c30 = "123456789012345678901234567890";
        eq("K12 null", MediaStatus.cleanLabel(null), null);
        eq("K12b spaces and controls alone", MediaStatus.cleanLabel(" \u0000\t\n\u00a0 "), null);
        eq("K12c a newline and a run become one space", MediaStatus.cleanLabel(" My\n\t \u0007App "), "My App");
        eq("K12d 30 characters stay whole", MediaStatus.cleanLabel(c30), c30);
        eq("K12e 31 characters are cut at 30", MediaStatus.cleanLabel(c30 + "1"), c30 + "\u2026");
        eq("K12f the cut does not split a surrogate pair", MediaStatus.cleanLabel(c30.substring(1) + "\ud83d\ude00\ud83d\ude00"),
                c30.substring(1) + "\ud83d\ude00\u2026");

        // K12g-K12i: a label that is only the package name is none, whatever white space is around it.
        final String longPkg = "org.example.a.package.name.above.thirty";
        eq("K12g the package name is no label", MediaStatus.cleanLabel("org.example.a", "org.example.a") + " "
                + MediaStatus.cleanLabel("\u00a0org.example.a\u00a0", "org.example.a"), "null null");
        eq("K12h a package name above 30 characters is no label", MediaStatus.cleanLabel("\u00a0" + longPkg + "\u00a0", longPkg), null);
        eq("K12i another label is cleaned", MediaStatus.cleanLabel(" My\nApp ", "org.example.a"), "My App");

        // K13: heldBody with a name; the count is of the other apps.
        eq("K13 a name, 1 app", MediaStatus.heldBody("Maps", 1), "Files for Maps arrive when it is installed");
        eq("K13b a name, 2 apps", MediaStatus.heldBody("Maps", 2), "Files for Maps and 1 more app arrive when they are installed");
        eq("K13c a name, 3 apps", MediaStatus.heldBody("Maps", 3), "Files for Maps and 2 more apps arrive when they are installed");
        eq("K13d a name, 12 apps", MediaStatus.heldBody("Maps", 12), "Files for Maps and 11 more apps arrive when they are installed");
        // K14: no name is the count.
        for (int n : new int[] {1, 3}) {
            eq("K14 a null name is the count, " + n, MediaStatus.heldBody(null, n), MediaStatus.heldBody(n));
            eq("K14b a blank name is the count, " + n, MediaStatus.heldBody("  ", n), MediaStatus.heldBody(n));
        }
        // K15: restoreBody with a name, in each form; the three-argument form is the count.
        eq("K15 waiting never names", MediaStatus.restoreBody(true, 2, "6 MB", "Maps"), "Waiting for a network");
        eq("K15b finished names", MediaStatus.restoreBody(false, 2, "6 MB", "Maps"), MediaStatus.heldBody("Maps", 2));
        eq("K15c restoring never names", MediaStatus.restoreBody(false, 0, "6 MB", "Maps"), "6 MB");
        eq("K15d three arguments", MediaStatus.restoreBody(true, 2, "6 MB") + " | " + MediaStatus.restoreBody(false, 2, "6 MB")
                + " | " + MediaStatus.restoreBody(false, 0, "6 MB"),
                "Waiting for a network | Files for 2 apps arrive when they are installed | 6 MB");

        if (bad == 0) {
            System.out.println("all cases ok");
            System.exit(0);
        }
        System.out.println(bad + " case(s) failed");
        System.exit(1);
    }
}
