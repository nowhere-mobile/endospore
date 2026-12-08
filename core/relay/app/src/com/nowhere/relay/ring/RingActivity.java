package com.nowhere.relay.ring;

import android.app.Activity;
import android.content.Intent;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

/**
 * Phone B's ring screen (docs/call-relay.md 6.5; NWP-20261217-13), styled on the gate's IncomingCallActivity: "Incoming
 * call", the number, the SIM's label, "via your other phone", then Decline and Answer. Not exported; opened only by
 * {@link RelayConnection}'s full-screen notification. It shows over a warm-locked keyguard and turns the screen on, and
 * can be answered without unlocking (8.1, 8.3: the later push owner rings only an unlocked or warm-locked session).
 *
 * It only forwards taps to the connection it was opened for. When that connection is no longer the current one, or no
 * longer rings, the screen closes; a stale screen never answers the next call. It keeps nothing across recreation.
 * When phone A confirms this phone won, the call is active: the screen opens {@link InCallActivity} and closes
 * (NWP-20261221-03).
 */
public final class RingActivity extends Activity {

    // The gate's DARK call colours (core/chooser GatePalette), copied: the relay app does not link the chooser.
    private static final int BG = 0xFF101418, LABEL = 0xFF9AA3AD, INK = 0xFFFFFFFF;
    private static final int DECLINE = 0xFFE0503A, ANSWER = 0xFF2FA84F, ON_BTN = 0xFFFFFFFF;

    private RelayConnection conn;
    private Button answerBtn;
    private final Runnable repaint = this::repaint;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(null);
        setShowWhenLocked(true);
        setTurnScreenOn(true);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        conn = RelayConnectionService.current();
        if (conn == null) { finish(); return; }
        setContentView(buildUi(conn));
    }

    @Override protected void onResume() {
        super.onResume();
        RelayConnectionService.setScreenListener(repaint);
        repaint();
    }

    @Override protected void onPause() {
        RelayConnectionService.clearScreenListener(repaint);
        super.onPause();
    }

    /** Back never strands a ringing call behind a dismissed screen. */
    @Override public void onBackPressed() { /* no-op */ }

    private boolean stillMine() {
        RelayConnection c = conn;
        if (c == null || c != RelayConnectionService.current()) return false;
        RingRace.State st = RelayConnectionService.RACE.stateOf(c.callId);
        return st == RingRace.State.RINGING || st == RingRace.State.ACCEPT_SENT;
    }

    /** True when this screen's connection is still the current one and phone A confirmed the win. */
    private boolean nowActive() {
        RelayConnection c = conn;
        return c != null && c == RelayConnectionService.current()
                && RelayConnectionService.RACE.stateOf(c.callId) == RingRace.State.ACTIVE;
    }

    private void repaint() {
        if (nowActive()) {
            startActivity(new Intent(this, InCallActivity.class));
            finish();
            return;
        }
        if (!stillMine()) { finish(); return; }
        boolean waiting = RelayConnectionService.RACE.stateOf(conn.callId) == RingRace.State.ACCEPT_SENT;
        if (answerBtn != null) answerBtn.setEnabled(!waiting);
    }

    private void onAnswerTap() {
        if (!stillMine()) { finish(); return; }
        RelayConnectionService.localAnswer(conn);
        repaint();
    }

    private void onDeclineTap() {
        if (!stillMine()) { finish(); return; }
        RelayConnectionService.localDecline(conn);
        repaint();
    }

    // ===== programmatic UI, the gate's proportions (IncomingCallActivity.buildUi) =====

    private View buildUi(RelayConnection c) {
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(BG);
        root.setGravity(Gravity.CENTER_HORIZONTAL);
        root.setPadding(dp(28), dp(96), dp(28), dp(56));

        String[] lines = RingText.lines(c.number, c.label);
        root.addView(text(lines[0], LABEL, 16), wrapRow(0));
        root.addView(text(lines[1], INK, 30), wrapRow(dp(12)));
        if (!lines[2].isEmpty()) root.addView(text(lines[2], LABEL, 18), wrapRow(dp(8)));
        root.addView(text(lines[3], LABEL, 16), wrapRow(dp(8)));

        View spacer = new View(this);
        root.addView(spacer, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

        answerBtn = bigBtn(RingText.ANSWER, ANSWER, v -> onAnswerTap());
        root.addView(row(bigBtn(RingText.DECLINE, DECLINE, v -> onDeclineTap()), answerBtn), wrapRow(dp(12)));
        return root;
    }

    private TextView text(String s, int color, int size) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextColor(color);
        t.setTextSize(size);
        t.setGravity(Gravity.CENTER);
        return t;
    }

    private LinearLayout row(View... kids) {
        LinearLayout r = new LinearLayout(this);
        r.setOrientation(LinearLayout.HORIZONTAL);
        r.setGravity(Gravity.CENTER);
        for (View k : kids) {
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, dp(58), 1f);
            int m = dp(8);
            lp.setMargins(m, m, m, m);
            r.addView(k, lp);
        }
        return r;
    }

    private Button bigBtn(String text, int color, View.OnClickListener cl) {
        Button b = new Button(this);
        b.setText(text);
        b.setAllCaps(false);
        b.setTextColor(ON_BTN);
        b.setTextSize(17);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(color);
        bg.setCornerRadius(dp(14));
        b.setBackground(bg);
        b.setOnClickListener(cl);
        return b;
    }

    private LinearLayout.LayoutParams wrapRow(int topMargin) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.topMargin = topMargin;
        return lp;
    }

    private int dp(int v) { return Math.round(getResources().getDisplayMetrics().density * v); }
}
