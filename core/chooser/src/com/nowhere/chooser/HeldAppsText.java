package com.nowhere.chooser;

/**
 * The body line of Apps this device is holding (NWP-20261218-18). Chester, 2026-11-15: the one bulleted line per held
 * app was "a pointed long list" and "waste of space"; "Can we make this a comma separated list". The per-app Release
 * rows below it stay, because releasing is a per-app choice.
 *
 * It lives here so a javac suite can pin it (core/chooser/test-held-apps-text-java.sh).
 */
final class HeldAppsText {
    private HeldAppsText() {}

    /** The separator between two labels. There is no "and" before the last label. */
    static final String SEP = ", ";

    /**
     * The labels in the given order, joined by {@link #SEP}, with nothing added before, between or after them. A
     * label that holds a comma is kept verbatim. An empty list gives an empty string: the caller then shows its own
     * empty-state text, not a sentence.
     */
    static String join(java.util.List<String> labels) {
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < labels.size(); i++) {
            if (i > 0) sb.append(SEP);
            sb.append(labels.get(i));
        }
        return sb.toString();
    }
}
