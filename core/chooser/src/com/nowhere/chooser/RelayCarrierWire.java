package com.nowhere.chooser;

/**
 * NWP-20261223-04 (call relay R5a, phone A's carrier leg, docs/call-relay.md 6.1): the wire between the chooser's
 * RelayCarrierHost and the relay app's ChooserCarrierLeg. Pure java.lang, so core/vendor-common/bin/
 * test-relay-calls-java.sh compiles it unchanged.
 *
 * The relay app binds com.nowhere.chooser/.RelayCarrierHost in user 0 with the ring's call id (32 lowercase hex,
 * RelayCalls.isId) in the extra EXTRA_CALL, and sends Messenger messages. Each message carries replyTo, the relay
 * app's Messenger. Client to host: MSG_ANSWER, MSG_HANGUP, MSG_DTMF (arg1 = the digit) and MSG_DTMF_STOP. Host to
 * client: MSG_STATE, arg1 STATE_PENDING (rings, or the answer is pending), STATE_UP or STATE_ENDED.
 *
 * The codes are fixed numbers, never ordinals. The relay app keeps its own copy in
 * core/relay/app/src/com/nowhere/relay/call/CarrierWire.java, and core/relay/app/test-call-path-java.sh compares
 * every code of the two copies.
 */
final class RelayCarrierWire {
    private RelayCarrierWire() {}

    static final String EXTRA_CALL = "call";

    static final int MSG_ANSWER = 1;
    static final int MSG_HANGUP = 2;
    static final int MSG_DTMF = 3;
    static final int MSG_DTMF_STOP = 4;
    static final int MSG_STATE = 10;

    static final int STATE_PENDING = 0;
    static final int STATE_UP = 1;
    static final int STATE_ENDED = 2;

    /** The wire state of a Telecom call state. The caller passes Call.STATE_ACTIVE and Call.STATE_DISCONNECTED, so this
     *  class needs no Android type. Only ACTIVE is up and only DISCONNECTED is ended: HOLDING, DISCONNECTING and every
     *  other state are pending ("not up is NOT ended", CarrierLeg). */
    static int wireState(int telecomState, int stateActive, int stateDisconnected) {
        if (telecomState == stateActive) return STATE_UP;
        if (telecomState == stateDisconnected) return STATE_ENDED;
        return STATE_PENDING;
    }

    /** A keypad digit the carrier call can play: 0-9, *, # and A-D. */
    static boolean digitOk(char d) {
        return (d >= '0' && d <= '9') || d == '*' || d == '#' || (d >= 'A' && d <= 'D');
    }

    /** A MSG_DTMF arg1 that is exactly one digitOk char (an int past a char is refused, never narrowed). */
    static boolean digitArgOk(int arg) {
        return arg >= 0 && arg <= Character.MAX_VALUE && digitOk((char) arg);
    }

    /** Whether the host hangs the carrier call up when the relay app dies (docs/call-relay.md 6.4): only a call the
     *  relay app answered, and only while it has not ended. The audio mode's death handler restores the mode when the
     *  relay app dies, and a relayed call still up would then play the far end into phone A's room. */
    static boolean hangUpOnClientDeath(boolean answeredForRelay, int wireState) {
        return answeredForRelay && wireState != STATE_ENDED;
    }
}
