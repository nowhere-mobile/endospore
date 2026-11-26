package android.telecom;

import android.os.Bundle;

/** Test stand-in: records what addNewIncomingCall receives; throws when told to. */
public final class TelecomManager {
    public static final String EXTRA_INCOMING_CALL_EXTRAS = "android.telecom.extra.INCOMING_CALL_EXTRAS";
    public PhoneAccountHandle lastAccount;
    public Bundle lastExtras;
    public int calls;
    public boolean refuse;
    public void addNewIncomingCall(PhoneAccountHandle h, Bundle extras) {
        calls++;
        if (refuse) throw new SecurityException("refused");
        lastAccount = h;
        lastExtras = extras;
    }
}
