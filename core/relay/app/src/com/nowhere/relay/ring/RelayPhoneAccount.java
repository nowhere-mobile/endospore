package com.nowhere.relay.ring;

import android.content.ComponentName;
import android.content.Context;
import android.telecom.PhoneAccount;
import android.telecom.PhoneAccountHandle;
import android.telecom.TelecomManager;

/**
 * The relay app's one self-managed PhoneAccount (docs/call-relay.md 6.5; NWP-20261217-13). One per app, not one per
 * remote SIM: a self-managed account is not shown in the dialer, and the SIM's label travels with each ring instead.
 * It never sets PhoneAccount's self-managed call-log extra, so a relayed call writes no call-log row on phone B: phone
 * A's record is the record (5.5).
 */
final class RelayPhoneAccount {

    private static final String ACCOUNT_ID = "relay";

    private RelayPhoneAccount() {}

    static PhoneAccountHandle handle(Context ctx) {
        return new PhoneAccountHandle(new ComponentName(ctx, RelayConnectionService.class), ACCOUNT_ID);
    }

    /** Registers (or re-registers, which Telecom treats as an update) the account. */
    static PhoneAccountHandle register(Context ctx) {
        PhoneAccountHandle h = handle(ctx);
        PhoneAccount account = PhoneAccount.builder(h, RingText.TITLE)
                .setCapabilities(PhoneAccount.CAPABILITY_SELF_MANAGED)
                .addSupportedUriScheme(PhoneAccount.SCHEME_TEL)
                .build();
        TelecomManager tm = ctx.getSystemService(TelecomManager.class);
        if (tm == null) throw new IllegalStateException("no telecom");
        tm.registerPhoneAccount(account);
        return h;
    }
}
