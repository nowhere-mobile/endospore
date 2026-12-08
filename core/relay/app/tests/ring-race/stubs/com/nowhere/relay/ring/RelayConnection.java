package com.nowhere.relay.ring;

import android.content.Context;
import android.telecom.Connection;

/** Test stand-in for the real RelayConnection: the fields and calls RelayConnectionService uses. */
final class RelayConnection extends Connection {
    final String callId, number, label;
    int endCode = -1;
    boolean active;
    RelayConnection(Context ctx, String callId, String number, String label) {
        this.callId = callId; this.number = number; this.label = label;
    }
    void acceptSent() {}
    void activate() { active = true; }
    void end(int code) { endCode = code; }
}
