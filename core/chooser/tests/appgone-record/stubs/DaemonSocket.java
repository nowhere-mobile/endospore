/** Test stub (NWP-20270107-21): every request is recorded in order. {@link #reply} answers a one-line request ("" = the
 *  daemon did not answer) and {@link #len} a length-framed one, given how many times it was asked before (null = no
 *  body). len may rewrite the case's files: that is a sign-out during the wait. */
final class DaemonSocket {
    interface Len { String at(int asked) throws Exception; }
    static final java.util.List<String> calls = new java.util.ArrayList<>();
    static java.util.function.Function<String, String> reply = m -> "";
    static Len len = i -> null;
    static int asked = 0;

    static void reset() { calls.clear(); reply = m -> ""; len = i -> null; asked = 0; }

    static String roundTrip(String msg, int readCapMs) {
        calls.add(msg);
        return reply.apply(msg);
    }

    static String[] lenReply(String msg, int readCapMs) {
        calls.add(msg);
        try {
            String body = len.at(asked++);
            return new String[] {body == null ? "NONE" : "OK " + body.length(), body};
        } catch (Exception e) {
            throw new RuntimeException(e);
        }
    }
}
