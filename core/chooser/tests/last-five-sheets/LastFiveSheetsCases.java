package com.nowhere.chooser;

import java.util.List;

import com.nowhere.chooser.PopupSheet.Button;
import com.nowhere.chooser.PopupSheet.Confirm;
import com.nowhere.chooser.PopupSheet.Style;
import com.nowhere.chooser.PopupSheet.Tone;
import com.nowhere.chooser.PopupSheet.Working;

/**
 * NWP-20261211-22: the last five plain dialogs outside the gate's report as design A models (GateNoticeSheets.notices,
 * BuildWarningNotice.sheet, PrivateDnsDowngrade.sheet, PopupSheet.Working) and the widened warning-notice rule. Run by
 * core/vendor-common/bin/test-last-five-sheets-java.sh. Each failure line names its case.
 */
final class LastFiveSheetsCases {
    private static int failed;

    private static void check(String name, boolean ok) {
        if (ok) return;
        failed++;
        System.out.println("  FAIL  " + name);
    }

    private static boolean button(Confirm c, int i, String label, Style style) {
        if (c == null || c.buttons.size() <= i) return false;
        Button b = c.buttons.get(i);
        return b != null && label.equals(b.label) && b.style == style;
    }

    private static Confirm warning(Button... buttons) {
        return new Confirm(Tone.WARNING, "A title", "One sentence.", null, java.util.Arrays.asList(buttons));
    }

    private static boolean only(List<String> breaches, String reason) {
        return breaches.size() == 1 && reason.equals(breaches.get(0));
    }

    public static void main(String[] args) {
        Confirm n = GateNoticeSheets.notices();
        check("C1 notices is routine", n != null && n.tone == Tone.ROUTINE);
        check("C1 notices title is Notices", n != null && "Notices".equals(n.title));
        check("C1 notices context is empty", n != null && "".equals(n.context));
        check("C1 notices has no lines", n != null && n.lines.isEmpty());
        check("C1 notices has one button, Close, green", n != null && n.buttons.size() == 1
                && button(n, 0, "Close", Style.GREEN_FILLED));
        check("C1 notices breaks no rule", PopupSheet.violations(n).isEmpty());

        Confirm b = BuildWarningNotice.sheet();
        check("C1 build warning is the warning tone", b != null && b.tone == Tone.WARNING);
        check("C1 build warning title is TITLE", b != null && BuildWarningNotice.TITLE.equals(b.title));
        check("C1 build warning context is TEXT", b != null && BuildWarningNotice.TEXT.equals(b.context));
        check("C1 build warning has no lines", b != null && b.lines.isEmpty());
        check("C1 build warning has one button, BUTTON, green", b != null && b.buttons.size() == 1
                && button(b, 0, BuildWarningNotice.BUTTON, Style.GREEN_FILLED));
        check("C1 build warning BUTTON equals PopupSheet.CONTINUE", PopupSheet.CONTINUE.equals(BuildWarningNotice.BUTTON));
        check("C1 PopupSheet.CONTINUE is Q098's Continue", "Continue".equals(PopupSheet.CONTINUE));
        check("C1 build warning breaks no rule", PopupSheet.violations(b).isEmpty());

        Confirm d = PrivateDnsDowngrade.sheet();
        check("C1 dns is the warning tone", d != null && d.tone == Tone.WARNING);
        check("C1 dns title is TITLE", d != null && PrivateDnsDowngrade.TITLE.equals(d.title));
        check("C1 dns context is BODY", d != null && PrivateDnsDowngrade.BODY.equals(d.context));
        check("C1 dns has no lines", d != null && d.lines.isEmpty());
        check("C1 dns has two buttons", d != null && d.buttons.size() == 2);
        check("C1 dns button 0 is Stay private, green", button(d, 0, PrivateDnsDowngrade.STAY, Style.GREEN_FILLED));
        check("C1 dns button 1 is Continue without encryption, red-outlined",
                button(d, 1, PrivateDnsDowngrade.CONTINUE, Style.RED_OUTLINED));
        check("C1 dns breaks no rule", PopupSheet.violations(d).isEmpty());

        check("C1 Working with the key sentence breaks no rule",
                PopupSheet.violations(new Working("Plug in your security key and touch it when it blinks.")).isEmpty());
        check("C1 Working(\"\") gives R_EMPTY", only(PopupSheet.violations(new Working("")), PopupSheet.R_EMPTY));
        check("C1 Working(null) gives R_EMPTY", only(PopupSheet.violations(new Working(null)), PopupSheet.R_EMPTY));
        check("C1 a null Working gives R_EMPTY", only(PopupSheet.violations((Working) null), PopupSheet.R_EMPTY));
        check("C1 Working with \"&\" gives R_AMPERSAND",
                only(PopupSheet.violations(new Working("Saving & restarting…")), PopupSheet.R_AMPERSAND));

        check("C1 a warning with one green Go on breaks R_WARNING_BUTTONS",
                PopupSheet.violations(warning(new Button("Go on", Style.GREEN_FILLED))).contains(PopupSheet.R_WARNING_BUTTONS));
        check("C1 a warning with one green Continue passes",
                PopupSheet.violations(warning(new Button(PopupSheet.CONTINUE, Style.GREEN_FILLED))).isEmpty());
        check("C1 a warning with one outlined Continue breaks R_WARNING_BUTTONS",
                PopupSheet.violations(warning(new Button(PopupSheet.CONTINUE, Style.OUTLINED)))
                        .contains(PopupSheet.R_WARNING_BUTTONS));
        check("C1 a warning with a green Continue and Not now breaks R_WARNING_BUTTONS",
                PopupSheet.violations(warning(new Button(PopupSheet.CONTINUE, Style.GREEN_FILLED),
                        new Button(PopupSheet.NOT_NOW, Style.OUTLINED))).contains(PopupSheet.R_WARNING_BUTTONS));
        check("C1 a warning with one green Got it still passes",
                PopupSheet.violations(warning(new Button(PopupSheet.GOT_IT, Style.GREEN_FILLED))).isEmpty());

        if (failed > 0) {
            System.out.println(failed + " case(s) failed");
            System.exit(1);
        }
        System.out.println("  ok    C1 all cases pass");
    }
}
