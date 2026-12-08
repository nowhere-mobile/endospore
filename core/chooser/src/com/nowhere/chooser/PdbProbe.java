package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Locale;

/**
 * NWP-20261205-20: the pure half of the debug-only persistent-data-block probe, for docs/fleet-lock-design.md section 7
 * check 7 (and the marker that check 4 looks for) and the backlog section G row "The persistent data block has never
 * been proven readable + writable from the chooser".
 *
 * WHAT IT ANSWERS. Whether `getSystemService(PersistentDataBlockManager.class)` is non-null in the chooser and whether
 * read() and write() round-trip there. The design warns that a denied service find fails SILENTLY with null and no avc,
 * so every step is logged, a null included. It also reads the block's maximum and current sizes and the bootloader's
 * flash-lock state (check 8).
 *
 * WHY DEBUG-ONLY. write() replaces the whole data block, which is where the fleet enrolment record will live. A verb that
 * writes it must not exist on a user build: PdbProbeReceiver refuses unless ro.debuggable is exactly "1" (allowed
 * below), and it is not exported and has no intent-filter, so only root or the chooser itself can reach it.
 *
 * WHAT IT WRITES. Only MARKER, and only over an empty block or over MARKER itself (mayWrite): the probe never overwrites
 * anything else. After a later `fastboot flashing unlock` and reflash, a read showing marker=1 is check 4's answer.
 *
 * WHAT IT LOGS. Sizes, lengths and codes through the fixed line builders below. Never the block's bytes. An exception is
 * logged by its simple class name, never by its message.
 *
 * THE RUN (a human, on a userdebug Endospore phone carrying this image):
 *   1. `adb root`
 *   2. `adb shell am broadcast --user 0 -n com.nowhere.chooser/.PdbProbeReceiver` (read only), then
 *      `adb shell am broadcast --user 0 -n com.nowhere.chooser/.PdbProbeReceiver --es op write`
 *   3. `adb logcat -d -s NowherePdbProbe` and `adb logcat -d -b all | grep -i 'avc.*persistent_data_block'`
 *
 * Pure: java.* only, so tests/pdb-probe/PdbProbeCases.java compiles it alone under javac.
 */
final class PdbProbe {

    private PdbProbe() {}

    static final String TAG = "NowherePdbProbe";

    static final String REFUSED = "pdb: refused (ro.debuggable is not 1)";
    static final String BUSY = "pdb: busy";
    static final String NO_SERVICE = "pdb: svc=0";
    static final String SKIPPED = "pdb: write skipped (the block holds other data)";

    /** Stands for a value whose call threw; its errLine names the step and the class. */
    static final long ERR = Long.MIN_VALUE;

    /** The only bytes the probe ever writes. Fixed, so check 4 can recognise it after an unlock and reflash. */
    static final byte[] MARKER = "nowhere-pdb-probe-v1".getBytes(StandardCharsets.US_ASCII);

    /** True only for exactly "1". A denied or empty read is "0" (the receiver's default): fail closed. */
    static boolean allowed(String debuggable) {
        return "1".equals(debuggable);
    }

    /** The op extra: exactly "write" writes; anything else, null included, only reads. */
    static boolean wantsWrite(String op) {
        return "write".equals(op);
    }

    /** 1 when the data is exactly MARKER, else 0 (null too). */
    static int marker(byte[] data) {
        return data != null && Arrays.equals(data, MARKER) ? 1 : 0;
    }

    /** The write may go only over an empty block or over MARKER itself. An unreadable block (null) is never written. */
    static boolean mayWrite(byte[] current) {
        return current != null && (current.length == 0 || Arrays.equals(current, MARKER));
    }

    /** The read's length: the array's, -1 for a null answer, ERR when the call threw. */
    static long readLen(byte[] data, boolean threw) {
        if (threw) return ERR;
        return data == null ? -1 : data.length;
    }

    static String readLine(long max, long size, long read, int marker, long lock) {
        return String.format(Locale.ROOT, "pdb: svc=1 max=%s size=%s read=%s marker=%d lock=%s",
                num(max), num(size), num(read), marker, num(lock));
    }

    static String writeLine(long wrote, int back) {
        return String.format(Locale.ROOT, "pdb: write=%s back=%d", num(wrote), back);
    }

    /** step is one of the receiver's fixed words; cls keeps only [A-Za-z0-9], at most 40 characters. */
    static String errLine(String step, String cls) {
        String c = cls == null ? "" : cls.replaceAll("[^A-Za-z0-9]", "");
        if (c.length() > 40) c = c.substring(0, 40);
        if (c.isEmpty()) c = "Unknown";
        return "pdb: " + step + " error " + c;
    }

    private static String num(long v) {
        return v == ERR ? "err" : Long.toString(v);
    }
}
