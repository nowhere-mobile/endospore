package com.nowhere.relay.phonea;

import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.net.Uri;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import android.os.Process;
import android.os.UserHandle;
import android.util.Log;

import com.nowhere.relay.call.CarrierLeg;
import com.nowhere.relay.call.CarrierWire;

import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.Executor;

/**
 * NWP-20261223-04 (call relay R5a, phone A's carrier leg, docs/call-relay.md 6.1, 5.4, 6.4): the CarrierLeg of
 * phone A. The chooser stays the only holder of the Telecom Call; this leg asks the chooser's RelayCarrierHost, over
 * the RELAY signature permission, to answer, hang up and play DTMF, and keeps the state the host reports in a
 * CarrierWire.Leg.
 *
 * <p>The relay app on phone A runs in user 0, beside the gate's chooser; the constructor refuses any other user. It
 * binds com.nowhere.chooser/.RelayCarrierHost with the ring's call id in the extra "call", and a data URI per call so
 * that Android binds each call on its own. Construction and the bind send nothing: the first message is the one a
 * CarrierLeg method asks for (PhoneACall's answer, after a phone B accepted). Messages asked for before the bind
 * completes wait, in order. Every CarrierLeg method and every state change runs on the call path's lane, the Executor
 * given at construction; the host's replies arrive on a Handler that posts them onto that lane.
 *
 * <p>A failed bind, a failed send, a null binding, a dead binding or a disconnected service end the leg
 * (CarrierWire.Leg.endedOnDisconnect): the chooser hangs an answered call up when we die, and a leg whose host is gone
 * cannot be answered. An ended leg sends nothing more and releases its binding once. Log lines are fixed words; never a
 * number, a call id or a digit.
 */
public final class ChooserCarrierLeg implements CarrierLeg {
    private static final String TAG = "NowhereRelay";

    private final Context app;
    private final Executor lane;
    private final CarrierWire.Leg leg = new CarrierWire.Leg();   // the lane only
    private final List<Message> waiting = new ArrayList<>();      // the lane only: messages asked for before the bind
    private final Messenger replies;                              // held for the leg's life: the host's replyTo
    private Messenger host;                                       // the lane only
    private boolean released;                                     // the lane only

    private final ServiceConnection conn = new ServiceConnection() {
        @Override public void onServiceConnected(ComponentName name, IBinder binder) {
            lane.execute(() -> connected(binder));
        }

        @Override public void onServiceDisconnected(ComponentName name) {
            lane.execute(() -> lost());
        }

        @Override public void onBindingDied(ComponentName name) {
            lane.execute(() -> lost());
        }

        @Override public void onNullBinding(ComponentName name) {
            lane.execute(() -> lost());
        }
    };

    /**
     * Binds the chooser's host for one ring's call id. Called on the call path's lane, in user 0 only.
     *
     * @throws IllegalStateException outside user 0
     * @throws IllegalArgumentException when callId is not a ring's call id
     */
    public ChooserCarrierLeg(Context ctx, String callId, Executor lane) {
        if (!Process.myUserHandle().equals(UserHandle.getUserHandleForUid(Process.SYSTEM_UID))) {
            throw new IllegalStateException("the carrier leg runs only in user 0");
        }
        if (!CarrierWire.callIdOk(callId)) throw new IllegalArgumentException("not a ring's call id");
        this.app = ctx.getApplicationContext();
        this.lane = lane;
        this.replies = new Messenger(new Handler(Looper.getMainLooper(), m -> {
            if (m.what == CarrierWire.MSG_STATE) {
                final int state = m.arg1;
                lane.execute(() -> onState(state));
            }
            return true;
        }));
        Intent i = new Intent()
                .setClassName(CarrierWire.HOST_PACKAGE, CarrierWire.HOST_CLASS)
                .setData(Uri.fromParts("nowhere-relay-call", callId, null))
                .putExtra(CarrierWire.EXTRA_CALL, callId);
        boolean bound;
        try {
            bound = app.bindService(i, conn, Context.BIND_AUTO_CREATE);
        } catch (Throwable t) {
            bound = false;
        }
        if (!bound) lost();
    }

    @Override public void answer() {
        send(CarrierWire.MSG_ANSWER, 0);
    }

    @Override public void hangUp() {
        send(CarrierWire.MSG_HANGUP, 0);
    }

    @Override public void playDtmf(char digit) {
        if (!CarrierWire.digitOk(digit)) return;
        send(CarrierWire.MSG_DTMF, digit);
    }

    @Override public void stopDtmf() {
        send(CarrierWire.MSG_DTMF_STOP, 0);
    }

    @Override public boolean up() {
        return leg.up();
    }

    @Override public boolean ended() {
        return leg.ended();
    }

    private void send(int what, int arg) {
        if (released || leg.ended()) return;
        Message m = Message.obtain(null, what, arg, 0);
        m.replyTo = replies;
        if (host == null) {
            waiting.add(m);
            return;
        }
        deliver(m);
    }

    private void deliver(Message m) {
        try {
            host.send(m);
        } catch (Throwable t) {
            lost();
        }
    }

    private void connected(IBinder binder) {
        if (released) return;
        host = new Messenger(binder);
        List<Message> queued = new ArrayList<>(waiting);
        waiting.clear();
        for (Message m : queued) {
            if (released) return;
            deliver(m);
        }
    }

    private void onState(int state) {
        if (released) return;
        leg.onState(state);
        if (leg.ended()) release();
    }

    private void lost() {
        if (released) return;
        leg.endedOnDisconnect();
        Log.i(TAG, "carrier leg: the chooser's host is gone, the leg is ended (NWP-20261223-04)");
        release();
    }

    private void release() {
        if (released) return;
        released = true;
        waiting.clear();
        host = null;
        try {
            app.unbindService(conn);
        } catch (Throwable ignore) {
            // Not bound (the bind failed): nothing to release.
        }
    }
}
