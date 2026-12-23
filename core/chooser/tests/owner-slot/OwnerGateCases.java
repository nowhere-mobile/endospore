package com.nowhere.chooser;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Random;

/**
 * test-owner-slot-java.sh's gate cases (NWP-20270102-01): OwnerGate, compiled with OwnerSlot, PdbContainer, Crockford
 * and OwnerArm. Prints "ok ..." or "FAIL ..." per check and exits 1 on any FAIL.
 *
 * <p>Every time below is a literal from an independent computation (python3 calendar.timegm), never from java.time:
 * 2026-12-01T00:00Z is 1796083200 (CEIL_ORIGIN 83), and 1095 days later, 2029-11-30T00:00Z, is 1890691200.
 */
public final class OwnerGateCases {

    static final String CODE16 = "K8ZGFGJYG7ABDW0S";
    static final byte[] DPUB = hex("0123456789abcdeffedcba9876543210");
    static final byte[] SALT = hex("a0a1a2a3a4a5a6a7a8a9aaabacadaeaf");
    static final int ITERS = 1000;
    static final int ORIGIN = 83;
    static final int DAYS = 1095;
    static final long RTH = 17520L;
    static final long ORIGIN_UNIX = 1796083200L;
    static final long WALL_UNIX = 1890691200L;
    /** A time inside the ceiling: 2027-01-01T00:00Z. */
    static final long NOW = 1798761600L;

    static int fails;

    public static void main(String[] args) {
        g1();
        g2();
        g3();
        g4();
        g5();
        g6();
        System.out.println(fails == 0 ? "OwnerGateCases: all pass" : "OwnerGateCases: " + fails + " FAIL");
        System.exit(fails == 0 ? 0 : 1);
    }

    static void check(String what, boolean cond) {
        if (cond) {
            System.out.println("ok " + what);
        } else {
            System.out.println("FAIL " + what);
            fails++;
        }
    }

    static byte[] hex(String s) {
        byte[] b = new byte[s.length() / 2];
        for (int i = 0; i < b.length; i++) {
            b[i] = (byte) Integer.parseInt(s.substring(2 * i, 2 * i + 2), 16);
        }
        return b;
    }

    static byte[] block(byte[] slotPayload) {
        List<PdbContainer.Section> l = new ArrayList<PdbContainer.Section>();
        l.add(new PdbContainer.Section(PdbContainer.STYPE_FLEET_ER, new byte[82]));
        if (slotPayload != null) {
            l.add(new PdbContainer.Section(PdbContainer.STYPE_OWNER_SLOT, slotPayload));
        }
        return PdbContainer.encode(l);
    }

    static byte[] armedSlot() {
        return OwnerSlot.encodeArmed(DPUB, SALT, ITERS, CODE16.getBytes(StandardCharsets.US_ASCII), ORIGIN, DAYS, RTH);
    }

    static final byte[] ARMED = block(armedSlot());

    static boolean is(OwnerGate.Verdict v, OwnerGate.Claim c, OwnerGate.Why w) {
        return v != null && v.claim() == c && v.why() == w;
    }

    static OwnerGate.Verdict read(byte[] raw) {
        return OwnerGate.fromRead(raw, null, NOW, 0L);
    }

    static void g1() {
        check("G1 byte[0] is NONE/EMPTY", is(read(new byte[0]), OwnerGate.Claim.NONE, OwnerGate.Why.EMPTY));
        check("G1 1024 zero bytes are NONE/EMPTY", is(read(new byte[1024]), OwnerGate.Claim.NONE, OwnerGate.Why.EMPTY));
        check("G1 a container with no 0x0004 is NONE/NO_SLOT",
                is(read(block(null)), OwnerGate.Claim.NONE, OwnerGate.Why.NO_SLOT));
        byte[] garbage = new byte[1024];
        new Random(7).nextBytes(garbage);
        check("G1 1024 garbage bytes are NONE/NOT_READABLE",
                is(read(garbage), OwnerGate.Claim.NONE, OwnerGate.Why.NOT_READABLE));
        byte[] cflags = armedSlot();
        cflags[OwnerSlot.OFF_CFLAGS] = 1;
        check("G1 a slot with a CFLAGS bit is NONE/SLOT_INVALID",
                is(read(block(cflags)), OwnerGate.Claim.NONE, OwnerGate.Why.SLOT_INVALID));
        OwnerGate.Verdict rel = read(block(OwnerSlot.releasedForm()));
        check("G1 releasedForm is RELEASED", is(rel, OwnerGate.Claim.RELEASED, OwnerGate.Why.NONE));
        check("G1 RELEASED does not block enrol and keeps no slot", !rel.blocksEnrol() && rel.slot == null);
        byte[] before = ARMED.clone();
        OwnerGate.Verdict armed = read(ARMED);
        check("G1 armed, in ceiling, is CLAIMED and blocks enrol",
                is(armed, OwnerGate.Claim.CLAIMED, OwnerGate.Why.NONE) && armed.blocksEnrol() && armed.slot != null);
        check("G1 a read leaves the block's bytes unchanged", Arrays.equals(before, ARMED));
        check("G1 a SecurityException is UNAVAILABLE/DENIED",
                is(OwnerGate.fromRead(ARMED, new SecurityException("x"), NOW, 0L), OwnerGate.Claim.UNAVAILABLE,
                        OwnerGate.Why.DENIED));
        check("G1 an IOException is UNAVAILABLE/READ_ERROR",
                is(OwnerGate.fromRead(ARMED, new IOException("x"), NOW, 0L), OwnerGate.Claim.UNAVAILABLE,
                        OwnerGate.Why.READ_ERROR));
        check("G1 null with no error is UNAVAILABLE/NULL_READ",
                is(read(null), OwnerGate.Claim.UNAVAILABLE, OwnerGate.Why.NULL_READ));
        check("G1 noService() is UNAVAILABLE/NO_SERVICE",
                is(OwnerGate.noService(), OwnerGate.Claim.UNAVAILABLE, OwnerGate.Why.NO_SERVICE));
        check("G1 notRead() is NOT_READ and blocks enrol",
                is(OwnerGate.notRead(), OwnerGate.Claim.NOT_READ, OwnerGate.Why.NONE) && OwnerGate.notRead().blocksEnrol());
        check("G1 NONE and UNAVAILABLE do not block enrol",
                !read(new byte[0]).blocksEnrol() && !read(null).blocksEnrol() && !OwnerGate.noService().blocksEnrol());
        check("G1 toString is the enum names only", "CLAIMED/NONE".equals(armed.toString()));
    }

    static void g2() {
        check("G2 2026-12-01T00:00Z is origin 83 plus 0 days", OwnerGate.wallCeilingUnix(ORIGIN, 0) == ORIGIN_UNIX);
        check("G2 origin 83, 1095 days is 1890691200", OwnerGate.wallCeilingUnix(ORIGIN, DAYS) == WALL_UNIX);
        check("G2 origin 0 is 2020-01-01T00:00Z", OwnerGate.wallCeilingUnix(0, 0) == 1577836800L);
        check("G2 one second before the wall is CLAIMED",
                is(OwnerGate.fromRead(ARMED, null, WALL_UNIX - 1, 0L), OwnerGate.Claim.CLAIMED, OwnerGate.Why.NONE));
        OwnerGate.Verdict v = OwnerGate.fromRead(ARMED, null, WALL_UNIX, 0L);
        check("G2 at the wall is NONE/CEILING_WALL", is(v, OwnerGate.Claim.NONE, OwnerGate.Why.CEILING_WALL));
        check("G2 a fired ceiling keeps no slot and does not block enrol", v.slot == null && !v.blocksEnrol());
        check("G2 a fired ceiling wrote nothing: a corrected clock reads CLAIMED again",
                is(OwnerGate.fromRead(ARMED, null, NOW, 0L), OwnerGate.Claim.CLAIMED, OwnerGate.Why.NONE));
    }

    static void g3() {
        check("G3 17519 hours is CLAIMED",
                is(OwnerGate.fromRead(ARMED, null, NOW, 17519L), OwnerGate.Claim.CLAIMED, OwnerGate.Why.NONE));
        check("G3 17520 hours is NONE/CEILING_RUNTIME",
                is(OwnerGate.fromRead(ARMED, null, NOW, 17520L), OwnerGate.Claim.NONE, OwnerGate.Why.CEILING_RUNTIME));
        check("G3 -5 hours reads as 0, CLAIMED",
                is(OwnerGate.fromRead(ARMED, null, NOW, -5L), OwnerGate.Claim.CLAIMED, OwnerGate.Why.NONE));
        check("G3 both fired is CEILING_WALL",
                is(OwnerGate.fromRead(ARMED, null, WALL_UNIX, 17520L), OwnerGate.Claim.NONE,
                        OwnerGate.Why.CEILING_WALL));
    }

    static void g4() {
        OwnerGate.Verdict un = OwnerGate.noService();
        check("G4 READ_TRIES 3, READ_RETRY_MS 2000", OwnerGate.READ_TRIES == 3 && OwnerGate.READ_RETRY_MS == 2000L);
        check("G4 (1, UNAVAILABLE) reads again", OwnerGate.readAgain(1, un));
        check("G4 (2, UNAVAILABLE) reads again", OwnerGate.readAgain(2, un));
        check("G4 (3, UNAVAILABLE) stops", !OwnerGate.readAgain(3, un));
        check("G4 (1, CLAIMED) stops", !OwnerGate.readAgain(1, read(ARMED)));
        check("G4 (1, NONE) stops", !OwnerGate.readAgain(1, read(new byte[0])));
        check("G4 (1, RELEASED) and (1, NOT_READ) stop",
                !OwnerGate.readAgain(1, read(block(OwnerSlot.releasedForm())))
                        && !OwnerGate.readAgain(1, OwnerGate.notRead()));
    }

    static void g5() {
        OwnerGate.Verdict v = read(ARMED);
        String right = "nwr-k8zg-fgjy-g7ab-dw0s";
        String wrong = "NWR-K8ZG-FGJY-G7AB-DW0T";

        OwnerGate.Tries t = new OwnerGate.Tries();
        check("G5 the right code, lower case with dashes and NWR-, is OK",
                OwnerGate.tryCode(v, right, t) == OwnerGate.Attempt.OK && t.used() == 1);

        t = new OwnerGate.Tries();
        check("G5 a wrong code is WRONG", OwnerGate.tryCode(v, wrong, t) == OwnerGate.Attempt.WRONG);
        check("G5 a wrong code counts one try", t.used() == 1);
        check("G5 a code with a U is MALFORMED", OwnerGate.tryCode(v, "K8ZGFGJYG7ABDW0U", t) == OwnerGate.Attempt.MALFORMED);
        check("G5 a 15-character code is MALFORMED", OwnerGate.tryCode(v, "K8ZGFGJYG7ABDW0", t) == OwnerGate.Attempt.MALFORMED);
        check("G5 MALFORMED counts nothing", t.used() == 1);

        t = new OwnerGate.Tries();
        for (int i = 0; i < 10; i++) {
            OwnerGate.tryCode(v, wrong, t);
        }
        check("G5 ten wrong codes count ten tries", t.used() == 10);
        check("G5 after ten tries the right code is TOO_MANY", OwnerGate.tryCode(v, right, t) == OwnerGate.Attempt.TOO_MANY);
        check("G5 after ten tries a malformed code is still MALFORMED",
                OwnerGate.tryCode(v, "K8ZGFGJYG7ABDW0U", t) == OwnerGate.Attempt.MALFORMED);
        check("G5 TOO_MANY and MALFORMED count nothing", t.used() == 10);

        t = new OwnerGate.Tries();
        for (int i = 0; i < 9; i++) {
            OwnerGate.tryCode(v, wrong, t);
        }
        check("G5 the tenth try, the right code, is OK", OwnerGate.tryCode(v, right, t) == OwnerGate.Attempt.OK);

        t = new OwnerGate.Tries();
        check("G5 a RELEASED verdict is NOT_CLAIMED",
                OwnerGate.tryCode(read(block(OwnerSlot.releasedForm())), right, t) == OwnerGate.Attempt.NOT_CLAIMED);
        check("G5 a ceiling-fired verdict is NOT_CLAIMED",
                OwnerGate.tryCode(OwnerGate.fromRead(ARMED, null, WALL_UNIX, 0L), right, t)
                        == OwnerGate.Attempt.NOT_CLAIMED);
        check("G5 NOT_CLAIMED counts nothing", t.used() == 0);
    }

    static void g6() {
        Random rnd = new Random(26);
        Throwable[] errs = {null, null, null, new SecurityException(), new IOException(), new RuntimeException(),
            new IllegalStateException(), new OutOfMemoryError("simulated"), new Exception()};
        int[] thrown = {0};
        int randomCalls = 0;
        int armedSeen = 0;
        for (int n = 0; n < 2000; n++) {
            // The 2,000 random arrays (0-1,100 bytes), each passed to fromRead unchanged.
            byte[] p = new byte[rnd.nextInt(1101)];
            rnd.nextBytes(p);
            g6Read(rnd, errs, p, thrown);
            randomCalls++;
            // Additional structured calls, never in place of a random array.
            if (n % 4 == 0) {
                // Reach the slot decoder too: a well-framed container around a random 82-byte payload.
                byte[] s = new byte[82];
                rnd.nextBytes(s);
                s[0] = 1;
                s[1] = 0;
                s[3] = (byte) (1 + rnd.nextInt(2));
                g6Read(rnd, errs, block(s), thrown);
            } else if (n % 4 == 1) {
                OwnerGate.Verdict v = g6Read(rnd, errs, ARMED, thrown);
                if (v != null && v.claim() == OwnerGate.Claim.CLAIMED) {
                    armedSeen++;
                }
            }
        }
        check("G6 all 2000 random arrays went to fromRead", randomCalls == 2000);
        check("G6 2000 random reads never throw and never return null", thrown[0] == 0);
        check("G6 the structured ARMED reads reached CLAIMED", armedSeen > 0);
    }

    /** One fuzz call: counts a throw or a null verdict in thrown[0]; returns the verdict or null. */
    static OwnerGate.Verdict g6Read(Random rnd, Throwable[] errs, byte[] p, int[] thrown) {
        Throwable err = errs[rnd.nextInt(errs.length)];
        try {
            OwnerGate.Verdict v = OwnerGate.fromRead(p, err, rnd.nextLong(), rnd.nextLong());
            if (v == null) {
                thrown[0]++;
                return null;
            }
            v.blocksEnrol();
            v.toString();
            OwnerGate.readAgain(rnd.nextInt(5), v);
            return v;
        } catch (Throwable e) {
            thrown[0]++;
            return null;
        }
    }
}
