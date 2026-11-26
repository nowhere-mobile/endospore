import com.nowhere.relay.call.LossRule;

/** A clock the cases move by hand: no case sleeps. */
final class FakeClock implements LossRule.Clock {
    long now = 1_000_000L;

    @Override public long nowMillis() {
        return now;
    }
}
