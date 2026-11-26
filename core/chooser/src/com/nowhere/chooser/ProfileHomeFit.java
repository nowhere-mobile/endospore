package com.nowhere.chooser;

/**
 * NWP-20261130-10, redrawn by NWP-20261213-02: the sizes of the Profile app's Session tab (ProfileActivity.showConfirm,
 * its session* helpers, addUpdateCard and addPrivacyLevelCard), in dp, from frames B-Home and B-Throwaway
 * (docs/product-decisions.md 2026-11-20). With them the session card, the Privacy level card and, while they stay on
 * this screen, the six-row menu and "Delete this profile" fit one screen with no scrollbar at default display and font
 * size. Larger text, an Update card or a support-end line still scroll, and so does an offline session's six-line note
 * with three-button navigation: the screen's container stays a ScrollView.
 *
 * The budget is the smallest release device: Pixel 7a (lynx), 1080x2400 at density 420, is 914dp high; less a 52dp
 * status bar and a 24dp gesture bar is 838dp, or 814dp with three-button navigation. A stored session at the Standard
 * level adds up to about 777dp with these values. That height is an estimate; core/chooser/test-profile-home-fit-java.sh
 * holds the model, and only a handset proves the fit.
 *
 * Pure so a javac suite can compile it off the build host.
 */
final class ProfileHomeFit {
    private ProfileHomeFit() {}

    /** Above the session card. */
    static final int PAD_TOP = 36;
    /** Left and right of the screen. */
    static final int PAD_SIDE = 16;
    /** Below the last part of the screen. */
    static final int PAD_BOTTOM = 16;
    /** Between two cards. */
    static final int CARD_GAP = 14;
    /** The session card's padding, on every side. */
    static final int SESSION_PAD = 20;
    /** Between two parts of the session card. */
    static final int PART_GAP = 18;
    /** The header's circle. */
    static final int AVATAR = 56;
    /** Above and below the save row's content. */
    static final int SAVE_PAD = 12;
    /** Lock, Log off, Save to your store and Log off…. */
    static final int BUTTON = 50;
    /** Above and below the Update card's content. */
    static final int UPDATE_PAD = 16;
    /** Above and below the Privacy level card's content. */
    static final int PRIVACY_PAD = 14;
    /** The Privacy level card's title to its five-step scale. */
    static final int SCALE_GAP = 8;
    /** The menu to Delete this profile. */
    static final int LINK_GAP = 4;
    /** Above and below the text of Delete this profile. */
    static final int LINK_PAD = 8;
    /** The lowest a tap target on this screen may be. */
    static final int MIN_TOUCH = 48;
}
