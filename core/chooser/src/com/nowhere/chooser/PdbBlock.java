package com.nowhere.chooser;

import android.content.Context;
import android.service.persistentdata.PersistentDataBlockManager;

/**
 * NWP-20261230-13: FleetStore's Block over PersistentDataBlockManager, the proven call shape of PdbProbeReceiver.probe
 * (getSystemService(PersistentDataBlockManager.class), read(), write(byte[]) returning an int). NOTHING CALLS THIS YET.
 * It only delegates: it never logs and never calls wipe() (docs/fleet-lock-design.md section 2.4). FleetStore holds
 * the rules; this adapter compiles only in the full chooser build (`m NowhereChooser`), not in a javac suite.
 */
final class PdbBlock implements FleetStore.Block {

    private final PersistentDataBlockManager pdb;

    private PdbBlock(PersistentDataBlockManager pdb) {
        this.pdb = pdb;
    }

    /** The block, or null when the service does not exist (ro.frp.pst empty) or the lookup throws. */
    static FleetStore.Block of(Context c) {
        PersistentDataBlockManager m;
        try {
            m = c.getSystemService(PersistentDataBlockManager.class);
        } catch (Throwable t) {
            return null;
        }
        return m == null ? null : new PdbBlock(m);
    }

    @Override
    public byte[] read() {
        return pdb.read();
    }

    @Override
    public int write(byte[] data) {
        return pdb.write(data);
    }
}
