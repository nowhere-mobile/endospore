package com.nowhere.relay.call;

import java.util.ArrayDeque;

/**
 * The {@link MediaLink} over the network: one phone's end of the path between phone A and phone B, carried by a
 * {@link NativeMedia} (docs/call-relay.md 5.2-5.6; section 14 R5b).
 *
 * <p>The native binding is operator work on the build host and plugs in through {@link NativeMedia}: JNI over the
 * pinned libwebrtc (R1), the DTLS fingerprint inside Noise message 2's payload (6.3), ICE with the rendezvous' TURN
 * grant, and Opus with FEC. Nothing in this package links native code.
 *
 * <p>Audio is 20 ms PCM16 mono frames of {@code frameBytes} bytes. Control events ride the data channel as messages of
 * exactly two bytes, with fixed codes that never depend on an enum's order:
 * <pre>
 *   'C' 1 ACCEPTED, 2 MUTE, 3 UNMUTE, 4 HANGUP        (phone B to phone A)
 *   'D' the digit: 0-9 * # A-D                        (phone B to phone A)
 *   'E' 1 FAR_END, 2 UNAVAILABLE, 3 LOST, 4 HUNG_UP   (phone A to phone B)
 * </pre>
 * Any other inbound message, and an inbound frame of another length, is dropped and counted ({@link #dropped}); it is
 * never delivered. These messages are not the agent signalling protocol's messages.
 *
 * <p>Threading: the native side's threads only queue, under one lock. The call path's execution lane calls
 * {@link #pump} before each 20 ms tick; pump delivers every queued control event in arrival order, then at most one
 * audio frame, as method calls on the attached {@link PhoneACall} or {@link PhoneBCall}. At most
 * {@link #MAX_QUEUED_FRAMES} frames are held (100 ms, the upper bound of 5.3's jitter budget): a newer frame drops the
 * oldest, counted by {@link #late}. NetEQ in the native side is the jitter buffer; this bound only keeps the lane from
 * playing stale audio. More than {@link #MAX_QUEUED_CONTROLS} undelivered control events close the link: a flood is a
 * dead path. The flood is seen on a native thread, inside a listener call, and a listener must not call back into the
 * native side; so the link refuses sends at once, and the next pump closes the native side, on the lane.
 *
 * <p>After {@link #close} or the native side's onClosed, every send throws IllegalStateException and pump delivers
 * nothing more. The state machines catch the throw, and the loss rule (5.6) ends the call; phone A injects silence
 * meanwhile. No method here logs: the link keeps counters only, and they hold no identifier.
 */
public final class RelayMediaLink implements MediaLink {

    /** The most audio frames held for the lane: 5 x 20 ms = 100 ms (5.3). */
    public static final int MAX_QUEUED_FRAMES = 5;

    /** The most undelivered control events; one more closes the link. */
    public static final int MAX_QUEUED_CONTROLS = 64;

    static final byte TYPE_CONTROL = 'C';
    static final byte TYPE_DTMF = 'D';
    static final byte TYPE_ENDED = 'E';

    private final NativeMedia nativeMedia;
    private final int frameBytes;
    private final Object lock = new Object();
    private final ArrayDeque<byte[]> controls = new ArrayDeque<>();
    private final ArrayDeque<byte[]> frames = new ArrayDeque<>();

    private PhoneACall phoneA;
    private PhoneBCall phoneB;
    private boolean attached;
    private boolean closed;
    private boolean nativeClosed;
    private boolean nativeClosePending;
    private long dropped;
    private long late;

    private final NativeMedia.Listener listener = new NativeMedia.Listener() {
        @Override public void onPcm(byte[] frame) {
            queueFrame(frame);
        }

        @Override public void onData(byte[] msg) {
            queueControl(msg);
        }

        @Override public void onClosed() {
            markClosed();
        }
    };

    /**
     * @param nativeMedia the network side; its listener is set here, once.
     * @param frameBytes the length of one 20 ms PCM16 mono frame. The link chooses no sample rate.
     */
    public RelayMediaLink(NativeMedia nativeMedia, int frameBytes) {
        if (nativeMedia == null) throw new IllegalArgumentException("null native media");
        if (frameBytes <= 0) throw new IllegalArgumentException("frame length");
        this.nativeMedia = nativeMedia;
        this.frameBytes = frameBytes;
        nativeMedia.setListener(listener);
    }

    /** Phone A's end: frames go to onFrame, and ACCEPTED, MUTE, UNMUTE, HANGUP and digits to its methods. */
    public void attach(PhoneACall call) {
        if (call == null) throw new IllegalArgumentException("null call");
        synchronized (lock) {
            if (attached) throw new IllegalStateException("already attached");
            attached = true;
            phoneA = call;
        }
    }

    /** Phone B's end: frames go to onFrame, and ENDED to onEnded. */
    public void attach(PhoneBCall call) {
        if (call == null) throw new IllegalArgumentException("null call");
        synchronized (lock) {
            if (attached) throw new IllegalStateException("already attached");
            attached = true;
            phoneB = call;
        }
    }

    /** Inbound messages and frames dropped: malformed, of the wrong length, or for a side with no method for them. */
    public long dropped() {
        synchronized (lock) {
            return dropped;
        }
    }

    /** Inbound frames dropped by the jitter bound: each was the oldest held when a newer one arrived. */
    public long late() {
        synchronized (lock) {
            return late;
        }
    }

    /** True once the link is closed, by {@link #close}, by the native side or by a flood. */
    public boolean closed() {
        synchronized (lock) {
            return closed;
        }
    }

    /**
     * Delivers what has arrived: every queued control event in arrival order, then at most one audio frame. Called by
     * the call path's lane before each tick. Before an attach, it delivers nothing and keeps the queue; after the link
     * closes, it delivers nothing. A control event that closes the link stops the delivery. After a flood, the first
     * pump closes the native side (once), outside every listener call.
     */
    public void pump() {
        closeNativeIfPending();
        deliverControls();
        deliverOneFrame();
    }

    @Override public void send(byte[] frame) {
        if (frame == null) throw new IllegalArgumentException("null frame");
        requireOpen();
        nativeMedia.sendPcm(frame.clone());
    }

    @Override public void sendControl(Control control) {
        if (control == null) throw new IllegalArgumentException("null control");
        requireOpen();
        nativeMedia.sendData(new byte[] {TYPE_CONTROL, controlCode(control)});
    }

    @Override public void sendDtmf(char digit) {
        requireOpen();
        if (!PhoneACall.dtmfDigit(digit)) return;
        nativeMedia.sendData(new byte[] {TYPE_DTMF, (byte) digit});
    }

    @Override public void sendEnded(PhoneBCall.EndReason reason) {
        if (reason == null) throw new IllegalArgumentException("null reason");
        requireOpen();
        nativeMedia.sendData(new byte[] {TYPE_ENDED, endCode(reason)});
    }

    /** Closes the link and the native side; the native side is closed once, however often this is called. */
    @Override public void close() {
        synchronized (lock) {
            markClosedLocked();
            nativeClosePending = false;
            if (nativeClosed) return;
            nativeClosed = true;
        }
        nativeMedia.close();
    }

    static byte controlCode(Control control) {
        switch (control) {
            case ACCEPTED: return 1;
            case MUTE: return 2;
            case UNMUTE: return 3;
            case HANGUP: return 4;
            default: throw new IllegalArgumentException("control");
        }
    }

    static byte endCode(PhoneBCall.EndReason reason) {
        switch (reason) {
            case FAR_END: return 1;
            case UNAVAILABLE: return 2;
            case LOST: return 3;
            case HUNG_UP: return 4;
            default: throw new IllegalArgumentException("reason");
        }
    }

    // The ENDED reason a fixed code stands for; null for an unknown code.
    static PhoneBCall.EndReason endReason(byte code) {
        switch (code) {
            case 1: return PhoneBCall.EndReason.FAR_END;
            case 2: return PhoneBCall.EndReason.UNAVAILABLE;
            case 3: return PhoneBCall.EndReason.LOST;
            case 4: return PhoneBCall.EndReason.HUNG_UP;
            default: return null;
        }
    }

    // A message of the format above: exactly two bytes, a known type and a known code or digit.
    static boolean wellFormed(byte[] msg) {
        if (msg == null || msg.length != 2) return false;
        switch (msg[0]) {
            case TYPE_CONTROL: return msg[1] >= 1 && msg[1] <= 4;
            case TYPE_DTMF: return PhoneACall.dtmfDigit((char) (msg[1] & 0xff));
            case TYPE_ENDED: return endReason(msg[1]) != null;
            default: return false;
        }
    }

    private void requireOpen() {
        synchronized (lock) {
            if (closed) throw new IllegalStateException("the path is closed");
        }
    }

    // Native threads: a frame of the link's length is copied and queued; a sixth drops the oldest held.
    private void queueFrame(byte[] frame) {
        synchronized (lock) {
            if (closed) return;
            if (frame == null || frame.length != frameBytes) { dropped++; return; }
            if (frames.size() >= MAX_QUEUED_FRAMES) {
                frames.pollFirst();
                late++;
            }
            frames.addLast(frame.clone());
        }
    }

    // Native threads: a well-formed message is copied and queued; one more than MAX_QUEUED_CONTROLS closes the link.
    private void queueControl(byte[] msg) {
        synchronized (lock) {
            if (closed) return;
            if (!wellFormed(msg)) { dropped++; return; }
            if (controls.size() >= MAX_QUEUED_CONTROLS) {
                // A flood: closed here, at once; the native side is closed by the next pump, never from this listener.
                markClosedLocked();
                if (!nativeClosed) nativeClosePending = true;
                return;
            }
            controls.addLast(new byte[] {msg[0], msg[1]});
        }
    }

    // The lane: the native close a flood left pending, run once and outside the lock.
    private void closeNativeIfPending() {
        synchronized (lock) {
            if (!nativeClosePending) return;
            nativeClosePending = false;
            if (nativeClosed) return;
            nativeClosed = true;
        }
        nativeMedia.close();
    }

    private void markClosed() {
        synchronized (lock) {
            markClosedLocked();
        }
    }

    private void markClosedLocked() {
        closed = true;
        controls.clear();
        frames.clear();
    }

    // The lane: each control event is taken under the lock and delivered outside it, so a call method that sends or
    // closes cannot deadlock against a native thread. Closure stops the loop between two deliveries.
    private void deliverControls() {
        while (true) {
            byte[] msg;
            PhoneACall a;
            PhoneBCall b;
            synchronized (lock) {
                if (closed || !attached) return;
                msg = controls.pollFirst();
                if (msg == null) return;
                a = phoneA;
                b = phoneB;
            }
            deliverControl(msg, a, b);
        }
    }

    private void deliverOneFrame() {
        byte[] frame;
        PhoneACall a;
        PhoneBCall b;
        synchronized (lock) {
            if (closed || !attached) return;
            frame = frames.pollFirst();
            a = phoneA;
            b = phoneB;
        }
        if (frame != null) deliverFrame(frame, a, b);
    }

    private void deliverFrame(byte[] frame, PhoneACall a, PhoneBCall b) {
        if (a != null) a.onFrame(frame);
        else b.onFrame(frame);
    }

    private void deliverControl(byte[] msg, PhoneACall a, PhoneBCall b) {
        if (msg[0] == TYPE_ENDED) {
            if (b == null) { countDropped(); return; }
            b.onEnded(endReason(msg[1]));
            return;
        }
        if (a == null) { countDropped(); return; }
        if (msg[0] == TYPE_DTMF) {
            a.onDtmf((char) (msg[1] & 0xff));
            return;
        }
        switch (msg[1]) {
            case 1: a.onAccepted(); break;
            case 2: a.onMute(); break;
            case 3: a.onUnmute(); break;
            case 4: a.onHangUp(); break;
            default: countDropped(); break;
        }
    }

    private void countDropped() {
        synchronized (lock) {
            dropped++;
        }
    }
}
