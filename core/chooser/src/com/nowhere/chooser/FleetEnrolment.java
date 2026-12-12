package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.KeyFactory;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.security.PublicKey;
import java.security.Signature;
import java.security.spec.X509EncodedKeySpec;
import java.util.Arrays;

/**
 * The fleet-owner certificate (FOC) and the enrolment record (ER, section 0x0001 of the NWPB persistent-data-block
 * container): a pure codec and verifier (NWP-20261228-15).
 *
 * <p>Decisions: docs/product-decisions.md 2026-12-07 ("fleet work starts in full; ... a fleet device is named in its
 * enrolment record ...") and 2026-12-10 ("the fleet's signed objects take the byte formats
 * docs/fleet-signed-objects.md proposes, with its nineteen recommendations"). Formats: docs/fleet-signed-objects.md
 * section 2 (big-endian integers; Ed25519 over "nowhere-fleet-&lt;object&gt;-v1|" || body; printable ASCII 0x20..0x7E;
 * CFLAGS critical; the key id), 3.1 (the FOC, 108 bytes), 3.2 (the 0x0001 payload, its released form and its seven
 * checks at read, in order) and 5 (the size budget). docs/fleet-lock-design.md section 2.4: a signed body is never
 * re-serialised, so {@link Er#body()} hands back the bytes as read.
 *
 * <p>Nothing calls this yet; FleetStore (docs/fleet-lock-design.md section 8 stage 3) will. This is FleetStore's pure
 * read half: the PersistentDataBlockManager call, the write path and the hardware checks stay FleetStore's. No baked
 * fleet root exists yet, so the roots are a parameter: roots[0] is root A, roots[1] is root B.
 *
 * <p>Every failure is "no ER", which is OPEN (fleet-lock-design section 3.3 steps 3 and 4). Nothing here throws on
 * input bytes, logs, or prints a field: every toString is the status only.
 */
final class FleetEnrolment {

    /** The FOC: 44 signed bytes and a 64-byte signature. */
    static final int FOC_LEN = 108;
    /** BODY of BVER 1. A larger BODYLEN is a later body with appended fields. */
    static final int BODY_LEN_V1 = 328;
    /** An Ed25519 signature. */
    static final int SIG_LEN = 64;
    /** The chooser's mutable tail, not signed. */
    static final int TAIL_LEN = 116;
    /** STATE of an enrolled payload. */
    static final int STATE_ENROLLED = 1;
    /** STATE of the released form. */
    static final int STATE_RELEASED = 2;
    /** The baked maximum of CEILING_DAYS (F16). */
    static final int MAX_CEILING_DAYS = 365;
    /** The baked maximum of CEILING_RUNTIME_H (F17). */
    static final int MAX_CEILING_RUNTIME_H = 8760;
    /** The most bytes of SRC. */
    static final int SRC_MAX = 96;
    /** The most bytes of NAME. */
    static final int NAME_MAX = 32;
    /** The number of slots in NONCE_RING. */
    static final int NONCE_SLOTS = 8;

    static final String CERT_LABEL = "nowhere-fleet-cert-v1|";
    static final String ER_LABEL = "nowhere-fleet-er-v1|";
    static final String KID_LABEL = "nowhere-fleet-kid-v1|";

    private static final byte[] MAGIC = {0x4E, 0x57, 0x46, 0x43};
    private static final byte[] CERT_LABEL_BYTES = CERT_LABEL.getBytes(StandardCharsets.US_ASCII);
    private static final byte[] ER_LABEL_BYTES = ER_LABEL.getBytes(StandardCharsets.US_ASCII);
    private static final byte[] KID_LABEL_BYTES = KID_LABEL.getBytes(StandardCharsets.US_ASCII);
    private static final byte[] RELEASED_PAYLOAD = {0x02, 0x00, 0x00, 0x00};

    /** The X.509 SubjectPublicKeyInfo prefix for a raw 32-byte Ed25519 key (OID 1.3.101.112), as PdbProbe wraps it. */
    private static final byte[] ED25519_X509 = {
        0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00
    };

    // FOC offsets (section 3.1).
    private static final int FOC_VER = 4;
    private static final int FOC_CFLAGS = 5;
    private static final int FOC_ROOT_ID = 6;
    private static final int FOC_FO_PUB = 8;
    private static final int FOC_ISSUED_MONTH = 40;
    private static final int FOC_SIGNED = 44;

    // Payload offsets (section 3.2): the preamble, then BODY at 4; a BODY field at body offset b is at 4 + b.
    private static final int P_TVER = 1;
    private static final int P_BODYLEN = 2;
    private static final int P_BODY = 4;
    private static final int P_BVER = P_BODY;
    private static final int P_CFLAGS = P_BODY + 1;
    private static final int P_CERT = P_BODY + 4;
    private static final int P_UNIT = P_BODY + 112;
    private static final int P_SET_PUB = P_BODY + 128;
    private static final int P_UNLOCK_SEED = P_BODY + 160;
    private static final int P_EPOCH_DAY = P_BODY + 192;
    private static final int P_CEILING_DAYS = P_BODY + 194;
    private static final int P_CEILING_RUNTIME_H = P_BODY + 196;
    private static final int P_SRC_LEN = P_BODY + 198;
    private static final int P_NAME_LEN = P_BODY + 199;
    private static final int P_SRC = P_BODY + 200;
    private static final int P_NAME = P_BODY + 296;

    // TAIL offsets. Bytes 8..11 are reserved (the 2026-12-10 answer to Q13 keeps no settings floor): never read.
    private static final int TAIL_FLAGS = 0;
    private static final int TAIL_SEQ_FLOOR = 4;
    private static final int TAIL_RUNTIME_SECS = 12;
    private static final int TAIL_WALL_HWM = 16;
    private static final int TAIL_HWM_RUNTIME = 24;
    private static final int TAIL_UNLOCK_COUNTER = 28;
    private static final int TAIL_WRITES = 32;
    private static final int TAIL_EXT_UNTIL = 36;
    private static final int TAIL_EXT_RUNTIME_UNTIL = 44;
    private static final int TAIL_TC_RUNTIME_BASE = 48;
    private static final int TAIL_NONCE_RING = 52;

    private FleetEnrolment() {
    }

    /** A copy of the released form, 02 00 00 00 (answer 9). */
    static byte[] releasedPayload() {
        return RELEASED_PAYLOAD.clone();
    }

    /**
     * KID(pub) = SHA-256("nowhere-fleet-kid-v1|" || pub)[0..8] (section 2, answer 5).
     *
     * @throws IllegalArgumentException when pub is not a raw 32-byte key
     */
    static byte[] kid(byte[] pub) {
        if (pub == null || pub.length != 32) {
            throw new IllegalArgumentException("a key id needs a raw 32-byte Ed25519 public key");
        }
        MessageDigest md;
        try {
            md = MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException("no SHA-256", e);
        }
        md.update(KID_LABEL_BYTES);
        md.update(pub);
        return Arrays.copyOf(md.digest(), 8);
    }

    /** verifyCert()'s statuses, in the order checked. */
    enum CertStatus {
        /** Every check passed. */
        OK,
        /** null, or not exactly 108 bytes. */
        BAD_LENGTH,
        /** MAGIC is not NWFC. */
        BAD_MAGIC,
        /** VER is not 1. */
        BAD_VERSION,
        /** A CFLAGS bit is set: every bit is critical and none is known. */
        BAD_FLAGS,
        /** ROOT_ID is neither 0 (root A) nor 1 (root B). */
        BAD_ROOT_ID,
        /** No usable root in the slot ROOT_ID names: absent, not 32 bytes, or all zero (fleet-lock-design 5.4). */
        NO_ROOT,
        /** SIG does not verify under the root, or the key cannot be used. */
        BAD_SIG
    }

    /** verifyCert()'s answer. The fields are readable on OK only. */
    static final class CertResult {
        private final CertStatus status;
        private final byte[] foPub;
        private final int rootId;
        private final int issuedMonth;

        private CertResult(CertStatus status, byte[] foPub, int rootId, int issuedMonth) {
            this.status = status;
            this.foPub = foPub;
            this.rootId = rootId;
            this.issuedMonth = issuedMonth;
        }

        CertStatus status() {
            return status;
        }

        boolean ok() {
            return status == CertStatus.OK;
        }

        /** A copy of FO_PUB, the fleet owner's raw Ed25519 public key. */
        byte[] foPub() {
            requireOk();
            return foPub.clone();
        }

        /** 0 = root A, 1 = root B. */
        int rootId() {
            requireOk();
            return rootId;
        }

        /** Months since 2020-01. It orders certificates in the log; it is not a validity check. */
        int issuedMonth() {
            requireOk();
            return issuedMonth;
        }

        private void requireOk() {
            if (status != CertStatus.OK) {
                throw new IllegalStateException("certificate not verified");
            }
        }

        /** The status only. */
        @Override
        public String toString() {
            return "CertResult(" + status + ")";
        }
    }

    private static CertResult cert(CertStatus s) {
        return new CertResult(s, null, -1, -1);
    }

    /** Checks a 108-byte FOC against the root its ROOT_ID selects. Never throws; never tries another root slot. */
    static CertResult verifyCert(byte[] foc, byte[][] roots) {
        if (foc == null || foc.length != FOC_LEN) {
            return cert(CertStatus.BAD_LENGTH);
        }
        if (!startsWith(foc, MAGIC)) {
            return cert(CertStatus.BAD_MAGIC);
        }
        if (u8(foc, FOC_VER) != 1) {
            return cert(CertStatus.BAD_VERSION);
        }
        if (u8(foc, FOC_CFLAGS) != 0) {
            return cert(CertStatus.BAD_FLAGS);
        }
        int rootId = u8(foc, FOC_ROOT_ID);
        if (rootId > 1) {
            return cert(CertStatus.BAD_ROOT_ID);
        }
        if (roots == null || roots.length <= rootId) {
            return cert(CertStatus.NO_ROOT);
        }
        byte[] root = roots[rootId];
        if (root == null || root.length != 32 || allZero(root)) {
            return cert(CertStatus.NO_ROOT);
        }
        if (!ed25519(root, CERT_LABEL_BYTES, foc, 0, FOC_SIGNED, foc, FOC_SIGNED)) {
            return cert(CertStatus.BAD_SIG);
        }
        return new CertResult(CertStatus.OK, Arrays.copyOfRange(foc, FOC_FO_PUB, FOC_FO_PUB + 32), rootId,
                u16(foc, FOC_ISSUED_MONTH));
    }

    /** readSection()'s and read()'s statuses. Check numbers are section 3.2's "Checks at read, in order". */
    enum Status {
        /** No payload: null, empty, an EMPTY container, or no section 0x0001. */
        NONE,
        /** The container did not decode; containerStatus() says how. */
        NOT_READABLE,
        /** Check 1: STATE is neither 1 nor 2. */
        BAD_STATE,
        /** Check 1: STATE 2, the chooser stops here. Not OPEN: released. */
        RELEASED,
        /** Check 2: TVER, BODYLEN or the payload length. */
        BAD_FRAME,
        /** Check 3: BVER, or a body CFLAGS bit. */
        BAD_BODY,
        /** Check 4: the embedded FOC; certStatus() says how. */
        BAD_CERT,
        /** Check 5: ER_SIG does not verify under CERT.FO_PUB over the whole body. */
        BAD_SIG,
        /** Check 6: a ceiling is 0 or above its baked maximum. */
        BAD_CEILING,
        /** Check 7: a text length out of bounds, or a text byte outside 0x20..0x7E. */
        BAD_TEXT,
        /** Every check passed. */
        ENROLLED
    }

    /** readSection()'s and read()'s answer. The fields are readable on ENROLLED only. */
    static final class Er {
        private final Status status;
        private final CertStatus certStatus;
        private final PdbContainer.Status containerStatus;
        private final boolean releasedExact;
        private final byte[] p;
        private final int bodyLen;
        private final int tail;
        private final byte[] foPub;

        private Er(Status status, CertStatus certStatus, PdbContainer.Status containerStatus, boolean releasedExact,
                byte[] p, int bodyLen, byte[] foPub) {
            this.status = status;
            this.certStatus = certStatus;
            this.containerStatus = containerStatus;
            this.releasedExact = releasedExact;
            this.p = p;
            this.bodyLen = bodyLen;
            this.tail = P_BODY + bodyLen + SIG_LEN;
            this.foPub = foPub;
        }

        Status status() {
            return status;
        }

        /** Every status but ENROLLED and RELEASED is "no ER", which is OPEN. */
        boolean isOpen() {
            return status != Status.ENROLLED && status != Status.RELEASED;
        }

        /** The FOC's status when BAD_CERT, else null. */
        CertStatus certStatus() {
            return certStatus;
        }

        /** The container's status when NOT_READABLE, else null. */
        PdbContainer.Status containerStatus() {
            return containerStatus;
        }

        /** On RELEASED: true when the payload is exactly 02 00 00 00 (answer 9). False on every other status. */
        boolean releasedExact() {
            return releasedExact;
        }

        /** A copy of UNIT, 16 bytes. */
        byte[] unit() {
            return copy(P_UNIT, 16);
        }

        /** A copy of SET_PUB, the key allowed to sign this unit's settings object. */
        byte[] setPub() {
            return copy(P_SET_PUB, 32);
        }

        /** A copy of CERT.FO_PUB. */
        byte[] foPub() {
            requireEnrolled();
            return foPub.clone();
        }

        /** A copy of UNLOCK_SEED, the NWU HMAC key. Never in toString. */
        byte[] unlockSeed() {
            return copy(P_UNLOCK_SEED, 32);
        }

        /** Days since 2020-01-01. */
        int epochDay() {
            requireEnrolled();
            return u16(p, P_EPOCH_DAY);
        }

        int ceilingDays() {
            requireEnrolled();
            return u16(p, P_CEILING_DAYS);
        }

        int ceilingRuntimeH() {
            requireEnrolled();
            return u16(p, P_CEILING_RUNTIME_H);
        }

        /** SRC, the https base URL of the unit's TC and settings object. */
        String src() {
            requireEnrolled();
            return new String(p, P_SRC, u8(p, P_SRC_LEN), StandardCharsets.US_ASCII);
        }

        /** NAME, the device name, or null when NAME_LEN is 0 (the model name stands in). */
        String name() {
            requireEnrolled();
            int n = u8(p, P_NAME_LEN);
            return n == 0 ? null : new String(p, P_NAME, n, StandardCharsets.US_ASCII);
        }

        /** A copy of the signed BODY as read, all BODYLEN bytes: the writer re-emits these, never re-serialises. */
        byte[] body() {
            return copy(P_BODY, bodyLen);
        }

        /** FLAGS bit 0, the latch. */
        boolean blocked() {
            requireEnrolled();
            return (p[tail + TAIL_FLAGS] & 1) != 0;
        }

        long seqFloor() {
            return tailU32(TAIL_SEQ_FLOOR);
        }

        long runtimeSecs() {
            return tailU32(TAIL_RUNTIME_SECS);
        }

        /** Unix seconds, the u64's bits. */
        long wallHwm() {
            return tailU64(TAIL_WALL_HWM);
        }

        long hwmRuntime() {
            return tailU32(TAIL_HWM_RUNTIME);
        }

        long unlockCounter() {
            return tailU32(TAIL_UNLOCK_COUNTER);
        }

        long writes() {
            return tailU32(TAIL_WRITES);
        }

        /** Unix seconds, the u64's bits; 0 = none. */
        long extUntil() {
            return tailU64(TAIL_EXT_UNTIL);
        }

        long extRuntimeUntil() {
            return tailU32(TAIL_EXT_RUNTIME_UNTIL);
        }

        long tcRuntimeBase() {
            return tailU32(TAIL_TC_RUNTIME_BASE);
        }

        /** A copy of NONCE_RING slot 0..7, 8 bytes. */
        byte[] nonce(int slot) {
            if (slot < 0 || slot >= NONCE_SLOTS) {
                throw new IllegalArgumentException("nonce slot " + slot);
            }
            return copy(tail + TAIL_NONCE_RING + 8 * slot, 8);
        }

        private long tailU32(int off) {
            requireEnrolled();
            return u32(p, tail + off);
        }

        private long tailU64(int off) {
            requireEnrolled();
            return (u32(p, tail + off) << 32) | u32(p, tail + off + 4);
        }

        private byte[] copy(int off, int len) {
            requireEnrolled();
            return Arrays.copyOfRange(p, off, off + len);
        }

        private void requireEnrolled() {
            if (status != Status.ENROLLED) {
                throw new IllegalStateException("not an enrolled record");
            }
        }

        /** The status only, never a field. */
        @Override
        public String toString() {
            return "Er(" + status + ")";
        }
    }

    private static Er er(Status s) {
        return new Er(s, null, null, false, null, 0, null);
    }

    /**
     * Reads one section 0x0001 payload, the checks of section 3.2 in their order. Never throws.
     */
    static Er readSection(byte[] payload, byte[][] roots) {
        if (payload == null || payload.length == 0) {
            return er(Status.NONE);
        }
        byte[] p = payload.clone();
        // Check 1.
        int state = u8(p, 0);
        if (state == STATE_RELEASED) {
            return new Er(Status.RELEASED, null, null, Arrays.equals(p, RELEASED_PAYLOAD), null, 0, null);
        }
        if (state != STATE_ENROLLED) {
            return er(Status.BAD_STATE);
        }
        // Check 2.
        if (p.length < P_BODY || u8(p, P_TVER) != 1) {
            return er(Status.BAD_FRAME);
        }
        int bodyLen = u16(p, P_BODYLEN);
        if (bodyLen < BODY_LEN_V1) {
            return er(Status.BAD_FRAME);
        }
        if (p.length != P_BODY + bodyLen + SIG_LEN + TAIL_LEN) {
            return er(Status.BAD_FRAME);
        }
        // Check 3.
        if (u8(p, P_BVER) != 1 || u8(p, P_CFLAGS) != 0) {
            return er(Status.BAD_BODY);
        }
        // Check 4.
        CertResult c = verifyCert(Arrays.copyOfRange(p, P_CERT, P_CERT + FOC_LEN), roots);
        if (!c.ok()) {
            return new Er(Status.BAD_CERT, c.status(), null, false, null, 0, null);
        }
        byte[] foPub = c.foPub();
        // Check 5: the whole body, BODYLEN bytes, appended fields included.
        if (!ed25519(foPub, ER_LABEL_BYTES, p, P_BODY, bodyLen, p, P_BODY + bodyLen)) {
            return er(Status.BAD_SIG);
        }
        // Check 6.
        int days = u16(p, P_CEILING_DAYS);
        int hours = u16(p, P_CEILING_RUNTIME_H);
        if (days == 0 || days > MAX_CEILING_DAYS || hours == 0 || hours > MAX_CEILING_RUNTIME_H) {
            return er(Status.BAD_CEILING);
        }
        // Check 7.
        int srcLen = u8(p, P_SRC_LEN);
        int nameLen = u8(p, P_NAME_LEN);
        if (srcLen < 1 || srcLen > SRC_MAX || nameLen > NAME_MAX) {
            return er(Status.BAD_TEXT);
        }
        if (!printable(p, P_SRC, srcLen) || !printable(p, P_NAME, nameLen)) {
            return er(Status.BAD_TEXT);
        }
        return new Er(Status.ENROLLED, null, null, false, p, bodyLen, foPub);
    }

    /**
     * Reads the ER out of a whole persistent data block: PdbContainer.decode, then section 0x0001. Never throws.
     * The PersistentDataBlockManager read that supplies pdb is FleetStore's.
     */
    static Er read(byte[] pdb, byte[][] roots) {
        PdbContainer.Result r;
        try {
            r = PdbContainer.decode(pdb);
        } catch (RuntimeException e) {
            return new Er(Status.NOT_READABLE, null, null, false, null, 0, null);
        }
        if (r.status() == PdbContainer.Status.EMPTY) {
            return er(Status.NONE);
        }
        if (!r.ok()) {
            return new Er(Status.NOT_READABLE, null, r.status(), false, null, 0, null);
        }
        PdbContainer.Section s = r.section(PdbContainer.STYPE_FLEET_ER);
        if (s == null) {
            return er(Status.NONE);
        }
        return readSection(s.payload(), roots);
    }

    /** Ed25519(pub) over label || msg[off, off + len), the signature at sig[sigOff, sigOff + 64). Never throws. */
    private static boolean ed25519(byte[] pub, byte[] label, byte[] msg, int off, int len, byte[] sig, int sigOff) {
        try {
            byte[] der = Arrays.copyOf(ED25519_X509, ED25519_X509.length + pub.length);
            System.arraycopy(pub, 0, der, ED25519_X509.length, pub.length);
            PublicKey key = KeyFactory.getInstance("Ed25519").generatePublic(new X509EncodedKeySpec(der));
            Signature v = Signature.getInstance("Ed25519");
            v.initVerify(key);
            v.update(label);
            v.update(msg, off, len);
            return v.verify(sig, sigOff, SIG_LEN);
        } catch (Exception e) {
            return false;
        }
    }

    private static boolean printable(byte[] b, int off, int len) {
        for (int i = off; i < off + len; i++) {
            int c = b[i] & 0xFF;
            if (c < 0x20 || c > 0x7E) {
                return false;
            }
        }
        return true;
    }

    private static boolean startsWith(byte[] b, byte[] prefix) {
        for (int i = 0; i < prefix.length; i++) {
            if (b[i] != prefix[i]) {
                return false;
            }
        }
        return true;
    }

    private static boolean allZero(byte[] b) {
        int acc = 0;
        for (byte x : b) {
            acc |= x;
        }
        return acc == 0;
    }

    private static int u8(byte[] b, int off) {
        return b[off] & 0xFF;
    }

    private static int u16(byte[] b, int off) {
        return ((b[off] & 0xFF) << 8) | (b[off + 1] & 0xFF);
    }

    private static long u32(byte[] b, int off) {
        return ((long) (b[off] & 0xFF) << 24) | ((b[off + 1] & 0xFF) << 16) | ((b[off + 2] & 0xFF) << 8)
                | (b[off + 3] & 0xFF);
    }
}
