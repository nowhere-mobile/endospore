/** NWP-20270103-11 test stub: every request is recorded; {@link #reply} answers it ("" = the daemon did not answer). */
final class DaemonSocket {
    static final java.util.List<String> calls = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    static java.util.function.Function<String, String> reply = m -> "";

    static String roundTrip(String msg, int readCapMs) {
        calls.add(msg);
        return reply.apply(msg);
    }
}
