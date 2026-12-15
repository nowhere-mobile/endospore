package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * NWP-20261206-10: the sign-out group's confirmations on the shared bottom sheet (docs/backlog.md, "Popups are plain
 * dialogs: the choice pickers and the confirmations move to one bottom-sheet design", design A, slice 3 part 1): the
 * update card's "Sign out and install?" and the held apps' "Release ...?". Both are routine sheets. ProfileActivity
 * draws them with SheetDialog.confirm.
 *
 * NWP-20261229-23: a Log off tapped during a call asks first (docs/product-decisions.md 2026-11-18, "logging off cuts
 * the phone line", rule 2): endCall() is the warning sheet "End the call and log off?". Its green way out keeps the
 * call and the session; its red-outlined risk ends the call and signs out. askBeforeLogoff decides when to show it.
 *
 * The install texts come from OtaUpdate (installContext, installLines), so the sheet and OtaUpdate.installConfirm
 * cannot drift apart. The release texts are the old dialog's three paragraphs, word for word.
 *
 * ⚠ The tones, the install button's word and every endCall() text are DRAFTS for Chester; the PR and the commit carry
 * the mockup.
 *
 * Pure java.util so a javac suite can compile it off the build host (core/vendor-common/bin/test-signout-sheets-java.sh).
 */
final class SignOutSheets {
    private SignOutSheets() {}

    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String INSTALL_TITLE = "Sign out and install?";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String INSTALL = "Sign out and install";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String RELEASE = "Release";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String KEEP_HOLDING = "Keep holding";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String ONE = "it";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String ALL = "them";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String RELEASE_TITLE_HEAD = "Release ";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String RELEASE_TITLE_TAIL = "?";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String RELEASE_OPEN = "Your other device will be able to open ";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String RELEASE_KEPT = ". Nothing is deleted and ";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String RELEASE_WORKS = " keeps working here.";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String RELEASE_THEN = "If your other device then opens ";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String RELEASE_HELD = " becomes held THERE — and you won't be able to open ";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String RELEASE_UNTIL = " here until that device lets go.";
    // DRAFT (NWP-20261206-10): mockup for Chester
    static final String RELEASE_REACH = "Either way it takes a few minutes to reach your other device.";

    // DRAFT (NWP-20261229-23): the decision's own question; its exact wording is for Chester
    static final String END_CALL_TITLE = "End the call and log off?";
    // DRAFT (NWP-20261229-23): mockup for Chester
    static final String END_CALL_CONTEXT = "Logging off ends the call you're on.";
    // DRAFT (NWP-20261229-23): mockup for Chester
    static final String STAY_ON_CALL = "Stay on the call";
    // DRAFT (NWP-20261229-23): mockup for Chester
    static final String END_AND_LOG_OFF = "End call and log off";

    /** NWP-20261229-23: does a Log off tap ask first? {@code inCall} is TelecomManager.isInCall(): TRUE asks; FALSE
     *  and null (the check failed) sign out at once, as IdleLogoffReceiver proceeds on a failed check. */
    static boolean askBeforeLogoff(Boolean inCall) {
        return Boolean.TRUE.equals(inCall);
    }

    /** NWP-20261229-23: the Log off tap's question during a call. Warning: "Stay on the call" is the green way out and
     *  changes nothing; "End call and log off" is the red-outlined risk. */
    static PopupSheet.Confirm endCall() {
        return new PopupSheet.Confirm(PopupSheet.Tone.WARNING, END_CALL_TITLE, END_CALL_CONTEXT,
                new ArrayList<PopupSheet.Line>(),
                Arrays.asList(new PopupSheet.Button(STAY_ON_CALL, PopupSheet.Style.GREEN_FILLED),
                        new PopupSheet.Button(END_AND_LOG_OFF, PopupSheet.Style.RED_OUTLINED)));
    }

    /** The update card's confirmation. {@code local} = a session that is not saved to the store, which a sign-out
     *  erases. Routine: "Sign out and install" is the green button, "Not now" is outlined. */
    static PopupSheet.Confirm install(boolean local) {
        List<PopupSheet.Line> lines = new ArrayList<>();
        for (String l : OtaUpdate.installLines()) lines.add(new PopupSheet.Line(l, null));
        return new PopupSheet.Confirm(PopupSheet.Tone.ROUTINE, INSTALL_TITLE, OtaUpdate.installContext(local), lines,
                Arrays.asList(new PopupSheet.Button(INSTALL, PopupSheet.Style.GREEN_FILLED),
                        new PopupSheet.Button(PopupSheet.NOT_NOW, PopupSheet.Style.OUTLINED)));
    }

    /** The held apps' Release confirmation. {@code what} names the app or "N apps"; {@code all} = every held app.
     *  Routine (DRAFT: nothing is deleted): "Release" is the green button, "Keep holding" is outlined. */
    static PopupSheet.Confirm release(String what, boolean all) {
        final String it = all ? ALL : ONE;
        return new PopupSheet.Confirm(PopupSheet.Tone.ROUTINE, RELEASE_TITLE_HEAD + what + RELEASE_TITLE_TAIL,
                RELEASE_OPEN + it + RELEASE_KEPT + what + RELEASE_WORKS,
                Arrays.asList(new PopupSheet.Line(RELEASE_THEN + it + ", " + it + RELEASE_HELD + it + RELEASE_UNTIL, null),
                        new PopupSheet.Line(RELEASE_REACH, null)),
                Arrays.asList(new PopupSheet.Button(RELEASE, PopupSheet.Style.GREEN_FILLED),
                        new PopupSheet.Button(KEEP_HOLDING, PopupSheet.Style.OUTLINED)));
    }
}
