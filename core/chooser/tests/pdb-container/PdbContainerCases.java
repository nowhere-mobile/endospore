package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.Random;

/**
 * NWP-20261227-26: PdbContainer under javac, alone. Exit 0 all pass, 1 a case failed.
 *
 * Expected bytes come from docs/owner-claim-spec.md section 2.1, written here as literals, never read from PdbContainer's
 * constants. The checksum is recomputed here with its own SHA-256 and label. Prints "hex G1 <hex>" and "hex G2 <hex>"
 * for the suite's python3 oracle.
 */
public final class PdbContainerCases {
    private static int failed = 0;

    private static final byte[] LABEL = "nowhere-pdb-v1|".getBytes(StandardCharsets.US_ASCII);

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

    /** Runs one case; anything it throws is a FAIL with the case's id. */
    private static void run(String id, Body b) {
        try {
            b.run();
        } catch (Throwable t) {
            check(id, false, "threw " + t.getClass().getSimpleName());
        }
    }

    private static PdbContainer.Section sec(int type, byte[] p) {
        return new PdbContainer.Section(type, p);
    }

    private static byte[] seq(int n, int base) {
        byte[] b = new byte[n];
        for (int i = 0; i < n; i++) {
            b[i] = (byte) (base + i);
        }
        return b;
    }

    private static byte[] fill(int n, int v) {
        byte[] b = new byte[n];
        Arrays.fill(b, (byte) v);
        return b;
    }

    private static List<PdbContainer.Section> list(PdbContainer.Section... s) {
        return new ArrayList<PdbContainer.Section>(Arrays.asList(s));
    }

    private static int u16(byte[] b, int off) {
        return ((b[off] & 0xFF) << 8) | (b[off + 1] & 0xFF);
    }

    private static String hex(byte[] b) {
        StringBuilder sb = new StringBuilder(b.length * 2);
        for (byte x : b) {
            sb.append(String.format("%02x", x & 0xFF));
        }
        return sb.toString();
    }

    private static byte[] sha(byte[] c, int totlen) throws Exception {
        MessageDigest md = MessageDigest.getInstance("SHA-256");
        md.update(LABEL);
        md.update(c, 0, totlen - 32);
        return md.digest();
    }

    /** Writes a fresh CHK at TOTLEN-32, for TOTLEN as the bytes now declare it. */
    private static byte[] rechk(byte[] c) throws Exception {
        int totlen = u16(c, 6);
        System.arraycopy(sha(c, totlen), 0, c, totlen - 32, 32);
        return c;
    }

    /** A container built here, sections in the given order and SECCNT as given; CHK recomputed. */
    private static byte[] raw(int seccnt, int[] types, byte[][] payloads) throws Exception {
        byte[] c = new byte[1024];
        c[0] = 0x4E; c[1] = 0x57; c[2] = 0x50; c[3] = 0x42; c[4] = 1; c[5] = (byte) seccnt;
        int off = 12;
        for (int i = 0; i < types.length; i++) {
            c[off] = (byte) (types[i] >>> 8); c[off + 1] = (byte) types[i];
            c[off + 2] = (byte) (payloads[i].length >>> 8); c[off + 3] = (byte) payloads[i].length;
            System.arraycopy(payloads[i], 0, c, off + 4, payloads[i].length);
            off += 4 + ((payloads[i].length + 3) & ~3);
        }
        int totlen = off + 32;
        c[6] = (byte) (totlen >>> 8); c[7] = (byte) totlen;
        return rechk(c);
    }

    private static final byte[] OWNER = seq(82, 0);
    private static final byte[] PORTAL = seq(8, 0xA0);

    private static byte[] g1() {
        return PdbContainer.encode(list(sec(0x0004, OWNER), sec(0x0005, PORTAL)));
    }

    private static boolean range(byte[] c, int from, byte[] want) {
        return c.length >= from + want.length && Arrays.equals(Arrays.copyOfRange(c, from, from + want.length), want);
    }

    private static boolean zeros(byte[] c, int from, int to) {
        for (int i = from; i < to; i++) {
            if (c[i] != 0) {
                return false;
            }
        }
        return true;
    }

    private static byte[] bytes(int... v) {
        byte[] b = new byte[v.length];
        for (int i = 0; i < v.length; i++) {
            b[i] = (byte) v[i];
        }
        return b;
    }

    private static PdbContainer.Status st(byte[] raw) {
        return PdbContainer.decode(raw).status();
    }

    private static void status(String id, byte[] raw, PdbContainer.Status want, String what) {
        PdbContainer.Status got;
        try {
            got = st(raw);
        } catch (Throwable t) {
            check(id, false, what + ": decode threw " + t.getClass().getSimpleName());
            return;
        }
        check(id, got == want, what + " -> " + got + " (want " + want + ")");
    }

    private static boolean throwsIae(Body b) {
        try {
            b.run();
        } catch (IllegalArgumentException e) {
            return true;
        } catch (Throwable t) {
            return false;
        }
        return false;
    }

    private static boolean throwsIse(Body b) {
        try {
            b.run();
        } catch (IllegalStateException e) {
            return true;
        } catch (Throwable t) {
            return false;
        }
        return false;
    }

    public static void main(String[] args) {
        // G1: the golden blob of owner-identity-spec section 5.3's example (TOTLEN 144).
        run("G1", () -> {
            byte[] c = g1();
            check("G1", c.length == 1024, "length " + c.length + " is 1024");
            check("G1", range(c, 0, bytes(0x4E, 0x57, 0x50, 0x42, 0x01, 0x02, 0x00, 0x90, 0, 0, 0, 0)),
                "bytes 0-11 are 4E 57 50 42 01 02 00 90 00 00 00 00");
            check("G1", range(c, 12, bytes(0x00, 0x04, 0x00, 0x52)), "bytes 12-15 are 00 04 00 52");
            check("G1", range(c, 16, OWNER), "bytes 16-97 are the owner slot's payload");
            check("G1", c.length > 99 && c[98] == 0 && c[99] == 0, "bytes 98-99 are the zero pad");
            check("G1", range(c, 100, bytes(0x00, 0x05, 0x00, 0x08)), "bytes 100-103 are 00 05 00 08");
            check("G1", range(c, 104, PORTAL), "bytes 104-111 are the portal payload");
            check("G1", c.length >= 144 && range(c, 112, sha(c, 144)),
                "bytes 112-143 are SHA-256(nowhere-pdb-v1| || bytes 0-111)");
            check("G1", c.length == 1024 && zeros(c, 144, 1024), "bytes 144-1023 are zero");
            byte[] rev = PdbContainer.encode(list(sec(0x0005, PORTAL), sec(0x0004, OWNER)));
            check("G1", Arrays.equals(c, rev), "0x0005 listed first gives the same bytes");
            PdbContainer.Result r = PdbContainer.decode(c);
            check("G1", r.ok() && r.tailClean(), "it decodes OK with a clean tail");
            System.out.println("hex G1 " + hex(c));
        });

        // G2: the three-section input for the oracle (types given 0x7777, 0x0001, 0x0004).
        run("G2", () -> {
            byte[] c = PdbContainer.encode(list(sec(0x7777, new byte[0]), sec(0x0001, seq(5, 0x10)),
                sec(0x0004, OWNER)));
            check("G2", c.length == 1024, "three sections: length " + c.length + " is 1024");
            System.out.println("hex G2 " + hex(c));
        });

        // R1: round trips, payload lengths 0..5 included; copies in and out.
        run("R1", () -> {
            int[][] sets = {{}, {1}, {4, 5}, {0x7777, 1, 9}, {2, 3, 4, 5, 6, 7}, {0xFFFF}};
            int len = 0;
            for (int[] types : sets) {
                List<PdbContainer.Section> in = new ArrayList<PdbContainer.Section>();
                for (int t : types) {
                    in.add(sec(t, seq(len % 6, t)));
                    len++;
                }
                PdbContainer.Result r = PdbContainer.decode(PdbContainer.encode(in));
                List<PdbContainer.Section> want = new ArrayList<PdbContainer.Section>(in);
                Collections.sort(want, (a, b) -> Integer.compare(a.type(), b.type()));
                boolean same = r.ok() && r.sections().size() == want.size();
                for (int i = 0; same && i < want.size(); i++) {
                    same = r.sections().get(i).type() == want.get(i).type()
                        && Arrays.equals(r.sections().get(i).payload(), want.get(i).payload())
                        && r.sections().get(i).length() == want.get(i).length();
                }
                check("R1", same, "round trip of " + types.length + " section(s)");
            }
            byte[] p = seq(5, 1);
            PdbContainer.Section s = sec(1, p);
            p[0] = 99;
            check("R1", s.payload()[0] == 1, "the section copies its payload in");
            s.payload()[1] = 99;
            check("R1", s.payload()[1] == 2, "the section copies its payload out");
            PdbContainer.Result r = PdbContainer.decode(g1());
            r.section(0x0004).payload()[0] = 99;
            check("R1", r.section(0x0004).payload()[0] == 0, "a decoded payload cannot be changed through a copy");
            check("R1", r.section(0x0006) == null, "section() of an absent type is null");
            check("R1", !s.toString().contains("1, 2") && !r.toString().contains("OWNER"),
                "toString prints no payload");
        });

        // P1: a 5-byte payload pads to 8, so the next header is at 12 + 4 + 8.
        run("P1", () -> {
            byte[] c = PdbContainer.encode(list(sec(0x0001, seq(5, 0x30)), sec(0x0004, OWNER)));
            check("P1", range(c, 21, bytes(0, 0, 0)), "bytes 21-23 are the zero pad");
            check("P1", range(c, 24, bytes(0x00, 0x04, 0x00, 0x52)), "the next header is at 24");
        });

        // D1: each status.
        run("D1", () -> {
            status("D1", null, PdbContainer.Status.EMPTY, "null");
            status("D1", new byte[0], PdbContainer.Status.EMPTY, "no bytes");
            status("D1", new byte[1024], PdbContainer.Status.EMPTY, "1024 zero bytes");
            check("D1", PdbContainer.decode(new byte[1024]).tailClean(), "EMPTY has a clean tail");
            status("D1", "nowhere-pdb-probe-v1".getBytes(StandardCharsets.US_ASCII), PdbContainer.Status.NOT_OURS,
                "PdbProbe's marker");
            status("D1", bytes(0x4E, 0x57, 0x50), PdbContainer.Status.NOT_OURS, "3 bytes of MAGIC");
            byte[] notMagic = g1();
            notMagic[3] = 0x43;
            status("D1", notMagic, PdbContainer.Status.NOT_OURS, "MAGIC NWPC");
            status("D1", bytes(0x4E, 0x57, 0x50, 0x42), PdbContainer.Status.BAD_LENGTH, "MAGIC alone");
            for (int v : new int[] {2, 3, 255, 0}) {
                byte[] c = g1();
                c[4] = (byte) v;
                status("D1", rechk(c), PdbContainer.Status.BAD_VERSION, "CVER " + v + " with CHK recomputed");
            }
            status("D1", Arrays.copyOf(g1(), 1023), PdbContainer.Status.BAD_LENGTH, "1023 bytes");
            status("D1", Arrays.copyOf(g1(), 1025), PdbContainer.Status.BAD_LENGTH, "1025 bytes");
            for (int t : new int[] {43, 1025, 0, 0xFFFF}) {
                byte[] c = g1();
                c[6] = (byte) (t >>> 8);
                c[7] = (byte) t;
                status("D1", c, PdbContainer.Status.BAD_TOTLEN, "TOTLEN " + t);
            }
            byte[] chk = g1();
            chk[120] ^= 1;
            status("D1", chk, PdbContainer.Status.BAD_CHECKSUM, "a CHK byte flipped");
            byte[] fl = g1();
            fl[9] = 1;
            status("D1", rechk(fl), PdbContainer.Status.BAD_FLAGS, "CFLAGS 1 with CHK recomputed");
            byte[] fl2 = g1();
            fl2[8] = (byte) 0x80;
            status("D1", rechk(fl2), PdbContainer.Status.BAD_FLAGS, "CFLAGS 0x8000 with CHK recomputed");

            // BAD_FRAME, each with CHK recomputed.
            byte[] c = g1();
            c[5] = 3;
            status("D1", rechk(c), PdbContainer.Status.BAD_FRAME, "SECCNT one too many");
            c = g1();
            c[5] = 1;
            status("D1", rechk(c), PdbContainer.Status.BAD_FRAME, "SECCNT one too few");
            c = g1();
            c[103] = 9;
            status("D1", rechk(c), PdbContainer.Status.BAD_FRAME, "the last SLEN overruns TOTLEN-32 by its pad");
            c = g1();
            c[103] = 40;
            status("D1", rechk(c), PdbContainer.Status.BAD_FRAME, "the last SLEN runs into CHK");
            c = g1();
            c[14] = (byte) 0xFF;
            c[15] = (byte) 0xFD;
            status("D1", rechk(c), PdbContainer.Status.BAD_FRAME, "SLEN 0xFFFD runs past the 1024 bytes");
            c = g1();
            c[14] = (byte) 0xFF;
            c[15] = (byte) 0xFF;
            status("D1", rechk(c), PdbContainer.Status.BAD_FRAME, "SLEN 0xFFFF runs past the 1024 bytes");
            c = g1();
            c[98] = 1;
            status("D1", rechk(c), PdbContainer.Status.BAD_FRAME, "a non-zero pad byte");
            c = g1();
            c[99] = (byte) 0x80;
            status("D1", rechk(c), PdbContainer.Status.BAD_FRAME, "the last pad byte non-zero");
            c = g1();
            c[12] = 0;
            c[13] = 0;
            status("D1", rechk(c), PdbContainer.Status.BAD_FRAME, "type 0");
            status("D1", raw(1, new int[0], new byte[0][]), PdbContainer.Status.BAD_FRAME,
                "SECCNT 1 with no section");
            byte[] partial = raw(0, new int[0], new byte[0][]);
            partial[7] = 46;
            status("D1", rechk(partial), PdbContainer.Status.BAD_FRAME, "SECCNT 0 with 2 bytes of section area");
            partial[5] = 1;
            status("D1", rechk(partial), PdbContainer.Status.BAD_FRAME, "a section header cut short");

            // DUPLICATE_TYPE, and BAD_FRAME before it.
            byte[] dup = g1();
            dup[101] = 0x04;
            status("D1", rechk(dup), PdbContainer.Status.DUPLICATE_TYPE, "type 0x0004 twice with CHK recomputed");
            byte[] dupFrame = g1();
            dupFrame[101] = 0x04;
            dupFrame[98] = 1;
            status("D1", rechk(dupFrame), PdbContainer.Status.BAD_FRAME, "a duplicate and a bad pad");
            check("D1", PdbContainer.decode(rechk(dup)).sections().isEmpty()
                && PdbContainer.decode(rechk(dup)).section(0x0004) == null, "a non-OK result exposes no section");

            // A non-ascending order still decodes, in the order read.
            PdbContainer.Result na = PdbContainer.decode(raw(2, new int[] {5, 4}, new byte[][] {PORTAL, OWNER}));
            check("D1", na.ok() && na.sections().get(0).type() == 5 && na.sections().get(1).type() == 4,
                "a non-ascending order decodes OK, in the order read");

            // Bit 0 of each byte 0..143 of G1 flipped: never OK.
            int bad = 0;
            for (int i = 0; i < 144; i++) {
                byte[] f = g1();
                f[i] ^= 1;
                if (st(f) == PdbContainer.Status.OK) {
                    bad++;
                }
            }
            check("D1", bad == 0, "bit 0 of each byte 0..143 flipped: " + bad + " decode OK (want 0)");
        });

        // D2: decode never throws.
        run("D2", () -> {
            Random rnd = new Random(1);
            byte[] prefix = bytes(0x4E, 0x57, 0x50, 0x42, 0x01);
            int threw = 0;
            for (int i = 0; i < 2000; i++) {
                byte[] b = new byte[rnd.nextInt(1101)];
                rnd.nextBytes(b);
                if (i % 2 == 0) {
                    System.arraycopy(prefix, 0, b, 0, Math.min(prefix.length, b.length));
                }
                try {
                    PdbContainer.decode(b);
                } catch (Throwable t) {
                    threw++;
                }
            }
            check("D2", threw == 0, "2000 random inputs, lengths 0..1100: " + threw + " threw (want 0)");
            // The same with a valid CHK, so the section walk is reached.
            Random r2 = new Random(1);
            threw = 0;
            int walked = 0;
            for (int i = 0; i < 2000; i++) {
                byte[] b = g1();
                for (int k = 0; k < 4; k++) {
                    b[5 + r2.nextInt(100)] = (byte) r2.nextInt(256);
                }
                int t = u16(b, 6);
                if (t >= 44 && t <= 1024) {
                    rechk(b);
                }
                try {
                    PdbContainer.Status s = PdbContainer.decode(b).status();
                    if (s == PdbContainer.Status.BAD_FRAME || s == PdbContainer.Status.OK
                        || s == PdbContainer.Status.DUPLICATE_TYPE) {
                        walked++;
                    }
                } catch (Throwable e) {
                    threw++;
                }
            }
            check("D2", threw == 0 && walked > 0,
                "2000 framed inputs with CHK recomputed: " + threw + " threw (want 0), " + walked + " walked");
        });

        // U1: unknown types decode OK, bytes unchanged.
        run("U1", () -> {
            byte[] u = seq(13, 0x55);
            byte[] proto = seq(172, 0x80);
            PdbContainer.Result r = PdbContainer.decode(PdbContainer.encode(list(sec(0x7777, u), sec(0x0002, proto))));
            check("U1", r.ok(), "types 0x7777 and 0x0002 decode OK");
            check("U1", r.ok() && Arrays.equals(r.section(0x7777).payload(), u)
                && Arrays.equals(r.section(0x0002).payload(), proto), "their bytes come back unchanged");
        });

        // F1: replace.
        run("F1", () -> {
            byte[] er = seq(300, 0x11);
            byte[] proto = seq(172, 0x77);
            byte[] blob = PdbContainer.encode(list(sec(0x0001, er), sec(0x0002, proto), sec(0x0004, OWNER)));
            byte[] owner2 = fill(82, 0xC3);
            byte[] after = PdbContainer.replace(blob, sec(0x0004, owner2));
            check("F1", range(after, 16, er) && range(after, 320, proto),
                "replacing 0x0004 keeps 0x0001 and 0x0002 byte-identical at the same offsets");
            check("F1", range(after, 0, Arrays.copyOfRange(blob, 0, 16)) && range(after, 316, bytes(0, 2, 0, 172)),
                "the header and 0x0002's header are unchanged");
            PdbContainer.Result ra = PdbContainer.decode(after);
            check("F1", ra.ok() && ra.sections().size() == 3 && Arrays.equals(ra.section(0x0004).payload(), owner2),
                "the new 0x0004 is in place");
            byte[] added = PdbContainer.replace(after, sec(0x0005, PORTAL));
            PdbContainer.Result rb = PdbContainer.decode(added);
            check("F1", rb.ok() && rb.sections().size() == 4 && rb.sections().get(3).type() == 0x0005
                && range(added, 16, er) && range(added, 320, proto), "adding 0x0005 places it last");
            byte[] one = PdbContainer.encode(list(sec(0x0004, OWNER)));
            byte[] cs = g1();
            cs[130] ^= 0x40;
            Object[][] fresh = {
                {"EMPTY (1024 zeros)", new byte[1024]}, {"EMPTY (null)", null},
                {"NOT_OURS", "nowhere-pdb-probe-v1".getBytes(StandardCharsets.US_ASCII)}, {"BAD_CHECKSUM", cs},
            };
            for (Object[] f : fresh) {
                byte[] got = PdbContainer.replace((byte[]) f[1], sec(0x0004, OWNER));
                check("F1", Arrays.equals(got, one), "replace over " + f[0] + " gives the one-section blob");
            }
            byte[] dup = g1();
            dup[101] = 0x04;
            final byte[] dupc = rechk(dup);
            check("F1", throwsIse(() -> PdbContainer.replace(dupc, sec(0x0004, OWNER))),
                "replace over DUPLICATE_TYPE throws IllegalStateException");
            for (int t : new int[] {0x0002, 0x0003}) {
                check("F1", throwsIae(() -> PdbContainer.replace(g1(), sec(t, proto))),
                    "replace with type " + t + " throws IllegalArgumentException");
                check("F1", throwsIae(() -> PdbContainer.replace(new byte[1024], sec(t, proto))),
                    "replace over EMPTY with type " + t + " throws IllegalArgumentException");
            }
        });

        // E1: encode bounds.
        run("E1", () -> {
            byte[] c = PdbContainer.encode(list(sec(1, fill(976, 0x5A))));
            check("E1", u16(c, 6) == 1024 && PdbContainer.decode(c).ok(), "a 976-byte payload encodes to TOTLEN 1024");
            check("E1", throwsIae(() -> PdbContainer.encode(list(sec(1, new byte[977])))), "977 bytes is refused");
            check("E1", throwsIae(() -> PdbContainer.encode(list(sec(4, OWNER), sec(4, OWNER)))),
                "a duplicate type is refused");
            check("E1", throwsIae(() -> PdbContainer.encode(list(sec(0, new byte[1])))), "type 0 is refused");
            check("E1", throwsIae(() -> PdbContainer.encode(list(sec(0x10000, new byte[1])))),
                "type 0x10000 is refused");
            List<PdbContainer.Section> many = new ArrayList<PdbContainer.Section>();
            for (int i = 1; i <= 256; i++) {
                many.add(sec(i, new byte[0]));
            }
            check("E1", throwsIae(() -> PdbContainer.encode(many)), "256 sections are refused");
            check("E1", throwsIae(() -> PdbContainer.replace(null, sec(4, new byte[977]))),
                "replace refuses a section that does not fit");
        });

        // T1: residue past TOTLEN reports, it does not change the status.
        run("T1", () -> {
            byte[] c = g1();
            c[1000] = 1;
            PdbContainer.Result r = PdbContainer.decode(c);
            check("T1", r.ok() && !r.tailClean(), "a non-zero byte at 1000: OK with tailClean false");
        });

        if (failed > 0) {
            System.out.println("FAILED " + failed);
            System.exit(1);
        }
    }
}
