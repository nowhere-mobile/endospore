package com.nowhere.relay.call;

/**
 * The plug for the network side of one phone's media path (docs/call-relay.md 5.2, 6.3; section 14 R5b and "R1
 * result"). {@link RelayMediaLink} speaks only to this interface; nothing in this package links native code.
 *
 * <p>The implementation is operator work on the build host, because libwebrtc is built only there (R1): a JNI binding
 * over the pinned libwebrtc, with the DTLS fingerprint carried inside Noise message 2's payload (6.3), ICE that uses
 * the rendezvous' TURN grant, and Opus with FEC behind NetEQ's jitter buffer (5.2). It encodes the PCM frames it is
 * given and decodes the frames it delivers; it carries the data messages on one reliable, ordered data channel.
 *
 * <p>Threading: the listener is called on the native side's threads, never on the call path's execution lane. A
 * listener call must return at once and must not call back into this object. Every method may throw a
 * RuntimeException once the path is gone.
 */
public interface NativeMedia {

    /** What the native side delivers. Each array belongs to the callee once delivered. */
    interface Listener {
        /** One decoded 20 ms PCM16 mono frame from the far end. */
        void onPcm(byte[] frame);

        /** One message from the reliable, ordered data channel. */
        void onData(byte[] msg);

        /** The path has gone (ICE failed, DTLS closed, the peer closed). No call follows this one. */
        void onClosed();
    }

    /** Sets the listener. It is set once, before any other call. */
    void setListener(Listener listener);

    /** One 20 ms PCM16 mono frame into the encoder. The array belongs to the native side once passed. */
    void sendPcm(byte[] frame);

    /** One message on the reliable, ordered data channel. The array belongs to the native side once passed. */
    void sendData(byte[] msg);

    /** Closes the path. The native side may call {@link Listener#onClosed} from inside this call. */
    void close();
}
