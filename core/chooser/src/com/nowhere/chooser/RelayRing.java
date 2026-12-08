package com.nowhere.chooser;

import android.content.Context;
import android.telecom.Call;

/**
 * NWP-20261128-67: the call relay's chooser hand-off on phone A (R4a, docs/call-relay.md 4.1). For every incoming call
 * user 0's NowhereInCallService adopts (the gate, owner mode, a cold-locked session's resume screen), offer() sends
 * RELAY-RING, and end() sends RELAY-RING-CANCEL once the call is answered here, ends, or is removed (core/agent/
 * relay_ring_verb.go, NWP-20261218-09). The request and the replies are RelayCalls' (pure, under javac in
 * core/vendor-common/bin/test-relay-calls-java.sh); this class only moves them on and off the daemon socket.
 *
 * The agent decides whether the call is relayed (docs/call-relay.md 8: the bindings, both switches, the flag, the
 * emergency window, another call, the pairings); the chooser states what only it sees: the call's SIM and number, the
 * front user, whether another call is up, and every emergencyExemption signal (8.5: an emergency callback rings only
 * phone A). Nothing here changes the call on phone A: the gate rings it, or not, by its visibility dial as before.
 *
 * Not handed off: a call that arrives while a roamed session is in front. The agent accepts RELAY-RING only from user
 * 0's chooser, and relaying from inside a session waits for convergence slice 8 (docs/call-relay.md 11, the agent's
 * relayRingVerbOwnSessionOK); until then such a call follows its native path, as today.
 *
 * Both requests run on their own threads, never Telecom's: the ring blocks on the daemon's pushes, and the emergency
 * check can ask the daemon (EmergencyWindow.ASK_CAP_MS). A cancel that is due before the ring's reply arrives is sent
 * as soon as the reply brings the call id. One log line per request: its fixed class and counts, never the number,
 * the SIM, a label or an id.
 *
 * NWP-20261223-04 (call relay R5a, phone A's carrier leg): callId() reads the ring's call id once its reply arrived,
 * and an optional IdListener hears it on the ring thread, only when end() had not run. That decision is taken under
 * the lock that stores the id, so the listener never fires for a ring end() came before. NowhereInCallService uses it
 * to hold the call in RelayCarrierHost under that id; nothing here answers the call.
 */
final class RelayRing {
    /** Hears the ring's call id, on the ring thread, when the reply brings one and end() had not run. */
    interface IdListener {
        void onCallId(String callId);
    }

    private final Context app;
    private final IdListener onId;   // may be null
    private String callId;   // the ring's call id once its reply arrived; guarded by this
    private boolean ended;    // end() ran; guarded by this

    private RelayRing(Context app, IdListener onId) {
        this.app = app;
        this.onId = onId;
    }

    /** Offer one adopted incoming call to the relay. otherCallUp: phone A had another call up when this one came.
     *  onId (may be null) hears the ring's call id (IdListener). */
    static RelayRing offer(Context app, Call call, int frontUser, boolean otherCallUp, IdListener onId) {
        final RelayRing r = new RelayRing(app, onId);
        final Call.Details d = call.getDetails();
        Thread t = new Thread(() -> r.ring(d, frontUser, otherCallUp), "nowhere-relay-ring");
        t.setDaemon(true);
        t.start();
        return r;
    }

    private void ring(Call.Details d, int frontUser, boolean otherCallUp) {
        String frame;
        try {
            int[] subOut = { android.telephony.SubscriptionManager.INVALID_SUBSCRIPTION_ID };
            String iccid = NowhereInCallService.resolveSubIccid(app, d, subOut);
            boolean emergency = NowhereCallControlService.emergencyExemption(app, d) != null;
            frame = RelayCalls.ringFrame(iccid, NowhereInCallService.numberOf(d), frontUser, otherCallUp, emergency);
        } catch (Throwable t) {
            frame = null;
        }
        if (frame == null) {
            android.util.Log.i("NowhereChooser", "relay ring: not offered (the call's SIM did not resolve)");
            return;
        }
        String reply = "";
        try { reply = DaemonSocket.roundTrip(frame, DaemonReadCap.forRequest(frame)); } catch (Throwable ignore) {}
        RelayCalls.Ring got = RelayCalls.ringReply(reply);
        android.util.Log.i("NowhereChooser", "relay ring: " + RelayCalls.logWords(got));
        if (got.callId == null) return;
        boolean cancelNow;
        synchronized (this) {
            callId = got.callId;
            cancelNow = ended;
        }
        if (cancelNow) cancel(got.callId);
        else if (onId != null) onId.onCallId(got.callId);
    }

    /** The ring's call id, or null until its reply brought one. */
    synchronized String callId() {
        return callId;
    }

    /** The call was answered on phone A, ended, or was removed: cancel its ring, once. Safe from any thread, and
     *  before the ring's reply has arrived (the cancel then follows the reply). */
    void end() {
        String id;
        synchronized (this) {
            if (ended) return;
            ended = true;
            id = callId;
        }
        if (id != null) cancel(id);
    }

    private static void cancel(final String id) {
        Thread t = new Thread(() -> {
            String frame = RelayCalls.cancelFrame(id);
            if (frame == null) return;
            String reply = "";
            try { reply = DaemonSocket.roundTrip(frame, DaemonReadCap.forRequest(frame)); } catch (Throwable ignore) {}
            android.util.Log.i("NowhereChooser", "relay ring cancel: " + RelayCalls.logWords(RelayCalls.cancelReply(reply)));
        }, "nowhere-relay-cancel");
        t.setDaemon(true);
        t.start();
    }

    /** Whether a call state ends the ring: answered here (ACTIVE) or on its way out (DISCONNECTING, DISCONNECTED). */
    static boolean endsRing(int state) {
        return state == Call.STATE_ACTIVE || state == Call.STATE_DISCONNECTING || state == Call.STATE_DISCONNECTED;
    }
}
