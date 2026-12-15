package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Random;

/**
 * test-fleet-unlock-code-java.sh's cases (NWP-20261230-17): FleetUnlockCode, compiled with these cases ALONE.
 *
 * <p>Every expected code comes from the shell's python3 oracle, built from docs/fleet-lock-design.md section 5.2 with
 * hmac, hashlib and a hand-written Crockford encoder, never from the Java. The oracle writes one line per code to the
 * file named by args[0]: "&lt;tag&gt; &lt;counter&gt; &lt;hours&gt; &lt;code&gt;". The seed (0x00..0x1F) and the unit
 * (0x10..0x1F) are written here as the oracle writes them: public test values, never a real key.
 *
 * <p>Prints "ok ..." or "FAIL Un ..." per check, never a code or a seed; exits 1 on any FAIL.
 */
public final class FleetUnlockCodeCases {

    static final byte[] SEED = seq(0x00, 32);
    static final byte[] UNIT = seq(0x10, 16);
    static final long U32_MAX = 0xFFFFFFFFL;

    static int fails;

    static void check(String what, boolean cond) {
        if (cond) {
            System.out.println("ok " + what);
        } else {
            System.out.println("FAIL " + what);
            fails++;
        }
    }

    static byte[] seq(int first, int len) {
        byte[] b = new byte[len];
        for (int i = 0; i < len; i++) b[i] = (byte) (first + i);
        return b;
    }

    static final class Fx {
        final String tag;
        final long counter;
        final int hours;
        final String code;

        Fx(String tag, long counter, int hours, String code) {
            this.tag = tag;
            this.counter = counter;
            this.hours = hours;
            this.code = code;
        }
    }

    static final List<Fx> FX = new ArrayList<>();

    static List<Fx> all(String tag) {
        List<Fx> out = new ArrayList<>();
        for (Fx f : FX) if (f.tag.equals(tag)) out.add(f);
        return out;
    }

    static Fx one(String tag, long counter, int hours) {
        for (Fx f : FX) if (f.tag.equals(tag) && f.counter == counter && f.hours == hours) return f;
        throw new IllegalStateException("the oracle wrote no " + tag + " " + counter + " " + hours);
    }

    static Fx first(String tag) {
        List<Fx> l = all(tag);
        if (l.isEmpty()) throw new IllegalStateException("the oracle wrote no " + tag);
        return l.get(0);
    }

    static FleetUnlockCode.Result v(String typed, long stored) {
        return FleetUnlockCode.verifyExtend(typed, SEED, UNIT, stored);
    }

    static boolean okAt(FleetUnlockCode.Result r, Fx f) {
        return r.status() == FleetUnlockCode.Status.OK && r.hours() == f.hours && r.counter() == f.counter;
    }

    static boolean is(FleetUnlockCode.Result r, FleetUnlockCode.Status s) {
        return r.status() == s && r.hours() == 0 && r.counter() == 0;
    }

    static String grouped(String c) {
        return c.substring(0, 4) + "-" + c.substring(4, 8) + "-" + c.substring(8, 12);
    }

    static String spaced(String c) {
        return " " + c.substring(0, 4) + " " + c.substring(4, 8) + "  " + c.substring(8, 12) + " ";
    }

    public static void main(String[] args) throws Exception {
        for (String line : Files.readAllLines(Paths.get(args[0]), StandardCharsets.US_ASCII)) {
            String[] p = line.trim().split(" ");
            if (p.length != 4) continue;
            FX.add(new Fx(p[0], Long.parseLong(p[1]), Integer.parseInt(p[2]), p[3]));
        }
        check("U0 the oracle wrote its fixtures", all("main").size() == 24 && all("used").size() == 4
                && all("other-unit").size() == 4 && all("other-seed").size() == 4 && all("unblock").size() == 2
                && all("alias1").size() == 1 && all("alias0").size() == 1);

        u1();
        u2();
        u3();
        u4();
        u5();
        d1();

        if (fails != 0) {
            System.out.println("FleetUnlockCodeCases: " + fails + " FAIL");
            System.exit(1);
        }
        System.out.println("FleetUnlockCodeCases: all pass");
    }

    // U1: every oracle code verifies at stored counter 0 with its hours and counter (1000 OK, 1001 and 0xFFFFFFFF
    // NO_MATCH), typed as XXXX-XXXX-XXXX, in lower case and with spaces.
    static void u1() {
        boolean exact = true, dashed = true, lower = true, spaces = true, past = true;
        for (Fx f : all("main")) {
            boolean inWindow = f.counter >= 1 && f.counter <= 1000;
            if (inWindow) {
                exact &= okAt(v(f.code, 0), f);
                dashed &= okAt(v(grouped(f.code), 0), f);
                lower &= okAt(v(grouped(f.code).toLowerCase(java.util.Locale.ROOT), 0), f);
                spaces &= okAt(v(spaced(f.code), 0), f);
            } else {
                past &= is(v(f.code, 0), FleetUnlockCode.Status.NO_MATCH);
            }
        }
        check("U1 counters 1, 2, 999 and 1000, each duration, verify at stored 0 with their hours and counter", exact);
        check("U1 the codes typed as XXXX-XXXX-XXXX verify", dashed);
        check("U1 the codes typed in lower case verify", lower);
        check("U1 the codes typed with spaces verify", spaces);
        check("U1 counters 1001 and 0xFFFFFFFF are NO_MATCH at stored 0", past);
        Fx at999 = one("main", 999, 168);
        check("U1 the counter-999 168-hour code is OK at 999 and 168", okAt(v(at999.code, 0), at999));
    }

    // U2: Crockford's decode rule, and what is MALFORMED.
    static void u2() {
        Fx one = first("alias1");
        Fx zero = first("alias0");
        check("U2 the code with I in place of 1 verifies", okAt(v(one.code.replace('1', 'I'), 0), one));
        check("U2 the code with L in place of 1 verifies", okAt(v(one.code.replace('1', 'L'), 0), one));
        check("U2 the code with l (lower case) in place of 1 verifies", okAt(v(one.code.replace('1', 'l'), 0), one));
        check("U2 the code with O in place of 0 verifies", okAt(v(zero.code.replace('0', 'O'), 0), zero));
        check("U2 the code with o (lower case) in place of 0 verifies", okAt(v(zero.code.replace('0', 'o'), 0), zero));
        check("U2 normalise maps I, L and O", "1100ABCDEFGH".equals(FleetUnlockCode.normalise("il-Oo ABCD-EFGH")));

        Fx f = one("main", 1, 24);
        String withU = "U" + f.code.substring(1);
        check("U2 a code with U is MALFORMED", is(v(withU, 0), FleetUnlockCode.Status.MALFORMED)
                && is(v(f.code.substring(0, 11) + "u", 0), FleetUnlockCode.Status.MALFORMED)
                && FleetUnlockCode.normalise("UUUU-UUUU-UUUU") == null);
        check("U2 an 11-character code is MALFORMED", is(v(f.code.substring(0, 11), 0), FleetUnlockCode.Status.MALFORMED));
        check("U2 a 13-character code is MALFORMED", is(v(f.code + "0", 0), FleetUnlockCode.Status.MALFORMED));
        check("U2 null is MALFORMED", is(v(null, 0), FleetUnlockCode.Status.MALFORMED)
                && FleetUnlockCode.normalise(null) == null);
        check("U2 a tab, an empty string and a non-ASCII digit are MALFORMED",
                is(v(f.code.substring(0, 6) + "\t" + f.code.substring(6), 0), FleetUnlockCode.Status.MALFORMED)
                        && is(v("", 0), FleetUnlockCode.Status.MALFORMED)
                        && is(v("١" + f.code.substring(1), 0), FleetUnlockCode.Status.MALFORMED));
    }

    // U3: the window.
    static void u3() {
        boolean used = true, next = true;
        for (Fx f : all("used")) {
            used &= is(v(f.code, 5), FleetUnlockCode.Status.NO_MATCH);
            next &= okAt(v(f.code, 4), f);
        }
        check("U3 a counter-5 code at stored 5 is NO_MATCH (used)", used);
        check("U3 a counter-5 code at stored 4 is OK", next);
        Fx top = one("main", U32_MAX, 720);
        check("U3 the 0xFFFFFFFF code at stored 0xFFFFFFFE is OK at 0xFFFFFFFF", okAt(v(top.code, U32_MAX - 1), top));
        Fx low = one("main", 1, 24);
        check("U3 at stored 0xFFFFFFFE no counter past 0xFFFFFFFF is tried (no wrap to 1)",
                is(v(low.code, U32_MAX - 1), FleetUnlockCode.Status.NO_MATCH));
        check("U3 at stored 0xFFFFFFFF the window is empty",
                is(v(top.code, U32_MAX), FleetUnlockCode.Status.NO_MATCH)
                        && is(v(low.code, U32_MAX), FleetUnlockCode.Status.NO_MATCH));
        Fx at1000 = one("main", 1000, 24);
        check("U3 the counter-1000 code at stored 1 is OK (the window is stored + 1 to stored + 1000)",
                okAt(v(at1000.code, 1), at1000));
    }

    // U4: another unit's, another seed's and an unblock-class mac are NO_MATCH.
    static void u4() {
        boolean unit = true, seed = true, unblock = true;
        for (Fx f : all("other-unit")) unit &= is(v(f.code, 0), FleetUnlockCode.Status.NO_MATCH);
        for (Fx f : all("other-seed")) seed &= is(v(f.code, 0), FleetUnlockCode.Status.NO_MATCH);
        for (Fx f : all("unblock")) unblock &= is(v(f.code, 0), FleetUnlockCode.Status.NO_MATCH);
        check("U4 another unit's code is NO_MATCH", unit);
        check("U4 another seed's code is NO_MATCH", seed);
        check("U4 an unblock-class code is NO_MATCH", unblock);
    }

    // U5: BAD_INPUT, before MALFORMED; the inputs are not changed; toString prints the status only.
    static void u5() {
        Fx f = one("main", 1, 24);
        byte[] seed = SEED.clone();
        byte[] unit = UNIT.clone();
        check("U5 a 31-byte seed is BAD_INPUT",
                is(FleetUnlockCode.verifyExtend(f.code, Arrays.copyOf(SEED, 31), UNIT, 0), FleetUnlockCode.Status.BAD_INPUT));
        check("U5 a 15-byte unit is BAD_INPUT",
                is(FleetUnlockCode.verifyExtend(f.code, SEED, Arrays.copyOf(UNIT, 15), 0), FleetUnlockCode.Status.BAD_INPUT));
        check("U5 a negative counter is BAD_INPUT", is(v(f.code, -1), FleetUnlockCode.Status.BAD_INPUT));
        check("U5 a counter above 0xFFFFFFFF is BAD_INPUT", is(v(f.code, U32_MAX + 1), FleetUnlockCode.Status.BAD_INPUT));
        check("U5 a null seed and a null unit are BAD_INPUT",
                is(FleetUnlockCode.verifyExtend(f.code, null, UNIT, 0), FleetUnlockCode.Status.BAD_INPUT)
                        && is(FleetUnlockCode.verifyExtend(f.code, SEED, null, 0), FleetUnlockCode.Status.BAD_INPUT));
        check("U5 BAD_INPUT comes before MALFORMED", is(v("x", -1), FleetUnlockCode.Status.BAD_INPUT));
        FleetUnlockCode.Result r = FleetUnlockCode.verifyExtend(f.code, seed, unit, 0);
        check("U5 verifyExtend leaves the seed and the unit unchanged",
                okAt(r, f) && Arrays.equals(seed, SEED) && Arrays.equals(unit, UNIT));
        check("U5 toString prints the status only", "OK".equals(r.toString())
                && "NO_MATCH".equals(v(one("main", 1001, 24).code, 0).toString()));
    }

    // D1: verifyExtend never throws on 2000 random strings.
    static void d1() {
        Random rnd = new Random(20261230L);
        String pool = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz- \té١\ud83d";
        boolean ok = true;
        for (int i = 0; i < 2000; i++) {
            int len = rnd.nextInt(20);
            StringBuilder sb = new StringBuilder();
            for (int j = 0; j < len; j++) sb.append(pool.charAt(rnd.nextInt(pool.length())));
            try {
                FleetUnlockCode.Result r = v(sb.toString(), rnd.nextInt(3) == 0 ? U32_MAX - rnd.nextInt(5) : rnd.nextInt(5000));
                ok &= r != null && r.status() != FleetUnlockCode.Status.OK && r.status() != FleetUnlockCode.Status.BAD_INPUT;
            } catch (Throwable t) {
                ok = false;
            }
        }
        check("D1 verifyExtend never throws on 2000 random strings", ok);
    }
}
