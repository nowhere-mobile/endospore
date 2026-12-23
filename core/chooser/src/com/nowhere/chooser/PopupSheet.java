package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.Locale;

/**
 * NWP-20261201-28: the shared bottom sheet's pure half (docs/backlog.md, "Popups are plain dialogs: the choice pickers
 * and the confirmations move to one bottom-sheet design", design A, Chester 2026-11-08). A picker is a sheet of cards,
 * one per option; a confirmation is a round tone icon, a short title, one context sentence, "what happens" lines and
 * buttons, in one of three tones. This class holds the models, the fixed words and the rules check. SheetDialog draws a
 * model and calls violations() before it shows one. A picker may carry Boxes under its cards: a heading and checkboxes
 * that each save on their own toggle (NWP-20261206-04).
 *
 * The rules: a button names its action, never OK or Cancel; "&" is spelled "and"; a destructive or risky action is
 * never the green button. Routine: one green button does the action and the others are outlined. Warning: the green
 * button is the safe way out and the risky choice is red-outlined. Destructive: a red filled button, then an outlined
 * "Keep ...". Plain information is the routine tone with one "Got it". A failure the user can only acknowledge is the
 * warning tone with one green "Got it" and nothing else (Chester, 2026-11-15, NWP-20261206-08: "3301 amber"); it has no
 * risky choice to outline in red. A warning whose green button retries the same action may have an outlined Not now
 * and no red-outlined risk (NWP-20261208-28): the Confirm says so with retry. A lone "Got it" is never destructive.
 * A routine sheet whose message says something did not go through is marked with notice (asNotice): it keeps the
 * routine rules and buttons, and SheetDialog draws the warning "!" instead of the check (NWP-20270101-20).
 * A progress sheet (Progress) is the routine tone with no buttons: a title that ends in "…", one context sentence and
 * one line; SheetDialog.Live shows it, then changes it in place to the result (NWP-20261208-28).
 * NWP-20261211-22 (drafts, for Chester's mockup): a warning notice may say "Continue" (CONTINUE, Q098's word) as its
 * one green button as well as "Got it"; a working sheet (Working) is a spinner beside one sentence, with no title and
 * no buttons, held until its caller closes it.
 *
 * Pure java.util so a javac suite can compile it off the build host (core/vendor-common/bin/test-popup-sheet-java.sh).
 */
final class PopupSheet {
    private PopupSheet() {}

    enum Tone { ROUTINE, WARNING, DESTRUCTIVE }

    enum Style { GREEN_FILLED, OUTLINED, RED_OUTLINED, RED_FILLED }

    static final String CURRENT_SUFFIX = "· current";
    static final String NOT_NOW = "Not now";
    static final String GOT_IT = "Got it";
    /** The build warning's one button (Q098, docs/product-decisions.md 2026-10-20: "It never blocks and has Continue"). */
    static final String CONTINUE = "Continue";
    /** The first words that may not sit on a green button. */
    static final List<String> DESTRUCTIVE_VERBS = Collections.unmodifiableList(Arrays.asList("Delete", "Erase", "Wipe", "Remove", "Discard", "Unbind", "Clear", "Reset", "Drop", "Forget", "Leave", "Uninstall"));

    static final String R_EMPTY = "the model or its tone is missing";
    static final String R_OK_CANCEL = "a button says OK or Cancel instead of naming its action";
    static final String R_AMPERSAND = "a text holds \"&\" instead of \"and\"";
    static final String R_GREEN_DESTRUCTIVE = "a destructive action is on the green button";
    static final String R_ROUTINE_BUTTONS = "a routine sheet needs exactly one green button and all others outlined";
    static final String R_WARNING_BUTTONS = "a warning needs one green way out, a red-outlined risk and no red filled button";
    static final String R_DESTRUCTIVE_GREEN = "a destructive sheet has a green button";
    static final String R_DESTRUCTIVE_ORDER = "a destructive sheet needs one red filled button first, then an outlined \"Keep ...\"";
    static final String R_GOT_IT_TONE = "a lone \"Got it\" is only for the routine or the warning tone";
    static final String R_TWO_CURRENT = "a picker has more than one current option";
    static final String R_PROGRESS = "a progress sheet needs a title ending in …, one context sentence and one line";

    /** One card of a picker. */
    static final class Option {
        final String name;
        final List<String> chips;
        final String description;
        final boolean current;

        Option(String name, List<String> chips, String description, boolean current) {
            this.name = name;
            this.chips = copy(chips);
            this.description = description;
            this.current = current;
        }
    }

    /** A sheet of cards. */
    static final class Picker {
        final String title;
        final List<Option> options;

        Picker(String title, List<Option> options) {
            this.title = title;
            this.options = copy(options);
        }
    }

    /** A heading and one checkbox per label under a picker's cards; checked.get(i) is box i's state. */
    static final class Boxes {
        final String heading;
        final List<String> labels;
        final List<Boolean> checked;

        Boxes(String heading, List<String> labels, List<Boolean> checked) {
            this.heading = heading;
            this.labels = copy(labels);
            this.checked = copy(checked);
        }
    }

    /** A "what happens" line; a non-null linkKey makes it a link to that screen. */
    static final class Line {
        final String text;
        final String linkKey;

        Line(String text, String linkKey) {
            this.text = text;
            this.linkKey = linkKey;
        }
    }

    static final class Button {
        final String label;
        final Style style;

        Button(String label, Style style) {
            this.label = label;
            this.style = style;
        }
    }

    /** A confirmation. */
    static final class Confirm {
        final Tone tone;
        final String title;
        final String context;
        final List<Line> lines;
        final List<Button> buttons;
        /** The green button retries the action that failed; see violations(Confirm). */
        final boolean retry;
        /** A routine sheet whose message says something did not go through (NWP-20270101-20). It changes only the
         *  icon: SheetDialog draws the warning "!" for it. violations(Confirm), the button rules and the layout stay
         *  the routine tone's. Set it with asNotice(). */
        final boolean notice;

        Confirm(Tone tone, String title, String context, List<Line> lines, List<Button> buttons) {
            this(tone, title, context, lines, buttons, false);
        }

        Confirm(Tone tone, String title, String context, List<Line> lines, List<Button> buttons, boolean retry) {
            this(tone, title, context, lines, buttons, retry, false);
        }

        private Confirm(Tone tone, String title, String context, List<Line> lines, List<Button> buttons,
                boolean retry, boolean notice) {
            this.tone = tone;
            this.title = title;
            this.context = context;
            this.lines = copy(lines);
            this.buttons = copy(buttons);
            this.retry = retry;
            this.notice = notice;
        }

        /** The same sheet with notice true; see notice. */
        Confirm asNotice() {
            return new Confirm(tone, title, context, lines, buttons, retry, true);
        }
    }

    /** A sheet that shows work in progress: the routine tone, no buttons. */
    static final class Progress {
        final String title;
        final String context;
        final String line;

        Progress(String title, String context, String line) {
            this.title = title;
            this.context = context;
            this.line = line;
        }
    }

    // DRAFT (NWP-20261211-22): mockup for Chester
    /** A sheet that shows one sentence while its caller's work runs: a spinner, the sentence, no title and no buttons. */
    static final class Working {
        final String text;

        Working(String text) {
            this.text = text;
        }
    }

    private static <T> List<T> copy(List<T> in) {
        return in == null ? Collections.<T>emptyList() : Collections.unmodifiableList(new ArrayList<>(in));
    }

    /** One fixed reason per breach of a picker's rules; empty when it has none. Never throws. */
    static List<String> violations(Picker p) {
        List<String> out = new ArrayList<>();
        if (p == null) {
            out.add(R_EMPTY);
            return out;
        }
        ampersand(p.title, out);
        int current = 0;
        for (Option o : p.options) {
            if (o == null) continue;
            ampersand(o.name, out);
            ampersand(o.description, out);
            for (String c : o.chips) ampersand(c, out);
            if (o.current) current++;
        }
        if (current > 1) out.add(R_TWO_CURRENT);
        return out;
    }

    /** One fixed reason per breach of a box list's rules; empty when it has none. Never throws. */
    static List<String> violations(Boxes b) {
        List<String> out = new ArrayList<>();
        if (b == null) {
            out.add(R_EMPTY);
            return out;
        }
        if (b.labels.size() != b.checked.size()) out.add(R_EMPTY);
        ampersand(b.heading, out);
        for (String l : b.labels) ampersand(l, out);
        return out;
    }

    /** One fixed reason per breach of a progress sheet's rules; empty when it has none. Never throws. */
    static List<String> violations(Progress p) {
        List<String> out = new ArrayList<>();
        if (p == null) {
            out.add(R_EMPTY);
            return out;
        }
        ampersand(p.title, out);
        ampersand(p.context, out);
        ampersand(p.line, out);
        if (p.title == null || !p.title.endsWith("…") || p.context == null || p.context.isEmpty()
                || p.line == null || p.line.isEmpty())
            out.add(R_PROGRESS);
        return out;
    }

    /** One fixed reason per breach of a working sheet's rules: its sentence is there and holds no "&". Never throws. */
    static List<String> violations(Working w) {
        List<String> out = new ArrayList<>();
        if (w == null || w.text == null || w.text.isEmpty()) {
            out.add(R_EMPTY);
            return out;
        }
        ampersand(w.text, out);
        return out;
    }

    /** One fixed reason per breach of a confirmation's rules; empty when it has none. Never throws. */
    static List<String> violations(Confirm c) {
        List<String> out = new ArrayList<>();
        if (c == null || c.tone == null) {
            out.add(R_EMPTY);
            if (c == null) return out;
        }
        ampersand(c.title, out);
        ampersand(c.context, out);
        for (Line l : c.lines) if (l != null) ampersand(l.text, out);
        List<Button> buttons = new ArrayList<>();
        for (Button b : c.buttons) if (b != null) buttons.add(b);
        for (Button b : buttons) {
            ampersand(b.label, out);
            if (isOkOrCancel(b.label)) out.add(R_OK_CANCEL);
            if (b.style == Style.GREEN_FILLED && isDestructiveVerb(b.label)) out.add(R_GREEN_DESTRUCTIVE);
        }
        int green = count(buttons, Style.GREEN_FILLED);
        // A warning notice: one green "Got it" and no other button. It answers the warning rule (NWP-20261206-08).
        // DRAFT (NWP-20261211-22): mockup for Chester. The build warning's "Continue" is the one other lone green label.
        boolean warningNotice = c.tone == Tone.WARNING && buttons.size() == 1
                && (GOT_IT.equals(buttons.get(0).label) || CONTINUE.equals(buttons.get(0).label))
                && buttons.get(0).style == Style.GREEN_FILLED;
        // A retry warning: a green retry of the same action, then an outlined Not now; no red-outlined risk (NWP-20261208-28).
        boolean retryWarning = c.tone == Tone.WARNING && c.retry && buttons.size() == 2
                && buttons.get(0).style == Style.GREEN_FILLED
                && buttons.get(1).style == Style.OUTLINED && NOT_NOW.equals(buttons.get(1).label);
        if (c.tone == Tone.ROUTINE && (green != 1 || count(buttons, Style.OUTLINED) != buttons.size() - 1))
            out.add(R_ROUTINE_BUTTONS);
        if (c.tone == Tone.WARNING && !warningNotice && !retryWarning
                && (green != 1 || count(buttons, Style.RED_OUTLINED) < 1 || count(buttons, Style.RED_FILLED) != 0))
            out.add(R_WARNING_BUTTONS);
        if (c.tone == Tone.DESTRUCTIVE && green != 0) out.add(R_DESTRUCTIVE_GREEN);
        if (c.tone == Tone.DESTRUCTIVE && !destructiveOrder(buttons)) out.add(R_DESTRUCTIVE_ORDER);
        if (c.tone == Tone.DESTRUCTIVE && buttons.size() == 1 && GOT_IT.equals(buttons.get(0).label)) out.add(R_GOT_IT_TONE);
        return out;
    }

    private static void ampersand(String text, List<String> out) {
        if (text != null && text.indexOf('&') >= 0) out.add(R_AMPERSAND);
    }

    private static boolean isOkOrCancel(String label) {
        if (label == null) return false;
        String l = label.trim().toLowerCase(Locale.ROOT);
        return l.equals("ok") || l.equals("okay") || l.equals("cancel");
    }

    private static boolean isDestructiveVerb(String label) {
        if (label == null) return false;
        String first = label.trim().split("\\s+", 2)[0];
        for (String v : DESTRUCTIVE_VERBS) if (v.equalsIgnoreCase(first)) return true;
        return false;
    }

    private static int count(List<Button> buttons, Style style) {
        int n = 0;
        for (Button b : buttons) if (b.style == style) n++;
        return n;
    }

    private static boolean destructiveOrder(List<Button> buttons) {
        if (buttons.size() < 2 || count(buttons, Style.RED_FILLED) != 1) return false;
        Button keep = buttons.get(1);
        return buttons.get(0).style == Style.RED_FILLED && keep.style == Style.OUTLINED && keep.label != null
                && keep.label.trim().startsWith("Keep ");
    }
}
