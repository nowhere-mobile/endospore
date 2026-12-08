import com.nowhere.relay.ring.RingRace;
import com.nowhere.relay.ring.RingRace.Action;
import com.nowhere.relay.ring.RingRace.Cause;
import com.nowhere.relay.ring.RingRace.Signal;
import com.nowhere.relay.ring.RingRace.State;
import com.nowhere.relay.ring.RingRace.Step;
import com.nowhere.relay.ring.RingText;
import com.nowhere.relay.ring.InCallText;

import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.util.Arrays;

/**
 * NWP-20261217-13: RingRace (phone B's ring state, docs/call-relay.md 5.1, 8.4) and RingText (the ring screen's words,
 * 6.5), and since NWP-20261221-03 RingRace.remoteEnd and InCallText (the in-call screen's words, 5.4), compiled
 * unchanged from core/relay/app/src. Each assertion prints its name; a failing one prints
 * "FAIL <name>: ..." and the run exits 1.
 */
public final class RingRaceCases {

    static int failed = 0, passed = 0;

    static final class FakeClock implements RingRace.Clock {
        long t = 1_000_000L;
        public long now() { return t; }
    }

    static void check(String name, boolean ok, String detail) {
        if (ok) { passed++; System.out.println("ok   " + name); }
        else { failed++; System.out.println("FAIL " + name + ": " + detail); }
    }

    static boolean is(Step s, State st, Action a, Signal sig, Cause c) {
        return s.state == st && s.action == a && s.signal == sig && s.cause == c;
    }

    public static void main(String[] args) {
        // AcceptWon: answer sends one accept; only phone A's confirmation activates.
        {
            FakeClock k = new FakeClock(); RingRace r = new RingRace(k);
            Step a = r.ring("c1");
            Step b = r.localAccept("c1");
            Step b2 = r.localAccept("c1");
            Step w = r.won("c1");
            check("AcceptWon", is(a, State.RINGING, Action.SHOW, Signal.NONE, Cause.NONE)
                    && is(b, State.ACCEPT_SENT, Action.SEND_ACCEPT, Signal.ACCEPT, Cause.NONE)
                    && b2.action == Action.NONE && b2.signal == Signal.NONE
                    && is(w, State.ACTIVE, Action.ACTIVATE, Signal.NONE, Cause.NONE)
                    && r.stateOf("c1") == State.ACTIVE, a + " " + b + " " + b2 + " " + w);
            FakeClock k2 = new FakeClock(); RingRace r2 = new RingRace(k2);
            r2.ring("c1");
            Step early = r2.won("c1");
            check("AcceptWon.noWinWithoutAccept", early.action == Action.NONE && r2.stateOf("c1") == State.RINGING,
                    early.toString());
        }
        // AcceptTaken: another phone won -> TAKEN, ANSWERED_ELSEWHERE, from RINGING and from ACCEPT_SENT.
        {
            RingRace r = new RingRace(new FakeClock());
            r.ring("c1"); r.localAccept("c1");
            Step t = r.taken("c1");
            Step w = r.won("c1");
            RingRace r2 = new RingRace(new FakeClock());
            r2.ring("c2");
            Step t2 = r2.taken("c2");
            check("AcceptTaken", is(t, State.TAKEN, Action.DISCONNECT, Signal.NONE, Cause.ANSWERED_ELSEWHERE)
                    && w.action == Action.NONE && r.stateOf("c1") == State.TAKEN
                    && is(t2, State.TAKEN, Action.DISCONNECT, Signal.NONE, Cause.ANSWERED_ELSEWHERE),
                    t + " " + w + " " + t2);
        }
        // CancelRinging: cancel while ringing -> CANCELLED, CANCELED.
        {
            RingRace r = new RingRace(new FakeClock());
            r.ring("c1");
            Step c = r.cancel("c1");
            check("CancelRinging", is(c, State.CANCELLED, Action.DISCONNECT, Signal.NONE, Cause.CANCELED)
                    && r.stateOf("c1") == State.CANCELLED, c.toString());
        }
        // CancelAccept: cancel after the accept never lets a later win activate.
        {
            RingRace r = new RingRace(new FakeClock());
            r.ring("c1"); r.localAccept("c1");
            Step c = r.cancel("c1");
            Step w = r.won("c1");
            check("CancelAccept", is(c, State.CANCELLED, Action.DISCONNECT, Signal.NONE, Cause.CANCELED)
                    && w.action == Action.NONE && r.stateOf("c1") == State.CANCELLED, c + " " + w);
        }
        // DeclineLocal: this phone stops ringing, REJECTED, and sends nothing (no accept, no end).
        {
            RingRace r = new RingRace(new FakeClock());
            r.ring("c1");
            Step d = r.localDecline("c1");
            Step a = r.localAccept("c1");
            check("DeclineLocal", is(d, State.DECLINED, Action.DISCONNECT, Signal.NONE, Cause.REJECTED)
                    && a.action == Action.NONE && a.signal == Signal.NONE, d + " " + a);
        }
        // HangupActive: hanging up an active call ends it locally and tells phone A to end (5.4).
        {
            RingRace r = new RingRace(new FakeClock());
            r.ring("c1"); r.localAccept("c1"); r.won("c1");
            Step h = r.localHangup("c1");
            check("HangupActive", is(h, State.ENDED, Action.DISCONNECT, Signal.END, Cause.LOCAL), h.toString());
        }
        // DuplicateRing: a second ring with the same id is ignored, while it rings and after it ended.
        {
            RingRace r = new RingRace(new FakeClock());
            r.ring("c1");
            Step d1 = r.ring("c1");
            r.localDecline("c1");
            Step d2 = r.ring("c1");
            check("DuplicateRing", d1.action == Action.NONE && d2.action == Action.NONE
                    && r.stateOf("c1") == State.DECLINED, d1 + " " + d2);
        }
        // CancelMemory: a cancel before its ring keeps the late ring from ringing within 2 minutes.
        {
            FakeClock k = new FakeClock(); RingRace r = new RingRace(k);
            Step c = r.cancel("c1");
            k.t += RingRace.CANCEL_MEMORY_MS - 1;
            Step g = r.ring("c1");
            check("CancelMemory", c.action == Action.NONE && g.action == Action.NONE
                    && r.stateOf("c1") == State.IDLE && !r.busy(), c + " " + g);
        }
        // CancelExpiry: at and after 2 minutes the memory is gone, and the ring rings.
        {
            FakeClock k = new FakeClock(); RingRace r = new RingRace(k);
            r.cancel("c1");
            k.t += RingRace.CANCEL_MEMORY_MS;
            Step g = r.ring("c1");
            FakeClock k2 = new FakeClock(); RingRace r2 = new RingRace(k2);
            r2.cancel("c2");
            k2.t += 10 * RingRace.CANCEL_MEMORY_MS;
            Step g2 = r2.ring("c2");
            check("CancelExpiry", g.action == Action.SHOW && g2.action == Action.SHOW, g + " " + g2);
        }
        // BusyRing: another call cannot replace RINGING, ACCEPT_SENT or ACTIVE, and the refusal changes nothing.
        {
            RingRace r = new RingRace(new FakeClock());
            r.ring("c1");
            Step b1 = r.ring("c2");
            r.localAccept("c1");
            Step b2 = r.ring("c3");
            r.won("c1");
            Step b3 = r.ring("c4");
            check("BusyRing", b1.action == Action.REFUSE && b2.action == Action.REFUSE && b3.action == Action.REFUSE
                    && b1.signal == Signal.NONE && b2.signal == Signal.NONE && b3.signal == Signal.NONE
                    && r.stateOf("c1") == State.ACTIVE && r.stateOf("c2") == State.IDLE, b1 + " " + b2 + " " + b3);
        }
        // TerminalRepeat: repeated terminal events emit nothing further.
        {
            RingRace r = new RingRace(new FakeClock());
            r.ring("c1"); r.cancel("c1");
            Step x1 = r.cancel("c1"), x2 = r.taken("c1"), x3 = r.localDecline("c1"), x4 = r.release("c1");
            check("TerminalRepeat", x1.action == Action.NONE && x2.action == Action.NONE && x3.action == Action.NONE
                    && x4.action == Action.NONE && r.stateOf("c1") == State.CANCELLED,
                    x1 + " " + x2 + " " + x3 + " " + x4);
        }
        // WrongCall: a stale win, taken or cancel for another id leaves the current call alone.
        {
            RingRace r = new RingRace(new FakeClock());
            r.ring("c1"); r.localAccept("c1");
            Step w = r.won("zz"), t = r.taken("zz"), c = r.cancel("zz");
            check("WrongCall", w.action == Action.NONE && t.action == Action.NONE && c.action == Action.NONE
                    && r.stateOf("c1") == State.ACCEPT_SENT, w + " " + t + " " + c);
        }
        // NextCall: after the call ends, another id rings; release ends a live call with ERROR and sends nothing.
        {
            RingRace r = new RingRace(new FakeClock());
            r.ring("c1"); r.taken("c1");
            Step n = r.ring("c2");
            Step rel = r.release("c2");
            Step n3 = r.ring("c3");
            check("NextCall", n.action == Action.SHOW
                    && is(rel, State.ENDED, Action.DISCONNECT, Signal.NONE, Cause.ERROR) && n3.action == Action.SHOW,
                    n + " " + rel + " " + n3);
        }
        // RingWords: the design's words (6.5) and the gate's (IncomingCallActivity).
        {
            String[] l = RingText.lines("+15551230000", "Work");
            String[] u = RingText.lines(null, null);
            String[] e = RingText.lines("  ", " ");
            check("RingWords", Arrays.equals(l, new String[] { "Incoming call", "+15551230000", "Work", "via your other phone" })
                    && Arrays.equals(u, new String[] { "Incoming call", "Unknown", "", "via your other phone" })
                    && Arrays.equals(e, new String[] { "Incoming call", "Unknown", "", "via your other phone" })
                    && RingText.TITLE.equals("Incoming call") && RingText.ANSWER.equals("Answer")
                    && RingText.DECLINE.equals("Decline")
                    && RingText.notificationBody("+15551230000", "Work").equals("+15551230000 · Work · via your other phone")
                    && RingText.notificationBody("", "").equals("Unknown · via your other phone"),
                    Arrays.toString(l) + " " + Arrays.toString(u) + " " + RingText.notificationBody("+15551230000", "Work"));
        }
        // NoIdentifierText: RingText takes no call id, and returns no word that carries one.
        {
            boolean ok = true;
            StringBuilder why = new StringBuilder();
            for (Method m : RingText.class.getDeclaredMethods()) {
                if (!Modifier.isPublic(m.getModifiers())) continue;
                for (java.lang.reflect.Parameter p : m.getParameters()) {
                    String n = p.getName().toLowerCase();
                    if (n.contains("call") || n.contains("id") || p.getType() != String.class) {
                        ok = false; why.append(m.getName()).append('(').append(p.getName()).append(") ");
                    }
                }
                if (m.getParameterCount() > 2) { ok = false; why.append(m.getName()).append(" arity "); }
            }
            String sentinel = "CALLID-7f3e9a";
            RingRace r = new RingRace(new FakeClock());
            r.ring(sentinel);
            String all = String.join("|", RingText.lines("+15551230000", "Work"))
                    + RingText.notificationBody("+15551230000", "Work") + RingText.TITLE;
            if (all.contains(sentinel)) { ok = false; why.append("sentinel in text"); }
            check("NoIdentifierText", ok, why.toString());
        }
        // RemoteEnd: phone A says the active call ended -> ENDED, DISCONNECT, nothing sent back, REMOTE (5.4).
        {
            RingRace r = new RingRace(new FakeClock());
            r.ring("c1"); r.localAccept("c1"); r.won("c1");
            Step other = r.remoteEnd("c2");
            Step e = r.remoteEnd("c1");
            Step again = r.remoteEnd("c1");
            check("RemoteEnd", is(other, State.ACTIVE, Action.NONE, Signal.NONE, Cause.NONE)
                    && is(e, State.ENDED, Action.DISCONNECT, Signal.NONE, Cause.REMOTE)
                    && again.action == Action.NONE && again.signal == Signal.NONE
                    && r.stateOf("c1") == State.ENDED && !r.busy(), other + " " + e + " " + again);
            check("RemoteEnd.noSignal", e.signal == Signal.NONE, e.toString());
            RingRace r2 = new RingRace(new FakeClock());
            r2.ring("c1");
            Step ringing = r2.remoteEnd("c1");
            boolean ringOk = ringing.action == Action.NONE && ringing.signal == Signal.NONE && r2.stateOf("c1") == State.RINGING;
            r2.localAccept("c1");
            Step sent = r2.remoteEnd("c1");
            boolean sentOk = sent.action == Action.NONE && sent.signal == Signal.NONE && r2.stateOf("c1") == State.ACCEPT_SENT;
            check("RemoteEnd.onlyActive", ringOk && sentOk, ringing + " " + sent);
            RingRace r3 = new RingRace(new FakeClock());
            Step idle = r3.remoteEnd("c9");
            r3.ring("c3"); r3.localAccept("c3"); r3.won("c3"); r3.localHangup("c3");
            Step ended = r3.remoteEnd("c3");
            check("RemoteEnd.ended", idle.action == Action.NONE && ended.action == Action.NONE
                    && ended.signal == Signal.NONE && r3.stateOf("c3") == State.ENDED, idle + " " + ended);
        }
        // InCallTimer: the gate's mm:ss, zero-padded; the minutes run past 59.
        {
            check("InCallTimer", InCallText.timer(0).equals("00:00") && InCallText.timer(65).equals("01:05")
                    && InCallText.timer(3661).equals("61:01") && InCallText.timer(9).equals("00:09"),
                    InCallText.timer(0) + " " + InCallText.timer(65) + " " + InCallText.timer(3661) + " " + InCallText.timer(9));
        }
        // InCallControls: Mute and Keypad act only with a PhoneBCall; the 12-key pad; the words.
        {
            check("InCallControls", !InCallText.controlsLive(false) && InCallText.controlsLive(true),
                    InCallText.controlsLive(false) + " " + InCallText.controlsLive(true));
            check("InCallKeys", InCallText.KEYS.equals("123456789*0#") && InCallText.KEYS.length() == 12, InCallText.KEYS);
            check("InCallWords", InCallText.muteLabel(false).equals("Mute") && InCallText.muteLabel(true).equals("Unmute")
                    && InCallText.keypadLabel(false).equals("Keypad") && InCallText.keypadLabel(true).equals("Hide keypad")
                    && InCallText.HANG_UP.equals("Hang up"),
                    InCallText.muteLabel(false) + "/" + InCallText.muteLabel(true) + "/" + InCallText.keypadLabel(false)
                            + "/" + InCallText.keypadLabel(true) + "/" + InCallText.HANG_UP);
        }
        System.out.println("cases: " + passed + " passed, " + failed + " failed");
        System.exit(failed == 0 ? 0 : 1);
    }
}
