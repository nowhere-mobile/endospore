package com.nowhere.relay.call;

/**
 * Phone A's side of the carrier call's audio (docs/call-relay.md 6.4). The Android implementation (a later slice)
 * wraps the calls R0 proved in CallRelaySpike: AudioManager.setMode(MODE_CALL_REDIRECT) and
 * setMode(MODE_CALL_SCREENING), setMicrophoneMute, an AudioRecord on the call's downlink and an AudioTrack on its
 * uplink. The audio mode's death handler (6.4) belongs to that implementation, not to this package.
 *
 * <p>Every method is called on one execution lane, the same lane that delivers the link's events and the ticks.
 * A frame passed to {@link #inject} belongs to the caller: an implementation that keeps it past the call copies it.
 */
public interface CallAudio {

    /** Receives the carrier call's downlink, one frame per call; the frame is not kept past the call. */
    interface FrameSink {
        void onFrame(byte[] frame);
    }

    /** Asks for MODE_CALL_REDIRECT; true when the mode is taken and phone A's earpiece and speaker stay silent. */
    boolean setRedirectMode();

    /** Asks for MODE_CALL_SCREENING, the fallback; true when the mode is taken and the earpiece stays silent. */
    boolean setScreeningMode();

    /** Gives back the audio mode that was in force before setRedirectMode or setScreeningMode. */
    void restoreMode();

    /** Mutes (true) or unmutes (false) phone A's microphone; muted, the injected uplink replaces it. */
    void muteMic(boolean mute);

    /** Starts the record of the carrier call's downlink; each frame goes to the sink. */
    void startDownlink(FrameSink sink);

    /** Starts the track that carries injected frames into the carrier call's uplink. */
    void startUplink();

    /** Plays one frame from phone B into the carrier call's uplink. */
    void inject(byte[] frame);

    /** Plays one frame of silence into the carrier call's uplink. */
    void injectSilence();

    /** Stops the downlink record and the uplink track. */
    void stopAll();

    /** False when the audio side has died (the record or the track failed, or the mode was taken back). */
    boolean alive();
}
