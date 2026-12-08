package com.nowhere.chooser;

/**
 * NWP-20261218-15: a message or call notice shows its own small icon (the white envelope ic_notif_message, the
 * handset ic_notif_call), not the chooser's launcher icon. docs/backlog.md section C, "On the lock screen an SMS notice
 * shows as "Profile" with a legacy glyph and no public text". Chester, 2026-11-25: "i am hoping we can change the icon
 * to be envelop when its a message".
 *
 * WHY AN EXTRA, NOT A NEW ICON. The notices already set the envelope or handset as their small icon. GrapheneOS
 * 2026110200's SystemUI (statusbar/notification/row/icon/NotificationIconStyleProvider.kt) draws the posting app's
 * launcher icon on the card instead, unless the notification's extras carry the boolean android.app.preferSmallIcon
 * set to true, or the app is a headless system app. The chooser has a launch intent, so only the extra applies.
 * EXTRA_SUBST_APP_NAME (the header's name) does not change the icon; the builders keep it beside this extra.
 *
 * Every message and call builder in SmsDeliverReceiver and TelIngest passes through preferSmallIcon, the lock-screen
 * public versions included, so a text, a call, the group summary and the loss notice all show their small icon.
 * test-notif-small-icon-java.sh holds the key, the value and each builder site.
 */
final class NotifIcon {
    private NotifIcon() {}

    /** Notification.EXTRA_PREFER_SMALL_ICON, written as its literal value: the constant is @FlaggedApi and the
     *  chooser's SDK may lack it, and the literal is the key SystemUI reads. */
    static final String EXTRA_PREFER_SMALL_ICON = "android.app.preferSmallIcon";

    /** Ask SystemUI to draw b's small icon on the card. addExtras merges, so the builder's other extras stay. */
    static android.app.Notification.Builder preferSmallIcon(android.app.Notification.Builder b) {
        android.os.Bundle x = new android.os.Bundle();
        x.putBoolean(EXTRA_PREFER_SMALL_ICON, true);
        return b.addExtras(x);
    }
}
