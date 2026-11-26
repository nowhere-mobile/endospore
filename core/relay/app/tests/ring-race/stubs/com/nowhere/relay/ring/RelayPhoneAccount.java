package com.nowhere.relay.ring;

import android.content.Context;
import android.telecom.PhoneAccountHandle;

/** Test stand-in for the real RelayPhoneAccount. */
final class RelayPhoneAccount {
    static PhoneAccountHandle register(Context ctx) { return new PhoneAccountHandle(); }
}
