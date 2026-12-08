package com.nowhere.relay.push;

import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.util.Base64;

/**
 * The session chooser's RELAY_OPEN result, read (NWP-20261220-17). It is RELAY-OPEN's first reply line
 * (core/agent/relay_open.go handleRelayOpen):
 * <pre>
 *   OK ring &lt;call id hex&gt; &lt;rendezvous id hex&gt; &lt;time ms&gt; &lt;label b64&gt; &lt;number b64&gt;
 *   OK cancel &lt;call id hex&gt;
 * </pre>
 * and every other line (each refusal, "", an extra field, an id that is not 32 lowercase hex) is {@link Kind#NONE}.
 * A label or number that is empty or does not decode as base64 of UTF-8 reads as "". java.* only, so
 * tests/ring-race/PushLinkCases.java compiles it unchanged. The rendezvous id is kept for the rendezvous slice.
 */
public final class OpenReply {
    public enum Kind { RING, CANCEL, NONE }

    public final Kind kind;
    public final String callId;
    public final String rvId;
    public final long timeMs;
    public final String label;
    public final String number;

    private static final OpenReply NONE = new OpenReply(Kind.NONE, "", "", 0, "", "");

    private OpenReply(Kind kind, String callId, String rvId, long timeMs, String label, String number) {
        this.kind = kind; this.callId = callId; this.rvId = rvId; this.timeMs = timeMs;
        this.label = label; this.number = number;
    }

    public static OpenReply parse(String line) {
        if (line == null) return NONE;
        if (line.endsWith("\n")) line = line.substring(0, line.length() - 1);
        String[] f = line.split(" ", -1);
        if (f.length == 3 && f[0].equals("OK") && f[1].equals("cancel") && isId(f[2])) {
            return new OpenReply(Kind.CANCEL, f[2], "", 0, "", "");
        }
        if (f.length == 7 && f[0].equals("OK") && f[1].equals("ring") && isId(f[2]) && isId(f[3])) {
            Long t = timeOf(f[4]);
            if (t == null) return NONE;
            return new OpenReply(Kind.RING, f[2], f[3], t, text(f[5]), text(f[6]));
        }
        return NONE;
    }

    /** Exactly 32 lowercase hex characters: a 128-bit id as hex.EncodeToString writes it. */
    static boolean isId(String s) {
        if (s.length() != 32) return false;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (!(c >= '0' && c <= '9' || c >= 'a' && c <= 'f')) return false;
        }
        return true;
    }

    /** An unsigned decimal of at most uint64's range (strconv.FormatUint), or null. */
    private static Long timeOf(String s) {
        if (s.isEmpty() || s.length() > 20) return null;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c < '0' || c > '9') return null;
        }
        try {
            return Long.parseUnsignedLong(s);
        } catch (NumberFormatException e) {
            return null;
        }
    }

    /** Padded standard base64 of UTF-8, as base64.StdEncoding writes it; "" when empty or not that. */
    private static String text(String b64) {
        if (b64.isEmpty()) return "";
        try {
            byte[] raw = Base64.getDecoder().decode(b64);
            if (!Base64.getEncoder().encodeToString(raw).equals(b64)) return "";
            return StandardCharsets.UTF_8.newDecoder()
                    .onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(raw)).toString();
        } catch (IllegalArgumentException | CharacterCodingException e) {
            return "";
        }
    }
}
