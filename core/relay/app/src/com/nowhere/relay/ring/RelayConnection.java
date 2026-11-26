package com.nowhere.relay.ring;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.telecom.Connection;
import android.telecom.DisconnectCause;
import android.telecom.TelecomManager;

/**
 * One relayed call on phone B (docs/call-relay.md 5.1, 6.5; NWP-20261217-13): a self-managed Connection whose audio
 * mode is VoIP, so Telecom routes phone B's audio (earpiece, speaker, headsets) and lets a real carrier call on phone B
 * take priority. Its callbacks go through {@link RelayConnectionService}'s {@link RingRace}; it never answers by
 * itself: it goes active only when phone A confirms this phone won.
 *
 * {@link #onShowIncomingCallUi} posts one high-importance, full-screen notification that opens {@link RingActivity};
 * the notification is cancelled when the accept is sent (so the ring sound stops) and when the call ends.
 */
final class RelayConnection extends Connection {

    private static final String CHANNEL_ID = "relay_ring";
    private static final int NOTIFICATION_ID = 1;

    final String callId;
    final String number;
    final String label;
    private final Context ctx;

    RelayConnection(Context ctx, String callId, String number, String label) {
        this.ctx = ctx;
        this.callId = callId;
        this.number = number;
        this.label = label;
        setConnectionProperties(PROPERTY_SELF_MANAGED);
        setAudioModeIsVoip(true);
        setAddress(RelayConnectionService.address(number),
                RelayConnectionService.address(number) == null
                        ? TelecomManager.PRESENTATION_UNKNOWN : TelecomManager.PRESENTATION_ALLOWED);
        setRinging();
    }

    // ===== Telecom callbacks =====

    @Override public void onShowIncomingCallUi() {
        NotificationManager nm = ctx.getSystemService(NotificationManager.class);
        if (nm == null) return;
        NotificationChannel ch = new NotificationChannel(CHANNEL_ID, RingText.TITLE, NotificationManager.IMPORTANCE_HIGH);
        nm.createNotificationChannel(ch);
        Intent open = new Intent(ctx, RingActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_NO_USER_ACTION);
        PendingIntent pi = PendingIntent.getActivity(ctx, 0, open,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Notification n = new Notification.Builder(ctx, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.sym_call_incoming)
                .setContentTitle(RingText.TITLE)
                .setContentText(RingText.notificationBody(number, label))
                .setCategory(Notification.CATEGORY_CALL)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setOngoing(true)
                .setContentIntent(pi)
                .setFullScreenIntent(pi, true)
                .build();
        nm.notify(NOTIFICATION_ID, n);
    }

    @Override public void onAnswer() { RelayConnectionService.localAnswer(this); }

    @Override public void onAnswer(int videoState) { RelayConnectionService.localAnswer(this); }

    @Override public void onReject() { RelayConnectionService.localDecline(this); }

    @Override public void onDisconnect() { RelayConnectionService.localDisconnect(this); }

    @Override public void onAbort() { RelayConnectionService.localDisconnect(this); }

    // ===== RingRace's steps, applied by RelayConnectionService =====

    /** The accept is on its way to phone A: stop the ring sound, stay ringing until phone A answers. */
    void acceptSent() { cancelNotification(); }

    /** Phone A confirms this phone won. */
    void activate() {
        cancelNotification();
        setActive();
    }

    /** The call ends here with Telecom's {@code code}. */
    void end(int code) {
        cancelNotification();
        setDisconnected(new DisconnectCause(code));
        destroy();
    }

    private void cancelNotification() {
        NotificationManager nm = ctx.getSystemService(NotificationManager.class);
        if (nm != null) nm.cancel(NOTIFICATION_ID);
    }
}
