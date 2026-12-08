package com.nowhere.relay.push;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.UserManager;
import android.util.Base64;
import android.util.Log;

import com.nowhere.relay.ring.RelayConnectionService;

/**
 * The relay app's UnifiedPush connector receiver (docs/call-relay.md 4.3; NWP-20261220-17). NowherePush sends it
 * NEW_ENDPOINT, MESSAGE, UNREGISTERED and REGISTRATION_FAILED, explicitly to this package. It is exported with no
 * sender permission because NowherePush holds none to require; the stored token is the guard: every broadcast whose
 * token is not the one StartReceiver registered with is dropped.
 *
 *   NEW_ENDPOINT  -> RELAY_ENDPOINT with that endpoint (PushLink.endpointOk first)
 *   UNREGISTERED  -> RELAY_ENDPOINT with "", and the token forgotten
 *   MESSAGE       -> RELAY_OPEN with the sealed ring (PushLink.messageOk first); its result through OpenReply:
 *                    RING -> RelayConnectionService.ring, CANCEL -> RelayConnectionService.cancel, NONE -> one log line
 *
 * Every hand-off is an ordered broadcast to the session chooser's RelayHandoffReceiver, guarded there by the
 * signature permission com.nowhere.chooser.permission.RELAY, in this app's own user. Log lines hold fixed classes and
 * counts only: never a token, an endpoint, a ring, a call id, a number or a label.
 */
public final class PushReceiver extends BroadcastReceiver {
    static final String TAG = "NowhereRelayPush";

    static final String CHOOSER = "com.nowhere.chooser";
    static final String HANDOFF = "com.nowhere.chooser.RelayHandoffReceiver";
    static final String ACTION_STATE = "com.nowhere.chooser.action.RELAY_STATE";
    static final String ACTION_OPEN = "com.nowhere.chooser.action.RELAY_OPEN";
    static final String ACTION_ENDPOINT = "com.nowhere.chooser.action.RELAY_ENDPOINT";
    static final String EXTRA_RING = "ring";
    static final String EXTRA_ENDPOINT = "endpoint";

    static final String DISTRIBUTOR = "com.nowhere.push";
    static final String UP_REGISTER = "org.unifiedpush.android.distributor.REGISTER";
    static final String UP_UNREGISTER = "org.unifiedpush.android.distributor.UNREGISTER";
    static final String UP_NEW_ENDPOINT = "org.unifiedpush.android.connector.NEW_ENDPOINT";
    static final String UP_MESSAGE = "org.unifiedpush.android.connector.MESSAGE";
    static final String UP_UNREGISTERED = "org.unifiedpush.android.connector.UNREGISTERED";
    static final String UP_REGISTRATION_FAILED = "org.unifiedpush.android.connector.REGISTRATION_FAILED";
    static final String UP_TOKEN = "token";
    static final String UP_ENDPOINT = "endpoint";
    static final String UP_BYTES = "bytesMessage";
    static final String UP_APPLICATION = "application";
    static final String UP_PI = "pi";

    private static final String PREFS = "relay_push";
    private static final String KEY_TOKEN = "token";

    /** The chooser's result data, on the main thread. */
    interface Result { void on(String data); }

    @Override
    public void onReceive(Context ctx, Intent intent) {
        if (inGateUser(ctx)) return;
        String action = intent.getAction();
        if (action == null) return;
        final Context app = ctx.getApplicationContext();
        final String stored = storedToken(app);
        final String token = intent.getStringExtra(UP_TOKEN);
        switch (action) {
            case UP_NEW_ENDPOINT: {
                String endpoint = intent.getStringExtra(UP_ENDPOINT);
                if (!PushLink.endpointOk(stored, token, endpoint)) {
                    Log.w(TAG, "new endpoint refused");
                    return;
                }
                handoff(app, new Intent(ACTION_ENDPOINT).setPackage(CHOOSER).putExtra(EXTRA_ENDPOINT, endpoint),
                        goAsync(), data -> Log.i(TAG, "endpoint handed to the chooser: " + endpointClass(data)));
                return;
            }
            case UP_UNREGISTERED: {
                if (!PushLink.tokenMatches(stored, token)) {
                    Log.w(TAG, "unregistered refused");
                    return;
                }
                forgetToken(app);
                handoff(app, new Intent(ACTION_ENDPOINT).setPackage(CHOOSER).putExtra(EXTRA_ENDPOINT, ""),
                        goAsync(), data -> Log.i(TAG, "endpoint cleared at the chooser: " + endpointClass(data)));
                return;
            }
            case UP_MESSAGE: {
                byte[] bytes = intent.getByteArrayExtra(UP_BYTES);
                if (!PushLink.messageOk(stored, token, bytes)) {
                    Log.w(TAG, "message refused");
                    return;
                }
                String ring = Base64.encodeToString(bytes, Base64.NO_WRAP);
                handoff(app, new Intent(ACTION_OPEN).setPackage(CHOOSER).putExtra(EXTRA_RING, ring),
                        goAsync(), data -> opened(app, data));
                return;
            }
            case UP_REGISTRATION_FAILED:
                if (PushLink.tokenMatches(stored, token)) Log.w(TAG, "registration failed");
                return;
            default:
                return;
        }
    }

    /** RELAY_OPEN's result: ring or cancel through RelayConnectionService, else one fixed line. */
    static void opened(Context app, String data) {
        OpenReply r = OpenReply.parse(data);
        switch (r.kind) {
            case RING:
                RelayConnectionService.ring(app, r.callId, r.number, r.label);
                return;
            case CANCEL:
                RelayConnectionService.cancel(r.callId);
                return;
            default:
                Log.i(TAG, "ring not opened");
        }
    }

    private static String endpointClass(String data) {
        return "ok".equals(data) ? "ok" : "bad".equals(data) ? "bad" : "no answer";
    }

    // ===== shared with StartReceiver =====

    /**
     * Sends {@code i} (its action and package already set) to the chooser's RelayHandoffReceiver as an ordered
     * broadcast in this user, and gives {@code r} the result data ({@code null} when nobody answered). The receiver
     * has no intent filter, so the component is named; {@code pr} is finished after {@code r}.
     */
    static void handoff(Context app, Intent i, BroadcastReceiver.PendingResult pr, Result r) {
        i.setComponent(new ComponentName(CHOOSER, HANDOFF));
        i.addFlags(Intent.FLAG_RECEIVER_FOREGROUND);
        BroadcastReceiver done = new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent x) {
                try {
                    r.on(getResultData());
                } finally {
                    if (pr != null) pr.finish();
                }
            }
        };
        try {
            app.sendOrderedBroadcast(i, null, done, null, Activity.RESULT_OK, null, null);
        } catch (RuntimeException e) {
            Log.w(TAG, "hand-off not sent: " + e.getClass().getSimpleName());
            if (pr != null) pr.finish();
        }
    }

    /** User 0 is phone A at the gate: the relay app there neither registers nor rings. Fails closed. */
    static boolean inGateUser(Context ctx) {
        UserManager um = ctx.getSystemService(UserManager.class);
        return um == null || um.isSystemUser();
    }

    static String storedToken(Context app) {
        return prefs(app).getString(KEY_TOKEN, null);
    }

    /** The stored token, minted and kept first when there is none: a re-register returns the same endpoint. */
    static String tokenForRegister(Context app) {
        String t = storedToken(app);
        if (t != null && !t.isEmpty()) return t;
        t = PushLink.mintToken();
        return prefs(app).edit().putString(KEY_TOKEN, t).commit() ? t : null;
    }

    static void forgetToken(Context app) {
        prefs(app).edit().remove(KEY_TOKEN).commit();
    }

    private static SharedPreferences prefs(Context app) {
        return app.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }
}
