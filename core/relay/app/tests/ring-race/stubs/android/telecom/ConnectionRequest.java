package android.telecom;

import android.os.Bundle;

/** Test stand-in. */
public final class ConnectionRequest {
    private final PhoneAccountHandle account;
    private final Bundle extras;
    public ConnectionRequest(PhoneAccountHandle account, Bundle extras) { this.account = account; this.extras = extras; }
    public PhoneAccountHandle getAccountHandle() { return account; }
    public Bundle getExtras() { return extras; }
}
