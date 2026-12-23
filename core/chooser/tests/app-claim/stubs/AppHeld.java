import android.content.Context;

/**
 * NWP-20270102-18 test stub: the held list is {@link #used}; refresh drops {@link #dropOnRefresh}, then runs the hook.
 * NWP-20270103-11: release and releaseAll record what they let go in {@link #releases} ("ALL" for everything) and run
 * {@link #onRelease}.
 */
final class AppHeld {
    static final java.util.Set<String> used = new java.util.LinkedHashSet<>();
    static java.util.Set<String> dropOnRefresh = new java.util.HashSet<>();
    static Runnable onRefresh;
    static final java.util.List<String> releases = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    static java.util.function.Consumer<String> onRelease;

    static java.util.List<String> heldNow(Context ctx) {
        synchronized (used) { return new java.util.ArrayList<>(used); }
    }

    static void refresh(Context ctx) {
        synchronized (used) { used.removeAll(dropOnRefresh); }
        Runnable r = onRefresh;
        if (r != null) r.run();
    }

    static void release(Context ctx, String only) {
        String what = only == null ? "ALL" : only;
        releases.add(what);
        synchronized (used) { if (only == null) used.clear(); else used.remove(only); }
        java.util.function.Consumer<String> r = onRelease;
        if (r != null) r.accept(what);
    }

    static void releaseAll(Context ctx) {
        release(ctx, null);
    }
}
