import android.app.NotificationManager;
import android.content.Context;
import android.content.pm.PackageManager;
import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * NWP-20270102-18: CredentialService's claims cycle (claimsCycle, announceHolds, writeNoticed, lifted as they are by
 * run.sh) EXECUTED against the Android stubs in stubs/ and scripted AppClaim/AppHeld stubs. The cases pin what a
 * source pin cannot: the noticed file is written before anything is posted, a release beside a refused hold still
 * cancels its notice, a failed post puts the previous file back, a release cancels its notice even when the file
 * cannot be written, a failed post keeps a release pruned, a failed cancel posts nothing and is tried again in the next
 * cycle (RF-006), a pending cancel never hides a later hold of the same app (RF-007), a claim the framework refused or no
 * receipt line records is never announced (RF-008), and two overlapping claims cycles still announce.
 */
public class HoldNoticeCases {
    static int pass = 0, fail = 0;

    static void check(String name, boolean ok) {
        if (ok) { pass++; System.out.println("  ok    " + name); }
        else { fail++; System.out.println("  FAIL  " + name); }
    }

    static List<String> l(String... s) { return new ArrayList<>(Arrays.asList(s)); }

    /** A fresh session: an empty files dir, the notification and package stubs, and every scripted stub reset. */
    static Context fresh() throws Exception {
        Context c = new Context();
        // Not removed here: run.sh points java.io.tmpdir into the directory its EXIT trap removes.
        c.filesDir = Files.createTempDirectory("holdnotice").toFile();
        c.notificationManager = new NotificationManager();
        c.packageManager = new PackageManager();
        c.packageManager.labels.put("com.x", "Notally");
        c.packageManager.labels.put("com.a", "Alpha");
        synchronized (AppHeld.used) { AppHeld.used.clear(); }
        AppHeld.dropOnRefresh = new HashSet<>();
        AppHeld.onRefresh = null;
        AppClaim.claims = new LinkedHashMap<>();
        AppClaim.names = new LinkedHashMap<>();
        AppClaim.receipt = new ArrayList<>();
        AppClaim.applyFn = null;
        android.util.Log.lines.clear();
        return c;
    }

    static NotificationManager nm(Context c) { return (NotificationManager) c.notificationManager; }

    static List<String> events(Context c, String prefix) {
        List<String> out = new ArrayList<>();
        synchronized (nm(c).events) { for (String e : nm(c).events) if (e.startsWith(prefix)) out.add(e); }
        return out;
    }

    static File noticeFile(Context c) { return new File(c.filesDir, AppHoldNotice.FILE); }

    static String read(File f) throws Exception {
        return f.isFile() ? new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8) : null;
    }

    static void write(File f, String text) throws Exception {
        Files.write(f.toPath(), text.getBytes(StandardCharsets.UTF_8));
    }

    static AppClaim.Result applied(List<String> changed, List<String> held, List<String> released) {
        return new AppClaim.Result(AppClaim.APPLIED, changed, l(), held, released);
    }

    public static void main(String[] a) throws Exception {
        System.out.println("== announceHolds (NWP-20270102-18) ==");

        Context c = fresh();
        AppHeld.used.add("com.x");
        AppClaim.claims.put("com.x", "unit-2");
        AppClaim.names.put("com.x", "Pixel 8");
        CsLifted.announceHolds(c, 7, applied(l("com.x"), l("com.x"), l()));
        check("A1 a hold on an app used here posts one notice on nowhere_hold, titled with the holder, auto-cancel",
                events(c, "notify:").equals(l("notify:com.x:Notally is in use on Pixel 8:nowhere_hold:true"))
                        && events(c, "channel:").equals(l("channel:nowhere_hold:Apps in use elsewhere:"
                        + NotificationManager.IMPORTANCE_DEFAULT))
                        && AppHoldNotice.parse(read(noticeFile(c))).equals(new LinkedHashSet<>(l("com.x"))));
        CsLifted.announceHolds(c, 7, applied(l("com.x"), l("com.x"), l()));
        check("A2 the same hold again posts nothing more", events(c, "notify:").size() == 1);
        boolean quiet = true;
        for (String ln : android.util.Log.lines) if (ln.contains("com.x") || ln.contains("Notally") || ln.contains("Pixel")) quiet = false;
        check("A2b the log lines are counts only", quiet && android.util.Log.lines.contains("I hold notice: announced=1 noticed=1 (NWP-20270102-18)"));

        c = fresh();
        AppHeld.used.add("com.x");
        AppClaim.claims.put("com.x", "unit-2");
        File tmp = new File(c.filesDir, AppHoldNotice.FILE + ".tmp");
        check("A3 control: a directory stands where the temporary file goes", tmp.mkdir());
        CsLifted.announceHolds(c, 7, applied(l("com.x"), l("com.x"), l()));
        check("A3 a noticed file that cannot be written posts nothing (no notify, no channel), and logs the fixed line",
                events(c, "notify:").isEmpty() && events(c, "channel:").isEmpty() && read(noticeFile(c)) == null
                        && android.util.Log.lines.equals(l("W hold notice failed: nothing announced (NWP-20270102-18)")));

        c = fresh();
        AppHeld.used.add("com.x");
        AppClaim.claims.put("com.b", "unit-2"); // com.a is no longer claimed elsewhere: it was released
        write(noticeFile(c), "com.a\n");
        // What applyFromFile returns when it released com.a and the framework refused every hold of com.b:
        // the refused group's state and empty changed list, with the release reported beside them.
        CsLifted.announceHolds(c, 7, new AppClaim.Result(AppClaim.ALL_REFUSED, l(), l("com.b"), l(), l("com.a")));
        check("A4 a release beside a refused hold cancels the released app's notice and drops it from the file",
                events(c, "cancel:").equals(l("cancel:com.a")) && events(c, "notify:").isEmpty()
                        && AppHoldNotice.parse(read(noticeFile(c))).isEmpty());

        // An unreadable claim record prunes nothing, so only the release list can cancel the released app's notice.
        c = fresh();
        AppClaim.claims = null;
        write(noticeFile(c), "com.a\n");
        CsLifted.announceHolds(c, 7, new AppClaim.Result(AppClaim.ALL_REFUSED, l(), l("com.b"), l(), l("com.a")));
        check("A4b with the claim record unreadable, the release list alone still cancels the released app's notice",
                events(c, "cancel:").equals(l("cancel:com.a")) && events(c, "notify:").isEmpty());

        c = fresh();
        AppHeld.used.add("com.x");
        AppClaim.claims.put("com.x", "unit-2");
        AppClaim.claims.put("com.q", "unit-2");
        String before = "# noticed\ncom.q\n";
        write(noticeFile(c), before);
        nm(c).failNotify = true;
        CsLifted.announceHolds(c, 7, applied(l("com.x"), l("com.x"), l()));
        check("A5 a post that fails puts the previous noticed file back, byte for byte, and leaves no .tmp",
                before.equals(read(noticeFile(c))) && events(c, "notify:").isEmpty()
                        && !new File(c.filesDir, AppHoldNotice.FILE + ".tmp").exists());
        nm(c).failNotify = false;
        CsLifted.announceHolds(c, 7, applied(l("com.x"), l("com.x"), l()));
        check("A5b so the next cycle announces it", events(c, "notify:").size() == 1);

        // RF-004: a release whose noticed-file write fails still cancels its notice, in that same cycle. AppClaim has
        // already cleared the release from its receipt, so no later cycle reports it again.
        c = fresh();
        write(noticeFile(c), "com.a\n");
        File tmp7 = new File(c.filesDir, AppHoldNotice.FILE + ".tmp");
        check("A6 control: a directory stands where the temporary file goes", tmp7.mkdir());
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l(), l("com.a")));
        check("A6 a release cancels its notice even when the noticed file cannot be written",
                events(c, "cancel:").equals(l("cancel:com.a")) && events(c, "notify:").isEmpty()
                        && android.util.Log.lines.equals(l("W hold notice failed: nothing announced (NWP-20270102-18)")));
        check("A6 control: the directory is removed", tmp7.delete());
        CsLifted.announceHolds(c, 7, applied(l(), l(), l()));
        // The failed write left com.a in the file, so the prune drops it and cancels it once more (RF-006's retry;
        // a second cancel of a gone notice does nothing).
        check("A6b the next cycle posts nothing, needs no release, and drops the package from the file",
                events(c, "cancel:").equals(l("cancel:com.a", "cancel:com.a")) && events(c, "notify:").isEmpty()
                        && AppHoldNotice.parse(read(noticeFile(c))).isEmpty());

        // RF-005: a cycle that releases com.a and fails to post com.x takes back only com.x. com.a stays pruned, so
        // its next hold is announced.
        c = fresh();
        AppHeld.used.add("com.x");
        AppHeld.used.add("com.a");
        AppClaim.claims.put("com.x", "unit-2"); // com.a is no longer claimed elsewhere: it was released
        write(noticeFile(c), "com.a\n");
        nm(c).failNotify = true;
        CsLifted.announceHolds(c, 7, applied(l("com.x", "com.a"), l("com.x"), l("com.a")));
        check("A7 a failed post beside a release cancels the release and keeps it pruned from the file",
                events(c, "cancel:").equals(l("cancel:com.a")) && events(c, "notify:").isEmpty()
                        && AppHoldNotice.parse(read(noticeFile(c))).isEmpty()
                        && !new File(c.filesDir, AppHoldNotice.FILE + ".tmp").exists());
        nm(c).failNotify = false;
        AppClaim.claims.put("com.a", "unit-2");
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l("com.a"), l()));
        check("A7b so the next hold of the released app is announced",
                events(c, "notify:").equals(l("notify:com.a:Alpha is in use on your other device:nowhere_hold:true")));

        // RF-006: a release whose cancel fails, beside a hold of an app used here. The cycle posts nothing, logs the
        // fixed line once, and keeps the released package in the noticed file, so the next cycle cancels it again.
        c = fresh();
        AppHeld.used.add("com.x");
        AppClaim.claims.put("com.x", "unit-2"); // com.a is no longer claimed elsewhere: it was released
        write(noticeFile(c), "com.a\n");
        nm(c).failCancel.add("com.a");
        CsLifted.announceHolds(c, 7, applied(l("com.x", "com.a"), l("com.x"), l("com.a")));
        check("A8 a release whose cancel fails posts nothing, logs the fixed line once, and keeps it PENDING in the file",
                events(c, "notify:").isEmpty() && events(c, "channel:").isEmpty() && events(c, "cancel:").isEmpty()
                        && android.util.Log.lines.equals(l("W hold notice failed: nothing announced (NWP-20270102-18)"))
                        && AppHoldNotice.parse(read(noticeFile(c))).isEmpty()
                        && AppHoldNotice.parsePending(read(noticeFile(c))).equals(new LinkedHashSet<>(l("com.a"))));
        nm(c).failCancel.clear();
        android.util.Log.lines.clear();
        CsLifted.announceHolds(c, 7, applied(l(), l(), l()));
        check("A8b the next cycle, with no release reported, cancels it and drops it from the file",
                events(c, "cancel:").equals(l("cancel:com.a")) && events(c, "notify:").isEmpty()
                        && AppHoldNotice.parse(read(noticeFile(c))).isEmpty()
                        && AppHoldNotice.parsePending(read(noticeFile(c))).isEmpty()
                        && android.util.Log.lines.equals(l("I hold notice: announced=0 noticed=0 (NWP-20270102-18)")));

        // RF-006: a released package that was never in the noticed file, whose cancel fails, is added to the file.
        c = fresh();
        nm(c).failCancel.add("com.a");
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l(), l("com.a")));
        check("A9 a failed cancel of a release not in the file adds it to the file as pending, not as noticed",
                AppHoldNotice.parse(read(noticeFile(c))).isEmpty()
                        && AppHoldNotice.parsePending(read(noticeFile(c))).equals(new LinkedHashSet<>(l("com.a")))
                        && android.util.Log.lines.equals(l("W hold notice failed: nothing announced (NWP-20270102-18)")));

        // RF-007: the released app is held again, by a new holder, in the very next cycle. The pending cancel must not
        // read as a notice of the new hold: one notice is posted, it names the new holder, and its post replaces the
        // stale notice (same tag), so no cancel is needed.
        nm(c).failCancel.clear();
        android.util.Log.lines.clear();
        AppHeld.used.add("com.a");
        AppClaim.claims.put("com.a", "unit-3");
        AppClaim.names.put("com.a", "Pixel 9");
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l("com.a"), l()));
        check("A11 a reacquired app whose last cancel failed is announced once, naming the new holder",
                events(c, "notify:").equals(l("notify:com.a:Alpha is in use on Pixel 9:nowhere_hold:true"))
                        && events(c, "cancel:").isEmpty()
                        && AppHoldNotice.parse(read(noticeFile(c))).equals(new LinkedHashSet<>(l("com.a")))
                        && AppHoldNotice.parsePending(read(noticeFile(c))).isEmpty()
                        && android.util.Log.lines.equals(l("I hold notice: announced=1 noticed=1 (NWP-20270102-18)")));
        CsLifted.announceHolds(c, 7, applied(l(), l(), l()));
        check("A11b and only once", events(c, "notify:").size() == 1);

        // RF-007: the cancel still fails when the app is held again. The post replaces the stale notice, so it does
        // not wait for the cancel.
        c = fresh();
        AppHeld.used.add("com.a");
        nm(c).failCancel.add("com.a");
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l(), l("com.a")));
        AppClaim.claims.put("com.a", "unit-3");
        AppClaim.names.put("com.a", "Pixel 9");
        android.util.Log.lines.clear();
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l("com.a"), l()));
        check("A12 a reacquired app whose stale notice still cannot be cancelled is announced, replacing it",
                events(c, "notify:").equals(l("notify:com.a:Alpha is in use on Pixel 9:nowhere_hold:true"))
                        && AppHoldNotice.parse(read(noticeFile(c))).equals(new LinkedHashSet<>(l("com.a")))
                        && AppHoldNotice.parsePending(read(noticeFile(c))).isEmpty());

        // RF-007: another package's cancel fails in the cycle that holds the app again, so that cycle posts nothing.
        // The app stays pending, and the next cycle, which reports no hold, announces it from the claim record.
        c = fresh();
        AppHeld.used.add("com.a");
        nm(c).failCancel.add("com.a");
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l(), l("com.a")));
        nm(c).failCancel.clear();
        nm(c).failCancel.add("com.x");
        AppClaim.claims.put("com.a", "unit-3");
        AppClaim.receipt.add("com.a"); // the hold landed: only an accepted hold writes a receipt line
        CsLifted.announceHolds(c, 7, applied(l("com.a", "com.x"), l("com.a"), l("com.x")));
        check("A13 a cycle that posts nothing for another failed cancel keeps the reacquired app pending",
                events(c, "notify:").isEmpty()
                        && AppHoldNotice.parse(read(noticeFile(c))).isEmpty()
                        && AppHoldNotice.parsePending(read(noticeFile(c))).equals(new LinkedHashSet<>(l("com.x", "com.a"))));
        nm(c).failCancel.clear();
        CsLifted.announceHolds(c, 7, applied(l(), l(), l()));
        check("A13b the next cycle cancels the other stale notice and announces the reacquired app once",
                events(c, "notify:").equals(l("notify:com.a:Alpha is in use on your other device:nowhere_hold:true"))
                        && events(c, "cancel:").equals(l("cancel:com.x"))
                        && AppHoldNotice.parse(read(noticeFile(c))).equals(new LinkedHashSet<>(l("com.a")))
                        && AppHoldNotice.parsePending(read(noticeFile(c))).isEmpty());

        // RF-007: a pending app that is held again but was never used here gets no notice, and its stale one is
        // cancelled.
        c = fresh();
        nm(c).failCancel.add("com.a");
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l(), l("com.a")));
        nm(c).failCancel.clear();
        AppClaim.claims.put("com.a", "unit-3");
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l("com.a"), l()));
        check("A14 a reacquired pending app not used here is cancelled, not announced",
                events(c, "notify:").isEmpty() && events(c, "cancel:").equals(l("cancel:com.a"))
                        && AppHoldNotice.parsePending(read(noticeFile(c))).isEmpty());

        // RF-008: a pending app is claimed elsewhere again, but the framework REFUSED the hold, so the receipt has no line
        // for it. The claim alone proves no hold: nothing is posted, nothing is noticed, and the stale notice is
        // cancelled. A later hold that the framework accepts is then announced once, naming its holder.
        c = fresh();
        AppHeld.used.add("com.a");
        nm(c).failCancel.add("com.a");
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l(), l("com.a")));
        nm(c).failCancel.clear();
        AppClaim.claims.put("com.a", "unit-3");
        AppClaim.names.put("com.a", "Pixel 9");
        android.util.Log.lines.clear();
        CsLifted.announceHolds(c, 7, new AppClaim.Result(AppClaim.ALL_REFUSED, l(), l("com.a"), l(), l()));
        check("A16 a pending app claimed again whose hold the framework refused is not announced (RF-008)",
                events(c, "notify:").isEmpty() && events(c, "cancel:").equals(l("cancel:com.a"))
                        && AppHoldNotice.parse(read(noticeFile(c))).isEmpty()
                        && AppHoldNotice.parsePending(read(noticeFile(c))).isEmpty()
                        && android.util.Log.lines.equals(l("I hold notice: announced=0 noticed=0 (NWP-20270102-18)")));
        AppClaim.receipt.add("com.a");
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l("com.a"), l()));
        check("A16b the hold the framework then accepts is announced once, naming its holder",
                events(c, "notify:").equals(l("notify:com.a:Alpha is in use on Pixel 9:nowhere_hold:true"))
                        && AppHoldNotice.parse(read(noticeFile(c))).equals(new LinkedHashSet<>(l("com.a"))));
        CsLifted.announceHolds(c, 7, applied(l(), l(), l()));
        check("A16c and only once", events(c, "notify:").size() == 1);

        // RF-008: an unreadable receipt proves no hold either.
        c = fresh();
        AppHeld.used.add("com.a");
        nm(c).failCancel.add("com.a");
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l(), l("com.a")));
        nm(c).failCancel.clear();
        AppClaim.claims.put("com.a", "unit-3");
        AppClaim.receipt = null;
        CsLifted.announceHolds(c, 7, applied(l(), l(), l()));
        check("A17 a pending app claimed again is not announced when the receipt cannot be read (RF-008)",
                events(c, "notify:").isEmpty() && AppHoldNotice.parsePending(read(noticeFile(c))).isEmpty());

        // RF-006: a post fails after another post, and the rollback cannot cancel the first notice. It is still up, so
        // it stays in the noticed file; the one that was never posted is taken back.
        c = fresh();
        AppHeld.used.add("com.x");
        AppHeld.used.add("com.a");
        AppClaim.claims.put("com.x", "unit-2");
        AppClaim.claims.put("com.a", "unit-2");
        nm(c).failNotifyOn = "com.a";
        nm(c).failCancel.add("com.x");
        CsLifted.announceHolds(c, 7, applied(l("com.x", "com.a"), l("com.x", "com.a"), l()));
        check("A10 a notice the rollback cannot cancel stays in the noticed file; the unposted one does not",
                events(c, "notify:").size() == 1
                        && AppHoldNotice.parse(read(noticeFile(c))).equals(new LinkedHashSet<>(l("com.x")))
                        && android.util.Log.lines.equals(l("W hold notice failed: nothing announced (NWP-20270102-18)")));

        // RF-007: a post fails before the reacquired pending app is posted. Its stale notice is still up, so the
        // rollback keeps it pending, and the next cycle announces it from the claim record and the receipt.
        c = fresh();
        AppHeld.used.add("com.a");
        AppHeld.used.add("com.x");
        nm(c).failCancel.add("com.a");
        CsLifted.announceHolds(c, 7, applied(l("com.a"), l(), l("com.a")));
        nm(c).failCancel.clear();
        AppClaim.claims.put("com.x", "unit-2");
        AppClaim.claims.put("com.a", "unit-3");
        AppClaim.receipt.add("com.x");
        AppClaim.receipt.add("com.a"); // both holds landed: each has its receipt line
        nm(c).failNotifyOn = "com.x";
        CsLifted.announceHolds(c, 7, applied(l("com.x"), l("com.x"), l()));
        check("A15 a failed post keeps the reacquired pending app pending",
                events(c, "notify:").isEmpty() && AppHoldNotice.parse(read(noticeFile(c))).isEmpty()
                        && AppHoldNotice.parsePending(read(noticeFile(c))).equals(new LinkedHashSet<>(l("com.a"))));
        nm(c).failNotifyOn = null;
        CsLifted.announceHolds(c, 7, applied(l(), l(), l()));
        check("A15b so the next cycle announces it",
                events(c, "notify:").equals(l("notify:com.a:Alpha is in use on your other device:nowhere_hold:true")));

        System.out.println("== claimsCycle: two overlapping claims kicks (NWP-20270102-18) ==");
        c = fresh();
        final Context cc = c;
        AppHeld.used.add("com.x");
        AppHeld.dropOnRefresh = new HashSet<>(l("com.x")); // the refresh drops an app another device holds
        AppClaim.claims.put("com.x", "unit-2");
        CountDownLatch aApplied = new CountDownLatch(1);
        CountDownLatch refreshed = new CountDownLatch(1);
        AtomicInteger calls = new AtomicInteger();
        AppClaim.applyFn = (ctx, user) -> {
            if (calls.incrementAndGet() == 1) {
                // Thread A: the apply that lands the hold. It waits here for B's refresh; with the cycle serialized,
                // B cannot get that far, and the wait runs out.
                aApplied.countDown();
                try { refreshed.await(800, TimeUnit.MILLISECONDS); } catch (InterruptedException e) { }
                return applied(l("com.x"), l("com.x"), l());
            }
            return applied(l(), l(), l()); // Thread B: the receipt already holds com.x, so nothing new
        };
        AppHeld.onRefresh = refreshed::countDown;
        Thread ta = new Thread(() -> CsLifted.claimsCycle(cc, 10));
        Thread tb = new Thread(() -> CsLifted.claimsCycle(cc, 10));
        ta.start();
        check("C1 control: thread A reached its apply", aApplied.await(5, TimeUnit.SECONDS));
        tb.start();
        ta.join(5000);
        tb.join(5000);
        check("C1 two overlapping claims cycles still announce the hold exactly once",
                !ta.isAlive() && !tb.isAlive() && calls.get() == 2
                        && events(c, "notify:").equals(l("notify:com.x:Notally is in use on your other device:nowhere_hold:true")));

        System.out.println();
        System.out.println("passed " + pass + ", failed " + fail);
        System.exit(fail == 0 ? 0 : 1);
    }
}
