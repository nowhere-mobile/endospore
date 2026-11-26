package android.telecom;

/** Test stand-in: a failed connection remembers its cause. */
public class Connection {
    public static final class Failed extends Connection {
        public final DisconnectCause cause;
        Failed(DisconnectCause c) { cause = c; }
    }
    public static Connection createFailedConnection(DisconnectCause c) { return new Failed(c); }
}
