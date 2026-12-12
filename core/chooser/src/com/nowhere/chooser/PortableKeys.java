package com.nowhere.chooser;

/**
 * NWP-20261223-12: the "Portable app keys" switch on Settings › Passphrase, key and PIN (docs/portable-keys.md §7.7
 * slice 3). docs/product-decisions.md 2026-11-24, "portable Keystore keys are built as a per-profile choice, off by
 * default, with a security key recommended but not required", and 2026-12-02, "portable Keystore keys, the build
 * design's twelve questions: every recommendation taken".
 *
 * The switch is HELD OFF (§6 question 7, answer (a)): it cannot be turned on until both editions ship the keystore2
 * revision of slice 4. BOTH_EDITIONS_SHIP is that gate. Its own one-line PR sets it true once a published release of
 * BOTH editions carries slice 4's keystore2 revision, and that PR names the release.
 *
 * NWP-20261228-18: the verbs exist (core/agent/portable_verbs.go, NWP-20261227-23). The page reads the profile's stored
 * choice with PORTABLE-KEYS-STATUS and sets it with PORTABLE-KEYS-SET; this class parses those replies and builds the
 * SET frame, and the page sends them. The gate still holds turn-on: a stored OFF or NONE draws the switch off and
 * disabled, a stored ON draws it on and enabled, so it can be turned off (answer 6 (a): off keeps the envelope). An
 * unknown state (BUSY after every ask, an ERR, no reply) draws it off and disabled with READ_FAILED.
 *
 * The words (§6 question 9, answer (b)): the three decided risks at the switch, the other consequences behind "More".
 * TITLE and the five atSwitch() lines are question 9's candidate words as written; NOT_YET, the more() items and the
 * four status lines (READ_FAILED, NEED_KEY, BUSY_LINE, SET_FAILED) are drafts for Chester (each PR lists them under
 * "New words"). They write the product "nowhere", lower-case
 * (docs/product-decisions.md 2026-11-15; core/chooser/test-product-name-case.sh).
 *
 * Pure java.lang so a javac suite can compile it off the build host (core/vendor-common/bin/test-settings-tab-java.sh).
 */
final class PortableKeys {
    private PortableKeys() {}

    /** True only once a published release of BOTH editions carries slice 4's keystore2 revision (question 7). */
    static final boolean BOTH_EDITIONS_SHIP = false;

    static final String TITLE = "Portable app keys";
    static final String WHAT = "App sign-ins follow this profile to other phones.";
    /** §4.1: a stolen passphrase reaches Keystore-protected sign-ins. */
    static final String RISK_PASSPHRASE = "Anyone with your passphrase can also open these sign-ins.";
    /** §4.2: the keys are in software while a session runs. */
    static final String RISK_SOFTWARE = "These keys are in software while you use this profile.";
    /** §4.3: apps that check for hardware. */
    static final String HARDWARE_APPS = "Some apps need hardware keys. They still ask you to sign in on another phone.";
    /** Recommended, not required (2026-11-24). */
    static final String RECOMMEND = "We recommend a security key. You can turn this on without one.";
    /** Draft: shown while the switch cannot be turned on. The switch never turns itself on. */
    static final String NOT_YET = "Not available yet. You can turn this on after a nowhere update.";
    static final String MORE_LINK = "More";

    /** Whether the switch can be turned on: only once both editions ship slice 4 (question 7). */
    static boolean canTurnOn() {
        return BOTH_EDITIONS_SHIP;
    }

    /** Draft: the status line when the stored choice could not be read (the switch stays off and disabled). */
    static final String READ_FAILED = "Couldn't read this setting. Go back and open it again.";
    /** Draft: the status line when SET answers ERR-NEEDKEY (an enrolled security key has no assertion this session). */
    static final String NEED_KEY = "Sign in with your security key to turn this on.";
    /** Draft: the status line when SET still answers BUSY after every ask. */
    static final String BUSY_LINE = "Busy right now. Try again in a minute.";
    /** Draft: the status line for every other SET reply that is not OK. */
    static final String SET_FAILED = "Couldn't change this setting. Try again.";

    /** The stored choice in a PORTABLE-KEYS-STATUS reply: TRUE for exactly "ON", FALSE for exactly "OFF" or "NONE"
     *  (no field: off by default), null for every other reply (null, "", BUSY, ERR-*): the state is unknown. */
    static Boolean stored(String statusReply) {
        if ("ON".equals(statusReply)) return Boolean.TRUE;
        if ("OFF".equals(statusReply) || "NONE".equals(statusReply)) return Boolean.FALSE;
        return null;
    }

    /** Whether the switch is drawn on: only for a stored ON. */
    static boolean checkedAt(Boolean stored) {
        return Boolean.TRUE.equals(stored);
    }

    /** Whether the switch can be tapped. An unknown state never; a stored ON always, so it can be turned off while the
     *  gate holds; a stored OFF only once canTurnOn(). */
    static boolean enabledAt(Boolean stored) {
        return stored != null && (canTurnOn() || stored);
    }

    /** The PORTABLE-KEYS-SET request for the switch's new state. */
    static String setFrame(boolean on) {
        return "PORTABLE-KEYS-SET\n" + (on ? "on" : "off") + "\n";
    }

    /** The status line after a PORTABLE-KEYS-SET reply: null (no line) for OK, NEED_KEY for ERR-NEEDKEY, BUSY_LINE for
     *  BUSY, SET_FAILED for every other reply, null and "" included. */
    static String afterSet(String reply) {
        if ("OK".equals(reply)) return null;
        if ("ERR-NEEDKEY".equals(reply)) return NEED_KEY;
        if ("BUSY".equals(reply)) return BUSY_LINE;
        return SET_FAILED;
    }

    /** The log line of one STATUS read: the reply's class word only (ON, OFF, NONE, BUSY or ERR), never a profile. */
    static String readLog(String reply) {
        String c = "ON".equals(reply) || "OFF".equals(reply) || "NONE".equals(reply) || "BUSY".equals(reply) ? reply : "ERR";
        return "portable keys: PORTABLE-KEYS-STATUS " + c;
    }

    /** The log line of one SET: the reply's class word only (OK, ERR-NEEDKEY, BUSY or ERR), never a profile. */
    static String setLog(boolean on, String reply) {
        String c = "OK".equals(reply) || "ERR-NEEDKEY".equals(reply) || "BUSY".equals(reply) ? reply : "ERR";
        return "portable keys: PORTABLE-KEYS-SET " + (on ? "on " : "off ") + c;
    }

    /** The lines under the switch, in screen order: what it does, the three decided risks, the recommendation. */
    static String[] atSwitch() {
        return new String[]{WHAT, RISK_PASSPHRASE, RISK_SOFTWARE, HARDWARE_APPS, RECOMMEND};
    }

    /** Drafts: the other consequences, behind "More" (question 9 (b)), in the order questions 8, 5, 6, 14 and 13. */
    static String[] more() {
        return new String[]{
                "Apps that use StrongBox, or ask you to unlock before using their keys, keep their keys on this phone.",
                "Apps that made their keys before you turned this on keep those keys on this phone.",
                "If you turn this off, apps using portable keys ask you to sign in again until you turn it back on.",
                "If you sign in without your security key, that session has no portable keys.",
                "Once this is on, phones with an older nowhere version can't open this profile.",
        };
    }
}
