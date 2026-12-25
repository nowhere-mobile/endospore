package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.TimeZone;
import java.util.function.LongFunction;

/**
 * NWP-20261220-04: the cases of core/vendor-common/bin/test-discard-notice-java.sh, compiled with DiscardNoticeCopy
 * alone. Each check prints "ok <id> ..." or "FAIL <id> ..."; the exit status is the number of failures (capped).
 * The ids are the names the suite's mutants are convicted by:
 *   PARSE   the reply parser (0/1/n lines, END, NONE, ERR, bad lines, a cut reply)
 *   WORDS   the notification's exact sentences, and none of its words says "phone" (NWP-20261230-22): one sentence per
 *           entry with its app label, its winner and its formatted minute, at most 8 lines then "and <k> more.", and
 *           the time format (MEDIUM date, SHORT time, the zone); the card's constants are the decision's sentences
 *   WON     an empty won label renders as "your other device" in the notification
 *   NAMES   several winners (one line each), the app-label fallback
 *   DEDUP   the cursor and the told keys: a repeat read, two units in one minute, a restart
 *   RECORD  a record unit (NWP-20261227-04): #contact:<n> / #event:<n>, n 1-99999, no sign, no leading zero; a mixed
 *           reply keeps both lines, a line of an unknown kind drops alone
 *   RNOTE   a record unit's notification line: its count and kind, "made on this device", its winner and minute,
 *           never an app label; beside an app entry each keeps its own sentence
 *   SYS     the #sys unit (NWP-20261231-02, the profile's accounts): exactly "#sys" is a unit and "#sys:1", "#sys2",
 *           "#system", "#sys " drop alone; a told #sys key survives a restart; the notification's own sentence, with
 *           the empty-label fallback; never an app label, "An app", "phone" or "until you sign in"
 * The sign-in card, one block per event (NWP-20270106-05, decision 2026-12-22):
 *   BLOCK   the list line and the expanded list: three names and a count, system parts, unlabelled apps, records, #sys
 *   EVENTS  the grouping by losing label and minute, newest first; the two lines the card says once
 *   WINNER  the card's text does not depend on the won label; an empty lost label is "another device"
 *   DATE    the lead starts with the date; an earlier year is said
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
        Locale locale0 = Locale.getDefault();
        TimeZone zone0 = TimeZone.getDefault();
        Locale.setDefault(Locale.US);
        TimeZone.setDefault(TimeZone.getTimeZone("UTC"));
        try {
            words();
        } finally {
            Locale.setDefault(locale0);
            TimeZone.setDefault(zone0);
        }

        // ---- WON
        eq("WON", "Signal was changed on two devices at once. The copy from your other device was kept and the changes made on this device were discarded (T10).",
                DiscardNoticeCopy.notificationText(r2(e("a.one", "", "", 10)), labels("a.one", "Signal"), T),
                "the notification: an empty won is \"your other device\"");

        // ---- NAMES
        eq("NAMES", "An app was changed on two devices at once. The copy from lynx was kept and the changes made on this device were discarded (T10).\n"
                        + "An app was changed on two devices at once. The copy from husky was kept and the changes made on this device were discarded (T10).",
                DiscardNoticeCopy.notificationText(r2(e("a.one", "lynx", "", 10), e("a.two", "husky", "", 10)), null, T),
                "several winners: each line names its own");
        eq("NAMES", "An app was changed on two devices at once. The copy from lynx was kept and the changes made on this device were discarded (T10).\n"
                        + "An app was changed on two devices at once. The copy from your other device was kept and the changes made on this device were discarded (T10).",
                DiscardNoticeCopy.notificationText(r2(e("a.one", "lynx", "", 10), e("a.two", "", "", 10)), null, T),
                "a named and an unnamed winner: lynx, then \"your other device\"");
        eq("NAMES", "An app was changed on two devices at once. The copy from lynx was kept and the changes made on this device were discarded (T10).",
                DiscardNoticeCopy.notificationText(r2(e("a.one", "lynx", "", 10)), labels("a.one", null), T), "no app label: \"An app\"");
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

        // ---- RECORD (NWP-20261227-04)
        for (String u : new String[] {"#contact:1", "#contact:4", "#event:1", "#event:99999", "#contact:10000"}) {
            check("RECORD", DiscardNoticeCopy.unitOk(u), "unitOk accepts " + u);
        }
        for (String u : new String[] {"#contact:0", "#contact:01", "#event:007", "#sms:2", "#contact:", "#contact:3x",
                "#contact:+3", "#contact:-3", "#contact: 3", "#event:100000", "#contact", "#Contact:2", "#contact:1:2",
                "contact:2", "#", ""}) {
            check("RECORD", !DiscardNoticeCopy.unitOk(u) && DiscardNoticeCopy.recordKind(u) == null
                    && DiscardNoticeCopy.recordCount(u) == 0, "unitOk, recordKind and recordCount refuse \"" + u + "\"");
        }
        check("RECORD", DiscardNoticeCopy.recordKind(null) == null && DiscardNoticeCopy.recordCount(null) == 0
                && !DiscardNoticeCopy.unitOk(null), "a null unit is no record unit");
        check("RECORD", "contact".equals(DiscardNoticeCopy.recordKind("#contact:4")) && DiscardNoticeCopy.recordCount("#contact:4") == 4,
                "#contact:4 reads as kind contact, count 4");
        check("RECORD", "event".equals(DiscardNoticeCopy.recordKind("#event:99999")) && DiscardNoticeCopy.recordCount("#event:99999") == 99999,
                "#event:99999 reads as kind event, count 99999");
        check("RECORD", DiscardNoticeCopy.recordKind("org.example.app") == null && DiscardNoticeCopy.recordCount("org.example.app") == 0
                && DiscardNoticeCopy.unitOk("org.example.app"), "a package is no record unit and stays a unit");
        List<DiscardNoticeCopy.Entry> mixed = DiscardNoticeCopy.parse(r("org.example.app\tDevice A\tDevice B\t10",
                "#contact:3\tDevice A\tDevice B\t10", "END"));
        check("RECORD", mixed.size() == 2 && mixed.get(0).unit.equals("org.example.app") && mixed.get(1).unit.equals("#contact:3"),
                "a reply with one app and one record entry parses into two entries, two cards (kept " + mixed.size() + ")");
        List<DiscardNoticeCopy.Entry> unknown = DiscardNoticeCopy.parse(r("#sms:2\tDevice A\t\t10",
                "org.example.app\tDevice A\t\t10", "#contact:01\tDevice A\t\t10", "END"));
        check("RECORD", unknown.size() == 1 && unknown.get(0).unit.equals("org.example.app"),
                "a record line this chooser does not read drops alone; the app line stays");
        DiscardNoticeCopy.Progress rp = new DiscardNoticeCopy.Progress("12-1700");
        rp.told(r2(e("#contact:3", "", "", 300)));
        rp.told(r2(e("#contact:3", "", "", 301)));
        check("RECORD", DiscardNoticeCopy.Progress.load(rp.serialize(), "12-1700").told.contains("301\t#contact:3"),
                "a told record key survives a restart");

        // ---- RNOTE (this session's own discards: "made on this device", one sentence per entry)
        String sentinel = "SENTINEL-LABEL";
        java.util.Map<String, String> rl = labels("#contact:1", sentinel, "#contact:4", sentinel, "#event:5", sentinel,
                "org.example.app", "Chat");
        eq("RNOTE", "1 contact edit made on this device was not kept. The copy from Device A is kept (T10).",
                DiscardNoticeCopy.notificationText(r2(e("#contact:1", "Device A", "", 10)), rl, T), "one contact edit");
        eq("RNOTE", "4 contact edits made on this device were not kept. The copy from your other device is kept (T10).",
                DiscardNoticeCopy.notificationText(r2(e("#contact:4", "", "", 10)), rl, T), "four contact edits, an unnamed winner");
        eq("RNOTE", "1 calendar event edit made on this device was not kept. The copy from Device A is kept (T10).",
                DiscardNoticeCopy.notificationText(r2(e("#event:1", "Device A", "", 10)), null, T), "one event edit");
        eq("RNOTE", "5 calendar event edits made on this device were not kept. The copy from Device A is kept (T10).\n"
                        + "5 calendar event edits made on this device were not kept. The copy from Device B is kept (T11).",
                DiscardNoticeCopy.notificationText(r2(e("#event:5", "Device A", "", 10), e("#event:5", "Device B", "", 11)), rl, T),
                "five event edits at two minutes: two lines, each with its own winner and minute");
        eq("RNOTE", "4 contact edits made on this device were not kept. The copy from Device A is kept (T10).\n"
                        + "Chat was changed on two devices at once. The copy from Device B was kept and the changes made on this device were discarded (T12).",
                DiscardNoticeCopy.notificationText(r2(e("#contact:4", "Device A", "", 10), e("org.example.app", "Device B", "", 12)), rl, T),
                "mixed record and app keep separate sentences");
        eq("RNOTE", "1 contact edit made on this device was not kept. The copy from Device A is kept (T10).",
                DiscardNoticeCopy.notificationLine("#contact:1", sentinel, "Device A", "T10"), "a record line never takes the app label");
        boolean rLeak = false, rOther = false;
        for (String u : new String[] {"#contact:1", "#contact:4", "#event:1", "#event:7"}) {
            for (String w : new String[] {"Device A", ""}) {
                String l = DiscardNoticeCopy.notificationLine(u, sentinel, w, "T");
                rLeak |= l.contains(sentinel) || l.contains(DiscardNoticeCopy.AN_APP);
                rOther |= !l.contains(" made on this device ") || l.contains("made on your other device");
            }
        }
        check("RNOTE", !rLeak, "no record line holds the app label or \"An app\"");
        check("RNOTE", !rOther, "every record line says \"made on this device\": GET-DISCARD-NOW is this device's own loss");

        sys();

        Locale.setDefault(Locale.US);
        card();
        Locale.setDefault(locale0);

        System.out.println(fails == 0 ? "PASS DiscardNoticeCases" : "FAIL DiscardNoticeCases: " + fails);
        System.exit(Math.min(fails, 100));
    }

    /** The words: the WORDS cases, run under Locale.US and UTC (main restores both). */
    private static void words() {
        TimeZone utc = TimeZone.getTimeZone("UTC"), tokyo = TimeZone.getTimeZone("Asia/Tokyo");
        LongFunction<String> when = m -> DiscardNoticeCopy.when(m, utc);
        String t10 = when.apply(29000000L), t11 = when.apply(29000001L);

        // The time format: MEDIUM date, SHORT time, the zone; minutes to ms.
        java.text.DateFormat df = java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.MEDIUM, java.text.DateFormat.SHORT);
        df.setTimeZone(utc);
        eq("WORDS", df.format(new java.util.Date(29000000L * 60_000L)), t10, "the minute in MEDIUM date, SHORT time, UTC");
        check("WORDS", t10.startsWith("Feb 19, 2025, 9:20"), "minute 29000000 is Feb 19, 2025, 9:20 PM UTC (" + t10 + ")");
        String tk = DiscardNoticeCopy.when(29000000L, tokyo);
        check("WORDS", tk.startsWith("Feb 20, 2025, 6:20"), "the zone is the one passed: Asia/Tokyo is Feb 20, 6:20 AM (" + tk + ")");

        // One app entry: its label, its winner and its minute.
        List<DiscardNoticeCopy.Entry> fromLynx = r2(e("a.one", "lynx", "", 29000000L));
        String one = DiscardNoticeCopy.notificationText(fromLynx, labels("a.one", "Signal"), when);
        eq("WORDS", "Signal was changed on two devices at once. The copy from lynx was kept and the changes made on this device were discarded ("
                + t10 + ").", one, "the one-app notification names the app, the kept device and the minute");
        eq("WORDS", "Signal was changed on two devices at once. The copy from your other device was kept and the changes made on this device were discarded ("
                + t10 + ").", DiscardNoticeCopy.notificationText(r2(e("a.one", "", "", 29000000L)), labels("a.one", "Signal"), when),
                "an empty won: \"your other device\"");
        eq("WORDS", "Signal was changed on two devices at once. The copy from lynx was kept and the changes made on this device were discarded ("
                + t10 + ").\nChat was changed on two devices at once. The copy from husky was kept and the changes made on this device were discarded ("
                + t11 + ").", DiscardNoticeCopy.notificationText(r2(e("a.one", "lynx", "", 29000000L), e("a.two", "husky", "", 29000001L)),
                labels("a.one", "Signal", "a.two", "Chat"), when), "two apps from two winners: two lines, in order, each its own winner");
        eq("WORDS", "An app was changed on two devices at once. The copy from lynx was kept and the changes made on this device were discarded ("
                + t10 + ").", DiscardNoticeCopy.notificationText(fromLynx, labels(), when), "an unreadable label: \"An app\"");
        eq("WORDS", "Signal was changed on two devices at once. The copy from lynx was kept and the changes made on this device were discarded ("
                + t10 + ").\nSignal was changed on two devices at once. The copy from lynx was kept and the changes made on this device were discarded ("
                + t11 + ").", DiscardNoticeCopy.notificationText(r2(e("a.one", "lynx", "", 29000000L), e("a.one", "lynx", "", 29000001L)),
                labels("a.one", "Signal"), when), "one app at two minutes: two lines");

        // The cap: 8 lines, then "and <k> more.".
        List<DiscardNoticeCopy.Entry> nine = new ArrayList<>(), eight = new ArrayList<>();
        for (int i = 0; i < 9; i++) nine.add(e("a.n" + i, "lynx", "", 29000000L + i));
        eight.addAll(nine.subList(0, 8));
        String[] nl = DiscardNoticeCopy.notificationText(nine, null, when).split("\n", -1);
        check("WORDS", nl.length == 9 && "and 1 more.".equals(nl[8]) && nl[7].endsWith("(" + when.apply(29000007L) + ")."),
                "9 entries: the first 8 lines, then \"and 1 more.\" (" + nl.length + " lines, last: " + nl[nl.length - 1] + ")");
        String[] el = DiscardNoticeCopy.notificationText(eight, null, when).split("\n", -1);
        check("WORDS", el.length == 8 && el[7].startsWith("An app was changed"), "8 entries: 8 lines, no \"more\"");
        List<DiscardNoticeCopy.Entry> twenty = new ArrayList<>();
        for (int i = 0; i < 20; i++) twenty.add(e("a.n" + i, "lynx", "", 29000000L + i));
        String[] tl = DiscardNoticeCopy.notificationText(twenty, null, when).split("\n", -1);
        check("WORDS", tl.length == 9 && "and 12 more.".equals(tl[8]), "20 entries: 8 lines, then \"and 12 more.\"");
        eq("WORDS", "", DiscardNoticeCopy.notificationText(new ArrayList<>(), null, when), "no entries: no text");

        eq("WORDS", "Changes not kept", DiscardNoticeCopy.TITLE, "the notification's title");
        eq("WORDS", "OK", DiscardNoticeCopy.OK_BUTTON, "the button");
        eq("WORDS", "this device", DiscardNoticeCopy.THIS_DEVICE, "the notification's losing device");
        List<String> all = new ArrayList<>(Arrays.asList(DiscardNoticeCopy.TITLE, DiscardNoticeCopy.CHANNEL_NAME,
                DiscardNoticeCopy.OK_BUTTON, DiscardNoticeCopy.OTHER_DEVICE, DiscardNoticeCopy.THIS_DEVICE, DiscardNoticeCopy.MORE,
                DiscardNoticeCopy.AN_APP,
                DiscardNoticeCopy.notificationText(r2(e("a.one", "", "", 10)), null, when),
                DiscardNoticeCopy.notificationText(r2(e("a.one", "", "", 10), e("a.two", "X", "", 10)), null, when),
                DiscardNoticeCopy.notificationText(nine, null, when),
                DiscardNoticeCopy.notificationText(r2(e("#contact:2", "", "", 10)), null, when),
                DiscardNoticeCopy.notificationText(r2(e("#event:1", "", "", 10), e("a.one", "", "", 10)), null, when)));
        boolean phone = false;
        for (String s : all) phone |= s.toLowerCase(Locale.ROOT).contains("phone");
        check("WORDS", !phone, "no word of the notification says \"phone\": it says \"device\"");

        // The card's words: the 2026-12-22 decision's sentences, character for character.
        eq("WORDS", "Some changes weren't kept", DiscardNoticeCopy.CARD_TITLE, "the card's title");
        eq("WORDS", "On %s at %s this profile was in use on two phones at once.", DiscardNoticeCopy.CARD_LEAD, "the card's lead");
        eq("WORDS", "Where both phones changed the same app, only one copy could be kept.", DiscardNoticeCopy.CARD_ONE_COPY,
                "the card's second lead sentence");
        eq("WORDS", "Not kept from %s:", DiscardNoticeCopy.CARD_HEADING, "the card's heading");
        eq("WORDS", "Nothing is wrong now, and nothing else was affected.", DiscardNoticeCopy.CARD_CLOSING, "the card's closing line");
    }

    /** The SYS cases (NWP-20261231-02): the #sys unit, the profile's accounts. */
    private static void sys() {
        // The unit grammar: exactly "#sys"; anything longer or shorter drops its own line alone.
        check("SYS", DiscardNoticeCopy.unitOk("#sys") && DiscardNoticeCopy.sysUnit("#sys"), "unitOk and sysUnit accept #sys");
        check("SYS", !DiscardNoticeCopy.packageUnit("#sys") && DiscardNoticeCopy.recordKind("#sys") == null,
                "#sys is no package and no record unit");
        check("SYS", DiscardNoticeCopy.packageUnit("org.example.app") && !DiscardNoticeCopy.packageUnit("#contact:3")
                && !DiscardNoticeCopy.sysUnit("org.example.app") && !DiscardNoticeCopy.sysUnit("#contact:3")
                && !DiscardNoticeCopy.sysUnit(null), "a package is a package unit; a record unit and null are not #sys");
        for (String u : new String[] {"#sys:1", "#sys2", "#system", "#sys ", " #sys", "#SYS", "#sy"}) {
            check("SYS", !DiscardNoticeCopy.unitOk(u) && !DiscardNoticeCopy.sysUnit(u), "unitOk and sysUnit refuse \"" + u + "\"");
        }
        check("SYS", !DiscardNoticeCopy.sysUnit("sys") && DiscardNoticeCopy.packageUnit("sys"),
                "\"sys\" without the '#' is a package name, not #sys");
        List<DiscardNoticeCopy.Entry> mixed = DiscardNoticeCopy.parse(r("org.example.app\tDevice A\t\t10",
                "#sys\tDevice A\t\t10", "#contact:3\tDevice A\t\t10", "END"));
        check("SYS", mixed.size() == 3 && mixed.get(0).unit.equals("org.example.app") && mixed.get(1).unit.equals("#sys")
                && mixed.get(2).unit.equals("#contact:3"), "an app, a #sys and a record line parse into three entries, in order (kept "
                + mixed.size() + ")");
        List<DiscardNoticeCopy.Entry> bad = DiscardNoticeCopy.parse(r("#sys:1\tDevice A\t\t10", "#sys2\tDevice A\t\t10",
                "org.example.app\tDevice A\t\t10", "#system\tDevice A\t\t10", "#sys \tDevice A\t\t10",
                "#sys\tDevice A\t\t11", "END"));
        check("SYS", bad.size() == 2 && bad.get(0).unit.equals("org.example.app") && bad.get(1).unit.equals("#sys"),
                "#sys:1, #sys2, #system and \"#sys \" drop alone; the app and the #sys line stay (kept " + bad.size() + ")");
        DiscardNoticeCopy.Progress sp = new DiscardNoticeCopy.Progress("12-1700");
        sp.told(r2(e("#sys", "", "", 400)));
        sp.told(r2(e("#sys", "", "", 401)));
        DiscardNoticeCopy.Progress sq = DiscardNoticeCopy.Progress.load(sp.serialize(), "12-1700");
        check("SYS", sq.cursor == 400 && sq.told.contains("401\t#sys") && sq.fresh(r2(e("#sys", "", "", 401))).isEmpty(),
                "a told #sys key survives a restart and is not told again");

        // The notification: this device lost; the winner through device().
        String sentinel = "SENTINEL-LABEL";
        eq("SYS", "Your accounts were saved by Device A first, so account changes made on this device in this session will not be kept (T10).",
                DiscardNoticeCopy.notificationLine("#sys", sentinel, "Device A", "T10"), "the notification, a named winner");
        eq("SYS", "Your accounts were saved by your other device first, so account changes made on this device in this session will not be kept (T10).",
                DiscardNoticeCopy.notificationLine("#sys", sentinel, "", "T10"), "the notification, an unnamed winner: device(\"\")");
        eq("SYS", "Your accounts were saved by your other device first, so account changes made on this device in this session will not be kept (T10).",
                DiscardNoticeCopy.notificationLine("#sys", null, null, "T10"), "the notification, a null winner");

        eq("SYS", "Your accounts", DiscardNoticeCopy.YOUR_ACCOUNTS, "the #sys subject");

        // The notification text: an app, #sys and a record, three lines in order, each its own sentence; the map's
        // label for #sys is never read.
        java.util.Map<String, String> sl = labels("org.example.app", "Chat", "#sys", sentinel, "#contact:2", sentinel);
        eq("SYS", "Chat was changed on two devices at once. The copy from Device A was kept and the changes made on this device were discarded (T10).\n"
                        + "Your accounts were saved by Device A first, so account changes made on this device in this session will not be kept (T11).\n"
                        + "2 contact edits made on this device were not kept. The copy from your other device is kept (T12).",
                DiscardNoticeCopy.notificationText(r2(e("org.example.app", "Device A", "", 10), e("#sys", "Device A", "", 11),
                        e("#contact:2", "", "", 12)), sl, T), "an app, #sys and a record: three lines, in order, each its own sentence");

        boolean leak = false, phone = false, later = false;
        List<String> all = new ArrayList<>();
        for (String w : new String[] {"Device A", "", null}) {
            all.add(DiscardNoticeCopy.notificationLine("#sys", sentinel, w, "T"));
            all.add(DiscardNoticeCopy.notificationText(r2(e("#sys", w == null ? "" : w, "", 10)), sl, T));
        }
        for (String x : all) {
            leak |= x.contains(sentinel) || x.contains(DiscardNoticeCopy.AN_APP) || x.contains(" was changed on two");
            phone |= x.toLowerCase(Locale.ROOT).contains("phone");
            later |= x.toLowerCase(Locale.ROOT).contains("until you sign in") || x.toLowerCase(Locale.ROOT).contains("sign in again");
        }
        check("SYS", !leak, "no #sys line holds the app label, \"An app\" or the app sentence");
        check("SYS", !phone, "no #sys line says \"phone\"");
        check("SYS", !later, "no #sys line says \"until you sign in\": a refused #sys session loses its account changes");
    }

    // ---- The sign-in card (NWP-20270106-05).

    private static final TimeZone ZONE = TimeZone.getTimeZone("Asia/Tokyo");
    /** 2025-12-15 13:35 UTC, 10:35 PM in ZONE. */
    private static final long DEC15 = 29430095L;
    /** 2025-12-31 15:30 UTC, 2026-01-01 00:30 in ZONE. */
    private static final long EVE = DEC15 + 16 * 1440 + 115;
    /** 2025-12-22 in ZONE. */
    private static final long NOW = (DEC15 + 7 * 1440) * 60_000L;
    private static final String CONTACTS = "com.android.providers.contacts", CALENDAR = "com.android.providers.calendar",
            TELEPHONY = "com.android.providers.telephony";

    /** The time as the card must say it, from the same DateFormat call: a JDK's SHORT time can hold a narrow
     *  no-break space. */
    private static String time(long minute) {
        java.text.DateFormat df = java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT);
        df.setTimeZone(ZONE);
        return df.format(new java.util.Date(minute * 60_000L));
    }

    /** The card's whole text as DiscardNoticeActivity lays it out, one view per line. */
    private static String cardText(List<DiscardNoticeCopy.Entry> es, java.util.Map<String, String> labels, boolean expanded, long now) {
        StringBuilder b = new StringBuilder(DiscardNoticeCopy.CARD_TITLE);
        List<DiscardNoticeCopy.Event> evs = DiscardNoticeCopy.events(es);
        for (int i = 0; i < evs.size(); i++) {
            DiscardNoticeCopy.Event ev = evs.get(i);
            b.append('\n').append(DiscardNoticeCopy.lead(ev, i == 0, ZONE, now));
            b.append('\n').append(DiscardNoticeCopy.heading(ev));
            b.append('\n').append(expanded && DiscardNoticeCopy.expandable(ev, labels)
                    ? DiscardNoticeCopy.expandedList(ev, labels) : DiscardNoticeCopy.shortLine(ev, labels));
        }
        return b.append('\n').append(DiscardNoticeCopy.CARD_CLOSING).toString();
    }

    /** One event, lost by Pixel 7a at DEC15, of these units. */
    private static List<DiscardNoticeCopy.Entry> event(String... units) {
        List<DiscardNoticeCopy.Entry> es = new ArrayList<>();
        for (String u : units) es.add(e(u, "", "Pixel 7a", DEC15));
        return es;
    }

    /** The list of one event of these units: its short line, its expanded list (null: not expandable). */
    private static void list(String shortWant, String expandedWant, java.util.Map<String, String> labels, String what, String... units) {
        List<DiscardNoticeCopy.Event> evs = DiscardNoticeCopy.events(event(units));
        check("BLOCK", evs.size() == 1, what + ": one event (" + evs.size() + ")");
        DiscardNoticeCopy.Event ev = evs.get(0);
        eq("BLOCK", shortWant, DiscardNoticeCopy.shortLine(ev, labels), what);
        check("BLOCK", DiscardNoticeCopy.expandable(ev, labels) == (expandedWant != null), what + ": expandable is " + (expandedWant != null));
        if (expandedWant != null) eq("BLOCK", expandedWant, DiscardNoticeCopy.expandedList(ev, labels), what + ", expanded");
    }

    private static void card() {
        String sentinel = "SENTINEL-LABEL";
        java.util.Map<String, String> l = labels("a.clock", "Clock", "a.phone", "Phone", "a.settings", "Settings", "a.chat", "Chat",
                CONTACTS, "Contacts Storage", CALENDAR, "Calendar Storage", TELEPHONY, "Phone and Messaging Storage", "a.blank", "  ",
                "#contact:1", sentinel, "#contact:2", sentinel, "#contact:3", sentinel, "#event:1", sentinel, "#sys", sentinel);

        // ---- BLOCK
        // The canary's event: eight entries, six labelled (two of them system parts), two not.
        String[] eight = {CONTACTS, "a.clock", "a.none1", "a.phone", CALENDAR, "a.settings", "a.none2", "a.chat"};
        eq("BLOCK", "Some changes weren't kept\n"
                        + "On Dec 15 at " + time(DEC15) + " this profile was in use on two phones at once."
                        + " Where both phones changed the same app, only one copy could be kept.\n"
                        + "Not kept from Pixel 7a:\n"
                        + "Clock, Phone, Settings and 5 more\n"
                        + "Nothing is wrong now, and nothing else was affected.",
                cardText(event(eight), l, false, NOW), "one event of eight entries is the decided card");
        list("Clock, Phone, Settings and 5 more", "Clock\nPhone\nSettings\nChat\nContacts Storage\nCalendar Storage\nand 2 more", l,
                "eight entries", eight);
        list("Clock", null, l, "one name", "a.clock");
        list("Clock and Phone", null, l, "two names", "a.clock", "a.phone");
        list("Clock, Phone and Settings", null, l, "three names", "a.clock", "a.phone", "a.settings");
        list("Clock, Phone, Settings and 1 more", "Clock\nPhone\nSettings\nChat", l, "four names",
                "a.clock", "a.phone", "a.settings", "a.chat");
        list("Settings, Chat and Clock", null, l, "the reply's order is kept", "a.settings", "a.chat", "a.clock");
        list("Clock and 1 more", "Clock\nPhone and Messaging Storage", l, "a labelled system part is counted, and named only when expanded",
                TELEPHONY, "a.clock");
        list("Clock, Phone and 3 more", "Clock\nPhone\nContacts Storage\nCalendar Storage\nPhone and Messaging Storage", l,
                "the three system parts", CONTACTS, CALENDAR, TELEPHONY, "a.clock", "a.phone");
        list("Clock and 1 more", null, l, "an unlabelled app is only counted: nothing to expand", "a.none1", "a.clock");
        list("Clock and 1 more", null, l, "a blank label is no label", "a.blank", "a.clock");
        list("Clock, Phone, Settings and 2 more", "Clock\nPhone\nSettings\nChat\nand 1 more", l, "an unlabelled app in both counts",
                "a.none1", "a.clock", "a.phone", "a.settings", "a.chat");
        list("Clock, 3 contact edits, 1 calendar event edit and 1 more",
                "Clock\n3 contact edits\n1 calendar event edit\nYour accounts", l,
                "records, contact before event, then the accounts follow the apps", "#sys", "#event:1", "#contact:3", "a.clock");
        list("5 contact edits", null, l, "record counts of one kind add up", "#contact:2", "#contact:3");
        list("1 contact edit and Your accounts", null, l, "one edit is singular", "#contact:1", "#sys");
        list("199997 contact edits", null, l, "large counts add up", "#contact:99999", "#contact:99998");
        list("1 app", null, l, "one app with nothing to name", "a.none1");
        list("2 apps", null, l, "two apps with nothing to name", "a.none1", "a.none2");
        list("1 app", "Contacts Storage", l, "a system part alone", CONTACTS);
        list("3 apps", "Contacts Storage\nCalendar Storage\nand 1 more", l, "system parts and an unlabelled app",
                CONTACTS, CALENDAR, "a.none1");
        list("2 apps", null, labels(), "system parts with no label", CONTACTS, CALENDAR);
        String every = cardText(event("a.none1", "#contact:1", "#event:1", "#sys", "a.clock", CONTACTS), l, false, NOW)
                + cardText(event("a.none1", "#contact:1", "#event:1", "#sys", "a.clock", CONTACTS), l, true, NOW);
        check("BLOCK", !every.contains(sentinel) && !every.contains(DiscardNoticeCopy.AN_APP),
                "a record and #sys never take an app label, and no app is \"An app\"");

        // ---- EVENTS
        String lead2 = " this profile was in use on two phones at once.";
        String once = " Where both phones changed the same app, only one copy could be kept.";
        eq("EVENTS", "Some changes weren't kept\n"
                        + "On Dec 15 at " + time(DEC15 + 1) + lead2 + once + "\nNot kept from Pixel 7a:\nPhone\n"
                        + "On Dec 15 at " + time(DEC15) + lead2 + "\nNot kept from Pixel 7a:\nClock\n"
                        + "Nothing is wrong now, and nothing else was affected.",
                cardText(r2(e("a.clock", "", "Pixel 7a", DEC15), e("a.phone", "", "Pixel 7a", DEC15 + 1)), l, false, NOW),
                "two minutes: two blocks, newest first; the second lead sentence and the closing line once");
        eq("EVENTS", "Some changes weren't kept\n"
                        + "On Dec 15 at " + time(DEC15) + lead2 + once + "\nNot kept from Pixel 7a:\nClock and Settings\n"
                        + "On Dec 15 at " + time(DEC15) + lead2 + "\nNot kept from FP3:\nPhone\n"
                        + "Nothing is wrong now, and nothing else was affected.",
                cardText(r2(e("a.clock", "", "Pixel 7a", DEC15), e("a.phone", "", "FP3", DEC15), e("a.settings", "", "Pixel 7a", DEC15)),
                        l, false, NOW), "two losing devices in one minute: two blocks, in the reply's order");
        List<DiscardNoticeCopy.Event> dup = DiscardNoticeCopy.events(event("a.clock", "a.clock", "#contact:3", "#contact:3"));
        check("EVENTS", dup.size() == 1 && "Clock and 3 contact edits".equals(DiscardNoticeCopy.shortLine(dup.get(0), l)),
                "a unit repeated in one event is listed once");
        check("EVENTS", DiscardNoticeCopy.events(r2(e("a.clock", "X", "FP3", DEC15), e("a.phone", "Y", "FP3", DEC15))).size() == 1,
                "two winners do not split an event");
        check("EVENTS", DiscardNoticeCopy.events(new ArrayList<>()).isEmpty(), "no entries: no event");

        // ---- WINNER (row item (4): the agent sends won "" when the reading phone's own copy was kept)
        for (String lost : new String[] {"Pixel 7a", ""}) {
            for (boolean expanded : new boolean[] {false, true}) {
                String[] text = new String[3];
                String[] won = {"", "Reading Phone", "Third Phone"};
                for (int i = 0; i < 3; i++) {
                    text[i] = cardText(r2(e("a.clock", won[i], lost, DEC15), e("#sys", won[i], lost, DEC15), e("#contact:2", won[i], lost, DEC15),
                            e(CONTACTS, won[i], lost, DEC15)), l, expanded, NOW);
                }
                String what = " (lost \"" + lost + "\", " + (expanded ? "expanded" : "short") + ")";
                check("WINNER", text[0].equals(text[1]) && text[0].equals(text[2]), "the card is the same for every won label" + what);
                check("WINNER", !text[0].contains("your other device") && !text[0].contains("copy from"),
                        "the card names no winner" + what);
                check("WINNER", text[0].contains("\nNot kept from " + (lost.isEmpty() ? "another device" : lost) + ":\n"),
                        "the heading names the losing device" + what);
            }
        }

        // ---- DATE
        DiscardNoticeCopy.Event ev = DiscardNoticeCopy.events(event("a.clock")).get(0);
        String lead = DiscardNoticeCopy.lead(ev, true, ZONE, NOW);
        check("DATE", lead.startsWith("On Dec 15 at " + time(DEC15) + " this profile"), "the lead starts with the date (" + lead + ")");
        long nextYear = NOW + 30L * 86_400_000L;
        lead = DiscardNoticeCopy.lead(ev, false, ZONE, nextYear);
        eq("DATE", "On Dec 15, 2025 at " + time(DEC15) + lead2, lead, "an earlier year is said");
        // 2025-12-31 15:30 UTC is already 2026 in ZONE: both the date and the year are the zone's.
        DiscardNoticeCopy.Event eve = DiscardNoticeCopy.events(r2(e("a.clock", "", "FP3", EVE))).get(0);
        lead = DiscardNoticeCopy.lead(eve, false, ZONE, nextYear);
        eq("DATE", "On Jan 1 at " + time(eve.minute) + lead2, lead, "the date and the year are read in the zone passed");
    }

    /** A fixed time format for the cases that are not about the format: "T<minute>". */
    private static final LongFunction<String> T = m -> "T" + m;

    /** A label map from unit, label pairs. */
    private static java.util.Map<String, String> labels(String... kv) {
        java.util.Map<String, String> m = new java.util.HashMap<>();
        for (int i = 0; i + 1 < kv.length; i += 2) m.put(kv[i], kv[i + 1]);
        return m;
    }

    private static List<DiscardNoticeCopy.Entry> r2(DiscardNoticeCopy.Entry... es) {
        return new ArrayList<>(Arrays.asList(es));
    }
}
