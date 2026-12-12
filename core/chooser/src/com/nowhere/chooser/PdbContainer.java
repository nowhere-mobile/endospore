package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.Comparator;
import java.util.List;

/**
 * NWP-20261227-26: the pure codec for the NWPB persistent-data-block container, the fleet groundwork that
 * docs/product-decisions.md 2026-12-07 ("fleet work starts in full; ...") names in its Consequences as "a reader for
 * the persistent-data-block container".
 *
 * THE FORMAT is docs/owner-claim-spec.md section 2.1 ("One container, decided"): MAGIC 'N','W','P','B', CVER 1,
 * SECCNT, TOTLEN (u16 big-endian), CFLAGS 0, RSVD 0, then TLV sections (u16 STYPE, u16 SLEN, payload, zero pad to a
 * 4-byte boundary), then CHK = SHA-256(label || container[0 .. TOTLEN-32)), then zeros to exactly 1024 bytes. CHK is a
 * checksum, not a MAC: it rejects torn writes, bit-rot and foreign data.
 *
 * THE NUMBERING is docs/owner-identity-spec.md section 5.1, which supersedes owner-claim-spec's: 0x0001 is the fleet
 * enrolment record, 0x0004 the owner slot (SLEN 82), 0x0005 the portal routing (SLEN 8). 0x0002 and 0x0003 are
 * reserved and never written: a container that carries them came from a prototype, so they are kept as unknown
 * sections. There is deliberately no constant for them.
 *
 * THE SERIALISER RULES are owner-identity-spec section 5.3's: replace() parses; an unparseable container starts fresh;
 * every section it did not author is copied byte-for-byte (docs/fleet-lock-design.md section 2.4, "Never re-serialise
 * a signed body"); sections are emitted in ascending STYPE; only SECCNT, TOTLEN and CHK are recomputed; an over-budget
 * container is refused, never truncated; the result is always exactly 1024 bytes; a duplicate STYPE refuses the write.
 * The write itself, its read-back compare and its serialisation across threads belong to the caller: this class holds
 * no state, so concurrent calls are safe.
 *
 * DECODE REPORTS, IT DECIDES NOTHING. Its Status is a fact about the bytes. The verdict (owner-claim-spec section 2.3:
 * not ours, an unknown version or a bad frame fall OPEN) is the caller's. decode() never throws, for any input.
 *
 * NEVER LOGGED (owner-claim-spec section 2.4: "the record is never logged"): nothing here logs, and no toString prints
 * a payload.
 *
 * Nothing calls this yet; FleetStore (docs/fleet-lock-design.md section 8, stage 3) will.
 *
 * Pure: java.* only, so tests/pdb-container/PdbContainerCases.java compiles it alone under javac.
 */
final class PdbContainer {

    private PdbContainer() {}

    /** The container is always exactly this many bytes. */
    static final int SIZE = 1024;
    /** MAGIC, CVER, SECCNT, TOTLEN, CFLAGS, RSVD. */
    static final int HEADER = 12;
    /** The SHA-256 checksum at TOTLEN-32. */
    static final int CHK_LEN = 32;
    /** u16 STYPE, u16 SLEN. */
    static final int SECTION_HEADER = 4;
    /** A container with no section: the header and the checksum. */
    static final int MIN_TOTLEN = HEADER + CHK_LEN;
    /** SECCNT is one byte. */
    static final int MAX_SECTIONS = 255;
    /** The largest payload a container of one section can hold. */
    static final int MAX_PAYLOAD = SIZE - HEADER - SECTION_HEADER - CHK_LEN;

    /** The container version this build reads and writes. */
    static final int CVER = 1;

    /** The fleet enrolment record (docs/fleet-lock-design.md section 2.2). */
    static final int STYPE_FLEET_ER = 0x0001;
    /** The owner slot (docs/owner-identity-spec.md section 5.2). */
    static final int STYPE_OWNER_SLOT = 0x0004;
    /** The portal routing (docs/owner-identity-spec.md section 5.3). */
    static final int STYPE_PORTAL = 0x0005;

    private static final byte[] MAGIC = {0x4E, 0x57, 0x50, 0x42};

    /** The checksum's domain label, US-ASCII. */
    static final String CHK_LABEL = "nowhere-pdb-v1|";
    private static final byte[] LABEL = CHK_LABEL.getBytes(StandardCharsets.US_ASCII);

    /** A copy of the four MAGIC bytes. */
    static byte[] magic() {
        return MAGIC.clone();
    }

    /** What decode() found. Only OK means the sections can be read. */
    enum Status {
        /** null, no bytes, or every byte 0 (an un-enrolled block: section 2.2's write of 1024 zero bytes). */
        EMPTY,
        /** Shorter than 4 bytes, or MAGIC differs. */
        NOT_OURS,
        /** CVER is not 1. */
        BAD_VERSION,
        /** Not exactly 1024 bytes. */
        BAD_LENGTH,
        /** TOTLEN is below 44 or above 1024. */
        BAD_TOTLEN,
        /** CHK does not match. */
        BAD_CHECKSUM,
        /** The container CFLAGS are not 0. */
        BAD_FLAGS,
        /** The sections do not frame: count, overrun, end, pad or type 0. */
        BAD_FRAME,
        /** One STYPE occurs twice: a writer must refuse until a human re-arms. */
        DUPLICATE_TYPE,
        /** Parsed and checked. */
        OK
    }

    /** One TLV section. The payload is copied in and out, so no caller can change another's bytes. */
    static final class Section {
        private final int type;
        private final byte[] payload;

        Section(int type, byte[] payload) {
            if (payload == null) {
                throw new IllegalArgumentException("a section needs a payload");
            }
            this.type = type;
            this.payload = payload.clone();
        }

        int type() {
            return type;
        }

        /** A copy of the payload. */
        byte[] payload() {
            return payload.clone();
        }

        /** SLEN: the payload length, pad excluded. */
        int length() {
            return payload.length;
        }

        /** The type and the length only, never the payload. */
        @Override
        public String toString() {
            return "Section(type=" + type + ", length=" + payload.length + ")";
        }
    }

    /** decode()'s answer. */
    static final class Result {
        private final Status status;
        private final List<Section> sections;
        private final boolean tailClean;

        private Result(Status status, List<Section> sections, boolean tailClean) {
            this.status = status;
            this.sections = sections;
            this.tailClean = tailClean;
        }

        Status status() {
            return status;
        }

        boolean ok() {
            return status == Status.OK;
        }

        /** The sections in the order they were read, unknown types included. Empty unless OK. */
        List<Section> sections() {
            return status == Status.OK ? Collections.unmodifiableList(sections) : Collections.<Section>emptyList();
        }

        /** The section of this type, or null. Always null unless OK. */
        Section section(int type) {
            if (status != Status.OK) {
                return null;
            }
            for (Section s : sections) {
                if (s.type == type) {
                    return s;
                }
            }
            return null;
        }

        /**
         * True when bytes TOTLEN..1023 are all zero (residue of an older, longer record is not). It reports, it does
         * not change the status. True for EMPTY; false when TOTLEN could not be read (any status before BAD_CHECKSUM).
         */
        boolean tailClean() {
            return tailClean;
        }

        /** The status only, never a payload. */
        @Override
        public String toString() {
            return "Result(" + status + ")";
        }
    }

    private static final Comparator<Section> BY_TYPE = new Comparator<Section>() {
        @Override
        public int compare(Section a, Section b) {
            return Integer.compare(a.type, b.type);
        }
    };

    /**
     * The 1024-byte container holding these sections, in ascending STYPE order whatever the input order.
     *
     * @throws IllegalArgumentException for a null list or section, a type 0 or above 0xFFFF, a duplicate type, more
     *     than 255 sections, or TOTLEN above 1024 (refused, never truncated)
     */
    static byte[] encode(List<Section> sections) {
        if (sections == null) {
            throw new IllegalArgumentException("no section list");
        }
        if (sections.size() > MAX_SECTIONS) {
            throw new IllegalArgumentException("more than " + MAX_SECTIONS + " sections");
        }
        List<Section> sorted = new ArrayList<Section>(sections);
        boolean[] seen = new boolean[0x10000];
        int total = MIN_TOTLEN;
        for (Section s : sorted) {
            if (s == null) {
                throw new IllegalArgumentException("a null section");
            }
            if (s.type < 1 || s.type > 0xFFFF) {
                throw new IllegalArgumentException("section type " + s.type + " is outside 1..0xFFFF");
            }
            if (seen[s.type]) {
                throw new IllegalArgumentException("section type " + s.type + " occurs twice");
            }
            seen[s.type] = true;
            total += SECTION_HEADER + padded(s.payload.length);
        }
        if (total > SIZE) {
            throw new IllegalArgumentException("TOTLEN " + total + " is above " + SIZE);
        }
        sorted.sort(BY_TYPE);

        byte[] container = new byte[SIZE];
        System.arraycopy(MAGIC, 0, container, 0, MAGIC.length);
        container[4] = (byte) CVER;
        container[5] = (byte) sorted.size();
        putU16(container, 6, total);
        // bytes 8..11, CFLAGS and RSVD, stay 0.
        int off = HEADER;
        for (Section s : sorted) {
            putU16(container, off, s.type);
            putU16(container, off + 2, s.payload.length);
            System.arraycopy(s.payload, 0, container, off + SECTION_HEADER, s.payload.length);
            off += SECTION_HEADER + padded(s.payload.length);
        }
        System.arraycopy(checksum(container, total), 0, container, total - CHK_LEN, CHK_LEN);
        return container;
    }

    /** Reads a container. Never throws, for any input, null included. */
    static Result decode(byte[] raw) {
        if (raw == null || raw.length == 0 || allZero(raw)) {
            return new Result(Status.EMPTY, null, true);
        }
        if (raw.length < MAGIC.length || !hasMagic(raw)) {
            return fail(Status.NOT_OURS);
        }
        if (raw.length > 4 && (raw[4] & 0xFF) != CVER) return fail(Status.BAD_VERSION);
        if (raw.length != SIZE) {
            return fail(Status.BAD_LENGTH);
        }
        int totlen = u16(raw, 6);
        if (totlen < MIN_TOTLEN || totlen > SIZE) {
            return fail(Status.BAD_TOTLEN);
        }
        boolean tailClean = true;
        for (int i = totlen; i < SIZE; i++) {
            if (raw[i] != 0) {
                tailClean = false;
                break;
            }
        }
        byte[] stored = Arrays.copyOfRange(raw, totlen - CHK_LEN, totlen);
        if (!MessageDigest.isEqual(checksum(raw, totlen), stored)) {
            return new Result(Status.BAD_CHECKSUM, null, tailClean);
        }
        if (u16(raw, 8) != 0) {
            return new Result(Status.BAD_FLAGS, null, tailClean);
        }

        int seccnt = raw[5] & 0xFF;
        int end = totlen - CHK_LEN;
        int off = HEADER;
        boolean[] seen = new boolean[0x10000];
        boolean dup = false;
        List<Section> found = new ArrayList<Section>(seccnt);
        for (int n = 0; n < seccnt; n++) {
            if (off + SECTION_HEADER > end) {
                return new Result(Status.BAD_FRAME, null, tailClean);
            }
            int type = u16(raw, off);
            int slen = u16(raw, off + 2);
            if (type == 0) {
                return new Result(Status.BAD_FRAME, null, tailClean);
            }
            int body = off + SECTION_HEADER;
            int next = body + padded(slen);
            if (next > end) return new Result(Status.BAD_FRAME, null, tailClean);
            for (int i = body + slen; i < next; i++) {
                if (raw[i] != 0) {
                    return new Result(Status.BAD_FRAME, null, tailClean);
                }
            }
            if (seen[type]) dup = true;
            seen[type] = true;
            found.add(new Section(type, Arrays.copyOfRange(raw, body, body + slen)));
            off = next;
        }
        if (off != end) {
            return new Result(Status.BAD_FRAME, null, tailClean);
        }
        if (dup) {
            return new Result(Status.DUPLICATE_TYPE, null, tailClean);
        }
        return new Result(Status.OK, found, tailClean);
    }

    /**
     * The container with s in place of the section of its type, or with s added (owner-identity-spec section 5.3).
     * Over an OK container every other section is kept as read, byte-for-byte, unknown and reserved types included.
     * Over EMPTY or any unparseable container it starts fresh, with s alone.
     *
     * @throws IllegalArgumentException when s is null, of the never-written type 0x0002 or 0x0003, or does not fit
     * @throws IllegalStateException when raw holds a duplicate type: refuse until a human re-arms
     */
    static byte[] replace(byte[] raw, Section s) {
        if (s == null) {
            throw new IllegalArgumentException("no section");
        }
        if (s.type == 0x0002 || s.type == 0x0003) {
            throw new IllegalArgumentException("section types 2 and 3 are reserved and never written");
        }
        Result r = decode(raw);
        if (r.status() == Status.DUPLICATE_TYPE) throw new IllegalStateException("duplicate section type: not written");
        List<Section> out = new ArrayList<Section>();
        if (r.status() == Status.OK) {
            for (Section old : r.sections) {
                if (old.type != s.type) {
                    out.add(old);
                }
            }
        }
        out.add(s);
        return encode(out);
    }

    private static Result fail(Status status) {
        return new Result(status, null, false);
    }

    private static int padded(int n) {
        return (n + 3) & ~3;
    }

    private static boolean allZero(byte[] b) {
        for (byte x : b) {
            if (x != 0) {
                return false;
            }
        }
        return true;
    }

    private static boolean hasMagic(byte[] b) {
        for (int i = 0; i < MAGIC.length; i++) {
            if (b[i] != MAGIC[i]) {
                return false;
            }
        }
        return true;
    }

    private static int u16(byte[] b, int off) {
        return ((b[off] & 0xFF) << 8) | (b[off + 1] & 0xFF);
    }

    private static void putU16(byte[] b, int off, int v) {
        b[off] = (byte) (v >>> 8);
        b[off + 1] = (byte) v;
    }

    /** SHA-256(label || c[0 .. totlen-32)). */
    private static byte[] checksum(byte[] c, int totlen) {
        MessageDigest md = sha256();
        md.update(LABEL);
        md.update(c, 0, totlen - CHK_LEN);
        return md.digest();
    }

    private static MessageDigest sha256() {
        try {
            return MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException e) {
            // Every Java platform must provide SHA-256 (java.security.MessageDigest's contract).
            throw new IllegalStateException("no SHA-256", e);
        }
    }
}
