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

import com.nowhere.relay.ring.ChooserSignal;
import com.nowhere.relay.ring.RelayConnectionService;

/**
 * The relay app's UnifiedPush connector receiver (docs/call-relay.md 4.3; NWP-20261220-17). NowherePush sends it
 * NEW_ENDPOINT, MESSAGE, UNREGISTERED and REGISTRATION_FAILED, explicitly to this package. It is exported with no
 * sender permission because NowherePush holds none to require; the stored token is the guard: every broadcast whose
 * token is not the one StartReceiver registered with is dropped.
 *
 *   NEW_ENDPOINT  with SHARED (the registration's blob; docs/call-relay.md 6.2, NWP-20261207-23) -> RELAY_PUSH with
 *                 push = that blob and prior = the gateway token of the blob this app kept before, or "-" (PushLink
 *                 .blobOk first). Its result: the vault's kept blob (base64) -> when it differs, REGISTER again with
 *                 SHARED = kept, so this phone adopts the profile's address and NowherePush drops its own; "own" ->
 *                 UNREGISTER (the SIM's own phone does not listen); "bad" or nothing -> left as it is, the next
 *                 RELAY_STATE ask settles it
 *   NEW_ENDPOINT  without SHARED (an older NowherePush) -> RELAY_ENDPOINT with that endpoint (PushLink.endpointOk first)
 *   UNREGISTERED  -> the token forgotten; with a kept registration (the profile's address) it is forgotten too and
 *                 nothing is handed off, else RELAY_ENDPOINT with ""
 *   MESSAGE       -> RELAY_OPEN with the sealed ring (PushLink.messageOk first); its result through OpenReply:
 *                    RING -> RelayConnectionService.ring, CANCEL -> RelayConnectionService.cancel, NONE -> one log line
 *
 * Before its first ring is shown it installs one {@link ChooserSignal} (R5b; NWP-20261227-17): phone B's Answer hands
 * RELAY_ACCEPT and then RELAY_OUTCOME to the session chooser, and its Hang up hands RELAY_HANGUP, each with the call
 * id in the "call" extra. No media door is installed: that is the operator's JNI binding.
 *
 * Every hand-off is an ordered broadcast to the session chooser's RelayHandoffReceiver, guarded there by the
 * signature permission com.nowhere.chooser.permission.RELAY, in this app's own user. Log lines hold fixed classes and
 * counts only: never a token, a registration blob, an endpoint, a ring, a call id, a number or a label.
 */
public final class PushReceiver extends BroadcastReceiver {
    static final String TAG = "NowhereRelayPush";

    static final String CHOOSER = "com.nowhere.chooser";
    static final String HANDOFF = "com.nowhere.chooser.RelayHandoffReceiver";
    static final String ACTION_STATE = "com.nowhere.chooser.action.RELAY_STATE";
    static final String ACTION_OPEN = "com.nowhere.chooser.action.RELAY_OPEN";
    static final String ACTION_ENDPOINT = "com.nowhere.chooser.action.RELAY_ENDPOINT";
    static final String ACTION_ACCEPT = "com.nowhere.chooser.action.RELAY_ACCEPT";
    static final String ACTION_OUTCOME = "com.nowhere.chooser.action.RELAY_OUTCOME";
    static final String ACTION_HANGUP = "com.nowhere.chooser.action.RELAY_HANGUP";
    static final String EXTRA_RING = "ring";
    static final String EXTRA_CALL = "call";
    static final String EXTRA_ENDPOINT = "endpoint";
    static final String ACTION_PUSH = "com.nowhere.chooser.action.RELAY_PUSH";
    static final String EXTRA_PUSH = "push";
    static final String EXTRA_PRIOR = "prior";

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
    /** NowherePush's registration blob: on REGISTER the one to adopt, on NEW_ENDPOINT the registration's own. */
    static final String UP_SHARED = "com.nowhere.push.extra.SHARED";
    /** On REGISTER: mint a registration and hand its blob back in NEW_ENDPOINT's SHARED. */
    static final String UP_EXPORT = "com.nowhere.push.extra.EXPORT";

    private static final String PREFS = "relay_push";
    private static final String KEY_TOKEN = "token";
    private static final String KEY_BLOB = "blob";

    private static ChooserSignal sSignal;   // main thread only: installed once, before the first ring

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
                if (intent.hasExtra(UP_SHARED)) {
                    final String blob = intent.getStringExtra(UP_SHARED);
                    if (!PushLink.tokenMatches(stored, token) || !PushLink.blobOk(blob)) {
                        Log.w(TAG, "shared endpoint refused");
                        return;
                    }
                    String prior = PushLink.gatewayToken(keptBlob(app));
                    if (!keepBlob(app, blob)) {
                        Log.w(TAG, "shared endpoint not kept");
                        return;
                    }
                    handoff(app, new Intent(ACTION_PUSH).setPackage(CHOOSER).putExtra(EXTRA_PUSH, blob)
                            .putExtra(EXTRA_PRIOR, prior), goAsync(), data -> pushed(app, stored, blob, data));
                    return;
                }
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
                if (keptBlob(app) != null) {
                    forgetBlob(app);
                    Log.i(TAG, "unregistered: left the profile's address on this phone only");
                    return;
                }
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
                installSignal(app);
                RelayConnectionService.ring(app, r.callId, r.number, r.label);
                return;
            case CANCEL:
                RelayConnectionService.cancel(r.callId);
                return;
            default:
                Log.i(TAG, "ring not opened");
        }
    }

    /**
     * RELAY_PUSH's result for {@code blob}, handed in under the app token {@code sent}. A result that comes back after
     * the token changed (an "off" in between) is dropped, so it cannot restore a registration that was left.
     */
    static void pushed(Context app, String sent, String blob, String data) {
        if (!PushLink.tokenMatches(storedToken(app), sent)) {
            Log.i(TAG, "push answer dropped: the registration changed");
            return;
        }
        if ("own".equals(data)) {
            StartReceiver.unregister(app);
            Log.i(TAG, "push answer: own, this phone does not listen");
            return;
        }
        String kept = PushLink.decodeBlob(data);
        if (kept == null) {
            Log.i(TAG, "push answer: " + ("bad".equals(data) ? "bad" : data == null ? "no answer" : "unreadable"));
            return;
        }
        if (kept.equals(blob)) {
            Log.i(TAG, "push answer: kept");
            return;
        }
        StartReceiver.register(app, kept);
        Log.i(TAG, "push answer: adopting the profile's address");
    }

    /**
     * Installs the one ChooserSignal, on the main thread (the hand-off's result runs there). setSignal and ring both
     * post to the main thread in this order, so the signal is in place before the ring's Answer can be tapped.
     */
    static void installSignal(Context app) {
        if (sSignal != null) return;
        sSignal = new ChooserSignal(chooserHandoff(app), ChooserSignal.mainScheduler(), ChooserSignal.service());
        RelayConnectionService.setSignal(sSignal);
    }

    /** ChooserSignal's hand-off: the verb's action, explicit to the chooser, with the call id in the "call" extra. */
    static ChooserSignal.Handoff chooserHandoff(Context app) {
        return (verb, callId, reply) -> handoff(app,
                new Intent(actionOf(verb)).setPackage(CHOOSER).putExtra(EXTRA_CALL, callId), null, reply::on);
    }

    static String actionOf(ChooserSignal.Verb verb) {
        switch (verb) {
            case ACCEPT: return ACTION_ACCEPT;
            case OUTCOME: return ACTION_OUTCOME;
            default: return ACTION_HANGUP;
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

    /** The registration blob this app last adopted or handed in, or null. A stream credential: never logged. */
    static String keptBlob(Context app) {
        String b = prefs(app).getString(KEY_BLOB, null);
        return PushLink.blobOk(b) ? b : null;
    }

    static boolean keepBlob(Context app, String blob) {
        return PushLink.blobOk(blob) && prefs(app).edit().putString(KEY_BLOB, blob).commit();
    }

    static void forgetBlob(Context app) {
        prefs(app).edit().remove(KEY_BLOB).commit();
    }

    private static SharedPreferences prefs(Context app) {
        return app.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }
}
