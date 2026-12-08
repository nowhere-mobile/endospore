package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/** NWP-20261105-06: the cases for NoticeTap (run by core/vendor-common/bin/test-notice-tap-java.sh).
 *  NWP-20261220-24: and the cases for GateNoticeCard, the "While you were away" card's rows (C0-CI). */
public class NoticeTapCases {
    static int pass = 0, fail = 0;

    static void eq(String what, Object want, Object got) {
        if (want.equals(got)) { pass++; System.out.println("  ok    " + what); }
        else { fail++; System.out.println("  FAIL  " + what + ": want " + want + ", got " + got); }
    }

    static String[] e(String label, String count, boolean unbound) {
        return new String[]{label, "message", count, "false", "line " + label, unbound ? "true" : "false"};
    }

    @SafeVarargs
    static List<String[]> l(String[]... n) { return new ArrayList<>(Arrays.asList(n)); }

    /** A telNotices entry for the card: {label, kind, count, loss, text, unbound, post time, key}. */
    static String[] t(String label, String kind, int count, boolean loss, String text) {
        return new String[]{label, kind, String.valueOf(count), String.valueOf(loss), text, "false", "1000", "k" + label + kind + text};
    }

    static List<String> texts(GateNoticeCard.Card c) {
        List<String> out = new ArrayList<>();
        for (GateNoticeCard.Row r : c.rows) out.add(r.kind + "|" + r.text);
        return out;
    }

    static void cardCases() {
        GateNoticeCard.Card c = GateNoticeCard.rows(null);
        eq("C0 no list: no notices, no rows, no more", "0/0/0", c.count + "/" + c.rows.size() + "/" + c.more);
        c = GateNoticeCard.rows(l());
        eq("C0 no notices: no notices, no rows, no more", "0/0/0", c.count + "/" + c.rows.size() + "/" + c.more);

        c = GateNoticeCard.rows(l(t("Sim1", "call", 1, false, "Missed call  -  Sim1")));
        eq("C1 one notice: one row, no more", "1/1/0", c.count + "/" + c.rows.size() + "/" + c.more);
        eq("C1 the header holds the count", "While you were away · 1", c.header);
        eq("C1 a lone one-event notice keeps its own text (field 4), its kind a missed call",
                Arrays.asList("call|Missed call  -  Sim1"), texts(c));

        c = GateNoticeCard.rows(l(t("a", "message", 1, false, "x"), t("b", "call", 2, false, "y"), t("c", "incoming", 1, false, "z")));
        eq("C3 three lines: three rows, no more", "3/3/0", c.count + "/" + c.rows.size() + "/" + c.more);
        eq("C3 the rows in first-seen order, counted by events",
                Arrays.asList("message|a — New message", "call|b — 2 missed calls", "incoming|c — Incoming call"), texts(c));
        eq("C3 the header holds the count", "While you were away · 3", c.header);

        c = GateNoticeCard.rows(l(t("a", "message", 1, false, "x"), t("b", "message", 1, false, "y"),
                t("c", "message", 1, false, "z"), t("d", "message", 1, false, "w")));
        eq("C4 four lines: three rows and one more", "4/3/1", c.count + "/" + c.rows.size() + "/" + c.more);
        eq("C4 the fourth line is not drawn", Arrays.asList("message|a — New message", "message|b — New message", "message|c — New message"), texts(c));
        eq("C4 the more text", "+1 more", GateNoticeCard.moreText(c.more));
        eq("C4 the header counts every notice, the hidden one too", "While you were away · 4", c.header);

        c = GateNoticeCard.rows(l(t("a", "message", 1, false, "x"), t("a", "message", 1, false, "y"),
                t("a", "message", 1, false, "z"), t("a", "message", 1, false, "w")));
        eq("C4 four notices of one line and kind: one row, no more", "4/1/0", c.count + "/" + c.rows.size() + "/" + c.more);

        c = GateNoticeCard.rows(l(t("Sim1", "message", 1, false, "x"), t("Sim1", "loss", 1, true, "y"),
                t("Sim1", "incoming", 1, false, "z"), t("Sim1", "call", 2, false, "w")));
        eq("CG mixed kinds on one line: a row each, missed, incoming, message, loss",
                Arrays.asList("call|Sim1 — 2 missed calls", "incoming|Sim1 — Incoming call", "message|Sim1 — New message"), texts(c));
        eq("CG the loss row is the one past three", 1, c.more);

        c = GateNoticeCard.rows(l(t("", "message", 2, false, "x"), t("", "call", 1, false, "y")));
        eq("CL an empty label: no separator and no invented name", Arrays.asList("call|Missed call", "message|2 new messages"), texts(c));

        c = GateNoticeCard.rows(l(t("Sim1", "message", 2, false, "x"), t("Sim1", "message", 3, false, "y")));
        eq("CC repeated kinds sum their events, the header counts notices",
                Arrays.asList("message|Sim1 — 5 new messages"), texts(c));
        eq("CC the header", "While you were away · 2", c.header);

        c = GateNoticeCard.rows(l(t("Sim1", "message", 3, false, "New message  -  Sim1  ·  From +15550100")));
        eq("CP one notice of three events shows the grouped text, not field 4", Arrays.asList("message|Sim1 — 3 new messages"), texts(c));
        c = GateNoticeCard.rows(l(t("Sim1", "message", 1, false, "From +15550100"), t("Sim2", "message", 1, false, "From +15550101")));
        boolean leak = false;
        for (GateNoticeCard.Row r : c.rows) if (r.text.contains("+1555")) leak = true;
        eq("CP a grouped row never shows field 4", false, leak);

        c = GateNoticeCard.rows(l(t("Sim1", "call", 1, true, "x"), t("Sim1", "message", 1, true, "y")));
        eq("CX a loss notice is a loss row whatever its call or message kind",
                Arrays.asList("loss|Sim1 — 2 may not have been saved"), texts(c));
        eq("CX the loss row carries both its entries (LossNoticeStamp reads them)", 2, c.rows.get(0).entries.size());
        c = GateNoticeCard.rows(l(t("Sim1", "call", 1, true, "rich loss")));
        eq("CX a lone loss notice keeps its own text, as a loss row", Arrays.asList("loss|rich loss"), texts(c));

        List<String[]> in = l(t("a", "message", 1, false, "x"), t("b", "message", 1, false, "y"));
        c = GateNoticeCard.rows(in);
        in.get(0)[0] = "changed";
        in.add(t("c", "call", 1, false, "z"));
        eq("CI a later change to the input does not change the card",
                Arrays.asList("message|a — New message", "message|b — New message"), texts(c));
        eq("CI nor its entries", "a", c.rows.get(0).entries.get(0)[0]);
        eq("CI nor its count", 2, c.count);
    }

    public static void main(String[] a) {
        eq("no list -> NONE", NoticeTap.NONE, NoticeTap.action(null, true));
        eq("no notices -> NONE", NoticeTap.NONE, NoticeTap.action(l(), true));
        for (String c : new String[]{"1", "3"})
            for (boolean s : new boolean[]{true, false}) {
                eq("one bound notice, count " + c + ", secret " + s + " -> NONE", NoticeTap.NONE,
                        NoticeTap.action(l(e("Sim1", c, false)), s));
            }
        for (String c : new String[]{"1", "3"}) {
            eq("one unassigned notice, count " + c + ", secret set -> VERIFY", NoticeTap.VERIFY,
                    NoticeTap.action(l(e("x", c, true)), true));
            eq("one unassigned notice, count " + c + ", no secret -> NONE", NoticeTap.NONE,
                    NoticeTap.action(l(e("x", c, true)), false));
        }
        eq("two bound notices, no secret -> POPUP", NoticeTap.POPUP, NoticeTap.action(l(e("a", "1", false), e("b", "1", false)), false));
        eq("two bound notices, secret -> POPUP", NoticeTap.POPUP, NoticeTap.action(l(e("a", "1", false), e("b", "1", false)), true));
        eq("two notices, one unassigned, secret -> POPUP", NoticeTap.POPUP, NoticeTap.action(l(e("a", "1", false), e("b", "2", true)), true));
        eq("two notices, one unassigned, no secret -> POPUP", NoticeTap.POPUP, NoticeTap.action(l(e("a", "1", false), e("b", "2", true)), false));

        eq("inboxButton: unassigned + secret", true, NoticeTap.inboxButton(e("u", "1", true), true));
        eq("inboxButton: unassigned, no secret", false, NoticeTap.inboxButton(e("u", "1", true), false));
        eq("inboxButton: bound + secret", false, NoticeTap.inboxButton(e("b", "1", false), true));
        eq("inboxButton: bound, no secret", false, NoticeTap.inboxButton(e("b", "1", false), false));
        eq("inboxButton: an old five-field entry", false, NoticeTap.inboxButton(new String[]{"u", "message", "1", "false", "t"}, true));
        eq("inboxButton: null", false, NoticeTap.inboxButton(null, true));

        eq("lines keep the order and hold field 4 only", Arrays.asList("line b", "line a", "line c"),
                NoticeTap.lines(l(e("b", "2", false), e("a", "1", true), e("c", "9", false))));
        eq("lines of nothing", 0, NoticeTap.lines(null).size());

        cardCases();

        System.out.println("passed " + pass + ", failed " + fail);
        System.exit(fail == 0 ? 0 : 1);
    }
}
