package com.nowhere.relay.phonea;

import android.content.Context;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.util.Log;

import com.nowhere.relay.call.CallAudio;

import java.util.concurrent.Executor;

/**
 * Phone A's call audio on Android (docs/call-relay.md 6.1, 6.4 as amended by R0 in section 14): the calls R0 proved
 * in the chooser's CallRelaySpikeReceiver, in the relay app, which holds CALL_AUDIO_INTERCEPTION by the platform
 * signature and MODIFY_AUDIO_SETTINGS for setMode and setMicrophoneMute. The android.telecom.Call stays in the
 * chooser (CarrierLeg); this class touches only the audio.
 *
 * <p>The mode: {@link #requestScreeningMode} asks for MODE_CALL_SCREENING and ignores the outcome, because R0 saw a
 * request reported as taken while the mode stayed 2; PhoneACall reads {@link #mode} back and watches it every tick.
 * While the streams run, an OnModeChangedListener latches any mode but MODE_CALL_SCREENING, on the binder thread that
 * reports it, so a short change between two ticks still ends the call ({@link #alive} turns false).
 *
 * <p>The streams: the downlink is a 48 kHz mono PCM16 AudioRecord from getCallDownlinkExtractionAudioRecord; one
 * reader thread reads 20 ms frames (1920 bytes) and posts a COPY of each to the sink on the lane. The uplink is a
 * 48 kHz stereo PCM16 AudioTrack from getCallUplinkInjectionAudioTrack: {@link #inject} copies each mono sample to
 * both channels and writes without blocking; a write that does not fit is dropped, never retried.
 *
 * <p>Threading: every method but the reader and the listener runs on the call path's one lane, the Executor given
 * here. {@link #stopAll} never restores the mode and never unmutes: PhoneACall does that only once the carrier leg
 * has ended (5.6). Logs hold fixed words and an exception's class only.
 */
public final class AndroidCallAudio implements CallAudio {

    private static final String TAG = "NowhereRelayAudio";
    /** 48 kHz, the rate R0 proved for both streams. */
    static final int RATE = 48_000;
    /** One 20 ms frame of 48 kHz mono PCM16. */
    static final int FRAME_BYTES = RATE / 50 * 2;
    /** One 20 ms frame of 48 kHz stereo PCM16. */
    static final int STEREO_FRAME_BYTES = FRAME_BYTES * 2;
    /** Reads in a row that return nothing before the downlink counts as failed (about 500 ms). */
    static final int MAX_EMPTY_READS = 100;
    /** How long stopAll waits for the reader thread to end. */
    static final long JOIN_MILLIS = 500L;

    private final AudioManager am;
    private final Executor lane;
    private final byte[] silence = new byte[STEREO_FRAME_BYTES];

    private AudioRecord record;
    private AudioTrack track;
    private Thread reader;
    private volatile FrameSink sink;
    private volatile boolean stopped;
    private volatile boolean failed;
    private volatile boolean modeLeft;
    private boolean listening;

    private final AudioManager.OnModeChangedListener modeWatch = new AudioManager.OnModeChangedListener() {
        @Override public void onModeChanged(int mode) {
            if (mode != MODE_CALL_SCREENING) modeLeft = true;
        }
    };

    /** @param lane the call path's execution lane: every downlink frame is posted to it. */
    public AndroidCallAudio(Context context, Executor lane) {
        if (context == null || lane == null) throw new IllegalArgumentException("null part");
        AudioManager m = context.getSystemService(AudioManager.class);
        if (m == null) throw new IllegalStateException("no audio service");
        this.am = m;
        this.lane = lane;
    }

    /** Asks for MODE_CALL_SCREENING. The outcome is ignored: only the mode read back counts. */
    @Override public void requestScreeningMode() {
        try {
            am.setMode(AudioManager.MODE_CALL_SCREENING);
        } catch (RuntimeException e) {
            Log.w(TAG, "screening mode request failed " + e.getClass().getSimpleName());
        }
    }

    @Override public int mode() {
        return am.getMode();
    }

    /** Called only once the carrier leg has ended. */
    @Override public void restoreMode() {
        am.setMode(AudioManager.MODE_NORMAL);
    }

    @Override public void muteMic(boolean mute) {
        am.setMicrophoneMute(mute);
    }

    @Override public void startDownlink(FrameSink s) {
        if (s == null) throw new IllegalArgumentException("null sink");
        if (stopped || record != null) throw new IllegalStateException("downlink not startable");
        watchMode();
        AudioRecord r = am.getCallDownlinkExtractionAudioRecord(new AudioFormat.Builder().setSampleRate(RATE)
                .setChannelMask(AudioFormat.CHANNEL_IN_MONO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build());
        if (r == null) {
            failed = true;
            throw new IllegalStateException("no downlink record");
        }
        record = r;
        sink = s;
        r.startRecording();
        Thread t = new Thread(() -> readLoop(r), TAG + "-rx");
        reader = t;
        t.start();
    }

    @Override public void startUplink() {
        if (stopped || track != null) throw new IllegalStateException("uplink not startable");
        watchMode();
        AudioTrack t = am.getCallUplinkInjectionAudioTrack(new AudioFormat.Builder().setSampleRate(RATE)
                .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build());
        if (t == null) {
            failed = true;
            throw new IllegalStateException("no uplink track");
        }
        track = t;
        t.play();
    }

    /** Copies each 16-bit mono sample of the frame to the left and the right channel; an odd last byte is dropped. */
    @Override public void inject(byte[] frame) {
        if (frame == null) return;
        int samples = frame.length / 2;
        byte[] stereo = new byte[samples * 4];
        for (int i = 0; i < samples; i++) {
            byte lo = frame[2 * i];
            byte hi = frame[2 * i + 1];
            stereo[4 * i] = lo;
            stereo[4 * i + 1] = hi;
            stereo[4 * i + 2] = lo;
            stereo[4 * i + 3] = hi;
        }
        write(stereo);
    }

    /** One 20 ms stereo frame of zeros. */
    @Override public void injectSilence() {
        write(silence);
    }

    /**
     * Stops and releases the record and the track, ends the reader thread and removes the mode listener. Safe to call
     * twice, and after a start that failed half way. It never touches the mode or the microphone.
     */
    @Override public void stopAll() {
        stopped = true;
        sink = null;
        if (listening) {
            listening = false;
            try {
                am.removeOnModeChangedListener(modeWatch);
            } catch (RuntimeException e) {
                Log.w(TAG, "mode listener removal failed " + e.getClass().getSimpleName());
            }
        }
        AudioTrack t = track;
        track = null;
        if (t != null) {
            try {
                t.pause();
                t.flush();
                t.stop();
            } catch (RuntimeException e) {
                Log.w(TAG, "uplink stop failed " + e.getClass().getSimpleName());
            }
            try {
                t.release();
            } catch (RuntimeException e) {
                Log.w(TAG, "uplink release failed " + e.getClass().getSimpleName());
            }
        }
        AudioRecord r = record;
        record = null;
        if (r != null) {
            // stop() first: it ends a read() that blocks, so the reader can leave its loop.
            try {
                r.stop();
            } catch (RuntimeException e) {
                Log.w(TAG, "downlink stop failed " + e.getClass().getSimpleName());
            }
        }
        Thread th = reader;
        reader = null;
        if (th != null && th != Thread.currentThread()) {
            try {
                th.join(JOIN_MILLIS);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        }
        if (r != null) {
            try {
                r.release();
            } catch (RuntimeException e) {
                Log.w(TAG, "downlink release failed " + e.getClass().getSimpleName());
            }
        }
    }

    /** False once the record or the track failed, the mode left MODE_CALL_SCREENING, or after stopAll. */
    @Override public boolean alive() {
        return !stopped && !failed && !modeLeft;
    }

    // Registers the mode listener once, with a direct executor: the binder thread latches modeLeft itself, so no
    // queue on the lane can hide a short change.
    private void watchMode() {
        if (listening) return;
        am.addOnModeChangedListener(Runnable::run, modeWatch);
        listening = true;
    }

    private void write(byte[] stereo) {
        AudioTrack t = track;
        if (t == null || stopped) return;
        int n = t.write(stereo, 0, stereo.length, AudioTrack.WRITE_NON_BLOCKING);
        if (n < 0) {
            failed = true;
            Log.w(TAG, "uplink write failed");
        }
    }

    // The reader thread: whole 20 ms frames only, each posted to the lane as its own copy. A read error, a run of
    // empty reads or a lane that refuses the frame latches failed and ends the thread.
    private void readLoop(AudioRecord r) {
        byte[] buf = new byte[FRAME_BYTES];
        int filled = 0;
        int empty = 0;
        try {
            while (!stopped) {
                int n = r.read(buf, filled, FRAME_BYTES - filled);
                if (stopped) return;
                if (n < 0) {
                    failed = true;
                    Log.w(TAG, "downlink read failed");
                    return;
                }
                if (n == 0) {
                    if (++empty >= MAX_EMPTY_READS) {
                        failed = true;
                        Log.w(TAG, "downlink read nothing");
                        return;
                    }
                    Thread.sleep(5);
                    continue;
                }
                empty = 0;
                filled += n;
                if (filled < FRAME_BYTES) continue;
                filled = 0;
                final byte[] frame = buf.clone();
                lane.execute(() -> {
                    FrameSink s = sink;
                    if (!stopped && s != null) s.onFrame(frame);
                });
            }
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        } catch (RuntimeException e) {
            if (!stopped) {
                failed = true;
                Log.w(TAG, "downlink reader failed " + e.getClass().getSimpleName());
            }
        }
    }
}
