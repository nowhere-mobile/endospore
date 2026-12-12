package com.nowhere.chooser;

/** NWP-20261114-28: the cases for DeviceName, run by core/vendor-common/bin/test-device-name-java.sh. */
public final class DeviceNameCases {
    private static int fails = 0;

    private static void eq(String name, String got, String want) {
        if (want.equals(got)) System.out.println("  ok   " + name);
        else { System.out.println("  FAIL " + name + ": got " + show(got) + ", want " + show(want)); fails++; }
    }

    private static void is(String name, boolean got, boolean want) {
        if (got == want) System.out.println("  ok   " + name);
        else { System.out.println("  FAIL " + name + ": got " + got + ", want " + want); fails++; }
    }

    private static String show(String s) {
        return s == null ? "null" : "\"" + s.replace("\n", "\\n").replace("\t", "\\t") + "\"";
    }

    private static String rep(String s, int n) {
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < n; i++) b.append(s);
        return b.toString();
    }

    /** NWP-20261228-21: null-safe eq. */
    private static void eqn(String name, String got, String want) {
        if (want == null ? got == null : want.equals(got)) System.out.println("  ok   " + name);
        else { System.out.println("  FAIL " + name + ": got " + show(got) + ", want " + show(want)); fails++; }
    }

    /** fromEnrolmentBody; an exception is a case failure, never an end to the run (M23 reads past a short body). */
    private static void er(String name, byte[] body, String want) {
        String got;
        try { got = DeviceName.fromEnrolmentBody(body); }
        catch (RuntimeException e) { System.out.println("  FAIL " + name + ": threw " + e); fails++; return; }
        eqn(name, got, want);
    }

    /** A BODY of len bytes: SRC_LEN 20 and a 20-byte SRC of 'h', NAME_LEN nameLen, name's bytes at 296. */
    private static byte[] body(int len, int nameLen, byte[] name) {
        byte[] b = new byte[len];
        b[198] = 20;
        for (int i = 200; i < 220; i++) b[i] = 'h';
        b[199] = (byte) nameLen;
        System.arraycopy(name, 0, b, 296, name.length);
        return b;
    }

    private static byte[] ascii(String s) {
        return s.getBytes(java.nio.charset.StandardCharsets.US_ASCII);
    }

    /** cap as an append at the end of dest; the result as a String, or null for "take it whole". */
    private static String capped(String dest, String source) {
        CharSequence c = DeviceName.cap(source, 0, source.length(), dest, dest.length(), dest.length());
        return c == null ? null : c.toString();
    }

    public static void main(String[] args) {
        final String phone = new String(Character.toChars(0x1F4F1)); // two UTF-16 units, one code point

        eq("seed(\"Pixel 7a\")", DeviceName.seed("Pixel 7a"), "Pixel 7a");
        eq("seed trims the model", DeviceName.seed("  Pixel 7a  "), "Pixel 7a");
        eq("seed(\"  \") is empty", DeviceName.seed("  "), "");
        eq("seed(null) is empty", DeviceName.seed(null), "");
        eq("seed of a 41-char model is empty", DeviceName.seed(rep("a", 41)), "");
        eq("seed of a 40-char model is the model", DeviceName.seed(rep("a", 40)), rep("a", 40));
        eq("seed of a model with a newline is empty", DeviceName.seed("Pixel\n7a"), "");

        is("valid(\"Pixel 7a\")", DeviceName.valid("Pixel 7a"), true);
        is("valid(\"\") is false", DeviceName.valid(""), false);
        is("valid(\"   \") is false", DeviceName.valid("   "), false);
        is("valid(null) is false", DeviceName.valid(null), false);
        is("valid with a newline is false", DeviceName.valid("a\nb"), false);
        is("valid with a tab is false", DeviceName.valid("a\tb"), false);
        is("valid with a CR is false", DeviceName.valid("a\rb"), false);
        is("valid with a BEL is false", DeviceName.valid("\u0007x"), false);
        is("valid with 40 code points", DeviceName.valid(rep("a", 40)), true);
        is("valid with 41 code points is false", DeviceName.valid(rep("a", 41)), false);
        is("valid counts code points: 40 supplementary", DeviceName.valid(rep(phone, 40)), true);
        is("valid counts code points: 41 supplementary is false", DeviceName.valid(rep(phone, 41)), false);
        is("valid trims first", DeviceName.valid("  x  "), true);
        is("valid with a right single quote", DeviceName.valid("Chester\u2019s phone"), true);
        is("valid with a zero width space is false", DeviceName.valid("a\u200Bb"), false);
        is("valid with a lone high surrogate is false", DeviceName.valid("a\uD83Db"), false);

        // RF-002: the trim is Go's strings.TrimSpace, not Java's whitespace categories
        is("valid with a trailing U+001C is false (a control char, not space)", DeviceName.valid("Pixel\u001c"), false);
        is("valid with a leading U+001F is false", DeviceName.valid("\u001fPixel"), false);
        eq("seed trims a trailing U+0085", DeviceName.seed("Pixel\u0085"), "Pixel");
        eq("seed trims a no-break space", DeviceName.seed("\u00a0Pixel 7a\u00a0"), "Pixel 7a");
        eq("seed trims an em space and U+3000", DeviceName.seed("\u2003Pixel\u3000"), "Pixel");
        eq("seed trims a vertical tab and a form feed", DeviceName.seed("\u000bPixel\f"), "Pixel");
        eq("trim keeps U+001C", DeviceName.trim("Pixel\u001c"), "Pixel\u001c");
        is("space: U+0085 and U+00A0", DeviceName.space(0x85) && DeviceName.space(0xA0), true);
        is("space: not U+001C..U+001F", DeviceName.space(0x1C) || DeviceName.space(0x1D) || DeviceName.space(0x1E)
                || DeviceName.space(0x1F), false);
        is("space: not a zero width space", DeviceName.space(0x200B), false);

        // RF-001: the field's cap counts code points, as InputFilter.filter does it
        is("cap takes 40 supplementary whole", capped("", rep(phone, 40)) == null, true);
        eq("cap keeps 40 of 41 supplementary", show(capped("", rep(phone, 41))), show(rep(phone, 40)));
        eq("cap keeps 40 of 41 ascii", show(capped("", rep("a", 41))), show(rep("a", 40)));
        is("cap takes 40 ascii whole", capped("", rep("a", 40)) == null, true);
        eq("cap: a full field takes nothing", show(capped(rep(phone, 40), "x")), show(""));
        eq("cap: 39 in the field, one more fits", show(capped(rep(phone, 39), phone + phone)), show(phone));
        is("cap: replacing a selection frees its room",
                DeviceName.cap(phone, 0, phone.length(), rep(phone, 40), 0, phone.length()) == null, true);
        eq("cap never splits a surrogate pair", show(capped(rep("a", 39), phone + "b")), show(phone));

        eq("request shape", DeviceName.request("Pixel 7a"), "SET-DEVICE-LABEL\nPixel 7a\n");
        eq("request trims the label", DeviceName.request("  Pixel 7a "), "SET-DEVICE-LABEL\nPixel 7a\n");
        String r = DeviceName.request("x");
        is("request ends with a newline", r.endsWith("\n"), true);
        is("request has exactly two newlines", r.length() - r.replace("\n", "").length() == 2, true);

        is("MAX is 40", DeviceName.MAX == 40, true);
        String l = DeviceName.INVALID_LINE;
        is("INVALID_LINE is one non-empty line", !l.isEmpty() && l.indexOf('\n') < 0, true);
        is("INVALID_LINE offers no way past", !l.contains("Skip") && !l.contains("Not now") && !l.contains("no recovery"), true);

        // NWP-20261228-21: a fleet device's name from its enrolment record (docs/fleet-signed-objects.md 3.2, answer 11)
        final byte[] unit7 = ascii("Unit 7");
        er("F1 a 328-byte body names \"Unit 7\"", body(328, 6, unit7), "Unit 7");
        byte[] padded = new byte[28];
        System.arraycopy(unit7, 0, padded, 0, 6); // 22 trailing zero bytes
        er("F1 \"Unit 7\" and 22 zero bytes", body(328, 6, padded), "Unit 7");
        er("F1 a 332-byte body (appended fields)", body(332, 6, unit7), "Unit 7");
        er("F2 NAME_LEN 0 is null", body(328, 0, unit7), null);
        er("F2 NAME_LEN 33 is null", body(328, 33, ascii(rep("a", 32))), null);
        er("F2 a 0x7F in NAME is null", body(328, 6, new byte[] { 'U', 'n', 0x7F, 't', ' ', '7' }), null);
        er("F2 a 0x1F in NAME is null", body(328, 6, new byte[] { 'U', 'n', 'i', 0x1F, ' ', '7' }), null);
        er("F2 a 0x80 in NAME is null", body(328, 6, new byte[] { 'U', 'n', 'i', 't', (byte) 0x80, '7' }), null);
        er("F2 a 0x20 and a 0x7E in NAME", body(328, 3, new byte[] { 'a', 0x20, 0x7E }), "a ~");
        er("F2 a null body is null", null, null);
        er("F2 a 327-byte body is null", body(327, 6, unit7), null);
        er("F2 a 100-byte body is null", new byte[100], null);
        String n32 = "0123456789abcdefghijklmnopqrstuV";
        er("F3 NAME_LEN 32 of printable ASCII", body(328, 32, ascii(n32)), n32);

        eqn("F4 fleetLabel prefers the ER name", DeviceName.fleetLabel("Unit 7", "Pixel 7a"), "Unit 7");
        eqn("F4 fleetLabel with no ER name is the model", DeviceName.fleetLabel(null, "Pixel 7a"), "Pixel 7a");
        eqn("F4 fleetLabel with a blank ER name is the model", DeviceName.fleetLabel("   ", "Pixel 7a"), "Pixel 7a");
        eqn("F4 fleetLabel trims the ER name", DeviceName.fleetLabel("  Unit 7 ", "Pixel 7a"), "Unit 7");
        eqn("F4 fleetLabel with no name and a blank model is empty", DeviceName.fleetLabel(null, "\t"), "");
        eqn("F5 request(fleetLabel)", DeviceName.request(DeviceName.fleetLabel("Unit 7", "Pixel 7a")),
                "SET-DEVICE-LABEL\nUnit 7\n");

        if (fails > 0) { System.out.println("FAIL " + fails + " case(s)"); System.exit(1); }
        System.out.println("  cases ok");
    }
}
