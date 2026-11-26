package com.nowhere.relay.call;

/**
 * The carrier call on phone A, the SIM's call (docs/call-relay.md 5.1, 5.4). The Android implementation (a later
 * slice) wraps the android.telecom.Call that the chooser's control service holds: Call.answer, Call.disconnect,
 * Call.playDtmfTone, Call.stopDtmfTone and Call.getState. Every method is called on the call path's one execution lane.
 *
 * <p>The leg has three conditions, and two methods tell them apart. A leg that rings or whose answer is still pending
 * is neither up() nor ended(). A connected leg is up(). A leg that has terminated for good is ended(). "Not up" is
 * NOT "ended": an answer can still be pending when answer() returns, and that leg can connect later.
 */
public interface CarrierLeg {

    /**
     * Asks the carrier to answer the ringing call. Phone A calls it only when a phone B has accepted (5.1). The leg
     * can still be connecting when this returns; up() tells when it is connected.
     */
    void answer();

    /**
     * Asks the carrier call to end. It also cancels a pending answer. The leg can still exist when this returns;
     * ended() tells when it is gone.
     */
    void hangUp();

    /** Starts the keypad tone for one digit (0-9, *, #, A-D) in the carrier call. */
    void playDtmf(char digit);

    /** Stops the keypad tone that playDtmf started. */
    void stopDtmf();

    /** True while the carrier call is connected (Call.STATE_ACTIVE). False while it rings or its answer is pending. */
    boolean up();

    /** True once the carrier call has terminated for good (Call.STATE_DISCONNECTED). It never becomes false again. */
    boolean ended();
}
