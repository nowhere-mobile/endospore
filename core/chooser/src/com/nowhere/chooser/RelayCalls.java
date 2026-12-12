package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Base64;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.Callable;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;
import java.util.function.LongConsumer;
import java.util.function.Supplier;

/**
 * NWP-20261217-11: the reply rules of the Profile app's Settings > Calls screen, the call relay's profile switch
 * (docs/call-relay.md 6.2a: per SIM the profile owns, in the vault, roams, default off). The agent verbs are
 * core/agent/relay_pair.go's (NWP-20261214-02):
 *
 *   RELAY-STATUS -> "OK", then "<iccid> on|off <label_b64>" per SIM a good bindings line binds to the
 *                   profile ("-" for an empty label); anything else (OFF, BUSY, DENIED, ERR-NOTSTORED, ERR, ...) is no
 *                   answer, so the Settings row is hidden.
 *   RELAY-PAIR / RELAY-OFF -> one line; "OK" and "OK UNCHANGED" mean the vault holds the asked state, every other
 *                   reply means nothing changed and the switch goes back.
 *
 * NWP-20261128-67 adds the hand-off's half (call relay R4a): the RELAY-RING and RELAY-RING-CANCEL requests and the
 * reading of their replies, used by RelayRing from user 0's NowhereInCallService (see below, after toggled).
 *
 * NWP-20261220-18 adds the session chooser's half of R4b (see the end): the requests RelayHandoffReceiver sends for the
 * relay app (RELAY-STATUS's word, RELAY-OPEN's frame), the ring endpoint check and the RELAY-PAIR frame.
 *
 * NWP-20261221-05 adds rotated and onSims: when the relay app's endpoint changes inside a session, the receiver re-sends
 * it through RELAY-PAIR to every SIM RELAY-STATUS lists on.
 *
 * NWP-20261224-11 adds endpointFrame, endpointGetReply and untilNotBusy (see after onSims): the session chooser keeps
 * the relay app's endpoint in the profile's vault, and phone A's session chooser re-pairs from it at every sign-in
 * (docs/product-decisions.md, 2026-12-01, answer 1).
 *
 * NWP-20261227-15 adds acceptFrame, outcomeFrame, hangupFrame and their reply words (see after untilNotBusy): the
 * session chooser's RELAY_ACCEPT, RELAY_OUTCOME and RELAY_HANGUP hand-off for the relay app (call relay R5b).
 *
 * NWP-20261227-11 adds hereWord, pushFrame and pushReply (see the end): the relay app's RELAY_STATE answers from
 * RELAY-HERE, and RELAY_PUSH hands its NowherePush registration to the profile's vault, which keeps one ring address
 * per profile (docs/product-decisions.md, 2026-12-07). stateWord is gone with RELAY_STATE's RELAY-STATUS read.
 *
 * NWP-20261228-11 adds hereSwitch and hereSetFrame (see after hereWord): Profile > Calls' "Don't ring here" switch,
 * shown from RELAY-HERE's reply on a phone that is not the SIM's own, and the RELAY-HERE-SET request it sends.
 *
 * Pure java.lang / java.util so a javac suite compiles it off the build host
 * (core/vendor-common/bin/test-relay-calls-java.sh).
 */
final class RelayCalls {
    private RelayCalls() {}

    /** One SIM the profile owns on this phone. label is the binding's label, or null when it has none or it does not
     *  decode; the screen never shows the ICCID in its place. */
    static final class Row {
        final String iccid;
        final boolean on;
        final String label;

        Row(String iccid, boolean on, String label) {
            this.iccid = iccid;
            this.on = on;
            this.label = label;
        }
    }

    /** What a RELAY-PAIR or RELAY-OFF reply means for the switch that sent it. */
    enum Toggle { DONE, REVERT }

    /** The rows of a RELAY-STATUS reply. Rows only when the first line is exactly "OK"; a line that is not three fields
     *  or whose state is not on/off is skipped. */
    static List<Row> parse(List<String> reply) {
        if (reply == null || reply.isEmpty() || !"OK".equals(reply.get(0))) return Collections.emptyList();
        ArrayList<Row> rows = new ArrayList<>();
        for (int i = 1; i < reply.size(); i++) {
            String line = reply.get(i);
            if (line == null) continue;
            String[] f = line.trim().split(" ");
            if (f.length != 3 || f[0].isEmpty()) continue;
            boolean on;
            if ("on".equals(f[1])) on = true;
            else if ("off".equals(f[1])) on = false;
            else continue;
            rows.add(new Row(f[0], on, label(f[2])));
        }
        return rows;
    }

    /** The label field: "-" or one that is not base64 of UTF-8 text is null. */
    static String label(String b64) {
        if (b64 == null || b64.isEmpty() || "-".equals(b64)) return null;
        try {
            String s = new String(Base64.getDecoder().decode(b64), "UTF-8");
            s = s.trim();
            return s.isEmpty() || s.indexOf((char) 0xFFFD) >= 0 ? null : s;
        } catch (Exception e) { // not base64 (IllegalArgumentException); UTF-8 is always there
            return null;
        }
    }

    /** Settings shows the "Calls" row when the profile owns at least one SIM on this phone. */
    static boolean shows(List<Row> rows) {
        return rows != null && !rows.isEmpty();
    }

    /** DONE for "OK" and "OK UNCHANGED"; REVERT for every other reply (ERR-NOTOWNER, ERR-OFF, BUSY, ERR, "", null). */
    static Toggle toggled(String reply) {
        return "OK".equals(reply) || "OK UNCHANGED".equals(reply) ? Toggle.DONE : Toggle.REVERT;
    }

    // ---- NWP-20261128-67: the chooser hand-off (call relay R4a, docs/call-relay.md 4.1, 8) ----------------------------
    //
    // Phone A's gate chooser hands an incoming call to core/agent/relay_ring_verb.go (NWP-20261218-09):
    //
    //   RELAY-RING\n<iccid>\n<number>\n<front-user>\n<other-call 0|1>\n<emergency 0|1>\n
    //     -> ERR-OFF | DENIED | ERR | OK <class> | OK ring <callid hex> <rvid hex> <sent>/<targets>
    //   RELAY-RING-CANCEL\n<callid hex>\n
    //     -> ERR-OFF | DENIED | ERR | ERR-NOCALL | OK cancel <sent>/<targets>
    //
    // The agent applies every rule of docs/call-relay.md 8; the chooser only states the facts it alone sees. The reply
    // is read into one fixed word for the log line (Ring.cls), never the reply's own text: the ids are per-call secrets
    // of the rendezvous and stay out of logcat.

    /** The longest number the agent takes (relayRingNumberMax in core/agent/relay_ring.go). */
    static final int RING_NUMBER_MAX = 64;

    /** The refusal classes of RELAY-RING's "OK <class>" (relayRingTargets in core/agent/relay_ring.go), in its order. */
    static final List<String> RING_CLASSES = Collections.unmodifiableList(java.util.Arrays.asList(
            "unbound", "gate-off", "emergency", "other-call", "foreign-session", "own-session", "no-pair", "no-endpoint"));

    /** What one RELAY-RING or RELAY-RING-CANCEL reply means. cls is one fixed word, safe to log: "ring" or "cancel"
     *  (with callId and the counts), a refusal class of RING_CLASSES, or "off", "denied", "err", "no-call",
     *  "no-answer" (an empty reply: the daemon did not answer) or "unknown" (anything else). callId is the 32 lowercase
     *  hex of a ring's call id, else null; sent and targets are a ring's or cancel's counts, else -1. */
    static final class Ring {
        final String cls;
        final String callId;
        final int sent;
        final int targets;

        Ring(String cls, String callId, int sent, int targets) {
            this.cls = cls;
            this.callId = callId;
            this.sent = sent;
            this.targets = targets;
        }
    }

    /** The RELAY-RING request for one incoming call, or null when the call has no SIM the agent could look up (no
     *  ICCID, or one that is not plain letters and digits) or the front user is not a user id. A number that cannot go
     *  on the wire -- longer than RING_NUMBER_MAX once its separators are gone, or holding anything but digits, '+',
     *  '*' and '#' -- is sent empty: phone B then rings with no number rather than not at all. */
    static String ringFrame(String iccid, String number, int frontUser, boolean otherCall, boolean emergency) {
        if (iccid == null || frontUser < 0) return null;
        String sim = iccid.trim();
        if (sim.isEmpty() || sim.length() > 32) return null;
        for (int i = 0; i < sim.length(); i++) {
            char c = sim.charAt(i);
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))) return null;
        }
        return "RELAY-RING\n" + sim + "\n" + wireNumber(number) + "\n" + frontUser + "\n"
                + (otherCall ? "1" : "0") + "\n" + (emergency ? "1" : "0") + "\n";
    }

    /** The caller's number as RELAY-RING carries it: separators (space, '-', '.', '(', ')') dropped; "" when anything
     *  else is left in it or it is longer than RING_NUMBER_MAX. */
    static String wireNumber(String number) {
        if (number == null) return "";
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < number.length(); i++) {
            char c = number.charAt(i);
            if (c == ' ' || c == '-' || c == '.' || c == '(' || c == ')') continue;
            if ((c >= '0' && c <= '9') || c == '+' || c == '*' || c == '#') b.append(c);
            else return "";
        }
        return b.length() > RING_NUMBER_MAX ? "" : b.toString();
    }

    /** The RELAY-RING-CANCEL request for a ring's call id, or null when callId is not 32 lowercase hex. */
    static String cancelFrame(String callId) {
        return isId(callId) ? "RELAY-RING-CANCEL\n" + callId + "\n" : null;
    }

    /** One RELAY-RING reply (as DaemonSocket.roundTrip hands it over: the first line, trimmed). */
    static Ring ringReply(String reply) {
        if (reply == null || reply.isEmpty()) return new Ring("no-answer", null, -1, -1);
        Ring common = shared(reply);
        if (common != null) return common;
        String[] f = reply.split(" ", -1);
        if (f.length == 2 && "OK".equals(f[0]) && RING_CLASSES.contains(f[1])) return new Ring(f[1], null, -1, -1);
        if (f.length == 5 && "OK".equals(f[0]) && "ring".equals(f[1]) && isId(f[2]) && isId(f[3])) {
            int[] n = counts(f[4]);
            if (n != null) return new Ring("ring", f[2], n[0], n[1]);
        }
        return new Ring("unknown", null, -1, -1);
    }

    /** One RELAY-RING-CANCEL reply. */
    static Ring cancelReply(String reply) {
        if (reply == null || reply.isEmpty()) return new Ring("no-answer", null, -1, -1);
        if ("ERR-NOCALL".equals(reply)) return new Ring("no-call", null, -1, -1);
        Ring common = shared(reply);
        if (common != null) return common;
        String[] f = reply.split(" ", -1);
        if (f.length == 3 && "OK".equals(f[0]) && "cancel".equals(f[1])) {
            int[] n = counts(f[2]);
            if (n != null) return new Ring("cancel", null, n[0], n[1]);
        }
        return new Ring("unknown", null, -1, -1);
    }

    /** The log words of a reply: the class, and a ring's or cancel's sent/targets. No id, number or SIM. */
    static String logWords(Ring r) {
        return r.sent < 0 ? r.cls : r.cls + " " + r.sent + "/" + r.targets;
    }

    private static Ring shared(String reply) {
        if ("ERR-OFF".equals(reply)) return new Ring("off", null, -1, -1);
        if ("DENIED".equals(reply)) return new Ring("denied", null, -1, -1);
        if ("ERR".equals(reply)) return new Ring("err", null, -1, -1);
        return null;
    }

    /** "<sent>/<targets>", both plain decimals with sent <= targets, else null. */
    private static int[] counts(String s) {
        int slash = s.indexOf('/');
        if (slash <= 0 || slash != s.lastIndexOf('/') || slash == s.length() - 1) return null;
        int a = decimal(s.substring(0, slash)), b = decimal(s.substring(slash + 1));
        return a < 0 || b < 0 || a > b ? null : new int[]{a, b};
    }

    private static int decimal(String s) {
        if (s.isEmpty() || s.length() > 4) return -1;
        int n = 0;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c < '0' || c > '9') return -1;
            n = n * 10 + (c - '0');
        }
        return n;
    }

    /** A call or rendezvous id as the agent writes it: 32 lowercase hex characters. */
    static boolean isId(String s) {
        if (s == null || s.length() != 32) return false;
        for (int i = 0; i < 32; i++) {
            char c = s.charAt(i);
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
        }
        return true;
    }

    // ---- NWP-20261220-18: the relay app's hand-off through the session chooser (call relay R4b, docs/call-relay.md 6.2)
    //
    // The daemon socket admits only the chooser's appId, so the relay app (com.nowhere.relay) reaches the agent through
    // RelayHandoffReceiver in its own session user. The receiver sends only what these rules build:
    //
    //   RELAY-HERE\n                 -> hereWord(first line), since NWP-20261227-11 (it was RELAY-STATUS's stateWord)
    //   RELAY-OPEN\n<base64 ring>\n  -> openFrame: only base64 of one sealed ring (core/agent/relay_open.go)
    //   RELAY-PAIR\n<iccid>\n<endpoint>\n -> pairFrame: the relay app's push endpoint, empty unless endpointOk

    /** The size of one sealed ring or cancel: relayRingSealedSize in core/agent/relay_ring.go (an X25519 key, a 12-byte
     *  nonce, the 512-byte ring and a 16-byte tag). */
    static final int RING_SEALED_SIZE = 32 + 12 + 512 + 16;

    /** The longest endpoint the agent stores, in UTF-8 bytes (relayEndpointMax in core/agent/relay_pair.go). */
    static final int ENDPOINT_MAX = 1024;

    /** relayEndpointOK (core/agent/relay_pair.go): "" (no endpoint), or an https:// URL with more than the prefix, at
     *  most ENDPOINT_MAX UTF-8 bytes, holding no '|', no white space (Go's unicode.IsSpace), no control character, no
     *  U+FFFD and no unpaired surrogate (Go reads the bytes Java writes for one as U+FFFD or as '?'). null is false. */
    static boolean endpointOk(String ep) {
        if (ep == null) return false;
        if (ep.isEmpty()) return true;
        if (!ep.startsWith("https://") || ep.length() == "https://".length()) return false;
        int bytes = 0;
        for (int i = 0; i < ep.length(); ) {
            int c = ep.codePointAt(i);
            if (c >= 0xD800 && c <= 0xDFFF) return false; // an unpaired surrogate: codePointAt gave the char back
            if (c == '|' || c == 0xFFFD || Character.isISOControl(c) || goSpace(c)) return false;
            bytes += c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4;
            i += Character.charCount(c);
        }
        return bytes <= ENDPOINT_MAX;
    }

    /** Go's unicode.IsSpace: the Latin-1 spaces, then the White_Space property. */
    private static boolean goSpace(int c) {
        switch (c) {
            case '\t': case '\n': case 0x0B: case '\f': case '\r': case ' ': case 0x85: case 0xA0:
            case 0x1680: case 0x2028: case 0x2029: case 0x202F: case 0x205F: case 0x3000:
                return true;
            default:
                return c >= 0x2000 && c <= 0x200A;
        }
    }

    /** The RELAY-OPEN request for one sealed ring the relay app received, or null unless b64 is canonical, padded,
     *  unwrapped base64 (Base64.NO_WRAP) of exactly RING_SEALED_SIZE bytes. Nothing else can reach the frame, so no
     *  newline in b64 can add a line to it. */
    static String openFrame(String b64) {
        if (b64 == null || b64.isEmpty()) return null;
        for (int i = 0; i < b64.length(); i++) {
            char c = b64.charAt(i);
            if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '+' || c == '/' || c == '='))
                return null;
        }
        byte[] raw;
        try {
            raw = Base64.getDecoder().decode(b64);
        } catch (IllegalArgumentException e) {
            return null;
        }
        if (raw.length != RING_SEALED_SIZE || !Base64.getEncoder().encodeToString(raw).equals(b64)) return null;
        return "RELAY-OPEN\n" + b64 + "\n";
    }

    /** The RELAY-PAIR request of Profile > Calls' switch for one SIM: the endpoint line carries the relay app's stored
     *  push endpoint, or is empty when there is none or it is not one endpointOk takes (the agent would refuse the
     *  whole pairing with ERR). */
    static String pairFrame(String iccid, String endpoint) {
        return "RELAY-PAIR\n" + iccid + "\n" + (endpointOk(endpoint) ? endpoint : "") + "\n";
    }

    /** NWP-20261221-05: true only when the relay app's endpoint changed inside this session: a stored endpoint and a
     *  new one, both non-empty, the new one taken by endpointOk, and the two different. A first endpoint (nothing
     *  stored in this session's chooser) is NOT a rotation, so it re-pairs nothing here. Since NWP-20261224-11 it is
     *  still kept in the vault (RELAY-ENDPOINT, endpointFrame), which writes nothing when the vault already holds it.
     *  "" (the relay app cleared its endpoint) is not a rotation either. */
    static boolean rotated(String stored, String incoming) {
        return stored != null && !stored.isEmpty() && incoming != null && !incoming.isEmpty() && endpointOk(incoming)
                && !stored.equals(incoming);
    }

    /** NWP-20261221-05: the ICCIDs of the rows that are on, in order: the pairings a rotated endpoint is re-sent to. */
    static List<String> onSims(List<Row> rows) {
        ArrayList<String> sims = new ArrayList<>();
        if (rows == null) return sims;
        for (Row r : rows) {
            if (r != null && r.on) sims.add(r.iccid);
        }
        return sims;
    }

    // ---- NWP-20261224-11: a phone B's endpoint kept in the vault, and phone A's re-pair at sign-in -------------------
    //
    // core/agent/relay_pair.go (NWP-20261223-06):
    //
    //   RELAY-ENDPOINT\n<endpoint>\n -> OK | OK UNCHANGED | ERR-OFF | ERR-NOSESSION | DENIED | ERR-NOTSTORED | ERR
    //   RELAY-ENDPOINT-GET\n          -> OK <base64 of the endpoint> | OK - | the same refusals
    //
    // Both verbs are in main.go's TryLock set, so either can also answer BUSY while a sign-in's materialise holds the
    // worker lock: untilNotBusy asks again.

    /** The RELAY-ENDPOINT request that keeps ep in the profile's vault, or null unless ep is non-empty and endpointOk
     *  takes it. Nothing else reaches the frame, so no newline in ep can add a line to it. */
    static String endpointFrame(String ep) {
        if (ep == null || ep.isEmpty() || !endpointOk(ep)) return null;
        return "RELAY-ENDPOINT\n" + ep + "\n";
    }

    /** RELAY-ENDPOINT-GET's first reply line: the vault's endpoint for "OK <b64>" when b64 is canonical, padded
     *  standard base64 (encoding the bytes again gives it back) of UTF-8 that decodes cleanly to a non-empty endpoint
     *  endpointOk takes; "" for exactly "OK -" (the vault keeps none); null for every other reply (ERR-OFF, BUSY, ERR,
     *  "", null, "OK", a bad or non-canonical base64, a decoded endpoint endpointOk refuses). null is "unknown". */
    static String endpointGetReply(String first) {
        if (first == null || !first.startsWith("OK ")) return null;
        String b64 = first.substring(3);
        if ("-".equals(b64)) return "";
        if (b64.isEmpty()) return null;
        byte[] raw;
        try {
            raw = Base64.getDecoder().decode(b64);
        } catch (IllegalArgumentException e) {
            return null;
        }
        if (!Base64.getEncoder().encodeToString(raw).equals(b64)) return null;
        String ep;
        try {
            ep = java.nio.charset.StandardCharsets.UTF_8.newDecoder()
                    .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                    .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                    .decode(java.nio.ByteBuffer.wrap(raw)).toString();
        } catch (java.nio.charset.CharacterCodingException e) {
            return null;
        }
        return ep.isEmpty() || !endpointOk(ep) ? null : ep;
    }

    // ---- NWP-20261227-11: one ring address per profile, and a per-phone "Don't ring here" -----------------------------
    //
    // core/agent/relay_pair.go (docs/product-decisions.md, 2026-12-07; docs/call-relay.md 6.2):
    //
    //   RELAY-HERE\n                      -> OK own | OK off | OK none | OK on - | OK on <base64 blob> | ERR-OFF | ERR-...
    //   RELAY-PUSH\n<blob>\n<prior>\n      -> OK <base64 kept blob> | OK OWN | ERR-OFF | ERR-...
    //   RELAY-HERE-SET\n<on|off>\n        -> OK | OK UNCHANGED | OK OWN | ERR-OFF | ERR-...   (NWP-20261228-11)
    //
    // The blob is the relay app's NowherePush registration, "nr1|<gateway token>|<stream secret>|<endpoint>": a stream
    // credential. It reaches only the daemon socket and the broadcast result, never a log line.

    /** The longest registration blob, in UTF-8 bytes (relayPushMax in core/agent/relay_pair.go). */
    static final int PUSH_MAX = 1200;

    /** A registration token (relayPushTokenOK): 1-64 characters of [A-Za-z0-9_-]. null is false. */
    static boolean pushTokenOk(String s) {
        if (s == null || s.isEmpty() || s.length() > 64) return false;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-'))
                return false;
        }
        return true;
    }

    /** relayPushOK (core/agent/relay_pair.go): at most PUSH_MAX UTF-8 bytes, exactly "nr1", two tokens and a non-empty
     *  endpoint endpointOk takes, '|' between them. endpointOk refuses '|' and white space, so no field hides another
     *  and no newline reaches a frame. null is false. */
    static boolean pushOk(String blob) {
        if (blob == null || blob.getBytes(java.nio.charset.StandardCharsets.UTF_8).length > PUSH_MAX) return false;
        String[] f = blob.split("\\|", -1);
        return f.length == 4 && "nr1".equals(f[0]) && pushTokenOk(f[1]) && pushTokenOk(f[2]) && !f[3].isEmpty()
                && endpointOk(f[3]);
    }

    /** The blob canonical, padded standard base64 b64 carries, or null unless it decodes cleanly to UTF-8 that pushOk
     *  takes. */
    static String blobOf(String b64) {
        if (b64 == null || b64.isEmpty()) return null;
        byte[] raw;
        try {
            raw = Base64.getDecoder().decode(b64);
        } catch (IllegalArgumentException e) {
            return null;
        }
        if (!Base64.getEncoder().encodeToString(raw).equals(b64)) return null;
        String blob;
        try {
            blob = java.nio.charset.StandardCharsets.UTF_8.newDecoder()
                    .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                    .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                    .decode(java.nio.ByteBuffer.wrap(raw)).toString();
        } catch (java.nio.charset.CharacterCodingException e) {
            return null;
        }
        return pushOk(blob) ? blob : null;
    }

    /** The relay app's RELAY_STATE answer from RELAY-HERE's first reply line: "on <b64>" for "OK on <b64>" when b64 is
     *  one registration (blobOf); "on -" for exactly "OK on -" (no registration kept yet); "off" for exactly "OK own"
     *  (the SIM's own phone), "OK off" (this phone set not to ring), "OK none" (the relay was never turned on) and
     *  "ERR-OFF" (NOWHERE_CALL_RELAY off). Every other reply (ERR, BUSY, DENIED, a bad blob, "", null) is "unknown",
     *  never "off": an answer the chooser did not get must not unregister the relay app. */
    static String hereWord(String first) {
        if (first == null) return "unknown";
        if ("OK on -".equals(first)) return "on -";
        if (first.startsWith("OK on ")) {
            String b64 = first.substring("OK on ".length());
            return blobOf(b64) != null ? "on " + b64 : "unknown";
        }
        if ("OK own".equals(first) || "OK off".equals(first) || "OK none".equals(first) || "ERR-OFF".equals(first))
            return "off";
        return "unknown";
    }

    /** NWP-20261228-11: Profile > Calls' "Don't ring here" switch from RELAY-HERE's first reply line: TRUE (shown, on:
     *  this phone does not ring) for exactly "OK off"; FALSE (shown, off) for "OK on -" and every "OK on <b64>" hereWord
     *  takes; null (no switch) for every other reply: "OK own" (the SIM's own phone), "OK none" (the relay is not set
     *  up), ERR-OFF (NOWHERE_CALL_RELAY off), ERR, BUSY, a bad blob, "" and null. */
    static Boolean hereSwitch(String first) {
        if ("OK off".equals(first)) return Boolean.TRUE;
        if (first != null && first.startsWith("OK on ") && hereWord(first).startsWith("on ")) return Boolean.FALSE;
        return null;
    }

    /** NWP-20261228-11: the RELAY-HERE-SET request of the "Don't ring here" switch. The agent's word is the ringing
     *  state, so the switch on (dontRing) sends "off" and the switch off sends "on". Its reply goes through toggled:
     *  "OK OWN" (the SIM's own phone, nothing written) is REVERT. */
    static String hereSetFrame(boolean dontRing) {
        return "RELAY-HERE-SET\n" + (dontRing ? "off" : "on") + "\n";
    }

    /** The RELAY-PUSH request for the relay app's registration, or null unless blob is one pushOk takes and prior is "-"
     *  or a token (the gateway token of the registration the relay app was handed and has re-minted). Nothing else
     *  reaches the frame, so no newline in either can add a line to it. */
    static String pushFrame(String blob, String prior) {
        if (!pushOk(blob) || prior == null || !("-".equals(prior) || pushTokenOk(prior))) return null;
        return "RELAY-PUSH\n" + blob + "\n" + prior + "\n";
    }

    /** RELAY_PUSH's result from RELAY-PUSH's first reply line: the base64 of the registration the vault KEPT for
     *  "OK <b64>" (blobOf takes it; it can be another phone's, which the relay app then adopts), "own" for exactly
     *  "OK OWN" (the SIM's own phone writes no ring address), "bad" for every other reply, "" and null. */
    static String pushReply(String first) {
        if ("OK OWN".equals(first)) return "own";
        if (first == null || !first.startsWith("OK ")) return "bad";
        String b64 = first.substring(3);
        return blobOf(b64) != null ? b64 : "bad";
    }

    /** Calls call until its reply is not exactly "BUSY" or attempts calls are spent, with sleep(gapMs) between two
     *  calls and never after the last. Returns the last reply (null when attempts is below 1: nothing is called). */
    static String untilNotBusy(Supplier<String> call, int attempts, LongConsumer sleep, long gapMs) {
        String reply = null;
        for (int i = 0; i < attempts; i++) {
            if (i > 0) sleep.accept(gapMs);
            reply = call.get();
            if (!"BUSY".equals(reply)) return reply;
        }
        return reply;
    }

    // ---- NWP-20261227-15: phone B's answer, outcome and hang-up (call relay R5b, docs/call-relay.md 5.1, 5.4) ---------
    //
    // core/agent/relay_verbs.go:
    //
    //   RELAY-ACCEPT\n<call id>\n       -> OK sent | ERR-NOSESSION | ERR-OFF | DENIED | ERR
    //   RELAY-OUTCOME\nb\n<call id>\n   -> OK <class> | OK - | ERR-OFF | DENIED | ERR
    //   RELAY-HANGUP\n<call id>\n       -> OK | OK UNCHANGED | ERR-OFF | DENIED | ERR
    //
    // The session chooser asks for role b only: role a is the gate's, in user 0, where the hand-off answers nothing.

    /** Phone B's outcome classes (relaySigOutcome in core/agent/relay_signal.go). */
    private static final String[] B_CLASSES = { "off", "no-join", "bad-handshake", "won", "taken", "cancelled",
            "unanswered", "ended", "bad-frame" };

    /** The RELAY-ACCEPT request for call, or null unless isId takes it. */
    static String acceptFrame(String call) {
        return isId(call) ? "RELAY-ACCEPT\n" + call + "\n" : null;
    }

    /** The RELAY-OUTCOME request of role b for call, or null unless isId takes it. */
    static String outcomeFrame(String call) {
        return isId(call) ? "RELAY-OUTCOME\nb\n" + call + "\n" : null;
    }

    /** The RELAY-HANGUP request for call, or null unless isId takes it. */
    static String hangupFrame(String call) {
        return isId(call) ? "RELAY-HANGUP\n" + call + "\n" : null;
    }

    /** RELAY_ACCEPT's answer: "sent" for exactly "OK sent", "none" for every other reply, "" and null. */
    static String acceptWord(String reply) {
        return "OK sent".equals(reply) ? "sent" : "none";
    }

    /** RELAY_OUTCOME's answer: the class for "OK <one of phone B's classes>", "-" for exactly "OK -", "unknown" for
     *  every other reply, "" and null. */
    static String outcomeWord(String reply) {
        if (reply == null || !reply.startsWith("OK ")) return "unknown";
        String c = reply.substring(3);
        if ("-".equals(c)) return "-";
        for (String k : B_CLASSES) {
            if (k.equals(c)) return k;
        }
        return "unknown";
    }

    /** RELAY_HANGUP's answer: "ok" for exactly "OK" or "OK UNCHANGED", "none" for every other reply, "" and null. */
    static String hangupWord(String reply) {
        return "OK".equals(reply) || "OK UNCHANGED".equals(reply) ? "ok" : "none";
    }

    /** Runs work on a new thread and gives deliver exactly ONE answer: the work's (fallback when it throws or returns
     *  null), or fallback once deadlineMs has passed, whichever comes first. A late answer is dropped. The caller never
     *  waits: the work and the deadline each run on their own daemon thread. RelayHandoffReceiver finishes its
     *  broadcast in deliver, so the deadline bounds the whole hand-off (a connect wait AND a read wait), inside the
     *  10 s a foreground broadcast is given. Returns false when a thread did not start: deliver then had fallback. */
    static boolean within(Callable<String> work, String fallback, long deadlineMs, Consumer<String> deliver) {
        final AtomicBoolean done = new AtomicBoolean();
        final Runnable lapse = () -> once(done, deliver, fallback);
        final Thread worker = new Thread(() -> {
            String out = fallback;
            try {
                String r = work.call();
                if (r != null) out = r;
            } catch (Throwable t) {
                out = fallback;
            }
            once(done, deliver, out);
        }, "nowhere-relay-handoff");
        final Thread timer = new Thread(() -> {
            try {
                worker.join(deadlineMs);
            } catch (InterruptedException e) {
                // the deadline answers now: an early fallback, never a second answer
            }
            lapse.run();
        }, "nowhere-relay-deadline");
        worker.setDaemon(true);
        timer.setDaemon(true);
        try {
            worker.start();
        } catch (Throwable t) {
            lapse.run();
            return false;
        }
        try {
            timer.start();
        } catch (Throwable t) {
            lapse.run(); // no deadline thread: answer now rather than wait without a bound
            return false;
        }
        return true;
    }

    /** deliver(out) for the first caller only; deliver's own failure stays on its thread. */
    private static void once(AtomicBoolean done, Consumer<String> deliver, String out) {
        if (!done.compareAndSet(false, true)) return;
        try {
            deliver.accept(out);
        } catch (Throwable t) {
            // the answer is given once or not at all; nothing to retry
        }
    }
}
