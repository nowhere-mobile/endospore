package com.nowhere.chooser;

/** NWP-20261126-07 / NWP-20261128-20 / NWP-20261130-07 (h50 #3): the cases for OlderCopy and AppCodeManifest's installer line, run by
 *  core/vendor-common/bin/test-older-copy-java.sh. */
public final class OlderCopyCases {
    static int bad = 0;

    static void want(long fetched, long placeholder, boolean want) {
        boolean got = OlderCopy.older(fetched, placeholder);
        if (got == want) return;
        System.out.println("FAIL C0 older(" + fetched + ", " + placeholder + "): want " + want + ", got " + got);
        bad++;
    }

    static void eq(String id, String what, Object want, Object got) {
        if (want == null ? got == null : want.equals(got)) return;
        System.out.println("FAIL " + id + " " + what + ": want " + want + ", got " + got);
        bad++;
    }

    static final String V = "com.android.vending";
    static final String OWN = "com.nowhere.chooser";
    static final String OTHER = "com.other.store";
    static final String M_PLAY = "vc\t1\ninst\t" + V + "\n";
    static final String M_OTHER = "vc\t1\ninst\t" + OTHER + "\n";
    static final String M_NONE = "vc\t1\n";

    static void row(String what, OlderCopy.RowState want, boolean refused, boolean kept, boolean installedNow,
            String meta, boolean playOnProfile) {
        eq("C6", what, want, OlderCopy.rowState(refused, kept, installedNow, meta, playOnProfile));
    }

    static int asked;

    /** NWP-20270107-31: notHere over modes (package, mode, ...), with skip and a counting stored supplier. */
    static java.util.List<String> notHere(java.util.Set<String> skip, java.util.Set<String> stored, String... modes) {
        java.util.LinkedHashMap<String, String> m = new java.util.LinkedHashMap<>();
        for (int i = 0; i < modes.length; i += 2) m.put(modes[i], modes[i + 1]);
        asked = 0;
        return new java.util.ArrayList<>(OlderCopy.notHere(m, skip::contains, () -> { asked++; return stored; }));
    }

    public static void main(String[] a) {
        int b0 = bad;
        want(5, 7, true);                 // older: the install cannot succeed
        want(26091819, 26102651, true);   // frankel's numbers (version code 26091819 inconsistent with 26102651)
        want(7, 7, false);                // the same version installs
        want(9, 7, false);                // a newer copy installs
        want(-1, 7, false);               // the fetched version was not read: install as before
        want(0, 7, false);                // a zero version is unknown too
        want(7, -1, false);               // the placeholder's version was not read: install as before
        want(7, 0, false);
        want(-1, -1, false);
        if (bad == b0) System.out.println("ok C0 older() is true exactly when both versions are known and the fetched one is lower");

        b0 = bad;
        eq("C1", "an inst line", V, AppCodeManifest.installer("vc\t5\ninst\t" + V + "\ncert\tAA\n"));
        eq("C1", "no inst line", null, AppCodeManifest.installer("vc\t5\ncert\tAA\n"));
        eq("C1", "a second inst line is ignored", V, AppCodeManifest.installer("inst\t" + V + "\ninst\tcom.other.store\n"));
        eq("C1", "a space refuses it", null, AppCodeManifest.installer("inst\tcom.a b\n"));
        eq("C1", "a tab refuses it", null, AppCodeManifest.installer("inst\tcom.a\tb\n"));
        eq("C1", "one segment refuses it", null, AppCodeManifest.installer("inst\tvending\n"));
        eq("C1", "an empty value", null, AppCodeManifest.installer("inst\t\n"));
        eq("C1", "a digit-first segment", null, AppCodeManifest.installer("inst\tcom.9a\n"));
        eq("C1", "null text", null, AppCodeManifest.installer(null));
        StringBuilder lng = new StringBuilder("com.");
        while (lng.length() < 256) lng.append('a');
        eq("C1", "a 256-char name", null, AppCodeManifest.installer("inst\t" + lng + "\n"));
        eq("C1", "a 255-char name", lng.substring(0, 255), AppCodeManifest.installer("inst\t" + lng.substring(0, 255) + "\n"));
        if (bad == b0) System.out.println("ok C1 installer() reads the first inst line with a valid package name");

        b0 = bad;
        eq("C2", "Play now", V, AppCodeManifest.installerToRecord(V, OWN, "inst\tcom.other.store\n"));
        eq("C2", "the chooser now keeps the previous", V, AppCodeManifest.installerToRecord(OWN, OWN, "vc\t3\ninst\t" + V + "\n"));
        eq("C2", "unknown now keeps the previous", V, AppCodeManifest.installerToRecord(null, OWN, "inst\t" + V + "\n"));
        eq("C2", "the chooser with no previous", null, AppCodeManifest.installerToRecord(OWN, OWN, null));
        eq("C2", "an invalid name keeps the previous", V, AppCodeManifest.installerToRecord("a b", OWN, "inst\t" + V + "\n"));
        if (bad == b0) System.out.println("ok C2 installerToRecord() keeps the store an app came from, never the chooser");

        b0 = bad;
        String[] metas = {"vc\t1\ninst\t" + V + "\n", "inst\t" + V + "\n", "vc\t2\n", "inst\tcom.other.store\n", null};
        eq("C3", "Play on", 2, OlderCopy.playCount(metas, true));
        eq("C3", "Play off", 0, OlderCopy.playCount(metas, false));
        eq("C3", "no metas", 0, OlderCopy.playCount(null, true));
        if (bad == b0) System.out.println("ok C3 playCount() counts Play's apps only when Play Store is on the profile");

        b0 = bad;
        eq("C4", "one", "1 app needs Play Store to come back", OlderCopy.endLine(1));
        eq("C4", "three", "3 apps need Play Store to come back", OlderCopy.endLine(3));
        eq("C4", "zero", null, OlderCopy.endLine(0));
        eq("C4", "negative", null, OlderCopy.endLine(-1));
        if (bad == b0) System.out.println("ok C4 endLine() is singular for 1, plural above, null for none");

        b0 = bad;
        String plain = "vc\t42\ntsdk\t34\ncert\tAAA\ncert\tBBB\nact\tcom.x/.A\tA\nact\tcom.x/.B\tB\n";
        String withInst = "vc\t42\ntsdk\t34\ncert\tAAA\ninst\t" + V + "\ncert\tBBB\nact\tcom.x/.A\tA\nact\tcom.x/.B\tB\n";
        AppCodeManifest.Meta m0 = AppCodeManifest.parseMeta(plain), m1 = AppCodeManifest.parseMeta(withInst);
        eq("C5", "vc", m0.vc, m1.vc);
        eq("C5", "tsdk", m0.tsdk, m1.tsdk);
        eq("C5", "certs", m0.certs, m1.certs);
        eq("C5", "acts size", m0.acts.size(), m1.acts.size());
        for (int i = 0; i < Math.min(m0.acts.size(), m1.acts.size()); i++)
            eq("C5", "act " + i, java.util.Arrays.toString(m0.acts.get(i)), java.util.Arrays.toString(m1.acts.get(i)));
        eq("C5", "vc value", 42, m1.vc);
        if (bad == b0) System.out.println("ok C5 parseMeta() ignores the inst line");

        b0 = bad;
        OlderCopy.RowState NORMAL = OlderCopy.RowState.NORMAL, PLAIN = OlderCopy.RowState.NOT_RESTORED, PLAY = OlderCopy.RowState.PLAY;
        row("refused, kept, Play on the profile, Play's app", PLAY, true, true, false, M_PLAY, true);
        row("Play Store missing", PLAIN, true, true, false, M_PLAY, false);
        row("another store's app", PLAIN, true, true, false, M_OTHER, true);
        row("no installer recorded", PLAIN, true, true, false, M_NONE, true);
        row("no meta", PLAIN, true, true, false, null, true);
        row("not refused", NORMAL, false, true, false, M_PLAY, true);
        row("not refused, not kept", NORMAL, false, false, false, null, false);
        row("not kept (Off)", NORMAL, true, false, false, M_PLAY, true);
        row("installed since (Play brought it back)", NORMAL, true, true, true, M_PLAY, true);
        row("installed since, another store", NORMAL, true, true, true, M_OTHER, false);
        if (bad == b0) System.out.println("ok C6 rowState() gives the Play state only under both conditions, the plain state for any other refusal, normal otherwise");

        b0 = bad;
        eq("C7", "the Play line", "Not restored · Play Store has a newer version", OlderCopy.rowLine(PLAY));
        eq("C7", "the plain line", "Not restored", OlderCopy.rowLine(PLAIN));
        eq("C7", "a normal row", null, OlderCopy.rowLine(NORMAL));
        eq("C7", "the button on the Play state", true, OlderCopy.rowButton(PLAY));
        eq("C7", "no button on the plain state", false, OlderCopy.rowButton(PLAIN));
        eq("C7", "no button on a normal row", false, OlderCopy.rowButton(NORMAL));
        eq("C7", "the button's words", "Open in Play Store", OlderCopy.BUTTON);
        if (bad == b0) System.out.println("ok C7 rowLine() and rowButton() say the decided words, and only the Play state has the button");

        b0 = bad;
        eq("C8", "the Play page", "market://details?id=com.x.y", OlderCopy.playPageUri("com.x.y"));
        if (bad == b0) System.out.println("ok C8 playPageUri() is the app's Play page");

        b0 = bad; // NWP-20261120-44
        eq("C9", "frankel's refusal", true, OlderCopy.mixedSet(
                "android.content.pm.parsing.ApkLite@ea3a41d version code 26091819 inconsistent with 26111619"));
        eq("C9", "the 2026-10-28 refusal", true, OlderCopy.mixedSet("version code 26091819 inconsistent with 26102651"));
        eq("C9", "no message", false, OlderCopy.mixedSet(null));
        eq("C9", "another refusal", false, OlderCopy.mixedSet("INSTALL_FAILED_INSUFFICIENT_STORAGE"));
        eq("C9", "a signature refusal", false, OlderCopy.mixedSet("Package com.x signatures do not match previously installed version"));
        eq("C9", "a timeout", false, OlderCopy.mixedSet("no broadcast within the wait"));
        eq("C9", "no numbers", false, OlderCopy.mixedSet("version code inconsistent with"));
        if (bad == b0) System.out.println("ok C9 mixedSet() is true exactly for PackageInstaller's mixed-version refusal");

        b0 = bad; // NWP-20270107-31
        final java.util.List<String> none = java.util.List.of();
        final java.util.Set<String> no = java.util.Set.of();
        eq("C10", "an Installed app", java.util.List.of("com.i"), notHere(no, null, "com.i", "installed"));
        eq("C10", "an Installed app never asks the store", 0, asked);
        eq("C10", "an Installed app the store has", java.util.List.of("com.i"), notHere(no, java.util.Set.of("com.i"), "com.i", "installed"));
        eq("C10", "On-demand and Auto apps the store does not have", java.util.List.of("com.o", "com.a"),
                notHere(no, no, "com.o", "ondemand", "com.a", "auto"));
        eq("C10", "the store is asked once for two of them", 1, asked);
        eq("C10", "an On-demand app the store has", none, notHere(no, java.util.Set.of("com.o"), "com.o", "ondemand"));
        eq("C10", "an Auto app the store has", none, notHere(no, java.util.Set.of("com.a"), "com.a", "auto"));
        eq("C10", "one the store has beside one it has not", java.util.List.of("com.a"),
                notHere(no, java.util.Set.of("com.o"), "com.o", "ondemand", "com.a", "auto"));
        eq("C10", "not known leaves both out, never the Installed one", java.util.List.of("com.i"),
                notHere(no, null, "com.o", "ondemand", "com.i", "installed", "com.a", "auto"));
        eq("C10", "not known is asked once", 1, asked);
        eq("C10", "what skip names, in any mode", none,
                notHere(java.util.Set.of("com.i", "com.o", "com.a"), no, "com.i", "installed", "com.o", "ondemand", "com.a", "auto"));
        eq("C10", "a skipped app never asks the store", 0, asked);
        eq("C10", "the map's order", java.util.List.of("com.z", "com.m", "com.b", "com.y"),
                notHere(java.util.Set.of("com.k"), no, "com.z", "auto", "com.k", "auto", "com.m", "installed", "com.b", "ondemand", "com.y", "installed"));
        eq("C10", "nothing kept", none, notHere(no, no));
        if (bad == b0) System.out.println("ok C10 notHere() lists the kept apps that are not here, a deferred one only when the store is known not to have it");

        b0 = bad; // NWP-20270107-31
        eq("C11", "the words", "Not restored · install it again, its data is kept", OlderCopy.LINE_GONE);
        for (int i = 0; i < 8; i++) {
            boolean missing = (i & 4) != 0, kept = (i & 2) != 0, onPhone = (i & 1) != 0;
            eq("C11", "goneLine(" + missing + ", " + kept + ", " + onPhone + ")",
                    i == 6 ? "Not restored · install it again, its data is kept" : null, OlderCopy.goneLine(missing, kept, onPhone));
        }
        if (bad == b0) System.out.println("ok C11 goneLine() speaks only for a kept app that is not here and still not on the phone");

        if (bad > 0) System.exit(1);
    }
}
