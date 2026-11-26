import com.nowhere.relay.call.MediaLink;
import com.nowhere.relay.call.PhoneACall;
import com.nowhere.relay.call.PhoneBCall;
import java.util.ArrayList;
import java.util.List;

/**
 * Joins a PhoneACall and a PhoneBCall in one process: what one end sends is delivered at once, as a method call, on
 * the other. The cases can drop either direction's media (a dead path for media only, controls still crossing) and
 * make phone A's ENDED send throw.
 */
final class LoopbackLink {
    PhoneACall a;
    PhoneBCall b;
    boolean dropAMedia;
    boolean dropBMedia;
    boolean failEnded;
    final List<byte[]> sentByB = new ArrayList<>();
    final List<String> controlsFromB = new ArrayList<>();
    final List<PhoneBCall.EndReason> endedFromA = new ArrayList<>();
    int aCloses;
    int bCloses;

    /** Phone A's end: sends to phone B. */
    final MediaLink aEnd = new MediaLink() {
        @Override public void send(byte[] frame) {
            if (!dropAMedia) b.onFrame(frame.clone());
        }

        @Override public void sendControl(Control control) {
            throw new IllegalStateException("phone A sends no control but ENDED");
        }

        @Override public void sendDtmf(char digit) {
            throw new IllegalStateException("phone A sends no digit");
        }

        @Override public void sendEnded(PhoneBCall.EndReason reason) {
            if (failEnded) throw new IllegalStateException("path gone");
            endedFromA.add(reason);
            b.onEnded(reason);
        }

        @Override public void close() {
            aCloses++;
        }
    };

    /** Phone B's end: sends to phone A. */
    final MediaLink bEnd = new MediaLink() {
        @Override public void send(byte[] frame) {
            sentByB.add(frame.clone());
            if (!dropBMedia) a.onFrame(frame.clone());
        }

        @Override public void sendControl(Control control) {
            controlsFromB.add(control.name());
            switch (control) {
                case ACCEPTED: a.onAccepted(); break;
                case MUTE: a.onMute(); break;
                case UNMUTE: a.onUnmute(); break;
                case HANGUP: a.onHangUp(); break;
                default: throw new IllegalStateException("control");
            }
        }

        @Override public void sendDtmf(char digit) {
            controlsFromB.add("DTMF");
            a.onDtmf(digit);
        }

        @Override public void sendEnded(PhoneBCall.EndReason reason) {
            throw new IllegalStateException("phone B sends no ENDED");
        }

        @Override public void close() {
            bCloses++;
        }
    };
}
