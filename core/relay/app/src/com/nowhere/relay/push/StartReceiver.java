package com.nowhere.relay.push;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.SystemClock;
import android.util.Log;

/**
 * Registers the relay app's one NowherePush endpoint, or drops it (docs/call-relay.md 4.3; NWP-20261220-17), at
 * BOOT_COMPLETED and MY_PACKAGE_REPLACED. Exported because the system sends both (BOOT_COMPLETED is a protected
 * broadcast); it takes no extra from either. A session user that started before the chooser installed this app
 * gets BOOT_COMPLETED from roamd's bootwake, sent explicitly to each session package with a boot receiver.
 *
 * In user 0 (phone A at the gate) it does nothing. Else it asks the session chooser RELAY_STATE:
 *   on      -> REGISTER to com.nowhere.push with the stored token (minted once, kept in this app's preferences)
 *   off     -> UNREGISTER the stored token, and forget it
 *   unknown -> ask again later (NWP-20261226-02)
 * So with NOWHERE_CALL_RELAY off no token and no endpoint are ever made. Log lines hold fixed classes only.
 *
 * Unknown is a BUSY (RELAY-STATUS while a sweep, a materialise or a seal holds the agent's sessionMu), an ERR (the
 * store unreachable) or no answer: never an answer. So each one counts an ask in this app's own preferences and sets
 * ONE inexact alarm that sends {@link #ACTION_RETRY} back to this receiver, on PushLink.retryDelayMs's schedule (20 s
 * for two minutes, then 60 s to about 30 minutes, then it stops). On or off clears the count and the alarm;
 * BOOT_COMPLETED and MY_PACKAGE_REPLACED reset both before they ask. The retry intent carries no extra and the
 * receiver reads none: a retry sent by another app can only cause one more ask inside the same bound. A sign-out
 * stops the session user, which drops its alarms; the gate user never sets one.
 */
public final class StartReceiver extends BroadcastReceiver {
    static final String ACTION_RETRY = "com.nowhere.relay.action.STATE_RETRY";
    private static final String PREFS = "relay_state_retry";
    private static final String KEY_ASKED = "asked";
    private static final int RETRY_REQUEST = 1;

    @Override
    public void onReceive(Context ctx, Intent intent) {
        if (PushReceiver.inGateUser(ctx)) return;
        String action = intent.getAction();
        final Context app = ctx.getApplicationContext();
        if (Intent.ACTION_BOOT_COMPLETED.equals(action) || Intent.ACTION_MY_PACKAGE_REPLACED.equals(action)) {
            clearRetry(app);
        } else if (!ACTION_RETRY.equals(action)) {
            return;
        }
        PushReceiver.handoff(app, new Intent(PushReceiver.ACTION_STATE).setPackage(PushReceiver.CHOOSER), goAsync(),
                data -> stated(app, data));
    }

    /** RELAY_STATE's result. */
    static void stated(Context app, String data) {
        switch (PushLink.stateAct(data)) {
            case REGISTER:
                clearRetry(app);
                register(app);
                return;
            case UNREGISTER:
                clearRetry(app);
                unregister(app);
                return;
            default: {
                SharedPreferences p = prefs(app);
                int asked = p.getInt(KEY_ASKED, 0);
                if (asked < Integer.MAX_VALUE) asked++;
                p.edit().putInt(KEY_ASKED, asked).commit();
                long delay = PushLink.retryDelayMs(asked);
                if (delay < 0) {
                    Log.i(TAG, "relay state unknown: gave up after " + asked + " asks");
                    return;
                }
                AlarmManager am = app.getSystemService(AlarmManager.class);
                if (am == null) {
                    Log.w(TAG, "relay state unknown: no alarm service, not asking again");
                    return;
                }
                am.set(AlarmManager.ELAPSED_REALTIME, SystemClock.elapsedRealtime() + delay, retryIntent(app));
                Log.i(TAG, "relay state unknown: asking again in " + (delay / 1000) + " s (ask " + (asked + 1) + ")");
            }
        }
    }

    private static final String TAG = PushReceiver.TAG;

    /** The one retry alarm's intent: explicit to this receiver, the retry action, no extra. */
    private static PendingIntent retryIntent(Context app) {
        Intent i = new Intent(app, StartReceiver.class).setAction(ACTION_RETRY);
        return PendingIntent.getBroadcast(app, RETRY_REQUEST, i,
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    /** The asked count back to 0, and the pending retry alarm, if any, cancelled. */
    private static void clearRetry(Context app) {
        prefs(app).edit().putInt(KEY_ASKED, 0).commit();
        AlarmManager am = app.getSystemService(AlarmManager.class);
        if (am != null) am.cancel(retryIntent(app));
    }

    private static SharedPreferences prefs(Context app) {
        return app.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    private static void register(Context app) {
        String token = PushReceiver.tokenForRegister(app);
        if (token == null) {
            Log.w(TAG, "register: the token was not kept");
            return;
        }
        PendingIntent pi = PendingIntent.getBroadcast(app, 0, new Intent().setPackage(app.getPackageName()),
                PendingIntent.FLAG_IMMUTABLE);
        Intent i = new Intent(PushReceiver.UP_REGISTER).setPackage(PushReceiver.DISTRIBUTOR)
                .putExtra(PushReceiver.UP_TOKEN, token)
                .putExtra(PushReceiver.UP_APPLICATION, app.getPackageName())
                .putExtra(PushReceiver.UP_PI, pi);
        app.sendBroadcast(i);
        Log.i(TAG, "register sent");
    }

    private static void unregister(Context app) {
        String token = PushReceiver.storedToken(app);
        if (token == null || token.isEmpty()) return;
        app.sendBroadcast(new Intent(PushReceiver.UP_UNREGISTER).setPackage(PushReceiver.DISTRIBUTOR)
                .putExtra(PushReceiver.UP_TOKEN, token));
        PushReceiver.forgetToken(app);
        Log.i(TAG, "unregister sent");
    }
}
