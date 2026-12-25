package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;
import java.util.function.LongFunction;

/**
 * NWP-20261220-04 (slice 2's chooser half 1, docs/multi-device-convergence.md §9.5): the discard notice's parser, its
 * words and the immediate notification's cursor. Pure, java.* only, so core/vendor-common/bin/test-discard-notice-java.sh
 * compiles and runs it with plain javac.
 *
 * Backlog rows "⚠⚠ TELL THE USER WHEN A DIVERGENT COPY WAS DISCARDED ..." (§C) and "TWO SIGNED-IN HANDSETS DESTROY
 * EACH OTHER'S APP DATA, ON THE SHIPPED DEFAULT ..." (§B). Decisions (docs/product-decisions.md): 2026-09-10 "the first
 * device wins; the loser's changes are DISCARDED, and the user is TOLD"; 2026-11-17 answer 2 (a notification on the
 * losing device at once, and the sealed notice at the next sign-in, shown once); 2026-09-12 (name the other device
 * only when its name is not ambiguous, otherwise "your other device"); 2026-11-20 (a farm task merges without a
 * mockup; Chester checks the words on the release candidate, "waiver covers both").
 *
 * THE REPLY (core/agent/discard_notice.go): GET-DISCARD-NOW and GET-DISCARD-NOTICE answer one line per entry,
 * "<unit>\t<won>\t<lost>\t<minute>", then END; or NONE; or ERR. won and lost are "" when the label is the same as
 * this device's or unknown: the agent applies the 2026-09-12 comparison, this class only renders "": the notification
 * as {@link #OTHER_DEVICE}, the sign-in card as {@link #ANOTHER_DEVICE}.
 * A reply without its END line is incomplete and reads as no entries. One bad line is dropped; the others stay.
 *
 * THE SIGN-IN CARD (NWP-20270106-05, decision 2026-12-22 "the sign-in card for changes that were not kept is one short
 * block per event, not one sentence per app"): the entries that share the losing device and the minute are one
 * {@link Event}, newest first. Each block is a lead sentence with the date first ({@link #lead}), the losing device
 * ({@link #heading}) and one list line ({@link #shortLine}) that a tap replaces with {@link #expandedList}. The card
 * names only the losing device. An {@link Event} holds no won label, so the card cannot call the reading device "your
 * other device". An empty lost label is {@link #ANOTHER_DEVICE}: the loser can be the reading device itself.
 *
 * THE NOTIFICATION (NWP-20261230-22, backlog row "The "Changes not kept" notification names no apps and no phone,
 * though the sign-in card does"): one sentence per entry, in reply order, each on its own line ({@link #appKept},
 * {@link #recordKept}, and for a #sys unit {@link #sysNotKept}). GET-DISCARD-NOW is
 * this device's own discard list, so the device that lost the changes is {@link #THIS_DEVICE}, never device(lost). At
 * most {@link #NOTIFICATION_LINES} entries, then {@link #MORE}.
 *
 * RECORD KINDS (NWP-20261227-04, §9.5 "Record kinds in the notice"): a unit is a package name, or "#contact:<n>" or
 * "#event:<n>" for n per-record edits of that kind that were not kept (n 1-99999, no sign, no leading zero). Its words
 * name the kind and the count, never a record and never an app label. A '#' never starts a package name, so a chooser
 * older than this drops such a line and shows the others.
 *
 * SYS UNIT (NWP-20261231-02, §9.5 "`#sys` in the notice, the words"): the unit "#sys", exactly, is the profile's
 * accounts (the AccountManager databases, first-wins with a notice by the 2026-10-22 decision, #69). They are sealed
 * on every save whether or not they changed, so its words claim no change: they say whose copy was kept and that
 * account changes made on the losing device in that session are not kept. A refused #sys push never advances the
 * session's base, so every later #sys save of that session is refused too: the words never promise a later save. Its
 * words never take an app label. The card lists it as {@link #YOUR_ACCOUNTS}. Any other "#sys..."
 * unit ("#sys:1", "#system") is no unit and its line drops alone; a chooser older than this drops the #sys line.
 *
 * Every word a user sees is here. The notification's are drafts for the release check (decision 2026-11-20) and say
 * "device", never "phone": the other device can be any Nowhere device. The card's are the 2026-12-22 decision's own
 * sentences, and those say "phones".
 */
final class DiscardNoticeCopy {
    private DiscardNoticeCopy() {}

    // ---- The notification's words, and the words both surfaces use.
    static final String TITLE = "Changes not kept";
    static final String CHANNEL_NAME = "Changes not kept";
    static final String OK_BUTTON = "OK";
    /** A won or lost label that is "": the 2026-09-12 rule's own words. */
    static final String OTHER_DEVICE = "your other device";
    /** The notification's losing device: GET-DISCARD-NOW answers this device's own discards. */
    static final String THIS_DEVICE = "this device";
    /** The notification's last line when it holds more entries than {@link #NOTIFICATION_LINES}. */
    static final String MORE = "and %d more.";
    /** An app whose label this user cannot read. */
    static final String AN_APP = "An app";
    /** One edit of each record kind, and its plural with "s". */
    static final String CONTACT_EDIT = "contact edit";
    static final String EVENT_EDIT = "calendar event edit";
    /** The #sys unit's subject: the profile's accounts, never an account name. */
    static final String YOUR_ACCOUNTS = "Your accounts";

    // ---- The sign-in card's words (decision 2026-12-22, verbatim).
    static final String CARD_TITLE = "Some changes weren't kept";
    /** The date and the time of the event. */
    static final String CARD_LEAD = "On %s at %s this profile was in use on two phones at once.";
    /** Said once, after the newest event's lead. */
    static final String CARD_ONE_COPY = "Where both phones changed the same app, only one copy could be kept.";
    static final String CARD_HEADING = "Not kept from %s:";
    static final String CARD_CLOSING = "Nothing is wrong now, and nothing else was affected.";
    /** A lost label that is "": it can be the reading device itself, so never "your other device". */
    static final String ANOTHER_DEVICE = "another device";
    /** The items a list does not name. */
    static final String CARD_MORE = "%d more";
    /** The list line of an event with nothing it may name. PROPOSED: the 2026-12-22 card has no line for it. */
    static final String CARD_ONE_APP = "1 app";
    static final String CARD_APPS = "%d apps";
    /** The most items a list line names. */
    static final int CARD_NAMES = 3;
    /** Packages no user recognises: counted in the list line, named only in the expanded list. */
    static final Set<String> SYSTEM_PARTS = new HashSet<>(Arrays.asList(
            "com.android.providers.contacts", "com.android.providers.calendar", "com.android.providers.telephony"));

    /** The most entries the notification says one by one. */
    static final int NOTIFICATION_LINES = 8;

    static final String END = "END";
    /** The longest unit and label this class accepts; the agent's are far shorter. */
    static final int MAX_FIELD = 256;
    /** The most digits a record unit's count has: 1-99999, the agent's discardNoticeRecordMax. */
    static final int MAX_RECORD_DIGITS = 5;
    /** The largest minute accepted: 12 digits, about 1.9 million years. */
    static final long MAX_MINUTE = 999_999_999_999L;

    /** One discard: the unit (a package, a record unit or #sys), the winning and the losing device's label ("" = not
     *  named) and the unix minute. */
    static final class Entry {
        final String unit, won, lost;
        final long minute;

        Entry(String unit, String won, String lost, long minute) {
            this.unit = unit;
            this.won = won;
            this.lost = lost;
            this.minute = minute;
        }

        /** The immediate notification's dedup key: the agent's GET-DISCARD-NOW keeps one line per (unit, minute). */
        String key() {
            return minute + "\t" + unit;
        }
    }

    /** A reply as the socket helper's raw multi-line read returns it (blank lines dropped, nothing trimmed). NONE, ERR, null,
     *  an empty list or a reply whose last line is not END read as no entries. A line with a bad field is dropped. */
    static List<Entry> parse(List<String> lines) {
        List<Entry> out = new ArrayList<>();
        if (lines == null || lines.isEmpty()) return out;
        if (!END.equals(lines.get(lines.size() - 1))) return out; // NONE, ERR or a cut reply
        for (int i = 0; i < lines.size() - 1; i++) {
            Entry e = line(lines.get(i));
            if (e != null) out.add(e);
        }
        return out;
    }

    /** One record line, or null when a field is bad: not exactly four tab-separated fields, a unit {@link #unitOk}
     *  refuses, a label with a control character or too long, a minute that is not a positive decimal. */
    static Entry line(String s) {
        if (s == null) return null;
        String[] f = s.split("\t", -1);
        if (f.length != 4) return null;
        if (!unitOk(f[0]) || !labelOk(f[1]) || !labelOk(f[2])) return null;
        long t = minute(f[3]);
        if (t <= 0) return null;
        return new Entry(f[0], f[1], f[2], t);
    }

    /** A package name: letters, digits, '_' and '.', not empty; or a record unit ({@link #recordKind}); or the
     *  #sys unit ({@link #sysUnit}). */
    static boolean unitOk(String u) {
        if (recordKind(u) != null || sysUnit(u)) return true;
        if (u == null || u.isEmpty() || u.length() > MAX_FIELD) return false;
        for (int i = 0; i < u.length(); i++) {
            char c = u.charAt(i);
            boolean ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '.';
            if (!ok) return false;
        }
        return true;
    }

    /** The kind of a record unit, "contact" or "event", or null when u is not one: "#<kind>:<n>", n 1-99999 in
     *  decimal, no sign, no leading zero, nothing after it. */
    static String recordKind(String u) {
        if (u == null || !u.startsWith("#")) return null;
        int c = u.indexOf(':');
        if (c < 0) return null;
        String k = u.substring(1, c);
        if (!"contact".equals(k) && !"event".equals(k)) return null;
        String d = u.substring(c + 1);
        if (d.isEmpty() || d.length() > MAX_RECORD_DIGITS || d.charAt(0) == '0') return null;
        for (int i = 0; i < d.length(); i++) {
            char ch = d.charAt(i);
            if (ch < '0' || ch > '9') return null;
        }
        return k;
    }

    /** Whether u is the #sys unit, the profile's accounts: exactly "#sys", no count, nothing after it. */
    static boolean sysUnit(String u) {
        return "#sys".equals(u);
    }

    /** Whether a parsed unit is a package, the only kind of unit that has an app label: not a record unit and not
     *  #sys. It classifies a unit {@link #unitOk} accepted; it does not validate one. */
    static boolean packageUnit(String u) {
        return recordKind(u) == null && !sysUnit(u);
    }

    /** The count of a record unit, or 0 when u is not one. */
    static int recordCount(String u) {
        if (recordKind(u) == null) return 0;
        return Integer.parseInt(u.substring(u.indexOf(':') + 1)); // at most five digits: no overflow
    }

    /** Whether n edits are one edit: the words then take the singular. */
    private static boolean oneEdit(long n) {
        return n == 1;
    }

    /** n edits of a record kind as the words say them: "1 contact edit", "4 contact edits". */
    private static String edits(String kind, long n) {
        String noun = "contact".equals(kind) ? CONTACT_EDIT : EVENT_EDIT;
        return oneEdit(n) ? "1 " + noun : n + " " + noun + "s";
    }

    /** A record unit's edits as the words say them. */
    private static String recordEdits(String unit) {
        return edits(recordKind(unit), recordCount(unit));
    }

    /** The verb that agrees with recordEdits(unit). */
    private static String recordWas(String unit) {
        return oneEdit(recordCount(unit)) ? " was" : " were";
    }

    /** A label as the agent sends it: any text without a control character; "" is a label (not named). */
    static boolean labelOk(String l) {
        if (l == null || l.length() > MAX_FIELD) return false;
        for (int i = 0; i < l.length(); i++) {
            if (Character.isISOControl(l.charAt(i))) return false;
        }
        return true;
    }

    /** The positive decimal minute in d, or -1. No sign, no space, at most 12 digits (no overflow). */
    static long minute(String d) {
        if (d == null || d.isEmpty() || d.length() > 12) return -1;
        for (int i = 0; i < d.length(); i++) {
            char c = d.charAt(i);
            if (c < '0' || c > '9') return -1;
        }
        long v = Long.parseLong(d);
        return v > 0 && v <= MAX_MINUTE ? v : -1;
    }

    /** The minute as milliseconds, for the time format. */
    static long minuteMs(long minute) {
        return minute * 60_000L; // minute <= MAX_MINUTE, so no overflow
    }

    /** The newest minute of es, or 0 for none. */
    static long newest(List<Entry> es) {
        long n = 0;
        for (Entry e : es) n = Math.max(n, e.minute);
        return n;
    }

    // ---- The notification's words.

    /** A device label as the notification says it: the label, or "your other device" for "". */
    static String device(String label) {
        return (label == null || label.isEmpty()) ? OTHER_DEVICE : label;
    }

    /** An app's label as the words say it: the label, or "An app" when this user cannot read one. */
    static String app(String label) {
        return (label == null || label.trim().isEmpty()) ? AN_APP : label;
    }

    /** The distinct units of es, in order. */
    static List<String> units(List<Entry> es) {
        Set<String> u = new LinkedHashSet<>();
        for (Entry e : es) u.add(e.unit);
        return new ArrayList<>(u);
    }

    /** A minute as the notification shows it: DateFormat MEDIUM date, SHORT time, in zone (the receiver passes the
     *  session's default zone). */
    static String when(long minute, java.util.TimeZone zone) {
        java.text.DateFormat df = java.text.DateFormat.getDateTimeInstance(
                java.text.DateFormat.MEDIUM, java.text.DateFormat.SHORT);
        df.setTimeZone(zone);
        return df.format(new java.util.Date(minuteMs(minute)));
    }

    /** The notification's text for the entries es of one read: one {@link #notificationLine} per entry, in order, one
     *  per line; past {@link #NOTIFICATION_LINES} entries, "and <k> more.". labels holds the app label of a package
     *  unit (absent or null: "An app"; a record or #sys unit never reads it); time formats an entry's minute. */
    static String notificationText(List<Entry> es, Map<String, String> labels, LongFunction<String> time) {
        StringBuilder b = new StringBuilder();
        int shown = Math.min(es.size(), NOTIFICATION_LINES);
        for (int i = 0; i < shown; i++) {
            Entry e = es.get(i);
            if (i > 0) b.append('\n');
            b.append(notificationLine(e.unit, labels == null ? null : labels.get(e.unit), e.won, time.apply(e.minute)));
        }
        if (es.size() > shown) b.append('\n').append(String.format(java.util.Locale.ROOT, MORE, es.size() - shown));
        return b.toString();
    }

    /** The notification's sentence for one entry of this device's own discards, with {@link #THIS_DEVICE} as the
     *  device that lost the changes. A record or #sys unit never takes appLabel. */
    static String notificationLine(String unit, String appLabel, String won, String time) {
        if (sysUnit(unit)) return sysNotKept(won, time);
        if (recordKind(unit) == null) {
            return appKept(appLabel, won, THIS_DEVICE, time);
        }
        return recordKept(unit, won, THIS_DEVICE, time);
    }

    /** The notification's app sentence. lostWords is the losing device as the words say it. */
    private static String appKept(String appLabel, String won, String lostWords, String time) {
        return app(appLabel) + " was changed on two devices at once. The copy from " + device(won)
                + " was kept and the changes made on " + lostWords + " were discarded (" + time + ").";
    }

    /** The notification's record sentence. lostWords is the losing device as the words say it. */
    private static String recordKept(String unit, String won, String lostWords, String time) {
        return recordEdits(unit) + " made on " + lostWords + recordWas(unit) + " not kept. The copy from "
                + device(won) + " is kept (" + time + ").";
    }

    /** The notification's #sys sentence: this device lost, so its account changes of this session are not kept. It
     *  claims no change (the accounts are sealed on every save) and promises no later save (a refused #sys push
     *  never advances the base, so every later #sys save of the session is refused too). */
    private static String sysNotKept(String won, String time) {
        return YOUR_ACCOUNTS + " were saved by " + device(won) + " first, so account changes made on " + THIS_DEVICE
                + " in this session will not be kept (" + time + ").";
    }

    // ---- The sign-in card, one block per event (NWP-20270106-05).

    /** The changes one device lost in one minute: its label ("" = not named), the minute and the distinct units, in
     *  reply order. It holds no won label. */
    static final class Event {
        final String lost;
        final long minute;
        final Set<String> units = new LinkedHashSet<>();

        Event(String lost, long minute) {
            this.lost = lost;
            this.minute = minute;
        }
    }

    /** The events of es: the entries that share the lost label and the minute, newest first, ties in reply order. */
    static List<Event> events(List<Entry> es) {
        Map<String, Event> by = new LinkedHashMap<>();
        for (Entry e : es) {
            String key = e.minute + "\t" + e.lost;
            Event ev = by.get(key);
            if (ev == null) by.put(key, ev = new Event(e.lost, e.minute));
            ev.units.add(e.unit);
        }
        List<Event> out = new ArrayList<>(by.values());
        out.sort((a, b) -> Long.compare(b.minute, a.minute)); // a stable sort
        return out;
    }

    /** An event's lead: its date and time in zone, and for the newest event {@link #CARD_ONE_COPY} too. The date says
     *  its year only when that is not nowMs's year (PROPOSED: the 2026-12-22 card shows no year). */
    static String lead(Event ev, boolean newest, java.util.TimeZone zone, long nowMs) {
        java.util.Date at = new java.util.Date(minuteMs(ev.minute));
        boolean thisYear = year(at.getTime(), zone) == year(nowMs, zone);
        java.text.DateFormat date = new java.text.SimpleDateFormat(thisYear ? "MMM d" : "MMM d, yyyy",
                java.util.Locale.getDefault());
        java.text.DateFormat time = java.text.DateFormat.getTimeInstance(java.text.DateFormat.SHORT);
        date.setTimeZone(zone);
        time.setTimeZone(zone);
        String s = String.format(java.util.Locale.ROOT, CARD_LEAD, date.format(at), time.format(at));
        return newest ? s + " " + CARD_ONE_COPY : s;
    }

    private static int year(long ms, java.util.TimeZone zone) {
        java.util.Calendar c = new java.util.GregorianCalendar(zone);
        c.setTimeInMillis(ms);
        return c.get(java.util.Calendar.YEAR);
    }

    /** An event's heading: the device whose changes were not kept. */
    static String heading(Event ev) {
        String l = (ev.lost == null || ev.lost.isEmpty()) ? ANOTHER_DEVICE : ev.lost;
        return String.format(java.util.Locale.ROOT, CARD_HEADING, l);
    }

    /** An event's list items. A record kind is one item and so is #sys. */
    private static final class Items {
        /** What the list line may name: the labelled apps, then the record kinds, then the accounts. */
        final List<String> named = new ArrayList<>();
        /** The labels of the {@link #SYSTEM_PARTS} that have one. */
        final List<String> system = new ArrayList<>();
        /** Packages, system parts included, with no label this user can read. */
        int unlabelled;

        int total() {
            return named.size() + system.size() + unlabelled;
        }
    }

    /** labels holds the app label of a package unit (absent, null or blank: not readable). */
    private static Items items(Event ev, Map<String, String> labels) {
        Items it = new Items();
        long contacts = 0, calendar = 0;
        boolean sys = false;
        for (String u : ev.units) {
            if (packageUnit(u)) {
                String l = labels.get(u);
                if (l == null || l.trim().isEmpty()) it.unlabelled++;
                else (SYSTEM_PARTS.contains(u) ? it.system : it.named).add(l);
            } else if (sysUnit(u)) {
                sys = true;
            } else if ("contact".equals(recordKind(u))) {
                contacts += recordCount(u);
            } else {
                calendar += recordCount(u);
            }
        }
        if (contacts > 0) it.named.add(edits("contact", contacts));
        if (calendar > 0) it.named.add(edits("event", calendar));
        if (sys) it.named.add(YOUR_ACCOUNTS);
        return it;
    }

    private static String more(int n) {
        return String.format(java.util.Locale.ROOT, CARD_MORE, n);
    }

    /** An event's list line: at most {@link #CARD_NAMES} names and a count of every other item. System parts and
     *  unlabelled packages are only counted. With nothing to name: "1 app" or "<n> apps". */
    static String shortLine(Event ev, Map<String, String> labels) {
        Items it = items(ev, labels);
        int total = it.total(), shown = Math.min(it.named.size(), CARD_NAMES), rest = total - shown;
        if (shown == 0) return total == 1 ? CARD_ONE_APP : String.format(java.util.Locale.ROOT, CARD_APPS, total);
        List<String> parts = new ArrayList<>(it.named.subList(0, shown));
        String last = rest > 0 ? more(rest) : parts.remove(shown - 1);
        return parts.isEmpty() ? last : String.join(", ", parts) + " and " + last;
    }

    /** An event's expanded list, one item per line: every name, the labelled system parts, then "and <n> more" for
     *  the packages with no label. */
    static String expandedList(Event ev, Map<String, String> labels) {
        Items it = items(ev, labels);
        List<String> lines = new ArrayList<>(it.named);
        lines.addAll(it.system);
        if (it.unlabelled > 0) lines.add("and " + more(it.unlabelled));
        return String.join("\n", lines);
    }

    /** Whether the expanded list names more than the list line does. */
    static boolean expandable(Event ev, Map<String, String> labels) {
        Items it = items(ev, labels);
        return it.named.size() > CARD_NAMES || !it.system.isEmpty();
    }

    // ---- The immediate notification's progress, kept in the session user's no-backup dir.

    /**
     * What this session's receiver has told: the cursor it sends with GET-DISCARD-NOW and the (minute, unit) keys
     * already in a notification. The agent answers only entries later than the cursor; the cursor stays one minute
     * behind the newest entry seen, so a second unit discarded later in that same minute still comes back, and the
     * told keys keep the first one from being told twice. Keys at or before the cursor are dropped: the agent never
     * answers them again.
     *
     * The file is bound to one Android user by its token (the user's serial and creation time): the chooser's data
     * dir roams with the profile, and a cursor from another session (another device's clock) would hide new entries.
     * It holds no label, no profile name and no passphrase.
     */
    static final class Progress {
        final String token;
        long cursor;
        final TreeSet<String> told = new TreeSet<>();

        Progress(String token) {
            this.token = token == null ? "" : token;
        }

        /** The entries of es not told yet, in order, one per key. */
        List<Entry> fresh(List<Entry> es) {
            List<Entry> out = new ArrayList<>();
            Set<String> seen = new java.util.HashSet<>();
            for (Entry e : es) {
                String k = e.key();
                if (e.minute <= cursor || told.contains(k) || !seen.add(k)) continue;
                out.add(e);
            }
            return out;
        }

        /** Record es told (after its notification was posted, or when it held nothing new): add its keys, move the
         *  cursor to one minute behind the newest, and drop the keys at or before the cursor. */
        void told(List<Entry> es) {
            for (Entry e : es) told.add(e.key());
            long n = newest(es);
            if (n - 1 > cursor) cursor = n - 1;
            List<String> drop = new ArrayList<>();
            for (String k : told) {
                if (keyMinute(k) <= cursor) drop.add(k);
            }
            told.removeAll(drop);
        }

        /** "v1\t<token>\n<cursor>\n" then one "<minute>\t<unit>\n" per told key. */
        String serialize() {
            StringBuilder b = new StringBuilder("v1\t").append(token).append('\n').append(cursor).append('\n');
            for (String k : told) b.append(k).append('\n');
            return b.toString();
        }

        /** The stored progress when its text is well formed and its token is this user's; else a fresh one (cursor
         *  0), which at worst tells this session's discards once more. */
        static Progress load(String text, String token) {
            Progress fresh = new Progress(token);
            if (text == null || token == null || token.isEmpty()) return fresh;
            String[] l = text.split("\n", -1);
            if (l.length < 3 || !("v1\t" + token).equals(l[0])) return fresh;
            long c;
            if ("0".equals(l[1])) c = 0;
            else if ((c = minute(l[1])) < 0) return fresh;
            Progress p = new Progress(token);
            p.cursor = c;
            for (int i = 2; i < l.length; i++) {
                if (l[i].isEmpty()) continue;
                int tab = l[i].indexOf('\t');
                if (tab < 0) return fresh;
                long t = minute(l[i].substring(0, tab));
                if (t < 0 || !unitOk(l[i].substring(tab + 1))) return fresh;
                if (t > c) p.told.add(l[i]);
            }
            return p;
        }

        private static long keyMinute(String k) {
            int tab = k.indexOf('\t');
            return tab < 0 ? -1 : minute(k.substring(0, tab));
        }
    }
}
