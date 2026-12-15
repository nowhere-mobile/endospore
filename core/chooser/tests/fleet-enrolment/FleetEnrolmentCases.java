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
 * test-fleet-enrolment-java.sh's cases (NWP-20261228-15): FleetEnrolment, compiled with PdbContainer ALONE.
 *
 * <p>Every fixture is signed here with the JDK's Ed25519 from the secret keys of RFC 8032 section 7.1: root A is
 * TEST 1, the fleet owner is TEST 2, SET_PUB is TEST 3's public key. They are published test vectors, not keys.
 *
 * <p>Prints "ok ..." or "FAIL ..." per check and "hex K1 ..." for the shell's python3 oracle; exits 1 on any FAIL.
 */
public final class FleetEnrolmentCases {

    // RFC 8032 section 7.1, TEST 1, TEST 2 and TEST 3: the 32-byte private seed and its public key.
    static final byte[] RFC8032_TEST1_SEED = hex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60");
    static final byte[] RFC8032_TEST1_PUB = hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
    static final byte[] RFC8032_TEST2_SEED = hex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb");
    static final byte[] RFC8032_TEST2_PUB = hex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c");
    static final byte[] RFC8032_TEST3_PUB = hex("fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025");

    // The labels of docs/fleet-signed-objects.md sections 3.1 and 3.2, written here from the spec, never read from
    // FleetEnrolment: a fixture signed with the class's own constant would follow a changed label.
    static final String CERT_LABEL = "nowhere-fleet-cert-v1|";
    static final String ER_LABEL = "nowhere-fleet-er-v1|";

    static final byte[] ROOT_A = RFC8032_TEST1_PUB;
    static final byte[] FO_PUB = RFC8032_TEST2_PUB;
    static final byte[] SET_PUB = RFC8032_TEST3_PUB;
    static final byte[][] ROOTS = {ROOT_A};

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

    static String toHex(byte[] b) {
        StringBuilder sb = new StringBuilder();
        for (byte x : b) {
            sb.append(String.format("%02x", x & 0xFF));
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

    /** A FOC carrying FO_PUB, signed by seed under label. */
    static byte[] foc(int rootId, int month, byte[] seed, String label) {
        byte[] c = new byte[FleetEnrolment.FOC_LEN];
        c[0] = 0x4E;
        c[1] = 0x57;
        c[2] = 0x46;
        c[3] = 0x43;
        c[4] = 1;
        c[6] = (byte) rootId;
        System.arraycopy(FO_PUB, 0, c, 8, 32);
        putU16(c, 40, month);
        System.arraycopy(sign(seed, label, c, 0, 44), 0, c, 44, 64);
        return c;
    }

    static byte[] goodFoc() {
        return foc(0, 83, RFC8032_TEST1_SEED, CERT_LABEL);
    }

    /** Re-signs a FOC after its signed bytes were changed. */
    static byte[] resignFoc(byte[] c) {
        System.arraycopy(sign(RFC8032_TEST1_SEED, CERT_LABEL, c, 0, 44), 0, c, 44, 64);
        return c;
    }

    /** A mutable ER fixture: the defaults build E1's 512-byte payload. */
    static final class Fx {
        int state = 1;
        int tver = 1;
        int bodyLen = 328;
        int bver = 1;
        int cflags = 0;
        int aflags = 0;
        byte[] cert = goodFoc();
        byte[] unit = new byte[16];
        byte[] seed = new byte[32];
        int epochDay = 2535;
        int ceilDays = 90;
        int ceilH = 2000;
        byte[] src = "https://fleet.example/u".getBytes(StandardCharsets.US_ASCII);
        int srcLen = -1;
        byte[] name = "Unit 7".getBytes(StandardCharsets.US_ASCII);
        int nameLen = -1;
        byte[] appended = null;      // BODY bytes 328.. when bodyLen > 328
        int signLen = -1;            // the body bytes signed; -1 = all of them
        String signLabel = ER_LABEL;
        byte[] signer = RFC8032_TEST2_SEED;
        boolean flipSig = false;
        byte[] tail = defaultTail();
        int extra = 0;               // bytes added (or, negative, cut) at the end

        Fx() {
            for (int i = 0; i < 16; i++) {
                unit[i] = (byte) (0x10 + i);
            }
            for (int i = 0; i < 32; i++) {
                seed[i] = (byte) (0xC0 + i);
            }
        }

        byte[] build() {
            byte[] body = new byte[bodyLen];
            body[0] = (byte) bver;
            body[1] = (byte) cflags;
            body[2] = (byte) aflags;
            System.arraycopy(cert, 0, body, 4, 108);
            System.arraycopy(unit, 0, body, 112, 16);
            System.arraycopy(SET_PUB, 0, body, 128, 32);
            System.arraycopy(seed, 0, body, 160, 32);
            putU16(body, 192, epochDay);
            putU16(body, 194, ceilDays);
            putU16(body, 196, ceilH);
            body[198] = (byte) (srcLen < 0 ? src.length : srcLen);
            body[199] = (byte) (nameLen < 0 ? name.length : nameLen);
            System.arraycopy(src, 0, body, 200, Math.min(src.length, 96));
            System.arraycopy(name, 0, body, 296, Math.min(name.length, 32));
            if (appended != null) {
                System.arraycopy(appended, 0, body, 328, appended.length);
            }
            byte[] sig = sign(signer, signLabel, body, 0, signLen < 0 ? bodyLen : signLen);
            if (flipSig) {
                sig[10] ^= 0x04;
            }
            byte[] p = new byte[4 + bodyLen + 64 + 116 + extra];
            p[0] = (byte) state;
            p[1] = (byte) tver;
            putU16(p, 2, bodyLen);
            int n = Math.min(bodyLen, p.length - 4);
            System.arraycopy(body, 0, p, 4, n);
            int rest = p.length - 4 - bodyLen;
            if (rest > 0) {
                System.arraycopy(sig, 0, p, 4 + bodyLen, Math.min(64, rest));
            }
            rest -= 64;
            if (rest > 0) {
                System.arraycopy(tail, 0, p, 4 + bodyLen + 64, Math.min(116, rest));
            }
            if (extra > 0) {
                p[p.length - 1] = 0x5A;
            }
            return p;
        }

        FleetEnrolment.Er read() {
            return FleetEnrolment.readSection(build(), ROOTS);
        }
    }

    static final long SEQ_FLOOR = 0x80000001L;
    static final long RUNTIME_SECS = 0xFFFFFFFEL;
    static final long WALL_HWM = 0x8000000012345678L;
    static final long HWM_RUNTIME = 0x01020304L;
    static final long UNLOCK_COUNTER = 0x05060708L;
    static final long WRITES = 0x090A0B0CL;
    static final long EXT_UNTIL = 0x0102030405060708L;
    static final long EXT_RUNTIME_UNTIL = 0x0D0E0F10L;
    static final long TC_RUNTIME_BASE = 0x11121314L;

    static byte[] defaultTail() {
        byte[] t = new byte[116];
        t[0] = 0x01;
        putU32(t, 4, SEQ_FLOOR);
        putU32(t, 8, 0xAAAAAAAAL);
        putU32(t, 12, RUNTIME_SECS);
        putU64(t, 16, WALL_HWM);
        putU32(t, 24, HWM_RUNTIME);
        putU32(t, 28, UNLOCK_COUNTER);
        putU32(t, 32, WRITES);
        putU64(t, 36, EXT_UNTIL);
        putU32(t, 44, EXT_RUNTIME_UNTIL);
        putU32(t, 48, TC_RUNTIME_BASE);
        for (int i = 0; i < 64; i++) {
            t[52 + i] = (byte) (0x40 + i);
        }
        return t;
    }

    static boolean tailAsDefault(FleetEnrolment.Er e) {
        if (!e.blocked() || e.seqFloor() != SEQ_FLOOR || e.runtimeSecs() != RUNTIME_SECS
                || e.wallHwm() != WALL_HWM || e.hwmRuntime() != HWM_RUNTIME || e.unlockCounter() != UNLOCK_COUNTER
                || e.writes() != WRITES || e.extUntil() != EXT_UNTIL || e.extRuntimeUntil() != EXT_RUNTIME_UNTIL
                || e.tcRuntimeBase() != TC_RUNTIME_BASE) {
            return false;
        }
        for (int s = 0; s < 8; s++) {
            byte[] want = new byte[8];
            for (int j = 0; j < 8; j++) {
                want[j] = (byte) (0x40 + 8 * s + j);
            }
            if (!Arrays.equals(e.nonce(s), want)) {
                return false;
            }
        }
        return true;
    }

    static boolean throwsIse(Runnable r) {
        try {
            r.run();
            return false;
        } catch (IllegalStateException e) {
            return true;
        }
    }

    static FleetEnrolment.Status st(FleetEnrolment.Er e) {
        return e.status();
    }

    public static void main(String[] args) {
        k1();
        c1();
        e1();
        e2();
        e3();
        e4();
        e5();
        e6();
        e7();
        e8();
        d1();
        r1();
        r2();
        r3();
        r4();
        r5();
        l1();
        l2();
        l3();
        l4();
        l5();
        l6();
        l7();
        l8();
        l9();
        l10();
        u1();
        u2();
        u3();
        u4();
        u5();
        u6();
        if (fails > 0) {
            System.out.println("FleetEnrolmentCases: " + fails + " FAILED");
            System.exit(1);
        }
        System.out.println("FleetEnrolmentCases: all pass");
    }

    static void k1() {
        byte[] k = FleetEnrolment.kid(RFC8032_TEST1_PUB);
        check("K1 kid is 8 bytes", k.length == 8);
        System.out.println("hex K1 " + toHex(k));
        boolean threw = false;
        try {
            FleetEnrolment.kid(new byte[31]);
        } catch (IllegalArgumentException e) {
            threw = true;
        }
        check("K1 kid refuses a 31-byte key", threw);
    }

    static void c1() {
        FleetEnrolment.CertResult r = FleetEnrolment.verifyCert(goodFoc(), new byte[][] {ROOT_A, SET_PUB});
        check("C1 ROOT_ID 0 verifies in slot 0", r.ok() && r.rootId() == 0 && r.issuedMonth() == 83
                && Arrays.equals(r.foPub(), FO_PUB));
        check("C1 ROOT_ID 0 does not verify with root A in slot 1",
                FleetEnrolment.verifyCert(goodFoc(), new byte[][] {SET_PUB, ROOT_A}).status()
                        == FleetEnrolment.CertStatus.BAD_SIG);
        byte[] one = foc(1, 83, RFC8032_TEST1_SEED, CERT_LABEL);
        r = FleetEnrolment.verifyCert(one, new byte[][] {SET_PUB, ROOT_A});
        check("C1 ROOT_ID 1 verifies in slot 1", r.ok() && r.rootId() == 1 && r.issuedMonth() == 83);
        check("C1 ROOT_ID 1 does not verify with root A in slot 0",
                FleetEnrolment.verifyCert(one, new byte[][] {ROOT_A, SET_PUB}).status()
                        == FleetEnrolment.CertStatus.BAD_SIG);
        check("C1 ISSUED_MONTH 0 is not a validity check",
                FleetEnrolment.verifyCert(foc(0, 0, RFC8032_TEST1_SEED, CERT_LABEL), ROOTS).ok());
        check("C1 toString is the status only", r.toString().equals("CertResult(OK)"));

        cert("C1 null", null, ROOTS, FleetEnrolment.CertStatus.BAD_LENGTH);
        cert("C1 107 bytes", Arrays.copyOf(goodFoc(), 107), ROOTS, FleetEnrolment.CertStatus.BAD_LENGTH);
        cert("C1 109 bytes", Arrays.copyOf(goodFoc(), 109), ROOTS, FleetEnrolment.CertStatus.BAD_LENGTH);
        byte[] c = goodFoc();
        c[3] = 0x42;
        cert("C1 MAGIC NWFB", resignFoc(c), ROOTS, FleetEnrolment.CertStatus.BAD_MAGIC);
        c = goodFoc();
        c[4] = 2;
        cert("C1 VER 2", resignFoc(c), ROOTS, FleetEnrolment.CertStatus.BAD_VERSION);
        c = goodFoc();
        c[5] = (byte) 0x80;
        cert("C1 a CFLAGS bit", resignFoc(c), ROOTS, FleetEnrolment.CertStatus.BAD_FLAGS);
        byte[][] three = {ROOT_A, ROOT_A, ROOT_A};
        cert("C1 ROOT_ID 2, three roots", foc(2, 83, RFC8032_TEST1_SEED, CERT_LABEL), three,
                FleetEnrolment.CertStatus.BAD_ROOT_ID);
        cert("C1 ROOT_ID 255", foc(255, 83, RFC8032_TEST1_SEED, CERT_LABEL), three,
                FleetEnrolment.CertStatus.BAD_ROOT_ID);
        cert("C1 null roots", goodFoc(), null, FleetEnrolment.CertStatus.NO_ROOT);
        cert("C1 no roots", goodFoc(), new byte[0][], FleetEnrolment.CertStatus.NO_ROOT);
        cert("C1 a null root", goodFoc(), new byte[][] {null, ROOT_A}, FleetEnrolment.CertStatus.NO_ROOT);
        cert("C1 a 31-byte root", goodFoc(), new byte[][] {Arrays.copyOf(ROOT_A, 31)},
                FleetEnrolment.CertStatus.NO_ROOT);
        cert("C1 an all-zero root", goodFoc(), new byte[][] {new byte[32]}, FleetEnrolment.CertStatus.NO_ROOT);
        cert("C1 ROOT_ID 1 with one root", one, ROOTS, FleetEnrolment.CertStatus.NO_ROOT);
        c = goodFoc();
        c[8] ^= 0x01;
        cert("C1 an FO_PUB bit flipped", c, ROOTS, FleetEnrolment.CertStatus.BAD_SIG);
        cert("C1 signed under the ER label", foc(0, 83, RFC8032_TEST1_SEED, ER_LABEL), ROOTS,
                FleetEnrolment.CertStatus.BAD_SIG);
        cert("C1 signed by the fleet owner, not the root", foc(0, 83, RFC8032_TEST2_SEED, CERT_LABEL),
                ROOTS, FleetEnrolment.CertStatus.BAD_SIG);
        FleetEnrolment.CertResult bad = FleetEnrolment.verifyCert(null, ROOTS);
        check("C1 no getter on a failed certificate", throwsIse(() -> bad.foPub()) && throwsIse(() -> bad.rootId())
                && throwsIse(() -> bad.issuedMonth()));
        check("C1 a failed certificate's toString is the status only",
                bad.toString().equals("CertResult(BAD_LENGTH)"));
    }

    static void cert(String what, byte[] foc, byte[][] roots, FleetEnrolment.CertStatus want) {
        FleetEnrolment.CertStatus got = FleetEnrolment.verifyCert(foc, roots).status();
        check(what + " -> " + want + " (got " + got + ")", got == want);
    }

    static void e1() {
        byte[] p = new Fx().build();
        check("E1 the payload is 512 bytes", p.length == 512);
        FleetEnrolment.Er e = FleetEnrolment.readSection(p, ROOTS);
        check("E1 ENROLLED", st(e) == FleetEnrolment.Status.ENROLLED && !e.isOpen());
        allGetters("E1", e, p);
        p[200] = 'X';
        check("E1 the reader holds a copy of the input", "https://fleet.example/u".equals(e.src()));
        byte[] u = e.unit();
        u[0] ^= 1;
        check("E1 unit() is a copy", e.unit()[0] == 0x10);

        byte[] owner = new byte[82];
        for (int i = 0; i < 82; i++) {
            owner[i] = (byte) (0x01 + i);
        }
        owner[0] = 0x01;
        List<PdbContainer.Section> s = new ArrayList<PdbContainer.Section>();
        s.add(new PdbContainer.Section(PdbContainer.STYPE_FLEET_ER, new Fx().build()));
        s.add(new PdbContainer.Section(PdbContainer.STYPE_OWNER_SLOT, owner));
        byte[] pdb = PdbContainer.encode(s);
        e = FleetEnrolment.read(pdb, ROOTS);
        check("E1 read() of a container with 0x0001 and 0x0004 -> ENROLLED", st(e) == FleetEnrolment.Status.ENROLLED);
        if (st(e) == FleetEnrolment.Status.ENROLLED) {
            allGetters("E1 read()", e, new Fx().build());
        }
        check("E1 the roots are a parameter: no roots -> BAD_CERT/NO_ROOT",
                FleetEnrolment.read(pdb, null).certStatus() == FleetEnrolment.CertStatus.NO_ROOT);
    }

    static void allGetters(String id, FleetEnrolment.Er e, byte[] p) {
        byte[] seed = new byte[32];
        for (int i = 0; i < 32; i++) {
            seed[i] = (byte) (0xC0 + i);
        }
        check(id + " unit", Arrays.equals(e.unit(), Arrays.copyOfRange(p, 116, 132)) && e.unit()[15] == 0x1F);
        check(id + " setPub is TEST 3's key", Arrays.equals(e.setPub(), SET_PUB));
        check(id + " foPub is TEST 2's key", Arrays.equals(e.foPub(), FO_PUB));
        check(id + " unlockSeed", Arrays.equals(e.unlockSeed(), seed));
        check(id + " epochDay", e.epochDay() == 2535);
        check(id + " ceilingDays", e.ceilingDays() == 90);
        check(id + " ceilingRuntimeH", e.ceilingRuntimeH() == 2000);
        check(id + " src", "https://fleet.example/u".equals(e.src()));
        check(id + " name", "Unit 7".equals(e.name()));
        check(id + " body is the 328 signed bytes as read", Arrays.equals(e.body(), Arrays.copyOfRange(p, 4, 332)));
        check(id + " the tail fields", tailAsDefault(e));
        check(id + " toString is the status only", e.toString().equals("Er(ENROLLED)"));
        check(id + " certStatus and containerStatus are null", e.certStatus() == null && e.containerStatus() == null);
        boolean threw = false;
        try {
            e.nonce(8);
        } catch (IllegalArgumentException x) {
            threw = true;
        }
        check(id + " nonce(8) refused", threw);
    }

    static void er(String what, Fx f, FleetEnrolment.Status want) {
        er(what, f.build(), want);
    }

    static void er(String what, byte[] p, FleetEnrolment.Status want) {
        FleetEnrolment.Er e = FleetEnrolment.readSection(p, ROOTS);
        check(what + " -> " + want + " (got " + e.status() + ")", e.status() == want);
        if (want != FleetEnrolment.Status.ENROLLED && want != FleetEnrolment.Status.RELEASED) {
            check(what + " is OPEN, no getter, status-only toString", e.isOpen() && throwsIse(() -> e.unit())
                    && throwsIse(() -> e.body()) && throwsIse(() -> e.seqFloor()) && throwsIse(() -> e.name())
                    && throwsIse(() -> e.unlockSeed()) && e.toString().equals("Er(" + want + ")"));
        }
    }

    static void e2() {
        Fx f;
        // Check 1.
        f = new Fx();
        f.state = 0;
        er("E2 check 1: STATE 0", f, FleetEnrolment.Status.BAD_STATE);
        f = new Fx();
        f.state = 3;
        er("E2 check 1: STATE 3, the rest valid", f, FleetEnrolment.Status.BAD_STATE);
        f = new Fx();
        f.state = 0xFF;
        er("E2 check 1: STATE 0xFF", f, FleetEnrolment.Status.BAD_STATE);
        // Check 2.
        er("E2 check 2: STATE 1 alone", new byte[] {1}, FleetEnrolment.Status.BAD_FRAME);
        er("E2 check 2: a 4-byte preamble alone", new byte[] {1, 1, 0x01, 0x48}, FleetEnrolment.Status.BAD_FRAME);
        f = new Fx();
        f.tver = 0;
        er("E2 check 2: TVER 0", f, FleetEnrolment.Status.BAD_FRAME);
        f = new Fx();
        f.tver = 2;
        er("E2 check 2: TVER 2", f, FleetEnrolment.Status.BAD_FRAME);
        er("E2 check 2: BODYLEN 327, framed and signed", shortBody(), FleetEnrolment.Status.BAD_FRAME);
        f = new Fx();
        f.extra = 1;
        er("E2 check 2: one trailing byte, signed", f, FleetEnrolment.Status.BAD_FRAME);
        f = new Fx();
        f.extra = -1;
        er("E2 check 2: one byte short", f, FleetEnrolment.Status.BAD_FRAME);
        f = new Fx();
        f.extra = 1;
        f.flipSig = true;
        er("E2 checks 2 and 5 fail: BAD_FRAME", f, FleetEnrolment.Status.BAD_FRAME);
        // Check 3.
        f = new Fx();
        f.bver = 2;
        er("E2 check 3: BVER 2", f, FleetEnrolment.Status.BAD_BODY);
        f = new Fx();
        f.cflags = 0x01;
        er("E2 check 3: body CFLAGS bit 0, signed", f, FleetEnrolment.Status.BAD_BODY);
        f = new Fx();
        f.cflags = 0x80;
        er("E2 check 3: body CFLAGS bit 7, signed", f, FleetEnrolment.Status.BAD_BODY);
        f = new Fx();
        f.cflags = 0x01;
        f.flipSig = true;
        er("E2 checks 3 and 5 fail: BAD_BODY", f, FleetEnrolment.Status.BAD_BODY);
        f = new Fx();
        f.aflags = 0xFF;
        er("E2 AFLAGS are advisory: accepted", f, FleetEnrolment.Status.ENROLLED);
        // Check 4.
        f = new Fx();
        f.cert = goodFoc();
        f.cert[50] ^= 0x01;
        er("E2 check 4: the FOC signature broken", f, FleetEnrolment.Status.BAD_CERT);
        FleetEnrolment.Er e = f.read();
        check("E2 check 4 carries the certificate status BAD_SIG", e.certStatus() == FleetEnrolment.CertStatus.BAD_SIG);
        f = new Fx();
        f.cert = foc(1, 83, RFC8032_TEST1_SEED, CERT_LABEL);
        e = f.read();
        check("E2 check 4: ROOT_ID 1 with one root -> BAD_CERT/NO_ROOT",
                e.status() == FleetEnrolment.Status.BAD_CERT && e.certStatus() == FleetEnrolment.CertStatus.NO_ROOT);
        f = new Fx();
        f.cert = goodFoc();
        f.cert[50] ^= 0x01;
        f.flipSig = true;
        er("E2 checks 4 and 5 fail: BAD_CERT", f, FleetEnrolment.Status.BAD_CERT);
        // Check 5.
        f = new Fx();
        f.flipSig = true;
        er("E2 check 5: an ER_SIG bit flipped", f, FleetEnrolment.Status.BAD_SIG);
        f = new Fx();
        f.signer = RFC8032_TEST1_SEED;
        er("E2 check 5: signed by the root, not FO_PUB", f, FleetEnrolment.Status.BAD_SIG);
        f = new Fx();
        f.signLabel = "";
        er("E2 check 5: signed over BODY without the label", f, FleetEnrolment.Status.BAD_SIG);
        f = new Fx();
        f.signLabel = CERT_LABEL;
        er("E2 check 5: signed under the cert label", f, FleetEnrolment.Status.BAD_SIG);
        f = new Fx();
        f.flipSig = true;
        f.ceilDays = 0;
        er("E2 checks 5 and 6 fail: BAD_SIG", f, FleetEnrolment.Status.BAD_SIG);
        // Check 6.
        f = new Fx();
        f.ceilDays = 0;
        f.srcLen = 0;
        er("E2 checks 6 and 7 fail: BAD_CEILING", f, FleetEnrolment.Status.BAD_CEILING);
        // Check 7.
        f = new Fx();
        f.srcLen = 0;
        er("E2 check 7: SRC_LEN 0", f, FleetEnrolment.Status.BAD_TEXT);
        er("E2 null", (byte[]) null, FleetEnrolment.Status.NONE);
        er("E2 empty", new byte[0], FleetEnrolment.Status.NONE);
    }

    /** BODYLEN 327: a frame whose length matches 4 + 327 + 64 + 116, signed over its 327 body bytes. */
    static byte[] shortBody() {
        byte[] full = new Fx().build();
        byte[] body = Arrays.copyOfRange(full, 4, 4 + 327);
        byte[] p = new byte[4 + 327 + 64 + 116];
        p[0] = 1;
        p[1] = 1;
        putU16(p, 2, 327);
        System.arraycopy(body, 0, p, 4, 327);
        System.arraycopy(sign(RFC8032_TEST2_SEED, ER_LABEL, body, 0, 327), 0, p, 331, 64);
        return p;
    }

    static void e3() {
        Fx f = new Fx();
        f.bodyLen = 332;
        f.appended = new byte[] {0x01, 0x02, 0x03, 0x04};
        byte[] p = f.build();
        FleetEnrolment.Er e = FleetEnrolment.readSection(p, ROOTS);
        check("E3 BODYLEN 332 signed whole -> ENROLLED (got " + e.status() + ")",
                e.status() == FleetEnrolment.Status.ENROLLED);
        if (e.status() == FleetEnrolment.Status.ENROLLED) {
            check("E3 the tail is read from offset 400, not 396", tailAsDefault(e));
            check("E3 body() is all 332 bytes as read", Arrays.equals(e.body(), Arrays.copyOfRange(p, 4, 336)));
            check("E3 the v1 fields parse from the first 328 bytes",
                    "Unit 7".equals(e.name()) && e.ceilingDays() == 90);
        }
        f = new Fx();
        f.bodyLen = 332;
        f.appended = new byte[] {0x01, 0x02, 0x03, 0x04};
        f.signLen = 328;
        er("E3 BODYLEN 332 signed over its first 328 bytes", f, FleetEnrolment.Status.BAD_SIG);
    }

    static void e4() {
        ceil("E4 1/1", 1, 1, FleetEnrolment.Status.ENROLLED);
        ceil("E4 365/8760", 365, 8760, FleetEnrolment.Status.ENROLLED);
        ceil("E4 CEILING_DAYS 0", 0, 100, FleetEnrolment.Status.BAD_CEILING);
        ceil("E4 CEILING_DAYS 366", 366, 100, FleetEnrolment.Status.BAD_CEILING);
        ceil("E4 CEILING_RUNTIME_H 0", 100, 0, FleetEnrolment.Status.BAD_CEILING);
        ceil("E4 CEILING_RUNTIME_H 8761", 100, 8761, FleetEnrolment.Status.BAD_CEILING);
        ceil("E4 CEILING_DAYS 0xFFFF", 0xFFFF, 100, FleetEnrolment.Status.BAD_CEILING);
    }

    static void ceil(String what, int days, int hours, FleetEnrolment.Status want) {
        Fx f = new Fx();
        f.ceilDays = days;
        f.ceilH = hours;
        er(what, f, want);
    }

    static void e5() {
        Fx f = new Fx();
        f.srcLen = 0;
        er("E5 SRC_LEN 0", f, FleetEnrolment.Status.BAD_TEXT);
        f = new Fx();
        f.srcLen = 97;
        er("E5 SRC_LEN 97", f, FleetEnrolment.Status.BAD_TEXT);
        f = new Fx();
        f.src = new byte[96];
        Arrays.fill(f.src, (byte) 'a');
        f.name = new byte[32];
        Arrays.fill(f.name, (byte) 'b');
        FleetEnrolment.Er e = f.read();
        check("E5 SRC_LEN 96 and NAME_LEN 32 accepted (got " + e.status() + ")",
                e.status() == FleetEnrolment.Status.ENROLLED && e.src().length() == 96 && e.name().length() == 32);
        // NAME_LEN 33 in a 332-byte body whose 33rd name byte is printable: only the bound refuses it.
        f = new Fx();
        f.bodyLen = 332;
        f.name = new byte[32];
        Arrays.fill(f.name, (byte) 'A');
        f.appended = new byte[] {'A', 'A', 'A', 'A'};
        f.nameLen = 33;
        er("E5 NAME_LEN 33", f, FleetEnrolment.Status.BAD_TEXT);
        nameByte("E5 0x7F in NAME", 0x7F, FleetEnrolment.Status.BAD_TEXT);
        nameByte("E5 0x1F in NAME", 0x1F, FleetEnrolment.Status.BAD_TEXT);
        nameByte("E5 0x80 in NAME", 0x80, FleetEnrolment.Status.BAD_TEXT);
        nameByte("E5 0x20 in NAME", 0x20, FleetEnrolment.Status.ENROLLED);
        nameByte("E5 0x7E in NAME", 0x7E, FleetEnrolment.Status.ENROLLED);
        f = new Fx();
        f.src = "https://fleet.example/u\u007F".getBytes(StandardCharsets.US_ASCII);
        er("E5 0x7F in SRC", f, FleetEnrolment.Status.BAD_TEXT);
        f = new Fx();
        f.src = "https://fleet.example/u\u0001".getBytes(StandardCharsets.US_ASCII);
        f.srcLen = 23;
        er("E5 a byte past SRC_LEN is not text", f, FleetEnrolment.Status.ENROLLED);
        f = new Fx();
        f.name = new byte[0];
        e = f.read();
        check("E5 NAME_LEN 0 -> ENROLLED, name() null",
                e.status() == FleetEnrolment.Status.ENROLLED && e.name() == null);
    }

    static void nameByte(String what, int b, FleetEnrolment.Status want) {
        Fx f = new Fx();
        f.name = "Unit 7".getBytes(StandardCharsets.US_ASCII);
        f.name[4] = (byte) b;
        er(what, f, want);
    }

    static void e6() {
        FleetEnrolment.Er e = FleetEnrolment.readSection(new byte[] {2, 0, 0, 0}, ROOTS);
        check("E6 02 00 00 00 -> RELEASED, exact", e.status() == FleetEnrolment.Status.RELEASED && e.releasedExact()
                && !e.isOpen() && e.toString().equals("Er(RELEASED)") && throwsIse(() -> e.unit()));
        FleetEnrolment.Er n = FleetEnrolment.readSection(new byte[] {2, 1, 0, 0}, ROOTS);
        check("E6 02 01 00 00 -> RELEASED, not exact", n.status() == FleetEnrolment.Status.RELEASED
                && !n.releasedExact() && !n.isOpen());
        FleetEnrolment.Er l = FleetEnrolment.readSection(new byte[] {2}, ROOTS);
        check("E6 02 alone -> RELEASED, not exact", l.status() == FleetEnrolment.Status.RELEASED && !l.releasedExact());
        check("E6 releasedPayload() is 02 00 00 00", Arrays.equals(FleetEnrolment.releasedPayload(),
                new byte[] {2, 0, 0, 0}));
        check("E6 an ENROLLED record is not releasedExact", !new Fx().read().releasedExact());
    }

    static void e7() {
        FleetEnrolment.Er e = FleetEnrolment.read(null, ROOTS);
        check("E7 read(null) -> NONE", e.status() == FleetEnrolment.Status.NONE && e.isOpen());
        e = FleetEnrolment.read(new byte[1024], ROOTS);
        check("E7 read(EMPTY) -> NONE", e.status() == FleetEnrolment.Status.NONE && e.containerStatus() == null);
        byte[] owner = new byte[82];
        owner[0] = 1;
        List<PdbContainer.Section> s = new ArrayList<PdbContainer.Section>();
        s.add(new PdbContainer.Section(PdbContainer.STYPE_OWNER_SLOT, owner));
        e = FleetEnrolment.read(PdbContainer.encode(s), ROOTS);
        check("E7 read(no 0x0001) -> NONE (got " + e.status() + ")", e.status() == FleetEnrolment.Status.NONE);
        s.add(new PdbContainer.Section(PdbContainer.STYPE_FLEET_ER, new Fx().build()));
        byte[] pdb = PdbContainer.encode(s);
        pdb[20] ^= 0x01;
        e = FleetEnrolment.read(pdb, ROOTS);
        check("E7 read(BAD_CHECKSUM) -> NOT_READABLE carrying BAD_CHECKSUM",
                e.status() == FleetEnrolment.Status.NOT_READABLE
                        && e.containerStatus() == PdbContainer.Status.BAD_CHECKSUM && e.isOpen()
                        && e.toString().equals("Er(NOT_READABLE)"));
        e = FleetEnrolment.read(new byte[] {1, 2, 3}, ROOTS);
        check("E7 read(3 bytes) -> NOT_READABLE carrying NOT_OURS",
                e.status() == FleetEnrolment.Status.NOT_READABLE && e.containerStatus() == PdbContainer.Status.NOT_OURS);
        s.clear();
        s.add(new PdbContainer.Section(PdbContainer.STYPE_FLEET_ER, FleetEnrolment.releasedPayload()));
        e = FleetEnrolment.read(PdbContainer.encode(s), ROOTS);
        check("E7 read(released) -> RELEASED, exact",
                e.status() == FleetEnrolment.Status.RELEASED && e.releasedExact());
    }

    static void e8() {
        byte[] p = new Fx().build();
        int t = 4 + 328 + 64;
        check("E8 the tail starts at 396 for BODYLEN 328", p[t] == 0x01 && p[t + 52] == 0x40);
        FleetEnrolment.Er e = FleetEnrolment.readSection(p, ROOTS);
        check("E8 every tail field at its offset", e.status() == FleetEnrolment.Status.ENROLLED && tailAsDefault(e));
        Fx f = new Fx();
        f.tail = defaultTail();
        f.tail[0] = 0x00;
        check("E8 FLAGS 0 -> not blocked", !f.read().blocked());
        f.tail[0] = (byte) 0xFE;
        check("E8 FLAGS 0xFE -> not blocked (bit 0 only)", !f.read().blocked());
        for (int v : new int[] {0x00, 0x7F, 0xFF}) {
            f = new Fx();
            f.tail = defaultTail();
            Arrays.fill(f.tail, 8, 12, (byte) v);
            e = f.read();
            check("E8 reserved bytes 8..11 = " + v + " change nothing",
                    e.status() == FleetEnrolment.Status.ENROLLED && tailAsDefault(e));
        }
        f = new Fx();
        f.tail = defaultTail();
        Arrays.fill(f.tail, 1, 4, (byte) 0x77);
        check("E8 reserved bytes 1..3 change nothing", tailAsDefault(f.read()));
    }

    static void d1() {
        Random r = new Random(7);
        int threw = 0;
        int enrolled = 0;
        for (int i = 0; i < 2000; i++) {
            byte[] p = new byte[r.nextInt(601)];
            r.nextBytes(p);
            if ((i & 1) == 0 && p.length > 0) {
                p[0] = 1;
                if (p.length >= 4) {
                    p[1] = 1;
                    p[2] = 0x01;
                    p[3] = 0x48;
                }
            }
            try {
                FleetEnrolment.Er e = FleetEnrolment.readSection(p, ROOTS);
                if (e.status() == FleetEnrolment.Status.ENROLLED) {
                    enrolled++;
                }
                if (!e.toString().equals("Er(" + e.status() + ")")) {
                    threw++;
                }
                FleetEnrolment.read(p, ROOTS);
                FleetEnrolment.verifyCert(Arrays.copyOf(p, 108), new byte[][] {Arrays.copyOf(p, 32)});
            } catch (Throwable x) {
                threw++;
            }
        }
        check("D1 2000 random payloads: never throws", threw == 0);
        check("D1 no random payload reads as ENROLLED", enrolled == 0);
        // Framed 512-byte payloads with a random body: they reach checks 3 to 7.
        threw = 0;
        byte[] good = new Fx().build();
        for (int i = 0; i < 500; i++) {
            byte[] p = good.clone();
            int n = 1 + r.nextInt(8);
            for (int j = 0; j < n; j++) {
                p[4 + r.nextInt(508)] = (byte) r.nextInt(256);
            }
            try {
                FleetEnrolment.readSection(p, ROOTS);
            } catch (Throwable x) {
                threw++;
            }
        }
        check("D1 500 framed payloads with random bytes changed: never throws", threw == 0);
    }

    // R1-R5 (NWP-20261229-15): FleetRoots, the baked root A, root B and transparency-log key slots.

    /** RFC 8032 TEST 1's public key with byte i flipped: a 32-byte key that is no test vector. */
    static byte[] flipped(int i) {
        byte[] k = RFC8032_TEST1_PUB.clone();
        k[i] ^= (byte) 0xFF;
        return k;
    }

    static void inv(String what, byte[] a, byte[] b, byte[] log, String want) {
        String got = FleetRoots.invariant(a, b, log);
        check(what + " -> " + want + " (got " + got + ")", want == null ? got == null : want.equals(got));
    }

    static void r1() {
        String got = FleetRoots.invariant();
        check("R1 the committed root A, root B and log key hold the invariant (got " + got + ")", got == null);
    }

    static void r2() {
        byte[] z = new byte[32];
        byte[] k1 = flipped(0);
        byte[] k2 = flipped(17);
        byte[] k3 = flipped(31);
        byte[][] bad = {null, new byte[31], new byte[33]};
        String[] badName = {"null", "31 bytes", "33 bytes"};
        for (int i = 0; i < bad.length; i++) {
            inv("R2 root A " + badName[i], bad[i], k2, k3, "BAD_LENGTH");
            inv("R2 root B " + badName[i], k1, bad[i], k3, "BAD_LENGTH");
            inv("R2 log key " + badName[i], k1, k2, bad[i], "BAD_LENGTH");
        }
        inv("R2 BAD_LENGTH before ONE_ROOT", k1, z, new byte[31], "BAD_LENGTH");
        inv("R2 root A alone", k1, z, k3, "ONE_ROOT");
        inv("R2 root B alone", z, k2, k3, "ONE_ROOT");
        inv("R2 root A alone, no log key", k1, z, z, "ONE_ROOT");
        inv("R2 one root, also a test key", RFC8032_TEST1_PUB, z, k3, "ONE_ROOT");
        inv("R2 the same root twice", k1, k1.clone(), k3, "SAME_ROOT");
        inv("R2 the same root twice, no log key", k1, k1.clone(), z, "SAME_ROOT");
        inv("R2 two roots, no log key", k1, k2, z, "NO_LOG");
        inv("R2 two test-key roots, no log key", RFC8032_TEST1_PUB, RFC8032_TEST2_PUB, z, "NO_LOG");
        inv("R2 the log key is root A", k1, k2, k1.clone(), "LOG_IS_ROOT");
        inv("R2 the log key is root B", k1, k2, k2.clone(), "LOG_IS_ROOT");
        byte[][] tests = {RFC8032_TEST1_PUB, RFC8032_TEST2_PUB, RFC8032_TEST3_PUB};
        for (int t = 0; t < tests.length; t++) {
            String n = "TEST " + (t + 1);
            inv("R2 root A is " + n, tests[t], k2, k3, "TEST_KEY");
            inv("R2 root B is " + n, k1, tests[t], k3, "TEST_KEY");
            inv("R2 the log key is " + n, k1, k2, tests[t], "TEST_KEY");
            inv("R2 a log key alone is " + n, z, z, tests[t], "TEST_KEY");
        }
        inv("R2 three empty slots", z, z.clone(), z.clone(), null);
        inv("R2 a log key alone, both roots empty", z, z.clone(), k3, null);
        inv("R2 two distinct roots and a third distinct log key", k1, k2, k3, null);
        inv("R2 the roots swapped", k2, k1, k3, null);
    }

    static void r3() {
        byte[][] roots = FleetRoots.roots();
        check("R3 roots() has two 32-byte slots",
                roots.length == 2 && roots[0].length == 32 && roots[1].length == 32);
        cert("R3 a ROOT_ID 0 FOC against the committed roots", goodFoc(), roots, FleetEnrolment.CertStatus.NO_ROOT);
        cert("R3 a ROOT_ID 1 FOC against the committed roots", foc(1, 83, RFC8032_TEST1_SEED, CERT_LABEL), roots,
                FleetEnrolment.CertStatus.NO_ROOT);
        check("R3 the committed roots are not baked", !FleetRoots.baked());
        check("R3 the committed log key is 32 zero bytes", Arrays.equals(FleetRoots.logKey(), new byte[32]));
    }

    static void r4() {
        byte[][] r = FleetRoots.roots();
        byte[] a0 = r[0].clone();
        byte[] b0 = r[1].clone();
        r[0][0] ^= 0x5A;
        r[1][31] ^= 0x5A;
        r[0] = RFC8032_TEST2_PUB.clone();
        byte[][] again = FleetRoots.roots();
        check("R4 writing into roots() does not change the next call",
                Arrays.equals(again[0], a0) && Arrays.equals(again[1], b0));
        check("R4 roots() returns fresh arrays", again != r && again[0] != r[0] && again[1] != r[1]);
        byte[] l = FleetRoots.logKey();
        byte[] l0 = l.clone();
        l[5] ^= 0x5A;
        byte[] lagain = FleetRoots.logKey();
        check("R4 writing into logKey() does not change the next call", Arrays.equals(lagain, l0) && lagain != l);
    }

    static void r5() {
        String x = toHex(flipped(0));
        String y = toHex(flipped(31));
        byte[][] p = FleetRoots.pair(x, y);
        check("R5 pair(x, y) is {x, y}", p.length == 2 && Arrays.equals(p[0], hex(x)) && Arrays.equals(p[1], hex(y)));
        byte[][] q = FleetRoots.pair(y, x);
        check("R5 pair(y, x) is {y, x}", Arrays.equals(q[0], hex(y)) && Arrays.equals(q[1], hex(x)));
        String nonHex = "g" + x.substring(1);
        String short63 = x.substring(1);
        String upper = x.toUpperCase();
        String[] bad = {null, nonHex, short63, x + "00", upper};
        String[] badName = {"null", "a non-hex character", "63 characters", "66 characters", "uppercase"};
        for (int i = 0; i < bad.length; i++) {
            byte[][] ba = FleetRoots.pair(bad[i], y);
            check("R5 " + badName[i] + " at [0] is a 32-byte zero slot, [1] unchanged",
                    Arrays.equals(ba[0], new byte[32]) && Arrays.equals(ba[1], hex(y)));
            byte[][] bb = FleetRoots.pair(x, bad[i]);
            check("R5 " + badName[i] + " at [1] is a 32-byte zero slot, [0] unchanged",
                    Arrays.equals(bb[0], hex(x)) && Arrays.equals(bb[1], new byte[32]));
        }
        byte[][] z1 = FleetRoots.pair(nonHex, nonHex);
        z1[0][0] = 1;
        byte[][] z2 = FleetRoots.pair(nonHex, nonHex);
        check("R5 a zero slot is fresh", z1[0] != z1[1] && Arrays.equals(z2[0], new byte[32])
                && Arrays.equals(z2[1], new byte[32]));
    }

    // L1-L7 (NWP-20261229-17): FleetTail, the tail writer and the blocked latch's rules. The offsets below are written
    // here from docs/fleet-signed-objects.md section 3.2, never read from FleetTail.
    static final int T396 = 4 + 328 + 64;

    /** A fixture whose tail carries FLAGS flags, SEQ_FLOOR floor and WRITES writes; the rest as defaultTail(). */
    static Fx tailFx(int flags, long floor, long writes) {
        Fx f = new Fx();
        f.tail = defaultTail();
        f.tail[0] = (byte) flags;
        putU32(f.tail, 4, floor);
        putU32(f.tail, 32, writes);
        return f;
    }

    /** True when a and b have one length and differ at no index outside the given [from, to) ranges. */
    static boolean sameExcept(byte[] a, byte[] b, int... ranges) {
        if (a == null || b == null || a.length != b.length) {
            return false;
        }
        for (int i = 0; i < a.length; i++) {
            boolean skip = false;
            for (int k = 0; k < ranges.length; k += 2) {
                if (i >= ranges[k] && i < ranges[k + 1]) {
                    skip = true;
                }
            }
            if (!skip && a[i] != b[i]) {
                return false;
            }
        }
        return true;
    }

    static boolean throwsIae(Runnable r) {
        try {
            r.run();
            return false;
        } catch (IllegalArgumentException e) {
            return true;
        }
    }

    static FleetEnrolment.Er readOrNull(byte[] p) {
        return p == null ? null : FleetEnrolment.readSection(p, ROOTS);
    }

    static boolean enrolled(FleetEnrolment.Er e) {
        return e != null && e.status() == FleetEnrolment.Status.ENROLLED;
    }

    static void l1() {
        byte[] p = tailFx(0x00, SEQ_FLOOR, WRITES).build();
        byte[] keep = p.clone();
        FleetEnrolment.Er e = FleetEnrolment.readSection(p, ROOTS);
        byte[] q = FleetTail.setLatch(p, e);
        FleetEnrolment.Er r = readOrNull(q);
        check("L1 setLatch -> ENROLLED, blocked, WRITES + 1",
                enrolled(r) && r.blocked() && r.writes() == WRITES + 1);
        check("L1 setLatch writes FLAGS 0x01 exactly", q != null && q[T396] == 0x01);
        check("L1 setLatch changes no byte but FLAGS and WRITES",
                sameExcept(p, q, T396, T396 + 1, T396 + 32, T396 + 36));
        check("L1 setLatch leaves its input as it was", Arrays.equals(p, keep));
        check("L1 setLatch on a set latch -> null (no write)", enrolled(r) && FleetTail.setLatch(q, r) == null);
        // The other FLAGS bits are kept as read.
        p = tailFx(0xFE, SEQ_FLOOR, WRITES).build();
        q = FleetTail.setLatch(p, FleetEnrolment.readSection(p, ROOTS));
        check("L1 setLatch over FLAGS 0xFE -> 0xFF", q != null && (q[T396] & 0xFF) == 0xFF);
        // A 332-byte body: the tail is at 400, and the appended signed bytes survive.
        Fx f = tailFx(0x00, SEQ_FLOOR, WRITES);
        f.bodyLen = 332;
        f.appended = new byte[] {0x01, 0x02, 0x03, 0x04};
        p = f.build();
        q = FleetTail.setLatch(p, FleetEnrolment.readSection(p, ROOTS));
        r = readOrNull(q);
        check("L1 setLatch on a 332-byte body -> ENROLLED, blocked, tail at 400",
                enrolled(r) && r.blocked() && r.writes() == WRITES + 1 && q[400] == 0x01
                        && sameExcept(p, q, 400, 401, 432, 436));
    }

    static void l2() {
        byte[] p = tailFx(0x00, SEQ_FLOOR, WRITES).build();
        byte[] q = FleetTail.setLatch(p, FleetEnrolment.readSection(p, ROOTS));
        FleetEnrolment.Er r = readOrNull(q);
        byte[] c = enrolled(r) ? FleetTail.clearLatch(q, r) : null;
        FleetEnrolment.Er s = readOrNull(c);
        check("L2 clearLatch -> ENROLLED, not blocked, WRITES + 1 again",
                enrolled(s) && !s.blocked() && s.writes() == WRITES + 2);
        check("L2 clearLatch reverses setLatch: only WRITES differs from the start",
                sameExcept(p, c, T396 + 32, T396 + 36) && c[T396] == 0x00);
        FleetEnrolment.Er e = FleetEnrolment.readSection(p, ROOTS);
        check("L2 clearLatch on a clear latch -> null (no write)", FleetTail.clearLatch(p, e) == null);
        p = tailFx(0xFF, SEQ_FLOOR, WRITES).build();
        c = FleetTail.clearLatch(p, FleetEnrolment.readSection(p, ROOTS));
        check("L2 clearLatch over FLAGS 0xFF -> 0xFE", c != null && (c[T396] & 0xFF) == 0xFE
                && sameExcept(p, c, T396, T396 + 1, T396 + 32, T396 + 36));
    }

    static void l3() {
        byte[] p = tailFx(0x00, 0, WRITES).build();
        FleetEnrolment.Er e = FleetEnrolment.readSection(p, ROOTS);
        byte[] q = FleetTail.advanceFloor(p, e, 7, 500);
        FleetEnrolment.Er r = readOrNull(q);
        check("L3 advanceFloor(7, 500) from 0 -> SEQ_FLOOR 7, TC_RUNTIME_BASE 500, WRITES + 1",
                enrolled(r) && r.seqFloor() == 7 && r.tcRuntimeBase() == 500 && r.writes() == WRITES + 1);
        check("L3 advanceFloor changes no byte but SEQ_FLOOR, WRITES and TC_RUNTIME_BASE",
                sameExcept(p, q, T396 + 4, T396 + 8, T396 + 32, T396 + 36, T396 + 48, T396 + 52));
        check("L3 advanceFloor(7) again -> null", enrolled(r) && FleetTail.advanceFloor(q, r, 7, 999) == null);
        check("L3 advanceFloor(6) -> null", enrolled(r) && FleetTail.advanceFloor(q, r, 6, 999) == null);
        final byte[] fq = q;
        final FleetEnrolment.Er fr = r;
        check("L3 advanceFloor refuses a seq of -1", throwsIae(() -> FleetTail.advanceFloor(fq, fr, -1, 0)));
        check("L3 advanceFloor refuses a seq above u32",
                throwsIae(() -> FleetTail.advanceFloor(fq, fr, 0x100000000L, 0)));
        check("L3 advanceFloor refuses a runtimeBase above u32",
                throwsIae(() -> FleetTail.advanceFloor(fq, fr, 8, 0x100000000L)));
        check("L3 advanceFloor refuses a runtimeBase of -1, even with a seq that writes nothing",
                throwsIae(() -> FleetTail.advanceFloor(fq, fr, 6, -1)));
        byte[] m = enrolled(r) ? FleetTail.advanceFloor(q, r, 0xFFFFFFFFL, 0xFFFFFFFFL) : null;
        FleetEnrolment.Er x = readOrNull(m);
        check("L3 advanceFloor(0xFFFFFFFF, 0xFFFFFFFF) is a u32 at both fields",
                enrolled(x) && x.seqFloor() == 0xFFFFFFFFL && x.tcRuntimeBase() == 0xFFFFFFFFL);
    }

    static void l4() {
        byte[] p = tailFx(0x00, SEQ_FLOOR, 0xFFFFFFFFL).build();
        FleetEnrolment.Er r = readOrNull(FleetTail.setLatch(p, FleetEnrolment.readSection(p, ROOTS)));
        check("L4 WRITES 0xFFFFFFFF stays 0xFFFFFFFF", enrolled(r) && r.blocked() && r.writes() == 0xFFFFFFFFL);
        p = tailFx(0x00, SEQ_FLOOR, 0xFFFFFFFEL).build();
        r = readOrNull(FleetTail.setLatch(p, FleetEnrolment.readSection(p, ROOTS)));
        check("L4 WRITES 0xFFFFFFFE -> 0xFFFFFFFF", enrolled(r) && r.writes() == 0xFFFFFFFFL);
    }

    static void l5() {
        byte[] p = tailFx(0x00, 0, WRITES).build();
        FleetEnrolment.Er e = FleetEnrolment.readSection(p, ROOTS);
        byte[] other = p.clone();
        other[4 + 300] ^= 0x01;                       // a NAME byte: the body differs from e.body()
        check("L5 setLatch refuses a payload whose body is not er.body()",
                throwsIae(() -> FleetTail.setLatch(other, e)));
        byte[] latched = tailFx(0x01, 0, WRITES).build();
        latched[4 + 300] ^= 0x01;
        check("L5 clearLatch refuses a payload whose body is not er.body()",
                throwsIae(() -> FleetTail.clearLatch(latched, e)));
        check("L5 advanceFloor refuses a payload whose body is not er.body()",
                throwsIae(() -> FleetTail.advanceFloor(other, e, 7, 500)));
        Fx f = tailFx(0x00, 0, WRITES);
        f.name = "Unit 8".getBytes(StandardCharsets.US_ASCII);
        FleetEnrolment.Er unit8 = f.read();
        check("L5 setLatch refuses the Er of another ER", throwsIae(() -> FleetTail.setLatch(p, unit8)));
        FleetEnrolment.Er rel = FleetEnrolment.readSection(FleetEnrolment.releasedPayload(), ROOTS);
        check("L5 setLatch refuses a RELEASED Er", throwsIae(() -> FleetTail.setLatch(p, rel)));
        FleetEnrolment.Er bad = FleetEnrolment.readSection(new byte[] {9}, ROOTS);
        check("L5 clearLatch refuses a BAD_STATE Er", throwsIae(() -> FleetTail.clearLatch(p, bad)));
        check("L5 advanceFloor refuses a null Er", throwsIae(() -> FleetTail.advanceFloor(p, null, 7, 500)));
        byte[] cut = Arrays.copyOf(p, p.length - 1);
        check("L5 setLatch refuses a payload one byte short", throwsIae(() -> FleetTail.setLatch(cut, e)));
        check("L5 setLatch refuses the released form", throwsIae(() -> FleetTail.setLatch(
                FleetEnrolment.releasedPayload(), e)));
    }

    static void l6() {
        byte[] owner = new byte[82];
        owner[0] = 1;
        owner[81] = 0x33;
        byte[] unknown = {0x07, 0x08, 0x09};
        byte[] p = tailFx(0x00, SEQ_FLOOR, WRITES).build();
        List<PdbContainer.Section> s = new ArrayList<PdbContainer.Section>();
        s.add(new PdbContainer.Section(PdbContainer.STYPE_FLEET_ER, p));
        s.add(new PdbContainer.Section(PdbContainer.STYPE_OWNER_SLOT, owner));
        s.add(new PdbContainer.Section(0x0009, unknown));
        byte[] pdb = PdbContainer.encode(s);
        FleetEnrolment.Er e = FleetEnrolment.read(pdb, ROOTS);
        check("L6 the container's ER is ENROLLED, not blocked", enrolled(e) && !e.blocked());
        byte[] q = enrolled(e) ? FleetTail.setLatch(p, e) : null;
        byte[] pdb2 = q == null ? null : FleetTail.pdbWith(pdb, q);
        // A factory reset wipes /data, so the TC is gone; the persistent data block is read as it was written.
        PdbContainer.Result d = PdbContainer.decode(pdb2);
        check("L6 pdbWith -> an OK container", d.ok());
        PdbContainer.Section o = d.section(PdbContainer.STYPE_OWNER_SLOT);
        check("L6 the 0x0004 section is byte-identical", o != null && Arrays.equals(o.payload(), owner));
        PdbContainer.Section u = d.section(0x0009);
        check("L6 an unknown section is byte-identical", u != null && Arrays.equals(u.payload(), unknown));
        PdbContainer.Section er = d.section(PdbContainer.STYPE_FLEET_ER);
        check("L6 the 0x0001 section is the written payload", er != null && Arrays.equals(er.payload(), q));
        FleetEnrolment.Er after = FleetEnrolment.read(pdb2, ROOTS);
        check("L6 after the reset the ER is ENROLLED and the latch survives", enrolled(after) && after.blocked());
        boolean latched = enrolled(after) && after.blocked();
        check("L6 latchedVerdict(latched, ABSENT) -> BLOCKED: the reset does not launder BLOCKED into LAPSED",
                FleetTail.latchedVerdict(latched, FleetTail.TcOutcome.ABSENT) == FleetTail.Verdict.BLOCKED);
        check("L6 latchedVerdict(false, ABSENT) -> NOT_BY_LATCH",
                FleetTail.latchedVerdict(false, FleetTail.TcOutcome.ABSENT) == FleetTail.Verdict.NOT_BY_LATCH);
        check("L6 latchedVerdict(true, UNREADABLE) -> NOT_BY_LATCH (a read error never locks)",
                FleetTail.latchedVerdict(true, FleetTail.TcOutcome.UNREADABLE) == FleetTail.Verdict.NOT_BY_LATCH);
        check("L6 latchedVerdict(true, IGNORED) -> BLOCKED",
                FleetTail.latchedVerdict(true, FleetTail.TcOutcome.IGNORED) == FleetTail.Verdict.BLOCKED);
        check("L6 latchedVerdict(true, ROLLBACK) -> BLOCKED",
                FleetTail.latchedVerdict(true, FleetTail.TcOutcome.ROLLBACK) == FleetTail.Verdict.BLOCKED);
        for (FleetTail.TcOutcome t : FleetTail.TcOutcome.values()) {
            check("L6 latchedVerdict(false, " + t + ") -> NOT_BY_LATCH",
                    FleetTail.latchedVerdict(false, t) == FleetTail.Verdict.NOT_BY_LATCH);
        }
        for (FleetTail.TcOutcome t : new FleetTail.TcOutcome[] {FleetTail.TcOutcome.VERIFIED_OPEN,
                FleetTail.TcOutcome.VERIFIED_BLOCKED, FleetTail.TcOutcome.VERIFIED_RELEASED}) {
            check("L6 latchedVerdict(true, " + t + ") -> NOT_BY_LATCH (step 10 decides)",
                    FleetTail.latchedVerdict(true, t) == FleetTail.Verdict.NOT_BY_LATCH);
        }
        check("L6 latchedVerdict(true, null) is refused", throwsIae(() -> FleetTail.latchedVerdict(true, null)));
    }

    static void l7() {
        FleetTail.TcOutcome[] all = FleetTail.TcOutcome.values();
        check("L7 TcOutcome has 7 values", all.length == 7);
        for (boolean latched : new boolean[] {false, true}) {
            for (FleetTail.TcOutcome o : all) {
                FleetTail.Action want = FleetTail.Action.NONE;
                if (o == FleetTail.TcOutcome.VERIFIED_BLOCKED && !latched) {
                    want = FleetTail.Action.SET;
                } else if (o == FleetTail.TcOutcome.VERIFIED_OPEN && latched) {
                    want = FleetTail.Action.CLEAR;
                }
                FleetTail.Action have = FleetTail.step10(latched, o);
                check("L7 step10(" + latched + ", " + o + ") -> " + want + " (got " + have + ")", have == want);
            }
        }
        check("L7 unblockClears(true, true) -> true", FleetTail.unblockClears(true, true));
        check("L7 unblockClears(true, false) -> false (no recoverable TC, as after a reset)",
                !FleetTail.unblockClears(true, false));
        check("L7 unblockClears(false, true) -> false", !FleetTail.unblockClears(false, true));
        check("L7 unblockClears(false, false) -> false", !FleetTail.unblockClears(false, false));
        // A release (T9 (2)) and a re-enrolment (T13) need no rule: neither carries a set latch.
        FleetEnrolment.Er rel = FleetEnrolment.readSection(FleetEnrolment.releasedPayload(), ROOTS);
        check("L7 the released form reads RELEASED, with no tail and so no latch",
                rel.status() == FleetEnrolment.Status.RELEASED && FleetEnrolment.releasedPayload().length == 4
                        && throwsIse(() -> rel.blocked()));
        Fx f = new Fx();
        f.tail = new byte[116];
        FleetEnrolment.Er fresh = f.read();
        check("L7 a fresh ER reads ENROLLED, blocked() false", enrolled(fresh) && !fresh.blocked());
    }

    // L8-L10 (NWP-20261230-15): FleetTail.extend, lowestTrueTime, termEnd and the budget arithmetic of
    // docs/fleet-signed-objects.md section 3.5 (answer 12). Offsets and expected values are written here from the
    // spec, never read from FleetTail. The tail ranges an extend may change: RUNTIME_SECS 12..16, UNLOCK_COUNTER
    // 28..32, WRITES 32..36, EXT_UNTIL 36..44, EXT_RUNTIME_UNTIL 44..48.
    static final long A72 = 72 * 3600L;                // 259 200, the table's A x 3600

    /** A fixture whose tail carries the given extend inputs; the rest as defaultTail(). */
    static Fx extFx(long runtime, long counter, long extUntil, long extRt, long tcBase) {
        Fx f = new Fx();
        f.tail = defaultTail();
        putU32(f.tail, 12, runtime);
        putU32(f.tail, 28, counter);
        putU64(f.tail, 36, extUntil);
        putU32(f.tail, 44, extRt);
        putU32(f.tail, 48, tcBase);
        return f;
    }

    static boolean onlyExtendFields(byte[] p, byte[] q) {
        return sameExcept(p, q, T396 + 12, T396 + 16, T396 + 28, T396 + 48);
    }

    /** One row of section 3.5's example table: a 72-hour extend at runtime r, counter 6 over a stored 5. */
    static void l8Row(String row, long r, long tcBase, long budget, long oldExtRt, long wantExtRt, long wantBefore,
            long wantAfter) {
        long t = 1_800_000_000L;
        byte[] p = extFx(r - 1000, 5, 0, oldExtRt, tcBase).build();
        byte[] keep = p.clone();
        FleetEnrolment.Er e = FleetEnrolment.readSection(p, ROOTS);
        check("L8 " + row + ": before the code, remaining budget " + wantBefore,
                FleetTail.remainingBudget(budget, tcBase, oldExtRt, r) == wantBefore);
        byte[] q = enrolled(e) ? FleetTail.extend(p, e, 72, r, t, 6) : null;
        FleetEnrolment.Er x = readOrNull(q);
        check("L8 " + row + ": EXT_RUNTIME_UNTIL " + wantExtRt + " (got " + (enrolled(x) ? x.extRuntimeUntil() : -2)
                + ")", enrolled(x) && x.extRuntimeUntil() == wantExtRt);
        check("L8 " + row + ": EXT_UNTIL t + 259 200, UNLOCK_COUNTER 6, RUNTIME_SECS r, WRITES + 1",
                enrolled(x) && x.extUntil() == t + 259_200L && x.unlockCounter() == 6 && x.runtimeSecs() == r
                        && x.writes() == WRITES + 1);
        check("L8 " + row + ": every other tail field as read", enrolled(x) && x.blocked()
                && x.seqFloor() == SEQ_FLOOR && x.wallHwm() == WALL_HWM && x.hwmRuntime() == HWM_RUNTIME
                && x.tcRuntimeBase() == tcBase);
        check("L8 " + row + ": no byte changes but the five extend fields", onlyExtendFields(p, q));
        check("L8 " + row + ": the input is unchanged", Arrays.equals(p, keep));
        long have = enrolled(x) ? FleetTail.remainingBudget(budget, tcBase, x.extRuntimeUntil(), r) : -2;
        check("L8 " + row + ": after the code, remaining budget " + wantAfter + " (got " + have + ")",
                have == wantAfter);
    }

    static void l8() {
        check("L8 A x 3600 is 259 200", A72 == 259_200L);
        // Row one, the table's numbers exactly: tc_left 0 (LAPSED) -> open for 72 hours of runtime.
        l8Row("finite, exhausted", 2_700_000L, 100_000L, 2_592_000L, 0, 2_959_200L, 0, 259_200L);
        // Row two: tc_left = 500 000 + 1 000 000 - 1 000 000 = 500 000; no change, the TC's own budget is larger.
        l8Row("finite, budget left", 1_000_000L, 500_000L, 1_000_000L, 0, 1_259_200L, 500_000L, 500_000L);
        // Row three: BUDGET_SECS 0; EXT_RUNTIME_UNTIL = R + 259 200, and the budget stays unlimited (-1).
        l8Row("unlimited", 1_000_000L, 0, 0, 0, 1_259_200L, -1, -1);
        // Row four: an earlier 168-hour code left EXT_RUNTIME_UNTIL = R + 600 000; R + 259 200 is smaller.
        l8Row("two extends", 1_000_000L, 0, 1, 1_600_000L, 1_600_000L, 600_000L, 600_000L);
    }

    static void l9() {
        long t = 1_800_000_000L;
        long r = 1_000_000L;
        // EXT_UNTIL: an older larger value is kept; an older smaller one moves to t + A x 3600.
        byte[] p = extFx(r, 5, t + 10_000_000L, 0, 0).build();
        FleetEnrolment.Er x = readOrNull(FleetTail.extend(p, FleetEnrolment.readSection(p, ROOTS), 72, r, t, 6));
        check("L9 an older, larger EXT_UNTIL is kept", enrolled(x) && x.extUntil() == t + 10_000_000L);
        p = extFx(r, 5, t, 0, 0).build();
        x = readOrNull(FleetTail.extend(p, FleetEnrolment.readSection(p, ROOTS), 72, r, t + 100, 6));
        check("L9 an older, smaller EXT_UNTIL -> t + 259 200", enrolled(x) && x.extUntil() == t + 100 + 259_200L);
        // Each accepted duration.
        long[][] hs = {{24, 86_400L}, {72, 259_200L}, {168, 604_800L}, {720, 2_592_000L}};
        for (long[] h : hs) {
            p = extFx(r, 5, 0, 0, 0).build();
            x = readOrNull(FleetTail.extend(p, FleetEnrolment.readSection(p, ROOTS), (int) h[0], r, t, 6));
            check("L9 a " + h[0] + "-hour extend -> EXT_RUNTIME_UNTIL r + " + h[1] + ", EXT_UNTIL t + " + h[1],
                    enrolled(x) && x.extRuntimeUntil() == r + h[1] && x.extUntil() == t + h[1]);
        }
        // The u32 cap: r + 259 200 above 0xFFFFFFFF is stored as 0xFFFFFFFF, never wrapped.
        long rHigh = 0xFFFFFFFFL - 1000;
        p = extFx(rHigh, 5, 0, 0x10L, 0).build();
        byte[] q = FleetTail.extend(p, FleetEnrolment.readSection(p, ROOTS), 72, rHigh, t, 6);
        x = readOrNull(q);
        check("L9 EXT_RUNTIME_UNTIL above u32 is stored as 0xFFFFFFFF",
                enrolled(x) && x.extRuntimeUntil() == 0xFFFFFFFFL && x.runtimeSecs() == rHigh);
        // UNLOCK_COUNTER and WRITES move in the same payload.
        p = extFx(r, 5, 0, 0, 0).build();
        q = FleetTail.extend(p, FleetEnrolment.readSection(p, ROOTS), 72, r, t, 0xFFFFFFFFL);
        x = readOrNull(q);
        check("L9 UNLOCK_COUNTER = counter and WRITES + 1 in the same payload",
                enrolled(x) && x.unlockCounter() == 0xFFFFFFFFL && x.writes() == WRITES + 1 && x.runtimeSecs() == r);
        check("L9 extend changes no byte but the five extend fields", onlyExtendFields(p, q));
        // Refusals: each leaves the input as it was.
        final byte[] fp = extFx(r, 5, 0, 0, 0).build();
        final byte[] keep = fp.clone();
        final FleetEnrolment.Er fe = FleetEnrolment.readSection(fp, ROOTS);
        check("L9 a counter equal to UNLOCK_COUNTER is refused",
                throwsIae(() -> FleetTail.extend(fp, fe, 72, r, t, 5)));
        check("L9 a counter below UNLOCK_COUNTER is refused",
                throwsIae(() -> FleetTail.extend(fp, fe, 72, r, t, 4)));
        check("L9 a counter above u32 is refused",
                throwsIae(() -> FleetTail.extend(fp, fe, 72, r, t, 0x100000000L)));
        check("L9 a counter of -1 is refused", throwsIae(() -> FleetTail.extend(fp, fe, 72, r, t, -1)));
        for (int h : new int[] {0, 23, 48, 25, 721, -72}) {
            check("L9 hours " + h + " is refused", throwsIae(() -> FleetTail.extend(fp, fe, h, r, t, 6)));
        }
        check("L9 t of -1 is refused", throwsIae(() -> FleetTail.extend(fp, fe, 72, r, -1, 6)));
        check("L9 r below RUNTIME_SECS is refused", throwsIae(() -> FleetTail.extend(fp, fe, 72, r - 1, t, 6)));
        check("L9 r above u32 is refused", throwsIae(() -> FleetTail.extend(fp, fe, 72, 0x100000000L, t, 6)));
        byte[] other = fp.clone();
        other[4 + 300] ^= 0x01;                       // a NAME byte: the body differs from er.body()
        check("L9 a payload whose body is not er.body() is refused",
                throwsIae(() -> FleetTail.extend(other, fe, 72, r, t, 6)));
        FleetEnrolment.Er rel = FleetEnrolment.readSection(FleetEnrolment.releasedPayload(), ROOTS);
        check("L9 a RELEASED Er is refused", throwsIae(() -> FleetTail.extend(fp, rel, 72, r, t, 6)));
        check("L9 a null Er is refused", throwsIae(() -> FleetTail.extend(fp, null, 72, r, t, 6)));
        check("L9 a refusal leaves the input as it was", Arrays.equals(fp, keep));
        // r equal to RUNTIME_SECS is accepted (witness B only accrues; it may not have moved).
        x = readOrNull(FleetTail.extend(fp, fe, 72, r, t, 6));
        check("L9 r equal to RUNTIME_SECS is accepted", enrolled(x) && x.runtimeSecs() == r);
    }

    static void l10() {
        check("L10 termEnd(5, 9) -> 9", FleetTail.termEnd(5, 9) == 9);
        check("L10 termEnd(9, 5) -> 9", FleetTail.termEnd(9, 5) == 9);
        check("L10 termEnd(7, 7) -> 7", FleetTail.termEnd(7, 7) == 7);
        check("L10 termEnd(1 800 000 000, 0) -> 1 800 000 000 (no extend)",
                FleetTail.termEnd(1_800_000_000L, 0) == 1_800_000_000L);
        Fx f = new Fx();
        f.tail = defaultTail();
        putU64(f.tail, 16, 10_000L);
        putU32(f.tail, 24, 300L);
        FleetEnrolment.Er e = f.read();
        check("L10 lowestTrueTime(WALL_HWM 10000, HWM_RUNTIME 300, r 500) -> 10200",
                enrolled(e) && FleetTail.lowestTrueTime(e, 500) == 10_200L);
        check("L10 lowestTrueTime at r = HWM_RUNTIME -> WALL_HWM",
                enrolled(e) && FleetTail.lowestTrueTime(e, 300) == 10_000L);
        check("L10 lowestTrueTime refuses r below HWM_RUNTIME", throwsIae(() -> FleetTail.lowestTrueTime(e, 299)));
        check("L10 lowestTrueTime refuses a null Er", throwsIae(() -> FleetTail.lowestTrueTime(null, 500)));
        // The budget: tc_left = max(0, base + budget - r), ext_left = max(0, extRt - r), unlimited -> -1.
        check("L10 remainingBudget(100, 0, 0, 1000) -> 0", FleetTail.remainingBudget(100, 0, 0, 1000) == 0);
        check("L10 remainingBudget(100, 950, 0, 1000) -> 50", FleetTail.remainingBudget(100, 950, 0, 1000) == 50);
        check("L10 remainingBudget(100, 0, 1300, 1000) -> 300", FleetTail.remainingBudget(100, 0, 1300, 1000) == 300);
        check("L10 remainingBudget(100, 0, 900, 1000) -> 0 (a consumed extend)",
                FleetTail.remainingBudget(100, 0, 900, 1000) == 0);
        check("L10 remainingBudget(0, 0, 0, 1000) -> -1 (unlimited)", FleetTail.remainingBudget(0, 0, 0, 1000) == -1);
        check("L10 remainingBudget in 64 bits: base and budget 0xFFFFFFFF, r 1 -> 0x1FFFFFFFD",
                FleetTail.remainingBudget(0xFFFFFFFFL, 0xFFFFFFFFL, 0, 1) == 0x1FFFFFFFDL);
        check("L10 budgetExhausted: finite, tc_left 0, no extend -> true", FleetTail.budgetExhausted(100, 0, 0, 1000));
        check("L10 budgetExhausted: exactly at base + budget -> true", FleetTail.budgetExhausted(100, 900, 0, 1000));
        check("L10 budgetExhausted: tc_left 50 -> false", !FleetTail.budgetExhausted(100, 950, 0, 1000));
        check("L10 budgetExhausted: ext_left 300 -> false", !FleetTail.budgetExhausted(100, 0, 1300, 1000));
        check("L10 budgetExhausted: unlimited -> false", !FleetTail.budgetExhausted(0, 0, 0, 1000));
    }

    // U1-U6 (NWP-20261230-18): FleetRuntime, witness B's accrual rules (docs/fleet-lock-design.md section 5.3), and
    // FleetTail.checkpoint, the RUNTIME_SECS write. The tick is 120 s, the daemon's syncLoop period that section names.
    static final long TICK_MS = 120_000L;
    static final int T_RUNTIME = T396 + 12;     // RUNTIME_SECS, from docs/fleet-signed-objects.md section 3.2
    static final int T_WRITES = T396 + 32;

    static boolean refusesIae(java.util.function.LongSupplier r) {
        try {
            r.getAsLong();
            return false;
        } catch (IllegalArgumentException e) {
            return true;
        }
    }

    /** A FleetRuntime from base at reading 0, ticked at most one tick apart until it has accrued secs seconds. */
    static FleetRuntime accrued(long base, long secs) {
        FleetRuntime rt = new FleetRuntime(base, 0, TICK_MS);
        long now = 0;
        long left = secs * 1000;
        while (left > 0) {
            long step = Math.min(left, TICK_MS);
            now += step;
            left -= step;
            rt.tick(now);
        }
        return rt;
    }

    static void u1() {
        check("U1 deltaMs 60 s -> 60000", FleetRuntime.deltaMs(1_000_000, 1_060_000, TICK_MS) == 60_000);
        check("U1 deltaMs 240 s (2 x tick) -> 240000", FleetRuntime.deltaMs(0, 240_000, TICK_MS) == 240_000);
        check("U1 deltaMs 600 s with a 120 s tick -> 240000 (min(delta, 2 x tick))",
                FleetRuntime.deltaMs(1_000_000, 1_600_000, TICK_MS) == 240_000);
        check("U1 deltaMs 121 s -> 121000 (above one tick, under two)",
                FleetRuntime.deltaMs(0, 121_000, TICK_MS) == 121_000);
        check("U1 deltaMs of a backwards reading -> 0", FleetRuntime.deltaMs(10_000, 5_000, TICK_MS) == 0);
        check("U1 deltaMs of an equal reading -> 0", FleetRuntime.deltaMs(10_000, 10_000, TICK_MS) == 0);
        check("U1 deltaMs across the whole long range -> 2 x tick",
                FleetRuntime.deltaMs(Long.MIN_VALUE, Long.MAX_VALUE, TICK_MS) == 240_000);
        check("U1 deltaMs from Long.MAX_VALUE back to Long.MIN_VALUE -> 0",
                FleetRuntime.deltaMs(Long.MAX_VALUE, Long.MIN_VALUE, TICK_MS) == 0);
        check("U1 deltaMs with a tick of Long.MAX_VALUE does not overflow the cap",
                FleetRuntime.deltaMs(0, 1_000, Long.MAX_VALUE) == 1_000);
        check("U1 deltaMs refuses a tickMs of 0", refusesIae(() -> FleetRuntime.deltaMs(0, 60_000, 0)));
        check("U1 deltaMs refuses a tickMs of -1", refusesIae(() -> FleetRuntime.deltaMs(0, 60_000, -1)));
        check("U1 deltaMs refuses a tickMs of 0 on a backwards reading",
                refusesIae(() -> FleetRuntime.deltaMs(60_000, 0, 0)));
        check("U1 the constructor refuses a tickMs of 0", refusesIae(() -> {
            new FleetRuntime(0, 0, 0);
            return 0;
        }));
        check("U1 the constructor refuses a base above u32", refusesIae(() -> {
            new FleetRuntime(0x100000000L, 0, TICK_MS);
            return 0;
        }));
        check("U1 the constructor refuses a base of -1", refusesIae(() -> {
            new FleetRuntime(-1, 0, TICK_MS);
            return 0;
        }));
        check("U1 toString prints the class name only",
                "FleetRuntime".equals(new FleetRuntime(1234, 5678, TICK_MS).toString()));
    }

    static void u2() {
        FleetRuntime rt = new FleetRuntime(1000, 50_000, TICK_MS);
        check("U2 r() before a tick is the base", rt.r() == 1000);
        for (int i = 1; i <= 10; i++) {
            rt.tick(50_000 + i * TICK_MS);
        }
        check("U2 base 1000 s, ten ticks 120 s apart -> r() 2200", rt.r() == 2200);
        long last = 50_000 + 10 * TICK_MS;
        rt.tick(last + 600_000);
        check("U2 a 10-minute gap between two ticks adds 240 s, not 600", rt.r() == 2440);
        rt.tick(last + 600_000 + 60_000);
        check("U2 the next tick runs from the gap's reading, not the one before it", rt.r() == 2500);
        rt.tick(last + 300_000);
        check("U2 a backwards reading adds nothing", rt.r() == 2500);
        rt.tick(last + 300_000 + 30_000);
        check("U2 the tick after a backwards reading runs from that reading", rt.r() == 2530);
        FleetRuntime half = new FleetRuntime(0, 0, TICK_MS);
        half.tick(500);
        check("U2 500 ms accrued -> r() 0", half.r() == 0);
        half.tick(1000);
        check("U2 two 500 ms ticks -> r() 1 (milliseconds carry)", half.r() == 1);
    }

    static void u3() {
        FleetRuntime rt = new FleetRuntime(0xFFFFFF00L, 0, TICK_MS);
        rt.tick(200_000);
        check("U3 0xFFFFFF00 + 200 s -> 0xFFFFFFC8", rt.r() == 0xFFFFFFC8L);
        rt.tick(400_000);
        check("U3 r() saturates at 0xFFFFFFFF from a base of 0xFFFFFF00", rt.r() == 0xFFFFFFFFL);
        rt.tick(600_000);
        check("U3 r() stays at 0xFFFFFFFF", rt.r() == 0xFFFFFFFFL);
        check("U3 a saturated R is still a u32", rt.r() >= 0 && rt.r() <= 0xFFFFFFFFL);
    }

    static void u4() {
        check("U4 CHECKPOINT_SECS is 6 h", FleetRuntime.CHECKPOINT_SECS == 6 * 3600);
        FleetRuntime rt = accrued(1000, 21599);
        check("U4 21599 s accrued since the base -> r() 22599", rt.r() == 22599);
        check("U4 checkpointDue false at 21599 s accrued", !rt.checkpointDue());
        rt = accrued(1000, 21600);
        check("U4 checkpointDue true at 21600 s accrued", rt.r() == 22600 && rt.checkpointDue());
        rt.checkpointed(rt.r());
        check("U4 checkpointDue false again after checkpointed(r())", !rt.checkpointDue());
        FleetRuntime fresh = new FleetRuntime(1000, 0, TICK_MS);
        check("U4 checkpointDue false at the base", !fresh.checkpointDue());
        final FleetRuntime f = fresh;
        check("U4 checkpointed refuses an r above u32", refusesIae(() -> {
            f.checkpointed(0x100000000L);
            return 0;
        }));
    }

    /** A fixture whose tail carries RUNTIME_SECS runtime; the rest as defaultTail(). */
    static Fx runtimeFx(long runtime) {
        Fx f = new Fx();
        f.tail = defaultTail();
        putU32(f.tail, 12, runtime);
        return f;
    }

    static void u5() {
        byte[] p = runtimeFx(1000).build();
        byte[] keep = p.clone();
        FleetEnrolment.Er e = FleetEnrolment.readSection(p, ROOTS);
        check("U5 the fixture reads ENROLLED with runtimeSecs 1000", enrolled(e) && e.runtimeSecs() == 1000);
        byte[] q = enrolled(e) ? FleetTail.checkpoint(p, e, 22600) : null;
        FleetEnrolment.Er r = readOrNull(q);
        check("U5 checkpoint(22600) -> ENROLLED, runtimeSecs 22600, WRITES + 1",
                enrolled(r) && r.runtimeSecs() == 22600 && r.writes() == WRITES + 1);
        check("U5 checkpoint changes no byte but RUNTIME_SECS and WRITES",
                sameExcept(p, q, T_RUNTIME, T_RUNTIME + 4, T_WRITES, T_WRITES + 4));
        check("U5 checkpoint leaves its input as it was", Arrays.equals(p, keep));
        check("U5 checkpoint keeps the latch, SEQ_FLOOR and TC_RUNTIME_BASE",
                enrolled(r) && r.blocked() && r.seqFloor() == SEQ_FLOOR && r.tcRuntimeBase() == TC_RUNTIME_BASE);
        check("U5 checkpoint at an equal r -> null (no write)",
                enrolled(r) && FleetTail.checkpoint(q, r, 22600) == null);
        check("U5 checkpoint at a lower r -> null (R is never lowered)",
                enrolled(r) && FleetTail.checkpoint(q, r, 22599) == null);
        check("U5 checkpoint at r 0 -> null", enrolled(r) && FleetTail.checkpoint(q, r, 0) == null);
        byte[] m = enrolled(r) ? FleetTail.checkpoint(q, r, 0xFFFFFFFFL) : null;
        FleetEnrolment.Er x = readOrNull(m);
        check("U5 checkpoint(0xFFFFFFFF) is a u32", enrolled(x) && x.runtimeSecs() == 0xFFFFFFFFL
                && x.writes() == WRITES + 2);
        final byte[] fq = q;
        final FleetEnrolment.Er fr = r;
        check("U5 checkpoint refuses an r above u32",
                throwsIae(() -> FleetTail.checkpoint(fq, fr, 0x100000000L)));
        check("U5 checkpoint refuses an r of -1", throwsIae(() -> FleetTail.checkpoint(fq, fr, -1)));
        byte[] other = p.clone();
        other[4 + 300] ^= 0x01;                       // a NAME byte: the body differs from e.body()
        check("U5 checkpoint refuses a body that is not er.body()",
                throwsIae(() -> FleetTail.checkpoint(other, e, 22600)));
        FleetEnrolment.Er rel = FleetEnrolment.readSection(FleetEnrolment.releasedPayload(), ROOTS);
        check("U5 checkpoint refuses a RELEASED Er", throwsIae(() -> FleetTail.checkpoint(p, rel, 22600)));
        Fx sat = runtimeFx(1000);
        putU32(sat.tail, 32, 0xFFFFFFFFL);
        byte[] ps = sat.build();
        FleetEnrolment.Er s = readOrNull(FleetTail.checkpoint(ps, FleetEnrolment.readSection(ps, ROOTS), 2000));
        check("U5 checkpoint keeps WRITES 0xFFFFFFFF saturated",
                enrolled(s) && s.runtimeSecs() == 2000 && s.writes() == 0xFFFFFFFFL);
    }

    static void u6() {
        byte[] owner = new byte[82];
        owner[0] = 1;
        byte[] p = runtimeFx(1000).build();
        List<PdbContainer.Section> s = new ArrayList<PdbContainer.Section>();
        s.add(new PdbContainer.Section(PdbContainer.STYPE_FLEET_ER, p));
        s.add(new PdbContainer.Section(PdbContainer.STYPE_OWNER_SLOT, owner));
        byte[] pdb = PdbContainer.encode(s);
        FleetEnrolment.Er e = FleetEnrolment.read(pdb, ROOTS);
        byte[] q = enrolled(e) ? FleetTail.checkpoint(p, e, 50000) : null;
        byte[] pdb2 = q == null ? null : FleetTail.pdbWith(pdb, q);
        // A factory reset wipes /data; the persistent data block is read as it was written.
        FleetEnrolment.Er after = pdb2 == null ? null : FleetEnrolment.read(pdb2, ROOTS);
        check("U6 a payload checkpointed at 50000 reads runtimeSecs 50000 after the reset",
                enrolled(after) && after.runtimeSecs() == 50000);
        FleetRuntime rt = new FleetRuntime(enrolled(after) ? after.runtimeSecs() : 0, 7_000, TICK_MS);
        check("U6 a FleetRuntime built from it starts r() at 50000", rt.r() == 50000);
        check("U6 and no checkpoint is due at its start", !rt.checkpointDue());
        rt.tick(7_000 + TICK_MS);
        check("U6 its first tick accrues from 50000", rt.r() == 50120);
    }
}
