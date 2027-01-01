package com.nowhere.chooser;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * NWP-20270107-03 (backlog "A pinned home-screen shortcut (Chrome or Vanadium "Add shortcut") is lost at every
 * sign-out: the icon is gone after a roam"): what {@link HomeRowsNoticeActivity} reads and says. Pure, java.* only, so
 * test-home-rows-notice-java.sh compiles it with its cases alone.
 *
 * The file is one line, {@code v1 putback=<rows> notput=<rows>}. Each number is 0 or one to five digits with no leading
 * zero, and both 0 is never written. It holds counts only: no package, title, intent, user or profile.
 */
final class HomeRowsCopy {
    private HomeRowsCopy() {}

    private static final Pattern FORM =
            Pattern.compile("v1 putback=(0|[1-9][0-9]{0,4}) notput=(0|[1-9][0-9]{0,4})");

    /** {putback, notput}, or null for anything but the one line above. One trailing newline is allowed. */
    static int[] parse(String text) {
        if (text == null) return null;
        String line = text.endsWith("\n") ? text.substring(0, text.length() - 1) : text;
        Matcher m = FORM.matcher(line);
        if (!m.matches()) return null;
        int putback = Integer.parseInt(m.group(1));
        int notput = Integer.parseInt(m.group(2));
        if (putback == 0 && notput == 0) return null;
        return new int[] {putback, notput};
    }

    /** The card's words: what was put back, then under it what could not be. Empty when neither number is above 0. */
    static String words(int putback, int notput) {
        String back = putback <= 0 ? ""
                : putback == 1 ? "A shortcut had gone missing from your home screen. It is back in its place."
                : putback + " shortcuts had gone missing from your home screen. They are back in their places.";
        String not = notput <= 0 ? ""
                : notput == 1 ? "A shortcut is missing from your home screen and could not be put back."
                        + " Add it again from the app it came from."
                : notput + " shortcuts are missing from your home screen and could not be put back."
                        + " Add them again from the apps they came from.";
        return back.isEmpty() || not.isEmpty() ? back + not : back + "\n" + not;
    }

    /**
     * True only for a session in front: never user 0 (the gate), never a user in the background, never over the lock,
     * never once a sign-out has begun. It asks for no screen state: isInteractive() has read false in a background
     * chooser process with the screen on (ChooserActivity.sScreenOn), and a card started on a dark, unlocked phone
     * waits for the person.
     */
    static boolean mayShow(int user, int currentUser, boolean keyguardLocked, boolean signingOut) {
        return user != 0 && user == currentUser && !keyguardLocked && !signingOut;
    }
}
