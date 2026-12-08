package com.nowhere.relay.ring;

import android.content.Context;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.telecom.Connection;
import android.telecom.ConnectionRequest;
import android.telecom.ConnectionService;
import android.telecom.DisconnectCause;
import android.telecom.PhoneAccountHandle;
import android.telecom.TelecomManager;
import android.util.Log;

import com.nowhere.relay.call.PhoneBCall;

import java.util.HashMap;
import java.util.Map;
import java.util.UUID;

/**
 * Phone B's self-managed ConnectionService (docs/call-relay.md 5.1, 6.5; NWP-20261217-13). Exported only to Telecom
 * (the manifest guards it with BIND_TELECOM_CONNECTION_SERVICE). Every event runs on the main thread and goes through
 * one {@link RingRace}; this class does what each {@link RingRace.Step} says.
 *
 * Doors for later slices, none called yet: {@link #ring} (the push receiver), {@link #won}, {@link #taken} and
 * {@link #cancel} (the rendezvous), and {@link #setSignal} (the rendezvous's {@link RingSignal}). Without a
 * RingSignal a local Answer ends the ring locally: nothing is sent and nothing claims to be.
 *
 * <p>The in-call side (R5a, phone B; NWP-20261221-03): when phone A confirms the win, the call opens its
 * {@link PhoneBCall} through the {@link MediaDoor} R5b installs ({@link #setMedia}) and accepts it. With no door there
 * is no PhoneBCall: the call is still active, and only Hang up acts. {@link InCallActivity} calls {@link #inCallMute},
 * {@link #inCallKey} and {@link #inCallHangUp}; phone A's end of the call comes in through {@link #ended}.
 *
 * No log line here holds a number, a label, a call id or a digit: fixed text and states only. Call data lives in RAM
 * only.
 */
public final class RelayConnectionService extends ConnectionService {

    /** What phone B sends to phone A; the rendezvous slice implements it. */
    public interface RingSignal {
        /** This phone accepted {@code callId}; phone A decides whether it won. */
        void sendAccept(String callId);
        /** This phone hung up the active {@code callId}; phone A ends the carrier call (5.4). */
        void sendEnd(String callId);
    }

    /** Opens the media of an active call; R5b implements it. The service then calls {@link PhoneBCall#accept}. */
    public interface MediaDoor {
        /** The media of {@code callId}, or null when it cannot open. */
        PhoneBCall open(String callId);
    }

    static final String TAG = "NowhereRelay";
    /** The key of the opaque local token in the incoming-call extras; the token maps to the ring in RAM. */
    private static final String EXTRA_TOKEN = "com.nowhere.relay.ring.TOKEN";

    static final RingRace RACE = new RingRace(SystemClock::elapsedRealtime);
    private static final Handler MAIN = new Handler(Looper.getMainLooper());

    /** A ring that Telecom has not yet asked for: token -> its data. Main thread only. */
    private static final Map<String, Pending> PENDING = new HashMap<>();
    private static RingSignal sSignal;              // main thread only
    private static RelayConnection sCurrent;        // main thread only
    private static Runnable sScreenListener;        // main thread only: the ring or in-call screen's repaint
    private static MediaDoor sMedia;                // main thread only: null until R5b installs it
    private static PhoneBCall sCall;                // main thread only: the active call's media, or null
    private static long sActiveSince;               // main thread only: elapsedRealtime at ACTIVATE, 0 when none

    private static final class Pending {
        final String callId, number, label;
        Pending(String callId, String number, String label) { this.callId = callId; this.number = number; this.label = label; }
    }

    // ===== the doors for later slices =====

    /** The one door the push receiver calls: ring this phone for {@code callId}. */
    public static void ring(Context context, String callId, String number, String label) {
        final Context app = context.getApplicationContext();
        MAIN.post(() -> {
            RingRace.Step s = RACE.ring(callId);
            if (s.action != RingRace.Action.SHOW) {
                Log.i(TAG, "ring not shown: " + s.action);
                return;
            }
            String token = UUID.randomUUID().toString();
            PENDING.put(token, new Pending(callId, number, label));
            try {
                PhoneAccountHandle h = RelayPhoneAccount.register(app);
                TelecomManager tm = app.getSystemService(TelecomManager.class);
                if (tm == null) throw new IllegalStateException("no telecom");
                tm.addNewIncomingCall(h, incomingExtras(token));
            } catch (RuntimeException e) {
                PENDING.remove(token);
                RACE.release(callId);
                Log.w(TAG, "ring refused by telecom: " + e.getClass().getSimpleName());
            }
        });
    }

    /** Installs the rendezvous's signal door. */
    public static void setSignal(RingSignal signal) { MAIN.post(() -> sSignal = signal); }

    /** Installs R5b's media door; null removes it. */
    public static void setMedia(MediaDoor door) { MAIN.post(() -> sMedia = door); }

    /** Phone A confirms this phone won. */
    public static void won(String callId) { MAIN.post(() -> apply(callId, RACE.won(callId))); }

    /** Phone A says another phone won. */
    public static void taken(String callId) { MAIN.post(() -> apply(callId, RACE.taken(callId))); }

    /** The far end hung up, or phone A answered; before its ring, it is remembered (RingRace). */
    public static void cancel(String callId) { MAIN.post(() -> apply(callId, RACE.cancel(callId))); }

    /**
     * Phone A says the active call ended: the far end hung up, or the path is lost (5.4, 5.6). R5b calls it when the
     * PhoneBCall ends by FAR_END or LOST. Nothing is sent back to phone A.
     */
    public static void ended(String callId) { MAIN.post(() -> apply(callId, RACE.remoteEnd(callId))); }

    // ===== Telecom =====

    @Override
    public Connection onCreateIncomingConnection(PhoneAccountHandle account, ConnectionRequest request) {
        Pending p = takePending(request);
        if (p == null || RACE.stateOf(p.callId) != RingRace.State.RINGING) {
            Log.i(TAG, "incoming connection without a ringing call");
            return Connection.createFailedConnection(new DisconnectCause(DisconnectCause.CANCELED));
        }
        RelayConnection c = new RelayConnection(getApplicationContext(), p.callId, p.number, p.label);
        sCurrent = c;
        screenChanged();
        return c;
    }

    @Override
    public void onCreateIncomingConnectionFailed(PhoneAccountHandle account, ConnectionRequest request) {
        Pending p = takePending(request);
        if (p != null) RACE.release(p.callId);
        Log.w(TAG, "telecom refused the incoming connection");
    }

    /**
     * The extras {@link #ring} hands to {@code addNewIncomingCall}. Telecom passes this same bundle through as
     * {@code ConnectionRequest.getExtras()}, so the token sits at its top level, where {@link #takePending} reads it.
     * ({@code TelecomManager.EXTRA_INCOMING_CALL_EXTRAS} names the Intent extra Telecom itself wraps it in; nesting it
     * here a second time hid the token, and every ring became a failed connection.) The bundle holds only the token.
     */
    static Bundle incomingExtras(String token) {
        Bundle extras = new Bundle();
        extras.putString(EXTRA_TOKEN, token);
        return extras;
    }

    private static Pending takePending(ConnectionRequest request) {
        Bundle extras = request == null ? null : request.getExtras();
        String token = extras == null ? null : extras.getString(EXTRA_TOKEN);
        return token == null ? null : PENDING.remove(token);
    }

    // ===== the connection's and the screen's events (main thread) =====

    static RelayConnection current() { return sCurrent; }

    static void setScreenListener(Runnable r) { sScreenListener = r; }

    static void clearScreenListener(Runnable r) { if (sScreenListener == r) sScreenListener = null; }

    /** Answer, from Telecom or from the ring screen. */
    static void localAnswer(RelayConnection c) {
        RingSignal signal = sSignal;
        if (signal == null) {
            Log.w(TAG, "answer with no signal door installed");
            apply(c.callId, RACE.release(c.callId));
            return;
        }
        RingRace.Step s = RACE.localAccept(c.callId);
        if (s.signal != RingRace.Signal.ACCEPT) return;
        apply(c.callId, s);
        try {
            signal.sendAccept(c.callId);
        } catch (RuntimeException e) {
            Log.w(TAG, "accept not sent: " + e.getClass().getSimpleName());
            apply(c.callId, RACE.release(c.callId));
        }
    }

    /** Decline, from Telecom or from the ring screen: this phone stops ringing and sends nothing. */
    static void localDecline(RelayConnection c) { apply(c.callId, RACE.localDecline(c.callId)); }

    /**
     * Telecom asks the call to end (a headset button, a carrier call taking priority, ...), or the in-call screen's
     * Hang up. An active call's PhoneBCall hangs up first (it sends HANGUP and ends with HUNG_UP); then phone A is
     * told.
     */
    static void localDisconnect(RelayConnection c) {
        RingRace.State st = RACE.stateOf(c.callId);
        RingRace.Step s;
        if (st == RingRace.State.ACTIVE) {
            PhoneBCall call = sCall;
            if (call != null && c == sCurrent) call.hangUp();
            s = RACE.localHangup(c.callId);
        } else if (st == RingRace.State.RINGING) s = RACE.localDecline(c.callId);
        else s = RACE.release(c.callId);
        apply(c.callId, s);
        RingSignal signal = sSignal;
        if (s.signal == RingRace.Signal.END && signal != null) {
            try { signal.sendEnd(c.callId); }
            catch (RuntimeException e) { Log.w(TAG, "end not sent: " + e.getClass().getSimpleName()); }
        }
    }

    /** Does what {@code s} says to the connection of {@code callId}, if this phone holds one. */
    private static void apply(String callId, RingRace.Step s) {
        RelayConnection c = sCurrent;
        if (c == null || !c.callId.equals(callId)) {
            if (s.action != RingRace.Action.NONE) Log.i(TAG, "step without a connection: " + s.state);
            return;
        }
        switch (s.action) {
            case SEND_ACCEPT: c.acceptSent(); break;
            case ACTIVATE:
                c.activate();
                sActiveSince = SystemClock.elapsedRealtime();
                openCall(callId);
                break;
            case DISCONNECT:
                c.end(disconnectCode(s.cause));
                endCall();
                sActiveSince = 0L;
                sCurrent = null;
                break;
            default: return;
        }
        Log.i(TAG, "call " + s.state);
        screenChanged();
    }

    /** Opens and accepts the active call's PhoneBCall when R5b's door is installed; else there is none. */
    private static void openCall(String callId) {
        MediaDoor door = sMedia;
        if (door == null || sCall != null) return;
        PhoneBCall call;
        try {
            call = door.open(callId);
        } catch (RuntimeException e) {
            Log.w(TAG, "media not opened: " + e.getClass().getSimpleName());
            return;
        }
        if (call == null) { Log.w(TAG, "media not opened"); return; }
        sCall = call;
        call.accept();
    }

    /** The connection ended: a PhoneBCall that is still open ends with FAR_END and closes its link; it is cleared. */
    private static void endCall() {
        PhoneBCall call = sCall;
        sCall = null;
        if (call != null && call.state() != PhoneBCall.State.ENDED) call.onEnded(PhoneBCall.EndReason.FAR_END);
    }

    // ===== the in-call screen's entry points (main thread) =====

    /** True when the active call has its media, so Mute and Keypad act. */
    static boolean inCallHasCall() { return sCall != null; }

    /** True while the active call's media is muted. */
    static boolean inCallMuted() {
        PhoneBCall call = sCall;
        return call != null && call.muted();
    }

    /** elapsedRealtime when the current call went active; 0 when no call is active. */
    static long inCallSince() { return sActiveSince; }

    /** Mute (true) or unmute (false) the active call's microphone. */
    static void inCallMute(boolean mute) {
        PhoneBCall call = sCall;
        if (call != null) call.setMuted(mute);
    }

    /** One keypad key, sent to phone A as DTMF. */
    static void inCallKey(char key) {
        PhoneBCall call = sCall;
        if (call != null) call.keypad(key);
    }

    /** The in-call screen's Hang up: the same path as Telecom's disconnect. */
    static void inCallHangUp() {
        RelayConnection c = sCurrent;
        if (c != null) localDisconnect(c);
    }

    /** RingRace's cause -> Telecom's DisconnectCause code. */
    static int disconnectCode(RingRace.Cause cause) {
        switch (cause) {
            case ANSWERED_ELSEWHERE: return DisconnectCause.ANSWERED_ELSEWHERE;
            case CANCELED: return DisconnectCause.CANCELED;
            case REJECTED: return DisconnectCause.REJECTED;
            case LOCAL: return DisconnectCause.LOCAL;
            case REMOTE: return DisconnectCause.REMOTE;
            case ERROR: return DisconnectCause.ERROR;
            default: return DisconnectCause.UNKNOWN;
        }
    }

    private static void screenChanged() {
        Runnable r = sScreenListener;
        if (r != null) r.run();
    }

    /** The address Telecom shows for {@code number}; null when phone A sent none. */
    static Uri address(String number) {
        String n = number == null ? "" : number.trim();
        return n.isEmpty() ? null : Uri.fromParts("tel", n, null);
    }
}
