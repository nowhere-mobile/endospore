package com.nowhere.chooser;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * NWP-20261220-08: the swap's "not on screen" trigger, in the SESSION's chooser process (slice 2 of
 * docs/multi-device-convergence.md, §9.3). ConvergeSwapRelay, in user 0, sends this receiver an explicit broadcast
 * after each landed save and at screen off. The receiver reads the session's own discard list (GET-DISCARD-NOW 0) and
 * sends CONVERGE-SWAP for each lost app that ConvergeSwap.swapNow says is off screen. Each pass reads the screen state
 * itself, whatever sent the trigger: a save can land while the screen stays off, after the screen-off pass found
 * nothing pending.
 *
 * goAsync covers only the GET-DISCARD-NOW read (the agent bounds it at 10 s); the PendingResult is finished before any
 * swap starts. The swaps run on ONE worker thread, one at a time: one CONVERGE-SWAP can take two odRestoreConnWindow
 * bounds (120 s each, core/agent/app_code.go), far past a broadcast's budget. A trigger that arrives while the worker
 * runs is kept (the latest one) and runs after it.
 *
 * The record of swapped apps and used tries is a file in getNoBackupFilesDir(), keyed by the user serial, so a new
 * session on a reused user id starts empty. With NOWHERE_CONVERGE off the agent answers GET-DISCARD-NOW with NONE and
 * refuses CONVERGE-SWAP ("off"), so nothing swaps. Logs carry counts and fixed words only, never a package or label.
 *
 * Not exported: only the chooser sends it, from its own process in user 0 (the SimCaseReceiver pattern).
 */
public final class ConvergeSwapReceiver extends BroadcastReceiver {

    static final String TAG = "NowhereChooser";
    static final int READ_CAP_MS = 12_000;
    /** Two 120 s restore windows and a margin: one swap's whole reply. */
    static final int SWAP_CAP_MS = 250_000;
    static final String STATE_FILE = "converge-swap.state";

    private static final Object LOCK = new Object();
    private static Args sNext; // the latest trigger the worker has not taken yet, under LOCK
    private static final ExecutorService WORKER = Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "nowhere-converge-swap");
        t.setDaemon(true);
        return t;
    });
    private static final AtomicBoolean NO_USM_LOGGED = new AtomicBoolean(false);

    private static final class Args {
        final Context app;
        final List<String> units;

        Args(Context app, List<String> units) {
            this.app = app;
            this.units = units;
        }
    }

    @Override public void onReceive(Context ctx, Intent intent) {
        final Context app = ctx.getApplicationContext();
        final PendingResult pr = goAsync();
        new Thread(() -> {
            List<String> units = null;
            try {
                units = ConvergeSwap.units(DaemonSocket.roundTripLinesOrNull("GET-DISCARD-NOW\n0\n", READ_CAP_MS));
            } catch (Throwable ignore) {
            } finally {
                pr.finish(); // the broadcast ends here: no swap runs under its budget
            }
            if (units != null && !units.isEmpty()) enqueue(app, units);
        }, "nowhere-converge-read").start();
    }

    /** Hand a trigger to the worker. A trigger already waiting is replaced by this newer one; only one worker exists. */
    static void enqueue(Context app, List<String> units) {
        boolean submit;
        synchronized (LOCK) {
            submit = sNext == null;
            sNext = new Args(app, units);
        }
        if (submit) WORKER.execute(ConvergeSwapReceiver::drain);
    }

    private static void drain() {
        Args a;
        synchronized (LOCK) {
            a = sNext;
            sNext = null;
        }
        if (a != null) runPass(a.app, a.units);
    }

    /** One pass, on the worker thread: each pending app that is off screen gets one CONVERGE-SWAP, one at a time. */
    static void runPass(Context app, List<String> units) {
        int pending = 0, swapped = 0, failed = 0, waiting = 0;
        try {
            long serial = userSerial(app);
            if (serial < 0) {
                android.util.Log.w(TAG, "converge-swap: no serial");
                return;
            }
            File f = new File(app.getNoBackupFilesDir(), STATE_FILE);
            ConvergeSwap.State st = ConvergeSwap.decode(readFile(f), serial);
            if (st == null) {
                android.util.Log.w(TAG, "converge-swap: unreadable record");
                return;
            }
            List<String> todo = ConvergeSwap.pending(units, st.swapped, st.attempts);
            pending = todo.size();
            long since = sessionStart(app);
            for (String pkg : todo) {
                // Fresh each time and for every trigger: one swap can take minutes, and the screen or the app on it can
                // change meanwhile. A landed save with the screen off swaps as the screen-off trigger does.
                boolean off = !interactive(app);
                if (!ConvergeSwap.swapNow(pkg, off, usageEvents(app, since))) {
                    waiting++;
                    continue;
                }
                Integer n = st.attempts.get(pkg);
                st.attempts.put(pkg, n == null ? 1 : n + 1);
                if (!writeFile(f, ConvergeSwap.encode(st))) { // a try that cannot be counted is not made
                    failed++;
                    break;
                }
                String r = DaemonSocket.roundTrip("CONVERGE-SWAP\n" + pkg + "\n", SWAP_CAP_MS);
                if (ConvergeSwap.ok(r)) {
                    st.swapped.add(pkg);
                    st.attempts.remove(pkg);
                    writeFile(f, ConvergeSwap.encode(st));
                    swapped++;
                } else {
                    failed++;
                }
            }
        } catch (Throwable t) {
            android.util.Log.w(TAG, "converge-swap: pass error");
        }
        android.util.Log.i(TAG, "converge-swap: pending=" + pending + " swapped=" + swapped + " failed=" + failed
                + " waiting=" + waiting + " (NWP-20261220-08)");
    }

    /** The usage events since the session's start, or null when they cannot be read (no manager, an error). */
    static List<ConvergeSwap.Ev> usageEvents(Context app, long since) {
        android.app.usage.UsageStatsManager usm = app.getSystemService(android.app.usage.UsageStatsManager.class);
        if (usm == null) {
            // Not "no usage": see AppHeld's NULL-manager note. Read as on screen; the screen-off trigger still swaps.
            if (NO_USM_LOGGED.compareAndSet(false, true)) android.util.Log.w(TAG, "converge-swap: no-usage-manager");
            return null;
        }
        try {
            android.app.usage.UsageEvents ev = usm.queryEvents(since, System.currentTimeMillis());
            if (ev == null) return null;
            List<ConvergeSwap.Ev> out = new ArrayList<>();
            android.app.usage.UsageEvents.Event e = new android.app.usage.UsageEvents.Event();
            while (ev.hasNextEvent()) {
                ev.getNextEvent(e);
                out.add(new ConvergeSwap.Ev(e.getPackageName(), e.getClassName(), e.getEventType()));
            }
            return out;
        } catch (Throwable t) {
            return null;
        }
    }

    /** The session's start: this user's creation time (each sign-in creates the user); 0 reads everything. */
    private static long sessionStart(Context app) {
        try {
            android.os.UserManager um = app.getSystemService(android.os.UserManager.class);
            if (um != null) return um.getUserCreationTime(android.os.Process.myUserHandle());
        } catch (Throwable ignore) {
        }
        return 0L;
    }

    private static long userSerial(Context app) {
        try {
            android.os.UserManager um = app.getSystemService(android.os.UserManager.class);
            return um == null ? -1 : um.getSerialNumberForUser(android.os.Process.myUserHandle());
        } catch (Throwable t) {
            return -1;
        }
    }

    /** Screen state; unknown counts as on, so an unknown state never swaps an app the user may be looking at. */
    private static boolean interactive(Context app) {
        try {
            android.os.PowerManager pm = app.getSystemService(android.os.PowerManager.class);
            return pm == null || pm.isInteractive();
        } catch (Throwable t) {
            return true;
        }
    }

    /** The file's text, null when it does not exist. An unreadable file throws, so the pass swaps nothing. */
    private static String readFile(File f) throws java.io.IOException {
        if (!f.exists()) return null;
        return new String(Files.readAllBytes(f.toPath()), StandardCharsets.UTF_8);
    }

    /** Write by temp and rename; false on any failure. */
    private static boolean writeFile(File f, String text) {
        File tmp = new File(f.getPath() + ".tmp");
        try (FileOutputStream os = new FileOutputStream(tmp)) {
            os.write(text.getBytes(StandardCharsets.UTF_8));
            os.getFD().sync();
        } catch (Throwable t) {
            return false;
        }
        return tmp.renameTo(f);
    }
}
