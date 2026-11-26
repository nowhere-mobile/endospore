package com.nowhere.relay.call;

/**
 * One phone's end of the path between phone A and phone B (docs/call-relay.md 5.2). The network implementation
 * (R5b: libwebrtc, the Noise handshake, ICE) plugs in here; the tests join two ends in one process.
 *
 * <p>Audio frames and control events are separate calls: a control event is never encoded as audio. What arrives at
 * the far end is delivered as a method call on its state machine: a frame to {@code onFrame}, ACCEPTED to
 * {@link PhoneACall#onAccepted}, MUTE and UNMUTE to {@link PhoneACall#onMute} and {@link PhoneACall#onUnmute}, a
 * digit to {@link PhoneACall#onDtmf}, HANGUP to {@link PhoneACall#onHangUp}, and ENDED to
 * {@link PhoneBCall#onEnded}. Any send can throw when the path is gone; the state machines catch it, and the loss
 * rule ({@link LossRule}) ends a call whose path is gone.
 */
public interface MediaLink {

    /** The control events that carry no argument. DTMF and ENDED have their own typed calls. */
    enum Control { ACCEPTED, MUTE, UNMUTE, HANGUP }

    /** Sends one audio frame. The frame belongs to the caller: an implementation that keeps it copies it. */
    void send(byte[] frame);

    /** Sends a control event. */
    void sendControl(Control control);

    /** Sends a keypad digit (phone B to phone A). */
    void sendDtmf(char digit);

    /** Sends the end of the call and its reason (phone A to phone B). */
    void sendEnded(PhoneBCall.EndReason reason);

    /** Closes this end of the path. */
    void close();
}
