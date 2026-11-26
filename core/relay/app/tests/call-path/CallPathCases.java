import com.nowhere.relay.call.LossRule;
import com.nowhere.relay.call.PhoneACall;
import com.nowhere.relay.call.PhoneBCall;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * The R5a call path without the network (docs/call-relay.md 5.4, 5.6, 6.4; section 14 R5a), run by
 * core/relay/app/test-call-path-java.sh against the call package compiled unchanged. A LoopbackLink joins a PhoneACall
 * and a PhoneBCall in one process; FakeAudio and FakeCarrier record every call in order in one list. Time is a
 * FakeClock moved 20 ms per tick: no case sleeps. Every frame and digit is synthetic.
 *
 * Each failed assertion prints "FAIL <CASE>: <what>"; the suite's --mutate run convicts a mutant by that name.
 */
public final class CallPathCases {
    static final int FRAME = 4;
    static final int TICK = 20;
    static final List<String> failed = new ArrayList<>();
    static final List<Rig> rigs = new ArrayList<>();
    static int checks;

    static final class Rig {
        final List<String> ev = new ArrayList<>();
        final FakeClock clock = new FakeClock();
        final FakeCarrier carrier = new FakeCarrier(ev);
        final FakeAudio audio = new FakeAudio(ev, carrier);
        final LoopbackLink link = new LoopbackLink();
        final List<byte[]> heard = new ArrayList<>();
        final PhoneACall a;
        final PhoneBCall b;

        Rig() {
            a = new PhoneACall(audio, carrier, link.aEnd, clock);
            b = new PhoneBCall(link.bEnd, f -> heard.add(f.clone()), clock, new byte[FRAME]);
            link.a = a;
            link.b = b;
            rigs.add(this);
        }

        /** One 20 ms interval: the clock moves, then phone A's and phone B's ticks. */
        void step() {
            clock.now += TICK;
            a.tick();
            b.tick();
        }

        int count(String e) {
            int n = 0;
            for (String s : ev) if (s.equals(e)) n++;
            return n;
        }

        List<String> since(int mark) {
            return new ArrayList<>(ev.subList(mark, ev.size()));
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

    // LOCAL LOOPBACK: frames from phone A's downlink arrive at phone B unchanged, and phone B's frames arrive at
    // FakeAudio.inject unchanged.
    static void localLoopback() {
        Rig r = new Rig();
        r.b.accept();
        check("LOCAL_LOOPBACK", r.active(), "the accepted call is not ACTIVE on both phones: " + r.states());
        check("LOCAL_LOOPBACK", r.heard.isEmpty(), "a downlink frame from before ACTIVE reached phone B");
        byte[] down = f(1, 2, 3, -4);
        byte[] up = f(9, -8, 7, 6);
        r.audio.downlink(down);
        r.b.micFrame(up);
        check("LOCAL_LOOPBACK", r.heard.size() == 1 && Arrays.equals(r.heard.get(0), down),
            "phone A's downlink frame did not reach phone B unchanged");
        check("LOCAL_LOOPBACK", r.audio.injected.size() == 1 && Arrays.equals(r.audio.injected.get(0), up),
            "phone B's frame did not reach FakeAudio.inject unchanged");
    }

    // The order on accept (6.4): answer, the mode, muteMic(true), then the downlink and the uplink.
    static void acceptOrder() {
        Rig r = new Rig();
        r.b.accept();
        List<String> want = Arrays.asList("answer", "setRedirectMode", "muteMic(true)", "startDownlink", "startUplink");
        check("ACCEPT_ORDER", r.ev.equals(want), "accept called " + r.ev + ", want " + want);
    }

    static void screeningFallback() {
        Rig r = new Rig();
        r.audio.redirectOk = false;
        r.b.accept();
        List<String> want = Arrays.asList("answer", "setRedirectMode", "setScreeningMode", "muteMic(true)",
            "startDownlink", "startUplink");
        check("SCREENING_FALLBACK", r.ev.equals(want), "redirect refused called " + r.ev + ", want " + want);
        check("SCREENING_FALLBACK", r.active(), "the screening call is not ACTIVE: " + r.states());
    }

    // Both modes refused: hang up at once, ENDED(UNAVAILABLE), no stream started, phone A's microphone untouched.
    static void modesRefused() {
        Rig r = new Rig();
        r.audio.redirectOk = false;
        r.audio.screeningOk = false;
        r.b.accept();
        List<String> want = Arrays.asList("answer", "setRedirectMode", "setScreeningMode", "hangUp");
        check("MODES_REFUSED", r.ev.equals(want), "both modes refused called " + r.ev + ", want " + want);
        check("MODES_REFUSED", !r.carrier.up, "the carrier call stayed up with no mode");
        check("MODES_REFUSED", r.b.state() == PhoneBCall.State.ENDED && r.b.reason() == PhoneBCall.EndReason.UNAVAILABLE,
            "phone B did not end UNAVAILABLE: " + r.states());
        check("MODES_REFUSED", r.a.state() == PhoneACall.State.ENDED, "phone A did not end: " + r.states());
    }

    // B mute: phone B sends no microphone frame but zero-filled ones; phone A injects silence until UNMUTE.
    static void remoteMute() {
        Rig r = new Rig();
        r.b.accept();
        int mark = r.ev.size();
        r.b.setMuted(true);
        r.b.setMuted(true);
        check("REMOTE_MUTE", r.link.controlsFromB.equals(Arrays.asList("ACCEPTED", "MUTE")),
            "mute did not send MUTE once: " + r.link.controlsFromB);
        check("REMOTE_MUTE", r.since(mark).equals(Arrays.asList("injectSilence")),
            "MUTE did not inject silence at once: " + r.since(mark));
        int sent = r.link.sentByB.size();
        r.b.micFrame(f(5, 5, 5, 5));
        check("REMOTE_MUTE", r.link.sentByB.size() == sent, "a muted phone B sent a microphone frame");
        r.step();
        check("REMOTE_MUTE", r.link.sentByB.size() == sent + 1 && zero(r.link.sentByB.get(sent)),
            "a muted phone B's tick did not send one zero-filled frame");
        check("REMOTE_MUTE", r.count("inject") == 0, "phone A injected a frame while phone B was muted");
        check("REMOTE_MUTE", r.count("injectSilence") >= 2, "phone A's tick did not inject silence while muted");
        r.b.setMuted(false);
        r.b.micFrame(f(7, 7, 7, 7));
        check("REMOTE_MUTE", r.link.controlsFromB.get(r.link.controlsFromB.size() - 1).equals("UNMUTE"),
            "unmute did not send UNMUTE");
        check("REMOTE_MUTE", r.audio.injected.size() == 1 && Arrays.equals(r.audio.injected.get(0), f(7, 7, 7, 7)),
            "after UNMUTE phone B's frame was not injected (or a muted frame was replayed)");
    }

    // A valid digit is played then stopped; a character a carrier call does not take is dropped, also when it
    // reaches phone A from the link directly.
    static void dtmfValidation() {
        Rig r = new Rig();
        r.b.accept();
        int mark = r.ev.size();
        r.b.keypad('5');
        check("DTMF_VALIDATION", r.since(mark).equals(Arrays.asList("playDtmf(5)", "stopDtmf")),
            "digit 5 was not played then stopped: " + r.since(mark));
        mark = r.ev.size();
        r.b.keypad('x');
        r.a.onDtmf('x');
        for (char c : "aEe +-.,".toCharArray()) r.a.onDtmf(c);
        check("DTMF_VALIDATION", r.since(mark).isEmpty(), "an invalid digit reached the carrier: " + r.since(mark));
        mark = r.ev.size();
        for (char c : "0123456789*#ABCD".toCharArray()) r.a.onDtmf(c);
        check("DTMF_VALIDATION", r.count("stopDtmf") == 17 && r.since(mark).size() == 32,
            "not every one of 0-9 * # A-D was played and stopped");
    }

    // B hangs up: the carrier call is hung up, phone B ends HUNG_UP, and the teardown order holds.
    static void bHangUp() {
        Rig r = new Rig();
        r.b.accept();
        int mark = r.ev.size();
        r.b.hangUp();
        List<String> want = Arrays.asList("stopAll", "hangUp", "restoreMode", "muteMic(false) legEnded=true");
        check("B_HANGUP", r.since(mark).equals(want), "B's hang-up called " + r.since(mark) + ", want " + want);
        check("B_HANGUP", r.b.reason() == PhoneBCall.EndReason.HUNG_UP && r.a.state() == PhoneACall.State.ENDED,
            "the call did not end HUNG_UP: " + r.states());
        check("B_HANGUP", r.link.aCloses == 1 && r.link.bCloses == 1, "a link end was not closed exactly once");
    }

    // The carrier leg ends (the far end hung up): phone B ends FAR_END. Both the callback and the tick see it.
    static void farEnd() {
        Rig r = new Rig();
        r.b.accept();
        r.carrier.disconnect();
        r.a.onCarrierEnded();
        check("FAR_END", r.b.state() == PhoneBCall.State.ENDED && r.b.reason() == PhoneBCall.EndReason.FAR_END,
            "the far end's hang-up did not end phone B FAR_END: " + r.states());
        check("FAR_END", r.count("hangUp") == 0 && r.a.state() == PhoneACall.State.ENDED,
            "phone A hung up a leg that was gone, or did not end");
        Rig t = new Rig();
        t.b.accept();
        t.carrier.disconnect();
        t.step();
        check("FAR_END", t.b.reason() == PhoneBCall.EndReason.FAR_END, "the tick missed a gone leg: " + t.states());
    }

    // 15 s of no media from phone B: phone A hangs up and phone B ends LOST; 14.9 s does not.
    static void lossBoundary() {
        Rig r = new Rig();
        r.b.accept();
        for (int t = TICK; t <= 14_900; t += TICK) {
            r.audio.downlink(f(1, 1, 1, 1));
            r.step();
        }
        check("LOSS_BOUNDARY", r.active() && r.carrier.up, "the call ended before 15 s: " + r.states());
        check("LOSS_BOUNDARY", r.count("injectSilence") == 745 && r.count("inject") == 0,
            "phone A did not inject silence on each of the 745 ticks of the gap: " + r.count("injectSilence"));
        r.audio.downlink(f(1, 1, 1, 1));
        r.clock.now += 99;
        r.a.tick();
        check("LOSS_BOUNDARY", r.active(), "the call ended at 14.999 s: " + r.states());
        r.clock.now += 1;
        r.a.tick();
        check("LOSS_BOUNDARY", r.count("hangUp") == 1 && !r.carrier.up, "phone A did not hang up at 15 s");
        check("LOSS_BOUNDARY", r.b.reason() == PhoneBCall.EndReason.LOST && r.a.reason() == PhoneBCall.EndReason.LOST,
            "the call did not end LOST at 15 s: " + r.states());
    }

    // During a gap phone A injects silence on every tick and never the last frame again.
    static void gapSilence() {
        Rig r = new Rig();
        r.b.accept();
        r.b.micFrame(f(3, 1, 4, 1));
        r.step();
        check("GAP_SILENCE", r.count("injectSilence") == 0, "a tick with a fresh frame injected silence too");
        for (int i = 0; i < 50; i++) r.step();
        check("GAP_SILENCE", r.count("inject") == 1 && r.audio.injected.size() == 1,
            "phone A injected a stale frame during the gap");
        check("GAP_SILENCE", r.count("injectSilence") == 50, "phone A did not inject silence on each gap tick: "
            + r.count("injectSilence"));
    }

    // Inbound media resets each phone's rule.
    static void mediaResets() {
        Rig r = new Rig();
        r.b.accept();
        for (int t = TICK; t <= 10_000; t += TICK) r.step();
        r.b.micFrame(f(2, 2, 2, 2));
        r.audio.downlink(f(2, 2, 2, 2));
        for (int t = TICK; t <= 14_980; t += TICK) r.step();
        check("MEDIA_RESETS", r.active(), "media at 10 s did not reset the rule: " + r.states());
        r.step();
        check("MEDIA_RESETS", r.a.reason() == PhoneBCall.EndReason.LOST && r.b.reason() == PhoneBCall.EndReason.LOST,
            "15 s after the last media the call did not end LOST: " + r.states());
        // Phone B's own rule, with phone A's ENDED lost on the path: media from A resets it too.
        Rig s = new Rig();
        s.link.failEnded = true;
        s.b.accept();
        for (int t = TICK; t <= 10_000; t += TICK) { s.clock.now += TICK; s.b.tick(); }
        s.audio.downlink(f(2, 2, 2, 2));
        for (int t = TICK; t <= 14_980; t += TICK) { s.clock.now += TICK; s.b.tick(); }
        check("MEDIA_RESETS", s.b.state() == PhoneBCall.State.ACTIVE, "A's media did not reset B's rule: " + s.states());
        s.clock.now += TICK;
        s.b.tick();
        check("MEDIA_RESETS", s.b.reason() == PhoneBCall.EndReason.LOST, "B's own rule did not end LOST: " + s.states());
    }

    // Control events are not media: a stream of them does not hold off the 15 s rule.
    static void controlNoReset() {
        Rig r = new Rig();
        r.b.accept();
        for (int t = TICK; t <= 15_000; t += TICK) {
            r.clock.now += TICK;
            if (t % 1000 == 0) {
                r.b.keypad('1');
                r.a.onMute();
                r.a.onUnmute();
            }
            r.a.tick();
        }
        check("CONTROL_NO_RESET", r.a.reason() == PhoneBCall.EndReason.LOST && r.count("hangUp") == 1,
            "control events held off the 15 s rule: " + r.states());
    }

    // muteMic(false) is never called while the carrier leg is up, in any case of this suite; the explicit case
    // ends a call through every reason with a leg that is still up when the end starts.
    static void teardownSafe() {
        PhoneBCall.EndReason[] seen = new PhoneBCall.EndReason[4];
        Rig r1 = new Rig();
        r1.b.accept();
        r1.b.hangUp();
        seen[0] = r1.a.reason();
        Rig r2 = new Rig();
        r2.b.accept();
        r2.audio.alive = false;
        r2.step();
        seen[1] = r2.a.reason();
        Rig r3 = new Rig();
        r3.b.accept();
        for (int t = TICK; t <= 15_000; t += TICK) r3.step();
        seen[2] = r3.a.reason();
        Rig r4 = new Rig();
        r4.audio.failUplink = true;
        r4.b.accept();
        seen[3] = r4.a.reason();
        check("TEARDOWN_SAFE", Arrays.equals(seen, new PhoneBCall.EndReason[] {PhoneBCall.EndReason.HUNG_UP,
            PhoneBCall.EndReason.UNAVAILABLE, PhoneBCall.EndReason.LOST, PhoneBCall.EndReason.UNAVAILABLE}),
            "the four ends gave " + Arrays.toString(seen));
        for (Rig r : new Rig[] {r1, r2, r3, r4}) {
            int s = r.ev.indexOf("stopAll");
            int h = r.ev.indexOf("hangUp");
            int m = r.ev.indexOf("restoreMode");
            int u = r.ev.indexOf("muteMic(false) legEnded=true");
            check("TEARDOWN_SAFE", s >= 0 && h > s && m > h && u > m,
                "the end did not run stopAll, hangUp, restoreMode, muteMic(false): " + r.ev);
        }
    }

    static void teardownSweep() {
        for (Rig r : rigs) {
            check("TEARDOWN_SAFE", !r.ev.contains("muteMic(false) legEnded=false"),
                "muteMic(false) was called before the carrier leg ended: " + r.ev);
        }
    }

    // A slow hang-up: until the leg is down, the mode and the microphone mute stay; then both are undone once.
    static void delayedDisconnect() {
        Rig r = new Rig();
        r.carrier.slowHangUp = true;
        r.b.accept();
        r.b.hangUp();
        for (int i = 0; i < 10; i++) r.step();
        check("DELAYED_DISCONNECT", r.a.state() == PhoneACall.State.STOPPING, "phone A left STOPPING with the leg up: "
            + r.states());
        check("DELAYED_DISCONNECT", r.count("restoreMode") == 0 && !r.ev.contains("muteMic(false) legEnded=false")
            && !r.ev.contains("muteMic(false) legEnded=true"), "the mode or the mute was undone with the leg up: " + r.ev);
        r.carrier.disconnect();
        r.a.onCarrierEnded();
        r.step();
        r.a.onCarrierEnded();
        check("DELAYED_DISCONNECT", r.count("restoreMode") == 1 && r.count("muteMic(false) legEnded=true") == 1
            && r.a.state() == PhoneACall.State.ENDED, "the leg went down and the end did not complete once: " + r.ev);
        // The same through the tick, with no carrier callback.
        Rig t = new Rig();
        t.carrier.slowHangUp = true;
        t.b.accept();
        t.b.hangUp();
        t.step();
        t.carrier.disconnect();
        t.step();
        check("DELAYED_DISCONNECT", t.a.state() == PhoneACall.State.ENDED && t.count("muteMic(false) legEnded=true") == 1,
            "the tick did not complete the end once the leg was down: " + t.ev);
    }

    // A pending answer (CarrierLeg: answer() can return before the leg connects) is not an ended leg. Phone A hangs it
    // up when the modes are refused and when phone B hangs up; an early tick neither ends the call nor gives the
    // audio back; a leg that connects after the hang-up is hung up again; the mode and the microphone come back only
    // once the leg has ended.
    static void pendingAnswer() {
        // Both modes refused, the answer still pending: the hang-up cancels it, and a late connect finds it ended.
        Rig r = new Rig();
        r.carrier.pendingAnswer = true;
        r.audio.redirectOk = false;
        r.audio.screeningOk = false;
        r.b.accept();
        List<String> want = Arrays.asList("answer", "setRedirectMode", "setScreeningMode", "hangUp");
        check("PENDING_ANSWER", r.ev.equals(want), "modes refused on a pending answer called " + r.ev + ", want " + want);
        r.carrier.connect();
        r.step();
        check("PENDING_ANSWER", !r.carrier.up && r.a.state() == PhoneACall.State.ENDED
            && r.b.reason() == PhoneBCall.EndReason.UNAVAILABLE, "the pending answer survived the refusal: " + r.states());

        // The same with a slow hang-up that the late connect overtakes: phone A hangs up the connected leg again.
        Rig q = new Rig();
        q.carrier.pendingAnswer = true;
        q.carrier.slowHangUp = true;
        q.audio.redirectOk = false;
        q.audio.screeningOk = false;
        q.b.accept();
        q.step();
        q.carrier.connect();
        q.step();
        q.step();
        check("PENDING_ANSWER", q.count("hangUp") == 2 && q.a.state() == PhoneACall.State.STOPPING,
            "a refused leg that connected late was not hung up again: " + q.ev + ", " + q.states());
        q.carrier.disconnect();
        q.step();
        check("PENDING_ANSWER", q.a.state() == PhoneACall.State.ENDED && q.count("hangUp") == 2,
            "the refused leg did not end once it was down: " + q.ev);

        // Redirect taken, the answer pending: early ticks keep the call and the protection; no tone plays yet.
        Rig s = new Rig();
        s.carrier.pendingAnswer = true;
        s.b.accept();
        for (int i = 0; i < 10; i++) s.step();
        s.b.keypad('5');
        check("PENDING_ANSWER", s.active() && s.count("hangUp") == 0 && s.count("stopAll") == 0
            && s.count("restoreMode") == 0 && s.count("muteMic(false) legEnded=true") == 0
            && s.count("muteMic(false) legEnded=false") == 0,
            "an early tick ended the pending call or gave the audio back: " + s.ev + ", " + s.states());
        check("PENDING_ANSWER", s.count("playDtmf(5)") == 0, "a digit was played before the leg connected");
        s.carrier.connect();
        s.step();
        s.b.keypad('5');
        check("PENDING_ANSWER", s.active() && s.count("playDtmf(5)") == 1,
            "the connected leg did not carry the call or the digit: " + s.ev + ", " + s.states());

        // Phone B hangs up before the leg connects, with a slow hang-up; the leg connects late, then ends.
        Rig h = new Rig();
        h.carrier.pendingAnswer = true;
        h.carrier.slowHangUp = true;
        h.b.accept();
        h.b.hangUp();
        h.step();
        check("PENDING_ANSWER", h.count("hangUp") == 1 && h.a.state() == PhoneACall.State.STOPPING
            && h.count("restoreMode") == 0 && h.count("muteMic(false) legEnded=true") == 0,
            "a hang-up before the leg connected gave the audio back or skipped the hang-up: " + h.ev);
        h.carrier.connect();
        h.step();
        h.step();
        check("PENDING_ANSWER", h.count("hangUp") == 2 && h.count("restoreMode") == 0
            && h.a.state() == PhoneACall.State.STOPPING,
            "a leg that connected after the hang-up was not hung up again, or the audio came back: " + h.ev);
        h.carrier.disconnect();
        h.step();
        int m = h.ev.indexOf("restoreMode");
        int u = h.ev.indexOf("muteMic(false) legEnded=true");
        check("PENDING_ANSWER", h.a.state() == PhoneACall.State.ENDED && m > 0 && u > m
            && h.b.reason() == PhoneBCall.EndReason.HUNG_UP, "the end did not complete once the leg ended: " + h.ev);
    }

    // The audio side died: phone A hangs up the carrier call.
    static void audioDeath() {
        Rig r = new Rig();
        r.b.accept();
        r.audio.alive = false;
        r.step();
        check("AUDIO_DEATH", r.count("hangUp") == 1 && !r.carrier.up, "a dead audio side did not hang up the call");
        check("AUDIO_DEATH", r.b.reason() == PhoneBCall.EndReason.UNAVAILABLE, "phone B did not end: " + r.states());
        Rig s = new Rig();
        s.audio.failUplink = true;
        s.b.accept();
        check("AUDIO_DEATH", s.count("hangUp") == 1 && s.count("stopAll") == 1
            && s.b.reason() == PhoneBCall.EndReason.UNAVAILABLE, "a failed setup did not end the call: " + s.ev);
    }

    // ENDED(LOST) cannot cross: phone A still hangs up and phone B ends LOST on its own rule.
    static void lostSendFailure() {
        Rig r = new Rig();
        r.link.failEnded = true;
        r.link.dropAMedia = true;
        r.link.dropBMedia = true;
        r.b.accept();
        for (int t = TICK; t <= 15_000; t += TICK) r.step();
        check("LOST_SEND_FAILURE", r.count("hangUp") == 1 && r.a.state() == PhoneACall.State.ENDED,
            "a failed ENDED send kept the carrier call: " + r.states());
        check("LOST_SEND_FAILURE", r.b.reason() == PhoneBCall.EndReason.LOST && r.link.endedFromA.isEmpty(),
            "phone B did not end LOST on its own rule: " + r.states());
    }

    // A second accept and late terminal events change nothing.
    static void terminalIdempotence() {
        Rig r = new Rig();
        r.b.accept();
        r.a.onAccepted();
        check("TERMINAL_IDEMPOTENCE", r.count("answer") == 1 && r.count("startDownlink") == 1, "a second accept restarted");
        r.b.hangUp();
        int mark = r.ev.size();
        r.a.onAccepted();
        r.a.onCarrierEnded();
        r.a.onHangUp();
        r.a.tick();
        r.b.onEnded(PhoneBCall.EndReason.FAR_END);
        r.b.accept();
        r.b.hangUp();
        check("TERMINAL_IDEMPOTENCE", r.since(mark).isEmpty(), "events after the end called " + r.since(mark));
        check("TERMINAL_IDEMPOTENCE", r.a.reason() == PhoneBCall.EndReason.HUNG_UP
            && r.b.reason() == PhoneBCall.EndReason.HUNG_UP, "a late event replaced the reason: " + r.states());
        // HANGUP before any accept: the call still rings, phone A does not hang it up.
        Rig w = new Rig();
        w.carrier.up = true;
        w.a.onHangUp();
        w.a.tick();
        check("TERMINAL_IDEMPOTENCE", w.ev.isEmpty() && w.a.state() == PhoneACall.State.WAITING,
            "a HANGUP before the accept touched the ringing call: " + w.ev);
    }

    // A muted, healthy call stays connected for 60 s: phone B's zero-filled frames are media for phone A's rule.
    static void mutedConnected60s() {
        Rig r = new Rig();
        r.b.accept();
        r.b.setMuted(true);
        int sent = r.link.sentByB.size();
        for (int t = TICK; t <= 60_000; t += TICK) {
            r.audio.downlink(f(4, 4, 4, 4));
            r.b.micFrame(f(8, 8, 8, 8));
            r.step();
            if (!r.active()) {
                check("MUTED_CONNECTED_60S", false, "the muted call ended at " + t + " ms: " + r.states());
                return;
            }
        }
        boolean allZero = true;
        for (int i = sent; i < r.link.sentByB.size(); i++) allZero &= zero(r.link.sentByB.get(i));
        check("MUTED_CONNECTED_60S", allZero && r.link.sentByB.size() - sent == 3000,
            "a muted phone B did not send exactly one zero-filled frame per tick");
        check("MUTED_CONNECTED_60S", r.count("inject") == 0, "a muted call injected phone B's frames");
        r.b.setMuted(false);
        r.b.micFrame(f(8, 8, 8, 8));
        check("MUTED_CONNECTED_60S", r.audio.injected.size() == 1 && Arrays.equals(r.audio.injected.get(0),
            f(8, 8, 8, 8)), "after 60 s muted, unmute did not carry phone B's frames again");
    }

    // Muted, with phone B's media dropped but its controls crossing: lost at 15 s, not before.
    static void mutedMediaLoss() {
        Rig r = new Rig();
        r.link.dropBMedia = true;
        r.b.accept();
        r.b.setMuted(true);
        for (int t = TICK; t <= 14_900; t += TICK) {
            r.audio.downlink(f(4, 4, 4, 4));
            if (t % 1000 == 0) r.b.keypad('#');
            r.step();
        }
        check("MUTED_MEDIA_LOSS", r.active() && r.carrier.up, "the call ended before 15 s: " + r.states());
        for (int i = 0; i < 5; i++) {
            r.audio.downlink(f(4, 4, 4, 4));
            r.step();
        }
        check("MUTED_MEDIA_LOSS", r.count("hangUp") == 1 && r.a.reason() == PhoneBCall.EndReason.LOST
            && r.b.reason() == PhoneBCall.EndReason.LOST, "dropped muted media did not end the call LOST at 15 s: "
            + r.states());
    }

    public static void main(String[] args) {
        if (LossRule.LOSS_MILLIS <= 0) throw new AssertionError();
        localLoopback();
        acceptOrder();
        screeningFallback();
        modesRefused();
        remoteMute();
        dtmfValidation();
        bHangUp();
        farEnd();
        lossBoundary();
        gapSilence();
        mediaResets();
        controlNoReset();
        teardownSafe();
        delayedDisconnect();
        pendingAnswer();
        audioDeath();
        lostSendFailure();
        terminalIdempotence();
        mutedConnected60s();
        mutedMediaLoss();
        teardownSweep();
        if (!failed.isEmpty()) {
            System.out.println("FAILED " + failed.size() + " of " + checks + " checks");
            System.exit(1);
        }
        System.out.println("PASS " + checks + " checks");
    }
}
