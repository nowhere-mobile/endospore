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
 * token with an endpoint core/agent/relay_pair.go's relayEndpointOK would store. The profile's one ring address
 * (docs/call-relay.md 6.2, NWP-20261207-23) is a NowherePush registration held in the vault as THE BLOB
 * ({@link #blobOk}): {@link #stateParse} reads RELAY_STATE, {@link #gatewayToken} gives RELAY_PUSH its prior. Nothing
 * here logs.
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

    /** The vault blob's version field: THE BLOB is {@code nr1|<gateway token>|<stream secret>|<endpoint>}. */
    public static final String BLOB_VERSION = "nr1";
    /** The longest blob, in UTF-8 bytes. */
    public static final int BLOB_MAX = 1200;
    /** The longest gateway token or stream secret. */
    public static final int BLOB_TOKEN_MAX = 64;

    /** RELAY_STATE's result read: what to do and, for an "on" that carries the profile's registration, that blob. */
    public static final class State {
        public final StateAct act;
        /** The decoded blob (blobOk holds), or null: REGISTER without one exports a fresh registration. */
        public final String blob;

        State(StateAct act, String blob) {
            this.act = act;
            this.blob = blob;
        }
    }

    private static final State NOTHING = new State(StateAct.NOTHING, null);

    /**
     * RELAY_STATE's result (docs/call-relay.md 6.2, NWP-20261207-23): "on &lt;base64 blob&gt;" registers on that blob
     * (a blob that does not decode or fails {@link #blobOk} is NOTHING, asked again on the {@link #retryDelayMs}
     * schedule); "on -" and a bare "on" (an older chooser) register with no blob; "off" unregisters; every other
     * result (unknown, none, anything else) is NOTHING.
     */
    public static State stateParse(String result) {
        if (result == null) return NOTHING;
        if ("on".equals(result) || "on -".equals(result)) return new State(StateAct.REGISTER, null);
        if ("off".equals(result)) return new State(StateAct.UNREGISTER, null);
        if (!result.startsWith("on ")) return NOTHING;
        String blob = decodeBlob(result.substring(3));
        return blob == null ? NOTHING : new State(StateAct.REGISTER, blob);
    }

    /** Standard base64 (padded, no whitespace) of a blob that passes {@link #blobOk}, decoded; else null. */
    public static String decodeBlob(String b64) {
        if (b64 == null || b64.isEmpty() || b64.length() > 4 * ((BLOB_MAX + 2) / 3)) return null;
        for (int i = 0; i < b64.length(); i++) {
            char c = b64.charAt(i);
            if (!(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '+' || c == '/'
                    || c == '=')) return null;
        }
        byte[] raw;
        try {
            raw = java.util.Base64.getDecoder().decode(b64);
        } catch (IllegalArgumentException e) {
            return null;
        }
        String blob;
        try {
            blob = StandardCharsets.UTF_8.newDecoder()
                    .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                    .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                    .decode(java.nio.ByteBuffer.wrap(raw)).toString();
        } catch (java.nio.charset.CharacterCodingException e) {
            return null;
        }
        return blobOk(blob) ? blob : null;
    }

    /** Standard padded base64 of a blob's UTF-8 bytes (RELAY_PUSH's answer is read back with {@link #decodeBlob}). */
    public static String encodeBlob(String blob) {
        return java.util.Base64.getEncoder().encodeToString(blob.getBytes(StandardCharsets.UTF_8));
    }

    /**
     * THE BLOB's shape: exactly {@code nr1|<gateway token>|<stream secret>|<endpoint>}, each token 1-64 of
     * [A-Za-z0-9_-], the endpoint one {@link #endpointShapeOk} accepts (so it holds no '|'), the whole at most
     * {@link #BLOB_MAX} UTF-8 bytes. It is a stream credential: nothing here logs it.
     */
    public static boolean blobOk(String blob) {
        if (blob == null || utf8Len(blob) > BLOB_MAX) return false;
        String[] f = blob.split("\\|", -1);
        if (f.length != 4 || !BLOB_VERSION.equals(f[0])) return false;
        return tokenFieldOk(f[1]) && tokenFieldOk(f[2]) && endpointShapeOk(f[3]);
    }

    /** The blob's gateway token (RELAY_PUSH's "prior"), or "-" when there is no valid blob. */
    public static String gatewayToken(String blob) {
        if (!blobOk(blob)) return "-";
        return blob.substring(BLOB_VERSION.length() + 1, blob.indexOf('|', BLOB_VERSION.length() + 1));
    }

    private static boolean tokenFieldOk(String t) {
        if (t.isEmpty() || t.length() > BLOB_TOKEN_MAX) return false;
        for (int i = 0; i < t.length(); i++) {
            char c = t.charAt(i);
            if (!(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '-')) {
                return false;
            }
        }
        return true;
    }

    /** UTF-8 length; an unpaired surrogate counts as 3 (endpointShapeOk refuses it anyway). */
    private static int utf8Len(String s) {
        int n = 0;
        for (int i = 0; i < s.length(); ) {
            int c = s.codePointAt(i);
            i += Character.charCount(c);
            n += c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4;
        }
        return n;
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
