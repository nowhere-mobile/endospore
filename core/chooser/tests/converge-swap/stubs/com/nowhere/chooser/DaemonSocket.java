package com.nowhere.chooser;
/** The test daemon: GET-DISCARD-NOW, CONVERGE-SWAP and GET-SEAL-LANDED. */
final class DaemonSocket {
    static volatile java.util.List<String> discard = java.util.Arrays.asList("NONE");
    static volatile String swapReply = "OK", sealReply = "OK 1";
    static final java.util.List<String> SWAPS = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    static final java.util.concurrent.atomic.AtomicInteger IN_SWAP = new java.util.concurrent.atomic.AtomicInteger();
    static final java.util.concurrent.atomic.AtomicInteger MAX_IN_SWAP = new java.util.concurrent.atomic.AtomicInteger();
    static final java.util.concurrent.atomic.AtomicInteger UNFINISHED_AT_SWAP = new java.util.concurrent.atomic.AtomicInteger();
    static final java.util.concurrent.atomic.AtomicInteger SEAL_READS = new java.util.concurrent.atomic.AtomicInteger();
    static final java.util.Set<String> SWAP_THREADS = java.util.Collections.synchronizedSet(new java.util.HashSet<>());
    static volatile long swapSleepMs = 0;
    static java.util.List<String> roundTripLinesOrNull(String msg, int cap) {
        if (!"GET-DISCARD-NOW\n0\n".equals(msg)) return null;
        return discard == null ? null : new java.util.ArrayList<>(discard);
    }
    static String roundTrip(String msg, int cap) {
        if ("GET-SEAL-LANDED\n".equals(msg)) { SEAL_READS.incrementAndGet(); return sealReply; }
        if (!msg.startsWith("CONVERGE-SWAP\n")) return "ERR";
        SWAP_THREADS.add(Thread.currentThread().getName());
        int n = IN_SWAP.incrementAndGet();
        MAX_IN_SWAP.accumulateAndGet(n, Math::max);
        synchronized (android.content.BroadcastReceiver.RESULTS) {
            for (android.content.BroadcastReceiver.PendingResult p : android.content.BroadcastReceiver.RESULTS)
                if (!p.finished) UNFINISHED_AT_SWAP.incrementAndGet();
        }
        try { if (swapSleepMs > 0) Thread.sleep(swapSleepMs); } catch (InterruptedException ignore) {}
        SWAPS.add(msg.substring("CONVERGE-SWAP\n".length()).trim());
        IN_SWAP.decrementAndGet();
        return swapReply;
    }
}
