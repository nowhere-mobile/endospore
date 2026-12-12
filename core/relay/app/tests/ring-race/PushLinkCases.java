import com.nowhere.relay.push.OpenReply;
import com.nowhere.relay.push.PushLink;

import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Base64;

/**
 * NWP-20261220-17: PushLink (the relay app's NowherePush token, docs/call-relay.md 4.3) and OpenReply (RELAY-OPEN's
 * reply line, core/agent/relay_open.go), compiled unchanged from core/relay/app/src. Each assertion prints its name; a
 * failing one prints "FAIL <name>: ..." and the run exits 1.
 */
public final class PushLinkCases {

    static int failed = 0, passed = 0;

    static void check(String name, boolean ok, String detail) {
        if (ok) { passed++; System.out.println("ok   " + name); }
        else { failed++; System.out.println("FAIL " + name + ": " + detail); }
    }

    static String b64(String s) { return Base64.getEncoder().encodeToString(s.getBytes(StandardCharsets.UTF_8)); }

    static String rep(char c, int n) { char[] a = new char[n]; Arrays.fill(a, c); return new String(a); }

    public static void main(String[] args) {
        // Token: 32 lowercase hex, fresh each time.
        String t = PushLink.mintToken(), t2 = PushLink.mintToken();
        check("TokenShape", t.matches("[0-9a-f]{32}"), "token is not 32 lowercase hex: length " + t.length());
        check("TokenFresh", !t.equals(t2), "two minted tokens are equal");

        // MessageToken: only the stored token, and only with a token stored.
        byte[] ring = new byte[572];
        check("MessageToken.right", PushLink.messageOk(t, t, ring), "the stored token and 572 bytes were refused");
        check("MessageToken.wrong", !PushLink.messageOk(t, t2, ring), "a wrong token was accepted");
        check("MessageToken.none", !PushLink.messageOk(t, null, ring), "a missing token was accepted");
        check("MessageToken.unstored", !PushLink.messageOk(null, t, ring) && !PushLink.messageOk("", "", ring),
                "a message was accepted with no token stored");
        // MessageSize: exactly relayRingSealedSize.
        check("MessageSize.571", !PushLink.messageOk(t, t, new byte[571]), "571 bytes were accepted");
        check("MessageSize.573", !PushLink.messageOk(t, t, new byte[573]), "573 bytes were accepted");
        check("MessageSize.null", !PushLink.messageOk(t, t, null), "no bytes were accepted");

        // Endpoint: relayEndpointOK's rule, for the stored token only.
        String ok = "https://push.example/up/abc";
        check("Endpoint.ok", PushLink.endpointOk(t, t, ok), "a plain https endpoint was refused");
        check("Endpoint.token", !PushLink.endpointOk(t, t2, ok), "an endpoint with a wrong token was accepted");
        String[][] bad = {
            {"http", "http://push.example/up"}, {"bare", "https://"}, {"empty", ""}, {"null", null},
            {"space", "https://push.example/a b"}, {"pipe", "https://push.example/a|b"},
            {"tab", "https://push.example/a\tb"}, {"control", "https://push.example/a\u0001b"},
            {"del", "https://push.example/a\u007fb"}, {"nbsp", "https://push.example/a b"},
            {"nel", "https://push.example/a\u0085b"}, {"ideographic", "https://push.example/a　b"},
            {"fffd", "https://push.example/a�b"}, {"surrogate", "https://push.example/a\ud800b"},
            {"1025", "https://" + rep('a', 1025 - 8)}, {"1025utf8", "https://" + rep('a', 1015) + "é"},
        };
        for (String[] b : bad) {
            check("Endpoint.refused." + b[0], !PushLink.endpointOk(t, t, b[1]), "accepted");
        }
        check("Endpoint.1024", PushLink.endpointOk(t, t, "https://" + rep('a', 1024 - 8)), "1024 bytes were refused");
        check("Endpoint.unicode", PushLink.endpointOk(t, t, "https://push.example/é😀"),
                "a non-ASCII endpoint was refused");

        // StateParse (L1, NWP-20261227-13): "on <b64 blob>" registers on that blob, "on -" and a bare "on" (an older
        // chooser) register with none, "off" unregisters, everything else (a bad blob included) is NOTHING.
        String gw = "Gw_token-1", sec = "Stream_secret-2", blob = "nr1|" + gw + "|" + sec + "|" + ok;
        PushLink.State st = PushLink.stateParse("on " + b64(blob));
        check("StateParse.blob", st.act == PushLink.StateAct.REGISTER && blob.equals(st.blob),
                "on <b64 blob> is not REGISTER with that blob: " + st.act);
        st = PushLink.stateParse("on -");
        check("StateParse.dash", st.act == PushLink.StateAct.REGISTER && st.blob == null, "on - is " + st.act);
        st = PushLink.stateParse("on");
        check("StateParse.bare", st.act == PushLink.StateAct.REGISTER && st.blob == null, "on is " + st.act);
        st = PushLink.stateParse("off");
        check("StateParse.off", st.act == PushLink.StateAct.UNREGISTER && st.blob == null, "off is " + st.act);
        String[][] nothing = {
            {"unknown", "unknown"}, {"empty", ""}, {"null", null}, {"ON", "ON"}, {"on.space", "on "},
            {"OK", "OK"}, {"on.dash.extra", "on - x"}, {"on.twospace", "on  " + b64(blob)},
            {"on.badb64", "on !!notbase64!!"}, {"on.b64.unpadded", "on " + b64(blob).replace("=", "") + "x"},
            {"on.pipe", "on " + b64(blob + "|x")}, {"on.notblob", "on " + b64("hello")},
            {"on.trailing", "on " + b64(blob) + " "}, {"on.newline", "on " + b64(blob) + "\n"},
            {"on.utf8", "on " + Base64.getEncoder().encodeToString(new byte[] {'n', 'r', '1', '|', (byte) 0xff})},
            {"off.blob", "off " + b64(blob)},
        };
        for (String[] n : nothing) {
            st = PushLink.stateParse(n[1]);
            check("StateParse.nothing." + n[0], st.act == PushLink.StateAct.NOTHING && st.blob == null,
                    "it does something: " + st.act);
        }

        // BlobOk (L2): THE BLOB, nr1|<gateway token>|<stream secret>|<endpoint>, as RELAYVb's parser reads it.
        String t64 = rep('a', 64);
        check("BlobOk.ok", PushLink.blobOk(blob), "a plain blob was refused");
        check("BlobOk.one", PushLink.blobOk("nr1|a|b|" + ok), "1-character tokens were refused");
        check("BlobOk.64", PushLink.blobOk("nr1|" + t64 + "|" + t64 + "|" + ok), "64-character tokens were refused");
        check("BlobOk.unicode", PushLink.blobOk("nr1|a|b|https://push.example/é😀"), "a non-ASCII endpoint was refused");
        // The longest legal blob: 64-character tokens and a 1024-byte endpoint, 1158 bytes, inside the 1200-byte bound.
        String head = "nr1|" + t64 + "|" + t64 + "|https://";
        String longest = head + rep('a', 1024 - 8);
        check("BlobOk.longest", longest.length() == 1158 && PushLink.blobOk(longest), "the longest legal blob was refused");
        String at1200 = head + rep('a', 1200 - head.length());
        String[][] badBlobs = {
            {"null", null}, {"empty", ""}, {"version", "nr2|" + gw + "|" + sec + "|" + ok},
            {"VERSION", "NR1|" + gw + "|" + sec + "|" + ok}, {"three", "nr1|" + gw + "|" + ok},
            {"five", "nr1|" + gw + "|" + sec + "|" + ok + "|x"}, {"pipe.trailing", blob + "|"},
            {"gw.empty", "nr1||" + sec + "|" + ok}, {"sec.empty", "nr1|" + gw + "||" + ok},
            {"ep.empty", "nr1|" + gw + "|" + sec + "|"}, {"gw.65", "nr1|" + t64 + "a|" + sec + "|" + ok},
            {"sec.65", "nr1|" + gw + "|" + t64 + "a|" + ok}, {"gw.dot", "nr1|a.b|" + sec + "|" + ok},
            {"gw.space", "nr1|a b|" + sec + "|" + ok}, {"sec.plus", "nr1|" + gw + "|a+b|" + ok},
            {"sec.unicode", "nr1|" + gw + "|aé|" + ok}, {"gw.nl", "nr1|a\n|" + sec + "|" + ok},
            {"ep.http", "nr1|" + gw + "|" + sec + "|http://push.example/up"},
            {"ep.space", "nr1|" + gw + "|" + sec + "|https://push.example/a b"},
            {"ep.control", "nr1|" + gw + "|" + sec + "|https://push.example/a\u0001"},
            {"ep.surrogate", "nr1|" + gw + "|" + sec + "|https://push.example/a\ud800"},
            {"leading.space", " " + blob}, {"trailing.nl", blob + "\n"},
            {"1201", at1200 + "a"}, {"1201utf8", head + rep('a', 1200 - head.length() - 1) + "é"},
        };
        for (String[] b : badBlobs) {
            check("BlobOk.refused." + b[0], !PushLink.blobOk(b[1]), "accepted");
        }

        // GatewayToken (L3): the second field of a valid blob, else "-".
        check("GatewayToken.ok", gw.equals(PushLink.gatewayToken(blob)), "not the gateway token");
        check("GatewayToken.one", "a".equals(PushLink.gatewayToken("nr1|a|b|" + ok)), "not the 1-character token");
        for (String[] b : badBlobs) {
            check("GatewayToken.none." + b[0], "-".equals(PushLink.gatewayToken(b[1])), "not -");
        }
        // The base64 round trip RELAY_PUSH's answer takes.
        check("BlobB64.roundtrip", blob.equals(PushLink.decodeBlob(PushLink.encodeBlob(blob))),
                "a blob does not survive encodeBlob then decodeBlob");
        check("BlobB64.refused", PushLink.decodeBlob(null) == null && PushLink.decodeBlob("") == null
                && PushLink.decodeBlob("own") == null && PushLink.decodeBlob("bad") == null
                && PushLink.decodeBlob(b64(blob + "|x")) == null, "a non-blob answer decoded");

        // RetrySchedule (NWP-20261226-02): after `asked` asks answered neither on nor off, 20 s while asked < 6, 60 s
        // while asked < 34, then -1 (stop); a negative count is -1.
        for (int a = 0; a <= 5; a++) {
            check("RetrySchedule." + a, PushLink.retryDelayMs(a) == 20000L, "not 20000: " + PushLink.retryDelayMs(a));
        }
        for (int a = 6; a <= 33; a++) {
            check("RetrySchedule." + a, PushLink.retryDelayMs(a) == 60000L, "not 60000: " + PushLink.retryDelayMs(a));
        }
        for (int a : new int[] {34, 100, Integer.MAX_VALUE, -1, Integer.MIN_VALUE}) {
            check("RetrySchedule." + a, PushLink.retryDelayMs(a) == -1L, "not -1 (stop): " + PushLink.retryDelayMs(a));
        }

        // OpenRing: the five fields round-trip.
        String cid = "0123456789abcdef0123456789abcdef", rv = "fedcba9876543210fedcba9876543210";
        OpenReply r = OpenReply.parse("OK ring " + cid + " " + rv + " 1764400000000 " + b64("Work SIM é")
                + " " + b64("+15551234567"));
        check("OpenRing", r.kind == OpenReply.Kind.RING && r.callId.equals(cid) && r.rvId.equals(rv)
                && r.timeMs == 1764400000000L && r.label.equals("Work SIM é") && r.number.equals("+15551234567"),
                "kind " + r.kind);
        r = OpenReply.parse("OK ring " + cid + " " + rv + " 18446744073709551615 " + b64("L") + " " + b64("N") + "\n");
        check("OpenRing.newline.maxtime", r.kind == OpenReply.Kind.RING && r.timeMs == -1L, "kind " + r.kind);
        r = OpenReply.parse("OK ring " + cid + " " + rv + " 5  ");
        check("OpenRing.empty", r.kind == OpenReply.Kind.RING && r.label.isEmpty() && r.number.isEmpty(),
                "kind " + r.kind);
        r = OpenReply.parse("OK ring " + cid + " " + rv + " 5 !!! " + Base64.getEncoder().encodeToString(
                new byte[] {(byte) 0xff, (byte) 0xfe}));
        check("OpenRing.undecodable", r.kind == OpenReply.Kind.RING && r.label.isEmpty() && r.number.isEmpty(),
                "kind " + r.kind + ", text not blanked");
        // OpenCancel
        r = OpenReply.parse("OK cancel " + cid);
        check("OpenCancel", r.kind == OpenReply.Kind.CANCEL && r.callId.equals(cid), "kind " + r.kind);
        // OpenNone: every refusal and every malformed line.
        String[][] none = {
            {"ERR-OFF", "ERR-OFF"}, {"ERR-NOTRING", "ERR-NOTRING"}, {"ERR-NOMATCH", "ERR-NOMATCH"}, {"ERR", "ERR"},
            {"DENIED", "DENIED"}, {"empty", ""}, {"null", null},
            {"cancel.extra", "OK cancel " + cid + " x"}, {"ring.extra", "OK ring " + cid + " " + rv + " 5 a b c"},
            {"ring.short", "OK ring " + cid + " " + rv + " 5 " + b64("L")},
            {"ring.time", "OK ring " + cid + " " + rv + " -5 " + b64("L") + " " + b64("N")},
            {"ring.time.over", "OK ring " + cid + " " + rv + " 18446744073709551616 " + b64("L") + " " + b64("N")},
            {"ring.rv.upper", "OK ring " + cid + " " + rv.toUpperCase() + " 5 " + b64("L") + " " + b64("N")},
        };
        for (String[] n : none) {
            check("OpenNone." + n[0], OpenReply.parse(n[1]).kind == OpenReply.Kind.NONE, "not NONE");
        }
        // OpenId: an uppercase or a 31-character call id is NONE.
        check("OpenId.upper", OpenReply.parse("OK cancel " + cid.toUpperCase()).kind == OpenReply.Kind.NONE
                && OpenReply.parse("OK ring " + cid.toUpperCase() + " " + rv + " 5 " + b64("L") + " " + b64("N")).kind
                == OpenReply.Kind.NONE, "an uppercase call id was accepted");
        check("OpenId.31", OpenReply.parse("OK cancel " + cid.substring(1)).kind == OpenReply.Kind.NONE,
                "a 31-character call id was accepted");

        System.out.println("push-link: " + passed + " passed, " + failed + " failed");
        System.exit(failed == 0 ? 0 : 1);
    }
}
