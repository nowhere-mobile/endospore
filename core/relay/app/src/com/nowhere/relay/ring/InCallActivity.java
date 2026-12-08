package com.nowhere.relay.ring;

import android.app.Activity;
import android.content.Intent;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

/**
 * Phone B's in-call screen (docs/call-relay.md 5.4, 6.5; R5a, NWP-20261221-03), styled on the gate's
 * IncomingCallActivity in its ACTIVE state, with {@link RingActivity}'s colours: the number, the SIM's label, "via your
 * other phone", the timer, then Mute, Keypad and Hang up. Not exported; opened only by {@link RingActivity} once
 * phone A confirms this phone won. It shows over a warm-locked keyguard, as the ring screen does.
 *
 * It only forwards taps to the connection it was opened for, through {@link RelayConnectionService}'s in-call entry
 * points. Mute and Keypad act only when the call has its media (R5b's PhoneBCall); Hang up always acts. When that
 * connection is no longer the current one, or no longer active, the screen closes. No entered digit is kept or shown.
 * There are no ended-call words here (R6 owns them).
 */
public final class InCallActivity extends Activity {

    // The gate's DARK call colours (core/chooser GatePalette), copied: the relay app does not link the chooser.
    private static final int BG = 0xFF101418, LABEL = 0xFF9AA3AD, INK = 0xFFFFFFFF, TIMER = 0xFF6FCF97;
    private static final int HANG_UP = 0xFFE0503A, NEUTRAL = 0xFF3A4048, ON_BTN = 0xFFFFFFFF;

    private final Handler h = new Handler(Looper.getMainLooper());
    private RelayConnection conn;
    private TextView timerView;
    private Button muteBtn, keypadBtn;
    private LinearLayout pad;
    private boolean padShown, timing;
    private final Runnable repaint = this::repaint;

    private final Runnable tick = new Runnable() {
        @Override public void run() {
            if (!stillMine()) { finish(); return; }
            long since = RelayConnectionService.inCallSince();
            timerView.setText(InCallText.timer((SystemClock.elapsedRealtime() - since) / 1000));
            h.postDelayed(this, 1000);
        }
    };

    @Override protected void onCreate(Bundle b) {
        super.onCreate(null);
        setShowWhenLocked(true);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        conn = RelayConnectionService.current();
        if (!stillMine()) { finish(); return; }
        setContentView(buildUi(conn));
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        RelayConnection c = RelayConnectionService.current();
        if (c != conn) {
            conn = c;
            padShown = false;
            if (!stillMine()) { finish(); return; }
            setContentView(buildUi(c));
        }
        repaint();
    }

    @Override protected void onResume() {
        super.onResume();
        RelayConnectionService.setScreenListener(repaint);
        repaint();
        startTimer();
    }

    @Override protected void onPause() {
        stopTimer();
        RelayConnectionService.clearScreenListener(repaint);
        super.onPause();
    }

    /** Back never strands an active call behind a dismissed screen. */
    @Override public void onBackPressed() { /* no-op */ }

    private boolean stillMine() {
        RelayConnection c = conn;
        if (c == null || c != RelayConnectionService.current()) return false;
        return RelayConnectionService.RACE.stateOf(c.callId) == RingRace.State.ACTIVE;
    }

    private void repaint() {
        if (!stillMine()) { finish(); return; }
        if (muteBtn == null) return;
        boolean live = InCallText.controlsLive(RelayConnectionService.inCallHasCall());
        if (!live) padShown = false;
        muteBtn.setEnabled(live);
        muteBtn.setText(InCallText.muteLabel(RelayConnectionService.inCallMuted()));
        keypadBtn.setEnabled(live);
        keypadBtn.setText(InCallText.keypadLabel(padShown));
        pad.setVisibility(padShown ? View.VISIBLE : View.GONE);
    }

    private void startTimer() {
        if (timing || timerView == null) return;
        timing = true;
        h.post(tick);
    }

    private void stopTimer() {
        timing = false;
        h.removeCallbacks(tick);
    }

    private void onMuteTap() {
        if (!stillMine()) { finish(); return; }
        RelayConnectionService.inCallMute(!RelayConnectionService.inCallMuted());
        repaint();
    }

    private void onKeypadTap() {
        if (!stillMine()) { finish(); return; }
        padShown = !padShown;
        repaint();
    }

    private void onKeyTap(char key) {
        if (!stillMine()) { finish(); return; }
        RelayConnectionService.inCallKey(key);
    }

    private void onHangUpTap() {
        if (!stillMine()) { finish(); return; }
        RelayConnectionService.inCallHangUp();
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
        root.addView(text(lines[1], INK, 30), wrapRow(0));
        if (!lines[2].isEmpty()) root.addView(text(lines[2], LABEL, 18), wrapRow(dp(8)));
        root.addView(text(lines[3], LABEL, 16), wrapRow(dp(8)));
        timerView = text(InCallText.timer(0), TIMER, 20);
        root.addView(timerView, wrapRow(dp(8)));

        View spacer = new View(this);
        root.addView(spacer, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f));

        pad = new LinearLayout(this);
        pad.setOrientation(LinearLayout.VERTICAL);
        for (int r = 0; r < 4; r++) {
            Button[] keys = new Button[3];
            for (int k = 0; k < 3; k++) {
                final char key = InCallText.KEYS.charAt(r * 3 + k);
                keys[k] = bigBtn(String.valueOf(key), NEUTRAL, v -> onKeyTap(key));
            }
            pad.addView(row(keys), wrapRow(0));
        }
        pad.setVisibility(View.GONE);
        root.addView(pad, wrapRow(dp(12)));

        muteBtn = bigBtn(InCallText.MUTE, NEUTRAL, v -> onMuteTap());
        keypadBtn = bigBtn(InCallText.KEYPAD, NEUTRAL, v -> onKeypadTap());
        root.addView(row(muteBtn, keypadBtn, bigBtn(InCallText.HANG_UP, HANG_UP, v -> onHangUpTap())), wrapRow(dp(12)));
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
