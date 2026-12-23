package com.nowhere.chooser;

import java.util.Arrays;
import java.util.Base64;
import java.util.List;

/**
 * NWP-20261217-11: RelayCalls and SettingsRows.calls, compiled unchanged and run by
 * core/vendor-common/bin/test-relay-calls-java.sh. Exit 1 on any failure. Each check is named "CASE <name>".
 *
 * The replies are the ones core/agent/relay_pair.go writes (RELAY-STATUS: "OK", then "<iccid> on|off <label_b64>";
 * RELAY-PAIR / RELAY-OFF: one line), as DaemonSocket.roundTripLines and sendDaemon hand them over (trimmed).
 */
public class RelayCallsCases {
    static int fails = 0;

    static final String ICCID1 = "89440000000000000731";
    static final String ICCID2 = "89440000000000000742";

    static String b64(String s) {
        return Base64.getEncoder().encodeToString(s.getBytes(java.nio.charset.StandardCharsets.UTF_8));
    }

    static void check(String name, boolean ok, String got) {
        if (ok) System.out.println("--- PASS: CASE " + name);
        else { System.out.println("--- FAIL: CASE " + name + ": " + got); fails++; }
    }

    static String show(List<RelayCalls.Row> rows) {
        StringBuilder b = new StringBuilder("[");
        for (RelayCalls.Row r : rows) b.append(r.iccid).append('/').append(r.on).append('/').append(r.label).append(' ');
        return b.append(']').toString();
    }

    /** Every answer within() gives, the first one's thread, and a wait for the first. */
    static final class Answers implements java.util.function.Consumer<String> {
        final List<String> got = new java.util.ArrayList<>();
        final java.util.concurrent.CountDownLatch one = new java.util.concurrent.CountDownLatch(1);
        volatile Thread thread;

        @Override public void accept(String s) {
            synchronized (got) {
                if (got.isEmpty()) thread = Thread.currentThread();
                got.add(s);
            }
            one.countDown();
        }

        String first(long waitMs) {
            try {
                one.await(waitMs, java.util.concurrent.TimeUnit.MILLISECONDS);
            } catch (InterruptedException e) {
                return "interrupted";
            }
            synchronized (got) { return got.isEmpty() ? "no answer" : got.get(0); }
        }

        int count() { synchronized (got) { return got.size(); } }
    }

    static long ms(long t0) { return (System.nanoTime() - t0) / 1_000_000; }

    static void sleepMs(long n) {
        if (n <= 0) return;
        try { Thread.sleep(n); } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
    }

    /** untilNotBusy over the replies in order (gap 2000 ms): "<last reply> <n> calls <k> sleeps of <total ms>". */
    static String busyRun(String[] replies, int attempts) {
        final int[] calls = { 0 };
        final long[] slept = { 0, 0 };
        String got = RelayCalls.untilNotBusy(() -> replies[Math.min(calls[0]++, replies.length - 1)], attempts,
                ms -> { slept[0]++; slept[1] += ms; }, 2000);
        return got + " " + calls[0] + " calls " + slept[0] + " sleeps of " + slept[1];
    }

    /** NWP-20270101-13: one CallsWait.untilFree run. replies[i] answers ask i (the last repeats until ask stopAt, then
     *  "STOP", so a mutant that ignores a limit ends and is read as wrong, never hangs); wanted turns false once
     *  wantedUntil asks were made (0: always wanted). Gives "<reply> <n> calls <k> sleeps of <ms> <f> first". */
    static String waitRun(String[] replies, int wantedUntil, int maxBusy, int maxEmpty) {
        final int stopAt = 5000;
        final int[] calls = { 0 }, firsts = { 0 };
        final long[] slept = { 0, 0 };
        String got = CallsWait.untilFree(() -> {
            int i = calls[0]++;
            return i >= stopAt ? "STOP" : replies[Math.min(i, replies.length - 1)];
        }, () -> wantedUntil == 0 || calls[0] < wantedUntil, () -> firsts[0]++,
                ms -> { slept[0]++; slept[1] += ms; }, 7, maxBusy, maxEmpty);
        return got + " " + calls[0] + " calls " + slept[0] + " sleeps of " + slept[1] + " " + firsts[0] + " first";
    }

    public static void main(String[] a) {
        // R1: an OK reply with two SIMs -> two rows, their states and labels.
        List<RelayCalls.Row> rows = RelayCalls.parse(Arrays.asList("OK",
                ICCID1 + " on " + b64("Work SIM été"), ICCID2 + " off " + b64("Home")));
        check("R1-two-sims", rows.size() == 2
                && rows.get(0).iccid.equals(ICCID1) && rows.get(0).on && "Work SIM été".equals(rows.get(0).label)
                && rows.get(1).iccid.equals(ICCID2) && !rows.get(1).on && "Home".equals(rows.get(1).label)
                && RelayCalls.shows(rows), show(rows));
        // An OK with no SIM: no row.
        rows = RelayCalls.parse(Arrays.asList("OK"));
        check("R1-ok-no-sim", rows.isEmpty() && !RelayCalls.shows(rows), show(rows));

        // R2: every non-OK first line -> no rows, shows false, even with SIM-shaped lines after it.
        for (String first : new String[]{"OFF", "BUSY", "DENIED", "ERR-NOTSTORED", "ERR-NOSESSION", "ERR", "", "OK UNCHANGED", "ok"}) {
            rows = RelayCalls.parse(Arrays.asList(first, ICCID1 + " on " + b64("Work")));
            check("R2-not-ok-" + (first.isEmpty() ? "empty" : first.replace(' ', '_')), rows.isEmpty() && !RelayCalls.shows(rows), show(rows));
        }
        rows = RelayCalls.parse(null);
        check("R2-not-ok-null", rows.isEmpty() && !RelayCalls.shows(rows), show(rows));
        rows = RelayCalls.parse(Arrays.<String>asList());
        check("R2-not-ok-no-line", rows.isEmpty() && !RelayCalls.shows(rows), show(rows));
        check("R2-shows-null", !RelayCalls.shows(null), "shows(null) true");

        // R3: a two-field (old agent) line, a state "maybe", a line with no state and a four-field line are skipped.
        rows = RelayCalls.parse(Arrays.asList("OK", ICCID1 + " on", ICCID2 + " maybe " + b64("Home"),
                ICCID1 + "  " + b64("Home"), ICCID2 + " on " + b64("Home") + " extra"));
        check("R3-bad-lines-skipped", rows.isEmpty() && !RelayCalls.shows(rows), show(rows));
        rows = RelayCalls.parse(Arrays.asList("OK", ICCID1 + " maybe " + b64("Work"), ICCID2 + " off " + b64("Home")));
        check("R3-good-line-kept", rows.size() == 1 && rows.get(0).iccid.equals(ICCID2) && !rows.get(0).on, show(rows));

        // R4: "-" and an undecodable label -> the row stays, its label null.
        rows = RelayCalls.parse(Arrays.asList("OK", ICCID1 + " on -", ICCID2 + " off %%not-base64%%"));
        check("R4-null-labels", rows.size() == 2 && rows.get(0).label == null && rows.get(0).on
                && rows.get(1).label == null && !rows.get(1).on, show(rows));

        // R5 / R6: toggled.
        for (String r : new String[]{"OK", "OK UNCHANGED"})
            check("R5-done-" + r.replace(' ', '_'), RelayCalls.toggled(r) == RelayCalls.Toggle.DONE, String.valueOf(RelayCalls.toggled(r)));
        for (String r : new String[]{"ERR-NOTOWNER", "ERR-OFF", "BUSY", "ERR", "DENIED", "ERR-NOTSTORED", "OFF", "", null})
            check("R6-revert-" + (r == null ? "null" : r.isEmpty() ? "empty" : r),
                    RelayCalls.toggled(r) == RelayCalls.Toggle.REVERT, String.valueOf(RelayCalls.toggled(r)));

        // R7 / R8: SettingsRows.calls -- a stored, online session with a name only.
        check("R7-calls-local", !SettingsRows.calls("LOCAL", false, true), "true for a throwaway (LOCAL)");
        check("R7-calls-offline", !SettingsRows.calls("LOCAL", true, true), "true for an offline sign-in (LOCAL + offline)");
        check("R7-calls-stored-offline", !SettingsRows.calls("STORED", true, true), "true for STORED + offline");
        check("R7-calls-unknown", !SettingsRows.calls("UNKNOWN", false, true) && !SettingsRows.calls("CHECKING", false, true)
                && !SettingsRows.calls(null, false, true) && !SettingsRows.calls("", false, true), "true for an unproven type");
        check("R7-calls-no-name", !SettingsRows.calls("STORED", false, false), "true without a name");
        check("R8-calls-stored-online", SettingsRows.calls("STORED", false, true), "false for a stored, online session");

        // ---- NWP-20261128-67: the hand-off's requests and replies (core/agent/relay_ring_verb.go) ----
        final String ID = "0123456789abcdef0123456789abcdef", RV = "fedcba9876543210fedcba9876543210";

        // R9: the RELAY-RING frame -- five argument lines, the number's separators dropped, the two bits.
        String fr = RelayCalls.ringFrame(ICCID1, "+1 (555) 010-0199", 0, false, false);
        check("R9-frame", ("RELAY-RING\n" + ICCID1 + "\n+15550100199\n0\n0\n0\n").equals(fr), String.valueOf(fr));
        fr = RelayCalls.ringFrame(" " + ICCID1 + "F ", "*86#", 0, true, false);
        check("R9-frame-other-call", ("RELAY-RING\n" + ICCID1 + "F\n*86#\n0\n1\n0\n").equals(fr), String.valueOf(fr));
        fr = RelayCalls.ringFrame(ICCID1, "911", 0, false, true);
        check("R9-frame-emergency", ("RELAY-RING\n" + ICCID1 + "\n911\n0\n0\n1\n").equals(fr), String.valueOf(fr));
        fr = RelayCalls.ringFrame(ICCID1, "5550100", 10, false, false);
        check("R9-frame-front-user", ("RELAY-RING\n" + ICCID1 + "\n5550100\n10\n0\n0\n").equals(fr), String.valueOf(fr));

        // R10: a number that cannot go on the wire is sent empty -- the call still rings, with no number -- and a
        // newline in it can never add a line to the frame.
        StringBuilder long65 = new StringBuilder();
        for (int i = 0; i < 65; i++) long65.append('1');
        String[] badNumbers = {null, "", "anonymous", "555\n1\n1", "555\r0", "+44 20 7946 0958 ext 2", long65.toString()};
        for (int i = 0; i < badNumbers.length; i++) {
            fr = RelayCalls.ringFrame(ICCID1, badNumbers[i], 0, false, false);
            check("R10-number-empty-" + i, ("RELAY-RING\n" + ICCID1 + "\n\n0\n0\n0\n").equals(fr), String.valueOf(fr));
        }
        check("R10-number-64-kept", RelayCalls.wireNumber(long65.substring(1)).length() == 64, RelayCalls.wireNumber(long65.substring(1)));

        // R11: no SIM to look up, or a front user that is not a user id -> no request.
        String[] badSims = {null, "", "   ", "8944 0000", "8944\n0000", "89440000000000000731;1", "123456789012345678901234567890123"};
        for (int i = 0; i < badSims.length; i++)
            check("R11-no-frame-sim-" + i, RelayCalls.ringFrame(badSims[i], "5550100", 0, false, false) == null,
                    String.valueOf(RelayCalls.ringFrame(badSims[i], "5550100", 0, false, false)));
        check("R11-no-frame-user", RelayCalls.ringFrame(ICCID1, "5550100", -1, false, false) == null, "a frame for user -1");

        // R12: RELAY-RING replies.
        RelayCalls.Ring g = RelayCalls.ringReply("OK ring " + ID + " " + RV + " 1/2");
        check("R12-ring", "ring".equals(g.cls) && ID.equals(g.callId) && g.sent == 1 && g.targets == 2, g.cls + " " + g.callId);
        check("R12-ring-log", "ring 1/2".equals(RelayCalls.logWords(g)), RelayCalls.logWords(g));
        for (String c : RelayCalls.RING_CLASSES) {
            g = RelayCalls.ringReply("OK " + c);
            check("R12-class-" + c, c.equals(g.cls) && g.callId == null && c.equals(RelayCalls.logWords(g)), g.cls);
        }
        String[][] shared = {{"ERR-OFF", "off"}, {"DENIED", "denied"}, {"ERR", "err"}, {"", "no-answer"}};
        for (String[] s : shared) {
            g = RelayCalls.ringReply(s[0]);
            check("R12-" + s[1], s[1].equals(g.cls) && g.callId == null, g.cls);
        }
        check("R12-null", "no-answer".equals(RelayCalls.ringReply(null).cls), RelayCalls.ringReply(null).cls);
        String[] junk = {"OK ring " + ID.toUpperCase() + " " + RV + " 1/1", "OK ring " + ID.substring(1) + " " + RV + " 1/1",
                "OK ring " + ID + " " + RV + " 3/2", "OK ring " + ID + " " + RV + " 1/2 extra", "OK ring " + ID + " " + RV + " 1",
                "OK ring " + ID + " " + RV + " -1/2", "OK ring " + ID + "  " + RV + " 1/2", "OK ring", "OK bogus", "OK  unbound",
                "ok unbound", "OK ring " + ID + " " + RV + " 1/2/3", "ERR-NOCALL", "OK cancel 1/1"};
        for (int i = 0; i < junk.length; i++) {
            g = RelayCalls.ringReply(junk[i]);
            check("R12-unknown-" + i, "unknown".equals(g.cls) && g.callId == null && "unknown".equals(RelayCalls.logWords(g)), g.cls);
        }

        // R13: the cancel frame and its replies.
        check("R13-cancel-frame", ("RELAY-RING-CANCEL\n" + ID + "\n").equals(RelayCalls.cancelFrame(ID)), String.valueOf(RelayCalls.cancelFrame(ID)));
        for (String bad : new String[]{null, "", ID.toUpperCase(), ID + "0", ID.substring(2), ID.replace('a', 'g'), ID.substring(1) + "\n"})
            check("R13-no-cancel-frame-" + (bad == null ? "null" : bad.length()), RelayCalls.cancelFrame(bad) == null,
                    String.valueOf(RelayCalls.cancelFrame(bad)));
        g = RelayCalls.cancelReply("OK cancel 2/2");
        check("R13-cancel", "cancel".equals(g.cls) && g.sent == 2 && g.targets == 2 && "cancel 2/2".equals(RelayCalls.logWords(g)), g.cls);
        String[][] cancels = {{"ERR-NOCALL", "no-call"}, {"ERR-OFF", "off"}, {"DENIED", "denied"}, {"ERR", "err"}, {"", "no-answer"},
                {"OK cancel 3/2", "unknown"}, {"OK cancel", "unknown"}, {"OK ring " + ID + " " + RV + " 1/1", "unknown"}, {"OK unbound", "unknown"}};
        for (String[] s : cancels) {
            g = RelayCalls.cancelReply(s[0]);
            check("R13-cancel-" + s[1] + "-" + s[0].length(), s[1].equals(g.cls) && g.callId == null, g.cls);
        }
        check("R13-cancel-null", "no-answer".equals(RelayCalls.cancelReply(null).cls), RelayCalls.cancelReply(null).cls);

        // ---- NWP-20261220-18: the relay app's hand-off through the session chooser (call relay R4b) ----

        // R14: endpointOk mirrors relayEndpointOK (core/agent/relay_pair.go): "" or https://, at most 1024 UTF-8 bytes,
        // no '|', no white space, no control character, no U+FFFD; an unpaired surrogate and null are refused too.
        StringBuilder e1016 = new StringBuilder();
        for (int i = 0; i < 508; i++) e1016.append('é'); // 2 UTF-8 bytes each: 8 + 1016 = 1024
        StringBuilder a1016 = new StringBuilder();
        for (int i = 0; i < 1016; i++) a1016.append('a');
        String[] goodEp = {"", "https://push.example/up?token=AbC-12_x", "https://" + a1016, "https://" + e1016,
                "https://hé.example/🔔", "https://push.example/" + new String(Character.toChars(0x1D800)),
                "https://push.example/" + new String(Character.toChars(0x1DFFF)) + new String(Character.toChars(0x10FFFF))};
        for (int i = 0; i < goodEp.length; i++)
            check("R14-endpoint-ok-" + i, RelayCalls.endpointOk(goodEp[i]), "refused " + goodEp[i].length() + " chars");
        String[] badEp = {null, "http://push.example/up", "https://", "HTTPS://push.example", "ftp://x", " https://x",
                "https://a b", "https://a|b", "https://a\tb", "https://a\nb", "https://a\rb", "https://a\u000bb",
                "https://a\u0085b", "https://a b", "https://a b", "https://a b", "https://a b",
                "https://a b", "https://a　b", "https://a\u0000b", "https://a\u0007b", "https://a\u007fb",
                "https://a\u009fb", "https://a�b", "https://a\ud800b", "https://a\udc00", "https://" + a1016 + "a",
                "https://" + e1016 + "a"};
        for (int i = 0; i < badEp.length; i++)
            check("R14-endpoint-refused-" + i, !RelayCalls.endpointOk(badEp[i]), "accepted endpoint " + i);

        // R15: openFrame takes only canonical NO_WRAP base64 of exactly 572 bytes (relayRingSealedSize).
        byte[] ring = new byte[572];
        for (int i = 0; i < ring.length; i++) ring[i] = (byte) (i * 37 + 0xfb);
        String b = Base64.getEncoder().encodeToString(ring);
        check("R15-572", ("RELAY-OPEN\n" + b + "\n").equals(RelayCalls.openFrame(b)), String.valueOf(RelayCalls.openFrame(b)));
        check("R15-size", RelayCalls.RING_SEALED_SIZE == 572, String.valueOf(RelayCalls.RING_SEALED_SIZE));
        String hasPlusSlash = b.indexOf('+') >= 0 && b.indexOf('/') >= 0 ? "yes" : "no";
        check("R15-alphabet-fixture", "yes".equals(hasPlusSlash), "the fixture has no + and /: " + b);
        String[] badRing = {null, "", Base64.getEncoder().encodeToString(Arrays.copyOf(ring, 571)),
                Base64.getEncoder().encodeToString(Arrays.copyOf(ring, 573)),
                Base64.getMimeEncoder().encodeToString(ring), b + "\n", b.substring(0, 100) + "\n" + b.substring(100),
                " " + b, b.replace('+', '-').replace('/', '_'), b.substring(0, b.length() - 1),
                b.substring(0, b.length() - 2) + (char) (b.charAt(b.length() - 2) + 1) + "=", b + "=", b + "AAAA",
                b.substring(0, 10) + "*" + b.substring(11)};
        for (int i = 0; i < badRing.length; i++)
            check("R15-no-frame-" + i, RelayCalls.openFrame(badRing[i]) == null, "a frame for bad ring " + i);

        // R16: stateWord is gone (NWP-20261227-11): RELAY_STATE answers from RELAY-HERE through hereWord (H1).

        // R17: pairFrame -- the endpoint line carries a valid endpoint, else it is empty.
        String ep = "https://push.example/up?token=AbC";
        check("R17-pair-endpoint", ("RELAY-PAIR\n" + ICCID1 + "\n" + ep + "\n").equals(RelayCalls.pairFrame(ICCID1, ep)),
                RelayCalls.pairFrame(ICCID1, ep));
        check("R17-pair-empty", ("RELAY-PAIR\n" + ICCID1 + "\n\n").equals(RelayCalls.pairFrame(ICCID1, "")), RelayCalls.pairFrame(ICCID1, ""));
        String sup = "https://push.example/" + new String(Character.toChars(0x1D800)); // U+1D800: a pair, not a lone D800
        check("R17-pair-supplementary", ("RELAY-PAIR\n" + ICCID1 + "\n" + sup + "\n").equals(RelayCalls.pairFrame(ICCID1, sup)),
                "the endpoint line is not the U+1D800 endpoint");
        String[] badPair = {"http://push.example/up", "https://a\nERR", "https://a|b", null, "https://"};
        for (int i = 0; i < badPair.length; i++)
            check("R17-pair-invalid-" + i, ("RELAY-PAIR\n" + ICCID1 + "\n\n").equals(RelayCalls.pairFrame(ICCID1, badPair[i])),
                    String.valueOf(RelayCalls.pairFrame(ICCID1, badPair[i])));

        // R18: within -- exactly one answer, by the deadline, never on the caller's thread. The slow work is a connect
        // wait then a read wait, as DaemonSocket's two 8 s caps can add up past the broadcast's 10 s, scaled down.
        final long d = 300;
        Answers late = new Answers();
        long t0 = System.nanoTime();
        boolean started = RelayCalls.within(() -> { Thread.sleep(150); Thread.sleep(600); return "on"; }, "unknown", d, late);
        long back = ms(t0);
        check("R18-caller-returns", started && back < 100, "started " + started + ", returned after " + back + " ms");
        String got = late.first(3000);
        long at = ms(t0);
        check("R18-deadline", "unknown".equals(got) && at >= d - 20 && at < d + 250, got + " after " + at + " ms");
        check("R18-not-caller-thread", late.thread != null && late.thread != Thread.currentThread(), "answered on the caller's thread");
        sleepMs(900 - ms(t0)); // past the slow work's own (late) answer
        check("R18-once-late", late.count() == 1, late.count() + " answers");

        Answers fast = new Answers();
        t0 = System.nanoTime();
        RelayCalls.within(() -> "on", "unknown", d, fast);
        got = fast.first(3000);
        check("R18-fast", "on".equals(got) && ms(t0) < d, got + " after " + ms(t0) + " ms");
        Answers threw = new Answers(), none = new Answers();
        RelayCalls.within(() -> { throw new IllegalStateException("x"); }, "bad", d, threw);
        RelayCalls.within(() -> null, "", d, none);
        check("R18-throws", "bad".equals(threw.first(3000)), String.valueOf(threw.first(0)));
        check("R18-null", "".equals(none.first(3000)), String.valueOf(none.first(0)));
        sleepMs(d + 200); // past every deadline: the deadline thread must not answer again
        check("R18-once-fast", fast.count() == 1 && threw.count() == 1 && none.count() == 1,
                fast.count() + "/" + threw.count() + "/" + none.count() + " answers");

        // R19 (NWP-20261221-05): rotated -- only a changed, valid endpoint replacing a stored one inside the session.
        String e1 = "https://push.example/up?token=one", e2 = "https://push.example/up?token=two";
        check("R19-first-endpoint", !RelayCalls.rotated("", e1), "a first endpoint (the sign-in case) read as a rotation");
        check("R19-null-stored", !RelayCalls.rotated(null, e1), "a null stored endpoint read as a rotation");
        check("R19-cleared", !RelayCalls.rotated(e1, ""), "a cleared endpoint read as a rotation");
        check("R19-null-incoming", !RelayCalls.rotated(e1, null), "a null endpoint read as a rotation");
        check("R19-unchanged", !RelayCalls.rotated(e1, e1), "an unchanged endpoint read as a rotation");
        check("R19-changed", RelayCalls.rotated(e1, e2), "a changed endpoint not read as a rotation");
        check("R19-invalid", !RelayCalls.rotated(e1, "http://x"), "an endpoint endpointOk refuses read as a rotation");

        // R20 (NWP-20261221-05): onSims -- the ICCIDs of the rows that are on, in order; none for a reply that is not OK.
        List<String> on = RelayCalls.onSims(RelayCalls.parse(Arrays.asList("OK", ICCID1 + " on -", ICCID2 + " off -")));
        check("R20-on-only", on.equals(Arrays.asList(ICCID1)), String.valueOf(on));
        List<String> both = RelayCalls.onSims(RelayCalls.parse(Arrays.asList("OK", ICCID2 + " on -", ICCID1 + " on -")));
        check("R20-order", both.equals(Arrays.asList(ICCID2, ICCID1)), String.valueOf(both));
        List<String> off = RelayCalls.onSims(RelayCalls.parse(Arrays.asList("OFF")));
        check("R20-OFF-empty", off.isEmpty(), String.valueOf(off));
        check("R20-null-empty", RelayCalls.onSims(null).isEmpty(), "rows from null");

        // R21 (NWP-20261223-04, R5a phone A's carrier leg): wireState with Telecom's own Call.STATE_* values. Only ACTIVE
        // is up and only DISCONNECTED is ended; "not up is NOT ended" (CarrierLeg).
        final int NEW = 0, DIALING = 1, RINGING = 2, HOLDING = 3, ACTIVE = 4, DISCONNECTED = 7, CONNECTING = 9,
                DISCONNECTING = 10;
        int[][] ws = { {ACTIVE, RelayCarrierWire.STATE_UP}, {DISCONNECTED, RelayCarrierWire.STATE_ENDED},
                {RINGING, RelayCarrierWire.STATE_PENDING}, {DIALING, RelayCarrierWire.STATE_PENDING},
                {HOLDING, RelayCarrierWire.STATE_PENDING}, {NEW, RelayCarrierWire.STATE_PENDING},
                {CONNECTING, RelayCarrierWire.STATE_PENDING}, {DISCONNECTING, RelayCarrierWire.STATE_PENDING} };
        String[] wsName = { "ACTIVE", "DISCONNECTED", "RINGING", "DIALING", "HOLDING", "NEW", "CONNECTING", "DISCONNECTING" };
        for (int i = 0; i < ws.length; i++) {
            int wired = RelayCarrierWire.wireState(ws[i][0], ACTIVE, DISCONNECTED);
            check("R21-wire-" + wsName[i], wired == ws[i][1], "wireState(" + wsName[i] + ") = " + wired + ", want " + ws[i][1]);
        }
        check("R21-codes", RelayCarrierWire.STATE_PENDING == 0 && RelayCarrierWire.STATE_UP == 1
                && RelayCarrierWire.STATE_ENDED == 2 && RelayCarrierWire.MSG_ANSWER == 1 && RelayCarrierWire.MSG_HANGUP == 2
                && RelayCarrierWire.MSG_DTMF == 3 && RelayCarrierWire.MSG_DTMF_STOP == 4 && RelayCarrierWire.MSG_STATE == 10
                && "call".equals(RelayCarrierWire.EXTRA_CALL), "a wire code is not the contract's fixed number");

        // R22: digitOk -- 0-9, *, # and A-D only; digitArgOk refuses an int past a char instead of narrowing it.
        String okDigits = "0123456789*#ABCD";
        for (char c : okDigits.toCharArray())
            check("R22-digit-ok-" + c, RelayCarrierWire.digitOk(c) && RelayCarrierWire.digitArgOk(c), "digit " + c + " refused");
        for (char c : "aEdZ+ ,;/:p\n\u0000\u0660".toCharArray())
            check("R22-digit-bad-" + (int) c, !RelayCarrierWire.digitOk(c) && !RelayCarrierWire.digitArgOk(c),
                    "char " + (int) c + " taken as a digit");
        check("R22-arg-past-char", !RelayCarrierWire.digitArgOk(0x10000 + '5'), "an int past a char narrowed to '5'");
        check("R22-arg-negative", !RelayCarrierWire.digitArgOk(-1), "a negative arg taken");

        // R23: hangUpOnClientDeath -- the whole truth table: only a call the relay app answered that has not ended.
        int[] states = { RelayCarrierWire.STATE_PENDING, RelayCarrierWire.STATE_UP, RelayCarrierWire.STATE_ENDED };
        for (boolean answered : new boolean[]{ false, true }) {
            for (int st : states) {
                boolean want = answered && st != RelayCarrierWire.STATE_ENDED;
                boolean hang = RelayCarrierWire.hangUpOnClientDeath(answered, st);
                check("R23-death-" + (answered ? "answered" : "not-answered") + "-" + st, hang == want,
                        "hangUpOnClientDeath(" + answered + ", " + st + ") = " + hang + ", want " + want);
            }
        }

        // R24 (NWP-20261224-11): endpointFrame -- RELAY-ENDPOINT only for a non-empty endpoint endpointOk takes.
        String vaultEp = "https://push.example/up/~~~?x";
        check("R24-frame", ("RELAY-ENDPOINT\n" + vaultEp + "\n").equals(RelayCalls.endpointFrame(vaultEp)),
                String.valueOf(RelayCalls.endpointFrame(vaultEp)));
        String[] noFrame = { "", "http://push.example/up", "https://push.example/a\nRELAY-OFF", null };
        for (int i = 0; i < noFrame.length; i++)
            check("R24-no-frame-" + i, RelayCalls.endpointFrame(noFrame[i]) == null,
                    "a frame for " + noFrame[i] + ": " + RelayCalls.endpointFrame(noFrame[i]));

        // R25 (NWP-20261224-11): endpointGetReply -- the endpoint for "OK <canonical b64>", "" for exactly "OK -",
        // null (unknown) for everything else.
        check("R25-endpoint", vaultEp.equals(RelayCalls.endpointGetReply("OK " + b64(vaultEp))),
                String.valueOf(RelayCalls.endpointGetReply("OK " + b64(vaultEp))));
        String short1 = "https://p.example/a"; // its base64 ends "YQ==": padding, and two unused bits
        check("R25-endpoint-padded", short1.equals(RelayCalls.endpointGetReply("OK " + b64(short1))),
                String.valueOf(RelayCalls.endpointGetReply("OK " + b64(short1))));
        check("R25-none", "".equals(RelayCalls.endpointGetReply("OK -")), String.valueOf(RelayCalls.endpointGetReply("OK -")));
        String padded = b64(short1);
        String[] unknown = { "ERR-OFF", "BUSY", "ERR", "", null, "OK", "OK  x", "OK  -", "OK -x", "ok " + b64(vaultEp),
                "OK " + b64(vaultEp).replace('+', '-'),                       // the URL alphabet
                "OK " + padded.substring(0, padded.length() - 2),        // unpadded
                "OK " + padded.replace("YQ==", "YR=="),                  // non-canonical: the unused bits set
                "OK " + b64(vaultEp) + " ",                                   // a trailing space
                "OK " + b64("http://push.example/up"),                   // a decoded endpoint endpointOk refuses
                "OK " + b64("https://push.example/a\nRELAY-OFF"),        // ... with a newline
                "OK " + b64(""),                                         // "OK " and nothing
                "OK " + Base64.getEncoder().encodeToString(new byte[]{ 'h', 't', 't', 'p', 's', ':', '/', '/', 'a', (byte) 0xFF }),
        };
        check("R25-url-alphabet-meaningful", b64(vaultEp).indexOf('+') >= 0, b64(vaultEp));
        check("R25-unpadded-decodes", Arrays.equals(Base64.getDecoder().decode(padded.substring(0, padded.length() - 2)),
                short1.getBytes(java.nio.charset.StandardCharsets.UTF_8)), "the unpadded form does not decode: the case proves nothing");
        for (int i = 0; i < unknown.length; i++)
            check("R25-unknown-" + i, RelayCalls.endpointGetReply(unknown[i]) == null,
                    "endpointGetReply(" + unknown[i] + ") = " + RelayCalls.endpointGetReply(unknown[i]));

        // R26 (NWP-20261224-11): untilNotBusy -- asks again only on exactly BUSY, sleeps only between two asks.
        check("R26-busy-busy-ok", busyRun(new String[]{ "BUSY", "BUSY", "OK" }, 3).equals("OK 3 calls 2 sleeps of 4000"),
                busyRun(new String[]{ "BUSY", "BUSY", "OK" }, 3));
        check("R26-busy-spent", busyRun(new String[]{ "BUSY", "BUSY", "BUSY", "BUSY", "BUSY" }, 3)
                .equals("BUSY 3 calls 2 sleeps of 4000"), busyRun(new String[]{ "BUSY", "BUSY", "BUSY", "BUSY", "BUSY" }, 3));
        check("R26-err-once", busyRun(new String[]{ "ERR", "OK" }, 3).equals("ERR 1 calls 0 sleeps of 0"),
                busyRun(new String[]{ "ERR", "OK" }, 3));
        check("R26-busy-lower", busyRun(new String[]{ "busy", "OK" }, 3).equals("busy 1 calls 0 sleeps of 0"),
                busyRun(new String[]{ "busy", "OK" }, 3));
        check("R26-null-once", busyRun(new String[]{ null, "OK" }, 3).equals("null 1 calls 0 sleeps of 0"),
                busyRun(new String[]{ null, "OK" }, 3));

        // F1 (NWP-20261227-15): the three frames of phone B's answer, outcome and hang-up, only for an id isId takes.
        String callId = "0123456789abcdef0123456789abcdef";
        check("F1-accept", ("RELAY-ACCEPT\n" + callId + "\n").equals(RelayCalls.acceptFrame(callId)),
                String.valueOf(RelayCalls.acceptFrame(callId)));
        check("F1-outcome", ("RELAY-OUTCOME\nb\n" + callId + "\n").equals(RelayCalls.outcomeFrame(callId)),
                String.valueOf(RelayCalls.outcomeFrame(callId)));
        check("F1-hangup", ("RELAY-HANGUP\n" + callId + "\n").equals(RelayCalls.hangupFrame(callId)),
                String.valueOf(RelayCalls.hangupFrame(callId)));
        String[] badIds = { callId.substring(1), callId.toUpperCase(), "", null, callId + "0", callId.substring(1) + "g",
                callId.substring(1) + "\n", "0123456789ABCDEF0123456789abcdef" };
        for (int i = 0; i < badIds.length; i++) {
            String bad = badIds[i];
            check("F1-no-frame-" + i, RelayCalls.acceptFrame(bad) == null && RelayCalls.outcomeFrame(bad) == null
                    && RelayCalls.hangupFrame(bad) == null, "a frame for " + bad + ": " + RelayCalls.acceptFrame(bad) + " / "
                    + RelayCalls.outcomeFrame(bad) + " / " + RelayCalls.hangupFrame(bad));
        }

        // F2 (NWP-20261227-15): the word maps over every reply of the wire, and BUSY, ERR, "", null and invented ones.
        String[][] acceptWords = { { "OK sent", "sent" }, { "ERR-NOSESSION", "none" }, { "ERR-OFF", "none" },
                { "DENIED", "none" }, { "ERR", "none" }, { "BUSY", "none" }, { "", "none" }, { null, "none" },
                { "OK", "none" }, { "OK sent ", "none" }, { "ok sent", "none" }, { "OK UNCHANGED", "none" } };
        for (int i = 0; i < acceptWords.length; i++)
            check("F2-accept-" + i, acceptWords[i][1].equals(RelayCalls.acceptWord(acceptWords[i][0])),
                    "acceptWord(" + acceptWords[i][0] + ") = " + RelayCalls.acceptWord(acceptWords[i][0]));
        String[] bClasses = { "off", "no-join", "bad-handshake", "won", "taken", "cancelled", "unanswered", "ended", "bad-frame" };
        for (String c : bClasses)
            check("F2-outcome-" + c, c.equals(RelayCalls.outcomeWord("OK " + c)), "outcomeWord(OK " + c + ") = "
                    + RelayCalls.outcomeWord("OK " + c));
        check("F2-outcome-none", "-".equals(RelayCalls.outcomeWord("OK -")), RelayCalls.outcomeWord("OK -"));
        String[] unknownOutcomes = { "ERR-OFF", "DENIED", "ERR", "BUSY", "", null, "OK", "OK ", "OK accepted", "OK won ",
                "OK WON", "ok won", "OK won extra", "OK --", "OK ringing", "won" };
        for (int i = 0; i < unknownOutcomes.length; i++)
            check("F2-outcome-unknown-" + i, "unknown".equals(RelayCalls.outcomeWord(unknownOutcomes[i])),
                    "outcomeWord(" + unknownOutcomes[i] + ") = " + RelayCalls.outcomeWord(unknownOutcomes[i]));
        String[][] hangupWords = { { "OK", "ok" }, { "OK UNCHANGED", "ok" }, { "ERR-OFF", "none" }, { "DENIED", "none" },
                { "ERR", "none" }, { "BUSY", "none" }, { "", "none" }, { null, "none" }, { "OK sent", "none" },
                { "ok", "none" }, { "OK UNCHANGED ", "none" }, { "ERR-NOSESSION", "none" } };
        for (int i = 0; i < hangupWords.length; i++)
            check("F2-hangup-" + i, hangupWords[i][1].equals(RelayCalls.hangupWord(hangupWords[i][0])),
                    "hangupWord(" + hangupWords[i][0] + ") = " + RelayCalls.hangupWord(hangupWords[i][0]));

        // ---- NWP-20261227-11: RELAY-HERE's word, RELAY-PUSH's frame and its reply ----
        String blobA = "nr1|gwtokA_1|secretA-1|https://push.example/up/a~~~?x=1"; // its base64 holds a +
        String blobB = "nr1|gwtokB_2|secretB-2|https://push.example/up/b";
        // H1: hereWord -- on <b64> / on - / off for own, off, none and ERR-OFF; everything else unknown, never off.
        check("H1-on-blob", ("on " + b64(blobA)).equals(RelayCalls.hereWord("OK on " + b64(blobA))),
                RelayCalls.hereWord("OK on " + b64(blobA)));
        check("H1-on-none", "on -".equals(RelayCalls.hereWord("OK on -")), RelayCalls.hereWord("OK on -"));
        for (String r : new String[]{ "OK own", "OK off", "OK none", "ERR-OFF" })
            check("H1-off-" + r.replace(' ', '_'), "off".equals(RelayCalls.hereWord(r)), RelayCalls.hereWord(r));
        String[] hereUnknown = { "BUSY", "ERR", "", null, "DENIED", "ERR-NOSESSION", "ERR-NOTSTORED", "OK", "OK on",
                "OK on ", "OK ON -", "ok on -", "OK OWN", "OFF", "OK on - ", "OK own ", "OK on " + b64(blobA) + " ",
                "OK on " + b64(blobA).replace('+', '-').replace('/', '_'),       // the URL alphabet
                "OK on " + b64("nr1|gwtokA_1|secretA-1|http://push.example/up"),  // a decoded blob pushOk refuses
                "OK on " + b64("nr1|gwtokA_1|secretA-1|https://push.example/a|b"),
                "OK on " + b64("https://push.example/up/a"),                     // an endpoint, not a blob
                "OK on " + Base64.getEncoder().encodeToString(new byte[]{ 'n', 'r', '1', '|', (byte) 0xFF }) };
        for (int i = 0; i < hereUnknown.length; i++)
            check("H1-unknown-" + i, "unknown".equals(RelayCalls.hereWord(hereUnknown[i])),
                    "hereWord(" + hereUnknown[i] + ") = " + RelayCalls.hereWord(hereUnknown[i]));
        check("H1-url-alphabet-meaningful", b64(blobA).indexOf('+') >= 0 || b64(blobA).indexOf('/') >= 0, b64(blobA));

        // H2: pushFrame -- exactly "RELAY-PUSH\n<blob>\n<prior>\n" for a blob pushOk takes and a prior "-" or a token;
        // null (no socket) for everything else.
        check("H2-frame-first", ("RELAY-PUSH\n" + blobA + "\n-\n").equals(RelayCalls.pushFrame(blobA, "-")),
                String.valueOf(RelayCalls.pushFrame(blobA, "-")));
        check("H2-frame-prior", ("RELAY-PUSH\n" + blobB + "\ngwtokA_1\n").equals(RelayCalls.pushFrame(blobB, "gwtokA_1")),
                String.valueOf(RelayCalls.pushFrame(blobB, "gwtokA_1")));
        String tok64 = "a234567890123456789012345678901234567890123456789012345678901234";
        check("H2-token-64", RelayCalls.pushFrame("nr1|" + tok64 + "|" + tok64 + "|https://p.example/a", tok64) != null,
                "a 64-char token refused");
        String[][] noPush = {
                { "nr1|gwtokA_1|secretA-1|https://push.example/a|b", "-" },          // '|' in the endpoint
                { "nr1|" + tok64 + "5|secretA-1|https://p.example/a", "-" },          // a 65-char token
                { "nr1|gwtokA_1|" + tok64 + "5|https://p.example/a", "-" },           // a 65-char secret
                { "nr1|gwtokA_1|https://p.example/a", "-" },                          // a missing field
                { "nr1|gwtokA_1|secretA-1|", "-" },                                   // no endpoint
                { "nr1||secretA-1|https://p.example/a", "-" },                        // an empty token
                { "nr2|gwtokA_1|secretA-1|https://p.example/a", "-" },                // another version
                { "nr1|gwtok.1|secretA-1|https://p.example/a", "-" },                 // a '.' in a token
                { "nr1|gwtokA_1|secretA-1|https://p.example/a\nRELAY-OFF", "-" },    // a newline
                { "nr1|gwtokA_1|secretA-1|http://p.example/a", "-" },                 // not https
                { "nr1|gwtokA_1|secretA-1|https://p.example/" + "a".repeat(1200), "-" }, // past PUSH_MAX
                { null, "-" },
                { blobA, null }, { blobA, "" }, { blobA, "bad prior" }, { blobA, "-\nRELAY-OFF" }, { blobA, tok64 + "5" },
        };
        for (int i = 0; i < noPush.length; i++)
            check("H2-no-frame-" + i, RelayCalls.pushFrame(noPush[i][0], noPush[i][1]) == null,
                    "a frame for case " + i + ": " + RelayCalls.pushFrame(noPush[i][0], noPush[i][1]));

        // H3: pushReply -- the KEPT registration's base64 (another phone's included), own, else bad.
        check("H3-kept-other", b64(blobB).equals(RelayCalls.pushReply("OK " + b64(blobB))),
                RelayCalls.pushReply("OK " + b64(blobB)));
        check("H3-kept-own-blob", b64(blobA).equals(RelayCalls.pushReply("OK " + b64(blobA))),
                RelayCalls.pushReply("OK " + b64(blobA)));
        check("H3-own", "own".equals(RelayCalls.pushReply("OK OWN")), RelayCalls.pushReply("OK OWN"));
        String[] pushBad = { "ERR", "ERR-OFF", "BUSY", "DENIED", "ERR-NOSESSION", "ERR-NOTSTORED", "", null, "OK", "OK ",
                "OK own", "ok " + b64(blobA), "OK " + b64(blobA) + " ", "OK  " + b64(blobA),
                "OK " + b64("nr1|gwtokA_1|secretA-1|http://p.example/a"), "OK " + b64("https://push.example/up/a"),
                "OK " + b64(blobA).replace('+', '-').replace('/', '_'), "OK UNCHANGED", "OK -" };
        for (int i = 0; i < pushBad.length; i++)
            check("H3-bad-" + i, "bad".equals(RelayCalls.pushReply(pushBad[i])),
                    "pushReply(" + pushBad[i] + ") = " + RelayCalls.pushReply(pushBad[i]));

        // ---- NWP-20261228-11: Profile > Calls' "Don't ring here" switch ----
        // H4: hereSwitch -- TRUE (shown, on) for exactly OK off; FALSE (shown, off) for OK on - and an OK on <b64> that
        // hereWord takes; null (no switch) for the SIM's own phone, no relay, the flag off and every other reply.
        check("H4-off", Boolean.TRUE.equals(RelayCalls.hereSwitch("OK off")), String.valueOf(RelayCalls.hereSwitch("OK off")));
        check("H4-on-none", Boolean.FALSE.equals(RelayCalls.hereSwitch("OK on -")),
                String.valueOf(RelayCalls.hereSwitch("OK on -")));
        check("H4-on-blob", Boolean.FALSE.equals(RelayCalls.hereSwitch("OK on " + b64(blobA))),
                String.valueOf(RelayCalls.hereSwitch("OK on " + b64(blobA))));
        check("H4-on-blob-other", Boolean.FALSE.equals(RelayCalls.hereSwitch("OK on " + b64(blobB))),
                String.valueOf(RelayCalls.hereSwitch("OK on " + b64(blobB))));
        String[] noSwitch = { "OK own", "OK none", "ERR-OFF", "ERR", "ERR-NOSESSION", "DENIED", "BUSY", "", null,
                "ERR-NOTSTORED", "OK", "OK on", "OK on ", "OK on junk", "OK on - ", "OK off ", "ok off", "OK OFF",
                "OK on " + b64(blobA) + " ", "OK on " + b64(blobA).replace('+', '-').replace('/', '_'),
                "OK on " + b64("nr1|gwtokA_1|secretA-1|http://push.example/up"), "OK on " + b64("https://push.example/up/a") };
        for (int i = 0; i < noSwitch.length; i++)
            check("H4-none-" + i, RelayCalls.hereSwitch(noSwitch[i]) == null,
                    "hereSwitch(" + noSwitch[i] + ") = " + RelayCalls.hereSwitch(noSwitch[i]));
        // H4-agree: every "OK on ..." line above and in H1 shows the switch exactly when hereWord reads it as on.
        String[] onLines = { "OK on -", "OK on " + b64(blobA), "OK on " + b64(blobB), "OK on", "OK on ", "OK on junk",
                "OK on - ", "OK on " + b64(blobA) + " ", "OK on " + b64(blobA).replace('+', '-').replace('/', '_'),
                "OK on " + b64("https://push.example/up/a") };
        for (int i = 0; i < onLines.length; i++) {
            boolean isOn = RelayCalls.hereWord(onLines[i]).startsWith("on ");
            Boolean sw = RelayCalls.hereSwitch(onLines[i]);
            check("H4-agree-" + i, isOn ? Boolean.FALSE.equals(sw) : sw == null,
                    "hereWord(" + onLines[i] + ") = " + RelayCalls.hereWord(onLines[i]) + ", hereSwitch = " + sw);
        }

        // H5: hereSetFrame -- the switch on (do not ring) sends the agent's "off", off sends "on"; OK OWN is REVERT.
        check("H5-frame-dont-ring", "RELAY-HERE-SET\noff\n".equals(RelayCalls.hereSetFrame(true)),
                RelayCalls.hereSetFrame(true));
        check("H5-frame-ring", "RELAY-HERE-SET\non\n".equals(RelayCalls.hereSetFrame(false)),
                RelayCalls.hereSetFrame(false));
        check("H5-own-revert", RelayCalls.toggled("OK OWN") == RelayCalls.Toggle.REVERT,
                String.valueOf(RelayCalls.toggled("OK OWN")));
        check("H5-ok-done", RelayCalls.toggled("OK") == RelayCalls.Toggle.DONE
                && RelayCalls.toggled("OK UNCHANGED") == RelayCalls.Toggle.DONE, "OK or OK UNCHANGED is not DONE");

        // W (NWP-20270101-13): CallsWait.untilFree -- Profile > Calls waits out a held session lock.
        String w;
        check("W0-limits", CallsWait.GAP_MS == 2000 && CallsWait.MAX_BUSY == 900 && CallsWait.MAX_EMPTY == 4,
                CallsWait.GAP_MS + " " + CallsWait.MAX_BUSY + " " + CallsWait.MAX_EMPTY);
        w = waitRun(new String[]{ "BUSY", "BUSY", "OK" }, 0, CallsWait.MAX_BUSY, CallsWait.MAX_EMPTY);
        check("W1-busy-busy-ok", w.equals("OK 3 calls 2 sleeps of 14 1 first"), w);
        w = waitRun(new String[]{ "BUSY" }, 0, CallsWait.MAX_BUSY, CallsWait.MAX_EMPTY);
        check("W2-busy-spent", w.equals("BUSY 900 calls 899 sleeps of 6293 1 first"), w);
        w = waitRun(new String[]{ "" }, 0, CallsWait.MAX_BUSY, CallsWait.MAX_EMPTY);
        check("W3-empty-spent", w.equals(" 4 calls 3 sleeps of 21 0 first"), w);
        w = waitRun(new String[]{ null }, 0, CallsWait.MAX_BUSY, CallsWait.MAX_EMPTY);
        check("W3-null-spent", w.equals(" 4 calls 3 sleeps of 21 0 first"), w);
        w = waitRun(new String[]{ "", "BUSY", "", "BUSY", "", "" }, 0, CallsWait.MAX_BUSY, CallsWait.MAX_EMPTY);
        check("W3-mixed", w.equals(" 6 calls 5 sleeps of 35 1 first"), w);
        w = waitRun(new String[]{ "", "", "OK" }, 0, CallsWait.MAX_BUSY, CallsWait.MAX_EMPTY);
        check("W3-empty-then-ok", w.equals("OK 3 calls 2 sleeps of 14 0 first"), w);
        w = waitRun(new String[]{ "BUSY", "BUSY", "BUSY", "OK" }, 2, CallsWait.MAX_BUSY, CallsWait.MAX_EMPTY);
        check("W4-not-wanted", w.equals("null 2 calls 2 sleeps of 14 1 first"), w);
        w = waitRun(new String[]{ "OK" }, 0, CallsWait.MAX_BUSY, CallsWait.MAX_EMPTY);
        check("W5-ok-first", w.equals("OK 1 calls 0 sleeps of 0 0 first"), w);
        w = waitRun(new String[]{ "OK" }, 1, CallsWait.MAX_BUSY, CallsWait.MAX_EMPTY);
        check("W5-first-ask-unconditional", w.equals("OK 1 calls 0 sleeps of 0 0 first"), w);
        w = waitRun(new String[]{ "ERR-NOTOWNER", "OK" }, 0, CallsWait.MAX_BUSY, CallsWait.MAX_EMPTY);
        check("W5-refusal-first", w.equals("ERR-NOTOWNER 1 calls 0 sleeps of 0 0 first"), w);
        w = waitRun(new String[]{ "busy", "OK" }, 0, CallsWait.MAX_BUSY, CallsWait.MAX_EMPTY);
        check("W5-busy-lower", w.equals("busy 1 calls 0 sleeps of 0 0 first"), w);
        w = waitRun(new String[]{ "BUSY" }, 0, 1, CallsWait.MAX_EMPTY);
        check("W7-busy-last-ask", w.equals("BUSY 1 calls 0 sleeps of 0 1 first"), w);
        CallsWait.hold();
        CallsWait.hold();
        CallsWait.release();
        check("W6-hold-hold-release", CallsWait.held() == 1, String.valueOf(CallsWait.held()));
        CallsWait.release();
        try {
            CallsWait.hold();
            try {
                CallsWait.untilFree(() -> { throw new IllegalStateException("socket"); }, () -> true, () -> { },
                        ms -> { }, 0, 3, 3);
            } finally {
                CallsWait.release();
            }
        } catch (IllegalStateException e) {
            // the call threw: the finally released the hold
        }
        check("W6-release-after-throw", CallsWait.held() == 0, String.valueOf(CallsWait.held()));
        final int[] cancelAsks = { 0 };
        final boolean[] cancelled = { false };
        String cw = CallsWait.untilFree(() -> { cancelAsks[0]++; return "BUSY"; }, () -> !cancelled[0], () -> { },
                ms -> cancelled[0] = true, 0, 10, 4);
        check("W4-cancelled-during-sleep", cw == null && cancelAsks[0] == 1, cw + " after " + cancelAsks[0] + " ask(s)");

        System.out.println(fails == 0 ? "all cases passed" : fails + " case(s) failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
