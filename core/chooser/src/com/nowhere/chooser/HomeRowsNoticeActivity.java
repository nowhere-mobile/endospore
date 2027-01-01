package com.nowhere.chooser;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.view.Gravity;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;
import java.io.File;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * NWP-20270107-03 (docs/product-decisions.md 2026-10-26; backlog "A pinned home-screen shortcut (Chrome or Vanadium
 * "Add shortcut") is lost at every sign-out: the icon is gone after a roam"): the short card that says a dropped
 * home-screen shortcut was put back, or has to be added again. Counts only: no app and no shortcut name.
 *
 * The phone's save leaves the numbers in {@link #FILE}, in the session chooser's files folder ({@link HomeRowsCopy} has
 * the form). {@link #check} takes them and deletes the file. It runs on its own daemon thread from two places:
 * {@link UnarchiveService}'s switch-landing start, and {@link CredentialService}'s "claims" start after a landed save.
 * With no file there is no card.
 *
 * Bounds:
 * - Each event is shown once.
 * - A process that dies between the delete and the card loses the event.
 * - After the delete check() waits only while a landing card is in front, and at most {@link LandingQueue#SHOW_MS}. A
 *   sign-out that begins in that time loses the event. Every longer wait comes before the read, with the file in place.
 * - Numbers that a save adds between the read and the delete are lost.
 * - A phone that dies before its next save can show the event once more, because the last save carried the file.
 * - Nothing shows at the gate: user 0 is refused.
 *
 * While the Auto sweep's card is up, the words go into that card, as the last-save line does ({@link LandingQueue}).
 * That is decided as the words are added, after the delete, and only for a landing card that is in front. A landing card
 * behind the home screen or another app gets no words, because the person may never go back to it: this card shows them
 * at once. A landing card that leaves the front before it drew the words gives them back, and this card shows them.
 * Once the landing card that drew them closes, a card reopened from the progress notification does not show them again.
 * Otherwise this card starts in a task of its own, at the top of the screen. A start into the chooser's existing task
 * would bring Profile to the front, and a start over an open card would keep that card's old numbers. Dismissible, not
 * pinned: Got it, Back, or a tap outside. Log lines are fixed words, with no numbers.
 */
public class HomeRowsNoticeActivity extends Activity {
    private static final String FILE = "nowhere-homerows";
    private static final String EXTRA_PUTBACK = "putback";
    private static final String EXTRA_NOTPUT = "notput";
    private static final int READ_MAX = 4096;

    private static final AtomicBoolean BUSY = new AtomicBoolean(false);

    /**
     * Take the numbers and show them once. Never on the main thread: {@link LandingQueue#place} waits up to
     * {@code waitMs} for the sweep's card decision, and without a bound while a landing card stays open. One at a time:
     * a second caller returns, and the file is there for the caller that is waiting.
     */
    static void check(Context app, long waitMs) {
        if (!BUSY.compareAndSet(false, true)) return;
        try {
            File f = new File(app.getFilesDir(), FILE);
            if (!f.exists()) return;
            if (!mayShow(app)) {
                android.util.Log.i("NowhereChooser", "home rows notice: not now");
                return;
            }
            LandingQueue.place(waitMs, id -> !LandingLine.Sweep.done(id));
            LandingQueue.awaitFront(LandingQueue.SHOW_MS); // a landing card that is still coming up
            if (!mayShow(app)) {
                android.util.Log.i("NowhereChooser", "home rows notice: not now");
                return;
            }
            String text = read(f);
            if (!f.delete()) {
                android.util.Log.w("NowhereChooser", "home rows notice: file not deleted");
                return;
            }
            int[] n = HomeRowsCopy.parse(text);
            if (n == null) {
                android.util.Log.w("NowhereChooser", "home rows notice: file not understood");
                return;
            }
            // The landing card can have closed or left the front since then, so the queue is asked again as the line is added.
            int line = LandingQueue.fold(HomeRowsCopy.words(n[0], n[1]), id -> !LandingLine.Sweep.done(id));
            if (line >= 0) {
                try {
                    app.sendBroadcast(new Intent(LandingNoticeActivity.ACTION_NOTICE).setPackage(app.getPackageName()));
                } catch (Throwable t) {
                    android.util.Log.w("NowhereChooser", "home rows notice: card not told");
                }
                if (LandingQueue.awaitDrawn(line, LandingQueue.SHOW_MS)) {
                    android.util.Log.i("NowhereChooser", "home rows notice: folded");
                    return;
                }
            } else {
                LandingQueue.awaitBack(LandingQueue.SHOW_MS); // a card in front whose sweep just ended closes by itself
            }
            // A lock that came meanwhile does not stop the card: it waits under the lock.
            if (SignOutGate.begun()) {
                android.util.Log.i("NowhereChooser", "home rows notice: signing out");
                return;
            }
            app.startActivity(new Intent(app, HomeRowsNoticeActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
                    .putExtra(EXTRA_PUTBACK, n[0])
                    .putExtra(EXTRA_NOTPUT, n[1]));
            android.util.Log.i("NowhereChooser", "home rows notice: showing");
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "home rows notice: failed");
        } finally {
            BUSY.set(false);
        }
    }

    /** {@link HomeRowsCopy#mayShow} on the live state. A missing KeyguardManager reads as locked. */
    private static boolean mayShow(Context app) {
        android.app.KeyguardManager km = app.getSystemService(android.app.KeyguardManager.class);
        return HomeRowsCopy.mayShow(android.os.UserHandle.myUserId(), android.app.ActivityManager.getCurrentUser(),
                km == null || km.isKeyguardLocked(), SignOutGate.begun());
    }

    /** The first {@link #READ_MAX} bytes of {@code f}. A failed read throws, and check() then leaves the file. */
    private static String read(File f) throws java.io.IOException {
        byte[] buf = new byte[READ_MAX];
        int n = 0;
        try (java.io.FileInputStream in = new java.io.FileInputStream(f)) {
            int r;
            while (n < buf.length && (r = in.read(buf, n, buf.length - n)) > 0) n += r;
        }
        return new String(buf, 0, n, java.nio.charset.StandardCharsets.UTF_8);
    }

    @Override protected void onCreate(Bundle b) {
        // The gate's one device-wide look, read as LastSaveNoticeActivity reads it. A failed read is dark.
        GatePalette look = GatePalette.DARK;
        try {
            look = GatePalette.forLook(android.provider.Settings.Global.getString(getContentResolver(), GatePalette.GLOBAL_KEY));
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "home rows notice: look not read, dark");
        }
        if (look == GatePalette.LIGHT) setTheme(android.R.style.Theme_Material_Light_Dialog_NoActionBar);
        super.onCreate(b);

        int putback = getIntent().getIntExtra(EXTRA_PUTBACK, 0);
        int notput = getIntent().getIntExtra(EXTRA_NOTPUT, 0);
        if (putback <= 0 && notput <= 0) {
            finish();
            return;
        }

        // The window is transparent, so the card's rounded corners show.
        getWindow().setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
        int pad = dp(24);
        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(pad, pad, pad, pad);
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(look.bg);
        bg.setCornerRadius(dp(20));
        card.setBackground(bg);

        // No title: the card shows the words and Got it.
        TextView words = new TextView(this);
        words.setText(HomeRowsCopy.words(putback, notput));
        words.setTextSize(17);
        words.setTextColor(look.ink);
        card.addView(words);

        Button ok = new Button(this);
        ok.setText(LandingLine.GOT_IT);
        ok.setAllCaps(false);
        ok.setTextColor(look.onAccent);
        GradientDrawable fill = new GradientDrawable();
        fill.setColor(look.accent);
        fill.setCornerRadius(dp(12));
        ok.setBackground(fill);
        ok.setOnClickListener(v -> finish());
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = dp(20);
        card.addView(ok, lp);

        setContentView(card);
        getWindow().setLayout(LandingLine.widthPx(getResources().getDisplayMetrics().widthPixels),
                WindowManager.LayoutParams.WRAP_CONTENT);
        // At the top of the screen, a little down, as the last-save card.
        WindowManager.LayoutParams wl = getWindow().getAttributes();
        wl.gravity = Gravity.TOP | Gravity.CENTER_HORIZONTAL;
        wl.y = dp(24);
        getWindow().setAttributes(wl);
        setFinishOnTouchOutside(true);
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }
}
