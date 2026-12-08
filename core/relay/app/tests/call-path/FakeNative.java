import com.nowhere.relay.call.NativeMedia;
import java.util.ArrayList;
import java.util.List;

/**
 * One end of a fake network path for RelayMediaLink: two FakeNatives joined by {@link #pair} carry what one end sends
 * to the other end's listener, in one process. Knobs per direction: DELIVER (at once), HOLD (kept until
 * {@link #release}, which delivers in order: a burst), DROP. {@link #pathGone} is the network's own close notice, and
 * it is separate from held data. Every sent array is recorded as a copy, so a case can assert the exact bytes.
 * Like a strict native side, it refuses a call back into it from inside its own listener call (NativeMedia's threading
 * contract): such a call throws IllegalStateException and is counted in {@link #reentries}.
 */
final class FakeNative implements NativeMedia {
    enum Mode { DELIVER, HOLD, DROP }

    FakeNative peer;
    Listener listener;
    Mode mode = Mode.DELIVER;
    /** When true, close() calls this end's onClosed from inside the call, as a native side may. */
    boolean closeNotifies;
    int setListenerCalls;
    int closeCalls;
    int reentries;
    private boolean inCallback;
    final List<byte[]> sentPcm = new ArrayList<>();
    final List<byte[]> sentData = new ArrayList<>();
    private final List<Object[]> held = new ArrayList<>();

    static FakeNative[] pair() {
        FakeNative x = new FakeNative();
        FakeNative y = new FakeNative();
        x.peer = y;
        y.peer = x;
        return new FakeNative[] {x, y};
    }

    @Override public void setListener(Listener l) {
        setListenerCalls++;
        listener = l;
    }

    @Override public void sendPcm(byte[] frame) {
        refuseReentry();
        if (closeCalls > 0) throw new IllegalStateException("native side closed");
        sentPcm.add(frame.clone());
        carry(true, frame);
    }

    @Override public void sendData(byte[] msg) {
        refuseReentry();
        if (closeCalls > 0) throw new IllegalStateException("native side closed");
        sentData.add(msg.clone());
        carry(false, msg);
    }

    @Override public void close() {
        refuseReentry();
        closeCalls++;
        if (closeNotifies) listener.onClosed();
    }

    private void refuseReentry() {
        if (!inCallback) return;
        reentries++;
        throw new IllegalStateException("a listener call reentered the native side");
    }

    private void carry(boolean pcm, byte[] bytes) {
        if (peer == null || mode == Mode.DROP) return;
        if (mode == Mode.HOLD) { held.add(new Object[] {pcm, bytes.clone()}); return; }
        peer.arrive(pcm, bytes.clone());
    }

    /** Delivers everything held, in the order it was sent, at once: a burst. */
    void release() {
        List<Object[]> out = new ArrayList<>(held);
        held.clear();
        for (Object[] h : out) peer.arrive((Boolean) h[0], (byte[]) h[1]);
    }

    int heldCount() {
        return held.size();
    }

    /** What the network delivers to this end's listener. */
    void arrive(boolean pcm, byte[] bytes) {
        inCallback = true;
        try {
            if (pcm) listener.onPcm(bytes);
            else listener.onData(bytes);
        } finally {
            inCallback = false;
        }
    }

    /** The network reports this end's path gone. */
    void pathGone() {
        inCallback = true;
        try {
            listener.onClosed();
        } finally {
            inCallback = false;
        }
    }
}
