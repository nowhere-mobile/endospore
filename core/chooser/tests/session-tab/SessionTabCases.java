package com.nowhere.chooser;

import java.util.Arrays;

/**
 * NWP-20261213-02: SessionTab's decisions and the B3 palette roles the Session tab draws with. Run by
 * core/chooser/test-session-tab-java.sh, which names the check that convicts each mutant:
 *
 *   I1 initial keeps the typed case     G1 glyph: a throwaway or no initial     T1 saveText drops the prefix
 *   P1 STORED  P2 LOCAL  P3 LOCAL offline  P4 CHECKING  P5 UNKNOWN  P6 STORED offline: the parts, in order
 *   P7 PRIVACY exactly when PresetPicker.cardShown                            R1 the 13 B3 roles, both looks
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
            UPDATE = SessionTab.Part.UPDATE, PRIVACY = SessionTab.Part.PRIVACY;

    /** want, then (with an update) want with UPDATE before a trailing PRIVACY, or at the end. */
    static void parts(String tag, String type, boolean offline, SessionTab.Part... want) {
        eq(tag, Arrays.toString(SessionTab.parts(type, offline, false)), Arrays.toString(want),
                type + (offline ? " offline" : "") + ", no update");
        SessionTab.Part[] up = new SessionTab.Part[want.length + 1];
        int n = 0;
        for (SessionTab.Part p : want) {
            if (p == PRIVACY) up[n++] = UPDATE;
            up[n++] = p;
        }
        if (n == want.length) up[n++] = UPDATE;
        eq(tag, Arrays.toString(SessionTab.parts(type, offline, true)), Arrays.toString(up),
                type + (offline ? " offline" : "") + ", an update offered");
        for (boolean u : new boolean[] {false, true}) {
            boolean local = "LOCAL".equals(type);
            check("P7", SessionTab.has(SessionTab.parts(type, offline, u), PRIVACY) == PresetPicker.cardShown(local, offline),
                    type + (offline ? " offline" : "") + (u ? " +update" : "") + ": PRIVACY follows cardShown");
        }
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
        eq("T1", SessionTab.saveText(SaveStatusLine.text("", "5 min ago", "")), "Saved 5 min ago", "saved");
        eq("T1", SessionTab.saveText(SaveStatusLine.text("", null, "")), "Not saved yet this session", "not saved");
        eq("T1", SessionTab.saveText("Can't check what's saved right now."), "Can't check what's saved right now.",
                "a line with no prefix, unchanged");
        eq("T1", SessionTab.saveText("saved today"), "saved today", "no prefix: not even upper-cased");
        eq("T1", SessionTab.saveText(null), "", "null");

        parts("P1", "STORED", false, SAVE_ROW, LOCK, LOG_OFF, PRIVACY);
        parts("P2", "LOCAL", false, SAVE_TO_STORE, SAVE_NOTE, LOG_OFF_MORE);
        parts("P3", "LOCAL", true, OFFLINE_NOTE, LOG_OFF_ALONE, PRIVACY);
        parts("P4", "CHECKING", false, LOCK, LOG_OFF, PRIVACY);
        parts("P5", "UNKNOWN", false, LOCK, LOG_OFF, PRIVACY);
        parts("P6", "STORED", true, OFFLINE_NOTE, LOCK, LOG_OFF, PRIVACY);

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
