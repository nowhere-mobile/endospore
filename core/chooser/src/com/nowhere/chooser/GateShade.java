package com.nowhere.chooser;

import android.content.Context;
import android.widget.TextClock;

/**
 * NWP-20261224-07: the gate's own swipe-down shade, its pure pieces (docs/product-decisions.md 2026-12-03, "the gate's
 * controls move into one swipe-down shade, which adds a brightness control ..."). The shade holds the time and the
 * date, Brightness with Auto (user 0's own setting), then the sun/moon, Owner settings, Help and Settings. It is the
 * gate's view, never the system shade: nothing here or in the shade's builder names the status bar.
 *
 * The words are the decision's ("Brightness", "Auto") or the existing labels of what the shade reaches, joined for the
 * handle's description (#152). Nothing here reads a profile, a field or the daemon, so blind login is unchanged.
 *
 * NWP-20261225-14 (docs/product-decisions.md 2026-12-03, "the gate shade adds a Wi-Fi tile and an Airplane mode tile;
 * Airplane mode leaves gate Settings, Wi-Fi stays there too"): under the time and the date, one row of two tiles, Wi-Fi
 * and Airplane mode. Each tile shows only what the phone READ back: wifiSub and airplaneSub are its subtitles, and
 * wifiSettled bounds the Wi-Fi write's re-read as GateAirplane.settled bounds the airplane one. A network's name is
 * shown, never logged.
 *
 * Compiled off the build host against stubs by core/vendor-common/bin/test-gate-b3-java.sh (GateB3Cases), with
 * GateWifiName and GateAirplane.
 */
final class GateShade {
    private GateShade() {}

    /** The handle's content description: the labels of what it reaches, joined. No new word. */
    static final String HANDLE_DESC = "Owner settings, Help, Settings";
    static final String BRIGHTNESS = "Brightness";
    static final String AUTO = "Auto";

    /** NWP-20261225-14: the Wi-Fi tile's title, and the two subtitles a tile shows for a confirmed state. */
    static final String WIFI = "Wi-Fi";
    static final String ON = "On";
    static final String OFF = "Off";

    /** NWP-20261225-14: how long the Wi-Fi tile re-reads after a write before it gives up. Turning Wi-Fi on takes
     *  longer than airplane mode, so the bound is longer than GateAirplane.READBACK_MS; the pause is GateAirplane's. */
    static final long WIFI_READBACK_MS = 5000;

    /** RF-001: WifiManager's WIFI_STATE_* values (EXTRA_WIFI_STATE), as the platform defines them. */
    static final int WIFI_STATE_DISABLING = 0;
    static final int WIFI_STATE_DISABLED = 1;
    static final int WIFI_STATE_ENABLING = 2;
    static final int WIFI_STATE_ENABLED = 3;

    /** The time: "h:mm" under the 12-hour setting, "HH:mm" under the 24-hour one. */
    static final String TIME_12 = "h:mm";
    static final String TIME_24 = "HH:mm";

    /** NWP-20270101-05: the Brightness bar's range (SeekBar.setMax). */
    static final int SLIDER_MAX = 100;

    /** NWP-20270101-05: the constants of SystemUI's BrightnessUtils curve (the HLG transfer function). */
    static final float GAMMA_R = 0.5f;
    static final float GAMMA_A = 0.17883277f;
    static final float GAMMA_B = 0.28466892f;
    static final float GAMMA_C = 0.55991073f;

    /** NWP-20261206-28: the top edge band's depth, from the top of the gate (just under the status bar). It was 32 dp,
     *  and on lynx 2026120603 a pull from the top did not open the shade: drags starting at 125, 130 and 150 px (screen
     *  y; the status bar ends at 118) opened nothing, from 160, 190 and 200 px they opened. With 96 dp (lynx 2026120604)
     *  every start from 125 to 360 px opens it. Why the upper starts failed under 32 dp is not established. 96 dp takes
     *  the handle, the wordmark bar and a little below it. */
    static final int EDGE_DP = 96;

    /** A swipe opens the shade when it starts inside the top edge band (0..edgePx), has moved down past the touch
     *  slop, and moved more down than sideways. An upward move, a start below the band or a sideways drag never opens
     *  it, so a tap or a horizontal drag on the gate still reaches its own view. */
    static boolean opensOnSwipe(float downY, float dy, float dx, float edgePx, float slopPx) {
        if (downY < 0f || downY > edgePx) return false;
        if (dy <= slopPx) return false;
        return Math.abs(dx) < dy;
    }

    /** NWP-20261206-30: a pull that starts on the status bar at the gate reaches the chooser as one broadcast
     *  (SystemUI's patch systemui-gate-shade-pull.sh, then GateShadePullReceiver). It opens the shade only while the
     *  gate is the foreground screen, its own layout is the one shown, and the shade is not already open;
     *  openGateShade then applies the form lock (mayOpen). */
    static boolean pullOpens(boolean foreground, boolean gateShown, boolean shadeOpen) {
        return foreground && gateShown && !shadeOpen;
    }

    /** NWP-20261215-04: the status-bar pull follows the finger. SystemUI streams each pull as one start, moves and one
     *  end or cancel, each carrying the pull's id (its down time) and a sequence number. A broadcast with no phase is
     *  a SystemUI still on NWP-20261206-30's one broadcast per pull, which opens the shade at once. */
    static final String PULL_OPEN = "open";
    static final String PULL_START = "start";
    static final String PULL_MOVE = "move";
    static final String PULL_END = "end";
    static final String PULL_CANCEL = "cancel";

    /** The broadcast's phase: none is PULL_OPEN (the older SystemUI), one of the four names is itself, anything else
     *  is null and is ignored. */
    static String pullPhase(String raw) {
        if (raw == null) return PULL_OPEN;
        switch (raw) {
            case PULL_START: case PULL_MOVE: case PULL_END: case PULL_CANCEL: return raw;
            default: return null;
        }
    }

    /** Whether the gate takes a streamed pull broadcast: a start always (it begins a new pull); any other phase only
     *  for the pull in hand and only in order, so a late or reordered broadcast, or one from a pull the gate never
     *  started, moves nothing. */
    static boolean pullTakes(String phase, long pull, int seq, long curPull, int lastSeq) {
        if (PULL_START.equals(phase)) return true;
        return pull == curPull && seq > lastSeq;
    }

    /** The shade opens only while the gate's form is not locked (a sign-in, resume or sign-out runs). */
    static boolean mayOpen(boolean formLocked) {
        return !formLocked;
    }

    /** NWP-20261225-13: the shade follows the finger. How long a release, the handle's tap or a close takes to settle
     *  the shade open or closed, in milliseconds. */
    static final long SETTLE_MS = 200;

    /** The scrim's alpha when the shade is fully open; a drag scales it by dragFraction. */
    static final float SCRIM_ALPHA = 0.6f;

    /** How far open the shade is: the drag's travel over the shade's height, clamped to 0..1. A height of 0 or less
     *  (the shade not measured yet) is 0, closed. */
    static float dragFraction(float travelPx, float shadeHeightPx) {
        if (shadeHeightPx <= 0f) return 0f;
        return Math.max(0f, Math.min(1f, travelPx / shadeHeightPx));
    }

    /** NWP-20270101-06: the fling threshold of a release, in dp per second. It is SystemUI's own shade threshold
     *  (FlingAnimationUtils.MIN_VELOCITY_DP_PER_SECOND). The platform's minimum fling (about 131 px/s on lynx) opened
     *  the shade on a short brush down (lynx 2026121502, 2026-12-16). The callers scale it by the display's density. */
    static final float FLING_DP_PER_S = 250f;

    /** NWP-20270101-06: how far open the panel must be, in dp, before a downward fling opens it. The rule, not the
     *  number, is the fix: a brush that moved the panel a few dp settles by the half-way rule. A device check tunes it. */
    static final int FLING_MIN_TRAVEL_DP = 48;

    /** Where a released drag settles. A downward fling (velocity at or past +fling) opens the shade when the panel is
     *  open by minTravel or more (openPx, the value dragFraction is given); an upward fling (at or past -fling) closes
     *  it; every other release opens it at half way or more, else closes it (NWP-20270101-06). */
    static boolean settlesOpen(float fraction, float openPx, float velocityPxPerS, float flingPxPerS, float minTravelPx) {
        if (velocityPxPerS >= flingPxPerS && openPx >= minTravelPx) return true;
        if (velocityPxPerS <= -flingPxPerS) return false;
        return fraction >= 0.5f;
    }

    /** NWP-20261225-13: a swipe up on the open shade starts a drag when it has moved up past the touch slop, more up
     *  than sideways, and the form is not locked. A locked form has already started the shade's close, and a drag
     *  must never cancel that close (a tap and the sideways Brightness drag never start one either). */
    static boolean closesOnSwipe(float dy, float dx, float slopPx, boolean formLocked) {
        if (!mayOpen(formLocked)) return false;
        if (-dy <= slopPx) return false;
        return Math.abs(dx) < -dy;
    }

    /** NWP-20261225-13: the panel's translationY during a drag: where the panel stood when the drag took it, plus the
     *  finger's travel, clamped to -height (closed) .. 0 (open). A drag that takes the panel mid-animation so moves it
     *  from where it is, never from an end. A height of 0 or less (not measured yet) is 0. */
    static float dragTranslation(float startTy, float dy, float shadeHeightPx) {
        if (shadeHeightPx <= 0f) return 0f;
        return Math.max(-shadeHeightPx, Math.min(0f, startTy + dy));
    }

    /** NWP-20261225-13: where a released drag settles. A locked form always closes it; else settlesOpen decides, with
     *  the panel's open extent and the minimum travel of a downward fling (NWP-20270101-06). */
    static boolean releaseOpens(boolean formLocked, float fraction, float openPx, float velocityPxPerS, float flingPxPerS,
            float minTravelPx) {
        return mayOpen(formLocked) && settlesOpen(fraction, openPx, velocityPxPerS, flingPxPerS, minTravelPx);
    }

    /** NWP-20270101-05: the display's brightness (BrightnessInfo's float, min..max) to the bar's position
     *  (0..SLIDER_MAX), as SystemUI's BrightnessUtils.convertLinearToGammaFloat does. It is SystemUI's own mapping, so
     *  the gate's bar and a session's system slider agree. Clamped; a max at or under min is 0. */
    static int toBar(float linear, float min, float max) {
        if (!(max > min)) return 0;
        float norm = (linear - min) / (max - min);
        if (!(norm > 0f)) norm = 0f;
        if (norm > 1f) norm = 1f;
        float x = norm * 12f;
        double g = x <= 1f ? Math.sqrt(x) * GAMMA_R : GAMMA_A * Math.log(x - GAMMA_B) + GAMMA_C;
        long bar = Math.round(g * SLIDER_MAX);
        return (int) Math.max(0L, Math.min(SLIDER_MAX, bar));
    }

    /** NWP-20270101-05: the bar's position (clamped to 0..SLIDER_MAX) to the display's brightness (min..max), as
     *  SystemUI's BrightnessUtils.convertGammaToLinearFloat does. A max at or under min is min. */
    static float toLinear(int bar, float min, float max) {
        if (!(max > min)) return min;
        int b = Math.max(0, Math.min(SLIDER_MAX, bar));
        float x = b / (float) SLIDER_MAX;
        double y = x <= GAMMA_R ? (x / GAMMA_R) * (x / GAMMA_R) : Math.exp((x - GAMMA_C) / GAMMA_A) + GAMMA_B;
        y = Math.max(0.0, Math.min(12.0, y));
        return (float) (min + (max - min) * (y / 12.0));
    }

    /** The shade's time, a TextClock that follows the system's 12/24-hour setting. */
    static TextClock time(Context c) {
        TextClock t = new TextClock(c);
        t.setFormat12Hour(TIME_12);
        t.setFormat24Hour(TIME_24);
        return t;
    }

    /** NWP-20261225-14: the Wi-Fi tile's subtitle from what was read. Off for a read of off; the network's name (or
     *  GateWifiName.FALLBACK when no name is known) for a read of on; GateWifiName.FALLBACK when nothing was read. */
    static String wifiSub(Boolean enabled, String raw) {
        if (enabled == null) return GateWifiName.FALLBACK;
        if (!enabled) return OFF;
        return GateWifiName.label(raw);
    }

    /** RF-001: the Wi-Fi tile's read from one WIFI_STATE_CHANGED broadcast. TRUE for enabled, FALSE for disabled,
     *  null while the radio moves (enabling, disabling) or its state is unknown: the tile then takes no tap. Airplane
     *  mode turns Wi-Fi off and on by itself; this keeps the tile on what the radio reads, so a tap's want is right. */
    static Boolean wifiFromState(int state) {
        if (state == WIFI_STATE_ENABLED) return Boolean.TRUE;
        if (state == WIFI_STATE_DISABLED) return Boolean.FALSE;
        return null;
    }

    /** RF-001: the Wi-Fi tile's own write and the radio's broadcasts, on the UI thread. While a tap's write runs, a
     *  broadcast does not set the tile; the write KEEPS the newest one instead. When the write ends, the tile shows
     *  that broadcast's state if one came, else the write's read back. So airplane mode can move the radio during the
     *  write (or during its network-name read) and the next tap still wants the opposite of the radio's state. */
    static final class WifiWrite {
        private boolean running;
        private Integer heard;

        /** True while a tap's write runs. */
        boolean running() {
            return running;
        }

        /** A tap starts a write. False when one already runs. (end() has forgotten any older broadcast.) */
        boolean begin() {
            if (running) return false;
            running = true;
            return true;
        }

        /** One broadcast. True when the tile takes it now (no write runs); false when the write keeps it. */
        boolean hear(int state) {
            if (!running) return true;
            heard = state;
            return false;
        }

        /** True when a broadcast came while the write ran: end() then returns that state, not the read back. */
        boolean heardDuringWrite() {
            return running && heard != null;
        }

        /** The write ends with its read back (null: unreadable). It returns what the tile shows: the newest broadcast
         *  heard during the write (wifiFromState), else the read back. */
        Boolean end(Boolean seen) {
            Integer h = heard;
            running = false;
            heard = null;
            return h == null ? seen : wifiFromState(h);
        }
    }

    /** NWP-20261225-14: the Wi-Fi write's re-read is done when the read shows the wanted value, or the bound is spent
     *  (a null read never satisfies want). */
    static boolean wifiSettled(boolean want, Boolean seen, long elapsedMs) {
        return (seen != null && seen == want) || elapsedMs >= WIFI_READBACK_MS;
    }

    /** NWP-20261225-14: the Airplane mode tile's subtitle. On or Off only when the read shows the wanted value; else
     *  GateAirplane.toast's words, "The phone didn't confirm the change". */
    static String airplaneSub(boolean want, Boolean seen) {
        if (seen != null && seen == want) return want ? ON : OFF;
        return GateAirplane.toast(want, seen);
    }
}
