import java.io.File;
import java.io.StringReader;
import java.util.*;

/**
 * NWP-20261015-27: AppClaim's claim-record reader, receipt scoping and hold/release diff, executed against the lifted
 * helpers (Lifted). An UNREADABLE record is null and changes nothing; an EMPTY one is the instruction to release.
 * NWP-20261111-16: the receipt is read as strictly (readReceiptFile is null when present but unreadable), and the
 * source checks pin that applyFromFile, the two receipt writers and releaseAll change nothing on that null.
 */
public class AppClaimCases {
    static int pass = 0, fail = 0;

    static void check(String name, boolean ok) {
        if (ok) { pass++; System.out.println("  ok    " + name); }
        else { fail++; System.out.println("  FAIL  " + name); }
    }

    static Map<String, String> parse(String text) throws Exception {
        return Lifted.parseClaims(new StringReader(text));
    }

    static Map<String, String> map(String... kv) {
        Map<String, String> m = new LinkedHashMap<>();
        for (int i = 0; i < kv.length; i += 2) m.put(kv[i], kv[i + 1]);
        return m;
    }

    static List<String> l(String... s) { return new ArrayList<>(Arrays.asList(s)); }

    // Not removed here: run.sh points java.io.tmpdir into the directory its EXIT trap removes.
    static File tmpDir() throws Exception {
        return java.nio.file.Files.createTempDirectory("appclaim").toFile();
    }

    static String src(String path) throws Exception {
        return new String(java.nio.file.Files.readAllBytes(new File(path).toPath()), "UTF-8");
    }

    /** {@code s} with its comments removed; string and char literals are copied verbatim. */
    static String stripComments(String s) {
        StringBuilder out = new StringBuilder();
        int i = 0, n = s.length();
        while (i < n) {
            char c = s.charAt(i);
            if (c == '/' && i + 1 < n && s.charAt(i + 1) == '/') {
                while (i < n && s.charAt(i) != '\n') i++;
            } else if (c == '/' && i + 1 < n && s.charAt(i + 1) == '*') {
                int e = s.indexOf("*/", i + 2);
                i = e < 0 ? n : e + 2;
                out.append(' ');
            } else if (c == '"' || c == '\'') {
                int j = i + 1;
                while (j < n && s.charAt(j) != c) j += s.charAt(j) == '\\' ? 2 : 1;
                j = Math.min(j + 1, n);
                out.append(s, i, j);
                i = j;
            } else {
                out.append(c);
                i++;
            }
        }
        return out.toString();
    }

    /** The braced body of the first declaration starting {@code decl} in comment-free {@code s}; "" when absent. */
    static String body(String s, String decl) {
        int at = s.indexOf(decl);
        if (at < 0) return "";
        int open = s.indexOf('{', at);
        if (open < 0) return "";
        int depth = 0;
        for (int i = open; i < s.length(); i++) {
            char c = s.charAt(i);
            if (c == '"' || c == '\'') {
                int j = i + 1;
                while (j < s.length() && s.charAt(j) != c) j += s.charAt(j) == '\\' ? 2 : 1;
                i = j;
            } else if (c == '{') {
                depth++;
            } else if (c == '}' && --depth == 0) {
                return s.substring(open, i + 1);
            }
        }
        return "";
    }

    /**
     * Every android.util.Log call in comment-free {@code code} whose arguments, string literals removed, name anything
     * but the log class, the tag and the two counts. A Throwable argument is refused too: its message can name a
     * package.
     */
    static List<String> logLeaks(String code) {
        Set<String> ok = new HashSet<>(l("android", "util", "Log", "i", "w", "e", "d", "v", "nAnnounced", "nNoticed"));
        List<String> out = new ArrayList<>();
        int at = 0;
        while ((at = code.indexOf("Log.", at)) >= 0) {
            int open = code.indexOf('(', at);
            int depth = 0, end = -1;
            for (int i = open; i < code.length() && end < 0; i++) {
                char c = code.charAt(i);
                if (c == '"' || c == '\'') {
                    int j = i + 1;
                    while (j < code.length() && code.charAt(j) != c) j += code.charAt(j) == '\\' ? 2 : 1;
                    i = j;
                } else if (c == '(') depth++;
                else if (c == ')' && --depth == 0) end = i;
            }
            String call = code.substring(at, end < 0 ? code.length() : end + 1);
            String bare = call.replaceAll("\"(\\\\.|[^\"\\\\])*\"", "\"\"");
            java.util.regex.Matcher m = java.util.regex.Pattern.compile("[A-Za-z_][A-Za-z0-9_]*").matcher(bare);
            while (m.find()) if (!ok.contains(m.group())) { out.add(call); break; }
            at = end < 0 ? code.length() : end + 1;
        }
        return out;
    }

    public static void main(String[] a) throws Exception {
        System.out.println("== parseClaims: the line rules ==");
        check("a comment, a blank line and a no-tab line are skipped",
                parse("# note\n\nnotab\ncom.a\tunitA\n").equals(map("com.a", "unitA")));
        check("a package containing '/' is skipped",
                parse("com/evil\tunitA\ncom.ok\tunitA\n").equals(map("com.ok", "unitA")));
        check("a line that BEGINS with a tab trims to a no-tab line and is skipped",
                parse("\tunitA\n\tcom.a\n").isEmpty());
        check("pkg and unit with surrounding spaces are trimmed",
                parse("  com.a  \t  unitA  \n").equals(map("com.a", "unitA")));
        Map<String, String> dup = parse("com.a\tunitA\ncom.a\tunitB\n");
        check("a later duplicate keeps one entry", dup.size() == 1 && dup.containsKey("com.a"));
        check("an empty record parses to an empty map", parse("").isEmpty());

        System.out.println("== the agent's format ==");
        // The exact bytes core/agent/app_claim_test.go TestWriteClaimsOut_NamesTheHolderAndIsDeterministic makes
        // writeClaimsOut write (unitB = "bbbb2222"): the header comment, then the sorted held packages.
        String agent = "# pkg\tunit -- written by the seal; empty means nothing is held elsewhere\n"
                + "com.aaa\tbbbb2222\ncom.zzz\tbbbb2222\n";
        Map<String, String> got = parse(agent);
        check("the agent's record parses to its expected map, in order",
                got.equals(map("com.aaa", "bbbb2222", "com.zzz", "bbbb2222"))
                        && new ArrayList<>(got.keySet()).equals(l("com.aaa", "com.zzz")));
        check("the agent's header-only (empty) record parses to an empty map",
                parse("# pkg\tunit -- written by the seal; empty means nothing is held elsewhere\n").isEmpty());

        System.out.println("== readClaimsFile / readClaims / claimedElsewhere ==");
        File dir = tmpDir();
        File f = new File(dir, "nowhere-claims");
        check("an ABSENT record is an empty map, not null", Lifted.readClaimsFile(f) != null && Lifted.readClaimsFile(f).isEmpty());
        try (java.io.FileWriter w = new java.io.FileWriter(f)) { w.write(agent); }
        check("a readable record is read", Lifted.readClaimsFile(f).size() == 2);
        File asDir = new File(dir, "isdir");
        asDir.mkdir();
        check("a DIRECTORY where the record should be is null (unreadable), not empty", Lifted.readClaimsFile(asDir) == null);
        File locked = new File(dir, "locked");
        try (java.io.FileWriter w = new java.io.FileWriter(locked)) { w.write("com.a\tu\n"); }
        locked.setReadable(false, false);
        if (locked.canRead()) {
            System.out.println("  note  chmod 000 case SKIPPED: this process can read an unreadable file (running as root); "
                    + "the directory case above covers null-for-unreadable");
        } else {
            check("a chmod 000 record is null (unreadable), not empty", Lifted.readClaimsFile(locked) == null);
        }
        Lifted.Context ctx = new Lifted.Context();
        ctx.dir = dir;
        check("readClaims reads the record from the files dir", Lifted.readClaims(ctx).equals(map("com.aaa", "bbbb2222", "com.zzz", "bbbb2222")));
        check("claimedElsewhere names the claimed packages",
                Lifted.claimedElsewhere(ctx).equals(new LinkedHashSet<>(l("com.aaa", "com.zzz"))));
        f.delete();
        check("claimedElsewhere of an absent record is empty", Lifted.claimedElsewhere(ctx).isEmpty());
        File ud = tmpDir();
        new File(ud, "nowhere-claims").mkdir();
        Lifted.Context bad = new Lifted.Context();
        bad.dir = ud;
        check("readClaims of an unreadable record is null", Lifted.readClaims(bad) == null);
        check("claimedElsewhere of an unreadable record is EMPTY (a drop set: exclude nothing)",
                Lifted.claimedElsewhere(bad).isEmpty());

        System.out.println("== parseReceipt: scoped by user ==");
        check("a receipt stamped for user 11 reads as empty for user 12",
                Lifted.parseReceipt("#user 11\ncom.a\ncom.b\n", 12).isEmpty());
        check("the matching user's packages are read",
                Lifted.parseReceipt("#user 12\ncom.a\ncom.b\n", 12).equals(l("com.a", "com.b")));
        check("two blocks keep only the matching one",
                Lifted.parseReceipt("#user 11\ncom.a\n#user 12\ncom.b\n", 12).equals(l("com.b"))
                        && Lifted.parseReceipt("#user 11\ncom.a\n#user 12\ncom.b\n", 11).equals(l("com.a")));
        check("user 1 does not match a '#user 11' stamp", Lifted.parseReceipt("#user 11\ncom.a\n", 1).isEmpty());
        check("an empty receipt is empty", Lifted.parseReceipt("", 12).isEmpty());

        System.out.println("== diff: hold / release ==");
        List<List<String>> d = Lifted.diff(map("a", "u", "b", "u"), l("b", "c"));
        check("want {a,b}, have {b,c}: hold [a], release [c]", d.get(0).equals(l("a")) && d.get(1).equals(l("c")));
        d = Lifted.diff(map(), l("b", "c"));
        check("an EMPTY record releases everything held and holds nothing", d.get(0).isEmpty() && d.get(1).equals(l("b", "c")));
        d = Lifted.diff(map("a", "u"), l("a"));
        check("nothing to do when want == have", d.get(0).isEmpty() && d.get(1).isEmpty());
        d = Lifted.diff(map("a", "u"), l());
        check("nothing held yet: hold everything wanted", d.get(0).equals(l("a")) && d.get(1).isEmpty());

        System.out.println("== applyFromFile: an unreadable record changes nothing ==");
        Map<String, String> unreadable = Lifted.readClaims(bad);
        check("the unreadable record is null, so there is no diff to compute", unreadable == null);
        String s = src(a[0]);
        int ap = s.indexOf("Result applyFromFile(");
        int guard = s.indexOf("if (want == null) {", ap);
        int diffCall = s.indexOf("diff(want, have)", ap);
        check("applyFromFile returns on a null record BEFORE it diffs against the receipt",
                ap > 0 && guard > ap && diffCall > guard);

        System.out.println("== readReceiptFile: an unreadable receipt is null, not empty (NWP-20261111-16) ==");
        File absent = new File(tmpDir(), "nowhere-appclaim");
        List<String> c1 = Lifted.readReceiptFile(absent, 11);
        check("C1 an ABSENT receipt is empty, not null", c1 != null && c1.isEmpty());
        File rf = new File(tmpDir(), "nowhere-appclaim");
        try (java.io.FileWriter w = new java.io.FileWriter(rf)) { w.write("#user 11\ncom.a\ncom.b\n"); }
        List<String> as12 = Lifted.readReceiptFile(rf, 12);
        check("C2 a receipt for user 11 read as user 11 gives its packages, read as user 12 gives empty",
                l("com.a", "com.b").equals(Lifted.readReceiptFile(rf, 11)) && as12 != null && as12.isEmpty());
        File rd = new File(tmpDir(), "nowhere-appclaim");
        rd.mkdir();
        // A directory cannot be opened as a file even by root, so unlike chmod 000 this case never skips.
        check("C3 a receipt path that exists but cannot be opened (a directory) is null, not empty",
                Lifted.readReceiptFile(rd, 11) == null);
        // C4 pins shipped behaviour: a read error after a good line PROPAGATES out of the parser, so readReceiptFile's
        // catch turns it into null. A parser that swallowed it would hand back a partial list as the whole receipt.
        java.io.Reader torn = new java.io.Reader() {
            boolean done;
            @Override public int read(char[] b, int off, int len) throws java.io.IOException {
                if (done) throw new java.io.IOException("injected");
                String t = "#user 11\ncom.a\n";
                t.getChars(0, t.length(), b, off);
                done = true;
                return t.length();
            }
            @Override public void close() {}
        };
        boolean threw = false;
        try { Lifted.parseReceipt(torn, 11); } catch (java.io.IOException e) { threw = true; }
        check("C4 parseReceipt(Reader) propagates a read error after one good line", threw);

        System.out.println("== the receipt's callers change nothing on an unreadable read (NWP-20261111-16) ==");
        String code = stripComments(s);
        String af = body(code, "Result applyFromFile(");
        int g = af.indexOf("if (have == null) {");
        int r = g < 0 ? -1 : af.indexOf("return new Result(ERROR", g);
        check("S1 applyFromFile returns ERROR on a null receipt before diff(",
                g >= 0 && r > g && af.indexOf("diff(") > r && af.indexOf("readReceipt(ctx, userId)") >= 0
                        && af.indexOf("readReceipt(ctx, userId)") < g);
        String[][] writers = {
                {"S2 writeReceipt(Context, int, List)",
                        "static void writeReceipt(Context ctx, int userId, java.util.List<String> add)"},
                {"S3 clearReceipt", "static void clearReceipt("}};
        for (String[] w : writers) {
            String b = body(code, w[1]);
            int wg = b.indexOf("if (held == null) {");
            int wr = wg < 0 ? -1 : b.indexOf("return;", wg);
            check(w[0] + " returns on a null read before writeReceipt(ctx, userId, all,",
                    wg >= 0 && wr > wg && b.indexOf("writeReceipt(ctx, userId, all,") > wr);
        }
        String ra = body(code, "static Result releaseAll(");
        int rg = ra.indexOf("if (held == null) {");
        int rr = rg < 0 ? -1 : ra.indexOf("return new Result(ERROR", rg);
        check("S4 releaseAll returns ERROR on a null read, never the 'nothing held' APPLIED",
                rg >= 0 && rr > rg && ra.indexOf("APPLIED") > rr);

        System.out.println("== the holder's name: the third column (NWP-20261125-06, h54 #1) ==");
        String three = "# pkg\tunit -- written by the seal; empty means nothing is held elsewhere\n"
                + "com.a\t  U1  \tPixel 8\ncom.b\tU2\ncom.c\tU3\t\ncom.d\tU4\tbad\u0007name\n";
        check("N1 a 3-column line gives the unit (second column only, trimmed)",
                parse(three).equals(map("com.a", "U1", "com.b", "U2", "com.c", "U3", "com.d", "U4")));
        Map<String, String> names = Lifted.parseClaimNames(new StringReader(three));
        check("N2 a 3-column line gives its name; a 2-column, empty or control-character third column gives none",
                names.equals(map("com.a", "Pixel 8")));
        check("N3 the agent's 2-column record gives no names",
                Lifted.parseClaimNames(new StringReader(agent)).isEmpty());
        File nd = tmpDir();
        Lifted.Context nctx = new Lifted.Context();
        nctx.dir = nd;
        check("N4 an absent record gives no names, never an error", Lifted.readClaimNames(nctx).isEmpty());
        java.nio.file.Files.write(new File(nd, Lifted.CLAIMS).toPath(), three.getBytes("UTF-8"));
        check("N5 readClaimNames reads the record's names", Lifted.readClaimNames(nctx).equals(map("com.a", "Pixel 8")));
        Map<String, List<String>> groups = Lifted.holdGroups(l("a", "b", "c", "d"),
                map("a", "Pixel 8", "b", "Pixel 9", "c", "Pixel 8"), "your other device");
        check("N6 two names give two groups, then the fallback, in first-seen order",
                new ArrayList<>(groups.keySet()).equals(l("Pixel 8", "Pixel 9", "your other device"))
                        && groups.get("Pixel 8").equals(l("a", "c")) && groups.get("Pixel 9").equals(l("b"))
                        && groups.get("your other device").equals(l("d")));
        check("N7 no names give one fallback group",
                Lifted.holdGroups(l("a", "b"), null, "your other device")
                        .equals(Collections.singletonMap("your other device", l("a", "b"))));
        String ap2 = body(code, "Result applyFromFile(");
        check("N8 applyFromFile holds once per group, with HeldElsewhereCopy.WHERE as the fallback",
                ap2.contains("holdGroups(toHold, names, HeldElsewhereCopy.WHERE)")
                        && ap2.contains("hold(ctx, userId, g.getValue(), g.getKey())")
                        && !ap2.contains("\"your other device\""));
        check("N9 the held dialog's title names where it is held",
                body(code, "static Result hold(").contains(".setTitle(\"Held by \" + where)"));

        System.out.println("== the hold notice (NWP-20270102-18) ==");
        Set<String> used = new LinkedHashSet<>(l("com.a", "com.b"));
        check("H1 a held app used here is announced",
                AppHoldNotice.toAnnounce(l("com.a"), used, new LinkedHashSet<String>()).equals(l("com.a")));
        check("H2 a held app never used here is not announced",
                AppHoldNotice.toAnnounce(l("com.z", "com.b"), used, new LinkedHashSet<String>()).equals(l("com.b")));
        check("H3 an app already noticed is not announced again",
                AppHoldNotice.toAnnounce(l("com.a", "com.b"), used, new LinkedHashSet<>(l("com.a"))).equals(l("com.b")));
        check("H3b a package listed twice is announced once, in heldNow's order",
                AppHoldNotice.toAnnounce(l("com.b", "com.a", "com.b"), used, null).equals(l("com.b", "com.a")));
        Set<String> noticed = new LinkedHashSet<>(l("com.a", "com.b"));
        Set<String> pruned = AppHoldNotice.prune(noticed, new LinkedHashSet<>(l("com.b", "com.c")));
        check("H4 prune drops a released package, so its next hold is announced",
                pruned.equals(new LinkedHashSet<>(l("com.b")))
                        && AppHoldNotice.toAnnounce(l("com.a"), used, pruned).equals(l("com.a")));
        check("H4b prune keeps a package still held elsewhere",
                AppHoldNotice.toAnnounce(l("com.b"), used, pruned).isEmpty());
        Set<String> parsed = AppHoldNotice.parse("# header\n\ncom.a\n  com.b  \ncom/evil\nbad\\name\ntwo words\ncom.a\n");
        check("H5 parse skips comments, blank and path-like lines, trims, and keeps one of each",
                new ArrayList<>(parsed).equals(l("com.a", "com.b")));
        check("H5b render then parse gives the same set, and null text is empty",
                AppHoldNotice.parse(AppHoldNotice.render(parsed)).equals(parsed) && AppHoldNotice.parse(null).isEmpty()
                        && AppHoldNotice.render(parsed).startsWith("#"));
        String withPending = "# header\ncom.a\n-com.p\n- com.q\n-com/evil\n--com.r\n-\n";
        check("H5c a pending ('-') line is not noticed, and parsePending reads it without the prefix",
                new ArrayList<>(AppHoldNotice.parse(withPending)).equals(l("com.a"))
                        && new ArrayList<>(AppHoldNotice.parsePending(withPending)).equals(l("com.p")));
        String both = AppHoldNotice.render(new LinkedHashSet<>(l("com.a")), new LinkedHashSet<>(l("com.p", "com.a")));
        check("H5d render writes the pending packages that are not noticed, and parse/parsePending read them back",
                both.endsWith("\ncom.a\n-com.p\n") && AppHoldNotice.parse(both).equals(new LinkedHashSet<>(l("com.a")))
                        && AppHoldNotice.parsePending(both).equals(new LinkedHashSet<>(l("com.p"))));
        check("H6 the title names the holder",
                AppHoldNotice.title("Notally", "Pixel 8").equals("Notally is in use on Pixel 8"));
        check("H6b with no holder name the title says \"your other device\"",
                AppHoldNotice.title("Notally", null).equals("Notally is in use on your other device")
                        && AppHoldNotice.title("Notally", "").equals("Notally is in use on your other device"));
        check("H7 the body, byte for byte",
                AppHoldNotice.body().equals("It opens here once that device releases it, signs out or uninstalls it, "
                        + "or about an hour after that device is switched off."));
        check("H7b the channel and file names",
                AppHoldNotice.CHANNEL.equals("nowhere_hold") && AppHoldNotice.CHANNEL_NAME.equals("Apps in use elsewhere")
                        && AppHoldNotice.FILE.equals("nowhere-appnotice"));

        System.out.println("== the hold notice's callers (NWP-20270102-18) ==");
        String ap3 = body(code, "Result applyFromFile(");
        check("H8 applyFromFile reports held from the hold() results only, on every return after the holds",
                ap3.contains("for (Result h : holds) if (h.state == APPLIED) held.addAll(h.changed);")
                        && ap3.contains("return new Result(APPLIED, changed, refused, held, released);")
                        && !ap3.contains("held.addAll(rel"));
        // applyFromFile itself, lifted, over scripted hold/release/readReceipt (run.sh).
        Lifted.Context rctx = new Lifted.Context();
        rctx.dir = tmpDir();
        java.nio.file.Files.write(new File(rctx.dir, "nowhere-claims").toPath(),
                "com.b\tunit-2\n".getBytes("UTF-8"));
        Lifted.receipt = l("com.a");
        Lifted.releaseFn = pk -> new Lifted.Result(Lifted.APPLIED, new ArrayList<>(pk), l());
        Lifted.holdFn = pk -> new Lifted.Result(Lifted.ALL_REFUSED, l(), new ArrayList<>(pk));
        Lifted.Result r1 = Lifted.applyFromFile(rctx, 10);
        check("R1 a release that landed is reported beside a refused hold; the refused group's state and changed stay",
                r1.state == Lifted.ALL_REFUSED && r1.changed.isEmpty() && r1.refused.equals(l("com.b"))
                        && r1.held.isEmpty() && r1.released.equals(l("com.a")));
        Lifted.holdFn = pk -> new Lifted.Result(Lifted.APPLIED, new ArrayList<>(pk), l());
        Lifted.Result r2 = Lifted.applyFromFile(rctx, 10);
        check("R2 a clean cycle reports held and released apart, and changed as both",
                r2.state == Lifted.APPLIED && r2.held.equals(l("com.b")) && r2.released.equals(l("com.a"))
                        && r2.changed.equals(l("com.b", "com.a")));
        Lifted.releaseFn = pk -> new Lifted.Result(Lifted.ERROR, l(), l());
        Lifted.Result r3 = Lifted.applyFromFile(rctx, 10);
        check("R3 a failed release reports no release, and its own state",
                r3.state == Lifted.ERROR && r3.released.isEmpty() && r3.held.equals(l("com.b")));

        String cs = stripComments(src(a[1]));
        String claims = body(cs, "getBooleanExtra(\"claims\", false)) {");
        String cycle = body(cs, "static void claimsCycle(");
        int pa = cycle.indexOf("AppClaim.applyFromFile(");
        int pn = cycle.indexOf("announceHolds(ctx, userId, applied);");
        int pr = cycle.indexOf("AppHeld.refresh(ctx);");
        check("P1 the claims branch runs claimsCycle, which announces after applyFromFile and before AppHeld.refresh, "
                + "all three under one lock",
                claims.contains("claimsCycle(this, android.os.UserHandle.myUserId());")
                        && !claims.contains("applyFromFile(") && !claims.contains("AppHeld.refresh(")
                        && !claims.contains("announceHolds(")
                        && cycle.startsWith("{\n        synchronized (CLAIMS_CYCLE_LOCK) {")
                        && pa >= 0 && pn > pa && pr > pn && cycle.substring(0, pa).endsWith("AppClaim.Result applied = ")
                        && cycle.indexOf("announceHolds(", pn + 1) < 0);
        String an = body(cs, "static void announceHolds(");
        check("P2 announceHolds reads the held list before posting, and posts with the package as the tag",
                an.indexOf("AppHeld.heldNow(ctx)") > 0 && an.indexOf("nm.notify(e.getKey(), AppHoldNotice.NOTIF_ID,") > an.indexOf("AppHeld.heldNow(ctx)")
                        && an.contains("new java.util.ArrayList<>(applied.held)")
                        && an.contains("AppHoldNotice.toAnnounce(heldAgain, usedHere, noticed)")
                        && an.contains("AppClaim.holdsOnRecord(ctx, userId)")
                        && an.contains("nm.cancel(pkg, AppHoldNotice.NOTIF_ID)") && an.contains(".setAutoCancel(true)"));
        List<String> leaks = logLeaks(claims + cycle + an);
        check("P3 no Log call in the claims branch, claimsCycle or announceHolds prints a package, label or device "
                + "(only literals and the counts)" + (leaks.isEmpty() ? "" : ": " + leaks), !an.isEmpty() && leaks.isEmpty());

        System.out.println();
        System.out.println("passed " + pass + ", failed " + fail);
        System.exit(fail == 0 ? 0 : 1);
    }
}
