package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.PrivateKey;
import java.security.Signature;
import java.security.spec.EdECPrivateKeySpec;
import java.security.spec.NamedParameterSpec;
import java.util.Arrays;
import java.util.Random;

/**
 * test-fleet-term-java.sh's cases (NWP-20261229-16): FleetTerm, compiled with FleetEnrolment and PdbContainer ALONE.
 *
 * <p>Every fixture is signed here with the JDK's Ed25519 from the seeds of RFC 8032 section 7.1: root A is TEST 1, the
 * fleet owner is TEST 2, and TEST 3 is a stranger who signs the forged fixtures. They are published test vectors.
 *
 * <p>Prints "ok ..." or "FAIL ..." per check and "hex T1 ..." for the shell's python3 oracle; exits 1 on any FAIL.
 */
public final class FleetTermCases {

    // RFC 8032 section 7.1, TEST 1, TEST 2 and TEST 3: the 32-byte private seed, and the public key where used.
    static final byte[] RFC8032_TEST1_SEED = hex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60");
    static final byte[] RFC8032_TEST1_PUB = hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
    static final byte[] RFC8032_TEST2_SEED = hex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb");
    static final byte[] RFC8032_TEST2_PUB = hex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c");
    static final byte[] RFC8032_TEST3_SEED = hex("c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7");
    static final byte[] RFC8032_TEST3_PUB = hex("fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025");

    // The labels of docs/fleet-signed-objects.md sections 3.1, 3.2 and 3.4, written here from the spec, never read
    // from the classes: a fixture signed with the class's own constant would follow a changed label.
    static final String CERT_LABEL = "nowhere-fleet-cert-v1|";
    static final String ER_LABEL = "nowhere-fleet-er-v1|";
    static final String TC_LABEL = "nowhere-fleet-tc-v1|";

    static final byte[][] ROOTS = {RFC8032_TEST1_PUB};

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

    static String toHex(byte[] b, int len) {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < len; i++) {
            sb.append(String.format("%02x", b[i] & 0xFF));
        }
        return sb.toString();
    }

    static byte[] sign(byte[] seed, String label, byte[] msg, int off, int len) {
        try {
            PrivateKey k = KeyFactory.getInstance("Ed25519")
                    .generatePrivate(new EdECPrivateKeySpec(NamedParameterSpec.ED25519, seed));
            Signature s = Signature.getInstance("Ed25519");
            s.initSign(k);
            s.update(label.getBytes(StandardCharsets.US_ASCII));
            s.update(msg, off, len);
            return s.sign();
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
    }

    static void putU16(byte[] b, int off, int v) {
        b[off] = (byte) (v >>> 8);
        b[off + 1] = (byte) v;
    }

    static void putU32(byte[] b, int off, long v) {
        for (int i = 0; i < 4; i++) {
            b[off + i] = (byte) (v >>> (24 - 8 * i));
        }
    }

    static void putU64(byte[] b, int off, long v) {
        for (int i = 0; i < 8; i++) {
            b[off + i] = (byte) (v >>> (56 - 8 * i));
        }
    }

    static byte[] ascii(String s) {
        return s.getBytes(StandardCharsets.US_ASCII);
    }

    static byte[] unit(int base) {
        byte[] u = new byte[16];
        for (int i = 0; i < 16; i++) {
            u[i] = (byte) (base + i);
        }
        return u;
    }

    static final byte[] ER_UNIT = unit(0x10);

    /**
     * An enrolled section 0x0001 payload (docs/fleet-signed-objects.md 3.2) for ER_UNIT, FO_PUB = TEST 2's key, the
     * FOC signed by root A (TEST 1), with SEQ_FLOOR = floor in its tail. Read through FleetEnrolment, never built
     * around it.
     */
    static FleetEnrolment.Er er(long floor) {
        return FleetEnrolment.readSection(erPayload(floor), ROOTS);
    }

    /** er(floor)'s raw section 0x0001 payload; FleetEvalCases (NWP-20261230-14) writes its tail. */
    static byte[] erPayload(long floor) {
        byte[] c = new byte[108];
        c[0] = 0x4E;
        c[1] = 0x57;
        c[2] = 0x46;
        c[3] = 0x43;
        c[4] = 1;
        System.arraycopy(RFC8032_TEST2_PUB, 0, c, 8, 32);
        putU16(c, 40, 83);
        System.arraycopy(sign(RFC8032_TEST1_SEED, CERT_LABEL, c, 0, 44), 0, c, 44, 64);

        byte[] body = new byte[328];
        body[0] = 1;
        System.arraycopy(c, 0, body, 4, 108);
        System.arraycopy(ER_UNIT, 0, body, 112, 16);
        System.arraycopy(RFC8032_TEST3_PUB, 0, body, 128, 32);
        putU16(body, 192, 2535);
        putU16(body, 194, 90);
        putU16(body, 196, 2000);
        byte[] src = ascii("https://fleet.example/u");
        body[198] = (byte) src.length;
        System.arraycopy(src, 0, body, 200, src.length);
        byte[] sig = sign(RFC8032_TEST2_SEED, ER_LABEL, body, 0, body.length);

        byte[] p = new byte[4 + 328 + 64 + 116];
        p[0] = 1;
        p[1] = 1;
        putU16(p, 2, 328);
        System.arraycopy(body, 0, p, 4, 328);
        System.arraycopy(sig, 0, p, 4 + 328, 64);
        putU32(p, 4 + 328 + 64 + 4, floor);
        return p;
    }

    /** A mutable TC fixture (docs/fleet-signed-objects.md 3.4): the defaults build T1. */
    static final class Tc {
        byte[] magic = ascii("NWFT");
        int ver = 1;
        int cflags = 0;
        int mode = 2;
        int tflags = 1;
        byte[] unit = ER_UNIT.clone();
        long seq = 0x01020304L;
        long issued = 1767225600L;     // 2026-01-01
        long notAfter = 1798761600L;   // 2027-01-01
        long grace = 172800L;
        long budget = 0x00ABCDEFL;
        byte[] org = ascii("Fleet Co 1");
        byte[] contact = ascii("ops@fleet.ex");
        byte[] message = ascii("Return the unit now.");
        int orgLen = -1;               // -1 = org.length
        int extra = 0;                 // bytes appended past the three texts (or, negative, cut)
        byte[] signer = RFC8032_TEST2_SEED;
        String label = TC_LABEL;

        byte[] term() {
            int n = 56 + org.length + contact.length + message.length;
            byte[] t = new byte[n + extra];
            System.arraycopy(magic, 0, t, 0, 4);
            t[4] = (byte) ver;
            t[5] = (byte) cflags;
            t[6] = (byte) mode;
            t[7] = (byte) tflags;
            System.arraycopy(unit, 0, t, 8, 16);
            putU32(t, 24, seq);
            putU64(t, 28, issued);
            putU64(t, 36, notAfter);
            putU32(t, 44, grace);
            putU32(t, 48, budget);
            t[52] = (byte) (orgLen < 0 ? org.length : orgLen);
            t[53] = (byte) contact.length;
            putU16(t, 54, message.length);
            int off = 56;
            for (byte[] part : new byte[][] {org, contact, message}) {
                int k = Math.min(part.length, t.length - off);
                if (k > 0) {
                    System.arraycopy(part, 0, t, off, k);
                }
                off += part.length;
            }
            if (extra > 0) {
                t[t.length - 1] = 0x41;
            }
            return t;
        }

        byte[] sig(byte[] term) {
            return sign(signer, label, term, 0, term.length);
        }

        FleetTerm.Result verify(FleetEnrolment.Er e) {
            byte[] t = term();
            return FleetTerm.verify(t, sig(t), e);
        }
    }

    static FleetTerm.Status st(Tc tc, FleetEnrolment.Er e) {
        return tc.verify(e).status();
    }

    static boolean throwsIse(Runnable r) {
        try {
            r.run();
            return false;
        } catch (IllegalStateException e) {
            return true;
        }
    }

    public static void main(String[] args) {
        FleetEnrolment.Er er = er(5);
        check("fixture: the ER reads ENROLLED with SEQ_FLOOR 5", er.status() == FleetEnrolment.Status.ENROLLED
                && er.seqFloor() == 5);

        t1(er);
        t2(er);
        t3(er);
        t4(er);
        t5(er);
        t6(er);
        t7(er);
        t8();
        d1(er);

        if (fails != 0) {
            System.out.println("FleetTermCases: " + fails + " FAIL");
            System.exit(1);
        }
        System.out.println("FleetTermCases: all pass");
    }

    static void t1(FleetEnrolment.Er er) {
        Tc tc = new Tc();
        byte[] t = tc.term();
        check("T1 the TC is 56 + 10 + 12 + 20 = 98 bytes", t.length == 98 && tc.org.length == 10
                && tc.contact.length == 12 && tc.message.length == 20);
        System.out.println("hex T1 " + toHex(t, 56));
        byte[] sig = tc.sig(t);
        byte[] tCopy = t.clone();
        byte[] sigCopy = sig.clone();
        FleetTerm.Result r = FleetTerm.verify(t, sig, er);
        check("T1 verifies OK", r.status() == FleetTerm.Status.OK && r.ok());
        if (!r.ok()) {
            return;
        }
        check("T1 verify changes neither input", Arrays.equals(t, tCopy) && Arrays.equals(sig, sigCopy));
        check("T1 mode() 2 = blocked", r.mode() == FleetTerm.MODE_BLOCKED && r.mode() == 2);
        check("T1 recoverable()", r.recoverable());
        check("T1 unit() equals the ER's UNIT", Arrays.equals(r.unit(), ER_UNIT));
        byte[] u = r.unit();
        u[0] ^= 0x7F;
        check("T1 unit() is a copy", Arrays.equals(r.unit(), ER_UNIT));
        check("T1 seq() 0x01020304", r.seq() == 0x01020304L);
        check("T1 issued() 2026-01-01", r.issued() == 1767225600L);
        check("T1 notAfter() 2027-01-01", r.notAfter() == 1798761600L);
        check("T1 graceSecs() 172800", r.graceSecs() == 172800L);
        check("T1 budgetSecs() 0x00ABCDEF, limited", r.budgetSecs() == 0x00ABCDEFL && !r.budgetUnlimited());
        check("T1 org()", "Fleet Co 1".equals(r.org()));
        check("T1 contact()", "ops@fleet.ex".equals(r.contact()));
        check("T1 message()", "Return the unit now.".equals(r.message()));
        check("T1 toString is the status only", "OK".equals(r.toString()));
        check("T1 SEQ 0x01020304 advances past floor 5", FleetTerm.advances(r, er));
    }

    static void t2(FleetEnrolment.Er er) {
        Tc good = new Tc();
        byte[] t = good.term();
        byte[] sig = good.sig(t);

        check("T2 NO_ER: a null ER", FleetTerm.verify(t, sig, null).status() == FleetTerm.Status.NO_ER);
        check("T2 NO_ER before BAD_LENGTH", FleetTerm.verify(null, null, null).status() == FleetTerm.Status.NO_ER);

        byte[] shortTc = Arrays.copyOf(t, 55);
        byte[] badSig = sig.clone();
        badSig[3] ^= 0x10;
        check("T2 BAD_LENGTH: 55 bytes with a bad signature",
                FleetTerm.verify(shortTc, badSig, er).status() == FleetTerm.Status.BAD_LENGTH);
        check("T2 BAD_LENGTH: a null TC", FleetTerm.verify(null, sig, er).status() == FleetTerm.Status.BAD_LENGTH);
        check("T2 BAD_LENGTH: a null signature",
                FleetTerm.verify(t, null, er).status() == FleetTerm.Status.BAD_LENGTH);
        check("T2 BAD_LENGTH: a 63-byte signature",
                FleetTerm.verify(t, Arrays.copyOf(sig, 63), er).status() == FleetTerm.Status.BAD_LENGTH);
        check("T2 BAD_LENGTH: a 65-byte signature",
                FleetTerm.verify(t, Arrays.copyOf(sig, 65), er).status() == FleetTerm.Status.BAD_LENGTH);
        Tc longer = new Tc();
        longer.extra = 1;
        check("T2 BAD_LENGTH: one byte past 56 + the lengths, validly signed",
                st(longer, er) == FleetTerm.Status.BAD_LENGTH);
        Tc shorter = new Tc();
        shorter.extra = -1;
        check("T2 BAD_LENGTH: one byte short of 56 + the lengths, validly signed",
                st(shorter, er) == FleetTerm.Status.BAD_LENGTH);
        Tc huge = new Tc();
        huge.message = new byte[355];
        Arrays.fill(huge.message, (byte) 0x41);
        check("T2 BAD_LENGTH: 433 bytes, consistent and validly signed", huge.term().length == 433
                && st(huge, er) == FleetTerm.Status.BAD_LENGTH);

        Tc magic = new Tc();
        magic.magic = ascii("NWFS");
        check("T2 BAD_MAGIC", st(magic, er) == FleetTerm.Status.BAD_MAGIC);
        Tc ver = new Tc();
        ver.ver = 2;
        check("T2 BAD_VERSION", st(ver, er) == FleetTerm.Status.BAD_VERSION);
        Tc cflags = new Tc();
        cflags.cflags = 0x01;
        check("T2 BAD_FLAGS: CFLAGS 0x01, validly signed", st(cflags, er) == FleetTerm.Status.BAD_FLAGS);
        cflags.cflags = 0x80;
        check("T2 BAD_FLAGS: CFLAGS 0x80, validly signed", st(cflags, er) == FleetTerm.Status.BAD_FLAGS);

        Tc stranger = new Tc();
        stranger.signer = RFC8032_TEST3_SEED;
        check("T2 BAD_SIG: signed by TEST 3", st(stranger, er) == FleetTerm.Status.BAD_SIG);
        check("T2 BAD_SIG: one signature bit flipped", FleetTerm.verify(t, badSig, er).status()
                == FleetTerm.Status.BAD_SIG);
        Tc label = new Tc();
        label.label = "nowhere-fleet-settings-v1|";
        check("T2 BAD_SIG: signed under another object's label", st(label, er) == FleetTerm.Status.BAD_SIG);
        byte[] tampered = t.clone();
        tampered[tampered.length - 1] = 0x21;
        check("T2 BAD_SIG: a MESSAGE byte changed after signing",
                FleetTerm.verify(tampered, sig, er).status() == FleetTerm.Status.BAD_SIG);

        Tc other = new Tc();
        other.unit = unit(0x20);
        check("T2 OTHER_UNIT: another UNIT, signed by the fleet owner", st(other, er) == FleetTerm.Status.OTHER_UNIT);
        Tc forged = new Tc();
        forged.unit = unit(0x20);
        forged.signer = RFC8032_TEST3_SEED;
        check("T2 BAD_SIG: another UNIT signed by TEST 3 (forged other unit)",
                st(forged, er) == FleetTerm.Status.BAD_SIG);
        Tc forgedSeq = new Tc();
        forgedSeq.seq = 0;
        forgedSeq.mode = 9;
        forgedSeq.signer = RFC8032_TEST3_SEED;
        check("T2 BAD_SIG before any field: MODE 9 and SEQ 0 signed by TEST 3",
                st(forgedSeq, er) == FleetTerm.Status.BAD_SIG);

        Tc mode = new Tc();
        mode.mode = 0;
        mode.unit = unit(0x20);
        check("T2 OTHER_UNIT before BAD_MODE", st(mode, er) == FleetTerm.Status.OTHER_UNIT);
        Tc modeT = new Tc();
        modeT.mode = 0;
        modeT.tflags = 0x02;
        check("T2 BAD_MODE before BAD_TFLAGS", st(modeT, er) == FleetTerm.Status.BAD_MODE);
        Tc tfSeq = new Tc();
        tfSeq.tflags = 0x80;
        tfSeq.seq = 0;
        check("T2 BAD_TFLAGS before BAD_SEQ", st(tfSeq, er) == FleetTerm.Status.BAD_TFLAGS);
        Tc seq = new Tc();
        seq.seq = 0;
        check("T2 BAD_SEQ: SEQ 0, validly signed", st(seq, er) == FleetTerm.Status.BAD_SEQ);
        seq.notAfter = 0;
        check("T2 BAD_SEQ before BAD_TIME", st(seq, er) == FleetTerm.Status.BAD_SEQ);
        Tc time = new Tc();
        time.notAfter = 0;
        time.org = new byte[] {0x07};
        check("T2 BAD_TIME before BAD_TEXT", st(time, er) == FleetTerm.Status.BAD_TIME);
        Tc text = new Tc();
        text.org = new byte[] {0x07};
        check("T2 BAD_TEXT: a 0x07 byte in ORG", st(text, er) == FleetTerm.Status.BAD_TEXT);
        Tc seqMax = new Tc();
        seqMax.seq = 0xFFFFFFFFL;
        FleetTerm.Result rm = seqMax.verify(er);
        check("T2 OK: SEQ 0xFFFFFFFF reads 4294967295", rm.ok() && rm.seq() == 4294967295L);

        FleetTerm.Result bad = stranger.verify(er);
        check("T2 a non-OK toString is the status only", "BAD_SIG".equals(bad.toString()));
        check("T2 every getter of a non-OK result throws", throwsIse(bad::mode) && throwsIse(bad::recoverable)
                && throwsIse(bad::unit) && throwsIse(bad::seq) && throwsIse(bad::issued) && throwsIse(bad::notAfter)
                && throwsIse(bad::graceSecs) && throwsIse(bad::budgetSecs) && throwsIse(bad::budgetUnlimited)
                && throwsIse(bad::org) && throwsIse(bad::contact) && throwsIse(bad::message));
        check("T2 a non-OK result is not ok()", !bad.ok());
    }

    static void t3(FleetEnrolment.Er er) {
        for (int m = 0; m <= 5; m++) {
            Tc tc = new Tc();
            tc.mode = m;
            FleetTerm.Result r = tc.verify(er);
            if (m >= 1 && m <= 3) {
                check("T3 MODE " + m + " OK", r.ok() && r.mode() == m);
            } else {
                check("T3 MODE " + m + " BAD_MODE", r.status() == FleetTerm.Status.BAD_MODE);
            }
        }
        Tc open = new Tc();
        open.mode = 1;
        check("T3 MODE 1 is MODE_OPEN", open.verify(er).mode() == FleetTerm.MODE_OPEN);
        Tc released = new Tc();
        released.mode = 3;
        check("T3 MODE 3 is MODE_RELEASED", released.verify(er).mode() == FleetTerm.MODE_RELEASED);
        Tc tf = new Tc();
        tf.tflags = 0x02;
        check("T3 TFLAGS 0x02 BAD_TFLAGS", st(tf, er) == FleetTerm.Status.BAD_TFLAGS);
        tf.tflags = 0x03;
        check("T3 TFLAGS 0x03 BAD_TFLAGS", st(tf, er) == FleetTerm.Status.BAD_TFLAGS);
        tf.tflags = 0x01;
        FleetTerm.Result r1 = tf.verify(er);
        check("T3 TFLAGS 0x01 recoverable", r1.ok() && r1.recoverable());
        tf.tflags = 0x00;
        FleetTerm.Result r0 = tf.verify(er);
        check("T3 TFLAGS 0x00 not recoverable", r0.ok() && !r0.recoverable());
    }

    static void t4(FleetEnrolment.Er er) {
        long[][] rows = {
            {1704067200L, 1}, {4102444800L, 1}, {1704067199L, 0}, {4102444801L, 0}, {0L, 0},
            {0x8000000000000000L, 0}, {0xFFFFFFFFFFFFFFFFL, 0}
        };
        for (long[] row : rows) {
            Tc tc = new Tc();
            tc.notAfter = row[0];
            FleetTerm.Result r = tc.verify(er);
            if (row[1] == 1) {
                check("T4 NOT_AFTER " + Long.toUnsignedString(row[0]) + " OK", r.ok() && r.notAfter() == row[0]);
            } else {
                check("T4 NOT_AFTER " + Long.toUnsignedString(row[0]) + " BAD_TIME",
                        r.status() == FleetTerm.Status.BAD_TIME);
            }
        }
        Tc iss = new Tc();
        iss.issued = 0xFFFFFFFFFFFFFFFEL;
        FleetTerm.Result ri = iss.verify(er);
        check("T4 ISSUED is read as signed, not clamped here", ri.ok() && ri.issued() == 0xFFFFFFFFFFFFFFFEL);
    }

    static void t5(FleetEnrolment.Er er) {
        long[][] rows = {{3600L, 86400L}, {0L, 86400L}, {86399L, 86400L}, {86400L, 86400L}, {90000L, 90000L},
            {0xFFFFFFFFL, 4294967295L}};
        for (long[] row : rows) {
            Tc tc = new Tc();
            tc.grace = row[0];
            FleetTerm.Result r = tc.verify(er);
            check("T5 GRACE_SECS " + row[0] + " reads " + row[1], r.ok() && r.graceSecs() == row[1]);
        }
        Tc b = new Tc();
        b.budget = 0;
        FleetTerm.Result r0 = b.verify(er);
        check("T5 BUDGET_SECS 0 unlimited", r0.ok() && r0.budgetUnlimited() && r0.budgetSecs() == 0);
        b.budget = 0xFFFFFFFFL;
        FleetTerm.Result rm = b.verify(er);
        check("T5 BUDGET_SECS 0xFFFFFFFF is 4294967295, limited", rm.ok() && !rm.budgetUnlimited()
                && rm.budgetSecs() == 4294967295L);
    }

    static byte[] fill(int n, int c) {
        byte[] b = new byte[n];
        Arrays.fill(b, (byte) c);
        return b;
    }

    static void t6(FleetEnrolment.Er er) {
        Tc max = new Tc();
        max.org = fill(48, 0x20);
        max.contact = fill(48, 0x7E);
        max.message = fill(280, 0x4D);
        FleetTerm.Result r = max.verify(er);
        check("T6 the 432-byte maximum OK", max.term().length == 432 && r.ok() && r.org().length() == 48
                && r.contact().length() == 48 && r.message().length() == 280);
        Tc empty = new Tc();
        empty.org = new byte[0];
        empty.contact = new byte[0];
        empty.message = new byte[0];
        FleetTerm.Result re = empty.verify(er);
        check("T6 the 56-byte minimum OK, every text empty", empty.term().length == 56 && re.ok()
                && re.org().isEmpty() && re.contact().isEmpty() && re.message().isEmpty());
        Tc org = new Tc();
        org.org = fill(49, 0x41);
        check("T6 ORG_LEN 49 BAD_TEXT", st(org, er) == FleetTerm.Status.BAD_TEXT);
        Tc contact = new Tc();
        contact.contact = fill(49, 0x41);
        check("T6 CONTACT_LEN 49 BAD_TEXT", st(contact, er) == FleetTerm.Status.BAD_TEXT);
        Tc msg = new Tc();
        msg.org = new byte[0];
        msg.contact = new byte[0];
        msg.message = fill(281, 0x41);
        check("T6 MESSAGE_LEN 281 BAD_TEXT", st(msg, er) == FleetTerm.Status.BAD_TEXT);
        Tc del = new Tc();
        del.message = ascii("Return the unit now.");
        del.message[5] = 0x7F;
        check("T6 a 0x7F byte in MESSAGE BAD_TEXT", st(del, er) == FleetTerm.Status.BAD_TEXT);
        Tc hi = new Tc();
        hi.contact = ascii("ops@fleet.ex");
        hi.contact[0] = (byte) 0xC3;
        check("T6 a 0xC3 byte in CONTACT BAD_TEXT", st(hi, er) == FleetTerm.Status.BAD_TEXT);
        Tc lo = new Tc();
        lo.org = ascii("Fleet Co 1");
        lo.org[9] = 0x1F;
        check("T6 a 0x1F byte in ORG BAD_TEXT", st(lo, er) == FleetTerm.Status.BAD_TEXT);
    }

    static void t7(FleetEnrolment.Er er) {
        Tc s5 = new Tc();
        s5.seq = 5;
        FleetTerm.Result r5 = s5.verify(er);
        check("T7 SEQ 5 over floor 5 verifies OK", r5.ok());
        check("T7 SEQ 5 over floor 5 does not advance (a rollback)", !FleetTerm.advances(r5, er));
        Tc s6 = new Tc();
        s6.seq = 6;
        FleetTerm.Result r6 = s6.verify(er);
        check("T7 SEQ 6 over floor 5 advances", r6.ok() && FleetTerm.advances(r6, er));
        Tc s4 = new Tc();
        s4.seq = 4;
        check("T7 SEQ 4 over floor 5 does not advance", !FleetTerm.advances(s4.verify(er), er));
        Tc bad = new Tc();
        bad.seq = 6;
        bad.signer = RFC8032_TEST3_SEED;
        check("T7 a non-OK result does not advance", !FleetTerm.advances(bad.verify(er), er));
        check("T7 a null result does not advance", !FleetTerm.advances(null, er));
        check("T7 a null ER does not advance", !FleetTerm.advances(r6, null));
        FleetEnrolment.Er rel = FleetEnrolment.readSection(FleetEnrolment.releasedPayload(), ROOTS);
        check("T7 a released ER does not advance", !FleetTerm.advances(r6, rel));
        FleetEnrolment.Er high = er(0xFFFFFFFEL);
        Tc top = new Tc();
        top.seq = 0xFFFFFFFFL;
        check("T7 SEQ 0xFFFFFFFF over floor 0xFFFFFFFE advances", FleetTerm.advances(top.verify(high), high));
        top.seq = 0xFFFFFFFEL;
        check("T7 SEQ 0xFFFFFFFE over floor 0xFFFFFFFE does not advance",
                !FleetTerm.advances(top.verify(high), high));
    }

    static void t8() {
        FleetEnrolment.Er rel = FleetEnrolment.readSection(FleetEnrolment.releasedPayload(), ROOTS);
        check("T8 fixture: the released form reads RELEASED", rel.status() == FleetEnrolment.Status.RELEASED);
        Tc tc = new Tc();
        check("T8 a released ER gives NO_ER", st(tc, rel) == FleetTerm.Status.NO_ER);
        FleetEnrolment.Er none = FleetEnrolment.readSection(null, ROOTS);
        check("T8 a NONE ER gives NO_ER", st(tc, none) == FleetTerm.Status.NO_ER);
        FleetEnrolment.Er wrongRoot = FleetEnrolment.readSection(erPayloadBytes(), new byte[][] {RFC8032_TEST3_PUB});
        check("T8 an ER under another root gives NO_ER", wrongRoot.status() == FleetEnrolment.Status.BAD_CERT
                && st(tc, wrongRoot) == FleetTerm.Status.NO_ER);
    }

    /** The raw payload of er(5), rebuilt so T8 can read it under another root. */
    static byte[] erPayloadBytes() {
        FleetEnrolment.Er e = er(5);
        byte[] body = e.body();
        byte[] p = new byte[4 + body.length + 64 + 116];
        p[0] = 1;
        p[1] = 1;
        putU16(p, 2, body.length);
        System.arraycopy(body, 0, p, 4, body.length);
        System.arraycopy(sign(RFC8032_TEST2_SEED, ER_LABEL, body, 0, body.length), 0, p, 4 + body.length, 64);
        return p;
    }

    static void d1(FleetEnrolment.Er er) {
        Random rnd = new Random(17);
        int thrown = 0;
        int ok = 0;
        for (int i = 0; i < 2000; i++) {
            byte[] t = new byte[rnd.nextInt(501)];
            rnd.nextBytes(t);
            if (i % 2 == 0 && t.length >= 4) {
                t[0] = 0x4E;
                t[1] = 0x57;
                t[2] = 0x46;
                t[3] = 0x54;
            }
            byte[] sig = new byte[i % 7 == 0 ? rnd.nextInt(80) : 64];
            rnd.nextBytes(sig);
            try {
                FleetTerm.Result r = FleetTerm.verify(t, sig, er);
                if (r == null) {
                    thrown++;
                } else if (r.ok()) {
                    ok++;
                }
            } catch (Throwable x) {
                thrown++;
            }
        }
        check("D1 2000 random inputs: none throws or returns null", thrown == 0);
        check("D1 2000 random inputs: none verifies", ok == 0);
    }
}
