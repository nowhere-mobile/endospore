package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.util.Locale;
import java.util.regex.Pattern;

/** NWP-20261205-20 (D1-D5: NWP-20261227-28; K1-K4: NWP-20261230-09): PdbProbe under javac, with OwnerSlot and
 *  PdbContainer for the owner KDF check. args[0] is the python3 oracle's TAG_U hex. Exit 0 all pass, 1 a case failed. */
public final class PdbProbeCases {
    private static int failed = 0;

    private static void check(String id, boolean ok, String what) {
        if (ok) {
            System.out.println("ok " + id + " " + what);
        } else {
            System.out.println("FAIL " + id + " " + what);
            failed++;
        }
    }

    private static byte[] b(String s) {
        return s.getBytes(StandardCharsets.US_ASCII);
    }

    private static String hexOf(byte[] v) {
        StringBuilder sb = new StringBuilder();
        for (byte x : v) sb.append(String.format(Locale.ROOT, "%02x", x & 0xff));
        return sb.toString();
    }

    private static void line(String id, String got, String regex) {
        check(id, Pattern.matches(regex, got), "line \"" + got + "\" matches " + regex);
    }

    /** D5: Signature providers that throw SignatureException; their KeyFactory is the JDK's Ed25519 one. */
    public static final class ThrowProvider extends java.security.Provider {
        public ThrowProvider() {
            super("NwpThrowTest", "1", "D5 SignatureException providers");
            for (String alg : new String[] {"NwpThrowFlip", "NwpThrowUpdate"}) {
                putService(new Service(this, "KeyFactory", alg, EdKeyFactory.class.getName(), null, null));
            }
            putService(new Service(this, "Signature", "NwpThrowFlip", ThrowFlip.class.getName(), null, null));
            putService(new Service(this, "Signature", "NwpThrowUpdate", ThrowUpdate.class.getName(), null, null));
        }
    }

    public static final class EdKeyFactory extends java.security.KeyFactorySpi {
        private final java.security.KeyFactory kf;

        public EdKeyFactory() throws java.security.NoSuchAlgorithmException {
            kf = java.security.KeyFactory.getInstance("Ed25519");
        }

        @Override
        protected java.security.PublicKey engineGeneratePublic(java.security.spec.KeySpec spec)
                throws java.security.spec.InvalidKeySpecException {
            return kf.generatePublic(spec);
        }

        @Override
        protected java.security.PrivateKey engineGeneratePrivate(java.security.spec.KeySpec spec)
                throws java.security.spec.InvalidKeySpecException {
            return kf.generatePrivate(spec);
        }

        @Override
        protected <T extends java.security.spec.KeySpec> T engineGetKeySpec(java.security.Key key, Class<T> c)
                throws java.security.spec.InvalidKeySpecException {
            return kf.getKeySpec(key, c);
        }

        @Override
        protected java.security.Key engineTranslateKey(java.security.Key key) throws java.security.InvalidKeyException {
            return kf.translateKey(key);
        }
    }

    /** Verifies the vector's own signature with the JDK's Ed25519; throws SignatureException on any other. */
    public static class ThrowFlip extends java.security.SignatureSpi {
        private java.security.Signature real;

        @Override
        protected void engineInitVerify(java.security.PublicKey key) throws java.security.InvalidKeyException {
            try {
                real = java.security.Signature.getInstance("Ed25519");
            } catch (java.security.NoSuchAlgorithmException e) {
                throw new java.security.InvalidKeyException(e);
            }
            real.initVerify(key);
        }

        @Override
        protected void engineInitSign(java.security.PrivateKey key) throws java.security.InvalidKeyException {
            throw new java.security.InvalidKeyException("verify only");
        }

        @Override
        protected void engineUpdate(byte b) throws java.security.SignatureException {
            real.update(b);
        }

        @Override
        protected void engineUpdate(byte[] b, int off, int len) throws java.security.SignatureException {
            real.update(b, off, len);
        }

        @Override
        protected byte[] engineSign() throws java.security.SignatureException {
            throw new java.security.SignatureException("verify only");
        }

        @Override
        protected boolean engineVerify(byte[] sig) throws java.security.SignatureException {
            if (!java.util.Arrays.equals(sig, PdbProbe.ED25519_SIG)) throw new java.security.SignatureException("D5");
            return real.verify(sig);
        }

        @Override
        @Deprecated
        protected void engineSetParameter(String p, Object v) {
            throw new java.security.InvalidParameterException(p);
        }

        @Override
        @Deprecated
        protected Object engineGetParameter(String p) {
            throw new java.security.InvalidParameterException(p);
        }
    }

    public static final class ThrowUpdate extends ThrowFlip {
        @Override
        protected void engineUpdate(byte[] b, int off, int len) throws java.security.SignatureException {
            throw new java.security.SignatureException("D5 update");
        }
    }

    public static void main(String[] args) {
        // A1/A2: only exactly "1" is debuggable.
        check("A1", PdbProbe.allowed("1"), "allowed(\"1\")");
        for (String s : new String[] {"0", "", null, "true", " 1", "1 ", "01"}) {
            check("A2", !PdbProbe.allowed(s), "allowed(" + (s == null ? "null" : "\"" + s + "\"") + ") is false");
        }

        // O1/O2: only exactly "write" writes.
        check("O1", PdbProbe.wantsWrite("write"), "wantsWrite(\"write\")");
        for (String s : new String[] {null, "", "read", "WRITE", " write", "write "}) {
            check("O2", !PdbProbe.wantsWrite(s), "wantsWrite(" + (s == null ? "null" : "\"" + s + "\"") + ") is false");
        }

        // M1: the marker is fixed, ASCII, and short enough for any partition the design accepts (well under 12 KB).
        check("M1", new String(PdbProbe.MARKER, StandardCharsets.US_ASCII).equals("nowhere-pdb-probe-v1"),
                "MARKER is \"nowhere-pdb-probe-v1\"");

        // R1/R2: marker() is 1 only for exactly the marker.
        check("R1", PdbProbe.marker(b("nowhere-pdb-probe-v1")) == 1, "marker(MARKER copy) = 1");
        check("R2", PdbProbe.marker(null) == 0, "marker(null) = 0");
        check("R2", PdbProbe.marker(new byte[0]) == 0, "marker(empty) = 0");
        check("R2", PdbProbe.marker(b("nowhere-pdb-probe-v")) == 0, "marker(prefix) = 0");
        check("R2", PdbProbe.marker(b("nowhere-pdb-probe-v1x")) == 0, "marker(longer) = 0");

        // W1/W2: the write goes only over an empty block or the marker; never over other data or an unreadable block.
        check("W1", PdbProbe.mayWrite(new byte[0]), "mayWrite(empty)");
        check("W1", PdbProbe.mayWrite(b("nowhere-pdb-probe-v1")), "mayWrite(MARKER copy)");
        check("W2", !PdbProbe.mayWrite(null), "mayWrite(null) is false");
        check("W2", !PdbProbe.mayWrite(new byte[] {0}), "mayWrite(one zero byte) is false");
        check("W2", !PdbProbe.mayWrite(b("enrolment record")), "mayWrite(other data) is false");

        // N1: readLen distinguishes a throw, a null answer and a length.
        check("N1", PdbProbe.readLen(null, true) == PdbProbe.ERR, "readLen(threw) = ERR");
        check("N1", PdbProbe.readLen(null, false) == -1, "readLen(null) = -1");
        check("N1", PdbProbe.readLen(new byte[7], false) == 7, "readLen(7 bytes) = 7");

        // L1: every line is fixed tokens, digits, '-' and "err", in three default locales; no free text gets in.
        Locale saved = Locale.getDefault();
        try {
            for (Locale l : new Locale[] {Locale.ROOT, Locale.forLanguageTag("ar-EG"), Locale.forLanguageTag("hi-IN")}) {
                Locale.setDefault(l);
                line("L1", PdbProbe.readLine(102400, 20, 20, 1, 0),
                        "pdb: svc=1 max=102400 size=20 read=20 marker=1 lock=0");
                line("L1", PdbProbe.readLine(PdbProbe.ERR, PdbProbe.ERR, -1, 0, -1),
                        "pdb: svc=1 max=err size=err read=-1 marker=0 lock=-1");
                line("L1", PdbProbe.writeLine(20, 1), "pdb: write=20 back=1");
                line("L1", PdbProbe.writeLine(PdbProbe.ERR, 0), "pdb: write=err back=0");
                for (String code : new String[] {"ok", "noalg", "nokey", "reject", "forged", "err"}) {
                    line("L1", PdbProbe.ed25519Line(code, "12"), "pdb: ed25519=(ok|noalg|nokey|reject|forged|err) ms=\\d+");
                }
                String[] once = PdbProbe.ed25519Once();
                line("L1", PdbProbe.ed25519Line(once[0], once[1]), "pdb: ed25519=(ok|noalg|nokey|reject|forged|err) ms=\\d+");
            }
        } finally {
            Locale.setDefault(saved);
        }

        // E1: an error line keeps only letters and digits of the class name, at most 40, and never an empty name.
        line("E1", PdbProbe.errLine("read", "SecurityException"), "pdb: read error SecurityException");
        line("E1", PdbProbe.errLine("svc", "Foo$Bar: message /data/x"), "pdb: svc error FooBarmessagedatax");
        line("E1", PdbProbe.errLine("max", null), "pdb: max error Unknown");
        line("E1", PdbProbe.errLine("max", "%%%"), "pdb: max error Unknown");
        String longName = "A".repeat(60);
        check("E1", PdbProbe.errLine("lock", longName).equals("pdb: lock error " + "A".repeat(40)),
                "errLine caps the class name at 40");

        // D1-D4 (NWP-20261227-28, fleet-lock-design section 7 check 10): RFC 8032 section 7.1 TEST 1 verifies, and
        // every failure maps to its fixed code. JDK 15+ has Ed25519, so D1 also proves the vector and its X.509 prefix.
        byte[] pub = PdbProbe.ED25519_PUB.clone();
        byte[] sig = PdbProbe.ED25519_SIG.clone();
        check("D1", "ok".equals(PdbProbe.ed25519Check("Ed25519")),
                "ed25519Check(\"Ed25519\") on the vector is ok, got " + PdbProbe.ed25519Check("Ed25519"));
        check("D1", "ok".equals(PdbProbe.ed25519Check("Ed25519", pub, sig)), "the three-argument form is ok on the vector");
        check("D1", java.util.Arrays.equals(pub, PdbProbe.ED25519_PUB) && java.util.Arrays.equals(sig, PdbProbe.ED25519_SIG),
                "ed25519Check leaves its arguments unchanged");
        check("D2", "noalg".equals(PdbProbe.ed25519Check("NoSuchAlg-x")),
                "ed25519Check(\"NoSuchAlg-x\") is noalg, got " + PdbProbe.ed25519Check("NoSuchAlg-x"));
        byte[] shortKey = java.util.Arrays.copyOf(pub, 31);
        check("D3", "nokey".equals(PdbProbe.ed25519Check("Ed25519", shortKey, sig)),
                "a 31-byte public key is nokey, got " + PdbProbe.ed25519Check("Ed25519", shortKey, sig));
        // Byte 40 is in S and its change keeps S below the group order, so the JDK rejects it without a parse error.
        byte[] bad = sig.clone();
        bad[40] ^= (byte) 0x5a;
        check("D3", "reject".equals(PdbProbe.ed25519Check("Ed25519", pub, bad)),
                "the vector's signature with byte 40 changed is reject, got " + PdbProbe.ed25519Check("Ed25519", pub, bad));
        // D5 (RF-001): a SignatureException from the provider is err, never ok or reject. ThrowProvider's "NwpThrowFlip"
        // verifies the vector and throws on any other signature (the flipped copy); "NwpThrowUpdate" throws in update.
        java.security.Security.addProvider(new ThrowProvider());
        check("D5", "err".equals(PdbProbe.ed25519Check("NwpThrowFlip")),
                "a provider that throws SignatureException on the flipped copy is err, got "
                        + PdbProbe.ed25519Check("NwpThrowFlip"));
        check("D5", "err".equals(PdbProbe.ed25519Check("NwpThrowUpdate")),
                "a provider that throws SignatureException in update is err, got " + PdbProbe.ed25519Check("NwpThrowUpdate"));
        String[] e1 = PdbProbe.ed25519Once();
        String[] e2 = PdbProbe.ed25519Once();
        check("D4", e1.length == 2 && e2.length == 2 && e1[0].equals(e2[0]) && e1[1].equals(e2[1]),
                "ed25519Once() twice gives the same code and ms: " + String.join(",", e1) + " / " + String.join(",", e2));
        check("D4", e1[1].matches("[0-9]+"), "ed25519Once()'s ms is all digits: \"" + e1[1] + "\"");
        check("D4", "ok".equals(e1[0]), "ed25519Once()'s code is ok on this JDK, got " + e1[0]);
        e1[0] = "forged";
        check("D4", "ok".equals(PdbProbe.ed25519Once()[0]), "a caller cannot change the cached code");

        // K1: the python3 oracle (built by the suite from docs/owner-identity-spec.md section 2.2) is KDF_EXPECTED, and
        // kdfCheck at the candidate count is ok.
        String oracle = args.length > 0 ? args[0] : "";
        check("K1", oracle.matches("[0-9a-f]{64}") && oracle.equals(hexOf(PdbProbe.KDF_EXPECTED)),
                "the python3 oracle \"" + oracle + "\" equals KDF_EXPECTED " + hexOf(PdbProbe.KDF_EXPECTED));
        check("K1", "ok".equals(PdbProbe.kdfCheck(PdbProbe.KDF_ITERS_CANDIDATE, PdbProbe.KDF_EXPECTED)),
                "kdfCheck(KDF_ITERS_CANDIDATE, KDF_EXPECTED) is ok");

        // K2: one iteration fewer, one changed expected byte and a count of 0.
        check("K2", "mismatch".equals(PdbProbe.kdfCheck(599999, PdbProbe.KDF_EXPECTED)),
                "kdfCheck(599999) is mismatch, got " + PdbProbe.kdfCheck(599999, PdbProbe.KDF_EXPECTED));
        byte[] other = PdbProbe.KDF_EXPECTED.clone();
        other[31] ^= 1;
        check("K2", "mismatch".equals(PdbProbe.kdfCheck(600000, other)), "kdfCheck(600000, a changed byte) is mismatch");
        check("K2", "err".equals(PdbProbe.kdfCheck(0, PdbProbe.KDF_EXPECTED)), "kdfCheck(0) is err");

        // K3: computed once per process; the caller gets a copy.
        String[] k1 = PdbProbe.kdfOnce();
        String[] k2 = PdbProbe.kdfOnce();
        check("K3", k1.length == 2 && k2.length == 2 && k1[0].equals(k2[0]) && k1[1].equals(k2[1]),
                "kdfOnce() twice gives the same code and ms: " + String.join(",", k1) + " / " + String.join(",", k2));
        check("K3", k1[1].matches("[0-9]+"), "kdfOnce()'s ms is all digits: \"" + k1[1] + "\"");
        check("K3", "ok".equals(k1[0]), "kdfOnce()'s code is ok on this JDK, got " + k1[0]);
        System.out.println("info K3 owner_kdf=" + k1[0] + " owner_kdf_ms=" + k1[1] + " on this JDK (not a device)");
        k1[0] = "mismatch";
        k1[1] = "x";
        String[] k3 = PdbProbe.kdfOnce();
        check("K3", "ok".equals(k3[0]) && k3[1].equals(k2[1]), "a caller cannot change the cached code or ms");

        // K4: the candidate is the spec's 600,000 and inside the record's ceiling.
        check("K4", PdbProbe.KDF_ITERS_CANDIDATE == 600000, "KDF_ITERS_CANDIDATE is 600000, got " + PdbProbe.KDF_ITERS_CANDIDATE);
        check("K4", PdbProbe.KDF_ITERS_CANDIDATE <= OwnerSlot.MAX_KDF_ITERS, "KDF_ITERS_CANDIDATE <= OwnerSlot.MAX_KDF_ITERS");

        if (failed > 0) {
            System.out.println("PdbProbeCases: " + failed + " FAILED");
            System.exit(1);
        }
        System.out.println("PdbProbeCases: all passed");
    }
}
