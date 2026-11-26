package com.nowhere.napps;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * NWP-20261209-06 (docs/product-decisions.md, 2026-11-17, "nApps gets the mixed look (M) ..."): the thin meter bar
 * under the storage line, amber with " · nearly full" past 80%.
 *
 * nApps holds no billing vocabulary (NWP-20260825-20): INowhereStore.getStorageLine hands over the line READY TO
 * DISPLAY, "Storage: 8.0 GB of 10.0 GB used", formatted by the chooser's ProfileActivity.formatHeadroom, which adds
 * " · nearly full" from strictly more than 80% of the covered bytes (NWP-20261014-35) and " · full" past 100%. So
 * the chooser's suffix is the one authority for amber: the bar turns amber exactly when the line says so, and never
 * from the rounded sizes, which cannot tell 80% from 80% and one byte. The sizes only set how far the bar fills.
 *
 * Pure (java.* only), so core/vendor-common/bin/test-napps-look-java.sh compiles it with its cases under plain javac.
 */
final class NappsMeter {
    static final String NEARLY_FULL = " · nearly full";
    static final String FULL = " · full";

    private static final Pattern LINE =
            Pattern.compile("^Storage: ([0-9]+(?:\\.[0-9]+)?) (B|KB|MB|GB) of ([0-9]+(?:\\.[0-9]+)?) (B|KB|MB|GB) used");

    /** How far the bar fills, 0..1000; -1 when the line names no sizes (no bar is drawn, the line still shows). */
    final int permille;
    /** The bar and the line take the warn colour: the line carries " · nearly full" or " · full". */
    final boolean amber;

    private NappsMeter(int permille, boolean amber) {
        this.permille = permille;
        this.amber = amber;
    }

    static NappsMeter of(String line) {
        if (line == null) return new NappsMeter(-1, false);
        boolean amber = line.contains(NEARLY_FULL) || line.contains(FULL);
        Matcher m = LINE.matcher(line);
        if (!m.find()) return new NappsMeter(-1, amber);
        double used = bytes(m.group(1), m.group(2)), covered = bytes(m.group(3), m.group(4));
        if (!(covered > 0) || used < 0) return new NappsMeter(-1, amber);
        long p = Math.round(used * 1000.0 / covered);
        return new NappsMeter((int) Math.max(0, Math.min(1000, p)), amber);
    }

    /** A displayed size in bytes, binary units as formatHeadroom prints them; -1 when it does not parse. */
    static double bytes(String num, String unit) {
        double v;
        try {
            v = Double.parseDouble(num);
        } catch (NumberFormatException e) {
            return -1;
        }
        switch (unit) {
            case "GB": return v * (1L << 30);
            case "MB": return v * (1L << 20);
            case "KB": return v * (1L << 10);
            case "B":  return v;
            default:   return -1;
        }
    }
}
