import android.content.Context;
import java.io.File;
import java.io.IOException;
import java.nio.charset.Charset;
import java.nio.file.Files;
import java.util.Arrays;
import java.util.LinkedHashSet;

/** NWP-20270107-21: the login-time reconcile (ProfileActivity.reconcilePhantomKeepLines, lifted verbatim by run.sh) after
 *  a save that did not store an app's code. Each case is one sign-in over its own files dir: the kept list, the code list
 *  the last sign-out wrote, the daemon's two answers and PackageManager. Afterwards it reads the four files the reconcile
 *  can write. captureAppDrops never drops a kept package, so a keep line that stays and no Off line mean the app's data
 *  stay in the profile. A FAIL line starts with its case's name, which is how test-appgone-record-java.sh knows that a
 *  mutant was convicted by the case written for it. */
public class PhantomReconcileCases {
    static final String A = "com.example.alpha", B = "com.example.beta", C = "com.example.gamma";
    static final String KEEP = "nowhere-appkeep", CODE = "nowhere-appcode.list", OFF = "nowhere-appoff.list",
            GONE = "nowhere-appgone.list", MISSING = "nowhere-appmissing.list";
    /** A measured #apps head that holds the named packages. */
    static String head(String... pkgs) { return "session=stored;storedMeasured=true;storedApps=" + String.join(",", pkgs); }
    static final String COLD = "session=stored;storedMeasured=false";
    static String line(String pkg) { return pkg + "\t7\t0\tinstalled\t/data/app/x/base.apk\n"; }
    static String lastSave(String parts) { return "LASTSAVE v=1 unsaved=" + parts + " t=1763100000"; }

    static int failed = 0, n = 0;
    static String id = "";
    static File d;
    static Context ctx;

    static void check(boolean c, String what) {
        if (!c) failed++;
        System.out.println((c ? "  ok    " : "  FAIL  ") + id + " " + what);
    }
    static void put(String name, String s) throws IOException {
        Files.write(new File(d, name).toPath(), s.getBytes(Charset.defaultCharset()));
    }
    /** The file's text; null when it is not there; "<dir>" for a directory in its place. */
    static String get(String name) throws IOException {
        File f = new File(d, name);
        if (!f.exists()) return null;
        return f.isDirectory() ? "<dir>" : new String(Files.readAllBytes(f.toPath()), Charset.defaultCharset());
    }
    static void dir(String name) throws IOException {
        if (!new File(d, name).mkdir()) throw new IOException("mkdir " + name);
    }

    /** A new sign-in: A is kept, the #apps head is measured and empty, the daemon says reply to GET-LASTSAVE. */
    static void signIn(File root, String name, String what, String reply) throws IOException {
        id = name;
        System.out.println("== " + name + " " + what);
        d = new File(root, "r" + (++n));
        if (!d.mkdir()) throw new IOException("mkdir " + d);
        ctx = new Context(d);
        android.util.Log.LINES.clear();
        android.util.Log.INFO.clear();
        DaemonSocket.reset();
        DaemonSocket.reply = m -> "GET-LASTSAVE\n".equals(m) ? reply : "ERR";
        DaemonSocket.len = i -> head();
        put(KEEP, A + "\n");
    }
    static void run() {
        ProfileActivity.reconcilePhantomKeepLines(ctx);
        boolean named = false;
        for (String l : android.util.Log.LINES) named |= l.contains("com.example");
        for (String l : android.util.Log.INFO) named |= l.contains("com.example");
        check(!named, "no log line names a package");
    }
    static boolean logged(String what) {
        for (String l : android.util.Log.LINES) if (l.contains(what)) return true;
        return false;
    }
    /** The four files the reconcile can write, null = not there. */
    static void expect(String keep, String off, String gone, String missing, String what) throws IOException {
        String got = Arrays.asList(get(KEEP), get(OFF), get(GONE), get(MISSING)).toString().replace("\n", "|");
        String want = Arrays.asList(keep, off, gone, missing).toString().replace("\n", "|");
        check(got.equals(want), what + (got.equals(want) ? "" : " -- [kept, off, gone, missing] is " + got + ", want " + want));
    }
    static void kept(String what) throws IOException { expect(A + "\n", null, null, A + "\n", what); }
    static void pruned(String what) throws IOException { expect("", A + "\n", A + "\n", null, what); }

    public static void main(String[] args) throws Exception {
        File root = new File(args[0]);

        signIn(root, "T1", "a lost connection: the sign-out listed the app's code, the record says NONE", "NONE");
        put(CODE, line(A));
        run();
        kept("the app stays kept, no Off, no uninstall; only the missing record is written");
        check(DaemonSocket.calls.equals(Arrays.asList("GET-LASTSAVE\n", "SEAL-DELTA\n")),
              "the last save is asked about once, before the store");

        signIn(root, "T2", "no code line, and the save says it left the apps out", lastSave("de=x,apps=failed"));
        put(CODE, line(B));
        run();
        kept("the app stays kept and is recorded as missing");

        signIn(root, "T3", "no code line, and the daemon does not answer", "");
        put(CODE, line(B));
        run();
        kept("the app stays kept and is recorded as missing");

        signIn(root, "T4", "no code line, and only another part was left out, for a cause that holds the letters", lastSave("de=apps-x"));
        put(CODE, line(B));
        run();
        pruned("the app is taken for uninstalled: keep line gone, Off and uninstall recorded");

        signIn(root, "T5", "no code list at all", "NONE");
        run();
        kept("a list that is not there says nothing: the app stays kept");

        signIn(root, "T6", "a directory in the code list's place", "NONE");
        dir(CODE);
        run();
        kept("a list that cannot be read says nothing: the app stays kept");

        signIn(root, "T7", "the second sign-in: both signs are gone, the missing record names the app", "NONE");
        put(CODE, "");
        put(MISSING, A + "\n");
        run();
        kept("the app stays kept");

        signIn(root, "T8", "as T7, and the missing record cannot be read", "NONE");
        put(CODE, "");
        dir(MISSING);
        run();
        expect(A + "\n", null, null, "<dir>", "nothing is written");
        check(logged("missing record is unreadable"), "the log says why");

        signIn(root, "T9", "the wait, and the #apps head is never measured", "NONE");
        put(CODE, line(A));
        DaemonSocket.len = i -> COLD;
        run();
        kept("the app stays kept and is recorded as missing");
        check(DaemonSocket.asked == 6, "the store was asked six times");

        signIn(root, "T9", "the wait, and a sign-out takes the code line before the third ask is measured", "NONE");
        put(CODE, line(A));
        DaemonSocket.len = i -> {
            if (i < 2) return COLD;
            put(CODE, "");
            return head();
        };
        run();
        kept("the app stays kept on what the list said before the wait");
        check("".equals(get(CODE)), "the double did take the code line");

        signIn(root, "T10", "a real phantom: an empty code list and a save that stored the apps", "NONE");
        put(CODE, "");
        run();
        pruned("the app is pruned, with all three records");

        signIn(root, "T11", "the app is back on the phone", "NONE");
        put(MISSING, A + "\n" + B + "\n");
        put(KEEP, A + "\n" + B + "\tondemand\n");
        ctx.pm.installed.add(A);
        ctx.pm.otherUser.add(B);
        run();
        expect(A + "\n" + B + "\tondemand\n", null, null, B + "\n", "its entry is retired; the one only another user has stays");
        check(DaemonSocket.calls.isEmpty(), "with no app absent the daemon is not asked");

        signIn(root, "T11", "the app is back as an On-demand placeholder", "NONE");
        put(MISSING, A + "\n");
        ctx.pm.archived.add(A);
        run();
        expect(A + "\n", null, null, "", "its entry is retired");

        signIn(root, "T11", "PackageManager fails", "NONE");
        put(MISSING, A + "\n");
        ctx.pm.installed.add(A);
        ctx.pm.failing = true;
        run();
        kept("a failure is not a find: the entry stays");

        signIn(root, "T12", "the app is no longer kept", "NONE");
        put(KEEP, B + "\n");
        put(MISSING, A + "\n" + B + "\n");
        put(CODE, "");
        run();
        expect(B + "\n", null, null, B + "\n", "its entry is retired; the one still kept stays, and stays kept");

        signIn(root, "T12", "the kept list cannot be read", "NONE");
        if (!new File(d, KEEP).delete()) throw new IOException("delete " + KEEP);
        dir(KEEP);
        put(MISSING, A + "\n");
        ctx.pm.installed.add(A);
        run();
        expect("<dir>", null, null, A + "\n", "nothing is retired");

        signIn(root, "T13", "the missing record cannot be written", "NONE");
        put(CODE, line(A));
        dir(MISSING + ".tmp");
        dir(MISSING + ".tmp/keep");
        run();
        expect(A + "\n", null, null, null, "the app is still not pruned");
        check(logged("recordMissing"), "the failed write is logged");

        signIn(root, "T14", "one app of each kind: code listed, a phantom, code in the store", "NONE");
        put(KEEP, A + "\n" + B + "\tauto\n" + C + "\tondemand\n");
        put(CODE, line(A) + line(C));
        DaemonSocket.len = i -> head(C);
        run();
        expect(A + "\n" + C + "\tondemand\n", B + "\n", B + "\n", A + "\n" + C + "\n", "only the phantom is pruned");

        id = "R1";
        System.out.println("== R1 the missing record: one line each, no write when nothing changes, counts in the log");
        d = new File(root, "r" + (++n));
        if (!d.mkdir()) throw new IOException("mkdir " + d);
        ctx = new Context(d);
        android.util.Log.LINES.clear();
        android.util.Log.INFO.clear();
        check(StoreInstaller.readMissing(ctx) != null && StoreInstaller.readMissing(ctx).isEmpty(), "no file reads empty, not null");
        StoreInstaller.retireMissing(ctx, Arrays.asList(A));
        check(get(MISSING) == null, "retiring from no file creates none");
        StoreInstaller.recordMissing(ctx, Arrays.asList(A, "", null, " " + B + " "));
        StoreInstaller.recordMissing(ctx, Arrays.asList(B, C));
        check((A + "\n" + B + "\n" + C + "\n").equals(get(MISSING)), "a, b, c once each, in order, blanks skipped");
        check(new LinkedHashSet<>(Arrays.asList(A, B, C)).equals(StoreInstaller.readMissing(ctx)), "readMissing reads them back");
        StoreInstaller.retireMissing(ctx, Arrays.asList(B));
        check((A + "\n" + C + "\n").equals(get(MISSING)), "retireMissing takes only the one it is given");
        check(android.util.Log.LINES.isEmpty() && android.util.Log.INFO.size() == 3, "one count line per write, no warning");
        // from here a write cannot happen: any attempt shows as a log line
        dir(MISSING + ".tmp");
        dir(MISSING + ".tmp/keep");
        StoreInstaller.recordMissing(ctx, null);
        StoreInstaller.recordMissing(ctx, Arrays.asList(A, ""));
        StoreInstaller.retireMissing(ctx, null);
        StoreInstaller.retireMissing(ctx, Arrays.asList(B));
        check(android.util.Log.LINES.isEmpty(), "nothing to add or retire: no write is attempted");
        StoreInstaller.retireMissing(ctx, Arrays.asList(A));
        check((A + "\n" + C + "\n").equals(get(MISSING)) && logged("retireMissing"), "a failed retire is logged and leaves the file");

        id = "R2";
        System.out.println("== R2 a record that cannot be read is null and is never rewritten");
        d = new File(root, "r" + (++n));
        if (!d.mkdir()) throw new IOException("mkdir " + d);
        ctx = new Context(d);
        android.util.Log.LINES.clear();
        dir(MISSING);
        check(StoreInstaller.readMissing(ctx) == null, "readMissing is null");
        StoreInstaller.recordMissing(ctx, Arrays.asList(A));
        StoreInstaller.retireMissing(ctx, Arrays.asList(A));
        check("<dir>".equals(get(MISSING)) && logged("recordMissing") && logged("retireMissing"), "both writers log and write nothing");

        System.out.println(failed == 0 ? "== all reconcile cases pass" : "== " + failed + " reconcile check(s) FAILED");
        System.exit(failed == 0 ? 0 : 1);
    }
}
