package com.nowhere.relay.push;

import java.security.MessageDigest;
import java.security.SecureRandom;
import java.nio.charset.StandardCharsets;

/**
 * The relay app's one NowherePush registration (docs/call-relay.md 4.3; NWP-20261220-17): its token and the checks
 * a connector broadcast must pass before anything reaches the session chooser. java.* only, so
 * tests/ring-race/PushLinkCases.java compiles it unchanged.
 *
 * A MESSAGE counts only when its token is the stored one AND its bytes are exactly one sealed ring
 * ({@link #RING_SIZE}, relayRingSealedSize in core/agent/relay_ring.go). A NEW_ENDPOINT counts only for the stored
 * token with an endpoint core/agent/relay_pair.go's relayEndpointOK would store. Nothing here logs.
 */
public final class PushLink {
    /** relayRingSealedSize: x25519 key 32 + nonce 12 + plaintext 512 + tag 16. */
    public static final int RING_SIZE = 572;
    /** relayEndpointMax in core/agent/relay_pair.go, in UTF-8 bytes. */
    public static final int ENDPOINT_MAX = 1024;
    private static final String HTTPS = "https://";
    private static final char[] HEX = "0123456789abcdef".toCharArray();
    private static final SecureRandom RANDOM = new SecureRandom();

    private PushLink() {}

    /** A fresh token: 128 random bits, 32 lowercase hex characters. */
    public static String mintToken() {
        byte[] b = new byte[16];
        RANDOM.nextBytes(b);
        char[] out = new char[32];
        for (int i = 0; i < b.length; i++) {
            out[2 * i] = HEX[(b[i] >> 4) & 0xf];
            out[2 * i + 1] = HEX[b[i] & 0xf];
        }
        return new String(out);
    }

    /** True when a token is stored and {@code got} is that token. */
    public static boolean tokenMatches(String stored, String got) {
        if (stored == null || stored.isEmpty() || got == null) return false;
        return MessageDigest.isEqual(stored.getBytes(StandardCharsets.UTF_8), got.getBytes(StandardCharsets.UTF_8));
    }

    /** A MESSAGE: the stored token and exactly one sealed ring. */
    public static boolean messageOk(String stored, String got, byte[] bytes) {
        if (!tokenMatches(stored, got)) return false;
        return bytes != null && bytes.length == RING_SIZE;
    }

    /** A NEW_ENDPOINT: the stored token and a storable, non-empty endpoint. */
    public static boolean endpointOk(String stored, String got, String endpoint) {
        return tokenMatches(stored, got) && endpointShapeOk(endpoint);
    }

    /** What StartReceiver does with the chooser's RELAY_STATE result. */
    public enum StateAct { REGISTER, UNREGISTER, NOTHING }

    /**
     * "on" registers, "off" unregisters, every other result (unknown, none, anything else) is NOTHING: no register and
     * no unregister, and StartReceiver asks again on the {@link #retryDelayMs} schedule.
     */
    public static StateAct stateAct(String result) {
        if ("on".equals(result)) return StateAct.REGISTER;
        if ("off".equals(result)) return StateAct.UNREGISTER;
        return StateAct.NOTHING;
    }

    /** Asks that answer nothing before the wait grows from {@link #RETRY_FAST_MS} to {@link #RETRY_SLOW_MS}. */
    public static final int RETRY_FAST_ASKS = 6;
    /** Asks that answer nothing before StartReceiver stops asking. */
    public static final int RETRY_ASKS = 34;
    public static final long RETRY_FAST_MS = 20000L;
    public static final long RETRY_SLOW_MS = 60000L;

    /**
     * The wait before StartReceiver asks RELAY_STATE again, after {@code asked} asks have answered neither on nor off
     * (a BUSY, an ERR or no answer; NWP-20261226-02): 20 s for the first two minutes, then 60 s up to about 30 minutes
     * from the first ask, then -1 (stop). A negative {@code asked} is -1.
     */
    public static long retryDelayMs(int asked) {
        if (asked < 0) return -1L;
        if (asked < RETRY_FAST_ASKS) return RETRY_FAST_MS;
        if (asked < RETRY_ASKS) return RETRY_SLOW_MS;
        return -1L;
    }

    /**
     * relayEndpointOK for a non-empty endpoint: https:// and something after it, at most {@link #ENDPOINT_MAX} UTF-8
     * bytes, no whitespace (Go's unicode.IsSpace), no control character, no U+FFFD, no '|' and no unpaired surrogate
     * (which UTF-8 cannot carry, and Go would read as U+FFFD).
     */
    public static boolean endpointShapeOk(String ep) {
        if (ep == null || !ep.startsWith(HTTPS) || ep.length() == HTTPS.length()) return false;
        int bytes = 0;
        for (int i = 0; i < ep.length(); ) {
            int c = ep.codePointAt(i);
            i += Character.charCount(c);
            if (c == '|' || c == 0xFFFD || c >= 0xD800 && c <= 0xDFFF) return false;
            if (Character.isISOControl(c) || Character.isWhitespace(c) || Character.isSpaceChar(c)) return false;
            bytes += c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4;
            if (bytes > ENDPOINT_MAX) return false;
        }
        return true;
    }
}
