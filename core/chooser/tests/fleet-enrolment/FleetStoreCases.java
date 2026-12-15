package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * NWP-20261230-13: FleetStore's read and write paths, S1 to S11, through an in-memory Block. The signed ER fixtures
 * are FleetEnrolmentCases' (RFC 8032 section 7.1 test keys). Run by test-fleet-enrolment-java.sh after
 * FleetEnrolmentCases.
 */
public final class FleetStoreCases {

    static int fails;

    static void check(String what, boolean cond) {
        if (cond) {
            System.out.println("ok " + what);
        } else {
            fails++;
            System.out.println("FAIL " + what);
        }
    }

    /** An in-memory block with programmable throws, a write() counter and an optional byte flip on store. */
    static class Fake implements FleetStore.Block {
        byte[] stored;
        RuntimeException readThrows;      // every read() throws this
        boolean readNull;                 // every read() returns null
        int readsOk = Integer.MAX_VALUE;  // reads before the ones after it throw readLater
        RuntimeException readLater;
        RuntimeException writeThrows;
        Integer writeReturns;             // null: the length written
        boolean flipOnStore;
        final AtomicInteger reads = new AtomicInteger();
        final AtomicInteger writes = new AtomicInteger();

        Fake(byte[] stored) {
            this.stored = stored;
        }

        @Override
        public byte[] read() {
            int n = reads.incrementAndGet();
            if (readThrows != null) {
                throw readThrows;
            }
            if (n > readsOk) {
                if (readLater != null) {
                    throw readLater;
                }
                return null;
            }
            if (readNull) {
                return null;
            }
            synchronized (this) {
                return stored == null ? null : stored.clone();
            }
        }

        @Override
        public int write(byte[] data) {
            writes.incrementAndGet();
            if (writeThrows != null) {
                throw writeThrows;
            }
            byte[] d = data.clone();
            if (flipOnStore) {
                d[100] ^= 0x01;
            }
            synchronized (this) {
                stored = d;
            }
            return writeReturns == null ? data.length : writeReturns;
        }
    }

    static final byte[][] ROOTS = FleetEnrolmentCases.ROOTS;

    static byte[] owner() {
        byte[] o = new byte[82];
        o[0] = 1;
        o[40] = 0x5C;
        o[81] = 0x33;
        return o;
    }

    static byte[] pdb(PdbContainer.Section... ss) {
        List<PdbContainer.Section> l = new ArrayList<PdbContainer.Section>(Arrays.asList(ss));
        return PdbContainer.encode(l);
    }

    static PdbContainer.Section sec(int type, byte[] p) {
        return new PdbContainer.Section(type, p);
    }

    static boolean unavailable(FleetStore.Snapshot s, FleetStore.Why why) {
        return s.anchor() == FleetStore.Anchor.UNAVAILABLE && s.why() == why && s.raw() == null
                && s.container() == null && s.er() == null && s.erPayload() == null;
    }

    public static void main(String[] args) throws Exception {
        s1();
        s2();
        s3();
        s4();
        s5();
        s6();
        s7();
        s8();
        s9();
        s10();
        s11();
        if (fails > 0) {
            System.out.println("FleetStoreCases: " + fails + " FAILED");
            System.exit(1);
        }
        System.out.println("FleetStoreCases: all pass");
    }

    static void s1() {
        check("S1 read(null block) -> UNAVAILABLE/NO_SERVICE",
                unavailable(FleetStore.read(null, ROOTS), FleetStore.Why.NO_SERVICE));
        check("S1 writeSection(null block) -> NO_SERVICE",
                FleetStore.writeSection(null, PdbContainer.STYPE_FLEET_ER, new byte[] {2, 0, 0, 0})
                        == FleetStore.WriteStatus.NO_SERVICE);
    }

    static void s2() {
        Fake f = new Fake(new byte[1024]);
        f.readThrows = new SecurityException("denied");
        check("S2 read throws SecurityException -> UNAVAILABLE/DENIED, never NONE",
                unavailable(FleetStore.read(f, ROOTS), FleetStore.Why.DENIED));
        f.readThrows = new RuntimeException("io");
        check("S2 read throws RuntimeException -> UNAVAILABLE/READ_ERROR",
                unavailable(FleetStore.read(f, ROOTS), FleetStore.Why.READ_ERROR));
        f.readThrows = null;
        f.readNull = true;
        check("S2 read returns null -> UNAVAILABLE/NULL_READ",
                unavailable(FleetStore.read(f, ROOTS), FleetStore.Why.NULL_READ));
    }

    static void none(String what, byte[] raw) {
        FleetStore.Snapshot s = FleetStore.read(new Fake(raw), ROOTS);
        check("S3 " + what + " -> NONE (got " + s + ")", s.anchor() == FleetStore.Anchor.NONE
                && s.why() == FleetStore.Why.NONE && s.erPayload() == null && s.raw() != null && s.er() != null);
    }

    static void s3() {
        none("byte[0]", new byte[0]);
        none("1024 zeros", new byte[1024]);
        none("a container with only 0x0004", pdb(sec(PdbContainer.STYPE_OWNER_SLOT, owner())));
        FleetEnrolmentCases.Fx bad = new FleetEnrolmentCases.Fx();
        bad.flipSig = true;
        none("a BAD_SIG ER", pdb(sec(PdbContainer.STYPE_FLEET_ER, bad.build())));
        byte[] p = new FleetEnrolmentCases.Fx().build();
        FleetStore.Snapshot e = FleetStore.read(new Fake(pdb(sec(PdbContainer.STYPE_FLEET_ER, p),
                sec(PdbContainer.STYPE_OWNER_SLOT, owner()))), ROOTS);
        check("S3 the ENROLLED fixture in a container -> ENROLLED/NONE", e.anchor() == FleetStore.Anchor.ENROLLED
                && e.why() == FleetStore.Why.NONE && e.er().status() == FleetEnrolment.Status.ENROLLED);
        check("S3 erPayload() equals the fixture", Arrays.equals(e.erPayload(), p));
        check("S3 container() is the decoded block", e.container() != null && e.container().ok()
                && e.container().section(PdbContainer.STYPE_OWNER_SLOT) != null);
        FleetStore.Snapshot r = FleetStore.read(new Fake(pdb(sec(PdbContainer.STYPE_FLEET_ER,
                FleetEnrolment.releasedPayload()))), ROOTS);
        check("S3 the released form -> RELEASED (got " + r + ")", r.anchor() == FleetStore.Anchor.RELEASED
                && r.why() == FleetStore.Why.NONE && r.erPayload() == null);
    }

    static void s4() {
        byte[] p = new FleetEnrolmentCases.Fx().build();
        Fake f = new Fake(new byte[0]);
        check("S4 0x0001 onto an empty block -> OK",
                FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, p) == FleetStore.WriteStatus.OK);
        check("S4 exactly one write()", f.writes.get() == 1);
        check("S4 the block is exactly 1024 bytes", f.stored.length == PdbContainer.SIZE);
        FleetStore.Snapshot s = FleetStore.read(f, ROOTS);
        check("S4 the block reads ENROLLED", s.anchor() == FleetStore.Anchor.ENROLLED && Arrays.equals(s.erPayload(), p));
        byte[] o = owner();
        byte[] unknown = {0x07, 0x08, 0x09};
        Fake g = new Fake(pdb(sec(PdbContainer.STYPE_OWNER_SLOT, o), sec(0x0009, unknown)));
        check("S4 0x0001 onto a block holding 0x0004 -> OK",
                FleetStore.writeSection(g, PdbContainer.STYPE_FLEET_ER, p) == FleetStore.WriteStatus.OK);
        PdbContainer.Result d = PdbContainer.decode(g.stored);
        PdbContainer.Section os = d.section(PdbContainer.STYPE_OWNER_SLOT);
        check("S4 the 0x0004 payload is byte-identical afterwards", os != null && Arrays.equals(os.payload(), o));
        PdbContainer.Section us = d.section(0x0009);
        check("S4 an unknown section is byte-identical afterwards", us != null && Arrays.equals(us.payload(), unknown));
        check("S4 and the block reads ENROLLED", FleetStore.read(g, ROOTS).anchor() == FleetStore.Anchor.ENROLLED);
    }

    static void s5() {
        byte[] p = FleetEnrolmentCases.tailFx(0x00, FleetEnrolmentCases.SEQ_FLOOR, FleetEnrolmentCases.WRITES).build();
        Fake f = new Fake(pdb(sec(PdbContainer.STYPE_FLEET_ER, p), sec(PdbContainer.STYPE_OWNER_SLOT, owner())));
        FleetStore.Snapshot s = FleetStore.read(f, ROOTS);
        boolean enrolled = s.anchor() == FleetStore.Anchor.ENROLLED;
        check("S5 the ER is ENROLLED and not blocked", enrolled && !s.er().blocked());
        byte[] q = enrolled ? FleetTail.setLatch(s.erPayload(), s.er()) : null;
        check("S5 setLatch -> a payload", q != null);
        check("S5 the latch through writeSection -> OK", q != null
                && FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, q) == FleetStore.WriteStatus.OK);
        FleetStore.Snapshot after = FleetStore.read(f, ROOTS);
        check("S5 a fresh read() gives blocked() true", after.anchor() == FleetStore.Anchor.ENROLLED
                && after.er().blocked());
    }

    static void s6() {
        byte[] p = new FleetEnrolmentCases.Fx().build();
        byte[] start = pdb(sec(PdbContainer.STYPE_OWNER_SLOT, owner()));
        Fake f = new Fake(start.clone());
        f.writeThrows = new SecurityException("frp");
        check("S6 write throws SecurityException -> FRP_ACTIVE",
                FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, p) == FleetStore.WriteStatus.FRP_ACTIVE);
        check("S6 FRP_ACTIVE: the block is unchanged", Arrays.equals(f.stored, start) && f.writes.get() == 1);
        f = new Fake(start.clone());
        f.writeThrows = new IllegalStateException("io");
        check("S6 write throws IllegalStateException -> WRITE_ERROR, not FRP_ACTIVE",
                FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, p) == FleetStore.WriteStatus.WRITE_ERROR);
        for (int n : new int[] {20, 0, -1, 1023, 1025}) {
            f = new Fake(start.clone());
            f.writeReturns = n;
            check("S6 write returns " + n + " -> SHORT_WRITE",
                    FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, p) == FleetStore.WriteStatus.SHORT_WRITE);
        }
        f = new Fake(start.clone());
        f.flipOnStore = true;
        check("S6 a flipped stored byte -> MISMATCH",
                FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, p) == FleetStore.WriteStatus.MISMATCH);
        f = new Fake(start.clone());
        f.readsOk = 1;
        f.readLater = new RuntimeException("readback");
        check("S6 a read-back throw -> READBACK_ERROR",
                FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, p) == FleetStore.WriteStatus.READBACK_ERROR);
        f = new Fake(start.clone());
        f.readsOk = 1;
        check("S6 a null read-back -> READBACK_ERROR",
                FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, p) == FleetStore.WriteStatus.READBACK_ERROR);
        check("S6 each failure made exactly one write()", f.writes.get() == 1);
    }

    static void s7() {
        byte[] p = new FleetEnrolmentCases.Fx().build();
        Fake f = new Fake(new byte[1024]);
        f.readThrows = new SecurityException("denied");
        check("S7 a pre-read that throws -> UNREADABLE",
                FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, p) == FleetStore.WriteStatus.UNREADABLE);
        check("S7 ... and zero write() calls", f.writes.get() == 0);
        f = new Fake(new byte[1024]);
        f.readNull = true;
        check("S7 a pre-read that returns null -> UNREADABLE",
                FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, p) == FleetStore.WriteStatus.UNREADABLE);
        check("S7 ... and zero write() calls", f.writes.get() == 0);
    }

    /** A valid container that carries 0x0004 twice: encode() refuses that, so its section table is patched. */
    static byte[] duplicate() {
        byte[] a = pdb(sec(PdbContainer.STYPE_OWNER_SLOT, owner()), sec(0x0006, owner()));
        // The second section header sits after the first one's 82-byte payload and 2-byte pad.
        int off = PdbContainer.HEADER + PdbContainer.SECTION_HEADER + 84;
        a[off] = 0x00;
        a[off + 1] = 0x04;
        int totlen = ((a[6] & 0xFF) << 8) | (a[7] & 0xFF);
        try {
            java.security.MessageDigest md = java.security.MessageDigest.getInstance("SHA-256");
            md.update(PdbContainer.CHK_LABEL.getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            md.update(a, 0, totlen - PdbContainer.CHK_LEN);
            System.arraycopy(md.digest(), 0, a, totlen - PdbContainer.CHK_LEN, PdbContainer.CHK_LEN);
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
        return a;
    }

    static void s8() {
        byte[] p = new FleetEnrolmentCases.Fx().build();
        byte[] dup = duplicate();
        check("S8 the fixture decodes as DUPLICATE_TYPE",
                PdbContainer.decode(dup).status() == PdbContainer.Status.DUPLICATE_TYPE);
        Fake f = new Fake(dup);
        check("S8 a block with a duplicate type -> REFUSED_DUPLICATE",
                FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, p)
                        == FleetStore.WriteStatus.REFUSED_DUPLICATE && f.writes.get() == 0);
        f = new Fake(new byte[1024]);
        check("S8 type 0x0002 -> REFUSED, zero writes",
                FleetStore.writeSection(f, 0x0002, p) == FleetStore.WriteStatus.REFUSED && f.writes.get() == 0);
        check("S8 type 0x0003 -> REFUSED, zero writes",
                FleetStore.writeSection(f, 0x0003, p) == FleetStore.WriteStatus.REFUSED && f.writes.get() == 0);
        check("S8 a 1100-byte payload -> REFUSED, zero writes",
                FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, new byte[1100])
                        == FleetStore.WriteStatus.REFUSED && f.writes.get() == 0);
        check("S8 a null payload -> REFUSED, zero writes",
                FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, null)
                        == FleetStore.WriteStatus.REFUSED && f.writes.get() == 0);
        check("S8 type 0 -> REFUSED, zero writes",
                FleetStore.writeSection(f, 0, p) == FleetStore.WriteStatus.REFUSED && f.writes.get() == 0);
    }

    /**
     * The FIRST read() takes its copy of the block, then waits up to 500 ms for a second read() to start. Without the
     * class lock, B's pre-read is that second read, both start from the same old block, and one section is lost.
     */
    static final class Racy extends Fake {
        final CountDownLatch firstStarted = new CountDownLatch(1);
        final CountDownLatch secondStarted = new CountDownLatch(1);

        Racy(byte[] stored) {
            super(stored);
        }

        @Override
        public byte[] read() {
            int n = reads.incrementAndGet();
            byte[] copy;
            synchronized (this) {
                copy = stored.clone();
            }
            if (n == 1) {
                firstStarted.countDown();
                try {
                    secondStarted.await(500, TimeUnit.MILLISECONDS);
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                }
            } else if (n == 2) {
                secondStarted.countDown();
            }
            return copy;
        }
    }

    static void s9() throws InterruptedException {
        final byte[] p = new FleetEnrolmentCases.Fx().build();
        final byte[] o = owner();
        final Racy f = new Racy(new byte[1024]);
        final FleetStore.WriteStatus[] got = new FleetStore.WriteStatus[2];
        Thread a = new Thread(() -> got[0] = FleetStore.writeSection(f, PdbContainer.STYPE_FLEET_ER, p));
        Thread b = new Thread(() -> {
            try {
                f.firstStarted.await(2, TimeUnit.SECONDS);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
            got[1] = FleetStore.writeSection(f, PdbContainer.STYPE_OWNER_SLOT, o);
        });
        a.start();
        b.start();
        a.join(5000);
        b.join(5000);
        check("S9 both writers finished", !a.isAlive() && !b.isAlive());
        PdbContainer.Result d = PdbContainer.decode(f.stored);
        PdbContainer.Section er = d.section(PdbContainer.STYPE_FLEET_ER);
        PdbContainer.Section os = d.section(PdbContainer.STYPE_OWNER_SLOT);
        check("S9 no lost update: both 0x0001 and 0x0004 are present at the end",
                er != null && Arrays.equals(er.payload(), p) && os != null && Arrays.equals(os.payload(), o));
        check("S9 both writes -> OK", got[0] == FleetStore.WriteStatus.OK && got[1] == FleetStore.WriteStatus.OK);
    }

    static void s10() {
        byte[] p = new FleetEnrolmentCases.Fx().build();
        byte[] block = pdb(sec(PdbContainer.STYPE_FLEET_ER, p));
        Fake f = new Fake(block.clone());
        FleetStore.Snapshot s = FleetStore.read(f, ROOTS);
        f.stored[0] ^= 0x7F;
        check("S10 the Snapshot does not alias the bytes the Block returned", Arrays.equals(s.raw(), block));
        byte[] r = s.raw();
        r[0] ^= 0x7F;
        check("S10 raw() is a copy", Arrays.equals(s.raw(), block) && s.raw() != s.raw());
        byte[] e = s.erPayload();
        e[0] ^= 0x7F;
        check("S10 erPayload() is a copy", Arrays.equals(s.erPayload(), p) && s.erPayload() != s.erPayload());
    }

    static final String LINE = "^fleetstore: [a-z]+=[A-Z_]+( [a-z]+=[A-Z_]+)?$";

    static void s11() {
        Locale was = Locale.getDefault();
        try {
            for (Locale l : new Locale[] {Locale.forLanguageTag("tr-TR"), Locale.GERMANY, Locale.forLanguageTag("ar-EG")}) {
                Locale.setDefault(l);
                List<String> lines = new ArrayList<String>();
                lines.add(FleetStore.line((FleetStore.Snapshot) null));
                lines.add(FleetStore.line((FleetStore.WriteStatus) null));
                lines.add(FleetStore.line(FleetStore.read(null, ROOTS)));
                Fake f = new Fake(new byte[1024]);
                lines.add(FleetStore.line(FleetStore.read(f, ROOTS)));
                f.readThrows = new SecurityException("a name");
                lines.add(FleetStore.line(FleetStore.read(f, ROOTS)));
                f.readThrows = new RuntimeException("a name");
                lines.add(FleetStore.line(FleetStore.read(f, ROOTS)));
                f.readThrows = null;
                f.readNull = true;
                lines.add(FleetStore.line(FleetStore.read(f, ROOTS)));
                lines.add(FleetStore.line(FleetStore.read(new Fake(pdb(sec(PdbContainer.STYPE_FLEET_ER,
                        new FleetEnrolmentCases.Fx().build()))), ROOTS)));
                lines.add(FleetStore.line(FleetStore.read(new Fake(pdb(sec(PdbContainer.STYPE_FLEET_ER,
                        FleetEnrolment.releasedPayload()))), ROOTS)));
                for (FleetStore.WriteStatus w : FleetStore.WriteStatus.values()) {
                    lines.add(FleetStore.line(w));
                }
                boolean all = true;
                for (String s : lines) {
                    if (!s.matches(LINE)) {
                        all = false;
                        System.out.println("  bad line: " + s);
                    }
                }
                check("S11 every line() matches the fixed-token pattern in " + l.toLanguageTag(), all);
            }
            check("S11 the ENROLLED line is exact", FleetStore.line(FleetStore.read(new Fake(pdb(
                    sec(PdbContainer.STYPE_FLEET_ER, new FleetEnrolmentCases.Fx().build()))), ROOTS))
                    .equals("fleetstore: anchor=ENROLLED why=NONE"));
            check("S11 the FRP_ACTIVE line is exact",
                    FleetStore.line(FleetStore.WriteStatus.FRP_ACTIVE).equals("fleetstore: write=FRP_ACTIVE"));
            Fake d = new Fake(new byte[1024]);
            d.readThrows = new SecurityException("a name");
            check("S11 toString() prints the anchor and the why only",
                    FleetStore.read(d, ROOTS).toString().equals("Snapshot(UNAVAILABLE, DENIED)"));
        } finally {
            Locale.setDefault(was);
        }
    }
}
