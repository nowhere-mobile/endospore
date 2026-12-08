package com.nowhere.chooser;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.util.Log;

/**
 * NWP-20261206-30: a pull-down on the status bar at the gate. The gate disables the system shade (DISABLE_EXPAND), so
 * SystemUI used to drop a pull that starts on the status bar; its patch editions/diaspore/build/patches/
 * systemui-gate-shade-pull.sh now sends this receiver one explicit broadcast per pull, in user 0. The receiver is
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
        Log.i("NowhereChooser", "gate shade pull received (NWP-20261206-30)");
        ChooserActivity.onGateShadePull();
    }
}
