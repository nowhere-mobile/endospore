package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Random;

/**
 * test-owner-slot-java.sh's cases (NWP-20261229-08): OwnerSlot, compiled with PdbContainer ALONE.
 *
 * <p>Prints "ok ..." or "FAIL ..." per check, and "tag O1 ..." and "slot O2 ..." for the shell's python3 oracle, which
 * computes both from docs/owner-identity-spec.md sections 2.2 and 5.2, never from this class. Exits 1 on any FAIL.
 */
public final class OwnerSlotCases {

    // The oracle's inputs: the shell's python3 uses the same values.
    static final byte[] CODE = ascii("ABCD-EFGH-JKMN-PQRS");
    static final byte[] DPUB = hex("0123456789abcdeffedcba9876543210");
    static final byte[] SALT = hex("a0a1a2a3a4a5a6a7a8a9aaabacadaeaf");
    static final int ITERS = 1000;
    static final int ORIGIN = 83;
    static final int DAYS = 1095;
    static final long RTH = 17520L;

    static int fails;

    static void check(String what, boolean cond) {
        if (cond) {
            System.out.println("ok " + what);
        } else {
            System.out.println("FAIL " + what);
            fails++;
        }
    }

    static byte[] ascii(String s) {
        return s.getBytes(StandardCharsets.US_ASCII);
    }

    static byte[] hex(String s) {
        byte[] b = new byte[s.length() / 2];
        for (int i = 0; i < b.length; i++) {
            b[i] = (byte) Integer.parseInt(s.substring(2 * i, 2 * i + 2), 16);
        }
        return b;
    }

    static String toHex(byte[] b) {
        StringBuilder sb = new StringBuilder();
        for (byte x : b) {
            sb.append(String.format("%02x", x & 0xFF));
        }
        return sb.toString();
    }

    static byte[] armed() {
        return OwnerSlot.encodeArmed(DPUB, SALT, ITERS, CODE, ORIGIN, DAYS, RTH);
    }

    static OwnerSlot.Status statusOf(byte[] p) {
        return OwnerSlot.decode(p).status();
    }

    static byte[] with(byte[] p, int off, int value) {
        byte[] q = p.clone();
        q[off] = (byte) value;
        return q;
    }

    static byte[] withU32(byte[] p, int off, long v) {
        byte[] q = p.clone();
        q[off] = (byte) (v >>> 24);
        q[off + 1] = (byte) (v >>> 16);
        q[off + 2] = (byte) (v >>> 8);
        q[off + 3] = (byte) v;
        return q;
    }

    static boolean refuses(Runnable r) {
        try {
            r.run();
            return false;
        } catch (IllegalArgumentException e) {
            return true;
        }
    }

    static boolean zero(byte[] b, int off, int len) {
        for (int i = off; i < off + len; i++) {
            if (b[i] != 0) {
                return false;
            }
        }
        return true;
    }

    public static void main(String[] args) {
        o1();
        o2();
        o3();
        o4();
        o5();
        o6();
        d1();
        if (fails != 0) {
            System.out.println("FAIL " + fails + " check(s)");
            System.exit(1);
        }
    }

    // O1: the golden TAG_U, compared by the shell against python3.
    static void o1() {
        byte[] tag = OwnerSlot.tagU(CODE, SALT, ITERS, DPUB);
        check("O1 TAG_U is 32 bytes", tag.length == 32);
        System.out.println("tag O1 " + toHex(tag));
    }

    // O2: encodeArmed round-trips through decode; the shell compares the bytes with a python3 struct build.
    static void o2() {
        byte[] p = armed();
        System.out.println("slot O2 " + toHex(p));
        check("O2 the payload is SLEN 82 bytes", p.length == 82 && OwnerSlot.SLEN == 82);
        OwnerSlot.Slot s = OwnerSlot.decode(p);
        check("O2 decodes ARMED", s.status() == OwnerSlot.Status.ARMED);
        check("O2 ARMED is not open", !s.isOpen());
        check("O2 dpub()", Arrays.equals(s.dpub(), DPUB));
        check("O2 saltU()", Arrays.equals(s.saltU(), SALT));
        check("O2 kdfIters()", s.kdfIters() == ITERS);
        check("O2 ceilOriginMonths()", s.ceilOriginMonths() == ORIGIN);
        check("O2 ceilDays()", s.ceilDays() == DAYS);
        check("O2 ceilRth()", s.ceilRth() == RTH);
        byte[] d = s.dpub();
        d[0] ^= 1;
        check("O2 dpub() is a copy", Arrays.equals(s.dpub(), DPUB));
        check("O2 toString is the status only", "ARMED".equals(s.toString()));
        check("O2 the decided consumer ceilings", OwnerSlot.CEIL_DAYS_CONSUMER == 1095
                && OwnerSlot.CEIL_RTH_CONSUMER == 17520L);
        byte[] big = OwnerSlot.encodeArmed(DPUB, SALT, 1, CODE, 0xFFFF, 0xFFFF, 0xFFFFFFFFL);
        OwnerSlot.Slot b = OwnerSlot.decode(big);
        check("O2 the largest ceilings round-trip unsigned", b.status() == OwnerSlot.Status.ARMED
                && b.ceilOriginMonths() == 0xFFFF && b.ceilDays() == 0xFFFF && b.ceilRth() == 0xFFFFFFFFL);
    }

    // O3: matches().
    static void o3() {
        OwnerSlot.Slot s = OwnerSlot.decode(armed());
        check("O3 the right code matches", OwnerSlot.matches(s, CODE));
        byte[] changed = CODE.clone();
        changed[5] = 'F';
        check("O3 one changed byte does not match", !OwnerSlot.matches(s, changed));
        check("O3 a trailing space does not match", !OwnerSlot.matches(s, ascii("ABCD-EFGH-JKMN-PQRS ")));
        check("O3 lower case does not match", !OwnerSlot.matches(s, ascii("abcd-efgh-jkmn-pqrs")));
        check("O3 a RELEASED slot never matches",
                !OwnerSlot.matches(OwnerSlot.decode(OwnerSlot.releasedForm()), CODE));
        check("O3 null and empty never match", !OwnerSlot.matches(null, CODE) && !OwnerSlot.matches(s, null)
                && !OwnerSlot.matches(s, new byte[0]));

        // A wrong code whose tag shares the first byte with the right one: a prefix compare would accept it.
        OwnerSlot.Slot one = OwnerSlot.decode(OwnerSlot.encodeArmed(DPUB, SALT, 1, CODE, ORIGIN, DAYS, RTH));
        byte[] right = OwnerSlot.tagU(CODE, SALT, 1, DPUB);
        byte[] twin = null;
        for (int n = 0; n < 100000 && twin == null; n++) {
            byte[] c = ascii("ABCD-EFGH-JKMN-" + n);
            byte[] t = OwnerSlot.tagU(c, SALT, 1, DPUB);
            if (t[0] == right[0] && !Arrays.equals(t, right)) {
                twin = c;
            }
        }
        check("O3 a code whose tag shares the first byte exists", twin != null);
        check("O3 a code whose tag shares the first byte does not match", twin != null && !OwnerSlot.matches(one, twin));
    }

    // O4: each status in the decode order, and the encoder's refusals.
    static void o4() {
        byte[] a = armed();
        check("O4 null is NONE", statusOf(null) == OwnerSlot.Status.NONE);
        check("O4 empty is NONE", statusOf(new byte[0]) == OwnerSlot.Status.NONE);
        check("O4 81 bytes is BAD_LENGTH", statusOf(Arrays.copyOf(a, 81)) == OwnerSlot.Status.BAD_LENGTH);
        check("O4 83 bytes is BAD_LENGTH", statusOf(Arrays.copyOf(a, 83)) == OwnerSlot.Status.BAD_LENGTH);
        check("O4 SVER 2 is BAD_VERSION", statusOf(with(a, 0, 2)) == OwnerSlot.Status.BAD_VERSION);
        check("O4 CFLAGS 1 is BAD_FLAGS", statusOf(with(a, 1, 1)) == OwnerSlot.Status.BAD_FLAGS);
        check("O4 CFLAGS 0x80 is BAD_FLAGS", statusOf(with(a, 1, 0x80)) == OwnerSlot.Status.BAD_FLAGS);
        check("O4 STATE 0 is BAD_STATE", statusOf(with(a, 3, 0)) == OwnerSlot.Status.BAD_STATE);
        check("O4 STATE 3 is BAD_STATE", statusOf(with(a, 3, 3)) == OwnerSlot.Status.BAD_STATE);
        byte[] z = a.clone();
        Arrays.fill(z, 4, 20, (byte) 0);
        check("O4 an all-zero DPUB while ARMED is BAD_DPUB", statusOf(z) == OwnerSlot.Status.BAD_DPUB);
        check("O4 KDF_ID 2 is BAD_KDF", statusOf(with(a, 36, 2)) == OwnerSlot.Status.BAD_KDF);
        check("O4 KDF_ITERS 0 is BAD_KDF", statusOf(withU32(a, 38, 0)) == OwnerSlot.Status.BAD_KDF);
        check("O4 KDF_ITERS 20,000,001 is BAD_KDF", statusOf(withU32(a, 38, 20_000_001L)) == OwnerSlot.Status.BAD_KDF);
        check("O4 KDF_ITERS 0xFFFFFFFF is BAD_KDF", statusOf(withU32(a, 38, 0xFFFFFFFFL)) == OwnerSlot.Status.BAD_KDF);
        check("O4 KDF_ITERS 20,000,000 is ARMED", statusOf(withU32(a, 38, 20_000_000L)) == OwnerSlot.Status.ARMED);
        byte[] co = a.clone();
        co[74] = 0;
        co[75] = 0;
        check("O4 CEIL_ORIGIN 0 is BAD_CEILING", statusOf(co) == OwnerSlot.Status.BAD_CEILING);
        byte[] cd = a.clone();
        cd[76] = 0;
        cd[77] = 0;
        check("O4 CEIL_DAYS 0 is BAD_CEILING", statusOf(cd) == OwnerSlot.Status.BAD_CEILING);
        check("O4 CEIL_RTH 0 is BAD_CEILING", statusOf(withU32(a, 78, 0)) == OwnerSlot.Status.BAD_CEILING);
        check("O4 AFLAGS 0xFF is ignored", statusOf(with(a, 2, 0xFF)) == OwnerSlot.Status.ARMED);
        check("O4 RSVD 0xFF is ignored", statusOf(with(a, 37, 0xFF)) == OwnerSlot.Status.ARMED);
        // The order: an earlier check wins over a later one.
        check("O4 SVER before CFLAGS", statusOf(with(with(a, 1, 1), 0, 2)) == OwnerSlot.Status.BAD_VERSION);
        check("O4 CFLAGS before STATE", statusOf(with(with(a, 3, 9), 1, 1)) == OwnerSlot.Status.BAD_FLAGS);
        check("O4 DPUB before KDF", statusOf(with(z, 36, 2)) == OwnerSlot.Status.BAD_DPUB);
        check("O4 KDF before the ceilings", statusOf(withU32(with(a, 36, 2), 78, 0)) == OwnerSlot.Status.BAD_KDF);
        check("O4 every status but ARMED is open", OwnerSlot.decode(with(a, 0, 2)).isOpen()
                && OwnerSlot.decode(with(a, 1, 1)).isOpen() && OwnerSlot.decode(with(a, 3, 0)).isOpen()
                && OwnerSlot.decode(z).isOpen() && OwnerSlot.decode(with(a, 36, 2)).isOpen()
                && OwnerSlot.decode(withU32(a, 78, 0)).isOpen() && OwnerSlot.decode(Arrays.copyOf(a, 81)).isOpen()
                && OwnerSlot.decode(null).isOpen() && OwnerSlot.decode(OwnerSlot.releasedForm()).isOpen());
        OwnerSlot.Slot bad = OwnerSlot.decode(with(a, 36, 2));
        check("O4 a non-ARMED slot exposes no field", bad.dpub().length == 0 && bad.saltU().length == 0
                && bad.kdfIters() == 0 && bad.ceilOriginMonths() == 0 && bad.ceilDays() == 0 && bad.ceilRth() == 0);
        check("O4 toString of BAD_KDF is the status only", "BAD_KDF".equals(bad.toString()));

        check("O4 encodeArmed refuses an all-zero DPUB",
                refuses(() -> OwnerSlot.encodeArmed(new byte[16], SALT, ITERS, CODE, ORIGIN, DAYS, RTH)));
        check("O4 encodeArmed refuses a 15-byte DPUB",
                refuses(() -> OwnerSlot.encodeArmed(new byte[15], SALT, ITERS, CODE, ORIGIN, DAYS, RTH)));
        check("O4 encodeArmed refuses a 17-byte SALT_U",
                refuses(() -> OwnerSlot.encodeArmed(DPUB, new byte[17], ITERS, CODE, ORIGIN, DAYS, RTH)));
        check("O4 encodeArmed refuses ITERS 0",
                refuses(() -> OwnerSlot.encodeArmed(DPUB, SALT, 0, CODE, ORIGIN, DAYS, RTH)));
        check("O4 encodeArmed refuses ITERS 20,000,001",
                refuses(() -> OwnerSlot.encodeArmed(DPUB, SALT, 20_000_001, CODE, ORIGIN, DAYS, RTH)));
        check("O4 encodeArmed refuses an empty code",
                refuses(() -> OwnerSlot.encodeArmed(DPUB, SALT, ITERS, new byte[0], ORIGIN, DAYS, RTH)));
        check("O4 encodeArmed refuses each zero ceiling",
                refuses(() -> OwnerSlot.encodeArmed(DPUB, SALT, ITERS, CODE, 0, DAYS, RTH))
                && refuses(() -> OwnerSlot.encodeArmed(DPUB, SALT, ITERS, CODE, ORIGIN, 0, RTH))
                && refuses(() -> OwnerSlot.encodeArmed(DPUB, SALT, ITERS, CODE, ORIGIN, DAYS, 0)));
        check("O4 encodeArmed refuses a ceiling that does not fit",
                refuses(() -> OwnerSlot.encodeArmed(DPUB, SALT, ITERS, CODE, 0x10000, DAYS, RTH))
                && refuses(() -> OwnerSlot.encodeArmed(DPUB, SALT, ITERS, CODE, ORIGIN, 0x10000, RTH))
                && refuses(() -> OwnerSlot.encodeArmed(DPUB, SALT, ITERS, CODE, ORIGIN, DAYS, 0x100000000L)));
        byte[] maxIters = withU32(a, 38, 20_000_000L);
        check("O4 decode keeps KDF_ITERS 20,000,000",
                OwnerSlot.decode(maxIters).kdfIters() == 20_000_000);
    }

    // O5: the one released form.
    static void o5() {
        byte[] r = OwnerSlot.releasedForm();
        OwnerSlot.Slot s = OwnerSlot.decode(r);
        check("O5 releasedForm decodes RELEASED", s.status() == OwnerSlot.Status.RELEASED);
        check("O5 RELEASED is open", s.isOpen());
        check("O5 releasedForm is 82 bytes, SVER 1, STATE 2", r.length == 82 && r[0] == 1 && r[3] == 2);
        check("O5 DPUB, SALT_U and TAG_U are zero", zero(r, 4, 16) && zero(r, 20, 16) && zero(r, 42, 32));
        check("O5 every other byte is zero", zero(r, 1, 2) && zero(r, 36, 6) && zero(r, 74, 8));
        byte[] other = OwnerSlot.encodeArmed(hex("ffeeddccbbaa99887766554433221100"),
                hex("00112233445566778899aabbccddeeff"), 2, ascii("WXYZ-WXYZ-WXYZ-WXYZ"), 1, 1, 1);
        check("O5 two different armed slots differ", !Arrays.equals(armed(), other));
        check("O5 releasedForm is one value, whatever was armed", Arrays.equals(r, OwnerSlot.releasedForm()));
        r[0] = 9;
        check("O5 releasedForm is a fresh array", OwnerSlot.releasedForm()[0] == 1);
    }

    // O6: read() through PdbContainer.
    static void o6() {
        List<PdbContainer.Section> both = new ArrayList<PdbContainer.Section>();
        both.add(new PdbContainer.Section(PdbContainer.STYPE_FLEET_ER, new byte[512]));
        both.add(new PdbContainer.Section(PdbContainer.STYPE_OWNER_SLOT, armed()));
        byte[] pdb = PdbContainer.encode(both);
        OwnerSlot.Slot s = OwnerSlot.read(pdb);
        check("O6 read() finds the ARMED slot beside a 0x0001 section", s.status() == OwnerSlot.Status.ARMED
                && Arrays.equals(s.dpub(), DPUB));
        check("O6 read() matches the right code", OwnerSlot.matches(s, CODE));

        List<PdbContainer.Section> er = new ArrayList<PdbContainer.Section>();
        er.add(new PdbContainer.Section(PdbContainer.STYPE_FLEET_ER, new byte[82]));
        check("O6 no 0x0004 section is NONE", OwnerSlot.read(PdbContainer.encode(er)).status() == OwnerSlot.Status.NONE);
        check("O6 an all-zero block is NONE", OwnerSlot.read(new byte[1024]).status() == OwnerSlot.Status.NONE);
        check("O6 null is NONE", OwnerSlot.read(null).status() == OwnerSlot.Status.NONE);
        byte[] torn = pdb.clone();
        torn[20] ^= 1;
        OwnerSlot.Slot t = OwnerSlot.read(torn);
        check("O6 a corrupted checksum is NOT_READABLE", t.status() == OwnerSlot.Status.NOT_READABLE);
        check("O6 NOT_READABLE is open", t.isOpen());

        List<PdbContainer.Section> rel = new ArrayList<PdbContainer.Section>();
        rel.add(new PdbContainer.Section(PdbContainer.STYPE_OWNER_SLOT, OwnerSlot.releasedForm()));
        check("O6 a released slot reads RELEASED",
                OwnerSlot.read(PdbContainer.encode(rel)).status() == OwnerSlot.Status.RELEASED);
    }

    // D1: never throws, on random payloads and on random blocks.
    static void d1() {
        Random rnd = new Random(13);
        int thrown = 0;
        for (int n = 0; n < 2000; n++) {
            byte[] p = new byte[rnd.nextInt(121)];
            rnd.nextBytes(p);
            if (p.length == 82 && rnd.nextBoolean()) {
                // Reach the ARMED checks as well: a valid header with random fields after it.
                p[0] = 1;
                p[1] = 0;
                p[3] = (byte) (1 + rnd.nextInt(2));
            }
            try {
                OwnerSlot.Slot s = OwnerSlot.decode(p);
                s.isOpen();
                s.toString();
                s.dpub();
                s.saltU();
                if (s.kdfIters() <= 10000) {
                    OwnerSlot.matches(s, CODE);
                }
                OwnerSlot.read(p);
            } catch (Throwable e) {
                thrown++;
            }
        }
        check("D1 decode, read and matches never throw on 2000 random payloads", thrown == 0);
    }
}
