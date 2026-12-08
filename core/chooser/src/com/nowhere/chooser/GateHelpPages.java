package com.nowhere.chooser;

/**
 * The gate's Help pages (NWP-20261122-05; decision 2026-11-02, docs/product-decisions.md, "Help at the gate covers the
 * gate and Owner settings only ..."). The gate's "?" (ChooserActivity.showGateHelp) opens the combo screen
 * (GateHelpScreen, NWP-20261130-11), and its tiles read these pages through GateHelpHome; Profile › Help reads HelpPages,
 * the session's own set. The gate covers only what is used at the gate: signing in, the gate's Settings, Owner settings,
 * and a locked phone.
 *
 * B4 (decision 2026-10-31, Part B, unchanged): a page says what a feature is and how to use it, never what it
 * protects; test-help-pages-java.sh refuses the words that would make one. Every step names its control by the label
 * the code shows today, and the comment beside it names where that label is.
 *
 * B5: English first, plain text, one step per paragraph. Pure: java.lang only, so javac runs it off the build host.
 */
final class GateHelpPages {
    private GateHelpPages() {}

    static final String[] TITLES = {
        "Signing in and creating a profile",
        "Gate settings",
        "Owner settings",
        "When the phone is locked",
    };

    // One String per step; a step holds no line break. body() puts a blank line between steps.
    private static final String[][] STEPS = {
        { // page 0: Signing in and creating a profile
            // NWP-20261211-10 draft (the B3 gate), merge-gated: Chester approves the words before merge.
            // ChooserActivity: field("profile"), field("passphrase"), unlockBtn's arrow (described "Unlock")
            "Enter your profile name and passphrase, then tap the arrow.",
            // ChooserActivity: toggle "Create a profile"; setCreateMode: confirmField, "Create profile"
            "New here? Tap Create a profile, enter a name and your passphrase twice, then tap Create profile.",
            // core/agent/main.go handleRoamIn: the throwaway branch (decision Q071, 2026-10-20);
            // ProfileActivity: accentButton("Save to your store", ...)
            "A wrong passphrase or an unknown name opens an empty session, with no error. Nothing in it is saved "
                    + "unless you tap Save to your store in Profile.",
            // the security-key steps of the old gate sheet; ChooserActivity.armGateNfc (an NFC key at the gate)
            "Security key: plug a USB-C key in and touch it when it blinks, or hold an NFC key to the back of the "
                    + "phone.",
            // NWP-20261122-22: no "Forgot your passphrase?" step here: Help home's Forgot your passphrase? card
            // (GateHelpHome.FORGOT_STEPS) sits beside this topic and says it in full.
            // ChooserActivity.emergencyLink: "Emergency call", the bottom line
            "Emergency call, at the bottom right, opens the emergency dialer.",
        },
        { // page 1: Gate settings
            // NWP-20261224-07 (docs/product-decisions.md 2026-12-03): the gate's own shade (GateShade): its handle at the
            // top edge, Brightness, the sun/moon, Owner settings, Help and Settings. NWP-20261225-14: its tiles
            // GateShade.WIFI "Wi-Fi" and GateAirplane.ROW "Airplane mode" (buildGateShade)
            "Swipe down from the top, or tap the handle, for Wi-Fi, Airplane mode and brightness. Find light and "
                    + "dark, Owner settings, Help and Settings there too.",
            // ChooserActivity: the shade's sliders button (label and description "Settings"); buildSettingsScreen:
            // settingsRow("Wi-Fi", "Join a network")
            "Tap Settings in the shade. Wi-Fi: join a network.",
            // NWP-20261225-14: the shade's Airplane mode tile (GateAirplane.ROW) and its line GateAirplane.SUB; gate
            // Settings has no Airplane mode row
            "Airplane mode is a tile in the shade. A sign-in with it on is an offline session.",
            // buildSettingsScreen: "Software update", "Check for updates", "Install update"; the "Update available"
            // line's link "what's new" (showOtaNotes)
            "Software update: tap Check for updates, then Install update. Tap what's new to read what is in it.",
            // OtaUpdate.settingsDetail: "Required, install by <date>. <reason>" / ", overdue since <date>"
            "A required update shows Required, install by and a date. After that date it shows overdue.",
            // ChooserActivity: lookGlyph, the shade's first button, toggleGateLook; GONE while the gate's prefs hold
            // GateLookGlyph.OWNER_ONLY_KEY (buildGateLookScreen: GateLookCopy.OWNER_ONLY, NWP-20261124-15)
            "The sun or moon in the shade switches between light and dark, unless the owner has locked the look in "
                    + "Owner settings.",
        },
        { // page 2: Owner settings
            // NWP-20261211-10 draft (the B3 gate), merge-gated: Chester approves the words before merge.
            // ChooserActivity: ownerGlyph (content description "Owner settings") in the gate's shade, after lookGlyph
            // (NWP-20261224-07); buildOwnerVerifyScreen field("device passphrase")
            "Owner settings: the shield in the shade. Your device passphrase opens it.",
            // buildOwnerGroup, This phone: osRow(p, key, "Device passphrase", "Change the passphrase that opens Owner settings")
            "This phone › Device passphrase: change the passphrase that opens Owner settings.",
            // buildOwnerGroup, Lines & calls: osRow(p, key, "SIM lines", "Bind a SIM to the profile(s) it belongs to")
            "Lines & calls › SIM lines: bind each SIM to the profile(s) that get its calls and texts.",
            // buildOwnerGroup, Lines & calls (OwnerGroups.title(OwnerGroups.LINES)): "Inbox", "Compose",
            // "Lock screen notices"
            "Lines & calls: Inbox and Compose for a SIM no profile owns; Lock screen notices.",
            // buildOwnerGroup, The gate: osRow(p, key, "Lock screen clock", "Show a dim clock while the phone is resting");
            // buildOwnerGroup, Your data: osRow(p, key, "Store settings", "Where your encrypted data is saved") -> buildStoreScreen;
            // buildOwnerGroup, Your data: osRow(p, key, "Backup", "How often your data is saved") -> buildOwnerBackupScreen
            "The gate › Lock screen clock: show a dim clock while the phone rests. Your data › Store settings and "
                    + "Backup: where profiles are saved, and how often.",
            // buildOwnerGroup, This phone: osRow(p, key, "System settings", "USB debugging, eSIM and more. ...");
            // buildOwnerGroup, This phone: osRow(p, key, "Report a device issue", ...); ReportIntroCopy.GATE;
            // buildOwnerHome: osRow(p, null, "Leave nowhere", "Go back to the stock Android this phone shipped with").
            // NWP-20261122-22: Report a device issue moved here from Gate settings, whose screen it is not on, and
            // joins this step, and the page's other steps are shortened, so it keeps to 6 steps and 650 characters; a profile's own report is under the
            // Settings tab's "?" (SettingsRows.helpSheet), which Profile Help covers.
            "This phone › System settings: USB debugging, eSIM and more. This phone › Report a device issue: system "
                    + "logs, no profile data. Leave nowhere: back to stock Android.",
        },
        { // page 3: When the phone is locked
            // ProfileActivity: sessionButton("Lock", true, () -> doColdLock())
            "Profile › Lock: lock the phone and keep your session on it.",
            // ChooserActivity.enterResumeMode: "Welcome back, <name>", unlockBtn "Resume", "enter your PIN"
            "The sign-in screen then shows Welcome back and your profile name. Enter your passphrase, or your Session "
                    + "PIN if you set one, and tap Resume.",
            // ChooserActivity: resumeAlt "Not you?  Sign in as someone else" -> exitResumeMode
            "Not you? Sign in as someone else: go back to the normal sign-in screen.",
            // ChooserActivity.createOverColdLockText; ProfileActivity.showStandbyWipe "Auto-wipe when left locked"
            "A locked session ends when another sign-in succeeds, when the phone restarts, or after the time set in "
                    + "Profile › Settings › Standby and auto-wipe › Auto-wipe when left locked. Anything it has not saved is lost.",
            // ProfileActivity: sessionButton("Log off", ...); HelpPages page 3 has the same step. The "Lock or log off"
            // tile opens this page (NWP-20261130-11).
            "Profile › Log off: sign out. A saved profile saves to your store first.",
        },
    };

    /** Page i: its steps, a blank line between them. An index outside the four pages throws. */
    static String body(int i) {
        return String.join("\n\n", STEPS[i]);
    }

    /** Page i's steps, a copy: the gate's topics show one a card (GateHelpTopic). An index outside the four pages throws. */
    static String[] steps(int i) {
        return STEPS[i].clone();
    }

    /** The title of the gate's Help list: the same as Profile › Help's. */
    static String indexTitle() {
        return HelpPages.indexTitle();
    }

    /** The last paragraph of every page: the same line as Profile › Help's. */
    static String moreLine() {
        return HelpPages.moreLine();
    }
}
