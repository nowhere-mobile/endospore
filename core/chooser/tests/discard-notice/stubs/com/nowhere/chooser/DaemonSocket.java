package com.nowhere.chooser;

/** Test stub. roundTrip serves GET-SEAL-LANDED ({@link #gate}, when set, holds the read until the case opens it);
 *  roundTripLinesRaw serves GET-DISCARD-NOW from {@link #session}: the entries later than the request's cursor, then
 *  END, as core/agent/discard_notice.go does, and records each request. */
final class DaemonSocket {
    static volatile String reply = "OK 0";
    static volatile java.util.concurrent.CountDownLatch gate;
    static final java.util.concurrent.atomic.AtomicInteger READS = new java.util.concurrent.atomic.AtomicInteger();
    static final java.util.List<String> session = new java.util.ArrayList<>();
    static final java.util.List<String> requests = new java.util.ArrayList<>();
    static volatile java.util.List<String> fixed; // when set, the reply whatever the request

    static String roundTrip(String msg, int capMs) {
        if (!"GET-SEAL-LANDED\n".equals(msg)) throw new IllegalStateException("stub: unexpected request");
        READS.incrementAndGet();
        java.util.concurrent.CountDownLatch g = gate;
        if (g != null) {
            try { g.await(); } catch (InterruptedException ie) { return ""; }
        }
        return reply;
    }

    static java.util.List<String> roundTripLinesRaw(String msg, int capMs) {
        requests.add(msg);
        if (fixed != null) return new java.util.ArrayList<>(fixed);
        String[] l = msg.split("\n", -1);
        if (l.length != 3 || !"GET-DISCARD-NOW".equals(l[0]) || !l[2].isEmpty()) throw new IllegalStateException("stub: bad request");
        long cursor = Long.parseLong(l[1]);
        java.util.List<String> out = new java.util.ArrayList<>();
        for (String s : session) if (Long.parseLong(s.substring(s.lastIndexOf('\t') + 1)) > cursor) out.add(s);
        if (out.isEmpty()) out.add("NONE");
        else out.add("END");
        return out;
    }
}
