package com.nowhere.chooser;

import android.content.Context;
import java.nio.charset.StandardCharsets;
import java.util.HashSet;
import java.util.Map;
import java.util.TreeMap;
import org.json.JSONArray;
import org.json.JSONObject;

/** Runs the shipped TelIngest.deliverMms against a model of the message provider that can stop the app at any question
 *  (test-mms-ingest-plan-java.sh cuts the methods out of TelIngest.java by name). A sealed copy goes only once mmsExists
 *  finds its message (TelSub.ackable, readBackRows), so mmsExists must not find one that is not whole. */
public final class DeliverMmsCases {
    static final long WHEN = 1798101320000L;
    static int bad;

    static void check(boolean ok, String id, String what, String got) {
        System.out.println(ok ? "ok " + id + " " + what : "FAIL " + id + " " + what + ": " + got);
        if (!ok) bad++;
    }

    /** One message of the wire: parts are {type, content}. */
    static void message(String name, String[]... parts) {
        JSONArray a = new JSONArray();
        for (String[] p : parts) {
            JSONObject o = new JSONObject();
            o.m.put("ct", p[0]);
            o.m.put("data", java.util.Base64.getEncoder().encodeToString(p[1].getBytes(StandardCharsets.UTF_8)));
            a.l.add(o);
        }
        JSONObject o = new JSONObject();
        o.m.put("from", "+12025550122");
        o.m.put("parts", a);
        JSONObject.known.put(name, o);
    }

    static boolean deliver(Context c, String name) {
        String j = java.util.Base64.getEncoder().encodeToString(name.getBytes(StandardCharsets.UTF_8));
        return TelIngest.deliverMms(c, new String[]{ "mms", Long.toString(WHEN), j }, new HashSet<>(), new int[1],
                TelSub.Sims.NONE, new TelSub.Tally(), new TelSeen());
    }

    static boolean found(Context c) { return Boolean.TRUE.equals(TelIngest.mmsExists(c, WHEN)); }

    /** "whole": one message with its sender and every part, each with its content, and nothing else in the tables. */
    static String state(Context c, int parts) {
        TreeMap<Long, Map<String, String>> pdu = c.cr.table("pdu"), part = c.cr.table("part");
        int full = 0;
        for (Map<String, String> r : part.values()) {
            boolean here = !pdu.isEmpty() && Long.toString(pdu.firstKey()).equals(r.get("mid"));
            if (here && (r.get("text") != null || r.get("bytes") != null)) full++;
        }
        boolean whole = pdu.size() == 1 && part.size() == parts && full == parts && c.cr.table("addr").size() == 1;
        return whole ? "whole" : pdu.size() + " message(s), " + full + " of " + parts + " parts with content, " + part.size()
                + " part row(s), " + c.cr.table("addr").size() + " sender(s)";
    }

    public static void main(String[] a) {
        String[] smil = { "application/smil", "<smil/>" }, text = { "text/plain", "hello" }, image = { "image/jpeg", "picture" };
        message("text", smil, text);
        message("picture", smil, image, text);
        for (String name : new String[]{ "text", "picture" }) {
            int parts = name.equals("text") ? 2 : 3;
            String early = "", after = "";
            int stops = 0;
            for (int at = 0; ; at++) {
                Context c = new Context();
                c.cr.stopAt = at;
                deliver(c, name);
                boolean ended = c.cr.asked < at; // it needed fewer questions: the delivery ran to its end
                c.cr.stopAt = -1;
                if (ended) break;
                stops++;
                if (found(c) && !state(c, parts).equals("whole")) early += " [" + at + "] " + state(c, parts) + ";";
                boolean ok = deliver(c, name); // the sealed copy is still there: the next sign-in delivers it again
                if (!ok || !found(c) || !state(c, parts).equals("whole")) after += " [" + at + "] " + state(c, parts) + ";";
            }
            check(stops > 5 && early.isEmpty(), "R1", name + ": a delivery stopped at any of " + stops
                    + " questions leaves no message that is found and not whole", early);
            check(stops > 5 && after.isEmpty(), "R2", name + ": the next delivery leaves the message whole, once", after);

            Context c = new Context();
            TelIngest.notices.clear();
            boolean one = deliver(c, name), two = deliver(c, name);
            check(one && two && found(c) && state(c, parts).equals("whole") && TelIngest.notices.size() == 1, "R3",
                    name + ": a message that is delivered again is there once, with one notice", state(c, parts) + ", "
                            + TelIngest.notices.size() + " notice(s)");

            c = new Context();
            TelIngest.notices.clear();
            c.cr.refuseNaming = true;
            boolean said = deliver(c, name);
            check(!said && !found(c) && TelIngest.notices.isEmpty(), "R4", name
                    + ": a message that could not take its id is not reported as delivered", said + ", found " + found(c) + ", "
                    + TelIngest.notices.size() + " notice(s)");
            c.cr.refuseNaming = false;
            check(deliver(c, name) && found(c) && state(c, parts).equals("whole"), "R4", name
                    + ": ... and the next delivery leaves it whole, once", state(c, parts));
        }
        check(!android.provider.Telephony.Threads.besideHalf, "R5",
                "the conversation is looked up after the rest of a cut-off delivery is gone", "looked up before");
        System.exit(bad == 0 ? 0 : 1);
    }
}
