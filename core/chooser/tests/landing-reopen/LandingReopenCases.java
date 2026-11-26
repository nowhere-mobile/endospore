package com.nowhere.chooser;

/**
 * NWP-20261211-20: the rule that decides whether a tap on the Auto sweep's progress notification reopens the landing
 * card. Compiled with LandingLine.java and AppDeps.java (test-landing-reopen-java.sh) and run in one fresh JVM, so the
 * process-static LandingLine.Sweep starts with no sweep. The cases run in order: R1 needs the empty record.
 */
public class LandingReopenCases {
    static int fails;

    static void eq(String what, long got, long want) {
        if (got == want) { System.out.println("ok " + what); return; }
        fails++;
        System.out.println("FAIL " + what + ": got " + got + ", want " + want);
    }

    public static void main(String[] a) {
        String[] rows = {"com.example.one", "com.example.two"};

        // R1 no sweep: nothing is current, and a tap opens nothing.
        eq("R1 no sweep: current() is 0", LandingLine.Sweep.current(), 0);
        eq("R1 no sweep: reopen is 0", LandingLine.reopen(LandingLine.Sweep.current(), 0), 0);

        // R2 a begun sweep is current, and a tap with no card up reopens its card.
        long s2 = LandingLine.Sweep.begin(rows);
        eq("R2 begin: current() is the id", LandingLine.Sweep.current(), s2);
        eq("R2 begin: reopen(id, 0) is the id", LandingLine.reopen(s2, 0), s2);

        // R3 that sweep's card is up: no second card.
        eq("R3 reopen(id, id) is 0", LandingLine.reopen(s2, s2), 0);
        eq("R3 reopen(0, 0) is 0", LandingLine.reopen(0, 0), 0);
        eq("R3 reopen(id, another id) is the id", LandingLine.reopen(s2, s2 + 100), s2);

        // R4 a paused sweep is still current.
        LandingLine.Sweep.pause(s2);
        eq("R4 pause: still current", LandingLine.Sweep.current(), s2);

        // R5 a stopped, an ended and a dropped sweep are not current.
        LandingLine.Sweep.stop(s2);
        eq("R5 stop: current() is 0", LandingLine.Sweep.current(), 0);
        long s5 = LandingLine.Sweep.begin(rows);
        LandingLine.Sweep.end(s5);
        eq("R5 end: current() is 0", LandingLine.Sweep.current(), 0);
        long s5w = LandingLine.Sweep.beginWaiting(rows);
        LandingLine.Sweep.drop(s5w);
        eq("R5 drop: current() is 0", LandingLine.Sweep.current(), 0);

        // R6 a later begin replaces the id.
        long s6a = LandingLine.Sweep.begin(rows);
        long s6b = LandingLine.Sweep.begin(rows);
        eq("R6 a later begin: current() is the later id", LandingLine.Sweep.current(), s6b);
        eq("R6 the ids differ", s6a == s6b ? 1 : 0, 0);
        LandingLine.Sweep.end(s6a);
        eq("R6 the earlier sweep's end changes nothing", LandingLine.Sweep.current(), s6b);
        LandingLine.Sweep.end(s6b);

        // R7 a waiting card's sweep is current.
        long s7 = LandingLine.Sweep.beginWaiting(rows);
        eq("R7 beginWaiting: current", LandingLine.Sweep.current(), s7);

        if (fails != 0) {
            System.out.println("LandingReopenCases: " + fails + " FAILED");
            System.exit(1);
        }
        System.out.println("LandingReopenCases: all passed");
    }
}
