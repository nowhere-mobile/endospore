package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.util.Locale;
import java.util.regex.Pattern;

/** NWP-20261205-20: PdbProbe under javac, alone. Exit 0 all pass, 1 a case failed. */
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

    private static void line(String id, String got, String regex) {
        check(id, Pattern.matches(regex, got), "line \"" + got + "\" matches " + regex);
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

        // K1: the marker is fixed, ASCII, and short enough for any partition the design accepts (well under 12 KB).
        check("K1", new String(PdbProbe.MARKER, StandardCharsets.US_ASCII).equals("nowhere-pdb-probe-v1"),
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

        if (failed > 0) {
            System.out.println("PdbProbeCases: " + failed + " FAILED");
            System.exit(1);
        }
        System.out.println("PdbProbeCases: all passed");
    }
}
