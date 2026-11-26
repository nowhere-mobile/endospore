import com.nowhere.relay.call.CallAudio;
import java.util.ArrayList;
import java.util.List;

/**
 * Phone A's audio side, recording every call in order in the event list it shares with FakeCarrier. muteMic(false)
 * is recorded with the carrier leg's state at that moment, so TEARDOWN_SAFE can see an unmute before the leg ended.
 */
final class FakeAudio implements CallAudio {
    final List<String> ev;
    final FakeCarrier carrier;
    final List<byte[]> injected = new ArrayList<>();
    boolean redirectOk = true;
    boolean screeningOk = true;
    boolean alive = true;
    boolean failUplink;
    FrameSink sink;

    FakeAudio(List<String> ev, FakeCarrier carrier) {
        this.ev = ev;
        this.carrier = carrier;
    }

    @Override public boolean setRedirectMode() {
        ev.add("setRedirectMode");
        return redirectOk;
    }

    @Override public boolean setScreeningMode() {
        ev.add("setScreeningMode");
        return screeningOk;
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
