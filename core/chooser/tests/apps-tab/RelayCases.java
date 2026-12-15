// NWP-20261229-01 (RF-002): the Your apps re-lay after a drained keep-mode change, run with ProfileActivity's
// relayYourApps and applyYourAppsRelay as they stand. run-relay.sh lifts both methods out of ProfileActivity.java and
// puts them where the METHODS line below is; the rest of this class stands in for what they call: one queue for the
// KEEP_ROW_WRITES thread, one for the UI thread, and a map for the stored modes in nowhere-appkeep. Each queue runs only
// when a case says so, so every interleaving below is exact. Package names are made up; nothing here is a real profile.
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

public final class RelayCases {
    static int fails = 0, runs = 0;

    static void eq(String name, Object want, Object got) {
        runs++;
        if (!String.valueOf(want).equals(String.valueOf(got))) {
            fails++;
            System.out.println("FAIL " + name + "\n     want: " + want + "\n     got:  " + got);
        }
    }

    // ---- what the lifted methods call ----
    static final class LinearLayout {
        boolean attached = true;
        boolean isAttachedToWindow() { return attached; }
    }

    static final class StoreInstaller {
        static final Object APPKEEP_LOCK = new Object();
    }

    static final class Queue {
        final ArrayDeque<Runnable> q = new ArrayDeque<>();
        void execute(Runnable r) { q.add(r); }
        boolean runOne() {
            Runnable r = q.poll();
            if (r == null) return false;
            r.run();
            return true;
        }
    }

    final Queue KEEP_ROW_WRITES = new Queue();
    final Queue ui = new Queue();
    final Map<String, String> stored = new LinkedHashMap<>();
    final List<String> shown = new ArrayList<>();
    int keepOrderWrites;
    LinearLayout yourAppsRelayList;
    java.util.function.Consumer<java.util.Map<String, String>> yourAppsRelay;
    boolean yourAppsRelayOwed;
    int yourAppsRelays;

    void runOnUiThread(Runnable r) { ui.execute(r); }
    boolean isFinishing() { return false; }
    boolean isDestroyed() { return false; }
    android.content.Context getApplicationContext() { return new android.content.Context(); }
    java.util.LinkedHashMap<String, String> readAppModesIn(java.io.File dir) { return new LinkedHashMap<>(stored); }

    RelayCases() {
        yourAppsRelayList = new LinearLayout();
        yourAppsRelay = modes -> shown.add(String.valueOf(modes.get("a.pkg")));
        stored.put("a.pkg", "installed");
    }

    /** Both queues run until both are empty, the worker first each round. */
    void drain() {
        while (KEEP_ROW_WRITES.runOne() | ui.runOne()) { }
    }

    // ---- the lifted methods ----
    //@METHODS@

    public static void main(String[] a) {
        // R1 (RF-002, the reviewer's sequence): two drained mode changes ask for a re-lay before the first read is
        // applied. Installed -> Auto, then Auto -> On-demand. The newest stored mode must be what the list shows.
        RelayCases t = new RelayCases();
        LinearLayout list = t.yourAppsRelayList;
        t.stored.put("a.pkg", "auto");
        t.relayYourApps(list);             // change 1 drained
        t.KEEP_ROW_WRITES.runOne();        // the first read: auto; its UI callback is queued, not yet run
        t.stored.put("a.pkg", "ondemand");
        t.relayYourApps(list);             // change 2 drained, before the first callback ran
        t.KEEP_ROW_WRITES.runOne();        // the second read: ondemand
        t.ui.runOne();                     // the first callback
        t.ui.runOne();                     // the second callback
        t.drain();
        eq("R1 two mode refreshes: the row shows the newest stored mode once both queues drain", "ondemand",
                t.shown.isEmpty() ? "nothing" : t.shown.get(t.shown.size() - 1));
        eq("R1 ... and no re-lay is owed after", false, t.yourAppsRelayOwed);
        eq("R1 ... and the older read is never applied", "[ondemand]", t.shown);

        // R2: the second request is made before the first read runs at all; both reads see ondemand, one is applied.
        t = new RelayCases();
        list = t.yourAppsRelayList;
        t.stored.put("a.pkg", "auto");
        t.relayYourApps(list);
        t.stored.put("a.pkg", "ondemand");
        t.relayYourApps(list);
        t.drain();
        eq("R2 two requests queued together: applied once, with the newest mode", "[ondemand]", t.shown);
        eq("R2 ... and no re-lay is owed after", false, t.yourAppsRelayOwed);

        // R3: one request, one re-lay.
        t = new RelayCases();
        list = t.yourAppsRelayList;
        t.stored.put("a.pkg", "auto");
        t.relayYourApps(list);
        t.drain();
        eq("R3 one drained mode change re-lays the list once", "[auto]", t.shown);
        eq("R3 ... and no re-lay is owed after", false, t.yourAppsRelayOwed);

        // R4 (RF-001 kept): an order write made after the read was queued holds the re-lay back; it stays owed until
        // the write lands and asks again (writeKeepOrder calls relayYourApps then).
        t = new RelayCases();
        list = t.yourAppsRelayList;
        t.stored.put("a.pkg", "auto");
        t.relayYourApps(list);
        t.keepOrderWrites++;
        t.drain();
        eq("R4 a later order write holds the re-lay back", "[]", t.shown);
        eq("R4 ... and the re-lay stays owed", true, t.yourAppsRelayOwed);
        t.relayYourApps(list);             // the landed write asks again
        t.drain();
        eq("R4 ... and the landed write's request is applied", "[auto]", t.shown);

        // R5: a re-lay for a list no longer on screen is never applied.
        t = new RelayCases();
        list = t.yourAppsRelayList;
        t.stored.put("a.pkg", "auto");
        t.relayYourApps(list);
        t.yourAppsRelayList = new LinearLayout();
        t.drain();
        eq("R5 a re-lay for a list no longer on screen is not applied", "[]", t.shown);

        System.out.println("RelayCases: " + runs + " cases, " + fails + " failed");
        System.exit(fails == 0 ? 0 : 1);
    }
}
