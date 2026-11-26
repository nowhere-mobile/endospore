package android.telecom;

import android.content.Context;

/** Test stand-in: a Context, as the real Service is. */
public abstract class ConnectionService extends Context {
    public Connection onCreateIncomingConnection(PhoneAccountHandle a, ConnectionRequest r) { return null; }
    public void onCreateIncomingConnectionFailed(PhoneAccountHandle a, ConnectionRequest r) {}
}
