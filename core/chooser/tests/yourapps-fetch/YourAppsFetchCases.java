package com.nowhere.chooser;

import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.function.Predicate;

/** Cases for YourAppsFetch and PlayFetchAsk.CONFIRMED (NWP-20261205-12; tapAction, fetchable and the reasons,
 *  NWP-20261213-07), run by core/vendor-common/bin/test-yourapps-fetch-java.sh. */
public class YourAppsFetchCases {
    static int failed;

    static void check(String what, Object got, Object want) {
        if (want == null ? got == null : want.equals(got)) {
            System.out.println("  ok    " + what);
        } else {
            failed++;
            System.out.println("  FAIL  " + what + ": got <" + got + ">, want <" + want + ">");
        }
    }

    public static void main(String[] a) {
        Predicate<String> any = d -> false;
        Predicate<String> bHasCode = d -> d.equals("b");

        // C1-C2: sizeSet is the deps with no code, in order, then the tapped package.
        check("C1 sizeSet drops a dep with code, keeps order, ends with pkg",
                YourAppsFetch.sizeSet("app", Arrays.asList("a", "b", "c"), bHasCode), Arrays.asList("a", "c", "app"));
        check("C2 sizeSet of no deps is [pkg]",
                YourAppsFetch.sizeSet("app", Collections.<String>emptyList(), any), Arrays.asList("app"));
        check("C2 sizeSet of null deps is [pkg]", YourAppsFetch.sizeSet("app", null, any), Arrays.asList("app"));

        // C3-C5: the body. A known size is the Play setup's words, either way.
        for (long b : new long[] {1L, 5L * 1048576, 130L * 1048576}) {
            check("C3 message(" + b + ", true) is PlayFetchAsk.message", YourAppsFetch.message(b, true),
                    PlayFetchAsk.message(b));
            check("C3 message(" + b + ", false) is PlayFetchAsk.message", YourAppsFetch.message(b, false),
                    PlayFetchAsk.message(b));
        }
        check("C4 message(-1, true) is PlayFetchAsk.UNKNOWN", YourAppsFetch.message(-1, true), PlayFetchAsk.UNKNOWN);
        check("C4 message(0, true) is PlayFetchAsk.UNKNOWN", YourAppsFetch.message(0, true), PlayFetchAsk.UNKNOWN);
        check("C5 message(-1, false) is UNKNOWN_APP", YourAppsFetch.message(-1, false), YourAppsFetch.UNKNOWN_APP);
        check("C5 UNKNOWN_APP is not the Play stack's words",
                YourAppsFetch.UNKNOWN_APP.equals(PlayFetchAsk.UNKNOWN), false);
        check("C5 UNKNOWN_APP says where the download shows",
                YourAppsFetch.UNKNOWN_APP.contains(PlayFetchAsk.WHERE), true);
        check("C6 ICON_DESC", YourAppsFetch.ICON_DESC, "Download ");

        // T1-T16: tapAction for every input, against this table (written out, not derived from the code).
        // Columns: hasCode, hasLaunch, kept, deferredKept, the action.
        final int O = YourAppsFetch.TAP_OPEN, F = YourAppsFetch.TAP_FETCH, K = YourAppsFetch.TAP_OFFER_KEEP,
                CO = YourAppsFetch.TAP_CANT_OPEN, CF = YourAppsFetch.TAP_CANT_FETCH;
        Object[][] table = {
            // no code, no launch intent
            {false, false, false, false, K},  // T1  Off: offer the keep-mode picker
            {false, false, false, true,  F},  // T2  deferred with no mode line (inconsistent): deferred wins
            {false, false, true,  false, CF}, // T3  Installed with no code: say why
            {false, false, true,  true,  F},  // T4  On-demand or Auto with no code: ask and fetch
            // no code, a launch intent (a placeholder can have one)
            {false, true,  false, false, K},  // T5
            {false, true,  false, true,  F},  // T6
            {false, true,  true,  false, CF}, // T7
            {false, true,  true,  true,  F},  // T8
            // code, no launch intent: say why, whatever the mode
            {true,  false, false, false, CO}, // T9
            {true,  false, false, true,  CO}, // T10
            {true,  false, true,  false, CO}, // T11
            {true,  false, true,  true,  CO}, // T12
            // code and a launch intent: open, whatever the mode, Off included
            {true,  true,  false, false, O},  // T13
            {true,  true,  false, true,  O},  // T14
            {true,  true,  true,  false, O},  // T15
            {true,  true,  true,  true,  O},  // T16
        };
        check("T0 the table has 16 rows", table.length, 16);
        for (int i = 0; i < table.length; i++) {
            Object[] r = table[i];
            boolean hc = (Boolean) r[0], hl = (Boolean) r[1], k = (Boolean) r[2], dk = (Boolean) r[3];
            check("T" + (i + 1) + " tapAction(" + hc + ", " + hl + ", " + k + ", " + dk + ")",
                    YourAppsFetch.tapAction(hc, hl, k, dk), r[4]);
        }
        check("T0 the five actions are distinct", new java.util.HashSet<>(Arrays.asList(O, F, K, CO, CF)).size(), 5);

        // F1-F4: fetchable, and fetchable == (tapAction == TAP_FETCH) for all 16 inputs.
        check("F1 fetchable(false, false)", YourAppsFetch.fetchable(false, false), false);
        check("F2 fetchable(false, true)", YourAppsFetch.fetchable(false, true), true);
        check("F3 fetchable(true, false)", YourAppsFetch.fetchable(true, false), false);
        check("F4 fetchable(true, true)", YourAppsFetch.fetchable(true, true), false);
        for (Object[] r : table) {
            boolean hc = (Boolean) r[0], hl = (Boolean) r[1], k = (Boolean) r[2], dk = (Boolean) r[3];
            check("F5 fetchable(" + hc + ", " + dk + ") == (tapAction(" + hc + ", " + hl + ", " + k + ", " + dk
                    + ") == TAP_FETCH)", YourAppsFetch.fetchable(hc, dk),
                    YourAppsFetch.tapAction(hc, hl, k, dk) == YourAppsFetch.TAP_FETCH);
        }

        // W1: the two reasons are one line each, distinct, non-empty, and never say "nowhere".
        for (String w : new String[] {YourAppsFetch.CANT_OPEN, YourAppsFetch.CANT_FETCH}) {
            check("W1 <" + w + "> is non-empty", w != null && !w.trim().isEmpty(), true);
            check("W1 <" + w + "> is one line", w != null && w.indexOf('\n') < 0 && w.indexOf('\r') < 0, true);
            check("W1 <" + w + "> does not say nowhere", w != null && w.toLowerCase().contains("nowhere"), false);
        }
        check("W1 CANT_OPEN and CANT_FETCH differ", YourAppsFetch.CANT_OPEN.equals(YourAppsFetch.CANT_FETCH), false);

        // K1-K7: CONFIRMED is a one-shot mark per package, within CONFIRM_MS. A static: one package per case.
        long t = 1_000_000_000L;
        PlayFetchAsk.Confirmed c = PlayFetchAsk.CONFIRMED;
        check("K1 take without a mark is false", c.take("p1", t), false);
        c.mark("p2", t);
        check("K2 mark then take is true", c.take("p2", t + 1), true);
        check("K2 a second take is false", c.take("p2", t + 2), false);
        c.mark("p3", t);
        check("K3 take at mark + CONFIRM_MS is true", c.take("p3", t + PlayFetchAsk.CONFIRM_MS), true);
        c.mark("p4", t);
        check("K4 take at mark + CONFIRM_MS + 1 is false", c.take("p4", t + PlayFetchAsk.CONFIRM_MS + 1), false);
        c.mark("p5", t);
        check("K5 take of another package is false", c.take("p6", t), false);
        check("K5 the marked package still takes", c.take("p5", t), true);
        c.mark("p7", t);
        c.clear("p7");
        check("K6 clear then take is false", c.take("p7", t), false);
        check("K7 CONFIRM_MS is ten minutes", PlayFetchAsk.CONFIRM_MS, 600000L);

        if (failed > 0) {
            System.out.println(failed + " case(s) FAILED");
            System.exit(1);
        }
        System.out.println("all cases passed");
    }
}
