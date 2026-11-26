package com.nowhere.napps;

import android.app.Activity;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Typeface;
import android.os.Bundle;
import android.os.IBinder;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.TextView;

import com.nowhere.chooser.INowhereStore;

import static com.nowhere.napps.StoreActivity.MATCH;
import static com.nowhere.napps.StoreActivity.WRAP;

/**
 * NWP-20261209-06 (docs/product-decisions.md, 2026-11-17, "nApps gets the mixed look (M) ..."): the app page, frame
 * M2, and its progress card, M3/M4. A row tap in the list opens it with the row's catalog entry (EXTRA_ENTRY).
 *
 * It shows the large icon, the label, "<Category> · <Source>", "Curated by Nowhere" for a curated entry, the three
 * facts in one bordered row (the download size, the version, and "Pinned" over "signature" only when the entry pins a
 * cert), a full-width button with the row's state and action, the description, then a grey card that points to Your
 * apps rather than explaining sign-out: "Your apps sets whether <App> comes back after you sign out." with "Your
 * apps ›" (Profile › Preferences › Your apps) and "Learn more" (Help's Your apps page), and the storage line.
 *
 * Not exported: only nApps opens it. The entry it carries is display data and authorises nothing: the button asks the
 * chooser by package name, and the chooser resolves the entry from its own signed catalog or index and checks the
 * publisher there, exactly as from the row. No in-screen Back link (#74c): the system Back returns to the list.
 */
public class AppDetailActivity extends Activity {

    /** Profile's extra and its two values (com.nowhere.chooser.LandingLine.EXTRA_OPEN, OPEN_YOUR_APPS and
     *  OPEN_HELP_YOUR_APPS, NWP-20261209-05), restated: nApps depends on the chooser for data only.
     *  test-napps-look-java.sh pins them equal to LandingLine's. */
    static final String EXTRA_OPEN = "nowhere.profile.open";
    static final String OPEN_YOUR_APPS = "your-apps";
    static final String OPEN_HELP_YOUR_APPS = "help-your-apps";

    private NappsLook look = NappsLook.DARK;
    private INowhereStore store;
    private boolean bound;

    private String pkg, label, cert;
    private long vc;
    private boolean incompatible, adding;
    private TextView action, status, storage, figures;
    private ProgressBar spin, meter, busySpin, bar;
    private View card, leave, statusBar;
    private ImageView icon;
    private String iconRef = "";
    private final StoreActivity.Watch watch = new StoreActivity.Watch(this::onProgress);

    private final ServiceConnection conn = new ServiceConnection() {
        @Override public void onServiceConnected(ComponentName n, IBinder b) {
            store = INowhereStore.Stub.asInterface(b);
            bound = true;
            loadStorage();
            loadIcon();
            watch.store(store);
        }
        @Override public void onServiceDisconnected(ComponentName n) {
            store = null;
            bound = false;
            watch.store(null);
            runOnUiThread(() -> setStatus("Lost contact with the profile service. Reopen nApps to try again."));
        }
    };

    @Override
    protected void onCreate(Bundle b) {
        // The gate's one device-wide look (docs/product-decisions.md, 2026-10-29), read as StoreActivity reads it:
        // before super.onCreate, so the framework theme follows it. A failed read is dark.
        boolean light = false;
        try {
            light = NappsLook.light(android.provider.Settings.Global.getString(getContentResolver(), NappsLook.GLOBAL_KEY));
        } catch (Throwable t) {
            android.util.Log.w("nApps", "look not read, dark: " + t);
        }
        if (light) setTheme(android.R.style.Theme_Material_Light_NoActionBar);
        super.onCreate(b);
        look = light ? NappsLook.LIGHT : NappsLook.DARK;
        if (light) StoreActivity.lightBars(getWindow(), look);
        org.json.JSONObject e = entry(getIntent());
        if (e == null) {
            finish(); // no entry, or one without a package: nothing to show
            return;
        }
        setContentView(buildUi(e));
        Intent i = new Intent();
        i.setComponent(new ComponentName("com.nowhere.chooser", "com.nowhere.chooser.StoreService"));
        if (!bindService(i, conn, Context.BIND_AUTO_CREATE)) {
            setStatus("Couldn't reach the profile service.");
        }
    }

    /** The entry the list sent, or null when it is missing, unreadable or names no package. */
    private static org.json.JSONObject entry(Intent in) {
        try {
            String s = in == null ? null : in.getStringExtra(StoreActivity.EXTRA_ENTRY);
            if (s == null) return null;
            org.json.JSONObject e = new org.json.JSONObject(s);
            return e.optString("pkg", "").isEmpty() ? null : e;
        } catch (Throwable t) {
            return null;
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
        // The state may have changed while another screen was in front; an add this page started keeps its card.
        if (spin != null && !watch.isLocal(pkg)) repaint();
        watch.resume();
    }

    @Override
    protected void onPause() {
        watch.pause();
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        watch.close();
        if (bound) {
            try { unbindService(conn); } catch (Throwable ignore) {}
            bound = false;
        }
        super.onDestroy();
    }

    private int dp(int v) {
        return StoreActivity.dp(this, v);
    }

    private TextView text(String s, int color, int sp) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextColor(color);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, sp);
        return t;
    }

    private View buildUi(org.json.JSONObject e) {
        NappsLook p = look;
        pkg = e.optString("pkg", "");
        label = e.optString("label", pkg);
        cert = e.optString("signingCert", "");
        vc = e.optLong("versionCode", 0);
        iconRef = e.optString("iconRef", "");
        String incompat = StoreActivity.incompatOf(e);
        incompatible = incompat != null;
        String source = e.optString("source", "");
        long size = e.optLong("sizeBytes", 0);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(p.bg);

        LinearLayout ll = new LinearLayout(this);
        ll.setOrientation(LinearLayout.VERTICAL);
        ll.setBackgroundColor(p.bg);
        ll.setPadding(dp(20), dp(40), dp(20), dp(24));

        // Hero: the large icon, the label, "<Category> · <Source>", and "Curated by Nowhere" for a curated entry.
        icon = new ImageView(this);
        try { icon.setImageDrawable(getPackageManager().getApplicationIcon(pkg)); } catch (Throwable ignore) {}
        ll.addView(icon, new LinearLayout.LayoutParams(dp(72), dp(72)));
        TextView name = text(label, p.ink, 22);
        name.setTypeface(Typeface.DEFAULT_BOLD);
        LinearLayout.LayoutParams nlp = new LinearLayout.LayoutParams(MATCH, WRAP);
        nlp.topMargin = dp(12);
        ll.addView(name, nlp);
        String subline = NappsBadges.pageSubline(e.optString("category", ""), source);
        if (subline != null) ll.addView(text(subline, p.muted, 14));
        StoreActivity.Flow tags = new StoreActivity.Flow(this, dp(5));
        java.util.List<NappsBadges.Badge> tagList = new java.util.ArrayList<>();
        if (!NappsBadges.notCurated(pkg, iconRef)) tagList.add(new NappsBadges.Badge(NappsBadges.CURATED, NappsBadges.Kind.ACCENT));
        tagList.addAll(StoreActivity.noticesOf(e, incompat));
        if (!tagList.isEmpty()) {
            StoreActivity.fillBadges(this, p, tags, tagList);
            LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(MATCH, WRAP);
            tlp.topMargin = dp(8);
            ll.addView(tags, tlp);
        }

        // The facts, value over caption, in one bordered row; "Pinned" only when the entry pins a cert.
        java.util.List<String[]> facts = NappsBadges.facts(size, e.optString("versionName", ""), cert);
        if (!facts.isEmpty()) {
            LinearLayout fr = new LinearLayout(this);
            fr.setOrientation(LinearLayout.HORIZONTAL);
            fr.setBackground(StoreActivity.outline(p.line, 1, dp(12)));
            fr.setPadding(0, dp(10), 0, dp(10));
            for (int k = 0; k < facts.size(); k++) {
                if (k > 0) {
                    View div = new View(this);
                    div.setBackgroundColor(p.line);
                    fr.addView(div, new LinearLayout.LayoutParams(1, MATCH));
                }
                LinearLayout cell = new LinearLayout(this);
                cell.setOrientation(LinearLayout.VERTICAL);
                cell.setGravity(Gravity.CENTER_HORIZONTAL);
                TextView v = text(facts.get(k)[0], p.ink, 15);
                v.setGravity(Gravity.CENTER);
                cell.addView(v);
                TextView c = text(facts.get(k)[1], p.muted, 12);
                c.setGravity(Gravity.CENTER);
                cell.addView(c);
                fr.addView(cell, new LinearLayout.LayoutParams(0, WRAP, 1f));
            }
            LinearLayout.LayoutParams flp = new LinearLayout.LayoutParams(MATCH, WRAP);
            flp.topMargin = dp(16);
            ll.addView(fr, flp);
        }

        // The full-width button: the row's state and action, filled.
        FrameLayout slot = new FrameLayout(this);
        action = text("", p.onAccent, 15);
        action.setGravity(Gravity.CENTER);
        action.setPadding(dp(16), dp(12), dp(16), dp(12));
        slot.addView(action, new FrameLayout.LayoutParams(MATCH, WRAP));
        spin = StoreActivity.spinner(this, p);
        spin.setVisibility(View.GONE);
        slot.addView(spin, new FrameLayout.LayoutParams(dp(24), dp(24), Gravity.CENTER));
        action.setOnClickListener(v -> onAct());
        LinearLayout.LayoutParams alp = new LinearLayout.LayoutParams(MATCH, WRAP);
        alp.topMargin = dp(16);
        ll.addView(slot, alp);

        // M3/M4: the progress card while an add is in flight, and the grey line under it.
        LinearLayout pc = new LinearLayout(this);
        pc.setOrientation(LinearLayout.VERTICAL);
        pc.setBackground(StoreActivity.round(p.surface, p.line, 1, dp(12)));
        pc.setPadding(dp(14), dp(12), dp(14), dp(12));
        pc.addView(text(NappsProgress.adding(label), p.ink, 14));
        bar = StoreActivity.progressBar(this, p);
        LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(MATCH, dp(6));
        blp.topMargin = dp(10);
        pc.addView(bar, blp);
        figures = text("", p.muted, 12);
        LinearLayout.LayoutParams fglp = new LinearLayout.LayoutParams(MATCH, WRAP);
        fglp.topMargin = dp(6);
        pc.addView(figures, fglp);
        card = pc;
        card.setVisibility(View.GONE);
        LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(MATCH, WRAP);
        clp.topMargin = dp(12);
        ll.addView(card, clp);
        TextView lv = text(NappsProgress.LEAVE, p.muted, 12);
        leave = lv;
        leave.setVisibility(View.GONE);
        LinearLayout.LayoutParams lvp = new LinearLayout.LayoutParams(MATCH, WRAP);
        lvp.topMargin = dp(6);
        ll.addView(leave, lvp);

        String desc = e.optString("description", "");
        if (!desc.isEmpty()) {
            TextView d = text(desc, p.ink, 14);
            LinearLayout.LayoutParams dlp = new LinearLayout.LayoutParams(MATCH, WRAP);
            dlp.topMargin = dp(16);
            ll.addView(d, dlp);
        }

        // The grey card: the page points to Your apps and does not explain sign-out (Chester, 2026-11-17).
        LinearLayout ya = new LinearLayout(this);
        ya.setOrientation(LinearLayout.VERTICAL);
        ya.setBackground(StoreActivity.round(p.surface2, 0, 0, dp(12)));
        ya.setPadding(dp(14), dp(12), dp(14), dp(12));
        ya.addView(text("Your apps sets whether " + label + " comes back after you sign out.", p.ink, 14));
        LinearLayout links = new LinearLayout(this);
        links.setOrientation(LinearLayout.HORIZONTAL);
        TextView yourApps = text("Your apps ›", p.accent, 14);
        yourApps.setPadding(0, dp(8), dp(20), dp(4));
        yourApps.setOnClickListener(v -> openProfile(OPEN_YOUR_APPS));
        links.addView(yourApps);
        TextView more = text("Learn more", p.accent, 14);
        more.setPadding(0, dp(8), 0, dp(4));
        more.setOnClickListener(v -> openProfile(OPEN_HELP_YOUR_APPS));
        links.addView(more);
        ya.addView(links);
        LinearLayout.LayoutParams ylp = new LinearLayout.LayoutParams(MATCH, WRAP);
        ylp.topMargin = dp(18);
        ll.addView(ya, ylp);

        storage = text("", p.muted, 12);
        storage.setVisibility(View.GONE);
        LinearLayout.LayoutParams stp = new LinearLayout.LayoutParams(MATCH, WRAP);
        stp.topMargin = dp(16);
        ll.addView(storage, stp);
        meter = StoreActivity.meterBar(this, p);
        meter.setVisibility(View.GONE);
        LinearLayout.LayoutParams mlp = new LinearLayout.LayoutParams(MATCH, dp(4));
        mlp.topMargin = dp(4);
        ll.addView(meter, mlp);

        ScrollView sc = new ScrollView(this);
        sc.setBackgroundColor(p.bg);
        sc.addView(ll);
        root.addView(sc, new LinearLayout.LayoutParams(MATCH, 0, 1f));

        LinearLayout sb = StoreActivity.statusBar(this, p);
        busySpin = (ProgressBar) sb.getChildAt(0);
        status = (TextView) sb.getChildAt(1);
        statusBar = sb;
        root.addView(sb, new LinearLayout.LayoutParams(MATCH, WRAP));

        repaint();
        return root;
    }

    /** Profile, opened at Your apps ("your-apps") or at Help's Your apps page ("help-your-apps"). */
    private void openProfile(String open) {
        try {
            startActivity(new Intent()
                    .setComponent(new ComponentName("com.nowhere.chooser", "com.nowhere.chooser.ProfileActivity"))
                    .putExtra(EXTRA_OPEN, open));
        } catch (Throwable t) {
            setStatus("Couldn't open Profile.");
        }
    }

    private void setStatus(String s) {
        setStatus(s, false);
    }

    private void setStatus(String s, boolean busy) {
        if (status == null) return;
        boolean none = s == null || s.isEmpty();
        status.setText(none ? "" : s);
        busySpin.setVisibility(busy && !none ? View.VISIBLE : View.GONE);
        statusBar.setVisibility(none ? View.GONE : View.VISIBLE);
    }

    /** The button from the package's state now; the card hidden. */
    private NappsAction.State repaint() {
        NappsAction.State st = StoreActivity.stateFor(getPackageManager(), pkg, vc, cert, null);
        adding = false;
        card.setVisibility(View.GONE);
        leave.setVisibility(View.GONE);
        spin.setVisibility(View.GONE);
        action.setVisibility(View.VISIBLE);
        if (incompatible && st == NappsAction.State.GET) {
            action.setText("Not compatible with this device");
            action.setTextColor(look.muted);
            action.setBackground(StoreActivity.round(look.surface2, 0, 0, dp(12)));
            action.setEnabled(false);
        } else {
            StoreActivity.styleAction(this, look, action, st, true);
            action.setEnabled(st != NappsAction.State.ADDED);
        }
        return st;
    }

    /** The add in flight: the card, its bar and figures (p null: not reported yet), the button a spinner. */
    private void showAdding(long[] p) {
        adding = true;
        action.setEnabled(false);
        action.setVisibility(View.INVISIBLE);
        spin.setVisibility(View.VISIBLE);
        card.setVisibility(View.VISIBLE);
        leave.setVisibility(View.VISIBLE);
        StoreActivity.showFigures(bar, figures, p);
    }

    private void onProgress(java.util.Map<String, long[]> snap) {
        long[] p = snap.get(pkg);
        if (p != null) showAdding(p);
        else if (adding && !watch.isLocal(pkg)) repaint();
    }

    /** The button: as the row's, by the state re-read at the tap. Get and Update ask the chooser's getApp; Download
     *  materialises the session's own sealed copy (h49 #1, Q051); Added does nothing. Outcomes as the list names them. */
    private void onAct() {
        if (!bound || store == null) return;
        final INowhereStore s = store;
        NappsAction.State st = StoreActivity.stateFor(getPackageManager(), pkg, vc, cert, null);
        if (st == NappsAction.State.ADDED) return;
        if (st == NappsAction.State.GET && incompatible) return;
        if (st == NappsAction.State.DOWNLOAD) {
            action.setEnabled(false);
            action.setVisibility(View.INVISIBLE);
            spin.setVisibility(View.VISIBLE);
            setStatus(NappsAction.downloadingStatus(label), true);
            new Thread(() -> {
                String reply;
                try { reply = s.materializeOwn(pkg); } catch (Throwable t) { reply = "ERR " + t.getClass().getSimpleName(); }
                final String r = reply == null ? "" : reply.trim();
                runOnUiThread(() -> {
                    if (isDestroyed()) return;
                    repaint();
                    String out = StoreActivity.downloadOutcome(label, r);
                    setStatus(out == null ? NappsAction.downloadingStatus(label) : out);
                });
            }, "napps-download").start();
            return;
        }
        showAdding(null);
        setStatus(NappsProgress.adding(label), true);
        watch.localStart(pkg);
        new Thread(() -> {
            String reply;
            try { reply = s.getApp(pkg, label); } catch (Throwable t) { reply = "ERR " + t.getClass().getSimpleName(); }
            final String r = reply == null ? "" : reply.trim();
            runOnUiThread(() -> {
                if (isDestroyed()) return;
                watch.localEnd(pkg);
                repaint();
                setStatus(StoreActivity.addOutcome(label, r));
            });
        }, "napps-get").start();
    }

    private void loadStorage() {
        final INowhereStore s = store;
        new Thread(() -> {
            String line = "";
            try { line = s.getStorageLine(); } catch (Throwable ignore) {}
            final String out = line == null ? "" : line.trim();
            runOnUiThread(() -> { if (!isDestroyed()) StoreActivity.showStorage(storage, meter, out, look); });
        }, "napps-headroom").start();
    }

    /** The catalog icon when the app is not on this phone: a data: icon decodes here, any other ref (a URL, or a
     *  search result's pkg for the local icon pack) asks the chooser, as the row does. */
    private void loadIcon() {
        if (icon.getDrawable() != null || iconRef.isEmpty()) return;
        if (iconRef.startsWith("data:")) {
            Bitmap bmp = StoreActivity.decodeDataUri(iconRef);
            if (bmp != null) icon.setImageBitmap(bmp);
            return;
        }
        final INowhereStore s = store;
        final String url = iconRef;
        new Thread(() -> {
            Bitmap bmp = null;
            try {
                byte[] raw = s.fetchIcon(url);
                if (raw != null && raw.length > 0) bmp = BitmapFactory.decodeByteArray(raw, 0, raw.length);
            } catch (Throwable ignore) {}
            if (bmp == null) return;
            final Bitmap out = bmp;
            runOnUiThread(() -> { if (!isDestroyed()) icon.setImageBitmap(out); });
        }, "napps-icon").start();
    }
}
