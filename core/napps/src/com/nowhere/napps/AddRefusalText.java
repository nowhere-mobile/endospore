package com.nowhere.napps;

/**
 * What the bottom bar says when getApp refuses an add (NWP-20261218-20). Pure Java, no Android imports, so
 * core/napps/test-add-refusal-text-java.sh compiles it under plain javac.
 *
 * ERR-OVERPLAN (bare, or with its "short= used= covered= add=" numbers) is said in words: the profile is over its
 * storage plan, and freeing space or buying more storage lets it add apps (decision 2026-11-18, #2: an over-plan
 * profile adds no apps). The numbers are never shown. ERR-UNPARKED (NWP-20261224-45) is said in words too.
 * Every other reply keeps the text addOutcome gave before.
 */
final class AddRefusalText {
    private AddRefusalText() {}

    /** The refusal line for getApp's trimmed, non-null reply r. Same token boundary as the chooser's
     *  KeepHeadroom.verdict: "ERR-OVERPLAN" or "ERR-OVERPLAN ...", never "ERR-OVERPLANX". */
    static String forReply(String label, String r) {
        String s;
        if (r.equals("ERR-OVERPLAN") || r.startsWith("ERR-OVERPLAN ")) {
            // Drafted words, for Chester to check on the release candidate (decision 2026-11-20).
            s = "Couldn't add " + label + " — this profile is over its storage plan. Free up space or buy more storage to add apps.";
        } else if ("ERR-NOSIGNER".equals(r)) {
            // NWP-20261030-05: the store refuses an entry that names no publisher signature.
            s = "Couldn't add " + label + " — its store entry names no publisher signature to check it against, so it isn't installed.";
        } else if ("ERR-UNPARKED".equals(r)) {
            // NWP-20261224-45: the profile holds data of this app that roamd could not set aside, and an install would
            // erase it. It does not say "sign out and in": that cannot help an app that is not kept. Drafted words,
            // for Chester to check on the release candidate (decision 2026-11-20).
            s = "Couldn't add " + label + " — this profile still holds data from it that couldn't be set aside. Installing it now would erase that data, so it isn't installed and the data is kept.";
        } else {
            // Name the cause the daemon gave. #140: a screen that cannot say what failed invents a
            // reason, and the invented one is usually an accusation aimed at the user.
            s = "Couldn't add " + label + (r.isEmpty() ? "." : " — " + r);
        }
        return s;
    }
}
