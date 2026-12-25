package com.nowhere.chooser;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * NWP-20261220-04 (slice 2's chooser half 1, docs/multi-device-convergence.md §9.5; 2026-11-17 answer 2): the card a
 * sign-in shows when an app's changes on one device were discarded because the app was also changed on another. The
 * words are {@link DiscardNoticeCopy}'s: a title, one short block per event (NWP-20270106-05, decision 2026-12-22), a
 * closing line and one OK button. A tap on a block's list line shows its whole list; a rotation keeps it open.
 *
 * {@link #check} runs on its own daemon thread from {@link UnarchiveService}'s switch-landing start (every sign-in and
 * cold-lock resume), beside SkipNoticeActivity.check. It asks GET-DISCARD-NOTICE and starts this card on entries. The
 * daemon answers NONE to a throwaway or offline session, to any caller outside the live session and with
 * NOWHERE_CONVERGE off, so the card adds no error path of its own (the blind rule). NONE is silent; ERR only logs.
 * This card is always its own activity: folding it into the landing card (LandingQueue) is the next slice.
 *
 * The card records the entries shown (DISCARD-NOTICE-SHOWN with the newest minute) at its FIRST onResume, when the
 * words are on screen, on a background thread. A saved-state flag keeps a rotation or a recreation from sending it
 * twice. A failed record only logs: the next sign-in shows the entries again, which is the safe direction. No log line
 * names an app, a package, a device or the profile.
 */
public class DiscardNoticeActivity extends Activity {
    /** String[]: the entries' units, won labels, lost labels; long[]: their minutes. Same length, in order. */
    static final String EXTRA_UNITS = "nowhere.discardnotice.units";
    static final String EXTRA_WON = "nowhere.discardnotice.won";
    static final String EXTRA_LOST = "nowhere.discardnotice.lost";
    static final String EXTRA_MINUTES = "nowhere.discardnotice.minutes";
    private static final String STATE_SHOWN_SENT = "nowhere.discardnotice.shownSent";
    /** boolean[]: which events' lists are expanded, in the card's order (the same intent gives the same order). */
    private static final String STATE_EXPANDED = "nowhere.discardnotice.expanded";
    static final int READ_CAP_MS = 70000;

    private GatePalette look = GatePalette.DARK;
    private long newest;
    private boolean shownSent;
    private boolean[] expanded = new boolean[0];

    /** Read the entries and, when there are any, start the card. Blocks up to 70 s: never on the main thread. */
    static void check(Context app) {
        List<String> r = DaemonSocket.roundTripLinesRaw("GET-DISCARD-NOTICE\n", READ_CAP_MS);
        List<DiscardNoticeCopy.Entry> es = DiscardNoticeCopy.parse(r);
        if (es.isEmpty()) {
            boolean none = r.size() == 1 && "NONE".equals(r.get(0));
            android.util.Log.i("NowhereChooser", none ? "discard notice: none" : "discard notice: not read");
            return;
        }
        int n = es.size();
        String[] units = new String[n], won = new String[n], lost = new String[n];
        long[] minutes = new long[n];
        for (int i = 0; i < n; i++) {
            DiscardNoticeCopy.Entry e = es.get(i);
            units[i] = e.unit; won[i] = e.won; lost[i] = e.lost; minutes[i] = e.minute;
        }
        try {
            app.startActivity(new Intent(app, DiscardNoticeActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(EXTRA_UNITS, units)
                    .putExtra(EXTRA_WON, won)
                    .putExtra(EXTRA_LOST, lost)
                    .putExtra(EXTRA_MINUTES, minutes));
            android.util.Log.i("NowhereChooser", "discard notice: showing n=" + n);
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "discard notice: card not started");
        }
    }

    /** The entries in the intent's extras; a missing or mismatched extra or a bad entry is dropped. */
    static List<DiscardNoticeCopy.Entry> entries(Intent in) {
        List<DiscardNoticeCopy.Entry> es = new ArrayList<>();
        if (in == null) return es;
        String[] u = in.getStringArrayExtra(EXTRA_UNITS), w = in.getStringArrayExtra(EXTRA_WON),
                l = in.getStringArrayExtra(EXTRA_LOST);
        long[] t = in.getLongArrayExtra(EXTRA_MINUTES);
        if (u == null || w == null || l == null || t == null) return es;
        if (u.length != w.length || u.length != l.length || u.length != t.length) return es;
        for (int i = 0; i < u.length; i++) {
            if (!DiscardNoticeCopy.unitOk(u[i]) || !DiscardNoticeCopy.labelOk(w[i]) || !DiscardNoticeCopy.labelOk(l[i])
                    || t[i] <= 0 || t[i] > DiscardNoticeCopy.MAX_MINUTE) continue;
            es.add(new DiscardNoticeCopy.Entry(u[i], w[i], l[i], t[i]));
        }
        return es;
    }

    @Override protected void onCreate(Bundle b) {
        // The gate's one device-wide look, read as SkipNoticeActivity reads it. A failed read is dark.
        try {
            look = GatePalette.forLook(android.provider.Settings.Global.getString(getContentResolver(), GatePalette.GLOBAL_KEY));
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "discard notice look not read, dark");
        }
        if (look == GatePalette.LIGHT) setTheme(android.R.style.Theme_Material_Light_Dialog_NoActionBar);
        super.onCreate(b);
        shownSent = b != null && b.getBoolean(STATE_SHOWN_SENT, false);
        List<DiscardNoticeCopy.Entry> es = entries(getIntent());
        newest = DiscardNoticeCopy.newest(es);
        if (es.isEmpty()) { finish(); return; } // check() never sends it; nothing to say and nothing to record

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

        // The app labels, once per package. A record unit (#contact:<n>, #event:<n>) or #sys has none.
        android.content.pm.PackageManager pm = getPackageManager();
        Map<String, String> labels = new HashMap<>();
        for (String u : DiscardNoticeCopy.units(es)) {
            if (DiscardNoticeCopy.packageUnit(u)) labels.put(u, appLabel(pm, u));
        }
        List<DiscardNoticeCopy.Event> events = DiscardNoticeCopy.events(es);
        boolean[] was = b == null ? null : b.getBooleanArray(STATE_EXPANDED);
        expanded = was != null && was.length == events.size() ? was.clone() : new boolean[events.size()];

        card.addView(words(DiscardNoticeCopy.CARD_TITLE, 20, true), below(0));

        // One block per event, in a scroll view so many events never push the closing line or OK off the screen.
        LinearLayout list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        // The chooser runs in the session's own Android user, so the default zone is the session's.
        java.util.TimeZone zone = java.util.TimeZone.getDefault();
        long now = System.currentTimeMillis();
        for (int i = 0; i < events.size(); i++) {
            DiscardNoticeCopy.Event ev = events.get(i);
            list.addView(words(DiscardNoticeCopy.lead(ev, i == 0, zone, now), 17, false), below(i == 0 ? 0 : 24));
            list.addView(words(DiscardNoticeCopy.heading(ev), 17, true), below(12));
            list.addView(listLine(ev, i, labels), below(0));
        }
        ScrollView scroll = new ScrollView(this);
        scroll.addView(list);
        LinearLayout.LayoutParams sl = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
        sl.topMargin = dp(12);
        card.addView(scroll, sl);
        card.addView(words(DiscardNoticeCopy.CARD_CLOSING, 17, false), below(12));

        Button ok = new Button(this);
        ok.setText(DiscardNoticeCopy.OK_BUTTON);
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
    }

    /** Event i's list: its short line, or its whole list once tapped open. */
    private TextView listLine(DiscardNoticeCopy.Event ev, int i, Map<String, String> labels) {
        TextView v = words(DiscardNoticeCopy.shortLine(ev, labels), 17, false);
        if (!DiscardNoticeCopy.expandable(ev, labels)) return v;
        String all = DiscardNoticeCopy.expandedList(ev, labels);
        if (expanded[i]) { v.setText(all); return v; }
        v.setClickable(true);
        v.setFocusable(true);
        v.setOnClickListener(x -> {
            expanded[i] = true;
            v.setText(all);
            v.setOnClickListener(null);
            v.setClickable(false); // nothing more to open
        });
        return v;
    }

    private TextView words(String text, int sp, boolean bold) {
        TextView v = new TextView(this);
        v.setText(text);
        v.setTextSize(sp);
        v.setTextColor(look.ink);
        if (bold) v.setTypeface(Typeface.DEFAULT_BOLD);
        return v;
    }

    /** Full width, topDp under the view above. */
    private LinearLayout.LayoutParams below(int topDp) {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        p.topMargin = dp(topDp);
        return p;
    }

    /** The installed app's label in this user, or null (the card then only counts the app). */
    private static String appLabel(android.content.pm.PackageManager pm, String unit) {
        try {
            CharSequence l = pm.getApplicationLabel(pm.getApplicationInfo(unit, 0));
            return l == null ? null : l.toString();
        } catch (Throwable t) {
            return null;
        }
    }

    @Override protected void onResume() {
        super.onResume();
        // The words are on screen: record them shown, once per notice card.
        if (!shownSent && newest > 0) {
            shownSent = true;
            final long t = newest;
            Thread th = new Thread(() -> recordShown(t), "nowhere-discard-notice-shown");
            th.setDaemon(true);
            th.start();
        }
    }

    @Override protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        out.putBoolean(STATE_SHOWN_SENT, shownSent);
        out.putBooleanArray(STATE_EXPANDED, expanded);
    }

    /** Record the entries up to minute t shown. No retry: an unrecorded notice shows again at the next sign-in. */
    static void recordShown(long t) {
        String r = DaemonSocket.roundTrip("DISCARD-NOTICE-SHOWN\n" + t + "\n", READ_CAP_MS);
        android.util.Log.i("NowhereChooser", "OK".equals(r) ? "discard notice: shown recorded" : "discard notice: shown not recorded");
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }
}
