package com.nowhere.chooser;

import android.app.KeyguardManager;
import android.content.Context;
import android.content.Intent;
import java.io.File;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/** Test doubles: only what HomeRowsNoticeActivity.check() reads. */
final class SignOutGate {
    static volatile boolean out;
    static boolean begun() { return out; }
}

final class LandingLine {
    static final class Sweep {
        static volatile boolean ended;
        static boolean done(long id) { return ended; }
    }
}

/** What the lifted LandingNoticeActivity stands on: the Activity calls and the views its notice code uses. */
class CardDouble {
    static final class View { static final int VISIBLE = 0; }
    static final class Look { final int warn = 0; }
    static final class TextView {
        String text;
        TextView(Object card) {}
        void setText(String s) { text = s; }
        void setTextSize(int v) {}
        void setTextColor(int v) {}
        void setPadding(int l, int t, int r, int b) {}
    }
    static final class Box {
        final List<String> texts = new ArrayList<>();
        void addView(TextView t) { texts.add(t.text); }
        int getChildCount() { return texts.size(); }
        void setVisibility(int v) {}
    }

    final Look look = new Look();
    final Box noticeBox = new Box();
    final long sweep = HomeRowsCheckCases.CARD;
    boolean finishing;

    boolean isFinishing() { return finishing; }
    int dp(int v) { return v; }
    protected void onResume() {}
    protected void onPause() {}
}

/**
 * NWP-20270107-03: HomeRowsNoticeActivity.check() against the real LandingQueue, run by
 * core/chooser/test-home-rows-notice-java.sh. Each case leaves one file and closes the landing card at another point.
 */
public final class HomeRowsCheckCases {
    static final long CARD = 7;
    static int checks = 0, fails = 0;

    /** One phone: the file, what check() started and sent, and what happens at its second look and its broadcast. */
    static final class Phone extends Context {
        final File dir;
        final List<Intent> starts = Collections.synchronizedList(new ArrayList<>());
        volatile int sent, looks;
        volatile boolean locked;
        Runnable atSecondLook = () -> {}, atBroadcast = () -> {};

        Phone(File dir) throws Exception {
            this.dir = dir;
            LandingQueue.resetForTest();
            SignOutGate.out = false;
            LandingLine.Sweep.ended = false;
            Files.write(file().toPath(), "v1 putback=2 notput=1\n".getBytes("UTF-8"));
        }

        File file() { return new File(dir, "nowhere-homerows"); }
        @Override public File getFilesDir() { return dir; }
        @Override public String getPackageName() { return "com.nowhere.chooser"; }
        @Override public <T> T getSystemService(Class<T> c) {
            return c.cast(new KeyguardManager() {
                @Override public boolean isKeyguardLocked() {
                    if (++looks == 2) atSecondLook.run();
                    return locked;
                }
            });
        }
        @Override public void sendBroadcast(Intent i) { sent++; atBroadcast.run(); }
        @Override public void startActivity(Intent i) { starts.add(i); }

        Phone cardUp() {
            LandingQueue.decided(CARD);
            LandingQueue.cardShown(CARD);
            LandingQueue.front(CARD);
            return this;
        }

        Thread check() {
            Thread t = new Thread(() -> HomeRowsNoticeActivity.check(this, 0));
            t.setDaemon(true);
            t.start();
            return t;
        }
    }

    static void ok(String what, boolean cond, Phone p) {
        checks++;
        if (cond) return;
        fails++;
        System.out.println("FAIL C4: " + what + ": starts=" + p.starts.size() + " sent=" + p.sent + " lines="
                + lines() + " file=" + p.file().exists());
    }

    /** The lines a landing card would draw: not the retired ones. */
    static int lines() {
        int n = 0;
        for (String s : LandingQueue.lines()) if (!s.isEmpty()) n++;
        return n;
    }

    /** check() ended: the event was shown by {@code starts} own cards and {@code lines} landing-card lines. */
    static void ended(String what, Thread t, Phone p, int starts, int lines) throws Exception {
        t.join(5000);
        boolean nums = true;
        for (Intent i : p.starts) nums &= i.extras.get("putback") == 2 && i.extras.get("notput") == 1;
        ok(what, !t.isAlive() && p.starts.size() == starts && lines() == lines
                && !p.file().exists() && nums, p);
    }

    /** check() waits: 300 ms later it has started nothing. */
    static void waits(String what, Thread t, Phone p) throws Exception {
        t.join(300);
        ok(what + ", still waiting", t.isAlive() && p.starts.isEmpty(), p);
    }

    static void gone() { LandingQueue.cardGone(CARD); }

    public static void main(String[] a) throws Exception {
        File dir = new File(a[0], "files");
        dir.mkdirs();

        Phone p = new Phone(dir);
        LandingQueue.decided(0);
        ended("no landing card: its own card", p.check(), p, 1, 0);

        p = new Phone(dir).cardUp();
        p.atBroadcast = () -> LandingQueue.drawn(LandingQueue.lines().size());
        ended("a landing card that draws the words: no second card", p.check(), p, 0, 1);

        p = new Phone(dir).cardUp();
        p.atSecondLook = HomeRowsCheckCases::gone;
        ended("the landing card closes between the placement and the delivery", p.check(), p, 1, 0);

        p = new Phone(dir).cardUp();
        p.atBroadcast = HomeRowsCheckCases::gone;
        ended("the landing card closes before the broadcast reaches it", p.check(), p, 1, 0);

        p = new Phone(dir).cardUp();
        Thread t = p.check();
        waits("a landing card that is closing", t, p);
        gone();
        ended("a landing card that is closing, then gone", t, p, 1, 0);

        p = new Phone(dir).cardUp();
        p.atSecondLook = () -> LandingLine.Sweep.ended = true;
        t = p.check();
        waits("the sweep ends between the placement and the delivery", t, p);
        gone();
        ended("the sweep ends, then the landing card closes", t, p, 1, 0);

        p = new Phone(dir).cardUp();
        t = p.check();
        waits("a sign-out during the wait", t, p);
        SignOutGate.out = true;
        gone();
        ended("a sign-out begins during the wait: no card", t, p, 0, 0);

        p = new Phone(dir).cardUp();
        p.atBroadcast = () -> {
            gone();
            LandingQueue.cardShown(CARD);
            LandingQueue.front(CARD);
            LandingQueue.drawn(LandingQueue.lines().size());
        };
        ended("the landing card closes and is reopened at once: its own card, and not on the reopened one", p.check(), p, 1, 0);

        // The person reads the words, closes the landing card and reopens it from the progress notification.
        p = new Phone(dir).cardUp();
        LandingQueue.addLine("last save", 0);
        p.atBroadcast = () -> {
            LandingQueue.addLine("skip", 5);
            LandingQueue.drawn(LandingQueue.lines().size());
        };
        ended("the landing card draws the words between two other lines", p.check(), p, 0, 3);
        LandingQueue.cardGone(CARD + 1);
        ok("another sweep's card closes: the words stay", !LandingQueue.lines().get(1).isEmpty(), p);
        gone();
        LandingQueue.cardShown(CARD);
        LandingQueue.front(CARD);
        ok("a landing card reopened after it showed the words: not shown again, the other lines stay",
                LandingQueue.lines().equals(java.util.Arrays.asList("last save", "", "skip")), p);
        LandingQueue.drawn(LandingQueue.lines().size());

        // A later save's event is a new one: the reopened card shows it, and a card reopened after that does not.
        Files.write(p.file().toPath(), "v1 putback=2 notput=1\n".getBytes("UTF-8"));
        p.looks = 0;
        p.atBroadcast = () -> LandingQueue.drawn(LandingQueue.lines().size());
        ended("the next event goes into the reopened landing card", p.check(), p, 0, 3);
        ok("the next event has its words", !LandingQueue.lines().get(3).isEmpty(), p);
        gone();
        LandingQueue.cardShown(CARD);
        ok("the next event is not shown again either", LandingQueue.lines().get(3).isEmpty(), p);

        // The real landing card's notice code. The person pauses the sweep and presses Home; a save's event comes. The
        // sweep never ends, so nothing would close the landing card: the event must not wait for it.
        p = new Phone(dir).cardUp();
        LandingNoticeActivity card = new LandingNoticeActivity();
        card.sync();
        card.onResume();
        card.onPause();
        p.atBroadcast = card::sync;
        ended("the landing card is behind the home screen, its sweep paused: its own card at once", p.check(), p, 1, 0);
        SignOutGate.out = true;
        gone();
        ok("a sign-out after that loses nothing: the card was shown", p.starts.size() == 1, p);

        p = new Phone(dir).cardUp();
        LandingNoticeActivity back = new LandingNoticeActivity();
        back.onResume();
        back.onPause();
        p.atBroadcast = back::sync;
        ended("the landing card is behind the home screen again", p.check(), p, 1, 0);
        back.onResume();
        back.sync();
        ok("the person comes back to the landing card: the words are not on it", back.noticeBox.texts.isEmpty(), p);

        p = new Phone(dir).cardUp();
        LandingNoticeActivity left = new LandingNoticeActivity();
        left.onResume();
        p.atBroadcast = () -> { left.onPause(); left.sync(); left.onResume(); left.sync(); };
        ended("the person leaves the landing card before it drew the words: its own card", p.check(), p, 1, 0);
        ok("the words are not on the landing card as well", left.noticeBox.texts.isEmpty(), p);

        // The landing card is decided but still coming up: the wait comes before the delete.
        p = new Phone(dir);
        LandingQueue.decided(CARD);
        t = p.check();
        waits("the landing card is coming up", t, p);
        ok("the file is in place during that wait", p.file().exists(), p);
        LandingQueue.cardShown(CARD);
        LandingNoticeActivity up = new LandingNoticeActivity();
        p.atBroadcast = up::sync;
        up.onResume();
        ended("the landing card came up: the words go into it, no second card", t, p, 0, 1);

        p = new Phone(dir);
        LandingQueue.decided(CARD);
        t = p.check();
        waits("the landing card is coming up again", t, p);
        SignOutGate.out = true;
        LandingQueue.cardShown(CARD);
        LandingQueue.front(CARD);
        t.join(5000);
        ok("a sign-out during that wait: nothing shown, the file stays for the save",
                !t.isAlive() && p.starts.isEmpty() && lines() == 0 && p.file().exists(), p);

        // A landing card in front that never draws the words does not hold them.
        p = new Phone(dir).cardUp();
        int line = LandingQueue.fold("words", id -> true);
        ok("a landing card that never draws the words gives them back in time",
                line == 0 && !LandingQueue.awaitDrawn(line, 50) && lines() == 0, p);

        p = new Phone(dir).cardUp();
        LandingNoticeActivity front = new LandingNoticeActivity();
        front.onResume();
        p.atBroadcast = front::sync;
        ended("the landing card in front draws the words: no second card", p.check(), p, 0, 1);

        p = new Phone(dir).cardUp();
        LandingNoticeActivity closing = new LandingNoticeActivity();
        closing.onResume();
        closing.finishing = true;
        p.atBroadcast = closing::sync;
        t = p.check();
        waits("the landing card in front is closing", t, p);
        gone();
        ended("the landing card in front closed: its own card", t, p, 1, 0);

        p = new Phone(dir);
        p.locked = true;
        t = p.check();
        t.join(5000);
        ok("locked: nothing shown, the file stays", !t.isAlive() && p.starts.isEmpty() && p.file().exists(), p);

        System.out.println((fails == 0 ? "ok " : "FAILED ") + (checks - fails) + "/" + checks + " check() cases");
        if (fails != 0) System.exit(1);
    }
}
