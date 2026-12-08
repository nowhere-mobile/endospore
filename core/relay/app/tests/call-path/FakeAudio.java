import com.nowhere.relay.call.CallAudio;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;

/**
 * Phone A's audio side, recording every call in order in the event list it shares with FakeCarrier. muteMic(false)
 * is recorded with the carrier leg's state at that moment, so TEARDOWN_SAFE can see an unmute before the leg ended.
 * Every read of mode() is recorded as "mode"; it answers the next value of modeScript, else modeValue, and throws
 * while modeThrows is set.
 */
final class FakeAudio implements CallAudio {
    final List<String> ev;
    final FakeCarrier carrier;
    final List<byte[]> injected = new ArrayList<>();
    final ArrayDeque<Integer> modeScript = new ArrayDeque<>();
    int modeValue = MODE_CALL_SCREENING;
    boolean modeThrows;
    boolean requestThrows;
    boolean alive = true;
    boolean failUplink;
    FrameSink sink;

    FakeAudio(List<String> ev, FakeCarrier carrier) {
        this.ev = ev;
        this.carrier = carrier;
    }

    @Override public void requestScreeningMode() {
        ev.add("requestScreeningMode");
        if (requestThrows) throw new SecurityException("mode");
    }

    @Override public int mode() {
        ev.add("mode");
        if (modeThrows) throw new IllegalStateException("mode");
        Integer next = modeScript.poll();
        return next != null ? next : modeValue;
    }

    /** The mode reads these values, one per read, then modeValue. */
    void script(int... values) {
        for (int v : values) modeScript.add(v);
    }

    @Override public void restoreMode() {
        ev.add("restoreMode");
    }

    @Override public void muteMic(boolean mute) {
        ev.add(mute ? "muteMic(true)" : "muteMic(false) legEnded=" + carrier.ended);
    }

    @Override public void startDownlink(FrameSink s) {
        ev.add("startDownlink");
        sink = s;
        // A record that delivers at once, before phone A is ACTIVE: the frame must not cross.
        s.onFrame(new byte[] {66});
    }

    @Override public void startUplink() {
        ev.add("startUplink");
        if (failUplink) throw new IllegalStateException("uplink");
    }

    @Override public void inject(byte[] frame) {
        ev.add("inject");
        injected.add(frame.clone());
    }

    @Override public void injectSilence() {
        ev.add("injectSilence");
    }

    @Override public void stopAll() {
        ev.add("stopAll");
        sink = null;
    }

    @Override public boolean alive() {
        return alive;
    }

    /** One frame of the carrier call's downlink, as the record would deliver it. */
    void downlink(byte[] frame) {
        if (sink != null) sink.onFrame(frame);
    }
}
