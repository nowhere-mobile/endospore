import com.nowhere.relay.call.CarrierLeg;
import java.util.List;

/**
 * A carrier leg that records every call, in order, in the event list it shares with FakeAudio. up is "connected",
 * ended is "terminated for good"; a leg whose answer is pending is neither.
 */
final class FakeCarrier implements CarrierLeg {
    final List<String> ev;
    boolean up;
    boolean ended;
    /** When true, hangUp leaves the leg as it is until the case calls disconnect(): a slow hang-up. */
    boolean slowHangUp;
    /** When true, answer leaves the leg unconnected until the case calls connect(): a pending answer. */
    boolean pendingAnswer;

    FakeCarrier(List<String> ev) {
        this.ev = ev;
    }

    @Override public void answer() {
        ev.add("answer");
        if (!pendingAnswer && !ended) up = true;
    }

    @Override public void hangUp() {
        ev.add("hangUp");
        if (!slowHangUp) disconnect();
    }

    @Override public void playDtmf(char digit) {
        ev.add("playDtmf(" + digit + ")");
    }

    @Override public void stopDtmf() {
        ev.add("stopDtmf");
    }

    @Override public boolean up() {
        return up;
    }

    @Override public boolean ended() {
        return ended;
    }

    /** A pending answer completes late: the leg connects, unless it has already ended. */
    void connect() {
        if (!ended) up = true;
    }

    /** The leg ends: the far end hung up, or a slow hang-up landed. */
    void disconnect() {
        up = false;
        ended = true;
    }
}
