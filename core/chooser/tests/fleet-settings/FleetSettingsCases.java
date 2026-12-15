package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.PrivateKey;
import java.security.Signature;
import java.security.spec.EdECPrivateKeySpec;
import java.security.spec.NamedParameterSpec;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Random;

/**
 * NWP-20261228-16: FleetSettings under javac, with PdbContainer alone. Exit 0 all pass, 1 a case failed.
 *
 * The objects are built here from docs/fleet-signed-objects.md sections 3.3 and 4, with literals, never from
 * FleetSettings' constants, and signed here with the JDK's Ed25519 from RFC 8032 section 7.1's published test seeds
 * (TEST 3 is the fleet's key, TEST 2 a stranger's). Prints "hex S1 <hex>", the S1 header, for the suite's python3
 * oracle.
 */
public final class FleetSettingsCases {
    private static int failed = 0;

    private static final byte[] LABEL = "nowhere-fleet-settings-v1|".getBytes(StandardCharsets.US_ASCII);

    /** RFC 8032 section 7.1, TEST 3: the published seed and its public key. */
    private static final byte[] RFC8032_TEST3_SEED =
            hex("c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7");
    private static final byte[] RFC8032_TEST3_PUB =
            hex("fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025");
    /** RFC 8032 section 7.1, TEST 2. */
    private static final byte[] RFC8032_TEST2_SEED =
            hex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb");
    private static final byte[] RFC8032_TEST2_PUB =
            hex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c");

    private static final byte[] ZERO_UNIT = new byte[16];
    private static final byte[] UNIT = seq(16, 0x10);
    private static final byte[] OTHER = seq(16, 0x40);

    /** The six v1 entries, 18 bytes: relay on, gate look on, Play off, push 1, Wi-Fi lock on, eSIM note on. */
    private static final byte[] SIX = hex("010101" + "020101" + "030100" + "040101" + "050101" + "060101");

    private interface Body {
        void run() throws Exception;
    }

    private static void check(String id, boolean ok, String what) {
        if (ok) {
            System.out.println("ok " + id + " " + what);
        } else {
            System.out.println("FAIL " + id + " " + what);
            failed++;
        }
    }

    private static void run(String id, Body b) {
        try {
            b.run();
        } catch (Throwable t) {
            check(id, false, "threw " + t.getClass().getSimpleName());
        }
    }

    private static byte[] hex(String s) {
        byte[] b = new byte[s.length() / 2];
        for (int i = 0; i < b.length; i++) {
            b[i] = (byte) Integer.parseInt(s.substring(2 * i, 2 * i + 2), 16);
        }
        return b;
    }

    private static String toHex(byte[] b) {
        StringBuilder sb = new StringBuilder();
        for (byte x : b) {
            sb.append(String.format("%02x", x & 0xFF));
        }
        return sb.toString();
    }

    private static byte[] seq(int n, int base) {
        byte[] b = new byte[n];
        for (int i = 0; i < n; i++) {
            b[i] = (byte) (base + i);
        }
        return b;
    }

    private static byte[] cat(byte[]... parts) {
        int n = 0;
        for (byte[] p : parts) {
            n += p.length;
        }
        byte[] out = new byte[n];
        int off = 0;
        for (byte[] p : parts) {
            System.arraycopy(p, 0, out, off, p.length);
            off += p.length;
        }
        return out;
    }

    /** The 32-byte header and the entries: section 3.3's bytes 0..31+N. entlen is written as given. */
    private static byte[] body(byte[] magic, int ver, int cflags, int entlen, byte[] unit, long seqNo, long rsvd,
            byte[] entries) {
        byte[] h = new byte[32];
        System.arraycopy(magic, 0, h, 0, 4);
        h[4] = (byte) ver;
        h[5] = (byte) cflags;
        h[6] = (byte) (entlen >>> 8);
        h[7] = (byte) entlen;
        System.arraycopy(unit, 0, h, 8, 16);
        for (int i = 0; i < 4; i++) {
            h[24 + i] = (byte) (seqNo >>> (24 - 8 * i));
            h[28 + i] = (byte) (rsvd >>> (24 - 8 * i));
        }
        return cat(h, entries);
    }

    private static byte[] body(int cflags, byte[] unit, long seqNo, byte[] entries) {
        return body(hex("4e574653"), 1, cflags, entries.length, unit, seqNo, 0, entries);
    }

    /** body || Ed25519(seed, label || body). */
    private static byte[] signed(byte[] body, byte[] seed) throws Exception {
        PrivateKey k = KeyFactory.getInstance("Ed25519")
                .generatePrivate(new EdECPrivateKeySpec(NamedParameterSpec.ED25519, seed));
        Signature s = Signature.getInstance("Ed25519");
        s.initSign(k);
        s.update(LABEL);
        s.update(body);
        return cat(body, s.sign());
    }

    private static byte[] obj(byte[] unit, long seqNo, byte[] entries) throws Exception {
        return signed(body(0, unit, seqNo, entries), RFC8032_TEST3_SEED);
    }

    private static FleetSettings.Result v(byte[] o) {
        return FleetSettings.verify(o, RFC8032_TEST3_PUB, UNIT, 0);
    }

    private static void status(String id, FleetSettings.Result r, FleetSettings.Status want, String what) {
        check(id, r != null && r.status() == want, what + " -> " + want + " (got " + r + ")");
    }

    /** Every getter reads its absent meaning. */
    private static boolean allAbsent(FleetSettings.Result r) {
        return !r.callRelayAllowed() && r.gateLookOwnerOnly() == null && r.playFixed() == null
                && r.wifiLock() == null && !r.esimNote();
    }

    /** An encoded NWPB container holding these sections. */
    private static byte[] pdbOf(PdbContainer.Section... s) {
        return PdbContainer.encode(Arrays.asList(s));
    }

    /** True when r is OK and its section of this type holds exactly want. */
    private static boolean payloadIs(PdbContainer.Result r, int type, byte[] want) {
        PdbContainer.Section s = r == null ? null : r.section(type);
        return s != null && Arrays.equals(s.payload(), want);
    }

    private static boolean allZeroBytes(byte[] b) {
        for (byte x : b) {
            if (x != 0) return false;
        }
        return true;
    }

    /**
     * A 1024-byte container with section 0x0001 twice and a valid checksum, built here from docs/owner-claim-spec.md
     * section 2.1 (encode refuses a duplicate type), so decode reaches its duplicate check.
     */
    private static byte[] duplicateType() throws Exception {
        byte[] c = new byte[1024];
        c[0] = 0x4E;
        c[1] = 0x57;
        c[2] = 0x50;
        c[3] = 0x42;
        c[4] = 1;
        c[5] = 2;
        int totlen = 12 + 2 * (4 + 8) + 32;
        c[6] = (byte) (totlen >>> 8);
        c[7] = (byte) totlen;
        for (int k = 0; k < 2; k++) {
            int off = 12 + k * 12;
            c[off + 1] = 0x01;
            c[off + 3] = 8;
            System.arraycopy(seq(8, 0x20 + 8 * k), 0, c, off + 4, 8);
        }
        java.security.MessageDigest md = java.security.MessageDigest.getInstance("SHA-256");
        md.update("nowhere-pdb-v1|".getBytes(StandardCharsets.US_ASCII));
        md.update(c, 0, totlen - 32);
        System.arraycopy(md.digest(), 0, c, totlen - 32, 32);
        return c;
    }

    public static void main(String[] args) {
        run("S1", () -> {
            byte[] o = obj(UNIT, 0x01020304L, SIX);
            check("S1", o.length == 114, "the six-entry object is 114 bytes (N = 18)");
            System.out.println("hex S1 " + toHex(Arrays.copyOf(o, 32)));
            byte[] copy = o.clone();
            FleetSettings.Result r = v(o);
            status("S1", r, FleetSettings.Status.OK, "UNIT equal to the ER's unit");
            check("S1", Arrays.equals(o, copy), "verify does not change the object");
            check("S1", r.seq() == 0x01020304L, "seq() is SEQ read big-endian");
            check("S1", r.callRelayAllowed(), "0x01 = 1: call relay allowed");
            check("S1", Boolean.TRUE.equals(r.gateLookOwnerOnly()), "0x02 = 1: gate look owner-only TRUE");
            check("S1", Boolean.FALSE.equals(r.playFixed()), "0x03 = 0: Play fixed FALSE (Play off, no question)");
            check("S1", Boolean.TRUE.equals(r.wifiLock()), "0x05 = 1: Wi-Fi lock TRUE");
            check("S1", r.esimNote(), "0x06 = 1: eSIM note");
            check("S1", r.unknownCount() == 0, "no unknown entries");
            check("S1", "OK".equals(r.toString()), "toString is the status only");
            status("S1", FleetSettings.verify(obj(ZERO_UNIT, 1, SIX), RFC8032_TEST3_PUB, UNIT, 0),
                    FleetSettings.Status.OK, "UNIT all zero, with an ER unit");
            status("S1", FleetSettings.verify(obj(ZERO_UNIT, 1, SIX), RFC8032_TEST3_PUB, null, 0),
                    FleetSettings.Status.OK, "UNIT all zero, with no ER unit");
            FleetSettings.Result neg = v(obj(UNIT, 2, hex("010100" + "020100" + "030101" + "050100" + "060100")));
            status("S1", neg, FleetSettings.Status.OK, "the opposite values");
            check("S1", !neg.callRelayAllowed() && Boolean.FALSE.equals(neg.gateLookOwnerOnly())
                    && Boolean.TRUE.equals(neg.playFixed()) && Boolean.FALSE.equals(neg.wifiLock()) && !neg.esimNote(),
                    "0x01 0, 0x02 FALSE, 0x03 TRUE, 0x05 FALSE, 0x06 false");
            FleetSettings.Result rsvd = v(signed(body(hex("4e574653"), 1, 0, 18, UNIT, 3, 0xDEADBEEFL, SIX),
                    RFC8032_TEST3_SEED));
            status("S1", rsvd, FleetSettings.Status.OK, "nonzero RSVD is signed and ignored");
        });

        run("S2", () -> {
            byte[] good = obj(UNIT, 1, SIX);
            byte[] forged = good.clone();
            forged[113] ^= 1;
            status("S2", FleetSettings.verify(null, RFC8032_TEST3_PUB, UNIT, 0), FleetSettings.Status.BAD_LENGTH,
                    "null");
            status("S2", v(new byte[0]), FleetSettings.Status.BAD_LENGTH, "empty");
            status("S2", v(Arrays.copyOf(forged, 95)), FleetSettings.Status.BAD_LENGTH,
                    "95 bytes with a bad signature");
            status("S2", v(Arrays.copyOf(good, 113)), FleetSettings.Status.BAD_LENGTH, "one byte short of 96 + ENTLEN");
            status("S2", v(Arrays.copyOf(good, 115)), FleetSettings.Status.BAD_LENGTH, "one byte past 96 + ENTLEN");
            byte[] badMagicShort = Arrays.copyOf(good, 100);
            badMagicShort[0] = 'X';
            status("S2", v(badMagicShort), FleetSettings.Status.BAD_LENGTH, "bad MAGIC and bad length");
            byte[] e0 = signed(body(hex("4e574654"), 2, 1, 0, UNIT, 1, 0, new byte[0]), RFC8032_TEST3_SEED);
            status("S2", v(e0), FleetSettings.Status.BAD_MAGIC, "MAGIC NWFT, VER 2 and CFLAGS 1");
            byte[] e1 = signed(body(hex("4e574653"), 2, 1, 0, UNIT, 1, 0, new byte[0]), RFC8032_TEST3_SEED);
            status("S2", v(e1), FleetSettings.Status.BAD_VERSION, "VER 2 and CFLAGS 1");
            status("S2", v(signed(body(hex("4e574653"), 0, 0, 0, UNIT, 1, 0, new byte[0]), RFC8032_TEST3_SEED)),
                    FleetSettings.Status.BAD_VERSION, "VER 0");
            status("S2", v(signed(body(1, UNIT, 1, SIX), RFC8032_TEST3_SEED)), FleetSettings.Status.BAD_FLAGS,
                    "CFLAGS bit 0, validly signed");
            status("S2", v(signed(body(0x80, UNIT, 1, SIX), RFC8032_TEST3_SEED)), FleetSettings.Status.BAD_FLAGS,
                    "CFLAGS bit 7, validly signed");
            byte[] big = new byte[265];
            byte[] flagsBig = cat(body(hex("4e574653"), 1, 2, 265, UNIT, 1, 0, big), new byte[64]);
            status("S2", v(flagsBig), FleetSettings.Status.BAD_FLAGS, "CFLAGS bit 1 and ENTLEN 265");
            byte[] tooBig = cat(body(hex("4e574653"), 1, 0, 265, UNIT, 1, 0, big), new byte[64]);
            status("S2", FleetSettings.verify(tooBig, null, UNIT, 0), FleetSettings.Status.TOO_LARGE,
                    "ENTLEN 265 and no key");
            status("S2", FleetSettings.verify(forged, null, UNIT, 0), FleetSettings.Status.NO_KEY, "no key");
            status("S2", FleetSettings.verify(forged, new byte[31], UNIT, 0), FleetSettings.Status.NO_KEY,
                    "a 31-byte key");
            status("S2", FleetSettings.verify(forged, Arrays.copyOf(RFC8032_TEST3_PUB, 33), UNIT, 0),
                    FleetSettings.Status.NO_KEY, "a 33-byte key");
            status("S2", FleetSettings.verify(good, new byte[32], UNIT, 0), FleetSettings.Status.NO_KEY,
                    "an all-zero key, on a good object");
            status("S2", v(forged), FleetSettings.Status.BAD_SIG, "a signature bit flipped");
            byte[] bodyFlip = good.clone();
            bodyFlip[33] ^= 1;
            status("S2", v(bodyFlip), FleetSettings.Status.BAD_SIG, "an entry bit flipped");
            byte[] rsvdFlip = good.clone();
            rsvdFlip[31] ^= 1;
            status("S2", v(rsvdFlip), FleetSettings.Status.BAD_SIG, "an RSVD bit flipped after signing");
            byte[] forgedAll = signed(body(0, OTHER, 0, hex("0201010101")), RFC8032_TEST2_SEED);
            status("S2", v(forgedAll), FleetSettings.Status.BAD_SIG,
                    "a forged object with another UNIT, SEQ 0 and bad entries");
            byte[] e2 = obj(OTHER, 0, hex("0201010101"));
            status("S2", v(e2), FleetSettings.Status.OTHER_UNIT, "another UNIT, SEQ 0 and bad entries");
            byte[] e3 = obj(UNIT, 0, hex("0201010101"));
            status("S2", v(e3), FleetSettings.Status.STALE, "SEQ 0 and bad entries");
            byte[] e4 = obj(UNIT, 1, hex("0201010101"));
            status("S2", v(e4), FleetSettings.Status.BAD_ENTRIES, "descending entries");
            status("S2", v(good), FleetSettings.Status.OK, "the good object");
            FleetSettings.Result bad = v(forged);
            check("S2", allAbsent(bad) && bad.seq() == 0 && bad.unknownCount() == 0 && !bad.ok(),
                    "a rejected object reads every absent meaning, seq 0");
            check("S2", "BAD_SIG".equals(bad.toString()), "toString is the status only");
        });

        run("S3", () -> {
            byte[] o = obj(UNIT, 1, new byte[0]);
            check("S3", o.length == 96, "no entries: 96 bytes");
            FleetSettings.Result r = v(o);
            status("S3", r, FleetSettings.Status.OK, "no entries");
            check("S3", !r.callRelayAllowed(), "call relay absent: false");
            check("S3", r.gateLookOwnerOnly() == null, "gate look absent: null, the owner's switch governs");
            check("S3", r.playFixed() == null, "Play absent: null, Create asks");
            check("S3", r.wifiLock() == null, "Wi-Fi lock absent: null, the owner toggle governs");
            check("S3", !r.esimNote(), "eSIM note absent: false");
            check("S3", r.unknownCount() == 0, "no unknown entries");
        });

        run("S4", () -> {
            FleetSettings.Result r = v(obj(UNIT, 1, hex("040101")));
            status("S4", r, FleetSettings.Status.OK, "push 0x04 = 1 alone");
            check("S4", allAbsent(r), "push 0x04 = 1 changes no setting");
            check("S4", r.unknownCount() == 0, "push 0x04 is known, not counted unknown");
            FleetSettings.Result r2 = v(obj(UNIT, 1, hex("010100" + "040101")));
            status("S4", r2, FleetSettings.Status.OK, "relay 0 then push 1");
            check("S4", allAbsent(r2), "push 0x04 = 1 next to relay 0 changes no setting");
        });

        run("S5", () -> {
            FleetSettings.Result r = v(obj(UNIT, 1, hex("010101" + "0701ff" + "2003aabbcc")));
            status("S5", r, FleetSettings.Status.OK, "IDs 0x07 and 0x20 among the entries");
            check("S5", r.unknownCount() == 2, "0x07 and 0x20 counted unknown");
            check("S5", r.callRelayAllowed(), "0x01 still read next to unknown IDs");
            FleetSettings.Result len2 = v(obj(UNIT, 1, hex("01020101")));
            status("S5", len2, FleetSettings.Status.OK, "0x01 with LEN 2");
            check("S5", !len2.callRelayAllowed(), "0x01 with LEN 2 reads absent");
            FleetSettings.Result val2 = v(obj(UNIT, 1, hex("010102")));
            status("S5", val2, FleetSettings.Status.OK, "0x01 with value 2");
            check("S5", !val2.callRelayAllowed(), "0x01 with value 2 reads absent");
            FleetSettings.Result tri = v(obj(UNIT, 1, hex("02020101" + "0300" + "0501ff")));
            status("S5", tri, FleetSettings.Status.OK, "0x02 LEN 2, 0x03 LEN 0, 0x05 value 0xFF");
            check("S5", tri.gateLookOwnerOnly() == null && tri.playFixed() == null && tri.wifiLock() == null,
                    "malformed 0x02, 0x03 and 0x05 read absent (null)");
            FleetSettings.Result esim = v(obj(UNIT, 1, hex("06020101")));
            check("S5", esim.ok() && !esim.esimNote() && esim.unknownCount() == 0, "0x06 with LEN 2 reads absent");
        });

        run("S6", () -> {
            status("S6", v(obj(UNIT, 1, hex("010101" + "010100"))), FleetSettings.Status.BAD_ENTRIES,
                    "0x01 twice");
            status("S6", v(obj(UNIT, 1, hex("040101" + "040101"))), FleetSettings.Status.BAD_ENTRIES,
                    "push 0x04 twice");
            status("S6", v(obj(UNIT, 1, hex("0700" + "0700"))), FleetSettings.Status.BAD_ENTRIES,
                    "unknown 0x07 twice");
            status("S6", v(obj(UNIT, 1, hex("020101" + "010101"))), FleetSettings.Status.BAD_ENTRIES,
                    "0x02 before 0x01");
            status("S6", v(obj(UNIT, 1, hex("040101" + "030101"))), FleetSettings.Status.BAD_ENTRIES,
                    "push 0x04 before 0x03");
            status("S6", v(obj(UNIT, 1, hex("2000" + "0700"))), FleetSettings.Status.BAD_ENTRIES,
                    "unknown 0x20 before 0x07");
            status("S6", v(obj(UNIT, 1, hex("010101" + "02"))), FleetSettings.Status.BAD_ENTRIES,
                    "a lone ID byte at the end");
            status("S6", v(obj(UNIT, 1, hex("010501"))), FleetSettings.Status.BAD_ENTRIES,
                    "an entry past ENTLEN");
        });

        run("S7", () -> {
            status("S7", FleetSettings.verify(obj(UNIT, 5, SIX), RFC8032_TEST3_PUB, UNIT, 5),
                    FleetSettings.Status.STALE, "SEQ 5 over stored 5");
            status("S7", FleetSettings.verify(obj(UNIT, 4, SIX), RFC8032_TEST3_PUB, UNIT, 5),
                    FleetSettings.Status.STALE, "SEQ 4 over stored 5");
            FleetSettings.Result six = FleetSettings.verify(obj(UNIT, 6, SIX), RFC8032_TEST3_PUB, UNIT, 5);
            status("S7", six, FleetSettings.Status.OK, "SEQ 6 over stored 5");
            check("S7", six.seq() == 6, "seq() 6");
            status("S7", FleetSettings.verify(obj(UNIT, 0, SIX), RFC8032_TEST3_PUB, UNIT, 0),
                    FleetSettings.Status.STALE, "SEQ 0 with stored 0");
            status("S7", FleetSettings.verify(obj(UNIT, 0, SIX), RFC8032_TEST3_PUB, UNIT, -1),
                    FleetSettings.Status.STALE, "SEQ 0 is STALE whatever storedSeq says (-1)");
            status("S7", FleetSettings.verify(obj(UNIT, 0, SIX), RFC8032_TEST3_PUB, UNIT, Long.MIN_VALUE),
                    FleetSettings.Status.STALE, "SEQ 0 is STALE whatever storedSeq says (MIN_VALUE)");
            FleetSettings.Result top = FleetSettings.verify(obj(UNIT, 0xFFFFFFFFL, SIX), RFC8032_TEST3_PUB, UNIT,
                    0x7FFFFFFFL);
            status("S7", top, FleetSettings.Status.OK, "SEQ 0xFFFFFFFF over stored 0x7FFFFFFF");
            check("S7", top.seq() == 0xFFFFFFFFL, "SEQ read unsigned");
            status("S7", FleetSettings.verify(obj(UNIT, 0x80000000L, SIX), RFC8032_TEST3_PUB, UNIT, 0xFFFFFFFFL),
                    FleetSettings.Status.STALE, "SEQ 0x80000000 under stored 0xFFFFFFFF");
        });

        run("S8", () -> {
            status("S8", v(obj(OTHER, 1, SIX)), FleetSettings.Status.OTHER_UNIT, "another unit's object");
            status("S8", FleetSettings.verify(obj(UNIT, 1, SIX), RFC8032_TEST3_PUB, null, 0),
                    FleetSettings.Status.OTHER_UNIT, "a unit object and no ER unit");
            status("S8", FleetSettings.verify(obj(UNIT, 1, SIX), RFC8032_TEST3_PUB, Arrays.copyOf(UNIT, 15), 0),
                    FleetSettings.Status.OTHER_UNIT, "a unit object and a 15-byte ER unit");
            byte[] lastDiff = UNIT.clone();
            lastDiff[15] ^= 1;
            status("S8", FleetSettings.verify(obj(UNIT, 1, SIX), RFC8032_TEST3_PUB, lastDiff, 0),
                    FleetSettings.Status.OTHER_UNIT, "an ER unit that differs in its last byte");
            byte[] t2 = signed(body(0, UNIT, 1, SIX), RFC8032_TEST2_SEED);
            status("S8", v(t2), FleetSettings.Status.BAD_SIG, "a TEST 2-signed object under the TEST 3 key");
            status("S8", FleetSettings.verify(t2, RFC8032_TEST2_PUB, UNIT, 0), FleetSettings.Status.OK,
                    "the same object under the TEST 2 key");
            byte[] noLabel = body(0, UNIT, 1, SIX);
            PrivateKey k = KeyFactory.getInstance("Ed25519")
                    .generatePrivate(new EdECPrivateKeySpec(NamedParameterSpec.ED25519, RFC8032_TEST3_SEED));
            Signature s = Signature.getInstance("Ed25519");
            s.initSign(k);
            s.update(noLabel);
            status("S8", v(cat(noLabel, s.sign())), FleetSettings.Status.BAD_SIG, "signed without the label");
        });

        run("S9", () -> {
            byte[] o = obj(UNIT, 3, SIX);
            List<PdbContainer.Section> with = new ArrayList<>();
            with.add(new PdbContainer.Section(0x0004, seq(82, 0)));
            with.add(new PdbContainer.Section(0x0006, o));
            PdbContainer.Result pdb = PdbContainer.decode(PdbContainer.encode(with));
            FleetSettings.Result r = FleetSettings.fromPdb(pdb, RFC8032_TEST3_PUB, UNIT);
            status("S9", r, FleetSettings.Status.OK, "fromPdb with section 0x0006");
            check("S9", r.seq() == 3 && r.callRelayAllowed(), "fromPdb reads the stored object");
            List<PdbContainer.Section> without = new ArrayList<>();
            without.add(new PdbContainer.Section(0x0004, seq(82, 0)));
            without.add(new PdbContainer.Section(0x0007, o));
            FleetSettings.Result none = FleetSettings.fromPdb(PdbContainer.decode(PdbContainer.encode(without)),
                    RFC8032_TEST3_PUB, UNIT);
            status("S9", none, FleetSettings.Status.ABSENT, "fromPdb without section 0x0006");
            check("S9", allAbsent(none) && none.seq() == 0, "ABSENT reads every absent meaning");
            status("S9", FleetSettings.fromPdb(null, RFC8032_TEST3_PUB, UNIT), FleetSettings.Status.ABSENT,
                    "fromPdb of null");
            byte[] broken = PdbContainer.encode(with);
            broken[20] ^= 1;
            PdbContainer.Result bad = PdbContainer.decode(broken);
            check("S9", !bad.ok(), "a container with a flipped byte does not decode OK");
            status("S9", FleetSettings.fromPdb(bad, RFC8032_TEST3_PUB, UNIT), FleetSettings.Status.ABSENT,
                    "fromPdb of a container that is not OK");
            byte[] forged = o.clone();
            forged[forged.length - 1] ^= 1;
            List<PdbContainer.Section> f = new ArrayList<>();
            f.add(new PdbContainer.Section(0x0006, forged));
            status("S9", FleetSettings.fromPdb(PdbContainer.decode(PdbContainer.encode(f)), RFC8032_TEST3_PUB, UNIT),
                    FleetSettings.Status.BAD_SIG, "fromPdb of a forged stored object");

            FleetSettings.Result s5 = v(obj(UNIT, 5, SIX));
            FleetSettings.Result s6 = v(obj(UNIT, 6, SIX));
            FleetSettings.Result s5b = v(obj(UNIT, 5, new byte[0]));
            FleetSettings.Result badSig = v(forged);
            check("S9", FleetSettings.mayReplace(s6, s5), "mayReplace: a higher SEQ replaces");
            check("S9", !FleetSettings.mayReplace(s5b, s5), "mayReplace: an equal SEQ does not");
            check("S9", !FleetSettings.mayReplace(s5, s6), "mayReplace: a lower SEQ does not");
            check("S9", !FleetSettings.mayReplace(badSig, FleetSettings.ABSENT), "mayReplace: a bad incoming never");
            check("S9", !FleetSettings.mayReplace(null, s5), "mayReplace: a null incoming never");
            check("S9", FleetSettings.mayReplace(s5, FleetSettings.ABSENT), "mayReplace: over ABSENT");
            check("S9", FleetSettings.mayReplace(s5, badSig), "mayReplace: over a stored object that is not OK");
            check("S9", FleetSettings.mayReplace(s5, null), "mayReplace: over null");
        });

        run("S10", () -> {
            byte[] e264 = cat(new byte[] {0x07, (byte) 255}, new byte[255], new byte[] {0x08, 5}, new byte[5]);
            byte[] o264 = obj(UNIT, 1, e264);
            check("S10", e264.length == 264 && o264.length == 360, "ENTLEN 264 makes a 360-byte object");
            FleetSettings.Result r = v(o264);
            status("S10", r, FleetSettings.Status.OK, "ENTLEN 264");
            check("S10", r.unknownCount() == 2, "its two unknown entries counted");
            byte[] e265 = cat(new byte[] {0x07, (byte) 255}, new byte[255], new byte[] {0x08, 6}, new byte[6]);
            byte[] o265 = obj(UNIT, 1, e265);
            check("S10", o265.length == 361, "ENTLEN 265 makes a 361-byte object");
            status("S10", v(o265), FleetSettings.Status.TOO_LARGE, "ENTLEN 265, validly signed");
        });

        run("S11", () -> {
            byte[] er = seq(64, 0x50);
            byte[] slot = seq(82, 0x90);
            byte[] pdb = pdbOf(new PdbContainer.Section(0x0001, er), new PdbContainer.Section(0x0004, slot));
            byte[] pdbCopy = pdb.clone();
            byte[] in = obj(UNIT, 5, SIX);
            byte[] inCopy = in.clone();
            byte[] out = FleetSettings.pdbWith(pdb, in, RFC8032_TEST3_PUB, UNIT);
            check("S11", out != null, "the six-entry SEQ 5 object is written beside 0x0001 and 0x0004");
            check("S11", Arrays.equals(pdb, pdbCopy) && Arrays.equals(in, inCopy), "the input arrays are not changed");
            PdbContainer.Result r = PdbContainer.decode(out);
            check("S11", r.ok() && r.sections().size() == 3, "the result decodes OK with three sections");
            check("S11", payloadIs(r, 0x0006, inCopy), "0x0006 is the incoming object byte for byte");
            check("S11", payloadIs(r, 0x0001, er), "0x0001 is kept byte for byte");
            check("S11", payloadIs(r, 0x0004, slot), "0x0004 is kept byte for byte");
            FleetSettings.Result stored = FleetSettings.fromPdb(r, RFC8032_TEST3_PUB, UNIT);
            check("S11", stored.ok() && stored.seq() == 5 && stored.callRelayAllowed(), "fromPdb reads SEQ 5");
        });

        run("S12", () -> {
            byte[] er = seq(64, 0x50);
            byte[] slot = seq(82, 0x90);
            byte[] five = FleetSettings.pdbWith(
                    pdbOf(new PdbContainer.Section(0x0001, er), new PdbContainer.Section(0x0004, slot)),
                    obj(UNIT, 5, SIX), RFC8032_TEST3_PUB, UNIT);
            check("S12", five != null, "the SEQ 5 container is written");
            byte[] fiveCopy = five.clone();
            check("S12", FleetSettings.pdbWith(five, obj(UNIT, 5, new byte[0]), RFC8032_TEST3_PUB, UNIT) == null,
                    "SEQ 5 over the stored SEQ 5 -> no write");
            check("S12", FleetSettings.pdbWith(five, obj(UNIT, 4, SIX), RFC8032_TEST3_PUB, UNIT) == null,
                    "SEQ 4 over the stored SEQ 5 -> no write");
            byte[] six = obj(UNIT, 6, hex("020100"));
            byte[] out = FleetSettings.pdbWith(five, six, RFC8032_TEST3_PUB, UNIT);
            check("S12", out != null, "SEQ 6 over the stored SEQ 5 -> written");
            check("S12", Arrays.equals(five, fiveCopy), "the stored container is not changed");
            PdbContainer.Result r = PdbContainer.decode(out);
            check("S12", payloadIs(r, 0x0006, six), "0x0006 is the SEQ 6 object byte for byte");
            check("S12", payloadIs(r, 0x0001, er) && payloadIs(r, 0x0004, slot), "0x0001 and 0x0004 are kept");
            FleetSettings.Result stored = FleetSettings.fromPdb(r, RFC8032_TEST3_PUB, UNIT);
            check("S12", stored.ok() && stored.seq() == 6, "fromPdb reads SEQ 6");
            check("S12", !stored.callRelayAllowed() && stored.wifiLock() == null && !stored.esimNote(),
                    "a setting SEQ 6 leaves out reads its absent meaning (replace whole, no merge)");
            check("S12", Boolean.FALSE.equals(stored.gateLookOwnerOnly()), "the setting SEQ 6 carries is read");
        });

        run("S13", () -> {
            byte[] in = obj(UNIT, 1, SIX);
            byte[] noEr = pdbOf(new PdbContainer.Section(0x0004, seq(82, 0x90)));
            check("S13", PdbContainer.decode(noEr).ok(), "the 0x0004-only container decodes OK");
            check("S13", FleetSettings.pdbWith(noEr, in, RFC8032_TEST3_PUB, UNIT) == null,
                    "a container with 0x0004 and no 0x0001 -> no write");

            byte[] e264 = cat(new byte[] {0x07, (byte) 255}, new byte[255], new byte[] {0x08, 5}, new byte[5]);
            byte[] o264 = obj(UNIT, 1, e264);
            byte[] full = pdbOf(new PdbContainer.Section(0x0001, seq(512, 0)),
                    new PdbContainer.Section(0x0004, seq(64, 0x30)), new PdbContainer.Section(0x0005, seq(64, 0x70)),
                    new PdbContainer.Section(0x0007, seq(8, 0xA0)));
            check("S13", o264.length == 360 && PdbContainer.decode(full).ok(),
                    "the full container (0x0001 512, 0x0004 64, 0x0005 64, 0x0007 8) decodes OK");
            check("S13", FleetSettings.verify(o264, RFC8032_TEST3_PUB, UNIT, 0).ok(), "the ENTLEN 264 object verifies");
            check("S13", FleetSettings.pdbWith(full, o264, RFC8032_TEST3_PUB, UNIT) == null,
                    "no room for an ENTLEN 264 object -> no write");

            byte[] empty = new byte[1024];
            check("S13", FleetSettings.pdbWith(empty, in, RFC8032_TEST3_PUB, UNIT) == null,
                    "an EMPTY (all-zero) container -> no write");
            check("S13", allZeroBytes(empty), "the EMPTY container is not changed");
            byte[] rnd = new byte[1024];
            new Random(13).nextBytes(rnd);
            check("S13", FleetSettings.pdbWith(rnd, in, RFC8032_TEST3_PUB, UNIT) == null,
                    "a random 1024-byte container -> no write");
            check("S13", FleetSettings.pdbWith(null, in, RFC8032_TEST3_PUB, UNIT) == null, "a null container -> no write");

            byte[] dup = duplicateType();
            check("S13", PdbContainer.decode(dup).status() == PdbContainer.Status.DUPLICATE_TYPE,
                    "the duplicate-type container decodes DUPLICATE_TYPE");
            check("S13", FleetSettings.pdbWith(dup, in, RFC8032_TEST3_PUB, UNIT) == null,
                    "a container with a duplicate type -> no write");

            byte[] good = pdbOf(new PdbContainer.Section(0x0001, seq(64, 0x50)));
            check("S13", FleetSettings.pdbWith(good, signed(body(0, UNIT, 1, SIX), RFC8032_TEST2_SEED),
                    RFC8032_TEST3_PUB, UNIT) == null, "another key's object -> no write");
            check("S13", FleetSettings.pdbWith(good, obj(OTHER, 1, SIX), RFC8032_TEST3_PUB, UNIT) == null,
                    "another unit's object -> no write");
            check("S13", FleetSettings.pdbWith(good, null, RFC8032_TEST3_PUB, UNIT) == null,
                    "a null incoming -> no write");
            check("S13", FleetSettings.pdbWith(good, in, RFC8032_TEST3_PUB, UNIT) != null,
                    "the same container and a good object -> written (the refusals above are the input's)");
        });

        run("S14", () -> {
            byte[] er = seq(64, 0x50);
            byte[] t2 = signed(body(0, UNIT, 9, SIX), RFC8032_TEST2_SEED);
            byte[] pdb = pdbOf(new PdbContainer.Section(0x0001, er), new PdbContainer.Section(0x0004, seq(82, 0x90)),
                    new PdbContainer.Section(0x0006, t2));
            status("S14", FleetSettings.fromPdb(PdbContainer.decode(pdb), RFC8032_TEST3_PUB, UNIT),
                    FleetSettings.Status.BAD_SIG, "the stored TEST 2 object fails verify under the TEST 3 key");
            byte[] one = obj(UNIT, 1, SIX);
            byte[] out = FleetSettings.pdbWith(pdb, one, RFC8032_TEST3_PUB, UNIT);
            check("S14", out != null, "a verified SEQ 1 object replaces a stored object that no longer verifies");
            PdbContainer.Result r = PdbContainer.decode(out);
            check("S14", payloadIs(r, 0x0006, one) && payloadIs(r, 0x0001, er), "0x0006 replaced, 0x0001 kept");

            byte[] e264 = cat(new byte[] {0x07, (byte) 255}, new byte[255], new byte[] {0x08, 5}, new byte[5]);
            byte[] o264 = obj(UNIT, 1, e264);
            byte[] er512 = seq(512, 0);
            byte[] big = FleetSettings.pdbWith(pdbOf(new PdbContainer.Section(0x0001, er512)), o264,
                    RFC8032_TEST3_PUB, UNIT);
            check("S14", big != null, "an ENTLEN 264 object fits beside a 512-byte 0x0001 with no 0x0004");
            PdbContainer.Result rb = PdbContainer.decode(big);
            check("S14", payloadIs(rb, 0x0006, o264) && payloadIs(rb, 0x0001, er512),
                    "the 360-byte object and the 512-byte 0x0001 are both held byte for byte");
        });

        run("D1", () -> {
            Random rnd = new Random(11);
            int threw = 0;
            int signedPath = 0;
            for (int i = 0; i < 2000; i++) {
                byte[] b = new byte[rnd.nextInt(401)];
                rnd.nextBytes(b);
                if (i % 2 == 0 && b.length >= 8) {
                    b[0] = 0x4E;
                    b[1] = 0x57;
                    b[2] = 0x46;
                    b[3] = 0x53;
                    b[4] = 1;
                    if (i % 4 == 0 && b.length >= 96 && b.length <= 360) {
                        b[5] = 0;
                        b[6] = (byte) ((b.length - 96) >>> 8);
                        b[7] = (byte) (b.length - 96);
                        signedPath++;
                    }
                }
                byte[] unit = rnd.nextBoolean() ? null : seq(rnd.nextInt(20), rnd.nextInt(256));
                try {
                    FleetSettings.Result r = FleetSettings.verify(b, RFC8032_TEST3_PUB, unit, rnd.nextLong());
                    if (r == null || r.toString() == null) threw++;
                } catch (Throwable t) {
                    threw++;
                }
            }
            check("D1", threw == 0, "2000 random inputs never throw nor return null (" + signedPath
                    + " reach the signature check)");
            check("D1", signedPath > 100, "a fair share of the inputs reach the signature check");
        });

        if (failed != 0) {
            System.out.println("FleetSettingsCases: " + failed + " FAILED");
            System.exit(1);
        }
        System.out.println("FleetSettingsCases: all pass");
    }
}
