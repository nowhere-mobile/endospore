package com.nowhere.chooser;

/**
 * NWP-20261223-12: the "Portable app keys" switch on Settings › Passphrase, key and PIN (docs/portable-keys.md §7.7
 * slice 3). docs/product-decisions.md 2026-11-24, "portable Keystore keys are built as a per-profile choice, off by
 * default, with a security key recommended but not required", and 2026-12-02, "portable Keystore keys, the build
 * design's twelve questions: every recommendation taken".
 *
 * The switch is HELD OFF (§6 question 7, answer (a)): it cannot be turned on until both editions ship the keystore2
 * revision of slice 4. BOTH_EDITIONS_SHIP is that gate. Its own one-line PR sets it true once a published release of
 * BOTH editions carries slice 4's keystore2 revision, and that PR names the release. The verbs that set the profile's
 * choice (slice 1's envelope) land first, in a later slice; this class reads no stored state and sends nothing.
 *
 * The words (§6 question 9, answer (b)): the three decided risks at the switch, the other consequences behind "More".
 * TITLE and the five atSwitch() lines are question 9's candidate words as written; NOT_YET and the more() items are
 * drafts for Chester (the PR lists them under "New words"). They write the product "nowhere", lower-case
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

    /** The switch's state when the page is drawn: off by default. No stored choice is read until the verbs exist. */
    static boolean checkedAtDraw() {
        return false;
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
