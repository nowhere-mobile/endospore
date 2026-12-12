package com.nowhere.chooser;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.util.Log;

import java.util.Collections;
import java.util.List;
import java.util.concurrent.atomic.AtomicReference;

/**
 * NWP-20261220-18: the call relay's hand-off from the relay app to the agent on phone B (R4b, docs/call-relay.md 4.3,
 * 6.2). The daemon socket admits only the chooser's appId (core/agent/relay_open.go), so com.nowhere.relay reaches
 * RELAY-HERE (RELAY-STATUS before NWP-20261227-11), RELAY-OPEN and RELAY-PUSH through this receiver, in the session user's chooser, and keeps its push endpoint here
 * for Profile > Calls' RELAY-PAIR.
 *
 * The contract (the relay app's side is R4Ba's): exported only behind com.nowhere.chooser.permission.RELAY, a
 * SIGNATURE permission, with no intent filter; the relay app sends an ordered broadcast of an explicit intent in its
 * own user and reads the result data:
 *   RELAY_STATE    (no extras)      -> "on <base64 blob>" / "on -" / "off" / "unknown" (RelayCalls.hereWord of
 *                                      RELAY-HERE's first line, asked again while BUSY; NWP-20261227-11)
 *   RELAY_OPEN     "ring" = base64  -> RELAY-OPEN's first reply line; "" when the ring is not one sealed ring
 *                                      (RelayCalls.openFrame) or the daemon did not answer
 *   RELAY_ENDPOINT "endpoint"       -> "ok" when stored ("" clears it), "bad" when RelayCalls.endpointOk refuses it
 *   RELAY_PUSH     "push", "prior"  -> the base64 of the registration the vault kept / "own" / "bad" (RelayCalls
 *                                      .pushFrame and .pushReply of RELAY-PUSH, asked again while BUSY; NWP-20261227-11)
 *   RELAY_ACCEPT   "call" = id hex  -> "sent" / "none" (RELAY-ACCEPT through RelayCalls.acceptFrame and acceptWord)
 *   RELAY_OUTCOME  "call" = id hex  -> phone B's class, "-" or "unknown" (RELAY-OUTCOME of role b, RelayCalls
 *                                      .outcomeFrame and outcomeWord)
 *   RELAY_HANGUP   "call" = id hex  -> "ok" / "none" (RELAY-HANGUP through RelayCalls.hangupFrame and hangupWord)
 * The last three are NWP-20261227-15's (call relay R5b, docs/call-relay.md 5.1, 5.4): the agent answers them only for
 * the session that opened the ring (core/agent/relay_verbs.go). A call id that RelayCalls.isId refuses sends nothing.
 *
 * NWP-20261227-11 (docs/product-decisions.md, 2026-12-07): the profile's vault keeps ONE ring address, the relay app's
 * NowherePush registration, first-wins: RELAY_PUSH hands this phone's in and answers the one kept, which the relay app
 * adopts; RELAY_STATE answers from RELAY-HERE, so a phone set not to ring, and the SIM's own phone, read "off". The
 * registration is a stream credential: no log line names it. RELAY_ENDPOINT stays for an older relay app; the agent
 * answers it OK OWN on the SIM's own phone, which writes nothing and still answers "ok" here (the vault write is
 * repairLater's, after the answer).
 *
 * In user 0 (the gate) it answers "unknown" / "" / "bad" / "bad" / "none" / "unknown" / "none" and sends nothing: only
 * a session has a profile to ask for.
 * Every daemon round trip and the preference write run on a new thread under goAsync(), never the main thread.
 * RelayCalls.within gives the result exactly once: the worker's answer, or the refusal at DEADLINE_MS, so a slow
 * connect followed by a slow read cannot hold the broadcast past its time limit. A late endpoint write can still land
 * after a "bad" answer: the stored endpoint is then the one the relay app sent, and the next RELAY-PAIR carries it. Log lines
 * name the action by a fixed word or an exception's class, never the ring, a reply, the endpoint or a SIM.
 *
 * NWP-20261221-05 (R4b's endpoint re-send, docs/call-relay.md 4.3, 6.2): when a committed endpoint REPLACES another one
 * stored in this session (RelayCalls.rotated), store() starts one re-pair thread, outside RelayCalls.within's work, so
 * the "ok" answer is given as before, inside the deadline. That thread reads RELAY-STATUS and sends RELAY-PAIR with the
 * new endpoint for every SIM listed on (RelayCalls.onSims). Each RELAY-PAIR mints a new device key and re-seals the
 * profile's vault entry (core/agent/relay_pair.go), exactly as a flip of a Profile > Calls switch does; a rotation now
 * does it unasked. Only the phone that holds the binding (phone A) has a local pairing, so on a phone B RELAY-STATUS
 * lists none and nothing is sent. A rotation on a phone B is built since NWP-20261224-11 (docs/product-decisions.md,
 * 2026-12-01, answer 1): the same thread first keeps every non-empty committed endpoint, a first one in a session
 * included, in the profile's vault (RELAY-ENDPOINT through RelayCalls.endpointFrame; the agent answers OK UNCHANGED and
 * writes nothing when the vault holds it already, or when the profile never turned the relay on), and only then
 * re-pairs when the endpoint rotated. One thread, so the two vault verbs never race each other for the agent's BUSY
 * lock. Phone A's session chooser reads the vault's endpoint at every sign-in (repairAtSignIn, from CredentialService's
 * "smsrole" thread) and re-sends it through RELAY-PAIR to every SIM RELAY-STATUS lists on; the agent answers an
 * unchanged pairing OK UNCHANGED, minting no device key and rewriting nothing. Every vault verb is asked again while it
 * answers BUSY (RelayCalls.untilNotBusy). The re-pair thread logs one line of counts and one fixed word, never a SIM,
 * a label, the endpoint or a reply.
 */
public final class RelayHandoffReceiver extends BroadcastReceiver {
    static final String ACTION_STATE = "com.nowhere.chooser.action.RELAY_STATE";
    static final String ACTION_OPEN = "com.nowhere.chooser.action.RELAY_OPEN";
    static final String ACTION_ENDPOINT = "com.nowhere.chooser.action.RELAY_ENDPOINT";
    static final String ACTION_RELAY_PUSH = "com.nowhere.chooser.action.RELAY_PUSH";
    static final String ACTION_ACCEPT = "com.nowhere.chooser.action.RELAY_ACCEPT";
    static final String ACTION_OUTCOME = "com.nowhere.chooser.action.RELAY_OUTCOME";
    static final String ACTION_HANGUP = "com.nowhere.chooser.action.RELAY_HANGUP";
    static final String EXTRA_RING = "ring";
    static final String EXTRA_ENDPOINT = "endpoint";
    static final String EXTRA_PUSH = "push";
    static final String EXTRA_PRIOR = "prior";
    static final String EXTRA_CALL = "call";

    /** The chooser's own preferences in this user: the relay app's ring endpoint (ProfileActivity reads it). */
    static final String PREFS = "relay_handoff";
    static final String KEY_ENDPOINT = "endpoint";

    /** The longest daemon read, inside the 10 s an ordered foreground broadcast is given. */
    static final int READ_CAP_MS = 8000;

    /** The whole hand-off's bound, from goAsync() to finish(): a connect wait (DaemonSocket.CONNECT_CAP_MS) and a read
     *  wait can each take up to 8 s, so only this total keeps the answer inside the foreground broadcast's 10 s. When it
     *  passes, the action's refusal is the answer and the worker's late answer is dropped (RelayCalls.within). */
    static final int DEADLINE_MS = 8000;

    /** RELAY-ENDPOINT, RELAY-STATUS and RELAY-PAIR on a hand-off's thread, and RELAY-HERE and RELAY-PUSH on the
     *  receiver's worker (NWP-20261227-11, inside DEADLINE_MS): 3 asks, 2 s apart, while they answer BUSY. */
    static final int BUSY_ATTEMPTS = 3;
    static final long BUSY_GAP_MS = 2000;

    /** RELAY-ENDPOINT-GET at sign-in: the sign-in's materialise holds the worker lock it answers BUSY on (main.go's
     *  TryLock set) for longer, so 10 asks, 3 s apart. */
    static final int SIGNIN_ATTEMPTS = 10;
    static final long SIGNIN_GAP_MS = 3000;

    private static final String TAG = "NowhereChooser";

    @Override public void onReceive(Context ctx, Intent intent) {
        final String action = intent == null ? null : intent.getAction();
        final String refused = refusal(action);
        if (refused == null) {
            setResultData("");
            return;
        }
        if (android.os.Process.myUserHandle().equals(
                android.os.UserHandle.getUserHandleForUid(android.os.Process.SYSTEM_UID))) {
            setResultData(refused);
            Log.i(TAG, "relay hand-off: refused in user 0 (NWP-20261220-18)");
            return;
        }
        final Context app = ctx.getApplicationContext();
        final String ring = intent.getStringExtra(EXTRA_RING);
        final String endpoint = intent.getStringExtra(EXTRA_ENDPOINT);
        final String blob = intent.getStringExtra(EXTRA_PUSH);
        final String prior = intent.getStringExtra(EXTRA_PRIOR);
        final String call = intent.getStringExtra(EXTRA_CALL);
        final PendingResult pr = goAsync();
        boolean started = RelayCalls.within(() -> {
            try {
                return answer(app, action, ring, endpoint, blob, prior, call);
            } catch (Throwable t) {
                Log.w(TAG, "relay hand-off: failed " + t.getClass().getName());
                return refused;
            }
        }, refused, DEADLINE_MS, out -> {
            pr.setResultData(out);
            pr.finish();
        });
        if (!started) Log.w(TAG, "relay hand-off: no thread (NWP-20261220-18)");
    }

    /** The answer when nothing was asked: "unknown" / "" / "bad" / "bad" / "none" / "unknown" / "none" for the seven
     *  actions, null for any other action. */
    static String refusal(String action) {
        if (ACTION_STATE.equals(action)) return "unknown";
        if (ACTION_OPEN.equals(action)) return "";
        if (ACTION_ENDPOINT.equals(action)) return "bad";
        if (ACTION_RELAY_PUSH.equals(action)) return "bad";
        if (ACTION_ACCEPT.equals(action)) return "none";
        if (ACTION_OUTCOME.equals(action)) return "unknown";
        if (ACTION_HANGUP.equals(action)) return "none";
        return null;
    }

    /** One hand-off, on the worker thread. Every action is named; an action refusal() does not know never gets here
     *  (onReceive answers "" first), and would get "" here too, with nothing sent or written. */
    private static String answer(Context app, String action, String ring, String endpoint, String blob, String prior,
                                 String call) {
        if (ACTION_STATE.equals(action)) {
            Log.i(TAG, "relay hand-off: state (NWP-20261220-18)");
            return state();
        }
        if (ACTION_OPEN.equals(action)) {
            Log.i(TAG, "relay hand-off: open (NWP-20261220-18)");
            return open(ring);
        }
        if (ACTION_RELAY_PUSH.equals(action)) {
            Log.i(TAG, "relay hand-off: push (NWP-20261227-11)");
            return push(blob, prior);
        }
        if (ACTION_ENDPOINT.equals(action)) {
            Log.i(TAG, "relay hand-off: endpoint (NWP-20261220-18)");
            return store(app, endpoint);
        }
        if (ACTION_ACCEPT.equals(action)) {
            Log.i(TAG, "relay hand-off: accept (NWP-20261227-15)");
            return accept(call);
        }
        if (ACTION_OUTCOME.equals(action)) {
            Log.i(TAG, "relay hand-off: outcome (NWP-20261227-15)");
            return outcome(call);
        }
        if (ACTION_HANGUP.equals(action)) {
            Log.i(TAG, "relay hand-off: hangup (NWP-20261227-15)");
            return hangup(call);
        }
        return "";
    }

    /** NWP-20261227-11: RELAY-HERE (one line), asked again while BUSY, read through RelayCalls.hereWord. Before it this
     *  read RELAY-STATUS, whose OK listed the SIMs of phone A, not whether this phone rings. RelayCalls.within's
     *  DEADLINE_MS bounds the whole wait: past it the answer is "unknown", never "off". */
    private static String state() {
        return RelayCalls.hereWord(RelayCalls.untilNotBusy(
                () -> DaemonSocket.roundTrip("RELAY-HERE\n", Math.min(READ_CAP_MS, DaemonReadCap.forRequest("RELAY-HERE\n"))),
                BUSY_ATTEMPTS, RelayHandoffReceiver::pause, BUSY_GAP_MS));
    }

    /** NWP-20261227-11: RELAY-PUSH for the relay app's registration, asked again while BUSY (nothing was written then);
     *  "bad" with no socket when RelayCalls.pushFrame refuses it. The answer is RelayCalls.pushReply's: the registration
     *  the vault kept, never the one asked with by assumption. */
    private static String push(String blob, String prior) {
        final String frame = RelayCalls.pushFrame(blob, prior);
        if (frame == null) return "bad";
        return RelayCalls.pushReply(RelayCalls.untilNotBusy(
                () -> DaemonSocket.roundTrip(frame, Math.min(READ_CAP_MS, DaemonReadCap.forRequest(frame))),
                BUSY_ATTEMPTS, RelayHandoffReceiver::pause, BUSY_GAP_MS));
    }

    /** RELAY-OPEN for one sealed ring; "" when it is not one, or when the daemon did not answer. */
    private static String open(String ring) {
        String frame = RelayCalls.openFrame(ring);
        if (frame == null) return "";
        return DaemonSocket.roundTrip(frame, Math.min(READ_CAP_MS, DaemonReadCap.forRequest(frame)));
    }

    /** NWP-20261227-15: RELAY-ACCEPT for one call; "none" when the id is not one, or the daemon did not send it. */
    private static String accept(String call) {
        String frame = RelayCalls.acceptFrame(call);
        if (frame == null) return "none";
        return RelayCalls.acceptWord(DaemonSocket.roundTrip(frame, Math.min(READ_CAP_MS, DaemonReadCap.forRequest(frame))));
    }

    /** NWP-20261227-15: RELAY-OUTCOME of role b for one call; "unknown" when the id is not one or the reply is not. */
    private static String outcome(String call) {
        String frame = RelayCalls.outcomeFrame(call);
        if (frame == null) return "unknown";
        return RelayCalls.outcomeWord(DaemonSocket.roundTrip(frame, Math.min(READ_CAP_MS, DaemonReadCap.forRequest(frame))));
    }

    /** NWP-20261227-15: RELAY-HANGUP for one call; "none" when the id is not one, or the daemon did not answer OK. */
    private static String hangup(String call) {
        String frame = RelayCalls.hangupFrame(call);
        if (frame == null) return "none";
        return RelayCalls.hangupWord(DaemonSocket.roundTrip(frame, Math.min(READ_CAP_MS, DaemonReadCap.forRequest(frame))));
    }

    /** Keeps the relay app's endpoint for the next RELAY-PAIR: "" clears it; "ok" only when the write landed. A
     *  non-empty endpoint whose write landed also starts repairLater: it is kept in the vault (NWP-20261224-11), and
     *  re-paired when it replaced another stored endpoint (RelayCalls.rotated, NWP-20261221-05). */
    private static String store(Context app, String endpoint) {
        if (!RelayCalls.endpointOk(endpoint)) return "bad";
        final String old = storedEndpoint(app);
        SharedPreferences.Editor e = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit();
        if (endpoint.isEmpty()) e.remove(KEY_ENDPOINT);
        else e.putString(KEY_ENDPOINT, endpoint);
        if (!e.commit()) return "bad";
        if (!endpoint.isEmpty()) repairLater(endpoint, RelayCalls.rotated(old, endpoint));
        return "ok";
    }

    /** NWP-20261221-05: starts the re-pair on its own thread and returns at once; store()'s answer never waits for it.
     *  NWP-20261224-11: the same one thread first keeps the endpoint in the vault (RELAY-ENDPOINT, RelayCalls
     *  .endpointFrame), its answer logged as one fixed word, then re-pairs only when rotated. When the thread does not
     *  start, the endpoint stays stored and the next Profile > Calls RELAY-PAIR carries it. */
    private static void repairLater(final String endpoint, final boolean rotated) {
        try {
            Thread worker = new Thread(() -> {
                try {
                    final String frame = RelayCalls.endpointFrame(endpoint);
                    if (frame != null) {
                        String kept = RelayCalls.untilNotBusy(
                                () -> DaemonSocket.roundTrip(frame, DaemonReadCap.forRequest(frame)),
                                BUSY_ATTEMPTS, RelayHandoffReceiver::pause, BUSY_GAP_MS);
                        if ("OK".equals(kept)) Log.i(TAG, "relay hand-off: vault endpoint written (NWP-20261224-11)");
                        else if ("OK UNCHANGED".equals(kept))
                            Log.i(TAG, "relay hand-off: vault endpoint unchanged (NWP-20261224-11)");
                        else if ("OK OWN".equals(kept)) // done: the SIM's own phone never writes the ring address
                            Log.i(TAG, "relay hand-off: vault endpoint not written on the SIM's own phone (NWP-20261227-11)");
                        else Log.i(TAG, "relay hand-off: vault endpoint not kept (NWP-20261224-11)");
                    }
                } catch (Throwable t) {
                    Log.w(TAG, "relay hand-off: vault endpoint failed " + t.getClass().getName());
                }
                if (rotated) repair(endpoint);
            }, "nowhere-relay-repair");
            worker.setDaemon(true);
            worker.start();
        } catch (Throwable t) {
            Log.w(TAG, "relay hand-off: no re-pair thread " + t.getClass().getName());
        }
    }

    /** NWP-20261224-11: phone A's re-pair at sign-in, on CredentialService's "smsrole" thread (never the gate's). It
     *  returns at once in user 0, before any socket. It reads the vault's endpoint (RELAY-ENDPOINT-GET, asked again
     *  while BUSY: a sign-in's materialise holds the lock) only through RelayCalls.endpointGetReply; an unknown answer
     *  or none sends nothing else, and an endpoint goes to repair(). Safe to run twice: the agent answers an unchanged
     *  pairing OK UNCHANGED and mints nothing. One log line of a fixed word, then repair()'s line of counts. */
    static void repairAtSignIn(Context ctx) {
        if (android.os.Process.myUserHandle().equals(
                android.os.UserHandle.getUserHandleForUid(android.os.Process.SYSTEM_UID))) return;
        String ep = RelayCalls.endpointGetReply(RelayCalls.untilNotBusy(
                () -> DaemonSocket.roundTrip("RELAY-ENDPOINT-GET\n", DaemonReadCap.forRequest("RELAY-ENDPOINT-GET\n")),
                SIGNIN_ATTEMPTS, RelayHandoffReceiver::pause, SIGNIN_GAP_MS));
        if (ep == null) {
            Log.i(TAG, "relay sign-in: vault endpoint unknown (NWP-20261224-11)");
            return;
        }
        if (ep.isEmpty()) {
            Log.i(TAG, "relay sign-in: vault endpoint none (NWP-20261224-11)");
            return;
        }
        Log.i(TAG, "relay sign-in: vault endpoint kept (NWP-20261224-11)");
        repair(ep);
    }

    /** NWP-20261221-05: RELAY-PAIR with the new endpoint for every SIM RELAY-STATUS lists on, on the re-pair thread
     *  or the sign-in's thread only. RELAY-STATUS and each RELAY-PAIR are asked again while they answer BUSY
     *  (NWP-20261224-11); any other reply that is not DONE leaves that pairing as it is: no RELAY-OFF. One log line of
     *  counts. */
    private static void repair(String endpoint) {
        int n = 0;
        int m = 0;
        try {
            final AtomicReference<List<String>> status = new AtomicReference<>(Collections.<String>emptyList());
            RelayCalls.untilNotBusy(() -> {
                List<String> got = DaemonSocket.roundTripLines("RELAY-STATUS\n", DaemonReadCap.LONG_MS);
                status.set(got == null ? Collections.<String>emptyList() : got);
                return got == null || got.isEmpty() ? "" : got.get(0);
            }, BUSY_ATTEMPTS, RelayHandoffReceiver::pause, BUSY_GAP_MS);
            List<String> sims = RelayCalls.onSims(RelayCalls.parse(status.get()));
            m = sims.size();
            for (String iccid : sims) {
                final String frame = RelayCalls.pairFrame(iccid, endpoint);
                if (RelayCalls.toggled(RelayCalls.untilNotBusy(
                        () -> DaemonSocket.roundTrip(frame, DaemonReadCap.forRequest(frame)),
                        BUSY_ATTEMPTS, RelayHandoffReceiver::pause, BUSY_GAP_MS)) == RelayCalls.Toggle.DONE) n++;
            }
        } catch (Throwable t) {
            Log.w(TAG, "relay hand-off: re-pair failed " + t.getClass().getName());
        } finally {
            Log.i(TAG, "relay hand-off: endpoint re-sent to " + n + " of " + m + " pairing(s) (NWP-20261221-05)");
        }
    }

    /** untilNotBusy's gap between two asks. An interrupt ends the wait early and keeps the thread's interrupt flag. */
    private static void pause(long ms) {
        try {
            Thread.sleep(ms);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    /** The stored endpoint, "" when there is none. Reads the disk on first use: call it off the UI thread. */
    static String storedEndpoint(Context ctx) {
        String ep = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY_ENDPOINT, "");
        return ep == null ? "" : ep;
    }
}
