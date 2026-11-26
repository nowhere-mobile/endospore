import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.HashSet;
import java.util.Set;

/** NWP-20261211-19: what a gate issue report carries for the backlog row "An issue report counts the gate's "may not
 *  have been saved" notices but not why or when each was posted, so the cause is lost once logcat rotates". Runs
 *  GateLossLog's ring, formatters and reason mapping (compiled without put, executed: C1-C7), then pins the callers and
 *  the report call that cannot run without Android (P1-P6), on their source with comments removed.
 *  The cases run in order: C4 needs the ring still empty, and C1-C3 each read what the case before left.
 *  args: <chooser java dir>. Exits 1 on any failed case or pin. */
public final class GateLossLogCases {
    private static int fails = 0;

    /** 2026-11-18T22:06:19Z: the post time of the loss notice frankel's report counted (the backlog row). */
    static final long T = 1795039579000L;

    static final String[] KEYS = {"gate_loss_recent", "gate_loss_active"};

    private static void ok(boolean cond, String what) {
        if (cond) {
            System.out.println("  ok    " + what);
        } else {
            System.out.println("  FAIL  " + what);
            fails++;
        }
    }

    private static void eq(String what, Object got, Object want) {
        boolean same = String.valueOf(want).equals(String.valueOf(got));
        ok(same, what + (same ? "" : ": got [" + got + "], want [" + want + "]"));
    }

    private static String read(String p) throws Exception {
        return new String(Files.readAllBytes(Paths.get(p)), StandardCharsets.UTF_8);
    }

    /** src without comments: // to the end of a line and block comments, never inside a string or char literal. */
    static String code(String src) {
        StringBuilder b = new StringBuilder();
        boolean str = false, chr = false, line = false, blk = false;
        for (int i = 0; i < src.length(); i++) {
            char c = src.charAt(i), d = i + 1 < src.length() ? src.charAt(i + 1) : '\0';
            if (line) { if (c == '\n') { line = false; b.append(c); } continue; }
            if (blk) { if (c == '*' && d == '/') { blk = false; i++; } continue; }
            if (str || chr) {
                b.append(c);
                if (c == '\\') { b.append(d); i++; continue; }
                if ((str && c == '"') || (chr && c == '\'')) { str = false; chr = false; }
                continue;
            }
            if (c == '/' && d == '/') { line = true; i++; continue; }
            if (c == '/' && d == '*') { blk = true; i++; continue; }
            if (c == '"') str = true;
            else if (c == '\'') chr = true;
            b.append(c);
        }
        return b.toString();
    }

    /** The body of the method whose signature contains sig, through its closing brace; "" when absent. */
    static String body(String src, String sig) {
        int i = src.indexOf(sig);
        if (i < 0) return "";
        int depth = 0;
        for (int j = src.indexOf('{', i); j >= 0 && j < src.length(); j++) {
            char c = src.charAt(j);
            if (c == '{') depth++;
            if (c == '}' && --depth == 0) return src.substring(i, j + 1);
        }
        return "";
    }

    static int count(String hay, String needle) {
        int n = 0;
        for (int i = hay.indexOf(needle); i >= 0; i = hay.indexOf(needle, i + needle.length())) n++;
        return n;
    }

    /** Calls of the 4-argument postLossNotice in src: "postLossNotice(" whose argument list holds three top-level
     *  commas, its declaration excluded. */
    static int fourArgCalls(String src) {
        int n = 0;
        for (int i = src.indexOf("postLossNotice("); i >= 0; i = src.indexOf("postLossNotice(", i + 1)) {
            int before = src.lastIndexOf('\n', i);
            if (src.substring(before + 1, i).contains("static void ")) continue; // a declaration
            int depth = 0, commas = 0;
            for (int j = i + "postLossNotice".length(); j < src.length(); j++) {
                char c = src.charAt(j);
                if (c == '(') depth++;
                else if (c == ')' && --depth == 0) break;
                else if (c == ',' && depth == 1) commas++;
            }
            if (commas == 3) n++;
        }
        return n;
    }

    public static void main(String[] a) throws Exception {
        String dir = a[0];
        String sms = code(read(dir + "/SmsDeliverReceiver.java"));
        String wap = code(read(dir + "/WapPushDeliverReceiver.java"));
        String ca = code(read(dir + "/ChooserActivity.java"));
        String gll = code(read(dir + "/GateLossLog.java"));

        System.out.println("-- (a) the ring and its formatters, executed (time zone " + java.util.TimeZone.getDefault().getID() + ")");
        ok(!"UTC".equals(java.util.TimeZone.getDefault().getID()), "C0 the cases run in a time zone that is not UTC");
        eq("C4 an empty ring reads none", GateLossLog.format(), "none");
        GateLossLog.note(GateLossLog.ERR, "sms", T);
        eq("C1 one ERR text at the frankel post time", GateLossLog.format(), "err sms 2026-11-18T22:06:19Z");
        for (int i = 1; i <= 8; i++) GateLossLog.note(GateLossLog.PARTIAL, "call", T + i * 1000L);
        String nine = GateLossLog.format();
        String[] e = nine.split(", ");
        eq("C2 nine notes keep 8", e.length, 8);
        eq("C2 the newest first", e[0], "partial call 2026-11-18T22:06:27Z");
        eq("C2 the oldest kept last", e[e.length - 1], "partial call 2026-11-18T22:06:20Z");
        ok(!nine.contains("err sms"), "C2 the first note, the oldest of nine, is dropped");
        GateLossLog.note("a free text +4915112345678", "fax", T);
        eq("C3 an unknown reason and kind read other", GateLossLog.format().split(", ")[0], "other other 2026-11-18T22:06:19Z");
        eq("C3 reasonOf(null)", GateLossLog.reasonOf(null), "other");
        eq("C3 kindOf(null)", GateLossLog.kindOf(null), "other");
        eq("C3 kindOf(mms)", GateLossLog.kindOf("mms"), "mms");
        eq("C3 kindOf(call)", GateLossLog.kindOf("call"), "call");

        String[][] want = {
            {GateLossLog.ERR, "err"}, {GateLossLog.NO_ANSWER, "no_answer"}, {GateLossLog.UNRESOLVED, "unresolved"},
            {GateLossLog.FULL, "full"}, {GateLossLog.PARTIAL, "partial"}, {GateLossLog.MMS_DOWNLOAD, "mms_download"},
            {GateLossLog.MMS_NO_SIM, "mms_no_sim"}, {GateLossLog.HANDOFF, "handoff"},
        };
        Set<String> words = new HashSet<>();
        for (String[] w : want) {
            eq("C5 the constant " + w[1], w[0], w[1]);
            eq("C5 reasonOf keeps " + w[1], GateLossLog.reasonOf(w[0]), w[1]);
            words.add(w[1]);
        }
        eq("C5 eight distinct reason words", words.size(), 8);
        for (String r : new String[]{null, "ERR", "UNRESOLVED", "FULL", "OK", "NONE"})
            ok(words.contains(GateLossLog.forReply(r)) || "other".equals(GateLossLog.forReply(r)),
                    "C5 forReply(" + r + ") is a reason word or other");

        eq("C6 no active notice reads none", GateLossLog.formatActive(new String[0], new String[0], new long[0]), "none");
        eq("C6 a posted loss notice's own extras, in the report with its reason",
                GateLossLog.formatActive(new String[]{"full"}, new String[]{"message"}, new long[]{T}),
                "full message 2026-11-18T22:06:19Z");
        eq("C6 an older notice without a reason reads unknown, newest first",
                GateLossLog.formatActive(new String[]{null, "handoff"}, new String[]{"call", "call"}, new long[]{T, T + 60_000L}),
                "handoff call 2026-11-18T22:07:19Z, unknown call 2026-11-18T22:06:19Z");
        eq("C6 a foreign reason or kind reads other",
                GateLossLog.formatActive(new String[]{"x 1234567"}, new String[]{"x"}, new long[]{T}),
                "other other 2026-11-18T22:06:19Z");
        String[] r10 = new String[10], k10 = new String[10];
        long[] w10 = new long[10];
        for (int i = 0; i < 10; i++) { r10[i] = "err"; k10[i] = "message"; w10[i] = T + i * 1000L; }
        String act = GateLossLog.formatActive(r10, k10, w10);
        eq("C6 at most 8 active notices", act.split(", ").length, 8);
        ok(act.startsWith("err message 2026-11-18T22:06:28Z"), "C6 the active notices newest first");

        System.out.println("-- (b) the reason mapping, executed (P1)");
        eq("P1 no reply -> no_answer", GateLossLog.forReply(null), GateLossLog.NO_ANSWER);
        eq("P1 ERR -> err", GateLossLog.forReply("ERR"), GateLossLog.ERR);
        eq("P1 UNRESOLVED -> unresolved", GateLossLog.forReply("UNRESOLVED"), GateLossLog.UNRESOLVED);
        eq("P1 FULL -> full", GateLossLog.forReply("FULL"), GateLossLog.FULL);

        System.out.println("-- (c) the callers and the report, pinned in source (comments removed)");
        String settle = body(sms, "static int settle(Context ctx, TelArrival.Reply r, String kind, int callType, String iccid, String from,");
        ok(settle.contains("(r == null || !\"private\".equals(r.vis))) postLossNotice(ctx, kind, callType, aid, GateLossLog.forReply(r == null ? null : r.kind));"),
                "P1 settle's failure branch passes forReply of the final reply (null when none)");
        int pb = settle.indexOf("if (r.partial) {");
        String partial = pb < 0 ? "" : body(settle.substring(pb), "if (r.partial) {");
        ok(partial.contains("if (partialLoss(r, TelArrival.knownPrivate(iccid))) postLossNotice(ctx, kind, callType, aid, GateLossLog.PARTIAL);"),
                "P1 settle's partial branch passes PARTIAL");
        eq("P1 settle posts the loss notice twice, each with a reason", count(settle, "postLossNotice(") - fourArgCalls(settle), 2);

        String dl = body(sms, "static void postDownloadLoss(Context ctx, int subId, String aid)");
        ok(dl.contains("postLossNotice(ctx, \"mms\", 0, aid, GateLossLog.MMS_DOWNLOAD);"), "P2 postDownloadLoss passes MMS_DOWNLOAD");
        ok(wap.contains("SmsDeliverReceiver.postLossNotice(app, \"mms\", 0, aid, GateLossLog.MMS_NO_SIM);"),
                "P2 an MMS with no identifiable SIM passes MMS_NO_SIM");

        String five = body(sms, "static void postLossNotice(Context ctx, String kind, int callType, String aid, String reason)");
        int note = five.indexOf("GateLossLog.note(reason, kind, System.currentTimeMillis());");
        int notify = five.indexOf("nm.notify(TEL_LOSS_TAG,");
        ok(note >= 0 && notify > note, "P3 the 5-argument postLossNotice notes the post before nm.notify");
        ok(five.contains("nx.putString(\"nowhere_reason\", GateLossLog.reasonOf(reason));"), "P3 the notice carries nowhere_reason");
        String four = body(sms, "static void postLossNotice(Context ctx, String kind, int callType, String aid) {");
        ok(four.contains("postLossNotice(ctx, kind, callType, aid, GateLossLog.HANDOFF);"), "P4 the 4-argument form passes HANDOFF");

        // P4: the 4-argument form's only caller in src/ is NowhereCallControlService (a failed call hand-off).
        int others = 0;
        StringBuilder where = new StringBuilder();
        try (java.util.stream.Stream<java.nio.file.Path> s = Files.list(Paths.get(dir))) {
            for (java.nio.file.Path p : (Iterable<java.nio.file.Path>) s.sorted()::iterator) {
                String f = p.getFileName().toString();
                if (!f.endsWith(".java")) continue;
                int n = fourArgCalls(code(read(p.toString())));
                if (f.equals("NowhereCallControlService.java")) {
                    eq("P4 NowhereCallControlService calls the 4-argument form once", n, 1);
                } else if (n > 0) {
                    others += n;
                    where.append(' ').append(f);
                }
            }
        }
        ok(others == 0, "P4 no other source calls the 4-argument form" + (others == 0 ? "" : ":" + where));

        String gate = body(ca, "private String gateReportJson(");
        int gne = gate.indexOf("GateNoticeEvidence.put(this, st);");
        int glp = gate.indexOf("GateLossLog.put(this, st);");
        ok(gne >= 0 && glp > gne, "P5 gateReportJson calls GateLossLog.put(this, st) after GateNoticeEvidence.put");
        eq("P5 gateReportJson calls it once", count(gate, "GateLossLog.put("), 1);

        String put = body(gll, "static void put(");
        ok(!put.isEmpty(), "P6 GateLossLog holds static void put(");
        Set<Integer> tries = new HashSet<>();
        boolean own = true;
        for (String k : KEYS) {
            int at = put.indexOf("\"" + k + "\"");
            int t = at < 0 ? -1 : put.lastIndexOf("try {", at);
            if (t < 0 || !tries.add(t)) {
                own = false;
                System.out.println("        " + k + ": no try of its own");
            }
            ok(put.contains("putQuiet(st, \"" + k + "\", \"unreadable\");"), "P6 a failed read writes " + k + "=unreadable");
        }
        ok(own, "P6 each key is written inside its own try {");
        for (String w : new String[]{"getString(\"nowhere_reason\")", "getString(\"nowhere_kind\")", ".when", "SmsDeliverReceiver.TEL_LOSS_TAG.equals(s.getTag())"})
            ok(put.contains(w), "P6 put() reads [" + w + "]");
        for (String w : new String[]{"EXTRA_TITLE", "EXTRA_TEXT", "getId(", "cancel", "notify", "Log."})
            ok(!put.contains(w), "P6 put() reads no text or id and changes nothing: no [" + w + "]");

        if (fails > 0) {
            System.out.println(fails + " FAILED");
            System.exit(1);
        }
        System.out.println("all passed");
    }
}
