package com.nowhere.chooser;

/** NWP-20270107-03: HomeRowsCopy's cases, run by core/chooser/test-home-rows-notice-java.sh. */
public final class HomeRowsCases {
    static int checks = 0, fails = 0;

    static void ok(String id, boolean cond, String what) {
        checks++;
        if (!cond) { fails++; System.out.println("FAIL " + id + ": " + what); }
    }

    static String show(String s) {
        return s == null ? "null" : "\"" + s.replace("\n", "\\n").replace("\r", "\\r") + "\"";
    }

    static void takes(String text, int putback, int notput) {
        int[] n = HomeRowsCopy.parse(text);
        ok("C1", n != null && n.length == 2 && n[0] == putback && n[1] == notput,
                "parse(" + show(text) + ") is " + java.util.Arrays.toString(n) + ", want [" + putback + ", " + notput + "]");
    }

    static void refuses(String text) {
        int[] n = HomeRowsCopy.parse(text);
        ok("C1", n == null, "parse(" + show(text) + ") is " + java.util.Arrays.toString(n) + ", want null");
    }

    static void says(int putback, int notput, String want) {
        String got = HomeRowsCopy.words(putback, notput);
        ok("C2", want.equals(got), "words(" + putback + ", " + notput + ") is " + show(got) + ", want " + show(want));
    }

    static void may(boolean want, int user, int current, boolean locked, boolean signingOut, String what) {
        ok("C3", HomeRowsCopy.mayShow(user, current, locked, signingOut) == want, what + ": want " + want);
    }

    public static void main(String[] a) {
        // C1: only the contract's one line is taken.
        takes("v1 putback=1 notput=0", 1, 0);
        takes("v1 putback=1 notput=0\n", 1, 0);
        takes("v1 putback=0 notput=12", 0, 12);
        takes("v1 putback=12 notput=0\n", 12, 0);
        takes("v1 putback=2 notput=3", 2, 3);
        takes("v1 putback=99999 notput=99999", 99999, 99999);
        refuses("v1 putback=0 notput=0");
        refuses("v1 putback=0 notput=0\n");
        refuses("v1 putback=100000 notput=0");
        refuses("v1 putback=0 notput=100000");
        refuses("v1 putback=01 notput=0");
        refuses("v1 putback=1 notput=00");
        refuses("v1 putback=0 notput=01");
        refuses("v1 putback=+1 notput=0");
        refuses("v1 putback=1 notput=-1");
        refuses("v1 putback=1");
        refuses("v1 notput=1");
        refuses("v1 putback= notput=1");
        refuses("v1 putback=1 notput=0 rows=1");
        refuses("v1 putback=1  notput=0");
        refuses(" v1 putback=1 notput=0");
        refuses("v1 putback=1 notput=0 ");
        refuses("v1 notput=0 putback=1");
        refuses("v2 putback=1 notput=0");
        refuses("v1 putback=1 notput=0\nv1 putback=1 notput=0");
        refuses("v1 putback=1 notput=0\n\n");
        refuses("v1 putback=1 notput=0\r\n");
        refuses("v1 putback=\u0661 notput=0");
        refuses("");
        refuses("\n");
        refuses(null);

        // C2: the words, byte for byte.
        String back1 = "A shortcut had gone missing from your home screen. It is back in its place.";
        String not1 = "A shortcut is missing from your home screen and could not be put back."
                + " Add it again from the app it came from.";
        says(1, 0, back1);
        says(3, 0, "3 shortcuts had gone missing from your home screen. They are back in their places.");
        says(0, 1, not1);
        says(0, 4, "4 shortcuts are missing from your home screen and could not be put back."
                + " Add them again from the apps they came from.");
        says(1, 1, back1 + "\n" + not1);
        says(2, 3, "2 shortcuts had gone missing from your home screen. They are back in their places.\n"
                + "3 shortcuts are missing from your home screen and could not be put back."
                + " Add them again from the apps they came from.");

        // C3: one refusal per condition, and the one true case.
        may(true, 12, 12, false, false, "the session in front, unlocked, signed in");
        may(false, 0, 0, false, false, "user 0, the gate");
        may(false, 12, 0, false, false, "a user in the background");
        may(false, 12, 12, true, false, "the keyguard is locked");
        may(false, 12, 12, false, true, "a sign-out has begun");

        System.out.println((fails == 0 ? "ok " : "FAILED ") + (checks - fails) + "/" + checks + " cases");
        if (fails != 0) System.exit(1);
    }
}
