package com.nowhere.chooser;

import android.app.Service;
import android.content.Intent;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import android.os.RemoteException;
import android.telecom.Call;
import android.telecom.VideoProfile;
import android.util.Log;

import java.util.HashMap;
import java.util.Iterator;
import java.util.Map;

/**
 * NWP-20261223-04 (call relay R5a, phone A's carrier leg, docs/call-relay.md 6.1, 5.1, 5.4, 6.4): the chooser stays
 * the only device owner and the only holder of the Telecom Call. The relay app controls an adopted incoming call
 * through this service, over the RELAY signature permission (RelayHandoffReceiver's), with the wire of
 * RelayCarrierWire.
 *
 * The registry maps a ring's call id to its Call. Only NowhereInCallService writes it: register() when RelayRing's
 * reply brings the call id, unregister() at onCallRemoved. Every registry read and write, every message and every Call
 * operation runs on the main looper.
 *
 * One client per call. The first valid message claims the call for the Messenger in its replyTo: the host links to
 * that binder's death, sends the current STATE, then does what the message asks. A message from another Messenger, an
 * unknown code, a digit outside 0-9 * # A-D or a missing replyTo does nothing. An unknown call id gets STATE ENDED.
 * Nothing here answers on its own: the host answers only when the relay app sends MSG_ANSWER, and the relay app sends
 * it only after a phone B accepted (5.1).
 *
 * When the relay app dies after it answered, and the call has not ended, the host hangs the call up (6.4): the audio
 * mode's death handler restores the mode, and a relayed call still up would play the far end into phone A's room.
 *
 * In any user but user 0, onBind returns null: the carrier call exists only at the gate's chooser. Log lines are fixed
 * words; never a number, a SIM, a call id or a digit.
 */
public final class RelayCarrierHost extends Service {
    private static final String TAG = "NowhereChooser";
    private static final Handler MAIN = new Handler(Looper.getMainLooper());

    /** One adopted call, its client and its callback. Main looper only. */
    private static final class Entry {
        final Call call;
        Call.Callback states;
        Messenger client;
        IBinder.DeathRecipient death;
        boolean answeredForRelay;

        Entry(Call call) {
            this.call = call;
        }
    }

    /** The ring's call id -> its adopted call. Main looper only; written only by register / unregister. */
    private static final Map<String, Entry> REGISTRY = new HashMap<>();

    /** NowhereInCallService, on the main looper, when RelayRing's reply brought the ring's call id. */
    static void register(String callId, Call call) {
        if (Looper.myLooper() != Looper.getMainLooper()) return;
        if (!RelayCalls.isId(callId) || call == null || REGISTRY.containsKey(callId)) return;
        final Entry e = new Entry(call);
        e.states = new Call.Callback() {
            @Override public void onStateChanged(Call c, int state) {
                if (e.client != null) send(e.client, wire(state));
            }
        };
        call.registerCallback(e.states, MAIN);
        REGISTRY.put(callId, e);
    }

    /** NowhereInCallService, on the main looper, at onCallRemoved: the call is gone. A client still bound gets STATE
     *  ENDED, as Telecom does not always report DISCONNECTED before it removes a call. */
    static void unregister(Call call) {
        if (Looper.myLooper() != Looper.getMainLooper() || call == null) return;
        Iterator<Map.Entry<String, Entry>> it = REGISTRY.entrySet().iterator();
        while (it.hasNext()) {
            Entry e = it.next().getValue();
            if (e.call != call) continue;
            it.remove();
            try { call.unregisterCallback(e.states); } catch (Throwable ignore) {}
            if (e.client != null) {
                send(e.client, RelayCarrierWire.STATE_ENDED);
                try { e.client.getBinder().unlinkToDeath(e.death, 0); } catch (Throwable ignore) {}
                e.client = null;
                e.death = null;
            }
        }
    }

    @Override public IBinder onBind(Intent intent) {
        if (!android.os.Process.myUserHandle().equals(
                android.os.UserHandle.getUserHandleForUid(android.os.Process.SYSTEM_UID))) {
            Log.i(TAG, "relay carrier: refused outside user 0 (NWP-20261223-04)");
            return null;
        }
        final String id = intent == null ? null : intent.getStringExtra(RelayCarrierWire.EXTRA_CALL);
        if (!RelayCalls.isId(id)) return null;
        // One Messenger per bind, bound to this call id: the client sets a data URI per call, so Android does not
        // hand one call's binder to another call's bind.
        return new Messenger(new Handler(Looper.getMainLooper(), m -> {
            handle(id, m);
            return true;
        })).getBinder();
    }

    /** One client message, on the main looper. */
    private static void handle(String id, Message m) {
        final Messenger from = m.replyTo;
        final int what = m.what;
        final int arg = m.arg1;
        if (from == null) return;
        if (what != RelayCarrierWire.MSG_ANSWER && what != RelayCarrierWire.MSG_HANGUP
                && what != RelayCarrierWire.MSG_DTMF && what != RelayCarrierWire.MSG_DTMF_STOP) return;
        if (what == RelayCarrierWire.MSG_DTMF && !RelayCarrierWire.digitArgOk(arg)) return;
        final Entry e = REGISTRY.get(id);
        if (e == null) {
            send(from, RelayCarrierWire.STATE_ENDED);
            return;
        }
        if (e.client == null) {
            if (!claim(id, e, from)) return;
            send(from, wire(e.call.getState()));
        } else if (!e.client.equals(from)) {
            Log.i(TAG, "relay carrier: a second client refused (NWP-20261223-04)");
            return;
        }
        try {
            if (what == RelayCarrierWire.MSG_ANSWER) {
                e.answeredForRelay = true;
                e.call.answer(VideoProfile.STATE_AUDIO_ONLY);
            } else if (what == RelayCarrierWire.MSG_HANGUP) {
                e.call.disconnect();
            } else if (what == RelayCarrierWire.MSG_DTMF) {
                e.call.playDtmfTone((char) arg);
            } else {
                e.call.stopDtmfTone();
            }
        } catch (Throwable t) {
            Log.w(TAG, "relay carrier: the call refused a request " + t.getClass().getName());
        }
    }

    /** Makes `from` the call's one client and links to its death. False (and no client) when the link fails: the
     *  client is already dead, so no Call operation follows. */
    private static boolean claim(final String id, final Entry e, final Messenger from) {
        final IBinder.DeathRecipient dr = () -> MAIN.post(() -> clientDied(id, e, from));
        try {
            from.getBinder().linkToDeath(dr, 0);
        } catch (RemoteException dead) {
            return false;
        }
        e.client = from;
        e.death = dr;
        Log.i(TAG, "relay carrier: client claimed a call (NWP-20261223-04)");
        return true;
    }

    /** The relay app died (posted from binderDied onto the main looper). Only the call's current client counts: a
     *  call that has left the registry, or has another client, is not touched. */
    private static void clientDied(String id, Entry e, Messenger from) {
        if (REGISTRY.get(id) != e || e.client == null || !e.client.equals(from)) return;
        e.client = null;
        e.death = null;
        if (RelayCarrierWire.hangUpOnClientDeath(e.answeredForRelay, wire(e.call.getState()))) {
            e.call.disconnect();
            Log.i(TAG, "relay carrier: client died after answering, call hung up (NWP-20261223-04)");
        } else {
            Log.i(TAG, "relay carrier: client died, call left as it was (NWP-20261223-04)");
        }
    }

    private static int wire(int state) {
        return RelayCarrierWire.wireState(state, Call.STATE_ACTIVE, Call.STATE_DISCONNECTED);
    }

    private static void send(Messenger to, int state) {
        try {
            to.send(Message.obtain(null, RelayCarrierWire.MSG_STATE, state, 0));
        } catch (Throwable ignore) {
            // The client is gone: its death recipient (if it claimed the call) handles it.
        }
    }
}
