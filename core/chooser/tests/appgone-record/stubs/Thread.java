/** Test stub (NWP-20270107-21): the lifted reconcile's Thread.sleep resolves to this class, in its own package, so the
 *  five waits of a head that is never measured take no time. */
final class Thread {
    static int sleeps = 0;
    private Thread() {}
    static void sleep(long ms) { sleeps++; }
}
