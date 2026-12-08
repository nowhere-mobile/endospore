package com.nowhere.napps;

import android.app.Activity;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.content.res.ColorStateList;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.IBinder;
import android.text.Editable;
import android.text.TextUtils;
import android.text.TextWatcher;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.TextView;

import com.nowhere.chooser.INowhereStore;

/**
 * nApps — the storefront, as its OWN app (DIA-20260818-08, closes #747).
 *
 * WHY A SEPARATE PACKAGE. It already had its own launcher icon, but Settings > Apps enumerates PACKAGES, so
 * an activity inside com.nowhere.chooser could never appear there as its own app however it was labelled.
 *
 * WHY IT OWNS NO DATA PATH. The login daemon pins the first peer's appId and rejects any other
 * (SO_PEERCRED trust-on-first-use, audit #2 / DIA-20260618-08). Teaching it to trust two packages would have
 * bought a Settings row by weakening that, so this app holds no socket, no INTERNET permission and no
 * install authority: it binds com.nowhere.chooser/.StoreService and asks. The chooser is still the only
 * package on the socket, and the install still happens where the privileged permission already lives.
 *
 * There is NO in-screen "Back" link (#74c): this is a launcher-entered app, so leaving it is the system Back
 * button, exactly like any other app.
 *
 * NWP-20261209-06 (docs/product-decisions.md, 2026-11-17, "nApps gets the mixed look (M) ..."): the list is M1 — a
 * rounded search bar with the four-dot mark as the header, the Your apps line, the storage line over a thin meter, the
 * "Curated" / "All of F-Droid" switch, small upper-case category headers, compact rows with their provenance as
 * badges in a fixed place, the four button shapes, and the status line in a bottom bar. A row tap opens the app page
 * (AppDetailActivity); the button still acts from the row. While an add is in flight the row shows its bar and figures
 * in place of the badges, read from the chooser about once a second (Watch). The static helpers below are shared
 * with AppDetailActivity, so the two screens draw and decide alike.
 */
public class StoreActivity extends Activity {

    // The palette, restated rather than shared -- this APK deliberately depends on the chooser for DATA ONLY, so a
    // resource/classpath dependency would undo the separation. NappsLook holds both sets; applyLook() picks one in
    // onCreate, before the first view (NWP-20261117-31).
    static int BG        = NappsLook.DARK.bg;
    static int INK       = NappsLook.DARK.ink;
    static int MUTED     = NappsLook.DARK.muted;
    static int ACCENT    = NappsLook.DARK.accent;
    static int WARN      = NappsLook.DARK.warn;
    static int SURFACE   = NappsLook.DARK.surface;
    static int SURFACE2  = NappsLook.DARK.surface2;
    static int LINE      = NappsLook.DARK.line;
    static int ON_ACCENT = NappsLook.DARK.onAccent;

    static final int MATCH = LinearLayout.LayoutParams.MATCH_PARENT;
    static final int WRAP  = LinearLayout.LayoutParams.WRAP_CONTENT;

    /** The page's extra: the catalog entry, as the JSON object the list rendered it from (AppDetailActivity). */
    static final String EXTRA_ENTRY = "com.nowhere.napps.entry";

    private final java.util.Map<String, Bitmap> iconCache = new java.util.concurrent.ConcurrentHashMap<>();
    // pkg -> its row on screen; rebuilt on every render (UI thread only).
    private final java.util.Map<String, Row> rows = new java.util.HashMap<>();
    // The last progress snapshot, so a row rebuilt by a render shows an add already in flight (UI thread only).
    private java.util.Map<String, long[]> lastSnap = java.util.Collections.emptyMap();

    private NappsLook look = NappsLook.DARK;
    private INowhereStore store;
    private boolean bound;
    private LinearLayout list;
    private TextView status, headroom, tabCurated, tabAll;
    private ProgressBar meter, busySpin;
    private View statusBar;
    private EditText search;
    private String pendingQuery = "";
    /** NWP-20261221-01: the user's last tap on the switch, true for "All of F-Droid". Only the two tabs set it. */
    private boolean allChosen = false;
    private boolean indexAsked; // REFRESH-INDEX once per activity (NWP-20261103-14)
    private final Watch watch = new Watch(this::onProgress);

    private final ServiceConnection conn = new ServiceConnection() {
        @Override public void onServiceConnected(ComponentName n, IBinder b) {
            store = INowhereStore.Stub.asInterface(b);
            bound = true;
            refreshIndexOnce();
            loadHeadroom();
            reload(pendingQuery);
            watch.store(store);
        }
        @Override public void onServiceDisconnected(ComponentName n) {
            store = null;
            bound = false;
            watch.store(null);
            // The chooser died or was updated. Say so plainly instead of rendering an empty catalog, which
            // reads as "there are no apps" -- a different and wrong statement.
            runOnUiThread(() -> setStatus("Lost contact with the profile service. Reopen nApps to try again."));
        }
    };

    @Override
    protected void onCreate(Bundle b) {
        // NWP-20261117-31: the gate's one device-wide look (docs/product-decisions.md, 2026-10-29), from the Global
        // setting the gate mirrors it to. A Settings.Global read is data: no socket, no permission. The light framework
        // theme goes in before super.onCreate, so the search field and its cursor follow it. A failed read is dark.
        boolean light = false;
        try {
            light = NappsLook.light(android.provider.Settings.Global.getString(getContentResolver(), NappsLook.GLOBAL_KEY));
        } catch (Throwable t) {
            android.util.Log.w("nApps", "look not read, dark: " + t);
        }
        if (light) setTheme(android.R.style.Theme_Material_Light_NoActionBar);
        super.onCreate(b);
        applyLook(light);
        setContentView(buildUi());
        Intent i = new Intent();
        i.setComponent(new ComponentName("com.nowhere.chooser", "com.nowhere.chooser.StoreService"));
        if (!bindService(i, conn, Context.BIND_AUTO_CREATE)) {
            setStatus("Couldn't reach the profile service.");
        }
    }

    /** NWP-20261117-31: the colour fields from the chosen set, and for light the system bars in the bg with dark
     *  icons. Dark changes no bar. Once, in onCreate, before the first view. */
    private void applyLook(boolean light) {
        NappsLook p = light ? NappsLook.LIGHT : NappsLook.DARK;
        look = p;
        BG        = p.bg;
        INK       = p.ink;
        MUTED     = p.muted;
        ACCENT    = p.accent;
        WARN      = p.warn;
        SURFACE   = p.surface;
        SURFACE2  = p.surface2;
        LINE      = p.line;
        ON_ACCENT = p.onAccent;
        if (!light) return;
        lightBars(getWindow(), p);
    }

    /** The light look's system bars: the bg with dark icons. Each bar call is guarded, as ChooserActivity.applyGateBars:
     *  a bar call must never break the store. Shared with AppDetailActivity. */
    static void lightBars(android.view.Window w, NappsLook p) {
        try { w.setStatusBarColor(p.bg); } catch (Throwable ignore) {}
        try { w.setNavigationBarColor(p.bg); } catch (Throwable ignore) {}
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            try {
                int m = android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
                        | android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
                w.getInsetsController().setSystemBarsAppearance(m, m);
            } catch (Throwable ignore) {}
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
        // An add or a download finished from the app page, or elsewhere, while this screen was behind: each row's
        // state is read again. A row whose add this screen started keeps its bar until the verdict.
        for (Row r : rows.values()) if (!r.adding) paintAction(r);
        watch.resume(); // reopening nApps mid-add shows the add again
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

    private View buildUi() {
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(BG);

        LinearLayout ll = new LinearLayout(this);
        ll.setOrientation(LinearLayout.VERTICAL);
        ll.setBackgroundColor(BG);
        ll.setPadding(dp(18), dp(36), dp(18), dp(24));

        // M1: the header is a rounded search bar with the four-dot mark (DIA-20260816-20) and the hint.
        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        bar.setBackground(round(SURFACE2, 0, 0, dp(24)));
        bar.setPadding(dp(14), dp(4), dp(14), dp(4));
        bar.addView(new Mark(this, look), new LinearLayout.LayoutParams(dp(22), dp(22)));
        search = new EditText(this);
        search.setHint("Search apps");
        search.setSingleLine(true);
        search.setTextColor(INK);
        search.setHintTextColor(MUTED);
        search.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        search.setBackground(null);
        LinearLayout.LayoutParams qlp = new LinearLayout.LayoutParams(0, WRAP, 1f);
        qlp.leftMargin = dp(10);
        bar.addView(search, qlp);
        ll.addView(bar, new LinearLayout.LayoutParams(MATCH, WRAP));
        search.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int a, int b2, int c) {}
            @Override public void onTextChanged(CharSequence s, int a, int b2, int c) {}
            @Override public void afterTextChanged(Editable e) { reload(e.toString().trim()); }
        });

        TextView sub = new TextView(this);
        // NWP-20260825-20 (Chester): the old line promised "it comes back on any nowhere phone"
        // unconditionally. Since the Configuration screen made that a per-source default -- nApps starts at
        // Auto but every bucket is settable, Off included -- the screen was stating an outcome it does not
        // control. Point at the control instead of guessing the answer.
        sub.setText("add an app — Your apps decides whether it comes back");
        sub.setTextColor(MUTED);
        sub.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(MATCH, WRAP);
        slp.topMargin = dp(12); slp.bottomMargin = dp(4);
        ll.addView(sub, slp);

        headroom = new TextView(this);
        headroom.setTextColor(MUTED);
        headroom.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        headroom.setVisibility(View.GONE);
        ll.addView(headroom, new LinearLayout.LayoutParams(MATCH, WRAP));
        meter = meterBar(this, look);
        meter.setVisibility(View.GONE);
        LinearLayout.LayoutParams mlp = new LinearLayout.LayoutParams(MATCH, dp(4));
        mlp.topMargin = dp(4);
        ll.addView(meter, mlp);

        // M1: the two-way switch says which list is on screen. "Curated" paints itself at once, clears the query and
        // brings the curated list back. "All of F-Droid" paints itself in the same frame, puts the ALL_HINT line
        // ("Type at least 2 letters ...") in the list area for a query under 2 letters, and opens the keyboard
        // through WindowInsetsController.show(ime()), posted after focus: the old showSoftInput(SHOW_IMPLICIT) was
        // cancelled by the framework on lynx, so the tap looked dead (NWP-20261221-01). 2+ letters search the full
        // F-Droid index whichever tab was tapped; listMode decides the list.
        LinearLayout sw = new LinearLayout(this);
        sw.setOrientation(LinearLayout.HORIZONTAL);
        sw.setBackground(round(SURFACE2, 0, 0, dp(18)));
        sw.setPadding(dp(3), dp(3), dp(3), dp(3));
        tabCurated = tab("Curated");
        tabAll = tab("All of F-Droid");
        sw.addView(tabCurated, new LinearLayout.LayoutParams(0, WRAP, 1f));
        sw.addView(tabAll, new LinearLayout.LayoutParams(0, WRAP, 1f));
        tabCurated.setOnClickListener(v -> {
            allChosen = false;
            paintSwitch(false);
            boolean wasEmpty = search.getText().length() == 0;
            search.setText("");
            if (wasEmpty) reload(""); // setText("") of an empty field need not fire the watcher
        });
        tabAll.setOnClickListener(v -> {
            allChosen = true;
            paintSwitch(true);
            if (listMode(true, search.getText().toString()) == LIST_ALL_HINT) showAllHint();
            search.requestFocus();
            try {
                search.post(() -> {
                    try {
                        WindowInsetsController c = android.os.Build.VERSION.SDK_INT >= 30
                                ? search.getWindowInsetsController() : null;
                        if (c != null) {
                            c.show(WindowInsets.Type.ime());
                        } else {
                            ((android.view.inputmethod.InputMethodManager) getSystemService(INPUT_METHOD_SERVICE))
                                    .showSoftInput(search, android.view.inputmethod.InputMethodManager.SHOW_IMPLICIT);
                        }
                    } catch (Throwable ignore) {}
                });
            } catch (Throwable ignore) {}
        });
        paintSwitch(false);
        LinearLayout.LayoutParams swp = new LinearLayout.LayoutParams(MATCH, WRAP);
        swp.topMargin = dp(14);
        ll.addView(sw, swp);

        list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        ll.addView(list, new LinearLayout.LayoutParams(MATCH, WRAP));

        ScrollView sc = new ScrollView(this);
        sc.setBackgroundColor(BG);
        sc.addView(ll);
        root.addView(sc, new LinearLayout.LayoutParams(MATCH, 0, 1f));

        // M1: the status line sits in a bottom bar, with a small spinner while a request runs.
        LinearLayout sb = statusBar(this, look);
        busySpin = (ProgressBar) sb.getChildAt(0);
        status = (TextView) sb.getChildAt(1);
        statusBar = sb;
        root.addView(sb, new LinearLayout.LayoutParams(MATCH, WRAP));
        setStatus("Loading apps…", true);
        return root;
    }

    private TextView tab(String text) {
        TextView t = new TextView(this);
        t.setText(text);
        t.setGravity(Gravity.CENTER);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        t.setPadding(dp(8), dp(7), dp(8), dp(7));
        return t;
    }

    /** The switch shows the list on screen: "All of F-Droid" for a query of 2+ letters or after a tap on that tab
     *  (listMode not LIST_CURATED), else "Curated". */
    private void paintSwitch(boolean all) {
        TextView on = all ? tabAll : tabCurated, off = all ? tabCurated : tabAll;
        on.setBackground(round(ACCENT, 0, 0, dp(15)));
        on.setTextColor(ON_ACCENT);
        off.setBackground(null);
        off.setTextColor(MUTED);
    }

    /** NWP-20261103-14 (Q079): ask the chooser to freshen the signed index once per open, so search and its F-Droid
     *  links do not stay on the image's copy. The chooser decides whether data may be spent (the profile's "Download
     *  over mobile data" switch); the reply is ignored, nothing reloads and nothing is shown. An older chooser without
     *  the method throws or answers null -- caught, and the screen is unchanged. Off the main thread: the call blocks
     *  on the daemon for up to 90 s. */
    private void refreshIndexOnce() {
        if (indexAsked) return;
        final INowhereStore s = store;
        if (s == null) return;
        indexAsked = true;
        new Thread(() -> {
            try { s.refreshIndex(); } catch (Throwable ignore) {}
        }, "napps-index").start();
    }

    private void loadHeadroom() {
        final INowhereStore s = store;
        new Thread(() -> {
            String line = "";
            try { line = s.getStorageLine(); } catch (Throwable ignore) {}
            final String out = line == null ? "" : line.trim();
            runOnUiThread(() -> showStorage(headroom, meter, out, look));
        }, "napps-headroom").start();
    }

    /** The storage line as the chooser formatted it, and under it the meter: amber exactly when the line says
     *  " · nearly full" or " · full" (NappsMeter). No sizes in the line: the line alone, no bar. Shared with the page. */
    static void showStorage(TextView line, ProgressBar meter, String text, NappsLook p) {
        if (text == null || text.isEmpty()) {
            line.setVisibility(View.GONE);
            meter.setVisibility(View.GONE);
            return;
        }
        line.setVisibility(View.VISIBLE);
        line.setText(text);
        NappsMeter m = NappsMeter.of(text);
        if (m.permille < 0) { meter.setVisibility(View.GONE); return; }
        meter.setProgressTintList(ColorStateList.valueOf(m.amber ? p.warn : p.accent));
        meter.setProgress(m.permille);
        meter.setVisibility(View.VISIBLE);
    }

    /** listMode picks the list. LIST_CURATED: the curated catalog, filtered here by a 1-letter query.
     *  LIST_ALL_RESULTS: the full signed index via the daemon's SEARCH-APPS. LIST_ALL_HINT: the ALL_HINT line only;
     *  nothing is fetched and no thread starts. */
    private void reload(final String query) {
        pendingQuery = query;
        if (listMode(allChosen, query) == LIST_ALL_HINT) {
            paintSwitch(true);
            showAllHint();
            return;
        }
        if (!bound || store == null) return;
        setStatus(query.isEmpty() ? "Loading apps…" : "Searching…", true);
        new Thread(() -> {
            String json = "";
            try {
                if (query.length() >= 2) {
                    json = store.searchApps(query);
                } else {
                    store.refreshCatalog();  // no-op when unconfigured; a stale catalog still renders
                    json = store.getCatalog();
                }
            } catch (Throwable t) {
                json = "";
            }
            final String body = json;
            runOnUiThread(() -> {
                if (!query.equals(pendingQuery)) return; // a newer keystroke superseded this result
                if (listMode(allChosen, query) == LIST_ALL_HINT) { // All was tapped while the curated list loaded
                    paintSwitch(true);
                    showAllHint();
                    return;
                }
                paintSwitch(listMode(allChosen, query) != LIST_CURATED);
                if (body == null || body.isEmpty()) {
                    setStatus("Couldn't load the app catalog. Check your connection and try again.");
                    clearRows();
                    return;
                }
                try {
                    org.json.JSONObject o = new org.json.JSONObject(body);
                    org.json.JSONArray entries = o.optJSONArray("apps");
                    if (entries == null) entries = o.optJSONArray("entries");
                    if (entries == null) entries = new org.json.JSONArray();
                    setStatus(query.length() >= 2 ? searchNote(o.optBoolean("truncated", false), o.optLong("generated", 0)) : "");
                    renderCatalog(entries, query.toLowerCase());
                } catch (Throwable t) {
                    setStatus("Couldn't read the app catalog.");
                    clearRows();
                }
            });
        }, "napps-catalog").start();
    }

    /** The list area for LIST_ALL_HINT: one muted line, styled as the "No matches." row; the bottom bar is cleared. */
    private void showAllHint() {
        clearRows();
        TextView hint = new TextView(this);
        hint.setText(ALL_HINT);
        hint.setTextColor(MUTED);
        hint.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        hint.setPadding(dp(4), dp(16), dp(4), dp(4));
        list.addView(hint);
        setStatus("");
    }

    // BEGIN store-switch (lifted verbatim by core/napps/test-store-compat.sh; NWP-20261221-01)
    static final int LIST_CURATED = 0, LIST_ALL_HINT = 1, LIST_ALL_RESULTS = 2;

    /** Which list a query shows. 2+ letters (trimmed) search the full index whatever the switch says; under 2 letters
     *  the switch decides: the type-to-search hint after a tap on "All of F-Droid", else the curated list. */
    static int listMode(boolean allChosen, String query) {
        String q = query == null ? "" : query.trim();
        if (q.length() >= 2) return LIST_ALL_RESULTS;
        return allChosen ? LIST_ALL_HINT : LIST_CURATED;
    }

    static final String ALL_HINT = "Type at least 2 letters to search the full F-Droid index.";
    // END store-switch

    // BEGIN store-compat (lifted verbatim by core/napps/test-store-compat.sh)
    /** Why this phone cannot run an entry, or null. minSdk 0 / empty nativecode = the entry names no constraint. */
    static String incompatReason(int minSdk, String[] nativecode, int sdkInt, String[] supportedAbis) {
        if (minSdk > sdkInt) return "Needs a newer Android";
        if (nativecode != null && nativecode.length > 0) {
            for (String n : nativecode) {
                if (supportedAbis == null) break;
                for (String a : supportedAbis) if (a != null && a.equals(n)) return null;
            }
            return "Not built for this phone";
        }
        return null;
    }

    /** The lines a SEARCH reply earns above the list: the 50-cap notice, then the index date (`generated` is unix seconds). */
    static String searchNote(boolean truncated, long generatedSecs) {
        StringBuilder sb = new StringBuilder();
        if (truncated) sb.append("Showing the top 50 matches. Refine your search to see more.");
        if (generatedSecs > 0) {
            java.text.SimpleDateFormat f = new java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.US);
            f.setTimeZone(java.util.TimeZone.getTimeZone("UTC"));
            if (sb.length() > 0) sb.append('\n');
            sb.append("Catalog from ").append(f.format(new java.util.Date(generatedSecs * 1000L)));
        }
        return sb.toString();
    }
    // END store-compat

    /** The entry's incompatible reason on this phone, or null (incompatReason over the entry's minSdk/nativecode). */
    static String incompatOf(org.json.JSONObject e) {
        String[] nc = null;
        org.json.JSONArray ncj = e.optJSONArray("nativecode");
        if (ncj != null) {
            nc = new String[ncj.length()];
            for (int k = 0; k < nc.length; k++) nc[k] = ncj.optString(k, "");
        }
        return incompatReason(e.optInt("minSdk", 0), nc, android.os.Build.VERSION.SDK_INT,
                android.os.Build.SUPPORTED_ABIS);
    }

    /** The entry's notices, each its own badge (NappsBadges.notices): not curated, the anti-features, incompatible. */
    static java.util.List<NappsBadges.Badge> noticesOf(org.json.JSONObject e, String incompat) {
        // A full-catalog SEARCH result carries iconRef == pkg (the daemon's marker); curated apps keep a
        // data:/https iconRef. Mark those "not curated" and surface F-Droid's anti-feature flags, so the
        // user chooses informed rather than assuming everything here was vetted.
        String[] af = null;
        org.json.JSONArray afj = e.optJSONArray("antiFeatures");
        if (afj != null) {
            af = new String[afj.length()];
            for (int k = 0; k < af.length; k++) af[k] = afj.optString(k, "");
        }
        return NappsBadges.notices(NappsBadges.notCurated(e.optString("pkg", ""), e.optString("iconRef", "")), af,
                incompat);
    }

    private void setStatus(String s) {
        setStatus(s, false);
    }

    /** The bottom bar's line; busy shows its spinner. An empty line hides the bar. */
    private void setStatus(String s, boolean busy) {
        boolean none = s == null || s.isEmpty();
        status.setText(none ? "" : s);
        busySpin.setVisibility(busy && !none ? View.VISIBLE : View.GONE);
        statusBar.setVisibility(none ? View.GONE : View.VISIBLE);
    }

    private void clearRows() {
        list.removeAllViews();
        rows.clear();
    }

    private void renderCatalog(org.json.JSONArray entries, String q) {
        clearRows();
        String lastCat = null;
        int shown = 0;
        for (int i = 0; i < entries.length(); i++) {
            org.json.JSONObject e = entries.optJSONObject(i);
            if (e == null) continue;
            final String pkg = e.optString("pkg", "");
            if (pkg.isEmpty()) continue;
            String label = e.optString("label", pkg);
            String cat = e.optString("category", "Apps");
            if (!q.isEmpty() && !label.toLowerCase().contains(q) && !pkg.toLowerCase().contains(q)
                    && !cat.toLowerCase().contains(q)) continue;
            if (!cat.equals(lastCat)) {
                lastCat = cat;
                TextView ch = new TextView(this);
                ch.setText(cat.toUpperCase(java.util.Locale.ROOT));
                ch.setTextColor(MUTED);
                ch.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
                ch.setLetterSpacing(0.08f);
                LinearLayout.LayoutParams chp = new LinearLayout.LayoutParams(MATCH, WRAP);
                chp.topMargin = dp(18); chp.bottomMargin = dp(2);
                list.addView(ch, chp);
            }
            list.addView(catalogRow(e));
            shown++;
        }
        if (shown == 0) {
            TextView none = new TextView(this);
            none.setText("No matches.");
            none.setTextColor(MUTED);
            none.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
            none.setPadding(dp(4), dp(16), dp(4), dp(4));
            list.addView(none);
        }
        onProgress(lastSnap);
    }

    /** One row's views and its entry, so the add's progress and its verdict repaint it in place. */
    private static final class Row {
        String pkg, label, source, cert;
        long size, vc;
        boolean incompatible, adding;
        java.util.List<NappsBadges.Badge> notices;
        Flow badges;
        LinearLayout prog;
        ProgressBar bar;
        TextView figures, action;
        ProgressBar spin;
    }

    private LinearLayout catalogRow(final org.json.JSONObject e) {
        final Row r = new Row();
        r.pkg = e.optString("pkg", "");
        r.label = e.optString("label", r.pkg);
        r.source = e.optString("source", "");
        r.size = e.optLong("sizeBytes", 0);
        r.vc = e.optLong("versionCode", 0);
        r.cert = e.optString("signingCert", "");
        String desc = e.optString("description", "");
        String iconRef = e.optString("iconRef", "");
        String incompat = incompatOf(e);
        r.incompatible = incompat != null;
        r.notices = noticesOf(e, incompat);

        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.setPadding(dp(2), dp(10), dp(2), dp(10));

        ImageView icon = new ImageView(this);
        if (isInstalled(r.pkg)) {
            try { icon.setImageDrawable(getPackageManager().getApplicationIcon(r.pkg)); } catch (Throwable ignore) {}
        } else if (!iconRef.isEmpty()) {
            loadCatalogIcon(icon, iconRef);
        }
        LinearLayout.LayoutParams ilp = new LinearLayout.LayoutParams(dp(40), dp(40));
        ilp.rightMargin = dp(12);
        row.addView(icon, ilp);

        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        TextView lab = new TextView(this);
        lab.setText(r.label);
        lab.setTextColor(INK);
        lab.setTextSize(TypedValue.COMPLEX_UNIT_SP, 15);
        lab.setSingleLine(true);
        lab.setEllipsize(TextUtils.TruncateAt.END);
        col.addView(lab);
        if (!desc.isEmpty()) {
            TextView d = new TextView(this);
            d.setText(desc);
            d.setTextColor(MUTED);
            d.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
            d.setSingleLine(true);
            d.setEllipsize(TextUtils.TruncateAt.END);
            col.addView(d);
        }
        r.badges = new Flow(this, dp(5));
        LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(MATCH, WRAP);
        blp.topMargin = dp(5);
        col.addView(r.badges, blp);
        r.prog = new LinearLayout(this);
        r.prog.setOrientation(LinearLayout.VERTICAL);
        r.bar = progressBar(this, look);
        r.prog.addView(r.bar, new LinearLayout.LayoutParams(MATCH, dp(4)));
        r.figures = new TextView(this);
        r.figures.setTextColor(MUTED);
        r.figures.setTextSize(TypedValue.COMPLEX_UNIT_SP, 12);
        r.prog.addView(r.figures);
        r.prog.setVisibility(View.GONE);
        LinearLayout.LayoutParams plp = new LinearLayout.LayoutParams(MATCH, WRAP);
        plp.topMargin = dp(8);
        col.addView(r.prog, plp);
        row.addView(col, new LinearLayout.LayoutParams(0, WRAP, 1f));

        FrameLayout slot = new FrameLayout(this);
        r.action = new TextView(this);
        r.action.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        r.action.setPadding(dp(14), dp(6), dp(14), dp(6));
        r.action.setMinWidth(dp(80));
        r.action.setGravity(Gravity.CENTER);
        slot.addView(r.action, new FrameLayout.LayoutParams(WRAP, WRAP, Gravity.CENTER));
        r.spin = spinner(this, look);
        r.spin.setVisibility(View.GONE);
        slot.addView(r.spin, new FrameLayout.LayoutParams(dp(22), dp(22), Gravity.CENTER));
        LinearLayout.LayoutParams alp = new LinearLayout.LayoutParams(WRAP, WRAP);
        alp.leftMargin = dp(8);
        row.addView(slot, alp);

        paintAction(r);
        // An incompatible Get is disabled by paintAction, and onGet refuses it too; the row still opens the page.
        r.action.setOnClickListener(v -> onGet(r.pkg, r.label, r, r.vc, r.cert));
        row.setOnClickListener(v -> openPage(e));
        rows.put(r.pkg, r);
        return row;
    }

    private void openPage(org.json.JSONObject e) {
        try {
            startActivity(new Intent(this, AppDetailActivity.class).putExtra(EXTRA_ENTRY, e.toString()));
        } catch (Throwable t) {
            android.util.Log.w("nApps", "app page not opened: " + t);
        }
    }

    private boolean isInstalled(String pkg) {
        try { getPackageManager().getPackageInfo(pkg, 0); return true; } catch (Throwable t) { return false; }
    }

    static long installedVc(android.content.pm.PackageManager pm, String pkg) {
        try { return pm.getPackageInfo(pkg, 0).getLongVersionCode(); } catch (Throwable t) { return -1; }
    }

    /** The package as an archived placeholder or an installed app, with its signers: the read that also matches an
     *  archived package. MATCH_ARCHIVED_PACKAGES is a LONG, so it only reaches PM through PackageInfoFlags.of() -- the
     *  int overload would drop it and an archived app would read as absent. null on any failure. */
    static android.content.pm.PackageInfo archivedInfo(android.content.pm.PackageManager pm, String pkg) {
        try {
            return pm.getPackageInfo(pkg, android.content.pm.PackageManager.PackageInfoFlags.of(
                    android.content.pm.PackageManager.MATCH_ARCHIVED_PACKAGES
                            | android.content.pm.PackageManager.GET_SIGNING_CERTIFICATES));
        } catch (Throwable t) {
            return null;
        }
    }

    /** The row's state from PackageManager and the catalog entry (NWP-20261119-19). archivedOut[0] is set when the
     *  package is an archived placeholder: its code is not on this phone, but the session holds it. Shared with the
     *  app page. */
    static NappsAction.State stateFor(android.content.pm.PackageManager pm, String pkg, long catalogVc,
                                      String catalogCert, boolean[] archivedOut) {
        long codeVc = installedVc(pm, pkg);
        boolean hasCode = codeVc >= 0;
        android.content.pm.PackageInfo pi = archivedInfo(pm, pkg);
        boolean archived = !hasCode && pi != null;
        long haveVc = hasCode ? codeVc : (pi != null ? pi.getLongVersionCode() : -1);
        java.util.List<String> certs = new java.util.ArrayList<>();
        try {
            android.content.pm.Signature[] sigs = pi != null && pi.signingInfo != null
                    ? pi.signingInfo.getApkContentsSigners() : null;
            if (sigs != null) for (android.content.pm.Signature g : sigs) if (g != null) certs.add(NappsAction.certHex(g.toByteArray()));
        } catch (Throwable t) {
            certs.clear(); // no known signer -> not the same publisher -> Download, the sealed copy
        }
        if (archivedOut != null) archivedOut[0] = archived;
        return NappsAction.state(hasCode, archived, haveVc, catalogVc, NappsAction.sameSigner(catalogCert, certs));
    }

    private NappsAction.State stateFor(String pkg, long catalogVc, String catalogCert, boolean[] archivedOut) {
        return stateFor(getPackageManager(), pkg, catalogVc, catalogCert, archivedOut);
    }

    /** The row from its state: the button's shape and words, and the badges in their fixed place (the grey line
     *  among them). An incompatible Get is a disabled label, not a filter. */
    private NappsAction.State paintAction(Row r) {
        boolean[] archived = new boolean[1];
        NappsAction.State st = stateFor(r.pkg, r.vc, r.cert, archived);
        r.adding = false;
        r.spin.setVisibility(View.GONE);
        r.action.setVisibility(View.VISIBLE);
        r.prog.setVisibility(View.GONE);
        if (r.incompatible && st == NappsAction.State.GET) {
            // A label, not a filter: the row stays so the user learns why, but Get would only end in a generic installer error.
            // Only for Get: Download takes the session's own sealed copy, which this phone already ran.
            r.action.setText("Not compatible with this device");
            r.action.setTextColor(MUTED);
            r.action.setBackground(null);
            r.action.setMaxWidth(dp(120));
            r.action.setEnabled(false);
        } else {
            styleAction(this, look, r.action, st, false);
            r.action.setEnabled(true);
        }
        fillBadges(this, look, r.badges, NappsBadges.row(r.size, r.source, NappsAction.greyLine(st, archived[0]), r.notices));
        r.badges.setVisibility(View.VISIBLE);
        return st;
    }

    /** The install runs in the CHOOSER (it owns the privileged permission); we only ask and report. */
    private void onGet(final String pkg, final String label, final Row row, final long catalogVc,
                       final String catalogCert) {
        if (!bound || store == null) return;
        // By state, not by the button's text: the state is re-read at the tap, so a stale label cannot misroute it.
        NappsAction.State st = stateFor(pkg, catalogVc, catalogCert, null);
        if (st == NappsAction.State.ADDED) return;
        if (st == NappsAction.State.GET && row.incompatible) return;
        if (st == NappsAction.State.DOWNLOAD) {
            // h49 #1, Q051: the session's own sealed copy, never the catalog build.
            downloadOwn(pkg, label, row);
            return;
        }
        showAdding(row, null); // review: an in-flight row must not be re-tappable (the old path disabled it too)
        // NWP-20260825-20 (Chester: "just the '...' is not very meaningful and there is no real notification
        // that an app is getting installed"). getApp() below is ONE blocking call covering download + hash +
        // signer check + staging + install -- minutes for a large app. The chooser also raises a shade notification
        // for the same span, so the answer survives leaving this screen; since NWP-20261209-06 the row shows the
        // add's bar and figures too, read by the Watch while this call blocks.
        setStatus(NappsProgress.adding(label), true);
        watch.localStart(pkg);
        new Thread(() -> {
            String reply;
            // NWP-20260921-12: pass the catalog label so the chooser's install notification can name the app.
            // The notice is posted BEFORE the download, when PackageManager cannot know a new package yet.
            try { reply = store.getApp(pkg, label); } catch (Throwable t) { reply = "ERR " + t.getClass().getSimpleName(); }
            final String r = reply == null ? "" : reply.trim();
            runOnUiThread(() -> {
                watch.localEnd(pkg);
                Row now = rows.get(pkg); // a render may have rebuilt the row while the add ran
                if (now != null) paintAction(now);
                setStatus(addOutcome(label, r));
            });
        }, "napps-get").start();
    }

    /** What the bottom bar says for getApp's verdict. Each cause is named (#140): a screen that cannot say what failed
     *  invents a reason, and the invented one is usually an accusation aimed at the user. Shared with the app page. */
    static String addOutcome(String label, String r) {
        String s;
        if (r.startsWith("OK-SESSION-ONLY")) {
            // #136, honestly: installed, but the keep was refused because the plan is full.
            s = label + " installed for this session only — you're over your storage plan, so it won't come back.";
        } else if (r.startsWith("OK-UNSAVED")) {
            // NWP-20261105-03: installed, but the keep line could not be written -- not "added".
            s = label + " installed for this session only — it couldn't be added to this profile's apps, so it won't come back after you sign out.";
        } else if (r.startsWith("OK-OFF")) {
            // NWP-20261129-38: installed, but an Off nApps default wrote no keep line -- not "added". Drafted
            // words, for Chester to correct (the way of working of #43).
            s = label + " installed for this session only — new apps from nApps start Off on this profile, so it won't come back after you sign out. You can keep it in Profile › Preferences › Your apps.";
        } else if (r.startsWith("OK")) {
            s = label + " added.";
        } else if ("ERR-BUSY".equals(r)) {
            s = label + " is already being added.";
        } else if ("ERR-PENDING".equals(r)) {
            s = label + " is still installing — check again in a moment.";
        } else {
            // NWP-20261218-20: every refusal -- ERR-OVERPLAN in words, ERR-NOSIGNER, else the daemon's own cause.
            s = AddRefusalText.forReply(label, r);
        }
        return s;
    }

    /** What the bottom bar says for materializeOwn's verdict: null keeps the line (OK: the chooser shows the progress
     *  from here), "" clears it (ERR-NOTARCHIVED: the package changed state since the row was painted, and the repaint
     *  shows what is true now), else the named cause (#140). Shared with the app page. */
    static String downloadOutcome(String label, String r) {
        if ("OK".equals(r)) return null;
        if ("ERR-NOTARCHIVED".equals(r)) return "";
        return "Couldn't download your copy of " + label + (r.isEmpty() ? "." : " — " + r);
    }

    /** Download (NWP-20261119-19, h49 #1, Q051): ask the chooser to materialise the session's own sealed copy. The
     *  chooser starts the same worker an unarchive tap starts, so the group brings its Play dependencies, the progress
     *  notification and the "Getting <app> ready…" screen take over, and the app opens when it is whole. It never asks
     *  for the catalog build. */
    private void downloadOwn(final String pkg, final String label, final Row row) {
        row.action.setVisibility(View.INVISIBLE);
        row.spin.setVisibility(View.VISIBLE);
        row.action.setEnabled(false);
        setStatus(NappsAction.downloadingStatus(label), true);
        new Thread(() -> {
            String reply;
            try { reply = store.materializeOwn(pkg); } catch (Throwable t) { reply = "ERR " + t.getClass().getSimpleName(); }
            final String r = reply == null ? "" : reply.trim();
            runOnUiThread(() -> {
                Row now = rows.get(pkg);
                if (now != null) paintAction(now);
                String s = downloadOutcome(label, r);
                if (s == null) setStatus(NappsAction.downloadingStatus(label));
                else setStatus(s);
            });
        }, "napps-download").start();
    }

    /** The row while its add is in flight: the bar and the figures in place of the badges, the button a spinner.
     *  p null: the add has started but the chooser has not reported it yet (an indeterminate bar, no figures). */
    private void showAdding(Row r, long[] p) {
        r.adding = true;
        r.action.setEnabled(false);
        r.action.setVisibility(View.INVISIBLE);
        r.spin.setVisibility(View.VISIBLE);
        r.badges.setVisibility(View.GONE);
        r.prog.setVisibility(View.VISIBLE);
        showFigures(r.bar, r.figures, p);
    }

    /** A bar and its figures from {got, total}: total unknown (or p null) is an indeterminate bar and no figures. */
    static void showFigures(ProgressBar bar, TextView figures, long[] p) {
        int pm = p == null ? -1 : NappsProgress.permille(p[0], p[1]);
        String t = p == null ? null : NappsProgress.text(p[0], p[1]);
        bar.setIndeterminate(pm < 0);
        if (pm >= 0) bar.setProgress(pm);
        figures.setText(t == null ? "" : t);
        figures.setVisibility(t == null ? View.GONE : View.VISIBLE);
    }

    /** A progress snapshot (pkg -> {got, total}) from the Watch: each row in it shows its add; a row whose add has
     *  ended is repainted from its state. The verdict's words come only from the request that started the add. */
    private void onProgress(java.util.Map<String, long[]> snap) {
        lastSnap = snap;
        for (Row r : rows.values()) {
            long[] p = snap.get(r.pkg);
            if (p != null) showAdding(r, p);
            else if (r.adding && !watch.isLocal(r.pkg)) paintAction(r);
        }
    }

    private void loadCatalogIcon(final ImageView iv, final String url) {
        Bitmap cached = iconCache.get(url);
        if (cached != null) { iv.setImageBitmap(cached); return; }
        if (url.startsWith("data:")) { // baked into the signed catalog -> decode locally, nothing leaves the phone
            Bitmap bmp = decodeDataUri(url);
            if (bmp != null) { iconCache.put(url, bmp); iv.setImageBitmap(bmp); }
            return;
        }
        iv.setTag(url); // rows are rebuilt on every render -> only apply if this view still wants this url
        new Thread(() -> {
            Bitmap bmp = null;
            try {
                byte[] raw = store.fetchIcon(url);
                if (raw != null && raw.length > 0) bmp = BitmapFactory.decodeByteArray(raw, 0, raw.length);
            } catch (Throwable ignore) {}
            if (bmp == null) return;
            final Bitmap out = bmp;
            iconCache.put(url, out);
            runOnUiThread(() -> {
                if (!isFinishing() && !isDestroyed() && url.equals(iv.getTag())) iv.setImageBitmap(out);
            });
        }, "napps-icon").start();
    }

    static Bitmap decodeDataUri(String url) {
        try {
            int comma = url.indexOf(',');
            if (comma < 0 || !url.substring(0, comma).contains("base64")) return null;
            byte[] bytes = android.util.Base64.decode(url.substring(comma + 1), android.util.Base64.DEFAULT);
            return BitmapFactory.decodeByteArray(bytes, 0, bytes.length);
        } catch (Throwable t) {
            return null;
        }
    }

    private int dp(int v) {
        return dp(this, v);
    }

    // ---- Drawing shared with AppDetailActivity. Every colour comes from a NappsLook. ----

    static int dp(Context c, int v) {
        return Math.round(v * c.getResources().getDisplayMetrics().density);
    }

    /** A rounded rectangle: the fill, and a stroke of strokePx when strokePx > 0. */
    static GradientDrawable round(int fill, int stroke, int strokePx, float radiusPx) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(fill);
        g.setCornerRadius(radiusPx);
        if (strokePx > 0) g.setStroke(strokePx, stroke);
        return g;
    }

    /** A rounded outline with no fill: Get's shape. */
    static GradientDrawable outline(int stroke, int strokePx, float radiusPx) {
        GradientDrawable g = new GradientDrawable();
        g.setCornerRadius(radiusPx);
        g.setStroke(strokePx, stroke);
        return g;
    }

    /** M's four button shapes: Get outlined, Download tonal, Update filled, Added plain "✓ Added". full: the app page's
     *  full-width button, filled for every state that acts. */
    static void styleAction(Context c, NappsLook p, TextView action, NappsAction.State st, boolean full) {
        float r = dp(c, full ? 12 : 16);
        if (st == NappsAction.State.ADDED) {
            action.setText("✓ " + NappsAction.label(st));
            action.setTextColor(p.muted);
            action.setBackground(full ? round(p.surface2, 0, 0, r) : null);
            return;
        }
        action.setText(NappsAction.label(st));
        if (full || st == NappsAction.State.UPDATE) {
            action.setTextColor(p.onAccent);
            action.setBackground(round(p.accent, 0, 0, r));
        } else if (st == NappsAction.State.DOWNLOAD) {
            action.setTextColor(p.accent);
            action.setBackground(round(p.surface2, 0, 0, r));
        } else {
            action.setTextColor(p.accent);
            action.setBackground(outline(p.accent, dp(c, 1), r));
        }
    }

    /** The badges, each its own pill on the surface2 fill: grey for the size and the source, accent for the grey
     *  line and "Curated by Nowhere", warn for a notice. */
    static void fillBadges(Context c, NappsLook p, ViewGroup into, java.util.List<NappsBadges.Badge> badges) {
        into.removeAllViews();
        for (NappsBadges.Badge b : badges) into.addView(badge(c, p, b));
    }

    static TextView badge(Context c, NappsLook p, NappsBadges.Badge b) {
        TextView t = new TextView(c);
        t.setText(b.text);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
        t.setTextColor(b.kind == NappsBadges.Kind.ACCENT ? p.accent : b.kind == NappsBadges.Kind.WARN ? p.warn : p.muted);
        t.setBackground(round(p.surface2, 0, 0, dp(c, 8)));
        t.setPadding(dp(c, 7), dp(c, 2), dp(c, 7), dp(c, 2));
        return t;
    }

    /** A thin determinate bar on the line colour, max 1000 (permille). */
    static ProgressBar progressBar(Context c, NappsLook p) {
        ProgressBar b = new ProgressBar(c, null, android.R.attr.progressBarStyleHorizontal);
        b.setMax(1000);
        b.setProgressTintList(ColorStateList.valueOf(p.accent));
        b.setProgressBackgroundTintList(ColorStateList.valueOf(p.line));
        b.setIndeterminateTintList(ColorStateList.valueOf(p.accent));
        return b;
    }

    static ProgressBar meterBar(Context c, NappsLook p) {
        return progressBar(c, p);
    }

    static ProgressBar spinner(Context c, NappsLook p) {
        ProgressBar s = new ProgressBar(c, null, android.R.attr.progressBarStyleSmall);
        s.setIndeterminate(true);
        s.setIndeterminateTintList(ColorStateList.valueOf(p.accent));
        return s;
    }

    /** The bottom bar: child 0 the spinner, child 1 the line. Hidden until a line is set. */
    static LinearLayout statusBar(Context c, NappsLook p) {
        LinearLayout sb = new LinearLayout(c);
        sb.setOrientation(LinearLayout.HORIZONTAL);
        sb.setGravity(Gravity.CENTER_VERTICAL);
        GradientDrawable bg = round(p.surface, p.line, 1, 0);
        sb.setBackground(bg);
        sb.setPadding(dp(c, 18), dp(c, 12), dp(c, 18), dp(c, 14));
        ProgressBar spin = spinner(c, p);
        spin.setVisibility(View.GONE);
        LinearLayout.LayoutParams sp = new LinearLayout.LayoutParams(dp(c, 18), dp(c, 18));
        sp.rightMargin = dp(c, 10);
        sb.addView(spin, sp);
        TextView t = new TextView(c);
        t.setTextColor(p.ink);
        t.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        sb.addView(t, new LinearLayout.LayoutParams(0, WRAP, 1f));
        sb.setVisibility(View.GONE);
        return sb;
    }

    /** The four-dot brand mark (DIA-20260816-20), drawn in the accent: the nav mark's geometry, viewBox 0 0 20 20
     *  (10,14.6 r3 | 5.4,8.4 r2 | 14.3,7.6 r2.2 | 10,4 r1.4), as ic_napps_fg.xml draws it. */
    static final class Mark extends View {
        private static final float[][] DOTS = {{10f, 14.6f, 3f}, {5.4f, 8.4f, 2f}, {14.3f, 7.6f, 2.2f}, {10f, 4f, 1.4f}};
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);

        Mark(Context c, NappsLook p) {
            super(c);
            paint.setColor(p.accent);
        }

        @Override protected void onDraw(Canvas cv) {
            float s = Math.min(getWidth(), getHeight()) / 20f;
            for (float[] d : DOTS) cv.drawCircle(d[0] * s, d[1] * s, d[2] * s, paint);
        }
    }

    /** A row of badges that wraps to the next line when it runs out of width. */
    static final class Flow extends ViewGroup {
        private final int gap;

        Flow(Context c, int gapPx) {
            super(c);
            gap = gapPx;
        }

        @Override protected void onMeasure(int wSpec, int hSpec) {
            int max = MeasureSpec.getSize(wSpec);
            boolean bounded = MeasureSpec.getMode(wSpec) != MeasureSpec.UNSPECIFIED;
            int x = 0, y = 0, lineH = 0, widest = 0;
            for (int i = 0; i < getChildCount(); i++) {
                View v = getChildAt(i);
                if (v.getVisibility() == GONE) continue;
                v.measure(MeasureSpec.makeMeasureSpec(bounded ? max : 0, bounded ? MeasureSpec.AT_MOST : MeasureSpec.UNSPECIFIED),
                        MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED));
                int w = v.getMeasuredWidth(), h = v.getMeasuredHeight();
                if (bounded && x > 0 && x + w > max) { x = 0; y += lineH + gap; lineH = 0; }
                x += w + gap;
                lineH = Math.max(lineH, h);
                widest = Math.max(widest, x - gap);
            }
            setMeasuredDimension(bounded ? max : widest, y + lineH);
        }

        @Override protected void onLayout(boolean changed, int l, int t, int r, int b) {
            int max = r - l, x = 0, y = 0, lineH = 0;
            for (int i = 0; i < getChildCount(); i++) {
                View v = getChildAt(i);
                if (v.getVisibility() == GONE) continue;
                int w = v.getMeasuredWidth(), h = v.getMeasuredHeight();
                if (x > 0 && x + w > max) { x = 0; y += lineH + gap; lineH = 0; }
                v.layout(x, y, x + w, y + h);
                x += w + gap;
                lineH = Math.max(lineH, h);
            }
        }
    }

    /**
     * NWP-20261209-06: the add's progress from the chooser (INowhereStore.getAddsInFlight / getAddProgress), read on
     * its own thread, so a blocking getApp cannot hold it up. It reads once when a screen resumes or binds (reopening
     * nApps mid-add shows the add again), then about once a second while an add is in flight or this screen started
     * one that has not answered yet, and only while the screen is resumed. pause() and close() stop it; a generation
     * number drops the answer of a read that an older resume, pause or restart started. An older chooser without the
     * two methods throws or answers "": no progress, and the screen is as before. Everything but the read itself runs
     * on the main thread.
     */
    static final class Watch {
        interface Sink { void onSnapshot(java.util.Map<String, long[]> snap); }

        private final Sink sink;
        private final android.os.Handler ui = new android.os.Handler(android.os.Looper.getMainLooper());
        private final java.util.concurrent.ExecutorService reader =
                java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
                    Thread t = new Thread(r, "napps-progress");
                    t.setDaemon(true);
                    return t;
                });
        private final java.util.Set<String> local = new java.util.HashSet<>();
        private INowhereStore store;
        private boolean resumed, closed;
        private int gen;

        Watch(Sink sink) {
            this.sink = sink;
        }

        void store(INowhereStore s) { store = s; restart(); }
        void resume() { resumed = true; restart(); }
        void pause() { resumed = false; gen++; ui.removeCallbacksAndMessages(null); }
        void close() { closed = true; pause(); reader.shutdownNow(); }
        /** This screen started an add of pkg: keep reading until its verdict, even before the chooser reports it. */
        void localStart(String pkg) { local.add(pkg); restart(); }
        void localEnd(String pkg) { local.remove(pkg); restart(); }
        boolean isLocal(String pkg) { return local.contains(pkg); }

        private void restart() {
            gen++;
            ui.removeCallbacksAndMessages(null);
            poll(gen);
        }

        private void poll(final int g) {
            final INowhereStore s = store;
            if (closed || !resumed || s == null || g != gen) return;
            try {
                reader.execute(() -> {
                    final java.util.Map<String, long[]> snap = read(s);
                    ui.post(() -> {
                        if (closed || !resumed || g != gen) return;
                        sink.onSnapshot(snap);
                        if (!snap.isEmpty() || !local.isEmpty()) ui.postDelayed(() -> poll(g), 1000);
                    });
                });
            } catch (java.util.concurrent.RejectedExecutionException ignore) {
                // closed
            }
        }

        static java.util.Map<String, long[]> read(INowhereStore s) {
            java.util.Map<String, long[]> m = new java.util.LinkedHashMap<>();
            try {
                for (String p : NappsProgress.inFlight(s.getAddsInFlight())) {
                    long[] v = NappsProgress.parse(s.getAddProgress(p));
                    if (v != null) m.put(p, v); // "" = the add ended between the two reads
                }
            } catch (Throwable t) {
                m.clear(); // an older chooser, or the binder died: no progress, never a guess
            }
            return m;
        }
    }
}
