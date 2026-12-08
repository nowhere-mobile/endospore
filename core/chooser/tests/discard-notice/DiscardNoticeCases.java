package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * NWP-20261220-04: the cases of core/vendor-common/bin/test-discard-notice-java.sh, compiled with DiscardNoticeCopy
 * alone. Each check prints "ok <id> ..." or "FAIL <id> ..."; the exit status is the number of failures (capped).
 * The ids are the names the suite's mutants are convicted by:
 *   PARSE   the reply parser (0/1/n lines, END, NONE, ERR, bad lines, a cut reply)
 *   WORDS   the exact sentences, and no word says "phone"
 *   WON     an empty won label renders as "your other device"
 *   LOST    an empty lost label renders as "your other device"
 *   NAMES   several winners, both labels empty, the app-label fallback
 *   DEDUP   the cursor and the told keys: a repeat read, two units in one minute, a restart
 */
public final class DiscardNoticeCases {
    private static int fails;

    private static void check(String id, boolean ok, String what) {
        if (ok) System.out.println("ok " + id + " " + what);
        else { fails++; System.out.println("FAIL " + id + " " + what); }
    }

    private static void eq(String id, String want, String got, String what) {
        check(id, want.equals(got), what + (want.equals(got) ? "" : "\n    want: " + want + "\n    got:  " + got));
    }

    private static List<String> r(String... lines) {
        return new ArrayList<>(Arrays.asList(lines));
    }

    private static DiscardNoticeCopy.Entry e(String u, String w, String l, long t) {
        return new DiscardNoticeCopy.Entry(u, w, l, t);
    }

    /** The agent's GET-DISCARD-NOW over a session list: the entries later than the cursor. */
    private static List<DiscardNoticeCopy.Entry> serve(List<DiscardNoticeCopy.Entry> list, long cursor) {
        List<DiscardNoticeCopy.Entry> out = new ArrayList<>();
        for (DiscardNoticeCopy.Entry x : list) if (x.minute > cursor) out.add(x);
        return out;
    }

    public static void main(String[] a) {
        // ---- PARSE
        check("PARSE", DiscardNoticeCopy.parse(null).isEmpty(), "null reads as no entries");
        check("PARSE", DiscardNoticeCopy.parse(r()).isEmpty(), "an empty reply reads as no entries");
        check("PARSE", DiscardNoticeCopy.parse(r("NONE")).isEmpty(), "NONE reads as no entries");
        check("PARSE", DiscardNoticeCopy.parse(r("ERR")).isEmpty(), "ERR reads as no entries");
        check("PARSE", DiscardNoticeCopy.parse(r("END")).isEmpty(), "END alone reads as no entries");
        List<DiscardNoticeCopy.Entry> one = DiscardNoticeCopy.parse(r("org.example.app\tPixel 7a\t\t29000000", "END"));
        check("PARSE", one.size() == 1 && one.get(0).unit.equals("org.example.app") && one.get(0).won.equals("Pixel 7a")
                && one.get(0).lost.equals("") && one.get(0).minute == 29000000L, "one line parses, an empty lost kept as \"\"");
        List<DiscardNoticeCopy.Entry> spaced = DiscardNoticeCopy.parse(r("a.b\t My tab \tFP3 \t5", "END"));
        check("PARSE", spaced.size() == 1 && spaced.get(0).won.equals(" My tab ") && spaced.get(0).lost.equals("FP3 "),
                "labels are not trimmed");
        List<DiscardNoticeCopy.Entry> many = DiscardNoticeCopy.parse(r("a.one\tX\tY\t10", "a.two\t\t\t11", "a.three\tX\t\t12", "END"));
        check("PARSE", many.size() == 3 && many.get(2).unit.equals("a.three") && many.get(1).minute == 11, "three lines parse, in order");
        check("PARSE", DiscardNoticeCopy.parse(r("a.one\tX\tY\t10", "a.two\tX\tY\t11")).isEmpty(),
                "a reply cut before END reads as no entries");
        check("PARSE", DiscardNoticeCopy.parse(r("a.one\tX\tY\t10", "END", "a.two\tX\tY\t11")).isEmpty(),
                "a line after END reads as no entries");
        List<DiscardNoticeCopy.Entry> bad = DiscardNoticeCopy.parse(r(
                "a.good\tX\tY\t10",
                "a.badmin\tX\tY\tten",
                "a.zero\tX\tY\t0",
                "a.neg\tX\tY\t-5",
                "a.sign\tX\tY\t+5",
                "a.space\tX\tY\t 5",
                "a.over\tX\tY\t99999999999999999999",
                "a.long\tX\tY\t1000000000000",
                "a.notab\tX\tY 10",
                "a.extra\tX\tY\t10\t",
                "bad unit\tX\tY\t10",
                "\tX\tY\t10",
                "a.ctl\tX\u0007\tY\t10",
                "a.good2\t\t\t11",
                "END"));
        check("PARSE", bad.size() == 2 && bad.get(0).unit.equals("a.good") && bad.get(1).unit.equals("a.good2"),
                "a bad minute, a missing or extra tab, a bad unit or a control character drops that line only (kept "
                        + bad.size() + ")");
        check("PARSE", DiscardNoticeCopy.minute("999999999999") == 999999999999L && DiscardNoticeCopy.minute("1") == 1,
                "the minute bounds");

        // ---- WORDS (exact sentences; the device rule's own words)
        List<DiscardNoticeCopy.Entry> fromLynx = r2(e("a.one", "lynx", "", 10));
        eq("WORDS", "Signal was also changed on lynx, so the changes made on this device were discarded. The copy from lynx is kept.",
                DiscardNoticeCopy.notificationText(fromLynx, "Signal"), "the one-app notification");
        eq("WORDS", "2 apps were also changed on lynx, so the changes made on this device were discarded. The copy from lynx is kept.",
                DiscardNoticeCopy.notificationText(r2(e("a.one", "lynx", "", 10), e("a.two", "lynx", "", 10), e("a.one", "lynx", "", 11)), null),
                "the n-app notification counts distinct apps");
        eq("WORDS", "Signal was changed on two devices at once. The copy from lynx was kept and the changes made on FP3 were discarded (T).",
                DiscardNoticeCopy.cardLine("Signal", "lynx", "FP3", "T"), "the sign-in card, both named");
        eq("WORDS", "Changes not kept", DiscardNoticeCopy.TITLE, "the title");
        eq("WORDS", "OK", DiscardNoticeCopy.OK_BUTTON, "the button");
        List<String> all = new ArrayList<>(Arrays.asList(DiscardNoticeCopy.TITLE, DiscardNoticeCopy.CHANNEL_NAME,
                DiscardNoticeCopy.OK_BUTTON, DiscardNoticeCopy.OTHER_DEVICE, DiscardNoticeCopy.OTHER_DEVICES, DiscardNoticeCopy.AN_APP,
                DiscardNoticeCopy.notificationText(r2(e("a.one", "", "", 10)), null),
                DiscardNoticeCopy.notificationText(r2(e("a.one", "", "", 10), e("a.two", "X", "", 10)), null),
                DiscardNoticeCopy.cardLine(null, "", "", "T"),
                DiscardNoticeCopy.cardLine(null, "", "X", "T"),
                DiscardNoticeCopy.cardLine(null, "X", "", "T")));
        boolean phone = false;
        for (String s : all) phone |= s.toLowerCase(java.util.Locale.ROOT).contains("phone");
        check("WORDS", !phone, "no word says \"phone\": the words say \"device\"");

        // ---- WON
        eq("WON", "An app was changed on two devices at once. The copy from your other device was kept and the changes made on FP3 were discarded (T).",
                DiscardNoticeCopy.cardLine(null, "", "FP3", "T"), "the card: an empty won is \"your other device\"");
        eq("WON", "Signal was also changed on your other device, so the changes made on this device were discarded. The copy from your other device is kept.",
                DiscardNoticeCopy.notificationText(r2(e("a.one", "", "", 10)), "Signal"), "the notification: an empty won is \"your other device\"");

        // ---- LOST
        eq("LOST", "Signal was changed on two devices at once. The copy from lynx was kept and the changes made on your other device were discarded (T).",
                DiscardNoticeCopy.cardLine("Signal", "lynx", "", "T"), "the card: an empty lost is \"your other device\"");

        // ---- NAMES
        eq("NAMES", "Signal was changed on two of your devices at once. One copy was kept and the other's changes were discarded (T).",
                DiscardNoticeCopy.cardLine("Signal", "", "", "T"), "both labels empty: the card names no device");
        eq("NAMES", "2 apps were also changed on your other devices, so the changes made on this device were discarded. The copy from your other devices is kept.",
                DiscardNoticeCopy.notificationText(r2(e("a.one", "lynx", "", 10), e("a.two", "husky", "", 10)), null),
                "several winners: \"your other devices\"");
        eq("NAMES", "2 apps were also changed on your other devices, so the changes made on this device were discarded. The copy from your other devices is kept.",
                DiscardNoticeCopy.notificationText(r2(e("a.one", "lynx", "", 10), e("a.two", "", "", 10)), null),
                "a named and an unnamed winner: \"your other devices\"");
        eq("NAMES", "An app was also changed on lynx, so the changes made on this device were discarded. The copy from lynx is kept.",
                DiscardNoticeCopy.notificationText(fromLynx, null), "no app label: \"An app\"");
        eq("NAMES", "An app", DiscardNoticeCopy.app("  "), "a blank app label: \"An app\"");
        eq("NAMES", "Signal", DiscardNoticeCopy.app("Signal"), "an app label is kept");

        // ---- DEDUP
        List<DiscardNoticeCopy.Entry> session = new ArrayList<>();
        session.add(e("a.one", "lynx", "", 100));
        DiscardNoticeCopy.Progress p = new DiscardNoticeCopy.Progress("12-1700");
        List<DiscardNoticeCopy.Entry> got = serve(session, p.cursor);
        List<DiscardNoticeCopy.Entry> f1 = p.fresh(got);
        p.told(got);
        check("DEDUP", f1.size() == 1, "the first read tells its entry");
        check("DEDUP", p.cursor == 99, "the cursor stays one minute behind the newest (" + p.cursor + ")");
        got = serve(session, p.cursor);
        List<DiscardNoticeCopy.Entry> f2 = p.fresh(got);
        p.told(got);
        check("DEDUP", f2.isEmpty() && got.size() == 1, "the same minute read twice tells nothing new");
        session.add(e("a.two", "lynx", "", 100)); // a second unit, later in the same minute
        got = serve(session, p.cursor);
        List<DiscardNoticeCopy.Entry> f3 = p.fresh(got);
        p.told(got);
        check("DEDUP", f3.size() == 1 && f3.get(0).unit.equals("a.two"), "a second unit in the same minute is told, once");
        // A restart: the progress goes through its file text.
        DiscardNoticeCopy.Progress q = DiscardNoticeCopy.Progress.load(p.serialize(), "12-1700");
        got = serve(session, q.cursor);
        check("DEDUP", q.cursor == 99 && q.fresh(got).isEmpty(), "after a restart nothing is told again");
        session.add(e("a.three", "", "", 103));
        got = serve(session, q.cursor);
        List<DiscardNoticeCopy.Entry> f4 = q.fresh(got);
        q.told(got);
        check("DEDUP", f4.size() == 1 && f4.get(0).unit.equals("a.three") && q.cursor == 102 && q.told.size() == 1,
                "a later minute is told; older keys leave the file");
        check("DEDUP", DiscardNoticeCopy.Progress.load(q.serialize(), "13-1800").cursor == 0
                && DiscardNoticeCopy.Progress.load(q.serialize(), "13-1800").told.isEmpty(), "another user's file is not read");
        check("DEDUP", DiscardNoticeCopy.Progress.load("v1\t12-1700\nxx\n", "12-1700").cursor == 0, "a bad file reads fresh");
        check("DEDUP", DiscardNoticeCopy.Progress.load(q.serialize(), "").cursor == 0, "no token reads fresh");
        check("DEDUP", !q.serialize().contains("lynx"), "the file holds no label");
        List<DiscardNoticeCopy.Entry> twice = r2(e("a.one", "", "", 200), e("a.one", "", "", 200));
        check("DEDUP", new DiscardNoticeCopy.Progress("t").fresh(twice).size() == 1, "one key twice in one reply is told once");

        System.out.println(fails == 0 ? "PASS DiscardNoticeCases" : "FAIL DiscardNoticeCases: " + fails);
        System.exit(Math.min(fails, 100));
    }

    private static List<DiscardNoticeCopy.Entry> r2(DiscardNoticeCopy.Entry... es) {
        return new ArrayList<>(Arrays.asList(es));
    }
}
