package com.nowhere.chooser;

import java.util.Arrays;

/**
 * NWP-20261230-13: FleetStore, the chooser's one reader and writer of the persistent data block (PDB). It reads the
 * block into an Anchor and writes one NWPB section at a time. NOTHING CALLS THIS YET: the gate-start read (logged
 * only) is docs/fleet-lock-design.md section 8 stage 3, a later slice. This class never logs and never calls wipe().
 *
 * THE DECISIONS are docs/product-decisions.md 2026-12-07, "fleet work starts in full; a fleet's settings are a
 * separate signed settings object, version 1 carries six settings, a fleet device is named in its enrolment record,
 * and the signing tools are split by who runs them", and 2026-12-10, "the fleet's signed objects take the byte formats
 * docs/fleet-signed-objects.md proposes, with its nineteen recommendations".
 *
 * THE READ is docs/fleet-lock-design.md section 2.3's enum Anchor and section 3.3 steps 1 to 5, and
 * docs/owner-claim-spec.md section 6 rows 1 to 10: a block the chooser cannot read is UNAVAILABLE, never NONE. No
 * service, a SecurityException, any other throw and a null read are each UNAVAILABLE, with a Why that says which.
 * Every readable block that does not hold a verified ER or a released record is NONE (fail-open). FleetEnrolment.read
 * decides ENROLLED and RELEASED; this class never re-derives a signed field.
 *
 * THE WRITE is docs/owner-identity-spec.md section 5.3's serialiser rules and section 8 row 33: one static synchronized
 * serialiser; under it a read, PdbContainer.replace (every other section byte for byte; fleet-lock-design section 2.4,
 * "never re-serialise a signed body"), exactly one 1024-byte write and a byte-compared read-back. It never writes over
 * a block it could not read, never retries, and never calls wipe() (section 2.4: wipe() makes the block unwritable for
 * the rest of the boot). A SecurityException from write() is FRP_ACTIVE, its own loud state, never a generic write
 * error (section 2.4, "Writability under Android 15+ FRP"). The class lock serialises FleetStore's writers in this
 * process; it cannot order a writer outside it.
 *
 * The Block is injected, so this class is pure Java (java.* only) and runs under javac in
 * test-fleet-enrolment-java.sh; PdbBlock adapts PersistentDataBlockManager to it. The binder calls block on a
 * block-device read: a caller runs them off the main thread.
 */
final class FleetStore {

    private FleetStore() {
    }

    /** The persistent data block: PersistentDataBlockManager's read() and write(byte[]). */
    interface Block {
        byte[] read() throws Exception;

        int write(byte[] data) throws Exception;
    }

    /** fleet-lock-design section 2.3. NOT_READ is a caller's state before its first read; read() never returns it. */
    enum Anchor { NOT_READ, NONE, UNAVAILABLE, ENROLLED, RELEASED }

    /** Why a read is UNAVAILABLE. NONE on every other anchor. */
    enum Why { NONE, NO_SERVICE, DENIED, READ_ERROR, NULL_READ }

    /** writeSection()'s answer. Only OK means the block now holds exactly the bytes written. */
    enum WriteStatus {
        /** Written, and the read-back equals the 1024 bytes written. */
        OK,
        /** No Block: the service does not exist or could not be reached. Nothing written. */
        NO_SERVICE,
        /** The read before the write threw or returned null. Nothing written. */
        UNREADABLE,
        /** The section is reserved (0x0002, 0x0003), out of range, null or does not fit. Nothing written. */
        REFUSED,
        /** The block holds one section type twice: refuse until a human re-arms. Nothing written. */
        REFUSED_DUPLICATE,
        /** write() threw SecurityException: the block is not writable, as under Android 15+ FRP. */
        FRP_ACTIVE,
        /** write() threw something else. The block may have changed. */
        WRITE_ERROR,
        /** write() returned a count other than 1024. The block may have changed. */
        SHORT_WRITE,
        /** The read-back threw or returned null. The block may have changed. */
        READBACK_ERROR,
        /** The read-back differs from the 1024 bytes written. */
        MISMATCH
    }

    /** One read of the block. toString() prints the anchor and the why only. */
    static final class Snapshot {
        private final Anchor anchor;
        private final Why why;
        private final byte[] raw;
        private final PdbContainer.Result container;
        private final FleetEnrolment.Er er;
        private final byte[] erPayload;

        private Snapshot(Anchor anchor, Why why, byte[] raw, PdbContainer.Result container, FleetEnrolment.Er er,
                byte[] erPayload) {
            this.anchor = anchor;
            this.why = why;
            this.raw = raw;
            this.container = container;
            this.er = er;
            this.erPayload = erPayload;
        }

        Anchor anchor() {
            return anchor;
        }

        Why why() {
            return why;
        }

        /** A copy of the bytes read, or null when UNAVAILABLE. */
        byte[] raw() {
            return raw == null ? null : raw.clone();
        }

        /** PdbContainer.decode of the bytes read, or null when UNAVAILABLE. */
        PdbContainer.Result container() {
            return container;
        }

        /** FleetEnrolment.read of the bytes read, or null when UNAVAILABLE. */
        FleetEnrolment.Er er() {
            return er;
        }

        /** A copy of section 0x0001's payload on ENROLLED, else null. A writer re-emits these bytes. */
        byte[] erPayload() {
            return erPayload == null ? null : erPayload.clone();
        }

        @Override
        public String toString() {
            return "Snapshot(" + anchor.name() + ", " + why.name() + ")";
        }
    }

    private static Snapshot unavailable(Why why) {
        return new Snapshot(Anchor.UNAVAILABLE, why, null, null, null, null);
    }

    /** Reads the block into a Snapshot. Never throws, never NOT_READ. roots are FleetRoots.roots() on a device. */
    static Snapshot read(Block b, byte[][] roots) {
        if (b == null) {
            return unavailable(Why.NO_SERVICE);
        }
        byte[] got;
        try {
            got = b.read();
        } catch (SecurityException e) {
            return unavailable(Why.DENIED);
        } catch (Throwable t) {
            return unavailable(Why.READ_ERROR);
        }
        if (got == null) {
            return unavailable(Why.NULL_READ);
        }
        byte[] raw = got.clone();
        PdbContainer.Result container;
        FleetEnrolment.Er er;
        try {
            container = PdbContainer.decode(raw.clone());
            er = FleetEnrolment.read(raw.clone(), roots);
        } catch (RuntimeException e) {
            return unavailable(Why.READ_ERROR);
        }
        Anchor a = Anchor.NONE;
        byte[] erPayload = null;
        if (er.status() == FleetEnrolment.Status.ENROLLED) {
            a = Anchor.ENROLLED;
            PdbContainer.Section s = container.section(PdbContainer.STYPE_FLEET_ER);
            erPayload = s == null ? null : s.payload();
        } else if (er.status() == FleetEnrolment.Status.RELEASED) {
            a = Anchor.RELEASED;
        }
        return new Snapshot(a, Why.NONE, raw, container, er, erPayload);
    }

    /**
     * Writes payload as section stype, every other section kept byte for byte. Under the class lock: one read, one
     * PdbContainer.replace, exactly one write() and one read-back. Never throws, never retries, never wipe().
     */
    static synchronized WriteStatus writeSection(Block b, int stype, byte[] payload) {
        if (b == null) {
            return WriteStatus.NO_SERVICE;
        }
        byte[] raw;
        try {
            raw = b.read();
        } catch (Throwable t) {
            raw = null;
        }
        if (raw == null) {
            return WriteStatus.UNREADABLE;
        }
        byte[] next;
        try {
            PdbContainer.Section s = new PdbContainer.Section(stype, payload);
            next = PdbContainer.replace(raw.clone(), s);
        } catch (IllegalStateException e) {
            return WriteStatus.REFUSED_DUPLICATE;
        } catch (IllegalArgumentException e) {
            return WriteStatus.REFUSED;
        }
        int n;
        try {
            n = b.write(next.clone());
        } catch (SecurityException e) {
            return WriteStatus.FRP_ACTIVE;
        } catch (Throwable t) {
            return WriteStatus.WRITE_ERROR;
        }
        if (n != PdbContainer.SIZE) {
            return WriteStatus.SHORT_WRITE;
        }
        byte[] back;
        try {
            back = b.read();
        } catch (Throwable t) {
            back = null;
        }
        if (back == null) {
            return WriteStatus.READBACK_ERROR;
        }
        return Arrays.equals(back, next) ? WriteStatus.OK : WriteStatus.MISMATCH;
    }

    /** A log line of fixed tokens: the anchor and the why, never a byte, a length or a name. */
    static String line(Snapshot s) {
        if (s == null) {
            return "fleetstore: anchor=" + Anchor.NOT_READ.name() + " why=" + Why.NONE.name();
        }
        return "fleetstore: anchor=" + s.anchor.name() + " why=" + s.why.name();
    }

    /** A log line of fixed tokens: the write status only, NOT_WRITTEN for null. */
    static String line(WriteStatus w) {
        return "fleetstore: write=" + (w == null ? "NOT_WRITTEN" : w.name());
    }
}
