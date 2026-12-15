package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.PublicKey;
import java.security.Signature;
import java.security.spec.X509EncodedKeySpec;
import java.util.Arrays;

/**
 * NWP-20261228-16: the pure verifier and reader of a fleet's settings object, version 1.
 *
 * THE DECISIONS. docs/product-decisions.md 2026-12-07 ("fleet work starts in full; a fleet's settings are a separate
 * signed settings object, version 1 carries six settings, a fleet device is named in its enrolment record, and the
 * signing tools are split by who runs them"): a separate signed object with its own sequence number, a newer one
 * replaces an older one, six settings in v1, an unknown setting ignored. docs/product-decisions.md 2026-12-10 ("the
 * fleet's signed objects take the byte formats docs/fleet-signed-objects.md proposes, with its nineteen
 * recommendations"): answer 1 (an all-zero UNIT names every unit of the fleet), answer 2 (the object lives in NWPB
 * section 0x0006), answer 13 (no SET_SEQ_FLOOR: the floor is the SEQ of the stored object), answer 15 (the gate look
 * and the Wi-Fi lock, when absent, leave the owner's own control in charge), answer 16 (push off is reserved and never
 * honoured), answer 17 (the format itself).
 *
 * THE FORMAT is docs/fleet-signed-objects.md section 2 (unsigned big-endian integers, Ed25519 over a domain-separated
 * label, a critical CFLAGS byte, reserved bytes ignored), section 3.3 (the 32-byte header, ENTRIES, then
 * SIG = Ed25519(SET_PUB, "nowhere-fleet-settings-v1|" || bytes 0..31+N)), section 4 (the entries) and section 5 (a
 * stored object is at most SLEN 360, so ENTLEN is at most 264).
 *
 * A VERIFIED OBJECT REPLACES THE STORED ONE WHOLE. Nothing here merges two objects: a setting the newer object leaves
 * out takes its absent meaning. SET_PUB and the unit come from a verified enrolment record; this class does not verify
 * that record.
 *
 * NEVER THROWS, NEVER LOGS. verify() returns a Result for every input, null included. No toString prints more than the
 * status.
 *
 * Nothing calls this yet: nothing fetches or applies a setting, and pdbWith's caller, FleetStore, does not exist yet.
 * Pure: java.* only, so
 * tests/fleet-settings/FleetSettingsCases.java compiles it with PdbContainer alone under javac.
 */
final class FleetSettings {

    private FleetSettings() {}

    /** 'N','W','F','S'. */
    private static final byte[] MAGIC = {0x4E, 0x57, 0x46, 0x53};
    static final int VER = 1;
    static final int HEADER = 32;
    static final int SIG_LEN = 64;
    /** Section 5: SLEN at most 360 = 32 + 264 + 64. */
    static final int MAX_ENTLEN = 264;
    /** The NWPB section that holds the object (answer 2). */
    static final int STYPE_FLEET_SETTINGS = 0x0006;
    static final int UNIT_LEN = 16;

    static final String SIG_LABEL = "nowhere-fleet-settings-v1|";
    private static final byte[] LABEL = SIG_LABEL.getBytes(StandardCharsets.US_ASCII);

    /** The six v1 entry IDs (section 4). */
    static final int CALL_RELAY = 0x01;
    static final int GATE_LOOK_OWNER_ONLY = 0x02;
    static final int PLAY_FIXED = 0x03;
    /** Reserved (answer 16): never honoured, but it counts for the order and duplicate rules. */
    static final int PUSH_OFF = 0x04;
    static final int WIFI_LOCK = 0x05;
    static final int ESIM_NOTE = 0x06;

    /** X.509 SubjectPublicKeyInfo prefix for a raw 32-byte Ed25519 key, as PdbProbe wraps it. */
    private static final byte[] ED25519_X509 = {
        0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00
    };

    /** verify()'s statuses, in the order they are checked; ABSENT is fromPdb()'s "no object". */
    enum Status {
        /** Under 96 bytes, or not exactly 96 + ENTLEN. */
        BAD_LENGTH,
        BAD_MAGIC,
        BAD_VERSION,
        /** A CFLAGS bit is set: every bit is critical and v1 knows none. */
        BAD_FLAGS,
        /** ENTLEN above MAX_ENTLEN. */
        TOO_LARGE,
        /** SET_PUB is null, not 32 bytes, or all zero. */
        NO_KEY,
        BAD_SIG,
        /** UNIT is neither all zero nor the enrolment record's unit (answer 1). */
        OTHER_UNIT,
        /** SEQ is 0, or not above the stored object's SEQ (answer 13). */
        STALE,
        /** An entry runs past ENTLEN, an ID occurs twice, or the IDs are not ascending. */
        BAD_ENTRIES,
        OK,
        /** fromPdb(): no readable container, or no section 0x0006. */
        ABSENT
    }

    /** One answer. Scalars only, so no caller can change it. Every getter reads its absent meaning unless OK. */
    static final class Result {
        private final Status status;
        private final long seq;
        private final boolean callRelay;
        private final Boolean gateLook;
        private final Boolean play;
        private final Boolean wifi;
        private final boolean esim;
        private final int unknown;

        private Result(Status status, long seq, boolean callRelay, Boolean gateLook, Boolean play, Boolean wifi,
                boolean esim, int unknown) {
            this.status = status;
            this.seq = seq;
            this.callRelay = callRelay;
            this.gateLook = gateLook;
            this.play = play;
            this.wifi = wifi;
            this.esim = esim;
            this.unknown = unknown;
        }

        Status status() {
            return status;
        }

        boolean ok() {
            return status == Status.OK;
        }

        /** The object's SEQ, 1..0xFFFFFFFF; 0 unless OK. */
        long seq() {
            return seq;
        }

        /** 0x01. Absent: false, the phone shows neither relay switch. */
        boolean callRelayAllowed() {
            return callRelay;
        }

        /** 0x02. Absent (null): the device owner's own switch governs (answer 15). */
        Boolean gateLookOwnerOnly() {
            return gateLook;
        }

        /**
         * 0x03. TRUE: Play on and Create does not ask; FALSE: Play off and Create does not ask; null: Create asks. The
         * Diaspore rule that ignores it belongs to the caller.
         */
        Boolean playFixed() {
            return play;
        }

        /** 0x05. Absent (null): the owner-menu toggle governs (answer 15). */
        Boolean wifiLock() {
            return wifi;
        }

        /** 0x06. Absent: false, no note. */
        boolean esimNote() {
            return esim;
        }

        /** How many entries had an ID v1 does not know. A count only: their values are not kept. */
        int unknownCount() {
            return unknown;
        }

        /** The status only. */
        @Override
        public String toString() {
            return status.toString();
        }
    }

    /** fromPdb()'s answer when there is nothing to verify. */
    static final Result ABSENT = fail(Status.ABSENT);

    private static Result fail(Status s) {
        return new Result(s, 0L, false, null, null, null, false, 0);
    }

    /**
     * Verifies a settings object and reads its entries. Never throws.
     *
     * @param obj the object, exactly 96 + ENTLEN bytes; not changed
     * @param setPub the raw 32-byte SET_PUB of the verified enrolment record
     * @param erUnit the 16-byte UNIT of the verified enrolment record; may be null when UNIT is all zero
     * @param storedSeq the SEQ of the object stored in section 0x0006, 0 when none (answer 13: no other floor)
     */
    static Result verify(byte[] obj, byte[] setPub, byte[] erUnit, long storedSeq) {
        if (obj == null || obj.length < HEADER + SIG_LEN) return fail(Status.BAD_LENGTH);
        int entlen = u16(obj, 6);
        if (obj.length != HEADER + entlen + SIG_LEN) return fail(Status.BAD_LENGTH);
        for (int i = 0; i < MAGIC.length; i++) {
            if (obj[i] != MAGIC[i]) return fail(Status.BAD_MAGIC);
        }
        if ((obj[4] & 0xFF) != VER) return fail(Status.BAD_VERSION);
        if (obj[5] != 0) return fail(Status.BAD_FLAGS);
        if (entlen > MAX_ENTLEN) return fail(Status.TOO_LARGE);
        if (setPub == null || setPub.length != 32 || allZero(setPub, 0, 32)) return fail(Status.NO_KEY);
        // The signature first: a forged object reports BAD_SIG, whatever its UNIT, SEQ or entries say.
        if (!signatureOk(setPub, obj, entlen)) return fail(Status.BAD_SIG);
        if (!allZero(obj, 8, UNIT_LEN) && !sameUnit(obj, erUnit)) return fail(Status.OTHER_UNIT);
        long seq = u32(obj, 24);
        if (seq == 0) return fail(Status.STALE);
        if (seq <= storedSeq) return fail(Status.STALE);
        // bytes 28..31, RSVD, are signed but not read.

        int[] vals = new int[ESIM_NOTE + 1];
        Arrays.fill(vals, -1);
        int unknown = 0;
        int prev = -1;
        int off = HEADER;
        int end = HEADER + entlen;
        while (off < end) {
            if (off + 2 > end) return fail(Status.BAD_ENTRIES);
            int id = obj[off] & 0xFF;
            int len = obj[off + 1] & 0xFF;
            int next = off + 2 + len;
            if (next > end) return fail(Status.BAD_ENTRIES);
            if (id == prev) return fail(Status.BAD_ENTRIES);
            if (id < prev) return fail(Status.BAD_ENTRIES);
            prev = id;
            if (id < CALL_RELAY || id > ESIM_NOTE) {
                unknown++;
            } else if (len == 1 && (obj[off + 2] & 0xFF) <= 1) {
                vals[id] = obj[off + 2] & 0xFF;
            }
            off = next;
        }

        boolean callRelay = vals[CALL_RELAY] == 1;
        Boolean gateLook = tri(vals[GATE_LOOK_OWNER_ONLY]);
        Boolean play = tri(vals[PLAY_FIXED]);
        Boolean wifi = tri(vals[WIFI_LOCK]);
        boolean esim = vals[ESIM_NOTE] == 1;
        return new Result(Status.OK, seq, callRelay, gateLook, play, wifi, esim, unknown);
    }

    /**
     * The object in a decoded NWPB container's section 0x0006, verified as the stored one (storedSeq 0). ABSENT when
     * the container is null or not OK, or has no section 0x0006.
     */
    static Result fromPdb(PdbContainer.Result r, byte[] setPub, byte[] erUnit) {
        if (r == null || !r.ok()) return ABSENT;
        PdbContainer.Section s = r.section(STYPE_FLEET_SETTINGS);
        if (s == null) return ABSENT;
        return verify(s.payload(), setPub, erUnit, 0L);
    }

    /** True only when incoming is OK and either stored is not OK or incoming's SEQ is higher. Nothing merges. */
    static boolean mayReplace(Result incoming, Result stored) {
        if (incoming == null || !incoming.ok()) return false;
        if (stored == null || !stored.ok()) return true;
        return incoming.seq() > stored.seq();
    }

    /**
     * NWP-20261230-19: the container to write when incoming may replace the stored settings object, else null ("no
     * write"). Never throws. docs/fleet-signed-objects.md section 3.3 ("Where it lives"): the object is stored in NWPB
     * section 0x0006 byte for byte (answer 2, so it holds through a factory reset), and a verified object replaces the
     * stored one whole. Answer 13: the floor is the SEQ of the stored object, so incoming is verified against it here and
     * mayReplace is not called as well. A stored object that no longer verifies (another SET_PUB after re-enrolment)
     * gives floor 0, so any verified object replaces it, as mayReplace says.
     *
     * Every step must pass: pdb decodes OK and holds section 0x0001 (no settings without an enrolment record; decode's
     * not-OK statuses have no sections, so EMPTY and an unreadable container refuse here and never reach replace(),
     * which would start fresh and drop the record); incoming verifies above the stored SEQ; replace() keeps every other
     * section byte for byte. An object that does not fit (section 5's budget) or a duplicate type is null.
     *
     * The PersistentDataBlockManager write and its read-back are FleetStore's. The caller's arrays are never changed.
     *
     * @param pdb the 1024-byte container as read from the persistent data block
     * @param incoming the fetched settings object
     * @param setPub the raw 32-byte SET_PUB of the verified enrolment record
     * @param erUnit the 16-byte UNIT of the verified enrolment record
     * @return the new 1024-byte container, or null for "no write"
     */
    static byte[] pdbWith(byte[] pdb, byte[] incoming, byte[] setPub, byte[] erUnit) {
        try {
            PdbContainer.Result decoded = PdbContainer.decode(pdb);
            if (decoded.section(PdbContainer.STYPE_FLEET_ER) == null) return null;
            Result stored = fromPdb(decoded, setPub, erUnit);
            Result in = verify(incoming, setPub, erUnit, stored.ok() ? stored.seq() : 0L);
            if (!in.ok()) return null;
            return PdbContainer.replace(pdb, new PdbContainer.Section(STYPE_FLEET_SETTINGS, incoming.clone()));
        } catch (IllegalArgumentException | IllegalStateException e) {
            return null;
        }
    }

    private static Boolean tri(int v) {
        return v < 0 ? null : Boolean.valueOf(v == 1);
    }

    /** Ed25519 over LABEL || obj[0 .. 32+entlen), against the 64 bytes after them. Any exception is a "no". */
    private static boolean signatureOk(byte[] pub, byte[] obj, int entlen) {
        try {
            byte[] der = Arrays.copyOf(ED25519_X509, ED25519_X509.length + pub.length);
            System.arraycopy(pub, 0, der, ED25519_X509.length, pub.length);
            PublicKey key = KeyFactory.getInstance("Ed25519").generatePublic(new X509EncodedKeySpec(der));
            Signature s = Signature.getInstance("Ed25519");
            s.initVerify(key);
            s.update(LABEL);
            s.update(obj, 0, HEADER + entlen);
            return s.verify(obj, HEADER + entlen, SIG_LEN);
        } catch (GeneralSecurityException | RuntimeException e) {
            return false;
        }
    }

    private static boolean sameUnit(byte[] obj, byte[] erUnit) {
        if (erUnit == null || erUnit.length != UNIT_LEN) return false;
        int diff = 0;
        for (int i = 0; i < UNIT_LEN; i++) {
            diff |= obj[8 + i] ^ erUnit[i];
        }
        return diff == 0;
    }

    private static boolean allZero(byte[] b, int off, int len) {
        int acc = 0;
        for (int i = off; i < off + len; i++) {
            acc |= b[i];
        }
        return acc == 0;
    }

    private static int u16(byte[] b, int off) {
        return ((b[off] & 0xFF) << 8) | (b[off + 1] & 0xFF);
    }

    private static long u32(byte[] b, int off) {
        return ((long) (b[off] & 0xFF) << 24) | ((b[off + 1] & 0xFF) << 16) | ((b[off + 2] & 0xFF) << 8)
                | (b[off + 3] & 0xFF);
    }
}
