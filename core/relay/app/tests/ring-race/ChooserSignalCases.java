package com.nowhere.relay.ring;

import android.content.Context;
import android.telecom.Connection;
import android.telecom.ConnectionRequest;
import android.telecom.DisconnectCause;
import android.telecom.TelecomManager;

import com.nowhere.relay.push.OutcomeWord;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * NWP-20261227-17: phone B's answer and hang-up verbs (R5b; docs/call-relay.md 5.1, 5.4, 6.3). OutcomeWord.java and
 * ChooserSignal.java are compiled UNCHANGED with RelayConnectionService.java against the stand-ins in stubs/. A fake
 * Handoff records each verb and holds its reply; a fake Scheduler is the main thread (an immediate queue) and its
 * monotonic clock (a delayed queue run only when a case advances the time). Nothing sleeps.
 *   O1  OutcomeWord over every class of relaySigOutcome, phone A's and phone B's, and over words it must not know
 *   O2  ChooserSignal over fake doors: the accept, the outcome poll, the win's ACTIVE poll, the bounds, the races
 *   O3  sendEnd hands RELAY_HANGUP exactly once
 *   O4  the real RelayConnectionService with no media door: the win activates, Hang up ends, phone A's end ends
 * Each assertion prints its name; a failing one prints "FAIL <name>: ..." and the run exits 1.
 */
public final class ChooserSignalCases {

    static int failed = 0, passed = 0;

    static void check(String name, boolean ok, String detail) {
        if (ok) { passed++; System.out.println("ok   " + name); }
        else { failed++; System.out.println("FAIL " + name + ": " + detail); }
    }

    /** The main thread: post queues a task that runs at the next drain; postDelayed runs only when time passes. */
    static final class FakeScheduler implements ChooserSignal.Scheduler {
        static final class Task { final long at; final long seq; final Runnable r;
            Task(long at, long seq, Runnable r) { this.at = at; this.seq = seq; this.r = r; } }
        long now = 1_000L, seq;
        final List<Runnable> immediate = new ArrayList<>();
        final List<Task> delayed = new ArrayList<>();
        public long now() { return now; }
        public void post(Runnable r) { immediate.add(r); }
        public void postDelayed(Runnable r, long delayMs) { delayed.add(new Task(now + Math.max(0L, delayMs), seq++, r)); }
        public void remove(Runnable r) {
            immediate.removeIf(x -> x == r);
            delayed.removeIf(t -> t.r == r);
        }
        void drain() { while (!immediate.isEmpty()) immediate.remove(0).run(); }
        /** Moves the clock forward by {@code ms}, running every delayed task that falls due, in order. */
        void advance(long ms) {
            long end = now + ms;
            drain();
            while (true) {
                Task next = null;
                for (Task t : delayed) if (t.at <= end && (next == null || t.at < next.at || t.at == next.at && t.seq < next.seq)) next = t;
                if (next == null) break;
                delayed.remove(next);
                now = next.at;
                next.r.run();
                drain();
            }
            now = end;
        }
    }

    /** Records every verb handed to the chooser and holds its reply. */
    static final class FakeHandoff implements ChooserSignal.Handoff {
        static final class Req { final ChooserSignal.Verb verb; final String callId; final ChooserSignal.Reply reply;
            Req(ChooserSignal.Verb v, String c, ChooserSignal.Reply r) { verb = v; callId = c; reply = r; } }
        final List<Req> reqs = new ArrayList<>();
        public void send(ChooserSignal.Verb verb, String callId, ChooserSignal.Reply reply) {
            reqs.add(new Req(verb, callId, reply));
        }
        int count(ChooserSignal.Verb v, String callId) {
            int n = 0;
            for (Req r : reqs) if (r.verb == v && r.callId.equals(callId)) n++;
            return n;
        }
        Req last(ChooserSignal.Verb v, String callId) {
            Req last = null;
            for (Req r : reqs) if (r.verb == v && r.callId.equals(callId)) last = r;
            return last;
        }
    }

    /** The ring race's doors: each transition is posted to the main thread, as RelayConnectionService's are. */
    static final class FakeDoors implements ChooserSignal.Doors {
        final FakeScheduler sched;
        final Map<String, RingRace.State> state = new HashMap<>();
        final Map<String, Integer> won = new HashMap<>(), taken = new HashMap<>(), cancel = new HashMap<>(),
                ended = new HashMap<>();
        final Map<String, Long> cancelAt = new HashMap<>();
        FakeDoors(FakeScheduler s) { sched = s; }
        public RingRace.State stateOf(String callId) { return state.getOrDefault(callId, RingRace.State.IDLE); }
        public void won(String callId) {
            won.merge(callId, 1, Integer::sum);
            sched.post(() -> { if (stateOf(callId) == RingRace.State.ACCEPT_SENT) state.put(callId, RingRace.State.ACTIVE); });
        }
        public void taken(String callId) {
            taken.merge(callId, 1, Integer::sum);
            sched.post(() -> { if (stateOf(callId) == RingRace.State.ACCEPT_SENT) state.put(callId, RingRace.State.TAKEN); });
        }
        public void cancel(String callId) {
            cancel.merge(callId, 1, Integer::sum);
            cancelAt.putIfAbsent(callId, sched.now);
            sched.post(() -> { if (stateOf(callId) == RingRace.State.ACCEPT_SENT) state.put(callId, RingRace.State.CANCELLED); });
        }
        public void ended(String callId) {
            ended.merge(callId, 1, Integer::sum);
            sched.post(() -> { if (stateOf(callId) == RingRace.State.ACTIVE) state.put(callId, RingRace.State.ENDED); });
        }
        int n(Map<String, Integer> m, String callId) { return m.getOrDefault(callId, 0); }
    }

    static FakeScheduler sched;
    static FakeHandoff hand;
    static FakeDoors doors;
    static ChooserSignal sig;

    static void fresh() {
        sched = new FakeScheduler();
        hand = new FakeHandoff();
        doors = new FakeDoors(sched);
        sig = new ChooserSignal(hand, sched, doors);
    }

    /** Replies {@code data} to the last {@code v} handed for {@code callId}, then runs the main thread. */
    static void reply(ChooserSignal.Verb v, String callId, String data) {
        FakeHandoff.Req r = hand.last(v, callId);
        if (r == null) throw new IllegalStateException("no " + v + " to reply to");
        r.reply.on(data);
        sched.drain();
    }

    /** The call {@code id} was answered here: ACCEPT_SENT, and the service calls sendAccept. */
    static void answer(String id) {
        doors.state.put(id, RingRace.State.ACCEPT_SENT);
        sig.sendAccept(id);
        sched.drain();
    }

    static final ChooserSignal.Verb ACCEPT = ChooserSignal.Verb.ACCEPT, OUTCOME = ChooserSignal.Verb.OUTCOME,
            HANGUP = ChooserSignal.Verb.HANGUP;

    public static void main(String[] args) {
        o1();
        o2();
        o3();
        o4();
        System.out.println("chooser signal: " + passed + " passed, " + failed + " failed");
        System.exit(failed == 0 ? 0 : 1);
    }

    // ===== O1 =====

    static void o1() {
        Object[][] want = {
            {"won", OutcomeWord.Step.WON}, {"taken", OutcomeWord.Step.TAKEN}, {"ended", OutcomeWord.Step.ENDED},
            {"cancelled", OutcomeWord.Step.CANCEL}, {"unanswered", OutcomeWord.Step.CANCEL},
            {"no-join", OutcomeWord.Step.CANCEL}, {"bad-handshake", OutcomeWord.Step.CANCEL},
            {"bad-frame", OutcomeWord.Step.CANCEL}, {"off", OutcomeWord.Step.CANCEL},
            {"accepted", OutcomeWord.Step.WAIT}, {"-", OutcomeWord.Step.WAIT}, {"unknown", OutcomeWord.Step.WAIT},
            {"", OutcomeWord.Step.WAIT}, {null, OutcomeWord.Step.WAIT}, {"WON", OutcomeWord.Step.WAIT},
            {"won\n", OutcomeWord.Step.WAIT}, {"OK won", OutcomeWord.Step.WAIT}, {"sent", OutcomeWord.Step.WAIT},
            {"none", OutcomeWord.Step.WAIT}, {"ERR-OFF", OutcomeWord.Step.WAIT}, {"cancel", OutcomeWord.Step.WAIT},
        };
        for (Object[] w : want) {
            String word = (String) w[0];
            OutcomeWord.Step got = OutcomeWord.step(word);
            String tag = word == null ? "null" : word.isEmpty() ? "empty" : word.replace("\n", "\\n").replace(' ', '_');
            check("O1.word." + tag, got == w[1], "step(" + tag + ") = " + got + ", want " + w[1]);
        }
    }

    // ===== O2 =====

    static void o2() {
        // O2.won: sent, then "-", "-", "won": won once, then the ACTIVE poll every second.
        fresh();
        answer("c1");
        check("O2.accept", hand.count(ACCEPT, "c1") == 1 && hand.reqs.size() == 1, "reqs " + hand.reqs.size());
        reply(ACCEPT, "c1", "sent");
        sched.advance(499);
        check("O2.poll.waits", hand.count(OUTCOME, "c1") == 0, "outcome asks " + hand.count(OUTCOME, "c1"));
        sched.advance(1);
        check("O2.poll.500", hand.count(OUTCOME, "c1") == 1, "outcome asks " + hand.count(OUTCOME, "c1"));
        reply(OUTCOME, "c1", "-");
        sched.advance(500);
        reply(OUTCOME, "c1", "-");
        sched.advance(500);
        check("O2.poll.again", hand.count(OUTCOME, "c1") == 3, "outcome asks " + hand.count(OUTCOME, "c1"));
        reply(OUTCOME, "c1", "won");
        check("O2.won", doors.n(doors.won, "c1") == 1 && doors.n(doors.taken, "c1") == 0
                && doors.n(doors.cancel, "c1") == 0 && doors.stateOf("c1") == RingRace.State.ACTIVE,
                "won " + doors.n(doors.won, "c1") + " taken " + doors.n(doors.taken, "c1") + " cancel "
                + doors.n(doors.cancel, "c1") + " state " + doors.stateOf("c1"));
        sched.advance(999);
        check("O2.won.activeWaits", hand.count(OUTCOME, "c1") == 3, "outcome asks " + hand.count(OUTCOME, "c1"));
        sched.advance(1);
        check("O2.won.activePoll", hand.count(OUTCOME, "c1") == 4, "outcome asks " + hand.count(OUTCOME, "c1"));
        reply(OUTCOME, "c1", "-");
        sched.advance(1000);
        reply(OUTCOME, "c1", "won");
        sched.advance(1000);
        reply(OUTCOME, "c1", "cancelled");
        sched.advance(1000);
        check("O2.won.once", doors.n(doors.won, "c1") == 1 && doors.n(doors.cancel, "c1") == 0
                && hand.count(OUTCOME, "c1") == 7 && doors.stateOf("c1") == RingRace.State.ACTIVE,
                "won " + doors.n(doors.won, "c1") + " cancel " + doors.n(doors.cancel, "c1") + " asks "
                + hand.count(OUTCOME, "c1"));
        // O2.ended: ENDED while ACTIVE calls ended once; no poll after the end.
        reply(OUTCOME, "c1", "ended");
        check("O2.ended", doors.n(doors.ended, "c1") == 1 && doors.stateOf("c1") == RingRace.State.ENDED,
                "ended " + doors.n(doors.ended, "c1") + " state " + doors.stateOf("c1"));
        int asks = hand.reqs.size();
        sched.advance(60_000);
        check("O2.ended.noPoll", hand.reqs.size() == asks && sched.delayed.isEmpty()
                && doors.n(doors.ended, "c1") == 1,
                "requests " + asks + " -> " + hand.reqs.size() + " delayed " + sched.delayed.size());

        // O2.taken: "taken" calls taken, nothing else, and the poll stops.
        fresh();
        answer("c2");
        reply(ACCEPT, "c2", "sent");
        sched.advance(500);
        reply(OUTCOME, "c2", "taken");
        sched.advance(60_000);
        check("O2.taken", doors.n(doors.taken, "c2") == 1 && doors.n(doors.won, "c2") == 0
                && doors.n(doors.cancel, "c2") == 0 && doors.stateOf("c2") == RingRace.State.TAKEN
                && hand.count(OUTCOME, "c2") == 1 && sched.delayed.isEmpty(),
                "taken " + doors.n(doors.taken, "c2") + " won " + doors.n(doors.won, "c2") + " state "
                + doors.stateOf("c2") + " asks " + hand.count(OUTCOME, "c2"));

        // O2.none: the chooser did not send the accept: cancel, and no OUTCOME is ever asked.
        fresh();
        answer("c3");
        reply(ACCEPT, "c3", "none");
        sched.advance(60_000);
        check("O2.none", doors.n(doors.cancel, "c3") == 1 && hand.count(OUTCOME, "c3") == 0
                && doors.stateOf("c3") == RingRace.State.CANCELLED && sched.delayed.isEmpty(),
                "cancel " + doors.n(doors.cancel, "c3") + " asks " + hand.count(OUTCOME, "c3") + " state "
                + doors.stateOf("c3"));

        // O2.noAnswer: the chooser never answers the accept: cancel at the reply bound; a late "sent" does nothing.
        fresh();
        answer("c4");
        sched.advance(ChooserSignal.REPLY_MS);
        check("O2.noAnswer", doors.n(doors.cancel, "c4") == 1 && hand.count(OUTCOME, "c4") == 0,
                "cancel " + doors.n(doors.cancel, "c4") + " asks " + hand.count(OUTCOME, "c4"));
        reply(ACCEPT, "c4", "sent");
        sched.advance(60_000);
        check("O2.noAnswer.late", doors.n(doors.cancel, "c4") == 1 && hand.count(OUTCOME, "c4") == 0
                && sched.delayed.isEmpty(), "asks " + hand.count(OUTCOME, "c4"));

        // O2.cancelWord: a phone B cancel class ends the ring; ENDED before the win cancels too (no ended()).
        fresh();
        answer("c5");
        reply(ACCEPT, "c5", "sent");
        sched.advance(500);
        reply(OUTCOME, "c5", "unanswered");
        answer("c5b");
        reply(ACCEPT, "c5b", "sent");
        sched.advance(500);
        reply(OUTCOME, "c5b", "ended");
        check("O2.cancelWord", doors.n(doors.cancel, "c5") == 1 && doors.n(doors.cancel, "c5b") == 1
                && doors.n(doors.ended, "c5b") == 0 && doors.n(doors.won, "c5") == 0,
                "cancel " + doors.n(doors.cancel, "c5") + "/" + doors.n(doors.cancel, "c5b") + " ended "
                + doors.n(doors.ended, "c5b"));

        // O2.bound: phone A never decides ("-" every time): cancel once by ANSWER_MS after the accept, then nothing.
        fresh();
        long t0 = sched.now;
        answer("c6");
        reply(ACCEPT, "c6", "sent");
        for (int i = 0; i < 200; i++) {
            sched.advance(500);
            FakeHandoff.Req r = hand.last(OUTCOME, "c6");
            if (r != null && doors.n(doors.cancel, "c6") == 0) { r.reply.on("-"); sched.drain(); }
        }
        int boundAsks = hand.count(OUTCOME, "c6");
        Long at = doors.cancelAt.get("c6");
        check("O2.bound", doors.n(doors.cancel, "c6") == 1 && at != null && at - t0 <= ChooserSignal.ANSWER_MS
                && at - t0 >= ChooserSignal.ANSWER_MS - ChooserSignal.POLL_MS && boundAsks >= 50 && boundAsks <= 61,
                "cancel " + doors.n(doors.cancel, "c6") + " at " + (at == null ? null : at - t0) + " asks " + boundAsks);
        sched.advance(60_000);
        check("O2.bound.stops", hand.count(OUTCOME, "c6") == boundAsks && sched.delayed.isEmpty(),
                "asks " + boundAsks + " -> " + hand.count(OUTCOME, "c6"));

        // O2.bound.silent: OUTCOME is never answered: each ask's own bound reads as WAIT; cancel still by ANSWER_MS.
        fresh();
        t0 = sched.now;
        answer("c7");
        reply(ACCEPT, "c7", "sent");
        sched.advance(120_000);
        at = doors.cancelAt.get("c7");
        check("O2.bound.silent", doors.n(doors.cancel, "c7") == 1 && at != null
                && at - t0 <= ChooserSignal.ANSWER_MS + ChooserSignal.POLL_MS && hand.count(OUTCOME, "c7") >= 2
                && sched.delayed.isEmpty(),
                "cancel " + doors.n(doors.cancel, "c7") + " at " + (at == null ? null : at - t0) + " asks "
                + hand.count(OUTCOME, "c7"));

        // O2.localEnd: Hang up while an ACTIVE ask is in flight: its late "ended" does nothing, no poll follows.
        fresh();
        answer("c8");
        reply(ACCEPT, "c8", "sent");
        sched.advance(500);
        reply(OUTCOME, "c8", "won");
        sched.advance(1000);
        int before = hand.count(OUTCOME, "c8");
        doors.state.put("c8", RingRace.State.ENDED);    // RingRace.localHangup, before the service's sendEnd
        sig.sendEnd("c8");
        reply(OUTCOME, "c8", "ended");
        sched.advance(60_000);
        check("O2.localEnd", doors.n(doors.ended, "c8") == 0 && hand.count(OUTCOME, "c8") == before
                && hand.count(HANGUP, "c8") == 1 && sched.delayed.isEmpty(),
                "ended " + doors.n(doors.ended, "c8") + " asks " + before + " -> " + hand.count(OUTCOME, "c8")
                + " hangups " + hand.count(HANGUP, "c8"));

        // O2.dupAccept: a second sendAccept for the same call hands nothing and starts no second chain.
        fresh();
        answer("c9");
        sig.sendAccept("c9");
        reply(ACCEPT, "c9", "sent");
        sched.advance(500);
        check("O2.dupAccept", hand.count(ACCEPT, "c9") == 1 && hand.count(OUTCOME, "c9") == 1,
                "accepts " + hand.count(ACCEPT, "c9") + " asks " + hand.count(OUTCOME, "c9"));

        // O2.notAccepted: sendAccept for a call that is not ACCEPT_SENT hands nothing.
        doors.state.put("c9x", RingRace.State.RINGING);
        sig.sendAccept("c9x");
        check("O2.notAccepted", hand.count(ACCEPT, "c9x") == 0, "accepts " + hand.count(ACCEPT, "c9x"));

        // O2.replace: a new call's accept stops the old chain; the old call's late reply does nothing.
        fresh();
        answer("c10");
        reply(ACCEPT, "c10", "sent");
        sched.advance(500);
        doors.state.put("c10", RingRace.State.CANCELLED);
        answer("c11");
        reply(OUTCOME, "c10", "won");
        sched.advance(10_000);
        check("O2.replace", doors.n(doors.won, "c10") == 0 && hand.count(OUTCOME, "c10") == 1
                && hand.count(ACCEPT, "c11") == 1, "won " + doors.n(doors.won, "c10") + " asks "
                + hand.count(OUTCOME, "c10"));

        // O2.stateChanged: the ring is cancelled from the push side while waiting: the next poll asks nothing.
        fresh();
        answer("c12");
        reply(ACCEPT, "c12", "sent");
        sched.advance(500);
        reply(OUTCOME, "c12", "-");
        doors.state.put("c12", RingRace.State.CANCELLED);
        sched.advance(60_000);
        check("O2.stateChanged", hand.count(OUTCOME, "c12") == 1 && doors.n(doors.cancel, "c12") == 0
                && sched.delayed.isEmpty(), "asks " + hand.count(OUTCOME, "c12"));

        // O2.activeStateChanged: the active call ends here without a hang-up (a local failure, RingRace.release):
        // the ACTIVE poll asks nothing more, and never calls ended.
        fresh();
        answer("c15");
        reply(ACCEPT, "c15", "sent");
        sched.advance(500);
        reply(OUTCOME, "c15", "won");
        sched.advance(1000);
        reply(OUTCOME, "c15", "-");
        int active = hand.count(OUTCOME, "c15");
        doors.state.put("c15", RingRace.State.ENDED);
        sched.advance(60_000);
        check("O2.activeStateChanged", hand.count(OUTCOME, "c15") == active && doors.n(doors.ended, "c15") == 0
                && sched.delayed.isEmpty(), "asks " + active + " -> " + hand.count(OUTCOME, "c15"));

        // O2.throws: a hand-off that throws reads as no answer: the ring ends, once.
        sched = new FakeScheduler();
        doors = new FakeDoors(sched);
        sig = new ChooserSignal((v, id, r) -> { throw new IllegalStateException("no chooser"); }, sched, doors);
        doors.state.put("c14", RingRace.State.ACCEPT_SENT);
        sig.sendAccept("c14");
        sched.advance(60_000);
        check("O2.throws", doors.n(doors.cancel, "c14") == 1 && sched.delayed.isEmpty(),
                "cancel " + doors.n(doors.cancel, "c14"));
    }

    // ===== O3 =====

    static void o3() {
        fresh();
        sig.sendEnd("c13");
        check("O3.hangup", hand.count(HANGUP, "c13") == 1 && hand.reqs.size() == 1,
                "hangups " + hand.count(HANGUP, "c13") + " requests " + hand.reqs.size());
        reply(HANGUP, "c13", "ok");
        sig.sendEnd("c13");
        sched.advance(60_000);
        check("O3.hangup.once", hand.count(HANGUP, "c13") == 1 && hand.reqs.size() == 1,
                "hangups " + hand.count(HANGUP, "c13") + " requests " + hand.reqs.size());
        // Each call is handed once, across a full memory of other calls.
        for (int i = 0; i < ChooserSignal.HUNG_UP_MAX; i++) sig.sendEnd("h" + i);
        sig.sendEnd("h0");
        sig.sendEnd("h63");
        check("O3.hangup.onceEach", hand.count(HANGUP, "h0") == 1 && hand.count(HANGUP, "h63") == 1
                && hand.reqs.size() == 1 + ChooserSignal.HUNG_UP_MAX, "h0 " + hand.count(HANGUP, "h0") + " requests "
                + hand.reqs.size());
    }

    // ===== O4 =====

    static void o4() {
        TelecomManager tm = new TelecomManager();
        Context.telecom = tm;
        Context ctx = new Context();
        RelayConnectionService svc = new RelayConnectionService();
        sched = new FakeScheduler();
        hand = new FakeHandoff();
        RelayConnectionService.setSignal(new ChooserSignal(hand, sched, ChooserSignal.service()));
        RelayConnectionService.setMedia(null);

        // O4.win: Answer hands RELAY_ACCEPT; "sent", then "won": the call is active with no media.
        RelayConnection r1 = ringAndAnswer(svc, tm, ctx, "call-r1");
        check("O4.accept", hand.count(ACCEPT, "call-r1") == 1
                && RelayConnectionService.RACE.stateOf("call-r1") == RingRace.State.ACCEPT_SENT,
                "accepts " + hand.count(ACCEPT, "call-r1") + " state " + RelayConnectionService.RACE.stateOf("call-r1"));
        reply(ACCEPT, "call-r1", "sent");
        sched.advance(500);
        reply(OUTCOME, "call-r1", "won");
        check("O4.win", r1.active && RelayConnectionService.RACE.stateOf("call-r1") == RingRace.State.ACTIVE
                && !RelayConnectionService.inCallHasCall() && RelayConnectionService.current() == r1,
                "active " + r1.active + " state " + RelayConnectionService.RACE.stateOf("call-r1"));
        sched.advance(1000);
        int asks = hand.count(OUTCOME, "call-r1");
        // O4.hangUp: Hang up ends LOCAL and hands RELAY_HANGUP once; no poll follows; a late "ended" does nothing.
        RelayConnectionService.inCallHangUp();
        RelayConnectionService.inCallHangUp();
        reply(OUTCOME, "call-r1", "ended");
        sched.advance(60_000);
        check("O4.hangUp", r1.endCode == DisconnectCause.LOCAL && hand.count(HANGUP, "call-r1") == 1
                && hand.count(OUTCOME, "call-r1") == asks && RelayConnectionService.current() == null
                && sched.delayed.isEmpty(),
                "endCode " + r1.endCode + " hangups " + hand.count(HANGUP, "call-r1") + " asks " + asks + " -> "
                + hand.count(OUTCOME, "call-r1"));

        // O4.none: the chooser did not send the accept: the ring ends CANCELED.
        RelayConnection r2 = ringAndAnswer(svc, tm, ctx, "call-r2");
        reply(ACCEPT, "call-r2", "none");
        check("O4.none", r2.endCode == DisconnectCause.CANCELED && RelayConnectionService.current() == null,
                "endCode " + r2.endCode);

        // O4.taken: another phone won: ANSWERED_ELSEWHERE.
        RelayConnection r3 = ringAndAnswer(svc, tm, ctx, "call-r3");
        reply(ACCEPT, "call-r3", "sent");
        sched.advance(500);
        reply(OUTCOME, "call-r3", "taken");
        check("O4.taken", r3.endCode == DisconnectCause.ANSWERED_ELSEWHERE && RelayConnectionService.current() == null,
                "endCode " + r3.endCode);

        // O4.ended: phone A ends the active call: REMOTE, and nothing is handed back.
        RelayConnection r4 = ringAndAnswer(svc, tm, ctx, "call-r4");
        reply(ACCEPT, "call-r4", "sent");
        sched.advance(500);
        reply(OUTCOME, "call-r4", "won");
        sched.advance(1000);
        reply(OUTCOME, "call-r4", "ended");
        sched.advance(60_000);
        check("O4.ended", r4.endCode == DisconnectCause.REMOTE && hand.count(HANGUP, "call-r4") == 0
                && RelayConnectionService.current() == null && sched.delayed.isEmpty(),
                "endCode " + r4.endCode + " hangups " + hand.count(HANGUP, "call-r4"));
    }

    static RelayConnection ringAndAnswer(RelayConnectionService svc, TelecomManager tm, Context ctx, String id) {
        RelayConnectionService.ring(ctx, id, "+15550199", "Work SIM");
        Connection c = svc.onCreateIncomingConnection(tm.lastAccount, new ConnectionRequest(tm.lastAccount, tm.lastExtras));
        if (!(c instanceof RelayConnection)) throw new IllegalStateException("no ringing connection for a case");
        RelayConnection rc = (RelayConnection) c;
        RelayConnectionService.localAnswer(rc);
        sched.drain();
        return rc;
    }
}
