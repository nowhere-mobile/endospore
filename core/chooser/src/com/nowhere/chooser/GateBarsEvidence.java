package com.nowhere.chooser;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * NWP-20261217-22: what a GATE issue report carries for the backlog row "The gate's status bar can lose every icon
 * but the battery (no clock, Wi-Fi or signal), apparently after the Wi-Fi changes: seen on husky, while lynx on the
 * same code showed them all". Chester's lead (2026-11-22): "the gate icons disappearing after changing wifi". The cause
 * is not found; this is evidence only and changes no status-bar behaviour.
 *
 * What it records, for the life of the gate process:
 *   - each StatusBarManager.disable the gate makes (showSwitchCover, lockGate): the last mask that went through, and
 *     how many calls threw (a throw keeps the last good mask);
 *   - the device-owner setStatusBarDisabled policy call in lockGate: ok, err, or never;
 *   - the time of the latest of those calls, written as an age in whole seconds;
 *   - how many times the Wi-Fi state (WifiManager.EXTRA_WIFI_STATE) changed. The sticky broadcast that registration
 *     delivers sets the baseline and is not counted; a repeated state is not counted;
 *   - at report time, ActivityManager.getLockTaskModeState (0, 1, 2), or "unread".
 *
 * Gate scope (Q121): integers and fixed tokens only. No SSID, no package, no user id, no wall-clock instant: every
 * time is SystemClock.elapsedRealtime, held here and written only as an age. Nothing here logs or writes a file.
 * Every value is a String (the daemon decodes the report's status as map[string]string) and every key is always
 * written: a missing key means an older chooser.
 *
 * {@link Core} is the decision and formatting part, java.lang/java.util only, so a host javac suite runs it
 * (core/vendor-common/bin/test-gate-bars-evidence-java.sh). The rest adapts Android to it.
 */
final class GateBarsEvidence {
    private GateBarsEvidence() {}

    static final String[] KEYS = {
        "gate_sb_disable", "gate_sb_disable_err", "gate_sb_policy", "gate_sb_set_age_s",
        "gate_lock_task", "gate_wifi_changes", "gate_wifi_count_age_s",
    };

    /** The counters and their formatting. Pure: callers pass every time in, as SystemClock.elapsedRealtime ms. */
    static final class Core {
        private boolean haveMask;
        private int mask;
        private int disableErr;
        private String policy = "never";
        private boolean haveSet;
        private long setAtMs;
        private boolean haveWifi;
        private int lastWifi;
        private int wifiChanges;
        private boolean counting;
        private long countFromMs;

        /** One StatusBarManager.disable call: the mask it passed, or a throw (which keeps the last good mask). */
        synchronized void disable(int m, boolean threw, long nowMs) {
            if (threw) {
                disableErr++;
            } else {
                haveMask = true;
                mask = m;
            }
            haveSet = true;
            setAtMs = nowMs;
        }

        /** One setStatusBarDisabled call. */
        synchronized void policy(boolean threw, long nowMs) {
            policy = threw ? "err" : "ok";
            haveSet = true;
            setAtMs = nowMs;
        }

        /** Counting begins at the first call, so a repeated registration keeps the first start. */
        synchronized void startCounting(long nowMs) {
            if (counting) return;
            counting = true;
            countFromMs = nowMs;
        }

        /** One WIFI_STATE_CHANGED broadcast. The first state and the initial sticky one set the baseline uncounted. */
        synchronized void wifiState(int state, boolean initialSticky, long nowMs) {
            startCounting(nowMs);
            if (initialSticky || !haveWifi) {
                haveWifi = true;
                lastWifi = state;
                return;
            }
            if (state == lastWifi) return;
            lastWifi = state;
            wifiChanges++;
        }

        /** The seven keys, in order, every value one of: a decimal integer, "-", ok, err, never, unread. */
        synchronized LinkedHashMap<String, String> snapshot(long nowMs, String lockTask) {
            LinkedHashMap<String, String> m = new LinkedHashMap<>();
            m.put("gate_sb_disable", haveMask ? Integer.toString(mask) : "-");
            m.put("gate_sb_disable_err", Integer.toString(disableErr));
            m.put("gate_sb_policy", policy);
            m.put("gate_sb_set_age_s", haveSet ? ageS(nowMs, setAtMs) : "-");
            m.put("gate_lock_task", lockToken(lockTask));
            m.put("gate_wifi_changes", Integer.toString(wifiChanges));
            m.put("gate_wifi_count_age_s", counting ? ageS(nowMs, countFromMs) : "-");
            return m;
        }

        /** Whole seconds from thenMs to nowMs, never negative. */
        static String ageS(long nowMs, long thenMs) {
            long d = nowMs - thenMs;
            return Long.toString(d < 0 ? 0 : d / 1000L);
        }

        /** "0", "1" or "2" for a LOCK_TASK_MODE_* value; anything else is "unread". */
        static String lockToken(int state) {
            return state >= 0 && state <= 2 ? Integer.toString(state) : "unread";
        }

        /** A token as lockToken gives it, else "unread". */
        static String lockToken(String token) {
            return "0".equals(token) || "1".equals(token) || "2".equals(token) ? token : "unread";
        }
    }

    private static final Core PROC = new Core();
    private static android.content.BroadcastReceiver sWifiRx;

    static void noteDisable(int mask, boolean threw, long nowMs) {
        PROC.disable(mask, threw, nowMs);
    }

    static void notePolicy(boolean threw, long nowMs) {
        PROC.policy(threw, nowMs);
    }

    static void noteWifiState(int state, boolean initialSticky, long nowMs) {
        PROC.wifiState(state, initialSticky, nowMs);
    }

    /** Once per process, on the application context, so an Activity recreate adds no second receiver. Never throws;
     *  a failed registration leaves gate_wifi_changes at 0 and changes nothing else. */
    static void register(android.content.Context ctx) {
        try {
            synchronized (GateBarsEvidence.class) {
                if (sWifiRx != null) return;
                android.content.Context app = ctx.getApplicationContext();
                if (app == null) app = ctx;
                PROC.startCounting(android.os.SystemClock.elapsedRealtime());
                android.content.BroadcastReceiver rx = new android.content.BroadcastReceiver() {
                    @Override
                    public void onReceive(android.content.Context c, android.content.Intent i) {
                        if (i == null || !android.net.wifi.WifiManager.WIFI_STATE_CHANGED_ACTION.equals(i.getAction())) {
                            return;
                        }
                        noteWifiState(i.getIntExtra(android.net.wifi.WifiManager.EXTRA_WIFI_STATE,
                                        android.net.wifi.WifiManager.WIFI_STATE_UNKNOWN),
                                isInitialStickyBroadcast(), android.os.SystemClock.elapsedRealtime());
                    }
                };
                android.content.IntentFilter f =
                        new android.content.IntentFilter(android.net.wifi.WifiManager.WIFI_STATE_CHANGED_ACTION);
                if (android.os.Build.VERSION.SDK_INT >= 33) {
                    app.registerReceiver(rx, f, android.content.Context.RECEIVER_NOT_EXPORTED);
                } else {
                    app.registerReceiver(rx, f);
                }
                sWifiRx = rx;
            }
        } catch (Throwable ignore) {
        }
    }

    /** Writes every key, always. Never throws. */
    static void put(android.content.Context ctx, org.json.JSONObject st) {
        String lock = "unread";
        try {
            android.app.ActivityManager am =
                    (android.app.ActivityManager) ctx.getSystemService(android.content.Context.ACTIVITY_SERVICE);
            if (am != null) lock = Core.lockToken(am.getLockTaskModeState());
        } catch (Throwable ignore) {
        }
        LinkedHashMap<String, String> m = PROC.snapshot(android.os.SystemClock.elapsedRealtime(), lock);
        for (Map.Entry<String, String> e : m.entrySet()) {
            try { st.put(e.getKey(), e.getValue()); } catch (Throwable ignore) {}
        }
    }
}
