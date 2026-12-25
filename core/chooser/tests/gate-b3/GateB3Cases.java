package com.nowhere.chooser;

import java.util.Arrays;
import java.util.List;
import java.util.Locale;

/**
 * NWP-20261211-10: the B3 gate's pure pieces (docs/product-decisions.md 2026-11-20): GateClock's formats, the Trouble
 * sheet's model, the thirteen B3 palette roles and their contrast, and GateFonts' choice and fallback. NWP-20261224-07
 * adds GateShade (the gate shade's words, swipe, mayOpen, brightness conversion and time; NWP-20270101-05 makes the
 * conversion SystemUI's gamma curve); NWP-20261225-14 its Wi-Fi and Airplane mode tiles (wifiSub, wifiSettled,
 * airplaneSub, with GateWifiName and GateAirplane); NWP-20270101-18
 * GateFit (when the gate's two-item rows stack); NWP-20270106-07 GateClock.sizes (the clock block scaled to the
 * screen's width). Compiled by core/vendor-common/bin/test-gate-b3-java.sh with the
 * Android stubs beside this file. Each failing case prints "--- FAIL <name>"; the suite's mutants name the case that
 * convicts them.
 */
public final class GateB3Cases {
    private static int failed;

    private static void check(String name, boolean ok, String detail) {
        if (ok) System.out.println("  ok    " + name);
        else { failed++; System.out.println("--- FAIL " + name + ": " + detail); }
    }

    private static double lin(int c8) {
        double c = c8 / 255.0;
        return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
    }

    private static double luminance(int c) {
        return 0.2126 * lin((c >> 16) & 0xFF) + 0.7152 * lin((c >> 8) & 0xFF) + 0.0722 * lin(c & 0xFF);
    }

    static double contrast(int a, int b) {
        double x = luminance(a), y = luminance(b);
        return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
    }

    /** A face's stub name; "null" for a null face, so a case fails instead of the run dying. */
    private static String nm(android.graphics.Typeface t) { return t == null ? "null" : t.name; }

    private static String hex(int c) { return String.format("0x%08X", c); }

    private static String constant(String f) {
        try { return String.valueOf(GateClock.class.getDeclaredField(f).get(null)); }
        catch (ReflectiveOperationException e) { return "missing"; }
    }

    private static Float metric(String f) {
        try { return GateClock.class.getDeclaredField(f).getFloat(null); }
        catch (ReflectiveOperationException | IllegalArgumentException e) { return null; }
    }

    private static android.widget.TextClock clock(String m, android.content.Context c) {
        try { return (android.widget.TextClock) GateClock.class.getDeclaredMethod(m, android.content.Context.class).invoke(null, c); }
        catch (ReflectiveOperationException e) { return null; }
    }

    /** NWP-20261224-07: the gate shade's pure pieces (docs/product-decisions.md 2026-12-03). */
    private static void shade(android.content.Context ctx) {
        check("C-SHADE-WORDS", "Owner settings, Help, Settings".equals(GateShade.HANDLE_DESC)
                && "Brightness".equals(GateShade.BRIGHTNESS) && "Auto".equals(GateShade.AUTO),
                GateShade.HANDLE_DESC + " / " + GateShade.BRIGHTNESS + " / " + GateShade.AUTO);
        // the swipe: inside the edge band (inclusive), past the slop (strict), more down than sideways (strict)
        float edge = 96f, slop = 24f;
        check("C-SHADE-SWIPE open", GateShade.opensOnSwipe(10f, 50f, 5f, edge, slop)
                && GateShade.opensOnSwipe(0f, 25f, 0f, edge, slop) && GateShade.opensOnSwipe(96f, 30f, -29f, edge, slop),
                "a downward swipe from the top edge does not open the shade");
        check("C-SHADE-SWIPE band", !GateShade.opensOnSwipe(96.5f, 200f, 0f, edge, slop)
                && !GateShade.opensOnSwipe(400f, 200f, 0f, edge, slop) && !GateShade.opensOnSwipe(-1f, 200f, 0f, edge, slop),
                "a swipe that starts outside the top edge band opens the shade");
        check("C-SHADE-SWIPE slop", !GateShade.opensOnSwipe(10f, 24f, 0f, edge, slop)
                && !GateShade.opensOnSwipe(10f, 5f, 0f, edge, slop),
                "a move within the touch slop opens the shade");
        check("C-SHADE-SWIPE up", !GateShade.opensOnSwipe(10f, -200f, 0f, edge, slop),
                "an upward swipe opens the shade");
        check("C-SHADE-SWIPE sideways", !GateShade.opensOnSwipe(10f, 50f, 50f, edge, slop)
                && !GateShade.opensOnSwipe(10f, 50f, -80f, edge, slop),
                "a sideways drag opens the shade");
        // NWP-20261206-28: a 32 dp band sat mostly in the strip the system takes under the status bar (lynx 2026120603)
        check("C-SHADE-EDGE", GateShade.EDGE_DP == 96, "the top edge band is " + GateShade.EDGE_DP + " dp, not 96");
        // NWP-20261206-30: SystemUI's pull at the gate opens the shade only on the foreground gate's own screen, closed
        check("C-SHADE-PULL", GateShade.pullOpens(true, true, false) && !GateShade.pullOpens(false, true, false)
                && !GateShade.pullOpens(true, false, false) && !GateShade.pullOpens(true, true, true),
                "pullOpens: " + GateShade.pullOpens(true, true, false) + " " + GateShade.pullOpens(false, true, false)
                + " " + GateShade.pullOpens(true, false, false) + " " + GateShade.pullOpens(true, true, true));
        // NWP-20261215-04: the streamed pull. No phase is the older SystemUI's one broadcast; an unknown one is ignored.
        check("C-SHADE-PULLPHASE", GateShade.PULL_OPEN.equals(GateShade.pullPhase(null))
                && GateShade.PULL_START.equals(GateShade.pullPhase("start")) && GateShade.PULL_MOVE.equals(GateShade.pullPhase("move"))
                && GateShade.PULL_END.equals(GateShade.pullPhase("end")) && GateShade.PULL_CANCEL.equals(GateShade.pullPhase("cancel"))
                && GateShade.pullPhase("open") == null && GateShade.pullPhase("") == null && GateShade.pullPhase("START") == null,
                "pullPhase: null->" + GateShade.pullPhase(null) + " open->" + GateShade.pullPhase("open") + " ''->" + GateShade.pullPhase(""));
        // a start always; any other phase only for the pull in hand and in order
        check("C-SHADE-PULLTAKES", GateShade.pullTakes("start", 9L, 1, 5L, 40)
                && GateShade.pullTakes("move", 9L, 2, 9L, 1) && GateShade.pullTakes("end", 9L, 7, 9L, 6)
                && !GateShade.pullTakes("move", 9L, 2, 9L, 2) && !GateShade.pullTakes("move", 9L, 1, 9L, 3)
                && !GateShade.pullTakes("end", 8L, 9, 9L, 3) && !GateShade.pullTakes("move", 9L, 1, -1L, 0),
                "pullTakes: in-order " + GateShade.pullTakes("move", 9L, 2, 9L, 1) + ", repeat " + GateShade.pullTakes("move", 9L, 2, 9L, 2)
                + ", other pull " + GateShade.pullTakes("end", 8L, 9, 9L, 3));
        check("C-SHADE-MAYOPEN", GateShade.mayOpen(false) && !GateShade.mayOpen(true),
                "mayOpen(false) " + GateShade.mayOpen(false) + ", mayOpen(true) " + GateShade.mayOpen(true));
        // NWP-20270101-05: the brightness bar on SystemUI's gamma curve (BrightnessUtils), over BrightnessInfo's
        // min..max; lynx's minimum and maximum here
        final float bmin = 0.0035f, bmax = 1f;
        check("C-SHADE-GAMMA ends", GateShade.toBar(bmin, bmin, bmax) == 0 && GateShade.toBar(bmax, bmin, bmax) == 100
                && Math.abs(GateShade.toLinear(0, bmin, bmax) - bmin) < 1e-4f
                && Math.abs(GateShade.toLinear(100, bmin, bmax) - bmax) < 1e-4f && GateShade.SLIDER_MAX == 100,
                "toBar(min) " + GateShade.toBar(bmin, bmin, bmax) + ", toBar(max) " + GateShade.toBar(bmax, bmin, bmax)
                        + ", toLinear(0) " + GateShade.toLinear(0, bmin, bmax) + ", toLinear(100) " + GateShade.toLinear(100, bmin, bmax));
        // the curve's knee (R): a twelfth of the range is the bar's half; a linear map gives 8
        int knee = GateShade.toBar(bmin + (bmax - bmin) / 12f, bmin, bmax);
        check("C-SHADE-GAMMA knee", knee == 50, "toBar(a twelfth of the range) is " + knee + ", not 50");
        boolean gtrip = true, gmono = true;
        String gbad = "";
        for (int p = 0; p <= 100; p++) {
            float v = GateShade.toLinear(p, bmin, bmax);
            int back = GateShade.toBar(v, bmin, bmax);
            if (Float.isNaN(v) || v < bmin || v > bmax || Math.abs(back - p) > 1) { gtrip = false; gbad = "bar " + p + " -> " + v + " -> " + back; }
            if (p > 0 && !(v > GateShade.toLinear(p - 1, bmin, bmax))) gmono = false;
        }
        int prev = -1;
        for (int i = 0; i <= 1000; i++) {
            int bar = GateShade.toBar(bmin + (bmax - bmin) * i / 1000f, bmin, bmax);
            if (bar < 0 || bar > 100 || bar < prev) gmono = false;
            prev = bar;
        }
        check("C-SHADE-GAMMA trip", gtrip, "a round trip is off by more than 1: " + gbad);
        check("C-SHADE-GAMMA monotone", gmono, "the conversion is not monotone both ways");
        float lo = GateShade.toLinear(-5, bmin, bmax), hi = GateShade.toLinear(250, bmin, bmax);
        float flat = GateShade.toLinear(40, 0.5f, 0.5f), inv = GateShade.toLinear(40, 1f, 0.5f);
        check("C-SHADE-GAMMA clamp", GateShade.toBar(0f, bmin, bmax) == 0 && GateShade.toBar(-1f, bmin, bmax) == 0
                && GateShade.toBar(1.5f, bmin, bmax) == 100 && GateShade.toBar(Float.NaN, bmin, bmax) == 0
                && Math.abs(lo - bmin) < 1e-4f && Math.abs(hi - bmax) < 1e-4f
                && GateShade.toBar(0.5f, 0.5f, 0.5f) == 0 && GateShade.toBar(0.7f, 1f, 0.5f) == 0
                && !Float.isNaN(flat) && !Float.isNaN(inv),
                "toBar(0) " + GateShade.toBar(0f, bmin, bmax) + ", toBar(1.5) " + GateShade.toBar(1.5f, bmin, bmax)
                        + ", toLinear(-5) " + lo + ", toLinear(250) " + hi + ", toBar(max == min) " + GateShade.toBar(0.5f, 0.5f, 0.5f)
                        + ", toLinear(max == min) " + flat + ", toLinear(max < min) " + inv);
        // NWP-20261225-13: the shade follows the finger. The drag's fraction: travel over height, clamped to 0..1, 0 for
        // a height of 0 or less (not measured yet)
        check("C-SHADE-DRAG", GateShade.dragFraction(0f, 400f) == 0f && GateShade.dragFraction(200f, 400f) == 0.5f
                && GateShade.dragFraction(400f, 400f) == 1f && GateShade.dragFraction(900f, 400f) == 1f
                && GateShade.dragFraction(-50f, 400f) == 0f && GateShade.dragFraction(100f, 0f) == 0f
                && GateShade.dragFraction(100f, -400f) == 0f,
                "dragFraction 0/400 " + GateShade.dragFraction(0f, 400f) + ", 200/400 " + GateShade.dragFraction(200f, 400f)
                        + ", 900/400 " + GateShade.dragFraction(900f, 400f) + ", -50/400 " + GateShade.dragFraction(-50f, 400f)
                        + ", 100/0 " + GateShade.dragFraction(100f, 0f) + ", 100/-400 " + GateShade.dragFraction(100f, -400f));
        // where a release settles: slow, by half way; a downward fling opens once the panel has come down the minimum
        // travel, an upward fling closes (at the threshold). NWP-20270101-06: the threshold is SystemUI's shade fling,
        // 250 dp/s, and the travel 48 dp, both at lynx's density 2.625.
        float fling = 656f;
        float minT = 126f;
        check("C-SHADE-SETTLE slow", !GateShade.settlesOpen(0.49f, 200f, 0f, fling, minT)
                && GateShade.settlesOpen(0.5f, 200f, 0f, fling, minT)
                && !GateShade.settlesOpen(0.49f, 200f, 655f, fling, minT)
                && GateShade.settlesOpen(0.5f, 200f, -655f, fling, minT),
                "a slow release at 0.49 opens or one at 0.5 closes");
        check("C-SHADE-SETTLE fling", GateShade.settlesOpen(0.1f, 200f, 2000f, fling, minT)
                && GateShade.settlesOpen(0.1f, 200f, 656f, fling, minT)
                && !GateShade.settlesOpen(0.9f, 200f, -2000f, fling, minT)
                && !GateShade.settlesOpen(0.9f, 200f, -656f, fling, minT),
                "a downward fling at 0.1 does not open, or an upward fling at 0.9 does not close");
        // NWP-20270101-06: on lynx 2026121502 a short brush down opened the shade fully, because a release at the
        // platform's minimum fling (about 131 px/s) opened it whatever the distance.
        check("C-SHADE-FLING brush", !GateShade.settlesOpen(0.05f, 20f, 2000f, fling, minT),
                "a fast brush that moved the panel 20 px opens the shade");
        check("C-SHADE-FLING far", GateShade.settlesOpen(0.3f, 200f, 700f, fling, minT),
                "a fling at 700 px/s after 200 px of travel does not open the shade");
        check("C-SHADE-FLING slowfast", !GateShade.settlesOpen(0.3f, 200f, 300f, fling, minT)
                && GateShade.settlesOpen(0.6f, 200f, 300f, fling, minT),
                "a release at 300 px/s (past the old 131, under 656) does not settle by the half-way rule");
        check("C-SHADE-FLING up", !GateShade.settlesOpen(0.9f, 200f, -700f, fling, minT)
                && GateShade.settlesOpen(0.9f, 200f, -300f, fling, minT),
                "an upward fling at -700 px/s does not close the shade, or a slow one at -300 px/s at 0.9 closes it");
        check("C-SHADE-FLING edge", GateShade.settlesOpen(0.2f, 126f, 656f, fling, minT),
                "a fling at exactly the threshold after exactly the minimum travel does not open the shade");
        check("C-SHADE-FLING const", GateShade.FLING_DP_PER_S == 250f && GateShade.FLING_MIN_TRAVEL_DP == 48,
                "FLING_DP_PER_S " + GateShade.FLING_DP_PER_S + ", FLING_MIN_TRAVEL_DP " + GateShade.FLING_MIN_TRAVEL_DP
                        + " (want 250, 48)");
        // RF-001: a sign-in locks the form between the finger's DOWN on the open shade and its upward move past the
        // slop. lockGateForm(true) has started the close; the move must not start a drag that cancels it, and a release
        // under a locked form settles closed whatever its fraction or velocity.
        float slopUp = 24f;
        boolean unlockedTakes = GateShade.closesOnSwipe(-40f, 0f, slopUp, false);
        boolean lockedTakes = GateShade.closesOnSwipe(-40f, 0f, slopUp, true);
        check("C-SHADE-LOCKDRAG", unlockedTakes && !lockedTakes
                && !GateShade.closesOnSwipe(-24f, 0f, slopUp, false) && !GateShade.closesOnSwipe(-40f, 40f, slopUp, false)
                && !GateShade.closesOnSwipe(40f, 0f, slopUp, false),
                "DOWN unlocked, then the lock, then a 40px move up: unlocked takes " + unlockedTakes + ", locked takes "
                        + lockedTakes + " (want true, false; a move inside the slop, sideways or down takes nothing)");
        check("C-SHADE-LOCKRELEASE", !GateShade.releaseOpens(true, 0.9f, 360f, 0f, fling, minT)
                && !GateShade.releaseOpens(true, 0.1f, 200f, 2000f, fling, minT)
                && !GateShade.releaseOpens(true, 1f, 400f, 0f, fling, minT)
                && GateShade.releaseOpens(false, 0.9f, 360f, 0f, fling, minT)
                && GateShade.releaseOpens(false, 0.1f, 200f, 2000f, fling, minT)
                && !GateShade.releaseOpens(false, 0.49f, 196f, 0f, fling, minT)
                && !GateShade.releaseOpens(false, 0.05f, 20f, 2000f, fling, minT),
                "a release under a locked form opens the shade, or an unlocked release ignores settlesOpen");
        // RF-002: a drag that takes the panel mid-animation moves it from where it stands (h 400). An opening animation
        // taken at -80: up 30 is -110 (never -30, a jump down), down 30 is -50. A closing animation taken at -320: up 30
        // is -350, down 100 is -220. The gate side starts at -h. The ends clamp; an unmeasured shade is 0.
        float h4 = 400f;
        check("C-SHADE-RESUME", GateShade.dragTranslation(-80f, -30f, h4) == -110f
                && GateShade.dragTranslation(-80f, 30f, h4) == -50f
                && GateShade.dragTranslation(-320f, -30f, h4) == -350f
                && GateShade.dragTranslation(-320f, 100f, h4) == -220f
                && GateShade.dragTranslation(-h4, 200f, h4) == -200f
                && GateShade.dragTranslation(0f, -30f, h4) == -30f
                && GateShade.dragTranslation(-80f, 200f, h4) == 0f
                && GateShade.dragTranslation(-320f, -200f, h4) == -400f
                && GateShade.dragTranslation(-h4, -50f, h4) == -400f
                && GateShade.dragTranslation(-80f, 30f, 0f) == 0f,
                "dragTranslation(-80, -30) " + GateShade.dragTranslation(-80f, -30f, h4) + ", (-80, 30) "
                        + GateShade.dragTranslation(-80f, 30f, h4) + ", (-320, -30) " + GateShade.dragTranslation(-320f, -30f, h4)
                        + ", (-320, 100) " + GateShade.dragTranslation(-320f, 100f, h4) + ", (-80, 200) "
                        + GateShade.dragTranslation(-80f, 200f, h4) + ", (-320, -200) " + GateShade.dragTranslation(-320f, -200f, h4));
        boolean follows = true;
        String off = "";
        for (float st = -h4; st <= 0f; st += 20f) {
            for (float dy = -h4; dy <= h4; dy += 10f) {
                float ty = GateShade.dragTranslation(st, dy, h4);
                boolean ok = ty >= -h4 && ty <= 0f && (dy >= 0f ? ty >= st : ty <= st) && Math.abs(ty - st) <= Math.abs(dy);
                if (!ok && follows) { follows = false; off = "start " + st + ", dy " + dy + " -> " + ty; }
            }
        }
        check("C-SHADE-RESUME follows", follows, "the panel moved against the finger or past it: " + off);
        check("C-SHADE-SETTLE time", GateShade.SETTLE_MS == 200L && GateShade.SCRIM_ALPHA == 0.6f,
                "SETTLE_MS " + GateShade.SETTLE_MS + ", SCRIM_ALPHA " + GateShade.SCRIM_ALPHA);
        // NWP-20261225-14: the Wi-Fi and Airplane mode tiles' words, the Wi-Fi re-read's bound and both subtitles
        check("C-SHADE-TILE-WORDS", "Wi-Fi".equals(GateShade.WIFI) && "On".equals(GateShade.ON) && "Off".equals(GateShade.OFF)
                && GateShade.WIFI_READBACK_MS == 5000,
                GateShade.WIFI + " / " + GateShade.ON + " / " + GateShade.OFF + " / " + GateShade.WIFI_READBACK_MS);
        String join = "Join a network";
        check("C-SHADE-WIFISUB off", "Off".equals(GateShade.wifiSub(Boolean.FALSE, "\"Home\""))
                && "Off".equals(GateShade.wifiSub(Boolean.FALSE, null)),
                "a read of off shows " + GateShade.wifiSub(Boolean.FALSE, "\"Home\""));
        check("C-SHADE-WIFISUB on", "Home".equals(GateShade.wifiSub(Boolean.TRUE, "\"Home\"")),
                "a read of on with the network \"Home\" shows " + GateShade.wifiSub(Boolean.TRUE, "\"Home\""));
        check("C-SHADE-WIFISUB on, no name", join.equals(GateShade.wifiSub(Boolean.TRUE, null))
                && join.equals(GateShade.wifiSub(Boolean.TRUE, "<unknown ssid>")),
                "a read of on with no name shows " + GateShade.wifiSub(Boolean.TRUE, null));
        check("C-SHADE-WIFISUB unread", join.equals(GateShade.wifiSub(null, "\"Home\"")) && join.equals(GateShade.wifiSub(null, null)),
                "no read shows " + GateShade.wifiSub(null, "\"Home\""));
        check("C-SHADE-WIFISETTLED", GateShade.wifiSettled(true, true, 0) && GateShade.wifiSettled(false, false, 0)
                && !GateShade.wifiSettled(true, false, 100) && !GateShade.wifiSettled(true, false, 4999)
                && GateShade.wifiSettled(true, false, 5000) && !GateShade.wifiSettled(true, null, 0)
                && GateShade.wifiSettled(false, null, 5000),
                "the Wi-Fi re-read does not end on the wanted read or at 5000 ms");
        // RF-001: the Wi-Fi tile follows each Wi-Fi state broadcast. The platform's WIFI_STATE_* values (0..4).
        check("C-SHADE-WIFISTATE", GateShade.WIFI_STATE_DISABLING == 0 && GateShade.WIFI_STATE_DISABLED == 1
                && GateShade.WIFI_STATE_ENABLING == 2 && GateShade.WIFI_STATE_ENABLED == 3
                && Boolean.TRUE.equals(GateShade.wifiFromState(3)) && Boolean.FALSE.equals(GateShade.wifiFromState(1))
                && GateShade.wifiFromState(0) == null && GateShade.wifiFromState(2) == null
                && GateShade.wifiFromState(4) == null && GateShade.wifiFromState(-1) == null,
                "states 0..4 read " + GateShade.wifiFromState(0) + " " + GateShade.wifiFromState(1) + " "
                        + GateShade.wifiFromState(2) + " " + GateShade.wifiFromState(3) + " " + GateShade.wifiFromState(4));
        // RF-001, both tiles together: Wi-Fi reads on, then the Airplane mode tile turns airplane mode on and the
        // radio goes DISABLING, DISABLED. The Wi-Fi tile follows each broadcast, so the next Wi-Fi tap wants ON.
        Boolean shown = Boolean.TRUE;
        java.util.List<Boolean> seenMoving = new java.util.ArrayList<>();
        for (int st : new int[] {GateShade.WIFI_STATE_DISABLING, GateShade.WIFI_STATE_DISABLED}) {
            shown = GateShade.wifiFromState(st);
            seenMoving.add(shown);
        }
        boolean tapWants = shown != null && !shown;
        // airplane mode off again: ENABLING, ENABLED. The next tap then wants OFF.
        Boolean back = Boolean.FALSE;
        for (int st : new int[] {GateShade.WIFI_STATE_ENABLING, GateShade.WIFI_STATE_ENABLED}) back = GateShade.wifiFromState(st);
        check("C-SHADE-WIFISTATE airplane", seenMoving.get(0) == null && Boolean.FALSE.equals(shown) && tapWants
                && Boolean.TRUE.equals(back),
                "after airplane mode turns Wi-Fi off the tile shows " + shown + " (moving: " + seenMoving.get(0)
                        + "), the next tap wants " + tapWants + "; after it turns Wi-Fi on again: " + back);
        // RF-001, overlapping callbacks: Wi-Fi reads off; a Wi-Fi tap starts its write, which reads back ON; before its
        // network-name read ends, the Airplane mode tile turns airplane mode on and the radio goes DISABLING, DISABLED.
        // Both broadcasts come while the write runs. Its end shows the newest one, so the next tap wants ON.
        GateShade.WifiWrite w = new GateShade.WifiWrite();
        boolean began = w.begin(), again = w.begin();
        boolean tookMoving = w.hear(GateShade.WIFI_STATE_DISABLING), tookOff = w.hear(GateShade.WIFI_STATE_DISABLED);
        boolean heardDuring = w.heardDuringWrite();
        Boolean endShows = w.end(Boolean.TRUE);
        boolean nextWants = endShows != null && !endShows;
        check("C-SHADE-WIFIWRITE overlap", began && !again && !tookMoving && !tookOff && heardDuring
                && Boolean.FALSE.equals(endShows) && nextWants && !w.running() && !w.heardDuringWrite(),
                "begin " + began + "/" + again + ", taken during the write " + tookMoving + "/" + tookOff
                        + ", heard " + heardDuring + ", the end shows " + endShows + ", the next tap wants " + nextWants);
        // no broadcast during the write: its end shows the read back; after it, a broadcast sets the tile at once.
        boolean b2 = w.begin();
        boolean quietHeard = w.heardDuringWrite();
        Boolean quiet = w.end(Boolean.TRUE), unread = (w.begin() ? w.end(null) : Boolean.TRUE);
        boolean takesNow = w.hear(GateShade.WIFI_STATE_ENABLED);
        check("C-SHADE-WIFIWRITE quiet", b2 && !quietHeard && Boolean.TRUE.equals(quiet) && unread == null && takesNow,
                "the end shows " + quiet + " and " + unread + "; after it a broadcast is taken now: " + takesNow);
        // a broadcast from before a write never reaches its end; the newest of several during a write wins.
        w.begin(); w.hear(GateShade.WIFI_STATE_DISABLED); w.end(Boolean.FALSE);
        w.begin();
        Boolean fresh = w.end(Boolean.TRUE);
        w.begin(); w.hear(GateShade.WIFI_STATE_DISABLED); w.hear(GateShade.WIFI_STATE_ENABLING);
        Boolean moving = w.end(Boolean.FALSE);
        check("C-SHADE-WIFIWRITE newest", Boolean.TRUE.equals(fresh) && moving == null,
                "an earlier write's broadcast gives " + fresh + "; DISABLED then ENABLING gives " + moving);
        String no = "The phone didn't confirm the change";
        check("C-SHADE-AIRSUB match", "On".equals(GateShade.airplaneSub(true, true)) && "Off".equals(GateShade.airplaneSub(false, false)),
                GateShade.airplaneSub(true, true) + " / " + GateShade.airplaneSub(false, false));
        check("C-SHADE-AIRSUB mismatch", no.equals(GateShade.airplaneSub(true, false)) && no.equals(GateShade.airplaneSub(false, true)),
                GateShade.airplaneSub(true, false) + " / " + GateShade.airplaneSub(false, true));
        check("C-SHADE-AIRSUB null", no.equals(GateShade.airplaneSub(true, null)) && no.equals(GateShade.airplaneSub(false, null)),
                GateShade.airplaneSub(true, null) + " / " + GateShade.airplaneSub(false, null));

        android.widget.TextClock t = GateShade.time(ctx);
        check("C-SHADE-TIME", t != null && "h:mm".equals(String.valueOf(t.f12)) && "HH:mm".equals(String.valueOf(t.f24)),
                t == null ? "null" : t.f12 + " / " + t.f24);
    }

    /** The 140 sp build's date view top: two digit lines of 1.276 em, less its 0.37 em pull, plus its 6dp margin. */
    static final double DATE_TOP_140 = 2 * 1.276 * 140 - 0.37 * 140 + 6;

    /** NWP-20261224-08: the even gaps, the doubled gap and the unmoved date, computed from GateClock's font model,
     *  and that model checked against the fonts that ship (-Dgate.font.dir). Every number is read by reflection, so a
     *  GateClock without one fails here by name. */
    private static void clockSpacing(Float digit, Float pull) {
        Float asc = metric("DIGIT_ASCENT_EM"), desc = metric("DIGIT_DESCENT_EM"), ink = metric("DIGIT_INK_EM");
        Float w = metric("WORDMARK_BASELINE_ABOVE_SP"), inkTop = metric("DATE_INK_TOP_SP");
        Float top = metric("CLOCK_TOP_SP"), dateTop = metric("DATE_TOP_SP");
        boolean all = digit != null && pull != null && asc != null && desc != null && ink != null && w != null
                && inkTop != null && top != null && dateTop != null;
        String missing = "GateClock lacks one of DIGIT_SP, MINUTES_PULL_SP, DIGIT_ASCENT_EM, DIGIT_DESCENT_EM, "
                + "DIGIT_INK_EM, WORDMARK_BASELINE_ABOVE_SP, DATE_INK_TOP_SP, CLOCK_TOP_SP, DATE_TOP_SP";
        if (!all) {
            for (String c : new String[] {"C-CLOCK-EVEN", "C-CLOCK-DOUBLE", "C-CLOCK-DATETOP", "C-CLOCK-FONT"}) {
                check(c, false, missing);
            }
            return;
        }
        double lineSp = (asc + desc) * digit;
        // The hour's line starts CLOCK_TOP_SP under the top bar; the minutes' line one line lower, less the pull.
        double hourInkTop = top + (asc - ink) * digit;
        double hourInkBottom = top + lineSp - desc * digit;
        double minutesTop = top + lineSp - pull;
        double minutesInkTop = minutesTop + (asc - ink) * digit;
        double minutesInkBottom = minutesTop + lineSp - desc * digit;
        double dateViewTop = minutesTop + lineSp + dateTop;
        double gap1 = w + hourInkTop;
        double gap2 = dateViewTop + inkTop - minutesInkBottom;
        check("C-CLOCK-EVEN", Math.abs(gap1 - gap2) <= 0.5,
                String.format("wordmark baseline to hour ink %.2f sp, minutes ink to date ink %.2f sp, want equal within 0.5",
                        gap1, gap2));
        double inkGap = minutesInkTop - hourInkBottom, want = 2 * 0.178 * 120;
        check("C-CLOCK-DOUBLE", Math.abs(inkGap - want) <= 0.1,
                String.format("hour-to-minutes ink gap %.2f sp, want %.2f (twice the 140 sp build's 0.178 em, at 120 sp)",
                        inkGap, want));
        check("C-CLOCK-DATETOP", Math.abs(dateViewTop - DATE_TOP_140) <= 0.5,
                String.format("the date's view top %.2f sp under the top bar, want %.2f (unmoved)", dateViewTop, DATE_TOP_140));

        String dir = System.getProperty("gate.font.dir");
        try {
            Font light = Font.read(new java.io.File(dir, "space_grotesk_light.ttf"));
            Font regular = Font.read(new java.io.File(dir, "space_grotesk_regular.ttf"));
            Font inter = Font.read(new java.io.File(dir, "inter_regular.ttf"));
            double fontLine = (light.ascender - light.descender) / (double) light.upem * digit;
            double fontAsc = light.ascender / (double) light.upem * digit;
            // The wordmark: 16 sp, font padding (head yMax to yMin), centred in the top bar's 44dp row.
            double wmView = (regular.yMax - regular.yMin) / (double) regular.upem * 16;
            double wmBaseline = (44 - wmView) / 2 + regular.yMax / (double) regular.upem * 16;
            double fontW = 44 - wmBaseline;
            // The date: 15 sp, font padding (its view top at head yMax), its ink from the cap height.
            double fontInkTop = (inter.yMax - inter.capHeight) / (double) inter.upem * 15;
            double eps = 0.05;
            boolean ok = Math.abs(lineSp - fontLine) <= eps && Math.abs(asc * digit - fontAsc) <= eps
                    && Math.abs(w - fontW) <= eps && Math.abs(inkTop - fontInkTop) <= eps;
            check("C-CLOCK-FONT", ok, String.format("the digits' line %.3f sp (fonts %.3f), ascent %.3f sp (fonts %.3f), "
                    + "wordmark baseline %.3f sp above the bar (fonts %.3f), date ink %.3f sp under its top (fonts %.3f), "
                    + "want each within %.2f", lineSp, fontLine, asc * digit, fontAsc, w, fontW, inkTop, fontInkTop, eps));
        } catch (java.io.IOException | RuntimeException e) {
            check("C-CLOCK-FONT", false, "cannot read the fonts in " + dir + ": " + e);
        }
    }

    /** GateClock.sizes, by reflection, so a GateClock without it fails here by name: digitSp, lineHeightSp,
     *  minutesPullSp, clockTopSp, dateTopSp, dateSp; null when any is missing. */
    private static double[] sizes(float widthDp, float heightDp, float dpPerSp) {
        try {
            Object s = GateClock.class.getDeclaredMethod("sizes", float.class, float.class, float.class)
                    .invoke(null, widthDp, heightDp, dpPerSp);
            String[] names = {"digitSp", "lineHeightSp", "minutesPullSp", "clockTopSp", "dateTopSp", "dateSp"};
            double[] r = new double[names.length];
            for (int i = 0; i < names.length; i++) r[i] = s.getClass().getDeclaredField(names[i]).getFloat(s);
            return r;
        } catch (ReflectiveOperationException | RuntimeException e) { return null; }
    }

    /** True when the two hold the same numbers within eps; false for null and for NaN. */
    private static boolean near(double[] a, double[] b, double eps) {
        if (a == null || b == null || a.length != b.length) return false;
        for (int i = 0; i < a.length; i++) if (!(Math.abs(a[i] - b[i]) <= eps)) return false;
        return true;
    }

    /** The date's view top under the top bar, in sp, that the six sizes lay out: P + two lines - the pull + m. */
    private static double viewTop(double[] s) { return s[3] + 2 * 1.276 * s[0] - s[2] + s[4]; }

    /** NWP-20270106-07 (docs/product-decisions.md 2026-12-22): the block scales with the screen's width, 120 sp at 411 dp,
     *  up to a cap and within a share of the screen's height. The wanted numbers are worked out here from the decision
     *  and the fonts' numbers (which C-CLOCK-FONT reads), not from GateClock's results. */
    private static void clockScale() {
        // lynx: exactly the reference constants, so every C-CLOCK case above describes lynx.
        Float[] c = {metric("DIGIT_SP"), metric("LINE_HEIGHT_SP"), metric("MINUTES_PULL_SP"), metric("CLOCK_TOP_SP"),
                metric("DATE_TOP_SP")};
        double[] ref = {120, 108, 23.04, 11.429, 16.851, 15};
        double[] lynx = sizes(411, 914, 1);
        boolean same = near(lynx, ref, 0.001);
        for (int i = 0; i < c.length; i++) same = same && lynx != null && c[i] != null && Math.abs(lynx[i] - c[i]) <= 0.001;
        check("C-CLOCK-REF", same, "411 x 914 dp gives " + Arrays.toString(lynx) + ", want " + Arrays.toString(ref)
                + " and the constants " + Arrays.toString(c));

        for (int[] wh : new int[][] {{448, 997}, {360, 800}}) {
            double k = wh[0] / 411.0;
            double[] s = sizes(wh[0], wh[1], 1);
            check("C-CLOCK-SCALE " + wh[0], s != null && Math.abs(s[0] - 120 * k) <= 0.001
                    && Math.abs(s[1] - 0.9 * s[0]) <= 0.001 && Math.abs(s[2] - 0.192 * s[0]) <= 0.001
                    && Math.abs(s[5] - 15 * k) <= 0.001,
                    Arrays.toString(s) + ", want digits " + 120 * k + ", the line 0.9 and the pull 0.192 of them, date " + 15 * k);
        }

        for (int w : new int[] {600, 840, 1280}) {
            double[] s = sizes(w, 2000, 1);
            check("C-CLOCK-CAP " + w, s != null && Math.abs(s[0] - 175.18) <= 0.01,
                    Arrays.toString(s) + ", want digits 175.18 sp from 600 dp of width up");
        }

        // Bounded: the block is 0.45 of the height, in dp. Not bounded: the digits keep the width's size.
        double[] shortS = sizes(411, 480, 1), bigFont = sizes(411, 914, 2), room = sizes(411, 914, 1.3f);
        check("C-CLOCK-SHORT height", shortS != null && Math.abs(viewTop(shortS) - 0.45 * 480) <= 0.01
                && Math.abs(311.48 * shortS[0] / 120 - 0.45 * 480) <= 0.01,
                "411 x 480 dp gives " + Arrays.toString(shortS) + ", want a block of " + 0.45 * 480 + " dp");
        check("C-CLOCK-SHORT font", bigFont != null && Math.abs(viewTop(bigFont) * 2 - 0.45 * 914) <= 0.02
                && Math.abs(311.48 * bigFont[0] / 120 * 2 - 0.45 * 914) <= 0.02,
                "411 x 914 dp at 2 dp per sp gives " + Arrays.toString(bigFont) + ", want a block of " + 0.45 * 914 + " dp");
        check("C-CLOCK-SHORT room", near(room, ref, 0.001),
                "411 x 914 dp at 1.3 dp per sp gives " + Arrays.toString(room) + ", want the reference sizes");

        // The spacing rules at each width. The wordmark (15.448 sp) does not scale; the date's ink offset does.
        for (int[] wh : new int[][] {{360, 800}, {411, 914}, {448, 997}, {600, 2000}}) {
            double k = wh[0] / 411.0;
            double[] s = sizes(wh[0], wh[1], 1);
            if (s == null) {
                for (String n : new String[] {"C-CLOCK-EVEN ", "C-CLOCK-DOUBLE ", "C-CLOCK-DATETOP "}) {
                    check(n + wh[0], false, "GateClock has no sizes(float, float, float) with the six sizes");
                }
                continue;
            }
            double gap1 = 15.448 + s[3] + 0.256 * s[0], gap2 = 0.292 * s[0] + s[4] + 5.706 * k;
            check("C-CLOCK-EVEN " + wh[0], Math.abs(gap1 - gap2) <= 0.01, String.format(
                    "wordmark baseline to hour ink %.3f sp, minutes ink to date ink %.3f sp, want equal", gap1, gap2));
            double em = 0.548 - s[2] / s[0];
            check("C-CLOCK-DOUBLE " + wh[0], Math.abs(em - 0.356) <= 0.0001,
                    String.format("hour-to-minutes ink gap %.4f em, want 0.356", em));
            check("C-CLOCK-DATETOP " + wh[0], Math.abs(viewTop(s) - 311.48 * k) <= 0.01,
                    String.format("the date's view top %.3f sp under the top bar, want %.3f", viewTop(s), 311.48 * k));
        }

        // A very narrow screen: the top padding stops at 0 and the date keeps its place.
        double[] tiny = sizes(150, 2000, 1);
        check("C-CLOCK-FLOOR", tiny != null && tiny[3] == 0 && Math.abs(viewTop(tiny) - 311.48 * 150 / 411) <= 0.01,
                "150 dp wide gives " + Arrays.toString(tiny) + ", want a top padding of 0 and the date at "
                        + 311.48 * 150 / 411 + " sp");

        // Anything but a positive finite number, in any place, gives the reference sizes. The other two are husky's.
        StringBuilder wrong = new StringBuilder();
        for (float bad : new float[] {0f, -1f, Float.NaN, Float.POSITIVE_INFINITY, Float.NEGATIVE_INFINITY}) {
            if (!near(sizes(bad, 997, 1), ref, 0.001)) wrong.append(" width ").append(bad);
            if (!near(sizes(448, bad, 1), ref, 0.001)) wrong.append(" height ").append(bad);
            if (!near(sizes(448, 997, bad), ref, 0.001)) wrong.append(" dpPerSp ").append(bad);
        }
        check("C-CLOCK-JUNK", wrong.length() == 0, "not the reference sizes for:" + wrong);
    }

    /** The few TrueType numbers the clock's model uses: head unitsPerEm, yMax and yMin; hhea ascender and descender;
     *  OS/2 sCapHeight (version 2 and up). */
    static final class Font {
        int upem, yMax, yMin, ascender, descender, capHeight;

        static Font read(java.io.File f) throws java.io.IOException {
            byte[] b = java.nio.file.Files.readAllBytes(f.toPath());
            java.io.DataInputStream in = new java.io.DataInputStream(new java.io.ByteArrayInputStream(b));
            in.readInt();
            int n = in.readUnsignedShort();
            in.skipBytes(6);
            int head = -1, hhea = -1, os2 = -1, headLen = 0, hheaLen = 0, os2Len = 0;
            for (int i = 0; i < n; i++) {
                byte[] tag = new byte[4];
                in.readFully(tag);
                in.readInt();
                int off = in.readInt(), len = in.readInt();
                if (off < 0 || len < 0 || (long) off + len > b.length) throw new java.io.IOException(f + ": a table is out of bounds");
                String t = new String(tag, java.nio.charset.StandardCharsets.US_ASCII);
                if ("head".equals(t)) { head = off; headLen = len; }
                else if ("hhea".equals(t)) { hhea = off; hheaLen = len; }
                else if ("OS/2".equals(t)) { os2 = off; os2Len = len; }
            }
            if (head < 0 || headLen < 54 || hhea < 0 || hheaLen < 36 || os2 < 0 || os2Len < 90) {
                throw new java.io.IOException(f + ": no head, hhea or OS/2 table of the needed length");
            }
            Font r = new Font();
            if (u32(b, head + 12) != 0x5F0F3CF5L) throw new java.io.IOException(f + ": head has no magic number");
            r.upem = u16(b, head + 18);
            r.yMin = s16(b, head + 38);
            r.yMax = s16(b, head + 42);
            r.ascender = s16(b, hhea + 4);
            r.descender = s16(b, hhea + 6);
            if (u16(b, os2) < 2) throw new java.io.IOException(f + ": OS/2 before version 2 has no sCapHeight");
            r.capHeight = s16(b, os2 + 88);
            if (r.upem == 0) throw new java.io.IOException(f + ": unitsPerEm is 0");
            return r;
        }

        private static int u16(byte[] b, int o) { return ((b[o] & 0xFF) << 8) | (b[o + 1] & 0xFF); }
        private static int s16(byte[] b, int o) { return (short) u16(b, o); }
        private static long u32(byte[] b, int o) { return ((long) u16(b, o) << 16) | u16(b, o + 2); }
    }

    public static void main(String[] args) {
        // GateClock: the constants and the formats each TextClock carries.
        // NWP-20261202-46 (option B): the hour is two digits under both settings.
        check("C-CLOCK-CONSTANTS", "hh".equals(GateClock.HOUR_12) && "HH".equals(GateClock.HOUR_24)
                && "mm".equals(GateClock.MINUTE), GateClock.HOUR_12 + " " + GateClock.HOUR_24 + " " + GateClock.MINUTE);
        android.content.Context ctx = new android.content.Context();
        android.widget.TextClock h = GateClock.hours(ctx);
        check("C-CLOCK-HOURS", "hh".equals(String.valueOf(h.f12)) && "HH".equals(String.valueOf(h.f24)), h.f12 + " / " + h.f24
                + ", want hh / HH");
        android.widget.TextClock m = GateClock.minutes(ctx);
        check("C-CLOCK-MINUTES", "mm".equals(String.valueOf(m.f12)) && "mm".equals(String.valueOf(m.f24)), m.f12 + " / " + m.f24);

        // NWP-20261202-46 (option B): the date as ONE line, and the digits' metrics with no gap of their own. Read by
        // reflection, so a GateClock without them fails here by name instead of the whole file failing to compile.
        String sk = constant("DATE_SKELETON");
        check("C-CLOCK-SKELETON", "EEEEMMMMd".equals(sk) && "missing".equals(constant("WEEKDAY_SKELETON"))
                && "missing".equals(constant("MONTH_DAY_SKELETON")), "date " + sk + ", want EEEEMMMMd and no two-line skeletons");
        // The stub answers en_US and fr_FR as ICU does (DateFormat stub) and names any other locale, so de_DE shows
        // the clock asks with the default locale and its own skeleton; the line must carry the answer unchanged.
        String[][] want = {
            {"en_US", "EEEE, MMMM d"}, {"fr_FR", "EEEE d MMMM"}, {"de_DE", "best:de_DE:EEEEMMMMd"},
        };
        Locale saved = Locale.getDefault();
        try {
            for (String[] w : want) {
                Locale.setDefault("en_US".equals(w[0]) ? Locale.US : "fr_FR".equals(w[0]) ? Locale.FRANCE : Locale.GERMANY);
                android.widget.TextClock t = clock("date", ctx);
                check("C-CLOCK-DATE " + w[0], t != null && w[1].equals(String.valueOf(t.f12)) && w[1].equals(String.valueOf(t.f24)),
                        t == null ? "GateClock has no date(Context)" : t.f12 + " / " + t.f24 + ", want " + w[1] + " for both");
            }
        } finally {
            Locale.setDefault(saved);
        }
        // NWP-20261224-08 (docs/product-decisions.md 2026-12-03, item 4): 120 sp, the line 0.9 of it, the minutes'
        // pull 0.192 of it (the hour-to-minutes ink gap doubled), and still no gap constant.
        Float digit = metric("DIGIT_SP"), line = metric("LINE_HEIGHT_SP"), gap = metric("GAP_SP");
        Float pull = metric("MINUTES_PULL_SP");
        check("C-CLOCK-METRICS", digit != null && line != null && pull != null && gap == null && digit == 120f
                && Math.abs(line - digit * 0.9f) < 0.001f && Math.abs(pull - digit * 0.192f) < 0.001f,
                "digit " + digit + " (want 120), line " + line + " (want 0.9 of it), pull " + pull
                        + " (want 0.192 of it), gap " + gap + " (want none: option B stacks the hour and the minutes)");
        clockSpacing(digit, pull);
        clockScale();

        // The Trouble sheet: the words exact, Forgot first, Restore only with multi-device, no rules breach.
        check("C-TROUBLE-WORDS", "Trouble signing in?".equals(GateTroubleSheet.TITLE)
                && "Forgot your passphrase?".equals(GateTroubleSheet.FORGOT)
                && "Restore from another device".equals(GateTroubleSheet.RESTORE)
                && GateTroubleSheet.FORGOT_INDEX == 0 && GateTroubleSheet.RESTORE_INDEX == 1, "the title, the two names or the indexes changed");
        PopupSheet.Picker off = GateTroubleSheet.model(false);
        check("C-TROUBLE-OFF", off != null && "Trouble signing in?".equals(off.title) && off.options.size() == 1
                && "Forgot your passphrase?".equals(off.options.get(0).name),
                "model(false) must hold only Forgot your passphrase?");
        PopupSheet.Picker on = GateTroubleSheet.model(true);
        check("C-TROUBLE-ON", on != null && "Trouble signing in?".equals(on.title) && on.options.size() == 2
                && "Forgot your passphrase?".equals(on.options.get(0).name)
                && "Restore from another device".equals(on.options.get(1).name),
                "model(true) must hold Forgot your passphrase?, then Restore from another device");
        boolean noneCurrent = true;
        for (PopupSheet.Picker p : new PopupSheet.Picker[] {off, on}) {
            if (p == null) continue;
            for (PopupSheet.Option o : p.options) {
                if (o.current || !o.chips.isEmpty() || !"".equals(o.description)) noneCurrent = false;
            }
        }
        check("C-TROUBLE-PLAIN", noneCurrent, "an option is current or carries chips or a description");
        check("C-TROUBLE-RULES", PopupSheet.violations(off).isEmpty() && PopupSheet.violations(on).isEmpty(),
                PopupSheet.violations(off) + " " + PopupSheet.violations(on));

        // The thirteen B3 roles, both looks (LIGHT | DARK).
        GatePalette L = GatePalette.LIGHT, D = GatePalette.DARK;
        int[][] roles = {
            {L.glyph, 0xFF5A6878, D.glyph, 0xFF8595A4}, {L.secondary, 0xFF57606A, D.secondary, 0xFFA7B3BF},
            {L.subtle, 0xFF5A6878, D.subtle, 0xFF8FA0AE}, {L.footnote, 0xFF5C6570, D.footnote, 0xFF7E8C99},
            {L.dangerText, 0xFFB3401B, D.dangerText, 0xFFE87A7A}, {L.chipBg, 0xFFE6F4EF, D.chipBg, 0xFF12201D},
            {L.chipLn, 0xFFB7DDCF, D.chipLn, 0xFF1D3A33}, {L.chipTx, 0xFF0B3D2E, D.chipTx, 0xFFCDEFE3},
            {L.cardLn, 0xFFD0D7DE, D.cardLn, 0xFF1E2731}, {L.divider, 0xFFE3E8EE, D.divider, 0xFF1C252F},
            {L.chevron, 0xFF8C959F, D.chevron, 0xFF5C6A78}, {L.buttonLn, 0xFFCDD6E0, D.buttonLn, 0xFF2C3946},
            {L.dangerLn, 0xFFE8C4B8, D.dangerLn, 0xFF3A2226},
        };
        List<String> names = Arrays.asList("glyph", "secondary", "subtle", "footnote", "dangerText", "chipBg", "chipLn",
                "chipTx", "cardLn", "divider", "chevron", "buttonLn", "dangerLn");
        for (int i = 0; i < roles.length; i++) {
            int[] r = roles[i];
            check("C-ROLE " + names.get(i), r[0] == r[1] && r[2] == r[3],
                    "LIGHT " + hex(r[0]) + " want " + hex(r[1]) + ", DARK " + hex(r[2]) + " want " + hex(r[3]));
        }
        // WCAG AA (4.5:1) for the B3 text roles on LIGHT's bg and fieldBg, and chipTx on chipBg.
        String[] textNames = {"secondary", "subtle", "footnote", "dangerText", "glyph"};
        int[] text = {L.secondary, L.subtle, L.footnote, L.dangerText, L.glyph};
        for (int i = 0; i < text.length; i++) {
            double a = contrast(text[i], L.bg), b = contrast(text[i], L.fieldBg);
            check("C-CONTRAST " + textNames[i], a >= 4.5 && b >= 4.5,
                    String.format("%.2f:1 on bg, %.2f:1 on fieldBg, want 4.5:1", a, b));
        }
        double chip = contrast(L.chipTx, L.chipBg);
        check("C-CONTRAST chipTx", chip >= 4.5, String.format("%.2f:1 on chipBg, want 4.5:1", chip));

        // GateFonts: the face per weight, the resource it asks for, and the fallback.
        android.content.Context fc = new android.content.Context();
        fc.resources.ids.put("space_grotesk_light", 11);
        fc.resources.ids.put("space_grotesk_regular", 12);
        fc.resources.ids.put("inter_regular", 13);
        fc.resources.ids.put("inter_medium", 14);
        check("C-FONTS-WEIGHTS", "font#11".equals(nm(GateFonts.heading(fc, 300)))
                && "font#11".equals(nm(GateFonts.heading(fc, 399))) && "font#12".equals(nm(GateFonts.heading(fc, 400)))
                && "font#13".equals(nm(GateFonts.body(fc, 400))) && "font#13".equals(nm(GateFonts.body(fc, 499)))
                && "font#14".equals(nm(GateFonts.body(fc, 500))), "a weight picked the wrong face");
        check("C-FONTS-LOOKUP", fc.resources.asked.contains("font/space_grotesk_light@com.nowhere.chooser")
                && fc.resources.asked.contains("font/inter_medium@com.nowhere.chooser"), String.valueOf(fc.resources.asked));
        android.content.Context none = new android.content.Context();
        int before = android.util.Log.warned.size();
        check("C-FONTS-FALLBACK", "fallback:sans-serif:300:false".equals(nm(GateFonts.heading(none, 300)))
                && "fallback:sans-serif:500:false".equals(nm(GateFonts.body(none, 500)))
                && android.util.Log.warned.size() == before, "a missing font must fall back to sans-serif at its weight, quietly");
        android.content.Context bad = new android.content.Context();
        bad.resources.ids.put("inter_regular", 13);
        bad.resources.fontThrows = new RuntimeException("not found");
        String got = nm(GateFonts.body(bad, 400));
        check("C-FONTS-THROWS", "fallback:sans-serif:400:false".equals(got)
                && android.util.Log.warned.contains("NowhereChooser|gate font inter_regular|true"),
                got + " " + android.util.Log.warned);

        shade(ctx);

        // NWP-20270101-18: the gate's two-item rows stack only when side by side they do not fit (GateFit).
        check("C-FIT fits", !GateFit.stacks(300, 200, 500), "300 + 200 in 500 must stay side by side");
        check("C-FIT over", GateFit.stacks(300, 201, 500), "300 + 201 in 500 must stack");
        check("C-FIT unmeasured", !GateFit.stacks(10, 10, 0) && !GateFit.stacks(10, 10, -1),
                "a row not measured yet (width 0 or less) must stay side by side");

        System.out.println(failed == 0 ? "GateB3Cases: all cases pass" : "GateB3Cases: " + failed + " case(s) FAILED");
        System.exit(failed == 0 ? 0 : 1);
    }
}
