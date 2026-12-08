import com.nowhere.relay.call.MediaLink;
import com.nowhere.relay.call.PhoneACall;
import com.nowhere.relay.call.PhoneBCall;
import com.nowhere.relay.call.RelayMediaLink;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * The R5b media leg's Java side without the network (docs/call-relay.md 5.2-5.6; section 14 R5b), run by
 * core/relay/app/test-call-path-java.sh after CallPathCases, against the call package compiled unchanged. Two
 * RelayMediaLinks are joined by a FakeNative pair; a PhoneACall with FakeAudio and FakeCarrier and a PhoneBCall run
 * over them. The call path's lane is the case itself: it pumps each link before that phone's tick. Time is a FakeClock
 * moved 20 ms per tick: no case sleeps. Every frame and digit is synthetic.
 *
 * <p>Accept: phone B accepts, phone A's link is pumped (ACCEPTED), then phone A ticks; only then is the call taken as
 * ACTIVE. Event checks use counts and relative order, never a whole event list across a tick.
 *
 * <p>Each failed assertion prints "FAIL <CASE>: <what>"; the suite's --mutate run convicts a mutant by that name.
 */
public final class RelayMediaCases {
    static final int FRAME = 4;
    static final int TICK = 20;
    static final List<String> failed = new ArrayList<>();
    static int checks;

    static final class Rig {
        final List<String> ev = new ArrayList<>();
        final FakeClock clock = new FakeClock();
        final FakeCarrier carrier = new FakeCarrier(ev);
        final FakeAudio audio = new FakeAudio(ev, carrier);
        final FakeNative aN;
        final FakeNative bN;
        final RelayMediaLink aLink;
        final RelayMediaLink bLink;
        final List<byte[]> heard = new ArrayList<>();
        final PhoneACall a;
        final PhoneBCall b;

        Rig() {
            FakeNative[] p = FakeNative.pair();
            aN = p[0];
            bN = p[1];
            aLink = new RelayMediaLink(aN, FRAME);
            bLink = new RelayMediaLink(bN, FRAME);
            a = new PhoneACall(audio, carrier, aLink, clock);
            b = new PhoneBCall(bLink, f -> heard.add(f.clone()), clock, new byte[FRAME]);
            aLink.attach(a);
            bLink.attach(b);
        }

        /** Phone A's lane for one 20 ms interval: the clock moves, the link is pumped, then the tick. */
        void stepA() {
            clock.now += TICK;
            aLink.pump();
            a.tick();
        }

        /** One 20 ms interval on both phones, each lane pumping its link before its tick. */
        void step() {
            stepA();
            bLink.pump();
            b.tick();
        }

        /** Phone B accepts; phone A's next pump delivers ACCEPTED and its tick follows. */
        void acceptAndStart() {
            b.accept();
            step();
        }

        int count(String e) {
            int n = 0;
            for (String s : ev) if (s.equals(e)) n++;
            return n;
        }

        int indexFrom(int mark, String e) {
            for (int i = mark; i < ev.size(); i++) if (ev.get(i).equals(e)) return i;
            return -1;
        }

        boolean active() {
            return a.state() == PhoneACall.State.ACTIVE && b.state() == PhoneBCall.State.ACTIVE;
        }

        String states() {
            return "A " + a.state() + " reason " + a.reason() + ", B " + b.state() + " reason " + b.reason();
        }
    }

    static void check(String name, boolean ok, String what) {
        checks++;
        if (!ok) {
            failed.add(name);
            System.out.println("FAIL " + name + ": " + what);
        }
    }

    static byte[] f(int... v) {
        byte[] out = new byte[v.length];
        for (int i = 0; i < v.length; i++) out[i] = (byte) v[i];
        return out;
    }

    static boolean zero(byte[] x) {
        for (byte v : x) if (v != 0) return false;
        return true;
    }

    static byte[] last(List<byte[]> l) {
        return l.isEmpty() ? null : l.get(l.size() - 1);
    }

    static boolean throwsIse(Runnable r) {
        try {
            r.run();
            return false;
        } catch (IllegalStateException e) {
            return true;
        }
    }

    static boolean throwsIae(Runnable r) {
        try {
            r.run();
            return false;
        } catch (IllegalArgumentException e) {
            return true;
        }
    }

    // Each Control and every EndReason crosses with its fixed code (asserted as bytes, never through the decoder);
    // then a whole call runs over the link: accept, both directions of audio, mute, unmute, a digit, B's hang-up.
    static void controlRoundtrip() {
        Rig c = new Rig();
        Object[][] controls = {
            {MediaLink.Control.ACCEPTED, 1}, {MediaLink.Control.MUTE, 2},
            {MediaLink.Control.UNMUTE, 3}, {MediaLink.Control.HANGUP, 4}};
        for (Object[] w : controls) {
            c.bLink.sendControl((MediaLink.Control) w[0]);
            check("CONTROL_ROUNDTRIP", Arrays.equals(last(c.bN.sentData), f('C', (Integer) w[1])),
                w[0] + " was not sent as 'C' " + w[1] + ": " + Arrays.toString(last(c.bN.sentData)));
        }
        Object[][] reasons = {
            {PhoneBCall.EndReason.FAR_END, 1}, {PhoneBCall.EndReason.UNAVAILABLE, 2},
            {PhoneBCall.EndReason.LOST, 3}, {PhoneBCall.EndReason.HUNG_UP, 4}};
        for (Object[] w : reasons) {
            c.aLink.sendEnded((PhoneBCall.EndReason) w[0]);
            check("CONTROL_ROUNDTRIP", Arrays.equals(last(c.aN.sentData), f('E', (Integer) w[1])),
                "ENDED " + w[0] + " was not sent as 'E' " + w[1] + ": " + Arrays.toString(last(c.aN.sentData)));
        }
        c.bLink.sendDtmf('#');
        check("CONTROL_ROUNDTRIP", Arrays.equals(last(c.bN.sentData), f('D', '#')), "DTMF # was not sent as 'D' '#'");
        for (byte[] m : c.aN.sentData) check("CONTROL_ROUNDTRIP", m.length == 2, "a message was not 2 bytes");

        // Every EndReason reaches a fresh active phone B as itself.
        for (Object[] w : reasons) {
            Rig e = new Rig();
            e.acceptAndStart();
            e.aLink.sendEnded((PhoneBCall.EndReason) w[0]);
            check("CONTROL_ROUNDTRIP", e.b.state() == PhoneBCall.State.ACTIVE, "ENDED was delivered before a pump");
            e.bLink.pump();
            check("CONTROL_ROUNDTRIP", e.b.state() == PhoneBCall.State.ENDED && e.b.reason() == w[0],
                "ENDED " + w[0] + " crossed as " + e.b.reason());
        }

        // The whole call. ACCEPTED is only queued until phone A's lane pumps.
        Rig r = new Rig();
        r.b.accept();
        check("CONTROL_ROUNDTRIP", r.a.state() == PhoneACall.State.WAITING && r.count("answer") == 0,
            "ACCEPTED reached phone A without a pump: " + r.states());
        r.step();
        check("CONTROL_ROUNDTRIP", r.active(), "the accepted call is not ACTIVE on both phones: " + r.states());
        check("CONTROL_ROUNDTRIP", r.count("answer") == 1 && r.count("muteMic(true)") == 1,
            "phone A did not answer once with the microphone muted: " + r.ev);
        // LOCAL_LOOPBACK over this link.
        check("CONTROL_ROUNDTRIP", r.heard.isEmpty(), "a downlink frame from before ACTIVE reached phone B");
        byte[] down = f(1, 2, 3, -4);
        byte[] up = f(9, -8, 7, 6);
        r.audio.downlink(down);
        r.b.micFrame(up);
        r.step();
        check("CONTROL_ROUNDTRIP", r.heard.size() == 1 && Arrays.equals(r.heard.get(0), down),
            "phone A's downlink frame did not reach phone B unchanged");
        check("CONTROL_ROUNDTRIP", r.audio.injected.size() == 1 && Arrays.equals(r.audio.injected.get(0), up),
            "phone B's frame did not reach FakeAudio.inject unchanged");
        // Mute: phone A injects silence and not phone B's zero-filled frames; unmute carries the voice again.
        int injects = r.count("inject");
        int silences = r.count("injectSilence");
        r.b.setMuted(true);
        r.b.micFrame(f(5, 5, 5, 5));
        r.step();
        r.step();
        check("CONTROL_ROUNDTRIP", r.count("inject") == injects && r.count("injectSilence") >= silences + 2,
            "MUTE did not cross: phone A injected " + (r.count("inject") - injects) + " frame(s)");
        r.b.setMuted(false);
        r.step();
        r.b.micFrame(f(7, 7, 7, 7));
        r.step();
        // A zero-filled frame phone B sent while muted can still be queued when UNMUTE overtakes it (controls go
        // first); it is silence. Phone B's microphone frame from the muted time is never injected.
        int voice = 0;
        for (byte[] x : r.audio.injected) {
            if (!zero(x)) voice++;
            check("CONTROL_ROUNDTRIP", !Arrays.equals(x, f(5, 5, 5, 5)), "a muted microphone frame was injected");
        }
        check("CONTROL_ROUNDTRIP", voice == 2 && Arrays.equals(last(r.audio.injected), f(7, 7, 7, 7)),
            "UNMUTE did not cross: " + voice + " voice frame(s) injected");
        // A digit.
        r.b.keypad('5');
        check("CONTROL_ROUNDTRIP", r.count("playDtmf(5)") == 0, "the digit was played before a pump");
        r.step();
        int p = r.indexFrom(0, "playDtmf(5)");
        check("CONTROL_ROUNDTRIP", r.count("playDtmf(5)") == 1 && r.indexFrom(Math.max(p, 0), "stopDtmf") > p,
            "the digit was not played then stopped once");
        // Phone B hangs up: HANGUP crosses and phone A ends the call in the safe order.
        int mark = r.ev.size();
        r.b.hangUp();
        check("CONTROL_ROUNDTRIP", r.b.reason() == PhoneBCall.EndReason.HUNG_UP && r.bN.closeCalls == 1,
            "phone B did not end HUNG_UP and close its native side once: " + r.states());
        r.step();
        int s = r.indexFrom(mark, "stopAll");
        int h = r.indexFrom(mark, "hangUp");
        int m = r.indexFrom(mark, "restoreMode");
        int u = r.indexFrom(mark, "muteMic(false) legEnded=true");
        check("CONTROL_ROUNDTRIP", s >= 0 && h > s && m > h && u > m,
            "B's hang-up did not run stopAll, hangUp, restoreMode, muteMic(false): " + r.ev.subList(mark, r.ev.size()));
        check("CONTROL_ROUNDTRIP", r.a.state() == PhoneACall.State.ENDED && r.a.reason() == PhoneBCall.EndReason.HUNG_UP
            && r.aN.closeCalls == 1 && r.aLink.closed(), "phone A did not end HUNG_UP and close its link: " + r.states());
        check("CONTROL_ROUNDTRIP", !r.ev.contains("muteMic(false) legEnded=false"),
            "muteMic(false) was called before the carrier leg ended: " + r.ev);
        check("CONTROL_ROUNDTRIP", r.aLink.dropped() == 0 && r.bLink.dropped() == 0 && r.aLink.late() == 0,
            "a healthy call dropped or lated a message");
    }

    // An invalid digit sends nothing; an inbound 'D' with an invalid digit is dropped and counted.
    static void dtmfFilter() {
        Rig r = new Rig();
        r.acceptAndStart();
        int sent = r.bN.sentData.size();
        for (char ch : "xe +.,\u0000Á".toCharArray()) r.bLink.sendDtmf(ch);
        check("DTMF_FILTER", r.bN.sentData.size() == sent, "an invalid digit was sent");
        for (char ch : "0123456789*#ABCD".toCharArray()) {
            r.bLink.sendDtmf(ch);
            check("DTMF_FILTER", Arrays.equals(last(r.bN.sentData), f('D', ch)), "digit " + ch + " was not sent");
        }
        Rig q = new Rig();
        q.acceptAndStart();
        q.aN.arrive(false, f('D', 'x'));
        q.aN.arrive(false, f('D', 'a'));
        q.aN.arrive(false, f('D', 0xb5));
        q.step();
        check("DTMF_FILTER", q.aLink.dropped() == 3, "inbound invalid digits were not dropped: " + q.aLink.dropped());
        check("DTMF_FILTER", q.count("stopDtmf") == 0, "an inbound invalid digit reached the carrier: " + q.ev);
    }

    static void arriveQuietly(FakeNative n, byte[] msg) {
        try {
            n.arrive(false, msg);
        } catch (RuntimeException e) {
            check("MALFORMED_DROPPED", false, "a malformed message threw " + e.getClass().getSimpleName()
                + " into the native side");
        }
    }

    // A 1-byte, 3-byte, unknown-type and unknown-code message: none is delivered; dropped() counts 4.
    static void malformedDropped() {
        Rig r = new Rig();
        arriveQuietly(r.aN, f('C'));
        arriveQuietly(r.aN, f('C', 1, 0));
        arriveQuietly(r.aN, f('X', 1));
        arriveQuietly(r.aN, f('C', 9));
        r.stepA();
        r.stepA();
        check("MALFORMED_DROPPED", r.a.state() == PhoneACall.State.WAITING && r.count("answer") == 0,
            "a malformed message was delivered: " + r.states());
        check("MALFORMED_DROPPED", r.aLink.dropped() == 4, "dropped() is " + r.aLink.dropped() + ", want 4");
        check("MALFORMED_DROPPED", !r.aLink.closed(), "malformed messages closed the link");
        arriveQuietly(r.aN, null);
        arriveQuietly(r.aN, f('E', 0));
        arriveQuietly(r.aN, f('E', 5));
        check("MALFORMED_DROPPED", r.aLink.dropped() == 7, "null or an unknown ENDED code was not dropped");
        // A well-formed message for a side with no method for it is dropped at the pump, never delivered.
        Rig w = new Rig();
        w.acceptAndStart();
        w.aN.arrive(false, f('E', 1));
        w.bN.arrive(false, f('C', 4));
        w.bN.arrive(false, f('D', '5'));
        w.step();
        check("MALFORMED_DROPPED", w.active() && w.aLink.dropped() == 1 && w.bLink.dropped() == 2,
            "a control for the wrong side was not dropped and counted: " + w.states() + ", A " + w.aLink.dropped()
            + ", B " + w.bLink.dropped());
    }

    // A burst of 9 frames, then pumps: frames 5-9 delivered in order, one per pump; late() == 4.
    static void jitterBound() {
        Rig r = new Rig();
        r.acceptAndStart();
        r.bN.mode = FakeNative.Mode.HOLD;
        for (int i = 1; i <= 9; i++) r.b.micFrame(f(i, i, i, i));
        r.bN.release();
        check("JITTER_BOUND", r.aLink.late() == 4, "late() is " + r.aLink.late() + " after a burst of 9, want 4");
        int base = r.audio.injected.size();
        for (int i = 5; i <= 9; i++) {
            r.aLink.pump();
            int n = r.audio.injected.size() - base;
            check("JITTER_BOUND", n == i - 4, "pump " + (i - 4) + " delivered " + n + " frame(s) in all, want "
                + (i - 4));
            check("JITTER_BOUND", n > 0 && Arrays.equals(last(r.audio.injected), f(i, i, i, i)),
                "pump " + (i - 4) + " did not deliver frame " + i + ": " + Arrays.toString(last(r.audio.injected)));
        }
        r.aLink.pump();
        check("JITTER_BOUND", r.audio.injected.size() - base == 5, "a pump after the 5 held frames delivered one");
        check("JITTER_BOUND", RelayMediaLink.MAX_QUEUED_FRAMES == 5, "MAX_QUEUED_FRAMES is not 5 (100 ms)");
    }

    // A frame whose length is not frameBytes is dropped and counted.
    static void wrongSize() {
        Rig r = new Rig();
        r.acceptAndStart();
        r.aN.arrive(true, new byte[FRAME + 1]);
        r.step();
        check("WRONG_SIZE", r.audio.injected.isEmpty() && r.aLink.dropped() == 1,
            "a frame of frameBytes+1 was delivered or not counted: " + r.aLink.dropped());
        r.aN.arrive(true, null);
        r.aN.arrive(true, new byte[FRAME - 1]);
        r.aN.arrive(true, f(3, 3, 3, 3));
        r.step();
        check("WRONG_SIZE", r.audio.injected.size() == 1 && r.aLink.dropped() == 3,
            "a short or null frame was delivered, or a right-sized one was not");
    }

    // Arrays cross as copies: the caller's frame is not handed to the encoder, and a native buffer reused after
    // onPcm does not change the queued frame.
    static void copies() {
        Rig r = new Rig();
        r.acceptAndStart();
        byte[] mine = f(1, 1, 1, 1);
        r.bN.mode = FakeNative.Mode.DROP;
        r.bLink.send(mine);
        mine[0] = 9;
        check("COPIES", Arrays.equals(last(r.bN.sentPcm), f(1, 1, 1, 1)), "the encoder got the caller's array");
        byte[] buf = f(2, 2, 2, 2);
        r.aN.listener.onPcm(buf);
        buf[0] = 8;
        r.aLink.pump();
        check("COPIES", Arrays.equals(last(r.audio.injected), f(2, 2, 2, 2)), "a reused native buffer changed a frame");
    }

    // A control queued after a frame is delivered in the same pump, before the frame.
    static void controlBeforeAudio() {
        Rig r = new Rig();
        r.acceptAndStart();
        r.bN.mode = FakeNative.Mode.HOLD;
        r.b.micFrame(f(6, 6, 6, 6));
        r.b.setMuted(true);
        r.bN.release();
        int silences = r.count("injectSilence");
        r.aLink.pump();
        check("CONTROL_BEFORE_AUDIO", r.count("inject") == 0 && r.count("injectSilence") == silences + 1,
            "MUTE, queued after a frame, was not delivered before it in one pump: " + r.audio.injected.size());
        r.aLink.pump();
        check("CONTROL_BEFORE_AUDIO", r.count("inject") == 0, "the frame was kept for a later pump");
        // Phone B: a frame, then ENDED. ENDED goes first and the frame is never played.
        Rig s = new Rig();
        s.acceptAndStart();
        s.aN.mode = FakeNative.Mode.HOLD;
        s.audio.downlink(f(4, 4, 4, 4));
        s.aLink.sendEnded(PhoneBCall.EndReason.FAR_END);
        s.aN.release();
        s.bLink.pump();
        check("CONTROL_BEFORE_AUDIO", s.b.reason() == PhoneBCall.EndReason.FAR_END && s.heard.isEmpty(),
            "ENDED, queued after a frame, was not delivered first: " + s.states() + ", heard " + s.heard.size());
        // A control that ends the call inside the pump stops the delivery: the frame behind it is not delivered.
        Rig h = new Rig();
        h.acceptAndStart();
        h.bN.mode = FakeNative.Mode.HOLD;
        h.b.micFrame(f(5, 5, 5, 5));
        h.bLink.sendControl(MediaLink.Control.HANGUP);
        h.bN.release();
        h.aLink.pump();
        check("CONTROL_BEFORE_AUDIO", h.a.state() == PhoneACall.State.ENDED && h.count("inject") == 0
            && h.aLink.closed(), "a frame was delivered after HANGUP closed the link: " + h.states());
    }

    // The native side's threads only queue: nothing reaches a phone until its lane pumps.
    static void nativeThreads() {
        Rig r = new Rig();
        r.acceptAndStart();
        int silences = r.count("injectSilence");
        Thread t = new Thread(() -> {
            r.aN.arrive(false, f('C', 2));
            r.aN.arrive(true, f(3, 3, 3, 3));
        });
        t.start();
        try {
            t.join();
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
        check("NATIVE_THREADS", r.count("injectSilence") == silences && r.count("inject") == 0,
            "a native thread delivered to phone A without a pump");
        r.aLink.pump();
        check("NATIVE_THREADS", r.count("injectSilence") == silences + 1, "the lane's pump did not deliver MUTE");
    }

    // After onClosed every send throws and pump delivers nothing; phone A ends LOST at 15 s of ticks, and its
    // microphone stays muted until the carrier reports the leg ended.
    static void closedSendsThrow() {
        Rig r = new Rig();
        r.carrier.slowHangUp = true;
        r.acceptAndStart();
        check("CLOSED_SENDS_THROW", r.active(), "the call did not start: " + r.states());
        long base = r.clock.now;
        r.b.micFrame(f(1, 1, 1, 1));
        r.b.keypad('1');
        r.aN.pathGone();
        int pcm = r.aN.sentPcm.size();
        int data = r.aN.sentData.size();
        check("CLOSED_SENDS_THROW", throwsIse(() -> r.aLink.send(f(2, 2, 2, 2))), "send did not throw after onClosed");
        check("CLOSED_SENDS_THROW", throwsIse(() -> r.aLink.sendControl(MediaLink.Control.MUTE)),
            "sendControl did not throw after onClosed");
        check("CLOSED_SENDS_THROW", throwsIse(() -> r.aLink.sendDtmf('1')), "sendDtmf did not throw after onClosed");
        check("CLOSED_SENDS_THROW", throwsIse(() -> r.aLink.sendDtmf('x')),
            "sendDtmf of an invalid digit did not throw after onClosed");
        check("CLOSED_SENDS_THROW", throwsIse(() -> r.aLink.sendEnded(PhoneBCall.EndReason.LOST)),
            "sendEnded did not throw after onClosed");
        check("CLOSED_SENDS_THROW", r.aN.sentPcm.size() == pcm && r.aN.sentData.size() == data,
            "a send reached the native side after onClosed");
        r.aLink.pump();
        r.aN.arrive(true, f(3, 3, 3, 3));
        r.aN.arrive(false, f('D', '2'));
        r.aLink.pump();
        check("CLOSED_SENDS_THROW", r.count("inject") == 0 && r.count("playDtmf(1)") == 0 && r.count("playDtmf(2)") == 0,
            "pump delivered after onClosed: " + r.ev);
        int silences = r.count("injectSilence");
        while (r.clock.now - base < 14_980) {
            r.audio.downlink(f(4, 4, 4, 4));
            r.stepA();
        }
        check("CLOSED_SENDS_THROW", r.a.state() == PhoneACall.State.ACTIVE && r.carrier.up,
            "phone A ended before 15 s: " + r.states());
        check("CLOSED_SENDS_THROW", r.count("injectSilence") - silences == 749,
            "phone A did not inject silence on each tick of the gap: " + (r.count("injectSilence") - silences));
        r.stepA();
        check("CLOSED_SENDS_THROW", r.a.reason() == PhoneBCall.EndReason.LOST && r.count("hangUp") == 1,
            "phone A did not hang up LOST at 15 s: " + r.states());
        for (int i = 0; i < 10; i++) r.stepA();
        check("CLOSED_SENDS_THROW", r.a.state() == PhoneACall.State.STOPPING && r.count("muteMic(true)") == 1
            && r.count("muteMic(false) legEnded=false") == 0 && r.count("muteMic(false) legEnded=true") == 0
            && r.count("restoreMode") == 0, "the microphone or the mode came back with the leg up: " + r.states());
        r.carrier.disconnect();
        r.a.onCarrierEnded();
        int m = r.indexFrom(0, "restoreMode");
        int u = r.indexFrom(0, "muteMic(false) legEnded=true");
        check("CLOSED_SENDS_THROW", r.a.state() == PhoneACall.State.ENDED && m >= 0 && u > m,
            "the end did not complete once the carrier reported the leg ended: " + r.states());
        check("CLOSED_SENDS_THROW", r.aN.closeCalls == 1, "native close ran " + r.aN.closeCalls + " time(s), want 1");
    }

    // close() twice, and a native close that calls onClosed from inside: the native side is closed once.
    static void closeOnce() {
        FakeNative[] p = FakeNative.pair();
        p[0].closeNotifies = true;
        RelayMediaLink l = new RelayMediaLink(p[0], FRAME);
        l.close();
        l.close();
        check("CLOSE_ONCE", p[0].closeCalls == 1 && l.closed(), "close ran native close " + p[0].closeCalls + " times");
        check("CLOSE_ONCE", throwsIse(() -> l.send(new byte[FRAME])), "send did not throw after close");
        FakeNative[] q = FakeNative.pair();
        RelayMediaLink k = new RelayMediaLink(q[0], FRAME);
        q[0].pathGone();
        k.close();
        k.close();
        check("CLOSE_ONCE", q[0].closeCalls == 1, "close after onClosed ran native close " + q[0].closeCalls + " times");
    }

    // 65 controls without a pump close the link: a flood is a dead path. Malformed messages do not count. The flood is
    // seen inside a listener call, so the native close waits for the lane's next pump (NativeMedia's threading rule).
    static void floodCloses() {
        Rig r = new Rig();
        for (int i = 0; i < RelayMediaLink.MAX_QUEUED_CONTROLS; i++) {
            r.aN.arrive(false, f('C', 1));
            r.aN.arrive(false, f('C'));
        }
        check("FLOOD_CLOSES", !r.aLink.closed() && r.aN.closeCalls == 0 && r.aLink.dropped() == 64,
            "64 queued controls closed the link");
        try {
            r.aN.arrive(false, f('C', 1));
        } catch (RuntimeException e) {
            check("FLOOD_CLOSES", false, "the 65th control threw out of the listener: " + e);
        }
        check("FLOOD_CLOSES", r.aLink.closed(), "a 65th undelivered control did not close the link");
        check("FLOOD_CLOSES", r.aN.reentries == 0 && r.aN.closeCalls == 0,
            "the flood called the native side from its listener: " + r.aN.reentries + " reentries, "
                + r.aN.closeCalls + " closes");
        check("FLOOD_CLOSES", throwsIse(() -> r.aLink.sendEnded(PhoneBCall.EndReason.LOST)),
            "a send did not throw on a flooded link");
        r.stepA();
        check("FLOOD_CLOSES", r.aN.closeCalls == 1 && r.aN.reentries == 0,
            "the lane's pump did not close the native side once: " + r.aN.closeCalls + " closes");
        check("FLOOD_CLOSES", r.a.state() == PhoneACall.State.WAITING && r.count("answer") == 0,
            "a flooded link delivered its queue: " + r.states());
        r.aLink.close();
        r.stepA();
        check("FLOOD_CLOSES", r.aN.closeCalls == 1, "the native side closed " + r.aN.closeCalls + " times, want 1");
        check("FLOOD_CLOSES", RelayMediaLink.MAX_QUEUED_CONTROLS == 64, "the flood limit is not 64");
    }

    // One attach, once: a second attach throws, to either side. A pump before the attach keeps the queue.
    static void attachOnce() {
        Rig r = new Rig();
        check("ATTACH_ONCE", throwsIse(() -> r.aLink.attach(r.a)), "a second attach of phone A did not throw");
        check("ATTACH_ONCE", throwsIse(() -> r.aLink.attach(r.b)), "attaching phone B to phone A's link did not throw");
        check("ATTACH_ONCE", throwsIse(() -> r.bLink.attach(r.a)), "attaching phone A to phone B's link did not throw");
        check("ATTACH_ONCE", throwsIse(() -> r.bLink.attach(r.b)), "a second attach of phone B did not throw");
        check("ATTACH_ONCE", r.aN.setListenerCalls == 1 && r.bN.setListenerCalls == 1, "the listener was not set once");

        Rig q = new Rig();
        FakeNative[] p = FakeNative.pair();
        RelayMediaLink l = new RelayMediaLink(p[0], FRAME);
        check("ATTACH_ONCE", throwsIae(() -> l.attach((PhoneACall) null)), "a null attach did not throw");
        PhoneACall a = new PhoneACall(q.audio, q.carrier, l, q.clock);
        p[0].arrive(false, f('C', 1));
        l.pump();
        check("ATTACH_ONCE", q.count("answer") == 0, "a pump before the attach delivered");
        l.attach(a);
        l.pump();
        check("ATTACH_ONCE", q.count("answer") == 1, "the queue kept before the attach was not delivered after it");
        check("ATTACH_ONCE", throwsIae(() -> new RelayMediaLink(null, FRAME)), "a null native side was taken");
        check("ATTACH_ONCE", throwsIae(() -> new RelayMediaLink(new FakeNative(), 0)), "frameBytes 0 was taken");
    }

    public static void main(String[] args) {
        controlRoundtrip();
        dtmfFilter();
        malformedDropped();
        jitterBound();
        wrongSize();
        copies();
        controlBeforeAudio();
        nativeThreads();
        closedSendsThrow();
        closeOnce();
        floodCloses();
        attachOnce();
        if (!failed.isEmpty()) {
            System.out.println("FAILED " + failed.size() + " of " + checks + " relay media checks");
            System.exit(1);
        }
        System.out.println("PASS " + checks + " relay media checks");
    }
}
