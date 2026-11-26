package com.nowhere.chooser;

/**
 * NWP-20261211-15: the name the Wi-Fi row of Gate settings shows (docs/product-decisions.md 2026-11-20, Gate settings:
 * "Wi-Fi, which names the network it is on"). ChooserActivity reads the SSID of the connected network from the device
 * owner's configured-network list, by the connected network id, on a background thread (getSSID is location-gated), and
 * passes it here. Pure java.lang, so GateSettingsCardsCases compiles it as-is (core/chooser/tests/gate-settings-cards).
 */
final class GateWifiName {
    private GateWifiName() {}

    /** The row's line when no network name is known: the subtitle the row had before the redesign. */
    static final String FALLBACK = "Join a network";

    /** raw without one pair of surrounding quotes; FALLBACK for null, empty or "<unknown ssid>". */
    static String label(String raw) {
        if (raw == null) return FALLBACK;
        String s = raw;
        if (s.length() >= 2 && s.charAt(0) == '"' && s.charAt(s.length() - 1) == '"') s = s.substring(1, s.length() - 1);
        if (s.isEmpty() || "<unknown ssid>".equals(s)) return FALLBACK;
        return s;
    }
}
