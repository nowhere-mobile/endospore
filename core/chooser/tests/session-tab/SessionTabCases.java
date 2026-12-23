package com.nowhere.chooser;

import java.util.Arrays;

/**
 * NWP-20261213-02: SessionTab's decisions and the B3 palette roles the Session tab draws with. Run by
 * core/chooser/test-session-tab-java.sh, which names the check that convicts each mutant:
 *
 *   I1 initial keeps the typed case     G1 glyph: a throwaway or no initial     T1 saveText drops the prefix
 *   P1 STORED  P2 LOCAL  P3 LOCAL offline  P4 CHECKING  P5 UNKNOWN  P6 STORED offline: the parts, in order
 *   P7 PRIVACY exactly when PresetPicker.cardShown                            R1 the 13 B3 roles, both looks
 *
 * NWP-20261220-12, the "This session" card:
 *   P-card the card's rows in order, each exactly on its destination's rule, over every session and offer
 *   P-google no Google row below one account         P-throw a throwaway shows none of the card's shortcuts
 *   V-storage V-google V-sim V-tie V-standby the value lines; a failed read gives null (no second line)
 *   V-term Storage's term on the Data tab's billing arms: pending, moving, no grant, a failed read
 *
 * NWP-20270101-16, the Storage line's read log:
 *   V-read readClass: ok, empty, timeout (first, even with text), unreachable, err (a first token that starts ERR)
 *   V-log storageReadLog's exact line, a class outside the five written as err
 *   V-nodigit a reply that carries bytes, covered, dates gives a class: the line holds no digit but the duration's
 */
public final class SessionTabCases {
    static int fails = 0;

    static void check(String tag, boolean ok, String what) {
        System.out.println((ok ? "  ok    " : "  FAIL  ") + tag + " " + what);
        if (!ok) fails++;
    }

    static void eq(String tag, Object got, Object want, String what) {
        boolean ok = want == null ? got == null : want.equals(got);
        check(tag, ok, what + ": got <" + got + ">, want <" + want + ">");
    }

    static final SessionTab.Part SAVE_ROW = SessionTab.Part.SAVE_ROW, LOCK = SessionTab.Part.LOCK,
            LOG_OFF = SessionTab.Part.LOG_OFF, SAVE_TO_STORE = SessionTab.Part.SAVE_TO_STORE,
            SAVE_NOTE = SessionTab.Part.SAVE_NOTE, LOG_OFF_MORE = SessionTab.Part.LOG_OFF_MORE,
            LOG_OFF_ALONE = SessionTab.Part.LOG_OFF_ALONE, OFFLINE_NOTE = SessionTab.Part.OFFLINE_NOTE,
            UPDATE = SessionTab.Part.UPDATE, PRIVACY = SessionTab.Part.PRIVACY, STORAGE = SessionTab.Part.STORAGE,
            GOOGLE = SessionTab.Part.GOOGLE, SIM = SessionTab.Part.SIM, STANDBY = SessionTab.Part.STANDBY;

    /** Every destination offered: a name, the three net rows, a SIM case, two Google accounts. */
    static final SessionTab.Offers ALL = new SessionTab.Offers(true, true, true, true, true, 2);
    /** No destination fact offered: no name, no net row, no SIM case, no Google account. */
    static final SessionTab.Offers NONE = new SessionTab.Offers(false, false, false, false, false, 0);

    /** want for offers o, then (with an update) want with UPDATE at the end. */
    static void parts(String tag, String type, boolean offline, SessionTab.Offers o, String on, SessionTab.Part... want) {
        String what = type + (offline ? " offline" : "") + ", " + on;
        eq(tag, Arrays.toString(SessionTab.parts(type, offline, false, o)), Arrays.toString(want), what + ", no update");
        SessionTab.Part[] up = Arrays.copyOf(want, want.length + 1);
        up[want.length] = UPDATE;
        eq(tag, Arrays.toString(SessionTab.parts(type, offline, true, o)), Arrays.toString(up), what + ", an update offered");
        for (boolean u : new boolean[] {false, true}) {
            boolean local = "LOCAL".equals(type);
            check("P7", SessionTab.has(SessionTab.parts(type, offline, u, o), PRIVACY) == PresetPicker.cardShown(local, offline),
                    what + (u ? " +update" : "") + ": PRIVACY follows cardShown");
        }
    }

    static final SessionTab.Part[] CARD = { SAVE_ROW, STORAGE, GOOGLE, SIM, PRIVACY, STANDBY };

    /** P-card over every session type, offline, update and offer: each card part exactly on its destination's rule, the
     *  card's parts in CARD order after the identity card's, UPDATE last. P-google: never a Google row below 1 account.
     *  P-throw: a throwaway shows none of the card's shortcuts. */
    static void cardRules() {
        int bad = 0, badGoogle = 0, badThrow = 0, n = 0;
        String first = null;
        for (String type : new String[] {"STORED", "LOCAL", "CHECKING", "UNKNOWN"})
        for (boolean offline : new boolean[] {false, true})
        for (boolean upd : new boolean[] {false, true})
        for (int bits = 0; bits < 32; bits++)
        for (int g : new int[] {-1, 0, 1, 3}) {
            boolean hasName = (bits & 1) != 0, mob = (bits & 2) != 0, hot = (bits & 4) != 0, loc = (bits & 8) != 0;
            boolean simCase = (bits & 16) != 0;
            SessionTab.Offers o = new SessionTab.Offers(hasName, mob, hot, loc, simCase, g);
            SessionTab.Part[] got = SessionTab.parts(type, offline, upd, o);
            boolean local = "LOCAL".equals(type);
            boolean unknown = "CHECKING".equals(type) || "UNKNOWN".equals(type);
            boolean[] want = {
                !offline && !local && !unknown,
                ProfileTabs.allowed(ProfileTabs.Tab.DATA, local, offline),
                GoogleSignOut.offered(type, offline) && g >= 1,
                SettingsRows.net(type, offline, hasName, mob, hot, loc) && simCase,
                PresetPicker.cardShown(local, offline),
                SettingsRows.standby(type, offline, hasName),
            };
            StringBuilder exp = new StringBuilder();
            for (SessionTab.Part q : got) if (!SessionTab.inCard(q) && q != UPDATE) exp.append(q).append(',');
            for (int i = 0; i < CARD.length; i++) if (want[i]) exp.append(CARD[i]).append(',');
            if (upd) exp.append(UPDATE).append(',');
            StringBuilder have = new StringBuilder();
            for (SessionTab.Part q : got) have.append(q).append(',');
            n++;
            String desc = type + (offline ? " offline" : "") + (upd ? " +update" : "") + " name=" + hasName + " mob=" + mob
                    + " hot=" + hot + " loc=" + loc + " simCase=" + simCase + " google=" + g + ": got " + have + " want " + exp;
            if (!have.toString().equals(exp.toString())) { bad++; if (first == null) first = desc; }
            if (g < 1 && SessionTab.has(got, GOOGLE)) badGoogle++;
            if (local && !offline) for (SessionTab.Part q : CARD) if (SessionTab.has(got, q)) { badThrow++; break; }
        }
        check("P-card", bad == 0, n + " sessions and offers: each card row on its destination's rule, in order"
                + (first == null ? "" : "; first wrong: " + first));
        check("P-google", badGoogle == 0, "no Google row with 0 accounts or a failed count (" + badGoogle + " wrong)");
        check("P-throw", badThrow == 0, "a throwaway shows none of the card's shortcuts (" + badThrow + " wrong)");
    }

    static void role(String name, int got, int want) {
        check("R1", got == want, name + " = 0x" + Integer.toHexString(got).toUpperCase()
                + ", want 0x" + Integer.toHexString(want).toUpperCase());
    }

    public static void main(String[] a) {
        eq("I1", SessionTab.initial("alex"), "a", "initial(\"alex\")");
        eq("I1", SessionTab.initial(" Émile"), "É", "initial(\" Émile\")");
        eq("I1", SessionTab.initial("😀 smile"), "😀", "initial of a surrogate pair, whole");
        eq("I1", SessionTab.initial(null), null, "initial(null)");
        eq("I1", SessionTab.initial("  "), null, "initial(\"  \")");

        check("G1", SessionTab.glyph("LOCAL", false, "alex"), "a throwaway draws the glyph");
        check("G1", !SessionTab.glyph("LOCAL", true, "alex"), "an offline LOCAL session with a name draws its initial");
        check("G1", SessionTab.glyph("STORED", false, null), "no name draws the glyph");
        check("G1", SessionTab.glyph("STORED", false, " "), "a blank name draws the glyph");
        check("G1", !SessionTab.glyph("STORED", false, "alex"), "a stored session with a name draws its initial");

        eq("T1", SessionTab.saveText(SaveStatusLine.text("r1", null, "")), "Saving now…", "saving");
        eq("T1", SessionTab.saveText(SaveStatusLine.text("", null, "nocredit")),
                "Last save failed: plan out of credit", "nocredit");
        eq("T1", SessionTab.saveText(SaveStatusLine.text("", "5 min ago", "fail")),
                "Saved 5 min ago · last try failed", "fail, saved before");
        eq("T1", SessionTab.saveText(SaveStatusLine.text("", null, "fail")), "Last save failed", "fail, never saved");
        eq("T1", SessionTab.saveText(SaveStatusLine.text("", null, "refused")), "Last save held back", "refused");
        eq("T1", SessionTab.saveText(SaveStatusLine.text("", "5 min ago", "server")),
                "Last save failed: the server refused the save", "server (a gateway 5xx), saved before");
        eq("T1", SessionTab.saveText(SaveStatusLine.text("", "5 min ago", "")), "Saved 5 min ago", "saved");
        eq("T1", SessionTab.saveText(SaveStatusLine.text("", null, "")), "Not saved yet this session", "not saved");
        eq("T1", SessionTab.saveText("Can't check what's saved right now."), "Can't check what's saved right now.",
                "a line with no prefix, unchanged");
        eq("T1", SessionTab.saveText("saved today"), "saved today", "no prefix: not even upper-cased");
        eq("T1", SessionTab.saveText(null), "", "null");

        parts("P1", "STORED", false, ALL, "all offered", LOCK, LOG_OFF, SAVE_ROW, STORAGE, GOOGLE, SIM, PRIVACY, STANDBY);
        parts("P1", "STORED", false, NONE, "none offered", LOCK, LOG_OFF, SAVE_ROW, STORAGE, PRIVACY, STANDBY);
        parts("P2", "LOCAL", false, ALL, "all offered", SAVE_TO_STORE, SAVE_NOTE, LOG_OFF_MORE);
        parts("P2", "LOCAL", false, NONE, "none offered", SAVE_TO_STORE, SAVE_NOTE, LOG_OFF_MORE);
        parts("P3", "LOCAL", true, ALL, "all offered", OFFLINE_NOTE, LOG_OFF_ALONE, PRIVACY, STANDBY);
        parts("P3", "LOCAL", true, NONE, "none offered", OFFLINE_NOTE, LOG_OFF_ALONE, PRIVACY, STANDBY);
        parts("P4", "CHECKING", false, ALL, "all offered", LOCK, LOG_OFF, STORAGE, SIM, PRIVACY, STANDBY);
        parts("P4", "CHECKING", false, NONE, "none offered", LOCK, LOG_OFF, STORAGE, PRIVACY, STANDBY);
        parts("P5", "UNKNOWN", false, ALL, "all offered", LOCK, LOG_OFF, STORAGE, SIM, PRIVACY, STANDBY);
        parts("P5", "UNKNOWN", false, NONE, "none offered", LOCK, LOG_OFF, STORAGE, PRIVACY, STANDBY);
        parts("P6", "STORED", true, ALL, "all offered", OFFLINE_NOTE, LOCK, LOG_OFF, SIM, PRIVACY, STANDBY);
        parts("P6", "STORED", true, NONE, "none offered", OFFLINE_NOTE, LOCK, LOG_OFF, PRIVACY, STANDBY);
        // each destination withheld alone, from all offered, on a stored session
        parts("P-card", "STORED", false, new SessionTab.Offers(true, true, true, true, true, 0), "no Google account",
                LOCK, LOG_OFF, SAVE_ROW, STORAGE, SIM, PRIVACY, STANDBY);
        parts("P-google", "STORED", false, new SessionTab.Offers(true, true, true, true, true, 1), "1 Google account",
                LOCK, LOG_OFF, SAVE_ROW, STORAGE, GOOGLE, SIM, PRIVACY, STANDBY);
        parts("P-google", "STORED", false, new SessionTab.Offers(true, true, true, true, true, -1), "a failed count",
                LOCK, LOG_OFF, SAVE_ROW, STORAGE, SIM, PRIVACY, STANDBY);
        parts("P-card", "STORED", false, new SessionTab.Offers(true, true, true, true, false, 2), "no SIM case",
                LOCK, LOG_OFF, SAVE_ROW, STORAGE, GOOGLE, PRIVACY, STANDBY);
        parts("P-card", "STORED", false, new SessionTab.Offers(true, false, false, false, true, 2), "no net row",
                LOCK, LOG_OFF, SAVE_ROW, STORAGE, GOOGLE, PRIVACY, STANDBY);
        parts("P-card", "STORED", false, new SessionTab.Offers(true, false, false, true, true, 2), "location alone",
                LOCK, LOG_OFF, SAVE_ROW, STORAGE, GOOGLE, SIM, PRIVACY, STANDBY);
        parts("P-throw", "LOCAL", false, ALL, "a throwaway, all offered", SAVE_TO_STORE, SAVE_NOTE, LOG_OFF_MORE);
        cardRules();

        eq("V-storage", SessionTab.storageLine("1.2 GB", "10.0 GB", "12 days left"), "1.2 GB of 10.0 GB · 12 days left",
                "used, plan and term");
        eq("V-storage", SessionTab.storageLine("300 MB", "1.0 GB", "free tier"), "300 MB of 1.0 GB · free tier", "free tier");
        eq("V-storage", SessionTab.storageLine("1.2 GB", "10.0 GB", null), "1.2 GB of 10.0 GB", "no confirmed term");
        eq("V-storage", SessionTab.storageLine(null, "10.0 GB", "12 days left"), null, "GET-USAGE failed: no line");
        eq("V-storage", SessionTab.storageLine("1.2 GB", null, "12 days left"), null, "GET-ENTITLEMENT failed: no line");
        eq("V-storage", SessionTab.storageLine("", "10.0 GB", null), null, "an empty figure: no line");
        eq("V-storage", SessionTab.daysLeft(0), "expires today", "daysLeft(0)");
        eq("V-storage", SessionTab.daysLeft(1), "1 day left", "daysLeft(1)");
        eq("V-storage", SessionTab.daysLeft(30), "30 days left", "daysLeft(30)");

        // V-term: SessionTab.planTerm, the Data tab's billing arms. Day 100 (epochsec 86400) is "now".
        final long now = 100L * 86400L + 5L;
        eq("V-term", SessionTab.planTerm("OK through=0 epochsec=86400 pending=1 plangb=10", 0, now), "starting shortly",
                "a purchase not yet started, no grant yet: never free tier");
        eq("V-term", SessionTab.planTerm("OK through=0 epochsec=86400 pending=1 plangb=10", -1, now), "starting shortly",
                "a purchase not yet started, the gateway not reached");
        eq("V-term", SessionTab.planTerm("OK through=999999 epochsec=86400 moving=1 plangb=10", 0, now), null,
                "a paid plan moving to a new passphrase: no term, never free tier");
        eq("V-term", SessionTab.planTerm("OK through=130 epochsec=86400 plangb=10", 0, now), null,
                "a paid plan the servers do not show: no term, never free tier");
        eq("V-term", SessionTab.planTerm("OK through=130 epochsec=86400 plangb=10", -1, now), null,
                "a live wallet term, the gateway not reached: no term");
        eq("V-term", SessionTab.planTerm("OK through=130 epochsec=86400 plangb=10", 10737418240L, now), "30 days left",
                "a live plan the gateway confirms");
        eq("V-term", SessionTab.planTerm("OK through=100 epochsec=86400", 10737418240L, now), "expires today",
                "a confirmed plan's last period");
        eq("V-term", SessionTab.planTerm("OK through=90 epochsec=86400", 0, now), null, "an expired plan: no term");
        eq("V-term", SessionTab.planTerm("OK through=0 epochsec=86400", 0, now), null, "never leased: no term");
        eq("V-term", SessionTab.planTerm("NONE", 0, now), "free tier", "no wallet on this phone, no grant: free tier");
        eq("V-term", SessionTab.planTerm(null, 0, now), "free tier", "the wallet read failed, no grant: free tier");
        eq("V-term", SessionTab.planTerm("NONE", 10737418240L, now), null,
                "a grant this phone holds no wallet for: no term");
        eq("V-term", SessionTab.planTerm("ERR", -1, now), null, "both reads failed: no term");

        eq("V-google", SessionTab.googleLine(1), "1 signed in", "one account");
        eq("V-google", SessionTab.googleLine(3), "3 signed in", "three accounts");
        eq("V-google", SessionTab.googleLine(0), null, "no account");
        eq("V-google", SessionTab.googleLine(-1), null, "a failed count");

        eq("V-sim", SessionTab.simLine(false, null, 0), "None assigned to this profile", "owns none, the owner keeps 0");
        eq("V-sim", SessionTab.simLine(false, null, 1), "None assigned to this profile · the owner keeps 1", "owns none, 1");
        eq("V-sim", SessionTab.simLine(false, new String[] {"Work"}, 2), "None assigned to this profile · the owner keeps 2",
                "owns none: a label is never shown");
        eq("V-sim", SessionTab.simLine(true, new String[] {"Work", "Travel"}, 0), "Work, Travel", "two labels");
        eq("V-sim", SessionTab.simLine(true, new String[] {null}, 0), "SIM", "an unlabelled SIM");
        eq("V-sim", SessionTab.simLine(true, new String[] {"Work", " "}, 1), "Work, SIM · the owner keeps 1",
                "a blank label, the owner keeps 1");
        eq("V-sim", SessionTab.simLine(true, null, 0), "Assigned to this profile", "RELAY-STATUS OFF, ERR or nothing");
        eq("V-sim", SessionTab.simLine(true, new String[0], 2), "Assigned to this profile · the owner keeps 2",
                "RELAY-STATUS lists no row, the owner keeps 2");

        eq("V-tie", SessionTab.tieText("OK TIED"), "tied to this phone", "OK TIED");
        eq("V-tie", SessionTab.tieText("OK TIED PARTIAL\n"), "partly tied to this phone", "OK TIED PARTIAL");
        eq("V-tie", SessionTab.tieText("OK UNTIED"), "not tied to this phone", "OK UNTIED");
        for (String r : new String[] {"OK NOCHIP", "OK OTHER", "ERR busy", "", null}) {
            eq("V-tie", SessionTab.tieText(r), null, "SE-STATUS " + r + ": no tie text");
        }

        String[] idleWords = {"After 5 minutes", "After 15 minutes", "After 30 minutes", "After 1 hour", "Never"};
        String[] wipeWords = {"right away, once saved", "after 1 hour", "after 6 hours", "after 12 hours", "after 1 day",
                "only on power-off"};
        check("V-standby", idleWords.length == StandbySheets.LABELS.length && wipeWords.length == WipeChoice.LABELS.length,
                "control: every StandbySheets and WipeChoice index is listed");
        for (int i = 0; i < idleWords.length; i++) {
            for (int w = 0; w < wipeWords.length; w++) {
                eq("V-standby", SessionTab.standbyLine(i, w, null), idleWords[i] + " · wipe " + wipeWords[w],
                        "idle " + i + ", wipe " + w);
            }
        }
        eq("V-standby", SessionTab.standbyLine(StandbySheets.current(""), WipeChoice.selected("", ""), null),
                "After 15 minutes · wipe after 12 hours", "no prefs: the gate's defaults");
        eq("V-standby", SessionTab.standbyLine(0, 5, "tied to this phone"),
                "After 5 minutes · wipe only on power-off · tied to this phone", "with the tie state");
        eq("V-standby", SessionTab.standbyLine(StandbySheets.current("2"), 3, null), null, "an idle= no card matches");
        eq("V-standby", SessionTab.standbyLine(-1, -1, "tied to this phone"), null, "a prefs read that failed");
        eq("V-standby", SessionTab.standbyLine(5, 0, null), null, "idle out of range");
        eq("V-standby", SessionTab.standbyLine(0, 6, null), null, "wipe out of range");

        // NWP-20270101-16: V-read the class of each read behind the Storage line; V-log the one log line of a read;
        // V-nodigit a reply that carries figures gives a class, so the line holds no digit but the duration's.
        eq("V-read", SessionTab.readClass("OK bytes=1288490188", false, false), "ok", "GET-USAGE answered");
        eq("V-read", SessionTab.readClass("OK through=0 epochsec=86400 pending=1", false, false), "ok", "GET-BILLING answered");
        eq("V-read", SessionTab.readClass("OK", false, false), "ok", "a bare OK");
        eq("V-read", SessionTab.readClass("NONE", false, false), "ok", "a reply that is not an error");
        eq("V-read", SessionTab.readClass("", false, false), "empty", "an empty reply");
        eq("V-read", SessionTab.readClass(null, false, false), "empty", "no reply");
        eq("V-read", SessionTab.readClass("OK bytes=5", true, false), "timeout", "a timeout, even with text");
        eq("V-read", SessionTab.readClass("", true, true), "timeout", "a timeout before unreachable");
        eq("V-read", SessionTab.readClass("", false, true), "unreachable", "no daemon");
        eq("V-read", SessionTab.readClass("OK", false, true), "unreachable", "unreachable, even with text");
        eq("V-read", SessionTab.readClass("ERR busy", false, false), "err", "ERR busy");
        eq("V-read", SessionTab.readClass("ERR", false, false), "err", "a bare ERR");
        eq("V-read", SessionTab.readClass("ERRNOSESSION", false, false), "err", "a first token that starts with ERR");
        eq("V-read", SessionTab.readClass("OK note=ERR", false, false), "ok", "ERR past the first token");
        eq("V-log", SessionTab.storageReadLog("ok", "timeout", "unreachable", 90123),
                "session storage read: billing=ok usage=timeout ent=unreachable ms=90123", "the line");
        eq("V-log", SessionTab.storageReadLog("empty", "err", "ok", 0),
                "session storage read: billing=empty usage=err ent=ok ms=0", "empty and err");
        eq("V-log", SessionTab.storageReadLog("OK bytes=1288490188", null, "busy", 7),
                "session storage read: billing=err usage=err ent=err ms=7", "a class outside the five is err");
        java.util.List<String> five = Arrays.asList("ok", "timeout", "unreachable", "empty", "err");
        String[] figures = {"OK bytes=1288490188", "OK covered=10737418240 entitled=10737418240",
                "OK through=2911 epochsec=604800 pending=0 plangb=10", "OK until=2027-02-16", "ERR quota 1288490188",
                "1288490188"};
        for (String r : figures) {
            for (boolean to : new boolean[] {false, true}) {
                String c = SessionTab.readClass(r, to, false);
                check("V-nodigit", five.contains(c) && !c.matches(".*[0-9].*"),
                        "<" + r + ">" + (to ? " timed out" : "") + " gives a class: <" + c + ">");
                String line = SessionTab.storageReadLog(c, SessionTab.readClass(r, false, false),
                        SessionTab.readClass(r, false, true), 42);
                check("V-nodigit", line.endsWith(" ms=42") && !line.substring(0, line.length() - 2).matches(".*[0-9].*"),
                        "the line of <" + r + "> holds no digit but the duration's: " + line);
            }
        }

        GatePalette d = GatePalette.DARK, l = GatePalette.LIGHT;
        role("DARK glyph", d.glyph, 0xFF8595A4);           role("LIGHT glyph", l.glyph, 0xFF5A6878);
        role("DARK secondary", d.secondary, 0xFFA7B3BF);   role("LIGHT secondary", l.secondary, 0xFF57606A);
        role("DARK subtle", d.subtle, 0xFF8FA0AE);         role("LIGHT subtle", l.subtle, 0xFF5A6878);
        role("DARK footnote", d.footnote, 0xFF7E8C99);     role("LIGHT footnote", l.footnote, 0xFF5C6570);
        role("DARK dangerText", d.dangerText, 0xFFE87A7A); role("LIGHT dangerText", l.dangerText, 0xFFB3401B);
        role("DARK chipBg", d.chipBg, 0xFF12201D);         role("LIGHT chipBg", l.chipBg, 0xFFE6F4EF);
        role("DARK chipLn", d.chipLn, 0xFF1D3A33);         role("LIGHT chipLn", l.chipLn, 0xFFB7DDCF);
        role("DARK chipTx", d.chipTx, 0xFFCDEFE3);         role("LIGHT chipTx", l.chipTx, 0xFF0B3D2E);
        role("DARK cardLn", d.cardLn, 0xFF1E2731);         role("LIGHT cardLn", l.cardLn, 0xFFD0D7DE);
        role("DARK divider", d.divider, 0xFF1C252F);       role("LIGHT divider", l.divider, 0xFFE3E8EE);
        role("DARK chevron", d.chevron, 0xFF5C6A78);       role("LIGHT chevron", l.chevron, 0xFF8C959F);
        role("DARK buttonLn", d.buttonLn, 0xFF2C3946);     role("LIGHT buttonLn", l.buttonLn, 0xFFCDD6E0);
        role("DARK dangerLn", d.dangerLn, 0xFF3A2226);     role("LIGHT dangerLn", l.dangerLn, 0xFFE8C4B8);

        if (fails > 0) System.exit(1);
    }
}
