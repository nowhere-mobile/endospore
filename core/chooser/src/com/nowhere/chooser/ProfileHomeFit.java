package com.nowhere.chooser;

/**
 * NWP-20261130-10, redrawn by NWP-20261213-02 and NWP-20261225-25: the sizes of the Profile app's Session tab
 * (ProfileActivity.showConfirm, its session* helpers, addUpdateCard and addPrivacyLevelCard), in dp, from frames B-Home
 * and B-Throwaway (docs/product-decisions.md 2026-11-20). With them a stored session's identity card, its "This
 * session" card (the save row, Storage, Google account, SIM, Privacy level, and Standby and auto-wipe) and the tab bar
 * fit one screen with no scrollbar at default display and font size. Larger text, an Update card or a support-end line
 * still scroll: the screen's container stays a ScrollView.
 *
 * The budget is the smallest release device: Pixel 7a (lynx), 1080x2400 at density 420, is 914dp high; less a 52dp
 * status bar and a 24dp gesture bar is 838dp, or 814dp with three-button navigation. A stored session at the Standard
 * level adds up to about 792dp with these values, the tab bar's 89dp included; the values before NWP-20261225-25 add up
 * to 896dp, and lynx scrolled by about 57dp with them on 2026-12-04. These heights are estimates;
 * core/chooser/test-profile-home-fit-java.sh holds the model, and only a handset proves the fit.
 *
 * Pure so a javac suite can compile it off the build host.
 */
final class ProfileHomeFit {
    private ProfileHomeFit() {}

    /** Above the identity card. */
    static final int PAD_TOP = 16;
    /** Left and right of the screen. */
    static final int PAD_SIDE = 16;
    /** Below the last part of the screen. */
    static final int PAD_BOTTOM = 16;
    /** Between two cards, and above Privacy level in the "This session" card. */
    static final int CARD_GAP = 10;
    /** The identity card's and the "This session" card's padding, on every side. */
    static final int SESSION_PAD = 16;
    /** Between two parts of a card: the identity card's parts, and the "This session" card's rows. */
    static final int PART_GAP = 12;
    /** The header's circle. */
    static final int AVATAR = 56;
    /** Above and below the content of the save row's two tap targets and of a shortcut row. */
    static final int SAVE_PAD = 12;
    /** Lock, Log off, Save to your store and Log off…. */
    static final int BUTTON = 50;
    /** Above and below the Update card's content. */
    static final int UPDATE_PAD = 16;
    /** Above and below the Privacy level card's content. */
    static final int PRIVACY_PAD = 14;
    /** The Privacy level card's title to its five-step scale. */
    static final int SCALE_GAP = 8;
    /** Above Delete this profile, at the foot of the Settings tab. */
    static final int LINK_GAP = 4;
    /** Above and below the text of Delete this profile. */
    static final int LINK_PAD = 8;
    /** The lowest a tap target on this screen may be. */
    static final int MIN_TOUCH = 48;
}
