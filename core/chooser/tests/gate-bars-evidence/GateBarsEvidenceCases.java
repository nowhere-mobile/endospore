package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** NWP-20261217-22: the evidence a gate issue report carries for the backlog row "The gate's status bar can lose every
 *  icon but the battery (no clock, Wi-Fi or signal), apparently after the Wi-Fi changes: seen on husky, while lynx on
 *  the same code showed them all". Runs the REAL GateBarsEvidence.java, compiled against host stubs of the few Android
 *  classes it touches (C1-C11, executed), then pins its call sites in ChooserActivity (P1-P7) and its scope (P8), on
 *  source with its comments stripped. args: <chooser java dir>. Exits 1 on any failed case or pin. */
public final class GateBarsEvidenceCases {
    private static int fails = 0;

    static final Pattern VALUE = Pattern.compile("^(-?[0-9]+|-|ok|err|never|unread)$");
    /** EXPAND | RECENT | HOME | BACK, as android.app.StatusBarManager defines them. */
    static final int GATE_MASK = 0x00010000 | 0x01000000 | 0x00200000 | 0x00400000;
    /** A clock far from zero, so an instant written in place of an age cannot look like a small age. */
    static final long T0 = 9_000_000_000_123L;

    private static void ok(boolean cond, String what) {
        if (cond) {
            System.out.println("  ok    " + what);
        } else {
            System.out.println("  FAIL  " + what);
            fails++;
        }
    }

    private static void eq(String what, Object got, Object want) {
        boolean same = String.valueOf(want).equals(String.valueOf(got));
        ok(same, what + (same ? "" : ": got [" + got + "], want [" + want + "]"));
    }

    /** Every key in KEYS order, nothing else, every value a String matching VALUE. "" when so, else what is wrong. */
    static String shape(Map<String, ?> m) {
        List<String> keys = new ArrayList<>(m.keySet());
        List<String> want = java.util.Arrays.asList(GateBarsEvidence.KEYS);
        if (want.size() != 7) return "KEYS holds " + want.size() + " keys, want 7";
        if (!keys.equals(want)) return "keys " + keys + ", want " + want;
        for (Map.Entry<String, ?> e : m.entrySet()) {
            if (!(e.getValue() instanceof String)) return e.getKey() + " is not a String";
            if (!VALUE.matcher((String) e.getValue()).matches()) return e.getKey() + "=[" + e.getValue() + "]";
        }
        return "";
    }

    static void deliver(android.content.BroadcastReceiver rx, String action, int state, boolean sticky) {
        android.content.Intent i = new android.content.Intent(action);
        if (state >= 0) i.putExtra(android.net.wifi.WifiManager.EXTRA_WIFI_STATE, state);
        rx.stubSticky = sticky;
        rx.onReceive(null, i);
        rx.stubSticky = false;
    }

    static void wifi(android.content.BroadcastReceiver rx, int state, boolean sticky) {
        deliver(rx, android.net.wifi.WifiManager.WIFI_STATE_CHANGED_ACTION, state, sticky);
    }

    // ---- executed cases ---------------------------------------------------------------------------------------

    static void cases() {
        final int OFF = 1, ON = 3, ENABLING = 2;

        System.out.println("C1 the initial sticky broadcast sets the baseline and is not counted");
        GateBarsEvidence.Core a = new GateBarsEvidence.Core();
        a.wifiState(ON, true, T0);
        eq("C1 sticky first: gate_wifi_changes", a.snapshot(T0, "1").get("gate_wifi_changes"), "0");
        GateBarsEvidence.Core a2 = new GateBarsEvidence.Core();
        a2.wifiState(ON, false, T0);
        a2.wifiState(OFF, true, T0 + 1);
        a2.wifiState(OFF, false, T0 + 2);
        eq("C1 a sticky after a baseline: gate_wifi_changes", a2.snapshot(T0 + 3, "1").get("gate_wifi_changes"), "0");

        System.out.println("C2 off -> on -> off counts 2");
        GateBarsEvidence.Core b = new GateBarsEvidence.Core();
        b.wifiState(OFF, true, T0);
        b.wifiState(ON, false, T0 + 1000);
        b.wifiState(OFF, false, T0 + 2000);
        eq("C2 gate_wifi_changes", b.snapshot(T0 + 3000, "1").get("gate_wifi_changes"), "2");
        b.wifiState(ENABLING, false, T0 + 4000);
        eq("C2 one more distinct state: gate_wifi_changes", b.snapshot(T0 + 5000, "1").get("gate_wifi_changes"), "3");

        System.out.println("C3 a repeated state counts 0");
        GateBarsEvidence.Core c = new GateBarsEvidence.Core();
        c.wifiState(ON, true, T0);
        c.wifiState(ON, false, T0 + 1);
        c.wifiState(ON, false, T0 + 2);
        eq("C3 on, on, on: gate_wifi_changes", c.snapshot(T0 + 3, "1").get("gate_wifi_changes"), "0");
        c.wifiState(OFF, false, T0 + 4);
        c.wifiState(OFF, false, T0 + 5);
        eq("C3 then off, off: gate_wifi_changes", c.snapshot(T0 + 6, "1").get("gate_wifi_changes"), "1");

        System.out.println("C4 a disable throw counts and keeps the last mask");
        GateBarsEvidence.Core d = new GateBarsEvidence.Core();
        d.disable(GATE_MASK, false, T0);
        d.disable(0, true, T0 + 10_000);
        LinkedHashMap<String, String> sd = d.snapshot(T0 + 12_000, "1");
        eq("C4 gate_sb_disable", sd.get("gate_sb_disable"), Integer.toString(GATE_MASK));
        eq("C4 gate_sb_disable_err", sd.get("gate_sb_disable_err"), "1");
        eq("C4 the throw is the last call: gate_sb_set_age_s", sd.get("gate_sb_set_age_s"), "2");
        d.disable(0, false, T0 + 13_000);
        eq("C4 DISABLE_NONE then: gate_sb_disable", d.snapshot(T0 + 13_000, "1").get("gate_sb_disable"), "0");
        GateBarsEvidence.Core d2 = new GateBarsEvidence.Core();
        d2.disable(GATE_MASK, true, T0);
        eq("C4 a throw before any mask: gate_sb_disable", d2.snapshot(T0, "1").get("gate_sb_disable"), "-");

        System.out.println("C5 never set writes - and never");
        LinkedHashMap<String, String> se = new GateBarsEvidence.Core().snapshot(T0, "unread");
        eq("C5 gate_sb_disable", se.get("gate_sb_disable"), "-");
        eq("C5 gate_sb_disable_err", se.get("gate_sb_disable_err"), "0");
        eq("C5 gate_sb_policy", se.get("gate_sb_policy"), "never");
        eq("C5 gate_sb_set_age_s", se.get("gate_sb_set_age_s"), "-");
        eq("C5 gate_wifi_changes", se.get("gate_wifi_changes"), "0");
        eq("C5 gate_wifi_count_age_s", se.get("gate_wifi_count_age_s"), "-");

        System.out.println("C6 every key is present, in order, and every value is a fixed token or an integer");
        eq("C6 a fresh snapshot", shape(se), "");
        eq("C6 a used snapshot", shape(sd), "");
        eq("C6 a snapshot with a bad lock token", shape(new GateBarsEvidence.Core().snapshot(T0, "LOCKED")), "");

        System.out.println("C7 ages are whole seconds since the call, never the elapsedRealtime instant");
        GateBarsEvidence.Core g = new GateBarsEvidence.Core();
        g.startCounting(T0);
        g.policy(false, T0 + 1_000);
        LinkedHashMap<String, String> sg = g.snapshot(T0 + 6_500, "1");
        eq("C7 gate_sb_set_age_s", sg.get("gate_sb_set_age_s"), "5");
        eq("C7 gate_wifi_count_age_s", sg.get("gate_wifi_count_age_s"), "6");
        GateBarsEvidence.Core g0 = new GateBarsEvidence.Core();
        g0.disable(GATE_MASK, false, 0L);
        g0.startCounting(0L);
        LinkedHashMap<String, String> sg0 = g0.snapshot(7_000L, "1");
        eq("C7 a call at elapsed 0 is still a call: gate_sb_set_age_s", sg0.get("gate_sb_set_age_s"), "7");
        eq("C7 counting from elapsed 0: gate_wifi_count_age_s", sg0.get("gate_wifi_count_age_s"), "7");
        g0.startCounting(5_000L);
        eq("C7 a second start keeps the first: gate_wifi_count_age_s",
                g0.snapshot(7_000L, "1").get("gate_wifi_count_age_s"), "7");

        System.out.println("C9 the policy call writes ok or err");
        GateBarsEvidence.Core p = new GateBarsEvidence.Core();
        p.policy(false, T0);
        eq("C9 ok", p.snapshot(T0, "1").get("gate_sb_policy"), "ok");
        p.policy(true, T0);
        eq("C9 err", p.snapshot(T0, "1").get("gate_sb_policy"), "err");
        eq("C9 a policy call leaves gate_sb_disable unset", p.snapshot(T0, "1").get("gate_sb_disable"), "-");
    }

    /** The process-wide path: register, the receiver, the note* entry points and put(), in one order. */
    static void process() {
        System.out.println("C10 one receiver per process, on the application context, for WIFI_STATE_CHANGED only");
        android.os.SystemClock.now = T0;
        android.content.Context app = new android.content.Context();
        android.content.Context act = new android.content.Context();
        act.app = app;
        GateBarsEvidence.register(act);
        android.os.SystemClock.now = T0 + 30_000;
        GateBarsEvidence.register(act);
        eq("C10 receivers registered on the application context", app.receivers.size(), 1);
        eq("C10 receivers registered on the activity", act.receivers.size(), 0);
        eq("C10 the action", app.actions.isEmpty() ? "" : app.actions.get(0),
                android.net.wifi.WifiManager.WIFI_STATE_CHANGED_ACTION);
        eq("C10 the flag on SDK 34", app.flags.isEmpty() ? "" : app.flags.get(0),
                android.content.Context.RECEIVER_NOT_EXPORTED);
        if (app.receivers.isEmpty()) return;
        android.content.BroadcastReceiver rx = app.receivers.get(0);

        System.out.println("C11 the receiver: the sticky state is the baseline, then each distinct state counts");
        wifi(rx, 1, true);
        android.app.ActivityManager am = new android.app.ActivityManager();
        act.activity = am;
        am.state = 2;
        org.json.JSONObject st = new org.json.JSONObject();
        GateBarsEvidence.put(act, st);
        eq("C1 the receiver's sticky broadcast: gate_wifi_changes", st.map.get("gate_wifi_changes"), "0");
        wifi(rx, 3, false);
        wifi(rx, 3, false);
        deliver(rx, "android.net.wifi.STATE_CHANGE", 1, false);
        wifi(rx, 1, false);
        GateBarsEvidence.noteDisable(GATE_MASK, false, T0 + 40_000);
        GateBarsEvidence.notePolicy(false, T0 + 41_000);
        GateBarsEvidence.noteDisable(0, true, T0 + 42_000);
        android.os.SystemClock.now = T0 + 45_000;
        st = new org.json.JSONObject();
        GateBarsEvidence.put(act, st);
        eq("C11 off, on, on, (other action), off: gate_wifi_changes", st.map.get("gate_wifi_changes"), "2");
        eq("C11 gate_sb_disable", st.map.get("gate_sb_disable"), Integer.toString(GATE_MASK));
        eq("C11 gate_sb_disable_err", st.map.get("gate_sb_disable_err"), "1");
        eq("C11 gate_sb_policy", st.map.get("gate_sb_policy"), "ok");
        eq("C11 gate_sb_set_age_s", st.map.get("gate_sb_set_age_s"), "3");
        eq("C11 counting began at the first register: gate_wifi_count_age_s", st.map.get("gate_wifi_count_age_s"), "45");
        eq("C6 put writes every key", shape(st.map), "");

        System.out.println("C8 gate_lock_task is read at report time: 0, 1, 2, else unread");
        int[] states = {0, 1, 2, 7, -1};
        String[] want = {"0", "1", "2", "unread", "unread"};
        for (int k = 0; k < states.length; k++) {
            am.state = states[k];
            st = new org.json.JSONObject();
            GateBarsEvidence.put(act, st);
            eq("C8 state " + states[k], st.map.get("gate_lock_task"), want[k]);
            eq("C6 put writes every key, state " + states[k], shape(st.map), "");
        }
        am.broken = true;
        st = new org.json.JSONObject();
        GateBarsEvidence.put(act, st);
        eq("C8 a read that throws", st.map.get("gate_lock_task"), "unread");
        eq("C6 put writes every key when the read throws", shape(st.map), "");
        act.activity = null;
        st = new org.json.JSONObject();
        GateBarsEvidence.put(act, st);
        eq("C8 no ActivityManager", st.map.get("gate_lock_task"), "unread");
        eq("C6 put writes every key with no ActivityManager", shape(st.map), "");
    }

    // ---- source pins ------------------------------------------------------------------------------------------

    /** src with its // and block comments removed; string and char literals are kept as they are. */
    static String strip(String src) {
        StringBuilder b = new StringBuilder();
        int n = src.length();
        for (int i = 0; i < n; i++) {
            char c = src.charAt(i);
            if (c == '"' || c == '\'') {
                int j = i + 1;
                while (j < n && src.charAt(j) != c) { if (src.charAt(j) == '\\') j++; j++; }
                b.append(src, i, Math.min(j + 1, n));
                i = j;
            } else if (c == '/' && i + 1 < n && src.charAt(i + 1) == '/') {
                while (i < n && src.charAt(i) != '\n') i++;
                b.append('\n');
            } else if (c == '/' && i + 1 < n && src.charAt(i + 1) == '*') {
                int j = src.indexOf("*/", i + 2);
                i = j < 0 ? n : j + 1;
                b.append(' ');
            } else {
                b.append(c);
            }
        }
        return b.toString();
    }

    /** From the first '{' at or after from to its closing brace; "" when unbalanced. */
    static String block(String src, int from) {
        int depth = 0;
        for (int j = src.indexOf('{', from); j >= 0 && j < src.length(); j++) {
            char c = src.charAt(j);
            if (c == '{') depth++;
            if (c == '}' && --depth == 0) return src.substring(from, j + 1);
        }
        return "";
    }

    /** The body of the method whose signature contains sig, through its closing brace; "" when absent. */
    static String body(String src, String sig) {
        int i = src.indexOf(sig);
        return i < 0 ? "" : block(src, i);
    }

    static String ws(String s) { return s.replaceAll("\\s+", " "); }

    static int count(String s, String sub) {
        int n = 0;
        for (int i = s.indexOf(sub); i >= 0; i = s.indexOf(sub, i + 1)) n++;
        return n;
    }

    static final String NOW = "android\\.os\\.SystemClock\\.elapsedRealtime\\(\\)";

    /** The catch block that ends the try holding position at; "" when none follows before the next try. */
    static String catchAfter(String src, int at) {
        int c = src.indexOf("catch (", at);
        int t = src.indexOf("try {", at);
        if (c < 0 || (t >= 0 && t < c)) return "";
        return block(src, c);
    }

    static void pins(String dir) throws Exception {
        String ca = strip(new String(Files.readAllBytes(Paths.get(dir, "ChooserActivity.java")), StandardCharsets.UTF_8));
        String gb = strip(new String(Files.readAllBytes(Paths.get(dir, "GateBarsEvidence.java")), StandardCharsets.UTF_8));

        System.out.println("P1 every StatusBarManager.disable in ChooserActivity is noted with its own mask, in its try");
        Matcher sites = Pattern.compile("\\b(\\w+)\\.disable\\(").matcher(ca);
        int n = 0;
        Pattern noted = Pattern.compile("\\Asb\\.disable\\((\\w+)\\);\\s*GateBarsEvidence\\.noteDisable\\(\\1, false, "
                + NOW + "\\);");
        while (sites.find()) {
            n++;
            String at = ca.substring(sites.start());
            ok(noted.matcher(at).find(), "P1 disable site " + n + " is followed by noteDisable(<its mask>, false, now)");
            String cb = catchAfter(ca, sites.start());
            ok(Pattern.compile("GateBarsEvidence\\.noteDisable\\(0, true, " + NOW + "\\);").matcher(cb).find(),
                    "P2 disable site " + n + "'s catch notes the throw");
        }
        ok(n == 2, "P1 two disable sites, found " + n);
        ok(body(ca, "void showSwitchCover(").contains("sb.disable(sbMask);"), "P1 showSwitchCover holds a disable site");
        ok(body(ca, "void lockGate(boolean lock)").contains("sb.disable(sbMask);"), "P1 lockGate holds a disable site");

        System.out.println("P3 setStatusBarDisabled is noted in its try, and its catch notes the throw");
        int sp = ca.indexOf("dpm.setStatusBarDisabled(");
        ok(sp >= 0 && Pattern.compile("\\Adpm\\.setStatusBarDisabled\\([^;]*\\);\\s*GateBarsEvidence\\.notePolicy\\(false, "
                + NOW + "\\);").matcher(ca.substring(Math.max(sp, 0))).find(), "P3 notePolicy(false, now) follows the call");
        ok(sp >= 0 && Pattern.compile("GateBarsEvidence\\.notePolicy\\(true, " + NOW + "\\);")
                .matcher(catchAfter(ca, Math.max(sp, 0))).find(), "P3 its catch notes notePolicy(true, now)");

        System.out.println("P4 gateReportJson writes the keys");
        ok(body(ca, "private String gateReportJson(").contains("GateBarsEvidence.put(this, st);"),
                "P4 gateReportJson calls GateBarsEvidence.put(this, st)");

        System.out.println("P5 onCreate registers the receiver, once in the file");
        ok(body(ca, "protected void onCreate(Bundle b)").contains("GateBarsEvidence.register(this);"),
                "P5 onCreate calls GateBarsEvidence.register(this)");
        eq("P5 register calls in ChooserActivity", count(ca, "GateBarsEvidence.register("), 1);

        System.out.println("P6 the masks and the policy-before-startLockTask order are as before");
        String full = "android.app.StatusBarManager.DISABLE_EXPAND | android.app.StatusBarManager.DISABLE_RECENT"
                + " | android.app.StatusBarManager.DISABLE_HOME | android.app.StatusBarManager.DISABLE_BACK";
        ok(ws(body(ca, "void showSwitchCover(")).contains("final int sbMask = " + full + ";"),
                "P6 showSwitchCover's mask is EXPAND|RECENT|HOME|BACK");
        String lg = ws(body(ca, "void lockGate(boolean lock)"));
        ok(lg.contains("final int sbMask = lock ? (" + full + ") : android.app.StatusBarManager.DISABLE_NONE;"),
                "P6 lockGate's mask is lock ? EXPAND|RECENT|HOME|BACK : DISABLE_NONE");
        int pol = lg.indexOf("dpm.setStatusBarDisabled("), slt = lg.indexOf("startLockTask();");
        ok(pol >= 0 && slt > pol, "P6 setStatusBarDisabled precedes startLockTask in lockGate");

        System.out.println("P7 the receiver: guarded, application context, the action, the extra, the sticky flag");
        String reg = body(gb, "static void register(android.content.Context ctx)");
        ok(reg.contains("if (sWifiRx != null) return;"), "P7 register is guarded by sWifiRx");
        ok(reg.contains("ctx.getApplicationContext()"), "P7 register uses the application context");
        ok(reg.contains("isInitialStickyBroadcast()"), "P7 the receiver passes isInitialStickyBroadcast()");
        ok(reg.contains("android.net.wifi.WifiManager.EXTRA_WIFI_STATE"), "P7 the receiver reads EXTRA_WIFI_STATE only");
        ok(reg.contains("android.content.Context.RECEIVER_NOT_EXPORTED"), "P7 RECEIVER_NOT_EXPORTED on API 33+");

        System.out.println("P8 scope: Core is java.lang/java.util only, and nothing logs, writes or reads a name");
        String core = body(gb, "static final class Core");
        ok(!core.isEmpty(), "P8 Core found");
        ok(!core.contains("android.") && !core.contains("org.json"), "P8 Core names no Android or JSON type");
        for (String bad : new String[] {"Log.", "currentTimeMillis", "java.util.Date", "getSSID", "WifiInfo",
                "getPackageName", "myUserId", "FileOutputStream", "getConnectionInfo"}) {
            ok(!gb.contains(bad), "P8 GateBarsEvidence holds no " + bad);
        }
    }

    public static void main(String[] args) throws Exception {
        cases();
        process();
        pins(args[0]);
        if (fails > 0) {
            System.out.println("GateBarsEvidenceCases: " + fails + " FAILED");
            System.exit(1);
        }
        System.out.println("GateBarsEvidenceCases: all passed");
    }
}
