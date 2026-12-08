package com.nowhere.relay.ring;

import android.content.Context;
import android.os.SystemClock;
import android.telecom.Connection;
import android.telecom.ConnectionRequest;
import android.telecom.DisconnectCause;
import android.telecom.TelecomManager;

import com.nowhere.relay.call.MediaLink;
import com.nowhere.relay.call.PhoneBCall;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * NWP-20261221-03: the in-call doors of RelayConnectionService.java (R5a, phone B; docs/call-relay.md 5.4, 5.6, 6.5),
 * compiled UNCHANGED against the stand-ins in stubs/ with src/com/nowhere/relay/call UNCHANGED. A fake MediaDoor
 * hands the service a PhoneBCall over a recording MediaLink. Each assertion prints its name; a failing one prints
 * "FAIL <name>: ..." and the run exits 1.
 */
public final class InCallRoundTripCases {

    static int failed = 0, passed = 0;

    static void check(String name, boolean ok, String detail) {
        if (ok) { passed++; System.out.println("ok   " + name); }
        else { failed++; System.out.println("FAIL " + name + ": " + detail); }
    }

    /** Records every control, digit and close that PhoneBCall sends. */
    static final class RecordingLink implements MediaLink {
        final List<String> events = new ArrayList<>();
        boolean closed;
        public void send(byte[] frame) {}
        public void sendControl(Control control) { events.add(control.name()); }
        public void sendDtmf(char digit) { events.add("DTMF " + digit); }
        public void sendEnded(PhoneBCall.EndReason reason) { events.add("ENDED " + reason); }
        public void close() { closed = true; }
        int count(String e) { int n = 0; for (String x : events) if (x.equals(e)) n++; return n; }
    }

    /** Opens one PhoneBCall per call id over a RecordingLink, and remembers both. */
    static final class FakeDoor implements RelayConnectionService.MediaDoor {
        final Map<String, PhoneBCall> calls = new HashMap<>();
        final Map<String, RecordingLink> links = new HashMap<>();
        int opened;
        public PhoneBCall open(String callId) {
            opened++;
            RecordingLink l = new RecordingLink();
            PhoneBCall c = new PhoneBCall(l, frame -> {}, () -> 0L, new byte[4]);
            links.put(callId, l);
            calls.put(callId, c);
            return c;
        }
    }

    /** Counts what phone B sends phone A through the rendezvous. */
    static final class CountingSignal implements RelayConnectionService.RingSignal {
        final Map<String, Integer> accepts = new HashMap<>(), ends = new HashMap<>();
        public void sendAccept(String callId) { accepts.merge(callId, 1, Integer::sum); }
        public void sendEnd(String callId) { ends.merge(callId, 1, Integer::sum); }
        int ends(String callId) { return ends.getOrDefault(callId, 0); }
    }

    static TelecomManager tm;
    static Context ctx;
    static RelayConnectionService svc;

    /** Rings {@code callId}, answers it here, and lets phone A confirm the win; returns the active connection. */
    static RelayConnection activeCall(String callId, long clock) {
        SystemClock.fixed = clock;
        RelayConnectionService.ring(ctx, callId, "+15550199", "Work SIM");
        Connection c = svc.onCreateIncomingConnection(tm.lastAccount, new ConnectionRequest(tm.lastAccount, tm.lastExtras));
        if (!(c instanceof RelayConnection)) throw new IllegalStateException("no ringing connection for a case");
        RelayConnection rc = (RelayConnection) c;
        RelayConnectionService.localAnswer(rc);
        RelayConnectionService.won(callId);
        return rc;
    }

    public static void main(String[] args) {
        tm = new TelecomManager();
        Context.telecom = tm;
        ctx = new Context();
        svc = new RelayConnectionService();
        CountingSignal sig = new CountingSignal();
        RelayConnectionService.setSignal(sig);
        FakeDoor door = new FakeDoor();
        RelayConnectionService.setMedia(door);

        // InCall.won: phone A confirms the win; the door opens one PhoneBCall and the service accepts it.
        {
            RelayConnection c = activeCall("call-e5", 5_000L);
            RecordingLink l = door.links.get("call-e5");
            check("InCall.won.active", c.active && RelayConnectionService.RACE.stateOf("call-e5") == RingRace.State.ACTIVE
                    && RelayConnectionService.current() == c, "active " + c.active
                    + " state " + RelayConnectionService.RACE.stateOf("call-e5"));
            check("InCall.won.accepted", door.opened == 1 && l != null && l.count("ACCEPTED") == 1
                    && door.calls.get("call-e5").state() == PhoneBCall.State.ACTIVE
                    && RelayConnectionService.inCallHasCall(),
                    "opened " + door.opened + " events " + (l == null ? null : l.events));
            check("InCall.won.since", RelayConnectionService.inCallSince() == 5_000L,
                    "inCallSince " + RelayConnectionService.inCallSince());
            SystemClock.fixed = 9_000L;
            RelayConnectionService.won("call-e5");
            check("InCall.won.once", door.opened == 1 && l.count("ACCEPTED") == 1
                    && RelayConnectionService.inCallSince() == 5_000L,
                    "after a second won: opened " + door.opened + " events " + l.events
                            + " since " + RelayConnectionService.inCallSince());

            RelayConnectionService.inCallMute(true);
            check("InCall.mute", l.count("MUTE") == 1 && RelayConnectionService.inCallMuted(), "events " + l.events);
            RelayConnectionService.inCallMute(false);
            check("InCall.unmute", l.count("UNMUTE") == 1 && !RelayConnectionService.inCallMuted(), "events " + l.events);
            RelayConnectionService.inCallKey('5');
            check("InCall.key", l.count("DTMF 5") == 1, "events " + l.events);

            RelayConnectionService.inCallHangUp();
            PhoneBCall call = door.calls.get("call-e5");
            check("InCall.hangUp.media", l.count("HANGUP") == 1 && l.closed
                    && call.state() == PhoneBCall.State.ENDED && call.reason() == PhoneBCall.EndReason.HUNG_UP,
                    "events " + l.events + " closed " + l.closed + " state " + call.state() + " reason " + call.reason());
            check("InCall.hangUp.sendEnd", sig.ends("call-e5") == 1 && c.endCode == DisconnectCause.LOCAL
                    && RelayConnectionService.current() == null,
                    "sendEnd " + sig.ends("call-e5") + " endCode " + c.endCode);
            check("InCall.hangUp.cleared", RelayConnectionService.inCallSince() == 0L
                    && !RelayConnectionService.inCallHasCall(),
                    "since " + RelayConnectionService.inCallSince() + " hasCall " + RelayConnectionService.inCallHasCall());
            int before = l.events.size();
            RelayConnectionService.inCallHangUp();
            RelayConnectionService.localDisconnect(c);
            check("InCall.hangUp.once", sig.ends("call-e5") == 1 && l.events.size() == before,
                    "after repeated hang-ups: sendEnd " + sig.ends("call-e5") + " events " + l.events);
        }
        // InCall.localDisconnect: Telecom's onDisconnect / onAbort path hangs the PhoneBCall up the same way.
        RelayConnection f6;
        {
            f6 = activeCall("call-f6", 6_000L);
            RecordingLink l = door.links.get("call-f6");
            RelayConnectionService.localDisconnect(f6);
            PhoneBCall call = door.calls.get("call-f6");
            check("InCall.localDisconnect", l.count("HANGUP") == 1 && l.closed
                    && call.state() == PhoneBCall.State.ENDED && call.reason() == PhoneBCall.EndReason.HUNG_UP
                    && sig.ends("call-f6") == 1 && f6.endCode == DisconnectCause.LOCAL,
                    "events " + l.events + " reason " + call.reason() + " sendEnd " + sig.ends("call-f6"));
        }
        // InCall.stale: an old connection's late end never touches the call that replaced it.
        {
            RelayConnection g7 = activeCall("call-g7", 7_000L);
            RecordingLink l = door.links.get("call-g7");
            RelayConnectionService.localDisconnect(f6);
            check("InCall.stale", RelayConnectionService.current() == g7
                    && RelayConnectionService.RACE.stateOf("call-g7") == RingRace.State.ACTIVE
                    && l.count("HANGUP") == 0 && !l.closed && sig.ends("call-g7") == 0 && sig.ends("call-f6") == 1
                    && RelayConnectionService.inCallSince() == 7_000L,
                    "state " + RelayConnectionService.RACE.stateOf("call-g7") + " events " + l.events);
            RelayConnectionService.ended("call-f6");
            check("InCall.ended.otherCall", RelayConnectionService.current() == g7 && g7.endCode == -1 && !l.closed,
                    "endCode " + g7.endCode + " closed " + l.closed);

            // InCall.ended: phone A says the call ended; it disconnects REMOTE, sends no end, and ends the media.
            RelayConnectionService.ended("call-g7");
            PhoneBCall call = door.calls.get("call-g7");
            check("InCall.ended", g7.endCode == DisconnectCause.REMOTE && RelayConnectionService.current() == null
                    && sig.ends("call-g7") == 0 && l.count("HANGUP") == 0,
                    "endCode " + g7.endCode + " sendEnd " + sig.ends("call-g7") + " events " + l.events);
            check("InCall.ended.media", call.state() == PhoneBCall.State.ENDED
                    && call.reason() == PhoneBCall.EndReason.FAR_END && l.closed
                    && !RelayConnectionService.inCallHasCall() && RelayConnectionService.inCallSince() == 0L,
                    "state " + call.state() + " reason " + call.reason() + " closed " + l.closed);
        }
        // InCall.ended.keepsReason: a PhoneBCall that R5b already ended (LOST) keeps its reason.
        {
            RelayConnection h8 = activeCall("call-h8", 8_000L);
            PhoneBCall call = door.calls.get("call-h8");
            call.onEnded(PhoneBCall.EndReason.LOST);
            RelayConnectionService.ended("call-h8");
            check("InCall.ended.keepsReason", h8.endCode == DisconnectCause.REMOTE
                    && call.reason() == PhoneBCall.EndReason.LOST && sig.ends("call-h8") == 0,
                    "endCode " + h8.endCode + " reason " + call.reason());
        }
        // InCall.noDoor: with no media door the win still activates; only Hang up acts.
        {
            RelayConnectionService.setMedia(null);
            int opened = door.opened;
            RelayConnection i9 = activeCall("call-i9", 9_500L);
            check("InCall.noDoor.active", i9.active && !RelayConnectionService.inCallHasCall()
                    && door.opened == opened && RelayConnectionService.inCallSince() == 9_500L,
                    "active " + i9.active + " hasCall " + RelayConnectionService.inCallHasCall());
            RelayConnectionService.inCallMute(true);
            RelayConnectionService.inCallKey('5');
            check("InCall.noDoor.controls", !RelayConnectionService.inCallMuted()
                    && RelayConnectionService.current() == i9, "muted " + RelayConnectionService.inCallMuted());
            RelayConnectionService.inCallHangUp();
            RelayConnectionService.inCallHangUp();
            check("InCall.noDoor.hangUp", sig.ends("call-i9") == 1 && i9.endCode == DisconnectCause.LOCAL
                    && RelayConnectionService.current() == null && RelayConnectionService.inCallSince() == 0L,
                    "sendEnd " + sig.ends("call-i9") + " endCode " + i9.endCode);
        }
        // InCall.doorFails: a door that throws leaves the call active without media.
        {
            RelayConnectionService.setMedia(callId -> { throw new IllegalStateException("no path"); });
            RelayConnection j0 = activeCall("call-j0", 10_000L);
            check("InCall.doorFails", j0.active && !RelayConnectionService.inCallHasCall()
                    && RelayConnectionService.RACE.stateOf("call-j0") == RingRace.State.ACTIVE,
                    "active " + j0.active + " hasCall " + RelayConnectionService.inCallHasCall());
            RelayConnectionService.inCallHangUp();
            RelayConnectionService.setMedia(null);
        }
        SystemClock.fixed = -1L;

        System.out.println("in-call round trip: " + passed + " passed, " + failed + " failed");
        System.exit(failed == 0 ? 0 : 1);
    }
}
