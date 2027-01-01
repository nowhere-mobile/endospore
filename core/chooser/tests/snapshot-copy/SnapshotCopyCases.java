/** Cases for SnapshotCopy (NWP-20261027-07, NWP-20261116-22, NWP-20261205-14, NWP-20270108-18). Run by
 *  test-snapshot-copy-java.sh. Exits 1 on any failure. The expected texts are literals, never read back from SnapshotCopy. */
public class SnapshotCopyCases {
    static int fails = 0;

    static void check(boolean ok, String what) {
        if (!ok) { fails++; System.out.println("--- FAIL " + what); }
    }

    static final String CONN = "Couldn't delete it — check your connection and try again.";
    static final String BUSY_DELETE = "This phone is busy right now — nothing was deleted. Try again in a moment.";
    static final String LOST_DELETE = "The phone didn't answer, so the delete may or may not have happened. "
            + "\"Restore a snapshot\" shows what is kept.";
    static final String DEFAULT_RESTORE = "Couldn't restore — check your connection and try again.";
    static final String BUSY_RESTORE = "This phone is busy right now — nothing was restored. Try again in a moment.";
    static final String LOST_RESTORE = "The phone didn't answer, so the restore may or may not have happened. If it "
            + "did, this session ends without saving in a moment and the earlier version loads when you sign in again.";

    /** The delete message before NWP-20261205-14, for two labels. */
    static final String OLD_OCT = "The version saved Oct 3, 4:05 PM will be deleted from your store. This can't be "
            + "undone, and you won't be able to restore it. Your current data and your other saved versions are not "
            + "affected.";
    static final String OLD_EARLIER = "The version saved earlier will be deleted from your store. This can't be "
            + "undone, and you won't be able to restore it. Your current data and your other saved versions are not "
            + "affected.";

    static String join(String label) {
        return SnapshotCopy.confirmContext(label) + " " + String.join(" ", SnapshotCopy.confirmLines());
    }

    static String show(String r) {
        return r == null ? "null" : "'" + r.replace("\n", "\\n") + "'";
    }

    static void reply(String r, String want) {
        String got = SnapshotCopy.deleteReply(r);
        check(want.equals(got), "deleteReply(" + show(r) + ") = '" + got + "' want '" + want + "'");
    }

    static void roll(String r, String want) {
        String got = SnapshotCopy.rollbackReply(r);
        check(want.equals(got), "rollbackReply(" + show(r) + ") = '" + got + "' want '" + want + "'");
    }

    static void counted(long countedAt, long deletedAt, boolean want) {
        check(SnapshotCopy.countedBeforeDelete(countedAt, deletedAt) == want,
                "countedBeforeDelete(" + countedAt + ", " + deletedAt + ") want " + want);
    }

    static void rolled(String r, boolean want) {
        check(SnapshotCopy.rolledBack(r) == want, "rolledBack(" + show(r) + ") want " + want);
    }

    public static void main(String[] a) {
        reply("OK", "Version deleted.");
        reply("OK\n", "Version deleted.");
        reply("BUSY", BUSY_DELETE);
        reply("NOSNAP", "That version is no longer available.");
        reply("LOCAL", "This profile is a throwaway — there's nothing saved to delete.");
        reply("NONE", "No active session.");
        reply("ERR", CONN);
        reply("ERR-ARG", CONN);
        reply("", LOST_DELETE);
        reply("  ", LOST_DELETE);
        reply(null, LOST_DELETE);
        reply("OK-LATER", CONN);
        check(!SnapshotCopy.deleteReply("NOSNAP").equals(CONN), "NOSNAP is not the connection line");
        check(!SnapshotCopy.deleteReply("ERR").equals("Version deleted."), "ERR is not read as OK");

        // NWP-20270108-18: the row while the delete runs. No reply text may equal it, or a finished delete would read as
        // a running one.
        check(SnapshotCopy.DELETING.equals("Deleting…"), "DELETING = '" + SnapshotCopy.DELETING + "'");
        check(!SnapshotCopy.DELETING.matches("(?s).*[0-9].*"), "DELETING holds a digit");
        for (String r : new String[] {"OK", "BUSY", "NOSNAP", "LOCAL", "NONE", "ERR", "ERR-ARG", "", null})
            check(!SnapshotCopy.DELETING.equals(SnapshotCopy.deleteReply(r)), "DELETING is deleteReply(" + show(r) + ")");

        // NWP-20270108-18: the storage count on screen against the last delete.
        check(SnapshotCopy.VERSIONS_RECOUNT.equals("Not counted since your delete"),
                "VERSIONS_RECOUNT = '" + SnapshotCopy.VERSIONS_RECOUNT + "'");
        check(!SnapshotCopy.VERSIONS_RECOUNT.matches("(?s).*[0-9].*"), "VERSIONS_RECOUNT holds a digit");
        counted(1800000000L, 0, false); // no delete in this activity
        counted(1799999999L, 1800000000L, true);
        counted(1800000000L, 1800000000L, false);
        counted(1800000001L, 1800000000L, false);
        counted(0, 1800000000L, false); // an older daemon's count has no time
        counted(0, 0, false);

        // ROLLBACK (handleRollback): every reply but OK gets a toast; only the codes below get their own text.
        roll("LOCAL", "This profile is a throwaway — there's nothing to restore.");
        roll("NOSNAP", "That version is no longer available — pick another.");
        roll("BUSY", BUSY_RESTORE);
        roll("BUSY\n", BUSY_RESTORE);
        roll("NONE", "No active session.");
        roll("", LOST_RESTORE);
        roll("  ", LOST_RESTORE);
        roll(null, LOST_RESTORE);
        roll("ERR", DEFAULT_RESTORE);
        roll("ERR-ARG", DEFAULT_RESTORE);
        roll("NOSNAPX", DEFAULT_RESTORE);
        roll("BUSYX", DEFAULT_RESTORE);
        rolled("OK 3", true);
        rolled("OK", true);
        rolled(" OK 3\n", true);
        rolled("OKAY", false);
        rolled("OK-LATER", false);
        rolled("", false);
        rolled(null, false);
        rolled("ERR", false);

        // Every code handleRollback writes (test-snapshot-copy-java.sh extracts them from main.go) is rendered: OK by
        // rolledBack, ERR by the default line by design, every other code by a text of its own.
        String codes = System.getenv("SNAPSHOT_ROLLBACK_CODES");
        check(codes != null && !codes.trim().isEmpty(), "SNAPSHOT_ROLLBACK_CODES is unset: the code pin did not run");
        if (codes != null) {
            for (String c : codes.trim().split("\\s+")) {
                if (c.isEmpty()) continue;
                if (c.equals("OK")) {
                    check(SnapshotCopy.rolledBack("OK 1") && SnapshotCopy.rolledBack("OK"), "OK is not read as rolled back");
                } else if (!c.equals("ERR")) {
                    check(!SnapshotCopy.rolledBack(c), "handleRollback's " + c + " is read as rolled back");
                    check(!DEFAULT_RESTORE.equals(SnapshotCopy.rollbackReply(c)),
                            "handleRollback's " + c + " falls to the default line");
                }
            }
        }

        check(SnapshotCopy.confirmTitle().equals("Delete this version?"), "title");
        // NWP-20261205-14: the message is a context sentence and two lines on a sheet; joined, they are the earlier
        // message byte for byte, and the checks on that message run over the join.
        check(SnapshotCopy.confirmLines().size() == 2, "two lines");
        check(SnapshotCopy.confirmContext("Oct 3, 4:05 PM").contains("Oct 3, 4:05 PM"), "context names the version");
        check(join("Oct 3, 4:05 PM").equals(OLD_OCT), "join is the earlier message: " + join("Oct 3, 4:05 PM"));
        check(join("earlier").equals(OLD_EARLIER), "join is the earlier message: " + join("earlier"));
        String m = join("Oct 3, 4:05 PM");
        check(m.contains("Oct 3, 4:05 PM"), "message names the version");
        check(m.contains("can't be undone"), "message says it can't be undone");
        String n = join("earlier");
        check(!n.matches("(?s).*[0-9].*"), "message has no digit (no size): " + n);
        String low = n.toLowerCase();
        for (String bad : new String[] {"gb", "mb", "kb", "free", "bytes"})
            check(!low.contains(bad), "message has no size phrase '" + bad + "'");

        if (fails > 0) { System.out.println(fails + " failure(s)"); System.exit(1); }
        System.out.println("ok snapshot copy");
    }
}
