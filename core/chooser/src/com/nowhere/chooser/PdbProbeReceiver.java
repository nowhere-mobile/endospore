package com.nowhere.chooser;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.service.persistentdata.PersistentDataBlockManager;
import android.util.Log;

import java.util.concurrent.atomic.AtomicBoolean;

/**
 * NWP-20261205-20: the debug-only persistent-data-block probe verb. The pure half, the run procedure and why this is
 * debug-only are in PdbProbe's header.
 *
 * Not exported and no intent-filter: only root (adb root, `am broadcast -n`) or the chooser itself can reach it. The
 * FIRST statement of onReceive refuses the verb unless ro.debuggable is exactly "1", before any extra, service or
 * thread, so a user build does nothing but log the refusal.
 *
 * One run at a time (BUSY), on a plain new Thread: the binder calls block on a block-device read, so onReceive returns
 * at once and holds no broadcast result.
 */
public final class PdbProbeReceiver extends BroadcastReceiver {

    private static final AtomicBoolean BUSY = new AtomicBoolean(false);

    @Override public void onReceive(Context ctx, Intent intent) {
        if (!PdbProbe.allowed(sysProp("ro.debuggable", "0"))) { Log.i(PdbProbe.TAG, PdbProbe.REFUSED); return; }
        if (!BUSY.compareAndSet(false, true)) {
            Log.i(PdbProbe.TAG, PdbProbe.BUSY);
            return;
        }
        try {
            final Context app = ctx.getApplicationContext();
            final boolean write = PdbProbe.wantsWrite(intent.getStringExtra("op"));
            Thread t = new Thread(() -> {
                try {
                    probe(app, write);
                } catch (Throwable e) {
                    log(PdbProbe.errLine("probe", cls(e)));
                } finally {
                    BUSY.set(false);
                }
            }, PdbProbe.TAG);
            t.start();
        } catch (Throwable e) {
            BUSY.set(false);
            log(PdbProbe.errLine("thread", cls(e)));
        }
    }

    private static void probe(Context app, boolean write) {
        log(PdbProbe.ed25519Line(PdbProbe.ed25519Once()[0], PdbProbe.ed25519Once()[1])); // NWP-20261227-28: check 10, cached
        final PersistentDataBlockManager pdb;
        try {
            pdb = app.getSystemService(PersistentDataBlockManager.class);
        } catch (Throwable e) {
            log(PdbProbe.errLine("svc", cls(e)));
            return;
        }
        if (pdb == null) {
            log(PdbProbe.NO_SERVICE);
            return;
        }
        long max = PdbProbe.ERR;
        try { max = pdb.getMaximumDataBlockSize(); } catch (Throwable e) { log(PdbProbe.errLine("max", cls(e))); }
        long size = PdbProbe.ERR;
        try { size = pdb.getDataBlockSize(); } catch (Throwable e) { log(PdbProbe.errLine("size", cls(e))); }
        byte[] data = null;
        boolean threw = false;
        try { data = pdb.read(); } catch (Throwable e) { threw = true; log(PdbProbe.errLine("read", cls(e))); }
        long lock = PdbProbe.ERR;
        try { lock = pdb.getFlashLockState(); } catch (Throwable e) { log(PdbProbe.errLine("lock", cls(e))); }
        log(PdbProbe.readLine(max, size, PdbProbe.readLen(data, threw), PdbProbe.marker(data), lock));
        if (!write) return;
        if (!PdbProbe.mayWrite(data)) {
            log(PdbProbe.SKIPPED);
            return;
        }
        long wrote = PdbProbe.ERR;
        try { wrote = pdb.write(PdbProbe.MARKER); } catch (Throwable e) { log(PdbProbe.errLine("write", cls(e))); }
        byte[] back = null;
        try { back = pdb.read(); } catch (Throwable e) { log(PdbProbe.errLine("readback", cls(e))); }
        log(PdbProbe.writeLine(wrote, PdbProbe.marker(back)));
    }

    /** Copied from ChooserActivity.sysProp (private there): a denied or empty read returns def. */
    private static String sysProp(String key, String def) {
        try {
            String v = android.os.SystemProperties.get(key, "");
            return (v == null || v.isEmpty()) ? def : v;
        } catch (Throwable t) {
            return def;
        }
    }

    private static String cls(Throwable e) {
        return e.getClass().getSimpleName();
    }

    private static void log(String line) {
        Log.i(PdbProbe.TAG, line);
    }
}
