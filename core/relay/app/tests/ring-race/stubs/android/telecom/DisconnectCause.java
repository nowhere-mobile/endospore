package android.telecom;

/** Test stand-in: the codes, with Telecom's own values. */
public final class DisconnectCause {
    public static final int UNKNOWN = 0, ERROR = 1, LOCAL = 2, REMOTE = 3, CANCELED = 4, MISSED = 5, REJECTED = 6,
            BUSY = 7, RESTRICTED = 8, OTHER = 9, CONNECTION_MANAGER_NOT_SUPPORTED = 10, ANSWERED_ELSEWHERE = 11,
            CALL_PULLED = 12;
    public final int code;
    public DisconnectCause(int code) { this.code = code; }
    public int getCode() { return code; }
}
