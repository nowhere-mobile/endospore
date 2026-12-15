package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.InvalidKeyException;
import java.security.KeyFactory;
import java.security.NoSuchAlgorithmException;
import java.security.PublicKey;
import java.security.Signature;
import java.security.SignatureException;
import java.security.spec.InvalidKeySpecException;
import java.security.spec.X509EncodedKeySpec;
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
 * THE ED25519 CHECK (NWP-20261227-28, docs/fleet-lock-design.md section 7 check 10; section 2.5 makes an unavailable
 * Ed25519 a blocker to resolve on the build, not a graceful fallback). ed25519Check verifies RFC 8032 section 7.1
 * TEST 1 (a published vector: its public key, an empty message and its signature) and then a copy of that signature
 * with bit 0 of byte 0 flipped. This part reads no block, verifies a published vector and writes nothing, so it runs
 * on every build, user builds included: check 10 is about the release image, where the probe verb refuses. Every gate
 * issue report carries its fixed code and its time (ChooserActivity.gateReportJson, fleet_ed25519 and
 * fleet_ed25519_ms), and the debug-only verb logs the same line first. The codes: ok (the vector verifies and the
 * flipped copy does not), noalg (no KeyFactory or Signature for the algorithm), nokey (the key does not decode or
 * initialise), reject (the vector fails), forged (the flipped copy verifies), err (anything else). Never a provider
 * name, a message or a byte.
 *
 * THE OWNER KDF CHECK (NWP-20261230-09, docs/owner-claim-spec.md section 8 check L4: PBKDF2-HMAC-SHA256 at the
 * candidate iteration count must take at most 1.5 s on lynx and stallion before arming freezes KDF_ITERS into every
 * record forever). kdfCheck runs OwnerSlot.tagU (docs/owner-identity-spec.md section 2.2) over fixed PUBLIC inputs at
 * KDF_ITERS_CANDIDATE and compares the tag with KDF_EXPECTED, a known answer pinned from a python3 computation of
 * the spec. Like the Ed25519 check it reads no block and writes nothing, so it runs on every build, user builds
 * included. Every gate issue report carries its fixed code and its time (ChooserActivity.gateReportJson, owner_kdf and
 * owner_kdf_ms), computed once per process. The codes: ok (the tag equals the known answer), mismatch (it does not),
 * noalg (no HmacSHA256), err (anything else). Never a byte and never a secret: the code, salt and DPUB are public
 * constants, not any unit's reset code or slot.
 *
 * Pure: java.* and javax.crypto only, so tests/pdb-probe/PdbProbeCases.java compiles it under javac with only
 * OwnerSlot.java and PdbContainer.java beside it.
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

    /** RFC 8032 section 7.1 TEST 1: the public key and the signature of the empty message. */
    static final byte[] ED25519_PUB = hex("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a");
    static final byte[] ED25519_SIG = hex("e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b");

    /** The X.509 SubjectPublicKeyInfo prefix for a raw 32-byte Ed25519 key (OID 1.3.101.112). */
    private static final byte[] ED25519_X509 = hex("302a300506032b6570032100");

    /** check 10 on the vector: one of ok, noalg, nokey, reject, forged, err. */
    static String ed25519Check(String alg) {
        return ed25519Check(alg, ED25519_PUB, ED25519_SIG);
    }

    /** ok only when sig verifies over the empty message under pub AND a copy with bit 0 of byte 0 flipped does not.
     *  Neither argument is changed. */
    static String ed25519Check(String alg, byte[] pub, byte[] sig) {
        try {
            KeyFactory kf = KeyFactory.getInstance(alg);
            if (pub == null || pub.length != 32) throw new InvalidKeySpecException("Ed25519 public key length");
            byte[] der = Arrays.copyOf(ED25519_X509, ED25519_X509.length + pub.length);
            System.arraycopy(pub, 0, der, ED25519_X509.length, pub.length);
            PublicKey key = kf.generatePublic(new X509EncodedKeySpec(der));
            if (!ed25519Verify(alg, key, sig)) return "reject";
            byte[] flipped = sig.clone();
            flipped[0] ^= 1;
            if (ed25519Verify(alg, key, flipped)) return "forged";
            return "ok";
        } catch (NoSuchAlgorithmException e) {
            return "noalg";
        } catch (InvalidKeySpecException | InvalidKeyException e) {
            return "nokey";
        } catch (Throwable e) {
            return "err";
        }
    }

    /** A SignatureException is not a "does not verify": it reaches ed25519Check's err, so a provider that throws on
     *  the flipped copy can never read as ok. */
    private static boolean ed25519Verify(String alg, PublicKey key, byte[] sig)
            throws NoSuchAlgorithmException, InvalidKeyException, SignatureException {
        Signature s = Signature.getInstance(alg);
        s.initVerify(key);
        s.update(new byte[0]);
        return s.verify(sig);
    }

    private static String[] ed25519;

    /** {code, ms}: ed25519Check("Ed25519") computed once per process; ms is its time in whole milliseconds. */
    static synchronized String[] ed25519Once() {
        if (ed25519 == null) {
            long t0 = System.nanoTime();
            String code = ed25519Check("Ed25519");
            long ms = Math.max(0L, (System.nanoTime() - t0) / 1_000_000L);
            ed25519 = new String[] {code, Long.toString(ms)};
        }
        return ed25519.clone();
    }

    static String ed25519Line(String code, String ms) {
        return String.format(Locale.ROOT, "pdb: ed25519=%s ms=%s", code, ms);
    }

    /** The iteration count L4 measures: docs/owner-claim-spec.md section 3.1, "Target 600 000 iterations". */
    static final int KDF_ITERS_CANDIDATE = 600000;

    /** Fixed public inputs. They are no unit's reset code, salt or key. */
    static final byte[] KDF_CODE = "0123456789ABCDEF".getBytes(StandardCharsets.US_ASCII);
    static final byte[] KDF_SALT = hex("000102030405060708090a0b0c0d0e0f");
    static final byte[] KDF_DPUB = hex("101112131415161718191a1b1c1d1e1f");

    /** TAG_U of KDF_CODE, KDF_SALT and KDF_DPUB at 600,000 iterations, computed with python3 hashlib.pbkdf2_hmac and
     *  hmac from docs/owner-identity-spec.md section 2.2, never from this Java. */
    static final byte[] KDF_EXPECTED = hex("aeca2305d6fb0dbdf572183b28ae9ae4081e7f9ab7c2d290e275ff4705fab648");

    /** ok when OwnerSlot.tagU over the fixed inputs at iters equals expected, mismatch when it does not, noalg when the
     *  platform has no HmacSHA256, err for anything else. */
    static String kdfCheck(int iters, byte[] expected) {
        try {
            byte[] tag = OwnerSlot.tagU(KDF_CODE.clone(), KDF_SALT.clone(), iters, KDF_DPUB.clone());
            return Arrays.equals(tag, expected) ? "ok" : "mismatch";
        } catch (IllegalStateException e) {
            return "noalg";
        } catch (Throwable e) {
            return "err";
        }
    }

    private static String[] kdf;

    /** {code, ms}: kdfCheck(KDF_ITERS_CANDIDATE, KDF_EXPECTED) computed once per process; ms is its time in whole
     *  milliseconds. Callers run it off the UI thread. */
    static synchronized String[] kdfOnce() {
        if (kdf == null) {
            long t0 = System.nanoTime();
            String code = kdfCheck(KDF_ITERS_CANDIDATE, KDF_EXPECTED);
            long ms = Math.max(0L, (System.nanoTime() - t0) / 1_000_000L);
            kdf = new String[] {code, Long.toString(ms)};
        }
        return kdf.clone();
    }

    private static byte[] hex(String h) {
        byte[] out = new byte[h.length() / 2];
        for (int i = 0; i < out.length; i++) {
            out[i] = (byte) Integer.parseInt(h.substring(2 * i, 2 * i + 2), 16);
        }
        return out;
    }

    private static String num(long v) {
        return v == ERR ? "err" : Long.toString(v);
    }
}
