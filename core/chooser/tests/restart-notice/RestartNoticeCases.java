package com.nowhere.chooser;

/** NWP-20270108-20: RestartNotice's two rules and its sheet, run by core/chooser/test-orphan-sweep-clean.sh. */
public final class RestartNoticeCases {
    private static int failed = 0;

    private static void check(boolean ok, String what) {
        System.out.println((ok ? "  ok    " : "  FAIL  ") + what);
        if (!ok) failed++;
    }

    private static String show(String s) { return s == null ? "null" : "\"" + s + "\""; }

    public static void main(String[] args) {
        for (String s : new String[] {null, "", " ", "abc", "-2", "+2", " 2", "2\n", "2.0", "\u0662", "0", "1", "000000001",
                "1000000000", "4294967298"})
            check(!RestartNotice.restarted(s), "restarted(" + show(s).replace("\n", "\\n") + ") is not proved");
        for (String s : new String[] {"2", "17", "000000002", "999999999"})
            check(RestartNotice.restarted(s), "restarted(" + show(s) + ") is a restart");

        check(RestartNotice.due(true, "2", null, false, false), "due: a removal, count 2, never shown");
        check(RestartNotice.due(true, "3", "2", false, false), "due: count 3 after it was shown for 2");
        check(!RestartNotice.due(false, "2", null, false, false), "not due: no user was removed");
        check(!RestartNotice.due(true, "1", null, false, false), "not due: count 1, a power-on");
        check(!RestartNotice.due(true, "", null, false, false), "not due: an empty count");
        check(!RestartNotice.due(true, null, null, false, false), "not due: no count");
        check(!RestartNotice.due(true, "2", "2", false, false), "not due: already shown for count 2");
        check(!RestartNotice.due(true, "2", null, true, false), "not due: the sheet is on screen");
        check(!RestartNotice.due(true, "2", null, false, true), "not due: the gate is busy");

        PopupSheet.Confirm m = RestartNotice.sheet();
        check("This phone restarted by itself".equals(m.title), "the sheet's title");
        check("The session has ended. Changes since the last save weren't kept.".equals(m.context), "the sheet's text");
        check(m.tone == PopupSheet.Tone.ROUTINE, "the sheet's tone is routine");
        check(m.lines.isEmpty(), "the sheet has no lines");
        check(m.buttons.size() == 1 && "Got it".equals(m.buttons.get(0).label)
                && m.buttons.get(0).style == PopupSheet.Style.GREEN_FILLED, "the sheet has one button, a green Got it");
        check(PopupSheet.violations(m).isEmpty(), "the sheet breaks no popup rule");
        if (failed > 0) {
            System.out.println(failed + " case(s) failed");
            System.exit(1);
        }
    }
}
