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
}
