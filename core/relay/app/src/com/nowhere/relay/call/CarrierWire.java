package com.nowhere.relay.call;

/**
 * NWP-20261223-04 (call relay R5a, phone A's carrier leg, docs/call-relay.md 6.1): the relay app's copy of the wire to
 * the chooser's RelayCarrierHost, and the leg's state. java.lang only.
 *
 * <p>The codes are fixed numbers, never ordinals, and must equal those of
 * core/chooser/src/com/nowhere/chooser/RelayCarrierWire.java: test-call-path-java.sh compares every code of the two
 * copies. Client to host: MSG_ANSWER, MSG_HANGUP, MSG_DTMF (arg1 = the digit) and MSG_DTMF_STOP, each with replyTo.
 * Host to client: MSG_STATE with arg1 STATE_PENDING, STATE_UP or STATE_ENDED.
 */
public final class CarrierWire {
    private CarrierWire() {}

    /** The host service, in user 0. */
    public static final String HOST_PACKAGE = "com.nowhere.chooser";
    public static final String HOST_CLASS = "com.nowhere.chooser.RelayCarrierHost";

    /** The bind intent's extra: the ring's call id. */
    public static final String EXTRA_CALL = "call";

    public static final int MSG_ANSWER = 1;
    public static final int MSG_HANGUP = 2;
    public static final int MSG_DTMF = 3;
    public static final int MSG_DTMF_STOP = 4;
    public static final int MSG_STATE = 10;

    public static final int STATE_PENDING = 0;
    public static final int STATE_UP = 1;
    public static final int STATE_ENDED = 2;

    /** A ring's call id as the agent mints it: 32 lowercase hex characters. */
    public static boolean callIdOk(String s) {
        if (s == null || s.length() != 32) return false;
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
        }
        return true;
    }

    /** A keypad digit the carrier call can play: 0-9, *, # and A-D. */
    public static boolean digitOk(char d) {
        return (d >= '0' && d <= '9') || d == '*' || d == '#' || (d >= 'A' && d <= 'D');
    }

    /**
     * The carrier leg's state as the host reports it (CarrierLeg): neither up nor ended while the call rings or its
     * answer is pending, up while connected, ended for good once it terminated. "Not up" is NOT "ended". Used on the
     * call path's one lane only.
     */
    public static final class Leg {
        private boolean up;
        private boolean ended;

        /** One MSG_STATE arg1. STATE_ENDED latches ended for good; STATE_UP sets up unless ended; STATE_PENDING clears
         *  up and never clears ended. Any other value changes nothing. */
        public void onState(int state) {
            if (state == STATE_ENDED) {
                ended = true;
                up = false;
            } else if (state == STATE_UP) {
                if (!ended) up = true;
            } else if (state == STATE_PENDING) {
                up = false;
            }
        }

        /** The host's service disconnected, or the bind failed, before STATE_ENDED: the leg is ended. The chooser hangs
         *  the call up on our death anyway, and a leg whose host is gone cannot be answered. */
        public void endedOnDisconnect() {
            ended = true;
            up = false;
        }

        public boolean up() {
            return up;
        }

        public boolean ended() {
            return ended;
        }
    }
}
