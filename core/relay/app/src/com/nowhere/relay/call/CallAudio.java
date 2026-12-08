package com.nowhere.relay.call;

/**
 * Phone A's side of the carrier call's audio (docs/call-relay.md 6.4, as amended by R0 in section 14). The Android
 * implementation, com.nowhere.relay.phonea.AndroidCallAudio, wraps the calls R0 proved in CallRelaySpike:
 * AudioManager.setMode(MODE_CALL_SCREENING) with getMode() read back, setMicrophoneMute, an AudioRecord on the call's
 * downlink and an AudioTrack on its uplink. The request for the mode is never trusted: only the mode read back
 * counts, and the caller reads it for the whole call. The audio mode's death handler (6.4) belongs to the platform,
 * not to this package.
 *
 * <p>Every method is called on one execution lane, the same lane that delivers the link's events and the ticks.
 * A frame passed to {@link #inject} belongs to the caller: an implementation that keeps it past the call copies it.
 */
public interface CallAudio {

    /** Receives the carrier call's downlink, one frame per call; the frame is not kept past the call. */
    interface FrameSink {
        void onFrame(byte[] frame);
    }

    /** AudioManager.MODE_CALL_SCREENING: the one mode that keeps phone A's earpiece silent (R0, section 14). */
    int MODE_CALL_SCREENING = 4;

    /**
     * Asks for MODE_CALL_SCREENING. Its outcome is NOT trusted: R0 saw a mode request reported as taken while the
     * mode stayed 2, so the caller reads {@link #mode} back and watches it for the whole call.
     */
    void requestScreeningMode();

    /** The audio mode in force now (AudioManager.getMode()). */
    int mode();

    /** Gives the audio mode back (MODE_NORMAL) after requestScreeningMode; called only once the carrier leg ended. */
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

    /** False when the audio side has died (the record or the track failed, or the mode left MODE_CALL_SCREENING). */
    boolean alive();
}
