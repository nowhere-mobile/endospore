package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/**
 * "Delete from store" on a folder row of "What's using your space" (NWP-20261218-14; docs/product-decisions.md
 * 2026-11-01, h51 #4). Pure: no Android. It reads the daemon's DELETE-MEDIA-FOLDER query reply
 * ({@code OK <token> <count>}, then one {@code <path-hex> <bytes> <parked> <unsaved>} line per file of the folder) and
 * decides the set to delete: the folder's files minus parked data waiting for its install and minus anything changed
 * since the last save. The confirmation's size is that set's bytes, and an empty set offers no Delete.
 * Any malformed reply is no plan at all, so a partial reply can never enable Delete.
 */
final class DeleteFolderPlan {
    // The action and the decided confirmation (h51 #4). The words are drafts Chester checks on the release
    // candidate (docs/product-decisions.md, 2026-11-20).
    static final String LINK = "Delete from store";
    static final String DELETE = "Delete";
    static final String CANCEL = "Cancel";
    static final String NOTHING = "Nothing in this folder can be deleted from your store now";
    static final String FAILED = "Couldn't delete from your store — try again";
    static final String CHANGED = "This folder changed — open it again to delete";

    static final int MAX_FILES = 4096;

    /** The token the apply must send back. */
    final String token;
    /** Files in the set to delete. */
    final int count;
    /** The set's saved bytes: the size the confirmation names. */
    final long bytes;
    /** Files of the folder left out: parked or changed since the last save. */
    final int kept;
    /** The set's paths, relative to the media root, in reply order: only these are rescanned after the delete. */
    final List<String> rels;

    private DeleteFolderPlan(String token, int count, long bytes, int kept, List<String> rels) {
        this.token = token;
        this.count = count;
        this.bytes = bytes;
        this.kept = kept;
        this.rels = Collections.unmodifiableList(rels);
    }

    /** True when a folder row shows Delete from store: its store figure is measured and holds something. The
     *  files outside every folder (the daemon's "") are a folder row too. The tap then asks for the plan. */
    static boolean rowOffer(long store, boolean measured) {
        return measured && store > 0;
    }

    /** True when the confirmation offers Delete: the set holds at least one file. */
    boolean offer() {
        return count > 0;
    }

    /** The plan of a query reply, or null for anything that is not a whole, well-formed reply. */
    static DeleteFolderPlan parse(String reply) {
        if (reply == null) return null;
        String[] ls = reply.split("\n", -1);
        int end = ls.length;
        while (end > 0 && ls[end - 1].isEmpty()) end--;
        if (end == 0) return null;
        String[] h = ls[0].split(" ", -1);
        if (h.length != 3 || !"OK".equals(h[0]) || !isHex(h[1]) || h[1].length() != 64) return null;
        long n = digits(h[2]);
        if (n < 0 || n > MAX_FILES || n != end - 1) return null;
        Set<String> seen = new HashSet<>();
        int count = 0, kept = 0;
        long bytes = 0;
        List<String> rels = new ArrayList<>();
        for (int i = 1; i < end; i++) {
            String[] f = ls[i].split(" ", -1);
            if (f.length != 4 || f[0].isEmpty() || f[0].length() % 2 != 0 || !isHex(f[0])) return null;
            if (!seen.add(f[0])) return null;
            long b = digits(f[1]);
            if (b < 0) return null;
            int parked = flag(f[2]), unsaved = flag(f[3]);
            if (parked < 0 || unsaved < 0) return null;
            if (parked == 1 || unsaved == 1) {
                kept++;
                continue;
            }
            if (bytes > Long.MAX_VALUE - b) return null;
            bytes += b;
            count++;
            rels.add(new String(unhex(f[0]), StandardCharsets.UTF_8));
        }
        return new DeleteFolderPlan(h[1], count, bytes, kept, rels);
    }

    /** The decided confirmation's title, the folder named by its row title. */
    static String title(String folderTitle) {
        return "Delete " + folderTitle + " from your store?";
    }

    /** The decided confirmation's body; {@code size} is this plan's bytes, formatted. */
    static String body(String size) {
        return "Its " + size + " of files are removed from this phone and every other phone when you next save. "
                + "This cannot be undone. What your plan counts then takes a few days to drop, because recent "
                + "backups are kept for a while.";
    }

    /** The apply request for this plan and folder (the folder on its own line, never on the verb line). */
    String applyRequest(String folder) {
        return "DELETE-MEDIA-FOLDER\napply\n" + folder + "\n" + token + "\n";
    }

    /** The query request for a folder. */
    static String queryRequest(String folder) {
        return "DELETE-MEDIA-FOLDER\nquery\n" + folder + "\n";
    }

    /** The absolute paths of the set under {@code root} (the session's external storage directory), for the
     *  MediaStore rescan after the delete: a scan of a path that no longer exists drops its MediaStore row, and the
     *  files left out (parked, changed since the save) are never scanned. */
    String[] scanPaths(String root) {
        String[] out = new String[rels.size()];
        for (int i = 0; i < out.length; i++) out[i] = root + "/" + rels.get(i);
        return out;
    }

    /** Files an apply reply ({@code OK <deleted> <skipped> <failed>}) deleted; -1 for any other reply. */
    static long deleted(String reply) {
        if (reply == null) return -1;
        String[] f = reply.trim().split(" ", -1);
        if (f.length != 4 || !"OK".equals(f[0])) return -1;
        long d = digits(f[1]);
        if (d < 0 || digits(f[2]) < 0 || digits(f[3]) < 0) return -1;
        return d;
    }

    /** The toast for an apply reply. */
    static String applyMessage(String reply, int planned) {
        long d = deleted(reply);
        if (d > 0) return "Deleted " + d + " of " + planned + " files from your store at your next save";
        if (reply != null && "ERR-PLAN".equals(reply.trim())) return CHANGED;
        return FAILED;
    }

    private static boolean isHex(String s) {
        if (s.isEmpty()) return false;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
        }
        return true;
    }

    private static byte[] unhex(String s) {
        byte[] b = new byte[s.length() / 2];
        for (int i = 0; i < b.length; i++) b[i] = (byte) Integer.parseInt(s.substring(2 * i, 2 * i + 2), 16);
        return b;
    }

    private static int flag(String s) {
        if ("0".equals(s)) return 0;
        if ("1".equals(s)) return 1;
        return -1;
    }

    private static long digits(String s) {
        if (s.isEmpty() || s.length() > 18) return -1;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c < '0' || c > '9') return -1;
        }
        return Long.parseLong(s);
    }
}
