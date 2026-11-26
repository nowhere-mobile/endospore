package com.nowhere.relay.ring;

import android.content.Context;
import android.os.Bundle;
import android.telecom.Connection;
import android.telecom.ConnectionRequest;
import android.telecom.DisconnectCause;
import android.telecom.TelecomManager;

import java.lang.reflect.Field;
import java.util.Map;

/**
 * NWP-20261217-13: the Telecom extras round trip of RelayConnectionService.java, compiled UNCHANGED against the
 * stand-ins in stubs/ (stubs/README). ring() hands Telecom its extras; Telecom passes that same bundle to
 * onCreateIncomingConnection (or onCreateIncomingConnectionFailed) as ConnectionRequest.getExtras(). Each assertion
 * prints its name; a failing one prints "FAIL <name>: ..." and the run exits 1.
 */
public final class ExtrasRoundTripCases {

    static int failed = 0, passed = 0;

    static void check(String name, boolean ok, String detail) {
        if (ok) { passed++; System.out.println("ok   " + name); }
        else { failed++; System.out.println("FAIL " + name + ": " + detail); }
    }

    static int pending() throws Exception {
        Field f = RelayConnectionService.class.getDeclaredField("PENDING");
        f.setAccessible(true);
        return ((Map<?, ?>) f.get(null)).size();
    }

    /** True when no value in {@code b} (or a bundle inside it) holds any of {@code words}. */
    static boolean holdsNone(Bundle b, String... words) {
        for (String k : b.keySet()) {
            Object v = b.get(k);
            if (v instanceof Bundle) { if (!holdsNone((Bundle) v, words)) return false; continue; }
            String s = String.valueOf(v) + " " + k;
            for (String w : words) if (s.contains(w)) return false;
        }
        return true;
    }

    public static void main(String[] args) throws Exception {
        TelecomManager tm = new TelecomManager();
        Context.telecom = tm;
        Context ctx = new Context();
        RelayConnectionService svc = new RelayConnectionService();

        // ExtrasRoundTrip: the bundle ring() gives Telecom, passed through, yields the ringing RelayConnection.
        {
            RelayConnectionService.ring(ctx, "call-a1", "+15550100", "Work SIM");
            Bundle extras = tm.lastExtras;
            check("ExtrasRoundTrip.telecomAsked", tm.calls == 1 && extras != null && tm.lastAccount != null,
                    "addNewIncomingCall calls=" + tm.calls);
            Connection c = svc.onCreateIncomingConnection(tm.lastAccount, new ConnectionRequest(tm.lastAccount, extras));
            check("ExtrasRoundTrip", c instanceof RelayConnection
                    && "call-a1".equals(((RelayConnection) c).callId)
                    && "+15550100".equals(((RelayConnection) c).number)
                    && "Work SIM".equals(((RelayConnection) c).label)
                    && RelayConnectionService.current() == c,
                    "onCreateIncomingConnection returned " + (c == null ? "null" : c.getClass().getSimpleName()
                            + (c instanceof Connection.Failed ? " cause " + ((Connection.Failed) c).cause.code : "")));
            check("ExtrasRoundTrip.pendingTaken", pending() == 0, "pending entries " + pending());
            check("ExtrasHoldNoCallData", extras != null && holdsNone(extras, "call-a1", "+15550100", "Work SIM"),
                    "the extras Telecom sees hold the call id, number or label");
            RelayConnectionService.cancel("call-a1");
            check("ExtrasRoundTrip.cancelEnds", c instanceof RelayConnection
                    && ((RelayConnection) c).endCode == DisconnectCause.CANCELED
                    && RelayConnectionService.current() == null
                    && RelayConnectionService.RACE.stateOf("call-a1") == RingRace.State.CANCELLED,
                    "after cancel: state " + RelayConnectionService.RACE.stateOf("call-a1"));
        }
        // ExtrasRoundTrip.failed: Telecom refuses the connection; the failure callback frees the ring.
        {
            RelayConnectionService.ring(ctx, "call-b2", "+15550101", "Home SIM");
            Bundle extras = tm.lastExtras;
            check("ExtrasRoundTrip.failed.ringing", RelayConnectionService.RACE.stateOf("call-b2") == RingRace.State.RINGING
                    && pending() == 1, "state " + RelayConnectionService.RACE.stateOf("call-b2") + " pending " + pending());
            svc.onCreateIncomingConnectionFailed(tm.lastAccount, new ConnectionRequest(tm.lastAccount, extras));
            check("ExtrasRoundTrip.failed", pending() == 0
                    && RelayConnectionService.RACE.stateOf("call-b2") == RingRace.State.ENDED
                    && !RelayConnectionService.RACE.busy(),
                    "after the failure callback: state " + RelayConnectionService.RACE.stateOf("call-b2")
                            + " busy " + RelayConnectionService.RACE.busy() + " pending " + pending());
            int before = tm.calls;
            RelayConnectionService.ring(ctx, "call-c3", "+15550102", "Home SIM");
            check("ExtrasRoundTrip.failed.nextRings", tm.calls == before + 1
                    && RelayConnectionService.RACE.stateOf("call-c3") == RingRace.State.RINGING,
                    "the next call did not ring: calls " + tm.calls + " state " + RelayConnectionService.RACE.stateOf("call-c3"));
            svc.onCreateIncomingConnectionFailed(tm.lastAccount, new ConnectionRequest(tm.lastAccount, tm.lastExtras));
        }
        // RingRefused: addNewIncomingCall throws; nothing stays pending and the race is free.
        {
            tm.refuse = true;
            RelayConnectionService.ring(ctx, "call-d4", "+15550103", "Home SIM");
            tm.refuse = false;
            check("RingRefused", pending() == 0 && !RelayConnectionService.RACE.busy(),
                    "pending " + pending() + " busy " + RelayConnectionService.RACE.busy());
        }
        // NoTokenFails: a request with no token (or no extras) is a failed CANCELED connection, never a ring.
        {
            Connection c = svc.onCreateIncomingConnection(null, new ConnectionRequest(null, new Bundle()));
            Connection d = svc.onCreateIncomingConnection(null, new ConnectionRequest(null, null));
            check("NoTokenFails", c instanceof Connection.Failed && ((Connection.Failed) c).cause.code == DisconnectCause.CANCELED
                    && d instanceof Connection.Failed, "returned " + c + " and " + d);
        }

        System.out.println("extras round trip: " + passed + " passed, " + failed + " failed");
        System.exit(failed == 0 ? 0 : 1);
    }
}
