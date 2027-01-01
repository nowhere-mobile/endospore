// SignOutWaitCases -- NWP-20270107-07: runs the sign-out screen's poll loop and its SEAL-STATUS reader against a
// scripted daemon and a clock that only the script and the loop's own sleep move. test-seal-progress-java.sh lifts both
// out of ProfileActivity.java into SignOutLifted (doLogoffImpl from `boolean sealFailed` to the end of its `while`
// block, sealStatus(String[]), sealReasonOf and the ten readers) and compiles them with SignOutWait, RestorePhase and
// SweepEstimate as they are, the android.* names from stubs/. The expected texts without a time are origin/main's at
// da1242da7. Prints `ok   <name>` or `FAIL <name>: got ... want ...`; exits 1 on any failure.
package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.List;

public final class SignOutWaitCases {
    private static final String FIRST = "Logging off tester…";
    private static final String KEEP = "\n\nKeep this screen open until it's done.\nLeaving now can lose your latest changes.";
    private static final String KIND = "KIND logoff\n";
    private static final String EST0 = "EST 96000 150000 0\n";
    private static final String BARE = "SEALING \n";
    private static final String APPS = "SEALING save 12582912 41943040 apps\n";
    private static final String APPS_TEXT = "Save 1 of 2\nSaving your apps…\n12 MB of 40 MB";
    private static final String VAULT = "SEALING save 5242880 10485760 vault\n";
    private static final String VAULT_TEXT = "Saving your files…\n5.0 MB of 10 MB";
    private static int cases = 0, fails = 0;

    private static void eq(String name, Object got, Object want) {
        cases++;
        if (got == null ? want == null : got.equals(want)) { System.out.println("ok   " + name); return; }
        fails++;
        System.out.println("FAIL " + name + ": got " + show(got) + " want " + show(want));
    }

    private static String show(Object o) { return o == null ? "null" : "\"" + o.toString().replace("\n", "\\n") + "\""; }

    /** One run of the lifted loop over the replies: how it ended, and everything the screen was told. */
    private static final class Run {
        final SignOutLifted pa = new SignOutLifted();
        final TextView tv = new TextView(FIRST);
        final SealBar bar = new SealBar();
        String end;
        long took;

        Run(Object... replies) {
            DaemonSocket.script(replies);
            long t0 = android.os.SystemClock.now;
            try {
                pa.loop(tv, bar);
                end = pa.sealFailed ? "FAILED " + pa.failWhy + "/" + pa.failReason : "LEFT " + pa.partial;
            } catch (ScriptEnd e) {
                end = "STILL WAITING";
            }
            took = android.os.SystemClock.now - t0;
        }

        /** The newest text the screen drew, "" when it drew none. */
        String text() { return tv.drawn.isEmpty() ? "" : tv.drawn.get(tv.drawn.size() - 1); }
    }

    /** What the screen draws: the size it stands at, the text, and the muted part's two spans. */
    private static String drawn(int sp, String text, String muted) {
        int a = text.length(), b = a + muted.length();
        return sp + "|" + text + muted + "| size0.55@" + a + "-" + b + " color-7829368@" + a + "-" + b;
    }

    private static Object[] seq(Object... parts) {
        List<Object> out = new ArrayList<>();
        for (Object p : parts) {
            if (p instanceof Object[]) out.addAll(java.util.Arrays.asList((Object[]) p)); else out.add(p);
        }
        return out.toArray();
    }

    /** n polls in a row without an answer. */
    private static Object[] lost(int n) {
        Object[] a = new Object[n];
        java.util.Arrays.fill(a, Reply.LOST);
        return a;
    }

    private static void waits() {
        Run r = new Run(VAULT, Reply.LOST, VAULT, "DONE\n");
        eq("W1 one lost poll between two SEALING replies stays", r.end + " after " + r.took, "LEFT  after 1200");
        eq("W1 the lost poll draws nothing", r.tv.drawn.size(), 2);
        r = new Run(VAULT, Reply.LOST);
        eq("W1 the screen keeps its last words", r.end + " " + r.text(), "STILL WAITING " + drawn(26, VAULT_TEXT, KEEP));
        r = new Run(Reply.LOST, VAULT);
        eq("W2 a lost first poll stays", r.end + " " + r.text(), "STILL WAITING " + drawn(26, VAULT_TEXT, KEEP));
        r = new Run(seq(lost(150), VAULT, lost(150)));
        eq("W3 150 lost, one answer, 150 lost stays", r.end, "STILL WAITING");
        r = new Run(seq(VAULT, lost(150)));
        eq("W4 150 lost polls in a row stay", r.end, "STILL WAITING");
        r = new Run(seq(VAULT, lost(151), VAULT));
        eq("W4 the 151st in a row leaves", r.end + " after " + r.took, "LEFT  after " + (400 + 60_000));
        eq("W4 it leaves with nothing more drawn", r.tv.drawn.size(), 1);
        r = new Run(VAULT, new Reply(null, 120_000, false), VAULT);
        eq("W5 two minutes, then one lost poll, stays", r.end, "STILL WAITING");
        r = new Run(new Reply(null, 8000, false), new Reply(null, 60_000, false));
        eq("W6 the run starts when its first missing answer comes back", r.end + " after " + r.took, "LEFT  after 68400");
        eq("W7 DONE", new Run("DONE\n").end, "LEFT ");
        eq("W7 DONE PARTIAL", new Run(VAULT, "DONE PARTIAL:apps=refused\n").end, "LEFT apps=refused");
        eq("W7 FAILED", new Run(VAULT, "FAILED\n").end, "FAILED /null");
        eq("W7 FAILED REFUSED", new Run("FAILED REFUSED\n").end, "FAILED REFUSED/null");
        eq("W7 FAILED NOCREDIT with its reason", new Run(VAULT, "FAILED NOCREDIT\nREASON Your credit ran out.\n").end,
                "FAILED NOCREDIT/Your credit ran out.");
    }

    private static void times() {
        long[] at = {0, 30_000, 90_000, 100_000, 150_001};
        String[] words = {"About 2–3 minutes left", "About 1–2 minutes left", "About a minute left", "Less than a minute left",
                "Taking longer than usual"};
        for (int i = 0; i < at.length; i++) {
            String est = "EST 96000 150000 " + at[i] + "\n";
            eq("T1 before any byte count, elapsed " + at[i], new Run(BARE + KIND + est).text(), drawn(28, FIRST, "\n" + words[i]));
            eq("T2 with a byte count, elapsed " + at[i], new Run(VAULT + KIND + est).text(),
                    drawn(26, VAULT_TEXT, "\n" + words[i] + KEEP));
            eq("T3 after a byte count, elapsed " + at[i], new Run(VAULT + KIND, BARE + KIND + est).text(),
                    drawn(26, VAULT_TEXT, "\n" + words[i] + KEEP));
        }
        Run r = new Run(BARE + KIND + EST0, BARE + KIND + EST0);
        eq("T4 elapsed 0 twice draws the same line", r.tv.drawn,
                java.util.Arrays.asList(drawn(28, FIRST, "\n" + words[0]), drawn(28, FIRST, "\n" + words[0])));
        eq("T5 no bar before the first byte count", r.bar.log.toString(), "");
        r = new Run(BARE + KIND + EST0, APPS + KIND + EST0, BARE + KIND + "EST 96000 150000 30000\n", VAULT + KIND + EST0);
        eq("T6 a whole sign-out's texts", r.tv.drawn, java.util.Arrays.asList(
                drawn(28, FIRST, "\n" + words[0]),
                drawn(26, APPS_TEXT, "\n" + words[0] + KEEP),
                drawn(26, APPS_TEXT, "\n" + words[1] + KEEP),
                drawn(26, "Save 2 of 2\n" + VAULT_TEXT, "\n" + words[0] + KEEP)));
        eq("T6 the bar moves with byte counts only", r.bar.log.toString(), " vis0 4:0.51 vis0 reset 0:0.65");
        r = new Run(VAULT + KIND + EST0, VAULT + KIND);
        eq("T7 a reply without EST shows no old time", r.text(), drawn(26, VAULT_TEXT, KEEP));
    }

    /** No EST line, an older agent or a reply that is only its first line: origin/main's texts, without a time. */
    private static void without() {
        for (String tail : new String[]{"", KIND}) {
            String n = tail.isEmpty() ? "line 1 alone" : "KIND only";
            Run r = new Run(BARE + tail, "SEALING prepare 0 0 vault\n" + tail, APPS + tail, BARE + tail, VAULT + tail,
                    "SEALING sizes 3 9 media\n" + tail, "SEALING prepare 1 2\n" + tail);
            eq("N1 the texts, " + n, r.tv.drawn, java.util.Arrays.asList(
                    drawn(26, APPS_TEXT, KEEP),
                    drawn(26, "Save 2 of 2\n" + VAULT_TEXT, KEEP),
                    drawn(26, "Save 2 of 2\nPreparing your photos & media…", KEEP),
                    drawn(26, "Save 2 of 2\nPreparing your data…\n1 KB of 1 KB", KEEP)));
            eq("N1 the bar, " + n, r.bar.log.toString(), " vis0 4:0.51 vis0 reset 0:0.65 vis0 2:0.10");
        }
    }

    private static String[] read(int slots, Object reply) {
        String[] rep = new String[slots];
        java.util.Arrays.fill(rep, "old");
        DaemonSocket.script(reply);
        String st = SignOutLifted.sealStatus(rep);
        String[] out = new String[slots + 2];
        out[0] = st;
        System.arraycopy(rep, 0, out, 1, slots);
        out[slots + 1] = "lines=" + LocalSocket.last.lines;
        return out;
    }

    private static void reads() {
        String full = APPS + KIND + EST0;
        String apps = APPS.trim();
        eq("R1 one slot reads line 1 only", String.join("|", read(1, full)), apps + "|null|lines=1");
        eq("R1 two slots read to the end", String.join("|", read(2, full + "LATER x\n")), apps + "|null|EST 96000 150000 0|lines=4");
        for (int n = 1; n <= 2; n++) {
            eq("R2 FAILED reads REASON, " + n + " slot(s)", String.join("|", read(n, "FAILED NOCREDIT\nREASON No credit.\nEST 1 2 3\n")),
                    "FAILED NOCREDIT|No credit.|" + (n == 2 ? "null|" : "") + "lines=2");
        }
        eq("R3 DONE reads line 1 only", String.join("|", read(2, "DONE\n" + EST0)), "DONE|null|null|lines=1");
        eq("R4 cut after line 1", String.join("|", read(2, new Reply(APPS, 0, true))), apps + "|null|null|lines=1");
        eq("R4 cut after KIND", String.join("|", read(2, new Reply(APPS + KIND, 0, true))), apps + "|null|null|lines=2");
        eq("R5 a cut reply still draws its saving line", new Run(new Reply(APPS + KIND, 0, true)).text(), drawn(26, APPS_TEXT, KEEP));
        String[] bad = {"EST 96000 150000", "EST 1 2", "EST 96000 150000 0 5", "EST 96000 150000 x", "EST 96000 150000 -1",
                "EST -96000 150000 0", "EST 150000 96000 0", "EST 96000 96000 0", "EST 0 150000 0", "EST ",
                "EST 96000 150000 99999999999999999999"};
        for (String b : bad) {
            eq("R6 no time from \"" + b + "\"", new Run(VAULT + KIND + b + "\n").text(), drawn(26, VAULT_TEXT, KEEP));
            eq("R6 nothing drawn without a byte count from \"" + b + "\"", new Run(BARE + KIND + b + "\n").tv.drawn.size(), 0);
        }
        eq("R7 no line", SignOutWait.line(null), "");
    }

    public static void main(String[] args) {
        waits();
        times();
        without();
        reads();
        System.out.println(cases + " cases, " + fails + " failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}

/** The script ran out: the loop is still polling. An Error, so that the reader's catch (Exception) lets it through. */
final class ScriptEnd extends Error { }

/** One scripted reply: its text (null: no answer), how long it took, and whether the read fails after the text. */
final class Reply {
    static final Reply LOST = new Reply(null, 0, false);
    final String text;
    final long tookMs;
    final boolean cut;

    Reply(String text, long tookMs, boolean cut) { this.text = text; this.tookMs = tookMs; this.cut = cut; }
}

final class DaemonSocket {
    private static final java.util.ArrayDeque<Reply> replies = new java.util.ArrayDeque<>();

    static void script(Object... rs) {
        replies.clear();
        for (Object r : rs) replies.add(r instanceof Reply ? (Reply) r : new Reply((String) r, 0, false));
    }

    static LocalSocket connect() {
        if (replies.isEmpty()) throw new ScriptEnd();
        Reply r = replies.poll();
        android.os.SystemClock.now += r.tookMs;
        return r.text == null ? null : new LocalSocket(r);
    }
}

/** Serves one line per read, so `lines` counts the lines the reader asked for. */
final class LocalSocket {
    static LocalSocket last;
    int lines;
    private final byte[] all;
    private final boolean cut;
    private int at;

    LocalSocket(Reply r) {
        all = r.text.getBytes(java.nio.charset.StandardCharsets.UTF_8);
        cut = r.cut;
        last = this;
    }

    void setSoTimeout(int ms) { }
    void close() { }
    java.io.OutputStream getOutputStream() { return new java.io.ByteArrayOutputStream(); }

    java.io.InputStream getInputStream() {
        return new java.io.InputStream() {
            @Override public int read() { throw new IllegalStateException("one byte at a time"); }
            @Override public int read(byte[] b, int off, int len) throws java.io.IOException {
                if (at == all.length) {
                    if (cut) throw new java.io.IOException("the reply was cut");
                    return -1;
                }
                int n = 0;
                while (at < all.length) {
                    b[off + n++] = all[at++];
                    if (all[at - 1] == '\n') break;
                }
                lines++;
                return n;
            }
        };
    }
}

/** The loop's Thread: this package's class hides java.lang's, and its sleep moves the clock. */
final class Thread {
    static void sleep(long ms) throws InterruptedException { android.os.SystemClock.now += ms; }
}

/** So that a mutant that logs the time compiles, and the pin convicts it. */
final class Log {
    static int i(String tag, String msg) { return 0; }
}

final class TextView {
    final List<String> drawn = new ArrayList<>();
    private CharSequence text;
    private int sp = 28;

    TextView(String first) { text = first; }
    CharSequence getText() { return text; }
    void setTextSize(int unit, float size) { sp = (int) size; }
    void setText(CharSequence t) {
        text = t;
        drawn.add(sp + "|" + t + "|" + (t instanceof android.text.SpannableString ? ((android.text.SpannableString) t).spans : ""));
    }
}

final class SealBar {
    final StringBuilder log = new StringBuilder();
    void setVisibility(int v) { log.append(" vis").append(v); }
    void reset() { log.append(" reset"); }
    void set(int seg, float f) { log.append(String.format(java.util.Locale.ROOT, " %d:%.2f", seg, f)); }
}
