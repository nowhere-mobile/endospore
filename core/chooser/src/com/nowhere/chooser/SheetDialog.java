package com.nowhere.chooser;

import android.app.Dialog;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.os.SystemClock;
import android.util.Log;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.Window;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.List;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;
import java.util.function.IntConsumer;

/**
 * NWP-20261201-28: draws a PopupSheet model as a bottom sheet in GatePalette.active()'s colours (design A,
 * docs/backlog.md "Popups are plain dialogs: ..."). No layout XML and no bitmaps. Back or a touch outside the sheet
 * only closes it, except a held sheet (confirmHeld), which only a button closes. A tap closes the sheet first and then
 * acts; the isShowing check keeps a second queued tap from acting twice. A model that breaks a rule of PopupSheet is
 * logged by count and shown anyway. A slot sheet (NWP-20261206-05) holds the caller's view between the text and the
 * buttons and is not scrolled. A box under a picker's cards saves through its callback and never closes the sheet
 * (NWP-20261206-04). A live sheet (confirmLive, NWP-20261208-28) is one Dialog whose content changes in place: a
 * progress state with a spinner and no buttons, which Back and a touch outside do not close, then a confirmation; an
 * action wrapped in inPlace runs without closing it, and a tap on a button a change replaced does nothing. A working
 * sheet (working, NWP-20261211-22) is a held spinner and one sentence that only its caller closes.
 */
final class SheetDialog {
    private SheetDialog() {}

    private static final int WRAP = LinearLayout.LayoutParams.WRAP_CONTENT;
    private static final int MATCH = LinearLayout.LayoutParams.MATCH_PARENT;

    /** A card per option. A tap on one closes the sheet and calls onPick with its index. Returns the dialog it shows,
     *  or null for a null model. */
    static Dialog picker(Context ctx, PopupSheet.Picker m, IntConsumer onPick) {
        warn(PopupSheet.violations(m));
        if (m == null) return null;
        GatePalette p = GatePalette.active();
        Dialog dlg = new Dialog(ctx);
        LinearLayout panel = panel(ctx, p);
        panel.addView(title(ctx, p, m.title), new LinearLayout.LayoutParams(MATCH, WRAP));
        for (int i = 0; i < m.options.size(); i++) {
            if (m.options.get(i) == null) continue;
            final int index = i;
            panel.addView(card(ctx, p, m.options.get(i), () -> {
                if (!dlg.isShowing()) return;
                dlg.dismiss();
                onPick.accept(index);
            }), topMargin(ctx, 10));
        }
        show(dlg, panel, false);
        return dlg;
    }

    /** A box's toggle: index is the box, on its new state. The callee calls settle.accept(state) once the save is done
     *  or undone; that sets the box to state and enables it again, and does not call toggled. */
    interface BoxToggle {
        void toggled(int index, boolean on, Consumer<Boolean> settle);
    }

    /** picker's title and cards, then the heading and one box per label of b. A card tap closes the sheet and calls
     *  onPick with its index. A box tap disables the box and calls onToggle; the sheet stays open. */
    static Dialog pickerWithBoxes(Context ctx, PopupSheet.Picker m, PopupSheet.Boxes b, IntConsumer onPick,
            BoxToggle onToggle) {
        warn(PopupSheet.violations(m));
        warn(PopupSheet.violations(b));
        if (m == null) return null;
        GatePalette p = GatePalette.active();
        Dialog dlg = new Dialog(ctx);
        LinearLayout panel = panel(ctx, p);
        panel.addView(title(ctx, p, m.title), new LinearLayout.LayoutParams(MATCH, WRAP));
        for (int i = 0; i < m.options.size(); i++) {
            if (m.options.get(i) == null) continue;
            final int index = i;
            panel.addView(card(ctx, p, m.options.get(i), () -> {
                if (!dlg.isShowing()) return;
                dlg.dismiss();
                onPick.accept(index);
            }), topMargin(ctx, 10));
        }
        if (b != null) {
            panel.addView(text(ctx, b.heading, 13, p.muted), topMargin(ctx, 16));
            for (int i = 0; i < b.labels.size(); i++) {
                final int index = i;
                final CheckBox box = new CheckBox(ctx);
                box.setText(b.labels.get(i));
                box.setTextColor(p.ink);
                box.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
                box.setChecked(i < b.checked.size() && Boolean.TRUE.equals(b.checked.get(i)));
                final Consumer<Boolean> settle = state -> {
                    box.setChecked(state);
                    box.setEnabled(true);
                };
                // A click has already flipped the box; a setChecked from settle fires no click, so it never re-saves.
                box.setOnClickListener(v -> {
                    box.setEnabled(false);
                    onToggle.toggled(index, box.isChecked(), settle);
                });
                panel.addView(box, topMargin(ctx, 4));
            }
        }
        show(dlg, panel, false);
        return dlg;
    }

    /** The tone icon, title, context and lines, then the buttons in model order. actions[i] runs after button i closes
     *  the sheet; a null action only closes it. A line with a linkKey closes the sheet and calls onLink with the key.
     *  Returns the shown sheet, or null for a null model. */
    static Dialog confirm(Context ctx, PopupSheet.Confirm m, Runnable[] actions, Consumer<String> onLink) {
        return confirmSheet(ctx, m, actions, onLink, false);
    }

    /** The same sheet, which Back and a touch outside do not close: only a button closes it (NWP-20261206-17, a notice
     *  that must not be cleared unseen). Returns the shown sheet, or null for a null model. */
    static Dialog confirmHeld(Context ctx, PopupSheet.Confirm m, Runnable[] actions) {
        return confirmSheet(ctx, m, actions, null, true);
    }

    /** NWP-20261208-28: the confirm sheet as a Live sheet, whose content progress() and confirm() change in place.
     *  actions as confirm's; an action wrapped in inPlace runs and leaves the sheet open. Returns the shown sheet, or
     *  null for a null model. */
    static Live confirmLive(Context ctx, PopupSheet.Confirm m, Runnable[] actions) {
        if (m == null) {
            warn(PopupSheet.violations(m));
            return null;
        }
        Live live = new Live(ctx);
        live.confirm(m, actions);
        window(live.dialog, live.scroll);
        return live;
    }

    /** NWP-20261208-28: a button action that runs without closing the sheet (for a Live sheet that changes in place). */
    static Runnable inPlace(Runnable r) {
        return new InPlace(r);
    }

    private static final class InPlace implements Runnable {
        private final Runnable r;

        InPlace(Runnable r) {
            this.r = r;
        }

        @Override public void run() {
            if (r != null) r.run();
        }
    }

    /** confirmHeld with link lines: a line with a linkKey closes the sheet and calls onLink with the key
     *  (NWP-20261208-22). Returns the shown sheet, or null for a null model. */
    static Dialog confirmHeld(Context ctx, PopupSheet.Confirm m, Runnable[] actions, Consumer<String> onLink) {
        return confirmSheet(ctx, m, actions, onLink, true);
    }

    private static Dialog confirmSheet(Context ctx, PopupSheet.Confirm m, Runnable[] actions, Consumer<String> onLink,
            boolean held) {
        warn(PopupSheet.violations(m));
        if (m == null) return null;
        GatePalette p = GatePalette.active();
        Dialog dlg = new Dialog(ctx);
        LinearLayout panel = panel(ctx, p);
        panel.addView(toneIcon(ctx, p, m));
        panel.addView(title(ctx, p, m.title), topMargin(ctx, 12));
        TextView context = text(ctx, m.context, 14, p.muted);
        panel.addView(context, topMargin(ctx, 4));
        for (PopupSheet.Line l : m.lines) if (l != null) panel.addView(line(ctx, p, l, dlg, onLink), topMargin(ctx, 4));
        panel.addView(buttons(ctx, p, m, dlg, actions), topMargin(ctx, 16));
        show(dlg, panel, held);
        return dlg;
    }

    /** NWP-20261206-05: the title, the context and the lines, then the caller's view, then the buttons in model order;
     *  actions as confirm's. No tone icon: it is a picker. Not in a ScrollView, which takes the vertical drag from a
     *  TimePicker's dial. Returns the shown Dialog; null for a null model. */
    static Dialog slot(Context ctx, PopupSheet.Confirm m, View slot, Runnable[] actions) {
        warn(PopupSheet.violations(m));
        if (m == null) return null;
        GatePalette p = GatePalette.active();
        Dialog dlg = new Dialog(ctx);
        dlg.setCanceledOnTouchOutside(true); // closed by a touch outside; window() no longer sets it (NWP-20261206-17)
        LinearLayout panel = panel(ctx, p);
        panel.addView(title(ctx, p, m.title), new LinearLayout.LayoutParams(MATCH, WRAP));
        if (m.context != null && !m.context.isEmpty()) panel.addView(text(ctx, m.context, 14, p.muted), topMargin(ctx, 4));
        for (PopupSheet.Line l : m.lines) if (l != null) panel.addView(line(ctx, p, l, dlg, null), topMargin(ctx, 4));
        if (slot.getParent() instanceof ViewGroup) ((ViewGroup) slot.getParent()).removeView(slot);
        LinearLayout.LayoutParams slp = topMargin(ctx, 12);
        slp.gravity = Gravity.CENTER_HORIZONTAL;
        panel.addView(slot, slp);
        panel.addView(buttons(ctx, p, m, dlg, actions), topMargin(ctx, 16));
        window(dlg, panel);
        return dlg;
    }

    // DRAFT (NWP-20261211-22): mockup for Chester
    /** NWP-20261211-22: a working sheet, the spinner beside the one sentence of m, with no title and no buttons. Held:
     *  Back and a touch outside do not close it, only the caller's dismiss() when its work ends. Returns the shown
     *  sheet, or null for a null model. */
    static Dialog working(Context ctx, PopupSheet.Working m) {
        warn(PopupSheet.violations(m));
        if (m == null) return null;
        GatePalette p = GatePalette.active();
        Dialog dlg = new Dialog(ctx);
        LinearLayout panel = panel(ctx, p);
        panel.setOrientation(LinearLayout.HORIZONTAL);
        panel.setBaselineAligned(false);
        panel.setGravity(Gravity.CENTER_VERTICAL);
        panel.addView(new SpinnerIcon(ctx, p), new LinearLayout.LayoutParams(dp(ctx, 44), dp(ctx, 44)));
        LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(0, WRAP, 1f);
        tlp.leftMargin = dp(ctx, 16);
        panel.addView(text(ctx, m.text, 16, p.ink), tlp);
        show(dlg, panel, true);
        return dlg;
    }

    private static void warn(List<String> breaches) {
        if (!breaches.isEmpty()) Log.w("NowhereChooser", "popup rules: " + breaches.size() + " breach(es)");
    }

    /** held: Back and a touch outside do not close the sheet. Not held: either closes it. setCanceledOnTouchOutside(true)
     *  also makes the dialog cancelable, so the held branch must never reach it.
     *  Set here, before window() shows the sheet; window() sets neither. */
    private static void show(Dialog dlg, LinearLayout panel, boolean held) {
        ScrollView scroll = new ScrollView(dlg.getContext());
        scroll.addView(panel, new ViewGroup.LayoutParams(MATCH, WRAP));
        if (held) {
            dlg.setCancelable(false);
            dlg.setCanceledOnTouchOutside(false);
        } else {
            dlg.setCanceledOnTouchOutside(true);
        }
        window(dlg, scroll);
    }

    /** The sheet's window: no title, a transparent background, at the bottom, full width. Whether Back or a touch
     *  outside closes it is set by the caller (show, slot) before this shows it. */
    private static void window(Dialog dlg, View content) {
        dlg.requestWindowFeature(Window.FEATURE_NO_TITLE);
        dlg.setContentView(content);
        Window w = dlg.getWindow();
        w.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
        w.setGravity(Gravity.BOTTOM);
        w.setLayout(MATCH, WRAP);
        dlg.show();
    }

    /** NWP-20261208-28: one Dialog and one panel; progress() and confirm() replace the panel's children, so the window
     *  is set up once. Each change bumps generation, and a button of an earlier content checks it and does nothing. */
    static final class Live {
        private final Context ctx;
        private final Dialog dialog;
        private final LinearLayout panel;
        private final ScrollView scroll;
        private int generation;

        private Live(Context ctx) {
            this.ctx = ctx;
            dialog = new Dialog(ctx);
            panel = panel(ctx, GatePalette.active());
            scroll = new ScrollView(ctx);
            scroll.addView(panel, new ViewGroup.LayoutParams(MATCH, WRAP));
        }

        /** A spinner, the title, the context and the line, and no buttons. Back and a touch outside do not close it. */
        void progress(PopupSheet.Progress m) {
            warn(PopupSheet.violations(m));
            if (m == null) return;
            generation++;
            dialog.setCancelable(false);
            dialog.setCanceledOnTouchOutside(false);
            GatePalette p = GatePalette.active();
            panel.removeAllViews();
            panel.addView(new SpinnerIcon(ctx, p), new LinearLayout.LayoutParams(dp(ctx, 44), dp(ctx, 44)));
            panel.addView(title(ctx, p, m.title), topMargin(ctx, 12));
            panel.addView(text(ctx, m.context, 14, p.muted), topMargin(ctx, 4));
            panel.addView(line(ctx, p, new PopupSheet.Line(m.line, null), dialog, null), topMargin(ctx, 4));
        }

        /** The confirm sheet of m with actions as confirm's; Back and a touch outside close it again. */
        void confirm(PopupSheet.Confirm m, Runnable[] actions) {
            warn(PopupSheet.violations(m));
            if (m == null) return;
            final int gen = ++generation;
            dialog.setCancelable(true);
            dialog.setCanceledOnTouchOutside(true);
            GatePalette p = GatePalette.active();
            panel.removeAllViews();
            panel.addView(toneIcon(ctx, p, m));
            panel.addView(title(ctx, p, m.title), topMargin(ctx, 12));
            panel.addView(text(ctx, m.context, 14, p.muted), topMargin(ctx, 4));
            for (PopupSheet.Line l : m.lines) if (l != null) panel.addView(line(ctx, p, l, dialog, null), topMargin(ctx, 4));
            panel.addView(buttons(ctx, p, m, dialog, actions, () -> gen == generation), topMargin(ctx, 16));
        }

        boolean showing() {
            return dialog.isShowing();
        }

        void close() {
            if (dialog.isShowing()) dialog.dismiss();
        }
    }

    private static LinearLayout panel(Context ctx, GatePalette p) {
        LinearLayout panel = new LinearLayout(ctx);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setPadding(dp(ctx, 20), dp(ctx, 20), dp(ctx, 20), dp(ctx, 20));
        float r = dp(ctx, 20);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(p.panel);
        bg.setCornerRadii(new float[] { r, r, r, r, 0, 0, 0, 0 });
        panel.setBackground(bg);
        return panel;
    }

    private static View card(Context ctx, GatePalette p, PopupSheet.Option o, Runnable tap) {
        LinearLayout card = new LinearLayout(ctx);
        card.setOrientation(LinearLayout.HORIZONTAL);
        card.setBaselineAligned(false);
        card.setGravity(Gravity.CENTER_VERTICAL);
        card.setPadding(dp(ctx, 14), dp(ctx, 12), dp(ctx, 14), dp(ctx, 12));
        card.setMinimumHeight(dp(ctx, 48));
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(p.fieldBg);
        bg.setCornerRadius(dp(ctx, 14));
        bg.setStroke(dp(ctx, 2), o.current ? p.accent : p.fieldLn);
        card.setBackground(bg);
        card.setContentDescription(o.current ? o.name + ", current" : o.name);
        card.setSoundEffectsEnabled(false);
        card.setOnClickListener(v -> tap.run());

        card.addView(new StepIcon(ctx, p, PresetPicker.scalePos(o.name)),
                new LinearLayout.LayoutParams(dp(ctx, 40), dp(ctx, 40)));

        LinearLayout body = new LinearLayout(ctx);
        body.setOrientation(LinearLayout.VERTICAL);
        TextView name = text(ctx, o.current ? o.name + " " + PopupSheet.CURRENT_SUFFIX : o.name, 16, p.ink);
        body.addView(name, new LinearLayout.LayoutParams(MATCH, WRAP));
        if (!o.chips.isEmpty()) {
            LinearLayout chips = new LinearLayout(ctx);
            chips.setOrientation(LinearLayout.HORIZONTAL);
            chips.setBaselineAligned(false);
            for (int i = 0; i < o.chips.size(); i++) {
                LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(WRAP, WRAP);
                if (i > 0) lp.leftMargin = dp(ctx, 6);
                chips.addView(chip(ctx, p, o.chips.get(i)), lp);
            }
            body.addView(chips, topMargin(ctx, 6));
        }
        if (o.description != null && !o.description.isEmpty()) {
            body.addView(text(ctx, o.description, 13, p.muted), topMargin(ctx, 6));
        }
        LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(0, WRAP, 1f);
        blp.leftMargin = dp(ctx, 12);
        card.addView(body, blp);

        if (o.current) {
            TextView check = text(ctx, "✓", 18, p.accent);
            LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(WRAP, WRAP);
            clp.leftMargin = dp(ctx, 8);
            card.addView(check, clp);
        }
        return card;
    }

    private static TextView chip(Context ctx, GatePalette p, String words) {
        TextView t = text(ctx, words, 12, p.ink);
        t.setPadding(dp(ctx, 8), dp(ctx, 3), dp(ctx, 8), dp(ctx, 3));
        GradientDrawable bg = new GradientDrawable();
        bg.setCornerRadius(dp(ctx, 10));
        bg.setStroke(dp(ctx, 1), p.outline);
        t.setBackground(bg);
        return t;
    }

    private static TextView title(Context ctx, GatePalette p, String words) {
        TextView t = text(ctx, words, 18, p.ink);
        t.setTypeface(Typeface.DEFAULT_BOLD);
        return t;
    }

    /** The round tone icon. A routine notice (PopupSheet.Confirm.notice) draws the warning's "!" on p.warn: its
     *  message says something did not go through, so a check would read as success (NWP-20270101-20). */
    private static View toneIcon(Context ctx, GatePalette p, PopupSheet.Confirm m) {
        PopupSheet.Tone tone = m.tone == PopupSheet.Tone.ROUTINE && m.notice ? PopupSheet.Tone.WARNING : m.tone;
        int colour = tone == PopupSheet.Tone.WARNING ? p.warn
                : tone == PopupSheet.Tone.DESTRUCTIVE ? p.danger : p.accent;
        String glyph = tone == PopupSheet.Tone.WARNING ? "!" : tone == PopupSheet.Tone.DESTRUCTIVE ? "×" : "✓";
        TextView t = text(ctx, glyph, 22, p.onAccent);
        t.setGravity(Gravity.CENTER);
        GradientDrawable bg = new GradientDrawable();
        bg.setShape(GradientDrawable.OVAL);
        bg.setColor(colour);
        t.setBackground(bg);
        t.setLayoutParams(new LinearLayout.LayoutParams(dp(ctx, 44), dp(ctx, 44)));
        t.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        return t;
    }

    private static View line(Context ctx, GatePalette p, PopupSheet.Line l, Dialog dlg, Consumer<String> onLink) {
        boolean link = l.linkKey != null;
        LinearLayout row = new LinearLayout(ctx);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setBaselineAligned(false);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(0, dp(ctx, 4), 0, dp(ctx, 4));
        TextView icon = text(ctx, link ? "›" : "•", 14, link ? p.accent : p.muted);
        icon.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        row.addView(icon, new LinearLayout.LayoutParams(dp(ctx, 16), WRAP));
        TextView t = text(ctx, l.text, 14, link ? p.accent : p.muted);
        row.addView(t, new LinearLayout.LayoutParams(0, WRAP, 1f));
        if (link) {
            t.setPaintFlags(t.getPaintFlags() | Paint.UNDERLINE_TEXT_FLAG);
            row.setMinimumHeight(dp(ctx, 48));
            row.setSoundEffectsEnabled(false);
            row.setOnClickListener(v -> {
                if (!dlg.isShowing()) return;
                dlg.dismiss();
                if (onLink != null) onLink.accept(l.linkKey);
            });
        }
        return row;
    }

    /** A routine sheet's buttons sit side by side; a warning's and a destructive sheet's are stacked. */
    private static View buttons(Context ctx, GatePalette p, PopupSheet.Confirm m, Dialog dlg, Runnable[] actions) {
        return buttons(ctx, p, m, dlg, actions, null);
    }

    /** fresh: null, or false once the sheet's content was replaced, so a stale tap does nothing. An inPlace action runs
     *  without closing the sheet; any other closes it first. */
    private static View buttons(Context ctx, GatePalette p, PopupSheet.Confirm m, Dialog dlg, Runnable[] actions,
            BooleanSupplier fresh) {
        boolean beside = m.tone == PopupSheet.Tone.ROUTINE;
        LinearLayout row = new LinearLayout(ctx);
        row.setOrientation(beside ? LinearLayout.HORIZONTAL : LinearLayout.VERTICAL);
        row.setBaselineAligned(false);
        for (int i = 0; i < m.buttons.size(); i++) {
            if (m.buttons.get(i) == null) continue;
            final Runnable action = actions != null && i < actions.length ? actions[i] : null;
            Button b = button(ctx, p, m.buttons.get(i));
            b.setOnClickListener(v -> {
                if (!dlg.isShowing() || (fresh != null && !fresh.getAsBoolean())) return;
                if (!(action instanceof InPlace)) dlg.dismiss();
                if (action != null) action.run();
            });
            LinearLayout.LayoutParams lp = beside ? new LinearLayout.LayoutParams(0, WRAP, 1f)
                    : new LinearLayout.LayoutParams(MATCH, WRAP);
            if (i > 0) {
                if (beside) lp.leftMargin = dp(ctx, 8);
                else lp.topMargin = dp(ctx, 8);
            }
            row.addView(b, lp);
        }
        return row;
    }

    private static Button button(Context ctx, GatePalette p, PopupSheet.Button m) {
        Button b = new Button(ctx);
        b.setText(m.label);
        b.setAllCaps(false);
        b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        GradientDrawable bg = new GradientDrawable();
        bg.setCornerRadius(dp(ctx, 13));
        if (m.style == PopupSheet.Style.GREEN_FILLED) {
            bg.setColor(p.accent);
            b.setTextColor(p.onAccent);
        } else if (m.style == PopupSheet.Style.RED_FILLED) {
            bg.setColor(p.danger);
            b.setTextColor(p.onAccent);
        } else if (m.style == PopupSheet.Style.RED_OUTLINED) {
            bg.setStroke(dp(ctx, 1), p.danger);
            b.setTextColor(p.danger);
        } else {
            bg.setStroke(dp(ctx, 1), p.muted);
            b.setTextColor(p.ink);
        }
        b.setBackground(bg);
        b.setStateListAnimator(null);
        b.setSoundEffectsEnabled(false);
        b.setMinHeight(dp(ctx, 48));
        b.setMinimumHeight(dp(ctx, 48));
        return b;
    }

    private static TextView text(Context ctx, String words, int sp, int colour) {
        TextView t = new TextView(ctx);
        t.setText(words);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
        t.setTextColor(colour);
        return t;
    }

    private static LinearLayout.LayoutParams topMargin(Context ctx, int top) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(MATCH, WRAP);
        lp.topMargin = dp(ctx, top);
        return lp;
    }

    private static int dp(Context ctx, int v) {
        return Math.round(v * ctx.getResources().getDisplayMetrics().density);
    }

    /** NWP-20261208-28: a progress sheet's tone icon, a 270° arc in the accent colour that turns once every 900 ms
     *  while it is attached (StatusLine.Spinner's arc). A change of the sheet removes it, which stops it. */
    private static final class SpinnerIcon extends View {
        private static final long TURN_MS = 900;
        private final Paint arc = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF box = new RectF();

        SpinnerIcon(Context ctx, GatePalette p) {
            super(ctx);
            arc.setStyle(Paint.Style.STROKE);
            arc.setStrokeCap(Paint.Cap.ROUND);
            arc.setColor(p.accent);
            setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        }

        @Override protected void onDraw(Canvas c) {
            float size = Math.min(getWidth(), getHeight());
            float stroke = size * 0.12f;
            arc.setStrokeWidth(stroke);
            float left = (getWidth() - size) / 2f + stroke;
            float top = (getHeight() - size) / 2f + stroke;
            box.set(left, top, left + size - 2 * stroke, top + size - 2 * stroke);
            float angle = (SystemClock.uptimeMillis() % TURN_MS) * 360f / TURN_MS;
            c.drawArc(box, angle, 270f, false, arc);
            if (isAttachedToWindow()) postInvalidateOnAnimation();
        }
    }

    /** A round icon: a mini five-step scale with one step filled, or a ring when step is off the scale. */
    private static final class StepIcon extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final GatePalette p;
        private final int step;

        StepIcon(Context ctx, GatePalette p, int step) {
            super(ctx);
            this.p = p;
            this.step = step;
        }

        @Override protected void onDraw(Canvas c) {
            float w = getWidth();
            float h = getHeight();
            float r = Math.min(w, h) / 2f;
            paint.setStyle(Paint.Style.FILL);
            paint.setColor(p.panel);
            c.drawCircle(w / 2f, h / 2f, r, paint);
            if (step < 0) {
                paint.setStyle(Paint.Style.STROKE);
                paint.setStrokeWidth(r * 0.18f);
                paint.setColor(p.accent);
                c.drawCircle(w / 2f, h / 2f, r * 0.55f, paint);
                return;
            }
            int steps = PresetPicker.SCALE.size();
            float slot = r * 1.2f / steps;
            float left = w / 2f - r * 0.6f;
            float bottom = h / 2f + r * 0.45f;
            for (int i = 0; i < steps; i++) {
                paint.setColor(i == step ? p.accent : p.fieldLn);
                float top = bottom - r * 0.9f * (i + 1) / steps;
                c.drawRect(left + i * slot, top, left + (i + 1) * slot - r * 0.06f, bottom, paint);
            }
        }
    }
}
