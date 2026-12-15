package com.nowhere.chooser;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.util.Log;

/**
 * NWP-20261206-30: a pull-down on the status bar at the gate. The gate disables the system shade (DISABLE_EXPAND), so
 * SystemUI used to drop a pull that starts on the status bar; its patch editions/diaspore/build/patches/
 * systemui-gate-shade-pull.sh now streams each pull to this receiver as explicit broadcasts (NWP-20261215-04: start,
 * a move per frame, then end or cancel; before that, one broadcast per pull), in user 0. The receiver is
 * exported only behind android.permission.STATUS_BAR_SERVICE, a signature permission SystemUI holds, so no app can
 * send it. It acts only in user 0 and only through ChooserActivity.onGateShadePull, which opens the shade on the
 * foreground gate's own screen by the same path as the handle's tap. It logs a fixed line, nothing else.
 */
public class GateShadePullReceiver extends BroadcastReceiver {
    static final String ACTION = "com.nowhere.chooser.action.GATE_SHADE_PULL";

    @Override
    public void onReceive(Context context, Intent intent) {
        if (intent == null || !ACTION.equals(intent.getAction())) return;
        if (android.os.Process.myUserHandle().getIdentifier() != 0) return;
        // NWP-20261215-04: the streamed pull's phase and travel (GateShade.pullPhase; no phase = the older SystemUI's one
        // broadcast). The line names the phase only, and not each move: a pull sends one per frame.
        String phase = intent.getStringExtra("phase");
        if (!GateShade.PULL_MOVE.equals(phase)) {
            Log.i("NowhereChooser", "gate shade pull " + GateShade.pullPhase(phase) + " received (NWP-20261215-04)");
        }
        ChooserActivity.onGateShadePull(phase, intent.getFloatExtra("dy", 0f), intent.getFloatExtra("vy", 0f),
                intent.getLongExtra("pull", -1L), intent.getIntExtra("seq", 0));
    }
}
