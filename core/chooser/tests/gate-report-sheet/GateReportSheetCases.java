package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.Arrays;
import java.util.List;

import com.nowhere.chooser.PopupSheet.Button;
import com.nowhere.chooser.PopupSheet.Confirm;
import com.nowhere.chooser.PopupSheet.Line;
import com.nowhere.chooser.PopupSheet.Style;
import com.nowhere.chooser.PopupSheet.Tone;

/** NWP-20261211-21: the gate's Report a device issue on one live sheet. C1-C2 check GateReportSheets and the shared
 *  ReportRepairSheets words; S1-S5 read ChooserActivity.java (args[0]) with its comments removed and braces counted
 *  outside string and char literals, so a commented-out line counts as absent. Each failure line names its case.
 *  Exit 1 when any case fails. */
final class GateReportSheetCases {
    /** The five failure sentences of renderGateReportResult on main 207ddf311, before this slice (:7065-7070). */
    private static final String NOGW_TODAY = "Support reporting isn't available on this device.";
    private static final String DISABLED_TODAY = "Support isn't accepting reports right now. Try again later.";
    private static final String TOOBIG_TODAY = "The report was too large to send.";
    private static final String NET_TODAY = "Couldn't reach support. Check your connection and try again.";
    private static final String OTHER_TODAY_START = "Couldn't send the report (";
    private static final String OTHER_TODAY_END = ").";

    private static final String TICKET = "NW-0123456789ab";
    private static final String REPORT = "private View buildReportScreen()";
    private static final String ANSWER = "private void renderGateReportResult(";
    private static final String SEND_ON = "private void sendGateReportOn(";
    private static final String SEND_CLICK = "send.setOnClickListener(";
    private static final String BUILDER = "AlertDialog.Builder";
    private static final String ATTACHED = "root.isAttachedToWindow()";
    private static final String DETACHED_CLOSE = "if (!root.isAttachedToWindow()) { if (sheet != null) sheet.close(); return; }";
    private static final String DONE_CHECK = "if (root.isAttachedToWindow()) setContentView(buildReportScreen());";
    private static final String SENT_SHEET = "sheet.confirm(GateReportSheets.reportSent(ticket), new Runnable[] { () -> {";
    private static final String RETRY = "ReportRepairSheets.retryable(reply)\n                ? new Runnable[] { SheetDialog.inPlace(() -> {";

    private static int failed;

    private static void check(String name, boolean ok) {
        if (ok) return;
        failed++;
        System.out.println("  FAIL  " + name);
    }

    private interface Pin { boolean holds(); }

    /** A pin whose anchor is gone fails. It does not pass and it does not stop the other pins. */
    private static void pin(String name, Pin p) {
        boolean ok;
        try {
            ok = p.holds();
        } catch (IllegalStateException e) {
            System.out.println("        " + name + ": " + e.getMessage());
            ok = false;
        }
        check(name, ok);
    }

    private static boolean button(Confirm c, int i, String label, Style style) {
        if (c.buttons.size() <= i) return false;
        Button b = c.buttons.get(i);
        return b != null && label.equals(b.label) && b.style == style;
    }

    private static boolean lines(Confirm c, String... want) {
        if (c.lines.size() != want.length) return false;
        for (int i = 0; i < want.length; i++) {
            Line l = c.lines.get(i);
            if (l == null || !want[i].equals(l.text) || l.linkKey != null) return false;
        }
        return true;
    }

    // ---- the source reader (as tests/line-report-preset-sheets/LineReportPresetSheetsCases.java) ----

    /** The end of the string or char literal that opens at i, past its closing quote. */
    private static int literalEnd(String s, int i) {
        char q = s.charAt(i);
        for (int j = i + 1; j < s.length(); j++) {
            char c = s.charAt(j);
            if (c == '\\') j++;
            else if (c == q) return j + 1;
        }
        return s.length();
    }

    /** src with its // and block comments removed. Literals stay as they are. */
    private static String code(String src) {
        StringBuilder out = new StringBuilder(src.length());
        int i = 0;
        while (i < src.length()) {
            char c = src.charAt(i);
            if (c == '"' || c == '\'') {
                int e = literalEnd(src, i);
                out.append(src, i, e);
                i = e;
            } else if (src.startsWith("//", i)) {
                int e = src.indexOf('\n', i);
                i = e < 0 ? src.length() : e;
            } else if (src.startsWith("/*", i)) {
                int e = src.indexOf("*/", i + 2);
                i = e < 0 ? src.length() : e + 2;
            } else {
                out.append(c);
                i++;
            }
        }
        return out.toString();
    }

    private static int count(String text, String what) {
        int n = 0;
        for (int i = text.indexOf(what); i >= 0; i = text.indexOf(what, i + what.length())) n++;
        return n;
    }

    private static int once(String text, String head) {
        if (count(text, head) != 1) throw new IllegalStateException(count(text, head) + " x: " + head);
        return text.indexOf(head);
    }

    /** From start through the bracket that closes the first opening bracket at or after open; with stopAtSemicolon,
     *  through the first ; met outside every bracket instead. */
    private static String span(String text, int start, int open, boolean stopAtSemicolon) {
        int depth = 0;
        for (int i = open; i < text.length(); i++) {
            char c = text.charAt(i);
            if (c == '"' || c == '\'') {
                i = literalEnd(text, i) - 1;
                continue;
            }
            if (c == '{' || c == '(' || c == '[') depth++;
            if (c == '}' || c == ')' || c == ']') {
                depth--;
                if (!stopAtSemicolon && depth == 0) return text.substring(start, i + 1);
            }
            if (stopAtSemicolon && c == ';' && depth == 0) return text.substring(start, i + 1);
        }
        throw new IllegalStateException("unbalanced at " + start);
    }

    /** head, which occurs exactly once in text, through the } that closes its first {. */
    private static String blockAt(String text, String head) {
        int start = once(text, head);
        int open = text.indexOf('{', start);
        if (open < 0) throw new IllegalStateException("no block: " + head);
        return span(text, start, open, false);
    }

    /** head, which occurs exactly once in text, through the ; that ends its statement. */
    private static String statementAt(String text, String head) {
        int start = once(text, head);
        return span(text, start, start, true);
    }

    /** The lambda body whose "{" ends the one occurrence of head (head ends with "{"), braces included. */
    private static String lambdaAt(String text, String head) {
        int open = once(text, head) + head.length() - 1;
        return span(text, open, open, false);
    }

    /** The text after the one occurrence of head, with its leading whitespace removed. */
    private static String after(String text, String head) {
        return text.substring(once(text, head) + head.length()).stripLeading();
    }

    public static void main(String[] args) throws Exception {
        // ---- C1: the two models, word for word ----
        Confirm w = GateReportSheets.whatsSent();
        check("C1 whatsSent is routine", w.tone == Tone.ROUTINE);
        check("C1 whatsSent title is What's sent", "What's sent".equals(w.title));
        check("C1 whatsSent has an empty context", "".equals(w.context));
        check("C1 whatsSent has no line", w.lines.isEmpty());
        check("C1 whatsSent has one button", w.buttons.size() == 1);
        check("C1 whatsSent button 0 is Close, green", button(w, 0, "Close", Style.GREEN_FILLED));

        Confirm r = GateReportSheets.reportSent(TICKET);
        check("C1 reportSent is routine", r.tone == Tone.ROUTINE);
        check("C1 reportSent title is Report sent", "Report sent".equals(r.title)
                && ReportRepairSheets.SENT_TITLE.equals(r.title));
        check("C1 reportSent context holds the ticket", ("Thanks. Your reference is " + TICKET + ".").equals(r.context)
                && (ReportRepairSheets.SENT_CONTEXT_START + TICKET + ReportRepairSheets.SENT_CONTEXT_END).equals(r.context));
        check("C1 reportSent lines are KEPT, SENT_LINE_1, SENT_LINE_2", lines(r,
                "It's also kept in this screen's list.", ReportRepairSheets.SENT_LINE_1, ReportRepairSheets.SENT_LINE_2)
                && GateReportSheets.KEPT.equals("It's also kept in this screen's list."));
        check("C1 reportSent has one button", r.buttons.size() == 1);
        check("C1 reportSent button 0 is Done, green", button(r, 0, "Done", Style.GREEN_FILLED)
                && "Done".equals(GateReportSheets.DONE));

        List<String> v = PopupSheet.violations(w);
        check("C1 whatsSent breaks no popup rule " + v, v.isEmpty());
        v = PopupSheet.violations(r);
        check("C1 reportSent breaks no popup rule " + v, v.isEmpty());
        v = PopupSheet.violations(ReportRepairSheets.sending());
        check("C1 sending breaks no popup rule " + v, v.isEmpty());
        for (String reply : Arrays.asList("ERR-NOGW", "ERR-DISABLED", "ERR-TOOBIG", "ERR-NET", "", "ERR-X")) {
            v = PopupSheet.violations(ReportRepairSheets.failed(reply));
            check("C1 failed(\"" + reply + "\") breaks no popup rule " + v, v.isEmpty());
        }

        // ---- C2: the gate's five failure sentences are failureSentence's, character for character ----
        check("C2 ERR-NOGW", NOGW_TODAY.equals(ReportRepairSheets.failureSentence("ERR-NOGW")));
        check("C2 ERR-DISABLED", DISABLED_TODAY.equals(ReportRepairSheets.failureSentence("ERR-DISABLED")));
        check("C2 ERR-TOOBIG", TOOBIG_TODAY.equals(ReportRepairSheets.failureSentence("ERR-TOOBIG")));
        check("C2 ERR-NET", NET_TODAY.equals(ReportRepairSheets.failureSentence("ERR-NET")));
        check("C2 empty reply", NET_TODAY.equals(ReportRepairSheets.failureSentence("")));
        check("C2 null reply", NET_TODAY.equals(ReportRepairSheets.failureSentence(null)));
        check("C2 ERR-X", (OTHER_TODAY_START + "ERR-X" + OTHER_TODAY_END).equals(ReportRepairSheets.failureSentence("ERR-X")));

        // ---- S: ChooserActivity, comments removed ----
        String ca = code(new String(Files.readAllBytes(Paths.get(args[0])), StandardCharsets.UTF_8));

        pin("S1 buildReportScreen holds no AlertDialog.Builder", () -> !blockAt(ca, REPORT).contains(BUILDER));
        pin("S1 renderGateReportResult holds no AlertDialog.Builder", () -> !blockAt(ca, ANSWER).contains(BUILDER));

        pin("S2 the send click is confirmLive of gateSendReport, slot 0 inPlace(sendGateReportOn), slot 1 null", () -> {
            String click = statementAt(blockAt(ca, REPORT), SEND_CLICK);
            String head = "SheetDialog.confirmLive(this, LineReportPresetSheets.gateSendReport(), new Runnable[] {";
            String rest = after(click, head);
            String slot0Head = "SheetDialog.inPlace(() -> sendGateReportOn(sheet[0], ";
            if (!rest.startsWith(slot0Head)) throw new IllegalStateException("slot 0 is not " + slot0Head);
            String slot0 = span(rest, 0, rest.indexOf('('), false);
            return rest.substring(slot0.length()).stripLeading().startsWith(", null });")
                    && click.contains("final SheetDialog.Live[] sheet = new SheetDialog.Live[1];")
                    && !click.contains("SheetDialog.confirm(");
        });

        pin("S3 sendGateReportOn shows Sending report… before its thread and sends gateReportJson(noteText, false)", () -> {
            String m = blockAt(ca, SEND_ON);
            int progress = once(m, "sheet.progress(ReportRepairSheets.sending());");
            int thread = once(m, "new Thread(");
            return progress < thread
                    && m.indexOf("send.setEnabled(false);") >= 0 && m.indexOf("send.setEnabled(false);") < thread
                    && count(m, "sendDaemon(\"REPORT-ISSUE\\n\" + gateReportJson(noteText, false) + \"\\n\")") == 1
                    && count(m, "renderGateReportResult(reply, noteText, msg, root, sheet, send);") == 1;
        });

        pin("S4 renderGateReportResult appends the ticket before its first screen check", () -> {
            String m = blockAt(ca, ANSWER);
            int append = once(m, "appendDeviceTicket(ticket, note);");
            return append < m.indexOf(ATTACHED);
        });
        pin("S4 renderGateReportResult closes the sheet and returns twice when the screen is gone", () ->
                count(blockAt(ca, ANSWER), DETACHED_CLOSE) == 2
                        && count(blockAt(ca, ANSWER), "if (!root.isAttachedToWindow())") == 2);
        pin("S4 renderGateReportResult's Done re-checks the screen at the click", () -> {
            String done = lambdaAt(blockAt(ca, ANSWER), SENT_SHEET);
            return count(done, DONE_CHECK) == 1;
        });
        pin("S4 renderGateReportResult's retry is inPlace only under retryable(reply), and re-checks the screen", () -> {
            String m = blockAt(ca, ANSWER);
            String retry = lambdaAt(m, RETRY);
            String failedSheet = statementAt(m, "if (sheet != null) sheet.confirm(ReportRepairSheets.failed(reply), ");
            return failedSheet.contains(RETRY) && failedSheet.endsWith(", null }\n                : null);")
                    && count(retry, "if (root.isAttachedToWindow()) sendGateReportOn(sheet, send, msg, root, note);") == 1
                    && count(retry, "else sheet.close();") == 1
                    && count(m, "StatusLine.error(msg, ReportRepairSheets.failureSentence(reply));") == 1;
        });
        pin("S4 every sheet call in renderGateReportResult is guarded by sheet != null", () -> {
            String m = blockAt(ca, ANSWER);
            int calls = count(m, "sheet.confirm(") + count(m, "sheet.close();");
            int guarded = count(m, "if (sheet != null) sheet.confirm(") + count(m, "if (sheet != null) sheet.close();");
            // the retry's own sheet.close() runs only from a button of a shown, non-null sheet
            return calls == guarded + 1;
        });

        pin("S5 What's sent is SheetDialog.slot of GateReportSheets.whatsSent, in a box at 60% of the display", () -> {
            String m = blockAt(ca, REPORT);
            return count(m, "SheetDialog.slot(ChooserActivity.this, GateReportSheets.whatsSent(), box, new Runnable[] { null });") == 1
                    && count(m, "getResources().getDisplayMetrics().heightPixels * 0.6f") == 1
                    && count(m, "tv.setTextIsSelectable(false);") == 1
                    && count(m, "if (!root.isAttachedToWindow()) return;") == 1;
        });

        if (failed > 0) {
            System.out.println(failed + " case(s) failed");
            System.exit(1);
        }
        System.out.println("ok: GateReportSheetCases C1-C2 + pins S1-S5");
    }
}
