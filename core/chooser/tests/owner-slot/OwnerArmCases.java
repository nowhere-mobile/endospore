package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.regex.Pattern;

/**
 * test-owner-slot-java.sh's arming cases (NWP-20261230-04): Crockford and OwnerArm, compiled with OwnerSlot and
 * PdbContainer ALONE, run after OwnerSlotCases.
 *
 * <p>Prints "ok ..." or "FAIL ..." per check, and "crock A1 ...", "ref A1 ..." and "code A4 ..." for the shell's
 * python3 oracle, which computes them from docs/owner-identity-spec.md sections 2.2 and 6.3, never from this class.
 * Exits 1 on any FAIL.
 */
public final class OwnerArmCases {

    // The oracle's inputs: the shell's python3 uses the same values. UNIT encodes with a J, so an alphabet that loses
    // J cannot pass.
    static final byte[] DPUB = hex("8f1e2d3c4b5a69788796a5b4c3d2e1f0");
    static final byte[] UNIT = hex("9a3f07c25e81d4b6f019");
    static final byte[] SALT = hex("a0a1a2a3a4a5a6a7a8a9aaabacadaeaf");
    /** The code of UNIT, as the oracle also computes it. */
    static final String CODE16 = "K8ZGFGJYG7ABDW0S";
    static final int ITERS = 1000;
    /** 2026-12-13T00:00:00Z. */
    static final long NOW_2026_12_13 = 1797120000L;
    static final long T_2020_02_01 = 1580515200L;
    static final long T_2020_01_15 = 1579046400L;
    static final long T_2020_01_31 = 1580428800L;
    static final long T_7481_04_01 = 173918188800L;
    static final long T_7481_05_01 = 173920780800L;
    static final Pattern CARD = Pattern.compile("^NWR-([0-9A-HJKMNP-TV-Z]{4}-){3}[0-9A-HJKMNP-TV-Z]{4}$");

    static int fails;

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

    /** Hands out scripted draws in order and records each nextBytes length. */
    static final class ScriptedRandom extends SecureRandom {
        private final byte[][] draws;
        final List<Integer> lengths = new ArrayList<>();

        ScriptedRandom(byte[]... draws) {
            this.draws = draws;
        }

        @Override
        public void nextBytes(byte[] b) {
            int i = lengths.size();
            lengths.add(b.length);
            Arrays.fill(b, (byte) 0x55);
            if (i < draws.length) {
                System.arraycopy(draws[i], 0, b, 0, Math.min(b.length, draws[i].length));
            }
        }
    }

    static ScriptedRandom script() {
        return new ScriptedRandom(DPUB.clone(), UNIT.clone(), SALT.clone());
    }

    static boolean throwsIae(Runnable r) {
        try {
            r.run();
            return false;
        } catch (IllegalArgumentException e) {
            return true;
        }
    }

    public static void main(String[] args) {
        a1();
        a2();
        a3();
        OwnerArm.Minted m = a4();
        a5(m);
        a6();
        a7(m);
        a8(m);
        System.out.println(fails == 0 ? "OwnerArmCases: all pass" : "OwnerArmCases: " + fails + " FAIL");
        System.exit(fails == 0 ? 0 : 1);
    }

    static void a1() {
        System.out.println("crock A1 " + Crockford.encode(UNIT, 16));
        System.out.println("ref A1 " + OwnerArm.ref16(DPUB));
        check("A1 encode of 0 characters is empty", Crockford.encode(new byte[0], 0).isEmpty());
        check("A1 encode takes a prefix of the bits", Crockford.encode(UNIT, 3).equals(CODE16.substring(0, 3)));
        check("A1 encode refuses 17 characters of 80 bits", throwsIae(() -> Crockford.encode(UNIT, 17)));
        check("A1 encode refuses null data", throwsIae(() -> Crockford.encode(null, 1)));
        check("A1 encode refuses a negative count", throwsIae(() -> Crockford.encode(UNIT, -1)));
        check("A1 encode of 0xFF.. is all Z", Crockford.encode(new byte[] {-1, -1, -1, -1, -1}, 8).equals("ZZZZZZZZ"));
    }

    static void a2() {
        check("A2 lower case and dashes", CODE16.equals(Crockford.normalise("k8zg-fgjy-g7ab-dw0s")));
        check("A2 spaces and O read as 0", CODE16.equals(Crockford.normalise("K8ZG FGJY G7AB DWOS")));
        check("A2 lower-case o reads as 0", CODE16.equals(Crockford.normalise("K8ZGFGJYG7ABDWoS")));
        check("A2 I, L, i and l read as 1", "1111000000000000".equals(Crockford.normalise("ILil-0000-0000-0000")));
        check("A2 the NWR prefix with dashes", CODE16.equals(Crockford.normalise("NWR-K8ZG-FGJY-G7AB-DW0S")));
        check("A2 the nwr prefix, no separators", CODE16.equals(Crockford.normalise("nwrk8zgfgjyg7abdw0s")));
        check("A2 a 16-character code that starts NWR keeps it",
                "NWRA000000000000".equals(Crockford.normalise("NWRA-0000-0000-0000")));
        check("A2 NWR and 15 characters is null", Crockford.normalise("NWR-K8ZG-FGJY-G7AB-DW0") == null);
        check("A2 15 characters is null", Crockford.normalise("K8ZG-FGJY-G7AB-DW0") == null);
        check("A2 17 characters is null", Crockford.normalise("K8ZG-FGJY-G7AB-DW0SX") == null);
        check("A2 a U is null", Crockford.normalise("K8ZG-FGJU-G7AB-DW0S") == null);
        check("A2 a lower-case u is null", Crockford.normalise("k8zg-fgju-g7ab-dw0s") == null);
        check("A2 a tab is null", Crockford.normalise("K8ZG\tFGJY-G7AB-DW0S") == null);
        check("A2 an underscore is null", Crockford.normalise("K8ZG_FGJY-G7AB-DW0S") == null);
        check("A2 a dotless i is null", Crockford.normalise("K8ZG-FGJY-G7AB-DW0ı") == null);
        check("A2 null is null", Crockford.normalise(null) == null);
    }

    static void a3() {
        check("A3 equal is 0", Crockford.wrongGroup(CODE16, "nwr-k8zg-fgjy-g7ab-dwos") == 0);
        check("A3 a typo in group 3 is 3", Crockford.wrongGroup(CODE16, "K8ZG-FGJY-G7AC-DW0S") == 3);
        check("A3 a U in group 2 is 2", Crockford.wrongGroup(CODE16, "K8ZG-FGUY-G7AB-DW0S") == 2);
        check("A3 a missing last character is 4", Crockford.wrongGroup(CODE16, "K8ZG-FGJY-G7AB-DW0") == 4);
        check("A3 typos in groups 1 and 3 is 1, the first",
                Crockford.wrongGroup(CODE16, "X8ZG-FGJY-G7AC-DW0S") == 1);
        check("A3 an extra character is 4", Crockford.wrongGroup(CODE16, "K8ZG-FGJY-G7AB-DW0SX") == 4);
        check("A3 a short group 2 is 2", Crockford.wrongGroup(CODE16, "K8ZG-FGJ") == 2);
        check("A3 null is 1", Crockford.wrongGroup(CODE16, null) == 1);
        check("A3 empty is 1", Crockford.wrongGroup(CODE16, "") == 1);
        check("A3 a malformed expected code is refused", throwsIae(() -> Crockford.wrongGroup("K8ZG", "K8ZG")));
        check("A3 an expected code with a U is refused",
                throwsIae(() -> Crockford.wrongGroup("K8ZGFGJUG7ABDW0S", "K8ZG")));
    }

    static OwnerArm.Minted a4() {
        ScriptedRandom r = script();
        OwnerArm.Minted m = null;
        try {
            m = OwnerArm.mint(r);
        } catch (RuntimeException e) {
            check("A4 mint does not throw (" + e.getClass().getSimpleName() + ")", false);
        }
        // The draws are checked first, so a wrong UNIT length is reported here even when encoding then throws.
        check("A4 three draws of 16, 10 and 16 bytes, in that order (" + r.lengths + ")",
                r.lengths.equals(Arrays.asList(16, 10, 16)));
        if (m == null) {
            m = OwnerArm.mint(script());
        }
        System.out.println("code A4 " + m.resetCode());
        check("A4 the reset code is NWR- and four groups", CARD.matcher(m.resetCode()).matches());
        check("A4 DPUB is the first draw", Arrays.equals(m.dpub(), DPUB));
        check("A4 SALT_U is the third draw", Arrays.equals(m.saltU(), SALT));
        boolean refused = false;
        ScriptedRandom z = new ScriptedRandom(new byte[16], UNIT.clone(), SALT.clone());
        try {
            OwnerArm.mint(z);
        } catch (IllegalStateException e) {
            refused = true;
        }
        check("A4 an all-zero DPUB is refused", refused);
        check("A4 a null SecureRandom is refused", throwsIae(() -> OwnerArm.mint(null)));
        return m;
    }

    static void a5(OwnerArm.Minted m) {
        byte[] p = OwnerArm.slot(m, ITERS, NOW_2026_12_13);
        OwnerSlot.Slot s = OwnerSlot.decode(p);
        check("A5 the slot decodes ARMED", s.status() == OwnerSlot.Status.ARMED);
        check("A5 CEIL_ORIGIN 83", s.ceilOriginMonths() == 83);
        check("A5 CEIL_DAYS 1095", s.ceilDays() == 1095);
        check("A5 CEIL_RTH 17520", s.ceilRth() == 17520L);
        check("A5 KDF_ITERS as passed", s.kdfIters() == ITERS);
        check("A5 the slot's DPUB and SALT_U are the minted ones",
                Arrays.equals(s.dpub(), DPUB) && Arrays.equals(s.saltU(), SALT));
        check("A5 codeAscii is 16 bytes", m.codeAscii().length == 16);
        String typed = Crockford.normalise(m.resetCode());
        check("A5 the card's code normalises", typed != null);
        byte[] good = typed == null ? new byte[0] : typed.getBytes(StandardCharsets.US_ASCII);
        check("A5 the re-typed code matches the slot", OwnerSlot.matches(s, good));
        byte[] bad = good.clone();
        if (bad.length > 0) {
            bad[bad.length - 1] = (byte) (bad[bad.length - 1] == 'A' ? 'B' : 'A');
        }
        check("A5 one changed character does not match", !OwnerSlot.matches(s, bad));
        check("A5 the card's text with its dashes does not match",
                !OwnerSlot.matches(s, m.resetCode().getBytes(StandardCharsets.US_ASCII)));
        check("A5 slot refuses a time in 2020-01", throwsIae(() -> OwnerArm.slot(m, ITERS, T_2020_01_15)));
        check("A5 slot refuses KDF_ITERS 0", throwsIae(() -> OwnerArm.slot(m, 0, NOW_2026_12_13)));
        check("A5 slot refuses null", throwsIae(() -> OwnerArm.slot(null, ITERS, NOW_2026_12_13)));
    }

    static void a6() {
        check("A6 2020-02-01 is month 1", OwnerArm.monthsSince2020(T_2020_02_01) == 1);
        check("A6 2026-12-13 is month 83", OwnerArm.monthsSince2020(NOW_2026_12_13) == 83);
        check("A6 2020-01-15 is refused", throwsIae(() -> OwnerArm.monthsSince2020(T_2020_01_15)));
        check("A6 the last second of 2020-01 is refused",
                throwsIae(() -> OwnerArm.monthsSince2020(T_2020_02_01 - 1)));
        check("A6 2020-01-31 is refused", throwsIae(() -> OwnerArm.monthsSince2020(T_2020_01_31)));
        check("A6 before 2020 is refused", throwsIae(() -> OwnerArm.monthsSince2020(0L)));
        check("A6 7481-04 is month 65535", OwnerArm.monthsSince2020(T_7481_04_01) == 65535);
        check("A6 7481-05 is refused", throwsIae(() -> OwnerArm.monthsSince2020(T_7481_05_01)));
        check("A6 Long.MAX_VALUE is refused", throwsIae(() -> OwnerArm.monthsSince2020(Long.MAX_VALUE)));
        check("A6 Long.MIN_VALUE is refused", throwsIae(() -> OwnerArm.monthsSince2020(Long.MIN_VALUE)));
    }

    static void a7(OwnerArm.Minted m) {
        String r16 = m.ref16();
        check("A7 ref16 is 16 Crockford characters", r16.length() == 16 && Crockford.normalise(r16) != null);
        check("A7 ref16 is REF16 of the minted DPUB", r16.equals(OwnerArm.ref16(DPUB)));
        check("A7 ref6 is ref16's first six as XXX-XXX",
                m.ref6().equals(r16.substring(0, 3) + "-" + r16.substring(3, 6)));
        String t = m.toString();
        check("A7 toString is Minted", "Minted".equals(t));
        boolean leaks = false;
        String code = m.resetCode();
        for (int g = 4; g < code.length(); g += 5) {
            leaks |= t.contains(code.substring(g, g + 4));
        }
        check("A7 toString holds no group of the code", !leaks);
    }

    static void a8(OwnerArm.Minted m) {
        byte[] d = m.dpub();
        Arrays.fill(d, (byte) 0);
        check("A8 dpub() is a copy", Arrays.equals(m.dpub(), DPUB));
        byte[] s = m.saltU();
        Arrays.fill(s, (byte) 0);
        check("A8 saltU() is a copy", Arrays.equals(m.saltU(), SALT));
        byte[] c = m.codeAscii();
        Arrays.fill(c, (byte) 0);
        check("A8 codeAscii() is a fresh array",
                new String(m.codeAscii(), StandardCharsets.US_ASCII).equals(CODE16));
    }
}
