package com.nowhere.napps;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * NWP-20261209-06 (docs/product-decisions.md, 2026-11-17, "nApps gets the mixed look (M) ..."): a row's provenance as
 * badges in a fixed place, and the app page's facts.
 *
 * Before M the row drew one warn-coloured notice string, "Not curated by Nowhere · ⚠ Ads, Tracking · Needs a newer
 * Android", and the size and source as one grey "~46 MB · fdroid" line. M splits them: each notice is its own badge,
 * with the same words, and the size, the source and the grey "In your apps · not on this phone yet" are badges too.
 * The middle dot inside that grey line is part of its words and is never a split point.
 *
 * Pure (java.* only), so core/vendor-common/bin/test-napps-look-java.sh compiles it with its cases under plain javac.
 */
final class NappsBadges {
    private NappsBadges() {}

    /** META: the size and the source (grey on surface2). ACCENT: the grey line and "Curated by nowhere" (accent).
     *  WARN: a notice (warn). */
    enum Kind { META, ACCENT, WARN }

    static final class Badge {
        final String text;
        final Kind kind;

        Badge(String text, Kind kind) {
            this.text = text;
            this.kind = kind;
        }

        @Override public String toString() { return kind + ":" + text; }
    }

    static final String NOT_CURATED = "Not curated by nowhere";
    static final String CURATED = "Curated by nowhere";
    /** At most this many anti-features are named, as before M. */
    static final int MAX_ANTI = 4;

    /** A full-index SEARCH result carries iconRef == pkg (the daemon's marker); a curated entry keeps a data:/https
     *  iconRef. */
    static boolean notCurated(String pkg, String iconRef) {
        return iconRef != null && !iconRef.isEmpty() && iconRef.equals(pkg);
    }

    /** The notices, each its own badge, in the order the old string joined them: not curated, the anti-features (one
     *  badge, "⚠ " then up to MAX_ANTI names joined by ", "), the incompatible reason. Empty when there is none. */
    static List<Badge> notices(boolean notCurated, String[] antiFeatures, String incompat) {
        List<Badge> out = new ArrayList<>();
        if (notCurated) out.add(new Badge(NOT_CURATED, Kind.WARN));
        if (antiFeatures != null && antiFeatures.length > 0) {
            StringBuilder sb = new StringBuilder("⚠ ");
            for (int k = 0; k < antiFeatures.length && k < MAX_ANTI; k++) {
                if (k > 0) sb.append(", ");
                sb.append(antiFeatures[k] == null ? "" : antiFeatures[k]);
            }
            out.add(new Badge(sb.toString(), Kind.WARN));
        }
        if (incompat != null) out.add(new Badge(incompat, Kind.WARN));
        return out;
    }

    /** The row's badges in their fixed order: the size, the source, the grey line, then the notices. */
    static List<Badge> row(long sizeBytes, String source, String grey, List<Badge> notices) {
        List<Badge> out = new ArrayList<>();
        String sz = size(sizeBytes);
        if (sz != null) out.add(new Badge(sz, Kind.META));
        String src = sourceLabel(source);
        if (src != null) out.add(new Badge(src, Kind.META));
        if (grey != null && !grey.isEmpty()) out.add(new Badge(grey, Kind.ACCENT));
        if (notices != null) out.addAll(notices);
        return Collections.unmodifiableList(out);
    }

    /** "~46 MB", or null when the entry states no size. */
    static String size(long sizeBytes) {
        return sizeBytes > 0 ? "~" + humanBytes(sizeBytes) : null;
    }

    /** The catalog's source word as M shows it: "fdroid" is "F-Droid", "nowhere" is "nowhere", "play" is "Google
     *  Play", "bitwarden" is "Bitwarden repo"; any other word as it stands; null for none. "bitwarden" is the source
     *  id of Bitwarden's own F-Droid repository, the first vendor-run repository the index carries
     *  (docs/product-decisions.md 2026-12-01, "nApps lists apps from vendor-run F-Droid repositories ..."; that
     *  decision has nApps name the source on the row and the app page). */
    static String sourceLabel(String source) {
        if (source == null) return null;
        String s = source.trim();
        if (s.isEmpty()) return null;
        switch (s) {
            case "fdroid":  return "F-Droid";
            case "nowhere": return "nowhere";
            case "play":    return "Google Play";
            case "bitwarden": return "Bitwarden repo";
            default:        return s;
        }
    }

    /** The app page's sub-line, "<Category> · <Source>", either half alone when the other is missing, or null. */
    static String pageSubline(String category, String source) {
        String c = category == null ? "" : category.trim();
        String s = sourceLabel(source);
        if (c.isEmpty()) return s;
        return s == null ? c : c + " · " + s;
    }

    /** The app page's facts, value over caption: the download size, the version, and "Pinned" over "signature" only
     *  when the entry pins a signing cert. A fact the entry does not state is left out, never invented. */
    static List<String[]> facts(long sizeBytes, String versionName, String signingCert) {
        List<String[]> out = new ArrayList<>();
        String sz = size(sizeBytes);
        if (sz != null) out.add(new String[] {sz, "download"});
        if (versionName != null && !versionName.trim().isEmpty()) out.add(new String[] {versionName.trim(), "version"});
        if (signingCert != null && !signingCert.trim().isEmpty()) out.add(new String[] {"Pinned", "signature"});
        return out;
    }

    /** The size as nApps has always shown it (StoreActivity.humanBytes before M), binary units. */
    static String humanBytes(long b) {
        if (b <= 0) return "0 B";
        String[] u = {"B", "KB", "MB", "GB"};
        int i = 0;
        double d = b;
        while (d >= 1024 && i < u.length - 1) { d /= 1024; i++; }
        return (d >= 10 || i == 0 ? String.valueOf(Math.round(d)) : String.format("%.1f", d)) + " " + u[i];
    }
}
